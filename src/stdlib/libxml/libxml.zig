// php's ext/libxml/libxml.c: the glue every xml extension shares. objects
// that point into libxml trees (dom and simplexml) count references on the
// nodes and documents through php_libxml_node_ptr and php_libxml_ref_obj,
// libxml's errors are routed into php's warnings or the internal error list,
// and libxml's file io and external entities go through php's streams

const std = @import("std");
const builtin = @import("builtin");
const vm_mod = @import("../../runtime/vm.zig");
const value_mod = @import("../../runtime/value.zig");
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const filesystem = @import("../filesystem.zig");
const open_basedir = @import("../open_basedir.zig");
const streams = @import("../streams.zig");
const mime_sniff = @import("mime_sniff.zig");
const user_streams = @import("../user_streams.zig");
const platform = @import("../../platform.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const RuntimeError = vm_mod.RuntimeError;
const Args = @import("../string_ports.zig").Args;

pub const c = @import("c_libxml_tree");

const allocator = std.heap.c_allocator;

extern fn zphp_libxml_parser_version() [*:0]const u8;

pub const LIBXML_SAVE_NOEMPTYTAG: c_int = 1 << 2;
pub const LIBXML_NS_TAG_HOOK: usize = 1;

pub const E_WARNING: i64 = 2;
pub const E_NOTICE: i64 = 8;
pub const E_DEPRECATED: i64 = 8192;

// ---------------------------------------------------------------- php_libxml.h

pub const DocProps = struct {
    // registerNodeClass: base class name (lowercase) to the class to make
    classmap: ?std.StringArrayHashMapUnmanaged([]const u8) = null,
    formatoutput: bool = false,
    validateonparse: bool = false,
    resolveexternals: bool = false,
    preservewhitespace: bool = true,
    substituteentities: bool = false,
    stricterror: bool = true,
    recover: bool = false,

    pub fn deinit(self: *DocProps) void {
        if (self.classmap) |*map| {
            for (map.keys()) |k| allocator.free(k);
            map.deinit(allocator);
        }
        self.classmap = null;
    }
};

// php_libxml_cache_tag: when the document changes its counter moves on, and
// a node list cached at an older count knows it is stale
pub const CacheTag = struct {
    modification_nr: usize = 0,
};

pub const PrivateDataHeader = struct {
    dtor: *const fn (*PrivateDataHeader) void,
    ns_hook: ?*const fn (*PrivateDataHeader, *c.xmlNode) void = null,
};

pub const ClassType = enum(u8) { unset = 0, legacy = 1, modern = 2 };
pub const QuirksMode = enum(u8) { no_quirks = 0, quirks, limited_quirks };

// php_libxml_ref_obj: one per document, shared by every object in it
pub const RefObj = struct {
    ptr: ?*c.xmlDoc,
    doc_props: ?*DocProps = null,
    cache_tag: CacheTag = .{ .modification_nr = 1 },
    private_data: ?*PrivateDataHeader = null,
    refcount: u32,
    class_type: ClassType = .unset,
    quirks_mode: QuirksMode = .no_quirks,
    handlers: *const DocumentHandlers = &default_document_handlers,
};

// php_libxml_document_handlers: how a document's saves serialize it (the
// modern dom swaps in its own xml serializer). string results belong to
// the caller (freeDump)
pub const DocumentHandlers = struct {
    dump_node_to_str: *const fn (?*c.xmlDoc, *c.xmlNode, bool, [*c]const u8) ?[]u8,
    dump_doc_to_str: *const fn (*c.xmlDoc, c_int, [*c]const u8) ?[]u8,
    dump_node_to_file: *const fn ([*:0]const u8, ?*c.xmlDoc, *c.xmlNode, bool, [*c]const u8) i64,
    dump_doc_to_file: *const fn ([*:0]const u8, *c.xmlDoc, bool, [*c]const u8) i64,
};

pub const default_document_handlers: DocumentHandlers = .{
    .dump_node_to_str = dumpNodeToStr,
    .dump_doc_to_str = dumpDocToStr,
    .dump_node_to_file = dumpNodeToFile,
    .dump_doc_to_file = dumpDocToFile,
};

// php_libxml_node_ptr: a node's _private, counting the objects on it
pub const NodePtr = struct {
    node: ?*c.xmlNode,
    refcount: u32,
    // the dom object that represents the node (php keeps only dom's here)
    _private: ?*NodeObject,
};

// php_libxml_node_object: the head every dom and simplexml object shares
pub const NodeObject = struct {
    node: ?*NodePtr = null,
    document: ?*RefObj = null,
    // the php object this state belongs to
    obj: ?*PhpObject = null,
};

pub fn invalidateCacheTag(tag: *CacheTag) void {
    tag.modification_nr +%= 1;
}

pub fn isCacheTagStale(object_tag: *const CacheTag, cache_tag: *const CacheTag) bool {
    return cache_tag.modification_nr != object_tag.modification_nr;
}

pub fn invalidateNodeListCache(doc_ptr: ?*RefObj) void {
    if (doc_ptr) |d| invalidateCacheTag(&d.cache_tag);
}

pub fn invalidateNodeListCacheFromDoc(docp: ?*c.xmlDoc) void {
    const doc = docp orelse return;
    const node_private = nodePtrOf(@ptrCast(doc)) orelse return;
    const object_private = node_private._private orelse return;
    invalidateNodeListCache(object_private.document);
}

pub fn nodePtrOf(node: *const c.xmlNode) ?*NodePtr {
    return @ptrCast(@alignCast(node._private));
}

pub fn isDocument(node: *const c.xmlNode) bool {
    return node.type == c.XML_DOCUMENT_NODE or node.type == c.XML_HTML_DOCUMENT_NODE;
}

// ---------------------------------------------------------------- node and document references

// php_libxml_increment_node_ptr
pub fn incrementNodePtr(object: *NodeObject, node: *c.xmlNode, private_data: ?*NodeObject) u32 {
    if (object.node) |current| {
        if (current.node == node) return current.refcount;
        _ = decrementNodePtr(object);
    }
    if (nodePtrOf(node)) |existing| {
        object.node = existing;
        existing.refcount += 1;
        if (existing._private == null) existing._private = private_data;
        return existing.refcount;
    }
    const ptr = allocator.create(NodePtr) catch return 0;
    ptr.* = .{ .node = node, .refcount = 1, ._private = private_data };
    node._private = ptr;
    object.node = ptr;
    return 1;
}

// php_libxml_decrement_node_ptr_ref
pub fn decrementNodePtrRef(ptr: *NodePtr) u32 {
    ptr.refcount -= 1;
    const ret = ptr.refcount;
    if (ret == 0) {
        if (ptr.node) |n| n._private = null;
        if (ptr._private) |object| object.node = null;
        allocator.destroy(ptr);
    }
    return ret;
}

// php_libxml_decrement_node_ptr
pub fn decrementNodePtr(object: *NodeObject) u32 {
    const ptr = object.node orelse return 0;
    return decrementNodePtrRef(ptr);
}

// every document's reference object on this thread: php hands the one it
// has along from object to object; a lookup by document finds it for the
// callers that only have the document (simplexml's wrappers, a node wrapped
// without the object it came from), so no document ever gets two
threadlocal var doc_refs: std.AutoHashMapUnmanaged(*c.xmlDoc, *RefObj) = .empty;

pub fn refObjOf(doc: *c.xmlDoc) ?*RefObj {
    return doc_refs.get(doc);
}

// php_libxml_increment_doc_ref
pub fn incrementDocRef(object: *NodeObject, docp: ?*c.xmlDoc) u32 {
    if (object.document) |doc| {
        doc.refcount += 1;
        return doc.refcount;
    }
    const d = docp orelse return 0;
    if (doc_refs.get(d)) |existing| {
        existing.refcount += 1;
        object.document = existing;
        return existing.refcount;
    }
    const ref = allocator.create(RefObj) catch return 0;
    ref.* = .{ .ptr = d, .refcount = 1 };
    doc_refs.put(allocator, d, ref) catch {};
    object.document = ref;
    return 1;
}

// php_libxml_decrement_doc_ref_directly
pub fn decrementDocRefDirectly(document: *RefObj) u32 {
    document.refcount -= 1;
    const ret = document.refcount;
    if (ret == 0) {
        if (document.private_data) |pd| pd.dtor(pd);
        if (document.ptr) |d| {
            if (doc_refs.get(d) == document) _ = doc_refs.remove(d);
            c.xmlFreeDoc(d);
        }
        if (document.doc_props) |props| {
            props.deinit();
            allocator.destroy(props);
        }
        allocator.destroy(document);
    }
    return ret;
}

// php_libxml_decrement_doc_ref
pub fn decrementDocRef(object: *NodeObject) u32 {
    const doc = object.document orelse return 0;
    const ret = decrementDocRefDirectly(doc);
    object.document = null;
    return ret;
}

// php_libxml_set_old_ns_list
fn setOldNsList(doc_opt: ?*c.xmlDoc, first: *c.xmlNs, last: *c.xmlNs) void {
    const doc = doc_opt orelse return;
    if (doc.oldNs == null) {
        const ns: *c.xmlNs = @ptrCast(@alignCast(c.xmlMalloc.?(@sizeOf(c.xmlNs)) orelse return));
        ns.* = std.mem.zeroes(c.xmlNs);
        ns.type = c.XML_LOCAL_NAMESPACE;
        ns.href = c.xmlStrdup("http://www.w3.org/XML/1998/namespace");
        ns.prefix = c.xmlStrdup("xml");
        doc.oldNs = ns;
    } else {
        last.next = doc.oldNs.*.next;
    }
    doc.oldNs.*.next = first;
}

// php_libxml_set_old_ns
pub fn setOldNs(doc: ?*c.xmlDoc, ns: *c.xmlNs) void {
    setOldNsList(doc, ns, ns);
}

fn unlinkEntity(data: ?*anyopaque, table: ?*anyopaque, name: [*c]const c.xmlChar) callconv(.c) void {
    const entity: *c.xmlEntity = @ptrCast(@alignCast(data orelse return));
    if (entity._private != null) _ = c.xmlHashRemoveEntry(@ptrCast(table), name, null);
}

// php_libxml_unregister_node
fn unregisterNode(nodep: *c.xmlNode) void {
    const nodeptr = nodePtrOf(nodep) orelse return;
    if (nodeptr._private) |wrapper| {
        _ = decrementNodePtr(wrapper);
        _ = decrementDocRef(wrapper);
    } else {
        if (nodep.type != c.XML_DOCUMENT_NODE) nodep._private = null;
        nodeptr.node = null;
    }
}

// php_libxml_unlink_entity_decl: libxml unlinks an entity from its dtd only
// while the dtd is in a document
fn unlinkEntityDecl(entity: *c.xmlEntity) void {
    const dtd: *c.xmlDtd = entity.parent orelse return;
    if (c.xmlHashLookup(@ptrCast(dtd.entities), entity.name) == @as(?*anyopaque, @ptrCast(entity))) {
        _ = c.xmlHashRemoveEntry(@ptrCast(dtd.entities), entity.name, null);
    }
    if (c.xmlHashLookup(@ptrCast(dtd.pentities), entity.name) == @as(?*anyopaque, @ptrCast(entity))) {
        _ = c.xmlHashRemoveEntry(@ptrCast(dtd.pentities), entity.name, null);
    }
}

fn freeDictString(dict: ?*c.xmlDict, s: ?*const anyopaque) void {
    const p = s orelse return;
    if (dict == null or c.xmlDictOwns(dict, @ptrCast(p)) == 0) c.xmlFree.?(@constCast(p));
}

// php_libxml_node_free
fn nodeFree(node: *c.xmlNode) void {
    if (nodePtrOf(node)) |ptr| ptr.node = null;
    switch (node.type) {
        c.XML_ATTRIBUTE_NODE => c.xmlFreeProp(@ptrCast(node)),
        c.XML_ENTITY_DECL => {
            const entity: *c.xmlEntity = @ptrCast(node);
            if (entity.etype != c.XML_INTERNAL_PREDEFINED_ENTITY) {
                unlinkEntityDecl(entity);
                if (c.LIBXML_VERSION >= 21200) {
                    c.xmlFreeEntity(entity);
                } else {
                    if (entity.children != null and entity.owner != 0 and @as(*c.xmlNode, @ptrCast(entity)) == entity.children.*.parent) {
                        c.xmlFreeNodeList(entity.children);
                    }
                    const dict: ?*c.xmlDict = if (entity.doc) |d| d.*.dict else null;
                    freeDictString(dict, entity.name);
                    freeDictString(dict, entity.ExternalID);
                    freeDictString(dict, entity.SystemID);
                    freeDictString(dict, entity.URI);
                    freeDictString(dict, entity.content);
                    freeDictString(dict, entity.orig);
                    c.xmlFree.?(entity);
                }
            }
        },
        c.XML_NOTATION_NODE => {
            // see create_notation(): entities in disguise
            const entity: *c.xmlEntity = @ptrCast(node);
            if (node.name != null) c.xmlFree.?(@ptrCast(@constCast(node.name)));
            if (entity.ExternalID != null) c.xmlFree.?(@ptrCast(@constCast(entity.ExternalID)));
            if (entity.SystemID != null) c.xmlFree.?(@ptrCast(@constCast(entity.SystemID)));
            c.xmlFree.?(node);
        },
        c.XML_ELEMENT_DECL, c.XML_ATTRIBUTE_DECL => {},
        c.XML_NAMESPACE_DECL => {
            if (@as(?*c.xmlNs, node.ns)) |ns| {
                c.xmlFreeNs(ns);
                node.ns = null;
            }
            node.type = c.XML_ELEMENT_NODE;
            c.xmlFreeNode(node);
        },
        c.XML_DTD_NODE => {
            const dtd: *c.xmlDtd = @ptrCast(node);
            if (dtd._private == null) {
                // no userland reference to the dtd, but maybe to its entities
                c.xmlHashScan(@ptrCast(dtd.entities), unlinkEntity, dtd.entities);
                c.xmlHashScan(@ptrCast(dtd.pentities), unlinkEntity, dtd.pentities);
            }
            c.xmlFreeDtd(dtd);
        },
        c.XML_ELEMENT_NODE => {
            if (@as(?*c.xmlNs, node.ns)) |ns| {
                const tagged = @intFromPtr(ns._private);
                if (tagged & 1 == LIBXML_NS_TAG_HOOK) {
                    const header: *PrivateDataHeader = @ptrFromInt(tagged & ~@as(usize, 1));
                    if (header.ns_hook) |hook| hook(header, node);
                }
            }
            if (node.nsDef != null and node.doc != null) {
                // the declarations outlive their element: a node elsewhere
                // may still use them, and libxml counts no references on them
                const ns: *c.xmlNs = node.nsDef;
                var last = ns;
                while (@as(?*c.xmlNs, last.next)) |n| last = n;
                setOldNsList(node.doc, ns, last);
                node.nsDef = null;
            }
            c.xmlFreeNode(node);
        },
        else => c.xmlFreeNode(node),
    }
}

// php_libxml_node_free_list
pub fn nodeFreeList(start: ?*c.xmlNode) void {
    var curnode = start;
    while (curnode) |cur| {
        // a userland reference somewhere: freeing waits for it
        if (cur._private != null) {
            const next = cur.next;
            // unlinked so freeing the parent leaves it alone
            c.xmlUnlinkNode(cur);
            if (cur.type == c.XML_ELEMENT_NODE) {
                // namespace references in the subtree must be defined in it
                const ptr = nodePtrOf(cur).?;
                if (ptr._private) |obj| {
                    if (obj.document == null or @backingInt(obj.document.?.class_type) < @backingInt(ClassType.modern)) {
                        if (c.LIBXML_VERSION < 21300 and cur.doc == null) {
                            var dummy = std.mem.zeroes(c.xmlDoc);
                            dummy.type = c.XML_DOCUMENT_NODE;
                            cur.doc = &dummy;
                            _ = c.xmlReconciliateNs(cur.doc, cur);
                            cur.doc = null;
                            if (dummy.oldNs) |old_ns| {
                                const old = cur.nsDef;
                                cur.nsDef = old_ns;
                                old_ns.*.next = old;
                            }
                        } else {
                            _ = c.xmlReconciliateNs(cur.doc, cur);
                        }
                    }
                }
            }
            curnode = next;
            continue;
        }

        const node = cur;
        switch (node.type) {
            c.XML_ENTITY_REF_NODE, c.XML_NOTATION_NODE => {},
            c.XML_ENTITY_DECL => unlinkEntityDecl(@ptrCast(node)),
            c.XML_ATTRIBUTE_NODE => {
                if (node.doc != null and @as(*c.xmlAttr, @ptrCast(node)).atype == c.XML_ATTRIBUTE_ID) {
                    _ = c.xmlRemoveID(node.doc, @ptrCast(node));
                }
                nodeFreeList(node.children);
            },
            c.XML_ATTRIBUTE_DECL, c.XML_DTD_NODE, c.XML_DOCUMENT_TYPE_NODE, c.XML_NAMESPACE_DECL, c.XML_TEXT_NODE => nodeFreeList(node.children),
            else => {
                nodeFreeList(node.children);
                nodeFreeList(@ptrCast(node.properties));
            },
        }
        curnode = node.next;
        c.xmlUnlinkNode(node);
        unregisterNode(node);
        nodeFree(node);
    }
}

// php_libxml_node_free_resource
pub fn nodeFreeResource(node_opt: ?*c.xmlNode) void {
    const node = node_opt orelse return;
    switch (node.type) {
        c.XML_DOCUMENT_NODE, c.XML_HTML_DOCUMENT_NODE => {},
        c.XML_ENTITY_REF_NODE => {
            // its children are the entity declaration's, which it doesn't own
            unregisterNode(node);
            if (node.parent == null) nodeFree(node);
        },
        else => {
            if (node.parent == null or node.type == c.XML_NAMESPACE_DECL) {
                nodeFreeList(node.children);
                if (node.type == c.XML_ELEMENT_NODE) nodeFreeList(@ptrCast(node.properties));
                unregisterNode(node);
                nodeFree(node);
            } else {
                unregisterNode(node);
            }
        },
    }
}

// php_libxml_node_decrement_resource
pub fn nodeDecrementResource(object: *NodeObject) void {
    if (object.node) |obj_node| {
        const nodep = obj_node.node;
        const ret = decrementNodePtr(object);
        if (ret == 0) {
            nodeFreeResource(nodep);
        } else if (obj_node._private == object) {
            obj_node._private = null;
        }
        object.node = null;
    }
    if (object.document != null) _ = decrementDocRef(object);
}

// before libxml frees a node list (setting a node's content or an
// attribute's value), the nodes an object still uses are unlinked so only
// the others go, as dom's node_list_unlink does for its wrappers
pub fn unlinkReferenced(start: ?*c.xmlNode) void {
    var node = start;
    while (node) |n| {
        const next = n.next;
        if (n._private != null) {
            c.xmlUnlinkNode(n);
        } else if (n.type != c.XML_ENTITY_REF_NODE) {
            unlinkReferenced(n.children);
            switch (n.type) {
                c.XML_ATTRIBUTE_DECL, c.XML_DTD_NODE, c.XML_DOCUMENT_TYPE_NODE, c.XML_ENTITY_DECL, c.XML_ATTRIBUTE_NODE, c.XML_TEXT_NODE => {},
                else => unlinkReferenced(@ptrCast(n.properties)),
            }
        }
        node = next;
    }
}

// php_libxml_attr_value: the attribute's value, and whether the caller frees it
pub fn attrValue(attr: *const c.xmlAttr) struct { value: [*:0]const u8, free: bool } {
    const children: *c.xmlNode = attr.children orelse return .{ .value = "", .free = false };
    if (children.*.type == c.XML_TEXT_NODE and children.*.next == null) {
        if (children.*.content == null) return .{ .value = "", .free = false };
        return .{ .value = @ptrCast(children.*.content), .free = false };
    }
    const value = c.xmlNodeGetContent(@ptrCast(attr)) orelse return .{ .value = "", .free = false };
    return .{ .value = @ptrCast(value), .free = true };
}

pub fn span(p: [*c]const u8) []const u8 {
    if (p == null) return "";
    return std.mem.span(@as([*:0]const u8, @ptrCast(p)));
}

// ---------------------------------------------------------------- module globals

const StoredError = struct {
    level: c_int,
    code: c_int,
    line: c_int,
    column: c_int,
    message: ?[:0]u8 = null,
    file: ?[:0]u8 = null,

    fn deinit(self: *StoredError) void {
        if (self.message) |m| allocator.free(m);
        if (self.file) |f| allocator.free(f);
    }
};

pub const Globals = struct {
    // libxml_set_streams_context's context, held
    stream_context: Value = .null,
    error_buffer: std.ArrayListUnmanaged(u8) = .empty,
    // libxml_use_internal_errors(true)'s list
    error_list: ?std.ArrayListUnmanaged(StoredError) = null,
    entity_loader_disabled: bool = false,

    fn clearList(self: *Globals) void {
        if (self.error_list) |*list| {
            for (list.items) |*e| e.deinit();
            list.clearRetainingCapacity();
        }
    }

    fn destroyList(self: *Globals) void {
        if (self.error_list) |*list| {
            for (list.items) |*e| e.deinit();
            list.deinit(allocator);
        }
        self.error_list = null;
    }
};

// the vm whose script runs libxml on this thread: libxml's callbacks have no
// other way back to it
threadlocal var active_vm: ?*VM = null;
threadlocal var thread_ready: bool = false;
var process_init = @import("../../sync.zig").once(processInit);
var default_entity_loader: c.xmlExternalEntityLoader = null;

extern fn zphp_libxml_error_handler(ctx: ?*anyopaque, msg: [*c]const u8, ...) callconv(.c) void;
extern fn zphp_libxml_ctx_error(ctx: ?*anyopaque, msg: [*c]const u8, ...) callconv(.c) void;
extern fn zphp_libxml_ctx_warning(ctx: ?*anyopaque, msg: [*c]const u8, ...) callconv(.c) void;
extern fn zphp_libxml_sanitize_globals(saved: *[6]c_int) callconv(.c) void;
extern fn zphp_libxml_restore_globals(saved: *const [6]c_int) callconv(.c) void;
pub extern fn zphp_libxml_keep_blanks_default(value: c_int) callconv(.c) c_int;
pub extern fn zphp_libxml_substitute_entities_default(value: c_int) callconv(.c) c_int;

pub const error_handler = zphp_libxml_error_handler;
pub const ctx_error = zphp_libxml_ctx_error;
pub const ctx_warning = zphp_libxml_ctx_warning;

// PHP_LIBXML_SANITIZE_GLOBALS / PHP_LIBXML_RESTORE_GLOBALS
pub const SavedGlobals = [6]c_int;

pub fn sanitizeGlobals() SavedGlobals {
    var saved: SavedGlobals = undefined;
    zphp_libxml_sanitize_globals(&saved);
    return saved;
}

pub fn restoreGlobals(saved: SavedGlobals) void {
    zphp_libxml_restore_globals(&saved);
}

// php_libxml_sanitize_parse_ctxt_options
pub fn sanitizeParseCtxtOptions(ctxt: *c.xmlParserCtxt) void {
    ctxt.loadsubset = 0;
    ctxt.validate = 0;
    ctxt.pedantic = 0;
    ctxt.replaceEntities = 0;
    ctxt.linenumbers = 0;
    ctxt.keepBlanks = 1;
    ctxt.options = 0;
}

// php_libxml_initialize
fn processInit() void {
    c.xmlInitParser();
    default_entity_loader = c.xmlGetExternalEntityLoader();
    c.xmlSetExternalEntityLoader(preExtEntLoader);
}

pub fn globals(vm: *VM) *Globals {
    if (vm.libxml_globals) |g| return @ptrCast(@alignCast(g));
    const g = allocator.create(Globals) catch @panic("out of memory");
    g.* = .{};
    vm.libxml_globals = g;
    return g;
}

// the script on this thread is about to call into libxml: php's RINIT
// state (libxml's error and io hooks are per thread) for this vm
pub fn activate(vm: *VM) void {
    process_init.call();
    active_vm = vm;
    const g = globals(vm);
    c.xmlSetGenericErrorFunc(null, zphp_libxml_error_handler);
    _ = c.xmlParserInputBufferCreateFilenameDefault(inputBufferCreateFilename);
    _ = c.xmlOutputBufferCreateFilenameDefault(outputBufferCreateFilename);
    c.xmlSetStructuredErrorFunc(null, if (g.error_list != null) structuredErrorHandler else null);
    thread_ready = true;
}

pub fn activeVm() ?*VM {
    return active_vm;
}

// php_libxml_post_deactivate and RSHUTDOWN: the request's state goes
pub fn requestShutdown(vm: *VM) void {
    const g_opt: ?*Globals = if (vm.libxml_globals) |p| @ptrCast(@alignCast(p)) else null;
    if (g_opt) |g| {
        vm.releaseValue(g.stream_context);
        g.stream_context = .null;
        g.error_buffer.clearRetainingCapacity();
        g.destroyList();
        g.entity_loader_disabled = false;
    }
    if (thread_ready and active_vm == vm) {
        c.xmlSetStructuredErrorFunc(null, null);
        c.xmlResetLastError();
    }
}

pub fn deinit(vm: *VM) void {
    const g: *Globals = @ptrCast(@alignCast(vm.libxml_globals orelse return));
    g.error_buffer.deinit(allocator);
    g.destroyList();
    allocator.destroy(g);
    vm.libxml_globals = null;
    if (active_vm == vm) {
        active_vm = null;
        if (thread_ready) c.xmlSetStructuredErrorFunc(null, null);
    }
}

pub fn usesInternalErrors(vm: *VM) bool {
    return globals(vm).error_list != null;
}

// ---------------------------------------------------------------- errors

pub const ErrorLevel = enum(c_int) { error_ = 0, ctx_error = 1, ctx_warning = 2 };

// the function php_error_docref names: the running native, or for a
// property handler the code that touched the property
pub fn activeFunction(vm: *VM) []const u8 {
    var call = vm.native_call;
    while (call) |cl| {
        if (std.mem.indexOf(u8, cl.label, "::__prop_") == null) return cl.label;
        call = cl.outer;
    }
    if (vm.frame_count == 0) return "main";
    return if (vm.currentFrame().func) |f| f.name else "main";
}

pub fn docref(vm: *VM, level: i64, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(vm.allocator, "{s}(): " ++ fmt, .{activeFunction(vm)} ++ args);
    defer vm.allocator.free(msg);
    try vm.raiseError(level, msg);
}

fn storeError(g: *Globals, err: ?*const c.xmlError, msg: []const u8, line: c_int, column: c_int) void {
    const list = &(g.error_list orelse return);
    var stored: StoredError = undefined;
    if (err) |e| {
        stored = .{ .level = @intCast(e.level), .code = e.code, .line = e.line, .column = e.int2 };
        if (e.message != null) stored.message = allocator.dupeSentinel(u8, span(e.message), 0) catch null;
        if (e.file != null) stored.file = allocator.dupeSentinel(u8, span(e.file), 0) catch null;
    } else {
        stored = .{ .level = c.XML_ERR_ERROR, .code = c.XML_ERR_INTERNAL_ERROR, .line = line, .column = column };
        stored.message = allocator.dupeSentinel(u8, msg, 0) catch null;
    }
    list.append(allocator, stored) catch stored.deinit();
}

// php_libxml_ctx_error_level
fn ctxErrorLevel(vm: *VM, level: i64, ctx: ?*anyopaque, msg: []const u8, line: c_int) RuntimeError!void {
    const parser: ?*c.xmlParserCtxt = @ptrCast(@alignCast(ctx));
    if (parser) |p| if (p.input) |input| {
        if (input.*.filename != null) {
            return docref(vm, level, "{s} in {s}, line: {d}", .{ msg, span(input.*.filename), line });
        }
        return docref(vm, level, "{s} in Entity, line: {d}", .{ msg, line });
    };
    return docref(vm, E_WARNING, "{s}", .{msg});
}

// php_libxml_issue_error
pub fn issueError(vm: *VM, level: i64, msg: []const u8) RuntimeError!void {
    const g = globals(vm);
    if (g.error_list != null) {
        storeError(g, null, msg, 0, 0);
    } else {
        try docref(vm, level, "{s}", .{msg});
    }
}

// a failure raised inside a libxml callback, which can't return it, stays
// on the vm until the native that called into libxml returns (the vm checks
// after every native call, whichever extension made it)
fn deferError(err: RuntimeError) void {
    const vm = active_vm orelse return;
    if (vm.deferred_native_error == null) vm.deferred_native_error = err;
}

pub fn takeDeferredError() ?RuntimeError {
    const vm = active_vm orelse return null;
    defer vm.deferred_native_error = null;
    return vm.deferred_native_error;
}

// php_libxml_internal_error_handler_ex
fn internalErrorHandler(vm: *VM, error_type: ErrorLevel, ctx: ?*anyopaque, msg: []const u8, line: c_int, column: c_int) void {
    const g = globals(vm);
    var end = msg.len;
    var output = false;
    while (end > 0 and msg[end - 1] == '\n') {
        end -= 1;
        output = true;
    }
    g.error_buffer.appendSlice(allocator, msg[0..end]) catch return;
    if (!output) return;
    defer g.error_buffer.clearRetainingCapacity();
    if (g.error_list != null) {
        storeError(g, null, g.error_buffer.items, line, column);
    } else if (vm.pending_exception == null) {
        // no further warnings once an exception is on its way
        const text = g.error_buffer.items;
        const result = switch (error_type) {
            .ctx_error => ctxErrorLevel(vm, E_WARNING, ctx, text, line),
            .ctx_warning => ctxErrorLevel(vm, E_NOTICE, ctx, text, line),
            .error_ => docref(vm, E_WARNING, "{s}", .{text}),
        };
        result catch |err| {
            deferError(err);
        };
    }
}

// php_libxml_error_handler_va, reached through the shim's printf-style
// callbacks
export fn zphp_libxml_report(error_type: c_int, ctx: ?*anyopaque, msg: [*c]const u8, len: usize) callconv(.c) void {
    const vm = active_vm orelse return;
    const kind: ErrorLevel = @fromBackingInt(@intCast(error_type));
    var line: c_int = 0;
    var column: c_int = 0;
    // the context is no parser for a plain error
    if (kind != .error_) {
        const parser: ?*c.xmlParserCtxt = @ptrCast(@alignCast(ctx));
        if (parser) |p| if (p.input) |input| {
            line = input.*.line;
            column = input.*.col;
        };
    }
    internalErrorHandler(vm, kind, ctx, msg[0..len], line, column);
}

// php_libxml_pretend_ctx_error_ex
pub fn pretendCtxError(vm: *VM, file: []const u8, line: c_int, column: c_int, msg: []const u8) void {
    internalErrorHandler(vm, .ctx_error, null, msg, line, column);
    const g = globals(vm);
    if (g.error_list) |*list| {
        if (list.items.len > 0) {
            const last = &list.items[list.items.len - 1];
            if (last.file == null) last.file = allocator.dupeSentinel(u8, file, 0) catch null;
        }
    }
}

// php_libxml_ctx_error with a message already formatted
pub fn ctxErrorMsg(vm: *VM, ctx: ?*anyopaque, msg: []const u8) void {
    var line: c_int = 0;
    var column: c_int = 0;
    const parser: ?*c.xmlParserCtxt = @ptrCast(@alignCast(ctx));
    if (parser) |p| if (p.input) |input| {
        line = input.*.line;
        column = input.*.col;
    };
    internalErrorHandler(vm, .ctx_error, ctx, msg, line, column);
}

fn structuredErrorHandler(_: ?*anyopaque, err: [*c]const c.xmlError) callconv(.c) void {
    const vm = active_vm orelse return;
    storeError(globals(vm), @ptrCast(err), "", 0, 0);
}

// ---------------------------------------------------------------- streams for libxml's io

const IoContext = struct {
    vm: *VM,
    stream: *PhpObject,
};

// the context libxml's io and loader callbacks run in: the native that
// called into libxml names their warnings and calls
fn ioCtx(vm: *VM) NativeContext {
    return vm.makeContext(activeFunction(vm));
}

fn hasPercentNul(s: []const u8) bool {
    return std.mem.indexOf(u8, s, "%00") != null;
}

// the quiet stat php's open does for read-only opens through a wrapper that
// can stat: a file that isn't there is no failure for libxml (a dtd it
// merely tries), so no warning either
fn quietStatFails(vm: *VM, path: []const u8) bool {
    if (filesystem.userWrapperFor(vm, path)) |class| {
        var ctx = ioCtx(vm);
        const found = user_streams.urlStat(&ctx, class, path, 2) catch null;
        return found == null;
    }
    const scheme_end = std.mem.indexOf(u8, path, "://");
    var local = path;
    if (scheme_end) |e| {
        if (!std.ascii.eqlIgnoreCase(path[0..e], "file")) return false;
        local = path[e + 3 ..];
        if (std.ascii.startsWithIgnoreCase(local, "localhost/")) local = local["localhost".len..];
    } else if (std.mem.startsWith(u8, path, "data:") or std.mem.startsWith(u8, path, "php:")) {
        return false;
    }
    if (local.len == 0) return true;
    // the plain wrapper's stat checks open_basedir quietly
    if (!(open_basedir.check(vm, activeFunction(vm), local, false) catch false)) return true;
    _ = platform.statPath(local) catch return true;
    return false;
}

// php_libxml_streams_IO_open_wrapper
fn openWrapper(vm: *VM, filename: [*:0]const u8, mode: []const u8, read_only: bool) ?*IoContext {
    const name = std.mem.span(filename);
    if (hasPercentNul(name)) {
        docref(vm, E_WARNING, "URI must not contain percent-encoded NUL bytes", .{}) catch |err| {
            deferError(err);
        };
        return null;
    }
    var resolved: []const u8 = name;
    var escaped: ?[*:0]u8 = null;
    defer if (escaped) |e| c.xmlFree.?(e);
    if (c.xmlParseURI(filename)) |uri| {
        defer c.xmlFreeURI(uri);
        if (uri.*.scheme == null or c.xmlStrncmp(uri.*.scheme, "file", 4) == 0) {
            const unescaped = c.xmlURIUnescapeString(filename, 0, null) orelse return null;
            escaped = @ptrCast(unescaped);
            resolved = std.mem.span(escaped.?);
            if (builtin.os.tag == .windows and c.LIBXML_VERSION >= 20902 and c.LIBXML_VERSION < 21300) {
                // libxml prefixes local paths with file:/ instead of file://
                if (std.ascii.startsWithIgnoreCase(resolved, "file:/") and resolved.len > 6 and resolved[6] != '/') {
                    resolved = resolved[6..];
                }
            }
        }
    }
    if (read_only and quietStatFails(vm, resolved)) return null;
    var ctx = ioCtx(vm);
    const g = globals(vm);
    const context: ?Value = if (g.stream_context == .resource) g.stream_context else null;
    const opened = filesystem.openStreamValue(&ctx, resolved, mode, context) catch |err| {
        deferError(err);
        return null;
    };
    const v = opened orelse return null;
    // PHP_STREAM_FLAG_NO_FCLOSE: fclose() can't take it from libxml
    v.resource.set(vm.allocator, "__no_fclose", .{ .bool = true }) catch {};
    const io = allocator.create(IoContext) catch return null;
    v.resource.retain();
    io.* = .{ .vm = vm, .stream = v.resource };
    return io;
}

fn ioRead(context: ?*anyopaque, buffer: [*c]u8, len: c_int) callconv(.c) c_int {
    const io: *IoContext = @ptrCast(@alignCast(context orelse return -1));
    if (len <= 0) return 0;
    var ctx = ioCtx(io.vm);
    const n = filesystem.streamReadInto(&ctx, io.stream, buffer[0..@intCast(len)]) catch |err| {
        deferError(err);
        return -1;
    };
    return @intCast(n orelse return -1);
}

fn ioWrite(context: ?*anyopaque, buffer: [*c]const u8, len: c_int) callconv(.c) c_int {
    const io: *IoContext = @ptrCast(@alignCast(context orelse return -1));
    if (len <= 0) return 0;
    var ctx = ioCtx(io.vm);
    const n = filesystem.streamWrite(&ctx, io.stream, buffer[0..@intCast(len)]) catch |err| {
        deferError(err);
        return -1;
    };
    return @intCast(n orelse return -1);
}

// php_stream_tell on the stream an output buffer from
// xmlOutputBufferCreateFilename writes to
pub fn outputBufferTell(out: *c.xmlOutputBuffer) i64 {
    const io: *IoContext = @ptrCast(@alignCast(out.context orelse return -1));
    var ctx = ioCtx(io.vm);
    return streams.tell(&ctx, io.stream) catch -1;
}

fn ioClose(context: ?*anyopaque) callconv(.c) c_int {
    const io: *IoContext = @ptrCast(@alignCast(context orelse return -1));
    var ctx = ioCtx(io.vm);
    const ok = filesystem.closeStream(&ctx, io.stream) catch false;
    io.vm.releaseValue(.{ .resource = io.stream });
    allocator.destroy(io);
    return if (ok) 0 else -1;
}

// php_libxml_input_buffer_create_filename
fn inputBufferCreateFilename(uri: [*c]const u8, enc: c.xmlCharEncoding) callconv(.c) c.xmlParserInputBufferPtr {
    const vm = active_vm orelse return null;
    if (globals(vm).entity_loader_disabled) return null;
    if (uri == null) return null;
    const io = openWrapper(vm, @ptrCast(uri), "rb", true) orelse return null;
    var encoding = enc;
    // an external transport's encoding information: the charset of an http
    // response's Content-Type
    if (encoding == c.XML_CHAR_ENCODING_NONE) if (streams.get(io.stream)) |s| {
        const charset = mime_sniff.charsetFromWrapperData(vm.allocator, s.wrapperdata) catch null;
        if (charset) |cs| {
            defer vm.allocator.free(cs);
            const cs_z = vm.allocator.dupeSentinel(u8, cs, 0) catch null;
            if (cs_z) |z| {
                defer vm.allocator.free(z);
                encoding = c.xmlParseCharEncoding(z.ptr);
                if (encoding <= c.XML_CHAR_ENCODING_NONE) encoding = c.XML_CHAR_ENCODING_NONE;
            }
        }
    };
    const ret = c.xmlParserInputBufferCreateIO(ioRead, ioClose, io, encoding);
    if (ret == null) _ = ioClose(io);
    return ret;
}

// php_libxml_output_buffer_create_filename
fn outputBufferCreateFilename(uri: [*c]const u8, encoder: c.xmlCharEncodingHandlerPtr, _: c_int) callconv(.c) c.xmlOutputBufferPtr {
    const vm = active_vm orelse return failOutput(encoder);
    if (uri == null) return failOutput(encoder);
    const name = span(uri);
    if (hasPercentNul(name)) {
        docref(vm, E_WARNING, "URI must not contain percent-encoded NUL bytes", .{}) catch |err| {
            deferError(err);
        };
        return failOutput(encoder);
    }
    var io: ?*IoContext = null;
    if (c.xmlParseURI(uri)) |puri| {
        const has_scheme = puri.*.scheme != null;
        c.xmlFreeURI(puri);
        if (has_scheme) {
            if (c.xmlURIUnescapeString(uri, 0, null)) |unescaped| {
                defer c.xmlFree.?(unescaped);
                io = openWrapper(vm, @ptrCast(unescaped), "wb", false);
            }
        }
    }
    // the uri as given: a strange filename
    if (io == null) io = openWrapper(vm, @ptrCast(uri), "wb", false);
    const ctxp = io orelse return failOutput(encoder);
    const ret = c.xmlOutputBufferCreateIO(ioWrite, ioClose, ctxp, encoder);
    if (ret == null) {
        _ = ioClose(ctxp);
        return failOutput(encoder);
    }
    return ret;
}

fn failOutput(encoder: c.xmlCharEncodingHandlerPtr) c.xmlOutputBufferPtr {
    // libxml 2.14.4 closes the encoder itself after this fails
    if (c.LIBXML_VERSION < 21404) _ = c.xmlCharEncCloseFunc(encoder);
    return null;
}

// ---------------------------------------------------------------- external entity loader

// php_libxml_pre_ext_ent_loader: the user's loader only while a script runs
fn preExtEntLoader(url: [*c]const u8, id: [*c]const u8, context: c.xmlParserCtxtPtr) callconv(.c) c.xmlParserInputPtr {
    if (active_vm) |vm| return externalEntityLoader(vm, url, id, context);
    return if (default_entity_loader) |f| f(url, id, context) else null;
}

fn nullOrString(vm: *VM, arr: *PhpArray, key: []const u8, s: [*c]const u8) !void {
    if (s == null) {
        try arr.setCopiedKey(vm.allocator, key, .null);
    } else {
        const owned = try Value.String.create(vm.allocator, span(s));
        defer owned.release();
        try arr.setCopiedKey(vm.allocator, key, .{ .string = owned });
    }
}

fn stringOrNull(vm: *VM, s: [*c]const u8) !Value {
    if (s == null) return .null;
    return .{ .string = try Value.String.create(vm.allocator, span(s)) };
}

// php_libxml_external_entity_loader
fn externalEntityLoader(vm: *VM, url: [*c]const u8, id: [*c]const u8, context: c.xmlParserCtxtPtr) c.xmlParserInputPtr {
    const callback = vm.libxml_entity_loader;
    if (callback == .null) return if (default_entity_loader) |f| f(url, id, context) else null;
    return userEntityLoader(vm, callback, url, id, context) catch |err| {
        deferError(err);
        return null;
    };
}

fn userEntityLoader(vm: *VM, callback: Value, url: [*c]const u8, id: [*c]const u8, context: c.xmlParserCtxtPtr) RuntimeError!c.xmlParserInputPtr {
    var ctx = ioCtx(vm);
    const id_v = stringOrNull(vm, id) catch return error.OutOfMemory;
    defer vm.releaseValue(id_v);
    const url_v = stringOrNull(vm, url) catch return error.OutOfMemory;
    defer vm.releaseValue(url_v);
    const arr = try vm.allocArray();
    arr.retain();
    defer vm.releaseValue(.{ .array = arr });
    if (context) |cx| {
        try nullOrString(vm, arr, "directory", cx.*.directory);
        try nullOrString(vm, arr, "intSubName", cx.*.intSubName);
        try nullOrString(vm, arr, "extSubURI", cx.*.extSubURI);
        try nullOrString(vm, arr, "extSubSystem", cx.*.extSubSystem);
    }
    var ret: c.xmlParserInputPtr = null;
    var resource: ?[:0]const u8 = null;
    var resource_buf: ?Value.String = null;
    defer if (resource_buf) |s| s.release();
    const result = ctx.invokeCallable(callback, &.{ id_v, url_v, .{ .array = arr } }) catch |err| {
        if (vm.pending_exception == null) return err;
        // php's undefined retval: the call itself failed
        const name = try callableName(vm, callback);
        defer vm.allocator.free(name);
        const msg = try std.fmt.allocPrint(vm.allocator, "Call to user entity loader callback '{s}' has failed\n", .{name});
        defer vm.allocator.free(msg);
        ctxErrorMsg(vm, context, msg);
        return loaderNull(vm, ret, resource, id, context);
    };
    VM.retainValue(result);
    defer vm.releaseValue(result);
    switch (result) {
        .string => |s| {
            resource_buf = try Value.String.create(vm.allocator, s.bytes());
            resource = try vm.allocator.dupeSentinel(u8, s.bytes(), 0);
        },
        .resource => |r| {
            if (!std.mem.eql(u8, r.class_name, "FileHandle") or value_mod.resourceClosed(r)) {
                const name = try callableName(vm, callback);
                defer vm.allocator.free(name);
                const msg = try std.fmt.allocPrint(vm.allocator, "{s}(): The user entity loader callback \"{s}\" has returned a resource, but it is not a stream", .{ activeFunction(vm), name });
                defer vm.allocator.free(msg);
                try vm.setPendingException("TypeError", msg);
            } else {
                // the stream outlives the returned value
                const io = allocator.create(IoContext) catch return error.OutOfMemory;
                r.retain();
                io.* = .{ .vm = vm, .stream = r };
                if (c.LIBXML_VERSION < 21400) {
                    const pib = c.xmlAllocParserInputBuffer(c.XML_CHAR_ENCODING_NONE);
                    if (pib == null) {
                        _ = ioClose(io);
                        ctxErrorMsg(vm, context, "Could not allocate parser input buffer\n");
                    } else {
                        pib.*.context = io;
                        pib.*.readcallback = ioRead;
                        pib.*.closecallback = ioClose;
                        ret = c.xmlNewIOInputStream(context, pib, c.XML_CHAR_ENCODING_NONE);
                        if (ret == null) c.xmlFreeParserInputBuffer(pib);
                    }
                } else {
                    ret = newInputFromIO(io);
                }
            }
        },
        .null => {},
        else => {
            // anything else is converted to a string
            const s = vm.coerceToStringValue(result) catch |err| {
                if (vm.pending_exception != null) return loaderNull(vm, ret, resource, id, context);
                return err;
            };
            resource = try vm.allocator.dupeSentinel(u8, s.string.bytes(), 0);
        },
    }
    return loaderNull(vm, ret, resource, id, context);
}

fn newInputFromIO(io: *IoContext) c.xmlParserInputPtr {
    if (comptime @hasDecl(c, "xmlNewInputFromIO")) {
        return c.xmlNewInputFromIO(null, ioRead, ioClose, io, 0);
    }
    return null;
}

fn loaderNull(vm: *VM, ret: c.xmlParserInputPtr, resource: ?[:0]const u8, id: [*c]const u8, context: c.xmlParserCtxtPtr) RuntimeError!c.xmlParserInputPtr {
    defer if (resource) |r| vm.allocator.free(r);
    if (ret != null) return ret;
    if (resource) |r| return c.xmlNewInputFromFile(context, r.ptr);
    if (id == null) {
        ctxErrorMsg(vm, context, "Failed to load external entity because the resolver function returned null\n");
    } else {
        const msg = try std.fmt.allocPrint(vm.allocator, "Failed to load external entity \"{s}\"\n", .{span(id)});
        defer vm.allocator.free(msg);
        ctxErrorMsg(vm, context, msg);
    }
    return null;
}

fn callableName(vm: *VM, callable: Value) ![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(vm.allocator);
    try @import("../../runtime/callables.zig").writeName(callable, &buf, vm.allocator);
    return buf.toOwnedSlice(vm.allocator);
}

// ---------------------------------------------------------------- php functions

pub const entries = .{
    .{ "libxml_set_streams_context", libxml_set_streams_context },
    .{ "libxml_use_internal_errors", libxml_use_internal_errors },
    .{ "libxml_get_last_error", libxml_get_last_error },
    .{ "libxml_get_errors", libxml_get_errors },
    .{ "libxml_clear_errors", libxml_clear_errors },
    .{ "libxml_disable_entity_loader", libxml_disable_entity_loader },
    .{ "libxml_set_external_entity_loader", libxml_set_external_entity_loader },
    .{ "libxml_get_external_entity_loader", libxml_get_external_entity_loader },
};

fn libxml_set_streams_context(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    activate(ctx.vm);
    const arg: Value = if (args.len > 0) args[0] else .null;
    if (arg != .resource) return Args.init(ctx, "libxml_set_streams_context", args).typeError(0, "context", "resource");
    if (!std.mem.eql(u8, arg.resource.class_name, "StreamContext") or value_mod.resourceClosed(arg.resource)) {
        try ctx.vm.setPendingException("TypeError", "libxml_set_streams_context(): supplied resource is not a valid Stream-Context resource");
        return error.RuntimeError;
    }
    const g = globals(ctx.vm);
    VM.retainValue(arg);
    ctx.vm.releaseValue(g.stream_context);
    g.stream_context = arg;
    return NativeResult.scalar(.null);
}

fn libxml_use_internal_errors(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    activate(ctx.vm);
    const g = globals(ctx.vm);
    const retval = g.error_list != null;
    const arg: Value = if (args.len > 0) args[0] else .null;
    if (arg == .null) return NativeResult.scalar(.{ .bool = retval });
    const use_errors = try Args.init(ctx, "libxml_use_internal_errors", args).boolean(0, "use_errors", false);
    if (!use_errors) {
        c.xmlSetStructuredErrorFunc(null, null);
        g.destroyList();
    } else {
        c.xmlSetStructuredErrorFunc(null, structuredErrorHandler);
        if (g.error_list == null) g.error_list = .empty;
    }
    return NativeResult.scalar(.{ .bool = retval });
}

// php_libxml_create_error_object
fn createErrorObject(ctx: *NativeContext, e: StoredError) RuntimeError!Value {
    const obj = try ctx.createObject("LibXMLError");
    try obj.set(ctx.allocator, "level", .{ .int = e.level });
    try obj.set(ctx.allocator, "code", .{ .int = e.code });
    try obj.set(ctx.allocator, "column", .{ .int = e.column });
    try obj.setCopiedString(ctx.allocator, "message", if (e.message) |m| m else "");
    try obj.setCopiedString(ctx.allocator, "file", if (e.file) |f| f else "");
    try obj.set(ctx.allocator, "line", .{ .int = e.line });
    return .{ .object = obj };
}

fn libxml_get_last_error(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    activate(ctx.vm);
    const g = globals(ctx.vm);
    if (g.error_list) |list| {
        if (list.items.len == 0) return NativeResult.scalar(.{ .bool = false });
        return NativeResult.borrowed(try createErrorObject(ctx, list.items[list.items.len - 1]));
    }
    const err = c.xmlGetLastError() orelse return NativeResult.scalar(.{ .bool = false });
    var e: StoredError = .{ .level = @intCast(err.*.level), .code = err.*.code, .line = err.*.line, .column = err.*.int2 };
    if (err.*.message != null) e.message = @ptrCast(@constCast(std.mem.span(@as([*:0]const u8, @ptrCast(err.*.message)))));
    if (err.*.file != null) e.file = @ptrCast(@constCast(std.mem.span(@as([*:0]const u8, @ptrCast(err.*.file)))));
    return NativeResult.borrowed(try createErrorObject(ctx, e));
}

fn libxml_get_errors(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    activate(ctx.vm);
    const g = globals(ctx.vm);
    const arr = try ctx.createArray();
    if (g.error_list) |list| {
        for (list.items) |e| try arr.append(ctx.allocator, try createErrorObject(ctx, e));
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn libxml_clear_errors(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    activate(ctx.vm);
    c.xmlResetLastError();
    globals(ctx.vm).clearList();
    return NativeResult.scalar(.null);
}

// php_libxml_disable_entity_loader
pub fn disableEntityLoader(vm: *VM, disable: bool) bool {
    const g = globals(vm);
    const old = g.entity_loader_disabled;
    g.entity_loader_disabled = disable;
    return old;
}

fn libxml_disable_entity_loader(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    activate(ctx.vm);
    const disable = try Args.init(ctx, "libxml_disable_entity_loader", args).boolean(0, "disable", true);
    return NativeResult.scalar(.{ .bool = disableEntityLoader(ctx.vm, disable) });
}

fn libxml_set_external_entity_loader(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    activate(ctx.vm);
    const loader: Value = if (args.len > 0) args[0] else .null;
    VM.retainValue(loader);
    ctx.vm.releaseValue(ctx.vm.libxml_entity_loader);
    ctx.vm.libxml_entity_loader = loader;
    return NativeResult.scalar(.{ .bool = true });
}

fn libxml_get_external_entity_loader(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.share(ctx.vm.libxml_entity_loader);
}

// ---------------------------------------------------------------- node export between extensions

// php_libxml_import_node: the node a dom or simplexml object stands for
pub const ExportFn = *const fn (*PhpObject) ?*c.xmlNode;
// the php_libxml_node_object at the head of an extension's object
pub const NodeObjectFn = *const fn (*PhpObject) ?*NodeObject;

const Export = struct { base: []const u8, f: ExportFn, node_object: NodeObjectFn };
var exports: [4]Export = undefined;
var export_count: usize = 0;
var exports_mutex: @import("../../sync.zig").Mutex = .{};

// php_libxml_register_export
pub fn registerExport(base: []const u8, f: ExportFn, node_object: NodeObjectFn) void {
    exports_mutex.lock();
    defer exports_mutex.unlock();
    for (exports[0..export_count]) |e| if (std.mem.eql(u8, e.base, base)) return;
    if (export_count < exports.len) {
        exports[export_count] = .{ .base = base, .f = f, .node_object = node_object };
        export_count += 1;
    }
}

fn exportFor(vm: *VM, obj: *PhpObject) ?Export {
    // the root of the class hierarchy names the extension
    var base: []const u8 = obj.class_name;
    while (vm.classes.get(base)) |def| {
        base = def.parent orelse break;
    }
    exports_mutex.lock();
    defer exports_mutex.unlock();
    for (exports[0..export_count]) |e| {
        if (std.ascii.eqlIgnoreCase(e.base, base)) return e;
    }
    return null;
}

pub fn importNode(vm: *VM, v: Value) ?*c.xmlNode {
    if (v != .object) return null;
    const e = exportFor(vm, v.object) orelse return null;
    return e.f(v.object);
}

// the node object head of any dom or simplexml object
pub fn nodeObjectOf(obj: *PhpObject) ?*NodeObject {
    exports_mutex.lock();
    defer exports_mutex.unlock();
    for (exports[0..export_count]) |e| {
        if (e.node_object(obj)) |n| return n;
    }
    return null;
}

// ---------------------------------------------------------------- default document handlers

pub fn writeSmartStr(context: ?*anyopaque, buffer: [*c]const u8, len: c_int) callconv(.c) c_int {
    const list: *std.ArrayListUnmanaged(u8) = @ptrCast(@alignCast(context.?));
    if (len <= 0) return 0;
    list.appendSlice(allocator, buffer[0..@intCast(len)]) catch return -1;
    return len;
}

// php_libxml_default_dump_doc_to_str: the caller frees the result
pub fn dumpDocToStr(doc: *c.xmlDoc, options: c_int, encoding: [*c]const u8) ?[]u8 {
    var str: std.ArrayListUnmanaged(u8) = .empty;
    const ctxt = c.xmlSaveToIO(writeSmartStr, null, &str, encoding, options) orelse return null;
    var status: c_long = c.xmlSaveDoc(ctxt, doc);
    status |= c.xmlSaveClose(ctxt);
    if (status < 0) {
        str.deinit(allocator);
        return null;
    }
    return str.toOwnedSlice(allocator) catch null;
}

// php_libxml_default_dump_node_to_str
pub fn dumpNodeToStr(doc: ?*c.xmlDoc, node: *c.xmlNode, format: bool, encoding: [*c]const u8) ?[]u8 {
    var str: std.ArrayListUnmanaged(u8) = .empty;
    const buf = c.xmlOutputBufferCreateIO(writeSmartStr, null, &str, null) orelse return null;
    c.xmlNodeDumpOutput(buf, doc, node, 0, @intFromBool(format), encoding);
    if (c.xmlOutputBufferFlush(buf) < 0) {
        _ = c.xmlOutputBufferClose(buf);
        str.deinit(allocator);
        return null;
    }
    _ = c.xmlOutputBufferClose(buf);
    return str.toOwnedSlice(allocator) catch null;
}

pub fn freeDump(s: []u8) void {
    allocator.free(s);
}

// php_libxml_default_dump_doc_to_file
pub fn dumpDocToFile(filename: [*:0]const u8, doc: *c.xmlDoc, format: bool, encoding: [*c]const u8) i64 {
    return c.xmlSaveFormatFileEnc(filename, doc, encoding, @intFromBool(format));
}

// php_libxml_dump_node_to_file
pub fn dumpNodeToFile(filename: [*:0]const u8, doc: ?*c.xmlDoc, node: *c.xmlNode, format: bool, encoding: [*c]const u8) i64 {
    const outbuf = c.xmlOutputBufferCreateFilename(filename, null, 0) orelse return -1;
    c.xmlNodeDumpOutput(outbuf, doc, node, 0, @intFromBool(format), encoding);
    return c.xmlOutputBufferClose(outbuf);
}

// ---------------------------------------------------------------- module registration

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    // php's RINIT: every extension's libxml calls report through php from
    // the start, not only dom's (which activate again on each call)
    activate(vm);
    var def = ClassDef{ .name = "LibXMLError" };
    inline for (.{ "level", "code", "column", "message", "file", "line" }) |name| {
        const t = comptime if (std.mem.eql(u8, name, "message") or std.mem.eql(u8, name, "file")) "string" else "int";
        try def.properties.append(a, .{ .name = name, .default = .undef, .type_str = t });
    }
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, "LibXMLError", def);

    const cs = &vm.php_constants;
    try cs.put(a, "LIBXML_VERSION", .{ .int = c.LIBXML_VERSION });
    try cs.put(a, "LIBXML_DOTTED_VERSION", .{ .string = Value.String.borrowed(c.LIBXML_DOTTED_VERSION) });
    try cs.put(a, "LIBXML_LOADED_VERSION", .{ .string = Value.String.borrowed(span(zphp_libxml_parser_version())) });
    const longs = .{
        .{ "LIBXML_RECOVER", c.XML_PARSE_RECOVER },
        .{ "LIBXML_NOENT", c.XML_PARSE_NOENT },
        .{ "LIBXML_DTDLOAD", c.XML_PARSE_DTDLOAD },
        .{ "LIBXML_DTDATTR", c.XML_PARSE_DTDATTR },
        .{ "LIBXML_DTDVALID", c.XML_PARSE_DTDVALID },
        .{ "LIBXML_NOERROR", c.XML_PARSE_NOERROR },
        .{ "LIBXML_NOWARNING", c.XML_PARSE_NOWARNING },
        .{ "LIBXML_NOBLANKS", c.XML_PARSE_NOBLANKS },
        .{ "LIBXML_XINCLUDE", c.XML_PARSE_XINCLUDE },
        .{ "LIBXML_NSCLEAN", c.XML_PARSE_NSCLEAN },
        .{ "LIBXML_NOCDATA", c.XML_PARSE_NOCDATA },
        .{ "LIBXML_NONET", c.XML_PARSE_NONET },
        .{ "LIBXML_PEDANTIC", c.XML_PARSE_PEDANTIC },
        .{ "LIBXML_COMPACT", c.XML_PARSE_COMPACT },
        .{ "LIBXML_NOXMLDECL", c.XML_SAVE_NO_DECL },
        .{ "LIBXML_PARSEHUGE", c.XML_PARSE_HUGE },
        .{ "LIBXML_BIGLINES", c.XML_PARSE_BIG_LINES },
        .{ "LIBXML_NOEMPTYTAG", LIBXML_SAVE_NOEMPTYTAG },
        .{ "LIBXML_SCHEMA_CREATE", c.XML_SCHEMA_VAL_VC_I_CREATE },
        .{ "LIBXML_HTML_NOIMPLIED", c.HTML_PARSE_NOIMPLIED },
        .{ "LIBXML_HTML_NODEFDTD", c.HTML_PARSE_NODEFDTD },
        .{ "LIBXML_ERR_NONE", c.XML_ERR_NONE },
        .{ "LIBXML_ERR_WARNING", c.XML_ERR_WARNING },
        .{ "LIBXML_ERR_ERROR", c.XML_ERR_ERROR },
        .{ "LIBXML_ERR_FATAL", c.XML_ERR_FATAL },
    };
    inline for (longs) |k| try cs.put(a, k[0], .{ .int = k[1] });
    if (c.LIBXML_VERSION >= 21300) {
        if (comptime @hasDecl(c, "XML_PARSE_NO_XXE")) try cs.put(a, "LIBXML_NO_XXE", .{ .int = c.XML_PARSE_NO_XXE });
    }
}

pub extern fn zphp_libxml_save_no_empty_tags(value: c_int) callconv(.c) c_int;
pub extern fn zphp_libxml_get_save_no_empty_tags() callconv(.c) c_int;
