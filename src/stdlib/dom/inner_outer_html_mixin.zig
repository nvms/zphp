// php's ext/dom/inner_outer_html_mixin.c: innerHTML and outerHTML of the
// modern Element, and the html and xml fragment parsing algorithms
// insertAdjacentHTML uses too

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const lx = @import("c_lexbor");
const nsc = @import("namespace_compat.zig");
const private_data_mod = @import("private_data.zig");
const html5_parser = @import("html5_parser.zig");
const html5_serializer = @import("html5_serializer.zig");
const xml_serializer = @import("xml_serializer.zig");
const xml_document = @import("xml_document.zig");
const tree = @import("parentnode/tree.zig");
const node_mod = @import("node.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

const allocator = std.heap.c_allocator;

fn writeList(data: *anyopaque, buf: []const u8) html5_serializer.Error!void {
    const list: *std.ArrayListUnmanaged(u8) = @ptrCast(@alignCast(data));
    list.appendSlice(allocator, buf) catch return error.WriteFailed;
}

// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#fragment-serializing-algorithm-steps
fn htmlFragmentSerialize(ctx: *NativeContext, obj: *DomObject, node: *c.xmlNode) RuntimeError!?[]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    if (node.doc.*.type == c.XML_HTML_DOCUMENT_NODE) {
        const sctx: html5_serializer.Context = .{ .write = writeList, .application_data = &out, .private_data = private_data_mod.getPrivateData(obj) };
        html5_serializer.serialize(&sctx, node) catch {};
        return try out.toOwnedSlice(allocator);
    }
    // an xml document: an xml serialization, required to be well-formed
    var status: c_int = -1;
    if (c.xmlSaveToIO(libxml.writeSmartStr, null, &out, "UTF-8", c.XML_SAVE_AS_XML)) |ctxt| {
        const handler = c.xmlFindCharEncodingHandler("UTF-8");
        if (c.xmlOutputBufferCreateIO(libxml.writeSmartStr, null, &out, handler)) |buf| {
            const pd = private_data_mod.getPrivateData(obj);
            var child: ?*c.xmlNode = node.children;
            status = 0;
            while (child) |ch| : (child = ch.next) {
                if (status != 0) break;
                status = xml_serializer.serialize(ctxt, buf, ch, false, true, pd);
            }
            status |= c.xmlOutputBufferFlush(buf);
            status |= c.xmlOutputBufferClose(buf);
        }
        status |= c.xmlSaveClose(ctxt);
        _ = c.xmlCharEncCloseFunc(handler);
    }
    try dom.takeStackOverflow(ctx, dom.normalize_overflow_msg);
    if (status < 0) {
        out.deinit(allocator);
        if (ctx.vm.pending_exception == null) try dom.throwErrorMsg(ctx, .syntax, "The resulting XML serialization is not well-formed", true);
        return error.RuntimeError;
    }
    return try out.toOwnedSlice(allocator);
}

// https://w3c.github.io/DOM-Parsing/#the-innerhtml-mixin
pub fn innerHtmlRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const node = try dom.propNode(ctx, i);
    const s = (try htmlFragmentSerialize(ctx, i, node)).?;
    defer allocator.free(s);
    return dom.ownedString(ctx, s);
}

fn htmlFragmentLexborParse(document: *lx.lxb_html_document_t, el: *lx.lxb_dom_element_t, input: []const u8) ?*lx.lxb_dom_node_t {
    if (lx.lxb_html_document_parse_fragment_chunk_begin(document, el) != lx.LXB_STATUS_OK) return null;
    var decode = std.mem.zeroes(lx.lxb_encoding_decode_t);
    _ = lx.lxb_encoding_decode_init_single_noi(&decode, lx.lxb_encoding_data(lx.LXB_ENCODING_UTF_8));
    // invalid utf-8 becomes replacement characters
    var buf_ref: [*c]const u8 = input.ptr;
    const buf_end: [*c]const u8 = input.ptr + input.len;
    var last_output: [*c]const u8 = buf_ref;
    while (@intFromPtr(buf_ref) < @intFromPtr(buf_end)) {
        if (decode.u.utf_8.need == 0 and buf_ref[0] < 0x80) {
            buf_ref += 1;
            continue;
        }
        const backup = buf_ref;
        const codepoint = lx.lxb_encoding_decode_utf_8_single(&decode, &buf_ref, buf_end);
        if (codepoint > lx.LXB_ENCODING_MAX_CODEPOINT) {
            if (lx.lxb_html_document_parse_fragment_chunk(document, last_output, @intFromPtr(backup) - @intFromPtr(last_output)) != lx.LXB_STATUS_OK) return null;
            if (lx.lxb_html_document_parse_fragment_chunk(document, "\xEF\xBF\xBD", 3) != lx.LXB_STATUS_OK) return null;
            last_output = buf_ref;
        }
    }
    if (buf_ref != last_output) {
        if (lx.lxb_html_document_parse_fragment_chunk(document, last_output, @intFromPtr(buf_ref) - @intFromPtr(last_output)) != lx.LXB_STATUS_OK) return null;
    }
    return @as(?*lx.lxb_dom_node_t, lx.lxb_html_document_parse_fragment_chunk_end(document));
}

fn translateQuirksMode(mode: libxml.QuirksMode) lx.lxb_dom_document_cmode_t {
    return switch (mode) {
        .no_quirks => lx.LXB_DOM_DOCUMENT_CMODE_NO_QUIRKS,
        .limited_quirks => lx.LXB_DOM_DOCUMENT_CMODE_LIMITED_QUIRKS,
        .quirks => lx.LXB_DOM_DOCUMENT_CMODE_QUIRKS,
    };
}

// https://html.spec.whatwg.org/#html-fragment-parsing-algorithm: lexbor
// runs it; this adapts the context element
fn htmlFragmentParsingAlgorithm(ctx: *NativeContext, obj: *DomObject, context_node: *c.xmlNode, input: []const u8, quirks_mode: libxml.QuirksMode, is_template: bool) RuntimeError!?*c.xmlNode {
    const document: *lx.lxb_html_document_t = @as(?*lx.lxb_html_document_t, lx.lxb_html_document_create()) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    defer _ = lx.lxb_html_document_destroy(document);
    document.*.dom_document.compat_mode = translateQuirksMode(quirks_mode);
    const el: *lx.lxb_dom_element_t = @as(?*lx.lxb_dom_element_t, lx.lxb_dom_element_interface_create(&document.*.dom_document)) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const tag_data = lx.lxb_tag_data_by_name(document.*.dom_document.tags, context_node.name, @intCast(c.xmlStrlen(context_node.name)));
    el.node.local_name = if (tag_data == null) lx.LXB_TAG__UNDEF else tag_data.*.tag_id;
    var ns_uri: [*c]const u8 = "";
    if (context_node.ns != null and context_node.ns.*.href != null) ns_uri = context_node.ns.*.href;
    const ns_data = lx.lxb_ns_data_by_link(document.*.dom_document.ns, ns_uri, @intCast(c.xmlStrlen(ns_uri)));
    el.node.ns = if (ns_data == null) lx.LXB_NS__UNDEF else ns_data.*.ns_id;
    const node: *lx.lxb_dom_node_t = htmlFragmentLexborParse(document, el, input) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const converted = html5_parser.convertFragment(node.last_child, context_node.doc, true, true, is_template, private_data_mod.getPrivateData(obj));
    if (converted.status != .ok) {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    }
    return converted.fragment;
}

fn chunk(parser: *c.xmlParserCtxt, s: []const u8, terminate: bool) void {
    _ = c.xmlParseChunk(parser, s.ptr, @intCast(s.len), @intFromBool(terminate));
}

fn xmlParserTagName(context_node: *const c.xmlNode, parser: *c.xmlParserCtxt) void {
    if (context_node.ns != null and context_node.ns.*.prefix != null) {
        chunk(parser, span(context_node.ns.*.prefix), false);
        chunk(parser, ":", false);
    }
    chunk(parser, span(context_node.name), false);
}

fn xmlFragmentParsingAlgorithmParse(mapper: *nsc.NsMapper, context_node: *const c.xmlNode, input: []const u8, parser: *c.xmlParserCtxt) void {
    chunk(parser, "<", false);
    xmlParserTagName(context_node, parser);
    // every namespace in scope, the default one too
    var in_scope = nsc.getInScopeNs(mapper, context_node, true);
    defer in_scope.deinit();
    for (in_scope.list) |ns_opt| {
        const ns = ns_opt.?;
        chunk(parser, " xmlns:", false);
        chunk(parser, span(ns.prefix), false);
        chunk(parser, "=\"", false);
        chunk(parser, span(ns.href), false);
        chunk(parser, "\"", false);
    }
    if (node_mod.locateANamespace(context_node, null)) |default_ns| {
        chunk(parser, " xmlns=\"", false);
        chunk(parser, span(default_ns), false);
        chunk(parser, "\"", false);
    }
    chunk(parser, ">", false);
    chunk(parser, input, false);
    chunk(parser, "</", false);
    xmlParserTagName(context_node, parser);
    chunk(parser, ">", true);
}

fn notWellFormed(ctx: *NativeContext) RuntimeError!?*c.xmlNode {
    try dom.throwErrorMsg(ctx, .syntax, "XML fragment is not well-formed", true);
    return error.RuntimeError;
}

// https://html.spec.whatwg.org/#xml-fragment-parsing-algorithm
fn xmlFragmentParsingAlgorithm(ctx: *NativeContext, obj: *DomObject, context_node: *c.xmlNode, input: []const u8) RuntimeError!?*c.xmlNode {
    const parser: *c.xmlParserCtxt = c.xmlCreatePushParserCtxt(null, null, null, 0, null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    // the document's dictionary: no rewrite of the tree, and around an old
    // xmlSetTreeDoc bug
    c.xmlDictFree(parser.*.dict);
    const doc = context_node.doc.?;
    if (doc.*.dict == null) {
        doc.*.dict = c.xmlDictCreate();
        _ = c.xmlDictSetLimit(doc.*.dict, c.XML_MAX_DICTIONARY_LIMIT);
    }
    parser.*.dict = doc.*.dict;
    var opts: c_int = c.XML_PARSE_IGNORE_ENC | c.XML_PARSE_NOERROR | c.XML_PARSE_NOWARNING;
    if (c.LIBXML_VERSION >= 21300) {
        if (comptime @hasDecl(c, "XML_PARSE_NO_XXE")) opts |= c.XML_PARSE_NO_XXE;
        _ = c.xmlCtxtSetOptions(parser, opts);
    } else {
        libxml.sanitizeParseCtxtOptions(parser);
        _ = c.xmlCtxtUseOptions(parser, opts);
    }
    _ = c.xmlSwitchToEncoding(parser, c.xmlFindCharEncodingHandler("UTF-8"));
    const mapper = nsc.getNsMapper(obj);
    xmlFragmentParsingAlgorithmParse(mapper, context_node, input, parser);
    if (parser.*.wellFormed == 0 or parser.*.nsWellFormed == 0) {
        parser.*.dict = null;
        c.xmlFreeDoc(parser.*.myDoc);
        c.xmlFreeParserCtxt(parser);
        return notWellFormed(ctx);
    }
    const result_doc: ?*c.xmlDoc = parser.*.myDoc;
    c.xmlFreeParserCtxt(parser);
    const rdoc = result_doc orelse return null;
    rdoc.dict = null;
    const document_element: ?*c.xmlNode = rdoc.children;
    if (document_element == null or document_element.?.next != null) {
        c.xmlFreeDoc(rdoc);
        return notWellFormed(ctx);
    }
    const de = document_element.?;
    const fragment = c.xmlNewDocFragment(doc);
    if (fragment) |f| {
        const child = de.children;
        // xmlAddChildList sets the document only on the top of the subtree
        _ = c.xmlSetTreeDoc(de, doc);
        _ = c.xmlAddChildList(f, child);
        xml_document.markNamespacesAsAttributesToo(mapper, rdoc);
        de.children = null;
        de.last = null;
    }
    c.xmlFreeDoc(rdoc);
    return fragment;
}

fn parseFragmentEx(ctx: *NativeContext, obj: *DomObject, context_node: *c.xmlNode, input: []const u8, is_template: bool) RuntimeError!?*c.xmlNode {
    if (context_node.doc.*.type == c.XML_DOCUMENT_NODE) return xmlFragmentParsingAlgorithm(ctx, obj, context_node, input);
    return htmlFragmentParsingAlgorithm(ctx, obj, context_node, input, obj.nobj.document.?.quirks_mode, is_template);
}

// dom_parse_fragment: https://w3c.github.io/DOM-Parsing/#dfn-fragment-parsing-algorithm
pub fn parseFragment(ctx: *NativeContext, obj: *DomObject, context_node: *c.xmlNode, input: []const u8) RuntimeError!?*c.xmlNode {
    return parseFragmentEx(ctx, obj, context_node, input, false);
}

pub fn innerHtmlWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    var context_node = try dom.propNode(ctx, i);
    const input: []const u8 = if (newval == .string) newval.string.bytes() else "";
    const is_template = nsc.isFast(context_node, nsc.html_token) and c.xmlStrEqual(context_node.name, "template") != 0;
    const fragment = try parseFragmentEx(ctx, i, context_node, input, is_template) orelse return error.RuntimeError;
    if (is_template) {
        context_node = private_data_mod.ensureTemplatedContent(private_data_mod.getPrivateData(i), context_node) orelse {
            c.xmlFreeNode(fragment);
            return error.RuntimeError;
        };
    }
    libxml.invalidateNodeListCache(i.nobj.document);
    dom.removeAllChildren(context_node);
    _ = try tree.preInsert(ctx, i.nobj.document, fragment, context_node, null);
}

// https://html.spec.whatwg.org/multipage/dynamic-markup-insertion.html#the-outerhtml-property
pub fn outerHtmlRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const this = try dom.propNode(ctx, i);
    // a fictional node whose only child is this
    var element = std.mem.zeroes(c.xmlNode);
    element.type = c.XML_DOCUMENT_FRAG_NODE;
    element.children = this;
    element.last = this;
    element.doc = this.doc;
    const old_parent = this.parent;
    const old_next = this.next;
    this.parent = &element;
    this.next = null;
    const s = htmlFragmentSerialize(ctx, i, &element) catch |err| {
        this.parent = old_parent;
        this.next = old_next;
        return err;
    };
    this.parent = old_parent;
    this.next = old_next;
    defer allocator.free(s.?);
    return dom.ownedString(ctx, s.?);
}

pub fn outerHtmlWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const this = try dom.propNode(ctx, i);
    const input: []const u8 = if (newval == .string) newval.string.bytes() else "";
    var parent: *c.xmlNode = this.parent orelse return;
    var created_parent = false;
    if (dom.isDocument(parent)) {
        try dom.throwError(ctx, .invalid_modification, true);
        return error.RuntimeError;
    }
    if (parent.type == c.XML_DOCUMENT_FRAG_NODE) {
        const html_ns = nsc.ensureHtmlNs(nsc.getNsMapper(i));
        parent = @as(?*c.xmlNode, c.xmlNewDocNode(parent.doc, html_ns, "body", null)) orelse {
            try dom.throwError(ctx, .invalid_state, true);
            return error.RuntimeError;
        };
        created_parent = true;
    }
    defer if (created_parent) c.xmlFreeNode(parent);
    const fragment = (parseFragment(ctx, i, parent, input) catch |err| return err) orelse return error.RuntimeError;
    libxml.invalidateNodeListCache(i.nobj.document);
    if (!try tree.preInsert(ctx, i.nobj.document, fragment, this.parent, this)) {
        c.xmlFreeNode(fragment);
        return error.RuntimeError;
    }
    c.xmlUnlinkNode(this);
}
