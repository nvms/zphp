// php's ext/dom/nodelist.c: DOMNodeList and its dimension handlers

const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const node = @import("node.zig");
const dom_iterators = @import("dom_iterators.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

pub fn mapIntern(ctx: *NativeContext) RuntimeError!*DomObject {
    libxml.activate(ctx.vm);
    return dom.ensure(ctx.vm, dom.thisObject(ctx).?);
}

pub fn lengthRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return .{ .int = obj_map.nodelistLength(ctx.vm, i) };
}

pub fn count(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const i = try mapIntern(ctx);
    return dom.longResult(obj_map.nodelistLength(ctx.vm, i));
}

pub fn item(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const index = try dom.args(ctx, a).long(0, "index");
    const i = try mapIntern(ctx);
    return result(try obj_map.getItem(ctx, i.map, index));
}

pub fn result(v: Value) NativeResult {
    return NativeResult.borrowed(v);
}

pub fn getIterator(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const obj = dom.thisObject(ctx).?;
    // zend_create_internal_iterator_zval: php_dom_get_iterator, held by an
    // InternalIterator
    const it = try @import("../spl_fixedarray.zig").internalIterator(ctx, obj);
    try dom_iterators.init(ctx, obj, it);
    return NativeResult.borrowed(.{ .object = it });
}

// dom_nodelist_read_dimension
pub fn readDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, _: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot access {s} without offset", .{obj.class_name});
    var lval: i64 = 0;
    if (try dom.nodemapOrNodelistProcessOffsetAsNamed(offset, &lval)) return .null;
    const i = try dom.ensure(ctx.vm, obj);
    return try obj_map.getItem(ctx, i.map, lval);
}

pub fn hasDimension(ctx: *NativeContext, obj: *PhpObject, member: Value, _: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    var offset: i64 = 0;
    if (try dom.nodemapOrNodelistProcessOffsetAsNamed(member, &offset)) return false;
    const i = try dom.ensure(ctx.vm, obj);
    return offset >= 0 and offset < obj_map.nodelistLength(ctx.vm, i);
}

pub const DimensionIndex = union(enum) { illegal, string: []const u8, long: i64 };

// dom_modern_nodelist_get_index
pub fn modernGetIndex(ctx: *NativeContext, offset: Value) RuntimeError!DimensionIndex {
    return switch (offset) {
        .int => |n| .{ .long = n },
        .float => |f| .{ .long = try @import("../intl/php_intl.zig").dvalToLvalSafe(ctx, f) },
        .string => |s| blk: {
            const key = dom.PhpArray.normalizeKey(.{ .string = s });
            break :blk if (key == .int) .{ .long = key.int } else .{ .string = s.bytes() };
        },
        else => .illegal,
    };
}

pub fn modernReadDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, quiet: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot append to {s}", .{obj.class_name});
    const index = try modernGetIndex(ctx, offset);
    if (index != .long) return dom.illegalContainerOffset(ctx, obj.class_name, offset, quiet);
    const i = try dom.ensure(ctx.vm, obj);
    return try obj_map.getItem(ctx, i.map, index.long);
}

pub fn modernHasDimension(ctx: *NativeContext, obj: *PhpObject, member: Value, _: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    const index = try modernGetIndex(ctx, member);
    if (index != .long) return dom.illegalContainerOffset(ctx, obj.class_name, member, true);
    const i = try dom.ensure(ctx.vm, obj);
    return index.long >= 0 and index.long < obj_map.nodelistLength(ctx.vm, i);
}

pub const props = [_]dom.Prop{
    .{ .name = "length", .read = lengthRead, .decl = "DOMNodeList" },
};

pub const methods = [_]dom.Method{
    .{ .name = "count", .func = count },
    .{ .name = "getIterator", .func = getIterator },
    .{ .name = "item", .func = item },
};
