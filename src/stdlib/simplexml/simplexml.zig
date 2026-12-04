// php's ext/simplexml/simplexml.c: SimpleXMLElement and SimpleXMLIterator
// over the libxml node objects ext/libxml shares with dom (php_sxe_object's
// php_libxml_node_object head). the object handlers php installs are the
// class's hidden natives: "__prop_*" (native_object_props) for the property
// handlers, and the native_*_dimension, native_cast, native_binop,
// native_properties and native_clone hooks for the rest

const std = @import("std");
const libxml = @import("../libxml/libxml.zig");
const c = libxml.c;
const vm_mod = @import("../../runtime/vm.zig");
const value_mod = @import("../../runtime/value.zig");
const object_properties = @import("../../runtime/object_properties.zig");
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Args = @import("../string_ports.zig").Args;
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const RuntimeError = vm_mod.RuntimeError;
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;

const allocator = std.heap.c_allocator;
const E_WARNING = libxml.E_WARNING;
const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;

pub const class_element = "SimpleXMLElement";
pub const class_iterator = "SimpleXMLIterator";

// SXE_ITER
pub const Iter = enum(u8) { none = 0, element = 1, child = 2, attrlist = 3 };

const AccessMode = enum { elements, attribs };

// php_sxe_object
pub const SxeObject = struct {
    nobj: libxml.NodeObject = .{},
    xpath: ?*c.xmlXPathContext = null,
    iter: struct {
        name: ?[:0]u8 = null,
        nsprefix: ?[:0]u8 = null,
        isprefix: bool = false,
        type: Iter = .none,
        // the element the iteration is on, held
        data: ?*PhpObject = null,
    } = .{},

    fn document(self: *const SxeObject) ?*libxml.RefObj {
        return self.nobj.document;
    }

    fn docPtr(self: *const SxeObject) ?*c.xmlDoc {
        const d = self.nobj.document orelse return null;
        return d.ptr;
    }
};

fn fetch(obj: *const PhpObject) ?*SxeObject {
    return obj.native.get(SxeObject, .simplexml);
}

// php makes the state with the object (sxe_object_new); here it comes on
// first use, which an object `new` made without the constructor reaches
fn ensure(obj: *PhpObject) RuntimeError!*SxeObject {
    if (fetch(obj)) |s| return s;
    const s = allocator.create(SxeObject) catch return error.OutOfMemory;
    s.* = .{};
    s.nobj.obj = obj;
    obj.native = .{ .kind = .simplexml, .ptr = @intFromPtr(s) };
    return s;
}

fn nodeOf(sxe: *const SxeObject) ?*c.xmlNode {
    const p = sxe.nobj.node orelse return null;
    return p.node;
}

inline fn nn(p: anytype) ?*c.xmlNode {
    return @ptrCast(p);
}

fn span(p: [*c]const u8) []const u8 {
    return libxml.span(p);
}

fn strEq(a: [*c]const u8, b: ?[:0]const u8) bool {
    return c.xmlStrEqual(a, if (b) |s| s.ptr else null) != 0;
}

fn thisObject(ctx: *NativeContext) ?*PhpObject {
    if (ctx.vm.frame_count == 0) return null;
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    return if (v == .object) v.object else null;
}

fn thisSxe(ctx: *NativeContext) RuntimeError!*SxeObject {
    const obj = thisObject(ctx) orelse return error.RuntimeError;
    return ensure(obj);
}

fn label(ctx: *NativeContext) []const u8 {
    return libxml.activeFunction(ctx.vm);
}

fn args(ctx: *NativeContext, a: []const Value) Args {
    return Args.init(ctx, label(ctx), a);
}

fn throwFmt(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, a: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, a);
    defer ctx.allocator.free(msg);
    try throwErr(ctx, class, msg);
}

// zend_throw_error with an exception already thrown: the new one takes the
// old as its previous
fn throwErr(ctx: *NativeContext, class: []const u8, msg: []const u8) RuntimeError!void {
    const held = ctx.vm.takePending();
    try ctx.vm.setPendingException(class, msg);
    if (held) |h| {
        if (h == .object) if (ctx.vm.pending_exception) |now| if (now == .object) {
            _ = ctx.vm.chainPrevious(now.object, h.object) catch {};
        };
        ctx.vm.stackRelease(h);
    }
}

fn warn(ctx: *NativeContext, comptime fmt: []const u8, a: anytype) RuntimeError!void {
    return libxml.docref(ctx.vm, E_WARNING, fmt, a);
}

fn zstr(ctx: *NativeContext, bytes: []const u8) RuntimeError![:0]const u8 {
    return ctx.vm.transientZ(bytes);
}

fn dupName(bytes: []const u8) RuntimeError![:0]u8 {
    return allocator.dupeSentinel(u8, bytes, 0) catch error.OutOfMemory;
}

fn ownedString(ctx: *NativeContext, bytes: []const u8) RuntimeError!Value {
    return .{ .string = Value.String.create(ctx.allocator, bytes) catch return error.OutOfMemory };
}

// GET_NODE: the object's node, or null with php's Error thrown (the caller
// goes on, as php's macro does)
fn getNode(ctx: *NativeContext, sxe: *const SxeObject) RuntimeError!?*c.xmlNode {
    if (nodeOf(sxe)) |n| return n;
    if (ctx.vm.pending_exception == null) try throwErr(ctx, "Error", "SimpleXMLElement is not properly initialized");
    return null;
}

// sxe_unlink_node: only nodes no object uses are freed
fn unlinkNode(node: *c.xmlNode) void {
    c.xmlUnlinkNode(node);
    if (node._private == null) libxml.nodeFreeResource(node);
}

// php_sxe_object_new and node_as_zval: an object of sxe's class on node
fn nodeAsZval(ctx: *NativeContext, obj: *PhpObject, node: *c.xmlNode, itertype: Iter, name: ?[]const u8, nsprefix: ?[]const u8, isprefix: bool) RuntimeError!Value {
    const sxe = try ensure(obj);
    const sub_obj = try ctx.createObject(obj.class_name);
    const sub = try ensure(sub_obj);
    sub.nobj.document = sxe.nobj.document;
    if (sub.nobj.document) |d| d.refcount += 1;
    sub.iter.type = itertype;
    if (name) |n| sub.iter.name = try dupName(n);
    if (nsprefix) |p| if (p.len > 0) {
        sub.iter.nsprefix = try dupName(p);
        sub.iter.isprefix = isprefix;
    };
    _ = libxml.incrementNodePtr(&sub.nobj, node, null);
    return .{ .object = sub_obj };
}

fn prefixOf(sxe: *const SxeObject) ?[]const u8 {
    return if (sxe.iter.nsprefix) |p| p else null;
}

// php_sxe_get_first_node_non_destructive
fn firstNode(ctx: *NativeContext, sxe: *SxeObject, node: ?*c.xmlNode) RuntimeError!?*c.xmlNode {
    if (sxe.iter.type != .none) return resetIteratorNoClear(ctx, sxe, false);
    return node;
}

// match_ns
fn matchNs(node: *const c.xmlNode, name: ?[:0]const u8, prefix: bool) bool {
    if (name == null and (node.ns == null or node.ns.*.prefix == null)) return true;
    if (node.ns != null and c.xmlStrEqual(if (prefix) node.ns.*.prefix else node.ns.*.href, if (name) |n| n.ptr else null) != 0) return true;
    return false;
}

// sxe_get_element_by_offset
fn elementByOffset(sxe: *const SxeObject, offset: i64, node_in: ?*c.xmlNode, cnt: ?*i64) ?*c.xmlNode {
    var nodendx: i64 = 0;
    if (sxe.iter.type == .none) {
        if (offset == 0) {
            if (cnt) |p| p.* = 0;
            return node_in;
        }
        return null;
    }
    var node = node_in;
    while (node) |n| {
        if (!(offset < 0 or nodendx <= offset)) break;
        if (n.type == c.XML_ELEMENT_NODE and matchNs(n, sxe.iter.nsprefix, sxe.iter.isprefix)) {
            if (sxe.iter.type == .child or (sxe.iter.type == .element and strEq(n.name, sxe.iter.name))) {
                if (nodendx == offset) break;
                nodendx += 1;
            }
        }
        node = nn(n.next);
    }
    if (cnt) |p| p.* = nodendx;
    return node;
}

// sxe_find_element_by_name
fn findElementByName(sxe: *const SxeObject, node_in: ?*c.xmlNode, name: [:0]const u8) ?*c.xmlNode {
    var node = node_in;
    while (node) |n| : (node = nn(n.next)) {
        if (n.type == c.XML_ELEMENT_NODE and matchNs(n, sxe.iter.nsprefix, sxe.iter.isprefix)) {
            if (c.xmlStrEqual(n.name, name.ptr) != 0) return n;
        }
    }
    return null;
}

// sxe_get_element_by_name
fn elementByName(ctx: *NativeContext, sxe: *SxeObject, node_in: ?*c.xmlNode, name: [:0]const u8) RuntimeError!?*c.xmlNode {
    var node = node_in;
    var orgnode = node_in;
    if (sxe.iter.type != .attrlist) {
        const orgtype = sxe.iter.type;
        if (sxe.iter.type == .none) sxe.iter.type = .child;
        node = try firstNode(ctx, sxe, node);
        sxe.iter.type = orgtype;
    }
    if (sxe.iter.type == .element) {
        orgnode = findElementByName(sxe, node, sxe.iter.name.?) orelse return null;
        node = nn(orgnode.?.children);
    }
    while (node) |n| : (node = nn(n.next)) {
        if (n.type == c.XML_ELEMENT_NODE and matchNs(n, sxe.iter.nsprefix, sxe.iter.isprefix)) {
            if (c.xmlStrEqual(n.name, name.ptr) != 0) return orgnode;
        }
    }
    return null;
}

// a member as the handlers take it: an int offset, or a name
const Member = union(enum) { none, long: i64, name: [:0]const u8 };

// zval_try_get_string for a member that isn't an int (or a string)
fn memberName(ctx: *NativeContext, v: Value) RuntimeError![:0]const u8 {
    const s = try ctx.vm.valueToString(v);
    return zstr(ctx, s);
}

// ---------------------------------------------------------------- read

// sxe_prop_dim_read
fn propDimRead(ctx: *NativeContext, obj: *PhpObject, member_in: ?Value, access_in: AccessMode, fetch_type: vm_mod.PropFetch) RuntimeError!Value {
    const sxe = try ensure(obj);
    var access = access_in;
    var member: Member = .none;
    if (member_in) |m| {
        if (m == .int) {
            if (sxe.iter.type != .attrlist) access = .elements;
            member = .{ .long = m.int };
        } else {
            member = .{ .name = try memberName(ctx, m) };
        }
    } else {
        if (sxe.iter.type == .attrlist) {
            // $sxe[]->foo = $value
            try throwErr(ctx, "Error", "Cannot create unnamed attribute");
            return .null;
        }
        access = .elements;
    }

    var node = try getNode(ctx, sxe);
    var attr: ?*c.xmlAttr = null;
    var testname = false;
    if (sxe.iter.type == .attrlist) {
        access = .attribs;
        node = try firstNode(ctx, sxe, node);
        attr = @ptrCast(node);
        testname = sxe.iter.name != null;
    } else if (sxe.iter.type != .child) {
        node = try firstNode(ctx, sxe, node);
        attr = if (node) |n| n.properties else null;
        testname = false;
        if (member == .none) if (node) |n| if (n.parent != null and n.parent.*.type == c.XML_DOCUMENT_NODE) {
            try throwErr(ctx, "Error", "Cannot create unnamed attribute");
            return .null;
        };
    }

    const n0 = node orelse return .null;
    if (access == .attribs) {
        if (member != .long or sxe.iter.type == .attrlist) {
            var nodendx: i64 = 0;
            var a = attr;
            while (a) |at| : (a = at.next) {
                if (member == .long and nodendx > member.long) break;
                const name_ok = (!testname or strEq(at.name, sxe.iter.name)) and matchNs(@ptrCast(at), sxe.iter.nsprefix, sxe.iter.isprefix);
                switch (member) {
                    .long => |off| if (name_ok) {
                        if (nodendx == off) return nodeAsZval(ctx, obj, @ptrCast(at), .none, null, prefixOf(sxe), sxe.iter.isprefix);
                        nodendx += 1;
                    },
                    .name => |nm| if (name_ok and c.xmlStrEqual(at.name, nm.ptr) != 0) {
                        return nodeAsZval(ctx, obj, @ptrCast(at), .none, null, prefixOf(sxe), sxe.iter.isprefix);
                    },
                    .none => {},
                }
            }
        }
        return .null;
    }

    if (sxe.nobj.node == null) _ = libxml.incrementNodePtr(&sxe.nobj, n0, null);
    if (member != .name) {
        var cnt: i64 = 0;
        var appendable = true;
        const mynode = n0;
        var found: ?*c.xmlNode = n0;
        if (sxe.iter.type == .child) found = try firstNode(ctx, sxe, found);
        if (sxe.iter.type == .none) {
            if (member == .long and member.long != 0) {
                found = null;
                appendable = false;
            }
        } else if (member == .long) {
            found = elementByOffset(sxe, member.long, found, &cnt);
        } else {
            found = null;
        }
        if (found) |f| return nodeAsZval(ctx, obj, f, .none, null, prefixOf(sxe), sxe.iter.isprefix);
        if (fetch_type == .w) {
            if (member == .long and (member.long < 0 or cnt < member.long)) {
                try warn(ctx, "Cannot add element {s} number {d} when only {d} such elements exist", .{ span(mynode.name), member.long, cnt });
            }
            if (appendable and (member != .long or member.long >= 0)) {
                const created = c.xmlNewTextChild(mynode.parent, mynode.ns, mynode.name, null) orelse return .null;
                return nodeAsZval(ctx, obj, created, .none, null, prefixOf(sxe), sxe.iter.isprefix);
            }
        }
        return .null;
    }
    // in BP_VAR_IS mode only a node that exists
    if (fetch_type != .is or findElementByName(sxe, nn(n0.children), member.name) != null) {
        return nodeAsZval(ctx, obj, n0, .element, member.name, prefixOf(sxe), sxe.iter.isprefix);
    }
    return .null;
}

// ---------------------------------------------------------------- write

// change_node_zval
fn changeNodeZval(node: *c.xmlNode, value: [:0]const u8) void {
    const buffer = c.xmlEncodeEntitiesReentrant(node.doc, value.ptr);
    if (buffer != null) {
        discard(c.xmlNodeSetContent(node, buffer));
        c.xmlFree.?(buffer);
    }
}

const WriteResult = enum { ok, failed };

fn isPhpWhitespace(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r' or ch == 0x0b or ch == 0;
}

// sxe_prop_dim_write: pnewnode receives the node made or written
fn propDimWrite(ctx: *NativeContext, obj: *PhpObject, member_in: ?Value, value: ?Value, access_in: AccessMode, pnewnode: ?*?*c.xmlNode) RuntimeError!WriteResult {
    const sxe = try ensure(obj);
    var access = access_in;
    var member: Member = .none;
    if (member_in) |m| {
        if (m == .int) {
            if (sxe.iter.type != .attrlist) access = .elements;
            member = .{ .long = m.int };
        } else {
            var s: []const u8 = undefined;
            if (m == .string) {
                s = m.string.bytes();
            } else {
                // php_trim of the string form
                s = std.mem.trim(u8, try ctx.vm.valueToString(m), " \t\n\r\x0b\x00");
            }
            if (s.len == 0) {
                try throwFmt(ctx, "ValueError", "Cannot create {s} with an empty name", .{if (access == .attribs) "attribute" else "element"});
                return .failed;
            }
            member = .{ .name = try zstr(ctx, s) };
        }
    } else {
        if (sxe.iter.type == .attrlist) {
            // $sxe[] = $value
            try throwErr(ctx, "Error", "Cannot append to an attribute list");
            return .failed;
        }
        access = .elements;
    }

    var node = try getNode(ctx, sxe);
    var mynode: ?*c.xmlNode = node;
    var attr: ?*c.xmlAttr = null;
    var testname = false;
    if (sxe.iter.type == .attrlist) {
        access = .attribs;
        attr = @ptrCast(try firstNode(ctx, sxe, node));
        testname = sxe.iter.name != null;
    } else if (sxe.iter.type != .child) {
        mynode = node;
        node = try firstNode(ctx, sxe, node);
        attr = if (node) |n| n.properties else null;
        testname = false;
        if (member == .none) if (node) |n| if (n.parent != null and n.parent.*.type == c.XML_DOCUMENT_NODE) {
            try throwErr(ctx, "ValueError", "Cannot append to an attribute list");
            return .failed;
        };
        if (access == .attribs and node == null and sxe.iter.type == .element) {
            const m = mynode orelse return .failed;
            node = c.xmlNewChild(m, m.ns, sxe.iter.name.?.ptr, null);
            attr = if (node) |n| n.properties else null;
        }
    }
    mynode = node;

    var value_str: ?[:0]const u8 = null;
    if (value) |v| switch (v) {
        .int, .bool, .float, .null, .undef, .string => value_str = try zstr(ctx, try ctx.vm.valueToString(v)),
        .object => |o| if (std.mem.eql(u8, o.class_name, class_element)) {
            const s = try castToString(ctx, o);
            value_str = try zstr(ctx, s);
        } else {
            try throwFmt(ctx, "TypeError", "It's not possible to assign a complex type to {s}, {s} given", .{ if (access == .attribs) "attributes" else "properties", v.valueName() });
            return .failed;
        },
        else => {
            try throwFmt(ctx, "TypeError", "It's not possible to assign a complex type to {s}, {s} given", .{ if (access == .attribs) "attributes" else "properties", v.valueName() });
            return .failed;
        },
    };

    var result: WriteResult = .ok;
    var newnode: ?*c.xmlNode = null;
    var counter: usize = 0;
    var is_attr = false;
    var nodendx: i64 = 0;
    var cnt: i64 = 0;
    if (node) |n0| blk: {
        libxml.invalidateNodeListCacheFromDoc(n0.doc);
        if (access == .attribs) {
            var a = attr;
            while (a) |at| : (a = at.next) {
                if (member == .long and nodendx > member.long) break;
                const name_ok = (!testname or strEq(at.name, sxe.iter.name)) and matchNs(@ptrCast(at), sxe.iter.nsprefix, sxe.iter.isprefix);
                switch (member) {
                    .long => |off| if (name_ok) {
                        if (nodendx == off) {
                            is_attr = true;
                            counter += 1;
                            attr = at;
                            break;
                        }
                        nodendx += 1;
                    },
                    .name => |nm| if (name_ok and c.xmlStrEqual(at.name, nm.ptr) != 0) {
                        is_attr = true;
                        counter += 1;
                        attr = at;
                        break;
                    },
                    .none => {},
                }
            }
            if (!is_attr) attr = null;
        } else {
            if (member != .name) {
                if (n0.type == c.XML_ATTRIBUTE_NODE) {
                    try throwErr(ctx, "Error", "Cannot create duplicate attribute");
                    result = .failed;
                    break :blk;
                }
                if (sxe.iter.type == .none) {
                    if (member == .long and member.long != 0) {
                        try warn(ctx, "Cannot add element {s} number {d} when only 0 such elements exist", .{ span(mynode.?.name), member.long });
                        result = .failed;
                        break :blk;
                    }
                    newnode = n0;
                    counter += 1;
                } else if (member == .long) {
                    newnode = elementByOffset(sxe, member.long, n0, &cnt);
                    if (newnode != null) counter += 1;
                }
            } else {
                var ch = nn(n0.children);
                while (ch) |chn| : (ch = nn(chn.next)) {
                    if (chn.type == c.XML_TEXT_NODE) continue;
                    if (c.xmlStrEqual(chn.name, member.name.ptr) != 0 and matchNs(chn, sxe.iter.nsprefix, sxe.iter.isprefix)) {
                        newnode = chn;
                        counter += 1;
                    }
                }
                node = null;
            }
        }

        if (counter == 1) {
            if (is_attr) newnode = @ptrCast(attr);
            if (value_str) |vs| {
                const target = newnode.?;
                while (nn(target.children)) |child| unlinkNode(child);
                changeNodeZval(target, vs);
            }
        } else if (counter > 1) {
            try warn(ctx, "Cannot assign to an array of nodes (duplicate subnodes or attr detected)", .{});
            result = .failed;
        } else if (access == .elements) {
            const content: [*c]const u8 = if (value_str) |vs| vs.ptr else null;
            if (member == .name) {
                // no namespace given: libxml inherits the parent's when the
                // parent is an element, else none
                newnode = c.xmlNewTextChild(mynode.?, null, member.name.ptr, content);
            } else if (member == .none) {
                newnode = c.xmlNewTextChild(mynode.?.parent, mynode.?.ns, mynode.?.name, content);
            } else {
                if (member.long < 0 or cnt < member.long) {
                    try warn(ctx, "Cannot add element {s} number {d} when only {d} such elements exist", .{ span(mynode.?.name), member.long, cnt });
                }
                if (member.long < 0) {
                    result = .failed;
                } else {
                    newnode = c.xmlNewTextChild(mynode.?.parent, mynode.?.ns, mynode.?.name, content);
                }
            }
        } else {
            if (member == .long) {
                try warn(ctx, "Cannot change attribute number {d} when only {d} attributes exist", .{ member.long, nodendx });
            } else if (member == .name) {
                newnode = @ptrCast(c.xmlNewProp(n0, member.name.ptr, if (value_str) |vs| vs.ptr else null));
            }
        }
    }
    if (pnewnode) |p| p.* = newnode;
    return result;
}

// ---------------------------------------------------------------- exists, delete

// sxe_prop_dim_exists
fn propDimExists(ctx: *NativeContext, obj: *PhpObject, member_in: Value, check_empty: bool, access_in: AccessMode) RuntimeError!bool {
    var access = access_in;
    const member: Member = if (member_in == .int) .{ .long = member_in.int } else .{ .name = try memberName(ctx, member_in) };
    const sxe = try ensure(obj);
    var node = try getNode(ctx, sxe);
    if (member == .long and sxe.iter.type != .attrlist) {
        access = .elements;
        if (sxe.iter.type == .child) node = try firstNode(ctx, sxe, node);
    }
    var attr: ?*c.xmlAttr = null;
    var testname = false;
    if (sxe.iter.type == .attrlist) {
        access = .attribs;
        node = try firstNode(ctx, sxe, node);
        attr = @ptrCast(node);
        testname = sxe.iter.name != null;
    } else if (sxe.iter.type != .child) {
        node = try firstNode(ctx, sxe, node);
        attr = if (node) |n| n.properties else null;
    }
    const n0 = node orelse return false;
    var exists = false;
    if (access == .attribs) {
        var nodendx: i64 = 0;
        var a = attr;
        while (a) |at| : (a = at.next) {
            if (member == .long and nodendx > member.long) break;
            const name_ok = (!testname or strEq(at.name, sxe.iter.name)) and matchNs(@ptrCast(at), sxe.iter.nsprefix, sxe.iter.isprefix);
            switch (member) {
                .long => |off| if (name_ok) {
                    if (nodendx == off) {
                        exists = true;
                        attr = at;
                        break;
                    }
                    nodendx += 1;
                },
                .name => |nm| if (name_ok and c.xmlStrEqual(at.name, nm.ptr) != 0) {
                    exists = true;
                    attr = at;
                    break;
                },
                .none => {},
            }
        }
        if (exists and check_empty) {
            const at = attr.?;
            const ch = at.children;
            if (ch == null or ch.*.content == null or ch.*.content[0] == 0 or c.xmlStrEqual(ch.*.content, "0") != 0) exists = false;
        }
    } else {
        const found = switch (member) {
            .long => |off| blk: {
                var start: ?*c.xmlNode = n0;
                if (sxe.iter.type == .child) start = try firstNode(ctx, sxe, start);
                break :blk elementByOffset(sxe, off, start, null);
            },
            .name => |nm| findElementByName(sxe, nn(n0.children), nm),
            .none => null,
        };
        if (found) |f| {
            exists = true;
            if (check_empty) {
                const ch = f.children;
                if (ch == null or (ch.*.type == c.XML_TEXT_NODE and ch.*.next == null and
                    (ch.*.content == null or ch.*.content[0] == 0 or c.xmlStrEqual(ch.*.content, "0") != 0)))
                {
                    exists = false;
                }
            }
        }
    }
    return exists;
}

// sxe_prop_dim_delete
fn propDimDelete(ctx: *NativeContext, obj: *PhpObject, member_in: Value, access_in: AccessMode) RuntimeError!void {
    var access = access_in;
    const member: Member = if (member_in == .int) .{ .long = member_in.int } else .{ .name = try memberName(ctx, member_in) };
    const sxe = try ensure(obj);
    var node = try getNode(ctx, sxe);
    if (member == .long and sxe.iter.type != .attrlist) {
        access = .elements;
        if (sxe.iter.type == .child) node = try firstNode(ctx, sxe, node);
    }
    var attr: ?*c.xmlAttr = null;
    var testname = false;
    if (sxe.iter.type == .attrlist) {
        access = .attribs;
        node = try firstNode(ctx, sxe, node);
        attr = @ptrCast(node);
        testname = sxe.iter.name != null;
    } else if (sxe.iter.type != .child) {
        node = try firstNode(ctx, sxe, node);
        attr = if (node) |n| n.properties else null;
    }
    const n0 = node orelse return;
    libxml.invalidateNodeListCacheFromDoc(n0.doc);
    if (access == .attribs) {
        var nodendx: i64 = 0;
        var a = attr;
        while (a) |at| {
            if (member == .long and nodendx > member.long) break;
            const anext = at.next;
            const name_ok = (!testname or strEq(at.name, sxe.iter.name)) and matchNs(@ptrCast(at), sxe.iter.nsprefix, sxe.iter.isprefix);
            switch (member) {
                .long => |off| if (name_ok) {
                    if (nodendx == off) {
                        unlinkNode(@ptrCast(at));
                        break;
                    }
                    nodendx += 1;
                },
                .name => |nm| if (name_ok and c.xmlStrEqual(at.name, nm.ptr) != 0) {
                    unlinkNode(@ptrCast(at));
                    break;
                },
                .none => {},
            }
            a = anext;
        }
        return;
    }
    switch (member) {
        .long => |off| {
            var start: ?*c.xmlNode = n0;
            if (sxe.iter.type == .child) start = try firstNode(ctx, sxe, start);
            if (elementByOffset(sxe, off, start, null)) |f| unlinkNode(f);
        },
        .name => |nm| {
            var ch = nn(n0.children);
            while (ch) |chn| {
                const nnext = nn(chn.next);
                if (chn.type != c.XML_TEXT_NODE and c.xmlStrEqual(chn.name, nm.ptr) != 0 and matchNs(chn, sxe.iter.nsprefix, sxe.iter.isprefix)) {
                    unlinkNode(chn);
                }
                ch = nnext;
            }
        },
        .none => {},
    }
}

// ---------------------------------------------------------------- the property handlers' natives

fn hiddenName(a: []const Value) Value {
    return if (a.len > 0) a[0] else .null;
}

// sxe_property_read
fn propRead(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.null);
    const fetch_type: vm_mod.PropFetch = if (a.len > 1 and a[1] == .int) @fromBackingInt(@intCast(@as(u8, @intCast(a[1].int)))) else .r;
    const v = try propDimRead(ctx, obj, hiddenName(a), .elements, fetch_type);
    return NativeResult.borrowed(v);
}

// sxe_property_write
fn propWrite(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.null);
    _ = try propDimWrite(ctx, obj, hiddenName(a), if (a.len > 1) a[1] else .null, .elements, null);
    return NativeResult.scalar(.null);
}

// sxe_property_exists
fn propHas(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.{ .bool = false });
    const check_empty = a.len > 1 and a[1] == .bool and a[1].bool;
    return NativeResult.scalar(.{ .bool = try propDimExists(ctx, obj, hiddenName(a), check_empty, .elements) });
}

// sxe_property_delete
fn propUnset(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.null);
    try propDimDelete(ctx, obj, hiddenName(a), .elements);
    return NativeResult.scalar(.null);
}

// sxe_property_get_adr: an element the write fetch names that doesn't
// exist is made, and its object pointed at; null when one exists, for
// read_property(BP_VAR_W)
fn propPtr(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.null);
    const sxe = try ensure(obj);
    const node = try getNode(ctx, sxe) orelse return NativeResult.scalar(.null);
    const name_v = hiddenName(a);
    const name = try memberName(ctx, name_v);
    if (try elementByName(ctx, sxe, node, name) != null) return NativeResult.scalar(.null);
    var created: ?*c.xmlNode = null;
    if (try propDimWrite(ctx, obj, name_v, null, .elements, &created) == .failed) return NativeResult.scalar(.null);
    const made = created orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(try nodeAsZval(ctx, obj, made, .none, null, prefixOf(sxe), sxe.iter.isprefix));
}

// ---------------------------------------------------------------- the dimension handlers

fn checkThrown(ctx: *NativeContext) RuntimeError!void {
    if (libxml.takeDeferredError()) |err| return err;
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
}

// sxe_dimension_read
fn readDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, quiet: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    const fetch_type: vm_mod.PropFetch = if (ctx.vm.dim_fetch_w) .w else if (quiet) .is else .r;
    const v = try propDimRead(ctx, obj, if (offset == .undef) null else offset, .attribs, fetch_type);
    checkThrown(ctx) catch |err| {
        dropValue(ctx.vm, v);
        return err;
    };
    return v;
}

// sxe_dimension_write
fn writeDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, value: Value) RuntimeError!bool {
    libxml.activate(ctx.vm);
    _ = try propDimWrite(ctx, obj, if (offset == .undef) null else offset, value, .attribs, null);
    try checkThrown(ctx);
    return true;
}

// sxe_dimension_exists
fn hasDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, check_empty: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    const r = try propDimExists(ctx, obj, offset, check_empty, .attribs);
    try checkThrown(ctx);
    return r;
}

// sxe_dimension_delete
fn unsetDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value) RuntimeError!bool {
    libxml.activate(ctx.vm);
    try propDimDelete(ctx, obj, offset, .attribs);
    try checkThrown(ctx);
    return true;
}

fn dropValue(vm: *VM, v: Value) void {
    switch (v) {
        .string => |s| s.release(),
        .object => |o| if (o.refcount == 0) {
            o.retain();
            vm.releaseValue(v);
        },
        else => {},
    }
}

// ---------------------------------------------------------------- properties table

// sxe_xmlNodeListGetString
fn nodeListGetString(ctx: *NativeContext, doc: ?*c.xmlDoc, list: ?*c.xmlNode) RuntimeError!Value {
    const tmp = c.xmlNodeListGetString(doc, list, 1);
    if (tmp == null) return ownedString(ctx, "");
    defer c.xmlFree.?(tmp);
    return ownedString(ctx, span(tmp));
}

// get_base_node_value
fn baseNodeValue(ctx: *NativeContext, obj: *PhpObject, node: *c.xmlNode, nsprefix: ?[]const u8, isprefix: bool) RuntimeError!Value {
    if (node.children != null and node.children.*.type == c.XML_TEXT_NODE and c.xmlIsBlankNode(node.children) == 0) {
        return nodeListGetString(ctx, node.doc, nn(node.children));
    }
    const sxe = try ensure(obj);
    const sub_obj = try ctx.createObject(obj.class_name);
    const sub = try ensure(sub_obj);
    sub.nobj.document = sxe.nobj.document;
    if (sub.nobj.document) |d| d.refcount += 1;
    if (nsprefix) |p| if (p.len > 0) {
        sub.iter.nsprefix = try dupName(p);
        sub.iter.isprefix = isprefix;
    };
    _ = libxml.incrementNodePtr(&sub.nobj, node, null);
    return .{ .object = sub_obj };
}

// sxe_properties_add: a second value under a name makes a list
fn propertiesAdd(ctx: *NativeContext, rv: *PhpArray, name: []const u8, value: Value) RuntimeError!void {
    const key = Value.String.create(ctx.allocator, name) catch return error.OutOfMemory;
    defer key.release();
    const k: PhpArray.Key = .{ .string = key };
    if (rv.contains(k)) {
        const existing = rv.get(k);
        if (existing == .array) {
            try existing.array.append(ctx.allocator, value);
        } else {
            const pair = try ctx.createArray();
            try pair.append(ctx.allocator, existing);
            try pair.append(ctx.allocator, value);
            try rv.set(ctx.allocator, k, .{ .array = pair });
        }
    } else {
        try rv.set(ctx.allocator, k, value);
    }
}

fn setOwned(ctx: *NativeContext, arr: *PhpArray, comptime how: enum { append, add }, name: []const u8, v: Value) RuntimeError!void {
    defer if (v == .string) v.string.release();
    switch (how) {
        .append => try arr.append(ctx.allocator, v),
        .add => try propertiesAdd(ctx, arr, name, v),
    }
}

// sxe_prop_is_empty
fn propIsEmpty(ctx: *NativeContext, sxe: *SxeObject) RuntimeError!bool {
    var node: ?*c.xmlNode = nodeOf(sxe) orelse return true;
    if (sxe.iter.type == .element) node = try firstNode(ctx, sxe, node);
    if (node) |n| if (n.type != c.XML_ENTITY_DECL) {
        const testname = sxe.iter.name != null and sxe.iter.type == .attrlist;
        var a: ?*c.xmlAttr = n.properties;
        while (a) |at| : (a = at.next) {
            if ((!testname or strEq(at.name, sxe.iter.name)) and matchNs(@ptrCast(at), sxe.iter.nsprefix, sxe.iter.isprefix)) return false;
        }
    };
    return propIsEmptyChildren(ctx, sxe);
}

fn propIsEmptyChildren(ctx: *NativeContext, sxe: *SxeObject) RuntimeError!bool {
    var node = try firstNode(ctx, sxe, nodeOf(sxe));
    var use_iter = false;
    const start = node orelse return true;
    if (sxe.iter.type == .attrlist) return true;
    if (start.type == c.XML_ATTRIBUTE_NODE) return false;
    if (sxe.iter.type != .child) {
        if (sxe.iter.type == .none or start.children == null or start.parent == null or start.children.*.next != null or start.children.*.children != null or start.parent.*.children == start.parent.*.last) {
            node = nn(start.children);
        } else {
            node = try resetIteratorNoClear(ctx, sxe, false);
            use_iter = true;
        }
    }
    while (node) |n| {
        skip: {
            if (n.children != null or n.prev != null or n.next != null) {
                if (n.type == c.XML_TEXT_NODE) break :skip;
            } else if (n.type == c.XML_TEXT_NODE) {
                if (n.content != null and n.content[0] != 0) return false;
                break :skip;
            }
            if (n.type == c.XML_ELEMENT_NODE and !matchNs(n, sxe.iter.nsprefix, sxe.iter.isprefix)) break :skip;
            if (n.name == null) break :skip;
            return false;
        }
        node = if (use_iter) try iteratorFetch(ctx, sxe, nn(n.next), false) else nn(n.next);
    }
    return true;
}

// sxe_get_prop_hash
fn getPropHash(ctx: *NativeContext, obj: *PhpObject, is_debug: bool) RuntimeError!*PhpArray {
    const rv = try ctx.createArray();
    errdefer ctx.vm.releaseUnheldArray(rv);
    const sxe = try ensure(obj);
    var node = try getNode(ctx, sxe) orelse return rv;
    if (is_debug or sxe.iter.type != .child) {
        var attr_owner: ?*c.xmlNode = node;
        if (sxe.iter.type == .element) attr_owner = try firstNode(ctx, sxe, node);
        if (attr_owner) |owner| if (owner.type != c.XML_ENTITY_DECL) {
            var zattr: ?*PhpArray = null;
            const testname = sxe.iter.name != null and sxe.iter.type == .attrlist;
            var a: ?*c.xmlAttr = owner.properties;
            while (a) |at| : (a = at.next) {
                if ((!testname or strEq(at.name, sxe.iter.name)) and matchNs(@ptrCast(at), sxe.iter.nsprefix, sxe.iter.isprefix)) {
                    const str = try nodeListGetString(ctx, sxe.docPtr(), nn(at.children));
                    defer str.string.release();
                    if (zattr == null) {
                        zattr = try ctx.createArray();
                        try propertiesAdd(ctx, rv, "@attributes", .{ .array = zattr.? });
                    }
                    try zattr.?.setCopiedKey(ctx.allocator, span(at.name), str);
                }
            }
        };
    }

    node = try getNode(ctx, sxe) orelse return rv;
    var cur = try firstNode(ctx, sxe, node);
    const start = cur orelse return rv;
    if (sxe.iter.type == .attrlist) return rv;
    var use_iter = false;
    if (start.type == c.XML_ATTRIBUTE_NODE) {
        try setOwned(ctx, rv, .append, "", try nodeListGetString(ctx, start.doc, nn(start.children)));
        return rv;
    } else if (sxe.iter.type != .child) {
        if (sxe.iter.type == .none or start.children == null or start.parent == null or start.next == null or start.children.*.next != null or start.children.*.children != null or start.parent.*.children == start.parent.*.last) {
            cur = nn(start.children);
        } else {
            cur = try resetIteratorNoClear(ctx, sxe, false);
            use_iter = true;
        }
    }
    while (cur) |n| {
        skip: {
            if (n.children != null or n.prev != null or n.next != null or c.xmlIsBlankNode(n) != 0) {
                if (n.type == c.XML_TEXT_NODE) break :skip;
            } else if (n.type == c.XML_TEXT_NODE) {
                if (n.content != null and n.content[0] != 0) {
                    try setOwned(ctx, rv, .append, "", try nodeListGetString(ctx, n.doc, n));
                }
                break :skip;
            }
            if (n.type == c.XML_ELEMENT_NODE and !matchNs(n, sxe.iter.nsprefix, sxe.iter.isprefix)) break :skip;
            if (n.name == null) break :skip;
            const value = try baseNodeValue(ctx, obj, n, prefixOf(sxe), sxe.iter.isprefix);
            if (use_iter) {
                try setOwned(ctx, rv, .append, "", value);
            } else {
                try setOwned(ctx, rv, .add, span(n.name), value);
            }
        }
        // entity declarations link to each other through next
        if (n.type == c.XML_ENTITY_DECL) break;
        cur = if (use_iter) try iteratorFetch(ctx, sxe, nn(n.next), false) else nn(n.next);
    }
    return rv;
}

// get_properties for the purposes other than the debug view (__debugInfo)
fn propertiesHook(ctx: *NativeContext, obj: *PhpObject, purpose: object_properties.Purpose) RuntimeError!?*PhpArray {
    if (purpose == .debug) return null;
    libxml.activate(ctx.vm);
    return try getPropHash(ctx, obj, false);
}

fn debugInfo(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    _ = a;
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(.{ .array = try getPropHash(ctx, obj, true) });
}

// ---------------------------------------------------------------- compare, cast, count

fn isSxe(vm: *VM, v: Value) bool {
    return v == .object and vm.isInstanceOf(v.object.class_name, class_element);
}

// an operand of arithmetic: an element is cast_object(_IS_NUMBER)
fn numericOperand(vm: *VM, v: Value) ?Value {
    if (isSxe(vm, v)) return castHook(v.object, .number);
    return switch (v) {
        .int, .float => v,
        .bool => |b| .{ .int = @intFromBool(b) },
        .null => .{ .int = 0 },
        else => null,
    };
}

// zendi_try_convert_scalar_to_number on an element for + - * / % **
fn arithmetic(ctx: *NativeContext, op: vm_mod.NativeBinop, a_in: Value, b_in: Value) RuntimeError!?Value {
    const a = numericOperand(ctx.vm, a_in) orelse return null;
    const b = if (op == .negate) Value{ .int = -1 } else numericOperand(ctx.vm, b_in) orelse return null;
    return switch (op) {
        .add => Value.add(a, b),
        .sub => Value.subtract(a, b),
        .mul, .negate => Value.multiply(a, b),
        .div => blk: {
            if (Value.toFloat(b) == 0.0) {
                try throwErr(ctx, "DivisionByZeroError", "Division by zero");
                return error.RuntimeError;
            }
            break :blk Value.divide(a, b);
        },
        .mod => blk: {
            if (Value.toInt(b) == 0) {
                try throwErr(ctx, "DivisionByZeroError", "Modulo by zero");
                return error.RuntimeError;
            }
            break :blk Value.modulo(a, b);
        },
        .pow => Value.power(a, b),
        else => null,
    };
}

// sxe_objects_compare, and arithmetic through the cast handler
fn compareHook(ctx: *NativeContext, op: vm_mod.NativeBinop, a: Value, b: Value) RuntimeError!?Value {
    if (op != .compare) return arithmetic(ctx, op, a, b);
    // ZEND_COMPARE_OBJECTS_FALLBACK: only two elements compare here
    if (!isSxe(ctx.vm, a) or !isSxe(ctx.vm, b)) return null;
    // zend_compare: an object equals itself before any handler runs
    if (a.object == b.object) return .{ .int = 0 };
    const s1 = fetch(a.object);
    const s2 = fetch(b.object);
    const n1 = if (s1) |s| s.nobj.node else null;
    const n2 = if (s2) |s| s.nobj.node else null;
    if (n1 != null and n2 != null) return .{ .int = if (n1 == n2) 0 else 1 };
    if (n1 == null and n2 == null) {
        const d1 = if (s1) |s| s.nobj.document else null;
        const d2 = if (s2) |s| s.nobj.document else null;
        if (d1 != null and d2 != null and d1.?.ptr == d2.?.ptr) return .{ .int = 0 };
        return .{ .int = 1 };
    }
    return .{ .int = 1 };
}

const CastType = enum { string, long, double, number };

// sxe_object_cast_ex's text: what (string) and the numeric casts convert.
// null for no contents (a cast of null)
fn castContents(ctx: *NativeContext, obj: *PhpObject) RuntimeError!?[]u8 {
    const sxe = try ensure(obj);
    if (sxe.iter.type != .none) {
        const node = try firstNode(ctx, sxe, null) orelse return null;
        const contents = c.xmlNodeListGetString(sxe.docPtr(), nn(node.children), 1);
        if (contents == null) return null;
        defer c.xmlFree.?(contents);
        return try ctx.allocator.dupe(u8, span(contents));
    }
    if (sxe.nobj.node == null) if (sxe.docPtr()) |d| if (c.xmlDocGetRootElement(d)) |root| {
        _ = libxml.incrementNodePtr(&sxe.nobj, root, null);
    };
    const node = nodeOf(sxe) orelse return null;
    if (node.children != null) {
        const contents = c.xmlNodeListGetString(sxe.docPtr(), nn(node.children), 1);
        if (contents == null) return null;
        defer c.xmlFree.?(contents);
        return try ctx.allocator.dupe(u8, span(contents));
    }
    if (node.type == c.XML_COMMENT_NODE or node.type == c.XML_PI_NODE) {
        if (node.content == null) return null;
        return try ctx.allocator.dupe(u8, span(node.content));
    }
    return null;
}

fn castToString(ctx: *NativeContext, obj: *PhpObject) RuntimeError![]const u8 {
    const contents = try castContents(ctx, obj) orelse return "";
    defer ctx.allocator.free(contents);
    return (try ctx.vm.transientBytes(contents)).bytes();
}

// convert_scalar_to_number of a string: an int when it reads as one
fn stringToNumber(s: []const u8) Value {
    const v: Value = .{ .string = Value.String.borrowed(s) };
    const f = Value.toFloat(v);
    const trimmed = std.mem.trimStart(u8, s, " \t\n\r\x0b\x0c");
    var end: usize = 0;
    if (end < trimmed.len and (trimmed[end] == '-' or trimmed[end] == '+')) end += 1;
    const digits_start = end;
    while (end < trimmed.len and std.ascii.isDigit(trimmed[end])) end += 1;
    const is_float = end < trimmed.len and (trimmed[end] == '.' or trimmed[end] == 'e' or trimmed[end] == 'E') and Value.isNumericString(s);
    if (end == digits_start or is_float) {
        if (end == digits_start and !Value.isNumericString(s)) return .{ .int = 0 };
        return .{ .float = f };
    }
    if (std.fmt.parseInt(i64, trimmed[0..end], 10)) |i| return .{ .int = i } else |_| return .{ .float = f };
}

// sxe_object_cast for (int), (float), (bool) and numeric use
fn castHook(obj: *PhpObject, target: value_mod.NumericCast) ?Value {
    const vm = libxml.activeVm() orelse return null;
    var ctx = vm.makeContext(null);
    const sxe = ensure(obj) catch return null;
    if (target == .bool) {
        if (firstNode(&ctx, sxe, null) catch null) |_| return .{ .bool = true };
        return .{ .bool = !(propIsEmpty(&ctx, sxe) catch true) };
    }
    const contents = castContents(&ctx, obj) catch return null;
    defer if (contents) |s| ctx.allocator.free(s);
    const text: []const u8 = contents orelse return switch (target) {
        .float => .{ .float = 0 },
        else => .{ .int = 0 },
    };
    const v: Value = .{ .string = Value.String.borrowed(text) };
    return switch (target) {
        .int => .{ .int = Value.toInt(v) },
        .float => .{ .float = Value.toFloat(v) },
        .number => stringToNumber(text),
        .bool => unreachable,
    };
}

// php_sxe_count_elements_helper
fn countElementsHelper(ctx: *NativeContext, sxe: *SxeObject) RuntimeError!i64 {
    var count: i64 = 0;
    var node = try resetIteratorNoClear(ctx, sxe, false);
    while (node) |n| {
        count += 1;
        node = try iteratorFetch(ctx, sxe, nn(n.next), false);
    }
    return count;
}

// ---------------------------------------------------------------- iteration

// php_sxe_iterator_fetch
fn iteratorFetch(ctx: *NativeContext, sxe: *SxeObject, node_in: ?*c.xmlNode, use_data: bool) RuntimeError!?*c.xmlNode {
    const prefix = sxe.iter.nsprefix;
    const isprefix = sxe.iter.isprefix;
    var node = node_in;
    if (sxe.iter.type == .attrlist) {
        while (node) |n| : (node = nn(n.next)) {
            if (n.type == c.XML_ATTRIBUTE_NODE) {
                if (sxe.iter.name) |nm| {
                    if (c.xmlStrEqual(n.name, nm.ptr) != 0 and matchNs(n, prefix, isprefix)) break;
                } else if (matchNs(n, prefix, isprefix)) break;
            }
        }
    } else if (sxe.iter.type == .element and sxe.iter.name != null) {
        while (node) |n| : (node = nn(n.next)) {
            if (n.type == c.XML_ELEMENT_NODE and c.xmlStrEqual(n.name, sxe.iter.name.?.ptr) != 0 and matchNs(n, prefix, isprefix)) break;
        }
    } else {
        while (node) |n| : (node = nn(n.next)) {
            if (n.type == c.XML_ELEMENT_NODE and matchNs(n, prefix, isprefix)) break;
        }
    }
    if (node) |n| if (use_data) {
        const data = try nodeAsZval(ctx, sxe.nobj.obj.?, n, .none, null, if (prefix) |p| p else null, isprefix);
        data.object.retain();
        sxe.iter.data = data.object;
    };
    return node;
}

// php_sxe_reset_iterator_no_clear_iter_data
fn resetIteratorNoClear(ctx: *NativeContext, sxe: *SxeObject, use_data: bool) RuntimeError!?*c.xmlNode {
    const node = try getNode(ctx, sxe) orelse return null;
    const start: ?*c.xmlNode = switch (sxe.iter.type) {
        .element, .child, .none => nn(node.children),
        .attrlist => @ptrCast(node.properties),
    };
    return iteratorFetch(ctx, sxe, start, use_data);
}

fn clearIterData(vm: ?*VM, sxe: *SxeObject) void {
    if (sxe.iter.data) |d| {
        sxe.iter.data = null;
        if (vm) |v| v.releaseValue(.{ .object = d });
    }
}

// php_sxe_reset_iterator
fn resetIterator(ctx: *NativeContext, sxe: *SxeObject) RuntimeError!?*c.xmlNode {
    clearIterData(ctx.vm, sxe);
    return resetIteratorNoClear(ctx, sxe, true);
}

// php_sxe_move_forward_iterator
fn moveForwardIterator(ctx: *NativeContext, sxe: *SxeObject) RuntimeError!void {
    var node: ?*c.xmlNode = null;
    if (sxe.iter.data) |d| {
        const intern = try ensure(d);
        node = try getNode(ctx, intern);
        clearIterData(ctx.vm, sxe);
    }
    if (node) |n| _ = try iteratorFetch(ctx, sxe, nn(n.next), true);
}

// ---------------------------------------------------------------- freeing and cloning

// sxe_object_free_iterxpath
fn freeIterXpath(vm: ?*VM, sxe: *SxeObject) void {
    clearIterData(vm, sxe);
    if (sxe.iter.name) |n| allocator.free(n);
    sxe.iter.name = null;
    if (sxe.iter.nsprefix) |p| allocator.free(p);
    sxe.iter.nsprefix = null;
    libxml.nodeDecrementResource(&sxe.nobj);
    if (sxe.xpath) |x| c.xmlXPathFreeContext(x);
    sxe.xpath = null;
}

fn destroy(vm: ?*VM, obj: *PhpObject) void {
    const sxe = fetch(obj) orelse return;
    obj.native = .{};
    freeIterXpath(vm, sxe);
    allocator.destroy(sxe);
}

fn cleanupHook(_: *PhpObject) bool {
    return true;
}

fn freeHook(vm: *VM, obj: *PhpObject) void {
    destroy(vm, obj);
}

// the end of the request: objects still alive let go of their trees
pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled or obj.native.kind != .simplexml) continue;
        destroy(null, obj);
    }
}

// sxe_object_clone
fn cloneHook(_: *VM, src: *PhpObject, copy: *PhpObject) bool {
    copy.native = .{};
    const sxe = fetch(src) orelse return true;
    const clone = ensure(copy) catch return false;
    const src_node = nodeOf(sxe);
    const is_root_element = if (src_node) |n| n.parent != null and (n.parent.*.type == c.XML_DOCUMENT_NODE or n.parent.*.type == c.XML_HTML_DOCUMENT_NODE) else false;
    var docp: ?*c.xmlDoc = null;
    if (is_root_element) {
        docp = c.xmlCopyDoc(sxe.docPtr(), 1);
        _ = libxml.incrementDocRef(&clone.nobj, docp);
    } else {
        clone.nobj.document = sxe.nobj.document;
        if (clone.nobj.document) |d| {
            d.refcount += 1;
            docp = d.ptr;
        }
    }
    clone.iter.isprefix = sxe.iter.isprefix;
    if (sxe.iter.name) |n| clone.iter.name = dupName(n) catch null;
    if (sxe.iter.nsprefix) |p| clone.iter.nsprefix = dupName(p) catch null;
    clone.iter.type = sxe.iter.type;
    if (sxe.nobj.node != null) {
        const nodep: ?*c.xmlNode = if (is_root_element)
            (if (docp) |d| c.xmlDocGetRootElement(d) else null)
        else if (src_node) |n| c.xmlDocCopyNode(n, docp, 1) else null;
        if (nodep) |np| _ = libxml.incrementNodePtr(&clone.nobj, np, null);
    }
    return true;
}

// simplexml_export_node
fn exportNode(obj: *PhpObject) ?*c.xmlNode {
    const sxe = fetch(obj) orelse return null;
    const node = nodeOf(sxe) orelse return null;
    const vm = libxml.activeVm() orelse return node;
    var ctx = vm.makeContext(null);
    return firstNode(&ctx, sxe, node) catch null;
}

fn nodeObjectOf(obj: *PhpObject) ?*libxml.NodeObject {
    const sxe = fetch(obj) orelse return null;
    return &sxe.nobj;
}

// ---------------------------------------------------------------- methods

fn noArgs(ctx: *NativeContext, a: []const Value) RuntimeError!void {
    if (a.len > 0) {
        try throwFmt(ctx, "ArgumentCountError", "{s}() expects exactly 0 arguments, {d} given", .{ label(ctx), a.len });
        return error.RuntimeError;
    }
}

fn getObjectTypeName(t: c.xmlXPathObjectType) []const u8 {
    return switch (t) {
        c.XPATH_BOOLEAN => "bool",
        c.XPATH_NUMBER => "number",
        c.XPATH_STRING => "string",
        else => "undefined",
    };
}

// SimpleXMLElement::xpath
fn xpath(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const query = try zstr(ctx, try args(ctx, a).str(0, "expression"));
    const obj = thisObject(ctx).?;
    const sxe = try ensure(obj);
    if (sxe.iter.type == .attrlist) return NativeResult.scalar(.null);
    var nodeptr = try getNode(ctx, sxe);
    nodeptr = try firstNode(ctx, sxe, nodeptr);
    const start = nodeptr orelse return NativeResult.scalar(.null);
    if (sxe.xpath == null) sxe.xpath = c.xmlXPathNewContext(sxe.docPtr());
    const xp = sxe.xpath orelse return NativeResult.scalar(.{ .bool = false });
    xp.node = start;
    const ns = c.xmlGetNsList(sxe.docPtr(), start);
    var nsnbr: c_int = 0;
    if (ns != null) while (ns[@intCast(nsnbr)] != null) : (nsnbr += 1) {};
    xp.namespaces = ns;
    xp.nsNr = nsnbr;
    const retval = c.xmlXPathEval(query.ptr, xp);
    if (ns != null) {
        c.xmlFree.?(@ptrCast(ns));
        xp.namespaces = null;
        xp.nsNr = 0;
    }
    if (retval == null) return NativeResult.scalar(.{ .bool = false });
    defer c.xmlXPathFreeObject(retval);
    if (retval.*.type != c.XPATH_NODESET) {
        try warn(ctx, "XPath expression must return a node set, {s} returned", .{getObjectTypeName(retval.*.type)});
        return NativeResult.scalar(.{ .bool = false });
    }
    const result = retval.*.nodesetval;
    const arr = try ctx.createArray();
    if (result == null) return NativeResult.borrowed(.{ .array = arr });
    var i: usize = 0;
    while (i < @as(usize, @intCast(result.*.nodeNr))) : (i += 1) {
        const np: *c.xmlNode = result.*.nodeTab[i];
        const value: Value = switch (np.type) {
            // a last step of text(): simplexml reads the text of the parent
            c.XML_TEXT_NODE => try nodeAsZval(ctx, obj, nn(np.parent).?, .none, null, null, false),
            c.XML_ATTRIBUTE_NODE => try nodeAsZval(ctx, obj, nn(np.parent).?, .attrlist, span(np.name), if (np.ns != null) span(np.ns.*.href) else null, false),
            c.XML_ELEMENT_NODE, c.XML_PI_NODE, c.XML_COMMENT_NODE => try nodeAsZval(ctx, obj, np, .none, null, null, false),
            else => continue,
        };
        try arr.append(ctx.allocator, value);
    }
    return NativeResult.borrowed(.{ .array = arr });
}

// SimpleXMLElement::registerXPathNamespace
fn registerXPathNamespace(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const prefix = try zstr(ctx, try p.str(0, "prefix"));
    const ns_uri = try zstr(ctx, try p.str(1, "namespace"));
    const sxe = try thisSxe(ctx);
    if (sxe.nobj.document == null) {
        try throwErr(ctx, "Error", "SimpleXMLElement is not properly initialized");
        return error.RuntimeError;
    }
    if (sxe.xpath == null) sxe.xpath = c.xmlXPathNewContext(sxe.docPtr());
    if (c.xmlXPathRegisterNs(sxe.xpath, prefix.ptr, ns_uri.ptr) != 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = true });
}

// SimpleXMLElement::asXML and saveXML
fn asXML(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    var filename: ?[:0]const u8 = null;
    if (p.has(0) and a[0] != .null) filename = try zstr(ctx, try p.path(0, "filename"));
    const sxe = try thisSxe(ctx);
    var node = try getNode(ctx, sxe);
    node = try firstNode(ctx, sxe, node);
    const n = node orelse return NativeResult.scalar(.{ .bool = false });
    const document = sxe.nobj.document.?;
    const doc = document.ptr.?;
    const at_root = n.parent != null and n.parent.*.type == c.XML_DOCUMENT_NODE;
    if (filename) |f| {
        const bytes = if (at_root)
            document.handlers.dump_doc_to_file(f.ptr, doc, false, doc.encoding)
        else
            document.handlers.dump_node_to_file(f.ptr, doc, n, false, null);
        return NativeResult.scalar(.{ .bool = bytes != -1 });
    }
    const result = if (at_root)
        document.handlers.dump_doc_to_str(doc, 0, doc.encoding)
    else
        document.handlers.dump_node_to_str(doc, n, false, doc.encoding);
    const s = result orelse return NativeResult.scalar(.{ .bool = false });
    defer libxml.freeDump(s);
    return NativeResult.copyString(ctx.allocator, s) catch error.OutOfMemory;
}

// sxe_add_namespace_name_raw: the first href a prefix has stays
fn addNamespaceNameRaw(ctx: *NativeContext, arr: *PhpArray, prefix: []const u8, href: []const u8) RuntimeError!void {
    const key = Value.String.create(ctx.allocator, prefix) catch return error.OutOfMemory;
    defer key.release();
    if (arr.contains(.{ .string = key })) return;
    try arr.setCopiedString(ctx.allocator, .{ .string = key }, href);
}

fn addNamespaceName(ctx: *NativeContext, arr: *PhpArray, ns: *c.xmlNs) RuntimeError!void {
    return addNamespaceNameRaw(ctx, arr, if (ns.prefix != null) span(ns.prefix) else "", span(ns.href));
}

// sxe_add_namespaces
fn addNamespaces(ctx: *NativeContext, node_in: *c.xmlNode, recursive: bool, arr: *PhpArray) RuntimeError!void {
    if (node_in.ns != null) try addNamespaceName(ctx, arr, node_in.ns);
    var a: ?*c.xmlAttr = node_in.properties;
    while (a) |at| : (a = at.next) {
        if (at.ns != null) try addNamespaceName(ctx, arr, at.ns);
    }
    if (recursive) {
        var node = nn(node_in.children);
        while (node) |n| : (node = nn(n.next)) {
            if (n.type == c.XML_ELEMENT_NODE) try addNamespaces(ctx, n, recursive, arr);
        }
    }
}

// SimpleXMLElement::getNamespaces
fn getNamespaces(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const recursive = try args(ctx, a).boolean(0, "recursive", false);
    const arr = try ctx.createArray();
    errdefer ctx.vm.releaseUnheldArray(arr);
    const sxe = try thisSxe(ctx);
    var node = try getNode(ctx, sxe);
    node = try firstNode(ctx, sxe, node);
    if (node) |n| {
        if (n.type == c.XML_ELEMENT_NODE) {
            try addNamespaces(ctx, n, recursive, arr);
        } else if (n.type == c.XML_ATTRIBUTE_NODE and n.ns != null) {
            try addNamespaceName(ctx, arr, n.ns);
        }
    }
    return NativeResult.borrowed(.{ .array = arr });
}

// sxe_add_registered_namespaces
fn addRegisteredNamespaces(ctx: *NativeContext, node_in: *c.xmlNode, recursive: bool, include_xmlns_attributes: bool, arr: *PhpArray) RuntimeError!void {
    if (node_in.type != c.XML_ELEMENT_NODE) return;
    var ns: ?*c.xmlNs = node_in.nsDef;
    while (ns) |nsp| : (ns = nsp.next) try addNamespaceName(ctx, arr, nsp);
    if (include_xmlns_attributes) {
        var a: ?*c.xmlAttr = node_in.properties;
        while (a) |at| : (a = at.next) {
            // attributes in the xmlns namespace are declarations too
            if (at.ns != null and c.xmlStrEqual(at.ns.*.href, "http://www.w3.org/2000/xmlns/") != 0) {
                const prefix: []const u8 = if (at.ns.*.prefix != null) span(at.name) else "";
                const href = libxml.attrValue(at);
                defer if (href.free) c.xmlFree.?(@ptrCast(@constCast(href.value)));
                try addNamespaceNameRaw(ctx, arr, prefix, std.mem.span(href.value));
            }
        }
    }
    if (recursive) {
        var node = nn(node_in.children);
        while (node) |n| : (node = nn(n.next)) try addRegisteredNamespaces(ctx, n, recursive, include_xmlns_attributes, arr);
    }
}

// SimpleXMLElement::getDocNamespaces
fn getDocNamespaces(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const recursive = try p.boolean(0, "recursive", false);
    const from_root = try p.boolean(1, "fromRoot", true);
    const sxe = try thisSxe(ctx);
    var node: ?*c.xmlNode = null;
    if (from_root) {
        if (sxe.nobj.document == null) {
            try throwErr(ctx, "Error", "SimpleXMLElement is not properly initialized");
            return error.RuntimeError;
        }
        node = c.xmlDocGetRootElement(sxe.docPtr());
    } else {
        node = try getNode(ctx, sxe);
    }
    const n = node orelse return NativeResult.scalar(.{ .bool = false });
    // only for modern documents, as before
    const include_xmlns_attributes = sxe.nobj.document.?.class_type == .modern;
    const arr = try ctx.createArray();
    errdefer ctx.vm.releaseUnheldArray(arr);
    try addRegisteredNamespaces(ctx, n, recursive, include_xmlns_attributes, arr);
    return NativeResult.borrowed(.{ .array = arr });
}

// SimpleXMLElement::children and attributes
fn childrenOrAttributes(ctx: *NativeContext, a: []const Value, comptime kind: Iter) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const nsprefix = try p.strOrNull(0, "namespaceOrPrefix");
    const isprefix = try p.boolean(1, "isPrefix", false);
    const obj = thisObject(ctx).?;
    const sxe = try ensure(obj);
    // attributes don't have attributes
    if (kind == .child and sxe.iter.type == .attrlist) return NativeResult.scalar(.null);
    var node = try getNode(ctx, sxe);
    node = try firstNode(ctx, sxe, node);
    const n = node orelse return NativeResult.scalar(.null);
    if (kind == .attrlist and sxe.iter.type == .attrlist) return NativeResult.scalar(.null);
    return NativeResult.borrowed(try nodeAsZval(ctx, obj, n, kind, null, nsprefix, isprefix));
}

fn children(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return childrenOrAttributes(ctx, a, .child);
}

fn attributes(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return childrenOrAttributes(ctx, a, .attrlist);
}

// SimpleXMLElement::getName
fn getName(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const sxe = try thisSxe(ctx);
    var node = try getNode(ctx, sxe);
    node = try firstNode(ctx, sxe, node);
    const n = node orelse return NativeResult.literal("");
    return NativeResult.copyString(ctx.allocator, span(n.name)) catch error.OutOfMemory;
}

// SimpleXMLElement::addChild
fn addChild(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const qname_s = try p.str(0, "qualifiedName");
    const value_s = try p.strOrNull(1, "value");
    const nsuri_s = try p.strOrNull(2, "namespace");
    if (qname_s.len == 0) {
        try throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($qualifiedName) must not be empty", .{label(ctx)});
        return error.RuntimeError;
    }
    const qname = try zstr(ctx, qname_s);
    const value: ?[:0]const u8 = if (value_s) |v| try zstr(ctx, v) else null;
    const nsuri: ?[:0]const u8 = if (nsuri_s) |v| try zstr(ctx, v) else null;
    const obj = thisObject(ctx).?;
    const sxe = try ensure(obj);
    var node = try getNode(ctx, sxe);
    if (sxe.iter.type == .attrlist) {
        try warn(ctx, "Cannot add element to attributes", .{});
        return NativeResult.scalar(.null);
    }
    node = try firstNode(ctx, sxe, node);
    const n = node orelse {
        try warn(ctx, "Cannot add child. Parent is not a permanent member of the XML tree", .{});
        return NativeResult.scalar(.null);
    };
    libxml.invalidateNodeListCacheFromDoc(n.doc);
    var prefix: [*c]c.xmlChar = null;
    var localname: [*c]c.xmlChar = c.xmlSplitQName2(qname.ptr, &prefix);
    const free_localname = localname != null;
    if (!free_localname) localname = @constCast(qname.ptr);
    defer {
        if (free_localname) c.xmlFree.?(localname);
        if (prefix != null) c.xmlFree.?(prefix);
    }
    const newnode: *c.xmlNode = c.xmlNewChild(n, null, localname, if (value) |v| v.ptr else null) orelse return NativeResult.scalar(.null);
    if (nsuri) |uri| {
        if (uri.len == 0) {
            newnode.ns = null;
            _ = c.xmlNewNs(newnode, uri.ptr, prefix);
        } else {
            var nsptr = c.xmlSearchNsByHref(n.doc, n, uri.ptr);
            if (nsptr == null) nsptr = c.xmlNewNs(newnode, uri.ptr, prefix);
            newnode.ns = nsptr;
        }
    }
    var retprefix: ?[]const u8 = null;
    if ((prefix != null or nsuri != null) and newnode.ns != null and newnode.ns.*.prefix != null) retprefix = span(newnode.ns.*.prefix);
    return NativeResult.borrowed(try nodeAsZval(ctx, obj, newnode, .none, span(localname), retprefix, true));
}

// SimpleXMLElement::addAttribute
fn addAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const qname_s = try p.str(0, "qualifiedName");
    const value = try zstr(ctx, try p.str(1, "value"));
    const nsuri_s = try p.strOrNull(2, "namespace");
    if (qname_s.len == 0) {
        try throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($qualifiedName) must not be empty", .{label(ctx)});
        return error.RuntimeError;
    }
    const qname = try zstr(ctx, qname_s);
    const nsuri: ?[:0]const u8 = if (nsuri_s) |v| try zstr(ctx, v) else null;
    const sxe = try thisSxe(ctx);
    var node = try getNode(ctx, sxe);
    node = try firstNode(ctx, sxe, node);
    if (node) |n| if (n.type != c.XML_ELEMENT_NODE) {
        node = nn(n.parent);
    };
    const n = node orelse {
        try warn(ctx, "Unable to locate parent Element", .{});
        return NativeResult.scalar(.null);
    };
    var prefix: [*c]c.xmlChar = null;
    var localname: [*c]c.xmlChar = c.xmlSplitQName2(qname.ptr, &prefix);
    const free_localname = localname != null;
    defer {
        if (free_localname) c.xmlFree.?(localname);
        if (prefix != null) c.xmlFree.?(prefix);
    }
    if (!free_localname) {
        if (nsuri != null and nsuri.?.len > 0) {
            try warn(ctx, "Attribute requires prefix for namespace", .{});
            return NativeResult.scalar(.null);
        }
        localname = @constCast(qname.ptr);
    }
    const existing = c.xmlHasNsProp(n, localname, if (nsuri) |u| u.ptr else null);
    if (existing != null and existing.*.type != c.XML_ATTRIBUTE_DECL) {
        try warn(ctx, "Attribute already exists", .{});
        return NativeResult.scalar(.null);
    }
    var nsptr: ?*c.xmlNs = null;
    if (nsuri) |uri| {
        nsptr = c.xmlSearchNsByHref(n.doc, n, uri.ptr);
        if (nsptr == null) nsptr = c.xmlNewNs(n, uri.ptr, prefix);
    }
    _ = c.xmlNewNsProp(n, nsptr, localname, value.ptr);
    return NativeResult.scalar(.null);
}

// SimpleXMLElement::__toString
fn toString(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const obj = thisObject(ctx).?;
    const contents = try castContents(ctx, obj) orelse return NativeResult.literal("");
    defer ctx.allocator.free(contents);
    return NativeResult.copyString(ctx.allocator, contents) catch error.OutOfMemory;
}

// SimpleXMLElement::count
fn methodCount(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const sxe = try thisSxe(ctx);
    return NativeResult.scalar(.{ .int = try countElementsHelper(ctx, sxe) });
}

fn methodRewind(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    _ = try resetIterator(ctx, try thisSxe(ctx));
    return NativeResult.scalar(.null);
}

fn methodValid(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const sxe = try thisSxe(ctx);
    return NativeResult.scalar(.{ .bool = sxe.iter.data != null });
}

fn notInitialized(ctx: *NativeContext) RuntimeError!NativeResult {
    try throwErr(ctx, "Error", "Iterator not initialized or already consumed");
    return error.RuntimeError;
}

fn methodCurrent(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const sxe = try thisSxe(ctx);
    const d = sxe.iter.data orelse return notInitialized(ctx);
    return NativeResult.share(.{ .object = d });
}

fn methodKey(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const sxe = try thisSxe(ctx);
    const d = sxe.iter.data orelse return notInitialized(ctx);
    const intern = fetch(d) orelse return notInitialized(ctx);
    const curnode = nodeOf(intern) orelse return notInitialized(ctx);
    return NativeResult.copyString(ctx.allocator, span(curnode.name)) catch error.OutOfMemory;
}

fn methodNext(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    try moveForwardIterator(ctx, try thisSxe(ctx));
    return NativeResult.scalar(.null);
}

fn methodHasChildren(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const sxe = try thisSxe(ctx);
    const d = sxe.iter.data orelse return NativeResult.scalar(.{ .bool = false });
    if (sxe.iter.type == .attrlist) return NativeResult.scalar(.{ .bool = false });
    const child = try ensure(d);
    var node = try getNode(ctx, child);
    if (node) |n| node = nn(n.children);
    while (node) |n| : (node = nn(n.next)) {
        if (n.type == c.XML_ELEMENT_NODE) break;
    }
    return NativeResult.scalar(.{ .bool = node != null });
}

fn methodGetChildren(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const sxe = try thisSxe(ctx);
    const d = sxe.iter.data orelse return NativeResult.scalar(.null);
    if (sxe.iter.type == .attrlist) return NativeResult.scalar(.null);
    return NativeResult.share(.{ .object = d });
}

// ---------------------------------------------------------------- loading

// zpp "C!": a class derived from SimpleXMLElement, autoloaded when unknown
fn classArg(ctx: *NativeContext, a: []const Value, i: usize, pname: []const u8) RuntimeError![]const u8 {
    if (i >= a.len or a[i] == .null) return class_element;
    const v = a[i];
    if (v != .string) {
        try throwFmt(ctx, "TypeError", "{s}(): Argument #{d} (${s}) must be a valid class name or null, {s} given", .{ label(ctx), i + 1, pname, v.valueName() });
        return error.RuntimeError;
    }
    const name = v.string.bytes();
    ctx.vm.tryAutoload(name) catch |err| if (ctx.vm.pending_exception == null) return err;
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (ctx.vm.classes.getKey(name)) |declared| if (ctx.vm.isInstanceOf(declared, class_element)) return declared;
    try throwFmt(ctx, "TypeError", "{s}(): Argument #{d} (${s}) must be a class name derived from SimpleXMLElement or null, \"{s}\" given", .{ label(ctx), i + 1, pname, name });
    return error.RuntimeError;
}

// ZEND_LONG_EXCEEDS_INT
fn exceedsInt(v: i64) bool {
    return v < std.math.minInt(c_int) or v > std.math.maxInt(c_int);
}

fn newRootObject(ctx: *NativeContext, ce: []const u8, docp: *c.xmlDoc, ns: []const u8, isprefix: bool) RuntimeError!NativeResult {
    const obj = try ctx.createObject(ce);
    const sxe = try ensure(obj);
    if (ns.len > 0) sxe.iter.nsprefix = try dupName(ns);
    sxe.iter.isprefix = isprefix;
    _ = libxml.incrementDocRef(&sxe.nobj, docp);
    if (c.xmlDocGetRootElement(docp)) |root| _ = libxml.incrementNodePtr(&sxe.nobj, root, null);
    return NativeResult.borrowed(.{ .object = obj });
}

// simplexml_load_file
fn loadFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const filename = try zstr(ctx, try p.path(0, "filename"));
    const ce = try classArg(ctx, a, 1, "class_name");
    const options = try p.optLong(2, "options", 0);
    const ns = try p.optStr(3, "namespace_or_prefix", "");
    const isprefix = try p.boolean(4, "is_prefix", false);
    if (exceedsInt(options)) {
        try throwFmt(ctx, "ValueError", "{s}(): Argument #3 ($options) is too large", .{label(ctx)});
        return error.RuntimeError;
    }
    const saved = libxml.sanitizeGlobals();
    const docp = c.xmlReadFile(filename.ptr, null, @intCast(options));
    libxml.restoreGlobals(saved);
    const doc = docp orelse return NativeResult.scalar(.{ .bool = false });
    return newRootObject(ctx, ce, doc, ns, isprefix);
}

// ZEND_SIZE_T_INT_OVFL
fn sizeIntOvfl(n: usize) bool {
    return n > std.math.maxInt(c_int);
}

// simplexml_load_string
fn loadString(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const data = try p.str(0, "data");
    const ce = try classArg(ctx, a, 1, "class_name");
    const options = try p.optLong(2, "options", 0);
    const ns = try p.optStr(3, "namespace_or_prefix", "");
    const isprefix = try p.boolean(4, "is_prefix", false);
    if (sizeIntOvfl(data.len)) {
        try throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($data) is too long", .{label(ctx)});
        return error.RuntimeError;
    }
    if (sizeIntOvfl(ns.len)) {
        try throwFmt(ctx, "ValueError", "{s}(): Argument #4 ($namespace_or_prefix) is too long", .{label(ctx)});
        return error.RuntimeError;
    }
    if (exceedsInt(options)) {
        try throwFmt(ctx, "ValueError", "{s}(): Argument #3 ($options) is too large", .{label(ctx)});
        return error.RuntimeError;
    }
    const saved = libxml.sanitizeGlobals();
    const docp = c.xmlReadMemory(data.ptr, @intCast(data.len), null, null, @intCast(options));
    libxml.restoreGlobals(saved);
    const doc = docp orelse return NativeResult.scalar(.{ .bool = false });
    return newRootObject(ctx, ce, doc, ns, isprefix);
}

// SimpleXMLElement::__construct
fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const data = try p.path(0, "data");
    const options = try p.optLong(1, "options", 0);
    const is_url = try p.boolean(2, "dataIsURL", false);
    const ns = try p.optStr(3, "namespaceOrPrefix", "");
    const isprefix = try p.boolean(4, "isPrefix", false);
    if (sizeIntOvfl(data.len)) {
        try throwFmt(ctx, "Exception", "{s}(): Argument #1 ($data) is too long", .{label(ctx)});
        return error.RuntimeError;
    }
    if (sizeIntOvfl(ns.len)) {
        try throwFmt(ctx, "Exception", "{s}(): Argument #4 ($namespaceOrPrefix) is too long", .{label(ctx)});
        return error.RuntimeError;
    }
    if (exceedsInt(options)) {
        try throwFmt(ctx, "Exception", "{s}(): Argument #2 ($options) is invalid", .{label(ctx)});
        return error.RuntimeError;
    }
    const data_z = try zstr(ctx, data);
    const saved = libxml.sanitizeGlobals();
    const docp = if (is_url) c.xmlReadFile(data_z.ptr, null, @intCast(options)) else c.xmlReadMemory(data.ptr, @intCast(data.len), null, null, @intCast(options));
    libxml.restoreGlobals(saved);
    const doc = docp orelse {
        // a failure an io callback raised wins
        if (libxml.takeDeferredError()) |err| return err;
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        try throwErr(ctx, "Exception", "String could not be parsed as XML");
        return error.RuntimeError;
    };
    const sxe = try thisSxe(ctx);
    freeIterXpath(ctx.vm, sxe);
    if (ns.len > 0) sxe.iter.nsprefix = try dupName(ns);
    sxe.iter.isprefix = isprefix;
    _ = libxml.incrementDocRef(&sxe.nobj, doc);
    if (c.xmlDocGetRootElement(doc)) |root| _ = libxml.incrementNodePtr(&sxe.nobj, root, null);
    return NativeResult.scalar(.null);
}

// simplexml_import_dom
fn importDom(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    if (!p.has(0) or a[0] != .object) {
        try throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($node) must be of type object, {s} given", .{ label(ctx), if (p.has(0)) a[0].valueName() else "null" });
        return error.RuntimeError;
    }
    const ce = try classArg(ctx, a, 1, "class_name");
    var nodep = libxml.importNode(ctx.vm, a[0]) orelse {
        try throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($node) must be a valid XML node", .{label(ctx)});
        return error.RuntimeError;
    };
    if (nodep.doc == null) {
        try warn(ctx, "Imported Node must have associated Document", .{});
        return NativeResult.scalar(.null);
    }
    if (nodep.type == c.XML_DOCUMENT_NODE or nodep.type == c.XML_HTML_DOCUMENT_NODE) {
        nodep = c.xmlDocGetRootElement(@ptrCast(nodep)) orelse {
            try warn(ctx, "Invalid Nodetype to import", .{});
            return NativeResult.scalar(.null);
        };
    }
    if (nodep.type != c.XML_ELEMENT_NODE) {
        try warn(ctx, "Invalid Nodetype to import", .{});
        return NativeResult.scalar(.null);
    }
    const source = libxml.nodeObjectOf(a[0].object);
    const obj = try ctx.createObject(ce);
    const sxe = try ensure(obj);
    if (source) |s| sxe.nobj.document = s.document;
    _ = libxml.incrementDocRef(&sxe.nobj, nodep.doc);
    _ = libxml.incrementNodePtr(&sxe.nobj, nodep, null);
    return NativeResult.borrowed(.{ .object = obj });
}

// ---------------------------------------------------------------- registration

// every native runs with libxml set up for this vm and turns a failure its
// libxml calls left pending into a throw
fn wrap(comptime f: NativeFn) NativeFn {
    return struct {
        fn call(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const r = f(ctx, a) catch |err| {
                _ = libxml.takeDeferredError();
                return err;
            };
            if (libxml.takeDeferredError()) |err| {
                if (r.value == .string) r.value.string.release();
                return err;
            }
            return r;
        }
    }.call;
}

pub const entries = .{
    .{ "simplexml_load_file", wrap(loadFile) },
    .{ "simplexml_load_string", wrap(loadString) },
    .{ "simplexml_import_dom", wrap(importDom) },
};

const methods = [_]struct { []const u8, NativeFn }{
    .{ "xpath", xpath },
    .{ "registerXPathNamespace", registerXPathNamespace },
    .{ "asXML", asXML },
    .{ "saveXML", asXML },
    .{ "getNamespaces", getNamespaces },
    .{ "getDocNamespaces", getDocNamespaces },
    .{ "children", children },
    .{ "attributes", attributes },
    .{ "__construct", construct },
    .{ "addChild", addChild },
    .{ "addAttribute", addAttribute },
    .{ "getName", getName },
    .{ "__toString", toString },
    .{ "__debugInfo", debugInfo },
    .{ "count", methodCount },
    .{ "rewind", methodRewind },
    .{ "valid", methodValid },
    .{ "current", methodCurrent },
    .{ "key", methodKey },
    .{ "next", methodNext },
    .{ "hasChildren", methodHasChildren },
    .{ "getChildren", methodGetChildren },
};

const hidden = [_]struct { []const u8, NativeFn }{
    .{ "__prop_read", propRead },
    .{ "__prop_write", propWrite },
    .{ "__prop_has", propHas },
    .{ "__prop_unset", propUnset },
    .{ "__prop_ptr", propPtr },
};

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    libxml.registerExport(class_element, exportNode, nodeObjectOf);
    var def = ClassDef{
        .name = class_element,
        .native_cleanup = cleanupHook,
        .native_free = freeHook,
        .native_clone = cloneHook,
        .native_cast = castHook,
        .native_binop = compareHook,
        .native_properties = propertiesHook,
        .native_read_dimension = readDimension,
        .native_write_dimension = writeDimension,
        .native_has_dimension = hasDimension,
        .native_unset_dimension = unsetDimension,
        .native_object_props = true,
    };
    try def.interfaces.append(a, "Stringable");
    try def.interfaces.append(a, "Countable");
    try def.interfaces.append(a, "RecursiveIterator");
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, class_element ++ "::" ++ m[0], wrap(m[1]));
    }
    inline for (hidden) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .hidden = true });
        try vm.native_fns.put(a, class_element ++ "::" ++ m[0], wrap(m[1]));
    }
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, class_element, def);

    var it_def = ClassDef{ .name = class_iterator, .parent = class_element };
    it_def.slot_layout = try vm.buildSlotLayout(&it_def);
    try vm.classes.put(a, class_iterator, it_def);
}

// a libxml call whose result type changed between versions (void on 2.9,
// int on 2.15)
fn discard(_: anytype) void {}

// the element iteration php's get_iterator handlers do: whether an element
// object's iteration has no current element (its iterator's current data
// and key are NULL then, where the methods throw)
pub fn iteratorExhausted(vm: *VM, obj: *PhpObject) bool {
    if (!vm.isInstanceOf(obj.class_name, class_element)) return false;
    const sxe = fetch(obj) orelse return true;
    return sxe.iter.data == null;
}
