// php's ext/dom/element.c: DOMElement

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const tree = @import("parentnode/tree.zig");
const node = @import("node.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

fn thrown() RuntimeError!NativeResult {
    return error.RuntimeError;
}

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name_s = try p.str(0, "qualifiedName");
    const value: ?[]const u8 = if (p.has(1)) try p.strOrNull(1, "value") else null;
    const uri: []const u8 = if (p.has(2)) try p.str(2, "namespace") else "";
    const name = try dom.zstr(ctx, name_s);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, true);
        return thrown();
    }
    var nodep: ?*c.xmlNode = null;
    if (uri.len > 0) {
        var q: dom.QName = .{};
        defer q.free();
        var errorcode = dom.checkQName(name, &q, uri.len, name_s.len);
        if (errorcode == .none) {
            nodep = c.xmlNewDocNode(null, null, q.localname, null);
            if (nodep) |n| {
                const uri_z = try dom.zstr(ctx, uri);
                const nsptr = dom.getNs(n, uri_z.ptr, &errorcode, q.prefix);
                c.xmlSetNs(n, nsptr);
            }
        }
        if (errorcode != .none) {
            if (nodep) |n| c.xmlFreeNode(n);
            try dom.throwError(ctx, errorcode, true);
            return thrown();
        }
    } else {
        // without a namespace there can't be a prefix
        var prefix: [*c]c.xmlChar = null;
        const localname = c.xmlSplitQName2(name.ptr, &prefix);
        if (prefix != null) {
            c.xmlFree.?(localname);
            c.xmlFree.?(prefix);
            try dom.throwError(ctx, .namespace, true);
            return thrown();
        }
        nodep = c.xmlNewDocNode(null, null, name.ptr, null);
    }
    const n = nodep orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    if (value) |v| if (v.len > 0) {
        const vz = try dom.zstr(ctx, v);
        _ = c.xmlNodeSetContentLen(n, vz.ptr, @intCast(@min(v.len, std.math.maxInt(c_int))));
    };
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (dom.getNode(i) != null) libxml.nodeDecrementResource(&i.nobj);
    _ = libxml.incrementNodePtr(&i.nobj, n, &i.nobj);
    return dom.null_result;
}

pub fn tagNameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return dom.nodeNameAttributeOrElement(ctx, nodep, false);
}

fn reflectedAttributeRead(ctx: *NativeContext, i: *DomObject, name: [*:0]const u8) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    const content = c.xmlGetNoNsProp(nodep, name) orelse return dom.ownedString(ctx, "");
    defer c.xmlFree.?(content);
    return dom.ownedString(ctx, span(content));
}

fn reflectedAttributeWrite(ctx: *NativeContext, i: *DomObject, newval: Value, name: [*:0]const u8) RuntimeError!?*c.xmlAttr {
    const nodep = dom.getNode(i) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    libxml.invalidateNodeListCache(i.nobj.document);
    const v = try dom.zstr(ctx, if (newval == .string) newval.string.bytes() else "");
    return dom.setAttributeValue(nodep, null, name, v.ptr);
}

pub fn classNameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return reflectedAttributeRead(ctx, i, "class");
}

pub fn classNameWrite(ctx: *NativeContext, i: *DomObject, v: Value) RuntimeError!void {
    _ = try reflectedAttributeWrite(ctx, i, v, "class");
}

pub fn idRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return reflectedAttributeRead(ctx, i, "id");
}

pub fn idWrite(ctx: *NativeContext, i: *DomObject, v: Value) RuntimeError!void {
    const attr = try reflectedAttributeWrite(ctx, i, v, "id") orelse return;
    setAttributeId(attr, true, i.nobj.document);
}

pub fn schemaTypeInfoRead(_: *NativeContext, _: *DomObject) RuntimeError!Value {
    return .null;
}

// dom_get_attribute_or_nsdecl
fn getAttributeOrNsDecl(elem: *c.xmlNode, name: [:0]const u8) ?*c.xmlNode {
    var len: c_int = 0;
    const nqname = c.xmlSplitQName3(name.ptr, &len);
    if (nqname != null) {
        const ulen: usize = @intCast(len);
        if (std.mem.startsWith(u8, name, "xmlns:") and ulen + 1 == "xmlns:".len) {
            var ns: ?*c.xmlNs = elem.nsDef;
            while (ns) |n| : (ns = n.*.next) {
                if (c.xmlStrEqual(n.*.prefix, nqname) != 0) break;
            }
            return @ptrCast(ns);
        }
        const prefix = c.xmlStrndup(name.ptr, len);
        defer if (prefix != null) c.xmlFree.?(prefix);
        const ns = c.xmlSearchNs(elem.doc, elem, prefix);
        if (ns) |n| return @ptrCast(c.xmlHasNsProp(elem, nqname, n.*.href));
    } else if (std.mem.eql(u8, name, "xmlns")) {
        var ns: ?*c.xmlNs = elem.nsDef;
        while (ns) |n| : (ns = n.*.next) {
            if (n.*.prefix == null) return @ptrCast(n);
        }
        return null;
    }
    return @ptrCast(c.xmlHasNsProp(elem, name.ptr, null));
}

fn this(ctx: *NativeContext) RuntimeError!dom.NodeAndIntern {
    return dom.getThisObj(ctx);
}

pub fn getAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "qualifiedName"));
    const self = try this(ctx);
    const attr = getAttributeOrNsDecl(self.node, name) orelse return dom.strResult(ctx, "");
    switch (attr.type) {
        c.XML_ATTRIBUTE_NODE => {
            const value = c.xmlNodeListGetString(attr.doc, attr.children, 1) orelse return dom.strResult(ctx, "");
            defer c.xmlFree.?(value);
            return dom.cstrResult(ctx, value);
        },
        c.XML_NAMESPACE_DECL => {
            const ns: *c.xmlNs = @ptrCast(attr);
            if (ns.href == null) return dom.strResult(ctx, "");
            return dom.cstrResult(ctx, ns.href);
        },
        else => {
            const decl: *c.xmlAttribute = @ptrCast(attr);
            if (decl.defaultValue == null) return dom.strResult(ctx, "");
            return dom.cstrResult(ctx, decl.defaultValue);
        },
    }
}

pub fn getAttributeNames(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const self = try this(ctx);
    const arr = try ctx.createArray();
    var nsptr: ?*c.xmlNs = self.node.nsDef;
    while (nsptr) |ns| : (nsptr = ns.*.next) {
        if (ns.*.prefix == null) {
            try arr.appendCopiedString(ctx.allocator, "xmlns");
        } else {
            const s = try std.fmt.allocPrint(ctx.allocator, "xmlns:{s}", .{span(ns.*.prefix)});
            defer ctx.allocator.free(s);
            try arr.appendCopiedString(ctx.allocator, s);
        }
    }
    var attr: ?*c.xmlAttr = self.node.properties;
    while (attr) |at| : (attr = at.*.next) {
        const v = try dom.nodeNameAttributeOrElement(ctx, @ptrCast(at), false);
        defer v.string.release();
        try arr.append(ctx.allocator, v);
    }
    return NativeResult.borrowed(.{ .array = arr });
}

// dom_create_attribute
fn createAttribute(nodep: *c.xmlNode, name: [:0]const u8, value: [*:0]const u8) ?*c.xmlNode {
    if (std.mem.eql(u8, name, "xmlns")) return @ptrCast(c.xmlNewNs(nodep, value, null));
    return @ptrCast(c.xmlSetProp(nodep, name.ptr, value));
}

pub fn setAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name_s = try p.str(0, "qualifiedName");
    const value = try dom.zstr(ctx, try p.str(1, "value"));
    if (name_s.len == 0) return p.valueError(0, "qualifiedName", "must not be empty");
    const name = try dom.zstr(ctx, name_s);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, true);
        return thrown();
    }
    const self = try this(ctx);
    if (getAttributeOrNsDecl(self.node, name)) |attr| {
        switch (attr.type) {
            c.XML_ATTRIBUTE_NODE => {
                @import("attr.zig").valueWillChange(self.intern, @ptrCast(attr));
                dom.nodeListUnlink(attr.children);
            },
            c.XML_NAMESPACE_DECL => return dom.false_result,
            else => {},
        }
    }
    const attr = createAttribute(self.node, name, value.ptr) orelse return p.valueError(0, "qualifiedName", "must be a valid XML attribute");
    if (attr.type == c.XML_NAMESPACE_DECL) return dom.true_result;
    return dom.retObj(ctx, attr, self.intern);
}

// dom_deep_ns_redef
fn deepNsRedef(start: *c.xmlNode, ns_to_redefine: *c.xmlNs) void {
    const Item = struct { node: *c.xmlNode, defined: ?*c.xmlNs };
    var worklist: std.ArrayListUnmanaged(Item) = .empty;
    defer worklist.deinit(std.heap.c_allocator);
    worklist.append(std.heap.c_allocator, .{ .node = start, .defined = null }) catch return;
    while (worklist.pop()) |item| {
        var defined = item.defined;
        const cur = item.node;
        if (cur.ns == ns_to_redefine) {
            if (defined == null) defined = c.xmlNewNs(cur, ns_to_redefine.href, ns_to_redefine.prefix);
            cur.ns = defined;
        }
        var attr: ?*c.xmlAttr = cur.properties;
        while (attr) |at| : (attr = at.*.next) {
            if (at.*.ns == ns_to_redefine) {
                if (defined == null) defined = c.xmlNewNs(cur, ns_to_redefine.href, ns_to_redefine.prefix);
                at.*.ns = defined;
            }
        }
        var child: ?*c.xmlNode = cur.children;
        while (child) |ch| : (child = ch.*.next) {
            if (ch.*.type != c.XML_ELEMENT_NODE) continue;
            worklist.append(std.heap.c_allocator, .{ .node = ch, .defined = defined }) catch return;
        }
    }
}

// dom_remove_attribute
fn removeAttributeNode(thisp: *c.xmlNode, attrp: *c.xmlNode, document: ?*libxml.RefObj) bool {
    switch (attrp.type) {
        c.XML_ATTRIBUTE_NODE => {
            if (dom.objectGetData(attrp) == null) {
                dom.nodeListUnlink(attrp.children);
                c.xmlUnlinkNode(attrp);
                c.xmlFreeProp(@ptrCast(attrp));
            } else {
                c.xmlUnlinkNode(attrp);
            }
        },
        c.XML_NAMESPACE_DECL => {
            // removed, but a fake namespace node may still point at it
            const ns: *c.xmlNs = @ptrCast(attrp);
            if (thisp.nsDef == ns) {
                thisp.nsDef = ns.next;
            } else if (@as(?*c.xmlNs, thisp.nsDef)) |first| {
                var prev = first;
                var cur: ?*c.xmlNs = prev.next;
                while (cur) |cu| {
                    if (cu == ns) {
                        prev.next = cu.next;
                        break;
                    }
                    prev = cu;
                    cur = cu.next;
                }
            } else {
                return true;
            }
            ns.next = null;
            libxml.setOldNs(thisp.doc, ns);
            deepNsRedef(thisp, ns);
        },
        c.XML_ATTRIBUTE_DECL => return false,
        else => {},
    }
    libxml.invalidateNodeListCache(document);
    return true;
}

pub fn removeAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "qualifiedName"));
    const self = try this(ctx);
    const attrp = getAttributeOrNsDecl(self.node, name) orelse return dom.false_result;
    return dom.boolResult(removeAttributeNode(self.node, attrp, self.intern.nobj.document));
}

pub fn getAttributeNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "qualifiedName"));
    const self = try this(ctx);
    const attrp = getAttributeOrNsDecl(self.node, name) orelse return dom.false_result;
    if (attrp.type == c.XML_NAMESPACE_DECL) {
        // the parent outlives its fake child
        self.intern.obj().retain();
        return NativeResult.borrowed(try dom.createFakeNamespaceDecl(ctx, self.node, @ptrCast(attrp), self.intern));
    }
    return dom.retObj(ctx, attrp, self.intern);
}

fn setAttributeNodeCommon(ctx: *NativeContext, a: []const Value, use_ns: bool) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).object(0, "attr", "DOMAttr");
    const self = try this(ctx);
    const nodep = self.node;
    const attr_got = try dom.getObj(ctx, node_obj);
    const attrp: *c.xmlAttr = @ptrCast(attr_got.node);
    if (!(attrp.doc == null or attrp.doc == nodep.doc)) {
        try dom.throwError(ctx, .wrong_document, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    const nsp = attrp.ns;
    var existattrp: ?*c.xmlAttr = if (use_ns and nsp != null)
        c.xmlHasNsProp(nodep, attrp.name, nsp.*.href)
    else if (nsp == null)
        c.xmlHasNsProp(nodep, attrp.name, null)
    else
        c.xmlHasProp(nodep, attrp.name);
    if (existattrp) |e| if (e.*.type == c.XML_ATTRIBUTE_DECL) {
        existattrp = null;
    };
    if (existattrp) |e| {
        if (dom.objectGetData(@ptrCast(e))) |oldobj| {
            if (dom.getNode(oldobj) == @as(*c.xmlNode, @ptrCast(attrp))) return dom.null_result;
        }
        c.xmlUnlinkNode(@ptrCast(e));
    }
    if (attrp.parent != null) c.xmlUnlinkNode(@ptrCast(attrp));
    if (attrp.doc == null and nodep.doc != null) {
        if (self.intern.nobj.document) |d| dom.setDocumentRefPointersAttr(attrp, d);
    }
    _ = c.xmlAddChild(nodep, @ptrCast(attrp));
    dom.markIdsModified(self.intern.nobj.document);
    node.reconcileAttributeNamespaceAfterInsertion(attrp);
    if (existattrp) |e| return dom.retObj(ctx, @ptrCast(e), self.intern);
    return dom.null_result;
}

pub fn setAttributeNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return setAttributeNodeCommon(ctx, a, false);
}

pub fn setAttributeNodeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return setAttributeNodeCommon(ctx, a, true);
}

pub fn removeAttributeNodeMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).object(0, "attr", "DOMAttr");
    const self = try this(ctx);
    const attrp = (try dom.getObj(ctx, node_obj)).node;
    if (attrp.parent != self.node) {
        try dom.throwError(ctx, .not_found, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    libxml.invalidateNodeListCache(self.intern.nobj.document);
    c.xmlUnlinkNode(attrp);
    return dom.retObj(ctx, attrp, self.intern);
}

// "P": a path string, no NUL bytes
fn pathArg(ctx: *NativeContext, p: dom.Args, idx: usize, name: []const u8) RuntimeError![]const u8 {
    _ = ctx;
    return p.path(idx, name);
}

pub fn getElementsByTagName(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name = try pathArg(ctx, p, 0, "qualifiedName");
    if (name.len > std.math.maxInt(c_int)) return p.valueError(0, "qualifiedName", "is too long");
    const i = try dom.thisIntern(ctx);
    return NativeResult.borrowed(try node.newMap(ctx, "DOMNodeList", i, null, name, null, &obj_map.by_tag_name));
}

pub fn getElementsByTagNameNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri: []const u8 = if (a.len > 0 and a[0] == .null) "" else try pathArg(ctx, p, 0, "namespace");
    const name = try pathArg(ctx, p, 1, "localName");
    const i = try dom.thisIntern(ctx);
    return NativeResult.borrowed(try node.newMap(ctx, "DOMNodeList", i, null, name, uri, &obj_map.by_tag_name));
}

// dom_get_attribute_ns: the value and whether it is a libxml copy
fn getAttributeNs(ctx: *NativeContext, elemp: *c.xmlNode, uri: ?[]const u8, name: []const u8) RuntimeError!?struct { value: [*c]const u8, free: bool } {
    const name_z = try dom.zstr(ctx, name);
    const uri_z: ?[*:0]const u8 = if (uri) |u| (try dom.zstr(ctx, u)).ptr else null;
    if (c.xmlGetNsProp(elemp, name_z.ptr, uri_z)) |strattr| return .{ .value = strattr, .free = true };
    if (uri != null and std.mem.eql(u8, uri.?, dom.DOM_XMLNS_NS_URI)) {
        const nsptr = dom.getNsDecl(elemp, name) orelse return null;
        return .{ .value = nsptr.href, .free = false };
    }
    return null;
}

pub fn getAttributeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name = try p.str(1, "localName");
    const self = try this(ctx);
    const result = try getAttributeNs(ctx, self.node, uri, name) orelse return dom.strResult(ctx, "");
    defer if (result.free) c.xmlFree.?(@constCast(result.value));
    return dom.cstrResult(ctx, result.value);
}

fn setAttributeNsLegacy(ctx: *NativeContext, i: *DomObject, elemp: *c.xmlNode, uri: ?[]const u8, name_s: []const u8, value: [:0]const u8) RuntimeError!void {
    if (name_s.len == 0) {
        return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #2 ($qualifiedName) must not be empty", .{dom.label(ctx)});
    }
    const name = try dom.zstr(ctx, name_s);
    const uri_len: usize = if (uri) |u| u.len else 0;
    var stricterror = dom.strictError(i.nobj.document);
    var q: dom.QName = .{};
    defer q.free();
    var errorcode = dom.checkQName(name, &q, uri_len, name_s.len);
    if (errorcode == .none) {
        dom.markIdsModified(i.nobj.document);
        if (uri_len > 0) {
            const uri_z = try dom.zstr(ctx, uri.?);
            const existing: ?*c.xmlNode = @ptrCast(c.xmlHasNsProp(elemp, q.localname, uri_z.ptr));
            if (existing) |e| if (e.type != c.XML_ATTRIBUTE_DECL) dom.nodeListUnlink(e.children);
            var is_xmlns = false;
            var nsptr: ?*c.xmlNs = null;
            const prefix = q.pre();
            if (((prefix != null and std.mem.eql(u8, prefix.?, "xmlns")) or (prefix == null and std.mem.eql(u8, q.local(), "xmlns"))) and std.mem.eql(u8, uri.?, dom.DOM_XMLNS_NS_URI)) {
                is_xmlns = true;
                nsptr = if (prefix == null) dom.getNsDecl(elemp, null) else dom.getNsDecl(elemp, q.local());
            } else {
                nsptr = c.xmlSearchNsByHref(elemp.doc, elemp, uri_z.ptr);
                if (nsptr) |n| if (n.*.prefix == null) {
                    var tmp: ?*c.xmlNs = n.*.next;
                    while (tmp) |t| : (tmp = t.*.next) {
                        if (t.*.prefix != null and t.*.href != null and std.mem.eql(u8, span(t.*.href), uri.?)) {
                            nsptr = t;
                            break;
                        }
                    }
                    if (tmp == null) nsptr = dom.getNsResolvePrefixConflict(elemp, @ptrCast(n.*.href));
                };
            }
            if (nsptr == null) {
                if (is_xmlns) {
                    _ = c.xmlNewNs(elemp, value.ptr, if (prefix == null) null else q.localname);
                } else {
                    nsptr = dom.getNs(elemp, uri_z.ptr, &errorcode, q.prefix);
                }
                _ = c.xmlReconciliateNs(elemp.doc, elemp);
            } else if (is_xmlns) {
                if (nsptr.?.href != null) c.xmlFree.?(@ptrCast(@constCast(nsptr.?.href)));
                nsptr.?.href = c.xmlStrdup(value.ptr);
            }
            if (errorcode == .none and !is_xmlns) _ = c.xmlSetNsProp(elemp, nsptr, q.localname, value.ptr);
        } else {
            if (c.xmlValidateName(q.localname, 0) != 0) {
                errorcode = .invalid_character;
                stricterror = true;
            } else {
                const attr = c.xmlHasProp(elemp, q.localname);
                if (attr) |at| if (at.*.type != c.XML_ATTRIBUTE_DECL) dom.nodeListUnlink(at.*.children);
                _ = c.xmlSetProp(elemp, q.localname, value.ptr);
            }
        }
    }
    if (errorcode != .none) try dom.throwError(ctx, errorcode, stricterror);
}

pub fn setAttributeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name = try p.str(1, "qualifiedName");
    const value = try dom.zstr(ctx, try p.str(2, "value"));
    const self = try this(ctx);
    try setAttributeNsLegacy(ctx, self.intern, self.node, uri, name, value);
    return dom.null_result;
}

fn removeEliminatedNsSingle(n: *c.xmlNode, eliminated: *c.xmlNs) void {
    if (n.ns == eliminated) n.ns = null;
    var attr: ?*c.xmlAttr = n.properties;
    while (attr) |at| : (attr = at.*.next) {
        if (at.*.ns == eliminated) at.*.ns = null;
    }
}

fn removeEliminatedNs(start: *c.xmlNode, eliminated: *c.xmlNs) void {
    removeEliminatedNsSingle(start, eliminated);
    var cur: ?*c.xmlNode = start.children;
    while (cur) |n| {
        if (n.type == c.XML_ELEMENT_NODE) removeEliminatedNsSingle(n, eliminated);
        cur = dom.nextInTreeOrder(n, start);
    }
}

// dom_eliminate_ns
fn eliminateNs(nodep: *c.xmlNode, nsptr: *c.xmlNs) void {
    if (nsptr.href != null) {
        c.xmlFree.?(@ptrCast(@constCast(nsptr.href)));
        nsptr.href = null;
    }
    if (nsptr.prefix != null) {
        c.xmlFree.?(@ptrCast(@constCast(nsptr.prefix)));
        nsptr.prefix = null;
    }
    var current: ?*c.xmlNs = nodep.nsDef;
    if (current == nsptr) {
        nodep.nsDef = nsptr.next;
    } else {
        while (current) |cur| : (current = cur.*.next) {
            if (cur.*.next == nsptr) {
                cur.*.next = nsptr.next;
                break;
            }
        }
    }
    nsptr.next = null;
    libxml.setOldNs(nodep.doc, nsptr);
    removeEliminatedNs(nodep, nsptr);
}

pub fn removeAttributeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name = try p.str(1, "localName");
    const self = try this(ctx);
    const nodep = self.node;
    const name_z = try dom.zstr(ctx, name);
    const uri_z: ?[*:0]const u8 = if (uri) |u| (try dom.zstr(ctx, u)).ptr else null;
    const attrp = c.xmlHasNsProp(nodep, name_z.ptr, uri_z);
    if (dom.getNsDecl(nodep, name)) |nsptr| {
        if (c.xmlStrEqual(uri_z, nsptr.href) != 0) {
            eliminateNs(nodep, nsptr);
            libxml.invalidateNodeListCache(self.intern.nobj.document);
        } else {
            return dom.null_result;
        }
    }
    if (attrp) |at| if (at.*.type != c.XML_ATTRIBUTE_DECL) {
        if (dom.objectGetData(@ptrCast(at)) == null) {
            dom.nodeListUnlink(at.*.children);
            c.xmlUnlinkNode(@ptrCast(at));
            c.xmlFreeProp(at);
        } else {
            c.xmlUnlinkNode(@ptrCast(at));
        }
        libxml.invalidateNodeListCache(self.intern.nobj.document);
    };
    return dom.null_result;
}

pub fn getAttributeNodeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name = try p.str(1, "localName");
    const self = try this(ctx);
    const name_z = try dom.zstr(ctx, name);
    const uri_z: ?[*:0]const u8 = if (uri) |u| (try dom.zstr(ctx, u)).ptr else null;
    const attrp = c.xmlHasNsProp(self.node, name_z.ptr, uri_z) orelse {
        if (uri != null and std.mem.eql(u8, uri.?, dom.DOM_XMLNS_NS_URI)) {
            if (dom.getNsDecl(self.node, name)) |nsptr| {
                self.intern.obj().retain();
                return NativeResult.borrowed(try dom.createFakeNamespaceDecl(ctx, self.node, nsptr, self.intern));
            }
        }
        return dom.null_result;
    };
    return dom.retObj(ctx, @ptrCast(attrp), self.intern);
}

pub fn hasAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "qualifiedName"));
    const self = try this(ctx);
    return dom.boolResult(getAttributeOrNsDecl(self.node, name) != null);
}

pub fn hasAttributeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name = try p.str(1, "localName");
    const self = try this(ctx);
    const result = try getAttributeNs(ctx, self.node, uri, name) orelse return dom.false_result;
    if (result.free) c.xmlFree.?(@constCast(result.value));
    return dom.true_result;
}

// php_set_attribute_id
fn setAttributeId(attrp: *c.xmlAttr, is_id: bool, document: ?*libxml.RefObj) void {
    if (is_id and attrp.atype != c.XML_ATTRIBUTE_ID) {
        attrp.atype = c.XML_ATTRIBUTE_ID;
    } else if (!is_id and attrp.atype == c.XML_ATTRIBUTE_ID) {
        _ = c.xmlRemoveID(attrp.doc, attrp);
        attrp.atype = 0;
    }
    dom.markIdsModified(document);
}

pub fn setIdAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name = try dom.zstr(ctx, try p.str(0, "qualifiedName"));
    const is_id = try p.boolean(1, "isId", false);
    const self = try this(ctx);
    const attrp = c.xmlHasNsProp(self.node, name.ptr, null);
    if (attrp == null or attrp.?.*.type == c.XML_ATTRIBUTE_DECL) {
        try dom.throwError(ctx, .not_found, dom.strictError(self.intern.nobj.document));
    } else {
        setAttributeId(attrp.?, is_id, self.intern.nobj.document);
    }
    return dom.null_result;
}

pub fn setIdAttributeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try dom.zstr(ctx, try p.str(0, "namespace"));
    const name = try dom.zstr(ctx, try p.str(1, "qualifiedName"));
    const is_id = try p.boolean(2, "isId", false);
    const self = try this(ctx);
    const attrp = c.xmlHasNsProp(self.node, name.ptr, uri.ptr);
    if (attrp == null or attrp.?.*.type == c.XML_ATTRIBUTE_DECL) {
        try dom.throwError(ctx, .not_found, dom.strictError(self.intern.nobj.document));
    } else {
        setAttributeId(attrp.?, is_id, self.intern.nobj.document);
    }
    return dom.null_result;
}

pub fn setIdAttributeNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const node_obj = try p.object(0, "attr", "DOMAttr");
    const is_id = try p.boolean(1, "isId", false);
    const self = try this(ctx);
    const attrp: *c.xmlAttr = @ptrCast((try dom.getObj(ctx, node_obj)).node);
    if (attrp.parent != self.node) {
        try dom.throwError(ctx, .not_found, dom.strictError(self.intern.nobj.document));
    } else {
        setAttributeId(attrp, is_id, self.intern.nobj.document);
    }
    return dom.null_result;
}

const Where = enum { before_begin, after_begin, before_end, after_end };

fn whereFromString(s: []const u8) ?Where {
    if (std.ascii.eqlIgnoreCase(s, "beforebegin")) return .before_begin;
    if (std.ascii.eqlIgnoreCase(s, "afterbegin")) return .after_begin;
    if (std.ascii.eqlIgnoreCase(s, "beforeend")) return .before_end;
    if (std.ascii.eqlIgnoreCase(s, "afterend")) return .after_end;
    return null;
}

const InsertResult = enum { none, ok, failed };

// dom_insert_adjacent
fn insertAdjacent(ctx: *NativeContext, where: Where, thisp: *c.xmlNode, this_intern: *DomObject, otherp: *c.xmlNode) RuntimeError!InsertResult {
    const doc = this_intern.nobj.document;
    switch (where) {
        .before_begin => {
            const parent: *c.xmlNode = thisp.parent orelse return .none;
            if (!@import("document.zig").adoptNode(otherp, this_intern, thisp.doc)) return .failed;
            if (!try tree.preInsert(ctx, doc, otherp, parent, thisp)) return .failed;
        },
        .after_begin => {
            if (!@import("document.zig").adoptNode(otherp, this_intern, thisp.doc)) return .failed;
            if (!try tree.preInsert(ctx, doc, otherp, thisp, thisp.children)) return .failed;
        },
        .before_end => {
            if (!@import("document.zig").adoptNode(otherp, this_intern, thisp.doc)) return .failed;
            if (!try tree.preInsert(ctx, doc, otherp, thisp, null)) return .failed;
        },
        .after_end => {
            const parent: *c.xmlNode = thisp.parent orelse return .none;
            if (!@import("document.zig").adoptNode(otherp, this_intern, thisp.doc)) return .failed;
            if (!try tree.preInsert(ctx, doc, otherp, parent, thisp.next)) return .failed;
        },
    }
    return .ok;
}

pub fn insertAdjacentElement(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const where_s = try p.str(0, "where");
    const element = try p.object(1, "element", "DOMElement");
    const self = try this(ctx);
    const where = whereFromString(where_s) orelse {
        try dom.throwError(ctx, .syntax, dom.strictError(self.intern.nobj.document));
        return thrown();
    };
    const other = try dom.getObj(ctx, element);
    return switch (try insertAdjacent(ctx, where, self.node, self.intern, other.node)) {
        .none => dom.null_result,
        .ok => dom.retObj(ctx, other.node, other.intern),
        .failed => thrown(),
    };
}

pub fn insertAdjacentText(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const where_s = try p.str(0, "where");
    const data = try p.str(1, "data");
    const self = try this(ctx);
    const where = whereFromString(where_s) orelse {
        try dom.throwError(ctx, .syntax, dom.strictError(self.intern.nobj.document));
        return thrown();
    };
    if (data.len > std.math.maxInt(c_int)) return p.valueError(1, "data", "is too long");
    const z = try dom.zstr(ctx, data);
    const otherp = c.xmlNewDocTextLen(self.node.doc, z.ptr, @intCast(data.len));
    const result = try insertAdjacent(ctx, where, self.node, self.intern, otherp);
    if (result == .none) c.xmlFreeNode(otherp);
    return dom.null_result;
}

pub fn toggleAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    var qname_s = try p.str(0, "qualifiedName");
    const force: ?bool = if (p.has(1) and a[1] != .null) try p.boolean(1, "force", false) else null;
    const self = try this(ctx);
    const thisp = self.node;
    const qz = try dom.zstr(ctx, qname_s);
    if (c.xmlValidateName(qz.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, true);
        return thrown();
    }
    var lower_buf: ?[]u8 = null;
    defer if (lower_buf) |b| ctx.allocator.free(b);
    if (thisp.doc != null and thisp.doc.*.type == c.XML_HTML_DOCUMENT_NODE and thisp.ns == null) {
        lower_buf = try ctx.allocator.alloc(u8, qname_s.len);
        _ = std.ascii.lowerString(lower_buf.?, qname_s);
        qname_s = lower_buf.?;
    }
    const qname = try dom.zstr(ctx, qname_s);
    const attribute = getAttributeOrNsDecl(thisp, qname) orelse {
        if (force == null or force.?) {
            var len: c_int = 0;
            const split = c.xmlSplitQName3(qname.ptr, &len);
            if (split == null or !(std.mem.startsWith(u8, qname_s, "xmlns:") and @as(usize, @intCast(len)) + 1 == "xmlns:".len)) {
                _ = createAttribute(thisp, qname, "");
            } else {
                _ = c.xmlNewNs(thisp, "", qname.ptr + @as(usize, @intCast(len)) + 1);
            }
            return dom.true_result;
        }
        return dom.false_result;
    };
    if (force == null or !force.?) return dom.boolResult(!removeAttributeNode(thisp, attribute, self.intern.nobj.document));
    return dom.true_result;
}

pub const own_props = [_]dom.Prop{
    .{ .name = "tagName", .read = tagNameRead, .decl = "DOMElement" },
    .{ .name = "className", .read = classNameRead, .write = classNameWrite, .type = "string", .decl = "DOMElement" },
    .{ .name = "id", .read = idRead, .write = idWrite, .type = "string", .decl = "DOMElement" },
    .{ .name = "schemaTypeInfo", .read = schemaTypeInfoRead, .decl = "DOMElement" },
    .{ .name = "firstElementChild", .read = tree.firstElementChildRead, .decl = "DOMElement" },
    .{ .name = "lastElementChild", .read = tree.lastElementChildRead, .decl = "DOMElement" },
    .{ .name = "childElementCount", .read = tree.childElementCountRead, .decl = "DOMElement" },
    .{ .name = "previousElementSibling", .read = node.previousElementSiblingRead, .decl = "DOMElement" },
    .{ .name = "nextElementSibling", .read = node.nextElementSiblingRead, .decl = "DOMElement" },
};

pub const props = own_props ++ node.props;

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
    .{ .name = "getAttribute", .func = getAttribute },
    .{ .name = "getAttributeNames", .func = getAttributeNames },
    .{ .name = "getAttributeNS", .func = getAttributeNS },
    .{ .name = "getAttributeNode", .func = getAttributeNode },
    .{ .name = "getAttributeNodeNS", .func = getAttributeNodeNS },
    .{ .name = "getElementsByTagName", .func = getElementsByTagName },
    .{ .name = "getElementsByTagNameNS", .func = getElementsByTagNameNS },
    .{ .name = "hasAttribute", .func = hasAttribute },
    .{ .name = "hasAttributeNS", .func = hasAttributeNS },
    .{ .name = "removeAttribute", .func = removeAttribute },
    .{ .name = "removeAttributeNS", .func = removeAttributeNS },
    .{ .name = "removeAttributeNode", .func = removeAttributeNodeMethod },
    .{ .name = "setAttribute", .func = setAttribute },
    .{ .name = "setAttributeNS", .func = setAttributeNS },
    .{ .name = "setAttributeNode", .func = setAttributeNode },
    .{ .name = "setAttributeNodeNS", .func = setAttributeNodeNS },
    .{ .name = "setIdAttribute", .func = setIdAttribute },
    .{ .name = "setIdAttributeNS", .func = setIdAttributeNS },
    .{ .name = "setIdAttributeNode", .func = setIdAttributeNode },
    .{ .name = "toggleAttribute", .func = toggleAttribute },
    .{ .name = "remove", .func = tree.removeMethod },
    .{ .name = "before", .func = tree.beforeMethod },
    .{ .name = "after", .func = tree.afterMethod },
    .{ .name = "replaceWith", .func = tree.replaceWithMethod },
    .{ .name = "append", .func = tree.appendMethod },
    .{ .name = "prepend", .func = tree.prependMethod },
    .{ .name = "replaceChildren", .func = tree.replaceChildrenMethod },
    .{ .name = "insertAdjacentElement", .func = insertAdjacentElement },
    .{ .name = "insertAdjacentText", .func = insertAdjacentText },
};
