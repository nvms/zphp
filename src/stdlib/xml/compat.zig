// php's ext/xml/compat.c: the expat api php builds its xml parser with,
// implemented on libxml's push parser and sax2 callbacks (LIBXML_EXPAT_COMPAT)

const std = @import("std");
const libxml = @import("../libxml/libxml.zig");
const c = libxml.c;

const allocator = std.heap.c_allocator;

pub const XML_Char = u8;
pub const Str = [*c]const XML_Char;

pub const StartElementHandler = *const fn (?*anyopaque, Str, [*c]const Str) void;
pub const EndElementHandler = *const fn (?*anyopaque, Str) void;
pub const CharacterDataHandler = *const fn (?*anyopaque, Str, c_int) void;
pub const ProcessingInstructionHandler = *const fn (?*anyopaque, Str, Str) void;
pub const DefaultHandler = *const fn (?*anyopaque, Str, c_int) void;
pub const UnparsedEntityDeclHandler = *const fn (?*anyopaque, Str, Str, Str, Str, Str) void;
pub const NotationDeclHandler = *const fn (?*anyopaque, Str, Str, Str, Str) void;
pub const ExternalEntityRefHandler = *const fn (*Parser, Str, Str, Str, Str) c_int;
pub const StartNamespaceDeclHandler = *const fn (?*anyopaque, Str, Str) void;
pub const EndNamespaceDeclHandler = *const fn (?*anyopaque, Str) void;

// struct XML_Parser_Struct
pub const Parser = struct {
    use_namespace: bool = false,
    ns_separator: ?[:0]u8 = null,
    user: ?*anyopaque = null,
    parser: *c.xmlParserCtxt,
    h_start_element: ?StartElementHandler = null,
    h_end_element: ?EndElementHandler = null,
    h_cdata: ?CharacterDataHandler = null,
    h_pi: ?ProcessingInstructionHandler = null,
    h_comment: ?*const fn (?*anyopaque, Str) void = null,
    h_default: ?DefaultHandler = null,
    h_unparsed_entity_decl: ?UnparsedEntityDeclHandler = null,
    h_notation_decl: ?NotationDeclHandler = null,
    h_external_entity_ref: ?ExternalEntityRefHandler = null,
    h_start_ns: ?StartNamespaceDeclHandler = null,
    h_end_ns: ?EndNamespaceDeclHandler = null,
};

// enum XML_Error
pub const XML_ERROR_NONE = 0;
pub const XML_ERROR_EXTERNAL_ENTITY_HANDLING = 21;

pub const error_constants = [_]struct { []const u8, i64 }{
    .{ "XML_ERROR_NONE", 0 },
    .{ "XML_ERROR_NO_MEMORY", 1 },
    .{ "XML_ERROR_SYNTAX", 2 },
    .{ "XML_ERROR_NO_ELEMENTS", 3 },
    .{ "XML_ERROR_INVALID_TOKEN", 4 },
    .{ "XML_ERROR_UNCLOSED_TOKEN", 5 },
    .{ "XML_ERROR_PARTIAL_CHAR", 6 },
    .{ "XML_ERROR_TAG_MISMATCH", 7 },
    .{ "XML_ERROR_DUPLICATE_ATTRIBUTE", 8 },
    .{ "XML_ERROR_JUNK_AFTER_DOC_ELEMENT", 9 },
    .{ "XML_ERROR_PARAM_ENTITY_REF", 10 },
    .{ "XML_ERROR_UNDEFINED_ENTITY", 11 },
    .{ "XML_ERROR_RECURSIVE_ENTITY_REF", 12 },
    .{ "XML_ERROR_ASYNC_ENTITY", 13 },
    .{ "XML_ERROR_BAD_CHAR_REF", 14 },
    .{ "XML_ERROR_BINARY_ENTITY_REF", 15 },
    .{ "XML_ERROR_ATTRIBUTE_EXTERNAL_ENTITY_REF", 16 },
    .{ "XML_ERROR_MISPLACED_XML_PI", 17 },
    .{ "XML_ERROR_UNKNOWN_ENCODING", 18 },
    .{ "XML_ERROR_INCORRECT_ENCODING", 19 },
    .{ "XML_ERROR_UNCLOSED_CDATA_SECTION", 20 },
    .{ "XML_ERROR_EXTERNAL_ENTITY_HANDLING", 21 },
};

fn parserOf(user: ?*anyopaque) *Parser {
    return @ptrCast(@alignCast(user.?));
}

fn span(p: Str) []const u8 {
    return libxml.span(p);
}

// qualify_namespace: "uri<sep>name", or the name alone
fn qualifyNamespace(parser: *Parser, name: Str, uri: Str) ?[:0]u8 {
    if (uri != null) {
        return std.mem.concatWithSentinel(allocator, u8, &.{ span(uri), parser.ns_separator.?, span(name) }, 0) catch null;
    }
    return allocator.dupeSentinel(u8, span(name), 0) catch null;
}

fn startElementEmitDefault(parser: *Parser) void {
    const h = parser.h_default orelse return;
    // the grammar allows no '<' or '>' inside an element, so the start and
    // end are found around the position; the non-progressive parser holds
    // the whole input
    const input = parser.parser.input;
    var cur: [*c]const u8 = input.*.cur;
    const end = cur;
    const base: [*c]const u8 = input.*.base;
    while (@intFromPtr(cur) > @intFromPtr(base) and cur[0] != '<') cur -= 1;
    const len = @intFromPtr(end) - @intFromPtr(cur) + 1;
    if (end[0] == '/') {
        // the start and end element stay split
        const tmp = allocator.alloc(u8, len) catch return;
        defer allocator.free(tmp);
        @memcpy(tmp[0 .. len - 1], cur[0 .. len - 1]);
        tmp[len - 1] = '>';
        h(parser.user, tmp.ptr, @intCast(len));
    } else {
        h(parser.user, cur, @intCast(len));
    }
}

fn startElementHandler(user: ?*anyopaque, name: Str, attributes: [*c]Str) callconv(.c) void {
    const parser = parserOf(user);
    const h = parser.h_start_element orelse return startElementEmitDefault(parser);
    h(parser.user, name, attributes);
}

fn startElementHandlerNs(user: ?*anyopaque, name: Str, prefix: Str, uri: Str, nb_namespaces: c_int, namespaces: [*c]Str, nb_attributes: c_int, nb_defaulted: c_int, attributes: [*c]Str) callconv(.c) void {
    _ = prefix;
    _ = nb_defaulted;
    const parser = parserOf(user);
    if (nb_namespaces > 0) if (parser.h_start_ns) |h| {
        var y: usize = 0;
        for (0..@intCast(nb_namespaces)) |_| {
            h(parser.user, namespaces[y], namespaces[y + 1]);
            y += 2;
        }
    };
    const h = parser.h_start_element orelse return startElementEmitDefault(parser);
    const qualified_name = qualifyNamespace(parser, name, uri) orelse return;
    defer allocator.free(qualified_name);
    var attrs: ?[]?[*:0]u8 = null;
    var z: usize = 0;
    defer if (attrs) |list| {
        for (list[0..z]) |p| allocator.free(std.mem.span(p.?));
        allocator.free(list);
    };
    if (attributes != null) {
        const count: usize = @intCast(nb_attributes);
        const list = allocator.alloc(?[*:0]u8, count * 2 + 1) catch return;
        attrs = list;
        var y: usize = 0;
        for (0..count) |_| {
            const qualified_attr = if (attributes[y + 1] != null)
                qualifyNamespace(parser, attributes[y], attributes[y + 2])
            else
                allocator.dupeSentinel(u8, span(attributes[y]), 0) catch null;
            const qa = qualified_attr orelse return;
            list[z] = qa.ptr;
            const vlen = @intFromPtr(attributes[y + 4]) - @intFromPtr(attributes[y + 3]);
            const v = allocator.dupeSentinel(u8, attributes[y + 3][0..vlen], 0) catch {
                allocator.free(qa);
                return;
            };
            list[z + 1] = v.ptr;
            z += 2;
            y += 5;
        }
        list[z] = null;
    }
    h(parser.user, qualified_name.ptr, if (attrs) |list| @ptrCast(list.ptr) else null);
}

fn endElementHandler(user: ?*anyopaque, name: Str) callconv(.c) void {
    const parser = parserOf(user);
    const h = parser.h_end_element orelse {
        if (parser.h_default) |d| {
            const end_element = std.fmt.allocPrint(allocator, "</{s}>", .{span(name)}) catch return;
            defer allocator.free(end_element);
            d(parser.user, end_element.ptr, @intCast(end_element.len));
        }
        return;
    };
    h(parser.user, name);
}

fn endElementHandlerNs(user: ?*anyopaque, name: Str, prefix: Str, uri: Str) callconv(.c) void {
    const parser = parserOf(user);
    const h = parser.h_end_element orelse {
        if (parser.h_default) |d| {
            const end_element = if (prefix != null)
                std.fmt.allocPrint(allocator, "</{s}:{s}>", .{ span(prefix), span(name) }) catch return
            else
                std.fmt.allocPrint(allocator, "</{s}>", .{span(name)}) catch return;
            defer allocator.free(end_element);
            d(parser.user, end_element.ptr, @intCast(end_element.len));
        }
        return;
    };
    const qualified_name = qualifyNamespace(parser, name, uri) orelse return;
    defer allocator.free(qualified_name);
    h(parser.user, qualified_name.ptr);
}

fn cdataHandler(user: ?*anyopaque, cdata: Str, cdata_len: c_int) callconv(.c) void {
    const parser = parserOf(user);
    const h = parser.h_cdata orelse {
        if (parser.h_default) |d| d(parser.user, cdata, cdata_len);
        return;
    };
    h(parser.user, cdata, cdata_len);
}

fn piHandler(user: ?*anyopaque, target: Str, data: Str) callconv(.c) void {
    const parser = parserOf(user);
    const h = parser.h_pi orelse {
        if (parser.h_default) |d| {
            const full_pi = std.fmt.allocPrint(allocator, "<?{s} {s}?>", .{ span(target), span(data) }) catch return;
            defer allocator.free(full_pi);
            d(parser.user, full_pi.ptr, @intCast(full_pi.len));
        }
        return;
    };
    h(parser.user, target, data);
}

fn unparsedEntityDeclHandler(user: ?*anyopaque, name: Str, pub_id: Str, sys_id: Str, notation: Str) callconv(.c) void {
    const parser = parserOf(user);
    const h = parser.h_unparsed_entity_decl orelse return;
    h(parser.user, name, null, sys_id, pub_id, notation);
}

fn notationDeclHandler(user: ?*anyopaque, notation: Str, pub_id: Str, sys_id: Str) callconv(.c) void {
    const parser = parserOf(user);
    const h = parser.h_notation_decl orelse return;
    h(parser.user, notation, null, sys_id, pub_id);
}

fn commentHandler(user: ?*anyopaque, comment: Str) callconv(.c) void {
    const parser = parserOf(user);
    const d = parser.h_default orelse return;
    const built = std.mem.concat(allocator, u8, &.{ "<!--", span(comment), "-->" }) catch return;
    defer allocator.free(built);
    d(parser.user, built.ptr, @intCast(built.len));
}

fn externalEntityRefHandler(user: ?*anyopaque, names: Str, sys_id: Str, pub_id: Str) void {
    const parser = parserOf(user);
    const h = parser.h_external_entity_ref orelse return;
    if (h(parser, names, "", sys_id, pub_id) == 0) {
        c.xmlStopParser(parser.parser);
        parser.parser.errNo = XML_ERROR_EXTERNAL_ENTITY_HANDLING;
    }
}

fn getEntity(user: ?*anyopaque, name: Str) callconv(.c) c.xmlEntityPtr {
    const parser = parserOf(user);
    var ret: c.xmlEntityPtr = null;
    if (parser.parser.inSubset == 0) {
        ret = c.xmlGetPredefinedEntity(name);
        if (ret == null) ret = c.xmlGetDocEntity(parser.parser.myDoc, name);
        if (ret == null or parser.parser.instate == c.XML_PARSER_CONTENT) {
            if (ret == null or ret.*.etype == c.XML_INTERNAL_GENERAL_ENTITY or ret.*.etype == c.XML_INTERNAL_PARAMETER_ENTITY or ret.*.etype == c.XML_INTERNAL_PREDEFINED_ENTITY) {
                // predefined entities expand unless no cdata handler is present
                if (parser.h_default != null and !(ret != null and ret.*.etype == c.XML_INTERNAL_PREDEFINED_ENTITY and parser.h_cdata != null)) {
                    const entity = std.mem.concat(allocator, u8, &.{ "&", span(name), ";" }) catch return ret;
                    defer allocator.free(entity);
                    parser.h_default.?(parser.user, entity.ptr, @intCast(entity.len));
                } else {
                    // expat expands internal entities for the cdata
                    // handler when no default handler is present
                    if (parser.h_cdata) |h| if (ret != null) h(parser.user, ret.*.content, c.xmlStrlen(ret.*.content));
                }
            } else if (ret.*.etype == c.XML_EXTERNAL_GENERAL_PARSED_ENTITY) {
                externalEntityRefHandler(user, ret.*.name, ret.*.SystemID, ret.*.ExternalID);
            }
        }
    }
    return ret;
}

// php_xml_compat_handlers
fn compatHandlers() c.xmlSAXHandler {
    var h = std.mem.zeroes(c.xmlSAXHandler);
    h.getEntity = getEntity;
    h.notationDecl = notationDeclHandler;
    h.unparsedEntityDecl = unparsedEntityDeclHandler;
    h.startElement = startElementHandler;
    h.endElement = endElementHandler;
    h.characters = cdataHandler;
    h.processingInstruction = piHandler;
    h.comment = commentHandler;
    h.cdataBlock = cdataHandler;
    h.initialized = c.XML_SAX2_MAGIC;
    h.startElementNs = startElementHandlerNs;
    h.endElementNs = endElementHandlerNs;
    return h;
}

// XML_ParserCreate_MM: sep makes a namespace-aware parser
pub fn parserCreate(encoding: ?[*:0]const u8, sep: ?[]const u8) ?*Parser {
    _ = encoding;
    var handlers = compatHandlers();
    const parser = allocator.create(Parser) catch return null;
    const ctxt_raw = c.xmlCreatePushParserCtxt(&handlers, parser, null, 0, null);
    if (ctxt_raw == null) {
        allocator.destroy(parser);
        return null;
    }
    const ctxt: *c.xmlParserCtxt = @ptrCast(ctxt_raw);
    parser.* = .{ .parser = ctxt };
    if (c.LIBXML_VERSION >= 21300) {
        _ = c.xmlCtxtSetOptions(ctxt, c.XML_PARSE_OLDSAX | c.XML_PARSE_NOENT);
    } else {
        libxml.sanitizeParseCtxtOptions(ctxt);
        _ = c.xmlCtxtUseOptions(ctxt, c.XML_PARSE_OLDSAX | c.XML_PARSE_NOENT);
    }
    ctxt.wellFormed = 0;
    if (sep) |s| {
        // the sax2 magic in the handlers made the context sax2
        parser.use_namespace = true;
        parser.ns_separator = allocator.dupeSentinel(u8, s, 0) catch null;
    } else {
        // the magic was only needed for xmlCreatePushParserCtxt
        ctxt.sax.*.initialized = 1;
    }
    return parser;
}

// XML_Parse
pub fn parse(parser: *Parser, data: []const u8, is_final: bool) c_int {
    const err = c.xmlParseChunk(parser.parser, data.ptr, @bitCast(@as(u32, @truncate(data.len))), @intFromBool(is_final));
    if (err == 0) {
        const error_data = c.xmlCtxtGetLastError(parser.parser);
        return @intFromBool(error_data == null or error_data.*.level <= c.XML_ERR_WARNING);
    }
    return 0;
}

pub fn getErrorCode(parser: *Parser) c_int {
    return parser.parser.errNo;
}

const error_mapping = [_][]const u8{
    "No error",
    "No memory",
    "Invalid document start",
    "Empty document",
    "Not well-formed (invalid token)",
    "Invalid document end",
    "Invalid hexadecimal character reference",
    "Invalid decimal character reference",
    "Invalid character reference",
    "Invalid character",
    "XML_ERR_CHARREF_AT_EOF",
    "XML_ERR_CHARREF_IN_PROLOG",
    "XML_ERR_CHARREF_IN_EPILOG",
    "XML_ERR_CHARREF_IN_DTD",
    "XML_ERR_ENTITYREF_AT_EOF",
    "XML_ERR_ENTITYREF_IN_PROLOG",
    "XML_ERR_ENTITYREF_IN_EPILOG",
    "XML_ERR_ENTITYREF_IN_DTD",
    "PEReference at end of document",
    "PEReference in prolog",
    "PEReference in epilog",
    "PEReference: forbidden within markup decl in internal subset",
    "XML_ERR_ENTITYREF_NO_NAME",
    "EntityRef: expecting ';'",
    "PEReference: no name",
    "PEReference: expecting ';'",
    "Undeclared entity error",
    "Undeclared entity warning",
    "Unparsed Entity",
    "XML_ERR_ENTITY_IS_EXTERNAL",
    "XML_ERR_ENTITY_IS_PARAMETER",
    "Unknown encoding",
    "Unsupported encoding",
    "String not started expecting ' or \"",
    "String not closed expecting \" or '",
    "Namespace declaration error",
    "EntityValue: \" or ' expected",
    "EntityValue: \" or ' expected",
    "< in attribute",
    "Attribute not started",
    "Attribute not finished",
    "Attribute without value",
    "Attribute redefined",
    "SystemLiteral \" or ' expected",
    "SystemLiteral \" or ' expected",
    // XML_ERR_COMMENT_NOT_STARTED is left out on purpose
    "Comment not finished",
    "Processing Instruction not started",
    "Processing Instruction not finished",
    "NOTATION: Name expected here",
    "'>' required to close NOTATION declaration",
    "'(' required to start ATTLIST enumeration",
    "'(' required to start ATTLIST enumeration",
    "MixedContentDecl : '|' or ')*' expected",
    "XML_ERR_MIXED_NOT_FINISHED",
    "ELEMENT in DTD not started",
    "ELEMENT in DTD not finished",
    "XML declaration not started",
    "XML declaration not finished",
    "XML_ERR_CONDSEC_NOT_STARTED",
    "XML conditional section not closed",
    "Content error in the external subset",
    "DOCTYPE not finished",
    "Sequence ']]>' not allowed in content",
    "CDATA not finished",
    "Reserved XML Name",
    "Space required",
    "XML_ERR_SEPARATOR_REQUIRED",
    "NmToken expected in ATTLIST enumeration",
    "XML_ERR_NAME_REQUIRED",
    "MixedContentDecl : '#PCDATA' expected",
    "SYSTEM or PUBLIC, the URI is missing",
    "PUBLIC, the Public Identifier is missing",
    "< required",
    "> required",
    "</ required",
    "= required",
    "Mismatched tag",
    "Tag not finished",
    "standalone accepts only 'yes' or 'no'",
    "Invalid XML encoding name",
    "Comment must not contain '--' (double-hyphen)",
    "Invalid encoding",
    "external parsed entities cannot be standalone",
    "XML conditional section '[' expected",
    "Entity value required",
    "chunk is not well balanced",
    "extra content at the end of well balanced chunk",
    "XML_ERR_ENTITY_CHAR_ERROR",
    "PEReferences forbidden in internal subset",
    "Detected an entity reference loop",
    "XML_ERR_ENTITY_BOUNDARY",
    "Invalid URI",
    "Fragment not allowed",
    "XML_WAR_CATALOG_PI",
    "XML_ERR_NO_DTD",
    "conditional section INCLUDE or IGNORE keyword expected",
    "Version in XML Declaration missing",
    "XML_WAR_UNKNOWN_VERSION",
    "XML_WAR_LANG_VALUE",
    "XML_WAR_NS_URI",
    "XML_WAR_NS_URI_RELATIVE",
    "Missing encoding in text declaration",
};

// XML_ErrorString
pub fn errorString(code: i64) []const u8 {
    if (code < 0 or code >= error_mapping.len) return "Unknown";
    return error_mapping[@intCast(code)];
}

pub fn getCurrentLineNumber(parser: *Parser) c_int {
    return parser.parser.input.*.line;
}

pub fn getCurrentColumnNumber(parser: *Parser) c_int {
    return parser.parser.input.*.col;
}

pub fn getCurrentByteIndex(parser: *Parser) c_long {
    const input = parser.parser.input;
    // narrowed to a long as the C expression is
    const index: u64 = @as(u64, input.*.consumed) +% (@intFromPtr(input.*.cur) - @intFromPtr(input.*.base));
    return if (@bitSizeOf(c_long) == 64) @bitCast(index) else @bitCast(@as(u32, @truncate(index)));
}

// XML_ParserFree
pub fn parserFree(parser: *Parser) void {
    if (parser.ns_separator) |s| allocator.free(s);
    if (parser.parser.myDoc != null) {
        c.xmlFreeDoc(parser.parser.myDoc);
        parser.parser.myDoc = null;
    }
    c.xmlFreeParserCtxt(parser.parser);
    allocator.destroy(parser);
}
