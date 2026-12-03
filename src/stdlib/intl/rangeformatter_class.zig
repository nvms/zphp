// php's ext/intl/rangeformatter/rangeformatter_class.cpp:
// IntlNumberRangeFormatter, ICU's LocalizedNumberRangeFormatter made from a
// number skeleton
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_data = @import("intl_data.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

pub const class_name = "IntlNumberRangeFormatter";

// UNumberRangeCollapse and UNumberRangeIdentityFallback
const COLLAPSE_AUTO = 0;
const COLLAPSE_NONE = 1;
const COLLAPSE_UNIT = 2;
const COLLAPSE_ALL = 3;
const IDENTITY_FALLBACK_SINGLE_VALUE = 0;
const IDENTITY_FALLBACK_APPROXIMATELY_OR_SINGLE_VALUE = 1;
const IDENTITY_FALLBACK_APPROXIMATELY = 2;
const IDENTITY_FALLBACK_RANGE = 3;

pub const RangeFormatterObject = struct {
    a: Allocator,
    err: IntlError = .{},
    unumrf: ?*icu.RangeFormatter = null,
};

pub fn state(obj: *PhpObject) ?*RangeFormatterObject {
    if (obj.native.kind != .intl_range_formatter or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*RangeFormatterObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(RangeFormatterObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .intl_range_formatter, .ptr = @intFromPtr(s) };
    return s;
}

pub fn cleanup(obj: *PhpObject) bool {
    const s = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (s.unumrf) |f| icu.zphp_rangefmt_delete(f);
    s.err.deinit();
    s.a.destroy(s);
    obj.native = .{};
    return true;
}

fn this(ctx: *NativeContext) RuntimeError!*RangeFormatterObject {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    return peek(ctx.vm, obj);
}

fn construct(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    return php_intl.throwError(ctx, "Error", "Cannot directly construct {s}, use createFromSkeleton method instead", .{ctx.vm.declaredClassName(obj.class_name)});
}

// intl_error_set with use_exceptions on and error_level 0: it throws
fn throwing(ctx: *NativeContext, comptime f: anytype, f_args: anytype) RuntimeError!void {
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    try @call(.auto, f, f_args);
}

fn createFromSkeleton(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const skeleton = try call.str(0);
    const locale_arg = try call.str(1);
    const collapse = try call.long(2);
    const fallback = try call.long(3);
    intl_error.reset(ctx.vm, null);
    const locale: [:0]const u8 = if (locale_arg.len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(locale_arg);
    if (locale_arg.len > php_intl.max_locale_len) return call.argumentError("ValueError", 2, "must be no longer than {d} characters", .{php_intl.max_locale_len});
    var bogus: i32 = 0;
    var iso3_len: i32 = 0;
    icu.zphp_locale_check(locale.ptr, &bogus, &iso3_len);
    if (iso3_len == 0) return call.argumentError("ValueError", 2, "\"{s}\" is invalid", .{locale});
    if (collapse != COLLAPSE_AUTO and collapse != COLLAPSE_NONE and collapse != COLLAPSE_UNIT and collapse != COLLAPSE_ALL) {
        return call.argumentError("ValueError", 3, "must be one of IntlNumberRangeFormatter::COLLAPSE_AUTO, IntlNumberRangeFormatter::COLLAPSE_NONE, IntlNumberRangeFormatter::COLLAPSE_UNIT, or IntlNumberRangeFormatter::COLLAPSE_ALL", .{});
    }
    if (fallback != IDENTITY_FALLBACK_SINGLE_VALUE and fallback != IDENTITY_FALLBACK_APPROXIMATELY_OR_SINGLE_VALUE and fallback != IDENTITY_FALLBACK_APPROXIMATELY and fallback != IDENTITY_FALLBACK_RANGE) {
        return call.argumentError("ValueError", 4, "must be one of IntlNumberRangeFormatter::IDENTITY_FALLBACK_SINGLE_VALUE, IntlNumberRangeFormatter::IDENTITY_FALLBACK_APPROXIMATELY_OR_SINGLE_VALUE, IntlNumberRangeFormatter::IDENTITY_FALLBACK_APPROXIMATELY, or IntlNumberRangeFormatter::IDENTITY_FALLBACK_RANGE", .{});
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const nrf = icu.zphp_rangefmt_create(skeleton.ptr, @intCast(skeleton.len), locale.ptr, @intCast(collapse), @intCast(fallback), &status) orelse {
        try throwing(ctx, intl_error.set, .{ ctx.vm, null, status, "Failed to create the number skeleton" });
        return error.RuntimeError;
    };
    const obj = ctx.createObject(class_name) catch |e| {
        icu.zphp_rangefmt_delete(nrf);
        return e;
    };
    const s = try peek(ctx.vm, obj);
    s.unumrf = nrf;
    return NativeResult.borrowed(.{ .object = obj });
}

fn format(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const rfo = try this(ctx);
    const call = Call.init(ctx, args);
    const start = try call.zpp().number(0, call.paramName(0));
    const end = try call.zpp().number(1, call.paramName(1));
    intl_error.errorsReset(ctx.vm, &rfo.err);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const result = icu.zphp_rangefmt_format(
        rfo.unumrf.?,
        @intFromBool(start == .float),
        if (start == .float) start.float else 0,
        if (start == .int) start.int else 0,
        @intFromBool(end == .float),
        if (end == .float) end.float else 0,
        if (end == .int) end.int else 0,
        &status,
    );
    if (icu.failure(status)) {
        icu.zphp_ustr_free(result);
        try throwing(ctx, intl_error.errorsSet, .{ ctx.vm, &rfo.err, status, "Failed to format number range" });
        return error.RuntimeError;
    }
    const out = (try intl_data.takeUstrUtf8(ctx.allocator, result, &status)) orelse {
        if (!icu.failure(status)) status = icu.U_ILLEGAL_ARGUMENT_ERROR;
        try throwing(ctx, intl_error.errorsSet, .{ ctx.vm, &rfo.err, status, "Failed to convert result to UTF-8" });
        return error.RuntimeError;
    };
    return php_intl.ownedStringResult(ctx, out);
}

fn getErrorCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const rfo = try this(ctx);
    return php_intl.longResult(rfo.err.code);
}

fn getErrorMessage(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const rfo = try this(ctx);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &rfo.err));
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .is_final = true, .native_cleanup = cleanup, .uncloneable = true, .no_dynamic_properties = true };
    const consts = .{
        .{ "COLLAPSE_AUTO", COLLAPSE_AUTO },
        .{ "COLLAPSE_NONE", COLLAPSE_NONE },
        .{ "COLLAPSE_UNIT", COLLAPSE_UNIT },
        .{ "COLLAPSE_ALL", COLLAPSE_ALL },
        .{ "IDENTITY_FALLBACK_SINGLE_VALUE", IDENTITY_FALLBACK_SINGLE_VALUE },
        .{ "IDENTITY_FALLBACK_APPROXIMATELY_OR_SINGLE_VALUE", IDENTITY_FALLBACK_APPROXIMATELY_OR_SINGLE_VALUE },
        .{ "IDENTITY_FALLBACK_APPROXIMATELY", IDENTITY_FALLBACK_APPROXIMATELY },
        .{ "IDENTITY_FALLBACK_RANGE", IDENTITY_FALLBACK_RANGE },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    const methods = .{
        .{ "__construct", construct, false, .private },
        .{ "createFromSkeleton", createFromSkeleton, true, .public },
        .{ "format", format, false, .public },
        .{ "getErrorCode", getErrorCode, false, .public },
        .{ "getErrorMessage", getErrorMessage, false, .public },
    };
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = m[2], .visibility = m[3] });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], php_intl.plain(m[1]));
    }
    try vm.classes.put(a, class_name, def);
}
