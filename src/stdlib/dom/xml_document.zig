// php's ext/dom/xml_document.c: Dom\XMLDocument's factories, turning a
// parsed libxml tree into a modern one (namespace declarations become
// attributes), and the document handlers that save through the modern
// xml serializer

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const nsc = @import("namespace_compat.zig");
const private_data_mod = @import("private_data.zig");
const xml_serializer = @import("xml_serializer.zig");
const document = @import("document.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

const allocator = std.heap.c_allocator;

fn validOptions() i64 {
    var v: i64 = c.XML_PARSE_RECOVER | c.XML_PARSE_NOENT | c.XML_PARSE_DTDLOAD | c.XML_PARSE_DTDATTR | c.XML_PARSE_DTDVALID |
        c.XML_PARSE_NOERROR | c.XML_PARSE_NOWARNING | c.XML_PARSE_NOBLANKS | c.XML_PARSE_NSCLEAN | c.XML_PARSE_NOCDATA |
        c.XML_PARSE_NONET | c.XML_PARSE_PEDANTIC | c.XML_PARSE_COMPACT | c.XML_PARSE_HUGE | c.XML_PARSE_BIG_LINES;
    if (c.LIBXML_VERSION >= 21300) {
        if (comptime @hasDecl(c, "XML_PARSE_NO_XXE")) v |= c.XML_PARSE_NO_XXE;
    }
    return v;
}

// check_options_validity
fn checkOptionsValidity(ctx: *NativeContext, arg_num: usize, options: i64) RuntimeError!bool {
    if (options & ~validOptions() != 0) {
        const xxe: []const u8 = if (c.LIBXML_VERSION >= 21300) "LIBXML_NO_XXE, " else "";
        return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #{d} ($options) contains invalid flags (allowed flags: LIBXML_RECOVER, LIBXML_NOENT, {s}LIBXML_DTDLOAD, LIBXML_DTDATTR, LIBXML_DTDVALID, LIBXML_NOERROR, LIBXML_NOWARNING, LIBXML_NOBLANKS, LIBXML_NSCLEAN, LIBXML_NOCDATA, LIBXML_NONET, LIBXML_PEDANTIC, LIBXML_COMPACT, LIBXML_PARSEHUGE, LIBXML_BIGLINES)", .{ dom.label(ctx), arg_num, xxe });
    }
    return true;
}

// dom_mark_namespaces_as_attributes_too: html's create-an-element step
// needs the declarations as attributes
pub fn markNamespacesAsAttributesToo(mapper: *nsc.NsMapper, doc: *c.xmlDoc) void {
    var node: ?*c.xmlNode = doc.children;
    while (node) |n| {
        if (n.type == c.XML_ELEMENT_NODE) nsc.markAttributeList(mapper, n);
        node = dom.nextInTreeOrder(n, null);
    }
}

pub fn createEmpty(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const version: []const u8 = if (p.has(0)) try p.str(0, "version") else "1.0";
    const encoding: []const u8 = if (p.has(1)) try p.path(1, "encoding") else "UTF-8";
    const enc_z = try dom.zstr(ctx, encoding);
    if (c.xmlFindCharEncodingHandler(enc_z.ptr)) |handler| {
        _ = c.xmlCharEncCloseFunc(handler);
    } else {
        return p.valueError(1, "encoding", "is not a valid document encoding");
    }
    const version_z = try dom.zstr(ctx, version);
    const lxml_doc: *c.xmlDoc = c.xmlNewDoc(if (p.has(0)) version_z.ptr else "1.0") orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    lxml_doc.encoding = c.xmlStrdup(enc_z.ptr);
    const i = try dom.instantiateObjectHelper(ctx, "Dom\\XMLDocument", @ptrCast(lxml_doc), null);
    setXmlClass(i.nobj.document.?);
    i.nobj.document.?.private_data = private_data_mod.header(private_data_mod.create());
    return NativeResult.borrowed(.{ .object = i.obj() });
}

fn isStreamPath(filename: []const u8) bool {
    var n: usize = 0;
    while (n < filename.len and (std.ascii.isAlphanumeric(filename[n]) or filename[n] == '+' or filename[n] == '-' or filename[n] == '.')) n += 1;
    return n > 0 and n + 2 < filename.len + 0 and filename[n] == ':' and filename[n + 1] == '/' and filename[n + 2] == '/';
}

// load_from_helper
fn loadFromHelper(ctx: *NativeContext, a: []const Value, mode: document.LoadMode) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const arg0 = if (mode == .file) "path" else "source";
    const source = try p.str(0, arg0);
    var options = if (p.has(1)) try p.long(1, "options") else 0;
    const override_encoding: ?[]const u8 = if (p.has(2) and a[2] != .null) try p.path(2, "overrideEncoding") else null;
    if (source.len == 0) return p.valueError(0, arg0, "must not be empty");
    if (source.len > std.math.maxInt(c_int)) return p.valueError(0, arg0, "is too long");
    // php_libxml_streams_IO_open_wrapper had trouble with these
    if (mode == .file and std.mem.indexOf(u8, std.mem.sliceTo(source, 0), "%00") != null) return p.valueError(0, arg0, "must not contain percent-encoded NUL bytes");
    if (!try checkOptionsValidity(ctx, 2, options)) return error.RuntimeError;
    var encoding: ?*c.xmlCharEncodingHandler = null;
    if (override_encoding) |oe| {
        const z = try dom.zstr(ctx, oe);
        encoding = c.xmlFindCharEncodingHandler(z.ptr) orelse return p.valueError(2, "overrideEncoding", "must be a valid document encoding");
        options |= c.XML_PARSE_IGNORE_ENC;
    }
    const parsed = try document.documentParser(ctx, null, mode, source, @truncate(options), encoding);
    try dom.checkDeferred(ctx);
    const lxml_doc = switch (parsed) {
        .doc => |d| d,
        .malformed => {
            try dom.throwErrorMsg(ctx, .syntax, "XML fragment is not well-formed", true);
            return error.RuntimeError;
        },
        .failed => {
            if (mode == .file) return dom.throwFmt(ctx, "Exception", "Cannot open file '{s}'", .{std.mem.sliceTo(source, 0)});
            try dom.throwError(ctx, .invalid_state, true);
            return error.RuntimeError;
        },
    };
    if (lxml_doc.encoding == null) {
        if (override_encoding) |oe| {
            lxml_doc.encoding = c.xmlStrdup((try dom.zstr(ctx, oe)).ptr);
        } else {
            lxml_doc.encoding = c.xmlStrdup("UTF-8");
        }
    }
    if (mode == .file and lxml_doc.URL != null) {
        const url = dom.span(lxml_doc.URL);
        if (!isStreamPath(url)) {
            // "file:/" for libxml's quirk
            if (!std.mem.startsWith(u8, url, "file:/")) {
                const prefix: [*:0]const u8 = if (builtin.os.tag == .windows) "file:///" else "file://";
                if (c.xmlStrdup(prefix)) |buffer| {
                    if (c.xmlStrcat(buffer, lxml_doc.URL)) |new_buffer| {
                        c.xmlFree.?(@ptrCast(@constCast(lxml_doc.URL)));
                        lxml_doc.URL = new_buffer;
                    } else {
                        c.xmlFree.?(buffer);
                    }
                }
            } else if (builtin.os.tag == .windows) {
                lxml_doc.URL = dom.fixFilePath(@constCast(lxml_doc.URL));
            }
        }
    }
    const i = try dom.instantiateObjectHelper(ctx, "Dom\\XMLDocument", @ptrCast(lxml_doc), null);
    setXmlClass(i.nobj.document.?);
    convertToModern(i.nobj.document.?, lxml_doc);
    return NativeResult.borrowed(.{ .object = i.obj() });
}

// dom_document_convert_to_modern
pub fn convertToModern(doc_ref: *libxml.RefObj, lxml_doc: *c.xmlDoc) void {
    const pd = private_data_mod.create();
    doc_ref.private_data = private_data_mod.header(pd);
    markNamespacesAsAttributesToo(&pd.ns_mapper, lxml_doc);
}

pub fn createFromString(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return loadFromHelper(ctx, a, .string);
}

pub fn createFromFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return loadFromHelper(ctx, a, .file);
}

fn privateDataFromNode(node: *c.xmlNode) ?*private_data_mod.PrivateData {
    const i = dom.objectGetData(node) orelse return null;
    return private_data_mod.fromDocument(i.nobj.document);
}

// php_new_dom_dump_node_to_str_ex
fn dumpNodeToStrEx(node: *c.xmlNode, options: c_int, format: bool, encoding: [*c]const u8) ?[]u8 {
    var str: std.ArrayListUnmanaged(u8) = .empty;
    var status: c_int = -1;
    if (c.xmlSaveToIO(libxml.writeSmartStr, null, &str, encoding, c.XML_SAVE_AS_XML | options)) |ctxt| {
        const handler = c.xmlFindCharEncodingHandler(encoding);
        if (c.xmlOutputBufferCreateIO(libxml.writeSmartStr, null, &str, handler)) |out| {
            status = xml_serializer.serialize(ctxt, out, node, format, false, privateDataFromNode(node));
            status |= c.xmlOutputBufferFlush(out);
            status |= c.xmlOutputBufferClose(out);
        } else {
            _ = c.xmlCharEncCloseFunc(handler);
        }
        status |= c.xmlSaveClose(ctxt);
    }
    if (status < 0) {
        str.deinit(allocator);
        return null;
    }
    return str.toOwnedSlice(allocator) catch null;
}

fn dumpNodeToStr(_: ?*c.xmlDoc, node: *c.xmlNode, format: bool, encoding: [*c]const u8) ?[]u8 {
    return dumpNodeToStrEx(node, 0, format, encoding);
}

fn dumpDocToStr(doc: *c.xmlDoc, options: c_int, encoding: [*c]const u8) ?[]u8 {
    return dumpNodeToStrEx(@ptrCast(doc), options, options & c.XML_SAVE_FORMAT != 0, encoding);
}

// php_new_dom_dump_node_to_file
pub fn dumpNodeToFile(filename: [*:0]const u8, _: ?*c.xmlDoc, node: *c.xmlNode, format: bool, encoding: [*c]const u8) i64 {
    const handler = c.xmlFindCharEncodingHandler(encoding);
    const out: *c.xmlOutputBuffer = c.xmlOutputBufferCreateFilename(filename, handler, 0) orelse {
        if (c.LIBXML_VERSION < 21404) _ = c.xmlCharEncCloseFunc(handler);
        return -1;
    };
    var status: c_int = -1;
    if (c.xmlSaveToIO(out.writecallback, null, out.context, encoding, c.XML_SAVE_AS_XML)) |ctxt| {
        status = xml_serializer.serialize(ctxt, out, node, format, false, privateDataFromNode(node));
        status |= c.xmlOutputBufferFlush(out);
        status |= c.xmlSaveClose(ctxt);
    }
    const offset = libxml.outputBufferTell(out);
    _ = c.xmlOutputBufferClose(out);
    return if (status < 0) status else offset;
}

fn dumpDocToFile(filename: [*:0]const u8, doc: *c.xmlDoc, format: bool, encoding: [*c]const u8) i64 {
    return dumpNodeToFile(filename, doc, @ptrCast(doc), format, encoding);
}

const modern_handlers: libxml.DocumentHandlers = .{
    .dump_node_to_str = dumpNodeToStr,
    .dump_doc_to_str = dumpDocToStr,
    .dump_node_to_file = dumpNodeToFile,
    .dump_doc_to_file = dumpDocToFile,
};

// dom_set_xml_class
pub fn setXmlClass(doc_ref: *libxml.RefObj) void {
    doc_ref.class_type = .modern;
    doc_ref.handlers = &modern_handlers;
}
