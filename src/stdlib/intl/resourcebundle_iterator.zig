// php's ext/intl/resourcebundle/resourcebundle_iterator.cpp: a bundle's
// zend_object_iterator, for foreach and its InternalIterator. arrays and
// tables are both walked by index, a table's keys read back from each child.
// the iterator's fields live on its holder (foreach's marker or the
// InternalIterator) as hidden properties
const std = @import("std");
const icu = @import("icu.zig");
const rbc = @import("resourcebundle_class.zig");
const php_intl = @import("php_intl.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const RuntimeError = error{ RuntimeError, OutOfMemory };

fn int(it: *PhpObject, name: []const u8) i64 {
    const v = it.get(name);
    return if (v == .int) v.int else 0;
}

// resourcebundle_get_iterator
pub fn init(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    const rb = try rbc.peek(ctx.vm, obj);
    const me = rb.me;
    try it.set(ctx.allocator, "__rb_table", .{ .bool = if (me) |m| icu.zphp_icu_ures_getType(m) == icu.URES_TABLE else false });
    try it.set(ctx.allocator, "__rb_length", .{ .int = if (me) |m| icu.zphp_icu_ures_getSize(m) else 0 });
    try it.set(ctx.allocator, "__rb_i", .{ .int = 0 });
    try invalidate(ctx, it);
}

// resourcebundle_iterator_invalidate
fn invalidate(ctx: *NativeContext, it: *PhpObject) RuntimeError!void {
    try it.set(ctx.allocator, "__rb_read", .{ .bool = false });
    try it.set(ctx.allocator, "__rb_current", .null);
    try it.set(ctx.allocator, "__rb_key", .null);
}

fn isRead(it: *PhpObject) bool {
    const v = it.get("__rb_read");
    return v == .bool and v.bool;
}

// resourcebundle_iterator_read
fn read(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    const rb = try rbc.peek(ctx.vm, obj);
    var icuerror: icu.UErrorCode = icu.U_ZERO_ERROR;
    rb.child = icu.zphp_icu_ures_getByIndex(rb.me, @truncate(int(it, "__rb_i")), rb.child, &icuerror);
    // a failed read leaves nothing current, to be read again
    if (icu.failure(icuerror)) return;
    // the key first: reading the value may hand the child to a new bundle
    if (it.get("__rb_table") == .bool and it.get("__rb_table").bool) {
        const child_key = icu.zphp_icu_ures_getKey(rb.child.?);
        try it.setCopiedString(ctx.allocator, "__rb_key", if (child_key) |k| std.mem.span(k) else "");
    }
    try it.set(ctx.allocator, "__rb_current", try rbc.extractValue(ctx, rb));
    try it.set(ctx.allocator, "__rb_read", .{ .bool = true });
}

pub fn rewind(ctx: *NativeContext, _: *PhpObject, it: *PhpObject) RuntimeError!void {
    try it.set(ctx.allocator, "__rb_i", .{ .int = 0 });
    try invalidate(ctx, it);
}

pub fn valid(_: *NativeContext, _: *PhpObject, it: *PhpObject) RuntimeError!bool {
    return int(it, "__rb_i") < int(it, "__rb_length");
}

pub fn current(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!Value {
    if (!isRead(it)) try read(ctx, obj, it);
    return it.get("__rb_current");
}

pub fn key(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!Value {
    if (!isRead(it)) try read(ctx, obj, it);
    if (it.get("__rb_table") == .bool and it.get("__rb_table").bool) return it.get("__rb_key");
    return .{ .int = int(it, "__rb_i") };
}

pub fn next(ctx: *NativeContext, _: *PhpObject, it: *PhpObject) RuntimeError!void {
    try it.set(ctx.allocator, "__rb_i", .{ .int = int(it, "__rb_i") + 1 });
    try invalidate(ctx, it);
}

pub const funcs = php_intl.ObjectIterator{
    .init = init,
    .rewind = rewind,
    .valid = valid,
    .current = current,
    .key = key,
    .next = next,
};
