// php's ext/intl/listformatter/listformatter_class.cpp: IntlListFormatter
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const IntlError = intl_error.IntlError;
const array_diff = @import("../array_diff.zig");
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

pub const class_name = "IntlListFormatter";

const ULISTFMT_TYPE_AND = 0;
const ULISTFMT_TYPE_OR = 1;
const ULISTFMT_TYPE_UNITS = 2;
const ULISTFMT_WIDTH_WIDE = 0;
const ULISTFMT_WIDTH_SHORT = 1;
const ULISTFMT_WIDTH_NARROW = 2;

// ListFormatter_object
pub const ListFormatterObject = struct {
    a: Allocator,
    err: IntlError = .{},
    ulistfmt: ?*icu.ListFormatter = null,
};

pub fn state(obj: *PhpObject) ?*ListFormatterObject {
    if (obj.native.kind != .list_formatter or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*ListFormatterObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(ListFormatterObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .list_formatter, .ptr = @intFromPtr(s) };
    return s;
}

pub fn cleanup(obj: *PhpObject) bool {
    const s = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (s.ulistfmt) |f| icu.zphp_listfmt_delete(f);
    s.err.deinit();
    s.a.destroy(s);
    obj.native = .{};
    return true;
}

fn this(ctx: *NativeContext) RuntimeError!*ListFormatterObject {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    return peek(ctx.vm, obj);
}

fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const lfo = try this(ctx);
    intl_error.errorsReset(ctx.vm, &lfo.err);
    const call = Call.init(ctx, args);
    const locale_arg = try call.str(0);
    const t: i64 = if (call.has(1)) try call.long(1) else ULISTFMT_TYPE_AND;
    const width: i64 = if (call.has(2)) try call.long(2) else ULISTFMT_WIDTH_WIDE;
    if (lfo.ulistfmt != null) return php_intl.throwError(ctx, "Error", "IntlListFormatter object is already constructed", .{});
    // the length check reads the argument as given, before the default
    const locale: [:0]const u8 = if (locale_arg.len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(locale_arg);
    if (locale_arg.len > php_intl.max_locale_len) return call.argumentError("ValueError", 1, "must be less than or equal to {d} characters", .{php_intl.max_locale_len});
    var bogus: i32 = 0;
    var iso3_len: i32 = 0;
    icu.zphp_locale_check(locale.ptr, &bogus, &iso3_len);
    if (iso3_len == 0) return call.argumentError("ValueError", 1, "\"{s}\" is invalid", .{locale});
    if (t != ULISTFMT_TYPE_AND and t != ULISTFMT_TYPE_OR and t != ULISTFMT_TYPE_UNITS) {
        return call.argumentError("ValueError", 2, "must be one of IntlListFormatter::TYPE_AND, IntlListFormatter::TYPE_OR, or IntlListFormatter::TYPE_UNITS", .{});
    }
    if (width != ULISTFMT_WIDTH_WIDE and width != ULISTFMT_WIDTH_SHORT and width != ULISTFMT_WIDTH_NARROW) {
        return call.argumentError("ValueError", 3, "must be one of IntlListFormatter::WIDTH_WIDE, IntlListFormatter::WIDTH_SHORT, or IntlListFormatter::WIDTH_NARROW", .{});
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    lfo.ulistfmt = icu.zphp_listfmt_create(locale.ptr, @intCast(t), @intCast(width), &status);
    if (icu.failure(status)) {
        try intl_error.set(ctx.vm, null, status, "Constructor failed");
        try intl_error.throwException(ctx.vm, "Constructor failed");
        return error.RuntimeError;
    }
    return NativeResult.scalar(.null);
}

fn format(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const lfo = try this(ctx);
    const call = Call.init(ctx, args);
    const ht = try call.array(0);
    intl_error.errorsReset(ctx.vm, &lfo.err);
    const a = ctx.allocator;
    const count = ht.entries.items.len;
    if (count == 0) return NativeResult.literal("");
    const items = try a.alloc([]u16, count);
    var made: usize = 0;
    defer {
        for (items[0..made]) |u| intl_convert.freeUtf16(a, u);
        a.free(items);
    }
    for (ht.entries.items) |e| {
        const val = if (e.ref) |cell| cell.* else e.value;
        var buf: [128]u8 = undefined;
        const s = try array_diff.tmpString(ctx, val, &buf);
        defer s.release(ctx);
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        var conv_status: icu.UErrorCode = icu.U_ZERO_ERROR;
        items[made] = (try intl_convert.utf8ToUtf16(a, s.bytes, &conv_status)) orelse {
            try intl_error.errorsSet(ctx.vm, &lfo.err, conv_status, "Failed to convert string to UTF-16");
            return php_intl.boolResult(false);
        };
        made += 1;
    }
    const ptrs = try a.alloc([*]const u16, count);
    defer a.free(ptrs);
    const lens = try a.alloc(i32, count);
    defer a.free(lens);
    for (items, 0..) |u, i| {
        ptrs[i] = u.ptr;
        lens[i] = @intCast(u.len);
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const result = icu.zphp_listfmt_format(lfo.ulistfmt.?, ptrs.ptr, lens.ptr, @intCast(count), &status);
    if (icu.failure(status)) {
        icu.zphp_ustr_free(result);
        try intl_error.errorsSet(ctx.vm, &lfo.err, status, "Failed to format list");
        return php_intl.boolResult(false);
    }
    const out = (try intl_data.takeUstrUtf8(a, result, &status)) orelse {
        try intl_error.errorsSet(ctx.vm, &lfo.err, status, "Failed to convert result to UTF-8");
        return php_intl.boolResult(false);
    };
    return php_intl.ownedStringResult(ctx, out);
}

fn getErrorCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const lfo = try this(ctx);
    return php_intl.longResult(lfo.err.code);
}

fn getErrorMessage(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const lfo = try this(ctx);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &lfo.err));
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .is_final = true, .native_cleanup = cleanup };
    const consts = .{
        .{ "TYPE_AND", ULISTFMT_TYPE_AND },     .{ "TYPE_OR", ULISTFMT_TYPE_OR },         .{ "TYPE_UNITS", ULISTFMT_TYPE_UNITS },
        .{ "WIDTH_WIDE", ULISTFMT_WIDTH_WIDE }, .{ "WIDTH_SHORT", ULISTFMT_WIDTH_SHORT }, .{ "WIDTH_NARROW", ULISTFMT_WIDTH_NARROW },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    const methods = .{
        .{ "__construct", construct },
        .{ "format", format },
        .{ "getErrorCode", getErrorCode },
        .{ "getErrorMessage", getErrorMessage },
    };
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], php_intl.plain(m[1]));
    }
    try vm.classes.put(a, class_name, def);
}
