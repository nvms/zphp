// php's ext/dom/html5_parser.c: the bridge from lexbor's html5 tree to a
// libxml tree, and the parse error reporting the html document factories
// use

const std = @import("std");
const dom = @import("php_dom.zig");
const c = dom.c;
pub const lx = @import("c_lexbor");
const libxml = dom.libxml;
const nsc = @import("namespace_compat.zig");
const private_data_mod = @import("private_data.zig");

const allocator = std.heap.c_allocator;

pub const Status = enum { ok, cannot_init, fatal_parse, overflow, oom };

pub const TokenizerErrorReporter = *const fn (?*anyopaque, *lx.lxb_html_tokenizer_error_t, usize) void;
pub const TreeErrorReporter = *const fn (?*anyopaque, *lx.lxb_html_tree_error_t, usize, usize, usize) void;

// lexbor_libxml2_bridge_extracted_observations
pub const Observations = struct {
    has_explicit_html_tag: bool = false,
    has_explicit_head_tag: bool = false,
    has_explicit_body_tag: bool = false,
    quirks_mode: libxml.QuirksMode = .no_quirks,
};

// lexbor_libxml2_bridge_parse_context
pub const ParseContext = struct {
    tokenizer_error_reporter: ?TokenizerErrorReporter = null,
    tree_error_reporter: ?TreeErrorReporter = null,
    observations: Observations = .{},
    application_data: ?*anyopaque = null,

    pub fn setErrorCallbacks(self: *ParseContext, tokenizer: TokenizerErrorReporter, tree: TreeErrorReporter) void {
        self.tokenizer_error_reporter = tokenizer;
        self.tree_error_reporter = tree;
    }
};

const WorkListItem = struct {
    node: *lx.lxb_dom_node_t,
    current_active_namespace: usize,
    lxml_parent: *c.xmlNode,
    lxml_ns: ?*c.xmlNs,
    in_template: bool,
};

fn sanitizeLineNr(line: usize) c_ushort {
    return if (line > std.math.maxInt(c_ushort)) std.math.maxInt(c_ushort) else @intCast(line);
}

const LxmlNs = struct { token: *const nsc.MagicToken, href: []const u8 };

fn getLibxmlNamespaceHref(lexbor_namespace: usize) LxmlNs {
    if (lexbor_namespace == lx.LXB_NS_SVG) return .{ .token = nsc.svg_token, .href = nsc.DOM_SVG_NS_URI };
    if (lexbor_namespace == lx.LXB_NS_MATH) return .{ .token = nsc.mathml_token, .href = nsc.DOM_MATHML_NS_URI };
    return .{ .token = nsc.html_token, .href = nsc.DOM_XHTML_NS_URI };
}

// libxml reserves two pointer-sized words in a text node for short strings
const lxml_interned_strings_size = @sizeOf(?*anyopaque) * 2;

// lexbor_libxml2_bridge_new_text_node_fast: xmlSAX2TextNode's trick of
// storing short text in the node itself
fn newTextNodeFast(lxml_doc: *c.xmlDoc, data: [*c]const u8, data_length: usize, compact_text_nodes: bool) ?*c.xmlNode {
    if (compact_text_nodes and data_length < lxml_interned_strings_size) {
        const text: *c.xmlNode = @ptrCast(@alignCast(c.xmlMalloc.?(@sizeOf(c.xmlNode)) orelse return null));
        text.* = std.mem.zeroes(c.xmlNode);
        text.name = c.xmlStringText;
        text.type = c.XML_TEXT_NODE;
        text.doc = lxml_doc;
        text.content = @ptrCast(&text.properties);
        if (data != null) @memcpy(text.content[0..data_length], data[0..data_length]);
        return text;
    }
    return @as(?*c.xmlNode, c.xmlNewDocTextLen(lxml_doc, data, @intCast(data_length)));
}

fn element(node: *lx.lxb_dom_node_t) *lx.lxb_dom_element_t {
    return @ptrCast(node);
}

// lexbor_libxml2_bridge_convert
fn convert(
    start_node: ?*lx.lxb_dom_node_t,
    lxml_doc: *c.xmlDoc,
    root: *c.xmlNode,
    compact_text_nodes: bool,
    create_default_ns: bool,
    in_template_contents: bool,
    pd: *private_data_mod.PrivateData,
) Status {
    const mapper = &pd.ns_mapper;
    const html_ns = nsc.ensureHtmlNs(mapper);
    var xlink_ns: ?*c.xmlNs = null;
    var xml_ns: ?*c.xmlNs = null;
    var prefixed_xmlns_ns: ?*c.xmlNs = null;

    var work_list: std.ArrayListUnmanaged(WorkListItem) = .empty;
    defer work_list.deinit(allocator);
    work_list.ensureTotalCapacity(allocator, 128) catch return .oom;
    var n: ?*lx.lxb_dom_node_t = start_node;
    while (n) |nd| : (n = nd.prev) {
        work_list.append(allocator, .{ .node = nd, .current_active_namespace = lx.LXB_NS__UNDEF, .lxml_parent = root, .lxml_ns = null, .in_template = in_template_contents }) catch return .oom;
    }
    while (work_list.pop()) |item| {
        const node = item.node;
        const lxml_parent = item.lxml_parent;
        const in_template = item.in_template;
        // cdata, processing instructions and the historical types don't
        // come out of an html parser
        if (node.type == lx.LXB_DOM_NODE_TYPE_ELEMENT) {
            // html isn't namespace aware: a "prefix:name" is all local name
            const el = element(node);
            const name = lx.lxb_dom_element_qualified_name(el, null);
            const lxml_element: *c.xmlNode = c.xmlNewDocNode(lxml_doc, null, name, null) orelse return .oom;
            _ = c.xmlAddChild(lxml_parent, lxml_element);
            lxml_element.line = sanitizeLineNr(node.line);
            const entering_namespace = el.node.ns;
            var current_lxml_ns = item.lxml_ns;
            if (create_default_ns and entering_namespace != item.current_active_namespace) {
                if (entering_namespace == lx.LXB_NS_HTML) {
                    current_lxml_ns = html_ns;
                } else {
                    const ns = getLibxmlNamespaceHref(entering_namespace);
                    current_lxml_ns = nsc.getNs(mapper, null, ns.href);
                    if (current_lxml_ns) |cl| cl._private = @ptrCast(@constCast(ns.token));
                }
            }
            lxml_element.ns = current_lxml_ns;
            // a template's children go in a fragment of their own
            var lxml_child_parent: *c.xmlNode = lxml_element;
            var child_node: ?*lx.lxb_dom_node_t = el.node.last_child;
            var child_in_template = in_template;
            if (el.node.local_name == lx.LXB_TAG_TEMPLATE and el.node.ns == lx.LXB_NS_HTML) {
                child_in_template = true;
                if (create_default_ns) {
                    lxml_child_parent = @as(?*c.xmlNode, c.xmlNewDocFragment(lxml_doc)) orelse return .oom;
                    lxml_child_parent.parent = lxml_element;
                    private_data_mod.addElementNsHook(pd, lxml_element);
                    private_data_mod.addTemplatedContent(pd, lxml_element, lxml_child_parent);
                }
                const template: *lx.lxb_html_template_element_t = @ptrCast(@alignCast(&el.node));
                if (template.content != null) child_node = template.content.*.node.last_child;
            }
            while (child_node) |cn| : (child_node = cn.prev) {
                work_list.append(allocator, .{ .node = cn, .current_active_namespace = entering_namespace, .lxml_parent = lxml_child_parent, .lxml_ns = current_lxml_ns, .in_template = child_in_template }) catch return .oom;
            }
            var last_added_attr: ?*c.xmlAttr = null;
            var attr_opt: ?*lx.lxb_dom_attr_t = el.first_attr;
            while (attr_opt) |attr| : (attr_opt = attr.next) {
                var local_name_length: usize = 0;
                var value_length: usize = 0;
                var local_name: [*c]const u8 = lx.lxb_dom_attr_qualified_name(attr, &local_name_length);
                if (attr.node.prefix != 0) {
                    if (std.mem.indexOfScalar(u8, std.mem.span(@as([*:0]const u8, @ptrCast(local_name))), ':')) |pos| {
                        local_name += pos + 1;
                    }
                }
                const value = lx.lxb_dom_attr_value_noi(attr, &value_length);
                if (local_name_length >= std.math.maxInt(c_int) or value_length >= std.math.maxInt(c_int)) return .overflow;
                const lxml_attr: *c.xmlAttr = @ptrCast(@alignCast(c.xmlMalloc.?(@sizeOf(c.xmlAttr)) orelse return .oom));
                lxml_attr.* = std.mem.zeroes(c.xmlAttr);
                lxml_attr.type = c.XML_ATTRIBUTE_NODE;
                lxml_attr.parent = lxml_element;
                // php passes the qualified name's length; the name reads
                // the same up to its NUL
                lxml_attr.name = c.xmlDictLookup(lxml_doc.dict, local_name, @intCast(std.mem.len(@as([*:0]const u8, @ptrCast(local_name)))));
                lxml_attr.doc = lxml_doc;
                const lxml_text = newTextNodeFast(lxml_doc, value, value_length, true) orelse {
                    c.xmlFreeProp(lxml_attr);
                    return .oom;
                };
                lxml_attr.children = lxml_text;
                lxml_attr.last = lxml_text;
                lxml_text.parent = @ptrCast(lxml_attr);
                const local = std.mem.span(@as([*:0]const u8, @ptrCast(local_name)));
                if (attr.node.ns == lx.LXB_NS_XMLNS and (attr.node.prefix != 0 or std.mem.eql(u8, local, "xmlns"))) {
                    if (!std.mem.eql(u8, local, "xmlns")) {
                        if (prefixed_xmlns_ns == null) prefixed_xmlns_ns = nsc.getNs(mapper, "xmlns", nsc.DOM_XMLNS_NS_URI);
                        lxml_attr.ns = prefixed_xmlns_ns;
                    } else {
                        lxml_attr.ns = nsc.ensurePrefixlessXmlnsNs(mapper);
                    }
                    lxml_attr.ns.*._private = @ptrCast(@constCast(nsc.xmlns_token));
                } else if (attr.node.prefix != 0 and attr.node.ns == lx.LXB_NS_XLINK) {
                    if (xlink_ns == null) {
                        xlink_ns = nsc.getNs(mapper, "xlink", nsc.DOM_XLINK_NS_URI);
                        xlink_ns.?._private = @ptrCast(@constCast(nsc.xlink_token));
                    }
                    lxml_attr.ns = xlink_ns;
                } else if (attr.node.prefix != 0 and attr.node.ns == lx.LXB_NS_XML) {
                    if (xml_ns == null) {
                        xml_ns = nsc.getNs(mapper, "xml", nsc.DOM_XML_NS_URI);
                        xml_ns.?._private = @ptrCast(@constCast(nsc.xml_token));
                    }
                    lxml_attr.ns = xml_ns;
                }
                if (last_added_attr) |l| {
                    l.next = lxml_attr;
                    lxml_attr.prev = l;
                } else {
                    lxml_element.properties = lxml_attr;
                }
                last_added_attr = lxml_attr;
                if (local_name_length == 2 and local_name[0] == 'i' and local_name[1] == 'd' and lxml_attr.ns == null) {
                    // an existing id still marks this one as an id
                    if (in_template or c.xmlAddID(null, lxml_doc, value, lxml_attr) == 0) lxml_attr.atype = c.XML_ATTRIBUTE_ID;
                }
            }
        } else if (node.type == lx.LXB_DOM_NODE_TYPE_TEXT) {
            const text: *lx.lxb_dom_text_t = @ptrCast(@alignCast(node));
            const data = text.char_data.data.data;
            const data_length = text.char_data.data.length;
            if (data_length >= std.math.maxInt(c_int)) return .overflow;
            const lxml_text: *c.xmlNode = newTextNodeFast(lxml_doc, data, data_length, compact_text_nodes) orelse return .oom;
            _ = c.xmlAddChild(lxml_parent, lxml_text);
            if (node.line >= std.math.maxInt(c_ushort)) {
                lxml_text.line = std.math.maxInt(c_ushort);
                lxml_text.psvi = @ptrFromInt(node.line);
            } else {
                lxml_text.line = @intCast(node.line);
            }
        } else if (node.type == lx.LXB_DOM_NODE_TYPE_DOCUMENT_TYPE) {
            const doctype: *lx.lxb_dom_document_type_t = @ptrCast(@alignCast(node));
            const name = lx.lxb_dom_document_type_name_noi(doctype, null);
            var public_id_len: usize = 0;
            var system_id_len: usize = 0;
            const public_id = lx.lxb_dom_document_type_public_id_noi(doctype, &public_id_len);
            const system_id = lx.lxb_dom_document_type_system_id_noi(doctype, &system_id_len);
            _ = c.xmlCreateIntSubset(lxml_doc, name, if (public_id_len != 0) public_id else null, if (system_id_len != 0) system_id else null) orelse return .oom;
        } else if (node.type == lx.LXB_DOM_NODE_TYPE_COMMENT) {
            const comment: *lx.lxb_dom_comment_t = @ptrCast(@alignCast(node));
            const lxml_comment: *c.xmlNode = c.xmlNewDocComment(lxml_doc, comment.char_data.data.data) orelse return .oom;
            _ = c.xmlAddChild(lxml_parent, lxml_comment);
            lxml_comment.line = sanitizeLineNr(node.line);
        }
    }
    return .ok;
}

// lexbor_libxml2_bridge_convert_document
pub fn convertDocument(document: *lx.lxb_html_document_t, compact_text_nodes: bool, create_default_ns: bool, pd: *private_data_mod.PrivateData) struct { status: Status, doc: ?*c.xmlDoc } {
    const lxml_doc = dom.createHtmlDoc() orelse return .{ .status = .oom, .doc = null };
    const doc_node: *lx.lxb_dom_node_t = @ptrCast(document);
    const status = convert(doc_node.last_child, lxml_doc, @ptrCast(lxml_doc), compact_text_nodes, create_default_ns, false, pd);
    if (status != .ok) {
        private_data_mod.removeTemplatedContentInSubtree(pd, @ptrCast(lxml_doc));
        c.xmlFreeDoc(lxml_doc);
        return .{ .status = status, .doc = null };
    }
    return .{ .status = .ok, .doc = lxml_doc };
}

// lexbor_libxml2_bridge_convert_fragment
pub fn convertFragment(start_node: ?*lx.lxb_dom_node_t, lxml_doc: *c.xmlDoc, compact_text_nodes: bool, create_default_ns: bool, in_template_contents: bool, pd: *private_data_mod.PrivateData) struct { status: Status, fragment: ?*c.xmlNode } {
    const fragment: *c.xmlNode = c.xmlNewDocFragment(lxml_doc) orelse return .{ .status = .oom, .fragment = null };
    const status = convert(start_node, lxml_doc, fragment, compact_text_nodes, create_default_ns, in_template_contents, pd);
    if (status != .ok) {
        private_data_mod.removeTemplatedContentInSubtree(pd, fragment);
        c.xmlFreeNode(fragment);
        return .{ .status = status, .fragment = null };
    }
    return .{ .status = .ok, .fragment = fragment };
}

// lexbor_libxml2_bridge_report_errors
pub fn reportErrors(ctx: *const ParseContext, parser: *lx.lxb_html_parser_t, input_html: [*c]const u8, chunk_offset: usize, error_index_offset_tokenizer: *usize, error_index_offset_tree: *usize) void {
    var parse_errors = lx.lxb_html_parser_tokenizer_noi(parser).*.parse_errors;
    var index = error_index_offset_tokenizer.*;
    while (lx.lexbor_array_obj_get_noi(parse_errors, index)) |err| : (index += 1) {
        const token_error: *lx.lxb_html_tokenizer_error_t = @ptrCast(@alignCast(err));
        if (ctx.tokenizer_error_reporter) |r| r(ctx.application_data, token_error, @intFromPtr(token_error.pos) -% @intFromPtr(input_html) +% chunk_offset);
    }
    error_index_offset_tokenizer.* = index;
    parse_errors = lx.lxb_html_parser_tree_noi(parser).*.parse_errors;
    index = error_index_offset_tree.*;
    while (lx.lexbor_array_obj_get_noi(parse_errors, index)) |err| : (index += 1) {
        const tree_error: *lx.lxb_html_tree_error_t = @ptrCast(@alignCast(err));
        if (ctx.tree_error_reporter) |r| r(ctx.application_data, tree_error, tree_error.line + 1, tree_error.column + 1, tree_error.length);
    }
    error_index_offset_tree.* = index;
}

fn translateQuirksMode(mode: lx.lxb_dom_document_cmode_t) libxml.QuirksMode {
    return switch (mode) {
        lx.LXB_DOM_DOCUMENT_CMODE_LIMITED_QUIRKS => .limited_quirks,
        lx.LXB_DOM_DOCUMENT_CMODE_QUIRKS => .quirks,
        else => .no_quirks,
    };
}

// lexbor_libxml2_bridge_copy_observations
pub fn copyObservations(tree: *lx.lxb_html_tree_t, observations: *Observations) void {
    observations.has_explicit_html_tag = tree.has_explicit_html_tag;
    observations.has_explicit_head_tag = tree.has_explicit_head_tag;
    observations.has_explicit_body_tag = tree.has_explicit_body_tag;
    const doc: *lx.lxb_dom_document_t = @ptrCast(tree.document);
    observations.quirks_mode = translateQuirksMode(doc.compat_mode);
}
