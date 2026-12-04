// php's ext/xmlreader/php_xmlreader.c: XMLReader over libxml's text reader,
// its property handlers, the static and instance openers, validation and
// expand() into the dom

const std = @import("std");
const builtin = @import("builtin");
const libxml = @import("../libxml/libxml.zig");
const dom = @import("../dom/php_dom.zig");
const c = libxml.c;
const vm_mod = @import("../../runtime/vm.zig");
const value_mod = @import("../../runtime/value.zig");
const object_properties = @import("../../runtime/object_properties.zig");
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Args = @import("../string_ports.zig").Args;
const native_params = @import("../native_params.zig");
const filesystem = @import("../filesystem.zig");
const streams = @import("../streams.zig");
const platform = @import("../../platform.zig");
const paths = @import("../../paths.zig");
const spl_iterator_classes = @import("../spl_iterator_classes.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeProp = vm_mod.NativeProp;
const RuntimeError = vm_mod.RuntimeError;
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;

const allocator = std.heap.c_allocator;
const class_name = "XMLReader";
const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;

const LOAD_STRING = 0;
const LOAD_FILE = 1;

// xmlreader_object
const Intern = struct {
    ptr: ?*c.xmlTextReader = null,
    // a string's input buffer, which the reader reads from
    input: ?*c.xmlParserInputBuffer = null,
    schema: ?*c.xmlRelaxNG = null,
};

fn fetch(obj: *const PhpObject) ?*Intern {
    return obj.native.get(Intern, .xml_reader);
}

fn ensure(obj: *PhpObject) RuntimeError!*Intern {
    if (fetch(obj)) |i| return i;
    const i = allocator.create(Intern) catch return error.OutOfMemory;
    i.* = .{};
    obj.native = .{ .kind = .xml_reader, .ptr = @intFromPtr(i) };
    return i;
}

// xmlreader_free_resources
fn freeResources(i: *Intern) void {
    if (i.input) |input| {
        c.xmlFreeParserInputBuffer(input);
        i.input = null;
    }
    if (i.ptr) |p| {
        c.xmlFreeTextReader(p);
        i.ptr = null;
    }
    if (i.schema) |s| {
        c.xmlRelaxNGFree(s);
        i.schema = null;
    }
}

fn destroy(vm: ?*VM, obj: *PhpObject) void {
    const i = fetch(obj) orelse return;
    obj.native = .{};
    if (vm) |v| libxml.activate(v);
    freeResources(i);
    allocator.destroy(i);
}

fn cleanupHook(_: *PhpObject) bool {
    return true;
}

fn freeHook(vm: *VM, obj: *PhpObject) void {
    destroy(vm, obj);
}

pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled or obj.native.kind != .xml_reader) continue;
        destroy(null, obj);
    }
}

fn thisObject(ctx: *NativeContext) ?*PhpObject {
    if (ctx.vm.frame_count == 0) return null;
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    return if (v == .object) v.object else null;
}

fn thisIntern(ctx: *NativeContext) RuntimeError!*Intern {
    return ensure(thisObject(ctx) orelse return error.RuntimeError);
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

fn warn(ctx: *NativeContext, comptime fmt: []const u8, a: anytype) RuntimeError!void {
    return libxml.docref(ctx.vm, libxml.E_WARNING, fmt, a);
}

fn zstr(ctx: *NativeContext, bytes: []const u8) RuntimeError![:0]const u8 {
    return ctx.vm.transientZ(bytes);
}

fn span(p: [*c]const u8) []const u8 {
    return libxml.span(p);
}

// zend_argument_must_not_be_empty_error
fn mustNotBeEmpty(ctx: *NativeContext, p: Args, index: usize, name: []const u8) RuntimeError {
    _ = ctx;
    return p.valueError(index, name, "must not be empty");
}

// an xmlChar* the caller frees, as a php string
fn takeXmlString(ctx: *NativeContext, s: [*c]u8) RuntimeError!NativeResult {
    defer c.xmlFree.?(s);
    return NativeResult.copyString(ctx.allocator, span(s)) catch error.OutOfMemory;
}

// ---------------------------------------------------------------- property handlers

const PropType = enum { string, long, bool_ };

const PropHandler = struct {
    name: []const u8,
    read_int: ?*const fn (?*c.xmlTextReader) callconv(.c) c_int = null,
    read_char: ?*const fn (?*c.xmlTextReader) callconv(.c) [*c]const c.xmlChar = null,
    type: PropType,
};

fn intFn(comptime f: anytype) *const fn (?*c.xmlTextReader) callconv(.c) c_int {
    return @ptrCast(&f);
}

fn charFn(comptime f: anytype) *const fn (?*c.xmlTextReader) callconv(.c) [*c]const c.xmlChar {
    return @ptrCast(&f);
}

const prop_handlers = [_]PropHandler{
    .{ .name = "attributeCount", .read_int = intFn(c.xmlTextReaderAttributeCount), .type = .long },
    .{ .name = "baseURI", .read_char = charFn(c.xmlTextReaderConstBaseUri), .type = .string },
    .{ .name = "depth", .read_int = intFn(c.xmlTextReaderDepth), .type = .long },
    .{ .name = "hasAttributes", .read_int = intFn(c.xmlTextReaderHasAttributes), .type = .bool_ },
    .{ .name = "hasValue", .read_int = intFn(c.xmlTextReaderHasValue), .type = .bool_ },
    .{ .name = "isDefault", .read_int = intFn(c.xmlTextReaderIsDefault), .type = .bool_ },
    .{ .name = "isEmptyElement", .read_int = intFn(c.xmlTextReaderIsEmptyElement), .type = .bool_ },
    .{ .name = "localName", .read_char = charFn(c.xmlTextReaderConstLocalName), .type = .string },
    .{ .name = "name", .read_char = charFn(c.xmlTextReaderConstName), .type = .string },
    .{ .name = "namespaceURI", .read_char = charFn(c.xmlTextReaderConstNamespaceUri), .type = .string },
    .{ .name = "nodeType", .read_int = intFn(c.xmlTextReaderNodeType), .type = .long },
    .{ .name = "prefix", .read_char = charFn(c.xmlTextReaderConstPrefix), .type = .string },
    .{ .name = "value", .read_char = charFn(c.xmlTextReaderConstValue), .type = .string },
    .{ .name = "xmlLang", .read_char = charFn(c.xmlTextReaderConstXmlLang), .type = .string },
};

fn findHandler(name: []const u8) ?*const PropHandler {
    for (&prop_handlers) |*h| if (std.mem.eql(u8, h.name, name)) return h;
    return null;
}

// xmlreader_property_reader: the value (a string the caller owns), or an
// exception for an int read before any data
fn propertyReader(ctx: *NativeContext, i: ?*Intern, hnd: *const PropHandler) RuntimeError!Value {
    var retchar: [*c]const u8 = null;
    var retint: c_int = 0;
    if (i) |intern| if (intern.ptr) |p| {
        if (hnd.read_char) |f| {
            retchar = f(p);
        } else if (hnd.read_int) |f| {
            retint = f(p);
            if (retint == -1) return throwFmt(ctx, "Error", "Failed to read property because no XML data has been read yet", .{});
        }
    };
    return switch (hnd.type) {
        .string => .{ .string = Value.String.create(ctx.allocator, if (retchar != null) span(retchar) else "") catch return error.OutOfMemory },
        .bool_ => .{ .bool = retint != 0 },
        .long => .{ .int = retint },
    };
}

fn typeOf(t: PropType) []const u8 {
    return switch (t) {
        .string => "string",
        .long => "int",
        .bool_ => "bool",
    };
}

// the names the handlers answer: written ones are readonly errors
fn propLookup(_: *PhpObject, name: []const u8) ?NativeProp {
    const h = findHandler(name) orelse return null;
    return .{ .declaring = class_name, .type_str = typeOf(h.type), .access = .readonly };
}

fn propGet(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.null);
    const h = findHandler(if (a.len > 0 and a[0] == .string) a[0].string.bytes() else "") orelse return NativeResult.scalar(.null);
    const v = try propertyReader(ctx, fetch(obj), h);
    if (v == .string) return NativeResult.takeString(v.string);
    return NativeResult.scalar(v);
}

fn propSet(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.null);
}

// xmlreader_has_property for isset: a value that reads is set
fn propIsset(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    const obj = thisObject(ctx) orelse return NativeResult.scalar(.{ .bool = false });
    const h = findHandler(if (a.len > 0 and a[0] == .string) a[0].string.bytes() else "") orelse return NativeResult.scalar(.{ .bool = false });
    const v = propertyReader(ctx, fetch(obj), h) catch |err| {
        if (ctx.vm.pending_exception != null) return NativeResult.scalar(.{ .bool = false });
        return err;
    };
    if (v == .string) v.string.release();
    return NativeResult.scalar(.{ .bool = true });
}

// xmlreader_get_debug_info: the object's own properties, then the
// handlers' values (virtual properties, which hold no slot); a read that
// fails is left out and its exception thrown once the view is printed
fn debugInfo(ctx: *NativeContext, obj: *PhpObject, purpose: object_properties.Purpose) RuntimeError!?*PhpArray {
    if (purpose != .debug) return null;
    libxml.activate(ctx.vm);
    const t = try object_properties.ownTable(ctx.vm, obj);
    errdefer ctx.vm.releaseUnheldArray(t);
    var held: ?Value = ctx.vm.takePending();
    defer if (held) |h| {
        if (ctx.vm.pending_exception == null) ctx.vm.setPendingOwned(h) else ctx.vm.stackRelease(h);
    };
    for (&prop_handlers) |*h| {
        const v = propertyReader(ctx, fetch(obj), h) catch |err| {
            if (err == error.OutOfMemory) return err;
            if (ctx.vm.takePending()) |ex| {
                if (held) |old| {
                    if (ex == .object and old == .object) _ = ctx.vm.chainPrevious(ex.object, old.object) catch {};
                    ctx.vm.stackRelease(old);
                }
                held = ex;
            }
            continue;
        };
        defer if (v == .string) v.string.release();
        try t.setCopiedKey(ctx.allocator, h.name, v);
    }
    return t;
}

// ---------------------------------------------------------------- methods

// php_xmlreader_string_arg
fn stringArg(comptime func: anytype, comptime pname: []const u8) NativeFn {
    return struct {
        fn f(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            const p = args(ctx, a);
            const name = try p.str(0, pname);
            if (name.len == 0) return mustNotBeEmpty(ctx, p, 0, pname);
            const i = try thisIntern(ctx);
            const ptr = i.ptr orelse return NativeResult.scalar(.null);
            const retchar = func(ptr, (try zstr(ctx, name)).ptr);
            if (retchar == null) return NativeResult.scalar(.null);
            return takeXmlString(ctx, retchar);
        }
    }.f;
}

// php_xmlreader_no_arg
fn noArg(comptime func: anytype) NativeFn {
    return struct {
        fn f(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
            const i = try thisIntern(ctx);
            const ptr = i.ptr orelse return NativeResult.scalar(.{ .bool = false });
            return NativeResult.scalar(.{ .bool = func(ptr) == 1 });
        }
    }.f;
}

// php_xmlreader_no_arg_string
fn noArgString(comptime func: anytype) NativeFn {
    return struct {
        fn f(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
            const i = try thisIntern(ctx);
            const ptr = i.ptr orelse return NativeResult.literal("");
            const retchar = func(ptr);
            if (retchar == null) return NativeResult.literal("");
            return takeXmlString(ctx, retchar);
        }
    }.f;
}

fn close(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    // the whole reader goes, as a new load rebuilds it anyway
    freeResources(try thisIntern(ctx));
    return NativeResult.scalar(.{ .bool = true });
}

// the int a libxml call takes, narrowed as php's C does
fn narrow(v: i64) c_int {
    return @truncate(v);
}

fn getAttributeNo(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const attr_pos = try args(ctx, a).long(0, "index");
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return NativeResult.scalar(.null);
    const retchar = c.xmlTextReaderGetAttributeNo(ptr, narrow(attr_pos));
    if (retchar == null) return NativeResult.scalar(.null);
    return takeXmlString(ctx, retchar);
}

fn nameAndNs(ctx: *NativeContext, a: []const Value) RuntimeError!struct { name: [:0]const u8, ns: [:0]const u8 } {
    const p = args(ctx, a);
    const name = try p.str(0, "name");
    const ns_uri = try p.str(1, "namespace");
    if (name.len == 0) return mustNotBeEmpty(ctx, p, 0, "name");
    if (ns_uri.len == 0) return mustNotBeEmpty(ctx, p, 1, "namespace");
    return .{ .name = try zstr(ctx, name), .ns = try zstr(ctx, ns_uri) };
}

fn getAttributeNs(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const n = try nameAndNs(ctx, a);
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return NativeResult.scalar(.null);
    const retchar = c.xmlTextReaderGetAttributeNs(ptr, n.name.ptr, n.ns.ptr);
    if (retchar == null) return NativeResult.scalar(.null);
    return takeXmlString(ctx, retchar);
}

fn getParserProperty(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const property = try p.long(0, "property");
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return throwFmt(ctx, "Error", "Cannot access parser properties before loading data", .{});
    const retval = c.xmlTextReaderGetParserProp(ptr, narrow(property));
    if (retval == -1) return p.valueError(0, "property", "must be a valid parser property");
    return NativeResult.scalar(.{ .bool = retval != 0 });
}

fn moveToAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const name = try p.str(0, "name");
    if (name.len == 0) return mustNotBeEmpty(ctx, p, 0, "name");
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = c.xmlTextReaderMoveToAttribute(ptr, (try zstr(ctx, name)).ptr) == 1 });
}

fn moveToAttributeNo(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const attr_pos = try args(ctx, a).long(0, "index");
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = c.xmlTextReaderMoveToAttributeNo(ptr, narrow(attr_pos)) == 1 });
}

fn moveToAttributeNs(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const n = try nameAndNs(ctx, a);
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = c.xmlTextReaderMoveToAttributeNs(ptr, n.name.ptr, n.ns.ptr) == 1 });
}

fn read(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return throwFmt(ctx, "Error", "Data must be loaded before reading", .{});
    const retval = c.xmlTextReaderRead(ptr);
    return NativeResult.scalar(.{ .bool = retval != -1 and retval != 0 });
}

fn next(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name_s = try args(ctx, a).strOrNull(0, "name");
    const name: ?[:0]const u8 = if (name_s) |n| try zstr(ctx, n) else null;
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return throwFmt(ctx, "Error", "Data must be loaded before reading", .{});
    var retval = c.xmlTextReaderNext(ptr);
    if (name) |n| while (retval == 1) {
        if (c.xmlStrEqual(c.xmlTextReaderConstLocalName(ptr), n.ptr) != 0) return NativeResult.scalar(.{ .bool = true });
        retval = c.xmlTextReaderNext(ptr);
    };
    return NativeResult.scalar(.{ .bool = retval != -1 and retval != 0 });
}

// xmlreader_valid_encoding
fn validEncoding(encoding: ?[:0]const u8) bool {
    const e = encoding orelse return true;
    const handler = c.xmlFindCharEncodingHandler(e.ptr) orelse return false;
    _ = c.xmlCharEncCloseFunc(handler);
    return true;
}

// _xmlreader_get_valid_file_path
fn validFilePath(ctx: *NativeContext, source_in: []const u8) RuntimeError!?[:0]const u8 {
    var source = source_in;
    const src_z = try zstr(ctx, source);
    const uri = c.xmlCreateURI() orelse return null;
    defer c.xmlFreeURI(uri);
    const escsource = c.xmlURIEscapeStr(src_z.ptr, ":");
    _ = c.xmlParseURIReference(uri, @ptrCast(escsource));
    c.xmlFree.?(escsource);
    var is_file_uri = false;
    if (uri.*.scheme != null) {
        // libxml only takes localhost or no host in file uris
        if (std.ascii.startsWithIgnoreCase(source, "file:///")) {
            is_file_uri = true;
            source = source[if (builtin.os.tag == .windows) 8 else 7..];
        } else if (std.ascii.startsWithIgnoreCase(source, "file://localhost/")) {
            is_file_uri = true;
            source = source[if (builtin.os.tag == .windows) 17 else 16..];
        }
    }
    if (uri.*.scheme != null and !is_file_uri) return try zstr(ctx, source);
    // expand_filepath fails for a path that can't fit MAXPATHLEN before
    // anything resolves it
    if (source.len == 0 or source.len >= platform.php_maxpathlen - 1) return null;
    if (platform.realpathAlloc(ctx.allocator, source)) |real| {
        defer ctx.allocator.free(real);
        return try zstr(ctx, real);
    } else |_| {}
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const expanded = paths.expand(&buf, source) orelse return null;
    return try zstr(ctx, expanded);
}

// object_init_with_constructor for the class the reader goes to
fn constructWith(ctx: *NativeContext, ce: []const u8) RuntimeError!?*PhpObject {
    const made = try spl_iterator_classes.construct(ctx, ce, &.{});
    if (made != .object) return null;
    return made.object;
}

fn calledClass(ctx: *NativeContext) []const u8 {
    if (ctx.vm.frame_count == 0) return class_name;
    const called = ctx.vm.currentFrame().called_class orelse return class_name;
    return if (ctx.vm.isInstanceOf(called, class_name)) ctx.vm.declaredClassName(called) else class_name;
}

// xml_reader_from_uri
fn fromUriImpl(ctx: *NativeContext, a: []const Value, instance_ce: []const u8, use_exceptions: bool) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const source = try p.path(0, "uri");
    var encoding: ?[:0]const u8 = null;
    if (p.has(1) and a[1] != .null) encoding = try zstr(ctx, try p.path(1, "encoding"));
    const options = try p.optLong(2, "flags", 0);
    const self = thisObject(ctx);
    if (self) |obj| freeResources(try ensure(obj));
    if (source.len == 0) return mustNotBeEmpty(ctx, p, 0, "uri");
    if (!validEncoding(encoding)) return p.valueError(1, "encoding", "must be a valid character encoding");
    var reader: ?*c.xmlTextReader = null;
    if (try validFilePath(ctx, source)) |valid_file| {
        const saved = libxml.sanitizeGlobals();
        reader = c.xmlReaderForFile(valid_file.ptr, if (encoding) |e| e.ptr else null, narrow(options));
        libxml.restoreGlobals(saved);
    }
    if (libxml.takeDeferredError()) |err| {
        if (reader) |r| c.xmlFreeTextReader(r);
        return err;
    }
    const r = reader orelse {
        if (use_exceptions) return throwFmt(ctx, "Error", "Unable to open source data", .{});
        try warn(ctx, "Unable to open source data", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    if (self) |obj| {
        (try ensure(obj)).ptr = r;
        return NativeResult.scalar(.{ .bool = true });
    }
    const made = constructWith(ctx, instance_ce) catch |err| {
        c.xmlFreeTextReader(r);
        return err;
    } orelse {
        c.xmlFreeTextReader(r);
        return error.RuntimeError;
    };
    (try ensure(made)).ptr = r;
    return NativeResult.borrowed(.{ .object = made });
}

fn open(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return fromUriImpl(ctx, a, class_name, false);
}

fn fromUri(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return fromUriImpl(ctx, a, calledClass(ctx), true);
}

// the stream a fromStream reader reads, held
const StreamIo = struct { vm: *VM, stream: *PhpObject };

// xml_reader_stream_read
fn streamRead(context: ?*anyopaque, buffer: [*c]u8, len: c_int) callconv(.c) c_int {
    const io: *StreamIo = @ptrCast(@alignCast(context.?));
    if (value_mod.resourceClosed(io.stream)) return -1;
    if (len <= 0) return 0;
    var ctx = io.vm.makeContext(libxml.activeFunction(io.vm));
    const n = filesystem.streamReadInto(&ctx, io.stream, buffer[0..@intCast(len)]) catch return -1;
    return @intCast(n orelse return -1);
}

// xml_reader_stream_close: the reference goes, the stream stays open
fn streamClose(context: ?*anyopaque) callconv(.c) c_int {
    const io: *StreamIo = @ptrCast(@alignCast(context.?));
    io.vm.releaseValue(.{ .resource = io.stream });
    allocator.destroy(io);
    return 0;
}

// Z_PARAM_PATH_OR_NULL
fn pathOrNull(ctx: *NativeContext, p: Args, index: usize, name: []const u8) RuntimeError!?[:0]const u8 {
    if (!p.has(index) or p.args[index] == .null) return null;
    return try zstr(ctx, try p.path(index, name));
}

fn fromStream(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    if (!p.has(0) or a[0] != .resource) return p.typeError(0, "stream", "resource");
    const encoding = try pathOrNull(ctx, p, 1, "encoding");
    const flags = try p.optLong(2, "flags", 0);
    const document_uri = try pathOrNull(ctx, p, 3, "documentUri");
    const res = a[0].resource;
    if (!std.mem.eql(u8, res.class_name, "FileHandle") or value_mod.resourceClosed(res) or streams.get(res) == null) {
        return throwFmt(ctx, "TypeError", "{s}(): supplied resource is not a valid stream resource", .{label(ctx)});
    }
    if (!validEncoding(encoding)) return p.valueError(1, "encoding", "must be a valid character encoding");
    const io = allocator.create(StreamIo) catch return error.OutOfMemory;
    io.* = .{ .vm = ctx.vm, .stream = res };
    // closing the reader, even on a failure, lets the reference go
    res.retain();
    const saved = libxml.sanitizeGlobals();
    const reader = c.xmlReaderForIO(streamRead, streamClose, io, if (document_uri) |d| d.ptr else null, if (encoding) |e| e.ptr else null, narrow(flags));
    libxml.restoreGlobals(saved);
    const r = reader orelse return throwFmt(ctx, "Error", "Could not construct libxml reader", .{});
    const made = constructWith(ctx, calledClass(ctx)) catch |err| {
        c.xmlFreeTextReader(r);
        return err;
    } orelse {
        c.xmlFreeTextReader(r);
        return error.RuntimeError;
    };
    (try ensure(made)).ptr = r;
    return NativeResult.borrowed(.{ .object = made });
}

fn setSchema(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const source = try pathOrNull(ctx, p, 0, "filename");
    if (source != null and source.?.len == 0) return mustNotBeEmpty(ctx, p, 0, "filename");
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return throwFmt(ctx, "Error", "Schema must be set prior to reading", .{});
    const saved = libxml.sanitizeGlobals();
    const retval = c.xmlTextReaderSchemaValidate(ptr, if (source) |s| s.ptr else null);
    libxml.restoreGlobals(saved);
    if (retval == 0) return NativeResult.scalar(.{ .bool = true });
    try warn(ctx, "Schema contains errors", .{});
    return NativeResult.scalar(.{ .bool = false });
}

fn setParserProperty(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const property = try p.long(0, "property");
    const value = try p.boolean(1, "value", false);
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return throwFmt(ctx, "Error", "Cannot access parser properties before loading data", .{});
    if (c.xmlTextReaderSetParserProp(ptr, narrow(property), @intFromBool(value)) == -1) {
        return p.valueError(0, "property", "must be a valid parser property");
    }
    return NativeResult.scalar(.{ .bool = true });
}

// _xmlreader_get_relaxNG
fn getRelaxNG(ctx: *NativeContext, source: [:0]const u8, load: u8) RuntimeError!?*c.xmlRelaxNG {
    var parser: ?*c.xmlRelaxNGParserCtxt = null;
    switch (load) {
        LOAD_FILE => {
            const valid_file = try validFilePath(ctx, source) orelse return null;
            parser = c.xmlRelaxNGNewParserCtxt(valid_file.ptr);
        },
        else => parser = c.xmlRelaxNGNewMemParserCtxt(source.ptr, @bitCast(@as(u32, @truncate(source.len)))),
    }
    const pctx = parser orelse return null;
    const saved = libxml.sanitizeGlobals();
    const sptr = c.xmlRelaxNGParse(pctx);
    c.xmlRelaxNGFreeParserCtxt(pctx);
    libxml.restoreGlobals(saved);
    return sptr;
}

// php_xmlreader_set_relaxng_schema
fn setRelaxNg(comptime load: u8, comptime pname: []const u8) NativeFn {
    return struct {
        fn f(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            const p = args(ctx, a);
            const source = try pathOrNull(ctx, p, 0, pname);
            if (source != null and source.?.len == 0) return mustNotBeEmpty(ctx, p, 0, pname);
            const i = try thisIntern(ctx);
            const ptr = i.ptr orelse return throwFmt(ctx, "Error", "Schema must be set prior to reading", .{});
            var retval: c_int = -1;
            var schema: ?*c.xmlRelaxNG = null;
            if (source) |s| {
                schema = try getRelaxNG(ctx, s, load);
                if (schema) |sc| retval = c.xmlTextReaderRelaxNGSetSchema(ptr, sc);
            } else {
                // drops the reader's relaxng context and schema
                retval = c.xmlTextReaderRelaxNGSetSchema(ptr, null);
            }
            if (retval == 0) {
                if (i.schema) |old| c.xmlRelaxNGFree(old);
                i.schema = schema;
                return NativeResult.scalar(.{ .bool = true });
            }
            if (schema) |sc| c.xmlRelaxNGFree(sc);
            try warn(ctx, "Schema contains errors", .{});
            return NativeResult.scalar(.{ .bool = false });
        }
    }.f;
}

// xml_reader_from_string
fn fromStringImpl(ctx: *NativeContext, a: []const Value, instance_ce: []const u8, throw: bool) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const source = try p.str(0, "source");
    var encoding: ?[:0]const u8 = null;
    if (p.has(1) and a[1] != .null) encoding = try zstr(ctx, try p.path(1, "encoding"));
    const options = try p.optLong(2, "flags", 0);
    const self = thisObject(ctx);
    if (self) |obj| freeResources(try ensure(obj));
    if (source.len == 0) return mustNotBeEmpty(ctx, p, 0, "source");
    if (!validEncoding(encoding)) return p.valueError(1, "encoding", "must be a valid character encoding");
    // the size_t length narrowed to an int, as the C call takes it
    const len: c_int = @bitCast(@as(u32, @truncate(source.len)));
    const inputbfr = c.xmlParserInputBufferCreateMem(source.ptr, len, c.XML_CHAR_ENCODING_NONE);
    if (inputbfr != null) {
        // the working directory is the document's base
        var uri: [*c]c.xmlChar = null;
        defer if (uri != null) c.xmlFree.?(uri);
        var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
        if (platform.getCwd(&cwd_buf)) |cwd| {
            const sep: u8 = if (builtin.os.tag == .windows) '\\' else '/';
            const dir = if (cwd.len > 0 and cwd[cwd.len - 1] == sep)
                try ctx.allocator.dupeSentinel(u8, cwd, 0)
            else
                try std.fmt.allocPrintSentinel(ctx.allocator, "{s}{c}", .{ cwd, sep }, 0);
            defer ctx.allocator.free(dir);
            uri = c.xmlCanonicPath(dir.ptr);
        } else |_| {}
        const saved = libxml.sanitizeGlobals();
        defer libxml.restoreGlobals(saved);
        if (c.xmlNewTextReader(inputbfr, uri)) |reader| {
            if (c.xmlTextReaderSetup(reader, null, uri, if (encoding) |e| e.ptr else null, narrow(options)) == 0) {
                if (self) |obj| {
                    const i = try ensure(obj);
                    i.input = inputbfr;
                    i.ptr = reader;
                    return NativeResult.scalar(.{ .bool = true });
                }
                const made = constructWith(ctx, instance_ce) catch |err| {
                    c.xmlFreeParserInputBuffer(inputbfr);
                    c.xmlFreeTextReader(reader);
                    return err;
                } orelse {
                    c.xmlFreeParserInputBuffer(inputbfr);
                    c.xmlFreeTextReader(reader);
                    return error.RuntimeError;
                };
                const i = try ensure(made);
                i.input = inputbfr;
                i.ptr = reader;
                return NativeResult.borrowed(.{ .object = made });
            }
        }
        c.xmlFreeParserInputBuffer(inputbfr);
    }
    if (throw) return throwFmt(ctx, "Error", "Unable to load source data", .{});
    try warn(ctx, "Unable to load source data", .{});
    return NativeResult.scalar(.{ .bool = false });
}

fn xml(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return fromStringImpl(ctx, a, class_name, false);
}

fn fromString(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return fromStringImpl(ctx, a, calledClass(ctx), true);
}

// XMLReader::expand: a copy of the current node, in the base node's
// document when there is one
fn expand(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = args(ctx, a);
    const basenode = try p.objectOrNull(0, "baseNode", "DOMNode");
    var docp: ?*c.xmlDoc = null;
    var domobj: ?*dom.DomObject = null;
    if (basenode) |b| {
        domobj = dom.intern(b);
        const node = dom.getNode(domobj) orelse {
            try warn(ctx, "Couldn't fetch {s}", .{ctx.vm.declaredClassName(b.class_name)});
            return NativeResult.scalar(.{ .bool = false });
        };
        docp = node.doc;
    }
    const i = try thisIntern(ctx);
    const ptr = i.ptr orelse return throwFmt(ctx, "Error", "Data must be loaded before expanding", .{});
    const node = c.xmlTextReaderExpand(ptr) orelse {
        if (libxml.takeDeferredError()) |err| return err;
        try warn(ctx, "An Error Occurred while expanding", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    const nodec = c.xmlDocCopyNode(node, docp, 1) orelse {
        try libxml.docref(ctx.vm, libxml.E_NOTICE, "Cannot expand this node type", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    return NativeResult.borrowed(try dom.createObject(ctx, nodec, domobj));
}

// ---------------------------------------------------------------- registration

// every method runs with libxml set up for this vm, and a failure its
// libxml calls left pending is thrown
fn wrap(comptime f: NativeFn) NativeFn {
    return struct {
        fn call(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const r = f(ctx, a) catch |err| {
                _ = libxml.takeDeferredError();
                return err;
            };
            if (libxml.takeDeferredError()) |err| {
                if (r.value == .string) r.value.string.release();
                return err;
            }
            return r;
        }
    }.call;
}

const methods = [_]struct { []const u8, NativeFn, bool }{
    .{ "close", close, false },
    .{ "getAttribute", stringArg(c.xmlTextReaderGetAttribute, "name"), false },
    .{ "getAttributeNo", getAttributeNo, false },
    .{ "getAttributeNs", getAttributeNs, false },
    .{ "getParserProperty", getParserProperty, false },
    .{ "isValid", noArg(c.xmlTextReaderIsValid), false },
    .{ "lookupNamespace", stringArg(c.xmlTextReaderLookupNamespace, "prefix"), false },
    .{ "moveToAttribute", moveToAttribute, false },
    .{ "moveToAttributeNo", moveToAttributeNo, false },
    .{ "moveToAttributeNs", moveToAttributeNs, false },
    .{ "moveToElement", noArg(c.xmlTextReaderMoveToElement), false },
    .{ "moveToFirstAttribute", noArg(c.xmlTextReaderMoveToFirstAttribute), false },
    .{ "moveToNextAttribute", noArg(c.xmlTextReaderMoveToNextAttribute), false },
    .{ "read", read, false },
    .{ "next", next, false },
    // static, but an instance call loads into the instance (php's
    // xmlreader_get_method)
    .{ "open", open, true },
    .{ "fromUri", fromUri, true },
    .{ "fromStream", fromStream, true },
    .{ "readInnerXml", noArgString(c.xmlTextReaderReadInnerXml), false },
    .{ "readOuterXml", noArgString(c.xmlTextReaderReadOuterXml), false },
    .{ "readString", noArgString(c.xmlTextReaderReadString), false },
    .{ "setSchema", setSchema, false },
    .{ "setParserProperty", setParserProperty, false },
    .{ "setRelaxNGSchema", setRelaxNg(LOAD_FILE, "filename"), false },
    .{ "setRelaxNGSchemaSource", setRelaxNg(LOAD_STRING, "source"), false },
    .{ "XML", xml, true },
    .{ "fromString", fromString, true },
    .{ "expand", expand, false },
};

const constants = [_]struct { []const u8, i64 }{
    .{ "NONE", c.XML_READER_TYPE_NONE },
    .{ "ELEMENT", c.XML_READER_TYPE_ELEMENT },
    .{ "ATTRIBUTE", c.XML_READER_TYPE_ATTRIBUTE },
    .{ "TEXT", c.XML_READER_TYPE_TEXT },
    .{ "CDATA", c.XML_READER_TYPE_CDATA },
    .{ "ENTITY_REF", c.XML_READER_TYPE_ENTITY_REFERENCE },
    .{ "ENTITY", c.XML_READER_TYPE_ENTITY },
    .{ "PI", c.XML_READER_TYPE_PROCESSING_INSTRUCTION },
    .{ "COMMENT", c.XML_READER_TYPE_COMMENT },
    .{ "DOC", c.XML_READER_TYPE_DOCUMENT },
    .{ "DOC_TYPE", c.XML_READER_TYPE_DOCUMENT_TYPE },
    .{ "DOC_FRAGMENT", c.XML_READER_TYPE_DOCUMENT_FRAGMENT },
    .{ "NOTATION", c.XML_READER_TYPE_NOTATION },
    .{ "WHITESPACE", c.XML_READER_TYPE_WHITESPACE },
    .{ "SIGNIFICANT_WHITESPACE", c.XML_READER_TYPE_SIGNIFICANT_WHITESPACE },
    .{ "END_ELEMENT", c.XML_READER_TYPE_END_ELEMENT },
    .{ "END_ENTITY", c.XML_READER_TYPE_END_ENTITY },
    .{ "XML_DECLARATION", c.XML_READER_TYPE_XML_DECLARATION },
    .{ "LOADDTD", c.XML_PARSER_LOADDTD },
    .{ "DEFAULTATTRS", c.XML_PARSER_DEFAULTATTRS },
    .{ "VALIDATE", c.XML_PARSER_VALIDATE },
    .{ "SUBST_ENTITIES", c.XML_PARSER_SUBST_ENTITIES },
};

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .native_cleanup = cleanupHook,
        .native_free = freeHook,
        .uncloneable = true,
        .native_props = propLookup,
        .native_properties = debugInfo,
    };
    inline for (constants) |k| {
        try def.constants.put(a, k[0], .{ .int = k[1] });
        try def.constant_order.append(a, k[0]);
        try def.constant_types.put(a, k[0], "int");
    }
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = m[2] });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], wrap(m[1]));
    }
    inline for (.{ .{ "__prop_get", propGet }, .{ "__prop_set", propSet }, .{ "__prop_isset", propIsset } }) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .hidden = true });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], m[1]);
    }
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, class_name, def);
}
