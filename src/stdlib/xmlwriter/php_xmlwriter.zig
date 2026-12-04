// php's ext/xmlwriter/php_xmlwriter.c: XMLWriter over libxml's text writer,
// as methods and as the procedural xmlwriter_* functions

const std = @import("std");
const builtin = @import("builtin");
const libxml = @import("../libxml/libxml.zig");
const c = libxml.c;
const vm_mod = @import("../../runtime/vm.zig");
const value_mod = @import("../../runtime/value.zig");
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
const RuntimeError = vm_mod.RuntimeError;
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;

const allocator = std.heap.c_allocator;
const class_name = "XMLWriter";

const Output = std.ArrayListUnmanaged(u8);

// ze_xmlwriter_object
const Intern = struct {
    ptr: ?*c.xmlTextWriter = null,
    // the memory a toMemory/openMemory writer writes to (php's smart_str),
    // owned by the writer's output buffer
    output: ?*Output = null,
};

fn fetch(obj: *const PhpObject) ?*Intern {
    return obj.native.get(Intern, .xml_writer);
}

fn ensure(obj: *PhpObject) RuntimeError!*Intern {
    if (fetch(obj)) |i| return i;
    const i = allocator.create(Intern) catch return error.OutOfMemory;
    i.* = .{};
    obj.native = .{ .kind = .xml_writer, .ptr = @intFromPtr(i) };
    return i;
}

// xmlwriter_destroy_libxml_objects: freeing the writer closes its output
fn destroyLibxmlObjects(i: *Intern) void {
    if (i.ptr) |p| {
        c.xmlFreeTextWriter(p);
        i.ptr = null;
        i.output = null;
    }
}

// xmlwriter_object_dtor
fn dtorHook(_: *VM, obj: *PhpObject) void {
    const i = fetch(obj) orelse return;
    libxml.activate(libxml.activeVm() orelse return);
    destroyLibxmlObjects(i);
}

fn freeHook(_: *VM, obj: *PhpObject) void {
    destroy(obj);
}

fn destroy(obj: *PhpObject) void {
    const i = fetch(obj) orelse return;
    obj.native = .{};
    destroyLibxmlObjects(i);
    allocator.destroy(i);
}

fn cleanupHook(_: *PhpObject) bool {
    return true;
}

pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled or obj.native.kind != .xml_writer) continue;
        destroy(obj);
    }
}

fn thisObject(ctx: *NativeContext) ?*PhpObject {
    if (ctx.vm.frame_count == 0) return null;
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    return if (v == .object) v.object else null;
}

fn label(ctx: *NativeContext) []const u8 {
    return libxml.activeFunction(ctx.vm);
}

fn throwFmt(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, a: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, a);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException(class, msg);
    return error.RuntimeError;
}

// zend_argument_value_error: the parameter's name comes from the running
// function's own signature, so a method numbered as the function is named
// only when it has that many parameters
fn argumentValueError(ctx: *NativeContext, arg_no: usize, comptime fmt: []const u8, a: anytype) RuntimeError {
    const func = label(ctx);
    var name_part: []const u8 = "";
    var buf: [128]u8 = undefined;
    if (native_params.get(func)) |sig| {
        if (arg_no >= 1 and arg_no <= sig.params.len) {
            name_part = std.fmt.bufPrint(&buf, " (${s})", .{sig.params[arg_no - 1].name}) catch "";
        }
    }
    const detail = try std.fmt.allocPrint(ctx.allocator, fmt, a);
    defer ctx.allocator.free(detail);
    return throwFmt(ctx, "ValueError", "{s}(): Argument #{d}{s} {s}", .{ func, arg_no, name_part, detail });
}

fn zstr(ctx: *NativeContext, bytes: []const u8) RuntimeError![:0]const u8 {
    return ctx.vm.transientZ(bytes);
}

fn optZ(ctx: *NativeContext, s: ?[]const u8) RuntimeError![*c]const u8 {
    return if (s) |v| (try zstr(ctx, v)).ptr else null;
}

fn boolResult(b: bool) NativeResult {
    return NativeResult.scalar(.{ .bool = b });
}

// a call's object and arguments: a method's $this, or a function's first
// argument, whose parameters count from #2
const Call = struct {
    self: *PhpObject,
    p: Args,
};

const Impl = *const fn (*NativeContext, Call) RuntimeError!NativeResult;

fn methodOf(comptime f: Impl) *const fn (*NativeContext, []const Value) RuntimeError!NativeResult {
    return struct {
        fn call(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const self = thisObject(ctx) orelse return error.RuntimeError;
            return finish(ctx, f(ctx, .{ .self = self, .p = Args.init(ctx, label(ctx), a) }));
        }
    }.call;
}

fn functionOf(comptime f: Impl) *const fn (*NativeContext, []const Value) RuntimeError!NativeResult {
    return struct {
        fn call(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
            libxml.activate(ctx.vm);
            const self = try Args.init(ctx, label(ctx), a).object(0, "writer", class_name);
            var p = Args.init(ctx, label(ctx), a[1..]);
            p.shift = 1;
            return finish(ctx, f(ctx, .{ .self = self, .p = p }));
        }
    }.call;
}

// a failure libxml's io raised belongs to this call
fn finish(ctx: *NativeContext, r: RuntimeError!NativeResult) RuntimeError!NativeResult {
    const result = r catch |err| {
        _ = libxml.takeDeferredError();
        return err;
    };
    if (libxml.takeDeferredError()) |err| {
        if (result.value == .string) result.value.string.release();
        return err;
    }
    _ = ctx;
    return result;
}

// XMLWRITER_FROM_OBJECT
fn writerOf(ctx: *NativeContext, self: *PhpObject) RuntimeError!*c.xmlTextWriter {
    if (fetch(self)) |i| if (i.ptr) |p| return p;
    return throwFmt(ctx, "Error", "Invalid or uninitialized XMLWriter object", .{});
}

// XMLW_NAME_CHK
fn nameCheck(ctx: *NativeContext, arg_no: usize, subject: []const u8, name: [:0]const u8) RuntimeError!void {
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        return argumentValueError(ctx, arg_no, "must be a valid {s}, \"{s}\" given", .{ subject, name });
    }
}

// ---------------------------------------------------------------- the writing functions

// php_xmlwriter_string_arg
fn stringArg(comptime func: anytype, comptime subject: ?[]const u8, comptime pname: []const u8) Impl {
    return struct {
        fn f(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
            const name = try zstr(ctx, try call.p.str(0, pname));
            const ptr = try writerOf(ctx, call.self);
            if (subject) |s| try nameCheck(ctx, 2, s, name);
            return boolResult(func(ptr, name.ptr) != -1);
        }
    }.f;
}

// php_xmlwriter_end
fn endFn(comptime func: anytype) Impl {
    return struct {
        fn f(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
            const ptr = try writerOf(ctx, call.self);
            return boolResult(func(ptr) != -1);
        }
    }.f;
}

fn setIndent(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const indent = try call.p.boolean(0, "enable", false);
    const ptr = try writerOf(ctx, call.self);
    return boolResult(c.xmlTextWriterSetIndent(ptr, @intFromBool(indent)) == 0);
}

fn startAttributeNs(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const prefix = try optZ(ctx, try call.p.strOrNull(0, "prefix"));
    const name = try zstr(ctx, try call.p.str(1, "name"));
    const uri = try optZ(ctx, try call.p.strOrNull(2, "namespace"));
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 3, "attribute name", name);
    return boolResult(c.xmlTextWriterStartAttributeNS(ptr, prefix, name.ptr, uri) != -1);
}

fn writeAttribute(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const name = try zstr(ctx, try call.p.str(0, "name"));
    const content = try zstr(ctx, try call.p.str(1, "value"));
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 2, "attribute name", name);
    return boolResult(c.xmlTextWriterWriteAttribute(ptr, name.ptr, content.ptr) != -1);
}

fn writeAttributeNs(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const prefix = try optZ(ctx, try call.p.strOrNull(0, "prefix"));
    const name = try zstr(ctx, try call.p.str(1, "name"));
    const uri = try optZ(ctx, try call.p.strOrNull(2, "namespace"));
    const content = try zstr(ctx, try call.p.str(3, "value"));
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 3, "attribute name", name);
    return boolResult(c.xmlTextWriterWriteAttributeNS(ptr, prefix, name.ptr, uri, content.ptr) != -1);
}

fn startElementNs(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const prefix = try optZ(ctx, try call.p.strOrNull(0, "prefix"));
    const name = try zstr(ctx, try call.p.str(1, "name"));
    const uri = try optZ(ctx, try call.p.strOrNull(2, "namespace"));
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 3, "element name", name);
    return boolResult(c.xmlTextWriterStartElementNS(ptr, prefix, name.ptr, uri) != -1);
}

fn writeElement(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const name = try zstr(ctx, try call.p.str(0, "name"));
    const content = try call.p.strOrNull(1, "content");
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 2, "element name", name);
    if (content) |text| {
        return boolResult(c.xmlTextWriterWriteElement(ptr, name.ptr, (try zstr(ctx, text)).ptr) != -1);
    }
    if (c.xmlTextWriterStartElement(ptr, name.ptr) == -1) return boolResult(false);
    return boolResult(c.xmlTextWriterEndElement(ptr) != -1);
}

fn writeElementNs(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const prefix = try optZ(ctx, try call.p.strOrNull(0, "prefix"));
    const name = try zstr(ctx, try call.p.str(1, "name"));
    const uri = try optZ(ctx, try call.p.strOrNull(2, "namespace"));
    const content = try call.p.strOrNull(3, "content");
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 3, "element name", name);
    if (content) |text| {
        return boolResult(c.xmlTextWriterWriteElementNS(ptr, prefix, name.ptr, uri, (try zstr(ctx, text)).ptr) != -1);
    }
    if (c.xmlTextWriterStartElementNS(ptr, prefix, name.ptr, uri) == -1) return boolResult(false);
    return boolResult(c.xmlTextWriterEndElement(ptr) != -1);
}

fn writePi(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const name = try zstr(ctx, try call.p.str(0, "target"));
    const content = try zstr(ctx, try call.p.str(1, "content"));
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 2, "PI target", name);
    return boolResult(c.xmlTextWriterWritePI(ptr, name.ptr, content.ptr) != -1);
}

fn startDocument(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const version = try call.p.strOrNull(0, "version");
    var enc: ?[]const u8 = null;
    if (call.p.has(1) and call.p.args[1] != .null) {
        // zpp "p!": no NUL bytes
        enc = try call.p.path(1, "encoding");
    }
    const alone = try call.p.strOrNull(2, "standalone");
    const ptr = try writerOf(ctx, call.self);
    return boolResult(c.xmlTextWriterStartDocument(ptr, try optZ(ctx, version), try optZ(ctx, enc), try optZ(ctx, alone)) != -1);
}

fn startDtd(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const name = try zstr(ctx, try call.p.str(0, "qualifiedName"));
    const pubid = try optZ(ctx, try call.p.strOrNull(1, "publicId"));
    const sysid = try optZ(ctx, try call.p.strOrNull(2, "systemId"));
    const ptr = try writerOf(ctx, call.self);
    return boolResult(c.xmlTextWriterStartDTD(ptr, name.ptr, pubid, sysid) != -1);
}

fn writeDtd(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const name = try zstr(ctx, try call.p.str(0, "name"));
    const pubid = try optZ(ctx, try call.p.strOrNull(1, "publicId"));
    const sysid = try optZ(ctx, try call.p.strOrNull(2, "systemId"));
    const subset = try optZ(ctx, try call.p.strOrNull(3, "content"));
    const ptr = try writerOf(ctx, call.self);
    return boolResult(c.xmlTextWriterWriteDTD(ptr, name.ptr, pubid, sysid, subset) != -1);
}

// the dtd writers taking a name and content
fn nameContent(comptime func: anytype) Impl {
    return struct {
        fn f(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
            const name = try zstr(ctx, try call.p.str(0, "name"));
            const content = try zstr(ctx, try call.p.str(1, "content"));
            const ptr = try writerOf(ctx, call.self);
            try nameCheck(ctx, 2, "element name", name);
            return boolResult(func(ptr, name.ptr, content.ptr) != -1);
        }
    }.f;
}

fn startDtdEntity(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const name = try zstr(ctx, try call.p.str(0, "name"));
    const isparm = try call.p.boolean(1, "isParam", false);
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 2, "attribute name", name);
    return boolResult(c.xmlTextWriterStartDTDEntity(ptr, @intFromBool(isparm), name.ptr) != -1);
}

fn writeDtdEntity(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
    const name = try zstr(ctx, try call.p.str(0, "name"));
    const content = try zstr(ctx, try call.p.str(1, "content"));
    const pe = try call.p.boolean(2, "isParam", false);
    const pubid = try optZ(ctx, try call.p.strOrNull(3, "publicId"));
    const sysid = try optZ(ctx, try call.p.strOrNull(4, "systemId"));
    const ndataid = try optZ(ctx, try call.p.strOrNull(5, "notationData"));
    const ptr = try writerOf(ctx, call.self);
    try nameCheck(ctx, 2, "element name", name);
    return boolResult(c.xmlTextWriterWriteDTDEntity(ptr, @intFromBool(pe), name.ptr, pubid, sysid, ndataid, content.ptr) != -1);
}

// ---------------------------------------------------------------- opening

// _xmlwriter_get_valid_file_path: the path libxml should write, or null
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
            if (source.len == "file:///".len) return null;
            is_file_uri = true;
            source = source[if (builtin.os.tag == .windows) 8 else 7..];
        } else if (std.ascii.startsWithIgnoreCase(source, "file://localhost/")) {
            if (source.len == "file://localhost/".len) return null;
            is_file_uri = true;
            source = source[if (builtin.os.tag == .windows) 17 else 16..];
        }
    }
    if (uri.*.scheme != null and !is_file_uri) return try zstr(ctx, source);
    // VCWD_REALPATH, then expand_filepath, which fails for a path that
    // can't fit MAXPATHLEN before anything resolves it
    if (source.len == 0 or source.len >= platform.php_maxpathlen - 1) return null;
    var resolved: []const u8 = undefined;
    var expand_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (platform.realpathAlloc(ctx.allocator, source)) |real| {
        defer ctx.allocator.free(real);
        resolved = try ctx.allocator.dupe(u8, real);
    } else |_| {
        resolved = try ctx.allocator.dupe(u8, paths.expand(&expand_buf, source) orelse return null);
    }
    defer ctx.allocator.free(resolved);
    // zend_dirname of the source: its directory must exist
    const dir = zendDirname(source);
    if (dir.len > 0) {
        _ = platform.statPath(dir) catch return null;
    }
    return try zstr(ctx, resolved);
}

fn isSlash(ch: u8) bool {
    return ch == '/' or (builtin.os.tag == .windows and ch == '\\');
}

// zend_dirname
fn zendDirname(path: []const u8) []const u8 {
    if (path.len == 0) return ".";
    var end = path.len;
    // strip trailing slashes
    while (end > 0 and isSlash(path[end - 1])) end -= 1;
    if (end == 0) return path[0..1];
    // strip the last component
    while (end > 0 and !isSlash(path[end - 1])) end -= 1;
    if (end == 0) return ".";
    while (end > 0 and isSlash(path[end - 1])) end -= 1;
    if (end == 0) return path[0..1];
    return path[0..end];
}

// the "p" uri parameter, not empty
fn uriParam(ctx: *NativeContext, p: Args) RuntimeError![]const u8 {
    const source = try p.path(0, "uri");
    if (source.len == 0) return p.valueError(0, "uri", "must not be empty");
    _ = ctx;
    return source;
}

// xmlwriter_open_uri and XMLWriter::openUri
fn openUriImpl(ctx: *NativeContext, a: []const Value, self: ?*PhpObject) RuntimeError!NativeResult {
    const p = Args.init(ctx, label(ctx), a);
    const source = try uriParam(ctx, p);
    const valid_file = try validFilePath(ctx, source) orelse {
        try libxml.docref(ctx.vm, libxml.E_WARNING, "Unable to resolve file path", .{});
        return boolResult(false);
    };
    const ptr = c.xmlNewTextWriterFilename(valid_file.ptr, 0) orelse return boolResult(false);
    if (self) |obj| {
        const i = try ensure(obj);
        destroyLibxmlObjects(i);
        i.ptr = ptr;
        i.output = null;
        return boolResult(true);
    }
    const obj = try ctx.createObject(class_name);
    const i = try ensure(obj);
    i.ptr = ptr;
    return NativeResult.borrowed(.{ .object = obj });
}

fn openUriMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    return finish(ctx, openUriImpl(ctx, a, thisObject(ctx)));
}

fn openUriFunction(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    return finish(ctx, openUriImpl(ctx, a, null));
}

// xml_writer_stream_write_memory
fn writeMemory(context: ?*anyopaque, buffer: [*c]const u8, len: c_int) callconv(.c) c_int {
    const output: *Output = @ptrCast(@alignCast(context.?));
    if (len <= 0) return 0;
    output.appendSlice(allocator, buffer[0..@intCast(len)]) catch return -1;
    return len;
}

// xml_writer_stream_close_memory
fn closeMemory(context: ?*anyopaque) callconv(.c) c_int {
    const output: *Output = @ptrCast(@alignCast(context.?));
    output.deinit(allocator);
    allocator.destroy(output);
    return 0;
}

const Created = struct { writer: *c.xmlTextWriter, output: *Output };

// xml_writer_create_in_memory
fn createInMemory() ?Created {
    const output = allocator.create(Output) catch return null;
    output.* = .empty;
    const output_buffer = c.xmlOutputBufferCreateIO(writeMemory, closeMemory, output, null) orelse {
        allocator.destroy(output);
        return null;
    };
    const writer = c.xmlNewTextWriter(output_buffer) orelse {
        // closing frees the output too
        _ = c.xmlOutputBufferClose(output_buffer);
        return null;
    };
    return .{ .writer = writer, .output = output };
}

// xmlwriter_open_memory and XMLWriter::openMemory
fn openMemoryImpl(ctx: *NativeContext, self: ?*PhpObject) RuntimeError!NativeResult {
    const created = createInMemory() orelse return boolResult(false);
    if (self) |obj| {
        const i = try ensure(obj);
        destroyLibxmlObjects(i);
        i.ptr = created.writer;
        i.output = created.output;
        return boolResult(true);
    }
    const obj = try ctx.createObject(class_name);
    const i = try ensure(obj);
    i.ptr = created.writer;
    i.output = created.output;
    return NativeResult.borrowed(.{ .object = obj });
}

fn openMemoryMethod(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    return openMemoryImpl(ctx, thisObject(ctx));
}

fn openMemoryFunction(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    return openMemoryImpl(ctx, null);
}

// the class a static factory was called on
fn calledClass(ctx: *NativeContext) []const u8 {
    if (ctx.vm.frame_count == 0) return class_name;
    const called = ctx.vm.currentFrame().called_class orelse return class_name;
    return if (ctx.vm.isInstanceOf(called, class_name)) ctx.vm.declaredClassName(called) else class_name;
}

// xml_writer_create_static: an object of the called class through its
// constructor, which gets the writer
fn createStatic(ctx: *NativeContext, writer: *c.xmlTextWriter, output: ?*Output) RuntimeError!NativeResult {
    const made = spl_iterator_classes.construct(ctx, calledClass(ctx), &.{}) catch |err| {
        c.xmlFreeTextWriter(writer);
        return err;
    };
    if (made != .object) {
        // the writer owns the output
        c.xmlFreeTextWriter(writer);
        return error.RuntimeError;
    }
    const i = try ensure(made.object);
    destroyLibxmlObjects(i);
    i.ptr = writer;
    i.output = output;
    return NativeResult.borrowed(made);
}

// XMLWriter::toUri
fn toUri(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    const p = Args.init(ctx, label(ctx), a);
    const source = try uriParam(ctx, p);
    const valid_file = try validFilePath(ctx, source) orelse return argumentValueError(ctx, 1, "must resolve to a valid file path", .{});
    const writer = c.xmlNewTextWriterFilename(valid_file.ptr, 0) orelse {
        if (libxml.takeDeferredError()) |err| return err;
        return throwFmt(ctx, "Error", "Could not construct libxml writer", .{});
    };
    return finish(ctx, createStatic(ctx, writer, null));
}

// XMLWriter::toMemory
fn toMemory(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    const created = createInMemory() orelse return throwFmt(ctx, "Error", "Could not construct libxml writer", .{});
    return createStatic(ctx, created.writer, created.output);
}

// the stream a toStream writer writes to, held
const StreamIo = struct { vm: *VM, stream: *PhpObject };

// xml_writer_stream_write: a closed stream takes nothing
fn streamWrite(context: ?*anyopaque, buffer: [*c]const u8, len: c_int) callconv(.c) c_int {
    const io: *StreamIo = @ptrCast(@alignCast(context.?));
    if (value_mod.resourceClosed(io.stream)) return -1;
    if (len <= 0) return 0;
    var ctx = io.vm.makeContext(libxml.activeFunction(io.vm));
    const n = filesystem.streamWrite(&ctx, io.stream, buffer[0..@intCast(len)]) catch return -1;
    return @intCast(n orelse return -1);
}

// xml_writer_stream_close: the reference goes, the stream stays open
fn streamClose(context: ?*anyopaque) callconv(.c) c_int {
    const io: *StreamIo = @ptrCast(@alignCast(context.?));
    io.vm.releaseValue(.{ .resource = io.stream });
    allocator.destroy(io);
    return 0;
}

// XMLWriter::toStream
fn toStream(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    libxml.activate(ctx.vm);
    const p = Args.init(ctx, label(ctx), a);
    if (!p.has(0) or a[0] != .resource) return p.typeError(0, "stream", "resource");
    const res = a[0].resource;
    if (!std.mem.eql(u8, res.class_name, "FileHandle") or value_mod.resourceClosed(res) or streams.get(res) == null) {
        return throwFmt(ctx, "TypeError", "{s}(): supplied resource is not a valid stream resource", .{label(ctx)});
    }
    const io = allocator.create(StreamIo) catch return error.OutOfMemory;
    io.* = .{ .vm = ctx.vm, .stream = res };
    const output_buffer = c.xmlOutputBufferCreateIO(streamWrite, streamClose, io, null) orelse {
        allocator.destroy(io);
        return throwFmt(ctx, "Error", "Could not construct libxml output buffer", .{});
    };
    // closing the buffer, even on a failure, lets the reference go
    res.retain();
    const writer = c.xmlNewTextWriter(output_buffer) orelse {
        _ = c.xmlOutputBufferClose(output_buffer);
        return throwFmt(ctx, "Error", "Could not construct libxml writer", .{});
    };
    return createStatic(ctx, writer, null);
}

// php_xmlwriter_flush
fn flushImpl(comptime force_string: bool) Impl {
    return struct {
        fn f(ctx: *NativeContext, call: Call) RuntimeError!NativeResult {
            const empty = try call.p.boolean(0, if (force_string) "flush" else "empty", true);
            const ptr = try writerOf(ctx, call.self);
            const output = fetch(call.self).?.output;
            if (force_string and output == null) return NativeResult.literal("");
            const output_bytes = c.xmlTextWriterFlush(ptr);
            if (output) |out| {
                const result = NativeResult.copyString(ctx.allocator, out.items) catch return error.OutOfMemory;
                if (empty) out.clearRetainingCapacity();
                return result;
            }
            return NativeResult.scalar(.{ .int = output_bytes });
        }
    }.f;
}

// ---------------------------------------------------------------- registration

const Entry = struct { method: []const u8, function: ?[]const u8, impl: Impl };

const entries_table = [_]Entry{
    .{ .method = "setIndent", .function = "xmlwriter_set_indent", .impl = setIndent },
    .{ .method = "setIndentString", .function = "xmlwriter_set_indent_string", .impl = stringArg(c.xmlTextWriterSetIndentString, null, "indentation") },
    .{ .method = "startComment", .function = "xmlwriter_start_comment", .impl = endFn(c.xmlTextWriterStartComment) },
    .{ .method = "endComment", .function = "xmlwriter_end_comment", .impl = endFn(c.xmlTextWriterEndComment) },
    .{ .method = "startAttribute", .function = "xmlwriter_start_attribute", .impl = stringArg(c.xmlTextWriterStartAttribute, "attribute name", "name") },
    .{ .method = "endAttribute", .function = "xmlwriter_end_attribute", .impl = endFn(c.xmlTextWriterEndAttribute) },
    .{ .method = "writeAttribute", .function = "xmlwriter_write_attribute", .impl = writeAttribute },
    .{ .method = "startAttributeNs", .function = "xmlwriter_start_attribute_ns", .impl = startAttributeNs },
    .{ .method = "writeAttributeNs", .function = "xmlwriter_write_attribute_ns", .impl = writeAttributeNs },
    .{ .method = "startElement", .function = "xmlwriter_start_element", .impl = stringArg(c.xmlTextWriterStartElement, "element name", "name") },
    .{ .method = "endElement", .function = "xmlwriter_end_element", .impl = endFn(c.xmlTextWriterEndElement) },
    .{ .method = "fullEndElement", .function = "xmlwriter_full_end_element", .impl = endFn(c.xmlTextWriterFullEndElement) },
    .{ .method = "startElementNs", .function = "xmlwriter_start_element_ns", .impl = startElementNs },
    .{ .method = "writeElement", .function = "xmlwriter_write_element", .impl = writeElement },
    .{ .method = "writeElementNs", .function = "xmlwriter_write_element_ns", .impl = writeElementNs },
    .{ .method = "startPi", .function = "xmlwriter_start_pi", .impl = stringArg(c.xmlTextWriterStartPI, "PI target", "target") },
    .{ .method = "endPi", .function = "xmlwriter_end_pi", .impl = endFn(c.xmlTextWriterEndPI) },
    .{ .method = "writePi", .function = "xmlwriter_write_pi", .impl = writePi },
    .{ .method = "startCdata", .function = "xmlwriter_start_cdata", .impl = endFn(c.xmlTextWriterStartCDATA) },
    .{ .method = "endCdata", .function = "xmlwriter_end_cdata", .impl = endFn(c.xmlTextWriterEndCDATA) },
    .{ .method = "writeCdata", .function = "xmlwriter_write_cdata", .impl = stringArg(c.xmlTextWriterWriteCDATA, null, "content") },
    .{ .method = "text", .function = "xmlwriter_text", .impl = stringArg(c.xmlTextWriterWriteString, null, "content") },
    .{ .method = "writeRaw", .function = "xmlwriter_write_raw", .impl = stringArg(c.xmlTextWriterWriteRaw, null, "content") },
    .{ .method = "startDocument", .function = "xmlwriter_start_document", .impl = startDocument },
    .{ .method = "endDocument", .function = "xmlwriter_end_document", .impl = endFn(c.xmlTextWriterEndDocument) },
    .{ .method = "writeComment", .function = "xmlwriter_write_comment", .impl = stringArg(c.xmlTextWriterWriteComment, null, "content") },
    .{ .method = "startDtd", .function = "xmlwriter_start_dtd", .impl = startDtd },
    .{ .method = "endDtd", .function = "xmlwriter_end_dtd", .impl = endFn(c.xmlTextWriterEndDTD) },
    .{ .method = "writeDtd", .function = "xmlwriter_write_dtd", .impl = writeDtd },
    .{ .method = "startDtdElement", .function = "xmlwriter_start_dtd_element", .impl = stringArg(c.xmlTextWriterStartDTDElement, "element name", "qualifiedName") },
    .{ .method = "endDtdElement", .function = "xmlwriter_end_dtd_element", .impl = endFn(c.xmlTextWriterEndDTDElement) },
    .{ .method = "writeDtdElement", .function = "xmlwriter_write_dtd_element", .impl = nameContent(c.xmlTextWriterWriteDTDElement) },
    .{ .method = "startDtdAttlist", .function = "xmlwriter_start_dtd_attlist", .impl = stringArg(c.xmlTextWriterStartDTDAttlist, "element name", "name") },
    .{ .method = "endDtdAttlist", .function = "xmlwriter_end_dtd_attlist", .impl = endFn(c.xmlTextWriterEndDTDAttlist) },
    .{ .method = "writeDtdAttlist", .function = "xmlwriter_write_dtd_attlist", .impl = nameContent(c.xmlTextWriterWriteDTDAttlist) },
    .{ .method = "startDtdEntity", .function = "xmlwriter_start_dtd_entity", .impl = startDtdEntity },
    .{ .method = "endDtdEntity", .function = "xmlwriter_end_dtd_entity", .impl = endFn(c.xmlTextWriterEndDTDEntity) },
    .{ .method = "writeDtdEntity", .function = "xmlwriter_write_dtd_entity", .impl = writeDtdEntity },
    .{ .method = "outputMemory", .function = "xmlwriter_output_memory", .impl = flushImpl(true) },
    .{ .method = "flush", .function = "xmlwriter_flush", .impl = flushImpl(false) },
};

const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;

// php's method order: the openers first
const openers = [_]struct { []const u8, NativeFn, bool }{
    .{ "openUri", openUriMethod, false },
    .{ "toUri", toUri, true },
    .{ "openMemory", openMemoryMethod, false },
    .{ "toMemory", toMemory, true },
    .{ "toStream", toStream, true },
};

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .native_cleanup = cleanupHook,
        .native_free = freeHook,
        .native_dtor = dtorHook,
        .uncloneable = true,
    };
    inline for (openers) |o| {
        try def.addMethod(a, .{ .name = o[0], .arity = 0, .is_static = o[2] });
        try vm.native_fns.put(a, class_name ++ "::" ++ o[0], o[1]);
    }
    inline for (entries_table) |e| {
        try def.addMethod(a, .{ .name = e.method, .arity = 0 });
        try vm.native_fns.put(a, class_name ++ "::" ++ e.method, methodOf(e.impl));
        if (e.function) |f| try vm.native_fns.put(a, f, functionOf(e.impl));
    }
    try vm.native_fns.put(a, "xmlwriter_open_uri", openUriFunction);
    try vm.native_fns.put(a, "xmlwriter_open_memory", openMemoryFunction);
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, class_name, def);
}
