// php's ext/dom/html_document.c: Dom\HTMLDocument. parsing goes through
// lexbor's html5 parser in chunks, after the WHATWG encoding sniffing and
// a decode to utf-8; saving serializes as html5 and encodes back. also the
// modern document's html-specific properties (body, head, title,
// characterSet, implementation)

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const lx = @import("c_lexbor");
const nsc = @import("namespace_compat.zig");
const private_data_mod = @import("private_data.zig");
const html5_parser = @import("html5_parser.zig");
const html5_serializer = @import("html5_serializer.zig");
const infra = @import("infra.zig");
const xml_document = @import("xml_document.zig");
const filesystem = @import("../filesystem.zig");
const streams = @import("../streams.zig");
const paths = @import("../../paths.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

const allocator = std.heap.c_allocator;

// DOM_HTML_NO_DEFAULT_NS
pub const HTML_NO_DEFAULT_NS: i64 = 1 << 31;

const replacement_codepoint: lx.lxb_codepoint_t = lx.LXB_ENCODING_REPLACEMENT_CODEPOINT;
const replacement_bytes = "\xEF\xBF\xBD";

const LineColumnCache = struct {
    last_line: usize = 1,
    last_column: usize = 1,
    last_offset: usize = 0,
};

// dom_lexbor_libxml2_bridge_application_data
pub const ApplicationData = struct {
    vm: *VM,
    input_name: []const u8,
    current_input_codepoints: ?[*]const lx.lxb_codepoint_t = null,
    current_input_characters: ?[*]const u8 = null,
    current_input_length: usize = 0,
    current_total_offset: usize = 0,
    cache_tokenizer: LineColumnCache = .{},
    html_no_implied: bool = false,
};

// dom_decoding_encoding_ctx; it holds pointers into itself, so it is set up
// where it stays
pub const DecodingEncodingCtx = struct {
    fast_path: bool,
    encode: lx.lxb_encoding_encode_t,
    decode: lx.lxb_encoding_decode_t,
    encode_data: *const lx.lxb_encoding_data_t,
    decode_data: *const lx.lxb_encoding_data_t,
    encoding_output: [4096]u8,
    codepoints: [4096]lx.lxb_codepoint_t,

    pub fn init(self: *DecodingEncodingCtx) void {
        self.decode_data = encodingData(lx.LXB_ENCODING_UTF_8);
        self.encode_data = self.decode_data;
        self.fast_path = true;
        self.encode = std.mem.zeroes(lx.lxb_encoding_encode_t);
        self.decode = std.mem.zeroes(lx.lxb_encoding_decode_t);
        _ = lx.lxb_encoding_encode_init_noi(&self.encode, self.encode_data, &self.encoding_output, self.encoding_output.len);
        _ = lx.lxb_encoding_encode_replace_set_noi(&self.encode, @constCast(replacement_bytes), replacement_bytes.len);
        _ = lx.lxb_encoding_decode_init_noi(&self.decode, self.decode_data, &self.codepoints, self.codepoints.len);
        _ = lx.lxb_encoding_decode_replace_set_noi(&self.decode, &replacement_codepoint, 1);
    }
};

// https://dom.spec.whatwg.org/#dom-document-implementation
pub fn modernImplementationRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    if (dom.probe_object) |p| return .{ .object = p };
    if (i.implementation == null) {
        const obj = try ctx.createObject("Dom\\Implementation");
        _ = try dom.ensure(ctx.vm, obj);
        obj.retain();
        i.implementation = obj;
    }
    return .{ .object = i.implementation.? };
}

const tokenizer_errors = [_][]const u8{
    "abrupt-closing-of-empty-comment",                 "abrupt-doctype-public-identifier",
    "abrupt-doctype-system-identifier",                "absence-of-digits-in-numeric-character-reference",
    "cdata-in-html-content",                           "character-reference-outside-unicode-range",
    "control-character-in-input-stream",               "control-character-reference",
    "end-tag-with-attributes",                         "duplicate-attribute",
    "end-tag-with-trailing-solidus",                   "eof-before-tag-name",
    "eof-in-cdata",                                    "eof-in-comment",
    "eof-in-doctype",                                  "eof-in-script-html-comment-like-text",
    "eof-in-tag",                                      "incorrectly-closed-comment",
    "incorrectly-opened-comment",                      "invalid-character-sequence-after-doctype-name",
    "invalid-first-character-of-tag-name",             "missing-attribute-value",
    "missing-doctype-name",                            "missing-doctype-public-identifier",
    "missing-doctype-system-identifier",               "missing-end-tag-name",
    "missing-quote-before-doctype-public-identifier",  "missing-quote-before-doctype-system-identifier",
    "missing-semicolon-after-character-reference",     "missing-whitespace-after-doctype-public-keyword",
    "missing-whitespace-after-doctype-system-keyword", "missing-whitespace-before-doctype-name",
    "missing-whitespace-between-attributes",           "missing-whitespace-between-doctype-public-and-system-identifiers",
    "nested-comment",                                  "noncharacter-character-reference",
    "noncharacter-in-input-stream",                    "non-void-html-element-start-tag-with-trailing-solidus",
    "null-character-reference",                        "surrogate-character-reference",
    "surrogate-in-input-stream",                       "unexpected-character-after-doctype-system-identifier",
    "unexpected-character-in-attribute-name",          "unexpected-character-in-unquoted-attribute-value",
    "unexpected-equals-sign-before-attribute-name",    "unexpected-null-character",
    "unexpected-question-mark-instead-of-tag-name",    "unexpected-solidus-in-tag",
    "unknown-named-character-reference",
};

const tree_errors = [_][]const u8{
    "unexpected-token",                                   "unexpected-closed-token",
    "null-character",                                     "unexpected-character-token",
    "unexpected-token-in-initial-mode",                   "bad-doctype-token-in-initial-mode",
    "doctype-token-in-before-html-mode",                  "unexpected-closed-token-in-before-html-mode",
    "doctype-token-in-before-head-mode",                  "unexpected-closed_token-in-before-head-mode",
    "doctype-token-in-head-mode",                         "non-void-html-element-start-tag-with-trailing-solidus",
    "head-token-in-head-mode",                            "unexpected-closed-token-in-head-mode",
    "template-closed-token-without-opening-in-head-mode", "template-element-is-not-current-in-head-mode",
    "doctype-token-in-head-noscript-mode",                "doctype-token-after-head-mode",
    "head-token-after-head-mode",                         "doctype-token-in-body-mode",
    "bad-ending-open-elements-is-wrong",                  "open-elements-is-wrong",
    "unexpected-element-in-open-elements-stack",          "missing-element-in-open-elements-stack",
    "no-body-element-in-scope",                           "missing-element-in-scope",
    "unexpected-element-in-scope",                        "unexpected-element-in-active-formatting-stack",
    "unexpected-end-of-file",                             "characters-in-table-text",
    "doctype-token-in-table-mode",                        "doctype-token-in-select-mode",
    "doctype-token-after-body-mode",                      "doctype-token-in-frameset-mode",
    "doctype-token-after-frameset-mode",                  "doctype-token-foreign-content-mode",
};

fn tokenizerErrorString(id: c_uint) []const u8 {
    return if (id < tokenizer_errors.len) tokenizer_errors[id] else "unknown error";
}

fn treeErrorString(id: c_uint) []const u8 {
    return if (id < tree_errors.len) tree_errors[id] else "unknown error";
}

fn bridgeStatusString(status: html5_parser.Status) []const u8 {
    return switch (status) {
        .cannot_init => "cannot initialize data structures",
        .fatal_parse => "fatal error in parsing",
        .overflow => "string length overflow",
        .oom => "out of memory",
        .ok => "unknown error",
    };
}

// dom_find_line_and_column_using_cache
fn findLineAndColumnUsingCache(app: *const ApplicationData, cache: *LineColumnCache, offset_in: usize) void {
    var offset = offset_in -% app.current_total_offset;
    // possible with empty input
    if (offset > app.current_input_length) offset = app.current_input_length;
    var last_column = cache.last_column;
    var last_line = cache.last_line;
    var last_offset = cache.last_offset;
    if (app.current_input_codepoints) |cps| {
        while (last_offset < offset) : (last_offset += 1) {
            if (cps[last_offset] == 0x0A) {
                last_line += 1;
                last_column = 1;
            } else {
                last_column += 1;
            }
        }
    } else if (app.current_input_characters) |chars| {
        while (last_offset < offset) : (last_offset += 1) {
            const current = chars[last_offset];
            if (current == '\n') {
                last_line += 1;
                last_column = 1;
            } else if (current & 0b11000000 != 0b10000000) {
                // a column per utf-8 sequence, as php's tokenizer patch counts
                last_column += 1;
            }
        }
    }
    cache.last_column = last_column;
    cache.last_line = last_line;
    cache.last_offset = last_offset;
}

fn tokenizerErrorReporter(data: ?*anyopaque, err: *lx.lxb_html_tokenizer_error_t, offset: usize) void {
    const app: *ApplicationData = @ptrCast(@alignCast(data.?));
    findLineAndColumnUsingCache(app, &app.cache_tokenizer, offset);
    const line = app.cache_tokenizer.last_line;
    const column = app.cache_tokenizer.last_column;
    const msg = std.fmt.allocPrint(allocator, "tokenizer error {s} in {s}, line: {d}, column: {d}\n", .{ tokenizerErrorString(err.id), app.input_name, line, column }) catch return;
    defer allocator.free(msg);
    libxml.pretendCtxError(app.vm, app.input_name, @truncate(@as(i64, @bitCast(line))), @truncate(@as(i64, @bitCast(column))), msg);
}

fn treeErrorReporter(data: ?*anyopaque, err: *lx.lxb_html_tree_error_t, line: usize, column: usize, len: usize) void {
    const app: *ApplicationData = @ptrCast(@alignCast(data.?));
    // no implied mode mimics libxml: a lacking doctype is no error
    if (line == 1 and app.html_no_implied and err.id == lx.LXB_HTML_RULES_ERROR_UNTOININMO) return;
    const msg = if (len <= 1)
        std.fmt.allocPrint(allocator, "tree error {s} in {s}, line: {d}, column: {d}\n", .{ treeErrorString(err.id), app.input_name, line, column }) catch return
    else
        std.fmt.allocPrint(allocator, "tree error {s} in {s}, line: {d}, column: {d}-{d}\n", .{ treeErrorString(err.id), app.input_name, line, column, column + len - 1 }) catch return;
    defer allocator.free(msg);
    libxml.pretendCtxError(app.vm, app.input_name, @truncate(@as(i64, @bitCast(line))), @truncate(@as(i64, @bitCast(column))), msg);
}

fn searchChild(parent: ?*c.xmlNode, searching_for: []const u8) ?*c.xmlNode {
    const p = parent orelse return null;
    var node: ?*c.xmlNode = p.children;
    while (node) |n| : (node = n.next) {
        if (n.type == c.XML_ELEMENT_NODE and std.mem.eql(u8, span(n.name), searching_for)) return n;
    }
    return null;
}

fn placeRemoveElementAndHoistChildren(parent: ?*c.xmlNode, searching_for: []const u8) void {
    const node = searchChild(parent, searching_for) orelse return;
    c.xmlUnlinkNode(node);
    var child: ?*c.xmlNode = node.children;
    while (child) |ch| {
        c.xmlUnlinkNode(ch);
        _ = c.xmlAddChild(parent, ch);
        child = node.children;
    }
    c.xmlFreeNode(node);
}

// dom_post_process_html5_loading
fn postProcessHtml5Loading(lxml_doc: *c.xmlDoc, options: i64, observations: *const html5_parser.Observations) void {
    if (options & c.HTML_PARSE_NOIMPLIED == 0) return;
    const html_node = searchChild(@ptrCast(lxml_doc), "html");
    if (!observations.has_explicit_head_tag) placeRemoveElementAndHoistChildren(html_node, "head");
    if (!observations.has_explicit_body_tag) placeRemoveElementAndHoistChildren(html_node, "body");
    if (!observations.has_explicit_html_tag) placeRemoveElementAndHoistChildren(@ptrCast(lxml_doc), "html");
}

const CharacterEncodingData = struct { encoding_data: *const lx.lxb_encoding_data_t, bom_shift: usize };

// https://html.spec.whatwg.org/multipage/parsing.html#determining-the-character-encoding
fn determineEncoding(source: []const u8) CharacterEncodingData {
    if (source.len >= 3 and source[0] == 0xEF and source[1] == 0xBB and source[2] == 0xBF) {
        return .{ .encoding_data = encodingData(lx.LXB_ENCODING_UTF_8), .bom_shift = 3 };
    } else if (source.len >= 2) {
        if (source[0] == 0xFE and source[1] == 0xFF) return .{ .encoding_data = encodingData(lx.LXB_ENCODING_UTF_16BE), .bom_shift = 2 };
        if (source[0] == 0xFF and source[1] == 0xFE) return .{ .encoding_data = encodingData(lx.LXB_ENCODING_UTF_16LE), .bom_shift = 2 };
    }
    const fallback: CharacterEncodingData = .{ .encoding_data = encodingData(lx.LXB_ENCODING_UTF_8), .bom_shift = 0 };
    var encoding = std.mem.zeroes(lx.lxb_html_encoding_t);
    if (lx.lxb_html_encoding_init(&encoding) != lx.LXB_STATUS_OK) return fallback;
    defer _ = lx.lxb_html_encoding_destroy(&encoding, false);
    // "wait for 1024 bytes or 500ms"
    const len = @min(source.len, 1024);
    if (lx.lxb_html_encoding_determine(&encoding, source.ptr, source.ptr + len) != lx.LXB_STATUS_OK) return fallback;
    const entry: *lx.lxb_html_encoding_entry_t = @as(?*lx.lxb_html_encoding_entry_t, lx.lxb_html_encoding_meta_entry(&encoding, 0)) orelse return fallback;
    const data = @as(?*const lx.lxb_encoding_data_t, lx.lxb_encoding_data_by_pre_name(entry.*.name, @intFromPtr(entry.*.end) - @intFromPtr(entry.*.name))) orelse return fallback;
    return .{ .encoding_data = data, .bom_shift = 0 };
}

fn setupParserEncodingManually(buf_start: [*]const u8, encoding_data: *const lx.lxb_encoding_data_t, dec: *DecodingEncodingCtx, app: *ApplicationData) void {
    dec.decode_data = encoding_data;
    _ = lx.lxb_encoding_decode_init_noi(&dec.decode, dec.decode_data, &dec.codepoints, dec.codepoints.len);
    _ = lx.lxb_encoding_decode_replace_set_noi(&dec.decode, &replacement_codepoint, 1);
    // encode_data is utf-8
    dec.fast_path = dec.decode_data == dec.encode_data;
    if (dec.fast_path) {
        app.current_input_codepoints = null;
        app.current_input_characters = buf_start;
    } else {
        app.current_input_codepoints = &dec.codepoints;
        app.current_input_characters = null;
    }
}

fn setupParserEncodingImplicitly(buf_ref: *[*]const u8, read: *usize, dec: *DecodingEncodingCtx, app: *ApplicationData) void {
    const buf_start = buf_ref.*;
    const data = determineEncoding(buf_start[0..read.*]);
    buf_ref.* += data.bom_shift;
    read.* -= data.bom_shift;
    setupParserEncodingManually(buf_start, data.encoding_data, dec, app);
}

const ParseState = struct {
    ctx: *html5_parser.ParseContext,
    document: *lx.lxb_html_document_t,
    parser: *lx.lxb_html_parser_t,
    tokenizer_error_offset: usize = 0,
    tree_error_offset: usize = 0,
};

// dom_process_parse_chunk
fn processParseChunk(st: *ParseState, encoded_length: usize, encoding_output: [*]const u8, input_buffer_length: usize) bool {
    const app: *ApplicationData = @ptrCast(@alignCast(st.ctx.application_data.?));
    app.current_input_length = input_buffer_length;
    if (lx.lxb_html_document_parse_chunk(st.document, encoding_output, encoded_length) != lx.LXB_STATUS_OK) return false;
    if (st.ctx.tokenizer_error_reporter != null or st.ctx.tree_error_reporter != null) {
        html5_parser.reportErrors(st.ctx, st.parser, encoding_output, app.current_total_offset, &st.tokenizer_error_offset, &st.tree_error_offset);
        findLineAndColumnUsingCache(app, &app.cache_tokenizer, app.current_total_offset + input_buffer_length);
    }
    app.current_total_offset += input_buffer_length;
    app.cache_tokenizer.last_offset = 0;
    return true;
}

// dom_seek_utf8_non_ascii: true when the rest is ascii
fn seekUtf8NonAscii(data: *[*]const u8, end: [*]const u8) bool {
    while (@intFromPtr(data.*) < @intFromPtr(end)) {
        if (data.*[0] & 0x80 != 0) return false;
        data.* += 1;
    }
    return true;
}

fn decodeEncodeFastPath(st: *ParseState, buf_ref_ref: *[*]const u8, buf_end: [*]const u8, dec: *DecodingEncodingCtx) bool {
    var buf_ref: [*c]const u8 = buf_ref_ref.*;
    // a code point split across reads finishes first
    if (dec.decode.status == lx.LXB_STATUS_CONTINUE) {
        var buf: [4]u8 = undefined;
        var buf_ptr: [*c]u8 = &buf;
        const codepoint = lx.lxb_encoding_decode_utf_8_single(&dec.decode, &buf_ref, buf_end);
        // c compares the int8_t result against sizeof, so an error (negative)
        // counts as too big too
        const written = lx.lxb_encoding_encode_utf_8_single(&dec.encode, &buf_ptr, @as([*c]u8, &buf) + 4, codepoint);
        if (written < 0 or written > 4) {
            @memcpy(buf[0..3], replacement_bytes);
            buf_ptr = @as([*c]u8, &buf) + 3;
        }
        dec.decode.status = lx.LXB_STATUS_OK;
        if (!processParseChunk(st, @intFromPtr(buf_ptr) - @intFromPtr(&buf), &buf, @intFromPtr(buf_ref) - @intFromPtr(buf_ref_ref.*))) {
            buf_ref_ref.* = buf_ref;
            return false;
        }
    }
    var last_output: [*]const u8 = buf_ref;
    while (buf_ref != buf_end) {
        if (dec.decode.u.utf_8.need == 0) {
            var p: [*]const u8 = buf_ref;
            const all_ascii = seekUtf8NonAscii(&p, buf_end);
            buf_ref = p;
            if (all_ascii) break;
        }
        const buf_ref_backup = buf_ref;
        const codepoint = lx.lxb_encoding_decode_utf_8_single(&dec.decode, &buf_ref, buf_end);
        if (codepoint > lx.LXB_ENCODING_MAX_CODEPOINT) {
            if (!processParseChunk(st, @intFromPtr(buf_ref_backup) - @intFromPtr(last_output), last_output, @intFromPtr(buf_ref) - @intFromPtr(last_output))) {
                buf_ref_ref.* = buf_ref;
                return false;
            }
            if (codepoint == lx.LXB_ENCODING_DECODE_CONTINUE) {
                // valid data is out; the rest of the code point comes next
                buf_ref_ref.* = buf_ref;
                dec.decode.status = lx.LXB_STATUS_CONTINUE;
                return true;
            }
            if (!processParseChunk(st, replacement_bytes.len, replacement_bytes, 0)) {
                buf_ref_ref.* = buf_ref;
                return false;
            }
            last_output = buf_ref;
        }
    }
    if (@intFromPtr(buf_ref) != @intFromPtr(last_output) and !processParseChunk(st, @intFromPtr(buf_ref) - @intFromPtr(last_output), last_output, @intFromPtr(buf_ref) - @intFromPtr(last_output))) {
        buf_ref_ref.* = buf_ref;
        return false;
    }
    buf_ref_ref.* = buf_ref;
    return true;
}

fn decodeEncodeSlowPath(st: *ParseState, buf_ref_ref: *[*]const u8, buf_end: [*]const u8, dec: *DecodingEncodingCtx) bool {
    var buf_ref: [*c]const u8 = buf_ref_ref.*;
    defer buf_ref_ref.* = buf_ref;
    while (true) {
        const decode_status = dec.decode_data.decode.?(&dec.decode, &buf_ref, buf_end);
        var codepoints_ref: [*c]const lx.lxb_codepoint_t = &dec.codepoints;
        const decoding_buffer_used = lx.lxb_encoding_decode_buf_used_noi(&dec.decode);
        const codepoints_end: [*c]const lx.lxb_codepoint_t = @as([*c]const lx.lxb_codepoint_t, &dec.codepoints) + decoding_buffer_used;
        while (true) {
            const encode_status = dec.encode_data.encode.?(&dec.encode, &codepoints_ref, codepoints_end);
            if (!processParseChunk(st, lx.lxb_encoding_encode_buf_used_noi(&dec.encode), &dec.encoding_output, decoding_buffer_used)) return false;
            lx.lxb_encoding_encode_buf_used_set_noi(&dec.encode, 0);
            if (encode_status != lx.LXB_STATUS_SMALL_BUFFER) break;
        }
        lx.lxb_encoding_decode_buf_used_set_noi(&dec.decode, 0);
        if (decode_status != lx.LXB_STATUS_SMALL_BUFFER) break;
    }
    return true;
}

fn parseDecodeEncodeStep(st: *ParseState, buf_ref_ref: *[*]const u8, buf_end: [*]const u8, dec: *DecodingEncodingCtx) bool {
    if (dec.fast_path) return decodeEncodeFastPath(st, buf_ref_ref, buf_end, dec);
    return decodeEncodeSlowPath(st, buf_ref_ref, buf_end, dec);
}

fn parseDecodeEncodeFinish(st: *ParseState, dec: *DecodingEncodingCtx) bool {
    _ = lx.lxb_encoding_decode_finish_noi(&dec.decode);
    const decoding_buffer_size = lx.lxb_encoding_decode_buf_used_noi(&dec.decode);
    if (decoding_buffer_size > 0) {
        var codepoints_ref: [*c]const lx.lxb_codepoint_t = &dec.codepoints;
        const codepoints_end = codepoints_ref + decoding_buffer_size;
        _ = dec.encode_data.encode.?(&dec.encode, &codepoints_ref, codepoints_end);
    }
    _ = lx.lxb_encoding_encode_finish_noi(&dec.encode);
    if (lx.lxb_encoding_encode_buf_used_noi(&dec.encode) != 0 and
        !processParseChunk(st, lx.lxb_encoding_encode_buf_used_noi(&dec.encode), &dec.encoding_output, lx.lxb_encoding_decode_buf_used_noi(&dec.decode))) return false;
    return true;
}

fn checkOptionsValidity(ctx: *NativeContext, arg_num: usize, options: i64) RuntimeError!void {
    const valid: i64 = c.HTML_PARSE_NOERROR | c.HTML_PARSE_COMPACT | c.HTML_PARSE_NOIMPLIED | HTML_NO_DEFAULT_NS;
    if (options & ~valid != 0) {
        return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #{d} ($options) contains invalid flags (allowed flags: LIBXML_NOERROR, LIBXML_COMPACT, LIBXML_HTML_NOIMPLIED, Dom\\HTML_NO_DEFAULT_NS)", .{ dom.label(ctx), arg_num });
    }
}

fn encodingByName(name: []const u8) ?*const lx.lxb_encoding_data_t {
    return @as(?*const lx.lxb_encoding_data_t, lx.lxb_encoding_data_by_name(name.ptr, name.len));
}

fn encodingData(id: c_int) *const lx.lxb_encoding_data_t {
    return @as(?*const lx.lxb_encoding_data_t, lx.lxb_encoding_data(@intCast(id))).?;
}

pub fn createEmpty(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const encoding: []const u8 = if (p.has(0)) try p.path(0, "encoding") else "UTF-8";
    if (encodingByName(encoding) == null) return p.valueError(0, "encoding", "must be a valid document encoding");
    const lxml_doc: *c.xmlDoc = dom.createHtmlDoc() orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    lxml_doc.encoding = c.xmlStrdup((try dom.zstr(ctx, encoding)).ptr);
    const i = try dom.instantiateObjectHelper(ctx, "Dom\\HTMLDocument", @ptrCast(lxml_doc), null);
    xml_document.setXmlClass(i.nobj.document.?);
    i.nobj.document.?.private_data = private_data_mod.header(private_data_mod.create());
    return NativeResult.borrowed(.{ .object = i.obj() });
}

// dom_should_register_error_handlers: only when the reports can be seen
fn shouldRegisterErrorHandlers(vm: *VM, options: i64) bool {
    if (options & c.XML_PARSE_NOERROR != 0) return false;
    const user_mask: i64 = if (vm.user_error_handler != null) vm.user_error_handler_mask else 0;
    return libxml.usesInternalErrors(vm) or ((vm.error_reporting_level | user_mask) & libxml.E_WARNING) != 0;
}

fn finishDocument(ctx: *NativeContext, document: *lx.lxb_html_document_t, parser: *lx.lxb_html_parser_t, pctx: *html5_parser.ParseContext, options: i64, dec: *DecodingEncodingCtx, input_name: []const u8) RuntimeError!?struct { doc: *c.xmlDoc, pd: *private_data_mod.PrivateData } {
    const pd = private_data_mod.create();
    const converted = html5_parser.convertDocument(document, options & c.XML_PARSE_COMPACT != 0, options & HTML_NO_DEFAULT_NS == 0, pd);
    html5_parser.copyObservations(parser.tree, &pctx.observations);
    const lxml_doc = converted.doc orelse {
        private_data_mod.destroy(pd);
        const msg = try std.fmt.allocPrint(ctx.allocator, "{s} in {s}", .{ bridgeStatusString(converted.status), input_name });
        defer ctx.allocator.free(msg);
        libxml.ctxErrorMsg(ctx.vm, null, msg);
        return null;
    };
    postProcessHtml5Loading(lxml_doc, options, &pctx.observations);
    lxml_doc.encoding = c.xmlStrdup(dec.decode_data.name);
    return .{ .doc = lxml_doc, .pd = pd };
}

fn makeDocument(ctx: *NativeContext, lxml_doc: *c.xmlDoc, pd: *private_data_mod.PrivateData, quirks: libxml.QuirksMode) RuntimeError!NativeResult {
    const i = try dom.instantiateObjectHelper(ctx, "Dom\\HTMLDocument", @ptrCast(lxml_doc), null);
    xml_document.setXmlClass(i.nobj.document.?);
    i.nobj.document.?.quirks_mode = quirks;
    i.nobj.document.?.private_data = private_data_mod.header(pd);
    return NativeResult.borrowed(.{ .object = i.obj() });
}

fn failOom(ctx: *NativeContext) RuntimeError!NativeResult {
    try dom.throwError(ctx, .invalid_state, true);
    return error.RuntimeError;
}

pub fn createFromString(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const source = try p.str(0, "source");
    const options = if (p.has(1)) try p.long(1, "options") else 0;
    const override_encoding: ?[]const u8 = if (p.has(2) and a[2] != .null) try p.path(2, "overrideEncoding") else null;
    try checkOptionsValidity(ctx, 2, options);

    var app: ApplicationData = .{ .vm = ctx.vm, .input_name = "Entity", .html_no_implied = options & c.HTML_PARSE_NOIMPLIED != 0 };
    var pctx: html5_parser.ParseContext = .{};
    if (shouldRegisterErrorHandlers(ctx.vm, options)) pctx.setErrorCallbacks(tokenizerErrorReporter, treeErrorReporter);
    pctx.application_data = &app;

    var buf_ref: [*]const u8 = source.ptr;
    var source_len = source.len;
    const dec = try allocator.create(DecodingEncodingCtx);
    defer allocator.destroy(dec);
    dec.init();
    if (override_encoding) |oe| {
        const data = encodingByName(oe) orelse return p.valueError(2, "overrideEncoding", "must be a valid document encoding");
        setupParserEncodingManually(buf_ref, data, dec, &app);
    } else {
        setupParserEncodingImplicitly(&buf_ref, &source_len, dec, &app);
    }

    const document: *lx.lxb_html_document_t = @as(?*lx.lxb_html_document_t, lx.lxb_html_document_create()) orelse return failOom(ctx);
    defer _ = lx.lxb_html_document_destroy(document);
    if (lx.lxb_html_document_parse_chunk_begin(document) != lx.LXB_STATUS_OK) return failOom(ctx);
    const parser: *lx.lxb_html_parser_t = @ptrCast(@alignCast(document.*.dom_document.parser.?));
    var st: ParseState = .{ .ctx = &pctx, .document = document, .parser = parser };

    while (source_len > 0) {
        const chunk_size = @min(source_len, dec.encoding_output.len);
        source_len -= chunk_size;
        const buf_end = buf_ref + chunk_size;
        if (!parseDecodeEncodeStep(&st, &buf_ref, buf_end, dec)) return failOom(ctx);
        // the one buffer is a sliding window
        if (app.current_input_characters) |chars| app.current_input_characters = chars + chunk_size;
    }
    if (!parseDecodeEncodeFinish(&st, dec)) return failOom(ctx);
    if (lx.lxb_html_document_parse_chunk_end(document) != lx.LXB_STATUS_OK) return failOom(ctx);
    try dom.checkDeferred(ctx);
    const done = try finishDocument(ctx, document, parser, &pctx, options, dec, app.input_name) orelse {
        try dom.checkDeferred(ctx);
        return dom.false_result;
    };
    return makeDocument(ctx, done.doc, done.pd, pctx.observations.quirks_mode);
}

fn isPlainFilesPath(filename: []const u8) bool {
    var n: usize = 0;
    while (n < filename.len and (std.ascii.isAlphanumeric(filename[n]) or filename[n] == '+' or filename[n] == '-' or filename[n] == '.')) n += 1;
    if (n > 0 and n + 2 < filename.len and filename[n] == ':' and filename[n + 1] == '/' and filename[n + 2] == '/') {
        return std.ascii.eqlIgnoreCase(filename[0..n], "file");
    }
    // rfc 2397's data: has no slashes
    return !std.ascii.startsWithIgnoreCase(filename, "data:");
}

pub fn createFromFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const filename = try p.path(0, "path");
    const options = if (p.has(1)) try p.long(1, "options") else 0;
    const override_encoding: ?[]const u8 = if (p.has(2) and a[2] != .null) try p.path(2, "overrideEncoding") else null;
    // php_libxml_streams_IO_open_wrapper had trouble with these
    if (std.mem.indexOf(u8, filename, "%00") != null) return p.valueError(0, "path", "must not contain percent-encoded NUL bytes");
    try checkOptionsValidity(ctx, 2, options);

    var app: ApplicationData = .{ .vm = ctx.vm, .input_name = filename, .html_no_implied = options & c.HTML_PARSE_NOIMPLIED != 0 };
    var pctx: html5_parser.ParseContext = .{};
    if (shouldRegisterErrorHandlers(ctx.vm, options)) pctx.setErrorCallbacks(tokenizerErrorReporter, treeErrorReporter);
    pctx.application_data = &app;

    const buf = try allocator.alloc(u8, 4096);
    defer allocator.free(buf);
    const dec = try allocator.create(DecodingEncodingCtx);
    defer allocator.destroy(dec);
    dec.init();
    var should_determine_encoding_implicitly = true;
    if (override_encoding) |oe| {
        const data = encodingByName(oe) orelse return p.valueError(2, "overrideEncoding", "must be a valid document encoding");
        should_determine_encoding_implicitly = false;
        setupParserEncodingManually(buf.ptr, data, dec, &app);
    }

    const g = libxml.globals(ctx.vm);
    const context: ?Value = if (g.stream_context == .resource) g.stream_context else null;
    const opened = try filesystem.openStreamValue(ctx, filename, "rb", context);
    const stream_v = opened orelse {
        if (ctx.vm.pending_exception == null) return dom.throwFmt(ctx, "Exception", "Cannot open file '{s}'", .{filename});
        return error.RuntimeError;
    };
    const stream = stream_v.resource;
    stream.retain();
    defer {
        _ = filesystem.closeStream(ctx, stream) catch false;
        ctx.vm.releaseValue(.{ .resource = stream });
    }

    // the charset an http response names
    if (should_determine_encoding_implicitly) if (streams.get(stream)) |s| {
        const charset = @import("../libxml/mime_sniff.zig").charsetFromWrapperData(ctx.allocator, s.wrapperdata) catch null;
        if (charset) |cs| {
            defer ctx.allocator.free(cs);
            if (encodingByName(cs)) |data| {
                should_determine_encoding_implicitly = false;
                setupParserEncodingManually(buf.ptr, data, dec, &app);
            }
        }
    };

    const document: *lx.lxb_html_document_t = @as(?*lx.lxb_html_document_t, lx.lxb_html_document_create()) orelse return failOom(ctx);
    defer _ = lx.lxb_html_document_destroy(document);
    if (lx.lxb_html_document_parse_chunk_begin(document) != lx.LXB_STATUS_OK) return failOom(ctx);
    const parser: *lx.lxb_html_parser_t = @ptrCast(@alignCast(document.*.dom_document.parser.?));
    var st: ParseState = .{ .ctx = &pctx, .document = document, .parser = parser };

    while (true) {
        var read = (try filesystem.streamReadInto(ctx, stream, buf)) orelse 0;
        if (read == 0) break;
        var buf_ref: [*]const u8 = buf.ptr;
        if (should_determine_encoding_implicitly) {
            should_determine_encoding_implicitly = false;
            setupParserEncodingImplicitly(&buf_ref, &read, dec, &app);
        }
        const buf_end = buf_ref + read;
        if (!parseDecodeEncodeStep(&st, &buf_ref, buf_end, dec)) return failOom(ctx);
    }
    if (!parseDecodeEncodeFinish(&st, dec)) return failOom(ctx);
    if (lx.lxb_html_document_parse_chunk_end(document) != lx.LXB_STATUS_OK) return failOom(ctx);
    try dom.checkDeferred(ctx);
    const done = try finishDocument(ctx, document, parser, &pctx, options, dec, filename) orelse {
        try dom.checkDeferred(ctx);
        return dom.false_result;
    };

    if (isPlainFilesPath(filename)) {
        // php's opened_path: the absolute path the plain wrapper opened
        const local = if (std.ascii.startsWithIgnoreCase(filename, "file://")) filename["file://".len..] else filename;
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const opened_path = paths.expand(&path_buf, local) orelse local;
        const opened_z = try dom.zstr(ctx, opened_path);
        var converted = c.xmlPathToURI(opened_z.ptr) orelse {
            c.xmlFreeDoc(done.doc);
            private_data_mod.destroy(done.pd);
            return failOom(ctx);
        };
        if (!std.mem.startsWith(u8, span(converted), "file:/")) {
            const buffer = c.xmlStrdup("file://");
            const new_buffer = c.xmlStrcat(buffer, converted);
            c.xmlFree.?(converted);
            done.doc.URL = new_buffer;
        } else {
            if (builtin.os.tag == .windows) converted = dom.fixFilePath(converted);
            done.doc.URL = converted;
        }
    } else {
        done.doc.URL = c.xmlStrdup((try dom.zstr(ctx, filename)).ptr);
    }
    return makeDocument(ctx, done.doc, done.pd, pctx.observations.quirks_mode);
}

// ---------------------------------------------------------------- saving

// dom_output_ctx
const OutputCtx = struct {
    encoding_data: *const lx.lxb_encoding_data_t,
    encode: *lx.lxb_encoding_encode_t,
    decode: *lx.lxb_encoding_decode_t,
    codepoints: [*]lx.lxb_codepoint_t,
    encoding_output: [*]u8,
    output_data: *anyopaque,
    write_output: *const fn (*anyopaque, []const u8) bool,
};

fn writeOutputList(data: *anyopaque, buf: []const u8) bool {
    const list: *std.ArrayListUnmanaged(u8) = @ptrCast(@alignCast(data));
    list.appendSlice(allocator, buf) catch return false;
    return true;
}

const StreamOutput = struct { ctx: *NativeContext, stream: *PhpObject };

fn writeOutputStream(data: *anyopaque, buf: []const u8) bool {
    const so: *StreamOutput = @ptrCast(@alignCast(data));
    const n = filesystem.streamWrite(so.ctx, so.stream, buf) catch return false;
    return n != null;
}

// dom_saveHTML_write_string_len_utf8_output: validates, replacing bad bytes
fn writeUtf8Output(data: *anyopaque, buf: []const u8) html5_serializer.Error!void {
    const out: *OutputCtx = @ptrCast(@alignCast(data));
    out.decode.status = lx.LXB_STATUS_OK;
    var buf_ref: [*c]const u8 = buf.ptr;
    var last_output: [*c]const u8 = buf_ref;
    const buf_end: [*c]const u8 = buf.ptr + buf.len;
    while (buf_ref != buf_end) {
        const backup = buf_ref;
        const codepoint = lx.lxb_encoding_decode_utf_8_single(out.decode, &buf_ref, buf_end);
        if (codepoint > lx.LXB_ENCODING_MAX_CODEPOINT) {
            if (!out.write_output(out.output_data, last_output[0 .. @intFromPtr(backup) - @intFromPtr(last_output)])) return error.WriteFailed;
            if (codepoint == lx.LXB_ENCODING_DECODE_CONTINUE) {
                out.decode.status = lx.LXB_STATUS_CONTINUE;
                return;
            }
            if (!out.write_output(out.output_data, replacement_bytes)) return error.WriteFailed;
            last_output = buf_ref;
        }
    }
    if (buf_ref != last_output) {
        if (!out.write_output(out.output_data, last_output[0 .. @intFromPtr(buf_ref) - @intFromPtr(last_output)])) return error.WriteFailed;
    }
}

// dom_saveHTML_write_string_len: through the document's encoding
fn writeEncodedOutput(data: *anyopaque, buf: []const u8) html5_serializer.Error!void {
    const out: *OutputCtx = @ptrCast(@alignCast(data));
    var buf_ref: [*c]const u8 = buf.ptr;
    const buf_end: [*c]const u8 = buf.ptr + buf.len;
    while (true) {
        const decode_status = lx.lxb_encoding_decode_utf_8(out.decode, &buf_ref, buf_end);
        var codepoints_ref: [*c]const lx.lxb_codepoint_t = out.codepoints;
        const codepoints_end = codepoints_ref + lx.lxb_encoding_decode_buf_used_noi(out.decode);
        while (true) {
            const encode_status = out.encoding_data.encode.?(out.encode, &codepoints_ref, codepoints_end);
            if (!out.write_output(out.output_data, out.encoding_output[0..lx.lxb_encoding_encode_buf_used_noi(out.encode)])) return error.WriteFailed;
            lx.lxb_encoding_encode_buf_used_set_noi(out.encode, 0);
            if (encode_status != lx.LXB_STATUS_SMALL_BUFFER) break;
        }
        lx.lxb_encoding_decode_buf_used_set_noi(out.decode, 0);
        if (decode_status != lx.LXB_STATUS_SMALL_BUFFER) break;
    }
}

// dom_common_save
fn commonSave(output_data: *anyopaque, write_output: *const fn (*anyopaque, []const u8) bool, intern: *DomObject, docp: *const c.xmlDoc, node: *const c.xmlNode) bool {
    const decoding_data = encodingData(lx.LXB_ENCODING_UTF_8);
    const encoding_name = span(docp.encoding);
    const encoding_data = encodingByName(encoding_name) orelse decoding_data;
    var encode = std.mem.zeroes(lx.lxb_encoding_encode_t);
    var decode = std.mem.zeroes(lx.lxb_encoding_decode_t);
    const encoding_output = allocator.alloc(u8, 4096) catch return false;
    defer allocator.free(encoding_output);
    const codepoints = allocator.alloc(lx.lxb_codepoint_t, 4096) catch return false;
    defer allocator.free(codepoints);
    _ = lx.lxb_encoding_encode_init_noi(&encode, encoding_data, encoding_output.ptr, encoding_output.len);
    _ = lx.lxb_encoding_decode_init_noi(&decode, decoding_data, codepoints.ptr, codepoints.len);
    const utf8_out = encoding_data.encoding == lx.LXB_ENCODING_UTF_8;
    if (utf8_out) {
        _ = lx.lxb_encoding_encode_replace_set_noi(&encode, @constCast(replacement_bytes), replacement_bytes.len);
    } else {
        // when the encoding has no replacement of its own
        _ = lx.lxb_encoding_encode_replace_set_noi(&encode, @constCast("?"), 1);
    }
    _ = lx.lxb_encoding_decode_replace_set_noi(&decode, &replacement_codepoint, 1);
    var out: OutputCtx = .{
        .encoding_data = encoding_data,
        .encode = &encode,
        .decode = &decode,
        .codepoints = codepoints.ptr,
        .encoding_output = encoding_output.ptr,
        .output_data = output_data,
        .write_output = write_output,
    };
    const sctx: html5_serializer.Context = .{
        .write = if (utf8_out) writeUtf8Output else writeEncodedOutput,
        .application_data = &out,
        .private_data = private_data_mod.fromDocument(intern.nobj.document),
    };
    html5_serializer.serializeOuter(&sctx, node) catch return false;
    _ = lx.lxb_encoding_decode_finish_noi(&decode);
    if (lx.lxb_encoding_decode_buf_used_noi(&decode) != 0) {
        var codepoints_ref: [*c]const lx.lxb_codepoint_t = codepoints.ptr;
        _ = encoding_data.encode.?(&encode, &codepoints_ref, codepoints_ref + lx.lxb_encoding_decode_buf_used_noi(&decode));
        if (!write_output(output_data, encoding_output[0..lx.lxb_encoding_encode_buf_used_noi(&encode)])) return false;
    }
    _ = lx.lxb_encoding_encode_finish_noi(&encode);
    if (lx.lxb_encoding_encode_buf_used_noi(&encode) != 0) {
        if (!write_output(output_data, encoding_output[0..lx.lxb_encoding_encode_buf_used_noi(&encode)])) return false;
    }
    return true;
}

pub fn saveHtmlFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const file = try p.path(0, "filename");
    if (file.len == 0) return p.valueError(0, "filename", "must not be empty");
    const g = libxml.globals(ctx.vm);
    const context: ?Value = if (g.stream_context == .resource) g.stream_context else null;
    const opened = try filesystem.openStreamValue(ctx, file, "wb", context);
    const stream_v = opened orelse return dom.false_result;
    const stream = stream_v.resource;
    stream.retain();
    defer ctx.vm.releaseValue(.{ .resource = stream });
    const self = dom.getThisObj(ctx) catch |err| {
        _ = filesystem.closeStream(ctx, stream) catch false;
        return err;
    };
    var so: StreamOutput = .{ .ctx = ctx, .stream = stream };
    if (!commonSave(&so, writeOutputStream, self.intern, @ptrCast(self.node), self.node)) {
        _ = filesystem.closeStream(ctx, stream) catch false;
        return dom.false_result;
    }
    const bytes = streams.tell(ctx, stream) catch 0;
    _ = filesystem.closeStream(ctx, stream) catch false;
    return dom.longResult(bytes);
}

pub fn saveHtml(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const nodep = try p.objectOrNull(0, "node", "Dom\\Node");
    const self = try dom.getThisObj(ctx);
    const docp: *c.xmlDoc = @ptrCast(self.node);
    var node: *const c.xmlNode = self.node;
    if (nodep) |n_obj| {
        const n = (try dom.getObj(ctx, n_obj)).node;
        if (n.doc != docp) {
            try dom.throwError(ctx, .wrong_document, true);
            return error.RuntimeError;
        }
        node = n;
    }
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    defer buf.deinit(allocator);
    _ = commonSave(&buf, writeOutputList, self.intern, docp, node);
    return dom.strResult(ctx, buf.items);
}

// ---------------------------------------------------------------- properties

pub fn encodingWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const docp: *c.xmlDoc = @ptrCast(try dom.propNode(ctx, i));
    const s: []const u8 = if (newval == .string) newval.string.bytes() else "";
    const data = encodingByName(s) orelse return dom.throwFmt(ctx, "ValueError", "Invalid document encoding", .{});
    if (docp.encoding != null) c.xmlFree.?(@ptrCast(@constCast(docp.encoding)));
    docp.encoding = c.xmlStrdup(data.name);
}

fn elementReadRaw(docp: *const c.xmlDoc, accept: *const fn ([]const u8) bool) ?*c.xmlNode {
    const root: *c.xmlNode = c.xmlDocGetRootElement(docp) orelse return null;
    if (!(nsc.isFast(root, nsc.html_token) and std.mem.eql(u8, span(root.name), "html"))) return null;
    var cur: ?*c.xmlNode = root.children;
    while (cur) |cn| : (cur = cn.next) {
        if (cn.type == c.XML_ELEMENT_NODE and nsc.isFast(cn, nsc.html_token) and accept(span(cn.name))) return cn;
    }
    return null;
}

fn acceptBodyName(name: []const u8) bool {
    return std.mem.eql(u8, name, "body") or std.mem.eql(u8, name, "frameset");
}

fn acceptHeadName(name: []const u8) bool {
    return std.mem.eql(u8, name, "head");
}

// https://html.spec.whatwg.org/#dom-document-body
pub fn bodyRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp: *c.xmlDoc = @ptrCast(try dom.propNode(ctx, i));
    return dom.createNullableObject(ctx, elementReadRaw(docp, acceptBodyName), i);
}

// https://html.spec.whatwg.org/#dom-document-head
pub fn headRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp: *c.xmlDoc = @ptrCast(try dom.propNode(ctx, i));
    return dom.createNullableObject(ctx, elementReadRaw(docp, acceptHeadName), i);
}

pub fn bodyWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const docp: *c.xmlDoc = @ptrCast(try dom.propNode(ctx, i));
    if (newval == .object) if (dom.getNode(dom.intern(newval.object))) |newval_node| {
        // the property's type puts it in the html namespace
        if (acceptBodyName(span(newval_node.name))) {
            const current_body = elementReadRaw(docp, acceptBodyName);
            if (current_body == newval_node) return;
            if (current_body) |cb| {
                _ = @import("document.zig").adoptNode(newval_node, i, docp);
                if (@as(?*c.xmlNode, c.xmlReplaceNode(cb, newval_node))) |old| {
                    if (old._private == null) libxml.nodeFreeResource(old);
                }
                return;
            }
            const root: *c.xmlNode = c.xmlDocGetRootElement(docp) orelse {
                try dom.throwErrorMsg(ctx, .hierarchy_request, "A body can only be set if there is a document element", true);
                return error.RuntimeError;
            };
            _ = @import("document.zig").adoptNode(newval_node, i, docp);
            _ = c.xmlAddChild(root, newval_node);
            return;
        }
    };
    try dom.throwErrorMsg(ctx, .hierarchy_request, "The new body must either be a body or a frameset tag", true);
    return error.RuntimeError;
}

// https://dom.spec.whatwg.org/#concept-child-text-content
fn childTextContent(ctx: *NativeContext, node: *const c.xmlNode) RuntimeError![]u8 {
    var content: std.ArrayListUnmanaged(u8) = .empty;
    errdefer content.deinit(ctx.allocator);
    var text: ?*c.xmlNode = node.children;
    while (text) |t| : (text = t.next) {
        if ((t.type == c.XML_TEXT_NODE or t.type == c.XML_CDATA_SECTION_NODE) and t.content != null) try content.appendSlice(ctx.allocator, span(t.content));
    }
    return content.toOwnedSlice(ctx.allocator);
}

// https://html.spec.whatwg.org/#the-title-element-2
fn titleElement(doc: *const c.xmlDoc) ?*c.xmlNode {
    var node: ?*c.xmlNode = doc.children;
    while (node) |n| {
        if (n.type == c.XML_ELEMENT_NODE and nsc.isFast(n, nsc.html_token) and std.mem.eql(u8, span(n.name), "title")) return n;
        node = dom.nextInTreeOrder(n, null);
    }
    return null;
}

// a direct child of the svg element, where html's is the first in the tree
fn svgTitleElement(svg: *c.xmlNode) ?*c.xmlNode {
    var cur: ?*c.xmlNode = svg.children;
    while (cur) |cn| : (cur = cn.next) {
        if (cn.type == c.XML_ELEMENT_NODE and nsc.isFast(cn, nsc.svg_token) and std.mem.eql(u8, span(cn.name), "title")) return cn;
    }
    return null;
}

// https://html.spec.whatwg.org/#document.title
pub fn titleRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp: *c.xmlDoc = @ptrCast(try dom.propNode(ctx, i));
    const root: *c.xmlNode = c.xmlDocGetRootElement(docp) orelse return dom.ownedString(ctx, "");
    var value: []u8 = &.{};
    defer ctx.allocator.free(value);
    if (nsc.isFast(root, nsc.svg_token) and std.mem.eql(u8, span(root.name), "svg")) {
        if (svgTitleElement(root)) |t| value = try childTextContent(ctx, t);
    } else if (titleElement(docp)) |t| {
        value = try childTextContent(ctx, t);
    }
    return dom.ownedString(ctx, infra.stripAndCollapseAsciiWhitespace(value));
}

fn stringReplaceAll(ctx: *NativeContext, docp: *c.xmlDoc, el: *c.xmlNode, v: Value) RuntimeError!void {
    dom.removeAllChildren(el);
    const z = try dom.zstr(ctx, if (v == .string) v.string.bytes() else "");
    _ = c.xmlAddChild(el, c.xmlNewDocText(docp, z.ptr));
}

pub fn titleWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const docp: *c.xmlDoc = @ptrCast(try dom.propNode(ctx, i));
    const root: *c.xmlNode = c.xmlDocGetRootElement(docp) orelse return;
    if (nsc.isFast(root, nsc.svg_token) and std.mem.eql(u8, span(root.name), "svg")) {
        var el = svgTitleElement(root);
        if (el == null) {
            // in the svg namespace, without a prefix
            var ns: ?*c.xmlNs = root.ns;
            if (ns.?.prefix != null) ns = nsc.getNs(nsc.getNsMapper(i), "", nsc.DOM_SVG_NS_URI);
            const created: *c.xmlNode = c.xmlNewDocNode(docp, ns, "title", null) orelse {
                try dom.throwError(ctx, .invalid_state, true);
                return error.RuntimeError;
            };
            if (root.children == null) {
                root.last = created;
            } else {
                created.next = root.children;
                root.children.*.prev = created;
            }
            root.children = created;
            created.parent = root;
            el = created;
        }
        try stringReplaceAll(ctx, docp, el.?, newval);
    } else if (nsc.isFast(root, nsc.html_token)) {
        const title = titleElement(docp);
        const head = elementReadRaw(docp, acceptHeadName);
        if (title == null and head == null) return;
        var el = title;
        if (el == null) {
            const created: *c.xmlNode = c.xmlNewDocNode(docp, nsc.ensureHtmlNs(nsc.getNsMapper(i)), "title", null) orelse {
                try dom.throwError(ctx, .invalid_state, true);
                return error.RuntimeError;
            };
            _ = c.xmlAddChild(head, created);
            el = created;
        }
        try stringReplaceAll(ctx, docp, el.?, newval);
    }
}
