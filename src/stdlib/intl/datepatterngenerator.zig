// php's ext/intl/dateformat/datepatterngenerator_class.cpp and
// datepatterngenerator_methods.cpp: IntlDatePatternGenerator
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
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

pub const class_name = "IntlDatePatternGenerator";

pub const PatternGeneratorObject = struct {
    a: Allocator,
    err: IntlError = .{},
    dtpg: ?*icu.DateTimePatternGenerator = null,
};

pub fn state(obj: *PhpObject) ?*PatternGeneratorObject {
    if (obj.native.kind != .intl_date_pattern_generator or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*PatternGeneratorObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(PatternGeneratorObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .intl_date_pattern_generator, .ptr = @intFromPtr(s) };
    return s;
}

fn fetch(vm: *VM, obj: *PhpObject) RuntimeError!*PatternGeneratorObject {
    const s = try peek(vm, obj);
    intl_error.reset(vm, &s.err);
    return s;
}

pub fn cleanup(obj: *PhpObject) bool {
    const s = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (s.dtpg) |g| icu.zphp_dtpg_delete(g);
    s.err.deinit();
    s.a.destroy(s);
    obj.native = .{};
    return true;
}

// IntlDatePatternGenerator_object_clone
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    const orig = state(src);
    if (orig == null or orig.?.dtpg == null) {
        vm.setPendingException("Error", "Cannot clone uninitialized IntlDatePatternGenerator") catch {};
        return false;
    }
    const s = vm.allocator.create(PatternGeneratorObject) catch return false;
    s.* = .{ .a = vm.allocator, .dtpg = icu.zphp_dtpg_clone(orig.?.dtpg.?) };
    copy.native = .{ .kind = .intl_date_pattern_generator, .ptr = @intFromPtr(s) };
    if (s.dtpg == null) {
        vm.setPendingException("Error", "Failed to clone IntlDatePatternGenerator") catch {};
        return false;
    }
    return true;
}

// dtpg_ctor: false when it failed
fn ctor(ctx: *NativeContext, args: []const Value, obj: *PhpObject) RuntimeError!bool {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_arg = try call.strOrNull(0);
    const s = try fetch(ctx.vm, obj);
    if (s.dtpg != null) {
        try intl_error.errorsSet(ctx.vm, &s.err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Cannot call constructor twice");
        return false;
    }
    const locale_len = if (locale_arg) |l| l.len else 0;
    if (locale_len > php_intl.max_locale_len) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Locale string too long, should be no longer than {d} characters", .{php_intl.max_locale_len});
        defer ctx.allocator.free(msg);
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
        return false;
    }
    const locale = if (locale_len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(locale_arg.?);
    s.dtpg = icu.zphp_dtpg_create(locale.ptr, &s.err.code);
    if (icu.failure(s.err.code)) {
        if (s.dtpg) |g| icu.zphp_dtpg_delete(g);
        s.dtpg = null;
        try intl_error.set(ctx.vm, null, s.err.code, "Error creating DateTimePatternGenerator");
        return false;
    }
    return true;
}

fn create(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.createObject(class_name);
    if (!try ctor(ctx, args, obj)) {
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.scalar(.null);
    }
    return NativeResult.borrowed(.{ .object = obj });
}

fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    _ = try ctor(ctx, args, obj);
    return NativeResult.scalar(.null);
}

// INTL_METHOD_CHECK_STATUS
fn checkStatus(ctx: *NativeContext, s: *PatternGeneratorObject, comptime msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, s.err.code);
    if (icu.failure(s.err.code)) {
        try intl_error.errorsSetCustomMsg(ctx.vm, &s.err, msg);
        return false;
    }
    return true;
}

fn getBestPattern(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(class_name);
    const skeleton_str = try call.str(0);
    const s = try fetch(ctx.vm, obj);
    if (s.dtpg == null) return php_intl.throwError(ctx, "Error", "Found unconstructed IntlDatePatternGenerator", .{});
    const uncleaned = try intl_convert.utf8ToUtf16(ctx.allocator, skeleton_str, &s.err.code);
    defer if (uncleaned) |u| intl_convert.freeUtf16(ctx.allocator, u);
    if (!try checkStatus(ctx, s, "Skeleton is not a valid UTF-8 string")) return php_intl.boolResult(false);
    const skeleton = icu.zphp_dtpg_static_skeleton(uncleaned.?.ptr, @intCast(uncleaned.?.len), &s.err.code);
    defer icu.zphp_ustr_free(skeleton);
    if (!try checkStatus(ctx, s, "Error getting cleaned skeleton")) return php_intl.boolResult(false);
    const result = icu.zphp_dtpg_best_pattern(s.dtpg.?, skeleton, &s.err.code);
    defer icu.zphp_ustr_free(result);
    if (!try checkStatus(ctx, s, "Error retrieving pattern")) return php_intl.boolResult(false);
    const out = try intl_convert.charFromString(ctx.allocator, result, &s.err.code);
    if (!try checkStatus(ctx, s, "Error converting result to UTF-8")) {
        if (out) |o| ctx.allocator.free(o);
        return php_intl.boolResult(false);
    }
    return php_intl.ownedStringResult(ctx, out orelse try ctx.allocator.alloc(u8, 0));
}

// dtpg_get_skeleton
fn skeletonOf(ctx: *NativeContext, args: []const Value, comptime f: anytype, comptime errmsg: []const u8) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const pattern = try call.str(0);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const upattern = try intl_convert.utf8ToUtf16(ctx.allocator, pattern, &status);
    defer if (upattern) |u| intl_convert.freeUtf16(ctx.allocator, u);
    if (!try checkGlobal(ctx, status, "Pattern is not a valid UTF-8 string")) return php_intl.boolResult(false);
    const result = f(upattern.?.ptr, @intCast(upattern.?.len), &status);
    defer icu.zphp_ustr_free(result);
    if (!try checkGlobal(ctx, status, errmsg)) return php_intl.boolResult(false);
    const out = try intl_convert.charFromString(ctx.allocator, result, &status);
    if (!try checkGlobal(ctx, status, "Error converting result to UTF-8")) {
        if (out) |o| ctx.allocator.free(o);
        return php_intl.boolResult(false);
    }
    return php_intl.ownedStringResult(ctx, out orelse try ctx.allocator.alloc(u8, 0));
}

// INTL_CHECK_STATUS
fn checkGlobal(ctx: *NativeContext, status: icu.UErrorCode, comptime msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, status);
    if (icu.failure(status)) {
        try intl_error.setCustomMsg(ctx.vm, null, msg);
        return false;
    }
    return true;
}

fn getSkeleton(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return skeletonOf(ctx, args, icu.zphp_dtpg_static_skeleton, "Error getting skeleton");
}

fn getBaseSkeleton(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return skeletonOf(ctx, args, icu.zphp_dtpg_static_base_skeleton, "Error getting base skeleton");
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .native_clone = cloneHook };
    const methods = .{
        .{ "__construct", php_intl.plain(construct), false },
        .{ "create", php_intl.plain(create), true },
        .{ "getBestPattern", php_intl.withErrorReset(getBestPattern), false },
        .{ "getSkeleton", php_intl.plain(getSkeleton), true },
        .{ "getBaseSkeleton", php_intl.plain(getBaseSkeleton), true },
    };
    inline for (methods) |m| {
        try def.methods.put(a, m[0], .{ .name = m[0], .arity = 0, .is_static = m[2] });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], m[1]);
    }
    try vm.classes.put(a, class_name, def);
}
