// php's ext/dom/text.c: DOMText
const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const node = @import("node.zig");
const characterdata = @import("characterdata.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const value: ?[:0]const u8 = if (p.has(0)) try dom.zstr(ctx, try p.str(0, "data")) else null;
    return characterdata.constructWith(ctx, c.xmlNewText(if (value) |v| v.ptr else null));
}

pub fn wholeTextRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    var n = try dom.propNode(ctx, i);
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    defer buf.deinit(ctx.allocator);
    while (@as(?*c.xmlNode, n.prev)) |prev| {
        if (prev.type != c.XML_TEXT_NODE and prev.type != c.XML_CDATA_SECTION_NODE) break;
        n = prev;
    }
    var cur: ?*c.xmlNode = n;
    while (cur) |x| {
        if (x.type != c.XML_TEXT_NODE and x.type != c.XML_CDATA_SECTION_NODE) break;
        if (x.content != null) try buf.appendSlice(ctx.allocator, span(x.content));
        cur = x.next;
    }
    return dom.ownedString(ctx, buf.items);
}

pub fn splitText(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const offset = try p.long(0, "offset");
    const self = try characterdata.this(ctx);
    if (offset < 0) return p.valueError(0, "offset", "must be greater than or equal to 0");
    const cur = characterdata.content(self.node);
    const length = c.xmlUTF8Strlen(cur);
    if (characterdata.longIntOvfl(offset) or offset > length) {
        if (dom.followSpecIntern(self.intern)) try dom.throwError(ctx, .index_size, true);
        return dom.false_result;
    }
    const off: c_int = @intCast(offset);
    const first = c.xmlUTF8Strndup(cur, off);
    const second = c.xmlUTF8Strsub(cur, off, length - off);
    _ = c.xmlNodeSetContent(self.node, null);
    self.node.content = first;
    const nnode = c.xmlNewDocText(self.node.doc, null) orelse {
        if (second != null) c.xmlFree.?(second);
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    nnode.*.content = second;
    if (self.node.parent != null) {
        // added as an element so libxml doesn't merge the two text nodes
        nnode.*.type = c.XML_ELEMENT_NODE;
        _ = c.xmlAddNextSibling(self.node, nnode);
        nnode.*.type = c.XML_TEXT_NODE;
    }
    return dom.retObj(ctx, nnode, self.intern);
}

pub fn isWhitespaceInElementContent(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const self = try characterdata.this(ctx);
    return dom.boolResult(c.xmlIsBlankNode(self.node) != 0);
}

pub const props = [_]dom.Prop{
    .{ .name = "wholeText", .read = wholeTextRead, .decl = "DOMText" },
} ++ characterdata.props;

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
    .{ .name = "isWhitespaceInElementContent", .func = isWhitespaceInElementContent },
    .{ .name = "isElementContentWhitespace", .func = isWhitespaceInElementContent },
    .{ .name = "splitText", .func = splitText },
};
