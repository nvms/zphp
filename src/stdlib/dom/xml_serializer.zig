// php's ext/dom/xml_serializer.c: the DOM Parsing spec's XML serialization
// algorithm (https://w3c.github.io/DOM-Parsing/#dfn-xml-serialization) with
// php's fixes for the spec issues it lists, which the modern api's saveXml
// and innerHTML/outerHTML of xml documents use

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const nsc = @import("namespace_compat.zig");
const private_data_mod = @import("private_data.zig");

const allocator = std.heap.c_allocator;

const Error = error{SerializeFailed};

fn try_(r: c_int) Error!void {
    if (r < 0) return error.SerializeFailed;
}

fn writeLit(out: *c.xmlOutputBuffer, comptime lit: []const u8) Error!void {
    try try_(c.xmlOutputBufferWrite(out, @intCast(lit.len), lit.ptr));
}

fn writeBytes(out: *c.xmlOutputBuffer, bytes: []const u8) Error!void {
    if (bytes.len == 0) return;
    try try_(c.xmlOutputBufferWrite(out, @intCast(bytes.len), bytes.ptr));
}

fn writeStr(out: *c.xmlOutputBuffer, s: [*c]const u8) Error!void {
    try try_(c.xmlOutputBufferWriteString(out, s));
}

fn cs(p: [*c]const u8) []const u8 {
    return if (p == null) "" else std.mem.span(@as([*:0]const u8, @ptrCast(p)));
}

fn eqlNullsAsEmpty(s1: [*c]const u8, s2: [*c]const u8) bool {
    if (s1 == s2) return true;
    return std.mem.eql(u8, cs(s1), cs(s2));
}

fn eqlNullsAsNulls(s1: [*c]const u8, s2: [*c]const u8) bool {
    if (s1 == s2) return true;
    if (s1 == null or s2 == null) return false;
    return std.mem.eql(u8, cs(s1), cs(s2));
}

// https://w3c.github.io/DOM-Parsing/#dfn-namespace-prefix-map: copied on
// write, as php shares it between an element and its children
const PrefixList = std.ArrayListUnmanaged([*:0]const u8);

const NsPrefixMapData = struct {
    refcount: u32 = 1,
    map: std.StringHashMapUnmanaged(PrefixList) = .empty,

    fn destroy(self: *NsPrefixMapData) void {
        var it = self.map.valueIterator();
        while (it.next()) |l| l.deinit(allocator);
        self.map.deinit(allocator);
        allocator.destroy(self);
    }
};

const NsPrefixMap = struct {
    data: *NsPrefixMapData,

    fn init() NsPrefixMap {
        const d = allocator.create(NsPrefixMapData) catch @panic("out of memory");
        d.* = .{};
        return .{ .data = d };
    }

    fn copy(src: *const NsPrefixMap) NsPrefixMap {
        src.data.refcount += 1;
        return .{ .data = src.data };
    }

    fn deinit(self: *NsPrefixMap) void {
        self.data.refcount -= 1;
        if (self.data.refcount == 0) self.data.destroy();
    }

    // https://w3c.github.io/DOM-Parsing/#dfn-add
    fn add(self: *NsPrefixMap, prefix: [*:0]const u8, ns_in: [*c]const u8) void {
        const ns = cs(ns_in);
        if (self.data.refcount > 1) {
            const d = allocator.create(NsPrefixMapData) catch @panic("out of memory");
            d.* = .{};
            var it = self.data.map.iterator();
            while (it.next()) |e| {
                d.map.put(allocator, e.key_ptr.*, e.value_ptr.clone(allocator) catch @panic("out of memory")) catch @panic("out of memory");
            }
            self.data.refcount -= 1;
            self.data = d;
        }
        const gop = self.data.map.getOrPut(allocator, ns) catch @panic("out of memory");
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        gop.value_ptr.append(allocator, prefix) catch @panic("out of memory");
    }

    fn candidates(self: *const NsPrefixMap, ns: []const u8) ?*const PrefixList {
        return self.data.map.getPtr(ns);
    }

    // https://w3c.github.io/DOM-Parsing/#dfn-found
    fn found(self: *const NsPrefixMap, prefix: [*c]const u8, ns: []const u8) bool {
        const list = self.candidates(ns) orelse return false;
        for (list.items) |p| if (eqlNullsAsEmpty(p, prefix)) return true;
        return false;
    }
};

// https://w3c.github.io/DOM-Parsing/#dfn-local-prefixes-map
const LocalPrefixMap = struct {
    map: std.StringHashMapUnmanaged([*c]const u8) = .empty,

    fn deinit(self: *LocalPrefixMap) void {
        self.map.deinit(allocator);
    }

    // zend_hash_str_add: the first value stays
    fn add(self: *LocalPrefixMap, prefix: []const u8, ns: [*c]const u8) void {
        const gop = self.map.getOrPut(allocator, prefix) catch @panic("out of memory");
        if (!gop.found_existing) gop.value_ptr.* = ns;
    }

    fn find(self: *const LocalPrefixMap, prefix: []const u8) ?[*c]const u8 {
        return self.map.get(prefix);
    }

    fn conflicts(self: *const LocalPrefixMap, prefix: []const u8, ns: [*c]const u8) bool {
        const result = self.find(prefix) orelse return false;
        return !eqlNullsAsEmpty(result, ns);
    }

    fn contains(self: *const LocalPrefixMap, prefix: []const u8) bool {
        return self.map.contains(prefix);
    }
};

const QNamePair = struct { prefix: [*c]const u8 = null, name: [*c]const u8 = null };

const Ctx = struct {
    ctxt: *c.xmlSaveCtxt,
    out: *c.xmlOutputBuffer,
    private_data: ?*private_data_mod.PrivateData,
    // the prefixes generating made, freed with the serialization
    generated: std.ArrayListUnmanaged([:0]u8) = .empty,
};

// the value getAttribute() would give, "" for none
fn attributeValue(attr: *const c.xmlAttr) [*c]const u8 {
    if (attr.children == null) return "";
    return if (attr.children.*.content != null) attr.children.*.content else "";
}

// https://w3c.github.io/DOM-Parsing/#dfn-recording-the-namespace-information
fn recordingTheNamespaceInformation(map: *NsPrefixMap, local: *LocalPrefixMap, element: *c.xmlNode) [*c]const u8 {
    var default_namespace_attr_value: [*c]const u8 = null;
    var attr: ?*c.xmlAttr = element.properties;
    while (attr) |a| : (attr = a.next) {
        if (!nsc.isFast(@ptrCast(a), nsc.xmlns_token)) continue;
        if (a.ns.*.prefix == null) {
            default_namespace_attr_value = attributeValue(a);
            continue;
        }
        const prefix_definition: [*:0]const u8 = @ptrCast(a.name);
        var namespace_definition: [*c]const u8 = attributeValue(a);
        if (std.mem.eql(u8, cs(namespace_definition), nsc.DOM_XML_NS_URI)) continue;
        if (map.found(prefix_definition, cs(namespace_definition))) continue;
        if (namespace_definition[0] == 0) namespace_definition = null;
        map.add(prefix_definition, namespace_definition);
        local.add(cs(prefix_definition), if (namespace_definition == null) "" else namespace_definition);
    }
    return default_namespace_attr_value;
}

// https://w3c.github.io/DOM-Parsing/#dfn-retrieving-a-preferred-prefix-string
fn retrieveAPreferredPrefixString(map: *NsPrefixMap, local: *LocalPrefixMap, preferred_prefix: [*c]const u8, ns_in: [*c]const u8) [*c]const u8 {
    const ns: [*c]const u8 = if (ns_in == null) "" else ns_in;
    const list = map.candidates(cs(ns)) orelse return null;
    var last_non_conflicting: [*c]const u8 = null;
    // reversed so the nearest declaration wins (DOM-Parsing issue 45)
    var idx = list.items.len;
    while (idx > 0) {
        idx -= 1;
        const prefix = list.items[idx];
        if (!local.conflicts(std.mem.span(prefix), ns)) {
            if (eqlNullsAsEmpty(preferred_prefix, prefix)) return prefix;
            if (last_non_conflicting == null) last_non_conflicting = prefix;
        }
    }
    return last_non_conflicting;
}

// https://w3c.github.io/DOM-Parsing/#dfn-generating-a-prefix
fn generateAPrefix(ctx: *Ctx, map: *NsPrefixMap, local: *LocalPrefixMap, new_namespace: [*c]const u8, prefix_index: *u32) [*:0]const u8 {
    var buf: [32]u8 = undefined;
    var generated: []const u8 = undefined;
    while (true) {
        generated = std.fmt.bufPrint(&buf, "ns{d}", .{prefix_index.*}) catch unreachable;
        prefix_index.* +%= 1;
        // DOM-Parsing issue 44
        if (!local.contains(generated)) break;
    }
    const owned = allocator.dupeSentinel(u8, generated, 0) catch @panic("out of memory");
    ctx.generated.append(allocator, owned) catch @panic("out of memory");
    map.add(owned.ptr, new_namespace);
    local.add(owned, new_namespace);
    return owned.ptr;
}

fn outputQName(out: *c.xmlOutputBuffer, q: *const QNamePair) Error!void {
    if (q.prefix != null) {
        try writeStr(out, q.prefix);
        try writeLit(out, ":");
    }
    try writeStr(out, q.name);
}

// shared by element text and attribute values
fn commonTextSerialization(out: *c.xmlOutputBuffer, content: [*c]const u8, attribute_mode: bool) Error!void {
    if (content == null) return;
    const s = cs(content);
    var last: usize = 0;
    for (s, 0..) |ch, idx| {
        const rep: ?[]const u8 = switch (ch) {
            '&' => "&amp;",
            '<' => "&lt;",
            '>' => "&gt;",
            '"' => if (attribute_mode) "&quot;" else null,
            // DOM-Parsing issue 59
            '\t' => if (attribute_mode) "&#9;" else null,
            '\n' => if (attribute_mode) "&#10;" else null,
            '\r' => if (attribute_mode) "&#13;" else null,
            else => null,
        };
        if (rep) |r| {
            try writeBytes(out, s[last..idx]);
            try writeBytes(out, r);
            last = idx + 1;
        }
    }
    try try_(c.xmlOutputBufferWrite(out, @intCast(s.len - last), s.ptr + last));
}

fn checkCharProduction(content: [*c]const u8) Error!void {
    var ptr = content;
    while (ptr[0] != 0) {
        var len: c_int = 4;
        const ch = c.xmlGetUTF8Char(ptr, &len);
        if (ch < 0 or !isCharQ(ch)) return error.SerializeFailed;
        ptr += @intCast(len);
    }
}

// xmlIsCharQ
fn isCharQ(ch: c_int) bool {
    if (ch < 0x100) return (ch >= 0x20) or ch == 0x9 or ch == 0xA or ch == 0xD;
    return (ch >= 0x100 and ch <= 0xd7ff) or (ch >= 0xe000 and ch <= 0xfffd) or (ch >= 0x10000 and ch <= 0x10ffff);
}

fn serializeTextNode(out: *c.xmlOutputBuffer, text: *c.xmlNode, require_well_formed: bool) Error!void {
    if (require_well_formed and text.content != null) try checkCharProduction(text.content);
    try commonTextSerialization(out, text.content, false);
}

fn attributeNamespace(attr: *const c.xmlAttr) [*c]const u8 {
    return if (attr.ns == null) null else attr.ns.*.href;
}

fn serializeAttributeNodeValue(out: *c.xmlOutputBuffer, attr: *c.xmlAttr) Error!void {
    try writeStr(out, attr.name);
    try writeLit(out, "=\"");
    var child: ?*c.xmlNode = attr.children;
    while (child) |ch| : (child = ch.next) {
        if (ch.type == c.XML_TEXT_NODE) {
            if (ch.content != null) try commonTextSerialization(out, ch.content, true);
        } else if (ch.type == c.XML_ENTITY_REF_NODE) {
            try writeLit(out, "&");
            try commonTextSerialization(out, ch.name, true);
            try writeLit(out, ";");
        }
    }
    try writeLit(out, "\"");
}

fn checkXmlnsAttributeRequirements(attr: *const c.xmlAttr, candidate_prefix: [*c]const u8) Error!void {
    const attr_value = cs(attributeValue(attr));
    if (std.mem.eql(u8, attr_value, nsc.DOM_XMLNS_NS_URI)) return error.SerializeFailed;
    // an "xmlns" attribute may be empty, a prefixed one may not
    if (attr_value.len == 0 and candidate_prefix != null) return error.SerializeFailed;
}

// DOM-Parsing issue 28: the spec says to do nothing
fn serializeAttributeNode(out: *c.xmlOutputBuffer, attr: *c.xmlNode) Error!void {
    if (attr.ns != null and attr.ns.*.prefix != null) {
        try writeStr(out, attr.ns.*.prefix);
        try writeLit(out, ":");
    }
    try serializeAttributeNodeValue(out, @ptrCast(attr));
}

fn serializeCommentNode(out: *c.xmlOutputBuffer, comment: *c.xmlNode, require_well_formed: bool) Error!void {
    if (require_well_formed) if (comment.content != null) {
        try checkCharProduction(comment.content);
        const s = cs(comment.content);
        if (std.mem.indexOf(u8, s, "--") != null) return error.SerializeFailed;
        if (s.len > 0 and s[s.len - 1] == '-') return error.SerializeFailed;
    };
    try writeLit(out, "<!--");
    if (comment.content != null) try writeStr(out, comment.content);
    try writeLit(out, "-->");
}

fn serializeProcessingInstruction(out: *c.xmlOutputBuffer, pi: *c.xmlNode, require_well_formed: bool) Error!void {
    if (require_well_formed) {
        const name = cs(pi.name);
        if (std.mem.indexOfScalar(u8, name, ':') != null or std.ascii.eqlIgnoreCase(name, "xml")) return error.SerializeFailed;
        if (pi.content != null) {
            try checkCharProduction(pi.content);
            if (std.mem.indexOf(u8, cs(pi.content), "?>") != null) return error.SerializeFailed;
        }
    }
    try writeLit(out, "<?");
    try writeStr(out, pi.name);
    try writeLit(out, " ");
    if (pi.content != null) try writeStr(out, pi.content);
    try writeLit(out, "?>");
}

// DOM-Parsing issue 38
fn serializeCdataSectionNode(out: *c.xmlOutputBuffer, cdata: *c.xmlNode) Error!void {
    try writeLit(out, "<![CDATA[");
    if (cdata.content != null) try writeStr(out, cdata.content);
    try writeLit(out, "]]>");
}

// https://w3c.github.io/DOM-Parsing/#dfn-xml-serialization-of-the-attributes
fn serializeAttributes(
    ctx: *Ctx,
    element: *c.xmlNode,
    map: *NsPrefixMap,
    local: *LocalPrefixMap,
    prefix_index: *u32,
    ignore_namespace_definition_attribute: bool,
    require_well_formed: bool,
) Error!void {
    const out = ctx.out;
    // a (namespace, localname) tuple as "ns\x00name"
    var localname_set: std.StringHashMapUnmanaged(void) = .empty;
    var keys: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (keys.items) |k| allocator.free(k);
        keys.deinit(allocator);
        localname_set.deinit(allocator);
    }
    var attr_opt: ?*c.xmlAttr = element.properties;
    while (attr_opt) |attr| : (attr_opt = attr.next) {
        if (require_well_formed) {
            const key = if (attr.ns == null or attr.ns.*.href == null)
                allocator.dupe(u8, cs(attr.name)) catch @panic("out of memory")
            else
                std.mem.concat(allocator, u8, &.{ cs(attr.ns.*.href), "\x00", cs(attr.name) }) catch @panic("out of memory");
            keys.append(allocator, key) catch @panic("out of memory");
            const gop = localname_set.getOrPut(allocator, key) catch @panic("out of memory");
            if (gop.found_existing) return error.SerializeFailed;
        }
        const attribute_namespace = attributeNamespace(attr);
        var candidate_prefix: [*c]const u8 = null;
        if (attribute_namespace != null) {
            candidate_prefix = retrieveAPreferredPrefixString(map, local, attr.ns.*.prefix, attribute_namespace);
            if (nsc.isFast(@ptrCast(attr), nsc.xmlns_token)) {
                const attr_value = attributeValue(attr);
                if (std.mem.eql(u8, cs(attr_value), nsc.DOM_XML_NS_URI)) continue;
                if (ignore_namespace_definition_attribute and attr.ns.*.prefix == null) {
                    // DOM-Parsing issue 47
                    if (!eqlNullsAsEmpty(if (element.ns == null) null else element.ns.*.href, attr_value)) continue;
                }
                if (attr.ns.*.prefix != null) {
                    const value = local.find(cs(attr.name));
                    if (value == null or !std.mem.eql(u8, cs(value.?), cs(attr_value))) {
                        if (map.found(attr.name, cs(attr_value))) continue;
                    }
                }
                if (attr.ns.*.prefix != null and std.mem.eql(u8, cs(attr.ns.*.prefix), "xmlns")) candidate_prefix = "xmlns";
                if (require_well_formed) try checkXmlnsAttributeRequirements(attr, candidate_prefix);
            } else if (candidate_prefix == null) {
                // DOM-Parsing issue 29
                if (attr.ns.*.prefix == null or local.contains(cs(attr.ns.*.prefix))) {
                    candidate_prefix = generateAPrefix(ctx, map, local, attribute_namespace, prefix_index);
                } else {
                    candidate_prefix = attr.ns.*.prefix;
                    map.add(@ptrCast(candidate_prefix), attribute_namespace);
                    local.add(cs(candidate_prefix), attribute_namespace);
                }
                try writeLit(out, " xmlns:");
                try writeStr(out, candidate_prefix);
                try writeLit(out, "=\"");
                try commonTextSerialization(out, attribute_namespace, true);
                try writeLit(out, "\"");
            }
        }
        try writeLit(out, " ");
        if (candidate_prefix != null) {
            try writeStr(out, candidate_prefix);
            try writeLit(out, ":");
        }
        if (require_well_formed) {
            if (c.xmlValidateNCName(attr.name, 0) != 0 or (std.mem.eql(u8, cs(attr.name), "xmlns") and attributeNamespace(attr) == null)) {
                return error.SerializeFailed;
            }
        }
        try serializeAttributeNodeValue(out, attr);
    }
}

// formatted only without text, entity references or cdata among the children
fn shouldFormatElement(element: *c.xmlNode) bool {
    var child: ?*c.xmlNode = element.children;
    while (child) |ch| : (child = ch.next) {
        if (ch.type == c.XML_TEXT_NODE or ch.type == c.XML_ENTITY_REF_NODE or ch.type == c.XML_CDATA_SECTION_NODE) return false;
    }
    return true;
}

fn outputIndents(out: *c.xmlOutputBuffer, indent: i32) Error!void {
    try writeLit(out, "\n");
    var i: i32 = 0;
    while (i < indent) : (i += 1) try writeLit(out, "  ");
}

const void_elements = [_][]const u8{ "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "input", "keygen", "link", "menuitem", "meta", "param", "source", "track", "wbr" };

// https://w3c.github.io/DOM-Parsing/#dfn-xml-serializing-an-element-node
fn serializeElementNode(
    ctx: *Ctx,
    namespace: [*c]const u8,
    namespace_prefix_map: *NsPrefixMap,
    element: *c.xmlNode,
    prefix_index: *u32,
    indent_in: i32,
    require_well_formed: bool,
) Error!void {
    var indent = indent_in;
    const out = ctx.out;
    if (require_well_formed and c.xmlValidateNCName(element.name, 0) != 0) return error.SerializeFailed;
    const should_format = indent >= 0 and element.children != null and shouldFormatElement(element);
    try writeLit(out, "<");
    var qualified_name: QNamePair = .{};
    var skip_end_tag = false;
    var ignore_namespace_definition_attribute = false;
    var map = NsPrefixMap.copy(namespace_prefix_map);
    defer map.deinit();
    var local: LocalPrefixMap = .{};
    defer local.deinit();
    const local_default_namespace = recordingTheNamespaceInformation(&map, &local, element);
    var inherited_ns = namespace;
    const ns: [*c]const u8 = if (element.ns == null) null else element.ns.*.href;
    if (eqlNullsAsNulls(inherited_ns, ns)) {
        if (local_default_namespace != null) ignore_namespace_definition_attribute = true;
        if (nsc.isFast(element, nsc.xml_token)) qualified_name.prefix = "xml";
        qualified_name.name = element.name;
        try outputQName(out, &qualified_name);
    } else {
        var prefix: [*c]const u8 = if (element.ns == null) null else element.ns.*.prefix;
        // DOM-Parsing issue 52
        var candidate_prefix: [*c]const u8 = undefined;
        if (prefix == null and eqlNullsAsEmpty(ns, local_default_namespace)) {
            candidate_prefix = null;
        } else {
            candidate_prefix = retrieveAPreferredPrefixString(&map, &local, prefix, ns);
        }
        if (prefix != null and std.mem.eql(u8, cs(prefix), "xmlns")) {
            if (require_well_formed) return error.SerializeFailed;
            candidate_prefix = prefix;
        }
        if (candidate_prefix != null) {
            qualified_name.prefix = candidate_prefix;
            qualified_name.name = element.name;
            if (local_default_namespace != null and !std.mem.eql(u8, cs(local_default_namespace), nsc.DOM_XML_NS_URI)) {
                inherited_ns = if (local_default_namespace[0] == 0) null else local_default_namespace;
            }
            try outputQName(out, &qualified_name);
        } else if (prefix != null) {
            if (local.contains(cs(prefix))) {
                prefix = generateAPrefix(ctx, &map, &local, ns, prefix_index);
            } else {
                // generating a prefix adds it to both maps already
                map.add(@ptrCast(prefix), ns);
                local.add(cs(prefix), ns);
            }
            qualified_name.prefix = prefix;
            qualified_name.name = element.name;
            try outputQName(out, &qualified_name);
            try writeLit(out, " xmlns:");
            try writeStr(out, prefix);
            try writeLit(out, "=\"");
            try commonTextSerialization(out, ns, true);
            try writeLit(out, "\"");
            if (local_default_namespace != null) {
                inherited_ns = if (local_default_namespace[0] == 0) null else local_default_namespace;
            }
        } else if (local_default_namespace == null or !eqlNullsAsEmpty(local_default_namespace, ns)) {
            // DOM-Parsing issue 47
            ignore_namespace_definition_attribute = true;
            qualified_name.name = element.name;
            inherited_ns = ns;
            try outputQName(out, &qualified_name);
            try writeLit(out, " xmlns=\"");
            try commonTextSerialization(out, ns, true);
            try writeLit(out, "\"");
        } else {
            qualified_name.name = element.name;
            inherited_ns = ns;
            try outputQName(out, &qualified_name);
        }
    }
    try serializeAttributes(ctx, element, &map, &local, prefix_index, ignore_namespace_definition_attribute, require_well_formed);
    if (element.children == null) {
        if (libxml.zphp_libxml_get_save_no_empty_tags() != 0) {
            // the <x></x> style
        } else if (nsc.isFast(element, nsc.html_token)) {
            const name = cs(element.name);
            for (void_elements) |v| if (std.mem.eql(u8, name, v)) {
                try writeLit(out, " /");
                skip_end_tag = true;
                break;
            };
        } else {
            try writeLit(out, "/");
            skip_end_tag = true;
        }
    }
    try writeLit(out, ">");
    if (skip_end_tag) return;
    if (should_format) indent += 1 else indent = -1;
    var child: ?*c.xmlNode = null;
    if (nsc.isFast(element, nsc.html_token) and c.xmlStrEqual(element.name, "template") != 0) {
        if (ctx.private_data) |pd| child = private_data_mod.retrieveTemplatedContent(pd, element);
    } else {
        child = element.children;
    }
    while (child) |ch| : (child = ch.next) {
        if (should_format) try outputIndents(out, indent);
        try serializationAlgorithm(ctx, &map, ch, inherited_ns, prefix_index, indent, require_well_formed);
    }
    if (should_format) {
        indent -= 1;
        try outputIndents(out, indent);
    }
    try writeLit(out, "</");
    try outputQName(out, &qualified_name);
    try writeLit(out, ">");
}

fn serializingADocumentFragmentNode(ctx: *Ctx, map: *NsPrefixMap, node: *c.xmlNode, namespace: [*c]const u8, prefix_index: *u32, indent: i32, require_well_formed: bool) Error!void {
    var child: ?*c.xmlNode = node.children;
    while (child) |ch| : (child = ch.next) try serializationAlgorithm(ctx, map, ch, namespace, prefix_index, indent, require_well_formed);
}

fn serializingADocumentNode(ctx: *Ctx, map: *NsPrefixMap, node: *c.xmlNode, namespace: [*c]const u8, prefix_index: *u32, indent: i32, require_well_formed: bool) Error!void {
    // DOM-Parsing issue 50: the xml declaration from a childless shallow
    // copy, since stream wrappers can reach the real document
    try try_(c.xmlOutputBufferFlush(ctx.out));
    var declaration_doc: c.xmlDoc = @as(*c.xmlDoc, @ptrCast(node)).*;
    declaration_doc.children = null;
    declaration_doc.last = null;
    try try_(@intCast(c.xmlSaveDoc(ctx.ctxt, &declaration_doc)));
    try try_(c.xmlSaveFlush(ctx.ctxt));
    var child: ?*c.xmlNode = node.children;
    while (child) |ch| : (child = ch.next) try serializationAlgorithm(ctx, map, ch, namespace, prefix_index, indent, require_well_formed);
}

// https://w3c.github.io/DOM-Parsing/#dfn-xml-serialization-algorithm
fn serializationAlgorithm(ctx: *Ctx, map: *NsPrefixMap, node: *c.xmlNode, namespace: [*c]const u8, prefix_index: *u32, indent: i32, require_well_formed: bool) Error!void {
    if (dom.stackOverflowed()) return error.SerializeFailed;
    switch (node.type) {
        c.XML_ELEMENT_NODE => return serializeElementNode(ctx, namespace, map, node, prefix_index, indent, require_well_formed),
        c.XML_DOCUMENT_FRAG_NODE => return serializingADocumentFragmentNode(ctx, map, node, namespace, prefix_index, indent, require_well_formed),
        c.XML_HTML_DOCUMENT_NODE, c.XML_DOCUMENT_NODE => return serializingADocumentNode(ctx, map, node, namespace, prefix_index, indent, require_well_formed),
        c.XML_TEXT_NODE => return serializeTextNode(ctx.out, node, require_well_formed),
        c.XML_COMMENT_NODE => return serializeCommentNode(ctx.out, node, require_well_formed),
        c.XML_PI_NODE => return serializeProcessingInstruction(ctx.out, node, require_well_formed),
        c.XML_CDATA_SECTION_NODE => return serializeCdataSectionNode(ctx.out, node),
        c.XML_ATTRIBUTE_NODE => return serializeAttributeNode(ctx.out, node),
        else => {
            try try_(c.xmlOutputBufferFlush(ctx.out));
            try try_(@intCast(c.xmlSaveTree(ctx.ctxt, node)));
            try try_(c.xmlSaveFlush(ctx.ctxt));
            if (node.type == c.XML_DTD_NODE) try writeLit(ctx.out, "\n");
        },
    }
}

// dom_xml_serialize: negative on failure
pub fn serialize(ctxt: *c.xmlSaveCtxt, out: *c.xmlOutputBuffer, node: *c.xmlNode, format: bool, require_well_formed: bool, private_data: ?*private_data_mod.PrivateData) c_int {
    var map = NsPrefixMap.init();
    defer map.deinit();
    map.add("xml", nsc.DOM_XML_NS_URI);
    var prefix_index: u32 = 1;
    var ctx: Ctx = .{ .ctxt = ctxt, .out = out, .private_data = private_data };
    defer {
        for (ctx.generated.items) |g| allocator.free(g);
        ctx.generated.deinit(allocator);
    }
    const indent: i32 = if (format) 0 else -1;
    serializationAlgorithm(&ctx, &map, node, null, &prefix_index, indent, require_well_formed) catch return -1;
    return 0;
}
