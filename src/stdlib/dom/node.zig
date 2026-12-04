// php's ext/dom/node.c: DOMNode's properties and methods (the classic
// api's insertion rules, cloning, namespace lookups, canonicalization)

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const tree = @import("parentnode/tree.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

// ---------------------------------------------------------------- properties

fn str(ctx: *NativeContext, s: []const u8) RuntimeError!Value {
    return dom.ownedString(ctx, s);
}

pub fn nodeNameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return switch (nodep.type) {
        c.XML_ELEMENT_NODE => dom.nodeNameAttributeOrElement(ctx, nodep, dom.followSpecIntern(i) and dom.nsc.isHtmlAndDocumentIsHtml(nodep)),
        c.XML_ATTRIBUTE_NODE => dom.nodeNameAttributeOrElement(ctx, nodep, false),
        c.XML_NAMESPACE_DECL => blk: {
            if (@as(?*c.xmlNs, nodep.ns)) |ns| if (ns.*.prefix != null) {
                const s = try std.fmt.allocPrint(ctx.allocator, "xmlns:{s}", .{span(ns.*.prefix)});
                defer ctx.allocator.free(s);
                break :blk str(ctx, s);
            };
            break :blk str(ctx, span(nodep.name));
        },
        c.XML_DOCUMENT_TYPE_NODE, c.XML_DTD_NODE => str(ctx, span(nodep.name)),
        c.XML_PI_NODE, c.XML_ENTITY_DECL, c.XML_ENTITY_REF_NODE, c.XML_NOTATION_NODE => str(ctx, span(nodep.name)),
        c.XML_CDATA_SECTION_NODE => str(ctx, "#cdata-section"),
        c.XML_COMMENT_NODE => str(ctx, "#comment"),
        c.XML_HTML_DOCUMENT_NODE, c.XML_DOCUMENT_NODE => str(ctx, "#document"),
        c.XML_DOCUMENT_FRAG_NODE => str(ctx, "#document-fragment"),
        c.XML_TEXT_NODE => str(ctx, "#text"),
        else => str(ctx, ""),
    };
}

pub fn nodeValueRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    switch (nodep.type) {
        c.XML_ELEMENT_NODE => return if (dom.followSpecIntern(i)) .null else dom.getContentValue(ctx, nodep, true),
        c.XML_ATTRIBUTE_NODE, c.XML_TEXT_NODE, c.XML_COMMENT_NODE, c.XML_CDATA_SECTION_NODE, c.XML_PI_NODE => return dom.getContentValue(ctx, nodep, true),
        c.XML_NAMESPACE_DECL => {
            const content = c.xmlNodeGetContent(nodep.children) orelse return .null;
            defer c.xmlFree.?(content);
            return str(ctx, span(content));
        },
        else => return .null,
    }
}

pub fn nodeValueWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const nodep = try dom.propNode(ctx, i);
    const s: []const u8 = if (newval == .string) newval.string.bytes() else "";
    switch (nodep.type) {
        c.XML_ATTRIBUTE_NODE, c.XML_ELEMENT_NODE => {
            if (nodep.type == c.XML_ATTRIBUTE_NODE) {
                @import("attr.zig").valueWillChange(i, @ptrCast(nodep));
                if (dom.followSpecIntern(i)) {
                    dom.removeAllChildren(nodep);
                    const z = try dom.zstr(ctx, s);
                    _ = c.xmlAddChild(nodep, c.xmlNewTextLen(z.ptr, @intCast(@min(s.len, std.math.maxInt(c_int)))));
                    libxml.invalidateNodeListCache(i.nobj.document);
                    return;
                }
            }
            dom.removeAllChildren(nodep);
            try setContentLen(ctx, nodep, s);
        },
        c.XML_TEXT_NODE, c.XML_COMMENT_NODE, c.XML_CDATA_SECTION_NODE, c.XML_PI_NODE => try setContentLen(ctx, nodep, s),
        else => {},
    }
    libxml.invalidateNodeListCache(i.nobj.document);
}

fn setContentLen(ctx: *NativeContext, nodep: *c.xmlNode, s: []const u8) RuntimeError!void {
    const z = try dom.zstr(ctx, s);
    _ = c.xmlNodeSetContentLen(nodep, z.ptr, @intCast(@min(s.len, std.math.maxInt(c_int))));
}

pub fn nodeTypeRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (nodep.type == c.XML_DTD_NODE) return .{ .int = c.XML_DOCUMENT_TYPE_NODE };
    return .{ .int = nodep.type };
}

fn getParent(i: *DomObject, nodep: *c.xmlNode) ?*c.xmlNode {
    if (nodep.type == c.XML_NAMESPACE_DECL) {
        const p = i.parent_intern orelse return null;
        return dom.getNode(p);
    }
    return nodep.parent;
}

fn parentGet(ctx: *NativeContext, i: *DomObject, only_element: bool) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    const parent = getParent(i, nodep) orelse return .null;
    if (only_element and parent.type != c.XML_ELEMENT_NODE) return .null;
    return dom.createObject(ctx, parent, i);
}

pub fn parentNodeRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return parentGet(ctx, i, false);
}

pub fn parentElementRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return parentGet(ctx, i, true);
}

// a new DOMNodeList or DOMNamedNodeMap over the object
pub fn newMap(ctx: *NativeContext, class: []const u8, base: *DomObject, ht: ?*c.xmlHashTable, local: ?[]const u8, ns: ?[]const u8, handler: *const obj_map.Handler) RuntimeError!Value {
    if (dom.probe_object) |p| return .{ .object = p };
    const obj = try ctx.createObject(class);
    const mi = try dom.ensure(ctx.vm, obj);
    try obj_map.createObjMap(base, mi, ht, local, ns, handler);
    return .{ .object = obj };
}

pub fn childNodesRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    _ = try dom.propNode(ctx, i);
    return newMap(ctx, "DOMNodeList", i, null, null, null, &obj_map.child_nodes);
}

pub fn modernChildNodesRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    _ = try dom.propNode(ctx, i);
    return newMap(ctx, "Dom\\NodeList", i, null, null, null, &obj_map.child_nodes);
}

pub fn firstChildRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    const first = if (dom.nodeChildrenValid(nodep)) nodep.children else null;
    return dom.createNullableObject(ctx, first, i);
}

pub fn lastChildRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    const last = if (dom.nodeChildrenValid(nodep)) nodep.last else null;
    return dom.createNullableObject(ctx, last, i);
}

pub fn previousSiblingRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return dom.createNullableObject(ctx, nodep.prev, i);
}

pub fn nextSiblingRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return dom.createNullableObject(ctx, nodep.next, i);
}

pub fn previousElementSiblingRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    var prevsib: ?*c.xmlNode = nodep.prev;
    while (prevsib) |p| {
        if (p.type == c.XML_ELEMENT_NODE) break;
        prevsib = p.prev;
    }
    return dom.createNullableObject(ctx, prevsib, i);
}

pub fn nextElementSiblingRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    var nextsib: ?*c.xmlNode = nodep.next;
    while (nextsib) |n| {
        if (n.type == c.XML_ELEMENT_NODE) break;
        nextsib = n.next;
    }
    return dom.createNullableObject(ctx, nextsib, i);
}

pub fn attributesRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (nodep.type != c.XML_ELEMENT_NODE) return .null;
    return newMap(ctx, if (dom.followSpecIntern(i)) "Dom\\NamedNodeMap" else "DOMNamedNodeMap", i, null, null, null, &obj_map.attributes);
}

pub fn isConnectedRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (nodep.type == c.XML_NAMESPACE_DECL) {
        const parent = getParent(i, nodep);
        return .{ .bool = parent != null and dom.isNodeConnected(parent.?) };
    }
    return .{ .bool = dom.isNodeConnected(nodep) };
}

pub fn ownerDocumentRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (dom.isDocument(nodep)) return .null;
    const docp: *c.xmlDoc = nodep.doc orelse return error.RuntimeError;
    return dom.createObject(ctx, @ptrCast(docp), i);
}

pub fn namespaceUriRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    switch (nodep.type) {
        c.XML_ELEMENT_NODE, c.XML_ATTRIBUTE_NODE, c.XML_NAMESPACE_DECL => if (@as(?*c.xmlNs, nodep.ns)) |ns| {
            if (ns.*.href != null) return str(ctx, span(ns.*.href));
        },
        else => {},
    }
    return .null;
}

pub fn prefixRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    switch (nodep.type) {
        c.XML_ELEMENT_NODE, c.XML_ATTRIBUTE_NODE, c.XML_NAMESPACE_DECL => if (@as(?*c.xmlNs, nodep.ns)) |ns| {
            if (ns.*.prefix != null) return str(ctx, span(ns.*.prefix));
        },
        else => {},
    }
    return str(ctx, "");
}

pub fn modernPrefixRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (@as(?*c.xmlNs, nodep.ns)) |ns| if (ns.*.prefix != null) return str(ctx, span(ns.*.prefix));
    return .null;
}

pub fn prefixWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const nodep = try dom.propNode(ctx, i);
    var nsnode: ?*c.xmlNode = null;
    switch (nodep.type) {
        c.XML_ELEMENT_NODE, c.XML_ATTRIBUTE_NODE => {
            if (nodep.type == c.XML_ELEMENT_NODE) nsnode = nodep;
            if (nsnode == null) {
                nsnode = nodep.parent;
                if (nsnode == null) nsnode = c.xmlDocGetRootElement(nodep.doc);
            }
            const prefix_str = if (newval == .string) newval.string.bytes() else "";
            const prefix_z = try dom.zstr(ctx, prefix_str);
            // the empty prefix does not exist: the default namespace
            const prefix: ?[*:0]const u8 = if (prefix_z.len == 0 or prefix_z[0] == 0) null else prefix_z.ptr;
            const ns_old = nodep.ns orelse return;
            if (nsnode == null) return;
            if (c.xmlStrEqual(ns_old.*.prefix, prefix) != 0) return;
            const uri = ns_old.*.href;
            if (uri == null or
                (std.mem.eql(u8, prefix_str, "xml") and !std.mem.eql(u8, span(uri), dom.DOM_XML_NS_URI)) or
                (nodep.type == c.XML_ATTRIBUTE_NODE and std.mem.eql(u8, prefix_str, "xmlns") and !std.mem.eql(u8, span(uri), dom.DOM_XMLNS_NS_URI)) or
                (nodep.type == c.XML_ATTRIBUTE_NODE and std.mem.eql(u8, span(nodep.name), "xmlns")))
            {
                try dom.throwError(ctx, .namespace, dom.strictError(i.nobj.document));
                return checkThrown(ctx);
            }
            var ns: ?*c.xmlNs = null;
            var curns = nsnode.?.nsDef;
            while (curns) |cur| : (curns = cur.*.next) {
                if (c.xmlStrEqual(prefix, cur.*.prefix) != 0 and c.xmlStrEqual(ns_old.*.href, cur.*.href) != 0) {
                    ns = cur;
                    break;
                }
            }
            if (ns == null) {
                ns = c.xmlNewNs(nsnode, ns_old.*.href, prefix);
                if (ns == null) {
                    try dom.throwError(ctx, .namespace, true);
                    return error.RuntimeError;
                }
            }
            c.xmlSetNs(nodep, ns);
        },
        else => {},
    }
}

fn checkThrown(ctx: *NativeContext) RuntimeError!void {
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
}

pub fn localNameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (nodep.type == c.XML_ELEMENT_NODE or nodep.type == c.XML_ATTRIBUTE_NODE or nodep.type == c.XML_NAMESPACE_DECL) {
        return str(ctx, span(nodep.name));
    }
    return .null;
}

pub fn baseUriRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    const baseuri = c.xmlNodeGetBase(nodep.doc, nodep) orelse return .null;
    defer c.xmlFree.?(baseuri);
    return str(ctx, span(baseuri));
}

pub fn modernBaseUriRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (c.xmlNodeGetBase(nodep.doc, nodep)) |baseuri| {
        defer c.xmlFree.?(baseuri);
        return str(ctx, span(baseuri));
    }
    if (nodep.doc != null and nodep.doc.*.URL != null) return str(ctx, span(nodep.doc.*.URL));
    return str(ctx, "about:blank");
}

// dom_skip_text_content: a no-op for the modern api's other node types
fn skipTextContent(i: *const DomObject, nodep: *const c.xmlNode) bool {
    if (!dom.followSpecIntern(i)) return false;
    return switch (nodep.type) {
        c.XML_DOCUMENT_FRAG_NODE, c.XML_ELEMENT_NODE, c.XML_ATTRIBUTE_NODE, c.XML_TEXT_NODE, c.XML_CDATA_SECTION_NODE, c.XML_COMMENT_NODE, c.XML_PI_NODE => false,
        else => true,
    };
}

pub fn textContentRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    if (skipTextContent(i, nodep)) return .null;
    return dom.getContentValue(ctx, nodep, false);
}

pub fn textContentWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const nodep = try dom.propNode(ctx, i);
    libxml.invalidateNodeListCache(i.nobj.document);
    const s: []const u8 = if (newval == .string) newval.string.bytes() else "";
    const z = try dom.zstr(ctx, s);
    const t = nodep.type;
    // xmlNodeSetContent would parse entities in these; a text node keeps
    // the string as it is
    if (t == c.XML_DOCUMENT_FRAG_NODE or t == c.XML_ELEMENT_NODE or t == c.XML_ATTRIBUTE_NODE) {
        dom.removeAllChildren(nodep);
        const text = c.xmlNewDocTextLen(nodep.doc, z.ptr, @intCast(@min(s.len, std.math.maxInt(c_int))));
        _ = c.xmlAddChild(nodep, text);
    } else {
        _ = c.xmlNodeSetContent(nodep, z.ptr);
    }
}

// ---------------------------------------------------------------- insertion

// dom_insert_fragment
pub fn insertFragment(nodep: *c.xmlNode, prevsib: ?*c.xmlNode, nextsib: ?*c.xmlNode, fragment: *c.xmlNode) ?*c.xmlNode {
    const newchild: *c.xmlNode = fragment.children orelse return null;
    if (prevsib) |p| p.next = newchild else nodep.children = newchild;
    newchild.prev = prevsib;
    if (nextsib) |n| {
        fragment.last.*.next = n;
        n.prev = fragment.last;
    } else {
        nodep.last = fragment.last;
    }
    var node: ?*c.xmlNode = newchild;
    while (node) |n| {
        n.parent = nodep;
        if (n == fragment.last) break;
        node = n.next;
    }
    fragment.children = null;
    fragment.last = null;
    return newchild;
}

// dom_node_check_legacy_insertion_validity: false once it threw or warned
fn checkLegacyInsertionValidity(ctx: *NativeContext, parentp: *c.xmlNode, child: *c.xmlNode, stricterror: bool, warn_empty_fragment: bool) RuntimeError!bool {
    if (dom.nodeIsReadOnly(parentp) or (child.parent != null and dom.nodeIsReadOnly(child.parent))) {
        try dom.throwError(ctx, .no_modification_allowed, stricterror);
        return false;
    }
    if (!dom.hierarchyOk(parentp, child)) {
        try dom.throwError(ctx, .hierarchy_request, stricterror);
        return false;
    }
    if (child.doc != parentp.doc and child.doc != null) {
        try dom.throwError(ctx, .wrong_document, stricterror);
        return false;
    }
    if (warn_empty_fragment and child.type == c.XML_DOCUMENT_FRAG_NODE and child.children == null) {
        try dom.warn(ctx, "Document Fragment is empty", .{});
        return false;
    }
    // classic dom puts only text and entity references in attributes
    if (parentp.type == c.XML_ATTRIBUTE_NODE and child.type != c.XML_TEXT_NODE and child.type != c.XML_ENTITY_REF_NODE) {
        try dom.throwError(ctx, .hierarchy_request, stricterror);
        return false;
    }
    if (child.type == c.XML_ATTRIBUTE_NODE and parentp.type != c.XML_ELEMENT_NODE) {
        try dom.throwError(ctx, .hierarchy_request, stricterror);
        return false;
    }
    if (dom.isDocument(child)) {
        try dom.throwError(ctx, .hierarchy_request, stricterror);
        return false;
    }
    return true;
}

fn existingAttrToReplace(parent: *c.xmlNode, child: *c.xmlNode) ?*c.xmlAttr {
    const href: [*c]const u8 = if (@as(?*c.xmlNs, child.ns)) |ns| ns.*.href else null;
    const lastattr = c.xmlHasNsProp(parent, child.name, href) orelse return null;
    if (lastattr.*.type == c.XML_ATTRIBUTE_DECL) return null;
    return lastattr;
}

fn insertBeforeLegacy(ctx: *NativeContext, ref: ?*PhpObject, i: *DomObject, parentp: *c.xmlNode, child_in: *c.xmlNode) RuntimeError!NativeResult {
    var child = child_in;
    if (!dom.nodeChildrenValid(parentp)) return dom.false_result;
    const stricterror = dom.strictError(i.nobj.document);
    if (!try checkLegacyInsertionValidity(ctx, parentp, child, stricterror, true)) return dom.false_result;
    var refp: ?*c.xmlNode = null;
    if (ref) |r| {
        const got = try dom.getObj(ctx, r);
        refp = got.node;
        if (got.node.parent != parentp) {
            try dom.throwError(ctx, .not_found, stricterror);
            return dom.false_result;
        }
        if (got.node == child) refp = child.next;
    }
    if (child.doc == null and parentp.doc != null) {
        _ = c.xmlSetTreeDoc(child, parentp.doc);
        dom.setDocumentRefPointers(child, i.nobj.document);
    }
    libxml.invalidateNodeListCache(i.nobj.document);
    var new_child: ?*c.xmlNode = null;
    if (refp) |r| {
        if (child.parent != null) c.xmlUnlinkNode(child);
        if (child.type == c.XML_TEXT_NODE and (r.type == c.XML_TEXT_NODE or (r.prev != null and r.prev.*.type == c.XML_TEXT_NODE))) {
            const nc = child;
            nc.parent = r.parent;
            nc.next = r;
            nc.prev = r.prev;
            r.prev = nc;
            if (@as(?*c.xmlNode, nc.prev)) |p| p.next = nc;
            if (@as(?*c.xmlNode, nc.parent)) |p| {
                if (p.children == r) p.children = nc;
            }
            new_child = nc;
        } else if (child.type == c.XML_ATTRIBUTE_NODE) {
            if (existingAttrToReplace(r.parent, child)) |lastattr| {
                if (@as(*c.xmlNode, @ptrCast(lastattr)) != child) {
                    c.xmlUnlinkNode(@ptrCast(lastattr));
                    libxml.nodeFreeResource(@ptrCast(lastattr));
                } else {
                    return dom.retObj(ctx, child, i);
                }
            }
            new_child = c.xmlAddPrevSibling(r, child) orelse return cannotAdd(ctx);
        } else if (child.type == c.XML_DOCUMENT_FRAG_NODE) {
            const last = child.last;
            new_child = insertFragment(parentp, r.prev, r, child);
            if (new_child) |nc| dom.reconcileNsList(parentp.doc, nc, last);
        } else {
            new_child = c.xmlAddPrevSibling(r, child) orelse return cannotAdd(ctx);
            dom.reconcileNs(parentp.doc, new_child.?);
        }
    } else {
        if (child.parent != null) c.xmlUnlinkNode(child);
        if (child.type == c.XML_TEXT_NODE and parentp.last != null and parentp.last.*.type == c.XML_TEXT_NODE) {
            child.parent = parentp;
            new_child = child;
            if (parentp.children == null) {
                parentp.children = child;
                parentp.last = child;
            } else {
                child = parentp.last;
                child.next = new_child;
                new_child.?.prev = child;
                parentp.last = new_child;
            }
        } else if (child.type == c.XML_ATTRIBUTE_NODE) {
            if (existingAttrToReplace(parentp, child)) |lastattr| {
                if (@as(*c.xmlNode, @ptrCast(lastattr)) != child) {
                    c.xmlUnlinkNode(@ptrCast(lastattr));
                    libxml.nodeFreeResource(@ptrCast(lastattr));
                } else {
                    return dom.retObj(ctx, child, i);
                }
            }
            new_child = c.xmlAddChild(parentp, child) orelse return cannotAdd(ctx);
        } else if (child.type == c.XML_DOCUMENT_FRAG_NODE) {
            const last = child.last;
            new_child = insertFragment(parentp, parentp.last, null, child);
            if (new_child) |nc| dom.reconcileNsList(parentp.doc, nc, last);
        } else {
            new_child = c.xmlAddChild(parentp, child) orelse return cannotAdd(ctx);
            dom.reconcileNs(parentp.doc, new_child.?);
        }
    }
    const nc = new_child orelse return dom.null_result;
    return dom.retObj(ctx, nc, i);
}

fn cannotAdd(ctx: *NativeContext) RuntimeError!NativeResult {
    return dom.throwFmt(ctx, "Error", "Cannot add newnode as the previous sibling of refnode", .{});
}

fn this(ctx: *NativeContext) RuntimeError!dom.NodeAndIntern {
    return dom.getThisObj(ctx);
}

pub fn insertBefore(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const node = try p.object(0, "node", "DOMNode");
    const ref = try p.objectOrNull(1, "child", "DOMNode");
    const parent = try this(ctx);
    const child = try dom.getObj(ctx, node);
    return insertBeforeLegacy(ctx, ref, parent.intern, parent.node, child.node);
}

pub fn replaceChild(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const newnode = try p.object(0, "node", "DOMNode");
    const oldnode = try p.object(1, "child", "DOMNode");
    const self = try this(ctx);
    const nodep = self.node;
    var newchild = (try dom.getObj(ctx, newnode)).node;
    const oldchild = (try dom.getObj(ctx, oldnode)).node;
    const stricterror = dom.strictError(self.intern.nobj.document);
    if (newchild.doc != nodep.doc and newchild.doc != null) {
        try dom.throwError(ctx, .wrong_document, stricterror);
        return dom.false_result;
    }
    if (!dom.nodeChildrenValid(nodep)) return dom.false_result;
    if (nodep.children == null) return dom.false_result;
    if (!try checkLegacyInsertionValidity(ctx, nodep, newchild, stricterror, false)) return dom.false_result;
    if ((oldchild.type == c.XML_ATTRIBUTE_NODE) != (newchild.type == c.XML_ATTRIBUTE_NODE)) {
        try dom.throwError(ctx, .hierarchy_request, stricterror);
        return dom.false_result;
    }
    if (oldchild.parent != nodep) {
        try dom.throwError(ctx, .not_found, stricterror);
        return dom.false_result;
    }
    if (newchild.doc == null and nodep.doc != null) {
        _ = c.xmlSetTreeDoc(newchild, nodep.doc);
        dom.setDocumentRefPointers(newchild, self.intern.nobj.document);
    }
    if (newchild.type == c.XML_DOCUMENT_FRAG_NODE) {
        const prevsib = oldchild.prev;
        const nextsib = oldchild.next;
        c.xmlUnlinkNode(oldchild);
        const last = newchild.last;
        if (insertFragment(nodep, prevsib, nextsib, newchild)) |nc| {
            newchild = nc;
            dom.reconcileNsList(nodep.doc, nc, last);
        }
    } else if (oldchild != newchild) {
        const int_subset = c.xmlGetIntSubset(nodep.doc);
        const replacedoctype = @as(?*c.xmlNode, @ptrCast(int_subset)) == oldchild;
        _ = c.xmlReplaceNode(oldchild, newchild);
        dom.reconcileNs(nodep.doc, newchild);
        if (replacedoctype) nodep.doc.*.intSubset = @ptrCast(newchild);
    }
    libxml.invalidateNodeListCache(self.intern.nobj.document);
    return dom.retObj(ctx, oldchild, self.intern);
}

pub fn removeChild(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node = try dom.args(ctx, a).object(0, "child", "DOMNode");
    const self = try this(ctx);
    const nodep = self.node;
    const child = (try dom.getObj(ctx, node)).node;
    const stricterror = dom.strictError(self.intern.nobj.document);
    if (nodep.children == null or child.parent != nodep) {
        try dom.throwError(ctx, .not_found, stricterror);
        return dom.false_result;
    }
    if (dom.nodeIsReadOnly(nodep) or (child.parent != null and dom.nodeIsReadOnly(child.parent))) {
        try dom.throwError(ctx, .no_modification_allowed, stricterror);
        return dom.false_result;
    }
    c.xmlUnlinkNode(child);
    libxml.invalidateNodeListCache(self.intern.nobj.document);
    return dom.retObj(ctx, child, self.intern);
}

// php_dom_reconcile_attribute_namespace_after_insertion
pub fn reconcileAttributeNamespaceAfterInsertion(attrp: *c.xmlAttr) void {
    const ns = attrp.ns orelse return;
    const nodep = attrp.parent;
    const matching = c.xmlSearchNs(nodep.*.doc, nodep, ns.*.prefix);
    if (matching != null and c.xmlStrEqual(matching.*.href, ns.*.href) != 0) {
        attrp.ns = matching;
    } else if (ns.*.prefix != null) {
        _ = c.xmlReconciliateNs(nodep.*.doc, nodep);
    }
}

fn appendChildLegacy(ctx: *NativeContext, i: *DomObject, nodep: *c.xmlNode, child_in: *c.xmlNode) RuntimeError!NativeResult {
    var child = child_in;
    if (!dom.nodeChildrenValid(nodep)) return dom.false_result;
    const stricterror = dom.strictError(i.nobj.document);
    if (!try checkLegacyInsertionValidity(ctx, nodep, child, stricterror, true)) return dom.false_result;
    if (child.doc == null and nodep.doc != null) {
        _ = c.xmlSetTreeDoc(child, nodep.doc);
        dom.setDocumentRefPointers(child, i.nobj.document);
    }
    if (child.parent != null) c.xmlUnlinkNode(child);
    var new_child: ?*c.xmlNode = null;
    if (child.type == c.XML_TEXT_NODE and nodep.last != null and nodep.last.*.type == c.XML_TEXT_NODE) {
        child.parent = nodep;
        new_child = child;
        if (nodep.children == null) {
            nodep.children = child;
            nodep.last = child;
        } else {
            child = nodep.last;
            child.next = new_child;
            new_child.?.prev = child;
            nodep.last = new_child;
        }
    } else if (child.type == c.XML_ATTRIBUTE_NODE) {
        if (existingAttrToReplace(nodep, child)) |lastattr| {
            if (@as(*c.xmlNode, @ptrCast(lastattr)) != child) {
                c.xmlUnlinkNode(@ptrCast(lastattr));
                libxml.nodeFreeResource(@ptrCast(lastattr));
            }
        }
        new_child = c.xmlAddChild(nodep, child) orelse return appendFailed(ctx, stricterror);
        reconcileAttributeNamespaceAfterInsertion(@ptrCast(new_child.?));
    } else if (child.type == c.XML_DOCUMENT_FRAG_NODE) {
        const last = child.last;
        new_child = insertFragment(nodep, nodep.last, null, child);
        if (new_child) |nc| dom.reconcileNsList(nodep.doc, nc, last);
    } else if (child.type == c.XML_DTD_NODE) {
        if (nodep.doc.*.intSubset != null) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "A document may only contain one document type", stricterror);
            return dom.false_result;
        }
        new_child = c.xmlAddChild(nodep, child) orelse return appendFailed(ctx, stricterror);
        nodep.doc.*.intSubset = @ptrCast(new_child.?);
    } else {
        new_child = c.xmlAddChild(nodep, child) orelse return appendFailed(ctx, stricterror);
        dom.reconcileNs(nodep.doc, new_child.?);
    }
    libxml.invalidateNodeListCache(i.nobj.document);
    const nc = new_child orelse return dom.null_result;
    return dom.retObj(ctx, nc, i);
}

fn appendFailed(ctx: *NativeContext, stricterror: bool) RuntimeError!NativeResult {
    try dom.throwError(ctx, .invalid_state, stricterror);
    return dom.false_result;
}

pub fn appendChild(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node = try dom.args(ctx, a).object(0, "node", "DOMNode");
    const self = try this(ctx);
    const child = try dom.getObj(ctx, node);
    return appendChildLegacy(ctx, self.intern, self.node, child.node);
}

pub fn hasChildNodes(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const self = try this(ctx);
    return dom.boolResult(dom.nodeChildrenValid(self.node) and self.node.children != null);
}

pub fn noArgs(ctx: *NativeContext, a: []const Value) RuntimeError!void {
    if (a.len > 0) return dom.throwFmt(ctx, "ArgumentCountError", "{s}() expects exactly 0 arguments, {d} given", .{ dom.label(ctx), a.len });
}

pub fn cloneNodeMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const recursive = try dom.args(ctx, a).boolean(0, "deep", false);
    const self = try this(ctx);
    const n = self.node;
    const clone_document = dom.isDocument(n);
    const pdm = dom.private_data_mod;
    var private_data: ?*pdm.PrivateData = null;
    if (dom.followSpecIntern(self.intern)) {
        private_data = if (clone_document) pdm.create() else pdm.getPrivateData(self.intern);
    }
    const node = dom.cloneNode(pdm.nsMapperFromPrivate(private_data), n, n.doc, recursive) orelse {
        if (clone_document) if (private_data) |pd| pdm.destroy(pd);
        return dom.false_result;
    };
    if (clone_document) {
        var new_intern: *DomObject = undefined;
        var v: Value = undefined;
        if (private_data != null) {
            // a modern document class can't be user-defined (the base is final)
            new_intern = try dom.instantiateObjectHelper(ctx, if (n.type == c.XML_DOCUMENT_NODE) "Dom\\XMLDocument" else "Dom\\HTMLDocument", node, null);
            v = .{ .object = new_intern.obj() };
        } else {
            v = try dom.createObject(ctx, node, null);
            new_intern = dom.intern(v.object).?;
        }
        dom.updateDocumentAfterClone(self.intern, n, new_intern, node);
        new_intern.nobj.document.?.private_data = pdm.header(private_data);
        return NativeResult.borrowed(v);
    }
    if (node.type == c.XML_ATTRIBUTE_NODE and n.ns != null and node.ns == null) {
        // reconciliation deals with it; the document outlives the namespace
        node.ns = n.ns;
    }
    return dom.retObj(ctx, node, self.intern);
}

pub fn normalize(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const self = try this(ctx);
    if (dom.followSpecIntern(self.intern)) dom.normalizeModern(self.node) else dom.normalizeLegacy(self.node);
    try dom.takeStackOverflow(ctx, dom.normalize_overflow_msg);
    return dom.null_result;
}

pub fn isSupported(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const feature = try p.str(0, "feature");
    const version = try p.str(1, "version");
    return dom.boolResult(dom.hasFeature(feature, version));
}

pub fn hasAttributes(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const self = try this(ctx);
    return dom.boolResult(self.node.type == c.XML_ELEMENT_NODE and self.node.properties != null);
}

pub fn isSameNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node = try dom.args(ctx, a).object(0, "otherNode", "DOMNode");
    const self = try this(ctx);
    const other = try dom.getObj(ctx, node);
    return dom.boolResult(self.node == other.node);
}

fn contentEqual(a: *const c.xmlNode, b: *const c.xmlNode) bool {
    const ac = c.xmlNodeGetContent(a);
    const bc = c.xmlNodeGetContent(b);
    defer if (ac != null) c.xmlFree.?(ac);
    defer if (bc != null) c.xmlFree.?(bc);
    return c.xmlStrEqual(ac, bc) != 0;
}

fn nsUriEqual(a: *const c.xmlNode, b: *const c.xmlNode) bool {
    const an: [*c]const u8 = if (@as(?*c.xmlNs, a.ns)) |ns| ns.*.href else null;
    const bn: [*c]const u8 = if (@as(?*c.xmlNs, b.ns)) |ns| ns.*.href else null;
    return c.xmlStrEqual(an, bn) != 0;
}

fn nsPrefixEqual(a: *const c.xmlNode, b: *const c.xmlNode) bool {
    const an: [*c]const u8 = if (@as(?*c.xmlNs, a.ns)) |ns| ns.*.prefix else null;
    const bn: [*c]const u8 = if (@as(?*c.xmlNs, b.ns)) |ns| ns.*.prefix else null;
    return c.xmlStrEqual(an, bn) != 0;
}

fn listCount(comptime T: type, start: ?*const T) usize {
    var n: usize = 0;
    var cur = start;
    while (cur) |x| : (cur = @ptrCast(x.next)) n += 1;
    return n;
}

fn listEqualOrdered(l1_in: ?*const c.xmlNode, l2_in: ?*const c.xmlNode, spec: bool) bool {
    const count = listCount(c.xmlNode, l1_in);
    if (count != listCount(c.xmlNode, l2_in)) return false;
    var l1 = l1_in;
    var l2 = l2_in;
    for (0..count) |_| {
        if (!isEqualNode(l1.?, l2.?, spec)) return false;
        l1 = l1.?.next;
        l2 = l2.?.next;
    }
    return true;
}

fn listEqualUnordered(l1: ?*const c.xmlNode, l2: ?*const c.xmlNode, spec: bool) bool {
    if (listCount(c.xmlNode, l1) != listCount(c.xmlNode, l2)) return false;
    var n1 = l1;
    while (n1) |a| : (n1 = a.next) {
        var found = false;
        var n2 = l2;
        while (n2) |b| : (n2 = b.next) {
            if (isEqualNode(a, b, spec)) {
                found = true;
                break;
            }
        }
        if (!found) return false;
    }
    return true;
}

fn nsListEqualUnordered(l1: ?*const c.xmlNs, l2: ?*const c.xmlNs) bool {
    if (listCount(c.xmlNs, l1) != listCount(c.xmlNs, l2)) return false;
    var n1 = l1;
    while (n1) |a| : (n1 = a.next) {
        var found = false;
        var n2 = l2;
        while (n2) |b| : (n2 = b.next) {
            if (c.xmlStrEqual(a.prefix, b.prefix) != 0 and c.xmlStrEqual(a.href, b.href) != 0) {
                found = true;
                break;
            }
        }
        if (!found) return false;
    }
    return true;
}

pub fn isEqualAttr(a: *const c.xmlAttr, b: *const c.xmlAttr) bool {
    return c.xmlStrEqual(a.name, b.name) != 0 and nsUriEqual(@ptrCast(a), @ptrCast(b)) and contentEqual(@ptrCast(a), @ptrCast(b));
}

// php_dom_node_is_equal_node
fn isEqualNode(this_n: *const c.xmlNode, other: *const c.xmlNode, spec: bool) bool {
    if (dom.stackOverflowed()) return false;
    if (this_n.type != other.type) return false;
    switch (this_n.type) {
        c.XML_ELEMENT_NODE => return c.xmlStrEqual(this_n.name, other.name) != 0 and
            nsPrefixEqual(this_n, other) and nsUriEqual(this_n, other) and
            listEqualUnordered(@ptrCast(this_n.properties), @ptrCast(other.properties), spec) and
            (spec or nsListEqualUnordered(this_n.nsDef, other.nsDef)) and
            listEqualOrdered(this_n.children, other.children, spec),
        c.XML_DTD_NODE => {
            const a: *const c.xmlDtd = @ptrCast(this_n);
            const b: *const c.xmlDtd = @ptrCast(other);
            return c.xmlStrEqual(a.name, b.name) != 0 and c.xmlStrEqual(a.ExternalID, b.ExternalID) != 0 and c.xmlStrEqual(a.SystemID, b.SystemID) != 0;
        },
        c.XML_PI_NODE => return c.xmlStrEqual(this_n.name, other.name) != 0 and c.xmlStrEqual(this_n.content, other.content) != 0,
        c.XML_TEXT_NODE, c.XML_COMMENT_NODE, c.XML_CDATA_SECTION_NODE => return c.xmlStrEqual(this_n.content, other.content) != 0,
        c.XML_ATTRIBUTE_NODE => return isEqualAttr(@ptrCast(this_n), @ptrCast(other)),
        c.XML_ENTITY_REF_NODE => return c.xmlStrEqual(this_n.name, other.name) != 0,
        c.XML_ENTITY_DECL, c.XML_NOTATION_NODE, c.XML_ENTITY_NODE => {
            const a: *const c.xmlEntity = @ptrCast(this_n);
            const b: *const c.xmlEntity = @ptrCast(other);
            return a.etype == b.etype and c.xmlStrEqual(a.name, b.name) != 0 and c.xmlStrEqual(a.ExternalID, b.ExternalID) != 0 and
                c.xmlStrEqual(a.SystemID, b.SystemID) != 0 and contentEqual(this_n, other);
        },
        c.XML_NAMESPACE_DECL => {
            const a: *const c.xmlNs = @ptrCast(this_n);
            const b: *const c.xmlNs = @ptrCast(other);
            return c.xmlStrEqual(a.prefix, b.prefix) != 0 and c.xmlStrEqual(a.href, b.href) != 0;
        },
        c.XML_DOCUMENT_FRAG_NODE, c.XML_HTML_DOCUMENT_NODE, c.XML_DOCUMENT_NODE => return listEqualOrdered(this_n.children, other.children, spec),
        else => return false,
    }
}

pub fn isEqualNodeMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node = try dom.args(ctx, a).objectOrNull(0, "otherNode", "DOMNode") orelse return dom.false_result;
    const other = try dom.getObj(ctx, node);
    const self = try this(ctx);
    if (self.node == other.node) return dom.true_result;
    const equal = isEqualNode(self.node, other.node, false);
    try dom.takeStackOverflow(ctx, "Maximum call stack size reached.");
    return dom.boolResult(equal);
}

pub fn lookupPrefix(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const uri = try dom.args(ctx, a).str(0, "namespace");
    const self = try this(ctx);
    const nodep = self.node;
    if (uri.len == 0) return dom.null_result;
    const lookupp: ?*c.xmlNode = switch (nodep.type) {
        c.XML_ELEMENT_NODE => nodep,
        c.XML_DOCUMENT_NODE, c.XML_HTML_DOCUMENT_NODE => c.xmlDocGetRootElement(@ptrCast(nodep)),
        c.XML_ENTITY_NODE, c.XML_NOTATION_NODE, c.XML_DOCUMENT_FRAG_NODE, c.XML_DOCUMENT_TYPE_NODE, c.XML_DTD_NODE => return dom.null_result,
        else => nodep.parent,
    };
    const l = lookupp orelse return dom.null_result;
    const uri_z = try dom.zstr(ctx, uri);
    const nsptr = c.xmlSearchNsByHref(l.doc, l, uri_z.ptr) orelse return dom.null_result;
    if (nsptr.*.prefix == null) return dom.null_result;
    return dom.cstrResult(ctx, nsptr.*.prefix);
}

pub fn isDefaultNamespace(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const uri = try dom.args(ctx, a).str(0, "namespace");
    const self = try this(ctx);
    var nodep = self.node;
    if (uri.len > 0) {
        if (dom.isDocument(nodep)) nodep = c.xmlDocGetRootElement(@ptrCast(nodep)) orelse return dom.false_result;
        const nsptr = c.xmlSearchNs(nodep.doc, nodep, null);
        if (nsptr != null and std.mem.eql(u8, span(nsptr.*.href), uri)) return dom.true_result;
    }
    return dom.false_result;
}

pub fn lookupNamespaceURI(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const prefix = try dom.args(ctx, a).strOrNull(0, "prefix");
    const self = try this(ctx);
    var nodep = self.node;
    if (dom.followSpecIntern(self.intern)) {
        const pfx: ?[]const u8 = if (prefix != null and prefix.?.len == 0) null else prefix;
        const ns_uri = locateANamespace(nodep, pfx) orelse return dom.null_result;
        return dom.cstrResult(ctx, ns_uri);
    }
    if (dom.isDocument(nodep)) nodep = c.xmlDocGetRootElement(@ptrCast(nodep)) orelse return dom.null_result;
    const prefix_z: ?[*:0]const u8 = if (prefix) |pr| (try dom.zstr(ctx, pr)).ptr else null;
    const nsptr = c.xmlSearchNs(nodep.doc, nodep, prefix_z) orelse return dom.null_result;
    if (nsptr.*.href == null) return dom.null_result;
    return dom.cstrResult(ctx, nsptr.*.href);
}

fn canonicalizeNodeParentLookupCb(user_data: ?*anyopaque, node: [*c]c.xmlNode, parent: [*c]c.xmlNode) callconv(.c) c_int {
    const root: *c.xmlNode = @ptrCast(@alignCast(user_data.?));
    // node->parent is not necessarily parent (namespace declarations)
    if (node == root) return 1;
    var n: ?*c.xmlNode = parent;
    while (n) |x| {
        if (x == root) return 1;
        n = x.parent;
    }
    return 0;
}

// dom_canonicalization
fn canonicalization(ctx: *NativeContext, a: []const Value, mode: u1) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    var file: ?[:0]const u8 = null;
    var idx: usize = 0;
    if (mode == 1) {
        file = try dom.zstr(ctx, try p.path(0, "uri"));
        idx = 1;
    }
    const exclusive = if (p.has(idx)) try p.boolean(idx, "exclusive", false) else false;
    const with_comments = if (p.has(idx + 1)) try p.boolean(idx + 1, "withComments", false) else false;
    const xpath_array = try arrayOrNull(ctx, p, idx + 2, "xpath");
    const ns_prefixes = try arrayOrNull(ctx, p, idx + 3, "nsPrefixes");
    const self = try this(ctx);
    const nodep = self.node;
    var links: dom.nsc.NsLinks = .{};
    const modern = dom.followSpecNode(nodep);
    defer if (modern) {
        dom.nsc.unlinkNsDecls(&links);
        links.deinit();
    };
    if (modern) {
        var root = nodep;
        while (@as(?*c.xmlNode, root.parent)) |parent| root = parent;
        if (root.type != c.XML_DOCUMENT_NODE and root.type != c.XML_HTML_DOCUMENT_NODE) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "Canonicalization can only happen on nodes attached to a document.", true);
            return error.RuntimeError;
        }
        if (c.xmlDocGetRootElement(nodep.doc)) |root_element| dom.nsc.relinkNsDecls(&links, root_element);
    }
    const docp: *c.xmlDoc = nodep.doc orelse return dom.throwFmt(ctx, "Error", "Node must be associated with a document", .{});

    var simple_lookup = false;
    var nodeset: ?*c.xmlNodeSet = null;
    var ctxp: ?*c.xmlXPathContext = null;
    var xpathobjp: ?*c.xmlXPathObject = null;
    defer if (xpathobjp) |o| c.xmlXPathFreeObject(o);
    defer if (ctxp) |x| c.xmlXPathFreeContext(x);
    if (xpath_array) |arr| {
        const tmp = arr.get(.{ .string = Value.String.borrowed("query") });
        if (!arr.contains(.{ .string = Value.String.borrowed("query") })) return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #{d} ($xpath) must have a \"query\" key", .{ dom.label(ctx), 3 + @as(usize, mode) });
        const q = derefValue(tmp);
        if (q != .string) return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #{d} ($xpath) \"query\" option must be a string, {s} given", .{ dom.label(ctx), 3 + @as(usize, mode), q.valueName() });
        const xquery = try dom.zstr(ctx, q.string.bytes());
        ctxp = c.xmlXPathNewContext(docp);
        ctxp.?.node = nodep;
        const nsv = derefValue(arr.get(.{ .string = Value.String.borrowed("namespaces") }));
        if (nsv == .array) {
            for (nsv.array.entries.items) |e| {
                if (e.key != .string) continue;
                const v = derefValue(if (e.ref) |r| r.* else e.value);
                if (v != .string) continue;
                const pz = try dom.zstr(ctx, e.key.string.bytes());
                const vz = try dom.zstr(ctx, v.string.bytes());
                _ = c.xmlXPathRegisterNs(ctxp, pz.ptr, vz.ptr);
            }
        }
        xpathobjp = c.xmlXPathEvalExpression(xquery.ptr, ctxp);
        ctxp.?.node = null;
        if (xpathobjp != null and xpathobjp.?.type == c.XPATH_NODESET) {
            nodeset = xpathobjp.?.nodesetval;
        } else {
            return dom.throwFmt(ctx, "Error", "XPath query did not return a nodeset", .{});
        }
    } else if (!dom.isDocument(nodep)) {
        simple_lookup = true;
    }

    var prefixes: std.ArrayListUnmanaged(?[*:0]const u8) = .empty;
    defer prefixes.deinit(ctx.allocator);
    var inclusive: [*c][*c]c.xmlChar = null;
    if (ns_prefixes) |arr| {
        if (exclusive) {
            for (arr.entries.items) |e| {
                const v = derefValue(if (e.ref) |r| r.* else e.value);
                if (v == .string) try prefixes.append(ctx.allocator, (try dom.zstr(ctx, v.string.bytes())).ptr);
            }
            try prefixes.append(ctx.allocator, null);
            inclusive = @ptrCast(prefixes.items.ptr);
        } else {
            try dom.docref(ctx, libxml.E_NOTICE, "Inclusive namespace prefixes only allowed in exclusive mode.", .{});
        }
    }

    const buf = if (mode == 1) c.xmlOutputBufferCreateFilename(file.?.ptr, null, 0) else c.xmlAllocOutputBuffer(null);
    var ret: c_int = -1;
    if (buf != null) {
        if (simple_lookup) {
            ret = c.xmlC14NExecute(docp, canonicalizeNodeParentLookupCb, nodep, @intFromBool(exclusive), inclusive, @intFromBool(with_comments), buf);
        } else {
            ret = c.xmlC14NDocSaveTo(docp, nodeset, @intFromBool(exclusive), inclusive, @intFromBool(with_comments), buf);
        }
    }
    var result: NativeResult = dom.false_result;
    if (buf != null and ret >= 0 and mode == 0) {
        const size = c.xmlOutputBufferGetSize(buf);
        result = if (size > 0) try dom.strResult(ctx, @as([*]const u8, @ptrCast(c.xmlOutputBufferGetContent(buf)))[0..size]) else try dom.strResult(ctx, "");
    }
    if (buf != null) {
        const bytes = c.xmlOutputBufferClose(buf);
        if (mode == 1 and ret >= 0) return dom.longResult(bytes);
    }
    return result;
}

fn derefValue(v: Value) Value {
    return v;
}

fn arrayOrNull(ctx: *NativeContext, p: dom.Args, idx: usize, name: []const u8) RuntimeError!?*dom.PhpArray {
    if (!p.has(idx)) return null;
    const v = p.args[idx];
    if (v == .null) return null;
    if (v != .array) return p.typeError(idx, name, "?array");
    _ = ctx;
    return v.array;
}

pub fn c14n(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return canonicalization(ctx, a, 0);
}

pub fn c14nFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return canonicalization(ctx, a, 1);
}

pub fn getNodePath(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const self = try this(ctx);
    const value = c.xmlGetNodePath(self.node) orelse return dom.null_result;
    defer c.xmlFree.?(value);
    return dom.cstrResult(ctx, value);
}

pub fn getLineNo(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const self = try this(ctx);
    return dom.longResult(c.xmlGetLineNo(self.node));
}

pub fn contains(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const other: Value = if (a.len > 0) a[0] else .null;
    if (other == .null) return dom.false_result;
    if (other != .object) return p.typeError(0, "other", "?object");
    if (!ctx.vm.isInstanceOf(other.object.class_name, "DOMNode") and !ctx.vm.isInstanceOf(other.object.class_name, "DOMNameSpaceNode")) {
        return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($other) must be of type DOMNode|DOMNameSpaceNode|null, {s} given", .{ dom.label(ctx), other.object.class_name });
    }
    var otherp: ?*c.xmlNode = (try dom.getObj(ctx, other.object)).node;
    const thisp = (try this(ctx)).node;
    while (otherp) |o| {
        if (o == thisp) return dom.true_result;
        otherp = o.parent;
    }
    return dom.false_result;
}

pub fn getRootNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    if (p.has(0) and a[0] != .null and a[0] != .array) return p.typeError(0, "options", "?array");
    const self = try this(ctx);
    var thisp = self.node;
    while (@as(?*c.xmlNode, thisp.parent)) |parent| thisp = parent;
    return dom.retObj(ctx, thisp, self.intern);
}

const DOCUMENT_POSITION_DISCONNECTED = 0x01;
const DOCUMENT_POSITION_PRECEDING = 0x02;
const DOCUMENT_POSITION_FOLLOWING = 0x04;
const DOCUMENT_POSITION_CONTAINS = 0x08;
const DOCUMENT_POSITION_CONTAINED_BY = 0x10;
const DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC = 0x20;

pub fn compareDocumentPosition(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return compareDocumentPositionOf(ctx, a, "DOMNode");
}

pub fn modernCompareDocumentPosition(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return compareDocumentPositionOf(ctx, a, "Dom\\Node");
}

fn compareDocumentPositionOf(ctx: *NativeContext, a: []const Value, node_ce: []const u8) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).object(0, "other", node_ce);
    const self = try this(ctx);
    const other_got = try dom.getObj(ctx, node_obj);
    const this_n = self.node;
    const other = other_got.node;
    if (this_n == other) return dom.longResult(0);
    var node1: ?*c.xmlNode = other;
    var node2: ?*c.xmlNode = this_n;
    var attr1: ?*c.xmlNode = null;
    var attr2: ?*c.xmlNode = null;
    if (node1.?.type == c.XML_ATTRIBUTE_NODE) {
        attr1 = node1;
        node1 = attr1.?.parent;
    }
    if (node2.?.type == c.XML_ATTRIBUTE_NODE) {
        attr2 = node2;
        node2 = attr2.?.parent;
        if (attr1 != null and node1 != null and node2 == node1) {
            var attr = node2.?.properties;
            while (attr) |at| : (attr = at.*.next) {
                if (isEqualAttr(at, @ptrCast(attr1.?))) return dom.longResult(DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC | DOCUMENT_POSITION_PRECEDING);
                if (isEqualAttr(at, @ptrCast(attr2.?))) return dom.longResult(DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC | DOCUMENT_POSITION_FOLLOWING);
            }
        }
    }
    disconnected: {
        const n1 = node1 orelse break :disconnected;
        const n2 = node2 orelse break :disconnected;
        var node2_is_ancestor_of_node1 = false;
        var node1_depth: usize = 0;
        var node1_root = n1;
        while (@as(?*c.xmlNode, node1_root.parent)) |p| {
            node1_root = p;
            if (node1_root == n2) node2_is_ancestor_of_node1 = true;
            node1_depth += 1;
        }
        var node1_is_ancestor_of_node2 = false;
        var node2_depth: usize = 0;
        var node2_root = n2;
        while (@as(?*c.xmlNode, node2_root.parent)) |p| {
            node2_root = p;
            if (node2_root == n1) node1_is_ancestor_of_node2 = true;
            node2_depth += 1;
        }
        if (node1_root != node2_root) break :disconnected;
        if ((node1_is_ancestor_of_node2 and attr1 == null) or (n1 == n2 and attr2 != null)) return dom.longResult(DOCUMENT_POSITION_CONTAINS | DOCUMENT_POSITION_PRECEDING);
        if ((node2_is_ancestor_of_node1 and attr2 == null) or (n1 == n2 and attr1 != null)) return dom.longResult(DOCUMENT_POSITION_CONTAINED_BY | DOCUMENT_POSITION_FOLLOWING);
        if (node1_is_ancestor_of_node2) return dom.longResult(DOCUMENT_POSITION_PRECEDING);
        if (node2_is_ancestor_of_node1) return dom.longResult(DOCUMENT_POSITION_FOLLOWING);
        var a1 = n1;
        var a2 = n2;
        while (node1_depth > node2_depth) : (node1_depth -= 1) a1 = a1.parent;
        while (node2_depth > node1_depth) : (node2_depth -= 1) a2 = a2.parent;
        while (a1.parent != a2.parent) {
            a1 = a1.parent;
            a2 = a2.parent;
        }
        var cur: ?*c.xmlNode = a1;
        while (cur) |x| {
            cur = x.next;
            if (cur == a2) return dom.longResult(DOCUMENT_POSITION_PRECEDING);
        }
        return dom.longResult(DOCUMENT_POSITION_FOLLOWING);
    }
    const ordering: i64 = if (node1 == node2)
        (if (@intFromPtr(other_got.intern) < @intFromPtr(self.intern)) DOCUMENT_POSITION_PRECEDING else DOCUMENT_POSITION_FOLLOWING)
    else if (@intFromPtr(node1) < @intFromPtr(node2)) DOCUMENT_POSITION_PRECEDING else DOCUMENT_POSITION_FOLLOWING;
    return dom.longResult(DOCUMENT_POSITION_DISCONNECTED | DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC | ordering);
}

// serialization is refused unless a subclass implements its own
pub fn sleep(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const obj = dom.thisObject(ctx).?;
    return dom.throwFmt(ctx, "Exception", "Serialization of '{s}' is not allowed, unless serialization methods are implemented in a subclass", .{obj.class_name});
}

pub fn wakeup(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const obj = dom.thisObject(ctx).?;
    return dom.throwFmt(ctx, "Exception", "Unserialization of '{s}' is not allowed, unless unserialization methods are implemented in a subclass", .{obj.class_name});
}

// ---------------------------------------------------------------- the modern api

pub fn modernConstruct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    _ = a;
    const obj = dom.thisObject(ctx).?;
    return dom.throwFmt(ctx, "Error", "Cannot directly construct {s}, use document methods instead", .{obj.class_name});
}

// dom_node_insert_before_modern
pub fn modernInsertBefore(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const node_obj = try p.object(0, "node", "Dom\\Node");
    const ref = try p.objectOrNull(1, "child", "Dom\\Node");
    const parent = try this(ctx);
    const child = (try dom.getObj(ctx, node_obj)).node;
    if (tree.preInsertIsParentInvalid(parent.node)) {
        try dom.throwError(ctx, .hierarchy_request, true);
        return error.RuntimeError;
    }
    var refp: ?*c.xmlNode = null;
    if (ref) |r| refp = (try dom.getObj(ctx, r)).node;
    libxml.invalidateNodeListCache(parent.intern.nobj.document);
    _ = try tree.preInsert(ctx, parent.intern.nobj.document, child, parent.node, refp);
    return dom.retObj(ctx, child, parent.intern);
}

// dom_replace_node_validity_checks
fn replaceNodeValidityChecks(ctx: *NativeContext, parent: *c.xmlNode, n: *c.xmlNode, child: *c.xmlNode) RuntimeError!bool {
    if (tree.preInsertIsParentInvalid(parent)) {
        try dom.throwError(ctx, .hierarchy_request, true);
        return false;
    }
    if (!dom.hierarchyOk(parent, n)) {
        try dom.throwError(ctx, .hierarchy_request, true);
        return false;
    }
    if (child.parent != parent) {
        try dom.throwError(ctx, .not_found, true);
        return false;
    }
    switch (n.type) {
        c.XML_DOCUMENT_FRAG_NODE, c.XML_DTD_NODE, c.XML_ELEMENT_NODE, c.XML_TEXT_NODE, c.XML_CDATA_SECTION_NODE, c.XML_COMMENT_NODE, c.XML_PI_NODE => {},
        else => {
            try dom.throwError(ctx, .hierarchy_request, true);
            return false;
        },
    }
    const parent_is_document = dom.isDocument(parent);
    if (parent_is_document and (n.type == c.XML_TEXT_NODE or n.type == c.XML_CDATA_SECTION_NODE)) {
        try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot insert text as a child of a document", true);
        return false;
    }
    if (!parent_is_document and n.type == c.XML_DTD_NODE) {
        try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot insert a document type into anything other than a document", true);
        return false;
    }
    if (parent_is_document) {
        if (n.type == c.XML_DOCUMENT_FRAG_NODE) {
            if (!try tree.fragmentInsertionHierarchyCheckReplace(ctx, parent, n, child)) return false;
        } else if (n.type == c.XML_ELEMENT_NODE) {
            if (c.xmlDocGetRootElement(@ptrCast(parent)) != child) {
                try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot have more than one element child in a document", true);
                return false;
            }
            if (dom.hasSiblingFollowingNode(child, c.XML_DTD_NODE)) {
                try dom.throwErrorMsg(ctx, .hierarchy_request, "Document types must be the first child in a document", true);
                return false;
            }
        } else if (n.type == c.XML_DTD_NODE) {
            const doc: *c.xmlDoc = @ptrCast(parent);
            if (@as(?*c.xmlNode, @ptrCast(doc.intSubset)) != child or dom.hasSiblingPrecedingNode(child, c.XML_ELEMENT_NODE)) {
                try dom.throwErrorMsg(ctx, .hierarchy_request, "Document types must be the first child in a document", true);
                return false;
            }
        }
    }
    return true;
}

pub fn modernReplaceChild(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const newnode = try p.object(0, "node", "Dom\\Node");
    const oldnode = try p.object(1, "child", "Dom\\Node");
    const self = try this(ctx);
    const nodep = self.node;
    var newchild = (try dom.getObj(ctx, newnode)).node;
    const oldchild = (try dom.getObj(ctx, oldnode)).node;
    if (newchild.doc != nodep.doc and newchild.doc != null) {
        try dom.throwError(ctx, .wrong_document, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    if (!try replaceNodeValidityChecks(ctx, nodep, newchild, oldchild)) return error.RuntimeError;
    if (newchild.doc == null and nodep.doc != null) {
        _ = c.xmlSetTreeDoc(newchild, nodep.doc);
        dom.setDocumentRefPointers(newchild, self.intern.nobj.document);
    }
    if (newchild.type == c.XML_DOCUMENT_FRAG_NODE) {
        const prevsib = oldchild.prev;
        const nextsib = oldchild.next;
        c.xmlUnlinkNode(oldchild);
        if (insertFragment(nodep, prevsib, nextsib, newchild)) |nc| newchild = nc;
    } else if (oldchild != newchild) {
        const int_subset = c.xmlGetIntSubset(nodep.doc);
        const replacedoctype = @as(?*c.xmlNode, @ptrCast(int_subset)) == oldchild;
        _ = c.xmlReplaceNode(oldchild, newchild);
        if (replacedoctype) nodep.doc.*.intSubset = @ptrCast(newchild);
    }
    libxml.invalidateNodeListCache(self.intern.nobj.document);
    return dom.retObj(ctx, oldchild, self.intern);
}

pub fn modernRemoveChild(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).object(0, "child", "Dom\\Node");
    const self = try this(ctx);
    const nodep = self.node;
    const child = (try dom.getObj(ctx, node_obj)).node;
    const stricterror = dom.strictError(self.intern.nobj.document);
    if (nodep.children == null or child.parent != nodep) {
        try dom.throwError(ctx, .not_found, stricterror);
        return dom.false_result;
    }
    if (dom.nodeIsReadOnly(nodep) or (child.parent != null and dom.nodeIsReadOnly(child.parent))) {
        try dom.throwError(ctx, .no_modification_allowed, stricterror);
        return dom.false_result;
    }
    c.xmlUnlinkNode(child);
    libxml.invalidateNodeListCache(self.intern.nobj.document);
    return dom.retObj(ctx, child, self.intern);
}

pub fn modernAppendChild(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).object(0, "node", "Dom\\Node");
    const self = try this(ctx);
    const child = (try dom.getObj(ctx, node_obj)).node;
    // pre-insertion's parent check; append doesn't do it
    if (tree.preInsertIsParentInvalid(self.node)) {
        try dom.throwError(ctx, .hierarchy_request, true);
        return error.RuntimeError;
    }
    libxml.invalidateNodeListCache(self.intern.nobj.document);
    try tree.nodeAppend(ctx, self.intern.nobj.document, child, self.node);
    return dom.retObj(ctx, child, self.intern);
}

pub fn modernIsSameNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).objectOrNull(0, "otherNode", "Dom\\Node") orelse return dom.false_result;
    const self = try this(ctx);
    const other = try dom.getObj(ctx, node_obj);
    return dom.boolResult(self.node == other.node);
}

pub fn modernIsEqualNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).objectOrNull(0, "otherNode", "Dom\\Node") orelse return dom.false_result;
    const other = try dom.getObj(ctx, node_obj);
    const self = try this(ctx);
    if (self.node == other.node) return dom.true_result;
    const equal = isEqualNode(self.node, other.node, true);
    try dom.takeStackOverflow(ctx, "Maximum call stack size reached.");
    return dom.boolResult(equal);
}

// https://dom.spec.whatwg.org/#locate-a-namespace-prefix
fn locateANamespacePrefix(elem_in: *c.xmlNode, uri: [*:0]const u8) ?[*c]const u8 {
    var elem: ?*c.xmlNode = elem_in;
    while (elem) |e| {
        if (e.ns != null and e.ns.*.prefix != null and c.xmlStrEqual(e.ns.*.href, uri) != 0) return e.ns.*.prefix;
        var attr: ?*c.xmlAttr = e.properties;
        while (attr) |at| : (attr = at.next) {
            if (at.ns != null and at.children != null and c.xmlStrEqual(at.ns.*.prefix, "xmlns") != 0 and c.xmlStrEqual(at.children.*.content, uri) != 0) return at.name;
        }
        elem = e.parent;
        if (elem != null and elem.?.type != c.XML_ELEMENT_NODE) break;
    }
    return null;
}

pub fn modernLookupPrefix(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const uri = try dom.args(ctx, a).strOrNull(0, "namespace") orelse "";
    const self = try this(ctx);
    const nodep = self.node;
    if (uri.len == 0) return dom.null_result;
    const lookupp: ?*c.xmlNode = switch (nodep.type) {
        c.XML_ELEMENT_NODE => nodep,
        c.XML_DOCUMENT_NODE, c.XML_HTML_DOCUMENT_NODE => c.xmlDocGetRootElement(@ptrCast(nodep)),
        c.XML_ENTITY_NODE, c.XML_NOTATION_NODE, c.XML_DOCUMENT_FRAG_NODE, c.XML_DOCUMENT_TYPE_NODE, c.XML_DTD_NODE => return dom.null_result,
        else => nodep.parent,
    };
    const l = lookupp orelse return dom.null_result;
    const uri_z = try dom.zstr(ctx, uri);
    const result = locateANamespacePrefix(l, uri_z.ptr) orelse return dom.null_result;
    return dom.cstrResult(ctx, result);
}

fn eqlCiOpt(prefix: ?[]const u8, lit: []const u8) bool {
    const pfx = prefix orelse return false;
    return std.ascii.eqlIgnoreCase(pfx, lit);
}

// https://dom.spec.whatwg.org/#locate-a-namespace
pub fn locateANamespace(node_in: *const c.xmlNode, prefix: ?[]const u8) ?[*c]const u8 {
    var node: *const c.xmlNode = node_in;
    if (node.type == c.XML_ELEMENT_NODE) {
        if (eqlCiOpt(prefix, "xml")) return dom.DOM_XML_NS_URI;
        if (eqlCiOpt(prefix, "xmlns")) return dom.DOM_XMLNS_NS_URI;
        var pz_buf: [256]u8 = undefined;
        // php compares a C string: up to the first NUL
        const pfx_c: ?[]const u8 = if (prefix) |pr| std.mem.sliceTo(pr, 0) else null;
        const pz: [*c]const u8 = if (pfx_c) |pr| blk: {
            if (pr.len >= pz_buf.len) break :blk null;
            @memcpy(pz_buf[0..pr.len], pr);
            pz_buf[pr.len] = 0;
            break :blk &pz_buf;
        } else null;
        if (pfx_c != null and pz == null) return null;
        while (true) {
            if (node.ns != null and c.xmlStrEqual(node.ns.*.prefix, pz) != 0) return node.ns.*.href;
            var attr: ?*c.xmlAttr = node.properties;
            while (attr) |at| : (attr = at.next) {
                const ans: *c.xmlNs = at.ns orelse continue;
                if (!dom.nsc.isFastEx(ans, dom.nsc.xmlns_token)) continue;
                if ((pz != null and c.xmlStrEqual(ans.prefix, "xmlns") != 0 and c.xmlStrEqual(at.name, pz) != 0) or
                    (pz == null and ans.prefix == null and c.xmlStrEqual(at.name, "xmlns") != 0))
                {
                    if (at.children != null and at.children.*.content[0] != 0) return at.children.*.content;
                    return null;
                }
            }
            const parent: ?*c.xmlNode = node.parent;
            if (parent == null or parent.?.type != c.XML_ELEMENT_NODE) return null;
            node = parent.?;
        }
    } else if (dom.isDocument(node)) {
        const root = c.xmlDocGetRootElement(@ptrCast(@constCast(node))) orelse return null;
        return locateANamespace(root, prefix);
    } else if (node.type == c.XML_DTD_NODE or node.type == c.XML_DOCUMENT_FRAG_NODE) {
        return null;
    } else {
        const parent: ?*c.xmlNode = node.parent;
        if (parent == null or parent.?.type != c.XML_ELEMENT_NODE) return null;
        return locateANamespace(parent.?, prefix);
    }
}

pub fn modernIsDefaultNamespace(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const uri_in = try dom.args(ctx, a).strOrNull(0, "namespace");
    const self = try this(ctx);
    const uri: ?[*:0]const u8 = if (uri_in == null or uri_in.?.len == 0) null else (try dom.zstr(ctx, uri_in.?)).ptr;
    const ns_uri = locateANamespace(self.node, null);
    return dom.boolResult(c.xmlStrEqual(uri, ns_uri orelse null) != 0);
}

pub fn modernGetNodePath(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try noArgs(ctx, a);
    const self = try this(ctx);
    const value = c.xmlGetNodePath(self.node) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    defer c.xmlFree.?(value);
    return dom.cstrResult(ctx, value);
}

pub fn modernContains(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const other = try dom.args(ctx, a).objectOrNull(0, "other", "Dom\\Node") orelse return dom.false_result;
    var otherp: ?*c.xmlNode = (try dom.getObj(ctx, other)).node;
    const thisp = (try this(ctx)).node;
    while (otherp) |o| {
        if (o == thisp) return dom.true_result;
        otherp = o.parent;
    }
    return dom.false_result;
}

pub const props = [_]dom.Prop{
    .{ .name = "nodeName", .read = nodeNameRead, .decl = "DOMNode" },
    .{ .name = "nodeValue", .read = nodeValueRead, .write = nodeValueWrite, .type = "?string", .decl = "DOMNode" },
    .{ .name = "nodeType", .read = nodeTypeRead, .decl = "DOMNode" },
    .{ .name = "parentNode", .read = parentNodeRead, .decl = "DOMNode" },
    .{ .name = "parentElement", .read = parentElementRead, .decl = "DOMNode" },
    .{ .name = "childNodes", .read = childNodesRead, .decl = "DOMNode" },
    .{ .name = "firstChild", .read = firstChildRead, .decl = "DOMNode" },
    .{ .name = "lastChild", .read = lastChildRead, .decl = "DOMNode" },
    .{ .name = "previousSibling", .read = previousSiblingRead, .decl = "DOMNode" },
    .{ .name = "nextSibling", .read = nextSiblingRead, .decl = "DOMNode" },
    .{ .name = "attributes", .read = attributesRead, .decl = "DOMNode" },
    .{ .name = "isConnected", .read = isConnectedRead, .decl = "DOMNode" },
    .{ .name = "ownerDocument", .read = ownerDocumentRead, .decl = "DOMNode" },
    .{ .name = "namespaceURI", .read = namespaceUriRead, .decl = "DOMNode" },
    .{ .name = "prefix", .read = prefixRead, .write = prefixWrite, .type = "string", .decl = "DOMNode" },
    .{ .name = "localName", .read = localNameRead, .decl = "DOMNode" },
    .{ .name = "baseURI", .read = baseUriRead, .decl = "DOMNode" },
    .{ .name = "textContent", .read = textContentRead, .write = textContentWrite, .type = "string", .decl = "DOMNode" },
};

pub const modern_props = [_]dom.Prop{
    .{ .name = "nodeType", .read = nodeTypeRead, .decl = "Dom\\Node" },
    .{ .name = "nodeName", .read = nodeNameRead, .decl = "Dom\\Node" },
    .{ .name = "baseURI", .read = modernBaseUriRead, .decl = "Dom\\Node" },
    .{ .name = "isConnected", .read = isConnectedRead, .decl = "Dom\\Node" },
    .{ .name = "ownerDocument", .read = ownerDocumentRead, .decl = "Dom\\Node" },
    .{ .name = "parentNode", .read = parentNodeRead, .decl = "Dom\\Node" },
    .{ .name = "parentElement", .read = parentElementRead, .decl = "Dom\\Node" },
    .{ .name = "childNodes", .read = modernChildNodesRead, .decl = "Dom\\Node" },
    .{ .name = "firstChild", .read = firstChildRead, .decl = "Dom\\Node" },
    .{ .name = "lastChild", .read = lastChildRead, .decl = "Dom\\Node" },
    .{ .name = "previousSibling", .read = previousSiblingRead, .decl = "Dom\\Node" },
    .{ .name = "nextSibling", .read = nextSiblingRead, .decl = "Dom\\Node" },
    // writable as declared, but no handler here: the subclasses that write it set theirs
    .{ .name = "nodeValue", .read = nodeValueRead, .type = "?string", .decl = "Dom\\Node", .readonly = true },
    .{ .name = "textContent", .read = textContentRead, .type = "?string", .decl = "Dom\\Node", .readonly = true },
};

pub const namespace_node_props = [_]dom.Prop{
    .{ .name = "nodeName", .read = nodeNameRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "nodeValue", .read = nodeValueRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "nodeType", .read = nodeTypeRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "prefix", .read = prefixRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "localName", .read = localNameRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "namespaceURI", .read = namespaceUriRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "isConnected", .read = isConnectedRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "ownerDocument", .read = ownerDocumentRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "parentNode", .read = parentNodeRead, .decl = "DOMNameSpaceNode" },
    .{ .name = "parentElement", .read = parentElementRead, .decl = "DOMNameSpaceNode" },
};

pub const methods = [_]dom.Method{
    .{ .name = "appendChild", .func = appendChild },
    .{ .name = "C14N", .func = c14n },
    .{ .name = "C14NFile", .func = c14nFile },
    .{ .name = "cloneNode", .func = cloneNodeMethod },
    .{ .name = "getLineNo", .func = getLineNo },
    .{ .name = "getNodePath", .func = getNodePath },
    .{ .name = "hasAttributes", .func = hasAttributes },
    .{ .name = "hasChildNodes", .func = hasChildNodes },
    .{ .name = "insertBefore", .func = insertBefore },
    .{ .name = "isDefaultNamespace", .func = isDefaultNamespace },
    .{ .name = "isSameNode", .func = isSameNode },
    .{ .name = "isEqualNode", .func = isEqualNodeMethod },
    .{ .name = "isSupported", .func = isSupported },
    .{ .name = "lookupNamespaceURI", .func = lookupNamespaceURI },
    .{ .name = "lookupPrefix", .func = lookupPrefix },
    .{ .name = "normalize", .func = normalize },
    .{ .name = "removeChild", .func = removeChild },
    .{ .name = "replaceChild", .func = replaceChild },
    .{ .name = "contains", .func = contains },
    .{ .name = "getRootNode", .func = getRootNode },
    .{ .name = "compareDocumentPosition", .func = compareDocumentPosition },
    .{ .name = "__sleep", .func = sleep },
    .{ .name = "__wakeup", .func = wakeup },
};
