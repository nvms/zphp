// php's ext/dom/html5_serializer.c: the HTML fragment serialization
// algorithm (https://html.spec.whatwg.org/multipage/parsing.html#serialising-html-fragments)

const std = @import("std");
const dom = @import("php_dom.zig");
const c = dom.c;
const nsc = @import("namespace_compat.zig");
const private_data_mod = @import("private_data.zig");

pub const Error = error{WriteFailed};

// dom_html5_serialize_context: write_string and write_string_len both
// become a slice write
pub const Context = struct {
    write: *const fn (*anyopaque, []const u8) Error!void,
    application_data: *anyopaque,
    private_data: ?*private_data_mod.PrivateData,

    fn str(self: *const Context, s: []const u8) Error!void {
        return self.write(self.application_data, s);
    }

    fn cstr(self: *const Context, s: [*c]const u8) Error!void {
        return self.write(self.application_data, if (s == null) "" else std.mem.span(@as([*:0]const u8, @ptrCast(s))));
    }
};

fn span(p: [*c]const u8) []const u8 {
    return if (p == null) "" else std.mem.span(@as([*:0]const u8, @ptrCast(p)));
}

fn serializeDoctype(ctx: *const Context, dtd: *const c.xmlDtd) Error!void {
    try ctx.str("<!DOCTYPE ");
    try ctx.cstr(dtd.name);
    try ctx.str(">");
}

fn serializeComment(ctx: *const Context, node: *const c.xmlNode) Error!void {
    try ctx.str("<!--");
    if (node.content != null) try ctx.cstr(node.content);
    try ctx.str("-->");
}

fn serializeProcessingInstruction(ctx: *const Context, node: *const c.xmlNode) Error!void {
    try ctx.str("<?");
    try ctx.cstr(node.name);
    try ctx.str(" ");
    if (node.content != null) try ctx.cstr(node.content);
    try ctx.str(">");
}

fn serializeEntityRef(ctx: *const Context, node: *const c.xmlNode) Error!void {
    try ctx.str("&");
    try ctx.cstr(node.name);
    try ctx.str(";");
}

// https://html.spec.whatwg.org/multipage/parsing.html#escapingString; the
// text is utf-8, so C2 A0 is a non-breaking space
fn escapeString(ctx: *const Context, content: []const u8, attribute_mode: bool) Error!void {
    var last: usize = 0;
    var idx: usize = 0;
    while (idx < content.len) : (idx += 1) {
        const ch = content[idx];
        const rep: ?[]const u8 = switch (ch) {
            '&' => "&amp;",
            0xC2 => blk: {
                if (idx + 1 < content.len and content[idx + 1] == 0xA0) {
                    try ctx.str(content[last..idx]);
                    try ctx.str("&nbsp;");
                    idx += 1;
                    last = idx + 1;
                }
                break :blk null;
            },
            '"' => if (attribute_mode) "&quot;" else null,
            '<' => if (attribute_mode) null else "&lt;",
            '>' => if (attribute_mode) null else "&gt;",
            else => null,
        };
        if (rep) |r| {
            try ctx.str(content[last..idx]);
            try ctx.str(r);
            last = idx + 1;
        }
    }
    try ctx.str(content[last..]);
}

fn localNameIs(node: *const c.xmlNode, comptime names: []const []const u8) bool {
    const name = span(node.name);
    inline for (names) |n| if (std.mem.eql(u8, name, n)) return true;
    return false;
}

fn serializeTextNode(ctx: *const Context, node: *const c.xmlNode) Error!void {
    if (node.content == null) return;
    if (@as(?*c.xmlNode, node.parent)) |parent| {
        // noscript is escaped: php runs no scripts, and a browser reading
        // the output errs on the safe side
        if (parent.type == c.XML_ELEMENT_NODE and nsc.isFast(parent, nsc.html_token) and
            localNameIs(parent, &.{ "style", "script", "xmp", "iframe", "noembed", "noframes", "plaintext" }))
        {
            return ctx.cstr(node.content);
        }
    }
    return escapeString(ctx, span(node.content), false);
}

fn serializeElementTagName(ctx: *const Context, node: *const c.xmlNode) Error!void {
    if (node.ns != null and node.ns.*.prefix != null and
        !(nsc.isFast(node, nsc.html_token) or nsc.isFast(node, nsc.mathml_token) or nsc.isFast(node, nsc.svg_token)))
    {
        try ctx.cstr(node.ns.*.prefix);
        try ctx.str(":");
    }
    try ctx.cstr(node.name);
}

fn serializeElementStart(ctx: *const Context, node: *const c.xmlNode) Error!void {
    try ctx.str("<");
    try serializeElementTagName(ctx, node);
    var attr_opt: ?*c.xmlAttr = node.properties;
    while (attr_opt) |attr| : (attr_opt = attr.next) {
        try ctx.str(" ");
        const an: *const c.xmlNode = @ptrCast(attr);
        if (attr.ns == null) {
            try ctx.cstr(attr.name);
        } else if (nsc.isFast(an, nsc.xml_token)) {
            try ctx.str("xml:");
            try ctx.cstr(attr.name);
        } else if (nsc.isFast(an, nsc.xmlns_token)) {
            if (std.mem.eql(u8, span(attr.name), "xmlns")) {
                try ctx.str("xmlns");
            } else {
                try ctx.str("xmlns:");
                try ctx.cstr(attr.name);
            }
        } else if (nsc.isFast(an, nsc.xlink_token)) {
            try ctx.str("xlink:");
            try ctx.cstr(attr.name);
        } else if (attr.ns.*.prefix == null) {
            try ctx.cstr(attr.name);
        } else {
            try ctx.cstr(attr.ns.*.prefix);
            try ctx.str(":");
            try ctx.cstr(attr.name);
        }
        try ctx.str("=\"");
        var child: ?*c.xmlNode = attr.children;
        while (child) |ch| : (child = ch.next) {
            if (ch.type == c.XML_TEXT_NODE) {
                if (ch.content != null) try escapeString(ctx, span(ch.content), true);
            } else if (ch.type == c.XML_ENTITY_REF_NODE) {
                try ctx.str("&");
                try escapeString(ctx, span(ch.name), true);
                try ctx.str(";");
            }
        }
        try ctx.str("\"");
    }
    try ctx.str(">");
}

// https://html.spec.whatwg.org/multipage/parsing.html#serializes-as-void
fn serializesAsVoid(node: *const c.xmlNode) bool {
    if (!nsc.isFast(node, nsc.html_token)) return false;
    return localNameIs(node, &.{ "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr", "basefont", "bgsound", "frame", "keygen", "param" });
}

fn serializeElementEnd(ctx: *const Context, node: *const c.xmlNode) Error!void {
    if (serializesAsVoid(node)) return;
    try ctx.str("</");
    try serializeElementTagName(ctx, node);
    try ctx.str(">");
}

// https://html.spec.whatwg.org/multipage/parsing.html#html-fragment-serialisation-algorithm
fn serializeNode(ctx: *const Context, start: ?*const c.xmlNode, bound: ?*const c.xmlNode) Error!void {
    var node_opt = start;
    while (node_opt) |node| {
        switch (node.type) {
            c.XML_DTD_NODE => try serializeDoctype(ctx, @ptrCast(node)),
            c.XML_CDATA_SECTION_NODE, c.XML_TEXT_NODE => try serializeTextNode(ctx, node),
            c.XML_PI_NODE => try serializeProcessingInstruction(ctx, node),
            c.XML_COMMENT_NODE => try serializeComment(ctx, node),
            c.XML_ELEMENT_NODE => {
                try serializeElementStart(ctx, node);
                var children: ?*const c.xmlNode = node.children;
                if (nsc.isFast(node, nsc.html_token) and c.xmlStrEqual(node.name, "template") != 0) {
                    children = if (ctx.private_data) |pd| private_data_mod.retrieveTemplatedContent(pd, node) else null;
                }
                if (children) |ch| {
                    if (!serializesAsVoid(node)) {
                        node_opt = ch;
                        continue;
                    }
                } else {
                    // no descent, so no closing tag on the way back up
                    try serializeElementEnd(ctx, node);
                }
            },
            c.XML_DOCUMENT_FRAG_NODE => if (node.children != null) {
                node_opt = node.children;
                continue;
            },
            // classic dom and xml only
            c.XML_ENTITY_REF_NODE => try serializeEntityRef(ctx, node),
            else => {},
        }
        if (node.next != null) {
            node_opt = node.next;
        } else {
            var up: *const c.xmlNode = node;
            while (true) {
                // a detached node's bound is null, which is where the walk ends
                const parent: ?*const c.xmlNode = up.parent;
                if (parent == bound) return;
                up = parent.?;
                if (up.type == c.XML_ELEMENT_NODE) try serializeElementEnd(ctx, up);
                if (up.next != null) break;
            }
            node_opt = up.next;
        }
    }
}

// dom_html5_serialize: the node's children, not the node
pub fn serialize(ctx: *const Context, node: *const c.xmlNode) Error!void {
    if (node.type != c.XML_ELEMENT_NODE and node.type != c.XML_DOCUMENT_FRAG_NODE and node.type != c.XML_DOCUMENT_NODE and node.type != c.XML_HTML_DOCUMENT_NODE) return;
    if (node.type == c.XML_ELEMENT_NODE and serializesAsVoid(node)) return;
    var children: ?*const c.xmlNode = if (ctx.private_data) |pd| private_data_mod.retrieveTemplatedContent(pd, node) else null;
    if (children == null) children = node.children;
    return serializeNode(ctx, children, node);
}

// dom_html5_serialize_outer: the "outer HTML"
pub fn serializeOuter(ctx: *const Context, node_in: *const c.xmlNode) Error!void {
    if (dom.isDocument(node_in) or node_in.type == c.XML_DOCUMENT_FRAG_NODE) {
        const first: *const c.xmlNode = node_in.children orelse return;
        return serializeNode(ctx, first, first.parent);
    }
    const node: *c.xmlNode = @constCast(node_in);
    const old_next = node.next;
    node.next = null;
    defer node.next = old_next;
    return serializeNode(ctx, node, node.parent);
}
