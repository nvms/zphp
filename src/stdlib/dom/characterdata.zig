// php's ext/dom/characterdata.c: DOMCharacterData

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

pub const int_max = std.math.maxInt(c_int);

// ZEND_LONG_INT_OVFL: only the top end, negative longs wrap modulo 2^32 in
// the modern dom
pub fn longIntOvfl(n: i64) bool {
    return n > int_max;
}

// dom_convert_number_unsigned: false once it threw or warned
fn convertNumberUnsigned(ctx: *NativeContext, i: *DomObject, input: i64, output: *c_uint) RuntimeError!bool {
    if (input < 0) {
        if (dom.followSpecIntern(i)) {
            output.* = @truncate(@as(u64, @bitCast(input)));
            return true;
        }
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

pub fn content(n: *c.xmlNode) [*c]const u8 {
    return if (n.content != null) n.content else "";
}

pub fn this(ctx: *NativeContext) RuntimeError!dom.NodeAndIntern {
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

// the modern methods return nothing where the classic ones return true
fn voidResult(r: NativeResult) NativeResult {
    if (r.value == .bool and r.value.bool) return dom.null_result;
    return r;
}

pub fn modernAppendData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return voidResult(try appendData(ctx, a));
}

pub fn modernInsertData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return voidResult(try insertData(ctx, a));
}

pub fn modernDeleteData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return voidResult(try deleteData(ctx, a));
}

pub fn modernReplaceData(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return voidResult(try replaceData(ctx, a));
}

// a DOMText, DOMComment or DOMCdataSection constructor: the node it makes
// becomes the object's
pub fn constructWith(ctx: *NativeContext, nodep_opt: ?*c.xmlNode) RuntimeError!NativeResult {
    const nodep = nodep_opt orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (dom.getNode(i) != null) libxml.nodeDecrementResource(&i.nobj);
    _ = libxml.incrementNodePtr(&i.nobj, nodep, &i.nobj);
    return dom.null_result;
}

pub const props = [_]dom.Prop{
    .{ .name = "data", .read = dataRead, .write = dataWrite, .type = "string", .decl = "DOMCharacterData" },
    .{ .name = "length", .read = lengthRead, .decl = "DOMCharacterData" },
    .{ .name = "previousElementSibling", .read = node.previousElementSiblingRead, .decl = "DOMCharacterData" },
    .{ .name = "nextElementSibling", .read = node.nextElementSiblingRead, .decl = "DOMCharacterData" },
} ++ node.props;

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
