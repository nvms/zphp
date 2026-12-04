// php's ext/dom/php_dom.c: the dom object every DOM class shares, the
// property handler tables and the handlers that read them, object creation
// for a libxml node, cloning and freeing, and the helpers the classes share.
// the classic API (DOMDocument, DOMNode, DOMXPath, ...) is here; the modern
// Dom\ namespace builds on the same objects

const std = @import("std");
const vm_mod = @import("../../runtime/vm.zig");
const value_mod = @import("../../runtime/value.zig");
const object_properties = @import("../../runtime/object_properties.zig");
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
pub const libxml = @import("../libxml/libxml.zig");
pub const c = libxml.c;
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeProp = vm_mod.NativeProp;
pub const Value = value_mod.Value;
pub const PhpArray = value_mod.PhpArray;
pub const PhpObject = value_mod.PhpObject;
pub const RuntimeError = vm_mod.RuntimeError;
pub const Args = @import("../string_ports.zig").Args;
pub const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;
pub const domexception = @import("domexception.zig");
pub const ErrorCode = domexception.ErrorCode;
const obj_map = @import("obj_map.zig");
pub const nsc = @import("namespace_compat.zig");
pub const private_data_mod = @import("private_data.zig");

const allocator = std.heap.c_allocator;

pub const DOM_XML_NS_URI = "http://www.w3.org/XML/1998/namespace";
pub const DOM_XMLNS_NS_URI = "http://www.w3.org/2000/xmlns/";

// ---------------------------------------------------------------- the dom object

pub const Kind = enum { node, map, xpath, plain, token_list };

// dom_object: the node a DOMNode wraps (php's ptr), the document's reference
// object, and what the list, map and xpath classes keep in ptr instead
pub const DomObject = struct {
    nobj: libxml.NodeObject = .{},
    kind: Kind = .node,
    // DOMNodeList and DOMNamedNodeMap: dom_nnodemap_object
    map: ?*obj_map.NNodeMap = null,
    // DOMXPath: dom_xpath_object
    xpath: ?*@import("xpath.zig").XPathState = null,
    // DOMNameSpaceNode: the object of the element whose declaration it is
    parent_intern: ?*DomObject = null,
    // Dom\TokenList: dom_token_list_object
    token_list: ?*@import("token_list.zig").TokenList = null,
    // the [SameObject] values php caches in a property slot: an element's
    // classList, and the children collection of an element, document or
    // fragment; a clone starts without them
    class_list: ?*PhpObject = null,
    children: ?*PhpObject = null,
    // a modern document's implementation, which a clone shares
    implementation: ?*PhpObject = null,

    pub fn obj(self: *const DomObject) *PhpObject {
        return self.nobj.obj.?;
    }

    pub fn document(self: *const DomObject) ?*libxml.RefObj {
        return self.nobj.document;
    }

    // php's intern->ptr != NULL
    pub fn hasPtr(self: *const DomObject) bool {
        return switch (self.kind) {
            .node => self.nobj.node != null,
            .map => self.map != null,
            .xpath => if (self.xpath) |x| x.ctx != null else false,
            .plain => true,
            .token_list => self.token_list != null,
        };
    }
};

pub fn fromNodeObject(nobj: *libxml.NodeObject) *DomObject {
    return @fieldParentPtr("nobj", nobj);
}

// the dom state of an object, if it has any yet
pub fn intern(obj: *const PhpObject) ?*DomObject {
    return obj.native.get(DomObject, .dom);
}

fn kindOf(vm: *VM, class_name: []const u8) Kind {
    if (vm.isInstanceOf(class_name, "DOMNodeList") or vm.isInstanceOf(class_name, "DOMNamedNodeMap") or
        vm.isInstanceOf(class_name, "Dom\\NodeList") or vm.isInstanceOf(class_name, "Dom\\NamedNodeMap") or
        vm.isInstanceOf(class_name, "Dom\\DtdNamedNodeMap") or vm.isInstanceOf(class_name, "Dom\\HTMLCollection")) return .map;
    if (vm.isInstanceOf(class_name, "DOMXPath") or vm.isInstanceOf(class_name, "Dom\\XPath")) return .xpath;
    if (vm.isInstanceOf(class_name, "DOMImplementation") or vm.isInstanceOf(class_name, "Dom\\Implementation")) return .plain;
    if (vm.isInstanceOf(class_name, "Dom\\TokenList")) return .token_list;
    return .node;
}

// dom_objects_new: the state php makes with the object
pub fn ensure(vm: *VM, obj: *PhpObject) RuntimeError!*DomObject {
    if (intern(obj)) |i| return i;
    const i = allocator.create(DomObject) catch return error.OutOfMemory;
    i.* = .{ .kind = kindOf(vm, obj.class_name) };
    i.nobj.obj = obj;
    obj.native = .{ .kind = .dom, .ptr = @intFromPtr(i) };
    if (i.kind == .map) {
        // dom_nnodemap_objects_new
        i.map = obj_map.NNodeMap.create() catch return error.OutOfMemory;
    }
    if (i.kind == .xpath) try @import("xpath.zig").objectsNew(vm, i);
    return i;
}

// dom_object_get_node
pub fn getNode(i: ?*const DomObject) ?*c.xmlNode {
    const d = i orelse return null;
    if (d.kind != .node) return null;
    const ptr = d.nobj.node orelse return null;
    return ptr.node;
}

// php_dom_object_get_data
pub fn objectGetData(node: *const c.xmlNode) ?*DomObject {
    const ptr = libxml.nodePtrOf(node) orelse return null;
    const nobj = ptr._private orelse return null;
    return fromNodeObject(nobj);
}

pub fn thisObject(ctx: *NativeContext) ?*PhpObject {
    if (ctx.vm.frame_count == 0) return null;
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    return if (v == .object) v.object else null;
}

pub fn label(ctx: *NativeContext) []const u8 {
    return libxml.activeFunction(ctx.vm);
}

pub fn args(ctx: *NativeContext, a: []const Value) Args {
    return Args.init(ctx, label(ctx), a);
}

pub fn throwFmt(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, a: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, a);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException(class, msg);
    return error.RuntimeError;
}

// DOM_GET_INTERN: "Couldn't fetch" for an object never set up
pub fn getIntern(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*DomObject {
    libxml.activate(ctx.vm);
    if (intern(obj)) |i| if (i.hasPtr()) return i;
    return throwFmt(ctx, "Error", "Couldn't fetch {s}", .{obj.class_name});
}

pub fn thisIntern(ctx: *NativeContext) RuntimeError!*DomObject {
    const obj = thisObject(ctx) orelse return throwFmt(ctx, "Error", "Couldn't fetch DOMNode", .{});
    return getIntern(ctx, obj);
}

pub const NodeAndIntern = struct { node: *c.xmlNode, intern: *DomObject };

// DOM_GET_OBJ
pub fn getObj(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NodeAndIntern {
    const i = try getIntern(ctx, obj);
    const node = getNode(i) orelse return throwFmt(ctx, "Error", "Couldn't fetch {s}", .{obj.class_name});
    return .{ .node = node, .intern = i };
}

pub fn getThisObj(ctx: *NativeContext) RuntimeError!NodeAndIntern {
    const obj = thisObject(ctx) orelse return throwFmt(ctx, "Error", "Couldn't fetch DOMNode", .{});
    return getObj(ctx, obj);
}

// the libxml calls a native made may have raised a warning that threw
pub fn finish(ctx: *NativeContext, result: NativeResult) RuntimeError!NativeResult {
    if (libxml.takeDeferredError()) |err| {
        if (result.value == .string) result.value.string.release();
        return err;
    }
    if (ctx.vm.pending_exception != null) {
        if (result.value == .string) result.value.string.release();
        return error.RuntimeError;
    }
    return result;
}

pub fn checkDeferred(ctx: *NativeContext) RuntimeError!void {
    if (libxml.takeDeferredError()) |err| return err;
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
}

pub fn docref(ctx: *NativeContext, level: i64, comptime fmt: []const u8, a: anytype) RuntimeError!void {
    return libxml.docref(ctx.vm, level, fmt, a);
}

pub fn warn(ctx: *NativeContext, comptime fmt: []const u8, a: anytype) RuntimeError!void {
    return libxml.docref(ctx.vm, libxml.E_WARNING, fmt, a);
}

pub fn span(p: [*c]const u8) []const u8 {
    return libxml.span(p);
}

pub fn strResult(ctx: *NativeContext, bytes: []const u8) RuntimeError!NativeResult {
    return NativeResult.copyString(ctx.allocator, bytes) catch return error.OutOfMemory;
}

pub fn cstrResult(ctx: *NativeContext, p: [*c]const u8) RuntimeError!NativeResult {
    return strResult(ctx, span(p));
}

pub fn boolResult(b: bool) NativeResult {
    return NativeResult.scalar(.{ .bool = b });
}

pub fn longResult(n: i64) NativeResult {
    return NativeResult.scalar(.{ .int = n });
}

pub const null_result = NativeResult.scalar(.null);
pub const false_result = NativeResult.scalar(.{ .bool = false });
pub const true_result = NativeResult.scalar(.{ .bool = true });

pub fn objResult(v: Value) NativeResult {
    return NativeResult.borrowed(v);
}

// a string value owned by the caller
pub fn ownedString(ctx: *NativeContext, bytes: []const u8) RuntimeError!Value {
    return .{ .string = Value.String.create(ctx.allocator, bytes) catch return error.OutOfMemory };
}

pub fn zstr(ctx: *NativeContext, bytes: []const u8) RuntimeError![:0]const u8 {
    return ctx.vm.transientZ(bytes);
}

// drops a value a handler produced that nobody kept
pub fn dropValue(vm: *VM, v: Value) void {
    switch (v) {
        .string => |s| s.release(),
        .object => |o| if (o.refcount == 0) {
            o.retain();
            vm.releaseValue(v);
        },
        else => {},
    }
}

// ---------------------------------------------------------------- document properties

const default_doc_props: libxml.DocProps = .{};

// dom_get_doc_props
pub fn docProps(document: ?*libxml.RefObj) *libxml.DocProps {
    if (document) |d| {
        if (d.doc_props) |p| return p;
        const props = allocator.create(libxml.DocProps) catch @panic("out of memory");
        props.* = .{};
        d.doc_props = props;
        return props;
    }
    // php hands back a fresh copy nobody keeps
    const tmp = allocator.create(libxml.DocProps) catch @panic("out of memory");
    tmp.* = .{};
    orphan_props.append(allocator, tmp) catch {};
    return tmp;
}

threadlocal var orphan_props: std.ArrayListUnmanaged(*libxml.DocProps) = .empty;

// dom_get_doc_props_read_only
pub fn docPropsRO(document: ?*const libxml.RefObj) *const libxml.DocProps {
    if (document) |d| if (d.doc_props) |p| return p;
    return &default_doc_props;
}

// dom_copy_document_ref
fn copyDocumentRef(source_doc: ?*libxml.RefObj, dest_doc: ?*libxml.RefObj) void {
    const src = source_doc orelse return;
    const dst = dest_doc orelse return;
    const source = docPropsRO(src);
    const dest = docProps(dst);
    dest.formatoutput = source.formatoutput;
    dest.validateonparse = source.validateonparse;
    dest.resolveexternals = source.resolveexternals;
    dest.preservewhitespace = source.preservewhitespace;
    dest.substituteentities = source.substituteentities;
    dest.stricterror = source.stricterror;
    dest.recover = source.recover;
    if (source.classmap) |map| {
        var copy: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        for (map.keys(), map.values()) |k, v| {
            const key = allocator.dupe(u8, k) catch continue;
            copy.put(allocator, key, v) catch allocator.free(key);
        }
        dest.classmap = copy;
    }
    dst.class_type = src.class_type;
    dst.handlers = src.handlers;
}

// dom_set_doc_classmap
pub fn setDocClassmap(vm: *VM, document: ?*libxml.RefObj, base: []const u8, ce: ?[]const u8) void {
    _ = vm;
    const d = document orelse return;
    const props = docProps(d);
    if (props.classmap == null) {
        if (ce == null) return;
        props.classmap = .empty;
    }
    var map = &props.classmap.?;
    var lower_buf: [256]u8 = undefined;
    const lower = std.ascii.lowerString(lower_buf[0..@min(base.len, lower_buf.len)], base[0..@min(base.len, lower_buf.len)]);
    if (ce) |cls| {
        if (map.getPtr(lower)) |slot| {
            slot.* = cls;
        } else {
            const key = allocator.dupe(u8, lower) catch return;
            map.put(allocator, key, cls) catch allocator.free(key);
        }
    } else if (map.fetchOrderedRemove(lower)) |kv| {
        allocator.free(kv.key);
    }
}

// dom_get_doc_classmap
pub fn getDocClassmap(document: ?*const libxml.RefObj, base: []const u8) []const u8 {
    const d = document orelse return base;
    const props = docPropsRO(d);
    const map = props.classmap orelse return base;
    var lower_buf: [256]u8 = undefined;
    const lower = std.ascii.lowerString(lower_buf[0..@min(base.len, lower_buf.len)], base[0..@min(base.len, lower_buf.len)]);
    return map.get(lower) orelse base;
}

// dom_get_strict_error
pub fn strictError(document: ?*const libxml.RefObj) bool {
    return docPropsRO(document).stricterror;
}

pub fn throwError(ctx: *NativeContext, code: ErrorCode, strict: bool) RuntimeError!void {
    return domexception.throwError(ctx, code, strict);
}

pub fn throwErrorMsg(ctx: *NativeContext, code: ErrorCode, msg: []const u8, strict: bool) RuntimeError!void {
    return domexception.throwErrorWithMessage(ctx, code, msg, strict);
}

// php_dom_follow_spec_intern: the modern API's rules
pub fn followSpecIntern(i: ?*const DomObject) bool {
    const d = i orelse return false;
    const doc = d.nobj.document orelse return false;
    return doc.class_type == .modern;
}

pub fn followSpecNode(node: *const c.xmlNode) bool {
    const ptr = libxml.nodePtrOf(node) orelse return false;
    const object_private = ptr._private orelse return false;
    const doc = object_private.document orelse return false;
    return doc.class_type == .modern;
}

// ---------------------------------------------------------------- node predicates

pub fn nodeIsReadOnly(node: *const c.xmlNode) bool {
    return switch (node.type) {
        c.XML_ENTITY_REF_NODE, c.XML_ENTITY_NODE, c.XML_DOCUMENT_TYPE_NODE, c.XML_NOTATION_NODE, c.XML_DTD_NODE, c.XML_ELEMENT_DECL, c.XML_ATTRIBUTE_DECL, c.XML_ENTITY_DECL, c.XML_NAMESPACE_DECL => true,
        else => node.doc == null,
    };
}

pub fn nodeChildrenValid(node: *const c.xmlNode) bool {
    return switch (node.type) {
        c.XML_DOCUMENT_TYPE_NODE, c.XML_DTD_NODE, c.XML_PI_NODE, c.XML_COMMENT_NODE, c.XML_TEXT_NODE, c.XML_CDATA_SECTION_NODE, c.XML_NOTATION_NODE => false,
        else => true,
    };
}

pub fn isDocument(node: *const c.xmlNode) bool {
    return libxml.isDocument(node);
}

// php_dom_next_in_tree_order
pub fn nextInTreeOrder(nodep_in: *const c.xmlNode, basep: ?*const c.xmlNode) ?*c.xmlNode {
    if (nodep_in.type == c.XML_ELEMENT_NODE and nodep_in.children != null) return nodep_in.children;
    if (@as(?*c.xmlNode, nodep_in.next)) |n| return n;
    var nodep: *const c.xmlNode = nodep_in;
    while (true) {
        const parent: *c.xmlNode = nodep.parent orelse return null;
        if (parent == @as(?*const c.xmlNode, basep)) return null;
        nodep = parent;
        if (@as(?*c.xmlNode, nodep.next)) |n| return n;
    }
}

// php_dom_first_child_of_container_node
pub fn firstChildOfContainer(parent: *c.xmlNode) ?*c.xmlNode {
    if (isDocument(parent)) return c.xmlDocGetRootElement(@ptrCast(parent));
    return parent.children;
}

pub fn contentOrEmpty(node: *const c.xmlNode) []const u8 {
    return if (node.content != null) span(node.content) else "";
}

// dom_hierarchy: whether child may go under parent (false is php's FAILURE)
pub fn hierarchyOk(parent: ?*c.xmlNode, child: ?*c.xmlNode) bool {
    const p = parent orelse return true;
    const ch = child orelse return true;
    if (ch.doc != p.doc) return true;
    if (ch.type == c.XML_DOCUMENT_NODE) return false;
    var nodep: ?*c.xmlNode = p;
    while (nodep) |n| {
        if (n == ch) return false;
        nodep = n.parent;
    }
    return true;
}

// dom_has_feature
pub fn hasFeature(feature: []const u8, version: []const u8) bool {
    if (std.mem.eql(u8, version, "1.0") or std.mem.eql(u8, version, "2.0") or version.len == 0) {
        if (std.ascii.eqlIgnoreCase(feature, "XML") or (std.ascii.eqlIgnoreCase(feature, "Core") and std.mem.eql(u8, version, "1.0"))) return true;
    }
    return false;
}

// dom_match_qualified_name_according_to_spec
pub fn matchQualifiedNameAccordingToSpec(qname: []const u8, nodep: *const c.xmlNode) bool {
    const node_local = span(nodep.name);
    if (@as(?*c.xmlNs, nodep.ns)) |ns| if (ns.*.prefix != null) {
        const prefix = span(ns.*.prefix);
        if (!std.mem.startsWith(u8, qname, prefix)) return false;
        if (qname.len <= prefix.len or qname[prefix.len] != ':') return false;
        return std.mem.eql(u8, qname[prefix.len + 1 ..], node_local);
    };
    return std.mem.eql(u8, node_local, qname);
}

fn matchQualifiedNameForTagNameEquality(local: []const u8, local_lower: []const u8, nodep: *const c.xmlNode, match_qname: bool) bool {
    if (!match_qname) return std.mem.eql(u8, span(nodep.name), local);
    const doc: *c.xmlDoc = nodep.doc;
    const use_lower = doc.type == c.XML_HTML_DOCUMENT_NODE and nsc.isFast(nodep, nsc.html_token);
    return matchQualifiedNameAccordingToSpec(if (use_lower) local_lower else local, nodep);
}

// dom_get_elements_by_tag_name_ns_raw
pub fn getElementsByTagNameNsRaw(basep: *c.xmlNode, nodep_in: ?*c.xmlNode, ns: ?[]const u8, local: []const u8, local_lower: []const u8, cur: *i64, index: i64) ?*c.xmlNode {
    var nodep = nodep_in orelse return null;
    const local_match_any = std.mem.eql(u8, local, "*");
    const ns_match_any = ns == null or std.mem.eql(u8, ns.?, "*");
    const match_qname = ns == null and followSpecNode(basep);
    while (cur.* <= index) {
        if (nodep.type == c.XML_ELEMENT_NODE) {
            if (local_match_any or matchQualifiedNameForTagNameEquality(local, local_lower, nodep, match_qname)) {
                const ns_ok = ns_match_any or (ns.?.len == 0 and nodep.ns == null) or (nodep.ns != null and std.mem.eql(u8, span(nodep.ns.*.href), ns.?));
                if (ns_ok) {
                    if (cur.* == index) return nodep;
                    cur.* += 1;
                }
            }
        }
        nodep = nextInTreeOrder(nodep, basep) orelse return null;
    }
    return null;
}

fn isEmptyNode(nodep: *const c.xmlNode) bool {
    return nodep.content == null or nodep.content[0] == 0;
}

fn freeNodeIfUnheld(node: *c.xmlNode) void {
    if (node._private == null) c.xmlFreeNode(node);
}

fn mergeAdjacentExclusiveTextNodes(node: *c.xmlNode) void {
    var nextp: ?*c.xmlNode = node.next;
    while (nextp) |n| {
        if (n.type != c.XML_TEXT_NODE) break;
        const newnextp = n.next;
        if (n.content != null) _ = c.xmlNodeAddContent(node, n.content);
        c.xmlUnlinkNode(n);
        freeNodeIfUnheld(n);
        nextp = newnextp;
    }
}

// a recursive walk ran out of native stack: the native that started it
// throws php's Error once the walk is back (takeStackOverflow)
threadlocal var stack_overflowed: bool = false;

// dom_normalize_check_stack_limit and its node.c twin
pub fn stackOverflowed() bool {
    if (!vm_mod.stack_limit.overflowed()) return false;
    stack_overflowed = true;
    return true;
}

// throws the Error for a walk that ran out of stack, unless one is pending
pub fn takeStackOverflow(ctx: *NativeContext, msg: []const u8) RuntimeError!void {
    if (!stack_overflowed) return;
    stack_overflowed = false;
    if (ctx.vm.pending_exception == null) try ctx.vm.setPendingException("Error", msg);
    return error.RuntimeError;
}

pub const normalize_overflow_msg = "Maximum call stack size reached. Infinite recursion?";

// php_dom_normalize_legacy
pub fn normalizeLegacy(nodep: *c.xmlNode) void {
    if (stackOverflowed()) return;
    var child: ?*c.xmlNode = nodep.children;
    while (child) |ch| {
        switch (ch.type) {
            c.XML_TEXT_NODE => {
                mergeAdjacentExclusiveTextNodes(ch);
                if (isEmptyNode(ch)) {
                    const nextp = ch.next;
                    c.xmlUnlinkNode(ch);
                    freeNodeIfUnheld(ch);
                    child = nextp;
                    continue;
                }
            },
            c.XML_ELEMENT_NODE => {
                normalizeLegacy(ch);
                var attr: ?*c.xmlAttr = ch.properties;
                while (attr) |a| : (attr = a.*.next) normalizeLegacy(@ptrCast(a));
            },
            else => {},
        }
        child = ch.next;
    }
}

// php_dom_normalize_modern
pub fn normalizeModern(this_node: *c.xmlNode) void {
    if (stackOverflowed()) return;
    var node: ?*c.xmlNode = this_node.children;
    while (node) |n| {
        if (n.type == c.XML_TEXT_NODE) {
            if (isEmptyNode(n)) {
                const next = n.next;
                c.xmlUnlinkNode(n);
                freeNodeIfUnheld(n);
                node = next;
                continue;
            }
            mergeAdjacentExclusiveTextNodes(n);
        } else if (n.type == c.XML_ELEMENT_NODE) {
            normalizeModern(n);
        }
        node = n.next;
    }
}

// dom_reconcile_ns_internal
fn reconcileNsInternal(doc: ?*c.xmlDoc, nodep: *c.xmlNode, search_parent: ?*c.xmlNode) void {
    var prevns: ?*c.xmlNs = null;
    var curns: ?*c.xmlNs = nodep.nsDef;
    while (curns) |cur| {
        const nsdftptr = cur.next;
        var next_prev: ?*c.xmlNs = cur;
        if (cur.href != null) {
            if (c.xmlSearchNsByHref(doc, search_parent, cur.href)) |nsptr| {
                if (cur.prefix == null or c.xmlStrEqual(nsptr.*.prefix, cur.prefix) != 0) {
                    cur.next = null;
                    if (prevns) |p| p.next = nsdftptr else nodep.nsDef = nsdftptr;
                    libxml.setOldNs(doc, cur);
                    next_prev = prevns;
                }
            }
        }
        prevns = next_prev;
        curns = nsdftptr;
    }
}

// dom_reconcile_ns
pub fn reconcileNs(doc: ?*c.xmlDoc, nodep: *c.xmlNode) void {
    if (nodep.type == c.XML_ELEMENT_NODE) {
        reconcileNsInternal(doc, nodep, nodep.parent);
        _ = c.xmlReconciliateNs(doc, nodep);
    }
}

fn reconcileNsListInternal(doc: ?*c.xmlDoc, nodep_in: *c.xmlNode, last: ?*c.xmlNode, search_parent: ?*c.xmlNode) void {
    var nodep = nodep_in;
    while (true) {
        if (nodep.type == c.XML_ELEMENT_NODE) {
            reconcileNsInternal(doc, nodep, search_parent);
            if (@as(?*c.xmlNode, nodep.children)) |ch| reconcileNsListInternal(doc, ch, nodep.last, search_parent);
        }
        if (nodep == last) break;
        nodep = nodep.next orelse break;
    }
}

// dom_reconcile_ns_list
pub fn reconcileNsList(doc: ?*c.xmlDoc, nodep_in: *c.xmlNode, last: ?*c.xmlNode) void {
    reconcileNsListInternal(doc, nodep_in, last, nodep_in.parent);
    var nodep = nodep_in;
    while (true) {
        _ = c.xmlReconciliateNs(doc, nodep);
        if (nodep == last) break;
        nodep = nodep.next orelse break;
    }
}

pub const QName = struct {
    localname: ?[*:0]u8 = null,
    prefix: ?[*:0]u8 = null,

    pub fn free(self: *QName) void {
        if (self.localname) |l| c.xmlFree.?(l);
        if (self.prefix) |p| c.xmlFree.?(p);
        self.* = .{};
    }

    pub fn local(self: QName) []const u8 {
        return if (self.localname) |l| std.mem.span(l) else "";
    }

    pub fn pre(self: QName) ?[]const u8 {
        return if (self.prefix) |p| std.mem.span(p) else null;
    }
};

fn splitQName2(qname: [*:0]const u8, out: *QName) void {
    var prefix: [*c]c.xmlChar = null;
    const l = c.xmlSplitQName2(qname, &prefix);
    out.localname = @ptrCast(l);
    out.prefix = @ptrCast(prefix);
}

// dom_validate_and_extract: 0 or an error code
pub fn validateAndExtract(namespace_in: ?[]const u8, qname: [:0]const u8, out: *QName) ErrorCode {
    const namespace = namespace_in orelse "";
    if (c.xmlValidateQName(qname.ptr, 0) != 0) return .invalid_character;
    splitQName2(qname.ptr, out);
    const prefix = out.pre();
    if (prefix != null and namespace.len == 0) return .namespace;
    if (!std.mem.eql(u8, namespace, DOM_XML_NS_URI) and prefix != null and std.mem.eql(u8, prefix.?, "xml")) return .namespace;
    if ((std.mem.eql(u8, qname, "xmlns") or (prefix != null and std.mem.eql(u8, prefix.?, "xmlns"))) and !std.mem.eql(u8, namespace, DOM_XMLNS_NS_URI)) return .namespace;
    if (std.mem.eql(u8, namespace, DOM_XMLNS_NS_URI) and !std.mem.eql(u8, qname, "xmlns") and !(prefix != null and std.mem.eql(u8, prefix.?, "xmlns"))) return .namespace;
    if (out.localname == null) out.localname = @ptrCast(c.xmlStrdup(qname.ptr));
    return .none;
}

// dom_check_qname
pub fn checkQName(qname: [:0]const u8, out: *QName, uri_len: usize, name_len: usize) ErrorCode {
    if (name_len == 0) return .namespace;
    splitQName2(qname.ptr, out);
    if (out.localname == null) {
        out.localname = @ptrCast(c.xmlStrdup(qname.ptr));
        if (out.prefix == null and uri_len == 0) return .none;
    }
    if (c.xmlValidateQName(qname.ptr, 0) != 0) return .namespace;
    if (out.prefix != null and uri_len == 0) return .namespace;
    return .none;
}

// dom_get_ns_resolve_prefix_conflict
pub fn getNsResolvePrefixConflict(tree: *c.xmlNode, uri: [*:0]const u8) ?*c.xmlNs {
    const doc: *c.xmlDoc = tree.doc orelse return null;
    var prefix_buf: [50]u8 = undefined;
    var counter: u32 = 1;
    var prefix: [:0]const u8 = "default";
    var nsptr = c.xmlSearchNs(doc, tree, prefix.ptr);
    while (nsptr != null) {
        if (counter > 1000) return null;
        prefix = std.fmt.bufPrintSentinel(&prefix_buf, "default{d}", .{counter}, 0) catch return null;
        counter += 1;
        nsptr = c.xmlSearchNs(doc, tree, prefix.ptr);
    }
    return c.xmlNewNs(tree, uri, prefix.ptr);
}

// dom_get_ns_unchecked
pub fn getNsUnchecked(nodep: *c.xmlNode, uri: [*:0]const u8, prefix: ?[*:0]const u8) ?*c.xmlNs {
    return c.xmlNewNs(nodep, uri, prefix) orelse getNsResolvePrefixConflict(nodep, uri);
}

// dom_get_ns: the declaration, or null with errorcode set
pub fn getNs(nodep: *c.xmlNode, uri: [*:0]const u8, errorcode: *ErrorCode, prefix_opt: ?[*:0]const u8) ?*c.xmlNs {
    const u = std.mem.span(uri);
    if (prefix_opt) |p| {
        const prefix = std.mem.span(p);
        if ((std.mem.eql(u8, prefix, "xml") and !std.mem.eql(u8, u, DOM_XML_NS_URI)) or
            (std.mem.eql(u8, prefix, "xmlns") and !std.mem.eql(u8, u, DOM_XMLNS_NS_URI)) or
            (std.mem.eql(u8, u, DOM_XMLNS_NS_URI) and !std.mem.eql(u8, prefix, "xmlns")))
        {
            errorcode.* = .namespace;
            return null;
        }
    }
    const nsptr = getNsUnchecked(nodep, uri, prefix_opt) orelse {
        errorcode.* = .namespace;
        return null;
    };
    errorcode.* = .none;
    return nsptr;
}

// dom_get_nsdecl
pub fn getNsDecl(node_opt: ?*c.xmlNode, local_name: ?[]const u8) ?*c.xmlNs {
    const node = node_opt orelse return null;
    var cur: ?*c.xmlNs = node.nsDef;
    if (local_name == null or local_name.?.len == 0) {
        while (cur) |ns| : (cur = ns.*.next) {
            if (ns.*.prefix == null and ns.*.href != null) return ns;
        }
    } else {
        while (cur) |ns| : (cur = ns.*.next) {
            if (ns.*.prefix != null and std.mem.eql(u8, local_name.?, span(ns.*.prefix))) return ns;
        }
    }
    return null;
}

// php_dom_create_fake_namespace_decl_node_ptr
fn createFakeNamespaceDeclNodePtr(nodep: ?*c.xmlNode, original: *c.xmlNs, fallback_doc: ?*c.xmlDoc) *c.xmlNode {
    const doc = if (nodep) |n| n.doc else fallback_doc;
    const curns = c.xmlNewNs(null, original.href, null);
    var attrp: *c.xmlNode = undefined;
    if (original.prefix != null) {
        curns.*.prefix = c.xmlStrdup(original.prefix);
        attrp = c.xmlNewDocNode(doc, null, original.prefix, original.href);
    } else {
        attrp = c.xmlNewDocNode(doc, null, "xmlns", original.href);
    }
    attrp.type = c.XML_NAMESPACE_DECL;
    attrp.parent = nodep;
    attrp.ns = curns;
    return attrp;
}

// php_dom_create_fake_namespace_decl: the parent's object keeps a reference
// the caller already took
pub fn createFakeNamespaceDecl(ctx: *NativeContext, nodep: ?*c.xmlNode, original: *c.xmlNs, parent_intern: ?*DomObject) RuntimeError!Value {
    const attrp = createFakeNamespaceDeclNodePtr(nodep, original, null);
    const v = try createObject(ctx, attrp, parent_intern);
    if (intern(v.object)) |i| i.parent_intern = parent_intern;
    return v;
}

// ---------------------------------------------------------------- object creation

pub fn classForNode(node: *const c.xmlNode, modern: bool) ?[]const u8 {
    if (modern) return switch (node.type) {
        c.XML_DOCUMENT_NODE => "Dom\\XMLDocument",
        c.XML_HTML_DOCUMENT_NODE => "Dom\\HTMLDocument",
        c.XML_DTD_NODE, c.XML_DOCUMENT_TYPE_NODE => "Dom\\DocumentType",
        c.XML_ELEMENT_NODE => if (nsc.isFast(node, nsc.html_token)) "Dom\\HTMLElement" else "Dom\\Element",
        c.XML_ATTRIBUTE_NODE => "Dom\\Attr",
        c.XML_TEXT_NODE => "Dom\\Text",
        c.XML_COMMENT_NODE => "Dom\\Comment",
        c.XML_PI_NODE => "Dom\\ProcessingInstruction",
        c.XML_ENTITY_REF_NODE => "Dom\\EntityReference",
        c.XML_ENTITY_DECL, c.XML_ELEMENT_DECL => "Dom\\Entity",
        c.XML_CDATA_SECTION_NODE => "Dom\\CDATASection",
        c.XML_DOCUMENT_FRAG_NODE => "Dom\\DocumentFragment",
        c.XML_NOTATION_NODE => "Dom\\Notation",
        // no modern equivalent
        c.XML_NAMESPACE_DECL => "DOMNameSpaceNode",
        else => null,
    };
    return switch (node.type) {
        c.XML_DOCUMENT_NODE, c.XML_HTML_DOCUMENT_NODE => "DOMDocument",
        c.XML_DTD_NODE, c.XML_DOCUMENT_TYPE_NODE => "DOMDocumentType",
        c.XML_ELEMENT_NODE => "DOMElement",
        c.XML_ATTRIBUTE_NODE => "DOMAttr",
        c.XML_TEXT_NODE => "DOMText",
        c.XML_COMMENT_NODE => "DOMComment",
        c.XML_PI_NODE => "DOMProcessingInstruction",
        c.XML_ENTITY_REF_NODE => "DOMEntityReference",
        c.XML_ENTITY_DECL, c.XML_ELEMENT_DECL => "DOMEntity",
        c.XML_CDATA_SECTION_NODE => "DOMCdataSection",
        c.XML_DOCUMENT_FRAG_NODE => "DOMDocumentFragment",
        c.XML_NOTATION_NODE => "DOMNotation",
        c.XML_NAMESPACE_DECL => "DOMNameSpaceNode",
        else => null,
    };
}

// php_dom_create_object: the node's object, made when it has none
pub fn createObject(ctx: *NativeContext, node: *c.xmlNode, domobj: ?*DomObject) RuntimeError!Value {
    return createObjectIn(ctx, node, if (domobj) |d| d.nobj.document else null);
}

// php_dom_create_object with the object it came from reduced to its document
// (dom_import_simplexml passes a simplexml object)
pub fn createObjectIn(ctx: *NativeContext, node: *c.xmlNode, document: ?*libxml.RefObj) RuntimeError!Value {
    if (probe_object) |p| return .{ .object = p };
    if (objectGetData(node)) |existing| return .{ .object = existing.obj() };
    const modern = if (document) |d| d.class_type == .modern else false;
    const base = classForNode(node, modern) orelse return throwFmt(ctx, "Error", "Unsupported node type: {d}", .{node.type});
    const ce = if (document != null) getDocClassmap(document, base) else base;
    const i = try instantiateObjectHelperIn(ctx, ce, node, document);
    return .{ .object = i.obj() };
}

pub fn createNullableObject(ctx: *NativeContext, node: ?*c.xmlNode, domobj: ?*DomObject) RuntimeError!Value {
    const n = node orelse return .null;
    return createObject(ctx, n, domobj);
}

// DOM_RET_OBJ
pub fn retObj(ctx: *NativeContext, node: *c.xmlNode, domobj: ?*DomObject) RuntimeError!NativeResult {
    return NativeResult.borrowed(try createObject(ctx, node, domobj));
}

// php_dom_instantiate_object_helper
pub fn instantiateObjectHelper(ctx: *NativeContext, ce: []const u8, node: *c.xmlNode, parent: ?*DomObject) RuntimeError!*DomObject {
    return instantiateObjectHelperIn(ctx, ce, node, if (parent) |p| p.nobj.document else null);
}

fn instantiateObjectHelperIn(ctx: *NativeContext, ce: []const u8, node: *c.xmlNode, document: ?*libxml.RefObj) RuntimeError!*DomObject {
    const obj = try ctx.createObject(ce);
    const i = try ensure(ctx.vm, obj);
    if (node.doc != null) {
        i.nobj.document = document;
        _ = libxml.incrementDocRef(&i.nobj, node.doc);
    }
    _ = libxml.incrementNodePtr(&i.nobj, node, &i.nobj);
    return i;
}

// dom_set_document_ref_obj_single
fn setDocumentRefObjSingle(node: *c.xmlNode, document: *libxml.RefObj) bool {
    const childobj = objectGetData(node) orelse return true;
    if (childobj.nobj.document == null) {
        childobj.nobj.document = document;
        document.refcount += 1;
        return true;
    }
    return false;
}

pub fn setDocumentRefPointersAttr(attr: *c.xmlAttr, document: *libxml.RefObj) void {
    _ = setDocumentRefObjSingle(@ptrCast(attr), document);
    var child: ?*c.xmlNode = attr.children;
    while (child) |ch| : (child = ch.*.next) _ = setDocumentRefObjSingle(ch, document);
}

fn setDocumentRefPointersNode(node: *c.xmlNode, document: *libxml.RefObj) bool {
    if (!setDocumentRefObjSingle(node, document)) return false;
    if (node.type == c.XML_ELEMENT_NODE) {
        var attr: ?*c.xmlAttr = node.properties;
        while (attr) |a| : (attr = a.*.next) setDocumentRefPointersAttr(a, document);
    }
    return true;
}

// dom_set_document_ref_pointers
pub fn setDocumentRefPointers(node: *c.xmlNode, document_opt: ?*libxml.RefObj) void {
    const document = document_opt orelse return;
    if (!setDocumentRefPointersNode(node, document)) return;
    const base = node;
    var cur: ?*c.xmlNode = node.children;
    while (cur) |n| {
        if (!setDocumentRefPointersNode(n, document)) break;
        cur = nextInTreeOrder(n, base);
    }
}

// node_list_unlink
pub fn nodeListUnlink(start: ?*c.xmlNode) void {
    var node = start;
    while (node) |n| {
        const next = n.next;
        if (objectGetData(n) != null) {
            c.xmlUnlinkNode(n);
        } else if (n.type != c.XML_ENTITY_REF_NODE) {
            nodeListUnlink(n.children);
            switch (n.type) {
                c.XML_ATTRIBUTE_DECL, c.XML_DTD_NODE, c.XML_DOCUMENT_TYPE_NODE, c.XML_ENTITY_DECL, c.XML_ATTRIBUTE_NODE, c.XML_TEXT_NODE => {},
                else => nodeListUnlink(@ptrCast(n.properties)),
            }
        }
        node = next;
    }
}

// dom_remove_all_children
pub fn removeAllChildren(nodep: *c.xmlNode) void {
    if (@as(?*c.xmlNode, nodep.children)) |children| {
        nodeListUnlink(children);
        libxml.nodeFreeList(nodep.children);
        nodep.children = null;
        nodep.last = null;
    }
}

// dom_set_attribute_value
pub fn setAttributeValue(element: *c.xmlNode, ns: ?*c.xmlNs, name: [*c]const u8, value: [*c]const u8) ?*c.xmlAttr {
    const existing = c.xmlHasNsProp(element, name, if (ns) |n| n.href else null);
    if (existing) |e| if (e.*.type != c.XML_ATTRIBUTE_DECL) nodeListUnlink(e.*.children);
    return c.xmlSetNsProp(element, ns, name, value);
}

// php_dom_get_content_into_zval
pub fn getContentValue(ctx: *NativeContext, nodep: *const c.xmlNode, null_on_failure: bool) RuntimeError!Value {
    switch (nodep.type) {
        c.XML_TEXT_NODE, c.XML_CDATA_SECTION_NODE, c.XML_PI_NODE, c.XML_COMMENT_NODE => {
            if (nodep.content != null) return ownedString(ctx, span(nodep.content));
        },
        c.XML_ATTRIBUTE_NODE => {
            const v = libxml.attrValue(@ptrCast(nodep));
            defer if (v.free) c.xmlFree.?(@ptrCast(@constCast(v.value)));
            return ownedString(ctx, std.mem.span(v.value));
        },
        else => {
            if (c.xmlNodeGetContent(nodep)) |str| {
                defer c.xmlFree.?(str);
                return ownedString(ctx, span(str));
            }
        },
    }
    if (null_on_failure) return .null;
    return ownedString(ctx, "");
}

// dom_clone_container_helper
fn cloneContainerHelper(ns_mapper: *nsc.NsMapper, src_node: *c.xmlNode, dst_doc: ?*c.xmlDoc) ?*c.xmlNode {
    const clone: *c.xmlNode = c.xmlDocCopyNode(src_node, dst_doc, 0) orelse return null;
    // the original's namespace; reconciliation fixes it up
    clone.ns = src_node.ns;
    if (src_node.type == c.XML_ELEMENT_NODE) {
        var last_added_attr: ?*c.xmlAttr = null;
        if (src_node.nsDef != null) {
            var current_ns: ?*c.xmlNs = src_node.nsDef;
            while (current_ns) |cur| : (current_ns = cur.next) _ = nsc.markAttribute(ns_mapper, clone, cur);
            last_added_attr = clone.properties;
            while (last_added_attr.?.next) |n| last_added_attr = n;
        }
        var attr: ?*c.xmlAttr = src_node.properties;
        while (attr) |at| : (attr = at.next) {
            const new_attr: *c.xmlAttr = @ptrCast(c.xmlDocCopyNode(@ptrCast(at), dst_doc, 0) orelse {
                c.xmlFreeNode(clone);
                return null;
            });
            if (last_added_attr) |l| {
                new_attr.prev = l;
                l.next = new_attr;
            } else {
                clone.properties = new_attr;
            }
            new_attr.parent = clone;
            last_added_attr = new_attr;
            new_attr.ns = at.ns;
        }
    }
    return clone;
}

// dom_clone_helper
fn cloneHelper(ns_mapper: *nsc.NsMapper, src_in: *c.xmlNode, dst_doc_in: ?*c.xmlDoc, recursive: bool) ?*c.xmlNode {
    var dst_doc = dst_doc_in;
    const outer_clone = cloneContainerHelper(ns_mapper, src_in, dst_doc) orelse return null;
    const t = src_in.type;
    if (!recursive or (t != c.XML_ELEMENT_NODE and t != c.XML_DOCUMENT_FRAG_NODE and t != c.XML_DOCUMENT_NODE and t != c.XML_HTML_DOCUMENT_NODE)) return outer_clone;
    // the dtd is linked twice and has its own copy function
    if (t == c.XML_DOCUMENT_NODE or t == c.XML_HTML_DOCUMENT_NODE) {
        const new_doc: *c.xmlDoc = @ptrCast(outer_clone);
        dst_doc = new_doc;
        const src_doc: *c.xmlDoc = @ptrCast(src_in);
        if (src_doc.intSubset) |subset| {
            const copied: *c.xmlDtd = c.xmlCopyDtd(subset) orelse {
                c.xmlFreeNode(outer_clone);
                return null;
            };
            new_doc.intSubset = copied;
            copied.parent = new_doc;
            _ = c.xmlSetTreeDoc(@ptrCast(copied), new_doc);
            new_doc.children = @ptrCast(copied);
            new_doc.last = @ptrCast(copied);
        }
    }
    var cloned_parent: *c.xmlNode = outer_clone;
    const base = src_in;
    var src_node: ?*c.xmlNode = src_in.children;
    while (src_node) |src| {
        var cloned: ?*c.xmlNode = null;
        if (src.type == c.XML_ELEMENT_NODE) {
            cloned = cloneContainerHelper(ns_mapper, src, dst_doc);
        } else if (src.type != c.XML_DTD_NODE) {
            cloned = c.xmlDocCopyNode(src, dst_doc, 1);
        }
        if (cloned) |cl| {
            if (cloned_parent.children == null) {
                cloned_parent.children = cl;
            } else {
                cl.prev = cloned_parent.last;
                cloned_parent.last.*.next = cl;
            }
            cl.parent = cloned_parent;
            cloned_parent.last = cl;
        }
        if (src.type == c.XML_ELEMENT_NODE and src.children != null) {
            cloned_parent = cloned.?;
            src_node = src.children;
        } else if (src.next != null) {
            src_node = src.next;
        } else {
            var up = src;
            while (true) {
                up = up.parent;
                if (up == base) return outer_clone;
                cloned_parent = cloned_parent.parent;
                if (up.next != null) break;
            }
            src_node = up.next;
        }
    }
    return outer_clone;
}

// dom_clone_node: with a namespace mapper (a modern document) the clone's
// namespaces go into it
pub fn cloneNode(ns_mapper: ?*nsc.NsMapper, node: *c.xmlNode, doc: ?*c.xmlDoc, recursive: bool) ?*c.xmlNode {
    if (node.type == c.XML_DTD_NODE) {
        // the internal subset is copied regardless of the recursiveness
        const dtd = c.xmlCopyDtd(@ptrCast(node)) orelse return null;
        _ = c.xmlSetTreeDoc(@ptrCast(dtd), doc);
        return @ptrCast(dtd);
    }
    if (ns_mapper) |mapper| {
        const clone = cloneHelper(mapper, node, doc, recursive) orelse return null;
        // only a change of document puts the namespaces in another mapper
        if (clone.doc != node.doc) {
            if (clone.type == c.XML_DOCUMENT_NODE or clone.type == c.XML_HTML_DOCUMENT_NODE or clone.type == c.XML_DOCUMENT_FRAG_NODE) {
                var child: ?*c.xmlNode = clone.children;
                while (child) |ch| : (child = ch.next) nsc.reconcileModern(mapper, ch);
            } else {
                nsc.reconcileModern(mapper, clone);
            }
        }
        return clone;
    }
    var extended: c_int = @intFromBool(recursive);
    if (!recursive and node.type == c.XML_ELEMENT_NODE) extended = 2;
    return c.xmlDocCopyNode(node, doc, extended);
}

pub fn hasChildOfType(node: *c.xmlNode, t: c.xmlElementType) bool {
    var child: ?*c.xmlNode = node.children;
    while (child) |ch| : (child = ch.*.next) if (ch.*.type == t) return true;
    return false;
}

pub fn hasSiblingFollowingNode(node: *c.xmlNode, t: c.xmlElementType) bool {
    var next: ?*c.xmlNode = node.next;
    while (next) |n| : (next = n.*.next) if (n.*.type == t) return true;
    return false;
}

pub fn hasSiblingPrecedingNode(node: *c.xmlNode, t: c.xmlElementType) bool {
    var prev: ?*c.xmlNode = node.prev;
    while (prev) |p| : (prev = p.*.prev) if (p.*.type == t) return true;
    return false;
}

// php_dom_get_attribute_node: an html element in an html document matches
// the name lowercased
pub fn getAttributeNodeByName(elem: *c.xmlNode, name_in: []const u8) ?*c.xmlAttr {
    // a C string to php's compare
    const name = std.mem.sliceTo(name_in, 0);
    var lower_buf: [256]u8 = undefined;
    var heap: ?[]u8 = null;
    defer if (heap) |h| allocator.free(h);
    var processed = name;
    if (nsc.isHtmlAndDocumentIsHtml(elem)) {
        const buf = if (name.len <= lower_buf.len) lower_buf[0..name.len] else blk: {
            heap = allocator.alloc(u8, name.len) catch return null;
            break :blk heap.?;
        };
        processed = std.ascii.lowerString(buf, name);
    }
    var attr: ?*c.xmlAttr = elem.properties;
    while (attr) |a| : (attr = a.next) {
        if (matchQualifiedNameAccordingToSpec(processed, @ptrCast(a))) return a;
    }
    return null;
}

// php_dom_create_html_doc
pub fn createHtmlDoc() ?*c.xmlDoc {
    const doc: *c.xmlDoc = c.htmlNewDocNoDtD(null, null) orelse return null;
    doc.dict = c.xmlDictCreate();
    return doc;
}

// php_dom_libxml_fix_file_path: libxml on windows writes file:/x for a path
pub fn fixFilePath(path: [*c]c.xmlChar) [*c]c.xmlChar {
    const s = span(path);
    if (std.mem.startsWith(u8, s, "file:/") and s.len > 7) {
        if (s[6] != '/' and s[6] != 0 and s[7] != '/' and s[7] != 0) {
            var new_path = c.xmlStrdup("file:///");
            if (new_path == null) return path;
            new_path = c.xmlStrcat(new_path, path + 6);
            c.xmlFree.?(path);
            return new_path;
        }
    }
    return path;
}

// php_dom_is_node_connected
pub fn isNodeConnected(node_in: *const c.xmlNode) bool {
    var node: ?*const c.xmlNode = node_in;
    while (node) |n| {
        if (isDocument(n)) return true;
        node = n.parent;
    }
    return false;
}

// dom_node_get_node_name_attribute_or_element
pub fn nodeNameAttributeOrElement(ctx: *NativeContext, nodep: *const c.xmlNode, uppercase: bool) RuntimeError!Value {
    const name = span(nodep.name);
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    defer buf.deinit(ctx.allocator);
    if (nodep.ns != null and nodep.ns.*.prefix != null) {
        try buf.appendSlice(ctx.allocator, span(nodep.ns.*.prefix));
        try buf.append(ctx.allocator, ':');
    }
    try buf.appendSlice(ctx.allocator, name);
    if (uppercase) for (buf.items) |*ch| {
        ch.* = std.ascii.toUpper(ch.*);
    };
    return ownedString(ctx, buf.items);
}

// php_dom_libxml_hash_iter
pub fn libxmlHashIter(ctx: *NativeContext, ht: ?*c.xmlHashTable, index: i64) RuntimeError!?*c.xmlNode {
    if (index < 0) return null;
    if (index > std.math.maxInt(c_int)) {
        return throwFmt(ctx, "ValueError", "must be between 0 and {d}", .{std.math.maxInt(c_int)});
    }
    const size = c.xmlHashSize(ht);
    if (size > 0 and index < size) {
        var iter = HashIter{ .index = @intCast(index) };
        c.xmlHashScan(ht, itemHashScanner, &iter);
        return iter.node;
    }
    return null;
}

const HashIter = struct { cur: c_int = 0, index: c_int, node: ?*c.xmlNode = null };

fn itemHashScanner(payload: ?*anyopaque, data: ?*anyopaque, _: [*c]const c.xmlChar) callconv(.c) void {
    const priv: *HashIter = @ptrCast(@alignCast(data.?));
    if (priv.cur < priv.index) {
        priv.cur += 1;
    } else if (priv.node == null) {
        priv.node = @ptrCast(@alignCast(payload));
    }
}

// create_notation: an entity in disguise
pub fn createNotation(parent_dtd: ?*c.xmlDtd, name: [*c]const u8, external_id: [*c]const u8, system_id: [*c]const u8) *c.xmlNode {
    const ret: *c.xmlEntity = @ptrCast(@alignCast(c.xmlMalloc.?(@sizeOf(c.xmlEntity)).?));
    ret.* = std.mem.zeroes(c.xmlEntity);
    ret.type = c.XML_NOTATION_NODE;
    ret.name = c.xmlStrdup(name);
    ret.ExternalID = c.xmlStrdup(external_id);
    ret.SystemID = c.xmlStrdup(system_id);
    if (parent_dtd) |dtd| {
        ret.parent = dtd;
        ret.doc = dtd.doc;
    }
    return @ptrCast(ret);
}

pub fn freeNotation(entity: *c.xmlEntity) void {
    c.xmlFree.?(@ptrCast(@constCast(entity.name)));
    c.xmlFree.?(@ptrCast(@constCast(entity.ExternalID)));
    c.xmlFree.?(@ptrCast(@constCast(entity.SystemID)));
    c.xmlFree.?(entity);
}

// ---------------------------------------------------------------- freeing and cloning

// dom_objects_free_storage and its nodemap, xpath and namespace node forms
fn freeStorage(vm: ?*VM, i: *DomObject) void {
    switch (i.kind) {
        .map => if (i.map) |m| {
            m.destroy(vm);
            i.map = null;
        },
        .xpath => @import("xpath.zig").objectsFree(vm, i),
        .token_list => @import("token_list.zig").freeObj(vm, i),
        else => {},
    }
    inline for (.{ "class_list", "children", "implementation" }) |field| {
        if (@field(i, field)) |cached| {
            @field(i, field) = null;
            if (vm) |v| v.releaseValue(.{ .object = cached });
        }
    }
    if (i.parent_intern) |p| {
        i.parent_intern = null;
        if (vm) |v| v.releaseValue(.{ .object = p.obj() });
    }
    if (i.kind == .node) {
        if (i.nobj.node) |ptr| if (ptr.node) |node| {
            if (node.type == c.XML_NOTATION_NODE) {
                const refcount = libxml.decrementNodePtr(&i.nobj);
                _ = libxml.decrementDocRef(&i.nobj);
                if (refcount == 0) freeNotation(@ptrCast(node));
            } else if (!isDocument(node)) {
                libxml.nodeDecrementResource(&i.nobj);
            } else {
                _ = libxml.decrementNodePtr(&i.nobj);
                _ = libxml.decrementDocRef(&i.nobj);
            }
        };
        i.nobj.node = null;
    }
    if (i.nobj.document != null) _ = libxml.decrementDocRef(&i.nobj);
}

fn destroy(vm: ?*VM, obj: *PhpObject) void {
    const i = intern(obj) orelse return;
    obj.native = .{};
    freeStorage(vm, i);
    allocator.destroy(i);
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
        if (obj.pooled) continue;
        if (obj.native.kind != .dom) continue;
        destroy(null, obj);
    }
    for (orphan_props.items) |p| allocator.destroy(p);
    orphan_props.clearRetainingCapacity();
}

// php_dom_update_document_after_clone
pub fn updateDocumentAfterClone(original: *DomObject, original_node: *c.xmlNode, clone: *DomObject, cloned_node: *c.xmlNode) void {
    copyDocumentRef(original.nobj.document, clone.nobj.document);
    if (c.LIBXML_VERSION < 20911 and original_node.type == c.XML_HTML_DOCUMENT_NODE) {
        cloned_node.type = c.XML_HTML_DOCUMENT_NODE;
    }
}

// dom_update_refcount_after_clone
fn updateRefcountAfterClone(original: *DomObject, original_node: *c.xmlNode, clone: *DomObject, cloned_node: *c.xmlNode) void {
    if (cloned_node.doc == original_node.doc) clone.nobj.document = original.nobj.document;
    _ = libxml.incrementDocRef(&clone.nobj, cloned_node.doc);
    _ = libxml.incrementNodePtr(&clone.nobj, cloned_node, &clone.nobj);
    if (original.nobj.document != clone.nobj.document) updateDocumentAfterClone(original, original_node, clone, cloned_node);
}

// dom_objects_store_clone_obj
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    copy.native = .{};
    const i = intern(src) orelse return true;
    if (i.kind == .map or i.kind == .xpath) return false;
    const clone = ensure(vm, copy) catch return false;
    if (i.kind != .node) return true;
    const node = getNode(i) orelse return true;
    if (node.type == c.XML_NAMESPACE_DECL) {
        // dom_object_namespace_node_clone_obj
        if (i.parent_intern) |p| {
            clone.parent_intern = p;
            p.obj().retain();
        }
        const parent = if (i.parent_intern) |p| getNode(p) else null;
        const cloned = createFakeNamespaceDeclNodePtr(parent, node.ns.?, node.doc);
        updateRefcountAfterClone(i, node, clone, cloned);
        return true;
    }
    var private_data: ?*private_data_mod.PrivateData = null;
    if (followSpecIntern(i)) {
        private_data = if (isDocument(node)) private_data_mod.create() else private_data_mod.getPrivateData(i);
    }
    const cloned_node = cloneNode(private_data_mod.nsMapperFromPrivate(private_data), node, node.doc, true) orelse return true;
    updateRefcountAfterClone(i, node, clone, cloned_node);
    if (private_data) |pd| clone.nobj.document.?.private_data = private_data_mod.header(pd);
    // zend_objects_clone_members copies the cached implementation slot
    if (i.implementation) |impl| {
        impl.retain();
        clone.implementation = impl;
    }
    return true;
}

// ---------------------------------------------------------------- property handlers

pub const ReadFn = *const fn (*NativeContext, *DomObject) RuntimeError!Value;
pub const WriteFn = *const fn (*NativeContext, *DomObject, Value) RuntimeError!void;

pub const Prop = struct {
    name: []const u8,
    read: ReadFn,
    write: ?WriteFn = null,
    // the declared type a write is coerced to
    type: []const u8 = "mixed",
    // the class php declares the property on
    decl: []const u8,
    // declared writable but answered by no write handler here
    readonly: bool = false,
};

// DOM_G(suppress_warnings): the debug view reads every property quietly
pub threadlocal var suppress_warnings: bool = false;

// while the debug view reads, an object a property would make is only shown
// as "(object value omitted)": php makes it and frees it at once, which
// leaves no trace, so the view stands in the dumped object instead
pub threadlocal var probe_object: ?*PhpObject = null;

// PHP_DOM_DEPRECATED_PROPERTY
pub fn deprecatedProperty(ctx: *NativeContext, msg: []const u8) RuntimeError!void {
    if (suppress_warnings) return;
    try ctx.vm.raiseError(libxml.E_DEPRECATED, msg);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
}

// DOM_PROP_NODE: the node, or an Invalid State Error
pub fn propNode(ctx: *NativeContext, i: *DomObject) RuntimeError!*c.xmlNode {
    return getNode(i) orelse {
        try throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
}

// zend_hash_merge without overwrite: the parent's handlers this table lacks
// go after its own
pub fn mergeProps(comptime own: []const Prop, comptime parent: []const Prop) []const Prop {
    comptime {
        var out: []const Prop = own;
        for (parent) |p| {
            if (findProp(own, p.name) == null) out = out ++ &[_]Prop{p};
        }
        const final = out[0..out.len].*;
        return &final;
    }
}

// DOM_OVERWRITE_PROP_HANDLER: replaced where they stand
pub fn overwriteProps(comptime table: []const Prop, comptime with: []const Prop) []const Prop {
    comptime {
        var arr = table[0..table.len].*;
        for (&arr) |*p| {
            for (with) |w| if (std.mem.eql(u8, p.name, w.name)) {
                p.* = w;
            };
        }
        const final = arr;
        return &final;
    }
}

fn findProp(comptime table: []const Prop, name: []const u8) ?*const Prop {
    for (table) |*p| if (std.mem.eql(u8, p.name, name)) return p;
    return null;
}

// one class's property handlers: the vm asks lookup about a name, then
// reads, writes and isset go through the natives
pub fn PropHandlers(comptime table: []const Prop) type {
    return struct {
        pub fn lookup(_: *PhpObject, name: []const u8) ?NativeProp {
            const p = findProp(table, name) orelse return null;
            return .{
                .declaring = p.decl,
                .type_str = p.type,
                .access = if (p.write != null) .writable else if (p.readonly) .readonly else .private_set,
            };
        }

        fn propOf(a: []const Value) ?*const Prop {
            if (a.len < 1 or a[0] != .string) return null;
            return findProp(table, a[0].string.bytes());
        }

        pub fn get(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const obj = thisObject(ctx) orelse return null_result;
            const p = propOf(a) orelse return null_result;
            const i = try ensure(ctx.vm, obj);
            // a handler's FAILURE without an exception reads as null
            const v = p.read(ctx, i) catch |err| {
                if (err == error.OutOfMemory or ctx.vm.pending_exception != null) return err;
                return null_result;
            };
            try checkDeferred(ctx);
            if (v == .string) return NativeResult.takeString(v.string);
            return NativeResult.borrowed(v);
        }

        pub fn set(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const obj = thisObject(ctx) orelse return null_result;
            const p = propOf(a) orelse return null_result;
            const i = try ensure(ctx.vm, obj);
            if (p.write) |w| try w(ctx, i, if (a.len > 1) a[1] else .null);
            try checkDeferred(ctx);
            return null_result;
        }

        // dom_property_exists with check_empty 0: set and not null
        pub fn isset(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const obj = thisObject(ctx) orelse return false_result;
            const p = propOf(a) orelse return false_result;
            const i = try ensure(ctx.vm, obj);
            const v = p.read(ctx, i) catch |err| {
                if (ctx.vm.pending_exception != null) return err;
                return false_result;
            };
            defer dropValue(ctx.vm, v);
            return boolResult(v != .null);
        }

        // dom_get_debug_info_helper
        pub fn debugInfo(ctx: *NativeContext, obj: *PhpObject, purpose: object_properties.Purpose) RuntimeError!?*PhpArray {
            if (purpose != .debug) return null;
            libxml.activate(ctx.vm);
            const t = try object_properties.ownTable(ctx.vm, obj);
            const i = try ensure(ctx.vm, obj);
            suppress_warnings = true;
            defer suppress_warnings = false;
            probe_object = obj;
            defer probe_object = null;
            // a failing read's exception stays thrown, as in php's EG(exception):
            // the view is still printed, and each later one chains the earlier
            // (one an earlier object in the same dump left too)
            var held: ?Value = ctx.vm.takePending();
            defer if (held) |h| {
                if (ctx.vm.pending_exception == null) ctx.vm.setPendingOwned(h) else ctx.vm.stackRelease(h);
            };
            for (table) |*p| {
                const v = p.read(ctx, i) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    if (ctx.vm.takePending()) |ex| {
                        if (held) |h| {
                            if (ex == .object and h == .object) _ = ctx.vm.chainPrevious(ex.object, h.object) catch {};
                            ctx.vm.stackRelease(h);
                        }
                        held = ex;
                    }
                    continue;
                };
                if (v == .object) {
                    dropValue(ctx.vm, v);
                    try t.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed(p.name) }, "(object value omitted)");
                    continue;
                }
                defer if (v == .string) v.string.release();
                try object_properties.setMangled(ctx.vm, t, p.name, .public, obj.class_name, v);
            }
            return t;
        }
    };
}

// ---------------------------------------------------------------- class registration

pub const Method = struct {
    name: []const u8,
    func: NativeFn,
    is_static: bool = false,
    visibility: ClassDef.Visibility = .public,
    is_final: bool = false,
};

pub const ClassSpec = struct {
    name: []const u8,
    parent: ?[]const u8 = null,
    interfaces: []const []const u8 = &.{},
    methods: []const Method = &.{},
    props: ?[]const Prop = null,
    is_final: bool = false,
    is_abstract: bool = false,
    uncloneable: bool = false,
    constants: []const struct { []const u8, i64 } = &.{},
};

// every method runs with libxml set up for this vm and turns an exception
// or failure its libxml calls left pending into a throw
pub fn wrapNative(comptime f: NativeFn) NativeFn {
    return struct {
        fn call(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const r = f(ctx, a) catch |err| {
                _ = libxml.takeDeferredError();
                return err;
            };
            return finish(ctx, r);
        }
    }.call;
}

pub fn registerClass(vm: *VM, a: std.mem.Allocator, comptime spec: ClassSpec) !void {
    var def = ClassDef{ .name = spec.name, .parent = spec.parent, .is_final = spec.is_final, .is_abstract = spec.is_abstract, .uncloneable = spec.uncloneable };
    inline for (spec.interfaces) |iface| try def.interfaces.append(a, iface);
    inline for (spec.constants) |k| {
        try def.constants.put(a, k[0], .{ .int = k[1] });
        try def.constant_order.append(a, k[0]);
        try def.constant_types.put(a, k[0], "int");
    }
    if (spec.parent == null) {
        def.native_cleanup = cleanupHook;
        def.native_free = freeHook;
        def.native_clone = cloneHook;
    }
    inline for (spec.methods) |m| {
        try def.addMethod(a, .{ .name = m.name, .arity = 0, .is_static = m.is_static, .visibility = m.visibility, .is_final = m.is_final });
        try vm.native_fns.put(a, spec.name ++ "::" ++ m.name, wrapNative(m.func));
    }
    if (spec.props) |table| {
        const H = PropHandlers(table);
        def.native_props = H.lookup;
        def.native_properties = H.debugInfo;
        inline for (.{ .{ "__prop_get", H.get }, .{ "__prop_set", H.set }, .{ "__prop_isset", H.isset } }) |m| {
            try def.addMethod(a, .{ .name = m[0], .arity = 0, .hidden = true });
            try vm.native_fns.put(a, spec.name ++ "::" ++ m[0], m[1]);
        }
    }
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, spec.name, def);
}

pub fn registerInterface(vm: *VM, a: std.mem.Allocator, name: []const u8, methods: []const []const u8) !void {
    var def = vm_mod.InterfaceDef{ .name = name };
    for (methods) |m| try def.methods.append(a, m);
    try vm.interfaces.put(a, name, def);
}

// php_dom_export_node, for php_libxml_import_node
fn exportNode(obj: *PhpObject) ?*c.xmlNode {
    const i = intern(obj) orelse return null;
    const ptr = i.nobj.node orelse return null;
    return ptr.node;
}

// the object state another extension's node object shares
pub fn nodeObjectOf(obj: *PhpObject) ?*libxml.NodeObject {
    const i = intern(obj) orelse return null;
    return &i.nobj;
}

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    try @import("classes.zig").register(vm, a);
    libxml.registerExport("DOMNode", exportNode, nodeObjectOf);
    libxml.registerExport("Dom\\Node", exportNode, nodeObjectOf);
    vm.setNativeGcEdges(.dom, gcEdges);
}

// dom_xpath_get_gc: what a DOMXPath's callbacks hold is part of the graph
fn gcEdges(obj: *PhpObject, out: *std.ArrayListUnmanaged(Value), a: std.mem.Allocator) void {
    const i = intern(obj) orelse return;
    if (i.xpath) |x| x.callbacks.gcEdges(out, a);
    // the cached collections php keeps in property slots
    if (i.class_list) |o| out.append(a, .{ .object = o }) catch {};
    if (i.children) |o| out.append(a, .{ .object = o }) catch {};
    if (i.implementation) |o| out.append(a, .{ .object = o }) catch {};
    // dom_html_collection_get_gc: a collection holds its base
    if (i.map) |m| if (m.baseobj) |b| if (std.mem.eql(u8, obj.class_name, "Dom\\HTMLCollection")) {
        out.append(a, .{ .object = b.obj() }) catch {};
    };
}

// zend_illegal_container_offset: a quiet (isset/empty) access words it
// differently
pub fn illegalContainerOffset(ctx: *NativeContext, container: []const u8, offset: Value, quiet: bool) RuntimeError {
    const tn: []const u8 = switch (offset) {
        .null, .undef => "null",
        .bool => "bool",
        .int => "int",
        .float => "float",
        .string => "string",
        .array => "array",
        .object => |o| o.class_name,
        .resource => "resource",
        else => "mixed",
    };
    if (quiet) return throwFmt(ctx, "TypeError", "Cannot access offset of type {s} in isset or empty", .{tn});
    return throwFmt(ctx, "TypeError", "Cannot access offset of type {s} on {s}", .{ tn, container });
}

// dom_nodemap_or_nodelist_process_offset_as_named: true for a name
pub fn nodemapOrNodelistProcessOffsetAsNamed(offset: Value, lval: *i64) RuntimeError!bool {
    switch (offset) {
        .string => |s| {
            // is_numeric_string with errors allowed: a leading number will do
            if (!hasNumericPrefix(s.bytes())) return true;
            lval.* = Value.toInt(offset);
            return false;
        },
        else => {
            lval.* = Value.toInt(offset);
            return false;
        },
    }
}

fn hasNumericPrefix(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n' or s[i] == '\r' or s[i] == 0x0b or s[i] == 0x0c)) i += 1;
    if (i < s.len and (s[i] == '-' or s[i] == '+')) i += 1;
    if (i < s.len and std.ascii.isDigit(s[i])) return true;
    return i + 1 < s.len and s[i] == '.' and std.ascii.isDigit(s[i + 1]);
}

// ---------------------------------------------------------------- id cache tracking (internal_helpers.h)

fn minimumModificationNrSinceParsing(doc: *const libxml.RefObj) usize {
    // classic dom needs `new DOMDocument` and a load; modern dom one call
    return if (doc.class_type == .modern) 1 else 2;
}

// dom_mark_ids_modified
pub fn markIdsModified(doc_opt: ?*libxml.RefObj) void {
    const doc = doc_opt orelse return;
    doc.cache_tag.modification_nr = @max(minimumModificationNrSinceParsing(doc) + 1, doc.cache_tag.modification_nr);
}

// dom_is_document_cache_modified_since_parsing
pub fn isDocumentCacheModifiedSinceParsing(doc_opt: ?*const libxml.RefObj) bool {
    const doc = doc_opt orelse return true;
    return doc.cache_tag.modification_nr > minimumModificationNrSinceParsing(doc);
}

// dom_compare_value
pub fn compareValue(attr: *const c.xmlAttr, value: []const u8) bool {
    const v = libxml.attrValue(attr);
    defer if (v.free) c.xmlFree.?(@ptrCast(@constCast(v.value)));
    return std.mem.eql(u8, std.mem.span(v.value), value);
}
