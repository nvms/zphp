// php's ext/dom/private_data.c: what a modern document keeps beside libxml's
// tree: its namespace mapper and the content fragments of its templates

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const nsc = @import("namespace_compat.zig");

const allocator = std.heap.c_allocator;

// php_dom_private_data; the header comes first so libxml's pointer to it is
// a pointer to the whole
pub const PrivateData = struct {
    header: libxml.PrivateDataHeader,
    ns_mapper: nsc.NsMapper = .{},
    template_fragments: ?std.AutoArrayHashMapUnmanaged(usize, *c.xmlNode) = null,
};

fn fromHeader(h: *libxml.PrivateDataHeader) *PrivateData {
    return @fieldParentPtr("header", h);
}

fn destroyHook(h: *libxml.PrivateDataHeader) void {
    destroy(fromHeader(h));
}

fn nsHook(h: *libxml.PrivateDataHeader, node: *c.xmlNode) void {
    removeTemplatedContent(fromHeader(h), node);
}

pub fn header(pd: ?*PrivateData) ?*libxml.PrivateDataHeader {
    const p = pd orelse return null;
    return &p.header;
}

pub fn nsMapperFromPrivate(pd: ?*PrivateData) ?*nsc.NsMapper {
    const p = pd orelse return null;
    return &p.ns_mapper;
}

// php_dom_private_data_create
pub fn create() *PrivateData {
    const pd = allocator.create(PrivateData) catch @panic("out of memory");
    pd.* = .{ .header = .{ .dtor = destroyHook, .ns_hook = nsHook } };
    return pd;
}

// php_dom_private_data_destroy
pub fn destroy(data: *PrivateData) void {
    data.ns_mapper.deinit();
    if (data.template_fragments) |*frags| {
        for (frags.values()) |node| c.xmlFreeNode(node);
        frags.deinit(allocator);
    }
    allocator.destroy(data);
}

// php_dom_get_private_data
pub fn getPrivateData(i: *const dom.DomObject) *PrivateData {
    const doc = i.nobj.document.?;
    return fromHeader(doc.private_data.?);
}

pub fn fromDocument(doc: ?*const libxml.RefObj) ?*PrivateData {
    const d = doc orelse return null;
    return fromHeader(d.private_data orelse return null);
}

// php_dom_remove_templated_content_in_subtree: nested template content goes
// too; no userland object can hold it yet
pub fn removeTemplatedContentInSubtree(pd: *PrivateData, base: *c.xmlNode) void {
    const frags = pd.template_fragments orelse return;
    if (frags.count() == 0) return;
    var current: ?*c.xmlNode = base.children;
    while (current) |cur| {
        if (cur.type == c.XML_ELEMENT_NODE) removeTemplatedContent(pd, cur);
        current = dom.nextInTreeOrder(cur, base);
    }
}

fn freeTemplatedContent(pd: *PrivateData, base: *c.xmlNode) void {
    removeTemplatedContentInSubtree(pd, base);
    c.xmlFreeNode(base);
}

pub fn addTemplatedContent(pd: *PrivateData, template_node: *const c.xmlNode, fragment: *c.xmlNode) void {
    if (pd.template_fragments == null) pd.template_fragments = .empty;
    pd.template_fragments.?.put(allocator, @intFromPtr(template_node), fragment) catch @panic("out of memory");
}

pub fn retrieveTemplatedContent(pd: *PrivateData, template_node: *const c.xmlNode) ?*c.xmlNode {
    const frags = pd.template_fragments orelse return null;
    return frags.get(@intFromPtr(template_node));
}

// php_dom_ensure_templated_content
pub fn ensureTemplatedContent(pd: *PrivateData, template_node: *c.xmlNode) ?*c.xmlNode {
    if (retrieveTemplatedContent(pd, template_node)) |r| return r;
    const result: *c.xmlNode = c.xmlNewDocFragment(template_node.doc) orelse return null;
    result.parent = template_node;
    addElementNsHook(pd, template_node);
    addTemplatedContent(pd, template_node, result);
    return result;
}

// php_dom_remove_templated_content: out of the map before freeing, since
// freeing nested content changes the map
pub fn removeTemplatedContent(pd: *PrivateData, template_node: *const c.xmlNode) void {
    if (pd.template_fragments) |*frags| {
        if (frags.fetchOrderedRemove(@intFromPtr(template_node))) |kv| freeTemplatedContent(pd, kv.value);
    }
}

pub fn getTemplateCount(pd: *const PrivateData) u32 {
    const frags = pd.template_fragments orelse return 0;
    return @intCast(frags.count());
}

// dom_add_element_ns_hook: libxml's tag 1 on an element's ns asks it to call
// the hook when the element is freed
pub fn addElementNsHook(pd: *PrivateData, element: *c.xmlNode) void {
    const ns: *c.xmlNs = @ptrCast(@alignCast(c.xmlMalloc.?(@sizeOf(c.xmlNs)) orelse @panic("out of memory")));
    ns.* = std.mem.zeroes(c.xmlNs);
    ns.prefix = c.xmlStrdup(element.ns.*.prefix);
    ns.href = c.xmlStrdup(element.ns.*.href);
    ns.type = c.XML_LOCAL_NAMESPACE;
    ns._private = @ptrFromInt(@intFromPtr(&pd.header) | libxml.LIBXML_NS_TAG_HOOK);
    element.ns = ns;
    libxml.setOldNs(element.doc, ns);
}
