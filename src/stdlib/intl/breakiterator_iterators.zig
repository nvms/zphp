// php's ext/intl/breakiterator/breakiterator_iterators.cpp: a break
// iterator's own zend_object_iterator (foreach yields its boundaries), and
// IntlPartsIterator, the IntlIterator over the parts between them
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const bc = @import("breakiterator_class.zig");
const common_enum = @import("common_enum.zig");
const bm = @import("breakiterator_methods.zig");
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

pub const parts_class_name = "IntlPartsIterator";

// _breakiterator_get_iterator
fn init(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    const bio = try bc.peek(ctx.vm, obj);
    if (bio.biter == null) return php_intl.throwError(ctx, "Exception", "The BreakIterator is not properly constructed", .{});
    try invalidate(ctx, it);
}

fn invalidate(ctx: *NativeContext, it: *PhpObject) RuntimeError!void {
    try it.set(ctx.allocator, "__bi_current", .null);
}

// _breakiter_prolog
fn prolog(ctx: *NativeContext, obj: *PhpObject) RuntimeError!?bc.BreakIterator {
    const bio = try bc.peek(ctx.vm, obj);
    intl_error.errorsReset(ctx.vm, &bio.err);
    if (bio.biter == null) {
        try intl_error.errorsSet(ctx.vm, &bio.err, icu.U_INVALID_STATE_ERROR, "The BreakIterator object backing the PHP iterator is not properly constructed");
    }
    return bio.biter;
}

// _breakiterator_rewind
fn rewind(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    const biter = (try prolog(ctx, obj)) orelse return invalidate(ctx, it);
    try it.set(ctx.allocator, "__bi_current", .{ .int = biter.first() });
}

// _breakiterator_move_forward
fn next(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    const biter = try prolog(ctx, obj);
    try invalidate(ctx, it);
    const b = biter orelse return;
    const pos = b.next();
    if (pos != bc.DONE) try it.set(ctx.allocator, "__bi_current", .{ .int = pos });
}

fn valid(_: *NativeContext, _: *PhpObject, it: *PhpObject) RuntimeError!bool {
    return it.get("__bi_current") == .int;
}

fn current(_: *NativeContext, _: *PhpObject, it: *PhpObject) RuntimeError!Value {
    return it.get("__bi_current");
}

pub const funcs = php_intl.ObjectIterator{
    .init = init,
    .rewind = rewind,
    .valid = valid,
    .current = current,
    .next = next,
};

// IntlIterator_from_BreakIterator_parts
pub fn partsIterator(ctx: *NativeContext, break_iter: *PhpObject, key_type: i64) RuntimeError!*PhpObject {
    return common_enum.fromBreakIteratorParts(ctx, break_iter, key_type);
}

// INTLITERATOR_METHOD_FETCH_OBJECT
fn fetchParts(ctx: *NativeContext) RuntimeError!*PhpObject {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const ii = common_enum.state(obj) orelse return php_intl.throwError(ctx, "Error", "Found unconstructed IntlIterator", .{});
    intl_error.reset(ctx.vm, &ii.err);
    return obj;
}

fn getBreakIterator(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = try fetchParts(ctx);
    const bi = common_enum.partsBreakIterator(obj) orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(.{ .object = bi });
}

fn getRuleStatus(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = try fetchParts(ctx);
    const bi = common_enum.partsBreakIterator(obj) orelse return NativeResult.scalar(.null);
    const ret = try ctx.vm.callMethod(bi, "getrulestatus", &.{});
    return NativeResult.share(ret);
}

pub fn registerParts(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = parts_class_name, .parent = common_enum.class_name, .uncloneable = true };
    inline for (.{
        .{ "KEY_SEQUENTIAL", bm.PARTS_ITERATOR_KEY_SEQUENTIAL },
        .{ "KEY_LEFT", bm.PARTS_ITERATOR_KEY_LEFT },
        .{ "KEY_RIGHT", bm.PARTS_ITERATOR_KEY_RIGHT },
    }) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    inline for (.{ .{ "getBreakIterator", getBreakIterator }, .{ "getRuleStatus", getRuleStatus } }) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, parts_class_name ++ "::" ++ m[0], php_intl.withErrorReset(m[1]));
    }
    try vm.classes.put(a, parts_class_name, def);
}
