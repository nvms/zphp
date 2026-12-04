// php's ext/dom/nodelist.c, namednodemap.c and dom_iterators.c:
// DOMNodeList and DOMNamedNodeMap with their dimension handlers and the
// live iterator foreach and getIterator() share

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const node = @import("node.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

fn mapIntern(ctx: *NativeContext) RuntimeError!*DomObject {
    libxml.activate(ctx.vm);
    return dom.ensure(ctx.vm, dom.thisObject(ctx).?);
}

pub fn nodelistLengthRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return .{ .int = obj_map.nodelistLength(ctx.vm, i) };
}

pub fn namednodemapLengthRead(_: *NativeContext, i: *DomObject) RuntimeError!Value {
    return .{ .int = obj_map.namednodemapLength(i) };
}

pub fn nodelistCount(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const i = try mapIntern(ctx);
    return dom.longResult(obj_map.nodelistLength(ctx.vm, i));
}

pub fn nodelistItem(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const index = try dom.args(ctx, a).long(0, "index");
    const i = try mapIntern(ctx);
    return result(try obj_map.getItem(ctx, i.map, index));
}

fn result(v: Value) NativeResult {
    return NativeResult.borrowed(v);
}

pub fn getIterator(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const obj = dom.thisObject(ctx).?;
    // zend_create_internal_iterator_zval: php_dom_get_iterator, held by an
    // InternalIterator
    const it = try @import("../spl_fixedarray.zig").internalIterator(ctx, obj);
    try iterInit(ctx, obj, it);
    return NativeResult.borrowed(.{ .object = it });
}

pub fn namedItem(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const named = try dom.args(ctx, a).str(0, "qualifiedName");
    const i = try mapIntern(ctx);
    const map = i.map orelse return dom.null_result;
    return result(try obj_map.getNsNamedItem(ctx, map, named, null));
}

pub fn namedItemByIndex(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const index = try p.long(0, "index");
    if (index < 0 or index > std.math.maxInt(c_int)) {
        return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($index) must be between 0 and {d}", .{ dom.label(ctx), std.math.maxInt(c_int) });
    }
    const i = try mapIntern(ctx);
    const map = i.map orelse return dom.null_result;
    return result(try map.handler.get_item(ctx, map, index));
}

pub fn namedItemNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const named = try p.str(1, "localName");
    const i = try mapIntern(ctx);
    const map = i.map orelse return dom.null_result;
    return result(try obj_map.getNsNamedItem(ctx, map, named, uri));
}

pub fn namedCount(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const i = try mapIntern(ctx);
    return dom.longResult(obj_map.namednodemapLength(i));
}

// dom_nodemap_or_nodelist_process_offset_as_named: true for a name
fn offsetAsNamed(_: *NativeContext, offset: Value, lval: *i64) RuntimeError!bool {
    switch (offset) {
        .string => |s| {
            // is_numeric_string with errors allowed: a leading number will do
            if (!hasNumericPrefix(s.bytes())) return true;
            lval.* = Value.toInt(offset);
            return false;
        },
        else => {
            lval.* = Value.toInt(offset);
            return false;
        },
    }
}

fn hasNumericPrefix(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n' or s[i] == '\r' or s[i] == 0x0b or s[i] == 0x0c)) i += 1;
    if (i < s.len and (s[i] == '-' or s[i] == '+')) i += 1;
    if (i < s.len and std.ascii.isDigit(s[i])) return true;
    return i + 1 < s.len and s[i] == '.' and std.ascii.isDigit(s[i + 1]);
}

// dom_nodelist_read_dimension
pub fn nodelistReadDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, _: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot access {s} without offset", .{obj.class_name});
    var lval: i64 = 0;
    if (try offsetAsNamed(ctx, offset, &lval)) return .null;
    const i = try dom.ensure(ctx.vm, obj);
    return try obj_map.getItem(ctx, i.map, lval);
}

pub fn nodelistHasDimension(ctx: *NativeContext, obj: *PhpObject, member: Value, _: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    var offset: i64 = 0;
    if (try offsetAsNamed(ctx, member, &offset)) return false;
    const i = try dom.ensure(ctx.vm, obj);
    return offset >= 0 and offset < obj_map.nodelistLength(ctx.vm, i);
}

// dom_nodemap_read_dimension
pub fn nodemapReadDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, _: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot access {s} without offset", .{obj.class_name});
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return .null;
    var lval: i64 = 0;
    if (try offsetAsNamed(ctx, offset, &lval)) return try obj_map.getNsNamedItem(ctx, map, offset.string.bytes(), null);
    if (lval < 0 or lval > std.math.maxInt(c_int)) {
        return dom.throwFmt(ctx, "ValueError", "must be between 0 and {d}", .{std.math.maxInt(c_int)});
    }
    return try map.handler.get_item(ctx, map, lval);
}

pub fn nodemapHasDimension(ctx: *NativeContext, obj: *PhpObject, member: Value, _: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return false;
    var offset: i64 = 0;
    if (try offsetAsNamed(ctx, member, &offset)) return try map.handler.has_ns_named_item(ctx, map, member.string.bytes(), null);
    return offset >= 0 and offset < obj_map.namednodemapLength(i);
}

// ---------------------------------------------------------------- the iterator (dom_iterators.c)

fn holderIndex(it: *PhpObject) i64 {
    const v = it.get("__dom_index");
    return if (v == .int) v.int else 0;
}

// php_dom_get_iterator
fn iterInit(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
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
    const curnode = dom.getNode(dom.intern(cur.object)) orelse return .null;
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
        if (map.handler == &obj_map.attributes or map.handler == &obj_map.child_nodes) {
            const curnode = dom.getNode(ci).?;
            if (@as(?*c.xmlNode, curnode.next)) |n| try it.set(ctx.allocator, "__dom_cur", try dom.createObject(ctx, n, map.baseobj));
        } else {
            try it.set(ctx.allocator, "__dom_cur", try map.handler.get_item(ctx, map, holderIndex(it)));
        }
    };
}

pub const funcs = @import("../intl/php_intl.zig").ObjectIterator{
    .init = iterInit,
    .rewind = iterRewind,
    .valid = iterValid,
    .current = iterCurrent,
    .key = iterKey,
    .next = iterNext,
    .no_rewind = true,
};

pub const nodelist_props = [_]dom.Prop{
    .{ .name = "length", .read = nodelistLengthRead, .decl = "DOMNodeList" },
};

pub const namednodemap_props = [_]dom.Prop{
    .{ .name = "length", .read = namednodemapLengthRead, .decl = "DOMNamedNodeMap" },
};

pub const nodelist_methods = [_]dom.Method{
    .{ .name = "count", .func = nodelistCount },
    .{ .name = "getIterator", .func = getIterator },
    .{ .name = "item", .func = nodelistItem },
};

pub const namednodemap_methods = [_]dom.Method{
    .{ .name = "getNamedItem", .func = namedItem },
    .{ .name = "getNamedItemNS", .func = namedItemNS },
    .{ .name = "item", .func = namedItemByIndex },
    .{ .name = "count", .func = namedCount },
    .{ .name = "getIterator", .func = getIterator },
};
