// php's ext/xml/xml.c: the XMLParser object and the xml_* functions, on the
// expat api compat.zig implements over libxml (php's LIBXML_EXPAT_COMPAT
// build)

const std = @import("std");
const libxml = @import("../libxml/libxml.zig");
const compat = @import("compat.zig");
const html = @import("../html.zig");
const callables = @import("../../runtime/callables.zig");
const vm_mod = @import("../../runtime/vm.zig");
const value_mod = @import("../../runtime/value.zig");
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Args = @import("../string_ports.zig").Args;
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const RuntimeError = vm_mod.RuntimeError;
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const c = libxml.c;
const Str = compat.Str;

const allocator = std.heap.c_allocator;
const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;

const class_name = "XMLParser";

const XML_MAXLEVEL = 255;

// enum php_xml_option
const OPTION_CASE_FOLDING = 1;
const OPTION_TARGET_ENCODING = 2;
const OPTION_SKIP_TAGSTART = 3;
const OPTION_SKIP_WHITE = 4;
const OPTION_PARSE_HUGE = 5;

// a handler's zend_fcall_info_cache: a callable, or a method looked up on
// the object xml_set_object() set (php's fcc with no calling scope)
const Handler = struct {
    callable: Value = .null,
    object: ?*PhpObject = null,
    method: ?[]u8 = null,

    fn initialized(self: Handler) bool {
        return self.callable != .null or self.object != null;
    }

    fn deinit(self: *Handler, vm: ?*VM) void {
        if (vm) |v| {
            v.releaseValue(self.callable);
            if (self.object) |o| v.releaseValue(.{ .object = o });
        }
        if (self.method) |m| allocator.free(m);
        self.* = .{};
    }
};

const handler_names = [_][]const u8{
    "startElementHandler",
    "endElementHandler",
    "characterDataHandler",
    "processingInstructionHandler",
    "defaultHandler",
    "unparsedEntityDeclHandler",
    "notationDeclHandler",
    "externalEntityRefHandler",
    "startNamespaceDeclHandler",
    "endNamespaceDeclHandler",
};

const HandlerKind = enum(u8) {
    start_element,
    end_element,
    character_data,
    processing_instruction,
    default,
    unparsed_entity_decl,
    notation_decl,
    external_entity_ref,
    start_namespace_decl,
    end_namespace_decl,
};

// xml_parser
const XmlParser = struct {
    vm: *VM,
    obj: *PhpObject,
    parser: ?*compat.Parser = null,
    target_encoding: []const u8 = "UTF-8",
    // xml_set_object's object, held
    object: ?*PhpObject = null,
    handlers: [handler_names.len]Handler = @splat(.{}),
    // xml_parse_into_struct's arrays, held
    data: ?*PhpArray = null,
    info: ?*PhpArray = null,
    level: c_int = 0,
    toffset: c_int = 0,
    curtag: c_int = 0,
    ctag_index: i64 = 0,
    ltags: ?[]?Value.String = null,
    lastwasopen: bool = false,
    skipwhite: bool = false,
    isparsing: bool = false,
    parsehuge: bool = false,
    case_folding: bool = false,

    fn handler(self: *XmlParser, kind: HandlerKind) *Handler {
        return &self.handlers[@backingInt(kind)];
    }
};

fn fetch(obj: *const PhpObject) ?*XmlParser {
    return obj.native.get(XmlParser, .xml_parser);
}

fn label(ctx: *NativeContext) []const u8 {
    return libxml.activeFunction(ctx.vm);
}

fn args(ctx: *NativeContext, a: []const Value) Args {
    return Args.init(ctx, label(ctx), a);
}

fn throwFmt(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, a: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, a);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException(class, msg);
    return error.RuntimeError;
}

fn span(p: Str) []const u8 {
    return libxml.span(p);
}

// zpp "O" with XMLParser: the parser's state
fn parserArg(ctx: *NativeContext, a: []const Value) RuntimeError!*XmlParser {
    const obj = try args(ctx, a).object(0, "parser", class_name);
    return fetch(obj) orelse throwFmt(ctx, "Error", "Invalid XMLParser", .{});
}

// ---------------------------------------------------------------- encodings

const Encoding = struct {
    name: []const u8,
    // the highest code point the target encoding keeps
    max: u32,
};

const encodings = [_]Encoding{
    .{ .name = "ISO-8859-1", .max = 0xff },
    .{ .name = "US-ASCII", .max = 0x7f },
    .{ .name = "UTF-8", .max = 0 },
};

// xml_get_encoding
fn getEncoding(name: []const u8) ?*const Encoding {
    for (&encodings) |*enc| if (std.ascii.eqlIgnoreCase(name, enc.name)) return enc;
    return null;
}

// xml_utf8_decode: utf-8 text in the target encoding, a character it lacks
// as '?'
fn utf8Decode(ctx: *NativeContext, s: []const u8, encoding: []const u8) RuntimeError!Value.String {
    const enc = getEncoding(encoding);
    if (enc == null or enc.?.max == 0) return Value.String.create(ctx.allocator, s) catch error.OutOfMemory;
    var out = std.ArrayListUnmanaged(u8).empty;
    defer out.deinit(ctx.allocator);
    try out.ensureTotalCapacity(ctx.allocator, s.len);
    var pos: usize = 0;
    while (pos < s.len) {
        var ch = html.nextUtf8Char(s, &pos) orelse '?';
        if (ch > 0xff) ch = '?';
        out.appendAssumeCapacity(if (ch > enc.?.max) '?' else @intCast(ch));
    }
    return Value.String.create(ctx.allocator, out.items) catch error.OutOfMemory;
}

// xml_xmlchar_zval: false for no string
fn xmlcharZval(ctx: *NativeContext, s: Str, len: c_int, encoding: []const u8) RuntimeError!Value {
    if (s == null) return .{ .bool = false };
    const bytes = if (len == 0) span(s) else s[0..@intCast(len)];
    return .{ .string = try utf8Decode(ctx, bytes, encoding) };
}

// xml_decode_tag
fn decodeTag(ctx: *NativeContext, parser: *XmlParser, tag: Str) RuntimeError!Value.String {
    const str = try utf8Decode(ctx, span(tag), parser.target_encoding);
    if (parser.case_folding) {
        const bytes = @constCast(str.bytes());
        for (bytes) |*ch| ch.* = std.ascii.toUpper(ch.*);
    }
    return str;
}

// xml_stripped_tag
fn strippedTag(ctx: *NativeContext, tag_name: Value.String, offset: c_int) RuntimeError!Value.String {
    if (offset == 0) {
        tag_name.retain();
        return tag_name;
    }
    const off: usize = @intCast(offset);
    if (off >= tag_name.len) return Value.String.create(ctx.allocator, "") catch error.OutOfMemory;
    return Value.String.create(ctx.allocator, tag_name.bytes()[off..]) catch error.OutOfMemory;
}

// ---------------------------------------------------------------- calling handlers

fn ctxOf(parser: *XmlParser) NativeContext {
    return parser.vm.makeContext(libxml.activeFunction(parser.vm));
}

// xml_handler_aborted
fn aborted(parser: *XmlParser) bool {
    return parser.vm.pending_exception != null or parser.vm.deferred_native_error != null;
}

// zend_call_known_fcc: the handler with the parser first; an exception
// stays pending, a failure is kept for the parse to report
fn callHandler(parser: *XmlParser, h: *Handler, call_args: []Value) Value {
    var ctx = ctxOf(parser);
    const result = blk: {
        if (h.object) |o| break :blk ctx.vm.callMethod(o, h.method.?, call_args);
        break :blk ctx.invokeCallable(h.callable, call_args);
    } catch |err| {
        if (parser.vm.pending_exception == null and parser.vm.deferred_native_error == null) parser.vm.deferred_native_error = err;
        return .undef;
    };
    return result;
}

fn releaseArgs(vm: *VM, call_args: []const Value) void {
    for (call_args[1..]) |v| vm.releaseValue(v);
}

fn userOf(user: ?*anyopaque) *XmlParser {
    return @ptrCast(@alignCast(user.?));
}

// xml_add_to_info
fn addToInfo(ctx: *NativeContext, parser: *XmlParser, name: Value.String) RuntimeError!void {
    const info = parser.info orelse return;
    const k: PhpArray.Key = .{ .string = name };
    var element = info.get(k);
    if (element != .array) {
        const arr = try ctx.createArray();
        try info.set(ctx.allocator, k, .{ .array = arr });
        element = .{ .array = arr };
    }
    try element.array.append(ctx.allocator, .{ .int = parser.curtag });
    parser.curtag += 1;
}

// xml_get_ctag
fn getCtag(parser: *XmlParser) ?*PhpArray {
    const data = parser.data orelse return null;
    const zv = data.get(.{ .int = parser.ctag_index });
    if (zv != .array) return null;
    return zv.array;
}

fn setStr(ctx: *NativeContext, arr: *PhpArray, comptime k: []const u8, s: Value.String) RuntimeError!void {
    defer s.release();
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed(k) }, .{ .string = s });
}

fn setLit(ctx: *NativeContext, arr: *PhpArray, comptime k: []const u8, comptime v: []const u8) RuntimeError!void {
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed(k) }, .{ .string = Value.String.borrowed(v) });
}

fn setInt(ctx: *NativeContext, arr: *PhpArray, comptime k: []const u8, v: i64) RuntimeError!void {
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed(k) }, .{ .int = v });
}

// the attributes of a start tag, decoded
fn attributesArray(ctx: *NativeContext, parser: *XmlParser, attributes: [*c]const Str) RuntimeError!struct { arr: *PhpArray, count: usize } {
    const arr = try ctx.createArray();
    var count: usize = 0;
    if (attributes != null) {
        var i: usize = 0;
        while (attributes[i] != null) : (i += 2) {
            const att = try decodeTag(ctx, parser, attributes[i]);
            defer att.release();
            const val = try utf8Decode(ctx, span(attributes[i + 1]), parser.target_encoding);
            defer val.release();
            try arr.set(ctx.allocator, .{ .string = att }, .{ .string = val });
            count += 1;
        }
    }
    return .{ .arr = arr, .count = count };
}

fn startElementHandler(user: ?*anyopaque, name: Str, attributes: [*c]const Str) void {
    const parser = userOf(user);
    if (aborted(parser)) return;
    startElement(parser, name, attributes) catch |err| keepFailure(parser, err);
}

fn keepFailure(parser: *XmlParser, err: RuntimeError) void {
    if (parser.vm.pending_exception == null and parser.vm.deferred_native_error == null) parser.vm.deferred_native_error = err;
}

// xml_startElementHandler
fn startElement(parser: *XmlParser, name: Str, attributes: [*c]const Str) RuntimeError!void {
    var ctx = ctxOf(parser);
    parser.level += 1;
    const tag_name = try decodeTag(&ctx, parser, name);
    defer tag_name.release();
    const h = parser.handler(.start_element);
    if (h.initialized()) {
        const stripped = try strippedTag(&ctx, tag_name, parser.toffset);
        const attrs = try attributesArray(&ctx, parser, attributes);
        var call_args = [_]Value{ .{ .object = parser.obj }, .{ .string = stripped }, .{ .array = attrs.arr } };
        attrs.arr.retain();
        defer releaseArgs(parser.vm, &call_args);
        const r = callHandler(parser, h, &call_args);
        VM.retainValue(r);
        parser.vm.releaseValue(r);
    }
    if (parser.data != null and parser.vm.pending_exception == null) {
        if (parser.level <= XML_MAXLEVEL) {
            const tag = try ctx.createArray();
            const stripped = try strippedTag(&ctx, tag_name, parser.toffset);
            try addToInfo(&ctx, parser, stripped);
            try setStr(&ctx, tag, "tag", stripped);
            try setLit(&ctx, tag, "type", "open");
            try setInt(&ctx, tag, "level", parser.level);
            // toffset may change, so the original name is kept
            tag_name.retain();
            parser.ltags.?[@intCast(parser.level - 1)] = tag_name;
            parser.lastwasopen = true;
            const attrs = try attributesArray(&ctx, parser, attributes);
            if (attrs.count > 0) {
                try tag.set(ctx.allocator, .{ .string = Value.String.borrowed("attributes") }, .{ .array = attrs.arr });
            } else {
                ctx.vm.releaseUnheldArray(attrs.arr);
            }
            const data = parser.data.?;
            // an index, not the element: the array may grow
            try data.append(ctx.allocator, .{ .array = tag });
            parser.ctag_index = data.next_int_key - 1;
        } else if (parser.level == XML_MAXLEVEL + 1) {
            try libxml.docref(ctx.vm, libxml.E_WARNING, "Maximum depth exceeded - Results truncated", .{});
        }
    }
}

fn endElementHandler(user: ?*anyopaque, name: Str) void {
    const parser = userOf(user);
    if (aborted(parser)) return;
    endElement(parser, name) catch |err| keepFailure(parser, err);
}

// xml_endElementHandler
fn endElement(parser: *XmlParser, name: Str) RuntimeError!void {
    var ctx = ctxOf(parser);
    const tag_name = try decodeTag(&ctx, parser, name);
    defer tag_name.release();
    const h = parser.handler(.end_element);
    if (h.initialized()) {
        var call_args = [_]Value{ .{ .object = parser.obj }, .{ .string = try strippedTag(&ctx, tag_name, parser.toffset) } };
        defer releaseArgs(parser.vm, &call_args);
        const r = callHandler(parser, h, &call_args);
        VM.retainValue(r);
        parser.vm.releaseValue(r);
    }
    if (parser.data != null and parser.vm.pending_exception == null) {
        if (parser.lastwasopen) {
            if (getCtag(parser)) |zv| try setLit(&ctx, zv, "type", "complete");
        } else {
            const stripped = try strippedTag(&ctx, tag_name, parser.toffset);
            try addToInfo(&ctx, parser, stripped);
            const tag = try ctx.createArray();
            try setStr(&ctx, tag, "tag", stripped);
            try setLit(&ctx, tag, "type", "close");
            try setInt(&ctx, tag, "level", parser.level);
            try parser.data.?.append(ctx.allocator, .{ .array = tag });
        }
        parser.lastwasopen = false;
    }
    if (parser.ltags) |ltags| if (parser.level >= 1 and parser.level <= XML_MAXLEVEL) {
        const slot = &ltags[@intCast(parser.level - 1)];
        if (slot.*) |s| s.release();
        slot.* = null;
    };
    parser.level -= 1;
}

fn characterDataHandler(user: ?*anyopaque, s: Str, len: c_int) void {
    const parser = userOf(user);
    if (aborted(parser)) return;
    characterData(parser, s, len) catch |err| keepFailure(parser, err);
}

fn appendValue(ctx: *NativeContext, arr: *PhpArray, decoded: []const u8) RuntimeError!bool {
    const k: PhpArray.Key = .{ .string = Value.String.borrowed("value") };
    const myval = arr.get(k);
    if (myval != .string) return false;
    const joined = try std.mem.concat(ctx.allocator, u8, &.{ myval.string.bytes(), decoded });
    defer ctx.allocator.free(joined);
    try arr.setCopiedString(ctx.allocator, k, joined);
    return true;
}

// xml_characterDataHandler
fn characterData(parser: *XmlParser, s: Str, len: c_int) RuntimeError!void {
    var ctx = ctxOf(parser);
    const h = parser.handler(.character_data);
    if (h.initialized()) {
        var call_args = [_]Value{ .{ .object = parser.obj }, try xmlcharZval(&ctx, s, len, parser.target_encoding) };
        defer releaseArgs(parser.vm, &call_args);
        const r = callHandler(parser, h, &call_args);
        VM.retainValue(r);
        parser.vm.releaseValue(r);
    }
    const data = parser.data orelse return;
    if (parser.vm.pending_exception != null) return;
    const decoded = try utf8Decode(&ctx, s[0..@intCast(len)], parser.target_encoding);
    defer decoded.release();
    var doprint = false;
    if (parser.skipwhite) {
        for (decoded.bytes()) |ch| switch (ch) {
            ' ', '\t', '\n' => {},
            else => {
                doprint = true;
                break;
            },
        };
    }
    if (parser.lastwasopen) {
        const ctag = getCtag(parser) orelse return;
        // a value the tag already has is appended to
        if (try appendValue(&ctx, ctag, decoded.bytes())) return;
        if (doprint or !parser.skipwhite) {
            try ctag.set(ctx.allocator, .{ .string = Value.String.borrowed("value") }, .{ .string = decoded });
        }
        return;
    }
    if (data.entries.items.len > 0) {
        const curtag = data.entries.items[data.entries.items.len - 1].value;
        if (curtag == .array) {
            const mytype = curtag.array.get(.{ .string = Value.String.borrowed("type") });
            if (mytype == .string and std.mem.eql(u8, mytype.string.bytes(), "cdata")) {
                if (try appendValue(&ctx, curtag.array, decoded.bytes())) return;
            }
        }
    }
    if (parser.level <= XML_MAXLEVEL and parser.level > 0 and (doprint or !parser.skipwhite)) {
        const tag = try ctx.createArray();
        const ltag = parser.ltags.?[@intCast(parser.level - 1)] orelse Value.String.borrowed("");
        const stripped = try strippedTag(&ctx, ltag, parser.toffset);
        try addToInfo(&ctx, parser, stripped);
        try setStr(&ctx, tag, "tag", stripped);
        try tag.set(ctx.allocator, .{ .string = Value.String.borrowed("value") }, .{ .string = decoded });
        try setLit(&ctx, tag, "type", "cdata");
        try setInt(&ctx, tag, "level", parser.level);
        try data.append(ctx.allocator, .{ .array = tag });
    } else if (parser.level == XML_MAXLEVEL + 1) {
        try libxml.docref(ctx.vm, libxml.E_WARNING, "Maximum depth exceeded - Results truncated", .{});
    }
}

// the handlers that only call the user's: each string argument decoded
fn simpleHandler(parser: *XmlParser, kind: HandlerKind, strs: []const Str, lens: []const c_int) void {
    const h = parser.handler(kind);
    if (!h.initialized()) return;
    var ctx = ctxOf(parser);
    var call_args: [6]Value = undefined;
    call_args[0] = .{ .object = parser.obj };
    var n: usize = 1;
    defer releaseArgs(parser.vm, call_args[0..n]);
    for (strs, 0..) |s, i| {
        call_args[n] = xmlcharZval(&ctx, s, if (i < lens.len) lens[i] else 0, parser.target_encoding) catch |err| return keepFailure(parser, err);
        n += 1;
    }
    const r = callHandler(parser, h, call_args[0..n]);
    VM.retainValue(r);
    parser.vm.releaseValue(r);
}

fn processingInstructionHandler(user: ?*anyopaque, target: Str, data: Str) void {
    simpleHandler(userOf(user), .processing_instruction, &.{ target, data }, &.{});
}

fn defaultHandler(user: ?*anyopaque, s: Str, len: c_int) void {
    simpleHandler(userOf(user), .default, &.{s}, &.{len});
}

fn unparsedEntityDeclHandler(user: ?*anyopaque, entity_name: Str, base: Str, system_id: Str, public_id: Str, notation_name: Str) void {
    simpleHandler(userOf(user), .unparsed_entity_decl, &.{ entity_name, base, system_id, public_id, notation_name }, &.{});
}

fn notationDeclHandler(user: ?*anyopaque, notation_name: Str, base: Str, system_id: Str, public_id: Str) void {
    simpleHandler(userOf(user), .notation_decl, &.{ notation_name, base, system_id, public_id }, &.{});
}

fn startNamespaceDeclHandler(user: ?*anyopaque, prefix: Str, uri: Str) void {
    simpleHandler(userOf(user), .start_namespace_decl, &.{ prefix, uri }, &.{});
}

fn endNamespaceDeclHandler(user: ?*anyopaque, prefix: Str) void {
    simpleHandler(userOf(user), .end_namespace_decl, &.{prefix}, &.{});
}

// xml_externalEntityRefHandler: the handler's result, as an int, says
// whether parsing goes on
fn externalEntityRefHandler(cparser: *compat.Parser, open_entity_names: Str, base: Str, system_id: Str, public_id: Str) c_int {
    const parser = userOf(cparser.user);
    const h = parser.handler(.external_entity_ref);
    if (!h.initialized()) return 0;
    var ctx = ctxOf(parser);
    var call_args: [5]Value = undefined;
    call_args[0] = .{ .object = parser.obj };
    var n: usize = 1;
    defer releaseArgs(parser.vm, call_args[0..n]);
    for ([_]Str{ open_entity_names, base, system_id, public_id }) |s| {
        call_args[n] = xmlcharZval(&ctx, s, 0, parser.target_encoding) catch |err| {
            keepFailure(parser, err);
            return 0;
        };
        n += 1;
    }
    const r = callHandler(parser, h, call_args[0..n]);
    VM.retainValue(r);
    defer parser.vm.releaseValue(r);
    if (r == .undef) return 0;
    return @truncate(Value.toInt(r));
}

// ---------------------------------------------------------------- parsing

// xml_parse_helper
fn parseHelper(parser: *XmlParser, data: []const u8, is_final: bool) c_int {
    const p = parser.parser.?;
    // libxml2's own limits: XML_PARSE_HUGE and the dictionary limit
    if (parser.parsehuge) {
        p.parser.options |= c.XML_PARSE_HUGE;
        _ = c.xmlDictSetLimit(p.parser.dict, 0);
    } else {
        p.parser.options &= ~@as(c_int, c.XML_PARSE_HUGE);
        _ = c.xmlDictSetLimit(p.parser.dict, c.XML_MAX_DICTIONARY_LIMIT);
    }
    parser.isparsing = true;
    defer parser.isparsing = false;
    return compat.parse(p, data, is_final);
}

// the failure a handler left (an exception stays pending for the vm)
fn finishParse(ctx: *NativeContext) RuntimeError!void {
    if (ctx.vm.deferred_native_error) |err| {
        ctx.vm.deferred_native_error = null;
        if (ctx.vm.pending_exception == null) return err;
    }
}

// ---------------------------------------------------------------- object lifetime

fn freeLtags(parser: *XmlParser) void {
    const ltags = parser.ltags orelse return;
    for (ltags) |slot| if (slot) |s| s.release();
    allocator.free(ltags);
    parser.ltags = null;
}

// xml_parser_free_obj
fn destroy(vm: ?*VM, obj: *PhpObject) void {
    const parser = fetch(obj) orelse return;
    obj.native = .{};
    if (vm) |v| {
        if (parser.info) |i| v.releaseValue(.{ .array = i });
        if (parser.data) |d| v.releaseValue(.{ .array = d });
    }
    if (parser.parser) |p| compat.parserFree(p);
    freeLtags(parser);
    for (&parser.handlers) |*h| h.deinit(vm);
    if (parser.object) |o| if (vm) |v| v.releaseValue(.{ .object = o });
    allocator.destroy(parser);
}

fn cleanupHook(_: *PhpObject) bool {
    return true;
}

fn freeHook(vm: *VM, obj: *PhpObject) void {
    destroy(vm, obj);
}

pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled or obj.native.kind != .xml_parser) continue;
        destroy(null, obj);
    }
}

// xml_parser_get_gc: the object and the handlers' callables
fn gcEdges(obj: *PhpObject, out: *std.ArrayListUnmanaged(Value), a: std.mem.Allocator) void {
    const parser = fetch(obj) orelse return;
    if (parser.object) |o| out.append(a, .{ .object = o }) catch {};
    for (parser.handlers) |h| {
        if (h.callable != .null) out.append(a, h.callable) catch {};
        if (h.object) |o| out.append(a, .{ .object = o }) catch {};
    }
    if (parser.data) |d| out.append(a, .{ .array = d }) catch {};
    if (parser.info) |i| out.append(a, .{ .array = i }) catch {};
}

// ---------------------------------------------------------------- functions

// php_xml_parser_create_impl
fn createImpl(ctx: *NativeContext, a: []const Value, ns_support: bool) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const encoding_param = try p.strOrNull(0, "encoding");
    var ns_param: ?[]const u8 = null;
    if (ns_support) ns_param = try p.optStr(1, "separator", ":");
    var encoding: []const u8 = "UTF-8";
    if (encoding_param) |e| {
        // an empty encoding is detected from the document, which libxml
        // does in any case
        if (e.len == 0) {} else if (std.ascii.eqlIgnoreCase(e, "ISO-8859-1")) {
            encoding = "ISO-8859-1";
        } else if (std.ascii.eqlIgnoreCase(e, "UTF-8")) {
            encoding = "UTF-8";
        } else if (std.ascii.eqlIgnoreCase(e, "US-ASCII")) {
            encoding = "US-ASCII";
        } else {
            return throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($encoding) is not a supported source encoding", .{label(ctx)});
        }
    }
    const obj = try ctx.createObject(class_name);
    const parser = allocator.create(XmlParser) catch return error.OutOfMemory;
    parser.* = .{ .vm = ctx.vm, .obj = obj };
    obj.native = .{ .kind = .xml_parser, .ptr = @intFromPtr(parser) };
    // the separator is a single character, as expat takes it
    const sep: ?[]const u8 = if (ns_param) |s| s[0..@min(s.len, 1)] else null;
    parser.parser = compat.parserCreate(null, sep);
    if (parser.parser) |cp| {
        cp.user = parser;
    }
    parser.target_encoding = encoding;
    parser.case_folding = true;
    return NativeResult.borrowed(.{ .object = obj });
}

fn xmlParserCreate(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return createImpl(ctx, a, false);
}

fn xmlParserCreateNs(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return createImpl(ctx, a, true);
}

// the declared name of a method the class has, or null
fn findMethod(vm: *VM, obj: *PhpObject, name: []const u8) ?[]const u8 {
    const full = vm.resolveMethod(obj.class_name, name) catch return null;
    const sep = std.mem.lastIndexOf(u8, full, "::") orelse return full;
    return full[sep + 2 ..];
}

// php_xml_check_string_method_arg: a method of the object xml_set_object()
// set; an empty name unsets the handler
fn checkStringMethodArg(ctx: *NativeContext, arg_num: usize, pname: []const u8, object: ?*PhpObject, method_name: []const u8, out: *Handler) RuntimeError!bool {
    if (method_name.len == 0) return true;
    const o = object orelse {
        if (arg_num != 0) _ = throwFmt(ctx, "ValueError", "{s}(): Argument #{d} (${s}) an object must be set via xml_set_object() to be able to lookup method", .{ label(ctx), arg_num, pname }) catch {};
        return false;
    };
    const declared = findMethod(ctx.vm, o, method_name) orelse {
        if (arg_num != 0) _ = throwFmt(ctx, "ValueError", "{s}(): Argument #{d} (${s}) method {s}::{s}() does not exist", .{ label(ctx), arg_num, pname, ctx.vm.declaredClassName(o.class_name), method_name }) catch {};
        return false;
    };
    o.retain();
    out.* = .{ .object = o, .method = allocator.dupe(u8, declared) catch return error.OutOfMemory };
    return true;
}

const ArgKind = enum { callable, null_, string, other };

fn classifyHandlerArg(ctx: *NativeContext, v: Value) RuntimeError!ArgKind {
    if (v == .null) return .null_;
    const r = try callables.resolveCallback(ctx.vm, v, .{});
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (r == .callee) return .callable;
    // zpp "S" takes a scalar as a string unless the call is strict
    return switch (v) {
        .string => .string,
        .int, .float, .bool => if (ctx.vm.topFrameStrict()) .other else .string,
        else => .other,
    };
}

fn stringOf(ctx: *NativeContext, v: Value) RuntimeError![]const u8 {
    return ctx.vm.valueToString(v);
}

fn handlerFrom(v: Value) Handler {
    VM.retainValue(v);
    return .{ .callable = v };
}

fn deprecatedNonCallable(ctx: *NativeContext) RuntimeError!void {
    try libxml.docref(ctx.vm, libxml.E_DEPRECATED, "Passing non-callable strings is deprecated since 8.4", .{});
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
}

// xml_set_handler: the old handler goes, the new one (if any) is kept
fn setHandler(vm: *VM, slot: *Handler, new: Handler) void {
    slot.deinit(vm);
    slot.* = new;
}

// xml_set_element_handler
fn xmlSetElementHandler(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    const start_v = if (a.len > 1) a[1] else Value.null;
    const end_v = if (a.len > 2) a[2] else Value.null;
    const start_kind = try classifyHandlerArg(ctx, start_v);
    const end_kind = try classifyHandlerArg(ctx, end_v);
    if (start_kind == .other or end_kind == .other) {
        // php's last parse ("Ozz") blames the start handler unless it is
        // null or a string
        if (start_v != .null and start_v != .string) return throwFmt(ctx, "TypeError", "{s}(): Argument #2 ($start_handler) must be of type callable|string|null", .{label(ctx)});
        return throwFmt(ctx, "TypeError", "{s}(): Argument #3 ($end_handler) must be of type callable|string|null", .{label(ctx)});
    }
    var start: Handler = .{};
    var end: Handler = .{};
    errdefer {
        start.deinit(ctx.vm);
        end.deinit(ctx.vm);
    }
    if (start_kind == .string or end_kind == .string) try deprecatedNonCallable(ctx);
    if (start_kind == .callable) start = handlerFrom(start_v);
    if (end_kind == .callable) end = handlerFrom(end_v);
    if (start_kind == .string and !try checkStringMethodArg(ctx, 2, "start_handler", parser.object, try stringOf(ctx, start_v), &start)) return error.RuntimeError;
    if (end_kind == .string and !try checkStringMethodArg(ctx, 3, "end_handler", parser.object, try stringOf(ctx, end_v), &end)) return error.RuntimeError;
    if (parser.isparsing) return throwFmt(ctx, "Error", "Cannot change handlers while parsing", .{});
    setHandler(ctx.vm, parser.handler(.start_element), start);
    setHandler(ctx.vm, parser.handler(.end_element), end);
    if (parser.parser) |p| {
        p.h_start_element = startElementHandler;
        p.h_end_element = endElementHandler;
    }
    return NativeResult.scalar(.{ .bool = true });
}

// php_xml_set_handler_parse_callable and XML_SET_HANDLER_PHP_FUNCTION
fn setOneHandler(ctx: *NativeContext, a: []const Value, kind: HandlerKind) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    const v = if (a.len > 1) a[1] else Value.null;
    var h: Handler = .{};
    errdefer h.deinit(ctx.vm);
    switch (try classifyHandlerArg(ctx, v)) {
        .null_ => {},
        .callable => h = handlerFrom(v),
        .string => {
            try deprecatedNonCallable(ctx);
            if (!try checkStringMethodArg(ctx, 2, "handler", parser.object, try stringOf(ctx, v), &h)) return error.RuntimeError;
        },
        .other => return throwFmt(ctx, "TypeError", "{s}(): Argument #2 ($handler) must be of type callable|string|null", .{label(ctx)}),
    }
    if (parser.isparsing) return throwFmt(ctx, "Error", "Cannot change handlers while parsing", .{});
    setHandler(ctx.vm, parser.handler(kind), h);
    if (parser.parser) |p| switch (kind) {
        .character_data => p.h_cdata = characterDataHandler,
        .processing_instruction => p.h_pi = processingInstructionHandler,
        .default => p.h_default = defaultHandler,
        .unparsed_entity_decl => p.h_unparsed_entity_decl = unparsedEntityDeclHandler,
        .notation_decl => p.h_notation_decl = notationDeclHandler,
        .external_entity_ref => p.h_external_entity_ref = externalEntityRefHandler,
        .start_namespace_decl => p.h_start_ns = startNamespaceDeclHandler,
        .end_namespace_decl => p.h_end_ns = endNamespaceDeclHandler,
        else => {},
    };
    return NativeResult.scalar(.{ .bool = true });
}

fn setterFor(comptime kind: HandlerKind) NativeFn {
    return struct {
        fn f(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            return setOneHandler(ctx, a, kind);
        }
    }.f;
}

const handler_setters = [_]struct { HandlerKind, []const u8 }{
    .{ .start_element, "xml_set_element_handler()" },
    .{ .end_element, "xml_set_element_handler()" },
    .{ .character_data, "xml_set_character_data_handler()" },
    .{ .processing_instruction, "xml_set_processing_instruction_handler()" },
    .{ .default, "xml_set_default_handler()" },
    .{ .unparsed_entity_decl, "xml_set_unparsed_entity_decl_handler()" },
    .{ .notation_decl, "xml_set_notation_decl_handler()" },
    .{ .external_entity_ref, "xml_set_external_entity_ref_handler()" },
    .{ .start_namespace_decl, "xml_set_start_namespace_decl_handler()" },
    .{ .end_namespace_decl, "xml_set_end_namespace_decl_handler()" },
};

// xml_set_object: handlers set by method name follow to the new object
fn xmlSetObject(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const parser = try parserArg(ctx, a);
    if (!p.has(1) or a[1] != .object) return p.typeError(1, "object", "object");
    const new_this = a[1].object;
    if (parser.object) |old| {
        for (handler_setters) |hs| {
            const h = parser.handler(hs[0]);
            if (h.object == null or h.object.? != old) continue;
            const method_name = try ctx.allocator.dupe(u8, h.method.?);
            defer ctx.allocator.free(method_name);
            h.deinit(ctx.vm);
            var swapped: Handler = .{};
            if (!try checkStringMethodArg(ctx, 0, "", new_this, method_name, &swapped)) {
                return throwFmt(ctx, "ValueError", "{s}(): Argument #2 ($object) cannot safely swap to object of class {s} as method \"{s}\" does not exist, which was set via {s}", .{ label(ctx), ctx.vm.declaredClassName(new_this.class_name), method_name, hs[1] });
            }
            h.* = swapped;
        }
        ctx.vm.releaseValue(.{ .object = old });
    }
    new_this.retain();
    parser.object = new_this;
    return NativeResult.scalar(.{ .bool = true });
}

// xml_parse
fn xmlParse(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const parser = try parserArg(ctx, a);
    const data = try p.str(1, "data");
    const is_final = try p.boolean(2, "is_final", false);
    if (parser.isparsing) return throwFmt(ctx, "Error", "Parser must not be called recursively", .{});
    const owned = try ctx.allocator.dupe(u8, data);
    defer ctx.allocator.free(owned);
    const ret = parseHelper(parser, owned, is_final);
    try finishParse(ctx);
    return NativeResult.scalar(.{ .int = ret });
}

// xml_parse_into_struct
fn xmlParseIntoStruct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const parser = try parserArg(ctx, a);
    const data = try p.str(1, "data");
    if (parser.isparsing) {
        try libxml.docref(ctx.vm, libxml.E_WARNING, "Parser must not be called recursively", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    const has_info = a.len > 3;
    const info_arr: ?*PhpArray = if (has_info) try ctx.createArray() else null;
    const data_arr = try ctx.createArray();
    // zend_try_array_init: the variables are arrays from the start
    if (info_arr) |i| {
        ctx.setCallerVar(3, a.len, .{ .array = i });
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
    }
    ctx.setCallerVar(2, a.len, .{ .array = data_arr });
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (parser.data) |d| ctx.vm.releaseValue(.{ .array = d });
    data_arr.retain();
    parser.data = data_arr;
    if (info_arr) |i| {
        if (parser.info) |old| ctx.vm.releaseValue(.{ .array = old });
        i.retain();
        parser.info = i;
    }
    parser.level = 0;
    freeLtags(parser);
    parser.ltags = allocator.alloc(?Value.String, XML_MAXLEVEL) catch return error.OutOfMemory;
    @memset(parser.ltags.?, null);
    if (parser.parser) |cp| {
        cp.h_start_element = startElementHandler;
        cp.h_end_element = endElementHandler;
        cp.h_cdata = characterDataHandler;
    }
    const owned = try ctx.allocator.dupe(u8, data);
    defer ctx.allocator.free(owned);
    const ret = parseHelper(parser, owned, true);
    try finishParse(ctx);
    return NativeResult.scalar(.{ .int = ret });
}

fn xmlGetErrorCode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    return NativeResult.scalar(.{ .int = compat.getErrorCode(parser.parser.?) });
}

fn xmlErrorString(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const code = try args(ctx, a).long(0, "error_code");
    // the code is narrowed to an int, as php's cast does
    const narrowed: c_int = @truncate(code);
    return NativeResult.copyString(ctx.allocator, compat.errorString(narrowed)) catch error.OutOfMemory;
}

fn xmlGetCurrentLineNumber(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    return NativeResult.scalar(.{ .int = compat.getCurrentLineNumber(parser.parser.?) });
}

fn xmlGetCurrentColumnNumber(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    return NativeResult.scalar(.{ .int = compat.getCurrentColumnNumber(parser.parser.?) });
}

fn xmlGetCurrentByteIndex(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    return NativeResult.scalar(.{ .int = compat.getCurrentByteIndex(parser.parser.?) });
}

// xml_parser_free: the parser goes with its object
fn xmlParserFree(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    if (parser.isparsing) {
        try libxml.docref(ctx.vm, libxml.E_WARNING, "Parser cannot be freed while it is parsing", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    return NativeResult.scalar(.{ .bool = true });
}

// zval_get_long: an object warns and reads as 1
fn zvalGetLong(ctx: *NativeContext, v: Value) RuntimeError!i64 {
    if (v == .object) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Object of class {s} could not be converted to int", .{v.object.class_name});
        defer ctx.allocator.free(msg);
        try ctx.vm.raiseError(libxml.E_WARNING, msg);
        return 1;
    }
    return Value.toInt(v);
}

// xml_parser_set_option
fn xmlParserSetOption(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const parser = try parserArg(ctx, a);
    const opt = try p.long(1, "option");
    const value = if (a.len > 2) a[2] else Value.null;
    switch (value) {
        .bool, .int, .string => {},
        else => try libxml.docref(ctx.vm, libxml.E_WARNING, "Argument #3 ($value) must be of type string|int|bool, {s} given", .{value.valueName()}),
    }
    switch (opt) {
        OPTION_CASE_FOLDING => parser.case_folding = value.isTruthy(),
        OPTION_SKIP_WHITE => parser.skipwhite = value.isTruthy(),
        OPTION_PARSE_HUGE => {
            // never while libxml uses its internals
            if (parser.isparsing) return throwFmt(ctx, "Error", "Cannot change option XML_OPTION_PARSE_HUGE while parsing", .{});
            parser.parsehuge = value.isTruthy();
        },
        OPTION_SKIP_TAGSTART => {
            const value_long = try zvalGetLong(ctx, value);
            if (value_long < 0 or value_long > std.math.maxInt(c_int)) {
                try libxml.docref(ctx.vm, libxml.E_WARNING, "Argument #3 ($value) must be between 0 and {d} for option XML_OPTION_SKIP_TAGSTART", .{std.math.maxInt(c_int)});
                return NativeResult.scalar(.{ .bool = false });
            }
            parser.toffset = @intCast(value_long);
        },
        OPTION_TARGET_ENCODING => {
            const s = try ctx.vm.valueToString(value);
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            const enc = getEncoding(s) orelse return throwFmt(ctx, "ValueError", "{s}(): Argument #3 ($value) is not a supported target encoding", .{label(ctx)});
            parser.target_encoding = enc.name;
        },
        else => return throwFmt(ctx, "ValueError", "{s}(): Argument #2 ($option) must be a XML_OPTION_* constant", .{label(ctx)}),
    }
    return NativeResult.scalar(.{ .bool = true });
}

// xml_parser_get_option
fn xmlParserGetOption(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const parser = try parserArg(ctx, a);
    const opt = try args(ctx, a).long(1, "option");
    return switch (opt) {
        OPTION_CASE_FOLDING => NativeResult.scalar(.{ .bool = parser.case_folding }),
        OPTION_SKIP_TAGSTART => NativeResult.scalar(.{ .int = parser.toffset }),
        OPTION_SKIP_WHITE => NativeResult.scalar(.{ .bool = parser.skipwhite }),
        OPTION_PARSE_HUGE => NativeResult.scalar(.{ .bool = parser.parsehuge }),
        OPTION_TARGET_ENCODING => NativeResult.copyString(ctx.allocator, parser.target_encoding) catch error.OutOfMemory,
        else => throwFmt(ctx, "ValueError", "{s}(): Argument #2 ($option) must be a XML_OPTION_* constant", .{label(ctx)}),
    };
}

// ---------------------------------------------------------------- registration

// every function runs with libxml set up for this vm
fn wrap(comptime f: NativeFn) NativeFn {
    return struct {
        fn call(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            return f(ctx, a);
        }
    }.call;
}

pub const entries = .{
    .{ "xml_parser_create", wrap(xmlParserCreate) },
    .{ "xml_parser_create_ns", wrap(xmlParserCreateNs) },
    .{ "xml_set_object", wrap(xmlSetObject) },
    .{ "xml_set_element_handler", wrap(xmlSetElementHandler) },
    .{ "xml_set_character_data_handler", wrap(setterFor(.character_data)) },
    .{ "xml_set_processing_instruction_handler", wrap(setterFor(.processing_instruction)) },
    .{ "xml_set_default_handler", wrap(setterFor(.default)) },
    .{ "xml_set_unparsed_entity_decl_handler", wrap(setterFor(.unparsed_entity_decl)) },
    .{ "xml_set_notation_decl_handler", wrap(setterFor(.notation_decl)) },
    .{ "xml_set_external_entity_ref_handler", wrap(setterFor(.external_entity_ref)) },
    .{ "xml_set_start_namespace_decl_handler", wrap(setterFor(.start_namespace_decl)) },
    .{ "xml_set_end_namespace_decl_handler", wrap(setterFor(.end_namespace_decl)) },
    .{ "xml_parse", wrap(xmlParse) },
    .{ "xml_parse_into_struct", wrap(xmlParseIntoStruct) },
    .{ "xml_get_error_code", wrap(xmlGetErrorCode) },
    .{ "xml_error_string", wrap(xmlErrorString) },
    .{ "xml_get_current_line_number", wrap(xmlGetCurrentLineNumber) },
    .{ "xml_get_current_column_number", wrap(xmlGetCurrentColumnNumber) },
    .{ "xml_get_current_byte_index", wrap(xmlGetCurrentByteIndex) },
    .{ "xml_parser_free", wrap(xmlParserFree) },
    .{ "xml_parser_set_option", wrap(xmlParserSetOption) },
    .{ "xml_parser_get_option", wrap(xmlParserGetOption) },
};

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .is_final = true,
        .uncloneable = true,
        .uncomparable = true,
        .no_dynamic_properties = false,
        .construct_refusal = "Cannot directly construct XMLParser, use xml_parser_create() or xml_parser_create_ns() instead",
        .native_cleanup = cleanupHook,
        .native_free = freeHook,
    };
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, class_name, def);
    vm.setNativeGcEdges(.xml_parser, gcEdges);

    const cs = &vm.php_constants;
    inline for (compat.error_constants) |k| try cs.put(a, k[0], .{ .int = k[1] });
    try cs.put(a, "XML_OPTION_CASE_FOLDING", .{ .int = OPTION_CASE_FOLDING });
    try cs.put(a, "XML_OPTION_TARGET_ENCODING", .{ .int = OPTION_TARGET_ENCODING });
    try cs.put(a, "XML_OPTION_SKIP_TAGSTART", .{ .int = OPTION_SKIP_TAGSTART });
    try cs.put(a, "XML_OPTION_SKIP_WHITE", .{ .int = OPTION_SKIP_WHITE });
    try cs.put(a, "XML_OPTION_PARSE_HUGE", .{ .int = OPTION_PARSE_HUGE });
    try cs.put(a, "XML_SAX_IMPL", .{ .string = Value.String.borrowed("libxml") });
}
