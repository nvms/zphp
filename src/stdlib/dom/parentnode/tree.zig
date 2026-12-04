// php's ext/dom/parentnode/tree.c: ParentNode's and ChildNode's methods
// (append, prepend, before, after, replaceWith, replaceChildren, remove),
// the pre-insert validity checks and the element child properties

const std = @import("std");
const dom = @import("../php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const vm_mod = @import("../../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

// dom_parent_node_children_read: one collection per node ([SameObject])
pub fn childrenRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    if (dom.probe_object) |p| return .{ .object = p };
    if (i.children == null) {
        const obj = try ctx.createObject("Dom\\HTMLCollection");
        obj.retain();
        i.children = obj;
        const mi = try dom.ensure(ctx.vm, obj);
        try @import("../obj_map.zig").createObjMap(i, mi, null, null, null, &@import("../obj_map.zig").child_elements);
    }
    return .{ .object = i.children.? };
}

pub fn firstElementChildRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    var first: ?*c.xmlNode = nodep.children;
    while (first) |f| {
        if (f.type == c.XML_ELEMENT_NODE) break;
        first = f.next;
    }
    return dom.createNullableObject(ctx, first, i);
}

pub fn lastElementChildRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    var last: ?*c.xmlNode = nodep.last;
    while (last) |l| {
        if (l.type == c.XML_ELEMENT_NODE) break;
        last = l.prev;
    }
    return dom.createNullableObject(ctx, last, i);
}

pub fn childElementCountRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    var count: i64 = 0;
    var first: ?*c.xmlNode = nodep.children;
    while (first) |f| : (first = f.next) {
        if (f.type == c.XML_ELEMENT_NODE) count += 1;
    }
    return .{ .int = count };
}

fn cannotCreateTempNodes(ctx: *NativeContext) RuntimeError!void {
    try dom.throwErrorMsg(ctx, .invalid_modification, "Unable to allocate temporary nodes", true);
}

fn isNodeInList(nodes: []const Value, node_to_find: *const c.xmlNode) bool {
    for (nodes) |n| {
        if (n == .object) {
            if (dom.getNode(dom.intern(n.object))) |x| if (x == node_to_find) return true;
        }
    }
    return false;
}

fn docFromContextNode(context_node: *c.xmlNode) ?*c.xmlDoc {
    if (dom.isDocument(context_node)) return @ptrCast(context_node);
    return context_node.doc;
}

fn addChildWithoutMerging(parent: *c.xmlNode, child: *c.xmlNode) void {
    if (parent.children == null) {
        parent.children = child;
    } else {
        const last = parent.last;
        last.*.next = child;
        child.prev = last;
    }
    parent.last = child;
    child.parent = parent;
}

fn fragmentAssignParentNode(parent: *c.xmlNode, fragment: *c.xmlNode) void {
    var node: ?*c.xmlNode = fragment.children;
    while (node) |n| {
        n.parent = parent;
        if (n == fragment.last) break;
        node = n.next;
    }
}

pub fn preInsertIsParentInvalid(parent: *const c.xmlNode) bool {
    return parent.type != c.XML_DOCUMENT_NODE and parent.type != c.XML_HTML_DOCUMENT_NODE and parent.type != c.XML_ELEMENT_NODE and parent.type != c.XML_DOCUMENT_FRAG_NODE;
}

fn followSpecDoc(document: ?*const libxml.RefObj) bool {
    const d = document orelse return false;
    return d.class_type == .modern;
}

fn fragmentCommonHierarchyCheck(ctx: *NativeContext, node: *c.xmlNode, seen_element: *bool) RuntimeError!bool {
    var iter: ?*c.xmlNode = node.children;
    seen_element.* = false;
    while (iter) |it| : (iter = it.next) {
        if (it.type == c.XML_ELEMENT_NODE) {
            if (seen_element.*) {
                try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot have more than one element child in a document", true);
                return false;
            }
            seen_element.* = true;
        } else if (it.type == c.XML_TEXT_NODE or it.type == c.XML_CDATA_SECTION_NODE) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot insert text as a child of a document", true);
            return false;
        }
    }
    return true;
}

pub fn fragmentInsertionHierarchyCheckPreInsertion(ctx: *NativeContext, parent: *c.xmlNode, node: *c.xmlNode, child: ?*c.xmlNode) RuntimeError!bool {
    var seen_element = false;
    if (!try fragmentCommonHierarchyCheck(ctx, node, &seen_element)) return false;
    if (seen_element) {
        if (dom.hasChildOfType(parent, c.XML_ELEMENT_NODE)) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot have more than one element child in a document", true);
            return false;
        }
        if (child) |ch| if (ch.type == c.XML_DTD_NODE or dom.hasSiblingFollowingNode(ch, c.XML_DTD_NODE)) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "Document types must be the first child in a document", true);
            return false;
        };
    }
    return true;
}

// php_dom_fragment_insertion_hierarchy_check_replace
pub fn fragmentInsertionHierarchyCheckReplace(ctx: *NativeContext, parent: *c.xmlNode, node: *c.xmlNode, child: *c.xmlNode) RuntimeError!bool {
    var seen_element = false;
    if (!try fragmentCommonHierarchyCheck(ctx, node, &seen_element)) return false;
    if (seen_element) {
        var iter: ?*c.xmlNode = parent.children;
        while (iter) |it| : (iter = it.next) {
            if (it.type == c.XML_ELEMENT_NODE and it != child) {
                try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot have more than one element child in a document", true);
                return false;
            }
        }
        if (dom.hasSiblingFollowingNode(child, c.XML_DTD_NODE)) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "Document types must be the first child in a document", true);
            return false;
        }
    }
    return true;
}

// dom_is_pre_insert_valid_without_step_1
fn isPreInsertValidWithoutStep1(ctx: *NativeContext, document: ?*libxml.RefObj, parent: *c.xmlNode, node: *c.xmlNode, child: ?*c.xmlNode, document_node: ?*c.xmlDoc) RuntimeError!bool {
    const strict = dom.strictError(document);
    if (preInsertIsParentInvalid(parent)) {
        try dom.throwError(ctx, .hierarchy_request, strict);
        return false;
    }
    if (node.doc != document_node) {
        try dom.throwError(ctx, .wrong_document, strict);
        return false;
    }
    if (child) |ch| if (ch.parent != parent) {
        try dom.throwError(ctx, .not_found, strict);
        return false;
    };
    const modern = followSpecDoc(document);
    const parent_is_document = dom.isDocument(parent);
    if (!dom.hierarchyOk(parent, node) or node.type == c.XML_ATTRIBUTE_NODE or
        (modern and (node.type == c.XML_ENTITY_REF_NODE or node.type == c.XML_ENTITY_NODE or node.type == c.XML_NOTATION_NODE or
            dom.isDocument(node) or node.type >= c.XML_ELEMENT_DECL)))
    {
        try dom.throwError(ctx, .hierarchy_request, strict);
        return false;
    }
    if (modern) {
        if (parent_is_document and (node.type == c.XML_TEXT_NODE or node.type == c.XML_CDATA_SECTION_NODE)) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot insert text as a child of a document", true);
            return false;
        }
        if (!parent_is_document and node.type == c.XML_DTD_NODE) {
            try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot insert a document type into anything other than a document", true);
            return false;
        }
        if (parent_is_document) {
            if (node.type == c.XML_DOCUMENT_FRAG_NODE) {
                if (!try fragmentInsertionHierarchyCheckPreInsertion(ctx, parent, node, child)) return false;
            } else if (node.type == c.XML_ELEMENT_NODE) {
                if (dom.hasChildOfType(parent, c.XML_ELEMENT_NODE)) {
                    try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot have more than one element child in a document", true);
                    return false;
                }
                if (child) |ch| if (ch.type == c.XML_DTD_NODE or dom.hasSiblingFollowingNode(ch, c.XML_DTD_NODE)) {
                    try dom.throwErrorMsg(ctx, .hierarchy_request, "Document types must be the first child in a document", true);
                    return false;
                };
            } else if (node.type == c.XML_DTD_NODE) {
                if (dom.hasChildOfType(parent, c.XML_DTD_NODE)) {
                    try dom.throwErrorMsg(ctx, .hierarchy_request, "Cannot have more than one document type", true);
                    return false;
                }
                if ((child != null and dom.hasSiblingPrecedingNode(child.?, c.XML_ELEMENT_NODE)) or (child == null and dom.hasChildOfType(parent, c.XML_ELEMENT_NODE))) {
                    try dom.throwErrorMsg(ctx, .hierarchy_request, "Document types must be the first child in a document", true);
                    return false;
                }
            }
        }
    }
    return true;
}

fn freeNodeAfterSingleNodeCreation(node: *c.xmlNode) void {
    var child: ?*c.xmlNode = node.children;
    while (child) |ch| {
        const next = ch.next;
        c.xmlUnlinkNode(ch);
        if (ch._private == null) c.xmlFreeNode(ch);
        child = next;
    }
}

// dom_zvals_to_single_node
fn zvalsToSingleNode(ctx: *NativeContext, document: ?*libxml.RefObj, context_node: *c.xmlNode, nodes: []const Value) RuntimeError!?*c.xmlNode {
    const document_node = docFromContextNode(context_node);
    if (nodes.len == 1) {
        if (nodes[0] == .object) return dom.getNode(dom.intern(nodes[0].object));
        const s = nodes[0].string.bytes();
        const z = try dom.zstr(ctx, s);
        const node = c.xmlNewDocTextLen(document_node, z.ptr, @intCast(s.len));
        if (node == null) try cannotCreateTempNodes(ctx);
        return node;
    }
    const node = c.xmlNewDocFragment(document_node) orelse {
        try cannotCreateTempNodes(ctx);
        return null;
    };
    for (nodes) |v| {
        if (v == .object) {
            const new_node = dom.getNode(dom.intern(v.object)) orelse {
                try dom.throwError(ctx, .invalid_state, true);
                return failSingle(node);
            };
            if (!try isPreInsertValidWithoutStep1(ctx, document, node, new_node, null, document_node)) return failSingle(node);
            if (new_node.parent != null) c.xmlUnlinkNode(new_node);
            if (new_node.type == c.XML_DOCUMENT_FRAG_NODE) {
                var cur: ?*c.xmlNode = new_node.children;
                while (cur) |ch| {
                    const next = ch.next;
                    c.xmlUnlinkNode(ch);
                    addChildWithoutMerging(node, ch);
                    cur = next;
                }
            } else {
                addChildWithoutMerging(node, new_node);
            }
        } else {
            const s = v.string.bytes();
            const z = try dom.zstr(ctx, s);
            const text = c.xmlNewDocTextLen(document_node, z.ptr, @intCast(s.len)) orelse {
                try cannotCreateTempNodes(ctx);
                return failSingle(node);
            };
            addChildWithoutMerging(node, text);
        }
    }
    return node;
}

fn failSingle(node: *c.xmlNode) ?*c.xmlNode {
    freeNodeAfterSingleNodeCreation(node);
    c.xmlFree.?(node);
    return null;
}

// dom_sanity_check_node_list_types
fn sanityCheckNodeListTypes(ctx: *NativeContext, nodes: []const Value, node_ce: []const u8) RuntimeError!void {
    for (nodes, 0..) |v, i| {
        switch (v) {
            .object => |o| if (!ctx.vm.isInstanceOf(o.class_name, node_ce)) {
                return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #{d} must be of type {s}|string, {s} given", .{ dom.label(ctx), i + 1, node_ce, o.class_name });
            },
            .string => |s| if (s.bytes().len > std.math.maxInt(c_int)) {
                return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #{d} must be less than or equal to {d} bytes long", .{ dom.label(ctx), i + 1, std.math.maxInt(c_int) });
            },
            else => return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #{d} must be of type {s}|string, {s} given", .{ dom.label(ctx), i + 1, node_ce, zvalTypeName(v) }),
        }
    }
}

// zend_zval_type_name
fn zvalTypeName(v: Value) []const u8 {
    return switch (v) {
        .null, .undef => "null",
        .bool => "bool",
        .int => "int",
        .float => "float",
        .array => "array",
        .resource => "resource",
        else => v.valueName(),
    };
}

fn preInsertHelper(insertion_point: ?*c.xmlNode, parent: *c.xmlNode, newchild: *c.xmlNode, last: *c.xmlNode) void {
    if (insertion_point) |ip| {
        last.next = ip;
        if (@as(?*c.xmlNode, ip.prev)) |p| {
            p.next = newchild;
            newchild.prev = p;
        }
        ip.prev = last;
        if (parent.children == ip) parent.children = newchild;
    } else {
        if (parent.children != null) {
            newchild.prev = parent.last;
            parent.last.*.next = newchild;
        } else {
            parent.children = newchild;
        }
        parent.last = last;
    }
}

fn insertNodeListCleanup(node: *c.xmlNode) void {
    if (node._private != null) return;
    if (node.type == c.XML_DOCUMENT_FRAG_NODE) {
        freeNodeAfterSingleNodeCreation(node);
        c.xmlFree.?(node);
    } else if (node.type == c.XML_TEXT_NODE) {
        c.xmlFreeNode(node);
    }
}

fn insertNodeListUnchecked(document: ?*libxml.RefObj, node: *c.xmlNode, parent: *c.xmlNode, insertion_point_in: ?*c.xmlNode) void {
    if (node.type == c.XML_DOCUMENT_FRAG_NODE) {
        if (@as(?*c.xmlNode, node.children)) |newchild| {
            const last = node.last;
            preInsertHelper(insertion_point_in, parent, newchild, last);
            fragmentAssignParentNode(parent, node);
            if (!followSpecDoc(document)) dom.reconcileNsList(parent.doc, newchild, last);
            if (parent.doc != null and newchild.type == c.XML_DTD_NODE) {
                parent.doc.*.intSubset = @ptrCast(newchild);
                newchild.parent = @ptrCast(parent.doc);
            }
        }
        if (node._private == null) {
            c.xmlFree.?(node);
        } else {
            node.children = null;
            node.last = null;
        }
    } else {
        var insertion_point = insertion_point_in;
        if (insertion_point == node) insertion_point = node.next;
        c.xmlUnlinkNode(node);
        preInsertHelper(insertion_point, parent, node, node);
        node.parent = parent;
        if (parent.doc != null and node.type == c.XML_DTD_NODE) {
            parent.doc.*.intSubset = @ptrCast(node);
            node.parent = @ptrCast(parent.doc);
        } else if (!followSpecDoc(document)) {
            dom.reconcileNs(parent.doc, node);
        }
    }
}

// php_dom_pre_insert
pub fn preInsert(ctx: *NativeContext, document: ?*libxml.RefObj, node_opt: ?*c.xmlNode, parent: *c.xmlNode, insertion_point: ?*c.xmlNode) RuntimeError!bool {
    const node = node_opt orelse return false;
    if (try isPreInsertValidWithoutStep1(ctx, document, parent, node, insertion_point, parent.doc)) {
        insertNodeListUnchecked(document, node, parent, insertion_point);
        return true;
    }
    insertNodeListCleanup(node);
    return false;
}

pub fn nodeAppend(ctx: *NativeContext, document: ?*libxml.RefObj, node: ?*c.xmlNode, parent: *c.xmlNode) RuntimeError!void {
    _ = try preInsert(ctx, document, node, parent, null);
}

fn nodeCe(context: *DomObject) []const u8 {
    return if (followSpecDoc(context.nobj.document)) "Dom\\Node" else "DOMNode";
}

pub fn append(ctx: *NativeContext, context: *DomObject, nodes: []const Value) RuntimeError!void {
    try sanityCheckNodeListTypes(ctx, nodes, nodeCe(context));
    const parent = dom.getNode(context).?;
    libxml.invalidateNodeListCache(context.nobj.document);
    const node = try zvalsToSingleNode(ctx, context.nobj.document, parent, nodes) orelse return;
    try nodeAppend(ctx, context.nobj.document, node, parent);
}

pub fn prepend(ctx: *NativeContext, context: *DomObject, nodes: []const Value) RuntimeError!void {
    const parent = dom.getNode(context).?;
    if (parent.children == null) return append(ctx, context, nodes);
    try sanityCheckNodeListTypes(ctx, nodes, nodeCe(context));
    libxml.invalidateNodeListCache(context.nobj.document);
    const node = try zvalsToSingleNode(ctx, context.nobj.document, parent, nodes) orelse return;
    _ = try preInsert(ctx, context.nobj.document, node, parent, parent.children);
}

pub fn after(ctx: *NativeContext, context: *DomObject, nodes: []const Value) RuntimeError!void {
    try sanityCheckNodeListTypes(ctx, nodes, nodeCe(context));
    const thisp = dom.getNode(context).?;
    const parent: *c.xmlNode = thisp.parent orelse return;
    var viable_next: ?*c.xmlNode = thisp.next;
    while (viable_next) |n| {
        if (!isNodeInList(nodes, n)) break;
        viable_next = n.next;
    }
    libxml.invalidateNodeListCache(context.nobj.document);
    const fragment = try zvalsToSingleNode(ctx, context.nobj.document, parent, nodes);
    _ = try preInsert(ctx, context.nobj.document, fragment, parent, viable_next);
}

pub fn before(ctx: *NativeContext, context: *DomObject, nodes: []const Value) RuntimeError!void {
    try sanityCheckNodeListTypes(ctx, nodes, nodeCe(context));
    const thisp = dom.getNode(context).?;
    const parent: *c.xmlNode = thisp.parent orelse return;
    var viable_prev: ?*c.xmlNode = thisp.prev;
    while (viable_prev) |p| {
        if (!isNodeInList(nodes, p)) break;
        viable_prev = p.prev;
    }
    libxml.invalidateNodeListCache(context.nobj.document);
    const fragment = try zvalsToSingleNode(ctx, context.nobj.document, parent, nodes);
    const insertion = if (viable_prev) |p| p.next else parent.children;
    _ = try preInsert(ctx, context.nobj.document, fragment, parent, insertion);
}

fn childRemovalPreconditions(ctx: *NativeContext, child: *const c.xmlNode, context: *const DomObject) RuntimeError!bool {
    if (dom.nodeIsReadOnly(child) or (child.parent != null and dom.nodeIsReadOnly(child.parent))) {
        try dom.throwError(ctx, .no_modification_allowed, dom.strictError(context.nobj.document));
        return false;
    }
    if (child.parent == null) {
        try dom.throwError(ctx, .not_found, dom.strictError(context.nobj.document));
        return false;
    }
    return true;
}

pub fn remove(ctx: *NativeContext, context: *DomObject) RuntimeError!void {
    const child = dom.getNode(context).?;
    if (!try childRemovalPreconditions(ctx, child, context)) return;
    libxml.invalidateNodeListCache(context.nobj.document);
    c.xmlUnlinkNode(child);
}

pub fn replaceWith(ctx: *NativeContext, context: *DomObject, nodes: []const Value) RuntimeError!void {
    try sanityCheckNodeListTypes(ctx, nodes, nodeCe(context));
    const child = dom.getNode(context).?;
    const parent: *c.xmlNode = child.parent orelse return;
    var viable_next: ?*c.xmlNode = child.next;
    while (viable_next) |n| {
        if (!isNodeInList(nodes, n)) break;
        viable_next = n.next;
    }
    if (!try childRemovalPreconditions(ctx, child, context)) return;
    libxml.invalidateNodeListCache(context.nobj.document);
    const node = try zvalsToSingleNode(ctx, context.nobj.document, parent, nodes) orelse return;
    if (try isPreInsertValidWithoutStep1(ctx, context.nobj.document, parent, node, viable_next, parent.doc)) {
        if (child.parent != node) c.xmlUnlinkNode(child);
        insertNodeListUnchecked(context.nobj.document, node, parent, viable_next);
    } else {
        insertNodeListCleanup(node);
    }
}

pub fn replaceChildren(ctx: *NativeContext, context: *DomObject, nodes: []const Value) RuntimeError!void {
    try sanityCheckNodeListTypes(ctx, nodes, nodeCe(context));
    const thisp = dom.getNode(context).?;
    libxml.invalidateNodeListCache(context.nobj.document);
    const node = try zvalsToSingleNode(ctx, context.nobj.document, thisp, nodes) orelse return;
    if (try isPreInsertValidWithoutStep1(ctx, context.nobj.document, thisp, node, null, thisp.doc)) {
        dom.removeAllChildren(thisp);
        _ = try preInsert(ctx, context.nobj.document, node, thisp, null);
    } else {
        insertNodeListCleanup(node);
    }
}

// the php methods: DOM_GET_THIS_INTERN, then the variadic node list
fn thisIntern(ctx: *NativeContext) RuntimeError!*DomObject {
    return dom.thisIntern(ctx);
}

pub fn appendMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try append(ctx, try thisIntern(ctx), a);
    return dom.null_result;
}

pub fn prependMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try prepend(ctx, try thisIntern(ctx), a);
    return dom.null_result;
}

pub fn afterMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try after(ctx, try thisIntern(ctx), a);
    return dom.null_result;
}

pub fn beforeMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try before(ctx, try thisIntern(ctx), a);
    return dom.null_result;
}

pub fn replaceWithMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try replaceWith(ctx, try thisIntern(ctx), a);
    return dom.null_result;
}

pub fn replaceChildrenMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try replaceChildren(ctx, try thisIntern(ctx), a);
    return dom.null_result;
}

pub fn removeMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try @import("../node.zig").noArgs(ctx, a);
    try remove(ctx, try thisIntern(ctx));
    return dom.null_result;
}
