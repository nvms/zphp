// php's ext/dom/html_collection.c: Dom\HTMLCollection's namedItem() and
// its dimension handlers

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const nodelist = @import("nodelist.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

const NamedItem = struct { context_intern: ?*DomObject = null, node: ?*c.xmlNode = null };

// https://dom.spec.whatwg.org/#dom-htmlcollection-nameditem-key
fn namedItem(key: []const u8, intern: *DomObject) NamedItem {
    if (key.len == 0) return .{};
    const objmap = intern.map orelse return .{};
    const basep = dom.getNode(objmap.baseobj) orelse return .{};
    if (basep.children == null) return .{};
    const iter_fn = objmap.handler.collection_named_item_iter orelse return .{};
    // php compares a C string
    return scan(std.mem.sliceTo(key, 0), objmap, basep, iter_fn);
}

fn scan(key: []const u8, objmap: *obj_map.NNodeMap, basep: *c.xmlNode, iter_fn: *const fn (*obj_map.NNodeMap, *obj_map.CollectionIter) void) NamedItem {
    var iter: obj_map.CollectionIter = .{ .basep = basep };
    while (true) {
        iter_fn(objmap, &iter);
        const cand = iter.candidate orelse break;
        // an id that is key, or, in the html namespace, a name that is key
        if (c.xmlHasNsProp(cand, "id", null)) |attr| if (dom.compareValue(attr, key)) {
            return .{ .context_intern = objmap.baseobj, .node = cand };
        };
        if (dom.nsc.isFast(cand, dom.nsc.html_token)) {
            if (c.xmlHasNsProp(cand, "name", null)) |attr| if (dom.compareValue(attr, key)) {
                return .{ .context_intern = objmap.baseobj, .node = cand };
            };
        }
    }
    return .{};
}

fn namedItemValue(ctx: *NativeContext, key: []const u8, intern: *DomObject) RuntimeError!Value {
    const item = namedItem(key, intern);
    const n = item.node orelse return .null;
    return dom.createObject(ctx, n, item.context_intern);
}

pub fn namedItemMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const key = try dom.args(ctx, a).str(0, "key");
    const i = try nodelist.mapIntern(ctx);
    return NativeResult.borrowed(try namedItemValue(ctx, key, i));
}

pub fn readDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, quiet: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot append to {s}", .{obj.class_name});
    const index = try nodelist.modernGetIndex(ctx, offset);
    const i = try dom.ensure(ctx.vm, obj);
    return switch (index) {
        .illegal => dom.illegalContainerOffset(ctx, obj.class_name, offset, quiet),
        .string => |s| try namedItemValue(ctx, s, i),
        .long => |n| try obj_map.getItem(ctx, i.map, n),
    };
}

pub fn hasDimension(ctx: *NativeContext, obj: *PhpObject, member: Value, _: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    const index = try nodelist.modernGetIndex(ctx, member);
    const i = try dom.ensure(ctx.vm, obj);
    return switch (index) {
        .illegal => dom.illegalContainerOffset(ctx, obj.class_name, member, true),
        .string => |s| namedItem(s, i).node != null,
        .long => |n| n >= 0 and n < obj_map.nodelistLength(ctx.vm, i),
    };
}

pub const methods = [_]dom.Method{
    .{ .name = "item", .func = nodelist.item },
    .{ .name = "namedItem", .func = namedItemMethod },
    .{ .name = "count", .func = nodelist.count },
    .{ .name = "getIterator", .func = nodelist.getIterator },
};
