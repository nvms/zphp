// php's ext/dom/dom_iterators.c: the live iterator over a node list or
// node map that foreach and getIterator() share, through intl's object
// iterator providers

const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const node = @import("node.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;

fn holderIndex(it: *PhpObject) i64 {
    const v = it.get("__dom_index");
    return if (v == .int) v.int else 0;
}

// php_dom_get_iterator
pub fn init(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    libxml.activate(ctx.vm);
    try it.set(ctx.allocator, "__dom_index", .{ .int = 0 });
    const i = try dom.ensure(ctx.vm, obj);
    const cur = try obj_map.getItem(ctx, i.map, 0);
    try it.set(ctx.allocator, "__dom_cur", cur);
}

fn iterRewind(_: *NativeContext, _: *PhpObject, _: *PhpObject) RuntimeError!void {}

fn iterValid(_: *NativeContext, _: *PhpObject, it: *PhpObject) RuntimeError!bool {
    return it.get("__dom_cur") != .null and it.get("__dom_cur") != .undef;
}

fn iterCurrent(_: *NativeContext, _: *PhpObject, it: *PhpObject) RuntimeError!Value {
    const v = it.get("__dom_cur");
    return if (v == .undef) .null else v;
}

// php_dom_iterator_current_key
fn iterKey(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!Value {
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return .{ .int = holderIndex(it) };
    if (map.handler.nameless) return .{ .int = holderIndex(it) };
    const cur = it.get("__dom_cur");
    if (cur != .object) return .null;
    const ci = dom.intern(cur.object);
    const curnode = dom.getNode(ci) orelse return .null;
    if (curnode.type == c.XML_ATTRIBUTE_NODE and dom.followSpecIntern(ci)) {
        const v = try dom.nodeNameAttributeOrElement(ctx, curnode, false);
        defer v.string.release();
        return .{ .string = try ctx.vm.transientBytes(v.string.bytes()) };
    }
    return .{ .string = try ctx.vm.transientBytes(dom.span(curnode.name)) };
}

// php_dom_iterator_move_forward
fn iterNext(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    libxml.activate(ctx.vm);
    const cur = it.get("__dom_cur");
    if (cur == .null or cur == .undef) return;
    try it.set(ctx.allocator, "__dom_index", .{ .int = holderIndex(it) + 1 });
    cur.object.retain();
    defer ctx.vm.releaseValue(cur);
    try it.set(ctx.allocator, "__dom_cur", .null);
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return;
    if (dom.intern(cur.object)) |ci| if (ci.hasPtr()) {
        // classic dom walks siblings for attributes and child nodes
        if (!dom.followSpecIntern(ci) and (map.handler == &obj_map.attributes or map.handler == &obj_map.child_nodes)) {
            const curnode = dom.getNode(ci).?;
            if (@as(?*c.xmlNode, curnode.next)) |n| try it.set(ctx.allocator, "__dom_cur", try dom.createObject(ctx, n, map.baseobj));
        } else {
            try it.set(ctx.allocator, "__dom_cur", try map.handler.get_item(ctx, map, holderIndex(it)));
        }
    };
}

pub const funcs = @import("../intl/php_intl.zig").ObjectIterator{
    .init = init,
    .rewind = iterRewind,
    .valid = iterValid,
    .current = iterCurrent,
    .key = iterKey,
    .next = iterNext,
    .no_rewind = true,
};
