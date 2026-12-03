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
pub const OPENSSL_DEFAULT_STREAM_CIPHERS = @import("../xp_ssl.zig").default_ciphers;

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
// argument, anything else is a warning after the function's name
fn checkPathError(ctx: *NativeContext, arg_num: usize, is_error: bool, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    if (is_error) return argumentValueError(ctx, arg_num, fmt, args);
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

// free_obj of the three classes
fn cleanupObject(obj: *PhpObject) bool {
    switch (obj.native.kind) {
        .openssl_pkey => if (pkeyOf(obj)) |k| c.EVP_PKEY_free(k),
        .x509 => if (certificateOf(obj)) |x| c.X509_free(x),
        .x509_request => if (requestOf(obj)) |r| c.X509_REQ_free(r),
        else => {},
    }
    obj.native = .{};
    return true;
}

pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled) continue;
        switch (obj.native.kind) {
            .openssl_pkey, .x509, .x509_request => _ = cleanupObject(obj),
            else => {},
        }
    }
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

test "the error ring keeps the newest sixteen codes" {
    var e = Errors{};
    for (0..20) |i| {
        e.top = (e.top + 1) % err_buffer_size;
        if (e.top == e.bottom) e.bottom = (e.bottom + 1) % err_buffer_size;
        e.buffer[e.top] = @intCast(i + 1);
    }
    try std.testing.expectEqual(@as(usize, (e.bottom + 1) % err_buffer_size), (e.top + 2) % err_buffer_size);
}
