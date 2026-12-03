// php's ext/intl/common/common_enum.cpp: IntlIterator over an ICU
// StringEnumeration, or (IntlPartsIterator, breakiterator_iterators.cpp)
// over the parts of a break iterator's text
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
// current element (null once past the end) and the index. a parts
// iterator's break iterator object is its __parts_bi property
pub const IteratorObject = struct {
    a: Allocator,
    err: IntlError = .{},
    se: ?*icu.StringEnumeration = null,
    parts: ?Parts = null,
    current: ?[]u8 = null,
    index: i64 = 0,

    // zoi_break_iter_parts
    pub const Parts = struct { key_type: i64, index_right: i64 = 0 };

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
    try holdIteratorHandle(ctx, obj);
    return .{ .object = obj };
}

// zend_iterator_init: php's zend_object_iterator is an object of its own,
// whose handle the IntlIterator holds until it goes
fn holdIteratorHandle(ctx: *NativeContext, obj: *PhpObject) RuntimeError!void {
    const iter = try ctx.vm.allocObject(.{ .class_name = "InternalIterator" });
    try obj.set(ctx.allocator, "__ii_iter", .{ .object = iter });
}

// IntlIterator_from_BreakIterator_parts
pub fn fromBreakIteratorParts(ctx: *NativeContext, break_iter: *PhpObject, key_type: i64) RuntimeError!*PhpObject {
    const obj = try ctx.createObject("IntlPartsIterator");
    const s = try ctx.vm.allocator.create(IteratorObject);
    s.* = .{ .a = ctx.vm.allocator, .parts = .{ .key_type = key_type } };
    obj.native = .{ .kind = .intl_iterator, .ptr = @intFromPtr(s) };
    try holdIteratorHandle(ctx, obj);
    try obj.set(ctx.allocator, "__parts_bi", .{ .object = break_iter });
    return obj;
}

// the break iterator a parts iterator walks
pub fn partsBreakIterator(obj: *PhpObject) ?*PhpObject {
    const v = obj.get("__parts_bi");
    return if (v == .object) v.object else null;
}

const bc = @import("breakiterator_class.zig");
const parts_key_left = 1;
const parts_key_right = 2;

// _breakiterator_parts_move_forward
fn partsMoveForward(ctx: *NativeContext, obj: *PhpObject, ii: *IteratorObject) RuntimeError!void {
    ii.invalidateCurrent();
    const bi_obj = partsBreakIterator(obj) orelse return;
    const bio = bc.state(bi_obj) orelse return;
    const biter = bio.biter orelse return;
    const cur = biter.current();
    if (cur == bc.DONE) return;
    const next_pos = biter.next();
    if (next_pos == bc.DONE) return;
    const parts = &ii.parts.?;
    if (parts.key_type == parts_key_left) {
        ii.index = cur;
    } else if (parts.key_type == parts_key_right) {
        ii.index = next_pos;
        parts.index_right = next_pos;
    }
    const text: []const u8 = if (bio.text) |t| t.bytes() else "";
    const lo: usize = @intCast(cur);
    const hi: usize = @intCast(@min(@as(usize, @intCast(next_pos)), text.len));
    ii.current = try ii.a.dupe(u8, text[@min(lo, hi)..hi]);
    _ = ctx;
}

// _breakiterator_parts_rewind
fn partsRewind(ctx: *NativeContext, obj: *PhpObject, ii: *IteratorObject) RuntimeError!void {
    ii.invalidateCurrent();
    const bi_obj = partsBreakIterator(obj) orelse return;
    const bio = bc.state(bi_obj) orelse return;
    if (bio.biter) |b| _ = b.first();
    try partsMoveForward(ctx, obj, ii);
}

// _breakiterator_parts_get_current_key: the engine resets the index after
// rewinding, so KEY_RIGHT keeps the first key aside
fn partsKey(ii: *IteratorObject) i64 {
    if (ii.parts.?.key_type == parts_key_right and ii.index == 0) return ii.parts.?.index_right;
    return ii.index;
}

// the iterator's move_forward and rewind, by what it walks
fn iterMoveForward(ctx: *NativeContext, obj: *PhpObject, ii: *IteratorObject) RuntimeError!void {
    if (ii.parts != null) return partsMoveForward(ctx, obj, ii);
    return moveForward(ctx.vm, ii);
}

fn iterRewindFn(ctx: *NativeContext, obj: *PhpObject, ii: *IteratorObject) RuntimeError!void {
    if (ii.parts != null) return partsRewind(ctx, obj, ii);
    return rewindEnum(ctx.vm, ii);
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
    if (ii.parts != null) return php_intl.longResult(partsKey(ii));
    return php_intl.longResult(ii.index);
}

fn next(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const ii = try fetch(ctx);
    try iterMoveForward(ctx, php_intl.thisObject(ctx).?, ii);
    ii.index += 1;
    return NativeResult.scalar(.null);
}

fn rewind(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const ii = try fetch(ctx);
    try iterRewindFn(ctx, php_intl.thisObject(ctx).?, ii);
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

// FE_RESET: the rewind, then the index from 0
pub fn iterRewind(ctx: *NativeContext, obj: *PhpObject) RuntimeError!void {
    const ii = try iterState(ctx, obj);
    ii.index = 0;
    try iterRewindFn(ctx, obj, ii);
    ii.index = 0;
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
    if (ii.parts != null) return .{ .int = partsKey(ii) };
    return .{ .int = ii.index };
}

// FE_FETCH: the index moves first, then the iterator (a parts iterator's
// move may set the index itself)
pub fn iterNext(ctx: *NativeContext, obj: *PhpObject) RuntimeError!void {
    const ii = try iterState(ctx, obj);
    ii.index += 1;
    try iterMoveForward(ctx, obj, ii);
}

// IntlIterator_get_iterator for spl_iterator_apply (iterator_to_array and
// friends): the object's own iterator, its state on the object itself
fn applyInit(ctx: *NativeContext, obj: *PhpObject, _: *PhpObject) RuntimeError!void {
    _ = try iterState(ctx, obj);
}

fn applyRewind(ctx: *NativeContext, obj: *PhpObject, _: *PhpObject) RuntimeError!void {
    try iterRewind(ctx, obj);
}

fn applyValid(_: *NativeContext, obj: *PhpObject, _: *PhpObject) RuntimeError!bool {
    return iterValid(obj);
}

fn applyCurrent(ctx: *NativeContext, obj: *PhpObject, _: *PhpObject) RuntimeError!Value {
    return iterCurrent(ctx, obj);
}

fn applyKey(_: *NativeContext, obj: *PhpObject, _: *PhpObject) RuntimeError!Value {
    return iterKey(obj);
}

fn applyNext(ctx: *NativeContext, obj: *PhpObject, _: *PhpObject) RuntimeError!void {
    try iterNext(ctx, obj);
}

pub const object_funcs = php_intl.ObjectIterator{
    .init = applyInit,
    .rewind = applyRewind,
    .valid = applyValid,
    .current = applyCurrent,
    .key = applyKey,
    .next = applyNext,
    .fresh = false,
};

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
