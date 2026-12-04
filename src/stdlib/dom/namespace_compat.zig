// php's ext/dom/namespace_compat.c: the modern api keeps namespaces out of
// libxml's nsDef lists. each document has a mapper that hands out one xmlNs
// per (prefix, uri) pair, declarations become xmlns attributes, and the magic
// tokens in xmlNs._private make "is this the html namespace" a pointer compare

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const span = dom.span;

const allocator = std.heap.c_allocator;

pub const DOM_XHTML_NS_URI = "http://www.w3.org/1999/xhtml";
pub const DOM_MATHML_NS_URI = "http://www.w3.org/1998/Math/MathML";
pub const DOM_SVG_NS_URI = "http://www.w3.org/2000/svg";
pub const DOM_XLINK_NS_URI = "http://www.w3.org/1999/xlink";
pub const DOM_XML_NS_URI = "http://www.w3.org/XML/1998/namespace";
pub const DOM_XMLNS_NS_URI = "http://www.w3.org/2000/xmlns/";

// a token is the address of its uri: unique, and at least 8-byte aligned so
// libxml's tag bit stays free
pub const MagicToken = struct {
    uri: [:0]const u8,
};

fn token(comptime uri: [:0]const u8) *const MagicToken {
    return &(struct {
        const t: MagicToken align(8) = .{ .uri = uri };
    }).t;
}

pub const html_token = token(DOM_XHTML_NS_URI);
pub const mathml_token = token(DOM_MATHML_NS_URI);
pub const svg_token = token(DOM_SVG_NS_URI);
pub const xlink_token = token(DOM_XLINK_NS_URI);
pub const xml_token = token(DOM_XML_NS_URI);
pub const xmlns_token = token(DOM_XMLNS_NS_URI);

const PrefixMap = std.StringArrayHashMapUnmanaged(Entry);

const Entry = struct {
    ns: *c.xmlNs,
    // made by the mapper (freed with it) or parsed and kept by the document
    owned: bool,
};

// php_dom_libxml_ns_mapper
pub const NsMapper = struct {
    html_ns: ?*c.xmlNs = null,
    prefixless_xmlns_ns: ?*c.xmlNs = null,
    // uri -> prefix -> ns; keys are NUL-terminated and outlive the ns that
    // points at them
    uri_to_prefix_map: std.StringArrayHashMapUnmanaged(PrefixMap) = .empty,

    pub fn deinit(self: *NsMapper) void {
        for (self.uri_to_prefix_map.keys(), self.uri_to_prefix_map.values()) |uri, *pm| {
            for (pm.keys(), pm.values()) |prefix, e| {
                if (e.owned) allocator.destroy(e.ns);
                freeKey(prefix);
            }
            pm.deinit(allocator);
            freeKey(uri);
        }
        self.uri_to_prefix_map.deinit(allocator);
    }
};

fn dupKey(s: []const u8) []const u8 {
    const z = allocator.dupeSentinel(u8, s, 0) catch @panic("out of memory");
    return z[0..s.len];
}

fn freeKey(s: []const u8) void {
    allocator.free(s.ptr[0 .. s.len + 1]);
}

fn ensurePrefixMap(mapper: *NsMapper, uri: []const u8) struct { map: *PrefixMap, uri: []const u8 } {
    const gop = mapper.uri_to_prefix_map.getOrPut(allocator, uri) catch @panic("out of memory");
    if (!gop.found_existing) {
        gop.key_ptr.* = dupKey(uri);
        gop.value_ptr.* = .empty;
    }
    return .{ .map = gop.value_ptr, .uri = gop.key_ptr.* };
}

fn ensureCachedNs(mapper: *NsMapper, slot: *?*c.xmlNs, uri: []const u8, tok: *const MagicToken) *c.xmlNs {
    if (slot.*) |ns| return ns;
    const ns = getNs(mapper, null, uri).?;
    ns._private = @ptrCast(@constCast(tok));
    slot.* = ns;
    return ns;
}

pub fn ensureHtmlNs(mapper: *NsMapper) *c.xmlNs {
    return ensureCachedNs(mapper, &mapper.html_ns, DOM_XHTML_NS_URI, html_token);
}

pub fn ensurePrefixlessXmlnsNs(mapper: *NsMapper) *c.xmlNs {
    return ensureCachedNs(mapper, &mapper.prefixless_xmlns_ns, DOM_XMLNS_NS_URI, xmlns_token);
}

// php_dom_libxml_ns_mapper_get_ns: null for an empty prefix and uri
pub fn getNs(mapper: *NsMapper, prefix_in: ?[]const u8, uri_in: ?[]const u8) ?*c.xmlNs {
    const uri = uri_in orelse "";
    const prefix = prefix_in orelse "";
    if (prefix.len == 0 and uri.len == 0) return null;
    const pm = ensurePrefixMap(mapper, uri);
    const gop = pm.map.getOrPut(allocator, prefix) catch @panic("out of memory");
    if (gop.found_existing) return gop.value_ptr.ns;
    gop.key_ptr.* = dupKey(prefix);
    // the strings live as the keys that lead here
    const ns = allocator.create(c.xmlNs) catch @panic("out of memory");
    ns.* = std.mem.zeroes(c.xmlNs);
    ns.type = c.XML_LOCAL_NAMESPACE;
    ns.prefix = if (prefix.len == 0) null else gop.key_ptr.*.ptr;
    ns.href = pm.uri.ptr;
    gop.value_ptr.* = .{ .ns = ns, .owned = true };
    return ns;
}

pub fn getNsRawStringsNullsafe(mapper: *NsMapper, prefix: ?[*:0]const u8, uri: ?[*:0]const u8) ?*c.xmlNs {
    return getNs(mapper, if (prefix) |p| std.mem.span(p) else "", if (uri) |u| std.mem.span(u) else "");
}

fn cspan(p: [*c]const u8) ?[*:0]const u8 {
    return if (p == null) null else @ptrCast(p);
}

fn storeAndNormalizeParsedNs(mapper: *NsMapper, ns: *c.xmlNs) void {
    const pm = ensurePrefixMap(mapper, span(ns.href));
    const prefix = if (ns.prefix != null) span(ns.prefix) else "";
    const gop = pm.map.getOrPut(allocator, prefix) catch @panic("out of memory");
    if (gop.found_existing) return;
    gop.key_ptr.* = dupKey(prefix);
    gop.value_ptr.* = .{ .ns = ns, .owned = false };
}

// php_dom_get_ns_mapper
pub fn getNsMapper(i: *const dom.DomObject) *NsMapper {
    return &@import("private_data.zig").getPrivateData(i).ns_mapper;
}

// php_dom_ns_compat_mark_attribute
pub fn markAttribute(mapper: *NsMapper, node: *c.xmlNode, ns: *c.xmlNs) ?*c.xmlAttr {
    var xmlns_ns: *c.xmlNs = undefined;
    var name: [*c]const u8 = undefined;
    if (ns.prefix != null) {
        xmlns_ns = getNs(mapper, "xmlns", DOM_XMLNS_NS_URI).?;
        name = ns.prefix;
    } else {
        xmlns_ns = ensurePrefixlessXmlnsNs(mapper);
        name = "xmlns";
    }
    return c.xmlSetNsProp(node, xmlns_ns, name, ns.href);
}

// php_dom_ns_compat_mark_attribute_list
pub fn markAttributeList(mapper: *NsMapper, node: *c.xmlNode) void {
    if (node.nsDef == null) return;
    // prepended at the front, in the order of the declarations
    const first_original: ?*c.xmlAttr = node.properties;
    var first_ns_attr: ?*c.xmlAttr = null;
    var last_ns_attr: ?*c.xmlAttr = null;
    var ns_opt: ?*c.xmlNs = node.nsDef;
    while (ns_opt) |ns| {
        const next: ?*c.xmlNs = ns.next;
        node.nsDef = next;
        ns.next = null;
        libxml.setOldNs(node.doc, ns);
        if (markAttribute(mapper, node, ns)) |added| {
            if (first_ns_attr == null) first_ns_attr = added;
            last_ns_attr = added;
        }
        storeAndNormalizeParsedNs(mapper, ns);
        ns_opt = next;
    }
    if (first_ns_attr) |first| if (first_original) |orig| {
        const last_original: *c.xmlAttr = first.prev;
        last_original.next = null;
        first.prev = null;
        last_ns_attr.?.next = orig;
        orig.prev = last_ns_attr.?;
        node.properties = first;
    };
}

// php_dom_ns_is_fast_ex
pub fn isFastEx(ns: *c.xmlNs, tok: *const MagicToken) bool {
    const priv = @intFromPtr(ns._private);
    if (priv == @intFromPtr(tok)) return true;
    // another token
    if (priv != 0 and priv & 1 == 0) return false;
    if (c.xmlStrEqual(ns.href, tok.uri.ptr) != 0) {
        if (priv == 0) ns._private = @ptrCast(@constCast(tok));
        return true;
    }
    return false;
}

// php_dom_ns_is_fast
pub fn isFast(nodep: *const c.xmlNode, tok: *const MagicToken) bool {
    const ns: *c.xmlNs = nodep.ns orelse return false;
    return isFastEx(ns, tok);
}

pub fn isHtmlAndDocumentIsHtml(nodep: *const c.xmlNode) bool {
    const doc: *c.xmlDoc = nodep.doc orelse return false;
    return doc.type == c.XML_HTML_DOCUMENT_NODE and isFast(nodep, html_token);
}

// php_dom_reconcile_attribute_namespace_after_insertion: renames a prefix
// another declaration with a different uri uses
pub fn reconcileAttributeNamespaceAfterInsertion(attrp: *c.xmlAttr) void {
    const attr_ns: *c.xmlNs = attrp.ns orelse return;
    const nodep: *c.xmlNode = attrp.parent;
    const matching: ?*c.xmlNs = c.xmlSearchNs(nodep.doc, nodep, attr_ns.prefix);
    if (matching != null and c.xmlStrEqual(matching.?.href, attr_ns.href) != 0) {
        attrp.ns = matching.?;
    } else if (attr_ns.prefix != null) {
        // libxml's reconciliation does about the right thing for attributes
        _ = c.xmlReconciliateNs(nodep.doc, nodep);
    }
}

const ReconcileCtx = struct {
    old_to_new: std.AutoHashMapUnmanaged(usize, *c.xmlNs) = .empty,
    last_mapped_src: ?*c.xmlNs = null,
    last_mapped_dst: ?*c.xmlNs = null,
    mapper: *NsMapper,
};

fn reconcileModernSingleNode(ctx: *ReconcileCtx, node: *c.xmlNode) void {
    const ns: *c.xmlNs = node.ns.?;
    if (ns == ctx.last_mapped_src) {
        node.ns = ctx.last_mapped_dst;
        return;
    }
    if (ctx.old_to_new.get(@intFromPtr(ns))) |new_ns| {
        node.ns = new_ns;
        return;
    }
    const new_ns = getNsRawStringsNullsafe(ctx.mapper, cspan(ns.prefix), cspan(ns.href));
    if (new_ns) |n| ctx.old_to_new.put(allocator, @intFromPtr(ns), n) catch {};
    ctx.last_mapped_src = ns;
    ctx.last_mapped_dst = new_ns;
    node.ns = new_ns;
}

fn reconcileModernSingleElementNode(ctx: *ReconcileCtx, node: *c.xmlNode) void {
    if (node.ns != null) reconcileModernSingleNode(ctx, node);
    var attr: ?*c.xmlAttr = node.properties;
    while (attr) |a| : (attr = a.next) {
        if (a.ns != null) reconcileModernSingleNode(ctx, @ptrCast(a));
    }
}

// php_dom_libxml_reconcile_modern
pub fn reconcileModern(mapper: *NsMapper, node_in: *c.xmlNode) void {
    if (node_in.type == c.XML_ATTRIBUTE_NODE) {
        if (@as(?*c.xmlNs, node_in.ns)) |ns| node_in.ns = getNsRawStringsNullsafe(mapper, cspan(ns.prefix), cspan(ns.href));
        return;
    }
    if (node_in.type != c.XML_ELEMENT_NODE) return;
    // a lone element whose namespace is its own (or none)
    if (node_in.children == null and node_in.properties == null and node_in.ns == node_in.nsDef) return;
    var ctx: ReconcileCtx = .{ .mapper = mapper };
    defer ctx.old_to_new.deinit(allocator);
    reconcileModernSingleElementNode(&ctx, node_in);
    const base = node_in;
    var node: ?*c.xmlNode = node_in.children;
    while (node) |n| {
        if (n.type == c.XML_ELEMENT_NODE) reconcileModernSingleElementNode(&ctx, n);
        node = dom.nextInTreeOrder(n, base);
    }
}

// php_dom_in_scope_ns
pub const InScopeNs = struct {
    list: []?*c.xmlNs,
    origin_is_ns_compat: bool,
    raw: ?[*]?*c.xmlNs = null,

    pub fn deinit(self: *InScopeNs) void {
        if (self.origin_is_ns_compat) {
            allocator.free(self.list);
        } else if (self.raw) |r| {
            c.xmlFree.?(@ptrCast(r));
        }
    }
};

// php_dom_get_in_scope_ns: libxml takes nsDef bottom to top, left to right,
// skipping prefixes it has; modern nodes have their ns and xmlns attributes
pub fn getInScopeNs(mapper: *NsMapper, node: *const c.xmlNode, ignore_elements: bool) InScopeNs {
    var table: std.StringArrayHashMapUnmanaged(*c.xmlNs) = .empty;
    defer table.deinit(allocator);
    var cur: ?*const c.xmlNode = node;
    while (cur) |n| : (cur = n.parent) {
        if (n.type != c.XML_ELEMENT_NODE) continue;
        if (!ignore_elements) if (@as(?*c.xmlNs, n.ns)) |ns| if (ns.prefix != null) {
            const gop = table.getOrPut(allocator, span(ns.prefix)) catch @panic("out of memory");
            if (!gop.found_existing) gop.value_ptr.* = ns;
        };
        var attr: ?*c.xmlAttr = n.properties;
        while (attr) |a| : (attr = a.next) {
            const ans: *c.xmlNs = a.ns orelse continue;
            if (ans.prefix != null and isFastEx(ans, xmlns_token) and a.children != null and a.children.*.content != null) {
                const prefix = span(a.name);
                const ns = getNs(mapper, prefix, span(a.children.*.content)) orelse continue;
                const gop = table.getOrPut(allocator, prefix) catch @panic("out of memory");
                if (!gop.found_existing) gop.value_ptr.* = ns;
            }
        }
    }
    const list = allocator.alloc(?*c.xmlNs, table.count()) catch @panic("out of memory");
    for (table.values(), 0..) |ns, idx| list[idx] = ns;
    return .{ .list = list, .origin_is_ns_compat = true };
}

pub fn getInScopeNsLegacy(node: *const c.xmlNode) InScopeNs {
    const raw: ?[*]?*c.xmlNs = @ptrCast(c.xmlGetNsList(node.doc, node));
    var count: usize = 0;
    if (raw) |r| while (r[count] != null) : (count += 1) {};
    return .{ .list = if (raw) |r| r[0..count] else &.{}, .origin_is_ns_compat = false, .raw = raw };
}

// ---------------------------------------------------------------- c14n of modern trees

// what dom_relink_ns_decls changed, undone by dom_unlink_ns_decls: the nsDef
// entries minted per node, and the default namespaces swapped out
pub const NsLinks = struct {
    counts: std.AutoArrayHashMapUnmanaged(*c.xmlNode, usize) = .empty,
    swapped: std.AutoArrayHashMapUnmanaged(*c.xmlNode, *c.xmlNs) = .empty,

    pub fn deinit(self: *NsLinks) void {
        self.counts.deinit(allocator);
        self.swapped.deinit(allocator);
    }
};

fn allocNsDecl(links: *NsLinks, node: *c.xmlNode) ?*c.xmlNs {
    const ns: *c.xmlNs = @ptrCast(@alignCast(c.xmlMalloc.?(@sizeOf(c.xmlNs)) orelse return null));
    const gop = links.counts.getOrPut(allocator, node) catch @panic("out of memory");
    if (!gop.found_existing) gop.value_ptr.* = 0;
    gop.value_ptr.* += 1;
    ns.* = std.mem.zeroes(c.xmlNs);
    ns.type = c.XML_LOCAL_NAMESPACE;
    ns.next = node.nsDef;
    node.nsDef = ns;
    return ns;
}

fn addSyntheticNsDecl(links: *NsLinks, node: *c.xmlNode, src_ns: *c.xmlNs) void {
    const ns = allocNsDecl(links, node) orelse return;
    ns.href = c.xmlStrdup(src_ns.href);
    ns.prefix = if (src_ns.prefix != null) c.xmlStrdup(src_ns.prefix) else null;
}

fn addSyntheticNsDeclForAttr(links: *NsLinks, node: *c.xmlNode, src_ns: *c.xmlNs) void {
    var existing: ?*c.xmlNs = node.nsDef;
    while (existing) |e| : (existing = e.next) {
        if (c.xmlStrEqual(e.prefix, src_ns.prefix) != 0) return;
    }
    addSyntheticNsDecl(links, node, src_ns);
}

fn relinkNsDeclsElement(links: *NsLinks, node: *c.xmlNode) void {
    if (node.type != c.XML_ELEMENT_NODE) return;
    var attr: ?*c.xmlAttr = node.properties;
    while (attr) |a| : (attr = a.next) {
        if (isFast(@ptrCast(a), xmlns_token)) {
            const ns = allocNsDecl(links, node) orelse return;
            const v = libxml.attrValue(a);
            ns.href = if (v.free) v.value else c.xmlStrdup(v.value);
            ns.prefix = if (a.ns.*.prefix != null) c.xmlStrdup(a.name) else null;
            ns._private = a;
            if (a.prev) |p| p.*.next = a.next else node.properties = a.next;
            if (a.next) |n| n.*.prev = a.prev;
        }
    }
    // c14n looks the default namespace up itself, and libxml's lookup could
    // find this node's own
    if (@as(?*c.xmlNs, node.ns)) |ns| {
        if (ns.prefix == null) {
            links.swapped.put(allocator, node, ns) catch @panic("out of memory");
            node.ns = c.xmlSearchNs(node.doc, node, null);
        } else {
            addSyntheticNsDecl(links, node, ns);
        }
    }
    attr = node.properties;
    while (attr) |a| : (attr = a.next) {
        if (a.ns != null and !isFast(@ptrCast(a), xmlns_token)) addSyntheticNsDeclForAttr(links, node, a.ns);
    }
}

// dom_relink_ns_decls
pub fn relinkNsDecls(links: *NsLinks, root: *c.xmlNode) void {
    relinkNsDeclsElement(links, root);
    const base = root;
    var node: ?*c.xmlNode = base.children;
    while (node) |n| {
        relinkNsDeclsElement(links, n);
        node = dom.nextInTreeOrder(n, base);
    }
}

// dom_unlink_ns_decls
pub fn unlinkNsDecls(links: *NsLinks) void {
    for (links.swapped.keys(), links.swapped.values()) |node, ns| node.ns = ns;
    for (links.counts.keys(), links.counts.values()) |node, count| {
        var n = count;
        while (n > 0) : (n -= 1) {
            const ns: *c.xmlNs = node.nsDef;
            node.nsDef = ns.next;
            if (ns._private) |p| {
                const a: *c.xmlAttr = @ptrCast(@alignCast(p));
                if (a.prev) |prev| prev.*.next = a else node.properties = a;
                if (a.next) |next| next.*.prev = a;
            }
            c.xmlFreeNs(ns);
        }
    }
}
