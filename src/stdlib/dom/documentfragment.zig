// php's ext/dom/documentfragment.c: DOMDocumentFragment

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const node = @import("node.zig");
const tree = @import("parentnode/tree.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const nodep = c.xmlNewDocFragment(null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (dom.getNode(i) != null) libxml.nodeDecrementResource(&i.nobj);
    _ = libxml.incrementNodePtr(&i.nobj, nodep, &i.nobj);
    return dom.null_result;
}

pub fn appendXML(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const data = try dom.args(ctx, a).str(0, "data");
    const self = try dom.getThisObj(ctx);
    if (dom.nodeIsReadOnly(self.node)) {
        try dom.throwError(ctx, .no_modification_allowed, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    const z = try dom.zstr(ctx, data);
    var lst: [*c]c.xmlNode = null;
    const saved = libxml.sanitizeGlobals();
    const err = c.xmlParseBalancedChunkMemory(self.node.doc, null, null, 0, z.ptr, &lst);
    libxml.restoreGlobals(saved);
    try dom.checkDeferred(ctx);
    if (err != 0) return dom.false_result;
    _ = c.xmlAddChildList(self.node, lst);
    return dom.true_result;
}

pub const props = [_]dom.Prop{
    .{ .name = "firstElementChild", .read = tree.firstElementChildRead, .decl = "DOMDocumentFragment" },
    .{ .name = "lastElementChild", .read = tree.lastElementChildRead, .decl = "DOMDocumentFragment" },
    .{ .name = "childElementCount", .read = tree.childElementCountRead, .decl = "DOMDocumentFragment" },
} ++ node.props;

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
    .{ .name = "appendXML", .func = appendXML },
    .{ .name = "append", .func = tree.appendMethod },
    .{ .name = "prepend", .func = tree.prependMethod },
    .{ .name = "replaceChildren", .func = tree.replaceChildrenMethod },
};
