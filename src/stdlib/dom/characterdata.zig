// php's ext/dom/characterdata.c and text.c: DOMCharacterData and DOMText
// (DOMComment and DOMCdataSection add only their constructors)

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
const DomObject = dom.DomObject;
const span = dom.span;

const int_max = std.math.maxInt(c_int);

fn longIntOvfl(n: i64) bool {
    return n > int_max or n < std.math.minInt(c_int);
}

// dom_convert_number_unsigned: false once it threw or warned
fn convertNumberUnsigned(ctx: *NativeContext, i: *DomObject, input: i64, output: *c_uint) RuntimeError!bool {
    if (input < 0) {
        try dom.throwError(ctx, .index_size, dom.strictError(i.nobj.document));
        return false;
    }
    output.* = @truncate(@as(u64, @intCast(input)));
    return true;
}

pub fn dataRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return dom.getContentValue(ctx, nodep, false);
}

pub fn dataWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const nodep = try dom.propNode(ctx, i);
    const s: []const u8 = if (newval == .string) newval.string.bytes() else "";
    const z = try dom.zstr(ctx, s);
    _ = c.xmlNodeSetContentLen(nodep, z.ptr, @intCast(@min(s.len, int_max)));
}

pub fn lengthRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    var length: i64 = 0;
    if (nodep.content != null) length = c.xmlUTF8Strlen(nodep.content);
    return .{ .int = length };
}

fn content(n: *c.xmlNode) [*c]const u8 {
    return if (n.content != null) n.content else "";
}

fn this(ctx: *NativeContext) RuntimeError!dom.NodeAndIntern {
    return dom.getThisObj(ctx);
}

pub fn substringData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const offset_input = try p.long(0, "offset");
    const count_input = try p.long(1, "count");
    const self = try this(ctx);
    const cur = content(self.node);
    const length = c.xmlUTF8Strlen(cur);
    const strict = dom.strictError(self.intern.nobj.document);
    if (longIntOvfl(offset_input) or longIntOvfl(count_input)) {
        try dom.throwError(ctx, .index_size, strict);
        return dom.false_result;
    }
    var offset: c_uint = 0;
    var count: c_uint = 0;
    if (!try convertNumberUnsigned(ctx, self.intern, offset_input, &offset) or !try convertNumberUnsigned(ctx, self.intern, count_input, &count)) return dom.false_result;
    if (offset > @as(c_uint, @bitCast(length))) {
        try dom.throwError(ctx, .index_size, strict);
        return dom.false_result;
    }
    if (count > @as(c_uint, @bitCast(length)) - offset) count = @as(c_uint, @bitCast(length)) - offset;
    const substring = c.xmlUTF8Strsub(cur, @bitCast(offset), @bitCast(count)) orelse return dom.strResult(ctx, "");
    defer c.xmlFree.?(substring);
    return dom.cstrResult(ctx, substring);
}

pub fn appendData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const arg = try dom.args(ctx, a).str(0, "data");
    const self = try this(ctx);
    const z = try dom.zstr(ctx, arg);
    _ = c.xmlTextConcat(self.node, z.ptr, @intCast(@min(arg.len, int_max)));
    return dom.true_result;
}

pub fn insertData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const offset_input = try p.long(0, "offset");
    const arg = try dom.zstr(ctx, try p.str(1, "data"));
    const self = try this(ctx);
    const cur = content(self.node);
    const length = c.xmlUTF8Strlen(cur);
    const strict = dom.strictError(self.intern.nobj.document);
    if (longIntOvfl(offset_input)) {
        try dom.throwError(ctx, .index_size, strict);
        return dom.false_result;
    }
    var offset: c_uint = 0;
    if (!try convertNumberUnsigned(ctx, self.intern, offset_input, &offset)) return dom.false_result;
    if (offset > @as(c_uint, @bitCast(length))) {
        try dom.throwError(ctx, .index_size, strict);
        return dom.false_result;
    }
    const first = c.xmlUTF8Strndup(cur, @bitCast(offset));
    const second = c.xmlUTF8Strsub(cur, @bitCast(offset), length - @as(c_int, @bitCast(offset)));
    _ = c.xmlNodeSetContent(self.node, first);
    _ = c.xmlNodeAddContent(self.node, arg.ptr);
    _ = c.xmlNodeAddContent(self.node, second);
    if (first != null) c.xmlFree.?(first);
    if (second != null) c.xmlFree.?(second);
    return dom.true_result;
}

pub fn deleteData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const offset = try p.long(0, "offset");
    const count_input = try p.long(1, "count");
    const self = try this(ctx);
    const cur = content(self.node);
    const length = c.xmlUTF8Strlen(cur);
    if (offset < 0 or longIntOvfl(offset) or longIntOvfl(count_input) or offset > length) {
        try dom.throwError(ctx, .index_size, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    var count: c_uint = 0;
    if (!try convertNumberUnsigned(ctx, self.intern, count_input, &count)) return dom.false_result;
    const off: c_int = @intCast(offset);
    var substring: [*c]c.xmlChar = if (off > 0) c.xmlUTF8Strsub(cur, 0, off) else null;
    if (count > @as(c_uint, @bitCast(length - off))) count = @bitCast(length - off);
    const second = c.xmlUTF8Strsub(cur, off + @as(c_int, @bitCast(count)), length - off);
    substring = c.xmlStrcat(substring, second);
    _ = c.xmlNodeSetContent(self.node, substring);
    if (second != null) c.xmlFree.?(second);
    if (substring != null) c.xmlFree.?(substring);
    return dom.true_result;
}

pub fn replaceData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const offset = try p.long(0, "offset");
    const count_input = try p.long(1, "count");
    const arg = try dom.zstr(ctx, try p.str(2, "data"));
    const self = try this(ctx);
    const cur = content(self.node);
    const length = c.xmlUTF8Strlen(cur);
    if (offset < 0 or longIntOvfl(offset) or longIntOvfl(count_input) or offset > length) {
        try dom.throwError(ctx, .index_size, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    var count: c_uint = 0;
    if (!try convertNumberUnsigned(ctx, self.intern, count_input, &count)) return dom.false_result;
    const off: c_int = @intCast(offset);
    var substring: [*c]c.xmlChar = if (off > 0) c.xmlUTF8Strsub(cur, 0, off) else null;
    if (count > @as(c_uint, @bitCast(length - off))) count = @bitCast(length - off);
    var second: [*c]c.xmlChar = null;
    if (off < length) second = c.xmlUTF8Strsub(cur, off + @as(c_int, @bitCast(count)), length - off);
    substring = c.xmlStrcat(substring, arg.ptr);
    substring = c.xmlStrcat(substring, second);
    _ = c.xmlNodeSetContent(self.node, substring);
    if (second != null) c.xmlFree.?(second);
    if (substring != null) c.xmlFree.?(substring);
    return dom.true_result;
}

// a DOMText, DOMComment or DOMCdataSection constructor: the node it makes
fn constructWith(ctx: *NativeContext, nodep_opt: ?*c.xmlNode) RuntimeError!NativeResult {
    const nodep = nodep_opt orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (dom.getNode(i) != null) libxml.nodeDecrementResource(&i.nobj);
    _ = libxml.incrementNodePtr(&i.nobj, nodep, &i.nobj);
    return dom.null_result;
}

pub fn textConstruct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const value: ?[:0]const u8 = if (p.has(0)) try dom.zstr(ctx, try p.str(0, "data")) else null;
    return constructWith(ctx, c.xmlNewText(if (value) |v| v.ptr else null));
}

pub fn commentConstruct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const value: ?[:0]const u8 = if (p.has(0)) try dom.zstr(ctx, try p.str(0, "data")) else null;
    return constructWith(ctx, c.xmlNewComment(if (value) |v| v.ptr else null));
}

pub fn cdataConstruct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const s = try dom.args(ctx, a).str(0, "data");
    const z = try dom.zstr(ctx, s);
    return constructWith(ctx, c.xmlNewCDataBlock(null, z.ptr, @intCast(@min(s.len, int_max))));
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
    const self = try this(ctx);
    if (offset < 0) return p.valueError(0, "offset", "must be greater than or equal to 0");
    const cur = content(self.node);
    const length = c.xmlUTF8Strlen(cur);
    if (longIntOvfl(offset) or offset > length) return dom.false_result;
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
    const self = try this(ctx);
    return dom.boolResult(c.xmlIsBlankNode(self.node) != 0);
}

pub const props = [_]dom.Prop{
    .{ .name = "data", .read = dataRead, .write = dataWrite, .type = "string", .decl = "DOMCharacterData" },
    .{ .name = "length", .read = lengthRead, .decl = "DOMCharacterData" },
    .{ .name = "previousElementSibling", .read = node.previousElementSiblingRead, .decl = "DOMCharacterData" },
    .{ .name = "nextElementSibling", .read = node.nextElementSiblingRead, .decl = "DOMCharacterData" },
} ++ node.props;

pub const text_props = [_]dom.Prop{
    .{ .name = "wholeText", .read = wholeTextRead, .decl = "DOMText" },
} ++ props;

pub const methods = [_]dom.Method{
    .{ .name = "appendData", .func = appendData },
    .{ .name = "substringData", .func = substringData },
    .{ .name = "insertData", .func = insertData },
    .{ .name = "deleteData", .func = deleteData },
    .{ .name = "replaceData", .func = replaceData },
    .{ .name = "replaceWith", .func = tree.replaceWithMethod },
    .{ .name = "remove", .func = tree.removeMethod },
    .{ .name = "before", .func = tree.beforeMethod },
    .{ .name = "after", .func = tree.afterMethod },
};

pub const text_methods = [_]dom.Method{
    .{ .name = "__construct", .func = textConstruct },
    .{ .name = "isWhitespaceInElementContent", .func = isWhitespaceInElementContent },
    .{ .name = "isElementContentWhitespace", .func = isWhitespaceInElementContent },
    .{ .name = "splitText", .func = splitText },
};
