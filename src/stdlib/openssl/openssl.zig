// php's ext/openssl/openssl.c: the module (its error queue, path checks,
// ini, constants and the key, certificate and request classes) and the
// functions over keys, ciphers and digests. backend_common.zig and
// backend_v3.zig are php's openssl_backend_common.c and _v3.c
const std = @import("std");
const c = @import("c_openssl");
const backend = @import("backend_common.zig");
const v3 = @import("backend_v3.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Args = @import("../string_ports.zig").Args;
const native_params = @import("../native_params.zig");
const open_basedir = @import("../open_basedir.zig");
const paths = @import("../../paths.zig");
const platform = @import("../../platform.zig");
const sync = @import("../../sync.zig");
const RuntimeError = error{ RuntimeError, OutOfMemory };

// ---------------------------------------------------------------- php_openssl.h

pub const OPENSSL_RAW_DATA: i64 = 1;
pub const OPENSSL_ZERO_PADDING: i64 = 2;
pub const OPENSSL_DONT_ZERO_PAD_KEY: i64 = 4;

const err_buffer_size = 16;

// the stream transports' default cipher list (xp_ssl.zig)
pub const OPENSSL_DEFAULT_STREAM_CIPHERS = @import("xp_ssl.zig").default_ciphers;

// php_openssl_errors: a ring of the codes ERR_get_error gave, kept as
// php keeps them (int), so a system error's code reads back sign-extended
const Errors = struct {
    buffer: [err_buffer_size]c_int = @splat(0),
    top: usize = 0,
    bottom: usize = 0,
};

// zend_openssl_globals: the error queue lives as long as the thread in
// php (GINIT), so it outlasts a request
pub const Globals = struct {
    errors: ?Errors = null,
    errors_mark: ?Errors = null,
};

pub fn globals(vm: *VM) RuntimeError!*Globals {
    if (vm.openssl_globals) |p| return @ptrCast(@alignCast(p));
    const g = try vm.allocator.create(Globals);
    g.* = .{};
    vm.openssl_globals = g;
    return g;
}

pub fn deinitGlobals(vm: *VM) void {
    const p = vm.openssl_globals orelse return;
    const g: *Globals = @ptrCast(@alignCast(p));
    vm.allocator.destroy(g);
    vm.openssl_globals = null;
}

// php keeps ERR_get_error's unsigned long in an int
fn errCode(e: c_ulong) c_int {
    return @bitCast(@as(u32, @truncate(e)));
}

// php_openssl_store_errors: openssl's thread queue drained into the ring
pub fn storeErrors(vm: *VM) void {
    var code = errCode(c.ERR_get_error());
    if (code == 0) return;
    const g = globals(vm) catch {
        c.ERR_clear_error();
        return;
    };
    if (g.errors == null) g.errors = .{};
    const e = &g.errors.?;
    while (true) {
        e.top = (e.top + 1) % err_buffer_size;
        if (e.top == e.bottom) e.bottom = (e.bottom + 1) % err_buffer_size;
        e.buffer[e.top] = code;
        code = errCode(c.ERR_get_error());
        if (code == 0) break;
    }
}

// php_openssl_errors_set_mark
pub fn errorsSetMark(vm: *VM) void {
    const g = globals(vm) catch return;
    const e = g.errors orelse return;
    g.errors_mark = e;
}

// php_openssl_errors_restore_mark
pub fn errorsRestoreMark(vm: *VM) void {
    const g = globals(vm) catch return;
    if (g.errors == null) return;
    g.errors = g.errors_mark orelse Errors{};
}

// ---------------------------------------------------------------- libctx and config

// php's custom OSSL_LIB_CTX (openssl.libctx = custom, the default) with
// the default config loaded into it, and the config file php's functions
// read. php makes them per thread at GINIT; openssl's library context is
// thread-safe, so one serves the process
var init_mutex: sync.Mutex = .{};
var initialized = false;
var custom_libctx: ?*c.OSSL_LIB_CTX = null;
var conf_filename_buf: [open_basedir.max_path:0]u8 = @splat(0);
var conf_filename_len: usize = 0;

fn ensureInit() void {
    if (@atomicLoad(bool, &initialized, .acquire)) return;
    init_mutex.lock();
    defer init_mutex.unlock();
    if (initialized) return;
    // what loading the config leaves in the queue is php's startup, not a
    // function's; what the script's earlier calls left stays
    _ = c.ERR_set_mark();
    defer _ = c.ERR_pop_to_mark();
    // php_openssl_backend_init
    _ = c.OPENSSL_init_ssl(c.OPENSSL_INIT_LOAD_CONFIG, null);
    // php_openssl_backend_init_common
    const env = platform.getenv("OPENSSL_CONF") orelse platform.getenv("SSLEAY_CONF");
    const name: []const u8 = if (env) |e| e else blk: {
        const area = std.mem.span(c.X509_get_default_cert_area());
        break :blk std.fmt.bufPrint(&conf_filename_buf, "{s}/openssl.cnf", .{area}) catch "";
    };
    const n = @min(name.len, conf_filename_buf.len);
    if (env != null) @memcpy(conf_filename_buf[0..n], name[0..n]);
    conf_filename_len = n;
    conf_filename_buf[n] = 0;
    // php_openssl_backend_init_libctx
    custom_libctx = c.OSSL_LIB_CTX_new();
    if (custom_libctx) |lc| {
        _ = c.CONF_modules_load_file_ex(lc, null, null, c.CONF_MFLAGS_DEFAULT_SECTION | c.CONF_MFLAGS_IGNORE_MISSING_FILE | c.CONF_MFLAGS_IGNORE_RETURN_CODES);
    }
    @atomicStore(bool, &initialized, true, .release);
}

// PHP_OPENSSL_LIBCTX; null is openssl's default context
pub fn libctx() ?*c.OSSL_LIB_CTX {
    ensureInit();
    return custom_libctx;
}

// PHP_OPENSSL_PROPQ
pub const propq: [*c]const u8 = null;

// php_openssl_get_conf_filename
pub fn confFilename() [:0]const u8 {
    ensureInit();
    return conf_filename_buf[0..conf_filename_len :0];
}

// ---------------------------------------------------------------- errors php raises

// the running native's name, as php_error_docref and zend_argument_* print it
pub fn activeFunction(ctx: *NativeContext) []const u8 {
    if (ctx.vm.native_call) |call| return call.label;
    return ctx.call_name orelse "";
}

// php_error_docref(NULL, E_WARNING, ...)
pub fn warn(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): " ++ fmt, .{activeFunction(ctx)} ++ args);
    defer ctx.allocator.free(msg);
    try ctx.vm.emitWarning(msg);
}

// php_error_docref(NULL, E_DEPRECATED, ...)
pub fn deprecated(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): " ++ fmt, .{activeFunction(ctx)} ++ args);
    defer ctx.allocator.free(msg);
    try ctx.vm.raiseError(8192, msg);
}

pub fn throwFmt(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, args: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException(class, msg);
    return error.RuntimeError;
}

fn paramName(ctx: *NativeContext, arg_num: usize) []const u8 {
    if (native_params.get(activeFunction(ctx))) |sig| {
        if (arg_num >= 1 and arg_num - 1 < sig.params.len) return sig.params[arg_num - 1].name;
    }
    return "";
}

// zend_argument_error(class, arg_num, ...)
pub fn argumentError(ctx: *NativeContext, class: []const u8, arg_num: usize, comptime fmt: []const u8, args: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    const name = paramName(ctx, arg_num);
    if (name.len > 0) return throwFmt(ctx, class, "{s}(): Argument #{d} (${s}) {s}", .{ activeFunction(ctx), arg_num, name, msg });
    return throwFmt(ctx, class, "{s}(): Argument #{d} {s}", .{ activeFunction(ctx), arg_num, msg });
}

// zend_argument_value_error
pub fn argumentValueError(ctx: *NativeContext, arg_num: usize, comptime fmt: []const u8, args: anytype) RuntimeError {
    return argumentError(ctx, "ValueError", arg_num, fmt, args);
}

// zend_argument_must_not_be_empty_error
pub fn mustNotBeEmpty(ctx: *NativeContext, arg_num: usize) RuntimeError {
    return argumentValueError(ctx, arg_num, "must not be empty", .{});
}

// PHP_OPENSSL_CHECK_SIZE_T_TO_INT and friends: the length C's int can't hold
pub fn checkSizeToInt(ctx: *NativeContext, len: usize, comptime name: []const u8, arg_num: usize) RuntimeError!void {
    if (len > std.math.maxInt(c_int)) return argumentValueError(ctx, arg_num, name ++ " is too long", .{});
}

pub fn checkSizeToUint(ctx: *NativeContext, len: usize, comptime name: []const u8, arg_num: usize) RuntimeError!void {
    if (len > std.math.maxInt(c_uint)) return argumentValueError(ctx, arg_num, name ++ " is too long", .{});
}

pub fn checkLongToInt(ctx: *NativeContext, n: i64, comptime name: []const u8, arg_num: usize) RuntimeError!void {
    if (n > std.math.maxInt(c_int) or n < std.math.minInt(c_int)) return argumentValueError(ctx, arg_num, name ++ " is too long", .{});
}

// the _NULL_RETURN forms: zend_value_error, no argument named
pub fn exceedsInt(ctx: *NativeContext, too_long: bool, comptime name: []const u8) RuntimeError!bool {
    if (!too_long) return false;
    try ctx.vm.setPendingException("ValueError", name ++ " is too long");
    return true;
}

// ---------------------------------------------------------------- php_openssl_check_path

pub const PathBuf = [open_basedir.max_path + 1]u8;

// php_openssl_check_path_error: E_ERROR throws the ValueError naming the
// argument, anything else is a warning after the function's name. the
// exception is left pending: the caller goes on as php's does (its own
// warning still shows)
fn checkPathError(ctx: *NativeContext, arg_num: usize, is_error: bool, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    if (is_error) {
        const err = argumentValueError(ctx, arg_num, fmt, args);
        if (err == error.OutOfMemory) return err;
        return;
    }
    return warn(ctx, fmt, args);
}

// php_openssl_check_path_ex: the path made absolute (expand_filepath) into
// buf, refused when it holds a NUL byte, can't be expanded or open_basedir
// keeps it out. null for a refusal (an exception may be pending), "" for
// an empty path
pub fn checkPathEx(
    ctx: *NativeContext,
    file_path: []const u8,
    buf: *PathBuf,
    arg_num: usize,
    contains_file_protocol: bool,
    is_from_array: bool,
    option_name: ?[]const u8,
) RuntimeError!?[:0]const u8 {
    if (file_path.len == 0) {
        buf[0] = 0;
        return buf[0..0 :0];
    }
    var fs_path = file_path;
    if (contains_file_protocol) {
        const prefix_len = "file://".len;
        if (file_path.len <= prefix_len) return null;
        fs_path = file_path[prefix_len..];
    }
    var error_msg: ?[]const u8 = null;
    var is_error = false;
    var real: ?[]const u8 = null;
    if (std.mem.indexOfScalar(u8, fs_path, 0) != null) {
        error_msg = "must not contain any null bytes";
        is_error = true;
    } else {
        real = paths.expand(buf[0..open_basedir.max_path], fs_path);
        if (real == null) error_msg = "must be a valid file path";
    }
    if (error_msg) |msg| {
        if (arg_num == 0) {
            const title = option_name orelse "unknown";
            const label = if (is_from_array) "array item" else "option";
            try warn(ctx, "Path for {s} {s} {s}", .{ title, label, msg });
        } else if (is_from_array and option_name != null) {
            try checkPathError(ctx, arg_num, is_error, "option {s} array item {s}", .{ option_name.?, msg });
        } else if (is_from_array) {
            try checkPathError(ctx, arg_num, is_error, "array item {s}", .{msg});
        } else if (option_name) |opt| {
            try checkPathError(ctx, arg_num, is_error, "option {s} {s}", .{ opt, msg });
        } else {
            try checkPathError(ctx, arg_num, is_error, "{s}", .{msg});
        }
        return null;
    }
    const r = real.?;
    buf[r.len] = 0;
    if (!try open_basedir.allows(ctx.vm, activeFunction(ctx), r)) return null;
    return buf[0..r.len :0];
}

// php_openssl_check_path
pub fn checkPath(ctx: *NativeContext, file_path: []const u8, buf: *PathBuf, arg_num: usize) RuntimeError!?[:0]const u8 {
    return checkPathEx(ctx, file_path, buf, arg_num, false, false, null);
}

// php_openssl_check_path_str: a path given as "file://..."
pub fn checkPathStr(ctx: *NativeContext, file_path: []const u8, buf: *PathBuf, arg_num: usize) RuntimeError!?[:0]const u8 {
    return checkPathEx(ctx, file_path, buf, arg_num, true, false, null);
}

// ---------------------------------------------------------------- the classes

pub const pkey_class = "OpenSSLAsymmetricKey";
pub const certificate_class = "OpenSSLCertificate";
pub const request_class = "OpenSSLCertificateSigningRequest";

// php_openssl_pkey_object: the EVP_PKEY (ptr) and whether it is private (aux)
pub fn pkeyOf(obj: *PhpObject) ?*c.EVP_PKEY {
    return obj.native.get(c.EVP_PKEY, .openssl_pkey);
}

pub fn pkeyIsPrivate(obj: *PhpObject) bool {
    return obj.native.kind == .openssl_pkey and obj.native.aux != 0;
}

// php_openssl_is_pkey_ce: the class itself, it being final
pub fn isPkey(v: Value) bool {
    return v == .object and v.object.native.kind == .openssl_pkey;
}

pub fn isCertificate(v: Value) bool {
    return v == .object and v.object.native.kind == .x509;
}

pub fn isRequest(v: Value) bool {
    return v == .object and v.object.native.kind == .x509_request;
}

// php_openssl_pkey_object_init: a new OpenSSLAsymmetricKey owning pkey
pub fn pkeyObject(ctx: *NativeContext, pkey: *c.EVP_PKEY, is_private: bool) RuntimeError!*PhpObject {
    const obj = ctx.createObject(pkey_class) catch |err| {
        c.EVP_PKEY_free(pkey);
        return err;
    };
    obj.native = .{ .kind = .openssl_pkey, .ptr = @intFromPtr(pkey), .aux = @intFromBool(is_private) };
    return obj;
}

pub fn pkeyResult(ctx: *NativeContext, pkey: *c.EVP_PKEY, is_private: bool) RuntimeError!NativeResult {
    return NativeResult.borrowed(.{ .object = try pkeyObject(ctx, pkey, is_private) });
}

// a new OpenSSLCertificate owning x509 (one reference, the caller's)
pub fn certificateObject(ctx: *NativeContext, x509: *c.X509) RuntimeError!*PhpObject {
    const obj = ctx.createObject(certificate_class) catch |err| {
        c.X509_free(x509);
        return err;
    };
    obj.native = .{ .kind = .x509, .ptr = @intFromPtr(x509) };
    return obj;
}

pub fn certificateOf(obj: *PhpObject) ?*c.X509 {
    return obj.native.get(c.X509, .x509);
}

pub fn requestObject(ctx: *NativeContext, csr: *c.X509_REQ) RuntimeError!*PhpObject {
    const obj = ctx.createObject(request_class) catch |err| {
        c.X509_REQ_free(csr);
        return err;
    };
    obj.native = .{ .kind = .x509_request, .ptr = @intFromPtr(csr) };
    return obj;
}

pub fn requestOf(obj: *PhpObject) ?*c.X509_REQ {
    return obj.native.get(c.X509_REQ, .x509_request);
}

// free_obj of the classes with a handle
fn cleanupObject(obj: *PhpObject) bool {
    switch (obj.native.kind) {
        .openssl_pkey => if (pkeyOf(obj)) |k| c.EVP_PKEY_free(k),
        .x509 => if (certificateOf(obj)) |x| c.X509_free(x),
        .x509_request => if (requestOf(obj)) |r| c.X509_REQ_free(r),
        .openssl_session => if (sessionOf(obj)) |s| c.SSL_SESSION_free(s),
        else => {},
    }
    obj.native = .{};
    return true;
}

pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled) continue;
        switch (obj.native.kind) {
            .openssl_pkey, .x509, .x509_request, .openssl_session => _ = cleanupObject(obj),
            else => {},
        }
    }
}

// ---------------------------------------------------------------- Openssl\Psk

pub const exception_class = "Openssl\\OpensslException";
pub const psk_class = "Openssl\\Psk";
pub const session_class = "Openssl\\Session";

// PHP_OPENSSL_PSK_MAX_PSK_LEN and _MAX_IDENTITY_LEN (openssl's PSK_MAX_*)
pub const PSK_MAX_PSK_LEN: usize = 256;
pub const PSK_MAX_IDENTITY_LEN: usize = 128;

// php_openssl_is_psk_ce
pub fn isPsk(v: Value) bool {
    return v == .object and std.ascii.eqlIgnoreCase(v.object.class_name, psk_class);
}

// php_openssl_psk_get_psk: null unless the property holds a string
pub fn pskOf(obj: *PhpObject) ?[]const u8 {
    const v = obj.get("psk");
    return if (v == .string) v.string.bytes() else null;
}

// php_openssl_psk_get_identity: null for a null identity or anything but a string
pub fn pskIdentityOf(obj: *PhpObject) ?[]const u8 {
    const v = obj.get("identity");
    return if (v == .string) v.string.bytes() else null;
}

fn thisObject(ctx: *NativeContext) ?*PhpObject {
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    return if (v == .object) v.object else null;
}

fn throwClass(ctx: *NativeContext, class: []const u8, msg: []const u8) RuntimeError!NativeResult {
    try ctx.vm.setPendingException(class, msg);
    return error.RuntimeError;
}

// ZEND_PARSE_PARAMETERS_NONE and friends
fn checkArgCount(ctx: *NativeContext, label: []const u8, n: usize, min: usize, max: usize) RuntimeError!void {
    if (!try @import("../spl_iterator_classes.zig").argCount(ctx, label, n, min, max)) return error.RuntimeError;
}

// zend_throw_exception with one already thrown: that one becomes the new
// one's previous
pub fn throwChained(ctx: *NativeContext, class: []const u8, msg: []const u8) RuntimeError!void {
    const vm = ctx.vm;
    const previous = vm.takePending();
    defer if (previous) |p| vm.stackRelease(p);
    try vm.setPendingException(class, msg);
    if (previous) |p| try vm.pending_exception.?.object.set(ctx.allocator, "previous", p);
}

// zend_update_property on an initialized readonly property throws, and
// the constructor goes on
fn updateReadonly(ctx: *NativeContext, obj: *PhpObject, comptime class: []const u8, comptime prop: []const u8, v: Value) RuntimeError!void {
    if (obj.rawForScope(prop, null) == .undef) return obj.set(ctx.allocator, prop, v);
    try throwChained(ctx, "Error", "Cannot modify readonly property " ++ class ++ "::$" ++ prop);
}

// Openssl\Psk::__construct(string $psk, ?string $identity = null)
fn pskConstruct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = psk_class ++ "::__construct";
    try checkArgCount(ctx, label, args.len, 1, 2);
    const p = Args.init(ctx, label, args);
    const psk = try p.str(0, "psk");
    const identity = if (args.len > 1) try p.strOrNull(1, "identity") else null;
    if (psk.len == 0) return p.valueError(0, "psk", "must not be empty");
    if (psk.len > PSK_MAX_PSK_LEN) return p.valueError(0, "psk", "must not exceed 256 bytes");
    if (identity) |id| if (id.len > PSK_MAX_IDENTITY_LEN) return p.valueError(1, "identity", "must not exceed 128 bytes");
    const this = thisObject(ctx) orelse return NativeResult.scalar(.null);
    const psk_str = try Value.String.create(ctx.allocator, psk);
    defer psk_str.release();
    try updateReadonly(ctx, this, psk_class, "psk", .{ .string = psk_str });
    if (identity) |id| {
        const id_str = try Value.String.create(ctx.allocator, id);
        defer id_str.release();
        try updateReadonly(ctx, this, psk_class, "identity", .{ .string = id_str });
    } else try updateReadonly(ctx, this, psk_class, "identity", .null);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    return NativeResult.scalar(.null);
}

// ---------------------------------------------------------------- Openssl\Session

// php_openssl_session_object: the SSL_SESSION, one reference the object owns
pub fn sessionOf(obj: *PhpObject) ?*c.SSL_SESSION {
    return obj.native.get(c.SSL_SESSION, .openssl_session);
}

// php_openssl_is_session_ce
pub fn isSession(v: Value) bool {
    return v == .object and std.ascii.eqlIgnoreCase(v.object.class_name, session_class);
}

fn setSessionId(ctx: *NativeContext, obj: *PhpObject, session: *c.SSL_SESSION) RuntimeError!void {
    var id_len: c_uint = 0;
    const id = c.SSL_SESSION_get_id(session, &id_len);
    const s = try Value.String.create(ctx.allocator, if (id_len > 0) id[0..id_len] else "");
    defer s.release();
    try obj.set(ctx.allocator, "id", .{ .string = s });
}

// php_openssl_session_object_init: a new Openssl\Session taking the
// caller's reference to session
pub fn sessionObject(ctx: *NativeContext, session: *c.SSL_SESSION) RuntimeError!*PhpObject {
    const obj = ctx.createObject(session_class) catch |err| {
        c.SSL_SESSION_free(session);
        return err;
    };
    obj.native = .{ .kind = .openssl_session, .ptr = @intFromPtr(session) };
    try setSessionId(ctx, obj, session);
    return obj;
}

// PHP_OPENSSL_SESSION_CHECK
fn thisSession(ctx: *NativeContext) RuntimeError!*c.SSL_SESSION {
    const this = thisObject(ctx) orelse return error.RuntimeError;
    if (sessionOf(this)) |s| return s;
    try ctx.vm.setPendingException(exception_class, "Session is not valid");
    return error.RuntimeError;
}

// a mem BIO's contents (BIO_get_mem_data)
fn bioBytes(bio: *c.BIO) []const u8 {
    var data: [*c]u8 = null;
    const len = c.BIO_ctrl(bio, c.BIO_CTRL_INFO, 0, @ptrCast(&data));
    return if (len > 0) data[0..@intCast(len)] else "";
}

fn sessionExport(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = session_class ++ "::export";
    try checkArgCount(ctx, label, args.len, 0, 1);
    const format = if (args.len > 0) try Args.init(ctx, label, args).long(0, "format") else backend.ENCODING_PEM;
    const session = try thisSession(ctx);
    if (format == backend.ENCODING_DER) {
        const len = c.i2d_SSL_SESSION(session, null);
        if (len <= 0) return throwClass(ctx, exception_class, "Failed to export session");
        const out = try ctx.allocator.alloc(u8, @intCast(len));
        defer ctx.allocator.free(out);
        var p: [*c]u8 = out.ptr;
        _ = c.i2d_SSL_SESSION(session, &p);
        return NativeResult.copyString(ctx.allocator, out);
    }
    if (format == backend.ENCODING_PEM) {
        const bio = c.BIO_new(c.BIO_s_mem()) orelse return throwClass(ctx, exception_class, "Failed to create BIO");
        defer _ = c.BIO_free(bio);
        if (c.PEM_write_bio_SSL_SESSION(bio, session) == 0) return throwClass(ctx, exception_class, "Failed to export session as PEM");
        return NativeResult.copyString(ctx.allocator, bioBytes(bio));
    }
    return Args.init(ctx, label, args).valueError(0, "format", "must be OPENSSL_ENCODING_DER or OPENSSL_ENCODING_PEM");
}

fn sessionImport(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = session_class ++ "::import";
    try checkArgCount(ctx, label, args.len, 1, 2);
    const p = Args.init(ctx, label, args);
    const data = try p.str(0, "data");
    const format = if (args.len > 1) try p.long(1, "format") else backend.ENCODING_PEM;
    var session: ?*c.SSL_SESSION = null;
    if (format == backend.ENCODING_DER) {
        var ptr: [*c]const u8 = data.ptr;
        session = c.d2i_SSL_SESSION(null, &ptr, @intCast(@min(data.len, std.math.maxInt(c_long))));
    } else if (format == backend.ENCODING_PEM) {
        if (c.BIO_new_mem_buf(data.ptr, @intCast(@min(data.len, std.math.maxInt(c_int))))) |bio| {
            session = c.PEM_read_bio_SSL_SESSION(bio, null, null, null);
            _ = c.BIO_free(bio);
        }
    } else return p.valueError(1, "format", "must be OPENSSL_ENCODING_DER or OPENSSL_ENCODING_PEM");
    const s = session orelse return throwClass(ctx, exception_class, "Failed to import session data");
    return NativeResult.borrowed(.{ .object = try sessionObject(ctx, s) });
}

fn sessionIsResumable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::isResumable", args.len, 0, 0);
    return NativeResult.scalar(.{ .bool = c.SSL_SESSION_is_resumable(try thisSession(ctx)) != 0 });
}

fn sessionGetTimeout(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::getTimeout", args.len, 0, 0);
    return NativeResult.scalar(.{ .int = c.SSL_SESSION_get_timeout(try thisSession(ctx)) });
}

fn sessionGetCreatedAt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::getCreatedAt", args.len, 0, 0);
    const session = try thisSession(ctx);
    // SSL_SESSION_get_time_ex where openssl has it (3.3)
    const t: i64 = if (@hasDecl(c, "SSL_SESSION_get_time_ex")) @intCast(c.SSL_SESSION_get_time_ex(session)) else c.SSL_SESSION_get_time(session);
    return NativeResult.scalar(.{ .int = t });
}

fn sessionGetProtocol(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::getProtocol", args.len, 0, 0);
    const name: []const u8 = switch (c.SSL_SESSION_get_protocol_version(try thisSession(ctx))) {
        c.TLS1_3_VERSION => "TLSv1.3",
        c.TLS1_2_VERSION => "TLSv1.2",
        c.TLS1_1_VERSION => "TLSv1.1",
        c.TLS1_VERSION => "TLSv1.0",
        else => return NativeResult.scalar(.null),
    };
    return NativeResult.copyString(ctx.allocator, name);
}

fn sessionGetCipher(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::getCipher", args.len, 0, 0);
    const cipher = c.SSL_SESSION_get0_cipher(try thisSession(ctx)) orelse return NativeResult.scalar(.null);
    return NativeResult.copyString(ctx.allocator, std.mem.span(c.SSL_CIPHER_get_name(cipher)));
}

fn sessionHasTicket(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::hasTicket", args.len, 0, 0);
    return NativeResult.scalar(.{ .bool = c.SSL_SESSION_has_ticket(try thisSession(ctx)) != 0 });
}

fn sessionGetTicketLifetimeHint(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::getTicketLifetimeHint", args.len, 0, 0);
    const session = try thisSession(ctx);
    if (c.SSL_SESSION_has_ticket(session) == 0) return NativeResult.scalar(.null);
    // (zend_long) of an unsigned long
    return NativeResult.scalar(.{ .int = @bitCast(@as(u64, c.SSL_SESSION_get_ticket_lifetime_hint(session))) });
}

fn sessionSerialize(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try checkArgCount(ctx, session_class ++ "::__serialize", args.len, 0, 0);
    const session = try thisSession(ctx);
    const bio = c.BIO_new(c.BIO_s_mem()) orelse return throwClass(ctx, exception_class, "Failed to serialize session");
    defer _ = c.BIO_free(bio);
    if (c.PEM_write_bio_SSL_SESSION(bio, session) == 0) return throwClass(ctx, exception_class, "Failed to serialize session");
    const arr = try ctx.createArray();
    try arr.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("pem") }, bioBytes(bio));
    return NativeResult.borrowed(.{ .array = arr });
}

fn sessionUnserialize(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = session_class ++ "::__unserialize";
    try checkArgCount(ctx, label, args.len, 1, 1);
    if (args[0] != .array) return Args.init(ctx, label, args).typeError(0, "data", "array");
    const this = thisObject(ctx) orelse return NativeResult.scalar(.null);
    if (sessionOf(this) != null) return throwClass(ctx, "Error", "Cannot call Openssl\\Session::__unserialize() on an already-initialized session");
    const pem = args[0].array.get(.{ .string = Value.String.borrowed("pem") });
    if (pem != .string) return throwClass(ctx, exception_class, "Invalid serialization data");
    const bytes = pem.string.bytes();
    const bio = c.BIO_new_mem_buf(bytes.ptr, @intCast(@min(bytes.len, std.math.maxInt(c_int)))) orelse return throwClass(ctx, exception_class, "Failed to unserialize session");
    const session = c.PEM_read_bio_SSL_SESSION(bio, null, null, null);
    _ = c.BIO_free(bio);
    const s = session orelse return throwClass(ctx, exception_class, "Failed to unserialize session");
    this.native = .{ .kind = .openssl_session, .ptr = @intFromPtr(s) };
    try setSessionId(ctx, this, s);
    return NativeResult.scalar(.null);
}

fn registerTlsClasses(vm: *VM, a: std.mem.Allocator) !void {
    try vm.classes.put(a, exception_class, .{ .name = exception_class, .parent = "Exception" });

    var psk = ClassDef{ .name = psk_class, .is_final = true, .no_dynamic_properties = true };
    inline for (.{ .{ "MAX_PSK_LEN", PSK_MAX_PSK_LEN }, .{ "MAX_IDENTITY_LEN", PSK_MAX_IDENTITY_LEN } }) |k| {
        try psk.constants.put(a, k[0], .{ .int = k[1] });
        try psk.constant_order.append(a, k[0]);
        try psk.constant_types.put(a, k[0], "int");
    }
    try psk.properties.append(a, .{ .name = "psk", .default = .undef, .is_readonly = true, .type_str = "string" });
    try psk.properties.append(a, .{ .name = "identity", .default = .undef, .is_readonly = true, .type_str = "?string" });
    try psk.methods.put(a, "__construct", .{ .name = "__construct", .arity = 2 });
    psk.slot_layout = try vm.buildSlotLayout(&psk);
    try vm.classes.put(a, psk_class, psk);
    try vm.native_fns.put(a, psk_class ++ "::__construct", pskConstruct);

    var session = ClassDef{ .name = session_class, .is_final = true, .uncloneable = true, .no_dynamic_properties = true, .native_cleanup = cleanupObject };
    try session.properties.append(a, .{ .name = "id", .default = .undef, .is_readonly = true, .type_str = "string" });
    const methods = .{
        .{ "export", 1, sessionExport },
        .{ "import", 2, sessionImport },
        .{ "isResumable", 0, sessionIsResumable },
        .{ "getTimeout", 0, sessionGetTimeout },
        .{ "getCreatedAt", 0, sessionGetCreatedAt },
        .{ "getProtocol", 0, sessionGetProtocol },
        .{ "getCipher", 0, sessionGetCipher },
        .{ "hasTicket", 0, sessionHasTicket },
        .{ "getTicketLifetimeHint", 0, sessionGetTicketLifetimeHint },
        .{ "__serialize", 0, sessionSerialize },
        .{ "__unserialize", 1, sessionUnserialize },
    };
    inline for (methods) |m| try session.methods.put(a, m[0], .{ .name = m[0], .arity = m[1], .is_static = comptime std.mem.eql(u8, m[0], "import") });
    session.slot_layout = try vm.buildSlotLayout(&session);
    try vm.classes.put(a, session_class, session);
    inline for (methods) |m| try vm.native_fns.put(a, session_class ++ "::" ++ m[0], m[2]);
}

// PHP_MINIT_FUNCTION(openssl): the classes and constants. the classes'
// construct refusals and missing clone handlers are set with the other
// internal classes' in vm.zig
pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    for ([_][]const u8{ certificate_class, request_class, pkey_class }) |name| {
        var def = ClassDef{ .name = name, .is_final = true, .uncloneable = true, .native_cleanup = cleanupObject };
        def.slot_layout = try vm.buildSlotLayout(&def);
        try vm.classes.put(a, name, def);
    }
    try registerTlsClasses(vm, a);
    try registerConstants(vm, a);
}

// register_openssl_symbols
fn registerConstants(vm: *VM, a: std.mem.Allocator) !void {
    const cs = &vm.php_constants;
    try cs.put(a, "OPENSSL_VERSION_TEXT", .{ .string = Value.String.borrowed(c.OPENSSL_VERSION_TEXT) });
    try cs.put(a, "OPENSSL_VERSION_NUMBER", .{ .int = c.OPENSSL_VERSION_NUMBER });
    try cs.put(a, "OPENSSL_DEFAULT_STREAM_CIPHERS", .{ .string = Value.String.borrowed(OPENSSL_DEFAULT_STREAM_CIPHERS) });
    const longs = .{
        .{ "X509_PURPOSE_SSL_CLIENT", "", c.X509_PURPOSE_SSL_CLIENT },
        .{ "X509_PURPOSE_SSL_SERVER", "", c.X509_PURPOSE_SSL_SERVER },
        .{ "X509_PURPOSE_NS_SSL_SERVER", "", c.X509_PURPOSE_NS_SSL_SERVER },
        .{ "X509_PURPOSE_SMIME_SIGN", "", c.X509_PURPOSE_SMIME_SIGN },
        .{ "X509_PURPOSE_SMIME_ENCRYPT", "", c.X509_PURPOSE_SMIME_ENCRYPT },
        .{ "X509_PURPOSE_CRL_SIGN", "", c.X509_PURPOSE_CRL_SIGN },
        .{ "X509_PURPOSE_ANY", "", c.X509_PURPOSE_ANY },
        .{ "X509_PURPOSE_OCSP_HELPER", "", c.X509_PURPOSE_OCSP_HELPER },
        .{ "X509_PURPOSE_TIMESTAMP_SIGN", "", c.X509_PURPOSE_TIMESTAMP_SIGN },
        .{ "OPENSSL_ALGO_SHA1", "", backend.OPENSSL_ALGO_SHA1 },
        .{ "OPENSSL_ALGO_MD5", "", backend.OPENSSL_ALGO_MD5 },
        .{ "OPENSSL_ALGO_MD4", "OPENSSL_NO_MD4", backend.OPENSSL_ALGO_MD4 },
        .{ "OPENSSL_ALGO_SHA224", "", backend.OPENSSL_ALGO_SHA224 },
        .{ "OPENSSL_ALGO_SHA256", "", backend.OPENSSL_ALGO_SHA256 },
        .{ "OPENSSL_ALGO_SHA384", "", backend.OPENSSL_ALGO_SHA384 },
        .{ "OPENSSL_ALGO_SHA512", "", backend.OPENSSL_ALGO_SHA512 },
        .{ "OPENSSL_ALGO_RMD160", "OPENSSL_NO_RMD160", backend.OPENSSL_ALGO_RMD160 },
        .{ "PKCS7_DETACHED", "", c.PKCS7_DETACHED },
        .{ "PKCS7_TEXT", "", c.PKCS7_TEXT },
        .{ "PKCS7_NOINTERN", "", c.PKCS7_NOINTERN },
        .{ "PKCS7_NOVERIFY", "", c.PKCS7_NOVERIFY },
        .{ "PKCS7_NOCHAIN", "", c.PKCS7_NOCHAIN },
        .{ "PKCS7_NOCERTS", "", c.PKCS7_NOCERTS },
        .{ "PKCS7_NOATTR", "", c.PKCS7_NOATTR },
        .{ "PKCS7_BINARY", "", c.PKCS7_BINARY },
        .{ "PKCS7_NOSIGS", "", c.PKCS7_NOSIGS },
        .{ "PKCS7_NOOLDMIMETYPE", "", c.PKCS7_NOOLDMIMETYPE },
        .{ "PKCS7_NOSMIMECAP", "", c.PKCS7_NOSMIMECAP },
        .{ "PKCS7_CRLFEOL", "", c.PKCS7_CRLFEOL },
        .{ "PKCS7_NOCRL", "", c.PKCS7_NOCRL },
        .{ "PKCS7_NO_DUAL_CONTENT", "", c.PKCS7_NO_DUAL_CONTENT },
        .{ "OPENSSL_CMS_DETACHED", "", c.CMS_DETACHED },
        .{ "OPENSSL_CMS_TEXT", "", c.CMS_TEXT },
        .{ "OPENSSL_CMS_NOINTERN", "", c.CMS_NOINTERN },
        .{ "OPENSSL_CMS_NOVERIFY", "", c.CMS_NOVERIFY },
        .{ "OPENSSL_CMS_NOCERTS", "", c.CMS_NOCERTS },
        .{ "OPENSSL_CMS_NOATTR", "", c.CMS_NOATTR },
        .{ "OPENSSL_CMS_BINARY", "", c.CMS_BINARY },
        .{ "OPENSSL_CMS_NOSIGS", "", c.CMS_NOSIGS },
        .{ "OPENSSL_CMS_OLDMIMETYPE", "", c.CMS_NOOLDMIMETYPE },
        .{ "OPENSSL_PKCS1_PADDING", "", c.RSA_PKCS1_PADDING },
        .{ "OPENSSL_NO_PADDING", "", c.RSA_NO_PADDING },
        .{ "OPENSSL_PKCS1_OAEP_PADDING", "", c.RSA_PKCS1_OAEP_PADDING },
        .{ "OPENSSL_PKCS1_PSS_PADDING", "", c.RSA_PKCS1_PSS_PADDING },
        .{ "OPENSSL_RSA_PSS_SALTLEN_DIGEST", "", c.RSA_PSS_SALTLEN_DIGEST },
        .{ "OPENSSL_RSA_PSS_SALTLEN_AUTO", "", c.RSA_PSS_SALTLEN_AUTO },
        .{ "OPENSSL_RSA_PSS_SALTLEN_MAX", "", c.RSA_PSS_SALTLEN_MAX },
        .{ "OPENSSL_CIPHER_RC2_40", "OPENSSL_NO_RC2", backend.PHP_OPENSSL_CIPHER_RC2_40 },
        .{ "OPENSSL_CIPHER_RC2_128", "OPENSSL_NO_RC2", backend.PHP_OPENSSL_CIPHER_RC2_128 },
        .{ "OPENSSL_CIPHER_RC2_64", "OPENSSL_NO_RC2", backend.PHP_OPENSSL_CIPHER_RC2_64 },
        .{ "OPENSSL_CIPHER_DES", "OPENSSL_NO_DES", backend.PHP_OPENSSL_CIPHER_DES },
        .{ "OPENSSL_CIPHER_3DES", "OPENSSL_NO_DES", backend.PHP_OPENSSL_CIPHER_3DES },
        .{ "OPENSSL_CIPHER_AES_128_CBC", "", backend.PHP_OPENSSL_CIPHER_AES_128_CBC },
        .{ "OPENSSL_CIPHER_AES_192_CBC", "", backend.PHP_OPENSSL_CIPHER_AES_192_CBC },
        .{ "OPENSSL_CIPHER_AES_256_CBC", "", backend.PHP_OPENSSL_CIPHER_AES_256_CBC },
        .{ "OPENSSL_KEYTYPE_RSA", "", backend.OPENSSL_KEYTYPE_RSA },
        .{ "OPENSSL_KEYTYPE_DSA", "OPENSSL_NO_DSA", backend.OPENSSL_KEYTYPE_DSA },
        .{ "OPENSSL_KEYTYPE_DH", "", backend.OPENSSL_KEYTYPE_DH },
        .{ "OPENSSL_KEYTYPE_EC", "OPENSSL_NO_EC", backend.OPENSSL_KEYTYPE_EC },
        .{ "OPENSSL_KEYTYPE_X25519", "", backend.OPENSSL_KEYTYPE_X25519 },
        .{ "OPENSSL_KEYTYPE_ED25519", "", backend.OPENSSL_KEYTYPE_ED25519 },
        .{ "OPENSSL_KEYTYPE_X448", "", backend.OPENSSL_KEYTYPE_X448 },
        .{ "OPENSSL_KEYTYPE_ED448", "", backend.OPENSSL_KEYTYPE_ED448 },
        .{ "OPENSSL_RAW_DATA", "", OPENSSL_RAW_DATA },
        .{ "OPENSSL_ZERO_PADDING", "", OPENSSL_ZERO_PADDING },
        .{ "OPENSSL_DONT_ZERO_PAD_KEY", "", OPENSSL_DONT_ZERO_PAD_KEY },
        .{ "OPENSSL_TLSEXT_SERVER_NAME", "", 1 },
        .{ "OPENSSL_ENCODING_DER", "", backend.ENCODING_DER },
        .{ "OPENSSL_ENCODING_SMIME", "", backend.ENCODING_SMIME },
        .{ "OPENSSL_ENCODING_PEM", "", backend.ENCODING_PEM },
    };
    // php leaves out what the openssl build was configured without
    inline for (longs) |k| {
        if (comptime k[1].len == 0 or !@hasDecl(c, k[1])) try cs.put(a, k[0], .{ .int = k[2] });
    }
}

// ---------------------------------------------------------------- argument helpers

fn zpp(ctx: *NativeContext, args: []const Value) Args {
    return Args.init(ctx, activeFunction(ctx), args);
}

fn arg(args: []const Value, i: usize) Value {
    return if (i < args.len) args[i] else .null;
}

// Z_PARAM_ARRAY / "a!"
fn arrayArg(ctx: *NativeContext, args: []const Value, i: usize, name: []const u8, nullable: bool) RuntimeError!?*PhpArray {
    if (i >= args.len) return null;
    const v = args[i];
    if (v == .array) return v.array;
    if (nullable and (v == .null or v == .undef)) return null;
    return zpp(ctx, args).typeError(i, name, if (nullable) "?array" else "array");
}

// Z_PARAM_STR_OR_LONG
const StrOrLong = union(enum) { str: []const u8, long: i64 };

fn strOrLongArg(ctx: *NativeContext, args: []const Value, i: usize, name: []const u8) RuntimeError!StrOrLong {
    const v = args[i];
    switch (v) {
        .string => |s| return .{ .str = s.bytes() },
        .int => |n| return .{ .long = n },
        .object => return .{ .str = try zpp(ctx, args).strAs(i, name, "string|int") },
        else => return .{ .long = try zpp(ctx, args).longAs(i, name, "string|int") },
    }
}

// a by-reference output (ZEND_TRY_ASSIGN_REF_*): the caller's variable
// takes its own reference to the value
fn assignRef(ctx: *NativeContext, args: []const Value, i: usize, v: Value) void {
    ctx.setCallerVar(i, args.len, v);
}

fn assignRefString(ctx: *NativeContext, args: []const Value, i: usize, bytes: []const u8) RuntimeError!void {
    const s = try Value.String.create(ctx.allocator, bytes);
    defer s.release();
    assignRef(ctx, args, i, .{ .string = s });
}

fn boolResult(b: bool) NativeResult {
    return NativeResult.scalar(.{ .bool = b });
}

// the bytes a C string-taking openssl call needs, cut at a NUL as C reads it
fn cstr(ctx: *NativeContext, bytes: []const u8) RuntimeError![:0]const u8 {
    return ctx.vm.transientZ(bytes);
}

// ---------------------------------------------------------------- functions

// a result, or the exception the function raised on its way to it (a
// warning handler's, or a ValueError a helper left pending)
fn finish(comptime inner: fn (*NativeContext, []const Value) RuntimeError!NativeResult) fn (*NativeContext, []const Value) RuntimeError!NativeResult {
    return struct {
        fn wrapped(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
            const result = try inner(ctx, args);
            if (ctx.vm.pending_exception != null) {
                if (result.value == .string) result.value.string.release();
                return error.RuntimeError;
            }
            return result;
        }
    }.wrapped;
}

pub const entries = .{
    .{ "openssl_get_cert_locations", finish(openssl_get_cert_locations) },
    .{ "openssl_pkey_new", finish(openssl_pkey_new) },
    .{ "openssl_pkey_export_to_file", finish(openssl_pkey_export_to_file) },
    .{ "openssl_pkey_export", finish(openssl_pkey_export) },
    .{ "openssl_pkey_get_public", finish(openssl_pkey_get_public) },
    .{ "openssl_get_publickey", finish(openssl_pkey_get_public) },
    .{ "openssl_pkey_free", finish(openssl_pkey_free) },
    .{ "openssl_free_key", finish(openssl_pkey_free) },
    .{ "openssl_pkey_get_private", finish(openssl_pkey_get_private) },
    .{ "openssl_get_privatekey", finish(openssl_pkey_get_private) },
    .{ "openssl_pkey_get_details", finish(openssl_pkey_get_details) },
    .{ "openssl_dh_compute_key", finish(openssl_dh_compute_key) },
    .{ "openssl_pkey_derive", finish(openssl_pkey_derive) },
    .{ "openssl_pbkdf2", finish(openssl_pbkdf2) },
    .{ "openssl_private_encrypt", finish(openssl_private_encrypt) },
    .{ "openssl_private_decrypt", finish(openssl_private_decrypt) },
    .{ "openssl_public_encrypt", finish(openssl_public_encrypt) },
    .{ "openssl_public_decrypt", finish(openssl_public_decrypt) },
    .{ "openssl_error_string", finish(openssl_error_string) },
    .{ "openssl_sign", finish(openssl_sign) },
    .{ "openssl_verify", finish(openssl_verify) },
    .{ "openssl_seal", finish(openssl_seal) },
    .{ "openssl_open", finish(openssl_open) },
    .{ "openssl_get_md_methods", finish(openssl_get_md_methods) },
    .{ "openssl_get_cipher_methods", finish(openssl_get_cipher_methods) },
    .{ "openssl_get_curve_names", finish(openssl_get_curve_names) },
    .{ "openssl_digest", finish(openssl_digest) },
    .{ "openssl_encrypt", finish(openssl_encrypt) },
    .{ "openssl_decrypt", finish(openssl_decrypt) },
    .{ "openssl_cipher_iv_length", finish(openssl_cipher_iv_length) },
    .{ "openssl_cipher_key_length", finish(openssl_cipher_key_length) },
    .{ "openssl_random_pseudo_bytes", finish(openssl_random_pseudo_bytes) },
    .{ "openssl_x509_export_to_file", finish(openssl_x509_export_to_file) },
    .{ "openssl_spki_new", finish(openssl_spki_new) },
    .{ "openssl_spki_verify", finish(openssl_spki_verify) },
    .{ "openssl_spki_export", finish(openssl_spki_export) },
    .{ "openssl_spki_export_challenge", finish(openssl_spki_export_challenge) },
    .{ "openssl_x509_export", finish(openssl_x509_export) },
    .{ "openssl_x509_fingerprint", finish(openssl_x509_fingerprint) },
    .{ "openssl_x509_check_private_key", finish(openssl_x509_check_private_key) },
    .{ "openssl_x509_verify", finish(openssl_x509_verify) },
    .{ "openssl_x509_parse", finish(openssl_x509_parse) },
    .{ "openssl_x509_checkpurpose", finish(openssl_x509_checkpurpose) },
    .{ "openssl_x509_read", finish(openssl_x509_read) },
    .{ "openssl_x509_free", finish(openssl_x509_free) },
    .{ "openssl_pkcs12_export_to_file", finish(openssl_pkcs12_export_to_file) },
    .{ "openssl_pkcs12_export", finish(openssl_pkcs12_export) },
    .{ "openssl_pkcs12_read", finish(openssl_pkcs12_read) },
    .{ "openssl_csr_export_to_file", finish(openssl_csr_export_to_file) },
    .{ "openssl_csr_export", finish(openssl_csr_export) },
    .{ "openssl_csr_sign", finish(openssl_csr_sign) },
    .{ "openssl_csr_new", finish(openssl_csr_new) },
    .{ "openssl_csr_get_subject", finish(openssl_csr_get_subject) },
    .{ "openssl_csr_get_public_key", finish(openssl_csr_get_public_key) },
    .{ "openssl_pkcs7_verify", finish(openssl_pkcs7_verify) },
    .{ "openssl_pkcs7_encrypt", finish(openssl_pkcs7_encrypt) },
    .{ "openssl_pkcs7_read", finish(openssl_pkcs7_read) },
    .{ "openssl_pkcs7_sign", finish(openssl_pkcs7_sign) },
    .{ "openssl_pkcs7_decrypt", finish(openssl_pkcs7_decrypt) },
    .{ "openssl_cms_verify", finish(openssl_cms_verify) },
    .{ "openssl_cms_encrypt", finish(openssl_cms_encrypt) },
    .{ "openssl_cms_read", finish(openssl_cms_read) },
    .{ "openssl_cms_sign", finish(openssl_cms_sign) },
    .{ "openssl_cms_decrypt", finish(openssl_cms_decrypt) },
};

fn openssl_get_cert_locations(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    ensureInit();
    const arr = try ctx.createArray();
    const rows = .{
        .{ "default_cert_file", c.X509_get_default_cert_file() },
        .{ "default_cert_file_env", c.X509_get_default_cert_file_env() },
        .{ "default_cert_dir", c.X509_get_default_cert_dir() },
        .{ "default_cert_dir_env", c.X509_get_default_cert_dir_env() },
        .{ "default_private_dir", c.X509_get_default_private_dir() },
        .{ "default_default_cert_area", c.X509_get_default_cert_area() },
    };
    inline for (rows) |r| try arr.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed(r[0]) }, std.mem.span(r[1]));
    try arr.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("ini_cafile") }, iniString(ctx.vm, "openssl.cafile"));
    try arr.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("ini_capath") }, iniString(ctx.vm, "openssl.capath"));
    return NativeResult.borrowed(.{ .array = arr });
}

// zend_ini_str: the setting as the script sees it, "" when unset
pub fn iniString(vm: *VM, name: []const u8) []const u8 {
    return vm.ini_settings.get(name) orelse @import("../../ini_config.zig").get(name) orelse "";
}

// PHP_SSL_REQ_PARSE for functions taking an options array
fn parseConfig(ctx: *NativeContext, req: *backend.X509Request, optional_args: ?*PhpArray) RuntimeError!bool {
    return backend.parseConfig(ctx, req, optional_args);
}

fn openssl_pkey_new(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const options = try arrayArg(ctx, args, 0, "options", true);
    if (options) |opts| {
        const kinds = .{ "rsa", "dsa", "dh", "ec", "x25519", "ed25519", "x448", "ed448" };
        inline for (kinds) |kind| {
            if (backend.hashFind(opts, kind)) |data| if (data == .array) {
                const d = data.array;
                if (comptime std.mem.eql(u8, kind, "rsa")) {
                    const pkey = v3.pkeyInitRsa(ctx, d) orelse return boolResult(false);
                    return pkeyResult(ctx, pkey, true);
                } else if (comptime std.mem.eql(u8, kind, "dsa") or std.mem.eql(u8, kind, "dh") or std.mem.eql(u8, kind, "ec")) {
                    var is_private = false;
                    const pkey = (if (comptime std.mem.eql(u8, kind, "dsa"))
                        v3.pkeyInitDsa(ctx, d, &is_private)
                    else if (comptime std.mem.eql(u8, kind, "dh"))
                        v3.pkeyInitDh(ctx, d, &is_private)
                    else
                        try v3.pkeyInitEc(ctx, d, &is_private)) orelse return boolResult(false);
                    return pkeyResult(ctx, pkey, is_private);
                } else {
                    const upper = comptime blk: {
                        var buf: [kind.len]u8 = undefined;
                        _ = std.ascii.upperString(&buf, kind);
                        const out = buf;
                        break :blk out;
                    };
                    return v3.pkeyObjectCurve25519448(ctx, &upper, d);
                }
            };
        }
    }
    var req: backend.X509Request = .{};
    defer backend.disposeConfig(&req);
    if (try parseConfig(ctx, &req, options)) {
        if (try backend.generatePrivateKey(ctx, &req)) |key| {
            req.priv_key = null;
            return pkeyResult(ctx, key, true);
        }
    }
    return boolResult(false);
}

// the encryption a private key export uses
fn exportCipher(req: *const backend.X509Request, passphrase: ?[]const u8) ?*const c.EVP_CIPHER {
    if (passphrase != null and req.priv_key_encrypt) {
        return req.priv_key_encrypt_cipher orelse c.EVP_des_ede3_cbc();
    }
    return null;
}

fn openssl_pkey_export_to_file(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const zpkey = args[0];
    const filename = try p.path(1, "output_filename");
    const passphrase = try p.strOrNull(2, "passphrase");
    const options = try arrayArg(ctx, args, 3, "options", true);
    if (passphrase) |pw| try checkSizeToInt(ctx, pw.len, "passphrase", 3);

    const key = try backend.pkeyFromZval(ctx, zpkey, false, passphrase, 1) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Cannot get key from parameter 1", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(key);
    var path_buf: PathBuf = undefined;
    const file_path = try checkPath(ctx, filename, &path_buf, 2) orelse return boolResult(false);

    var req: backend.X509Request = .{};
    defer backend.disposeConfig(&req);
    if (!try parseConfig(ctx, &req, options)) return boolResult(false);
    const bio_out = c.BIO_new_file(file_path.ptr, backend.bioModeW(c.PKCS7_BINARY)) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer _ = c.BIO_free(bio_out);
    const pw = passphrase orelse "";
    if (c.PEM_write_bio_PrivateKey(bio_out, key, exportCipher(&req, passphrase), if (passphrase != null) pw.ptr else null, @intCast(pw.len), null, null) != 0) {
        return boolResult(true);
    }
    storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_pkey_export(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const zpkey = args[0];
    const passphrase = try p.strOrNull(2, "passphrase");
    const options = try arrayArg(ctx, args, 3, "options", true);
    if (passphrase) |pw| try checkSizeToInt(ctx, pw.len, "passphrase", 3);

    const key = try backend.pkeyFromZval(ctx, zpkey, false, passphrase, 1) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Cannot get key from parameter 1", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(key);
    var req: backend.X509Request = .{};
    defer backend.disposeConfig(&req);
    if (!try parseConfig(ctx, &req, options)) return boolResult(false);
    const bio_out = c.BIO_new(c.BIO_s_mem()) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer _ = c.BIO_free(bio_out);
    const pw = passphrase orelse "";
    if (c.PEM_write_bio_PrivateKey(bio_out, key, exportCipher(&req, passphrase), if (passphrase != null) pw.ptr else null, @intCast(pw.len), null, null) != 0) {
        try assignRefString(ctx, args, 1, backend.bioMemData(bio_out));
        return boolResult(true);
    }
    storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_pkey_get_public(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const pkey = try backend.pkeyFromZval(ctx, args[0], true, null, 1) orelse return boolResult(false);
    return pkeyResult(ctx, pkey, false);
}

fn openssl_pkey_free(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _ = try zpp(ctx, args).object(0, "key", pkey_class);
    return NativeResult.scalar(.null);
}

fn openssl_pkey_get_private(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var passphrase: ?[]const u8 = "";
    if (args.len > 1) passphrase = try zpp(ctx, args).strOrNull(1, "passphrase");
    if (passphrase) |pw| try checkSizeToInt(ctx, pw.len, "passphrase", 2);
    const pkey = try backend.pkeyFromZval(ctx, args[0], false, passphrase, 1) orelse return boolResult(false);
    return pkeyResult(ctx, pkey, true);
}

fn openssl_pkey_get_details(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try zpp(ctx, args).object(0, "key", pkey_class);
    const pkey = pkeyOf(obj) orelse return boolResult(false);
    const out = c.BIO_new(c.BIO_s_mem());
    if (out == null or c.PEM_write_bio_PUBKEY(out, pkey) == 0) {
        _ = c.BIO_free(out);
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    defer _ = c.BIO_free(out);
    const arr = try ctx.createArray();
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("bits") }, .{ .int = c.EVP_PKEY_get_bits(pkey) });
    try arr.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("key") }, backend.bioMemData(out.?));
    const ktype = try v3.pkeyGetDetails(ctx, arr, pkey);
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("type") }, .{ .int = ktype });
    return NativeResult.borrowed(.{ .array = arr });
}

fn openssl_dh_compute_key(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const pub_str = try p.str(0, "public_key");
    const obj = try p.object(1, "private_key", pkey_class);
    try checkSizeToInt(ctx, pub_str.len, "pub_key", 1);
    const pkey = pkeyOf(obj) orelse return boolResult(false);
    if (c.EVP_PKEY_get_base_id(pkey) != c.EVP_PKEY_DH) return boolResult(false);
    const result = try v3.dhComputeKey(ctx, pkey, pub_str) orelse return boolResult(false);
    return NativeResult.takeString(result);
}

fn openssl_pkey_derive(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var key_len: i64 = 0;
    if (args.len > 2) key_len = try zpp(ctx, args).long(2, "key_length");
    if (args.len == 3) {
        try deprecated(ctx, "the $key_length parameter is deprecated as it is either ignored or truncates the key", .{});
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
    }
    if (key_len < 0) return argumentValueError(ctx, 3, "must be greater than or equal to 0", .{});
    const pkey = try backend.pkeyFromZval(ctx, args[1], false, "", 2) orelse return boolResult(false);
    defer c.EVP_PKEY_free(pkey);
    const peer_key = try backend.pkeyFromZval(ctx, args[0], true, null, 1) orelse return boolResult(false);
    defer c.EVP_PKEY_free(peer_key);
    const result = try backend.pkeyDerive(ctx, pkey, peer_key, @intCast(key_len)) orelse return boolResult(false);
    return NativeResult.takeString(result);
}

fn openssl_pbkdf2(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const password = try p.str(0, "password");
    const salt = try p.str(1, "salt");
    const key_length = try p.long(2, "key_length");
    const iterations = try p.long(3, "iterations");
    const method = if (args.len > 4) try p.str(4, "digest_algo") else "";
    try checkSizeToInt(ctx, password.len, "password", 1);
    try checkSizeToInt(ctx, salt.len, "salt", 2);
    try checkLongToInt(ctx, key_length, "key", 3);
    try checkLongToInt(ctx, iterations, "iterations", 4);
    if (key_length <= 0) return argumentValueError(ctx, 3, "must be greater than 0", .{});
    const digest = (if (method.len > 0) v3.getEvpMdByName(try cstr(ctx, method)) else v3.getEvpMdByName("SHA1")) orelse {
        try warn(ctx, "Unknown digest algorithm", .{});
        return boolResult(false);
    };
    defer v3.releaseEvpMd(digest);
    const out = try ctx.allocator.alloc(u8, @intCast(key_length));
    if (c.PKCS5_PBKDF2_HMAC(password.ptr, @intCast(password.len), salt.ptr, @intCast(salt.len), @intCast(iterations), digest, @intCast(key_length), out.ptr) == 1) {
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    ctx.allocator.free(out);
    storeErrors(ctx.vm);
    return boolResult(false);
}

// ---------------------------------------------------------------- rsa encryption

// php_openssl_set_rsa_padding_and_digest
fn setRsaPaddingAndDigest(ctx: *NativeContext, pctx: *c.EVP_PKEY_CTX, padding: i64, digest_algo: ?[]const u8, pmd: *?*const c.EVP_MD) RuntimeError!bool {
    if (c.EVP_PKEY_CTX_set_rsa_padding(pctx, @truncate(padding)) <= 0) return false;
    if (digest_algo) |name| {
        const md = v3.getEvpMdByName(try cstr(ctx, name)) orelse {
            try warn(ctx, "Unknown digest algorithm: {s}", .{std.mem.sliceTo(name, 0)});
            return false;
        };
        pmd.* = md;
        if (padding == c.RSA_PKCS1_OAEP_PADDING) {
            if (c.EVP_PKEY_CTX_set_rsa_oaep_md(pctx, md) <= 0) return false;
        }
    }
    return true;
}

const RsaOp = enum { sign, decrypt, encrypt, verify_recover };

// the four rsa functions: the key, the operation with its padding, the
// result written to argument #2
fn rsaCrypt(ctx: *NativeContext, args: []const Value, comptime op: RsaOp, comptime public: bool, comptime takes_digest: bool, comptime key_error: []const u8) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    var padding: i64 = c.RSA_PKCS1_PADDING;
    if (args.len > 3) padding = try p.long(3, "padding");
    var digest_algo: ?[]const u8 = null;
    if (takes_digest and args.len > 4) {
        digest_algo = try p.strOrNull(4, "digest_algo");
        if (digest_algo) |d| if (std.mem.indexOfScalar(u8, d, 0) != null) return p.valueError(4, "digest_algo", "must not contain any null bytes");
    }
    const pkey = try backend.pkeyFromZval(ctx, args[2], public, if (public) null else "", 3) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, key_error, .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(pkey);
    var md: ?*const c.EVP_MD = null;
    defer v3.releaseEvpMd(md);
    const pctx = c.EVP_PKEY_CTX_new(pkey, null);
    defer c.EVP_PKEY_CTX_free(pctx);
    var out_len: usize = 0;
    const ok = blk: {
        const k = pctx orelse break :blk false;
        const init = switch (op) {
            .sign => c.EVP_PKEY_sign_init(k),
            .decrypt => c.EVP_PKEY_decrypt_init(k),
            .encrypt => c.EVP_PKEY_encrypt_init(k),
            .verify_recover => c.EVP_PKEY_verify_recover_init(k),
        };
        if (init <= 0) break :blk false;
        if (takes_digest) {
            if (!try setRsaPaddingAndDigest(ctx, k, padding, digest_algo, &md)) break :blk false;
        } else if (c.EVP_PKEY_CTX_set_rsa_padding(k, @truncate(padding)) <= 0) break :blk false;
        break :blk rsaRun(op, k, null, &out_len, data) > 0;
    };
    if (!ok) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    const out = try ctx.allocator.alloc(u8, out_len);
    defer ctx.allocator.free(out);
    if (rsaRun(op, pctx.?, out.ptr, &out_len, data) <= 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    try assignRefString(ctx, args, 1, out[0..out_len]);
    if (op == .decrypt) std.crypto.secureZero(u8, out);
    return boolResult(true);
}

fn rsaRun(comptime op: RsaOp, k: *c.EVP_PKEY_CTX, out: [*c]u8, out_len: *usize, data: []const u8) c_int {
    return switch (op) {
        .sign => c.EVP_PKEY_sign(k, out, out_len, data.ptr, data.len),
        .decrypt => c.EVP_PKEY_decrypt(k, out, out_len, data.ptr, data.len),
        .encrypt => c.EVP_PKEY_encrypt(k, out, out_len, data.ptr, data.len),
        .verify_recover => c.EVP_PKEY_verify_recover(k, out, out_len, data.ptr, data.len),
    };
}

fn openssl_private_encrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return rsaCrypt(ctx, args, .sign, false, false, "key param is not a valid private key");
}

fn openssl_private_decrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return rsaCrypt(ctx, args, .decrypt, false, true, "key parameter is not a valid private key");
}

fn openssl_public_encrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return rsaCrypt(ctx, args, .encrypt, true, true, "key parameter is not a valid public key");
}

fn openssl_public_decrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return rsaCrypt(ctx, args, .verify_recover, true, false, "key parameter is not a valid public key");
}

fn openssl_error_string(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    storeErrors(ctx.vm);
    const g = try globals(ctx.vm);
    const e = if (g.errors) |*e| e else return boolResult(false);
    if (e.top == e.bottom) return boolResult(false);
    e.bottom = (e.bottom + 1) % err_buffer_size;
    const val: c_ulong = @bitCast(@as(c_long, e.buffer[e.bottom]));
    if (val == 0) return boolResult(false);
    var buf: [256]u8 = undefined;
    c.ERR_error_string_n(val, &buf, buf.len);
    return NativeResult.copyString(ctx.allocator, std.mem.sliceTo(&buf, 0));
}

// ---------------------------------------------------------------- signatures

// php_openssl_setup_rsa_padding
fn setupRsaPadding(ctx: *NativeContext, pctx: ?*c.EVP_PKEY_CTX, pkey: *c.EVP_PKEY, padding: i64) RuntimeError!bool {
    const key_type = c.EVP_PKEY_type(c.EVP_PKEY_get_id(pkey));
    if (padding != 0) {
        if (key_type != c.EVP_PKEY_RSA) {
            try warn(ctx, "Padding parameter is only supported for RSA keys", .{});
            return false;
        }
        if (padding == c.RSA_PKCS1_PSS_PADDING) {
            if (c.EVP_PKEY_CTX_set_rsa_padding(pctx, c.RSA_PKCS1_PSS_PADDING) <= 0) {
                storeErrors(ctx.vm);
                return false;
            }
        } else if (padding != c.RSA_PKCS1_PADDING) {
            try warn(ctx, "Unknown padding type", .{});
            return false;
        }
    }
    return true;
}

// php_openssl_setup_rsa_pss_salt_length
fn setupRsaPssSaltLength(ctx: *NativeContext, pctx: ?*c.EVP_PKEY_CTX, pkey: *c.EVP_PKEY, padding: i64, salt_length: i64) RuntimeError!bool {
    if (padding != c.RSA_PKCS1_PSS_PADDING) return true;
    if (salt_length == c.RSA_PSS_SALTLEN_AUTO) return true;
    const base = c.EVP_PKEY_get_base_id(pkey);
    if (base != c.EVP_PKEY_RSA and base != c.EVP_PKEY_RSA_PSS) return true;
    if (c.EVP_PKEY_CTX_set_rsa_pss_saltlen(pctx, @intCast(salt_length)) <= 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Could not set RSA-PSS salt length", .{});
        return false;
    }
    return true;
}

// the digest a signature function names: an algorithm name or one of the
// OPENSSL_ALGO_* numbers
fn signatureDigest(ctx: *NativeContext, method: StrOrLong) RuntimeError!?*const c.EVP_MD {
    return switch (method) {
        .str => |s| v3.getEvpMdByName(try cstr(ctx, s)),
        .long => |n| v3.getEvpMdFromAlgo(n),
    };
}

fn openssl_sign(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    const method: StrOrLong = if (args.len > 3) try strOrLongArg(ctx, args, 3, "algorithm") else .{ .long = backend.OPENSSL_ALGO_SHA1 };
    const padding = if (args.len > 4) try p.long(4, "padding") else 0;
    const salt_length = if (args.len > 5) try p.long(5, "salt_length") else c.RSA_PSS_SALTLEN_AUTO;
    try checkLongToInt(ctx, salt_length, "salt_length", 6);

    const pkey = try backend.pkeyFromZval(ctx, args[2], false, "", 3) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Supplied key param cannot be coerced into a private key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(pkey);
    const mdtype = try signatureDigest(ctx, method);
    defer v3.releaseEvpMd(mdtype);
    if (mdtype == null and !(method == .long and method.long == 0)) {
        try warn(ctx, "Unknown digest algorithm", .{});
        return boolResult(false);
    }
    const md_ctx = c.EVP_MD_CTX_new();
    defer c.EVP_MD_CTX_free(md_ctx);
    var pctx: ?*c.EVP_PKEY_CTX = null;
    var siglen: usize = 0;
    if (md_ctx != null and
        c.EVP_DigestSignInit(md_ctx, &pctx, mdtype, null, pkey) != 0 and
        try setupRsaPadding(ctx, pctx, pkey, padding) and
        try setupRsaPssSaltLength(ctx, pctx, pkey, padding, salt_length) and
        c.EVP_DigestSign(md_ctx, null, &siglen, data.ptr, data.len) != 0)
    {
        const sig = try ctx.allocator.alloc(u8, siglen);
        defer ctx.allocator.free(sig);
        if (c.EVP_DigestSign(md_ctx, sig.ptr, &siglen, data.ptr, data.len) != 0) {
            try assignRefString(ctx, args, 1, sig[0..siglen]);
            return boolResult(true);
        }
    }
    storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_verify(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    const signature = try p.str(1, "signature");
    const method: StrOrLong = if (args.len > 3) try strOrLongArg(ctx, args, 3, "algorithm") else .{ .long = backend.OPENSSL_ALGO_SHA1 };
    const padding = if (args.len > 4) try p.long(4, "padding") else 0;
    const salt_length = if (args.len > 5) try p.long(5, "salt_length") else c.RSA_PSS_SALTLEN_AUTO;
    try checkSizeToUint(ctx, signature.len, "signature", 2);
    try checkLongToInt(ctx, salt_length, "salt_length", 6);

    const mdtype = try signatureDigest(ctx, method);
    defer v3.releaseEvpMd(mdtype);
    if (mdtype == null and !(method == .long and method.long == 0)) {
        try warn(ctx, "Unknown digest algorithm", .{});
        return boolResult(false);
    }
    const pkey = try backend.pkeyFromZval(ctx, args[2], true, null, 3) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Supplied key param cannot be coerced into a public key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(pkey);
    const md_ctx = c.EVP_MD_CTX_new() orelse {
        storeErrors(ctx.vm);
        return NativeResult.scalar(.{ .int = -1 });
    };
    defer c.EVP_MD_CTX_free(md_ctx);
    var pctx: ?*c.EVP_PKEY_CTX = null;
    if (c.EVP_DigestVerifyInit(md_ctx, &pctx, mdtype, null, pkey) == 0 or
        !try setupRsaPadding(ctx, pctx, pkey, padding) or
        !try setupRsaPssSaltLength(ctx, pctx, pkey, padding, salt_length))
    {
        storeErrors(ctx.vm);
        return NativeResult.scalar(.{ .int = -1 });
    }
    const err = c.EVP_DigestVerify(md_ctx, signature.ptr, signature.len, data.ptr, data.len);
    if (err < 0) storeErrors(ctx.vm);
    return NativeResult.scalar(.{ .int = err });
}

// ---------------------------------------------------------------- envelopes

fn openssl_seal(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    const pubkeys = (try arrayArg(ctx, args, 3, "public_key", false)).?;
    const method = try p.str(4, "cipher_algo");
    const has_iv = args.len > 5;
    try checkSizeToInt(ctx, data.len, "data", 1);

    const nkeys = pubkeys.entries.items.len;
    if (nkeys == 0) return mustNotBeEmpty(ctx, 4);
    const cipher = v3.getEvpCipherByName(try cstr(ctx, method)) orelse {
        try warn(ctx, "Unknown cipher algorithm", .{});
        return boolResult(false);
    };
    defer v3.releaseEvpCipher(cipher);
    const iv_len: usize = @intCast(c.EVP_CIPHER_get_iv_length(cipher));
    if (!has_iv and iv_len > 0) return argumentValueError(ctx, 6, "cannot be null for the chosen cipher algorithm", .{});

    const a = ctx.allocator;
    const pkeys = try a.alloc(?*c.EVP_PKEY, nkeys);
    defer a.free(pkeys);
    @memset(pkeys, null);
    const eks = try a.alloc(?[]u8, nkeys);
    defer a.free(eks);
    @memset(eks, null);
    const ek_ptrs = try a.alloc([*c]u8, nkeys);
    defer a.free(ek_ptrs);
    const eksl = try a.alloc(c_int, nkeys);
    defer a.free(eksl);
    defer for (pkeys, eks) |k, ek| {
        if (k) |key| c.EVP_PKEY_free(key);
        if (ek) |buf| a.free(buf);
    };

    for (pubkeys.entries.items, 0..) |e, i| {
        const v = if (e.ref) |cell| cell.* else e.value;
        pkeys[i] = try backend.pkeyFromZval(ctx, v, true, null, 4) orelse {
            if (ctx.vm.pending_exception == null) try warn(ctx, "Not a public key ({d}th member of pubkeys)", .{i + 1});
            return boolResult(false);
        };
        const size: usize = @intCast(c.EVP_PKEY_get_size(pkeys[i]));
        eks[i] = try a.alloc(u8, size + 1);
        ek_ptrs[i] = eks[i].?.ptr;
    }

    const cctx = c.EVP_CIPHER_CTX_new();
    if (cctx == null or c.EVP_EncryptInit(cctx, cipher, null, null) == 0) {
        c.EVP_CIPHER_CTX_free(cctx);
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    defer c.EVP_CIPHER_CTX_free(cctx);
    const buf = try a.alloc(u8, data.len + @as(usize, @intCast(c.EVP_CIPHER_CTX_get_block_size(cctx))));
    defer a.free(buf);
    _ = c.EVP_CIPHER_CTX_reset(cctx);

    var iv_buf: [c.EVP_MAX_IV_LENGTH + 1]u8 = undefined;
    var len1: c_int = 0;
    var len2: c_int = 0;
    if (c.EVP_SealInit(cctx, cipher, ek_ptrs.ptr, eksl.ptr, &iv_buf, @ptrCast(pkeys.ptr), @intCast(nkeys)) <= 0 or
        c.EVP_EncryptUpdate(cctx, buf.ptr, &len1, data.ptr, @intCast(data.len)) == 0 or
        c.EVP_SealFinal(cctx, buf.ptr + @as(usize, @intCast(len1)), &len2) == 0)
    {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    const total: usize = @intCast(len1 + len2);
    if (total > 0) {
        try assignRefString(ctx, args, 1, buf[0..total]);
        const ekeys = try ctx.createArray();
        for (eks, eksl) |ek, l| try ekeys.appendCopiedString(a, ek.?[0..@intCast(l)]);
        assignRef(ctx, args, 2, .{ .array = ekeys });
        if (has_iv) try assignRefString(ctx, args, 5, iv_buf[0..iv_len]);
    }
    return NativeResult.scalar(.{ .int = @intCast(total) });
}

fn openssl_open(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    const ekey = try p.str(2, "encrypted_key");
    const method = try p.str(4, "cipher_algo");
    const iv = if (args.len > 5) try p.strOrNull(5, "iv") else null;
    try checkSizeToInt(ctx, data.len, "data", 1);
    try checkSizeToInt(ctx, ekey.len, "ekey", 3);
    const pkey = try backend.pkeyFromZval(ctx, args[3], false, "", 4) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Unable to coerce parameter 4 into a private key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(pkey);
    const cipher = v3.getEvpCipherByName(try cstr(ctx, method)) orelse {
        try warn(ctx, "Unknown cipher algorithm", .{});
        return boolResult(false);
    };
    defer v3.releaseEvpCipher(cipher);
    const cipher_iv_len: usize = @intCast(c.EVP_CIPHER_get_iv_length(cipher));
    var iv_buf: [*c]const u8 = null;
    if (cipher_iv_len > 0) {
        const given = iv orelse return argumentValueError(ctx, 6, "cannot be null for the chosen cipher algorithm", .{});
        if (cipher_iv_len != given.len) {
            try warn(ctx, "IV length is invalid", .{});
            return boolResult(false);
        }
        iv_buf = given.ptr;
    }
    const buf = try ctx.allocator.alloc(u8, data.len + 1);
    defer {
        std.crypto.secureZero(u8, buf);
        ctx.allocator.free(buf);
    }
    const cctx = c.EVP_CIPHER_CTX_new();
    defer c.EVP_CIPHER_CTX_free(cctx);
    var len1: c_int = 0;
    var len2: c_int = 0;
    if (cctx != null and c.EVP_OpenInit(cctx, cipher, ekey.ptr, @intCast(ekey.len), iv_buf, pkey) != 0 and
        c.EVP_DecryptUpdate(cctx, buf.ptr, &len1, data.ptr, @intCast(data.len)) != 0 and
        c.EVP_OpenFinal(cctx, buf.ptr + @as(usize, @intCast(len1)), &len2) != 0 and len1 + len2 > 0)
    {
        try assignRefString(ctx, args, 1, buf[0..@intCast(len1 + len2)]);
        return boolResult(true);
    }
    storeErrors(ctx.vm);
    return boolResult(false);
}

// ---------------------------------------------------------------- algorithm lists

fn openssl_get_md_methods(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const aliases = try zpp(ctx, args).boolean(0, "aliases", false);
    return NativeResult.borrowed(.{ .array = try backend.getMdMethods(ctx, aliases) });
}

fn openssl_get_cipher_methods(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const aliases = try zpp(ctx, args).boolean(0, "aliases", false);
    return NativeResult.borrowed(.{ .array = try v3.getCipherMethods(ctx, aliases) });
}

fn openssl_get_curve_names(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const len = c.EC_get_builtin_curves(null, 0);
    const curves = try ctx.allocator.alloc(c.EC_builtin_curve, len);
    defer ctx.allocator.free(curves);
    if (c.EC_get_builtin_curves(curves.ptr, len) == 0) return boolResult(false);
    const arr = try ctx.createArray();
    for (curves) |curve| {
        const sname = c.OBJ_nid2sn(curve.nid);
        if (sname != null) try arr.appendCopiedString(ctx.allocator, std.mem.span(sname));
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn openssl_digest(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    const method = try p.str(1, "digest_algo");
    const raw_output = try p.boolean(2, "binary", false);
    const mdtype = v3.getEvpMdByName(try cstr(ctx, method)) orelse {
        try warn(ctx, "Unknown digest algorithm", .{});
        return boolResult(false);
    };
    defer v3.releaseEvpMd(mdtype);
    var sig: [c.EVP_MAX_MD_SIZE]u8 = undefined;
    var siglen: c_uint = 0;
    const md_ctx = c.EVP_MD_CTX_new();
    defer c.EVP_MD_CTX_free(md_ctx);
    if (md_ctx != null and c.EVP_DigestInit(md_ctx, mdtype) != 0 and
        c.EVP_DigestUpdate(md_ctx, data.ptr, data.len) != 0 and
        c.EVP_DigestFinal(md_ctx, &sig, &siglen) != 0)
    {
        const bytes = sig[0..siglen];
        if (raw_output) return NativeResult.copyString(ctx.allocator, bytes);
        const hex = try ctx.allocator.alloc(u8, bytes.len * 2);
        const digits = "0123456789abcdef";
        for (bytes, 0..) |b, i| {
            hex[i * 2] = digits[b >> 4];
            hex[i * 2 + 1] = digits[b & 0xf];
        }
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, hex));
    }
    storeErrors(ctx.vm);
    return boolResult(false);
}

// ---------------------------------------------------------------- symmetric ciphers

fn openssl_encrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    const method = try p.str(1, "cipher_algo");
    const password = try p.str(2, "passphrase");
    const options = if (args.len > 3) try p.long(3, "options") else 0;
    const iv = if (args.len > 4) try p.str(4, "iv") else "";
    const has_tag = args.len > 5;
    const aad: ?[]const u8 = if (args.len > 6) try p.strOrNull(6, "aad") else "";
    const tag_len = if (args.len > 7) try p.long(7, "tag_length") else 16;
    const out = try backend.encrypt(ctx, data, try cstr(ctx, method), password, options, iv, if (has_tag) args else null, tag_len, aad) orelse return boolResult(false);
    return NativeResult.takeString(out);
}

fn openssl_decrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const data = try p.str(0, "data");
    const method = try p.str(1, "cipher_algo");
    const password = try p.str(2, "passphrase");
    const options = if (args.len > 3) try p.long(3, "options") else 0;
    const iv = if (args.len > 4) try p.str(4, "iv") else "";
    const tag = if (args.len > 5) try p.strOrNull(5, "tag") else null;
    const aad: ?[]const u8 = if (args.len > 6) try p.strOrNull(6, "aad") else "";
    if (method.len == 0) return mustNotBeEmpty(ctx, 2);
    const out = try backend.decrypt(ctx, data, try cstr(ctx, method), password, options, iv, tag, aad) orelse return boolResult(false);
    return NativeResult.takeString(out);
}

fn cipherLength(ctx: *NativeContext, args: []const Value, comptime key: bool) RuntimeError!NativeResult {
    const method = try zpp(ctx, args).str(0, "cipher_algo");
    if (method.len == 0) return mustNotBeEmpty(ctx, 1);
    const cipher = try backend.getEvpCipherByNameWithWarning(ctx, try cstr(ctx, method)) orelse return boolResult(false);
    defer v3.releaseEvpCipher(cipher);
    const n = if (key) c.EVP_CIPHER_get_key_length(cipher) else c.EVP_CIPHER_get_iv_length(cipher);
    return NativeResult.scalar(.{ .int = n });
}

fn openssl_cipher_iv_length(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return cipherLength(ctx, args, false);
}

fn openssl_cipher_key_length(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return cipherLength(ctx, args, true);
}

fn openssl_random_pseudo_bytes(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const length = try zpp(ctx, args).long(0, "length");
    const buffer = backend.randomPseudoBytes(ctx, length) catch |err| {
        if (args.len > 1 and ctx.vm.pending_exception != null) assignRef(ctx, args, 1, .{ .bool = false });
        return err;
    };
    if (args.len > 1) assignRef(ctx, args, 1, .{ .bool = true });
    return NativeResult.takeString(buffer);
}

// ---------------------------------------------------------------- certificate arguments

// Z_PARAM_OBJ_OF_CLASS_OR_STR: an object of the class, or a string
pub const ObjOrStr = union(enum) { obj: *PhpObject, str: []const u8 };

fn objOrStrArg(ctx: *NativeContext, args: []const Value, i: usize, name: []const u8, comptime class: []const u8) RuntimeError!ObjOrStr {
    const v = arg(args, i);
    if (v == .object and ctx.vm.isInstanceOf(v.object.class_name, class)) return .{ .obj = v.object };
    return .{ .str = try zpp(ctx, args).strAs(i, name, class ++ "|string") };
}

// Z_PARAM_OBJ_OF_CLASS_OR_STR_OR_NULL
fn objOrStrOrNullArg(ctx: *NativeContext, args: []const Value, i: usize, name: []const u8, comptime class: []const u8) RuntimeError!?ObjOrStr {
    const v = arg(args, i);
    if (v == .null or v == .undef) return null;
    if (v == .object and ctx.vm.isInstanceOf(v.object.class_name, class)) return .{ .obj = v.object };
    return .{ .str = try zpp(ctx, args).strAs(i, name, class ++ "|string|null") };
}

// "p!" / Z_PARAM_PATH_OR_NULL
fn pathOrNull(ctx: *NativeContext, args: []const Value, i: usize, name: []const u8) RuntimeError!?[]const u8 {
    const p = zpp(ctx, args);
    const s = try p.strOrNull(i, name) orelse return null;
    if (std.mem.indexOfScalar(u8, s, 0) != null) return p.valueError(i, name, "must not contain any null bytes");
    return s;
}

// zend_parse_parameters' count check where the stub's defaults say less
fn atLeast(ctx: *NativeContext, args: []const Value, min: usize) RuntimeError!void {
    if (args.len >= min) return;
    return throwFmt(ctx, "ArgumentCountError", "{s}() expects at least {d} argument{s}, {d} given", .{ activeFunction(ctx), min, if (min == 1) "" else "s", args.len });
}

fn certResult(ctx: *NativeContext, x509: *c.X509) RuntimeError!NativeResult {
    return NativeResult.borrowed(.{ .object = try certificateObject(ctx, x509) });
}

// PEM_write_bio_X509 and friends into a memory BIO, as a php string
fn memBioString(ctx: *NativeContext, bio: *c.BIO) RuntimeError!Value.String {
    return Value.String.create(ctx.allocator, backend.bioMemData(bio));
}

fn bioReset(bio: *c.BIO) void {
    _ = c.BIO_ctrl(bio, c.BIO_CTRL_RESET, 0, null);
}

// ---------------------------------------------------------------- x509

fn openssl_x509_export_to_file(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const filename = try zpp(ctx, args).path(1, "output_filename");
    const notext = try zpp(ctx, args).boolean(2, "no_text", true);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    var path_buf: PathBuf = undefined;
    const file_path = try checkPath(ctx, filename, &path_buf, 2) orelse return boolResult(false);
    var ok = false;
    const bio_out = c.BIO_new_file(file_path.ptr, backend.bioModeW(c.PKCS7_BINARY));
    if (bio_out) |bio| {
        if ((notext or c.X509_print(bio, cert.x509) != 0) and c.PEM_write_bio_X509(bio, cert.x509) != 0) {
            ok = true;
        } else storeErrors(ctx.vm);
    } else {
        storeErrors(ctx.vm);
        try warn(ctx, "Error opening file {s}", .{file_path});
    }
    if (c.BIO_free(bio_out) == 0) storeErrors(ctx.vm);
    return boolResult(ok);
}

fn openssl_x509_export(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const notext = try zpp(ctx, args).boolean(2, "no_text", true);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    const bio_out = c.BIO_new(c.BIO_s_mem()) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer _ = c.BIO_free(bio_out);
    if (!notext and c.X509_print(bio_out, cert.x509) == 0) {
        storeErrors(ctx.vm);
    } else if (c.PEM_write_bio_X509(bio_out, cert.x509) != 0) {
        try assignRefString(ctx, args, 1, backend.bioMemData(bio_out));
        return boolResult(true);
    } else storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_x509_fingerprint(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const method = if (args.len > 1) try zpp(ctx, args).str(1, "digest_algo") else "sha1";
    const raw_output = try zpp(ctx, args).boolean(2, "binary", false);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    const fingerprint = try backend.x509Fingerprint(ctx, cert.x509, method, raw_output, null) orelse return boolResult(false);
    return NativeResult.takeString(fingerprint);
}

fn openssl_x509_check_private_key(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse return boolResult(false);
    defer backend.freeCert(cert);
    const key = try backend.pkeyFromZval(ctx, arg(args, 1), false, "", 2) orelse return boolResult(false);
    defer c.EVP_PKEY_free(key);
    return boolResult(c.X509_check_private_key(cert.x509, key) != 0);
}

fn openssl_x509_verify(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse return NativeResult.scalar(.{ .int = -1 });
    defer backend.freeCert(cert);
    var err: c_int = -1;
    if (try backend.pkeyFromZval(ctx, arg(args, 1), true, null, 2)) |key| {
        defer c.EVP_PKEY_free(key);
        err = c.X509_verify(cert.x509, key);
        if (err < 0) storeErrors(ctx.vm);
    }
    return NativeResult.scalar(.{ .int = err });
}

fn openssl_x509_parse(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const useshortnames = try zpp(ctx, args).boolean(1, "short_names", true);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse return boolResult(false);
    defer backend.freeCert(cert);
    const x = cert.x509;
    const a = ctx.allocator;
    const rv = try ctx.createArray();
    const key = struct {
        fn k(name: []const u8) PhpArray.Key {
            return .{ .string = Value.String.borrowed(name) };
        }
    }.k;

    const subject_name = c.X509_get_subject_name(x);
    const cert_name = c.X509_NAME_oneline(subject_name, null, 0) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    try rv.setCopiedString(a, key("name"), std.mem.span(cert_name));
    c.CRYPTO_free(cert_name, "", 0);
    try backend.addAssocNameEntry(ctx, rv, "subject", subject_name, useshortnames);
    // the hash CA directories look a certificate up by
    var hash_buf: [32]u8 = undefined;
    try rv.setCopiedString(a, key("hash"), std.fmt.bufPrint(&hash_buf, "{x:0>8}", .{c.X509_subject_name_hash(x)}) catch unreachable);
    try backend.addAssocNameEntry(ctx, rv, "issuer", c.X509_get_issuer_name(x), useshortnames);
    try rv.set(a, key("version"), .{ .int = c.X509_get_version(x) });

    const asn1_serial = c.X509_get_serialNumber(x);
    const bn_serial = c.ASN1_INTEGER_to_BN(asn1_serial, null) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    const hex_serial = c.BN_bn2hex(bn_serial);
    c.BN_free(bn_serial);
    if (hex_serial == null) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    defer c.CRYPTO_free(hex_serial, "", 0);
    const str_serial = c.i2s_ASN1_INTEGER(null, asn1_serial) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.CRYPTO_free(str_serial, "", 0);
    try rv.setCopiedString(a, key("serialNumber"), std.mem.span(str_serial));
    // the hex form, as openssl writes it
    try rv.setCopiedString(a, key("serialNumberHex"), std.mem.span(hex_serial));

    try backend.addAssocAsn1String(ctx, rv, "validFrom", c.X509_getm_notBefore(x));
    try backend.addAssocAsn1String(ctx, rv, "validTo", c.X509_getm_notAfter(x));
    try rv.set(a, key("validFrom_time_t"), .{ .int = try backend.asn1TimeToTimeT(ctx, c.X509_getm_notBefore(x)) });
    try rv.set(a, key("validTo_time_t"), .{ .int = try backend.asn1TimeToTimeT(ctx, c.X509_getm_notAfter(x)) });

    if (c.X509_alias_get0(x, null)) |alias| try rv.setCopiedString(a, key("alias"), std.mem.span(alias));

    const sig_nid = c.X509_get_signature_nid(x);
    try rv.setCopiedString(a, key("signatureTypeSN"), spanOrEmpty(c.OBJ_nid2sn(sig_nid)));
    try rv.setCopiedString(a, key("signatureTypeLN"), spanOrEmpty(c.OBJ_nid2ln(sig_nid)));
    try rv.set(a, key("signatureTypeNID"), .{ .int = sig_nid });

    // the purposes, keyed by their X509_PURPOSE_* ids
    const purposes = try ctx.createArray();
    try rv.set(a, key("purposes"), .{ .array = purposes });
    var i: c_int = 0;
    while (i < c.X509_PURPOSE_get_count()) : (i += 1) {
        const subsub = try ctx.createArray();
        const purp = c.X509_PURPOSE_get0(i);
        const id = c.X509_PURPOSE_get_id(purp);
        try subsub.set(a, .{ .int = 0 }, .{ .bool = c.X509_check_purpose(x, id, 0) != 0 });
        try subsub.set(a, .{ .int = 1 }, .{ .bool = c.X509_check_purpose(x, id, 1) != 0 });
        const pname = if (useshortnames) c.X509_PURPOSE_get0_sname(purp) else c.X509_PURPOSE_get0_name(purp);
        try subsub.setCopiedString(a, .{ .int = 2 }, spanOrEmpty(pname));
        try purposes.set(a, .{ .int = id }, .{ .array = subsub });
    }

    const extensions = try ctx.createArray();
    const critext = try ctx.createArray();
    var critcount: usize = 0;
    i = 0;
    while (i < c.X509_get_ext_count(x)) : (i += 1) {
        const extension = c.X509_get_ext(x, i);
        const obj = c.X509_EXTENSION_get_object(extension);
        const nid = c.OBJ_obj2nid(obj);
        var buf: [256]u8 = undefined;
        const extname: []const u8 = if (nid != c.NID_undef) spanOrEmpty(c.OBJ_nid2sn(nid)) else blk: {
            buf[0] = 0;
            _ = c.OBJ_obj2txt(&buf, buf.len - 1, obj, 1);
            break :blk std.mem.sliceTo(&buf, 0);
        };
        if (c.X509_EXTENSION_get_critical(extension) != 0) {
            try critext.appendCopiedString(a, extname);
            critcount += 1;
        }
        const bio_out = c.BIO_new(c.BIO_s_mem()) orelse {
            storeErrors(ctx.vm);
            return boolResult(false);
        };
        defer _ = c.BIO_free(bio_out);
        if (nid == c.NID_subject_alt_name) {
            if (backend.x509v3SubjectAltName(ctx, bio_out, extension) != 0) return boolResult(false);
            try backend.setCopied(a, extensions, extname, backend.bioMemData(bio_out));
        } else if (c.X509V3_EXT_print(bio_out, extension, 0, 0) > 0) {
            try backend.setCopied(a, extensions, extname, backend.bioMemData(bio_out));
        } else {
            try backend.addAssocAsn1String(ctx, extensions, extname, c.X509_EXTENSION_get_data(extension));
        }
    }
    try rv.set(a, key("extensions"), .{ .array = extensions });
    if (critcount > 0) try rv.set(a, key("criticalExtensions"), .{ .array = critext });
    return NativeResult.borrowed(.{ .array = rv });
}

fn spanOrEmpty(p: anytype) []const u8 {
    return if (p != null) std.mem.span(p) else "";
}

fn openssl_x509_checkpurpose(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const purpose = try zpp(ctx, args).long(1, "purpose");
    const zcainfo = try arrayArg(ctx, args, 2, "ca_info", false);
    const untrusted = try zpp(ctx, args).strOrNull(3, "untrusted_certificates_file");

    var untrustedchain: ?*backend.X509Stack = null;
    defer backend.skX509Free(untrustedchain);
    if (untrusted) |u| {
        untrustedchain = try backend.loadAllCertsFromFile(ctx, u, 4) orelse return NativeResult.scalar(.{ .int = -1 });
    }
    const cainfo = try backend.setupVerify(ctx, zcainfo, 3) orelse return NativeResult.scalar(.{ .int = -1 });
    defer c.X509_STORE_free(cainfo);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse return NativeResult.scalar(.{ .int = -1 });
    defer backend.freeCert(cert);
    // php's (int) cast of the purpose
    const ret = try backend.checkCert(ctx, cainfo, cert.x509, untrustedchain, @truncate(purpose));
    if (ret != 0 and ret != 1) return NativeResult.scalar(.{ .int = ret });
    return boolResult(ret != 0);
}

fn openssl_x509_read(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const cert = try backend.x509FromParam(ctx, param, 1) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    if (cert.owned) return certResult(ctx, cert.x509);
    const dup = c.X509_dup(cert.x509) orelse {
        try warn(ctx, "X.509 Certificate could not be duplicated", .{});
        return boolResult(false);
    };
    return certResult(ctx, dup);
}

fn openssl_x509_free(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _ = try zpp(ctx, args).object(0, "certificate", certificate_class);
    return NativeResult.scalar(.null);
}

// ---------------------------------------------------------------- spki

fn openssl_spki_new(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const zpkey = try p.object(0, "private_key", pkey_class);
    const challenge = try p.str(1, "challenge");
    const algo = if (args.len > 2) try p.long(2, "digest_algo") else backend.OPENSSL_ALGO_MD5;
    try checkSizeToInt(ctx, challenge.len, "challenge", 2);

    // php hands the challenge over as the key's passphrase
    const pkey = try backend.pkeyFromZval(ctx, .{ .object = zpkey }, false, challenge, 1) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Unable to use supplied private key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(pkey);
    const mdtype = v3.getEvpMdFromAlgo(algo) orelse {
        try warn(ctx, "Unknown digest algorithm", .{});
        return boolResult(false);
    };
    defer v3.releaseEvpMd(mdtype);
    const spki = c.NETSCAPE_SPKI_new() orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Unable to create new SPKAC", .{});
        return boolResult(false);
    };
    defer c.NETSCAPE_SPKI_free(spki);
    if (c.ASN1_STRING_set(spki.*.spkac.*.challenge, challenge.ptr, @intCast(challenge.len)) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Unable to set challenge data", .{});
        return boolResult(false);
    }
    if (c.NETSCAPE_SPKI_set_pubkey(spki, pkey) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Unable to embed public key", .{});
        return boolResult(false);
    }
    if (c.NETSCAPE_SPKI_sign(spki, pkey, mdtype) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Unable to sign with specified digest algorithm", .{});
        return boolResult(false);
    }
    const spkstr = c.NETSCAPE_SPKI_b64_encode(spki) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Unable to encode SPKAC", .{});
        return boolResult(false);
    };
    defer c.CRYPTO_free(spkstr, "", 0);
    const s = try std.mem.concat(ctx.allocator, u8, &.{ "SPKAC=", std.mem.span(spkstr) });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, s));
}

// the SPKAC decoded after php_openssl_spki_cleanup; null after the
// function's warning
fn decodeSpki(ctx: *NativeContext, args: []const Value, comptime decode_error: []const u8) RuntimeError!?*c.NETSCAPE_SPKI {
    const spkstr = try zpp(ctx, args).str(0, "spki");
    // php's length counts what follows a NUL byte, which its cleanup
    // never copies: the buffer there reads as zeros
    var removed: usize = 0;
    const cleaned = try ctx.allocator.alloc(u8, spkstr.len);
    defer ctx.allocator.free(cleaned);
    @memset(cleaned, 0);
    var n: usize = 0;
    for (std.mem.sliceTo(spkstr, 0)) |ch| {
        if (ch != '\n' and ch != '\r') {
            cleaned[n] = ch;
            n += 1;
        } else removed += 1;
    }
    const cleaned_len: c_int = @truncate(@as(i64, @intCast(spkstr.len - removed)));
    if (cleaned_len == 0) {
        try warn(ctx, "Invalid SPKAC", .{});
        return null;
    }
    return c.NETSCAPE_SPKI_b64_decode(cleaned.ptr, cleaned_len) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, decode_error, .{});
        return null;
    };
}

fn openssl_spki_verify(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var i: c_int = 0;
    if (try decodeSpki(ctx, args, "Unable to decode supplied SPKAC")) |spki| {
        defer c.NETSCAPE_SPKI_free(spki);
        if (c.X509_PUBKEY_get(spki.*.spkac.*.pubkey)) |pkey| {
            defer c.EVP_PKEY_free(pkey);
            i = c.NETSCAPE_SPKI_verify(spki, pkey);
        } else {
            storeErrors(ctx.vm);
            try warn(ctx, "Unable to acquire signed public key", .{});
        }
    }
    if (i > 0) return boolResult(true);
    storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_spki_export(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spki = try decodeSpki(ctx, args, "Unable to decode supplied SPKAC") orelse return boolResult(false);
    defer c.NETSCAPE_SPKI_free(spki);
    const pkey = c.X509_PUBKEY_get(spki.*.spkac.*.pubkey) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Unable to acquire signed public key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(pkey);
    const out = c.BIO_new(c.BIO_s_mem());
    defer c.BIO_free_all(out);
    if (out != null and c.PEM_write_bio_PUBKEY(out, pkey) != 0) {
        return NativeResult.takeString(try memBioString(ctx, out.?));
    }
    storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_spki_export_challenge(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spki = try decodeSpki(ctx, args, "Unable to decode SPKAC") orelse return boolResult(false);
    defer c.NETSCAPE_SPKI_free(spki);
    const challenge = spki.*.spkac.*.challenge;
    const len = c.ASN1_STRING_length(challenge);
    const data = c.ASN1_STRING_get0_data(challenge);
    return NativeResult.copyString(ctx.allocator, if (len > 0 and data != null) data[0..@intCast(len)] else "");
}

// ---------------------------------------------------------------- pkcs12

// the options openssl_pkcs12_export(_to_file) read: friendly_name and
// extracerts. false when the extra certificates can't be had
fn pkcs12Options(ctx: *NativeContext, options: ?*PhpArray, friendly_name: *?[:0]const u8, ca: *?*backend.X509Stack) RuntimeError!bool {
    const opts = options orelse return true;
    if (backend.hashFind(opts, "friendly_name")) |item| if (item == .string) {
        friendly_name.* = try cstr(ctx, item.string.bytes());
    };
    if (opts.getPtr(.{ .string = Value.String.borrowed("extracerts") })) |e| {
        const v = if (e.ref) |cell| cell.* else e.value;
        ca.* = try backend.arrayToX509Sk(ctx, v, 5, "extracerts") orelse return false;
    }
    return true;
}

// the certificate, the matching private key and the PKCS12 they make
fn pkcs12Create(ctx: *NativeContext, args: []const Value, comptime to_file: bool) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const param = try objOrStrArg(ctx, args, 0, "certificate", certificate_class);
    const filename = if (to_file) try p.path(1, "output_filename") else "";
    const pass = try p.str(3, "passphrase");
    const options = try arrayArg(ctx, args, 4, "options", false);

    const cert = try backend.x509FromParam(ctx, param, 1) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    const priv_key = try backend.pkeyFromZval(ctx, arg(args, 2), false, "", 3) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Cannot get private key from parameter 3", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(priv_key);
    if (c.X509_check_private_key(cert.x509, priv_key) == 0) {
        if (to_file) storeErrors(ctx.vm);
        try warn(ctx, "Private key does not correspond to cert", .{});
        return boolResult(false);
    }
    var path_buf: PathBuf = undefined;
    var file_path: [:0]const u8 = "";
    if (to_file) file_path = try checkPath(ctx, filename, &path_buf, 2) orelse return boolResult(false);

    var friendly_name: ?[:0]const u8 = null;
    var ca: ?*backend.X509Stack = null;
    if (!try pkcs12Options(ctx, options, &friendly_name, &ca)) return boolResult(false);
    defer backend.skX509Free(ca);

    const p12 = c.PKCS12_create((try cstr(ctx, pass)).ptr, if (friendly_name) |f| f.ptr else null, priv_key, cert.x509, ca, 0, 0, 0, 0, 0) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.PKCS12_free(p12);
    if (to_file) {
        const bio_out = c.BIO_new_file(file_path.ptr, backend.bioModeW(c.PKCS7_BINARY)) orelse {
            storeErrors(ctx.vm);
            try warn(ctx, "Error opening file {s}", .{file_path});
            return boolResult(false);
        };
        defer _ = c.BIO_free(bio_out);
        if (c.i2d_PKCS12_bio(bio_out, p12) == 0) {
            storeErrors(ctx.vm);
            try warn(ctx, "Error writing to file {s}", .{file_path});
            return boolResult(false);
        }
        return boolResult(true);
    }
    const bio_out = c.BIO_new(c.BIO_s_mem());
    defer _ = c.BIO_free(bio_out);
    if (bio_out != null and c.i2d_PKCS12_bio(bio_out, p12) != 0) {
        try assignRefString(ctx, args, 1, backend.bioMemData(bio_out.?));
        return boolResult(true);
    }
    storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_pkcs12_export_to_file(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return pkcs12Create(ctx, args, true);
}

fn openssl_pkcs12_export(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return pkcs12Create(ctx, args, false);
}

fn openssl_pkcs12_read(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const zp12 = try p.str(0, "pkcs12");
    const pass = try p.str(2, "passphrase");
    try checkSizeToInt(ctx, zp12.len, "pkcs12", 1);

    const bio_in = c.BIO_new(c.BIO_s_mem());
    defer _ = c.BIO_free(bio_in);
    if (c.BIO_write(bio_in, zp12.ptr, @intCast(zp12.len)) <= 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    var p12: ?*c.PKCS12 = null;
    defer if (p12) |x| c.PKCS12_free(x);
    var pkey: ?*c.EVP_PKEY = null;
    defer c.EVP_PKEY_free(pkey);
    var cert: ?*c.X509 = null;
    defer if (cert) |x| c.X509_free(x);
    var ca: ?*backend.X509Stack = null;
    if (c.d2i_PKCS12_bio(bio_in, &p12) == null or c.PKCS12_parse(p12, (try cstr(ctx, pass)).ptr, &pkey, &cert, &ca) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    // zend_try_array_init: the variable is an empty array first
    const zout = try ctx.createArray();
    ctx.setCallerVar(1, args.len, .{ .array = zout });
    if (ctx.vm.pending_exception != null) {
        backend.skX509Free(ca);
        return boolResult(false);
    }
    const a = ctx.allocator;
    if (cert) |x| {
        const bio_out = c.BIO_new(c.BIO_s_mem());
        defer _ = c.BIO_free(bio_out);
        if (bio_out != null and c.PEM_write_bio_X509(bio_out, x) != 0) {
            try zout.setCopiedString(a, .{ .string = Value.String.borrowed("cert") }, backend.bioMemData(bio_out.?));
        } else storeErrors(ctx.vm);
    }
    if (pkey) |k| {
        const bio_out = c.BIO_new(c.BIO_s_mem()) orelse return boolResult(false);
        defer _ = c.BIO_free(bio_out);
        if (c.PEM_write_bio_PrivateKey(bio_out, k, null, null, 0, null, null) != 0) {
            try zout.setCopiedString(a, .{ .string = Value.String.borrowed("pkey") }, backend.bioMemData(bio_out));
        } else storeErrors(ctx.vm);
    }
    const cert_num = backend.skX509Num(ca);
    if (ca != null and cert_num > 0) {
        const zextracerts = try ctx.createArray();
        const bio_out = c.BIO_new(c.BIO_s_mem()) orelse return boolResult(false);
        defer _ = c.BIO_free(bio_out);
        // popped from the end, numbered from 0
        var i: c_int = 0;
        while (i < cert_num) : (i += 1) {
            const a_ca = backend.skX509Pop(ca) orelse break;
            if (c.PEM_write_bio_X509(bio_out, a_ca) != 0) {
                try zextracerts.setCopiedString(a, .{ .int = i }, backend.bioMemData(bio_out));
            }
            bioReset(bio_out);
            c.X509_free(a_ca);
        }
        c.OPENSSL_sk_free(@ptrCast(ca));
        try zout.set(a, .{ .string = Value.String.borrowed("extracerts") }, .{ .array = zextracerts });
    } else backend.skX509Free(ca);
    return boolResult(true);
}

// ---------------------------------------------------------------- csr

fn openssl_csr_export_to_file(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "csr", request_class);
    const filename = try zpp(ctx, args).path(1, "output_filename");
    const notext = try zpp(ctx, args).boolean(2, "no_text", true);
    const csr = try backend.csrFromParam(ctx, param, 1) orelse {
        try warn(ctx, "X.509 Certificate Signing Request cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCsr(csr);
    var path_buf: PathBuf = undefined;
    const file_path = try checkPath(ctx, filename, &path_buf, 2) orelse return boolResult(false);
    const bio_out = c.BIO_new_file(file_path.ptr, backend.bioModeW(c.PKCS7_BINARY)) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Error opening file {s}", .{file_path});
        return boolResult(false);
    };
    defer _ = c.BIO_free(bio_out);
    if (!notext and c.X509_REQ_print(bio_out, csr.csr) == 0) {
        storeErrors(ctx.vm);
    } else if (c.PEM_write_bio_X509_REQ(bio_out, csr.csr) == 0) {
        try warn(ctx, "Error writing PEM to file {s}", .{file_path});
        storeErrors(ctx.vm);
    } else return boolResult(true);
    return boolResult(false);
}

fn openssl_csr_export(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "csr", request_class);
    const notext = try zpp(ctx, args).boolean(2, "no_text", true);
    const csr = try backend.csrFromParam(ctx, param, 1) orelse {
        try warn(ctx, "X.509 Certificate Signing Request cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCsr(csr);
    const bio_out = c.BIO_new(c.BIO_s_mem());
    defer _ = c.BIO_free(bio_out);
    if (!notext and c.X509_REQ_print(bio_out, csr.csr) == 0) {
        storeErrors(ctx.vm);
    } else if (c.PEM_write_bio_X509_REQ(bio_out, csr.csr) != 0) {
        try assignRefString(ctx, args, 1, backend.bioMemData(bio_out.?));
        return boolResult(true);
    } else storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_csr_sign(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const csr_param = try objOrStrArg(ctx, args, 0, "csr", request_class);
    const cert_param = try objOrStrOrNullArg(ctx, args, 1, "ca_certificate", certificate_class);
    const num_days = try p.long(3, "days");
    const options = try arrayArg(ctx, args, 4, "options", true);
    const serial = if (args.len > 5) try p.long(5, "serial") else 0;
    const serial_hex = try p.strOrNull(6, "serial_hex");

    const csr = try backend.csrFromParam(ctx, csr_param, 1) orelse {
        try warn(ctx, "X.509 Certificate Signing Request cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCsr(csr);
    var req: backend.X509Request = .{};
    defer backend.disposeConfig(&req);

    var cert: ?backend.Cert = null;
    defer backend.freeCert(cert);
    if (cert_param) |cp| {
        cert = try backend.x509FromParam(ctx, cp, 2) orelse {
            try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
            return boolResult(false);
        };
    }
    const priv_key = try backend.pkeyFromZval(ctx, arg(args, 2), false, "", 3) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Cannot get private key from parameter 3", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(priv_key);
    if (cert != null and c.X509_check_private_key(cert.?.x509, priv_key) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Private key does not correspond to signing cert", .{});
        return boolResult(false);
    }
    const max_days = @divTrunc(std.math.maxInt(c_long), 86400);
    if (num_days < 0 or num_days > max_days) {
        try warn(ctx, "Days must be between 0 and {d}", .{max_days});
        return boolResult(false);
    }
    if (!try parseConfig(ctx, &req, options)) return boolResult(false);
    // the request has to match its signature
    const key = c.X509_REQ_get_pubkey(csr.csr) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Error unpacking public key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(key);
    const verified = c.X509_REQ_verify(csr.csr, key);
    if (verified < 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Signature verification problems", .{});
        return boolResult(false);
    } else if (verified == 0) {
        try warn(ctx, "Signature did not match the certificate request", .{});
        return boolResult(false);
    }

    const new_cert = c.X509_new() orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "No memory", .{});
        return boolResult(false);
    };
    var new_cert_used = false;
    defer if (!new_cert_used) c.X509_free(new_cert);
    // version 3
    if (c.X509_set_version(new_cert, 2) == 0) return boolResult(false);
    if (serial_hex) |hex| {
        if (hex.len > 200) {
            try warn(ctx, "Error parsing serial number because it is too long", .{});
            return boolResult(false);
        }
        const in = c.BIO_new_mem_buf(hex.ptr, @intCast(hex.len)) orelse {
            storeErrors(ctx.vm);
            try warn(ctx, "Error parsing serial number because memory allocation failed", .{});
            return boolResult(false);
        };
        var buffer: [256]u8 = undefined;
        const success = c.a2i_ASN1_INTEGER(in, c.X509_get_serialNumber(new_cert), &buffer, buffer.len);
        _ = c.BIO_free(in);
        if (success == 0) {
            storeErrors(ctx.vm);
            try warn(ctx, "Error parsing serial number", .{});
            return boolResult(false);
        }
    } else if (c.ASN1_INTEGER_set_int64(c.X509_get_serialNumber(new_cert), serial) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Error setting serial number", .{});
        return boolResult(false);
    }
    if (c.X509_set_subject_name(new_cert, c.X509_REQ_get_subject_name(csr.csr)) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    // self-signed without a ca certificate
    const issuer: *c.X509 = if (cert) |x| x.x509 else new_cert;
    if (c.X509_set_issuer_name(new_cert, c.X509_get_subject_name(issuer)) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    if (c.X509_gmtime_adj(c.X509_getm_notBefore(new_cert), 0) == null or
        c.X509_gmtime_adj(c.X509_getm_notAfter(new_cert), @as(c_long, @intCast(num_days)) * 60 * 60 * 24) == null)
    {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    if (c.X509_set_pubkey(new_cert, key) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    if (req.extensions_section) |section| {
        var v3ctx: c.X509V3_CTX = std.mem.zeroes(c.X509V3_CTX);
        c.X509V3_set_ctx(&v3ctx, issuer, new_cert, csr.csr, null, 0);
        c.X509V3_set_nconf(&v3ctx, req.req_config);
        if (c.X509V3_EXT_add_nconf(req.req_config, &v3ctx, section, new_cert) == 0) {
            storeErrors(ctx.vm);
            return boolResult(false);
        }
    }
    // now sign it
    if (c.X509_sign(new_cert, priv_key, req.digest) == 0) {
        storeErrors(ctx.vm);
        try warn(ctx, "Failed to sign it", .{});
        return boolResult(false);
    }
    new_cert_used = true;
    return certResult(ctx, new_cert);
}

fn openssl_csr_new(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const dn = (try arrayArg(ctx, args, 0, "distinguished_names", false)).?;
    const options = try arrayArg(ctx, args, 2, "options", true);
    const attribs = try arrayArg(ctx, args, 3, "extra_attributes", true);

    var req: backend.X509Request = .{};
    defer backend.disposeConfig(&req);
    var result = boolResult(false);
    if (try parseConfig(ctx, &req, options)) {
        var we_made_the_key = false;
        const out_pkey_val = arg(args, 1);
        // generate a private key or use the one given
        if (out_pkey_val != .null and out_pkey_val != .undef) {
            req.priv_key = try backend.pkeyFromZval(ctx, out_pkey_val, false, null, 2);
        }
        if (req.priv_key == null) {
            _ = try backend.generatePrivateKey(ctx, &req);
            we_made_the_key = true;
        }
        if (req.priv_key == null) {
            try warn(ctx, "Unable to generate a private key", .{});
        } else if (c.X509_REQ_new()) |csr| {
            var csr_used = false;
            defer if (!csr_used) c.X509_REQ_free(csr);
            if (try backend.csrMake(ctx, &req, csr, dn, attribs)) {
                var ext_ctx: c.X509V3_CTX = std.mem.zeroes(c.X509V3_CTX);
                c.X509V3_set_ctx(&ext_ctx, null, null, csr, null, 0);
                c.X509V3_set_nconf(&ext_ctx, req.req_config);
                // the extensions
                if (req.request_extensions_section != null and c.X509V3_EXT_REQ_add_nconf(req.req_config, &ext_ctx, req.request_extensions_section, csr) == 0) {
                    storeErrors(ctx.vm);
                    try warn(ctx, "Error loading extension section {s}", .{std.mem.span(req.request_extensions_section.?)});
                } else {
                    result = boolResult(true);
                    if (c.X509_REQ_sign(csr, req.priv_key, req.digest) != 0) {
                        csr_used = true;
                        result = NativeResult.borrowed(.{ .object = try requestObject(ctx, csr) });
                    } else {
                        storeErrors(ctx.vm);
                        try warn(ctx, "Error signing request", .{});
                    }
                    if (we_made_the_key) {
                        // and an object for the private key
                        const key = req.priv_key.?;
                        req.priv_key = null;
                        const key_obj = try pkeyObject(ctx, key, true);
                        assignRef(ctx, args, 1, .{ .object = key_obj });
                    }
                }
            }
        } else storeErrors(ctx.vm);
    }
    return result;
}

fn openssl_csr_get_subject(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "csr", request_class);
    const use_shortnames = try zpp(ctx, args).boolean(1, "short_names", true);
    const csr = try backend.csrFromParam(ctx, param, 1) orelse return boolResult(false);
    defer backend.freeCsr(csr);
    const rv = try ctx.createArray();
    try backend.addAssocNameEntry(ctx, rv, null, c.X509_REQ_get_subject_name(csr.csr), use_shortnames);
    return NativeResult.borrowed(.{ .array = rv });
}

fn openssl_csr_get_public_key(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const param = try objOrStrArg(ctx, args, 0, "csr", request_class);
    _ = try zpp(ctx, args).boolean(1, "short_names", true);
    const csr = try backend.csrFromParam(ctx, param, 1) orelse return boolResult(false);
    // the public key, through a copy of the request's
    const orig_key = c.X509_REQ_get_pubkey(csr.csr);
    const tpubkey = if (orig_key) |k| backend.extractPublicKey(k) else null;
    c.EVP_PKEY_free(orig_key);
    backend.freeCsr(csr);
    const k = tpubkey orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    return pkeyResult(ctx, k, false);
}

// ---------------------------------------------------------------- pkcs7 and cms

// the headers openssl_pkcs7_encrypt/sign and openssl_cms_encrypt/sign put
// before the message: "key: value" or the value alone
fn writeHeaders(ctx: *NativeContext, outfile: *c.BIO, headers: *PhpArray) RuntimeError!bool {
    for (headers.entries.items) |e| {
        const v = if (e.ref) |cell| cell.* else e.value;
        const str = std.mem.sliceTo(try backend.tryGetString(ctx, v) orelse return false, 0);
        const line = if (e.key == .string)
            try std.fmt.allocPrint(ctx.allocator, "{s}: {s}\n", .{ std.mem.sliceTo(e.key.string.bytes(), 0), str })
        else
            try std.fmt.allocPrint(ctx.allocator, "{s}\n", .{str});
        defer ctx.allocator.free(line);
        if (c.BIO_write(outfile, line.ptr, @intCast(line.len)) < 0) {
            storeErrors(ctx.vm);
            return false;
        }
    }
    return true;
}

fn bioFree(bio: ?*c.BIO) void {
    if (bio) |b| _ = c.BIO_free(b);
}

fn openssl_pkcs7_verify(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const filename = try p.path(0, "input_filename");
    var flags = try p.long(1, "flags");
    const signersfilename = try pathOrNull(ctx, args, 2, "signers_certificates_filename");
    const cainfo = try arrayArg(ctx, args, 3, "ca_info", false);
    const extracerts = try pathOrNull(ctx, args, 4, "untrusted_certificates_filename");
    const datafilename = try pathOrNull(ctx, args, 5, "content");
    const p7bfilename = try pathOrNull(ctx, args, 6, "output_filename");
    const fail = NativeResult.scalar(.{ .int = -1 });

    var others: ?*backend.X509Stack = null;
    defer backend.skX509Free(others);
    if (extracerts) |f| others = try backend.loadAllCertsFromFile(ctx, f, 5) orelse return fail;
    flags &= ~@as(i64, c.PKCS7_DETACHED);
    const store = try backend.setupVerify(ctx, cainfo, 4) orelse return fail;
    defer c.X509_STORE_free(store);
    const in = try backend.bioNewFile(ctx, filename, 1, backend.bioModeR(@truncate(flags))) orelse return fail;
    defer bioFree(in);
    var datain: ?*c.BIO = null;
    defer bioFree(datain);
    const p7 = c.SMIME_read_PKCS7(in, &datain) orelse {
        storeErrors(ctx.vm);
        return fail;
    };
    defer c.PKCS7_free(p7);
    var dataout: ?*c.BIO = null;
    defer bioFree(dataout);
    if (datafilename) |f| dataout = try backend.bioNewFile(ctx, f, 6, backend.bioModeW(c.PKCS7_BINARY)) orelse return fail;
    var p7bout: ?*c.BIO = null;
    defer bioFree(p7bout);
    if (p7bfilename) |f| p7bout = try backend.bioNewFile(ctx, f, 7, backend.bioModeW(c.PKCS7_BINARY)) orelse return fail;

    if (c.PKCS7_verify(p7, others, store, datain, dataout, @truncate(flags)) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    var result = boolResult(true);
    if (signersfilename) |sf| {
        if (try backend.bioNewFile(ctx, sf, 3, backend.bioModeW(c.PKCS7_BINARY))) |certout| {
            defer _ = c.BIO_free(certout);
            if (c.PKCS7_get0_signers(p7, others, @truncate(flags))) |signers| {
                var i: c_int = 0;
                while (i < backend.skX509Num(signers)) : (i += 1) {
                    if (c.PEM_write_bio_X509(certout, backend.skX509Value(signers, i)) == 0) {
                        storeErrors(ctx.vm);
                        result = fail;
                        try warn(ctx, "Failed to write signer {d}", .{i});
                    }
                }
                c.OPENSSL_sk_free(@ptrCast(signers));
            } else {
                result = fail;
                storeErrors(ctx.vm);
            }
        } else {
            try warn(ctx, "Signature OK, but cannot open {s} for writing", .{sf});
            result = fail;
        }
        if (p7bout) |out| {
            if (c.PEM_write_bio_PKCS7(out, p7) == 0) {
                try warn(ctx, "Failed to write PKCS7 to file", .{});
                storeErrors(ctx.vm);
                result = boolResult(false);
            }
        }
    }
    return result;
}

fn openssl_pkcs7_encrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const infilename = try p.path(0, "input_filename");
    const outfilename = try p.path(1, "output_filename");
    const zrecipcerts = arg(args, 2);
    const zheaders = try arrayArg(ctx, args, 3, "headers", true);
    const flags = if (args.len > 4) try p.long(4, "flags") else 0;
    const cipherid = if (args.len > 5) try p.long(5, "cipher_algo") else backend.PHP_OPENSSL_CIPHER_AES_128_CBC;

    const infile = try backend.bioNewFile(ctx, infilename, 1, backend.bioModeR(@truncate(flags))) orelse return boolResult(false);
    defer _ = c.BIO_free(infile);
    const outfile = try backend.bioNewFile(ctx, outfilename, 2, backend.bioModeW(@truncate(flags))) orelse return boolResult(false);
    defer _ = c.BIO_free(outfile);
    const recipcerts = try backend.recipientCerts(ctx, zrecipcerts, 3) orelse return boolResult(false);
    defer backend.skX509Free(recipcerts);
    // the cipher's sanity
    const cipher = v3.getEvpCipherFromAlgo(cipherid) orelse {
        try warn(ctx, "Failed to get cipher", .{});
        return boolResult(false);
    };
    defer v3.releaseEvpCipher(cipher);
    const p7 = c.PKCS7_encrypt(recipcerts, infile, cipher, @truncate(flags)) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.PKCS7_free(p7);
    if (zheaders) |h| if (!try writeHeaders(ctx, outfile, h)) return boolResult(false);
    bioReset(infile);
    // the encrypted data
    if (c.SMIME_write_PKCS7(outfile, p7, infile, @truncate(flags)) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    return boolResult(true);
}

// the certificates and crls of a signed structure, each as PEM
fn appendPems(ctx: *NativeContext, zout: *PhpArray, certs: ?*backend.X509Stack, crls: ?*c.struct_stack_st_X509_CRL) RuntimeError!bool {
    if (certs != null) {
        const bio_out = c.BIO_new(c.BIO_s_mem()) orelse return false;
        defer _ = c.BIO_free(bio_out);
        var i: c_int = 0;
        while (i < backend.skX509Num(certs)) : (i += 1) {
            if (c.PEM_write_bio_X509(bio_out, backend.skX509Value(certs, i)) != 0) {
                try zout.appendCopiedString(ctx.allocator, backend.bioMemData(bio_out));
            }
            bioReset(bio_out);
        }
    }
    if (crls != null) {
        const bio_out = c.BIO_new(c.BIO_s_mem()) orelse return false;
        defer _ = c.BIO_free(bio_out);
        var i: c_int = 0;
        while (i < c.OPENSSL_sk_num(@ptrCast(crls))) : (i += 1) {
            const crl: ?*c.X509_CRL = @ptrCast(@alignCast(c.OPENSSL_sk_value(@ptrCast(crls), i)));
            if (c.PEM_write_bio_X509_CRL(bio_out, crl) != 0) {
                try zout.appendCopiedString(ctx.allocator, backend.bioMemData(bio_out));
            }
            bioReset(bio_out);
        }
    }
    return true;
}

// the data of openssl_pkcs7_read/openssl_cms_read in a memory BIO
fn dataBio(ctx: *NativeContext, args: []const Value, comptime name: []const u8) RuntimeError!?*c.BIO {
    const p7b = try zpp(ctx, args).str(0, name);
    try checkSizeToInt(ctx, p7b.len, "p7b", 1);
    const bio_in = c.BIO_new(c.BIO_s_mem()) orelse return null;
    if (c.BIO_write(bio_in, p7b.ptr, @intCast(p7b.len)) <= 0) {
        storeErrors(ctx.vm);
        _ = c.BIO_free(bio_in);
        return null;
    }
    return bio_in;
}

fn openssl_pkcs7_read(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const bio_in = try dataBio(ctx, args, "data") orelse return boolResult(false);
    defer _ = c.BIO_free(bio_in);
    const p7 = v3.pemReadBioPkcs7(bio_in) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.PKCS7_free(p7);
    var certs: ?*backend.X509Stack = null;
    var crls: ?*c.struct_stack_st_X509_CRL = null;
    switch (c.OBJ_obj2nid(p7.*.type)) {
        c.NID_pkcs7_signed => if (p7.*.d.sign != null) {
            certs = p7.*.d.sign.*.cert;
            crls = p7.*.d.sign.*.crl;
        },
        c.NID_pkcs7_signedAndEnveloped => if (p7.*.d.signed_and_enveloped != null) {
            certs = p7.*.d.signed_and_enveloped.*.cert;
            crls = p7.*.d.signed_and_enveloped.*.crl;
        },
        else => {},
    }
    const zout = try ctx.createArray();
    ctx.setCallerVar(1, args.len, .{ .array = zout });
    if (ctx.vm.pending_exception != null) return boolResult(false);
    if (!try appendPems(ctx, zout, certs, crls)) return boolResult(false);
    return boolResult(true);
}

fn openssl_pkcs7_sign(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const infilename = try p.path(0, "input_filename");
    const outfilename = try p.path(1, "output_filename");
    const param = try objOrStrArg(ctx, args, 2, "certificate", certificate_class);
    const zheaders = try arrayArg(ctx, args, 4, "headers", true);
    const flags = if (args.len > 5) try p.long(5, "flags") else c.PKCS7_DETACHED;
    const extracertsfilename = try pathOrNull(ctx, args, 6, "untrusted_certificates_filename");

    var others: ?*backend.X509Stack = null;
    defer backend.skX509Free(others);
    if (extracertsfilename) |f| others = try backend.loadAllCertsFromFile(ctx, f, 7) orelse return boolResult(false);
    const privkey = try backend.pkeyFromZval(ctx, arg(args, 3), false, "", 4) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Error getting private key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(privkey);
    const cert = try backend.x509FromParam(ctx, param, 3) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    const infile = try backend.bioNewFile(ctx, infilename, 1, backend.bioModeR(@truncate(flags))) orelse {
        try warn(ctx, "Error opening input file {s}!", .{infilename});
        return boolResult(false);
    };
    defer _ = c.BIO_free(infile);
    const outfile = try backend.bioNewFile(ctx, outfilename, 2, backend.bioModeW(c.PKCS7_BINARY)) orelse {
        try warn(ctx, "Error opening output file {s}!", .{outfilename});
        return boolResult(false);
    };
    defer _ = c.BIO_free(outfile);
    const p7 = c.PKCS7_sign(cert.x509, privkey, others, infile, @truncate(flags)) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Error creating PKCS7 structure!", .{});
        return boolResult(false);
    };
    defer c.PKCS7_free(p7);
    bioReset(infile);
    if (zheaders) |h| if (!try writeHeaders(ctx, outfile, h)) return boolResult(false);
    // the signed data
    if (c.SMIME_write_PKCS7(outfile, p7, infile, @truncate(flags)) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    return boolResult(true);
}

fn openssl_pkcs7_decrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const infilename = try p.path(0, "input_filename");
    const outfilename = try p.path(1, "output_filename");
    const recipcert = arg(args, 2);
    const recipkey = arg(args, 3);
    const has_key = recipkey != .null and recipkey != .undef;

    const cert = try backend.x509FromZval(ctx, recipcert, 3, false, null) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    const key = try backend.pkeyFromZval(ctx, if (has_key) recipkey else recipcert, false, "", 4) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Unable to get private key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(key);
    const in = try backend.bioNewFile(ctx, infilename, 1, backend.bioModeR(c.PKCS7_BINARY)) orelse return boolResult(false);
    defer _ = c.BIO_free(in);
    const out = try backend.bioNewFile(ctx, outfilename, 2, backend.bioModeW(c.PKCS7_BINARY)) orelse return boolResult(false);
    defer _ = c.BIO_free(out);
    var datain: ?*c.BIO = null;
    defer bioFree(datain);
    const p7 = c.SMIME_read_PKCS7(in, &datain) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.PKCS7_free(p7);
    if (c.PKCS7_decrypt(p7, key, cert.x509, out, c.PKCS7_DETACHED) != 0) return boolResult(true);
    storeErrors(ctx.vm);
    return boolResult(false);
}

fn openssl_cms_verify(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try atLeast(ctx, args, 2);
    const p = zpp(ctx, args);
    const filename = try p.path(0, "input_filename");
    const flags = try p.long(1, "flags");
    const signersfilename = try pathOrNull(ctx, args, 2, "certificates");
    const cainfo = try arrayArg(ctx, args, 3, "ca_info", false);
    const extracerts = try pathOrNull(ctx, args, 4, "untrusted_certificates_filename");
    const datafilename = try pathOrNull(ctx, args, 5, "content");
    const p7bfilename = try pathOrNull(ctx, args, 6, "pk7");
    const sigfile = try pathOrNull(ctx, args, 7, "sigfile");
    const encoding = if (args.len > 8) try p.long(8, "encoding") else backend.ENCODING_SMIME;

    const in = try backend.bioNewFile(ctx, filename, 1, backend.bioModeR(@truncate(flags))) orelse return boolResult(false);
    defer _ = c.BIO_free(in);
    var sigbio: *c.BIO = in;
    defer if (sigbio != in) bioFree(sigbio);
    if (sigfile != null and flags & c.CMS_DETACHED != 0) {
        if (encoding == backend.ENCODING_SMIME) {
            try warn(ctx, "Detached signatures not possible with S/MIME encoding", .{});
            return boolResult(false);
        }
        sigbio = try backend.bioNewFile(ctx, sigfile.?, 1, backend.bioModeR(@truncate(flags))) orelse return boolResult(false);
    }
    var datain: ?*c.BIO = null;
    defer if (datain != null and datain != in) bioFree(datain);
    const cms = (switch (encoding) {
        backend.ENCODING_PEM => blk: {
            datain = in;
            break :blk v3.pemReadBioCms(sigbio);
        },
        backend.ENCODING_DER => blk: {
            datain = in;
            break :blk v3.d2iBioCms(sigbio);
        },
        backend.ENCODING_SMIME => v3.smimeReadCms(sigbio, &datain),
        else => {
            try warn(ctx, "Unknown encoding", .{});
            return boolResult(false);
        },
    }) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.CMS_ContentInfo_free(cms);
    // not detached: no real BIO
    if (encoding != backend.ENCODING_SMIME and flags & c.CMS_DETACHED == 0) datain = null;

    var others: ?*backend.X509Stack = null;
    defer backend.skX509Free(others);
    if (extracerts) |f| others = try backend.loadAllCertsFromFile(ctx, f, 5) orelse return boolResult(false);
    const store = try backend.setupVerify(ctx, cainfo, 4) orelse return boolResult(false);
    defer c.X509_STORE_free(store);
    var dataout: ?*c.BIO = null;
    defer bioFree(dataout);
    if (datafilename) |f| dataout = try backend.bioNewFile(ctx, f, 6, backend.bioModeW(c.CMS_BINARY)) orelse return boolResult(false);
    var p7bout: ?*c.BIO = null;
    defer bioFree(p7bout);
    if (p7bfilename) |f| p7bout = try backend.bioNewFile(ctx, f, 7, backend.bioModeW(c.CMS_BINARY)) orelse return boolResult(false);

    if (c.CMS_verify(cms, others, store, datain, dataout, @truncate(@as(u64, @bitCast(flags)))) == 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    var ok = true;
    if (signersfilename) |sf| {
        if (try backend.bioNewFile(ctx, sf, 3, backend.bioModeW(c.CMS_BINARY))) |certout| {
            defer _ = c.BIO_free(certout);
            if (c.CMS_get0_signers(cms)) |signers| {
                var i: c_int = 0;
                while (i < backend.skX509Num(signers)) : (i += 1) {
                    if (c.PEM_write_bio_X509(certout, backend.skX509Value(signers, i)) == 0) {
                        storeErrors(ctx.vm);
                        ok = false;
                        try warn(ctx, "Failed to write signer {d}", .{i});
                    }
                }
                c.OPENSSL_sk_free(@ptrCast(signers));
            } else {
                ok = false;
                storeErrors(ctx.vm);
            }
        } else {
            try warn(ctx, "Signature OK, but cannot open {s} for writing", .{sf});
            ok = false;
        }
        if (p7bout) |out| {
            if (c.PEM_write_bio_CMS(out, cms) == 0) {
                try warn(ctx, "Failed to write CMS to file", .{});
                storeErrors(ctx.vm);
                ok = false;
            }
        }
    }
    return boolResult(ok);
}

// a CMS structure written out in the encoding asked for: CMS_PARTIAL
// needs CMS_final first, CMS_STREAM its own PEM writer
fn writeCms(ctx: *NativeContext, outfile: *c.BIO, cms: *c.CMS_ContentInfo, infile: *c.BIO, flags: i64, encoding: i64) RuntimeError!bool {
    const uflags: c_uint = @truncate(@as(u64, @bitCast(flags)));
    const need_final = flags & c.CMS_PARTIAL != 0 and flags & c.CMS_STREAM == 0;
    switch (encoding) {
        backend.ENCODING_SMIME => if (c.SMIME_write_CMS(outfile, cms, infile, @truncate(flags)) == 0) {
            storeErrors(ctx.vm);
            return false;
        },
        backend.ENCODING_DER, backend.ENCODING_PEM => {
            if (need_final and c.CMS_final(cms, infile, null, uflags) != 1) {
                storeErrors(ctx.vm);
                return false;
            }
            if (encoding == backend.ENCODING_DER) {
                if (c.i2d_CMS_bio(outfile, cms) != 1) {
                    storeErrors(ctx.vm);
                    return false;
                }
            } else if (flags & c.CMS_STREAM != 0) {
                if (c.PEM_write_bio_CMS_stream(outfile, cms, infile, @truncate(flags)) == 0) {
                    storeErrors(ctx.vm);
                    return false;
                }
            } else if (c.PEM_write_bio_CMS(outfile, cms) == 0) {
                storeErrors(ctx.vm);
                return false;
            }
        },
        else => {
            try warn(ctx, "Unknown OPENSSL encoding", .{});
            return false;
        },
    }
    return true;
}

fn openssl_cms_encrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const infilename = try p.path(0, "input_filename");
    const outfilename = try p.path(1, "output_filename");
    const zrecipcerts = arg(args, 2);
    const zheaders = try arrayArg(ctx, args, 3, "headers", true);
    const flags = if (args.len > 4) try p.long(4, "flags") else 0;
    const encoding = if (args.len > 5) try p.long(5, "encoding") else backend.ENCODING_SMIME;
    const cipher_arg: StrOrLong = if (args.len > 6) try strOrLongArg(ctx, args, 6, "cipher_algo") else .{ .long = backend.PHP_OPENSSL_CIPHER_AES_128_CBC };

    const infile = try backend.bioNewFile(ctx, infilename, 1, backend.bioModeR(@truncate(flags))) orelse return boolResult(false);
    defer _ = c.BIO_free(infile);
    const outfile = try backend.bioNewFile(ctx, outfilename, 2, backend.bioModeW(@truncate(flags))) orelse return boolResult(false);
    defer _ = c.BIO_free(outfile);
    const recipcerts = try backend.recipientCerts(ctx, zrecipcerts, 3) orelse return boolResult(false);
    defer backend.skX509Free(recipcerts);
    const cipher = (switch (cipher_arg) {
        .str => |s| v3.getEvpCipherByName(try cstr(ctx, s)),
        .long => |n| v3.getEvpCipherFromAlgo(n),
    }) orelse {
        try warn(ctx, "Failed to get cipher", .{});
        return boolResult(false);
    };
    defer v3.releaseEvpCipher(cipher);
    const cms = c.CMS_encrypt(recipcerts, infile, cipher, @truncate(@as(u64, @bitCast(flags)))) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.CMS_ContentInfo_free(cms);
    if (encoding == backend.ENCODING_SMIME) if (zheaders) |h| if (!try writeHeaders(ctx, outfile, h)) return boolResult(false);
    bioReset(infile);
    return boolResult(try writeCms(ctx, outfile, cms, infile, flags, encoding));
}

fn openssl_cms_read(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const bio_in = try dataBio(ctx, args, "input_filename") orelse return boolResult(false);
    defer _ = c.BIO_free(bio_in);
    const cms = v3.pemReadBioCms(bio_in) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.CMS_ContentInfo_free(cms);
    var certs: ?*backend.X509Stack = null;
    defer backend.skX509Free(certs);
    var crls: ?*c.struct_stack_st_X509_CRL = null;
    defer if (crls != null) c.OPENSSL_sk_pop_free(@ptrCast(crls), @ptrCast(&c.X509_CRL_free));
    switch (c.OBJ_obj2nid(c.CMS_get0_type(cms))) {
        c.NID_pkcs7_signed, c.NID_pkcs7_signedAndEnveloped => {
            certs = c.CMS_get1_certs(cms);
            crls = c.CMS_get1_crls(cms);
        },
        else => {},
    }
    const zout = try ctx.createArray();
    ctx.setCallerVar(1, args.len, .{ .array = zout });
    if (ctx.vm.pending_exception != null) return boolResult(false);
    if (!try appendPems(ctx, zout, certs, crls)) return boolResult(false);
    return boolResult(true);
}

fn openssl_cms_sign(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const infilename = try p.path(0, "input_filename");
    const outfilename = try p.path(1, "output_filename");
    const param = try objOrStrArg(ctx, args, 2, "certificate", certificate_class);
    const zheaders = try arrayArg(ctx, args, 4, "headers", true);
    const flags = if (args.len > 5) try p.long(5, "flags") else 0;
    const encoding = if (args.len > 6) try p.long(6, "encoding") else backend.ENCODING_SMIME;
    const extracertsfilename = try pathOrNull(ctx, args, 7, "untrusted_certificates_filename");

    var others: ?*backend.X509Stack = null;
    defer backend.skX509Free(others);
    if (extracertsfilename) |f| others = try backend.loadAllCertsFromFile(ctx, f, 8) orelse return boolResult(false);
    const privkey = try backend.pkeyFromZval(ctx, arg(args, 3), false, "", 4) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Error getting private key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(privkey);
    const cert = try backend.x509FromParam(ctx, param, 3) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    if (encoding & backend.ENCODING_SMIME != 0 and flags & c.CMS_DETACHED != 0) {
        try warn(ctx, "Detached signatures not possible with S/MIME encoding", .{});
        return boolResult(false);
    }
    const infile = try backend.bioNewFile(ctx, infilename, 1, backend.bioModeR(@truncate(flags))) orelse {
        try warn(ctx, "Error opening input file {s}!", .{infilename});
        return boolResult(false);
    };
    defer _ = c.BIO_free(infile);
    const outfile = try backend.bioNewFile(ctx, outfilename, 2, backend.bioModeW(c.CMS_BINARY)) orelse {
        try warn(ctx, "Error opening output file {s}!", .{outfilename});
        return boolResult(false);
    };
    defer _ = c.BIO_free(outfile);
    const cms = c.CMS_sign(cert.x509, privkey, others, infile, @truncate(@as(u64, @bitCast(flags)))) orelse {
        storeErrors(ctx.vm);
        try warn(ctx, "Error creating CMS structure!", .{});
        return boolResult(false);
    };
    defer c.CMS_ContentInfo_free(cms);
    if (c.BIO_ctrl(infile, c.BIO_CTRL_RESET, 0, null) != 0) {
        storeErrors(ctx.vm);
        return boolResult(false);
    }
    if (encoding == backend.ENCODING_SMIME) if (zheaders) |h| if (!try writeHeaders(ctx, outfile, h)) return boolResult(false);
    return boolResult(try writeCms(ctx, outfile, cms, infile, flags, encoding));
}

fn openssl_cms_decrypt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = zpp(ctx, args);
    const infilename = try p.path(0, "input_filename");
    const outfilename = try p.path(1, "output_filename");
    const recipcert = arg(args, 2);
    const recipkey = arg(args, 3);
    const has_key = recipkey != .null and recipkey != .undef;
    const encoding = if (args.len > 4) try p.long(4, "encoding") else backend.ENCODING_SMIME;

    const cert = try backend.x509FromZval(ctx, recipcert, 3, false, null) orelse {
        try warn(ctx, "X.509 Certificate cannot be retrieved", .{});
        return boolResult(false);
    };
    defer backend.freeCert(cert);
    const key = try backend.pkeyFromZval(ctx, if (has_key) recipkey else recipcert, false, "", if (has_key) 4 else 3) orelse {
        if (ctx.vm.pending_exception == null) try warn(ctx, "Unable to get private key", .{});
        return boolResult(false);
    };
    defer c.EVP_PKEY_free(key);
    const in = try backend.bioNewFile(ctx, infilename, 1, backend.bioModeR(c.CMS_BINARY)) orelse return boolResult(false);
    defer _ = c.BIO_free(in);
    const out = try backend.bioNewFile(ctx, outfilename, 2, backend.bioModeW(c.CMS_BINARY)) orelse return boolResult(false);
    defer _ = c.BIO_free(out);
    var datain: ?*c.BIO = null;
    defer bioFree(datain);
    const cms = (switch (encoding) {
        backend.ENCODING_DER => v3.d2iBioCms(in),
        backend.ENCODING_PEM => v3.pemReadBioCms(in),
        backend.ENCODING_SMIME => v3.smimeReadCms(in, &datain),
        else => return argumentValueError(ctx, 5, "must be an OPENSSL_ENCODING_* constant", .{}),
    }) orelse {
        storeErrors(ctx.vm);
        return boolResult(false);
    };
    defer c.CMS_ContentInfo_free(cms);
    if (c.CMS_decrypt(cms, key, cert.x509, null, out, 0) != 0) return boolResult(true);
    storeErrors(ctx.vm);
    return boolResult(false);
}

test "the error ring keeps the newest sixteen codes" {
    var e = Errors{};
    for (0..20) |i| {
        e.top = (e.top + 1) % err_buffer_size;
        if (e.top == e.bottom) e.bottom = (e.bottom + 1) % err_buffer_size;
        e.buffer[e.top] = @intCast(i + 1);
    }
    try std.testing.expectEqual(@as(usize, (e.bottom + 1) % err_buffer_size), (e.top + 2) % err_buffer_size);
}
