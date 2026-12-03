// php's ext/intl/common/common_enum.cpp: IntlIterator over an ICU
// StringEnumeration
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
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

pub const class_name = "IntlIterator";

// IntlIterator_object with its zoi_with_current: the enumeration, the
// current element (null once past the end) and the index
pub const IteratorObject = struct {
    a: Allocator,
    err: IntlError = .{},
    se: ?*icu.StringEnumeration = null,
    current: ?[]u8 = null,
    index: i64 = 0,

    fn invalidateCurrent(self: *IteratorObject) void {
        if (self.current) |c| self.a.free(c);
        self.current = null;
    }
};

pub fn state(obj: *PhpObject) ?*IteratorObject {
    if (obj.native.kind != .intl_iterator or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

// IntlIterator_from_StringEnumeration
pub fn fromStringEnumeration(ctx: *NativeContext, se: *icu.StringEnumeration) RuntimeError!Value {
    const obj = ctx.createObject(class_name) catch |e| {
        icu.zphp_strenum_delete(se);
        return e;
    };
    const s = try ctx.vm.allocator.create(IteratorObject);
    s.* = .{ .a = ctx.vm.allocator, .se = se };
    obj.native = .{ .kind = .intl_iterator, .ptr = @intFromPtr(s) };
    return .{ .object = obj };
}

// string_enum_current_move_forward
fn moveForward(vm: *VM, ii: *IteratorObject) RuntimeError!void {
    ii.invalidateCurrent();
    intl_error.reset(vm, &ii.err);
    var len: i32 = 0;
    const result = icu.zphp_strenum_next(ii.se.?, &len, &ii.err.code);
    intl_error.setCode(vm, null, ii.err.code);
    if (icu.failure(ii.err.code)) {
        try intl_error.errorsSetCustomMsg(vm, &ii.err, "Error fetching next iteration element");
    } else if (result) |r| {
        ii.current = try ii.a.dupe(u8, r[0..@intCast(len)]);
    }
}

// string_enum_rewind
fn rewindEnum(vm: *VM, ii: *IteratorObject) RuntimeError!void {
    ii.invalidateCurrent();
    intl_error.reset(vm, &ii.err);
    icu.zphp_strenum_reset(ii.se.?, &ii.err.code);
    intl_error.setCode(vm, null, ii.err.code);
    if (icu.failure(ii.err.code)) {
        try intl_error.errorsSetCustomMsg(vm, &ii.err, "Error resetting enumeration");
    } else try moveForward(vm, ii);
}

// INTLITERATOR_METHOD_FETCH_OBJECT
fn fetch(ctx: *NativeContext) RuntimeError!*IteratorObject {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const ii = state(obj) orelse return php_intl.throwError(ctx, "Error", "Found unconstructed IntlIterator", .{});
    intl_error.reset(ctx.vm, &ii.err);
    return ii;
}

fn current(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const ii = try fetch(ctx);
    if (ii.current) |c| return php_intl.stringResult(ctx, c);
    return NativeResult.scalar(.null);
}

fn key(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const ii = try fetch(ctx);
    return php_intl.longResult(ii.index);
}

fn next(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const ii = try fetch(ctx);
    try moveForward(ctx.vm, ii);
    ii.index += 1;
    return NativeResult.scalar(.null);
}

fn rewind(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const ii = try fetch(ctx);
    try rewindEnum(ctx.vm, ii);
    return NativeResult.scalar(.null);
}

fn valid(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const ii = try fetch(ctx);
    return php_intl.boolResult(ii.current != null);
}

// IntlIterator_get_iterator: foreach walks the object's own iterator,
// starting its index at 0, without calling the methods
pub fn userIterated(vm: *VM, cls: []const u8) bool {
    inline for (.{ "current", "key", "next", "rewind", "valid" }) |m| {
        const owner = vm.findMethodInfo(cls, m) orelse return true;
        if (!std.ascii.eqlIgnoreCase(owner.defining, class_name)) return true;
    }
    return false;
}

fn iterState(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*IteratorObject {
    return state(obj) orelse php_intl.throwError(ctx, "Exception", "The IntlIterator is not properly constructed", .{});
}

pub fn iterRewind(ctx: *NativeContext, obj: *PhpObject) RuntimeError!void {
    const ii = try iterState(ctx, obj);
    ii.index = 0;
    try rewindEnum(ctx.vm, ii);
}

pub fn iterValid(obj: *PhpObject) bool {
    const ii = state(obj) orelse return false;
    return ii.current != null;
}

pub fn iterCurrent(ctx: *NativeContext, obj: *PhpObject) RuntimeError!Value {
    const ii = try iterState(ctx, obj);
    const c = ii.current orelse return .null;
    return .{ .string = try ctx.vm.transientBytes(c) };
}

pub fn iterKey(obj: *PhpObject) Value {
    const ii = state(obj) orelse return .null;
    return .{ .int = ii.index };
}

pub fn iterNext(ctx: *NativeContext, obj: *PhpObject) RuntimeError!void {
    const ii = try iterState(ctx, obj);
    try moveForward(ctx.vm, ii);
    ii.index += 1;
}

pub fn cleanup(obj: *PhpObject) bool {
    const ii = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    ii.invalidateCurrent();
    if (ii.se) |se| icu.zphp_strenum_delete(se);
    ii.err.deinit();
    ii.a.destroy(ii);
    obj.native = .{};
    return true;
}

fn wrap(comptime f: anytype) php_intl.NativeFn {
    return php_intl.withErrorReset(f);
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .uncloneable = true };
    try def.interfaces.append(a, "Iterator");
    const methods = .{ .{ "current", current }, .{ "key", key }, .{ "next", next }, .{ "rewind", rewind }, .{ "valid", valid } };
    inline for (methods) |m| {
        try def.methods.put(a, m[0], .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], wrap(m[1]));
    }
    try vm.classes.put(a, class_name, def);
}
