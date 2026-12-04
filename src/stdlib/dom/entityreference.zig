// php's ext/dom/entityreference.c: DOMEntityReference, whose children are
// its entity's declaration, looked up again on every read

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const node = @import("node.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "name"));
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, true);
        return error.RuntimeError;
    }
    const n = c.xmlNewReference(null, name.ptr) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (dom.getNode(i) != null) libxml.nodeDecrementResource(&i.nobj);
    _ = libxml.incrementNodePtr(&i.nobj, n, &i.nobj);
    return dom.null_result;
}

// dom_entity_reference_fetch_and_sync_declaration
pub fn fetchAndSyncDeclaration(reference: *c.xmlNode) ?*c.xmlEntity {
    const entity = c.xmlGetDocEntity(reference.doc, reference.name);
    reference.children = @ptrCast(entity);
    reference.last = @ptrCast(entity);
    reference.content = if (entity) |e| e.*.content else null;
    return entity;
}

pub fn childRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    const entity = fetchAndSyncDeclaration(nodep);
    return dom.createNullableObject(ctx, @ptrCast(entity), i);
}

pub fn textContentRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    _ = fetchAndSyncDeclaration(nodep);
    return node.textContentRead(ctx, i);
}

pub fn childNodesRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    _ = fetchAndSyncDeclaration(nodep);
    return node.childNodesRead(ctx, i);
}

// the node table with four handlers replaced in place
pub const props = blk: {
    var t = node.props;
    for (&t) |*p| {
        if (std.mem.eql(u8, p.name, "firstChild") or std.mem.eql(u8, p.name, "lastChild")) {
            p.* = .{ .name = p.name, .read = childRead, .decl = "DOMNode" };
        } else if (std.mem.eql(u8, p.name, "textContent")) {
            p.* = .{ .name = p.name, .read = textContentRead, .decl = "DOMNode", .readonly = true };
        } else if (std.mem.eql(u8, p.name, "childNodes")) {
            p.* = .{ .name = p.name, .read = childNodesRead, .decl = "DOMNode" };
        }
    }
    break :blk t;
};

pub fn modernChildNodesRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    _ = fetchAndSyncDeclaration(nodep);
    return node.modernChildNodesRead(ctx, i);
}

pub const modern_props = dom.overwriteProps(&node.modern_props, &.{
    .{ .name = "firstChild", .read = childRead, .decl = "Dom\\Node" },
    .{ .name = "lastChild", .read = childRead, .decl = "Dom\\Node" },
    .{ .name = "textContent", .read = textContentRead, .decl = "Dom\\Node", .type = "?string", .readonly = true },
    .{ .name = "childNodes", .read = modernChildNodesRead, .decl = "Dom\\Node" },
});

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
};
