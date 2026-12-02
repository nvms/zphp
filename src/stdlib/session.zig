// php's ext/session (session.c, mod_user.c, mod_user_class.c; the files
// handler is session_files.zig): the session_* functions, the session.*
// ini handlers, the php, php_binary and php_serialize serializers, the
// cookie, cache limiter and transparent session id, user save handlers and
// SessionHandler. the module's globals (php's PS()) live in `State`, one per
// vm and request: serve creates it fresh for each request and ends it in
// requestShutdown, so nothing of one request's session reaches another
const std = @import("std");
const platform = @import("../platform.zig");
const vm_mod = @import("../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const ClassDef = vm_mod.ClassDef;
const value_mod = @import("../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const serialize_mod = @import("serialize.zig");
const Args = @import("string_ports.zig").Args;
const files = @import("session_files.zig");
const ini_config = @import("../ini_config.zig");
const callables = @import("../runtime/callables.zig");
const RuntimeError = vm_mod.RuntimeError;

const E_ERROR: i64 = 1;
const E_WARNING: i64 = 2;
const E_NOTICE: i64 = 8;
const E_DEPRECATED: i64 = 8192;

pub const entries = .{
    .{ "session_name", native_session_name },
    .{ "session_module_name", native_session_module_name },
    .{ "session_save_path", native_session_save_path },
    .{ "session_id", native_session_id },
    .{ "session_create_id", native_session_create_id },
    .{ "session_regenerate_id", native_session_regenerate_id },
    .{ "session_decode", native_session_decode },
    .{ "session_encode", native_session_encode },
    .{ "session_destroy", native_session_destroy },
    .{ "session_unset", native_session_unset },
    .{ "session_gc", native_session_gc },
    .{ "session_get_cookie_params", native_session_get_cookie_params },
    .{ "session_write_close", native_session_write_close },
    .{ "session_abort", native_session_abort },
    .{ "session_reset", native_session_reset },
    .{ "session_status", native_session_status },
    .{ "session_register_shutdown", native_session_register_shutdown },
    .{ "session_commit", native_session_write_close },
    .{ "session_set_save_handler", native_session_set_save_handler },
    .{ "session_cache_limiter", native_session_cache_limiter },
    .{ "session_cache_expire", native_session_cache_expire },
    .{ "session_set_cookie_params", native_session_set_cookie_params },
    .{ "session_start", native_session_start },
};

// ======================================================================
// the module's globals
// ======================================================================

pub const Status = enum(i64) { disabled = 0, none = 1, active = 2 };
pub const Module = enum {
    files,
    user,

    fn name(self: Module) []const u8 {
        return @tagName(self);
    }
};
pub const Serializer = enum { php_serialize, php, php_binary };

// the stage an ini handler runs in (ZEND_INI_STAGE_*)
pub const Stage = enum { startup, activate, runtime, deactivate };

// what php_error_docref names when no internal function runs
const Phase = enum { startup, request_startup, running, request_shutdown };

// PS(mod_user_names)
const Handler = enum { open, close, read, write, destroy, gc, create_sid, validate_sid, update_timestamp };

const Str = std.ArrayListUnmanaged(u8);

pub const State = struct {
    // the ini settings
    save_path: Str = .empty,
    session_name: Str = .empty,
    auto_start: bool = false,
    gc_probability: i64 = 1,
    gc_divisor: i64 = 100,
    gc_maxlifetime: i64 = 1440,
    cookie_lifetime: i64 = 0,
    cookie_path: Str = .empty,
    cookie_domain: Str = .empty,
    cookie_secure: bool = false,
    cookie_partitioned: bool = false,
    cookie_httponly: bool = true,
    cookie_samesite: Str = .empty,
    use_cookies: bool = true,
    use_only_cookies: bool = true,
    use_strict_mode: bool = true,
    extern_referer_chk: Str = .empty,
    cache_limiter: Str = .empty,
    cache_expire: i64 = 180,
    use_trans_sid: bool = false,
    sid_length: i64 = 32,
    sid_bits_per_character: i64 = 4,
    lazy_write: bool = true,
    rfc1867_enabled: bool = false,
    rfc1867_cleanup: bool = true,
    rfc1867_prefix: Str = .empty,
    rfc1867_name: Str = .empty,
    rfc1867_freq: i64 = -1,
    rfc1867_min_freq: f64 = 1,

    mod: ?Module = null,
    default_mod: ?Module = null,
    serializer: ?Serializer = null,

    id: ?[]u8 = null,
    status: Status = .none,
    in_save_handler: bool = false,
    set_handler: bool = false,
    mod_user_implemented: bool = false,
    mod_user_is_open: bool = false,
    mod_user_uses_object_methods_as_handlers: bool = false,
    define_sid: bool = true,
    send_cookie: bool = false,
    // the data read at the start, for lazy_write's comparison
    session_vars: ?[]u8 = null,
    started_file: ?[]u8 = null,
    started_line: i64 = 0,
    mod_data: ?*files.Data = null,
    user: [@typeInfo(Handler).@"enum".field_names.len]Value = @splat(.undef),

    phase: Phase = .running,
    // a later request's state applies the ini settings without reporting
    quiet: bool = false,
    // the session.* settings changed this request, in the order they were,
    // which the end of the request takes back through their handlers
    modified: std.ArrayListUnmanaged([]const u8) = .empty,
    // SID was registered by the session (CONST_DEPRECATED)
    sid_deprecated: bool = false,
    // the settings whose configured value the startup refused, which
    // stand at their defaults (by index in ini_entries)
    rejected: std.StaticBitSet(ini_entries.len) = .empty,
    // the data the last decode read
    decoded: ?Value.String = null,
    // a fatal error stopped a decode: the session is destroyed once it has
    // been reported
    cancel_after_bailout: bool = false,
    // a save handler called exit(): what follows in the session function
    // runs as php's does under unwind_exit, calling no more handlers
    handler_exited: bool = false,
    // PS(http_session_vars) is set: the session has a $_SESSION, which
    // destroying it or the end of the request takes away
    vars_bound: bool = false,
};

fn str(s: *const Str) []const u8 {
    return s.items;
}

fn setStr(vm: *VM, s: *Str, v: []const u8) !void {
    s.clearRetainingCapacity();
    try s.appendSlice(vm.allocator, v);
}

pub fn get(vm: *VM) RuntimeError!*State {
    if (vm.session) |st| return st;
    return create(vm, false);
}

// the state as a session function starts using it: nothing of an exit()
// an earlier call's handler unwound is left
fn enter(vm: *VM) RuntimeError!*State {
    const st = try get(vm);
    st.handler_exited = false;
    return st;
}

fn create(vm: *VM, report: bool) RuntimeError!*State {
    const st = try vm.allocator.create(State);
    st.* = .{};
    vm.session = st;
    st.quiet = !report;
    st.phase = .startup;
    // php's REGISTER_INI_ENTRIES: each setting through its handler, a value
    // the handler refuses replaced by the default
    for (ini_entries, 0..) |entry, i| {
        const value = vm.ini_settings.get(entry.name) orelse entry.default;
        if (try runHandler(vm, st, entry, value, .startup)) continue;
        st.rejected.set(i);
        _ = try runHandler(vm, st, entry, entry.default, .startup);
        try vm.ini_settings.put(vm.allocator, entry.name, entry.default);
    }
    st.quiet = false;
    st.phase = .running;
    rinitGlobals(st);
    st.mod = null;
    st.mod = findModule(iniCurrent(vm, "session.save_handler"));
    if (st.serializer == null) st.serializer = findSerializer(iniCurrent(vm, "session.serialize_handler"));
    if (st.mod == null or st.serializer == null) st.status = .disabled;
    return st;
}

// MINIT: the startup values go through their handlers once per process,
// with what they report
var startup_reported = false;

pub fn moduleStartup(vm: *VM) RuntimeError!void {
    if (startup_reported) return;
    startup_reported = true;
    if (vm.session != null) return;
    _ = try create(vm, true);
}

fn freeState(vm: *VM, st: *State) void {
    const a = vm.allocator;
    inline for (.{ "save_path", "session_name", "cookie_path", "cookie_domain", "cookie_samesite", "extern_referer_chk", "cache_limiter", "rfc1867_prefix", "rfc1867_name" }) |f| @field(st, f).deinit(a);
    if (st.id) |id| a.free(id);
    if (st.session_vars) |v| a.free(v);
    if (st.started_file) |f| a.free(f);
    if (st.decoded) |d| d.release();
    if (st.mod_data) |d| files.close(vm, &st.mod_data, d);
    for (&st.user) |*h| {
        if (h.* != .undef) vm.releaseValue(h.*);
        h.* = .undef;
    }
    st.modified.deinit(a);
    a.destroy(st);
}

// the vm drops the request's state (reset() and deinit)
pub fn deinit(vm: *VM) void {
    const st = vm.session orelse return;
    vm.session = null;
    freeState(vm, st);
}

// php_rinit_session_globals
fn rinitGlobals(st: *State) void {
    st.id = null;
    st.status = .none;
    st.in_save_handler = false;
    st.set_handler = false;
    st.mod_data = null;
    st.mod_user_is_open = false;
    st.mod_user_uses_object_methods_as_handlers = false;
    st.define_sid = true;
    st.session_vars = null;
    st.started_file = null;
    st.started_line = 0;
}

// php_rshutdown_session_globals
fn rshutdownGlobals(vm: *VM, st: *State) RuntimeError!void {
    if (st.mod_data != null or st.mod_user_implemented) {
        _ = modClose(vm, st, st.mod.?) catch |err| {
            if (err == error.OutOfMemory) return err;
        };
    }
    st.vars_bound = false;
    if (st.id) |id| vm.allocator.free(id);
    st.id = null;
    if (st.session_vars) |v| vm.allocator.free(v);
    st.session_vars = null;
    cleanupFilename(vm, st);
    st.status = .none;
}

fn cleanupFilename(vm: *VM, st: *State) void {
    if (st.started_file) |f| vm.allocator.free(f);
    st.started_file = null;
    st.started_line = 0;
}

fn setId(vm: *VM, st: *State, id: ?[]const u8) !void {
    if (st.id) |old| vm.allocator.free(old);
    st.id = null;
    if (id) |v| st.id = try vm.allocator.dupe(u8, v);
}

fn takeId(vm: *VM, st: *State, id: ?[]u8) void {
    if (st.id) |old| vm.allocator.free(old);
    st.id = id;
}

// ======================================================================
// diagnostics
// ======================================================================

// the function php_error_docref names: the running internal function, or
// the phase of the request
pub fn activeLabel(vm: *VM) []const u8 {
    if (vm.native_call) |call| if (call.label.len > 0) return call.label;
    const st = vm.session orelse return "Unknown";
    return switch (st.phase) {
        .startup => "PHP Startup",
        .request_startup => "PHP Request Startup",
        .request_shutdown => "PHP Request Shutdown",
        .running => "Unknown",
    };
}

fn atPhase(vm: *VM) bool {
    if (vm.native_call) |call| if (call.label.len > 0) return false;
    return true;
}

pub fn docref(vm: *VM, level: i64, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(vm.allocator, fmt, args);
    defer vm.allocator.free(msg);
    return docrefText(vm, level, msg);
}

fn docrefText(vm: *VM, level: i64, msg: []const u8) RuntimeError!void {
    if (vm.session) |st| if (st.quiet) return;
    const full = try std.fmt.allocPrint(vm.allocator, "{s}{s}{s}", .{ activeLabel(vm), if (atPhase(vm)) ": " else "(): ", msg });
    defer vm.allocator.free(full);
    if (atPhase(vm)) {
        vm.raiseErrorAt(level, full, .{ .file = "Unknown", .line = 0 }) catch |err| {
            // a fatal error while the module starts doesn't bail out
            const starting = if (vm.session) |st| st.phase == .startup else false;
            if (err != error.RuntimeError or level != E_ERROR or !starting) return err;
            vm.exit_requested = false;
            vm.unclean_shutdown = false;
        };
        return;
    }
    return vm.raiseError(level, full);
}

// zend_error: the message alone
pub fn plainError(vm: *VM, level: i64, msg: []const u8) RuntimeError!void {
    if (vm.session) |st| if (st.quiet) return;
    if (atPhase(vm) and vm.frame_count == 0) return vm.raiseErrorAt(level, msg, .{ .file = "Unknown", .line = 0 });
    return vm.raiseError(level, msg);
}

fn throwError(vm: *VM, class: []const u8, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(vm.allocator, fmt, args);
    defer vm.allocator.free(msg);
    try vm.setPendingException(class, msg);
}

// php_session_session_already_started_error
fn alreadyStartedError(vm: *VM, st: *State, level: i64, comptime msg: []const u8) RuntimeError!void {
    if (st.started_file) |f| return docref(vm, level, msg ++ " (started from {s} on line {d})", .{ f, st.started_line });
    if (st.auto_start) return docref(vm, level, msg ++ " (session started automatically)", .{});
    return docref(vm, level, msg, .{});
}

// php_session_headers_already_sent_error
fn headersSentError(vm: *VM, level: i64, comptime msg: []const u8) RuntimeError!void {
    if (vm.output_start) |at| return docref(vm, level, msg ++ " (sent from {s} on line {d})", .{ at.file, at.line });
    return docref(vm, level, msg, .{});
}

// SG(headers_sent): the cli sends them with its first output; serve keeps
// the whole response until the end
fn headersSent(vm: *VM) RuntimeError!bool {
    if (vm.serve_mode) return false;
    try vm.noteTopLevelOutput();
    return vm.headers_sent;
}

// EG(exception): an exception, or the unwinding of an exit() a save
// handler called, is under way
fn pending(vm: *VM) bool {
    if (vm.pending_exception != null) return true;
    const st = vm.session orelse return false;
    return st.handler_exited;
}

// ======================================================================
// helpers
// ======================================================================

// zend_ini_parse_bool
fn iniBool(v: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(v, "true") or std.ascii.eqlIgnoreCase(v, "yes") or std.ascii.eqlIgnoreCase(v, "on")) return true;
    return strtol(v, 10).value != 0;
}

const Strtol = struct { value: i64, end: usize, range: bool };

// C's strtol over the string up to its first NUL
fn strtol(s_in: []const u8, base: u8) Strtol {
    const s = if (std.mem.indexOfScalar(u8, s_in, 0)) |nul| s_in[0..nul] else s_in;
    var i: usize = 0;
    while (i < s.len and (s[i] == ' ' or (s[i] >= 9 and s[i] <= 13))) i += 1;
    var neg = false;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) {
        neg = s[i] == '-';
        i += 1;
    }
    const digits_start = i;
    var v: i128 = 0;
    var range = false;
    while (i < s.len) : (i += 1) {
        const d = std.fmt.charToDigit(s[i], base) catch break;
        if (!range) {
            v = v * base + d;
            if (v > @as(i128, std.math.maxInt(i64)) + 1) range = true;
        }
    }
    if (i == digits_start) return .{ .value = 0, .end = 0, .range = false };
    if (neg) v = -v;
    if (range or v > std.math.maxInt(i64)) return .{ .value = std.math.maxInt(i64), .end = i, .range = true };
    if (v < std.math.minInt(i64)) return .{ .value = std.math.minInt(i64), .end = i, .range = true };
    return .{ .value = @intCast(v), .end = i, .range = false };
}

fn hasNul(s: []const u8) bool {
    return std.mem.indexOfScalar(u8, s, 0) != null;
}

// php_session_valid_key: [a-zA-Z0-9,-], 1 to 256 characters
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or key.len > max_sid_length) return false;
    for (key) |ch| {
        const ok = (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9') or ch == ',' or ch == '-';
        if (!ok) return false;
    }
    return true;
}

const max_sid_length = 256;

// php_get_temporary_directory
pub fn temporaryDirectory(vm: *VM) []const u8 {
    if (vm.ini_settings.get("sys_temp_dir")) |v| {
        const sep = std.fs.path.sep;
        if (v.len >= 2 and v[v.len - 1] == sep) return v[0 .. v.len - 1];
        if (v.len >= 1 and v[v.len - 1] != sep) return v;
    }
    const t = platform.tempDir();
    if (t.len > 1 and t[t.len - 1] == std.fs.path.sep) return t[0 .. t.len - 1];
    return t;
}

const hexconvtab = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ,-";

// php_session_create_id: sid_length characters of sid_bits_per_character
// bits each, from the csprng
pub fn createId(vm: *VM) RuntimeError![]u8 {
    const st = try get(vm);
    const len: usize = @intCast(st.sid_length);
    var rbuf: [max_sid_length]u8 = undefined;
    platform.random.bytes(rbuf[0..len]);
    const out = try vm.allocator.alloc(u8, len);
    const nbits: u4 = @intCast(st.sid_bits_per_character);
    const mask: u16 = (@as(u16, 1) << nbits) - 1;
    var w: u16 = 0;
    var have: u5 = 0;
    var p: usize = 0;
    for (out) |*o| {
        if (have < nbits) {
            w |= @as(u16, rbuf[p]) << @intCast(have);
            p += 1;
            have += 8;
        }
        o.* = hexconvtab[w & mask];
        w >>= nbits;
        have -= nbits;
    }
    return out;
}

fn findModule(name: []const u8) ?Module {
    if (std.ascii.eqlIgnoreCase(name, "files")) return .files;
    if (std.ascii.eqlIgnoreCase(name, "user")) return .user;
    return null;
}

fn findSerializer(name: []const u8) ?Serializer {
    if (std.ascii.eqlIgnoreCase(name, "php_serialize")) return .php_serialize;
    if (std.ascii.eqlIgnoreCase(name, "php")) return .php;
    if (std.ascii.eqlIgnoreCase(name, "php_binary")) return .php_binary;
    return null;
}

fn iniCurrent(vm: *VM, name: []const u8) []const u8 {
    if (vm.ini_settings.get(name)) |v| return v;
    for (ini_entries) |e| if (std.mem.eql(u8, e.name, name)) return e.default;
    return "";
}

// $_SESSION when it is an array
fn sessionVars(vm: *VM) ?*PhpArray {
    const v = vm.request_vars.get("$_SESSION") orelse return null;
    return if (v == .array) v.array else null;
}

// IF_SESSION_VARS: the session's $_SESSION, when it has one and it is an
// array
fn boundVars(vm: *VM) ?*PhpArray {
    const st = vm.session orelse return null;
    if (!st.vars_bound) return null;
    return sessionVars(vm);
}

// php_session_track_init: a fresh, empty $_SESSION
fn trackInit(vm: *VM) RuntimeError!void {
    const arr = try vm.allocArray();
    try vm.putRequestVar("$_SESSION", .{ .array = arr });
    if (vm.session) |st| st.vars_bound = true;
}

// $_SESSION emptied in place (SEPARATE_ARRAY and zend_hash_clean): a new
// array, so a copy someone holds keeps its contents
fn cleanVars(vm: *VM) RuntimeError!void {
    if (boundVars(vm) == null) return;
    try trackInit(vm);
}

// ======================================================================
// ini handlers
// ======================================================================

const IniKind = enum {
    save_path,
    name,
    save_handler,
    auto_start,
    gc_probability,
    gc_divisor,
    gc_maxlifetime,
    serialize_handler,
    cookie_lifetime,
    cookie_path,
    cookie_domain,
    cookie_secure,
    cookie_partitioned,
    cookie_httponly,
    cookie_samesite,
    use_cookies,
    use_only_cookies,
    use_strict_mode,
    referer_check,
    cache_limiter,
    cache_expire,
    use_trans_sid,
    sid_length,
    sid_bits,
    lazy_write,
    up_enabled,
    up_cleanup,
    up_prefix,
    up_name,
    up_freq,
    up_min_freq,
};

const IniEntry = struct { name: []const u8, default: []const u8, kind: IniKind };

// PHP_INI_BEGIN, in its order
const ini_entries = [_]IniEntry{
    .{ .name = "session.save_path", .default = "", .kind = .save_path },
    .{ .name = "session.name", .default = "PHPSESSID", .kind = .name },
    .{ .name = "session.save_handler", .default = "files", .kind = .save_handler },
    .{ .name = "session.auto_start", .default = "0", .kind = .auto_start },
    .{ .name = "session.gc_probability", .default = "1", .kind = .gc_probability },
    .{ .name = "session.gc_divisor", .default = "100", .kind = .gc_divisor },
    .{ .name = "session.gc_maxlifetime", .default = "1440", .kind = .gc_maxlifetime },
    .{ .name = "session.serialize_handler", .default = "php", .kind = .serialize_handler },
    .{ .name = "session.cookie_lifetime", .default = "0", .kind = .cookie_lifetime },
    .{ .name = "session.cookie_path", .default = "/", .kind = .cookie_path },
    .{ .name = "session.cookie_domain", .default = "", .kind = .cookie_domain },
    .{ .name = "session.cookie_secure", .default = "0", .kind = .cookie_secure },
    .{ .name = "session.cookie_partitioned", .default = "0", .kind = .cookie_partitioned },
    .{ .name = "session.cookie_httponly", .default = "1", .kind = .cookie_httponly },
    .{ .name = "session.cookie_samesite", .default = "Lax", .kind = .cookie_samesite },
    .{ .name = "session.use_cookies", .default = "1", .kind = .use_cookies },
    .{ .name = "session.use_only_cookies", .default = "1", .kind = .use_only_cookies },
    .{ .name = "session.use_strict_mode", .default = "1", .kind = .use_strict_mode },
    .{ .name = "session.referer_check", .default = "", .kind = .referer_check },
    .{ .name = "session.cache_limiter", .default = "nocache", .kind = .cache_limiter },
    .{ .name = "session.cache_expire", .default = "180", .kind = .cache_expire },
    .{ .name = "session.use_trans_sid", .default = "0", .kind = .use_trans_sid },
    .{ .name = "session.sid_length", .default = "32", .kind = .sid_length },
    .{ .name = "session.sid_bits_per_character", .default = "4", .kind = .sid_bits },
    .{ .name = "session.lazy_write", .default = "1", .kind = .lazy_write },
    .{ .name = "session.upload_progress.enabled", .default = "0", .kind = .up_enabled },
    .{ .name = "session.upload_progress.cleanup", .default = "1", .kind = .up_cleanup },
    .{ .name = "session.upload_progress.prefix", .default = "upload_progress_", .kind = .up_prefix },
    .{ .name = "session.upload_progress.name", .default = "PHP_SESSION_UPLOAD_PROGRESS", .kind = .up_name },
    .{ .name = "session.upload_progress.freq", .default = "1%", .kind = .up_freq },
    .{ .name = "session.upload_progress.min_freq", .default = "1", .kind = .up_min_freq },
};

fn findEntry(name: []const u8) ?IniEntry {
    for (ini_entries) |e| if (std.mem.eql(u8, e.name, name)) return e;
    return null;
}

// PHP_INI_PERDIR: ini_set() can't change these at all
pub fn isPerDirIni(name: []const u8) bool {
    return std.mem.eql(u8, name, "session.auto_start") or std.mem.startsWith(u8, name, "session.upload_progress.");
}

// the transparent session id's tag and host settings belong to the url
// rewriter (ext/standard), which deprecates them away from their defaults
pub fn urlRewriterDeprecation(name: []const u8, value: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "session.trans_sid_tags") and !std.mem.startsWith(u8, value, "a=href,area=href,frame=src,form=")) return "Usage of session.trans_sid_tags";
    if (std.mem.eql(u8, name, "session.trans_sid_hosts") and value.len > 0) return "Usage of session.trans_sid_hosts";
    return null;
}

pub fn isUrlRewriterIni(name: []const u8) bool {
    return std.mem.eql(u8, name, "session.trans_sid_tags") or std.mem.eql(u8, name, "session.trans_sid_hosts");
}

// SESSION_CHECK_UPLOAD_PROGRESS_STATE, _ACTIVE_STATE and _OUTPUT_STATE
fn checkState(vm: *VM, st: *State, stage: Stage) RuntimeError!bool {
    if (st.rfc1867_enabled and stage == .runtime) {
        try vm.setPendingException("Error", "Session ini settings cannot be changed at runtime when session.upload_progress.enabled is On");
        return false;
    }
    if (st.status == .active) {
        try alreadyStartedError(vm, st, E_WARNING, "Session ini settings cannot be changed when a session is active");
        return false;
    }
    if (stage != .deactivate and stage != .startup and stage != .activate and try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session ini settings cannot be changed after headers have already been sent");
        return false;
    }
    return true;
}

// zend_ini_parse_quantity_warn
fn quantity(vm: *VM, value: []const u8, setting: []const u8) RuntimeError!i64 {
    const report = try @import("../runtime/memory.zig").reportQuantity(vm.allocator, value, true);
    if (report.message) |m| {
        defer vm.allocator.free(m);
        const msg = try std.fmt.allocPrint(vm.allocator, "Invalid \"{s}\" setting. {s}", .{ setting, m });
        defer vm.allocator.free(msg);
        try plainError(vm, E_WARNING, msg);
    }
    return @bitCast(report.value);
}

fn nulRefusal(vm: *VM, name: []const u8, stage: Stage) RuntimeError!bool {
    if (stage != .deactivate) try docref(vm, E_WARNING, "\"{s}\" must not contain null bytes", .{name});
    return false;
}

// is_numeric_string_ex for session.cookie_lifetime: the integer, or why
// the string isn't one
const NumericLong = union(enum) { long: i64, overflow, not_int };

fn numericLong(s: []const u8) NumericLong {
    if (!Value.isNumericString(s)) return .not_int;
    const t = std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
    var digits = t;
    if (digits.len > 0 and (digits[0] == '+' or digits[0] == '-')) digits = digits[1..];
    for (digits) |ch| if (!std.ascii.isDigit(ch)) return .not_int;
    return .{ .long = std.fmt.parseInt(i64, t, 10) catch return .overflow };
}

fn runHandler(vm: *VM, st: *State, entry: IniEntry, value: []const u8, stage: Stage) RuntimeError!bool {
    const a = vm.allocator;
    switch (entry.kind) {
        .save_path => {
            if (!try checkState(vm, st, stage)) return false;
            if (hasNul(value)) return nulRefusal(vm, entry.name, stage);
            if (stage == .runtime) {
                // the open_basedir check takes the path after "N;MODE;"
                var p: []const u8 = value;
                if (std.mem.indexOfScalar(u8, value, ';')) |first| {
                    p = value[first + 1 ..];
                    if (std.mem.indexOfScalar(u8, p, ';')) |second| p = p[second + 1 ..];
                }
                if (@import("open_basedir.zig").setting(vm) != null and p.len > 0 and !try @import("open_basedir.zig").allows(vm, activeLabel(vm), p)) return false;
            }
            try setStr(vm, &st.save_path, value);
        },
        .name => {
            if (!try checkState(vm, st, stage)) return false;
            if (value.len == 0 or hasNul(value) or Value.isNumericString(value) or std.mem.indexOfAny(u8, value, "=,;.[ \t\r\n\x0b\x0c") != null) {
                const level: i64 = if (stage == .runtime or stage == .activate or stage == .startup) E_WARNING else E_ERROR;
                if (stage != .deactivate) try docref(vm, level, "session.name \"{s}\" must not be numeric, empty, contain null bytes or any of the following characters \"=,;.[ \\t\\r\\n\\013\\014\"", .{value});
                return false;
            }
            try setStr(vm, &st.session_name, value);
        },
        .save_handler => {
            if (!try checkState(vm, st, stage)) return false;
            const new_module = findModule(value);
            const level: i64 = if (stage == .runtime) E_WARNING else E_ERROR;
            const modules_activated = stage == .runtime or stage == .deactivate;
            if (modules_activated and new_module == null) {
                if (stage != .deactivate) try docref(vm, level, "Session save handler \"{s}\" cannot be found", .{value});
                return false;
            }
            if (!st.set_handler and new_module == .user) {
                try docref(vm, level, "Session save handler \"user\" cannot be set by ini_set()", .{});
                return false;
            }
            st.default_mod = st.mod;
            st.mod = new_module;
        },
        .auto_start => st.auto_start = iniBool(value),
        .gc_probability => {
            if (!try checkState(vm, st, stage)) return false;
            const n = try quantity(vm, value, entry.name);
            if (n < 0) {
                try docref(vm, E_WARNING, "session.gc_probability must be greater than or equal to 0", .{});
                return false;
            }
            st.gc_probability = n;
        },
        .gc_divisor => {
            if (!try checkState(vm, st, stage)) return false;
            const n = try quantity(vm, value, entry.name);
            if (n <= 0) {
                try docref(vm, E_WARNING, "session.gc_divisor must be greater than 0", .{});
                return false;
            }
            st.gc_divisor = n;
        },
        .gc_maxlifetime, .cache_expire => {
            if (!try checkState(vm, st, stage)) return false;
            const n = try quantity(vm, value, entry.name);
            if (entry.kind == .gc_maxlifetime) st.gc_maxlifetime = n else st.cache_expire = n;
        },
        .serialize_handler => {
            if (!try checkState(vm, st, stage)) return false;
            const found = findSerializer(value);
            const modules_activated = stage == .runtime or stage == .deactivate;
            if (modules_activated and found == null) {
                const level: i64 = if (stage == .runtime) E_WARNING else E_ERROR;
                if (stage != .deactivate) try docref(vm, level, "Serialization handler \"{s}\" cannot be found", .{value});
                return false;
            }
            st.serializer = found;
        },
        .cookie_lifetime => {
            if (!try checkState(vm, st, stage)) return false;
            const maxcookie: i64 = std.math.maxInt(i64) - std.math.maxInt(i32) - 1;
            switch (numericLong(value)) {
                .overflow => {
                    try docref(vm, E_WARNING, "session.cookie_lifetime must be between 0 and {d}", .{maxcookie});
                    return false;
                },
                .not_int => {
                    try docref(vm, E_WARNING, "session.cookie_lifetime must be of type int", .{});
                    return false;
                },
                .long => |n| if (n < 0 or n > maxcookie) {
                    try docref(vm, E_WARNING, "session.cookie_lifetime must be between 0 and {d}", .{maxcookie});
                    return false;
                },
            }
            // OnUpdateLongGEZero
            const n = try quantity(vm, value, entry.name);
            if (n < 0) return false;
            st.cookie_lifetime = n;
        },
        .cookie_path, .cookie_domain, .cache_limiter => {
            if (!try checkState(vm, st, stage)) return false;
            if (hasNul(value)) return nulRefusal(vm, entry.name, stage);
            const target = switch (entry.kind) {
                .cookie_path => &st.cookie_path,
                .cookie_domain => &st.cookie_domain,
                else => &st.cache_limiter,
            };
            try setStr(vm, target, value);
        },
        .cookie_secure, .cookie_partitioned, .cookie_httponly, .use_cookies, .use_strict_mode, .lazy_write => {
            if (!try checkState(vm, st, stage)) return false;
            const b = iniBool(value);
            switch (entry.kind) {
                .cookie_secure => st.cookie_secure = b,
                .cookie_partitioned => st.cookie_partitioned = b,
                .cookie_httponly => st.cookie_httponly = b,
                .use_cookies => st.use_cookies = b,
                .use_strict_mode => st.use_strict_mode = b,
                else => st.lazy_write = b,
            }
        },
        .cookie_samesite => {
            if (!try checkState(vm, st, stage)) return false;
            if (value.len > 0 and !std.ascii.eqlIgnoreCase(value, "Strict") and !std.ascii.eqlIgnoreCase(value, "Lax") and !std.ascii.eqlIgnoreCase(value, "None")) {
                try docref(vm, E_WARNING, "session.cookie_samesite must be \"Strict\", \"Lax\", \"None\", or \"\"", .{});
                return false;
            }
            try setStr(vm, &st.cookie_samesite, value);
        },
        .use_only_cookies => {
            if (!try checkState(vm, st, stage)) return false;
            st.use_only_cookies = iniBool(value);
            if (!st.use_only_cookies) try docref(vm, E_DEPRECATED, "Disabling session.use_only_cookies INI setting is deprecated", .{});
        },
        .use_trans_sid => {
            if (!try checkState(vm, st, stage)) return false;
            st.use_trans_sid = iniBool(value);
            if (st.use_trans_sid) try docref(vm, E_DEPRECATED, "Enabling session.use_trans_sid INI setting is deprecated", .{});
        },
        .referer_check => {
            if (!try checkState(vm, st, stage)) return false;
            if (hasNul(value)) return nulRefusal(vm, entry.name, stage);
            if (value.len != 0) try docref(vm, E_DEPRECATED, "Usage of session.referer_check INI setting is deprecated", .{});
            try setStr(vm, &st.extern_referer_chk, value);
        },
        .sid_length, .sid_bits => {
            if (!try checkState(vm, st, stage)) return false;
            const r = strtol(value, 10);
            const plain = if (std.mem.indexOfScalar(u8, value, 0)) |nul| value[0..nul] else value;
            const is_length = entry.kind == .sid_length;
            if (r.value != (if (is_length) @as(i64, 32) else 4)) {
                if (is_length) {
                    try docref(vm, E_DEPRECATED, "session.sid_length INI setting is deprecated", .{});
                } else {
                    try docref(vm, E_DEPRECATED, "session.sid_bits_per_character INI setting is deprecated", .{});
                }
            }
            const end_ok = r.end == plain.len;
            if (is_length) {
                if (!end_ok or r.value < 22 or r.value > max_sid_length) {
                    try docref(vm, E_WARNING, "session.configuration \"session.sid_length\" must be between 22 and 256", .{});
                    return false;
                }
                st.sid_length = r.value;
            } else {
                if (!end_ok or r.value < 4 or r.value > 6) {
                    try docref(vm, E_WARNING, "session.configuration \"session.sid_bits_per_character\" must be between 4 and 6", .{});
                    return false;
                }
                st.sid_bits_per_character = r.value;
            }
        },
        .up_enabled => st.rfc1867_enabled = iniBool(value),
        .up_cleanup => st.rfc1867_cleanup = iniBool(value),
        .up_prefix => try setStr(vm, &st.rfc1867_prefix, value),
        .up_name => try setStr(vm, &st.rfc1867_name, value),
        .up_freq => {
            const n: i64 = @as(i32, @truncate(strtol(value, 10).value));
            if (n < 0) {
                try docref(vm, E_WARNING, "session.upload_progress.freq must be greater than or equal to 0", .{});
                return false;
            }
            if (std.mem.endsWith(u8, value, "%")) {
                if (n > 100) {
                    try docref(vm, E_WARNING, "session.upload_progress.freq must be less than or equal to 100%", .{});
                    return false;
                }
                st.rfc1867_freq = -n;
            } else st.rfc1867_freq = n;
        },
        .up_min_freq => st.rfc1867_min_freq = std.fmt.parseFloat(f64, std.mem.trim(u8, value, " ")) catch 0,
    }
    _ = a;
    return true;
}

fn noteModified(vm: *VM, st: *State, name: []const u8) !void {
    for (st.modified.items) |m| if (std.mem.eql(u8, m, name)) return;
    try st.modified.append(vm.allocator, try vm.internName(name));
}

// zend_alter_ini_entry_ex for a session.* setting at run time: the setting
// counts as modified (ini_restore() and the end of the request take it
// back) even when its handler refuses the value. false when it does, or
// when the setting can't be changed this way
pub fn iniAlter(vm: *VM, name: []const u8, value: []const u8) RuntimeError!bool {
    if (!try iniUpdate(vm, name, value)) return false;
    _ = try vm.setIni(name, value);
    return true;
}

// iniAlter without storing the accepted value, which ini_set() stores
// itself (it still holds the previous one)
pub fn iniUpdate(vm: *VM, name: []const u8, value: []const u8) RuntimeError!bool {
    const st = try get(vm);
    if (isUrlRewriterIni(name)) {
        if (!vm.ic.?.ini_values.contains(name)) _ = try vm.setIni(name, vm.ini_settings.get(name) orelse "");
        try noteModified(vm, st, name);
        if (urlRewriterDeprecation(name, value)) |what| try docref(vm, E_DEPRECATED, "{s} INI setting is deprecated", .{what});
        return true;
    }
    const entry = findEntry(name) orelse return false;
    if (isPerDirIni(name)) return false;
    if (!vm.ic.?.ini_values.contains(name)) _ = try vm.setIni(name, iniCurrent(vm, name));
    try noteModified(vm, st, name);
    return runHandler(vm, st, entry, value, .runtime);
}

// ini_restore() of a session setting: its handler takes the original value
// first, and a refusal keeps the current one. false when refused
pub fn iniRestore(vm: *VM, name: []const u8) RuntimeError!bool {
    if (!vm.ic.?.ini_values.contains(name)) return true;
    const st = try get(vm);
    const original = originalValue(st, name);
    if (isUrlRewriterIni(name)) {
        if (urlRewriterDeprecation(name, original)) |what| try docref(vm, E_DEPRECATED, "{s} INI setting is deprecated", .{what});
        return true;
    }
    const entry = findEntry(name) orelse return true;
    return runHandler(vm, st, entry, original, .runtime);
}

// the value a setting had before the script changed it
fn originalValue(st: *const State, name: []const u8) []const u8 {
    for (ini_entries, 0..) |e, i| if (std.mem.eql(u8, e.name, name)) {
        if (st.rejected.isSet(i)) return e.default;
        return ini_config.get(name) orelse e.default;
    };
    if (ini_config.get(name)) |v| return v;
    if (std.mem.eql(u8, name, "session.trans_sid_tags")) return "a=href,area=href,frame=src,form=";
    return "";
}

// zend_ini_deactivate: the settings changed this request go back through
// their handlers
fn deactivateIni(vm: *VM, st: *State) RuntimeError!void {
    for (st.modified.items) |name| {
        const original = originalValue(st, name);
        if (isUrlRewriterIni(name)) {
            if (urlRewriterDeprecation(name, original)) |what| try docref(vm, E_DEPRECATED, "{s} INI setting is deprecated", .{what});
            continue;
        }
        const entry = findEntry(name) orelse continue;
        _ = try runHandler(vm, st, entry, original, .deactivate);
    }
    st.modified.clearRetainingCapacity();
}

// ======================================================================
// storage modules
// ======================================================================

// ps_call_handler: a user save handler, with its return value (undef when
// it couldn't be called, threw or exited). a fatal error is php's bailout,
// which leaves in_save_handler set; so is anything escaping a handler the
// end of the request runs, where no frame can take it
fn callHandler(vm: *VM, st: *State, which: Handler, args: []const Value) RuntimeError!Value {
    if (st.in_save_handler) {
        st.in_save_handler = false;
        try docref(vm, E_WARNING, "Cannot call session save handler in a recursive manner", .{});
        return .undef;
    }
    // zend_call_function runs nothing while an exception is pending
    if (pending(vm)) return .undef;
    const callable = st.user[@intFromEnum(which)];
    if (callable == .undef) return .undef;
    st.in_save_handler = true;
    var ctx = vm.makeContext(null);
    const r = ctx.invokeCallable(callable, args) catch |err| {
        if (err == error.OutOfMemory or vm.uncatchable_fatal) return err;
        // an error with nothing pending is exit()
        if (vm.pending_exception == null) st.handler_exited = true;
        if (st.phase == .request_shutdown) return err;
        st.in_save_handler = false;
        return .undef;
    };
    if (pending(vm)) {
        if (st.phase == .request_shutdown) return error.RuntimeError;
        st.in_save_handler = false;
        return .undef;
    }
    st.in_save_handler = false;
    return if (r == .undef) .null else r;
}

fn zvalTypeName(v: Value) []const u8 {
    return switch (v) {
        .null, .undef => "null",
        .bool => "bool",
        .int => "int",
        .float => "float",
        .string => "string",
        .array => "array",
        .resource => "resource",
        else => "object",
    };
}

// verify_bool_return_type_userland_calls
fn verifyBool(vm: *VM, v: Value) RuntimeError!bool {
    switch (v) {
        .undef => return false,
        .bool => |b| return b,
        .int => |i| if (i == -1 or i == 0) {
            if (!pending(vm)) try docref(vm, E_DEPRECATED, "Session callback must have a return value of type bool, {s} returned", .{v.valueName()});
            return i == 0;
        },
        else => {},
    }
    if (!pending(vm)) try throwError(vm, "TypeError", "Session callback must have a return value of type bool, {s} returned", .{v.valueName()});
    return false;
}

fn strValue(vm: *VM, s: []const u8) RuntimeError!Value {
    return .{ .string = try Value.String.create(vm.allocator, s) };
}

fn userCall(vm: *VM, st: *State, which: Handler, strs: []const []const u8) RuntimeError!Value {
    var argv: [2]Value = undefined;
    for (strs, 0..) |s, i| argv[i] = try strValue(vm, s);
    defer for (argv[0..strs.len]) |v| v.string.release();
    return callHandler(vm, st, which, argv[0..strs.len]);
}

// PS(mod)->s_open
fn modOpen(vm: *VM, st: *State, mod: Module, save_path: []const u8, session_name: []const u8) RuntimeError!bool {
    switch (mod) {
        .files => return files.openModule(vm, &st.mod_data, save_path),
        .user => {
            const r = userCall(vm, st, .open, &.{ save_path, session_name }) catch |err| {
                if (vm.session) |s| s.status = .none;
                return err;
            };
            st.mod_user_implemented = true;
            return verifyBool(vm, r);
        },
    }
}

fn modClose(vm: *VM, st: *State, mod: Module) RuntimeError!bool {
    switch (mod) {
        .files => {
            if (st.mod_data) |d| files.close(vm, &st.mod_data, d);
            return true;
        },
        .user => {
            if (!st.mod_user_implemented) return true;
            const r = callHandler(vm, st, .close, &.{}) catch |err| {
                if (vm.session) |s| s.mod_user_implemented = false;
                return err;
            };
            st.mod_user_implemented = false;
            return verifyBool(vm, r);
        },
    }
}

// s_read: the data (the caller frees it), or null on failure
fn modRead(vm: *VM, st: *State, mod: Module, key: []const u8) RuntimeError!?[]u8 {
    switch (mod) {
        .files => {
            const d = st.mod_data orelse return null;
            return files.read(vm, d, key);
        },
        .user => {
            const r = try userCall(vm, st, .read, &.{key});
            if (r == .string) return try vm.allocator.dupe(u8, r.string.bytes());
            return null;
        },
    }
}

fn modWrite(vm: *VM, st: *State, mod: Module, key: []const u8, val: []const u8) RuntimeError!bool {
    switch (mod) {
        .files => {
            const d = st.mod_data orelse return false;
            return files.write(vm, d, key, val);
        },
        .user => return verifyBool(vm, try userCall(vm, st, .write, &.{ key, val })),
    }
}

fn modDestroy(vm: *VM, st: *State, mod: Module, key: []const u8) RuntimeError!bool {
    switch (mod) {
        .files => {
            const d = st.mod_data orelse return false;
            return files.destroy(d, key);
        },
        .user => return verifyBool(vm, try userCall(vm, st, .destroy, &.{key})),
    }
}

// s_gc: the sessions deleted, -1 on failure
fn modGc(vm: *VM, st: *State, mod: Module, maxlifetime: i64) RuntimeError!i64 {
    switch (mod) {
        .files => {
            const d = st.mod_data orelse return -1;
            return files.gc(vm, d, maxlifetime);
        },
        .user => {
            const r = try callHandler(vm, st, .gc, &.{.{ .int = maxlifetime }});
            return switch (r) {
                .int => |n| n,
                .bool => |b| if (b) 1 else -1,
                else => -1,
            };
        },
    }
}

fn modCreateSid(vm: *VM, st: *State, mod: Module) RuntimeError!?[]u8 {
    switch (mod) {
        .files => return files.createSid(vm, st.mod_data),
        .user => {
            if (st.user[@intFromEnum(Handler.create_sid)] == .undef) return try createId(vm);
            const r = try callHandler(vm, st, .create_sid, &.{});
            if (r == .undef) return null;
            if (r != .string) {
                if (!pending(vm)) try throwError(vm, "TypeError", "Session id must be of type string, {s} given", .{zvalTypeName(r)});
                return null;
            }
            return try vm.allocator.dupe(u8, r.string.bytes());
        },
    }
}

fn modValidateSid(vm: *VM, st: *State, mod: Module, key: []const u8) RuntimeError!bool {
    switch (mod) {
        .files => return files.validateSid(st.mod_data, key),
        .user => {
            if (st.user[@intFromEnum(Handler.validate_sid)] == .undef) return true;
            return verifyBool(vm, try userCall(vm, st, .validate_sid, &.{key}));
        },
    }
}

fn modUpdateTimestamp(vm: *VM, st: *State, mod: Module, key: []const u8, val: []const u8) RuntimeError!bool {
    switch (mod) {
        .files => {
            const d = st.mod_data orelse return false;
            return files.updateTimestamp(vm, d, key, val);
        },
        .user => {
            const which: Handler = if (st.user[@intFromEnum(Handler.update_timestamp)] != .undef) .update_timestamp else .write;
            return verifyBool(vm, try userCall(vm, st, which, &.{ key, val }));
        },
    }
}

// ======================================================================
// serializers
// ======================================================================

// php_session_encode: $_SESSION in the configured format, or null
fn encode(vm: *VM, st: *State) RuntimeError!?Value.String {
    const vars = boundVars(vm) orelse {
        try docref(vm, E_WARNING, "Cannot encode non-existent session", .{});
        return null;
    };
    var ctx = vm.makeContext(null);
    switch (st.serializer orelse .php) {
        .php_serialize => {
            const out = (try serialize_mod.serializeToString(&ctx, .{ .array = vars })).value;
            if (pending(vm)) {
                if (out == .string) out.string.release();
                return error.RuntimeError;
            }
            return if (out == .string) out.string else try Value.String.create(vm.allocator, "");
        },
        .php, .php_binary => |kind| {
            // PS_ENCODE_LOOP: the keys of a copy, each value read from
            // $_SESSION as it is when its turn comes
            VM.arrayRetain(vars);
            defer vm.releaseValue(.{ .array = vars });
            var w = serialize_mod.Writer{ .ctx = &ctx };
            w.begin();
            defer w.deinit();
            var i: usize = 0;
            while (i < vars.entries.items.len) : (i += 1) {
                const key = vars.entries.items[i].key;
                const name = switch (key) {
                    .int => |n| {
                        try docref(vm, E_WARNING, "Skipping numeric key {d}", .{n});
                        continue;
                    },
                    .string => |s| s.bytes(),
                };
                const current = boundVars(vm) orelse continue;
                const entry = current.getPtr(key) orelse continue;
                if (kind == .php) {
                    if (std.mem.indexOfScalar(u8, name, '|') != null) {
                        try docref(vm, E_WARNING, "Failed to write session data. Data contains invalid key \"{s}\"", .{name});
                        return null;
                    }
                    try w.raw(name);
                    try w.raw("|");
                } else {
                    if (name.len > 127) continue;
                    try w.raw(&.{@intCast(name.len)});
                    try w.raw(name);
                }
                // an exception leaves the rest written as php writes it
                w.entry(entry.*) catch |err| {
                    if (err == error.OutOfMemory or vm.uncatchable_fatal) return err;
                };
            }
            return try Value.String.create(vm.allocator, w.buf.items);
        },
    }
}

// the serializer's decode: false when the data is malformed
fn decodeWith(vm: *VM, st: *State, data: []const u8) RuntimeError!bool {
    var ctx = vm.makeContext(null);
    switch (st.serializer orelse .php) {
        .php_serialize => {
            var r = serialize_mod.Reader{ .ctx = &ctx, .s = data };
            r.begin();
            defer r.deinit();
            const v = r.value() catch |err| {
                if (err == error.OutOfMemory or vm.exit_requested) return err;
                try trackInit(vm);
                return false;
            };
            if (v) |val| {
                if (val == .null) try trackInit(vm) else {
                    try vm.putRequestVar("$_SESSION", val);
                    st.vars_bound = true;
                }
                if (val == .string) val.string.release();
                return true;
            }
            try trackInit(vm);
            return data.len == 0;
        },
        .php, .php_binary => |kind| {
            const current = sessionVars(vm);
            const target = if (current) |cur| try vm.cloneArray(cur) else try vm.allocArray();
            try vm.putRequestVar("$_SESSION", .{ .array = target });
            return serialize_mod.decodeSessionVars(&ctx, data, target, kind == .php_binary);
        },
    }
}

// php_session_decode: malformed data destroys the session. the data is
// kept until the next decode or the end of the request: what the decode
// names from it (a class to autoload) may sit in a trace reported later
fn decode(vm: *VM, st: *State, data_in: []const u8) RuntimeError!bool {
    const kept = try Value.String.create(vm.allocator, data_in);
    if (st.decoded) |old| old.release();
    st.decoded = kept;
    const data = kept.bytes();
    const ok = decodeWith(vm, st, data) catch |err| {
        if (err == error.OutOfMemory) return err;
        // a fatal error is php's bailout: the decode is cancelled once the
        // error is reported (afterBailout), as zend_catch runs it
        if (vm.uncatchable_fatal) {
            st.cancel_after_bailout = true;
            return err;
        }
        try cancelDecode(vm);
        if (vm.exit_requested) return err;
        return false;
    };
    if (!ok) {
        if (vm.uncatchable_fatal) {
            st.cancel_after_bailout = true;
            return error.RuntimeError;
        }
        try cancelDecode(vm);
        return false;
    }
    return true;
}

// php_session_cancel_decode
fn cancelDecode(vm: *VM) RuntimeError!void {
    // the exception the decode left stays pending; what follows still runs
    const held = vm.takePending();
    defer if (held) |e| {
        if (vm.pending_exception == null) vm.pending_exception = e else vm.releaseValue(e);
    };
    _ = try destroy(vm, try get(vm));
    try trackInit(vm);
    try docref(vm, E_WARNING, "Failed to decode session object. Session has been destroyed", .{});
}

// ======================================================================
// the session's life
// ======================================================================

// php_session_destroy
fn destroy(vm: *VM, st: *State) RuntimeError!bool {
    if (st.status != .active) {
        try docref(vm, E_WARNING, "Trying to destroy uninitialized session", .{});
        return false;
    }
    var ok = true;
    if (st.id) |id| {
        const copy = try vm.allocator.dupe(u8, id);
        defer vm.allocator.free(copy);
        if (!try modDestroy(vm, st, st.mod.?, copy)) {
            ok = false;
            if (!pending(vm)) try docref(vm, E_WARNING, "Session object destruction failed", .{});
        }
    }
    try rshutdownGlobals(vm, st);
    rinitGlobals(st);
    return ok;
}

// php_session_gc
fn collectGarbage(vm: *VM, st: *State, immediate: bool) RuntimeError!i64 {
    var deleted: i64 = -1;
    if (st.mod_data != null or st.mod_user_implemented) {
        var collect = immediate;
        if (!collect and st.gc_probability > 0) {
            const divisor: u64 = @intCast(st.gc_divisor);
            collect = @as(i64, @intCast(platform.random.uintLessThan(u64, divisor))) < st.gc_probability;
        }
        if (collect) deleted = try modGc(vm, st, st.mod.?, st.gc_maxlifetime);
    }
    return deleted;
}

// php_session_initialize
fn initialize(vm: *VM, st: *State) RuntimeError!bool {
    st.status = .active;
    const mod = st.mod orelse {
        st.status = .disabled;
        try docref(vm, E_WARNING, "No storage module chosen - failed to initialize session", .{});
        return false;
    };
    const save_path = try vm.allocator.dupe(u8, str(&st.save_path));
    defer vm.allocator.free(save_path);
    if (!try modOpen(vm, st, mod, save_path, str(&st.session_name))) {
        _ = try abort(vm, st);
        if (!pending(vm)) try docref(vm, E_WARNING, "Failed to initialize storage module: {s} (path: {s})", .{ mod.name(), save_path });
        return false;
    }
    if (st.id == null or st.id.?.len == 0 or st.id.?[0] == 0) {
        takeId(vm, st, try modCreateSid(vm, st, mod));
        if (st.id == null) {
            _ = try abort(vm, st);
            if (!pending(vm)) try throwError(vm, "Error", "Failed to create session ID: {s} (path: {s})", .{ mod.name(), save_path });
            return false;
        }
        if (st.use_cookies) st.send_cookie = true;
    } else if (st.use_strict_mode and !try modValidateSid(vm, st, mod, st.id.?)) {
        takeId(vm, st, null);
        takeId(vm, st, try modCreateSid(vm, st, mod));
        if (st.id == null) {
            _ = try abort(vm, st);
            if (!pending(vm)) try throwError(vm, "Error", "Failed to create session ID: {s} (path: {s})", .{ mod.name(), save_path });
            return false;
        }
        if (st.use_cookies) st.send_cookie = true;
    }
    if (!try resetId(vm, st)) {
        _ = try abort(vm, st);
        return false;
    }
    try trackInit(vm);
    const id = try vm.allocator.dupe(u8, st.id.?);
    defer vm.allocator.free(id);
    const val = try modRead(vm, st, mod, id) orelse {
        _ = try abort(vm, st);
        if (!pending(vm)) try docref(vm, E_WARNING, "Failed to read session data: {s} (path: {s})", .{ mod.name(), save_path });
        return false;
    };
    defer vm.allocator.free(val);
    // gc after the read
    _ = try collectGarbage(vm, st, false);
    if (st.session_vars) |v| vm.allocator.free(v);
    st.session_vars = null;
    if (st.lazy_write) st.session_vars = try vm.allocator.dupe(u8, val);
    _ = try decode(vm, st, val);
    cleanupFilename(vm, st);
    if (vm.frame_count > 0) {
        const at = vm.currentSourcePosition();
        st.started_file = try vm.allocator.dupe(u8, at.file);
        st.started_line = at.line;
    }
    return true;
}

// php_session_save_current_state
fn saveCurrentState(vm: *VM, st: *State, write: bool) RuntimeError!void {
    const mod = st.mod.?;
    if (write) if (boundVars(vm) != null) {
        var ok = true;
        var handler: Handler = .write;
        if (st.mod_data != null or st.mod_user_implemented) {
            const val = try encode(vm, st) orelse {
                _ = try modClose(vm, st, mod);
                return;
            };
            defer val.release();
            const id = try vm.allocator.dupe(u8, st.id orelse "");
            defer vm.allocator.free(id);
            if (st.lazy_write and st.session_vars != null and std.mem.eql(u8, val.bytes(), st.session_vars.?)) {
                ok = try modUpdateTimestamp(vm, st, mod, id, val.bytes());
                if (st.user[@intFromEnum(Handler.update_timestamp)] != .undef) handler = .update_timestamp;
            } else {
                ok = try modWrite(vm, st, mod, id, val.bytes());
            }
        } else ok = false;
        if (!ok and !pending(vm)) {
            const save_path = str(&st.save_path);
            if (!st.mod_user_implemented) {
                try docref(vm, E_WARNING, "Failed to write session data ({s}). Please verify that the current setting of session.save_path is correct ({s})", .{ mod.name(), save_path });
            } else {
                var name: std.ArrayListUnmanaged(u8) = .empty;
                defer name.deinit(vm.allocator);
                try writeCallableName(vm, st.user[@intFromEnum(handler)], &name);
                try docref(vm, E_WARNING, "Failed to write session data using user defined save handler. (session.save_path: {s}, handler: {s})", .{ save_path, name.items });
            }
        }
    };
    if (st.mod_data != null or st.mod_user_implemented) _ = try modClose(vm, st, mod);
}

// zend_get_callable_name, a closure named as php 8.4 names it
fn writeCallableName(vm: *VM, callable: Value, buf: *std.ArrayListUnmanaged(u8)) !void {
    if (callable == .object) if (callable.object.closureName()) |n| {
        if (vm.functions.get(n)) |f| if (f.display_name.len > 0) return buf.appendSlice(vm.allocator, f.display_name);
    };
    return callables.writeName(callable, buf, vm.allocator);
}

// php_session_flush
fn flush(vm: *VM, st: *State, write: bool) RuntimeError!bool {
    if (st.status != .active) return false;
    try saveCurrentState(vm, st, write);
    st.status = .none;
    return true;
}

// php_session_abort
fn abort(vm: *VM, st: *State) RuntimeError!bool {
    if (st.status != .active) return false;
    if (st.mod_data != null or st.mod_user_implemented) _ = try modClose(vm, st, st.mod.?);
    st.status = .none;
    return true;
}

// should_invalidate_session_for_external_referer
fn refererInvalidates(vm: *VM, st: *State) bool {
    if (st.id == null or st.extern_referer_chk.items.len == 0) return false;
    const server = vm.request_vars.get("$_SERVER") orelse return false;
    if (server != .array) return false;
    const referer = server.array.get(.{ .string = Value.String.borrowed("HTTP_REFERER") });
    if (referer != .string or referer.string.len == 0) return false;
    return std.mem.indexOf(u8, referer.string.bytes(), str(&st.extern_referer_chk)) == null;
}

// proposed_session_id_to_session_id
fn proposeId(vm: *VM, st: *State, proposed: Value) !void {
    if (proposed == .string) {
        try setId(vm, st, proposed.string.bytes());
        st.send_cookie = false;
    } else {
        try setId(vm, st, null);
        st.send_cookie = true;
    }
}

fn globalArrayEntry(vm: *VM, global: []const u8, name: []const u8) ?Value {
    const v = vm.request_vars.get(global) orelse return null;
    if (v != .array) return null;
    const entry = v.array.getPtr(.{ .string = Value.String.borrowed(name) }) orelse return null;
    return if (entry.ref) |cell| cell.* else entry.value;
}

// php_session_start
fn start(vm: *VM, st: *State) RuntimeError!bool {
    switch (st.status) {
        .active => {
            try alreadyStartedError(vm, st, E_NOTICE, "Ignoring session_start() because a session has already been started");
            return false;
        },
        .disabled => {
            const handler_name = iniCurrent(vm, "session.save_handler");
            if (st.mod == null) {
                st.mod = findModule(handler_name);
                if (st.mod == null) {
                    try docref(vm, E_WARNING, "Cannot find session save handler \"{s}\" - session startup failed", .{handler_name});
                    return false;
                }
            }
            const ser_name = iniCurrent(vm, "session.serialize_handler");
            if (st.serializer == null) {
                st.serializer = findSerializer(ser_name);
                if (st.serializer == null) {
                    try docref(vm, E_WARNING, "Cannot find session serialization handler \"{s}\" - session startup failed", .{ser_name});
                    return false;
                }
            }
            st.status = .none;
            st.define_sid = !st.use_only_cookies;
            st.send_cookie = st.use_cookies or st.use_only_cookies;
        },
        .none => {
            st.define_sid = !st.use_only_cookies;
            st.send_cookie = st.use_cookies or st.use_only_cookies;
        },
    }
    if (st.id == null) {
        // the cookie first, then (without use_only_cookies) GET and POST
        if (st.use_cookies) if (globalArrayEntry(vm, "$_COOKIE", str(&st.session_name))) |proposed| {
            try proposeId(vm, st, proposed);
            st.send_cookie = false;
            st.define_sid = false;
        };
        if (!st.use_only_cookies) {
            if (st.id == null) if (globalArrayEntry(vm, "$_GET", str(&st.session_name))) |proposed| try proposeId(vm, st, proposed);
            if (st.id == null) if (globalArrayEntry(vm, "$_POST", str(&st.session_name))) |proposed| try proposeId(vm, st, proposed);
            if (refererInvalidates(vm, st)) try setId(vm, st, null);
        }
    }
    // an id with characters that are dangerous in html is dropped (php
    // reads it as a C string, up to a NUL)
    if (st.id) |id| {
        const c_id = if (std.mem.indexOfScalar(u8, id, 0)) |nul| id[0..nul] else id;
        if (std.mem.indexOfAny(u8, c_id, "\r\n\t <>'\"\\") != null) try setId(vm, st, null);
    }
    const ok = try initialize(vm, st) and try cacheLimiter(vm, st) != -2;
    if (!ok) {
        if (vm.session) |s| {
            s.status = .none;
            try setId(vm, s, null);
        }
        return false;
    }
    return true;
}

// php_session_reset_id: the cookie, the SID constant and the transparent
// session id for the current id
fn resetId(vm: *VM, st: *State) RuntimeError!bool {
    const id = st.id orelse {
        try docref(vm, E_WARNING, "Cannot set session ID - session ID is not initialized", .{});
        return false;
    };
    if (st.use_cookies and st.send_cookie) {
        if (!try sendCookie(vm, st)) return false;
        st.send_cookie = false;
    }
    // SID, which php never deletes once registered
    {
        var text: std.ArrayListUnmanaged(u8) = .empty;
        defer text.deinit(vm.allocator);
        if (st.define_sid) try text.print(vm.allocator, "{s}={s}", .{ str(&st.session_name), id });
        const sid = try Value.String.create(vm.allocator, text.items);
        if (vm.php_constants.getPtr("SID")) |slot| {
            const old = slot.*;
            slot.* = .{ .string = sid };
            vm.releaseValue(old);
        } else {
            try vm.php_constants.put(vm.allocator, "SID", .{ .string = sid });
            st.sid_deprecated = true;
        }
    }
    if (st.use_trans_sid and !st.use_only_cookies) {
        var apply = true;
        if (st.use_cookies and globalArrayEntry(vm, "$_COOKIE", str(&st.session_name)) != null) apply = false;
        if (apply) {
            const scanner = @import("url_scanner.zig");
            var ctx = vm.makeContext(null);
            try scanner.resetVar(&ctx, .session, str(&st.session_name));
            try scanner.addVar(&ctx, .session, str(&st.session_name), id, true);
        }
    }
    return true;
}

// whether SID is the session's own constant, which php marks deprecated
pub fn sidDeprecated(vm: *VM) bool {
    const st = vm.session orelse return false;
    return st.sid_deprecated;
}

// sapi_header_op's checks for a header an extension adds, then the header
// (the cli keeps none)
fn addHeader(vm: *VM, line: []const u8, replace: bool) RuntimeError!bool {
    for (line) |ch| {
        if (ch == '\n' or ch == '\r') {
            try plainError(vm, E_WARNING, "Header may not contain more than a single header, new line detected");
            return false;
        }
        if (ch == 0) {
            try plainError(vm, E_WARNING, "Header may not contain NUL bytes");
            return false;
        }
    }
    if (vm.serve_mode) try @import("http.zig").addSapiHeader(vm, line, replace);
    return true;
}

// SAPI_HEADER_DELETE_PREFIX for the session's cookie
fn removeCookie(vm: *VM, st: *State) void {
    const arr = vm.response_headers orelse return;
    var prefix_buf: [512]u8 = undefined;
    const prefix = std.fmt.bufPrint(&prefix_buf, "Set-Cookie: {s}=", .{str(&st.session_name)}) catch return;
    var removed = false;
    var i: usize = 0;
    while (i < arr.entries.items.len) {
        const entry = arr.entries.items[i];
        if (entry.value == .string) {
            const hdr = entry.value.string.bytes();
            if (hdr.len >= prefix.len and std.ascii.eqlIgnoreCase(hdr[0..prefix.len], prefix)) {
                vm.arrayRemoveOwned(arr, entry.key);
                removed = true;
                continue;
            }
        }
        i += 1;
    }
    if (removed) arr.rebuildStringIndexAssumeCapacity();
}

fn appendUrlEncoded(buf: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, s: []const u8) !void {
    const hex = "0123456789ABCDEF";
    for (s) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch == '.') {
            try buf.append(a, ch);
        } else if (ch == ' ') {
            try buf.append(a, '+');
        } else {
            try buf.appendSlice(a, &.{ '%', hex[ch >> 4], hex[ch & 15] });
        }
    }
}

// php_session_send_cookie
fn sendCookie(vm: *VM, st: *State) RuntimeError!bool {
    if (try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session cookie cannot be sent after headers have already been sent");
        return false;
    }
    if (st.cookie_partitioned and !st.cookie_secure) {
        try docref(vm, E_WARNING, "Partitioned session cookie cannot be used without also configuring it as secure", .{});
        return false;
    }
    const a = vm.allocator;
    var cookie: std.ArrayListUnmanaged(u8) = .empty;
    defer cookie.deinit(a);
    try cookie.print(a, "Set-Cookie: {s}=", .{str(&st.session_name)});
    try appendUrlEncoded(&cookie, a, st.id.?);
    if (st.cookie_lifetime > 0) {
        const t = platform.timestamp() +| st.cookie_lifetime;
        if (t > 0) {
            const date = try vm.callByName("gmdate", &.{ .{ .string = Value.String.borrowed("D, d M Y H:i:s \\G\\M\\T") }, .{ .int = t } });
            try cookie.appendSlice(a, "; expires=");
            if (date == .string) try cookie.appendSlice(a, date.string.bytes());
            try cookie.print(a, "; Max-Age={d}", .{st.cookie_lifetime});
        }
    }
    if (st.cookie_path.items.len > 0) try cookie.print(a, "; path={s}", .{str(&st.cookie_path)});
    if (st.cookie_domain.items.len > 0) try cookie.print(a, "; domain={s}", .{str(&st.cookie_domain)});
    if (st.cookie_secure) try cookie.appendSlice(a, "; secure");
    if (st.cookie_partitioned) try cookie.appendSlice(a, "; Partitioned");
    if (st.cookie_httponly) try cookie.appendSlice(a, "; HttpOnly");
    if (st.cookie_samesite.items.len > 0) try cookie.print(a, "; SameSite={s}", .{str(&st.cookie_samesite)});
    removeCookie(vm, st);
    return addHeader(vm, cookie.items, false);
}

const month_names = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
const week_days = [_][]const u8{ "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };

// strcpy_gmt
fn gmtText(buf: []u8, when: i64) []const u8 {
    const es = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(when, 0)) };
    const day = es.getEpochDay();
    const yd = day.calculateYearDay();
    const md = yd.calculateMonthDay();
    const ds = es.getDaySeconds();
    const wday: usize = @intCast(@mod(@as(i64, @intCast(day.day)) + 4, 7));
    return std.fmt.bufPrint(buf, "{s}, {d:0>2} {s} {d} {d:0>2}:{d:0>2}:{d:0>2} GMT", .{
        week_days[wday],             md.day_index + 1, month_names[@intFromEnum(md.month) - 1], yd.year,
        ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute(),
    }) catch "";
}

fn lastModified(vm: *VM) RuntimeError!void {
    const server = vm.request_vars.get("$_SERVER") orelse return;
    if (server != .array) return;
    const path = server.array.get(.{ .string = Value.String.borrowed("SCRIPT_FILENAME") });
    if (path != .string) return;
    const st = platform.statPath(path.string.bytes()) catch return;
    const mtime: i64 = @intCast(@divFloor(st.mtime.nanoseconds, std.time.ns_per_s));
    var buf: [128]u8 = undefined;
    var line: [160]u8 = undefined;
    _ = try addHeader(vm, std.fmt.bufPrint(&line, "Last-Modified: {s}", .{gmtText(&buf, mtime)}) catch return, true);
}

// php_session_cache_limiter: 0 when sent or not wanted, -1 for an unknown
// limiter, -2 when the headers are already out
fn cacheLimiter(vm: *VM, st: *State) RuntimeError!i32 {
    const limiter = str(&st.cache_limiter);
    if (limiter.len == 0) return 0;
    if (st.status != .active) return -1;
    if (try headersSent(vm)) {
        _ = try abort(vm, st);
        try headersSentError(vm, E_WARNING, "Session cache limiter cannot be sent after headers have already been sent");
        return -2;
    }
    var line: [128]u8 = undefined;
    if (std.ascii.eqlIgnoreCase(limiter, "public")) {
        var buf: [64]u8 = undefined;
        _ = try addHeader(vm, std.fmt.bufPrint(&line, "Expires: {s}", .{gmtText(&buf, platform.timestamp() + st.cache_expire * 60)}) catch "", true);
        _ = try addHeader(vm, std.fmt.bufPrint(&line, "Cache-Control: public, max-age={d}", .{st.cache_expire *% 60}) catch "", true);
        try lastModified(vm);
    } else if (std.ascii.eqlIgnoreCase(limiter, "private") or std.ascii.eqlIgnoreCase(limiter, "private_no_expire")) {
        if (std.ascii.eqlIgnoreCase(limiter, "private")) _ = try addHeader(vm, "Expires: Thu, 19 Nov 1981 08:52:00 GMT", true);
        _ = try addHeader(vm, std.fmt.bufPrint(&line, "Cache-Control: private, max-age={d}", .{st.cache_expire *% 60}) catch "", true);
        try lastModified(vm);
    } else if (std.ascii.eqlIgnoreCase(limiter, "nocache")) {
        _ = try addHeader(vm, "Expires: Thu, 19 Nov 1981 08:52:00 GMT", true);
        _ = try addHeader(vm, "Cache-Control: no-store, no-cache, must-revalidate", true);
        _ = try addHeader(vm, "Pragma: no-cache", true);
    } else return -1;
    return 0;
}

// php_session_reset
fn resetSession(vm: *VM, st: *State) RuntimeError!bool {
    return st.status == .active and try initialize(vm, st);
}

// ======================================================================
// request startup and shutdown
// ======================================================================

// RINIT: auto_start starts the session before the script runs
pub fn requestStartup(vm: *VM) RuntimeError!void {
    const st = try get(vm);
    if (!st.auto_start or st.status == .disabled) return;
    st.phase = .request_startup;
    defer if (vm.session) |s| {
        s.phase = .running;
    };
    _ = start(vm, st) catch |err| {
        if (err == error.OutOfMemory) return err;
    };
}

// php_session_decode's zend_catch after a fatal error stopped the script
// in the middle of a decode: the session is destroyed, with php's warning
// naming no function
pub fn afterBailout(vm: *VM) void {
    const st = vm.session orelse return;
    if (!st.cancel_after_bailout) return;
    st.cancel_after_bailout = false;
    const fatal = vm.uncatchable_fatal;
    const held = vm.takePending();
    vm.uncatchable_fatal = false;
    cancelDecode(vm) catch {};
    if (vm.pending_exception != null) vm.discardPending();
    vm.pending_exception = held;
    vm.uncatchable_fatal = fatal;
}

// RSHUTDOWN, first half: an active session is written. an exception or
// exit() escaping a save handler here is php's bailout: the error is left
// pending for the caller to report as uncaught, and the session stays
// as the handler left it
pub fn flushAtShutdown(vm: *VM) RuntimeError!void {
    const st = vm.session orelse return;
    if (st.phase == .request_shutdown) return;
    st.phase = .request_shutdown;
    st.handler_exited = false;
    // the engine calls the handlers here, with no frame of the script's
    var engine = vm.engineCall();
    vm.native_call = &engine;
    defer vm.native_call = engine.outer;
    const outer_finished = vm.finished_frames;
    vm.finished_frames = vm.frame_count;
    defer vm.finished_frames = outer_finished;
    if (st.status == .active) {
        _ = flush(vm, st, true) catch |err| {
            if (err == error.OutOfMemory) return err;
            if (vm.pending_exception != null) return error.RuntimeError;
        };
    }
}

// RSHUTDOWN, second half: the session's module closed, the user handlers
// released, and the settings changed this request taken back
pub fn requestShutdown(vm: *VM) void {
    const st = vm.session orelse return;
    if (st.phase != .request_shutdown) {
        flushAtShutdown(vm) catch {};
        if (vm.pending_exception != null) vm.discardPending();
    }
    var engine = vm.engineCall();
    vm.native_call = &engine;
    defer vm.native_call = engine.outer;
    const outer_finished = vm.finished_frames;
    vm.finished_frames = vm.frame_count;
    defer vm.finished_frames = outer_finished;
    rshutdownGlobals(vm, st) catch {};
    for (&st.user) |*h| {
        if (h.* != .undef) vm.releaseValue(h.*);
        h.* = .undef;
    }
    deactivateIni(vm, st) catch {};
    // nothing can take an exception thrown here
    if (vm.pending_exception != null) vm.discardPending();
    st.handler_exited = false;
    st.phase = .running;
}

// ======================================================================
// the functions
// ======================================================================

fn boolResult(b: bool) NativeResult {
    return NativeResult.scalar(.{ .bool = b });
}

// RETURN_THROWS when a handler threw or exited
fn finish(vm: *VM, result: NativeResult) RuntimeError!NativeResult {
    if (pending(vm)) {
        if (vm.session) |st| st.handler_exited = false;
        if (result.value == .string and result.value.string.owner != null) result.value.string.release();
        return error.RuntimeError;
    }
    return result;
}

// php_can_change_session_setting
fn canChange(vm: *VM, st: *State, comptime setting: []const u8, check_cookies: bool) RuntimeError!bool {
    if (st.status == .active) {
        try alreadyStartedError(vm, st, E_WARNING, "Session " ++ setting ++ " cannot be changed when a session is active");
        return false;
    }
    if (try headersSent(vm) and (!check_cookies or st.use_cookies)) {
        try headersSentError(vm, E_WARNING, "Session " ++ setting ++ " cannot be changed after headers have already been sent");
        return false;
    }
    return true;
}

fn optPath(p: Args, index: usize, name: []const u8) RuntimeError!?[]const u8 {
    const s = try p.strOrNull(index, name) orelse return null;
    if (hasNul(s)) return p.valueError(index, name, "must not contain any null bytes");
    return s;
}

fn native_session_set_cookie_params(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const a = ctx.allocator;
    const st = try enter(vm);
    const p = Args.init(ctx, "session_set_cookie_params", args);
    var options: ?*PhpArray = null;
    var lifetime_long: i64 = 0;
    if (args[0] == .array) options = args[0].array else lifetime_long = try p.longAs(0, "lifetime_or_options", "array|int");
    var path = try p.strOrNull(1, "path");
    var domain = try p.strOrNull(2, "domain");
    const secure_arg: ?bool = if (args.len > 3 and args[3] != .null) try p.boolean(3, "secure", false) else null;
    const httponly_arg: ?bool = if (args.len > 4 and args[4] != .null) try p.boolean(4, "httponly", false) else null;
    if (!st.use_cookies) {
        try docref(vm, E_WARNING, "Session cookies cannot be used when session.use_cookies is disabled", .{});
        return boolResult(false);
    }
    if (st.status == .active) {
        try alreadyStartedError(vm, st, E_WARNING, "Session cookie parameters cannot be changed when a session is active");
        return boolResult(false);
    }
    if (try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session cookie parameters cannot be changed after headers have already been sent");
        return boolResult(false);
    }
    var owned: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (owned.items) |s| a.free(s);
        owned.deinit(a);
    }
    var lifetime: ?[]const u8 = null;
    var samesite: ?[]const u8 = null;
    var secure = secure_arg;
    var httponly = httponly_arg;
    var partitioned: ?bool = null;
    if (options) |opts| {
        if (path != null) return p.valueError(1, "path", "must be null when argument #1 ($lifetime_or_options) is an array");
        if (domain != null) return p.valueError(2, "domain", "must be null when argument #1 ($lifetime_or_options) is an array");
        if (secure != null) return p.valueError(3, "secure", "must be null when argument #1 ($lifetime_or_options) is an array");
        if (httponly != null) return p.valueError(4, "httponly", "must be null when argument #1 ($lifetime_or_options) is an array");
        var found: usize = 0;
        for (opts.entries.items) |entry| {
            const key = switch (entry.key) {
                .int => {
                    try docref(vm, E_WARNING, "Argument #1 ($lifetime_or_options) cannot contain numeric keys", .{});
                    continue;
                },
                .string => |s| s.bytes(),
            };
            const v = if (entry.ref) |cell| cell.* else entry.value;
            const as_string = struct {
                fn f(c: *NativeContext, list: *std.ArrayListUnmanaged([]u8), val: Value) RuntimeError![]const u8 {
                    var buf: std.ArrayListUnmanaged(u8) = .empty;
                    errdefer buf.deinit(c.allocator);
                    if (val == .array) {
                        try c.vm.emitWarning("Array to string conversion");
                        try buf.appendSlice(c.allocator, "Array");
                    } else if (val == .object) {
                        const text = try c.vm.objectToString(val.object);
                        try buf.appendSlice(c.allocator, text);
                    } else try val.format(&buf, c.allocator);
                    const s = try buf.toOwnedSlice(c.allocator);
                    try list.append(c.allocator, s);
                    return s;
                }
            }.f;
            if (std.ascii.eqlIgnoreCase(key, "lifetime")) {
                lifetime = try as_string(ctx, &owned, v);
                found += 1;
            } else if (std.ascii.eqlIgnoreCase(key, "path")) {
                path = try as_string(ctx, &owned, v);
                found += 1;
            } else if (std.ascii.eqlIgnoreCase(key, "domain")) {
                domain = try as_string(ctx, &owned, v);
                found += 1;
            } else if (std.ascii.eqlIgnoreCase(key, "secure")) {
                secure = v.isTruthy();
                found += 1;
            } else if (std.ascii.eqlIgnoreCase(key, "partitioned")) {
                partitioned = v.isTruthy();
                found += 1;
            } else if (std.ascii.eqlIgnoreCase(key, "httponly")) {
                httponly = v.isTruthy();
                found += 1;
            } else if (std.ascii.eqlIgnoreCase(key, "samesite")) {
                samesite = try as_string(ctx, &owned, v);
                found += 1;
            } else {
                try docref(vm, E_WARNING, "Argument #1 ($lifetime_or_options) contains an unrecognized key \"{s}\"", .{key});
            }
            if (pending(vm)) return error.RuntimeError;
        }
        if (found == 0) return p.valueError(0, "lifetime_or_options", "must contain at least 1 valid key");
    } else {
        const s = try std.fmt.allocPrint(a, "{d}", .{lifetime_long});
        try owned.append(a, s);
        lifetime = s;
    }
    if (lifetime) |v| if (!try iniAlter(vm, "session.cookie_lifetime", v)) return finish(vm, boolResult(false));
    if (path) |v| if (!try iniAlter(vm, "session.cookie_path", v)) return finish(vm, boolResult(false));
    if (domain) |v| if (!try iniAlter(vm, "session.cookie_domain", v)) return finish(vm, boolResult(false));
    if (secure) |v| if (!try iniAlter(vm, "session.cookie_secure", if (v) "1" else "0")) return finish(vm, boolResult(false));
    if (partitioned) |v| if (!try iniAlter(vm, "session.cookie_partitioned", if (v) "1" else "0")) return finish(vm, boolResult(false));
    if (httponly) |v| if (!try iniAlter(vm, "session.cookie_httponly", if (v) "1" else "0")) return finish(vm, boolResult(false));
    if (samesite) |v| if (!try iniAlter(vm, "session.cookie_samesite", v)) return finish(vm, boolResult(false));
    return finish(vm, boolResult(true));
}

fn native_session_get_cookie_params(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const st = try enter(ctx.vm);
    const arr = try ctx.createArray();
    const a = ctx.allocator;
    try arr.set(a, .{ .string = Value.String.borrowed("lifetime") }, .{ .int = st.cookie_lifetime });
    inline for (.{ .{ "path", "cookie_path" }, .{ "domain", "cookie_domain" } }) |f| {
        const s = try Value.String.create(a, str(&@field(st, f[1])));
        defer s.release();
        try arr.set(a, .{ .string = Value.String.borrowed(f[0]) }, .{ .string = s });
    }
    try arr.set(a, .{ .string = Value.String.borrowed("secure") }, .{ .bool = st.cookie_secure });
    try arr.set(a, .{ .string = Value.String.borrowed("partitioned") }, .{ .bool = st.cookie_partitioned });
    try arr.set(a, .{ .string = Value.String.borrowed("httponly") }, .{ .bool = st.cookie_httponly });
    const samesite = try Value.String.create(a, str(&st.cookie_samesite));
    defer samesite.release();
    try arr.set(a, .{ .string = Value.String.borrowed("samesite") }, .{ .string = samesite });
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_session_name(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_name", args);
    const name = try optPath(p, 0, "name");
    const st = try enter(vm);
    if (name != null and !try canChange(vm, st, "name", false)) return boolResult(false);
    const result = try NativeResult.copyString(ctx.allocator, str(&st.session_name));
    if (name) |n| _ = iniAlter(vm, "session.name", n) catch |err| {
        result.value.string.release();
        return err;
    };
    return finish(vm, result);
}

fn native_session_module_name(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_module_name", args);
    const name = try optPath(p, 0, "module");
    const st = try enter(vm);
    if (name != null and !try canChange(vm, st, "save handler module", false)) return boolResult(false);
    const current: []const u8 = if (st.mod) |m| m.name() else "";
    if (name) |n| {
        if (std.ascii.eqlIgnoreCase(n, "user")) return p.valueError(0, "module", "must not be \"user\"");
        if (findModule(n) == null) {
            try docref(vm, E_WARNING, "Session handler module \"{s}\" cannot be found", .{n});
            return boolResult(false);
        }
        const result = try NativeResult.copyString(ctx.allocator, current);
        if (st.mod_data != null or st.mod_user_implemented) _ = try modClose(vm, st, st.mod.?);
        st.mod_data = null;
        _ = try iniAlter(vm, "session.save_handler", n);
        return finish(vm, result);
    }
    return NativeResult.copyString(ctx.allocator, current);
}

// can_session_handler_be_changed
fn handlerCanChange(vm: *VM, st: *State) RuntimeError!bool {
    if (st.status == .active) {
        try alreadyStartedError(vm, st, E_WARNING, "Session save handler cannot be changed when a session is active");
        return false;
    }
    if (try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session save handler cannot be changed after headers have already been sent");
        return false;
    }
    return true;
}

// set_user_save_handler_ini
fn setUserSaveHandlerIni(vm: *VM, st: *State) RuntimeError!void {
    st.set_handler = true;
    defer if (vm.session) |s| {
        s.set_handler = false;
    };
    _ = try iniAlter(vm, "session.save_handler", "user");
}

fn setHandler(vm: *VM, st: *State, which: Handler, v: Value) void {
    const slot = &st.user[@intFromEnum(which)];
    VM.retainValue(v);
    if (slot.* != .undef) vm.releaseValue(slot.*);
    slot.* = v;
}

fn clearHandler(vm: *VM, st: *State, which: Handler) void {
    const slot = &st.user[@intFromEnum(which)];
    if (slot.* != .undef) vm.releaseValue(slot.*);
    slot.* = .undef;
}

// [$obj, 'method'], as php's SESSION_SET_USER_HANDLER_OO builds it
fn methodCallable(vm: *VM, obj: *PhpObject, method: []const u8) RuntimeError!Value {
    const arr = try vm.allocArray();
    try arr.append(vm.allocator, .{ .object = obj });
    const name = try Value.String.create(vm.allocator, method);
    defer name.release();
    try arr.append(vm.allocator, .{ .string = name });
    return .{ .array = arr };
}

const shutdown_name = "session_shutdown";

fn removeShutdown(vm: *VM) void {
    var i: usize = 0;
    while (i < vm.shutdown_callbacks.items.len) : (i += 1) {
        const cb = vm.shutdown_callbacks.items[i];
        if (!cb.session) continue;
        vm.releaseValue(cb.callable);
        vm.allocator.free(cb.args);
        _ = vm.shutdown_callbacks.orderedRemove(i);
        return;
    }
}

// register_user_shutdown_function("session_shutdown", ...): replaces the
// one registered before, in its place
fn registerShutdown(vm: *VM) RuntimeError!void {
    const callable = try strValue(vm, "session_register_shutdown");
    for (vm.shutdown_callbacks.items) |*cb| {
        if (!cb.session) continue;
        vm.releaseValue(cb.callable);
        cb.callable = callable;
        return;
    }
    try vm.shutdown_callbacks.append(vm.allocator, .{ .callable = callable, .args = try vm.allocator.alloc(Value, 0), .session = true });
}

fn native_session_set_save_handler(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const st = try enter(vm);
    if (args.len <= 2) {
        const p = Args.init(ctx, "session_set_save_handler", args);
        const obj = if (args.len > 0 and args[0] == .object and vm.isInstanceOf(args[0].object.class_name, "SessionHandlerInterface")) args[0].object else {
            try throwError(vm, "TypeError", "session_set_save_handler(): Argument #1 ($open) must be of type SessionHandlerInterface, {s} given", .{if (args.len > 0) args[0].valueName() else "null"});
            return error.RuntimeError;
        };
        const register_shutdown = if (args.len > 1) try p.boolean(1, "close", true) else true;
        if (!try handlerCanChange(vm, st)) return boolResult(false);
        inline for (.{ .{ Handler.open, "open" }, .{ Handler.close, "close" }, .{ Handler.read, "read" }, .{ Handler.write, "write" }, .{ Handler.destroy, "destroy" }, .{ Handler.gc, "gc" } }) |h| {
            const c = try methodCallable(vm, obj, h[1]);
            setHandler(vm, st, h[0], c);
        }
        const class = obj.class_name;
        clearHandler(vm, st, .create_sid);
        if (vm.isInstanceOf(class, "SessionIdInterface") or vm.hasMethod(class, "create_sid")) {
            setHandler(vm, st, .create_sid, try methodCallable(vm, obj, "create_sid"));
        } else {
            try docref(vm, E_DEPRECATED, "Providing an object to argument #1 ($sessionhandler) which does not have the create_sid() method defined is deprecated", .{});
        }
        clearHandler(vm, st, .validate_sid);
        clearHandler(vm, st, .update_timestamp);
        if (vm.isInstanceOf(class, "SessionUpdateTimestampHandlerInterface")) {
            setHandler(vm, st, .validate_sid, try methodCallable(vm, obj, "validateid"));
            setHandler(vm, st, .update_timestamp, try methodCallable(vm, obj, "updateTimestamp"));
        } else {
            if (vm.hasMethod(class, "validateid")) {
                setHandler(vm, st, .validate_sid, try methodCallable(vm, obj, "validateid"));
            } else {
                try docref(vm, E_DEPRECATED, "Providing an object to argument #1 ($sessionhandler) which does not have the validateId() method defined is deprecated", .{});
            }
            if (vm.hasMethod(class, "updatetimestamp")) setHandler(vm, st, .update_timestamp, try methodCallable(vm, obj, "updateTimestamp"));
        }
        st.mod_user_uses_object_methods_as_handlers = true;
        if (register_shutdown) try registerShutdown(vm) else removeShutdown(vm);
        if (st.status != .active and st.mod != .user) try setUserSaveHandlerIni(vm, st);
        return finish(vm, boolResult(true));
    }
    try docref(vm, E_DEPRECATED, "Providing individual callbacks instead of an object implementing SessionHandlerInterface is deprecated", .{});
    if (pending(vm)) return error.RuntimeError;
    if (args.len < 6) {
        try throwError(vm, "ArgumentCountError", "session_set_save_handler() expects at least 6 arguments, {d} given", .{args.len});
        return error.RuntimeError;
    }
    if (args.len > 9) {
        try throwError(vm, "ArgumentCountError", "session_set_save_handler() expects at most 9 arguments, {d} given", .{args.len});
        return error.RuntimeError;
    }
    try vm.checkCallbackArgs("session_set_save_handler", "session_set_save_handler", 0x1ff, 0, args);
    if (!try handlerCanChange(vm, st)) return boolResult(false);
    removeShutdown(vm);
    if (st.mod != .user) try setUserSaveHandlerIni(vm, st);
    for ([_]Handler{ .open, .close, .read, .write, .destroy, .gc, .create_sid, .validate_sid, .update_timestamp }, 0..) |h, i| {
        if (i < args.len and (i < 6 or args[i] != .null)) setHandler(vm, st, h, args[i]);
    }
    st.mod_user_uses_object_methods_as_handlers = false;
    return finish(vm, boolResult(true));
}

fn native_session_save_path(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_save_path", args);
    const name = try optPath(p, 0, "path");
    const st = try enter(vm);
    if (name != null and !try canChange(vm, st, "save path", false)) return boolResult(false);
    const result = try NativeResult.copyString(ctx.allocator, str(&st.save_path));
    if (name) |n| _ = iniAlter(vm, "session.save_path", n) catch |err| {
        result.value.string.release();
        return err;
    };
    return finish(vm, result);
}

fn native_session_id(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_id", args);
    const name = try p.strOrNull(0, "id");
    const st = try enter(vm);
    if (name != null and !try canChange(vm, st, "ID", true)) return boolResult(false);
    const current: []const u8 = if (st.id) |id| (if (std.mem.indexOfScalar(u8, id, 0)) |nul| id[0..nul] else id) else "";
    const result = try NativeResult.copyString(ctx.allocator, current);
    if (name) |n| setId(vm, st, n) catch |err| {
        result.value.string.release();
        return err;
    };
    return result;
}

fn native_session_regenerate_id(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_regenerate_id", args);
    const del_ses = if (args.len > 0) try p.boolean(0, "delete_old_session", false) else false;
    const st = try enter(vm);
    if (st.status != .active) {
        try alreadyStartedError(vm, st, E_WARNING, "Session ID cannot be regenerated when there is no active session");
        return boolResult(false);
    }
    if (try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session ID cannot be regenerated after headers have already been sent");
        return boolResult(false);
    }
    const mod = st.mod.?;
    const save_path = try vm.allocator.dupe(u8, str(&st.save_path));
    defer vm.allocator.free(save_path);
    const old_id = try vm.allocator.dupe(u8, st.id orelse "");
    defer vm.allocator.free(old_id);
    if (del_ses) {
        if (!try modDestroy(vm, st, mod, old_id)) {
            _ = try modClose(vm, st, mod);
            st.status = .none;
            if (!pending(vm)) try docref(vm, E_WARNING, "Session object destruction failed. ID: {s} (path: {s})", .{ mod.name(), save_path });
            return finish(vm, boolResult(false));
        }
    } else {
        const data = try encode(vm, st) orelse {
            _ = try modClose(vm, st, mod);
            st.status = .none;
            return finish(vm, boolResult(false));
        };
        defer data.release();
        if (!try modWrite(vm, st, mod, old_id, data.bytes())) {
            _ = try modClose(vm, st, mod);
            st.status = .none;
            try docref(vm, E_WARNING, "Session write failed. ID: {s} (path: {s})", .{ mod.name(), save_path });
            return finish(vm, boolResult(false));
        }
    }
    _ = try modClose(vm, st, mod);
    if (st.status != .active) {
        try docref(vm, E_WARNING, "Session ID cannot be regenerated because the save handler closed the session", .{});
        return finish(vm, boolResult(false));
    }
    if (st.session_vars) |v| vm.allocator.free(v);
    st.session_vars = null;
    takeId(vm, st, null);
    if (!try modOpen(vm, st, mod, save_path, str(&st.session_name))) {
        st.status = .none;
        if (!pending(vm)) try throwError(vm, "Error", "Failed to open session: {s} (path: {s})", .{ mod.name(), save_path });
        return error.RuntimeError;
    }
    takeId(vm, st, try modCreateSid(vm, st, mod));
    if (st.id == null) {
        st.status = .none;
        if (!pending(vm)) try throwError(vm, "Error", "Failed to create new session ID: {s} (path: {s})", .{ mod.name(), save_path });
        return error.RuntimeError;
    }
    if (st.use_strict_mode) {
        if (!st.mod_user_implemented or st.user[@intFromEnum(Handler.validate_sid)] != .undef) {
            var limit: i32 = 3;
            while (limit > 0) {
                limit -= 1;
                if (!try modValidateSid(vm, st, mod, st.id.?)) break;
                takeId(vm, st, try modCreateSid(vm, st, mod));
                if (st.id == null) {
                    _ = try modClose(vm, st, mod);
                    st.status = .none;
                    if (!pending(vm)) try throwError(vm, "Error", "Failed to create session ID by collision: {s} (path: {s})", .{ mod.name(), save_path });
                    return error.RuntimeError;
                }
            }
        }
    }
    const new_id = try vm.allocator.dupe(u8, st.id.?);
    defer vm.allocator.free(new_id);
    const data = try modRead(vm, st, mod, new_id) orelse {
        _ = try modClose(vm, st, mod);
        st.status = .none;
        if (!pending(vm)) try throwError(vm, "Error", "Failed to create(read) session ID: {s} (path: {s})", .{ mod.name(), save_path });
        return error.RuntimeError;
    };
    vm.allocator.free(data);
    if (st.use_cookies) st.send_cookie = true;
    return finish(vm, boolResult(try resetId(vm, st)));
}

fn native_session_create_id(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_create_id", args);
    const prefix: []const u8 = if (args.len > 0) try p.path(0, "prefix") else "";
    const st = try enter(vm);
    if (prefix.len > 0) {
        if (prefix.len > max_sid_length) {
            try throwError(vm, "ValueError", "session_create_id(): Argument #1 ($prefix) cannot be longer than {d} characters", .{max_sid_length});
            return error.RuntimeError;
        }
        if (!validKey(prefix)) {
            try docref(vm, E_WARNING, "Prefix cannot contain special characters. Only the A-Z, a-z, 0-9, \"-\", and \",\" characters are allowed", .{});
            return boolResult(false);
        }
    }
    var new_id: ?[]u8 = null;
    if (!st.in_save_handler and st.status == .active) {
        const mod = st.mod.?;
        var limit: i32 = 3;
        while (limit > 0) {
            limit -= 1;
            new_id = try modCreateSid(vm, st, mod);
            const id = new_id orelse break;
            if (st.mod_user_implemented and st.user[@intFromEnum(Handler.validate_sid)] == .undef) break;
            if (try modValidateSid(vm, st, mod, id)) {
                vm.allocator.free(id);
                new_id = null;
                continue;
            }
            break;
        }
    } else {
        new_id = try createId(vm);
    }
    const id = new_id orelse {
        if (pending(vm)) return error.RuntimeError;
        try docref(vm, E_WARNING, "Failed to create new ID", .{});
        return boolResult(false);
    };
    defer vm.allocator.free(id);
    const out = try std.mem.concat(ctx.allocator, u8, &.{ prefix, id });
    return finish(vm, NativeResult.takeString(try Value.String.adopt(ctx.allocator, out)));
}

fn native_session_cache_limiter(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_cache_limiter", args);
    const limiter = try p.strOrNull(0, "value");
    const st = try enter(vm);
    if (limiter != null and st.status == .active) {
        try alreadyStartedError(vm, st, E_WARNING, "Session cache limiter cannot be changed when a session is active");
        return boolResult(false);
    }
    if (limiter != null and try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session cache limiter cannot be changed after headers have already been sent");
        return boolResult(false);
    }
    const result = try NativeResult.copyString(ctx.allocator, str(&st.cache_limiter));
    if (limiter) |l| _ = iniAlter(vm, "session.cache_limiter", l) catch |err| {
        result.value.string.release();
        return err;
    };
    return finish(vm, result);
}

fn native_session_cache_expire(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_cache_expire", args);
    const expires = try p.longOrNull(0, "value");
    const st = try enter(vm);
    if (expires != null and st.status == .active) {
        try alreadyStartedError(vm, st, E_WARNING, "Session cache expiration cannot be changed when a session is active");
        return NativeResult.scalar(.{ .int = st.cache_expire });
    }
    if (expires != null and try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session cache expiration cannot be changed after headers have already been sent");
        return boolResult(false);
    }
    const current = st.cache_expire;
    if (expires) |e| {
        var buf: [32]u8 = undefined;
        _ = try iniAlter(vm, "session.cache_expire", std.fmt.bufPrint(&buf, "{d}", .{e}) catch unreachable);
    }
    return finish(vm, NativeResult.scalar(.{ .int = current }));
}

fn native_session_encode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const st = try enter(vm);
    const enc = try encode(vm, st) orelse return finish(vm, boolResult(false));
    if (pending(vm)) {
        enc.release();
        return error.RuntimeError;
    }
    return NativeResult.takeString(enc);
}

fn native_session_decode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "session_decode", args);
    const data = try p.str(0, "data");
    const st = try enter(vm);
    if (st.status != .active) {
        try docref(vm, E_WARNING, "Session data cannot be decoded when there is no active session", .{});
        return boolResult(false);
    }
    const copy = try vm.allocator.dupe(u8, data);
    defer vm.allocator.free(copy);
    return finish(vm, boolResult(try decode(vm, st, copy)));
}

// php_session_start_set_ini
fn startSetIni(vm: *VM, name: []const u8, value: []const u8) RuntimeError!bool {
    const full = try std.fmt.allocPrint(vm.allocator, "session.{s}", .{name});
    defer vm.allocator.free(full);
    return iniAlter(vm, full, value);
}

fn native_session_start(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const st = try enter(vm);
    var read_and_close = false;
    if (st.status == .active) {
        try alreadyStartedError(vm, st, E_NOTICE, "Ignoring session_start() because a session is already active");
        return boolResult(true);
    }
    if (st.use_cookies and try headersSent(vm)) {
        try headersSentError(vm, E_WARNING, "Session cannot be started after headers have already been sent");
        return boolResult(false);
    }
    if (args.len > 0 and args[0] == .array) {
        const opts = args[0].array;
        for (opts.entries.items) |entry| {
            const key = switch (entry.key) {
                .int => {
                    try vm.setPendingException("ValueError", "session_start(): Argument #1 ($options) must be of type array with keys as string");
                    return error.RuntimeError;
                },
                .string => |s| s.bytes(),
            };
            const v = if (entry.ref) |cell| cell.* else entry.value;
            switch (v) {
                .string, .bool, .int => {
                    if (std.mem.eql(u8, key, "read_and_close")) {
                        var tmp: i64 = 0;
                        if (v != .string) {
                            tmp = Value.toInt(v);
                        } else {
                            switch (numericLong(v.string.bytes())) {
                                .long => |n| tmp = n,
                                else => {
                                    try throwError(vm, "TypeError", "session_start(): Option \"{s}\" value must be of type compatible with int, \"{s}\" given", .{ key, v.string.bytes() });
                                    return error.RuntimeError;
                                },
                            }
                        }
                        read_and_close = tmp > 0;
                    } else {
                        var buf: std.ArrayListUnmanaged(u8) = .empty;
                        defer buf.deinit(ctx.allocator);
                        try v.format(&buf, ctx.allocator);
                        if (!try startSetIni(vm, key, buf.items)) {
                            if (pending(vm)) return error.RuntimeError;
                            try docref(vm, E_WARNING, "Setting option \"{s}\" failed", .{key});
                        }
                    }
                },
                else => {
                    try throwError(vm, "TypeError", "session_start(): Option \"{s}\" must be of type string|int|bool, {s} given", .{ key, v.valueName() });
                    return error.RuntimeError;
                },
            }
        }
    }
    _ = try start(vm, st);
    const s = vm.session orelse return boolResult(false);
    if (s.status != .active) {
        try cleanVars(vm);
        return finish(vm, boolResult(false));
    }
    if (read_and_close) _ = try flush(vm, s, false);
    return finish(vm, boolResult(true));
}

fn native_session_destroy(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    return finish(vm, boolResult(try destroy(vm, try enter(vm))));
}

fn native_session_unset(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const st = try enter(vm);
    if (st.status != .active) return boolResult(false);
    try cleanVars(vm);
    return boolResult(true);
}

fn native_session_gc(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const st = try enter(vm);
    if (st.status != .active) {
        try docref(vm, E_WARNING, "Session cannot be garbage collected when there is no active session", .{});
        return boolResult(false);
    }
    const n = try collectGarbage(vm, st, true);
    if (n < 0) return finish(vm, boolResult(false));
    return finish(vm, NativeResult.scalar(.{ .int = n }));
}

fn native_session_write_close(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    return finish(vm, boolResult(try flush(vm, try enter(vm), true)));
}

fn native_session_abort(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    return finish(vm, boolResult(try abort(vm, try enter(vm))));
}

fn native_session_reset(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    return finish(vm, boolResult(try resetSession(vm, try enter(vm))));
}

fn native_session_status(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const st = try enter(ctx.vm);
    return NativeResult.scalar(.{ .int = @intFromEnum(st.status) });
}

// session_set_save_handler($obj) registers this as a shutdown function; it
// registers session_write_close() after whatever the script registered
fn native_session_register_shutdown(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const callable = try strValue(vm, "session_write_close");
    try vm.shutdown_callbacks.append(vm.allocator, .{ .callable = callable, .args = try vm.allocator.alloc(Value, 0) });
    return NativeResult.scalar(.null);
}

// whether a session is running, and where it started, for others' messages
pub fn isActive(vm: *VM) bool {
    const st = vm.session orelse return false;
    return st.status == .active;
}

// ======================================================================
// SessionHandler (mod_user_class.c)
// ======================================================================

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    var def = ClassDef{ .name = "SessionHandler" };
    try def.interfaces.append(a, "SessionHandlerInterface");
    try def.interfaces.append(a, "SessionIdInterface");
    const methods = .{
        .{ "open", 2, handlerOpen },             .{ "close", 0, handlerClose },       .{ "read", 1, handlerRead },
        .{ "write", 2, handlerWrite },           .{ "destroy", 1, handlerDestroy },   .{ "gc", 1, handlerGc },
        .{ "create_sid", 0, handlerCreateSid }, .{ "validateId", 1, handlerValidateId },
    };
    inline for (methods) |m| try def.addMethod(a, .{ .name = m[0], .arity = m[1] });
    try vm.classes.put(a, "SessionHandler", def);
    inline for (methods) |m| try vm.native_fns.put(a, "SessionHandler::" ++ m[0], m[2]);
}

// PS_SANITY_CHECK
fn sanity(vm: *VM, st: *State) RuntimeError!Module {
    if (st.status != .active) {
        try vm.setPendingException("Error", "Session is not active");
        return error.RuntimeError;
    }
    return st.default_mod orelse {
        try vm.setPendingException("Error", "Cannot call default session handler");
        return error.RuntimeError;
    };
}

// PS_SANITY_CHECK_IS_OPEN: null after its warning
fn sanityOpen(vm: *VM, st: *State) RuntimeError!?Module {
    const mod = try sanity(vm, st);
    if (!st.mod_user_is_open) {
        try docref(vm, E_WARNING, "Parent session handler is not open", .{});
        return null;
    }
    return mod;
}

fn handlerOpen(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "SessionHandler::open", args);
    const save_path = try vm.allocator.dupe(u8, try p.str(0, "path"));
    defer vm.allocator.free(save_path);
    const name = try vm.allocator.dupe(u8, try p.str(1, "name"));
    defer vm.allocator.free(name);
    const st = try enter(vm);
    const mod = try sanity(vm, st);
    const ok = modOpen(vm, st, mod, save_path, name) catch |err| {
        if (vm.session) |s| s.status = .none;
        return err;
    };
    if (ok) st.mod_user_is_open = true;
    return finish(vm, boolResult(ok));
}

fn handlerClose(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const st = try enter(vm);
    const mod = try sanityOpen(vm, st) orelse return boolResult(false);
    st.mod_user_is_open = false;
    const ok = modClose(vm, st, mod) catch |err| {
        if (vm.session) |s| s.status = .none;
        return err;
    };
    return finish(vm, boolResult(ok));
}

fn handlerRead(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "SessionHandler::read", args);
    const key = try vm.allocator.dupe(u8, try p.str(0, "id"));
    defer vm.allocator.free(key);
    const st = try enter(vm);
    const mod = try sanityOpen(vm, st) orelse return boolResult(false);
    const val = try modRead(vm, st, mod, key) orelse return finish(vm, boolResult(false));
    return finish(vm, NativeResult.takeString(try Value.String.adopt(vm.allocator, val)));
}

fn handlerWrite(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "SessionHandler::write", args);
    const key = try vm.allocator.dupe(u8, try p.str(0, "id"));
    defer vm.allocator.free(key);
    const val = try vm.allocator.dupe(u8, try p.str(1, "data"));
    defer vm.allocator.free(val);
    const st = try enter(vm);
    const mod = try sanityOpen(vm, st) orelse return boolResult(false);
    return finish(vm, boolResult(try modWrite(vm, st, mod, key, val)));
}

fn handlerDestroy(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "SessionHandler::destroy", args);
    const key = try vm.allocator.dupe(u8, try p.str(0, "id"));
    defer vm.allocator.free(key);
    const st = try enter(vm);
    const mod = try sanityOpen(vm, st) orelse return boolResult(false);
    return finish(vm, boolResult(try modDestroy(vm, st, mod, key)));
}

fn handlerGc(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "SessionHandler::gc", args);
    const maxlifetime = try p.long(0, "max_lifetime");
    const st = try enter(vm);
    const mod = try sanityOpen(vm, st) orelse return boolResult(false);
    const n = try modGc(vm, st, mod, maxlifetime);
    if (n == -1) return finish(vm, boolResult(false));
    return finish(vm, NativeResult.scalar(.{ .int = n }));
}

fn handlerCreateSid(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const st = try enter(vm);
    const mod = try sanity(vm, st);
    if (!st.mod_user_is_open) {
        try docref(vm, E_WARNING, "Parent session handler is not open, defaulting to session_create_id()", .{});
        return NativeResult.takeString(try Value.String.adopt(vm.allocator, try createId(vm)));
    }
    const id = try modCreateSid(vm, st, mod) orelse {
        if (!pending(vm)) try throwError(vm, "Error", "Failed to create session ID: {s} (path: {s})", .{ if (st.mod) |m| m.name() else "", str(&st.save_path) });
        return error.RuntimeError;
    };
    return finish(vm, NativeResult.takeString(try Value.String.adopt(vm.allocator, id)));
}

fn handlerValidateId(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const p = Args.init(ctx, "SessionHandler::validateId", args);
    const key = try vm.allocator.dupe(u8, try p.str(0, "id"));
    defer vm.allocator.free(key);
    const st = try enter(vm);
    const mod = try sanity(vm, st);
    if (!st.mod_user_is_open) {
        try docref(vm, E_WARNING, "Parent session handler is not open, ignoring ID validation", .{});
        return boolResult(true);
    }
    return finish(vm, boolResult(try modValidateSid(vm, st, mod, key)));
}
