// php's ext/dom/namednodemap.c: DOMNamedNodeMap and its dimension handlers

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const node = @import("node.zig");
const nodelist = @import("nodelist.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

pub fn lengthRead(_: *NativeContext, i: *DomObject) RuntimeError!Value {
    return .{ .int = obj_map.namednodemapLength(i) };
}

pub fn getNamedItem(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const named = try dom.args(ctx, a).str(0, "qualifiedName");
    const i = try nodelist.mapIntern(ctx);
    const map = i.map orelse return dom.null_result;
    return nodelist.result(try obj_map.getNsNamedItem(ctx, map, named, null));
}

pub fn item(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const index = try p.long(0, "index");
    if (index < 0 or index > std.math.maxInt(c_int)) {
        return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($index) must be between 0 and {d}", .{ dom.label(ctx), std.math.maxInt(c_int) });
    }
    const i = try nodelist.mapIntern(ctx);
    const map = i.map orelse return dom.null_result;
    return nodelist.result(try map.handler.get_item(ctx, map, index));
}

pub fn getNamedItemNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    var uri = try p.strOrNull(0, "namespace");
    const named = try p.str(1, "localName");
    const i = try nodelist.mapIntern(ctx);
    const map = i.map orelse return dom.null_result;
    if (uri != null and uri.?.len == 0 and map.baseobj != null and dom.followSpecIntern(map.baseobj)) uri = null;
    return nodelist.result(try obj_map.getNsNamedItem(ctx, map, named, uri));
}

pub fn count(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const i = try nodelist.mapIntern(ctx);
    return dom.longResult(obj_map.namednodemapLength(i));
}

// dom_nodemap_read_dimension
pub fn readDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, _: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot access {s} without offset", .{obj.class_name});
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return .null;
    var lval: i64 = 0;
    if (try dom.nodemapOrNodelistProcessOffsetAsNamed(offset, &lval)) return try obj_map.getNsNamedItem(ctx, map, offset.string.bytes(), null);
    if (lval < 0 or lval > std.math.maxInt(c_int)) {
        return dom.throwFmt(ctx, "ValueError", "must be between 0 and {d}", .{std.math.maxInt(c_int)});
    }
    return try map.handler.get_item(ctx, map, lval);
}

pub fn hasDimension(ctx: *NativeContext, obj: *PhpObject, member: Value, _: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return false;
    var offset: i64 = 0;
    if (try dom.nodemapOrNodelistProcessOffsetAsNamed(member, &offset)) return try map.handler.has_ns_named_item(ctx, map, member.string.bytes(), null);
    return offset >= 0 and offset < obj_map.namednodemapLength(i);
}

// dom_modern_nodemap_read_dimension
pub fn modernReadDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, quiet: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot append to {s}", .{obj.class_name});
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return .null;
    return switch (offset) {
        .string => |s| blk: {
            const key = dom.PhpArray.normalizeKey(.{ .string = s });
            if (key == .int) break :blk try map.handler.get_item(ctx, map, key.int);
            break :blk try obj_map.getNsNamedItem(ctx, map, s.bytes(), null);
        },
        .int => |n| try map.handler.get_item(ctx, map, n),
        .float => |f| try map.handler.get_item(ctx, map, try @import("../intl/php_intl.zig").dvalToLvalSafe(ctx, f)),
        else => dom.illegalContainerOffset(ctx, obj.class_name, offset, quiet),
    };
}

pub fn modernHasDimension(ctx: *NativeContext, obj: *PhpObject, member: Value, _: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    const i = try dom.ensure(ctx.vm, obj);
    const map = i.map orelse return false;
    const offset: i64 = switch (member) {
        .string => |s| blk: {
            const key = dom.PhpArray.normalizeKey(.{ .string = s });
            if (key == .int) break :blk key.int;
            return try map.handler.has_ns_named_item(ctx, map, s.bytes(), null);
        },
        .int => |n| n,
        .float => |f| try @import("../intl/php_intl.zig").dvalToLvalSafe(ctx, f),
        else => return dom.illegalContainerOffset(ctx, obj.class_name, member, true),
    };
    return offset >= 0 and offset < obj_map.namednodemapLength(i);
}

pub const props = [_]dom.Prop{
    .{ .name = "length", .read = lengthRead, .decl = "DOMNamedNodeMap" },
};

pub const methods = [_]dom.Method{
    .{ .name = "getNamedItem", .func = getNamedItem },
    .{ .name = "getNamedItemNS", .func = getNamedItemNS },
    .{ .name = "item", .func = item },
    .{ .name = "count", .func = count },
    .{ .name = "getIterator", .func = nodelist.getIterator },
};
