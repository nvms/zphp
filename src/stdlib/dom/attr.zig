// php's ext/dom/attr.c: DOMAttr

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const node = @import("node.zig");

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name = try dom.zstr(ctx, try p.str(0, "name"));
    const value: ?[:0]const u8 = if (p.has(1)) try dom.zstr(ctx, try p.str(1, "value")) else null;
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, true);
        return error.RuntimeError;
    }
    const nodep = c.xmlNewProp(null, name.ptr, if (value) |v| v.ptr else null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    if (dom.getNode(i) != null) libxml.nodeDecrementResource(&i.nobj);
    _ = libxml.incrementNodePtr(&i.nobj, @ptrCast(nodep), &i.nobj);
    return dom.null_result;
}

pub fn nameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const attrp = try dom.propNode(ctx, i);
    if (dom.followSpecIntern(i)) return dom.nodeNameAttributeOrElement(ctx, attrp, false);
    return dom.ownedString(ctx, dom.span(attrp.name));
}

pub fn specifiedRead(_: *NativeContext, _: *DomObject) RuntimeError!Value {
    return .{ .bool = true };
}

// dom_attr_value_will_change
pub fn valueWillChange(i: *DomObject, attrp: *c.xmlAttr) void {
    if (attrp.atype == c.XML_ATTRIBUTE_ID) {
        _ = c.xmlRemoveID(attrp.doc, attrp);
        attrp.atype = c.XML_ATTRIBUTE_ID;
    }
    dom.markIdsModified(i.nobj.document);
}

pub fn valueRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const attrp = try dom.propNode(ctx, i);
    return dom.getContentValue(ctx, attrp, false);
}

pub fn valueWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const attrp = try dom.propNode(ctx, i);
    valueWillChange(i, @ptrCast(attrp));
    const s: []const u8 = if (newval == .string) newval.string.bytes() else "";
    dom.removeAllChildren(attrp);
    const z = try dom.zstr(ctx, s);
    if (dom.followSpecIntern(i)) {
        _ = c.xmlAddChild(attrp, c.xmlNewDocTextLen(attrp.doc, z.ptr, @intCast(@min(s.len, std.math.maxInt(c_int)))));
        return;
    }
    _ = c.xmlNodeSetContentLen(attrp, z.ptr, @intCast(@min(s.len, std.math.maxInt(c_int))));
}

pub fn ownerElementRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return dom.createNullableObject(ctx, nodep.parent, i);
}

pub fn schemaTypeInfoRead(_: *NativeContext, _: *DomObject) RuntimeError!Value {
    return .null;
}

pub fn isId(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const self = try dom.getThisObj(ctx);
    const attrp: *c.xmlAttr = @ptrCast(self.node);
    return dom.boolResult(attrp.atype == c.XML_ATTRIBUTE_ID);
}

pub const props = [_]dom.Prop{
    .{ .name = "name", .read = nameRead, .decl = "DOMAttr" },
    .{ .name = "specified", .read = specifiedRead, .decl = "DOMAttr" },
    .{ .name = "value", .read = valueRead, .write = valueWrite, .type = "string", .decl = "DOMAttr" },
    .{ .name = "ownerElement", .read = ownerElementRead, .decl = "DOMAttr" },
    .{ .name = "schemaTypeInfo", .read = schemaTypeInfoRead, .decl = "DOMAttr" },
} ++ node.props;

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
    .{ .name = "isId", .func = isId },
};
