const std = @import("std");
const sys = @import("sys.zig");
const net = @import("net.zig");
const sync = @import("sync.zig");
const error_format = @import("error_format.zig");
const parser = @import("pipeline/parser.zig");
const compiler = @import("pipeline/compiler.zig");
const CompileResult = compiler.CompileResult;
const VM = @import("runtime/vm.zig").VM;
const Value = @import("runtime/value.zig").Value;
const PhpArray = @import("runtime/value.zig").PhpArray;
const PhpObject = @import("runtime/value.zig").PhpObject;
const NativeHandle = @import("runtime/value.zig").NativeHandle;
const platform = @import("platform.zig");

const tls = @import("tls.zig");
const h2 = @import("h2.zig");
const env = @import("env.zig");
const observe = @import("observe.zig");

const Allocator = std.mem.Allocator;
const posix = std.posix;
const zlib = @import("c_zlib");
const ws_proto = @import("websocket.zig");
const http = @import("stdlib/http.zig");

// wakeups travel over connected socket pairs: the read end sits in the
// poll set next to the connections, which is the only thing poll can wait on
// everywhere
const WakePair = [2]posix.socket_t;
const no_socket: posix.socket_t = if (platform.is_windows) sys.ws2.INVALID_SOCKET else -1;

var signal_socket: WakePair = .{ no_socket, no_socket };

fn wake(pair: WakePair) void {
    _ = platform.send(pair[1], &[_]u8{1}) catch {};
}

fn drainWake(pair: WakePair) void {
    var drain: [64]u8 = undefined;
    _ = platform.recv(pair[0], &drain) catch {};
}

fn closeWakePair(pair: WakePair) void {
    platform.closeSocket(platform.socketToInt(pair[0]));
    platform.closeSocket(platform.socketToInt(pair[1]));
}

fn maxPhpMtime(dir_path: []const u8) i128 {
    var max: i128 = 0;
    var dir = std.Io.Dir.cwd().openDir(platform.io, dir_path, .{ .iterate = true }) catch return 0;
    defer dir.close(platform.io);
    var walker = dir.walk(std.heap.page_allocator) catch return 0;
    defer walker.deinit();
    while (walker.next(platform.io) catch null) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.basename, ".php")) continue;
        if (std.mem.indexOf(u8, entry.path, "vendor/") != null) continue;
        const stat = entry.dir.statFile(platform.io, entry.basename, .{}) catch continue;
        if (stat.mtime.nanoseconds > max) max = stat.mtime.nanoseconds;
    }
    return max;
}

// set before the workers start, read-only while they run
var cli_server_routing: bool = false;

fn requestShutdown() void {
    wake(signal_socket);
}

pub const ServeConfig = struct {
    port: u16 = 8080,
    workers: u16 = 0,
    file: []const u8,
    document_root: []const u8 = "",
    tls_cert: ?[]const u8 = null,
    tls_key: ?[]const u8 = null,
    watch: bool = false,
    // a connection that sends nothing for this long while a request is still
    // being read is closed; 0 disables. keeps stalled and slow-drip clients
    // from holding the per-worker connection table forever
    idle_timeout_seconds: u32 = 60,
    // observability, all off by default. the admin listener serves /health,
    // /ready and /metrics, and metrics are only collected while it is on
    admin_address: ?net.Address = null,
    log_format: LogFormat = .text,
    log_file: ?[]const u8 = null,
    access_log: bool = false,
    request_id: bool = false,
    // set by `zphp -S host:port`: listen on that host and announce the
    // server the way php's built-in web server does
    cli_server_host: ?[]const u8 = null,
    // php -S without a router: requests are routed as php's built-in server
    // routes them (files, directory index files, scripts with PATH_INFO, a
    // 404 page), and there may be no index.php to compile up front
    cli_server_routing: bool = false,
};

pub const LogFormat = enum { text, json };

const MAX_BODY_BYTES: usize = 64 * 1024 * 1024;

const Request = struct {
    method: []const u8 = "GET",
    uri: []const u8 = "/",
    path: []const u8 = "/",
    query_string: []const u8 = "",
    headers: [64]Header = undefined,
    header_count: usize = 0,
    body: []const u8 = "",
    raw: []const u8 = "",

    const Header = struct { name: []const u8, value: []const u8 };

    fn getHeader(self: *const Request, name: []const u8) ?[]const u8 {
        for (self.headers[0..self.header_count]) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, name)) return h.value;
        }
        return null;
    }
};

// connection state machine

const ConnState = enum { tls_handshaking, http_reading, h2_active, ws_idle, closing };

const write_stall_ms: i32 = 30_000;

const Connection = struct {
    fd: posix.socket_t,
    stream: net.Stream,
    ssl: ?*tls.SSL,
    addr_bytes: u32,
    state: ConnState,
    buf: []u8,
    buffered: usize,
    keep_alive: bool,
    ws_obj: ?*PhpObject,
    h2_session: ?*h2.H2Session,
    last_activity_ms: i64,
    bytes_out: u64 = 0,

    fn init(allocator: Allocator, server_conn: net.Server.Connection, ssl_ptr: ?*tls.SSL) !Connection {
        return .{
            .fd = server_conn.stream.handle,
            .stream = server_conn.stream,
            .ssl = ssl_ptr,
            .addr_bytes = server_conn.address.in.sa.addr,
            .state = .http_reading,
            .buf = try allocator.alloc(u8, 65536),
            .buffered = 0,
            .keep_alive = true,
            .ws_obj = null,
            .h2_session = null,
            .last_activity_ms = platform.milliTimestamp(),
        };
    }

    fn ioRead(self: *Connection, buf: []u8) !usize {
        if (self.ssl) |s| return tls.read(s, buf);
        return platform.recv(self.fd, buf);
    }

    fn ioWrite(self: *Connection, data: []const u8) !usize {
        const n = if (self.ssl) |s| try tls.write(s, data) else try platform.send(self.fd, data);
        self.bytes_out +%= n;
        return n;
    }

    pub fn write(self: *Connection, data: []const u8) !usize {
        return self.ioWrite(data);
    }

    // a whole response part on a non-blocking socket: short writes go on
    // from where they stopped, and a write that would block waits for the
    // peer to drain (giving up after write_stall_ms without progress)
    fn writeAll(self: *Connection, data: []const u8) !void {
        var sent: usize = 0;
        while (sent < data.len) {
            const n = self.ioWrite(data[sent..]) catch |err| {
                if (err != error.WouldBlock) return err;
                var fds = [_]sys.pollfd{.{ .fd = self.fd, .events = sys.POLL.OUT, .revents = 0 }};
                if (try sys.poll(&fds, write_stall_ms) == 0) return error.WriteStalled;
                continue;
            };
            if (n == 0) return error.ConnectionClosed;
            sent += n;
        }
    }

    fn deinit(self: *Connection, allocator: Allocator) void {
        if (self.h2_session) |session| {
            session.deinit();
            allocator.destroy(session);
        }
        if (self.ssl) |s| tls.shutdown(s);
        allocator.free(self.buf);
        self.stream.close();
    }
};

// work queue (shared between main thread and workers)

const WorkItem = struct { conn: net.Server.Connection };

fn WorkQueue(comptime capacity: usize) type {
    return struct {
        items: [capacity]WorkItem = undefined,
        head: usize = 0,
        tail: usize = 0,
        count: usize = 0,
        mutex: sync.Mutex = .{},
        not_empty: sync.Condition = .{},
        not_full: sync.Condition = .{},
        shutdown: bool = false,

        const Self = @This();

        fn push(self: *Self, item: WorkItem) void {
            self.mutex.lock();
            defer self.mutex.unlock();
            while (self.count == capacity and !self.shutdown) {
                self.not_full.wait(&self.mutex);
            }
            if (self.shutdown) return;
            self.items[self.tail] = item;
            self.tail = (self.tail + 1) % capacity;
            self.count += 1;
            self.not_empty.signal();
        }

        fn tryPop(self: *Self) ?WorkItem {
            self.mutex.lock();
            defer self.mutex.unlock();
            if (self.count == 0) return null;
            const item = self.items[self.head];
            self.head = (self.head + 1) % capacity;
            self.count -= 1;
            self.not_full.signal();
            return item;
        }

        fn close(self: *Self) void {
            self.mutex.lock();
            defer self.mutex.unlock();
            self.shutdown = true;
            self.not_empty.broadcast();
            self.not_full.broadcast();
        }

        fn reset(self: *Self) void {
            self.mutex.lock();
            defer self.mutex.unlock();
            self.shutdown = false;
            self.head = 0;
            self.tail = 0;
            self.count = 0;
        }
    };
}

var queue: WorkQueue(1024) = .{};

// worker state

const MAX_CONNS = 1024;

const Worker = struct {
    allocator: Allocator,
    result: *const CompileResult,
    vm: VM,
    doc_root: []const u8,
    port: u16,
    ws_enabled: bool,
    idle_timeout_ms: i64,
    ws_initialized: bool,
    tls_ctx: ?*tls.SSL_CTX,
    env_snapshot: ?env.EnvSnapshot,
    wake_socket: WakePair,
    poll_fds: [MAX_CONNS + 1]sys.pollfd,
    conns: [MAX_CONNS + 1]?Connection,
    n_fds: usize,
    // php-fpm dispatch: a request that maps to an existing .php file on disk
    // (e.g. /wp-login.php, /wp-admin/index.php) executes THAT file directly
    // instead of the front-controller entry. compiled bytecode is cached here
    // per worker, keyed by absolute path, so each such script compiles once
    script_cache: std.StringHashMapUnmanaged(*CompileResult),
    // the process umask a request may change with umask(); restored before
    // the next request runs, as php_request_shutdown does
    umask: Umask.Mask,
    // observability: `tracing` is false unless some feature needs per-request
    // timing or an id, so with everything off each hook is one branch
    id: u16,
    tracing: bool,
    stats: ?*observe.WorkerStats,
    prng: std.Random.DefaultPrng,
    request_id: observe.RequestId,
};

// per-request observability state, inert when tracing is off
const Trace = struct {
    start_ns: i128 = 0,
    bytes_before: u64 = 0,
    id_header: []const u8 = "",
};

fn beginTrace(w: *Worker, req: *const Request, bytes_before: u64) Trace {
    if (!w.tracing) return .{};
    if (w.stats) |s| s.requestStarted();
    var t: Trace = .{ .start_ns = platform.monotonicNanos(), .bytes_before = bytes_before };
    if (observe.request_ids) {
        w.request_id.assign(req.getHeader("X-Request-Id"), &w.prng);
        t.id_header = w.request_id.header();
    }
    return t;
}

// every request that began a trace ends it exactly once, whatever the outcome
fn endTrace(w: *Worker, t: *const Trace, req: *const Request, protocol: []const u8, addr_bytes: u32, status: i64, bytes_after: u64) void {
    if (!w.tracing) return;
    const elapsed: u64 = @intCast(@max(platform.monotonicNanos() - t.start_ns, 0));
    if (w.stats) |s| s.requestFinished(status, elapsed, if (w.vm.memory) |m| m.usage() else 0);
    if (!observe.access_log) return;
    var r = observe.Record.init("info", "access", "request");
    r.str("request_id", w.request_id.id());
    r.int("worker", w.id);
    r.str("method", req.method);
    r.str("path", req.path);
    r.str("protocol", protocol);
    r.int("status", status);
    r.int("bytes", bytes_after -% t.bytes_before);
    r.millis("duration_ms", elapsed);
    var addr_buf: [16]u8 = undefined;
    r.str("remote_addr", formatIp4(addr_bytes, &addr_buf));
    r.emit();
}

fn formatIp4(addr_bytes: u32, buf: *[16]u8) []const u8 {
    return std.fmt.bufPrint(buf, "{d}.{d}.{d}.{d}", .{
        @as(u8, @truncate(addr_bytes)),
        @as(u8, @truncate(addr_bytes >> 8)),
        @as(u8, @truncate(addr_bytes >> 16)),
        @as(u8, @truncate(addr_bytes >> 24)),
    }) catch "0.0.0.0";
}

// a request that failed inside the server rather than in PHP code; the
// details stay in the log and never reach the client
fn logRequestError(w: *Worker, msg: []const u8, err_name: []const u8) void {
    if (!observe.log_json) return;
    var r = observe.Record.init("error", "php", msg);
    if (observe.request_ids) r.str("request_id", w.request_id.id());
    r.int("worker", w.id);
    r.str("error", err_name);
    if (w.vm.error_msg) |m| r.str("detail", m[0..@min(m.len, 1024)]);
    r.emit();
}

fn logUncaught(w: *Worker) void {
    if (!observe.log_json) return;
    const ex = w.vm.pending_exception orelse return;
    var r = observe.Record.init("error", "php", "uncaught exception");
    if (observe.request_ids) r.str("request_id", w.request_id.id());
    r.int("worker", w.id);
    if (ex == .object) {
        r.str("exception", ex.object.class_name);
        const message = ex.object.get("message");
        if (message == .string) {
            const text = message.string.bytes();
            r.str("message", text[0..@min(text.len, 1024)]);
        }
        const file = ex.object.get("file");
        if (file == .string) r.str("file", file.string.bytes());
        const line = ex.object.get("line");
        if (line == .int) r.int("line", line.int);
    }
    r.emit();
}

// a server lifecycle message: the existing text on stderr, or a JSON line
fn logEvent(level: []const u8, msg: []const u8, text: []const u8) void {
    if (observe.log_json) {
        var r = observe.Record.init(level, "server", msg);
        r.emit();
    } else {
        writeStderr(text) catch {};
    }
}

// what to run for a request, and how to shape $_SERVER for it
const Dispatch = struct {
    result: *const CompileResult,
    script_filename: []const u8, // absolute path of the script to execute
    front_controller: bool, // true: SCRIPT_NAME = /<entry basename> (rewritten); false: SCRIPT_NAME = the request path
    // php -S: SCRIPT_NAME and PATH_INFO as its routing found them
    script_name: ?[]const u8 = null,
    path_info: []const u8 = "",
};

fn loadFile(path: []const u8, allocator: Allocator, vm: *@import("runtime/vm.zig").VM) ?*CompileResult {
    const abs_path = platform.realpathAlloc(allocator, path) catch allocator.dupe(u8, path) catch return null;
    const source = std.Io.Dir.cwd().readFileAlloc(platform.io, abs_path, allocator, .limited(1024 * 1024 * 10)) catch {
        allocator.free(abs_path);
        return null;
    };

    var ast = parser.parse(allocator, source) catch {
        allocator.free(source);
        allocator.free(abs_path);
        return null;
    };

    if (ast.errors.len > 0) {
        ast.deinit();
        allocator.free(source);
        allocator.free(abs_path);
        return null;
    }

    var diag: ?compiler.Diagnostic = null;
    var result = compiler.compileWithOrigin(&ast, allocator, .{ .file_path = abs_path, .diagnostic = &diag }) catch {
        if (diag) |d| vm.recordIncludeCompileError(d.message(), abs_path, error_format.compileErrorLine(&ast, d), d.trace);
        ast.deinit();
        allocator.free(source);
        allocator.free(abs_path);
        return null;
    };

    const heap_result = allocator.create(CompileResult) catch {
        result.deinit();
        ast.deinit();
        allocator.free(source);
        return null;
    };
    heap_result.* = result;
    ast.deinit();

    heap_result.string_allocs.append(allocator, source) catch {
        allocator.free(source);
        allocator.free(abs_path);
        heap_result.deinit();
        allocator.destroy(heap_result);
        return null;
    };
    heap_result.string_allocs.append(allocator, abs_path) catch {
        allocator.free(abs_path);
        heap_result.deinit();
        allocator.destroy(heap_result);
        return null;
    };

    return heap_result;
}

fn initWorker(allocator: Allocator, slot: usize, result: *const CompileResult, doc_root: []const u8, port: u16, ws_enabled: bool, tls_ctx: ?*tls.SSL_CTX, idle_timeout_ms: i64) !Worker {
    const stats = observe.statsFor(slot);
    var vm = try VM.init(allocator);
    errdefer vm.deinit();
    vm.file_loader = &loadFile;
    vm.serve_mode = true;
    const wake_socket = try platform.socketPair();
    errdefer closeWakePair(wake_socket);
    return .{
        .allocator = allocator,
        .result = result,
        .vm = vm,
        .doc_root = doc_root,
        .port = port,
        .ws_enabled = ws_enabled,
        .idle_timeout_ms = idle_timeout_ms,
        .ws_initialized = false,
        .tls_ctx = tls_ctx,
        .env_snapshot = env.EnvSnapshot.capture(allocator),
        .wake_socket = wake_socket,
        .poll_fds = @as([(MAX_CONNS + 1)]sys.pollfd, @splat(.{ .fd = no_socket, .events = 0, .revents = 0 })),
        .conns = @as([(MAX_CONNS + 1)]?Connection, @splat(null)),
        .n_fds = 1,
        .script_cache = .{},
        .umask = Umask.current(),
        .id = @intCast(slot),
        .tracing = stats != null or observe.access_log or observe.request_ids,
        .stats = stats,
        .prng = if (observe.request_ids) observe.seededPrng() else .init(0),
        .request_id = .{},
    };
}

const Umask = if (platform.is_windows) struct {
    const Mask = void;
    fn current() Mask {}
    fn restore(_: Mask) void {}
} else struct {
    const Mask = std.c.mode_t;
    fn current() Mask {
        const mask = std.c.umask(0);
        _ = std.c.umask(mask);
        return mask;
    }
    fn restore(mask: Mask) void {
        _ = std.c.umask(mask);
    }
};

// workers come up one at a time into the leading slots. a worker whose VM,
// wake socket, or thread fails is torn down on the spot and never counted, so
// routing and shutdown only ever touch the first `active` slots
fn startWorkers(allocator: Allocator, workers: []Worker, threads: []std.Thread, result: *const CompileResult, doc_root: []const u8, port: u16, ws_enabled: bool, tls_ctx: ?*tls.SSL_CTX, idle_timeout_ms: i64) !usize {
    var active: usize = 0;
    errdefer stopWorkers(workers[0..active], threads[0..active]);
    for (0..workers.len) |_| {
        const wd = &workers[active];
        wd.* = initWorker(allocator, active, result, doc_root, port, ws_enabled, tls_ctx, idle_timeout_ms) catch |err| {
            reportWorkerFailure(err);
            continue;
        };
        wd.poll_fds[0] = .{ .fd = wd.wake_socket[0], .events = sys.POLL.IN, .revents = 0 };
        threads[active] = std.Thread.spawn(.{}, eventLoop, .{wd}) catch |err| {
            deinitWorker(wd);
            reportWorkerFailure(err);
            continue;
        };
        active += 1;
    }
    if (active == 0) return error.NoWorkersStarted;
    return active;
}

fn stopWorkers(workers: []Worker, threads: []std.Thread) void {
    queue.close();
    for (workers) |*wd| wake(wd.wake_socket);
    for (threads) |t| t.join();
    for (workers) |*wd| deinitWorker(wd);
}

fn reportWorkerFailure(err: anyerror) void {
    observe.global.worker_start_failures.add(1);
    // the startup test fails workers on purpose; zig's build runner shows any
    // stderr from a passing test run beside a "failed command" line, which
    // read as a failure on ci
    if (@import("builtin").is_test) return;
    if (observe.log_json) {
        var r = observe.Record.init("warn", "server", "worker failed to start");
        r.str("error", @errorName(err));
        r.emit();
        return;
    }
    writeStderr("warning: worker failed to start: ") catch {};
    writeStderr(@errorName(err)) catch {};
    writeStderr("\n") catch {};
}

fn deinitWorker(w: *Worker) void {
    if (w.stats) |s| s.stopped();
    var i: usize = 1;
    while (i < w.n_fds) : (i += 1) {
        if (w.conns[i]) |*conn| {
            if (conn.h2_session) |session| session.submitGoaway();
            conn.deinit(w.allocator);
        }
    }
    closeWakePair(w.wake_socket);
    if (w.env_snapshot) |*s| @constCast(s).deinit();
    // deinit the VM FIRST: a leftover frame from a direct-dispatched script that
    // exit()'d (e.g. wp-login.php) still points at that script's slot_names, which
    // live in its cached CompileResult. freeing the cache before vm.deinit() would
    // make releaseFrameObjects read freed memory
    w.vm.deinit();
    var it = w.script_cache.iterator();
    while (it.next()) |e| {
        w.allocator.free(e.key_ptr.*);
        e.value_ptr.*.deinit();
        w.allocator.destroy(e.value_ptr.*);
    }
    w.script_cache.deinit(w.allocator);
}

// decide what to execute for a request. php-fpm + nginx/apache execute any .php
// file that exists under the document root directly (wp-login.php, wp-admin/*.php,
// xmlrpc.php); only paths that DON'T resolve to a real file fall through to the
// front-controller entry via rewrite rules. zphp serve used to run the entry for
// every dynamic request, so direct scripts like wp-login.php got the front
// controller's routing (WP then canonical-301'd them). match the standard model.
fn resolveDispatch(w: *Worker, req: *const Request) Dispatch {
    const fc = Dispatch{ .result = w.result, .script_filename = w.result.file_path, .front_controller = true };
    const url_path = req.path;
    if (url_path.len == 0 or std.mem.eql(u8, url_path, "/")) return fc;
    // path traversal or non-php dynamic path -> front controller (safe default)
    if (std.mem.indexOf(u8, url_path, "..") != null) return fc;
    if (!std.mem.endsWith(u8, url_path, ".php")) return fc;
    if (w.doc_root.len == 0) return fc;

    const candidate = std.fmt.allocPrint(w.allocator, "{s}{s}", .{ w.doc_root, url_path }) catch return fc;
    defer w.allocator.free(candidate);
    const st = std.Io.Dir.cwd().statFile(platform.io, candidate, .{}) catch return fc;
    if (st.kind != .file) return fc;

    // containment: the resolved real path must stay under the document root
    const real = platform.realpathAlloc(w.allocator, candidate) catch return fc;
    defer w.allocator.free(real);
    if (!std.mem.startsWith(u8, real, w.doc_root)) return fc;
    if (real.len <= w.doc_root.len or real[w.doc_root.len] != '/') return fc;
    // the entry itself runs as the front controller (same $_SERVER shape)
    if (std.mem.eql(u8, real, w.result.file_path)) return fc;

    const compiled = cachedScript(w, real) orelse return fc;
    return .{ .result = compiled, .script_filename = compiled.file_path, .front_controller = false };
}

// a script compiled once per worker, by its real path
fn cachedScript(w: *Worker, real: []const u8) ?*CompileResult {
    if (w.script_cache.get(real)) |cached| return cached;
    const compiled = loadFile(real, w.allocator, &w.vm) orelse return null;
    const key = w.allocator.dupe(u8, real) catch {
        compiled.deinit();
        w.allocator.destroy(compiled);
        return null;
    };
    w.script_cache.put(w.allocator, key, compiled) catch {
        w.allocator.free(key);
        compiled.deinit();
        w.allocator.destroy(compiled);
        return null;
    };
    return compiled;
}

fn fileExists(path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(platform.io, path, .{}) catch return false;
    return st.kind == .file;
}

const CliOutcome = union(enum) { sent: u16, script };

// php's built-in server without a router (php_cli_server_dispatch): the
// request path, decoded and normalized, is looked up under the document
// root, walking up past segments that don't exist (they become PATH_INFO);
// a directory serves its index.php or index.html; a .php file runs, any
// other file is sent as is, and nothing found is php's 404 page
fn cliServerRoute(w: *Worker, c: *Connection, req: *const Request, id_header: []const u8, dispatch: *Dispatch) CliOutcome {
    const a = w.allocator;
    var arena_state = std.heap.ArenaAllocator.init(a);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const vpath = normalizeVpath(arena, req.path) catch return .{ .sent = cliErrorPage(w, c, req, 500, id_header) };
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    buf.appendSlice(arena, w.doc_root) catch return .{ .sent = cliErrorPage(w, c, req, 500, id_header) };
    const vpath_start = buf.items.len;
    if (vpath.len == 0 or vpath[0] != '/') buf.append(arena, '/') catch {};
    buf.appendSlice(arena, vpath) catch {};
    const full = buf.items;
    var q = full.len;
    var path_info: []const u8 = "";
    var translated: ?[]const u8 = null;
    while (q > 0) {
        const st = std.Io.Dir.cwd().statFile(platform.io, full[0..q], .{}) catch {
            // this segment doesn't exist: it and what follows are path info
            while (q > 0) {
                q -= 1;
                if (full[q] == '/') break;
            }
            path_info = full[q..];
            continue;
        };
        if (st.kind == .directory) {
            const dir = full[0..q];
            const sep: []const u8 = if (dir.len > 0 and dir[dir.len - 1] == '/') "" else "/";
            for ([_][]const u8{ "index.php", "index.html" }) |index| {
                const candidate = std.fmt.allocPrint(arena, "{s}{s}{s}", .{ dir, sep, index }) catch break;
                if (fileExists(candidate)) {
                    translated = candidate;
                    break;
                }
            }
        } else {
            translated = full[0..q];
        }
        break;
    }
    const path = translated orelse return .{ .sent = cliErrorPage(w, c, req, 404, id_header) };
    const script_vpath = path[vpath_start..];
    if (!std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".php")) {
        for ([_][]const u8{ "DELETE", "PUT", "PATCH" }) |m| {
            if (std.mem.eql(u8, req.method, m)) return .{ .sent = cliErrorPage(w, c, req, 405, id_header) };
        }
        var static_req = req.*;
        static_req.path = script_vpath;
        if (tryServeStatic(a, c, w.doc_root, &static_req, c.keep_alive, id_header)) |status| return .{ .sent = status };
        return .{ .sent = cliErrorPage(w, c, req, 404, id_header) };
    }
    const real = platform.realpathAlloc(arena, path) catch return .{ .sent = cliErrorPage(w, c, req, 404, id_header) };
    const compiled = cachedScript(w, real) orelse return .{ .sent = cliErrorPage(w, c, req, 500, id_header) };
    // the names outlive the routing's arena; runDispatch takes them over
    const name_copy = a.dupe(u8, script_vpath) catch return .{ .sent = cliErrorPage(w, c, req, 500, id_header) };
    const info_copy = a.dupe(u8, path_info) catch {
        a.free(name_copy);
        return .{ .sent = cliErrorPage(w, c, req, 500, id_header) };
    };
    dispatch.* = .{ .result = compiled, .script_filename = compiled.file_path, .front_controller = false, .script_name = name_copy, .path_info = info_copy };
    return .script;
}

fn requestString(vm: *VM, text: []const u8) ?[]const u8 {
    const copy = vm.allocator.dupe(u8, text) catch return null;
    vm.strings.append(vm.allocator, copy) catch {
        vm.allocator.free(copy);
        return null;
    };
    return copy;
}

// normalize_vpath: the path percent-decoded, with "." and ".." segments
// resolved (never above the root)
fn normalizeVpath(a: Allocator, raw: []const u8) ![]const u8 {
    var decoded: std.ArrayListUnmanaged(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) : (i += 1) {
        if (raw[i] == '%' and i + 2 < raw.len) {
            const hi = std.fmt.charToDigit(raw[i + 1], 16) catch {
                try decoded.append(a, raw[i]);
                continue;
            };
            const lo = std.fmt.charToDigit(raw[i + 2], 16) catch {
                try decoded.append(a, raw[i]);
                continue;
            };
            try decoded.append(a, hi * 16 + lo);
            i += 2;
        } else try decoded.append(a, raw[i]);
    }
    var segments: std.ArrayListUnmanaged([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, decoded.items, '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        if (std.mem.eql(u8, seg, "..")) {
            _ = segments.pop();
            continue;
        }
        try segments.append(a, seg);
    }
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (segments.items) |seg| {
        try out.append(a, '/');
        try out.appendSlice(a, seg);
    }
    // a trailing slash stays: it names a directory
    if (decoded.items.len > 0 and decoded.items[decoded.items.len - 1] == '/') try out.append(a, '/');
    if (out.items.len == 0) try out.append(a, '/');
    return out.items;
}

// php_cli_server_send_error_page
fn cliErrorPage(w: *Worker, c: *Connection, req: *const Request, status: u16, id_header: []const u8) u16 {
    const a = w.allocator;
    var status_buf: [32]u8 = undefined;
    const line = statusText(status, &status_buf);
    // the reason phrase, after the code
    const text = if (std.mem.indexOfScalar(u8, line, ' ')) |sp| line[sp + 1 ..] else line;
    var escaped: std.ArrayListUnmanaged(u8) = .empty;
    defer escaped.deinit(a);
    for (req.path) |ch| switch (ch) {
        '&' => escaped.appendSlice(a, "&amp;") catch {},
        '<' => escaped.appendSlice(a, "&lt;") catch {},
        '>' => escaped.appendSlice(a, "&gt;") catch {},
        '"' => escaped.appendSlice(a, "&quot;") catch {},
        '\'' => escaped.appendSlice(a, "&#039;") catch {},
        else => escaped.append(a, ch) catch {},
    };
    const content = switch (status) {
        404 => std.fmt.allocPrint(a, "<h1>{s}</h1><p>The requested resource <code class=\"url\">{s}</code> was not found on this server.</p>", .{ text, escaped.items }),
        405 => std.fmt.allocPrint(a, "<h1>{s}</h1><p>Requested method not allowed.</p>", .{text}),
        else => std.fmt.allocPrint(a, "<h1>{s}</h1><p>The server is temporarily unavailable.</p>", .{text}),
    } catch return status;
    defer a.free(content);
    const body = std.fmt.allocPrint(a, "<!doctype html><html><head><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>{d} {s}</title>{s}</head><body>{s}</body></html>", .{ status, text, cli_server_css, content }) catch return status;
    defer a.free(body);
    if (std.ascii.eqlIgnoreCase(req.method, "HEAD")) {
        writeResponse(c, status, "text/html; charset=UTF-8", null, "", c.keep_alive, false, a, id_header) catch {};
    } else {
        writeResponse(c, status, "text/html; charset=UTF-8", null, body, c.keep_alive, false, a, id_header) catch {};
    }
    return status;
}

const cli_server_css =
    "<style>\n" ++
    "body { background-color: #fcfcfc; color: #333333; margin: 0; padding:0; }\n" ++
    "h1 { font-size: 1.5em; font-weight: normal; background-color: #9999cc; min-height:2em; line-height:2em; border-bottom: 1px inset black; margin: 0; }\n" ++
    "h1, p { padding-left: 10px; }\n" ++
    "code.url { background-color: #eeeeee; font-family:monospace; padding:0 2px;}\n" ++
    "</style>\n";

fn certMtime(path: []const u8) i128 {
    const f = std.Io.Dir.cwd().openFile(platform.io, path, .{}) catch return 0;
    defer f.close(platform.io);
    const stat = f.stat(platform.io) catch return 0;
    return stat.mtime.nanoseconds;
}

// main serve entry point

pub fn serve(allocator: Allocator, config: ServeConfig) !void {
    env.loadEnvFile(allocator);

    const worker_count: usize = if (config.workers > 0)
        config.workers
    else blk: {
        const cpus = std.Thread.getCpuCount() catch 4;
        break :blk @max(cpus, 1);
    };

    observe.global = .{ .start_ms = platform.milliTimestamp() };
    observe.log_json = config.log_format == .json;
    observe.access_log = config.access_log;
    observe.request_ids = config.request_id or config.access_log;
    observe.metrics_enabled = config.admin_address != null;
    if (observe.log_json) {
        observe.openLog(config.log_file) catch |err| {
            try writeStderr("error: could not open log file '");
            try writeStderr(config.log_file orelse "");
            try writeStderr("': ");
            try writeStderr(@errorName(err));
            try writeStderr("\n");
            std.process.exit(1);
        };
    }
    defer observe.closeLog();

    signal_socket = try platform.socketPair();
    defer closeWakePair(signal_socket);
    // php's built-in web server (`-S`) leaves SIGTERM and SIGINT at their
    // default, so a signal ends it as one; zphp serve shuts down gracefully
    if (config.cli_server_host == null) try platform.installShutdownHandler(requestShutdown);

    var tls_ctx: ?*tls.SSL_CTX = null;
    var tls_cert_z: ?[:0]u8 = null;
    var tls_key_z: ?[:0]u8 = null;
    var tls_cert_mtime: i128 = 0;
    if (config.tls_cert) |cert| {
        const key = config.tls_key orelse {
            try writeStderr("error: --tls-key required when --tls-cert is specified\n");
            std.process.exit(1);
        };
        tls_cert_z = try allocator.dupeSentinel(u8, cert, 0);
        tls_key_z = try allocator.dupeSentinel(u8, key, 0);
        tls_ctx = tls.initContext(tls_cert_z.?, tls_key_z.?) orelse {
            try writeStderr("error: failed to initialize TLS (check cert/key paths)\n");
            std.process.exit(1);
        };
        tls_cert_mtime = certMtime(cert);
    }
    defer {
        if (tls_cert_z) |z| allocator.free(z);
        if (tls_key_z) |z| allocator.free(z);
    }

    const addr = if (config.cli_server_host) |host| cliServerAddress(host, config.port) else net.Address.parseIp4("0.0.0.0", config.port) catch unreachable;
    var server = platform.tcpListen(addr, true) catch |err| {
        if (config.cli_server_host == null) return err;
        try writeStderr("Failed to listen on ");
        try writeStderr(config.cli_server_host.?);
        try writeStderr(" (reason: ");
        try writeStderr(@errorName(err));
        try writeStderr(")\n");
        std.process.exit(1);
    };
    defer server.deinit();
    // port 0 asks the system for a free port; scripts see the one it gave
    const port = server.listen_address.getPort();
    if (config.cli_server_host) |host| try announceCliServer(host, port);

    // the admin listener comes up before the application compiles, so /ready
    // answers 503 until workers are actually serving
    if (observe.metrics_enabled) {
        observe.worker_stats = try allocator.alloc(observe.WorkerStats, worker_count);
        @memset(observe.worker_stats, .{});
        observe.global.workers_configured.set(worker_count);
    }
    defer if (observe.metrics_enabled) {
        allocator.free(observe.worker_stats);
        observe.worker_stats = &.{};
    };
    var admin: observe.Admin = undefined;
    var admin_text: [64]u8 = undefined;
    var admin_str: []const u8 = "";
    if (config.admin_address) |admin_addr| {
        admin_str = std.fmt.bufPrint(&admin_text, "{f}", .{admin_addr}) catch "?";
        admin.start(admin_addr) catch |err| {
            try writeStderr("error: could not start the admin listener on ");
            try writeStderr(admin_str);
            try writeStderr(": ");
            try writeStderr(@errorName(err));
            try writeStderr("\n");
            std.process.exit(1);
        };
    }
    defer if (config.admin_address != null) admin.stop();

    const abs_path = platform.realpathAlloc(allocator, config.file) catch
        try allocator.dupe(u8, config.file);
    defer allocator.free(abs_path);

    const doc_root = if (config.document_root.len > 0)
        try allocator.dupe(u8, config.document_root)
    else blk: {
        if (std.fs.path.dirname(abs_path)) |dir| {
            break :blk try allocator.dupe(u8, dir);
        }
        break :blk try allocator.dupe(u8, ".");
    };
    defer allocator.free(doc_root);

    const workers_data = try allocator.alloc(Worker, worker_count);
    defer allocator.free(workers_data);
    const threads = try allocator.alloc(std.Thread, worker_count);
    defer allocator.free(threads);

    platform.setNonBlocking(server.stream.handle, true) catch {};

    var watch_mtime: i128 = if (config.watch) maxPhpMtime(doc_root) else 0;
    var first_run = true;

    cli_server_routing = config.cli_server_routing;
    while (true) {
        // php -S routes every request itself: a document root with no
        // index.php has nothing to run up front
        const no_index = config.cli_server_routing and !fileExists(config.file);
        const source = if (no_index) try allocator.dupe(u8, "<?php ") else std.Io.Dir.cwd().readFileAlloc(platform.io, config.file, allocator, .limited(1024 * 1024 * 10)) catch |err| {
            try writeStderr("error: could not read '");
            try writeStderr(config.file);
            try writeStderr("'\n");
            return err;
        };

        var ast = parser.parse(allocator, source) catch {
            allocator.free(source);
            if (config.watch) {
                try writeStderr("parse error, waiting for fix...\n");
                platform.sleep(1_000_000_000);
                continue;
            }
            std.process.exit(1);
        };

        if (ast.errors.len > 0) {
            try writeStderr(try error_format.compileFailureLog(allocator, &ast, null, abs_path));
            ast.deinit();
            allocator.free(source);
            if (config.watch) {
                try writeStderr("parse error, waiting for fix...\n");
                platform.sleep(1_000_000_000);
                continue;
            }
            std.process.exit(255);
        }

        var diag: ?compiler.Diagnostic = null;
        var result = compiler.compileWithOrigin(&ast, allocator, .{ .file_path = abs_path, .diagnostic = &diag }) catch {
            try writeStderr(try error_format.compileFailureLog(allocator, &ast, diag, abs_path));
            ast.deinit();
            allocator.free(source);
            if (config.watch) {
                try writeStderr("compile error, waiting for fix...\n");
                platform.sleep(1_000_000_000);
                continue;
            }
            std.process.exit(255);
        };

        const ws_enabled = blk: {
            for (result.functions.items) |*f| {
                if (std.mem.eql(u8, f.name, "ws_onMessage")) break :blk true;
            }
            break :blk false;
        };

        if (first_run and observe.log_json) {
            var r = observe.Record.init("info", "server", "server started");
            r.str("file", config.file);
            r.int("port", port);
            r.boolean("tls", tls_ctx != null);
            r.int("workers", worker_count);
            r.boolean("watch", config.watch);
            if (admin_str.len > 0) r.str("admin", admin_str);
            r.int("pid", platform.getpid());
            r.emit();
            first_run = false;
        } else if (first_run and config.cli_server_host != null) {
            first_run = false;
        } else if (first_run) {
            var port_buf: [8]u8 = undefined;
            const port_str = std.fmt.bufPrint(&port_buf, "{d}", .{port}) catch "?";
            try writeStderr("zphp serving ");
            try writeStderr(config.file);
            if (tls_ctx != null) try writeStderr(" (https) on :") else try writeStderr(" on :");
            try writeStderr(port_str);
            try writeStderr(" (");
            var wc_buf: [8]u8 = undefined;
            const wc_str = std.fmt.bufPrint(&wc_buf, "{d}", .{worker_count}) catch "?";
            try writeStderr(wc_str);
            try writeStderr(" workers");
            if (config.watch) try writeStderr(", watch");
            try writeStderr(")\n");
            first_run = false;
        }

        queue.reset();
        const active = startWorkers(allocator, workers_data, threads, &result, doc_root, port, ws_enabled, tls_ctx, @as(i64, config.idle_timeout_seconds) * 1000) catch |err| {
            logEvent("error", "no worker could start", "error: no worker could start\n");
            result.deinit();
            ast.deinit();
            allocator.free(source);
            return err;
        };
        observe.global.setWorkers(active, true);
        if (active < worker_count and observe.log_json) {
            var r = observe.Record.init("warn", "server", "running with fewer workers than configured");
            r.int("workers", active);
            r.int("configured", worker_count);
            r.emit();
        } else if (active < worker_count) {
            var active_buf: [8]u8 = undefined;
            // workers are running: a failed stderr write must not return
            // past the code that stops them
            writeStderr("warning: running with ") catch {};
            writeStderr(std.fmt.bufPrint(&active_buf, "{d}", .{active}) catch "?") catch {};
            writeStderr(" workers\n") catch {};
        }

        var main_poll: [2]sys.pollfd = .{
            .{ .fd = server.stream.handle, .events = sys.POLL.IN, .revents = 0 },
            .{ .fd = signal_socket[0], .events = sys.POLL.IN, .revents = 0 },
        };

        const poll_timeout: i32 = if (config.watch or tls_ctx != null) 1000 else -1;
        var robin: usize = 0;
        var needs_restart = false;
        while (true) {
            _ = sys.poll(&main_poll, poll_timeout) catch continue;

            if (main_poll[1].revents & sys.POLL.IN != 0) {
                logEvent("info", "shutting down", "\nshutting down...\n");
                break;
            }

            if (main_poll[0].revents & sys.POLL.IN != 0) {
                const conn = server.accept() catch continue;
                if (observe.metrics_enabled) observe.global.accepted.add(1);
                queue.push(.{ .conn = conn });
                wake(workers_data[robin].wake_socket);
                robin = (robin + 1) % active;
            }

            if (tls_cert_z != null and tls_key_z != null) {
                const new_mtime = certMtime(config.tls_cert.?);
                if (new_mtime != tls_cert_mtime and new_mtime != 0) {
                    if (tls.initContext(tls_cert_z.?, tls_key_z.?)) |new_ctx| {
                        tls_ctx = new_ctx;
                        tls_cert_mtime = new_mtime;
                        for (workers_data) |*wd| wd.tls_ctx = new_ctx;
                        logEvent("info", "tls certificate reloaded", "tls: certificate reloaded\n");
                    }
                }
            }

            if (config.watch) {
                const new_mtime = maxPhpMtime(doc_root);
                if (new_mtime != watch_mtime and new_mtime != 0) {
                    watch_mtime = new_mtime;
                    needs_restart = true;
                    logEvent("info", "file change detected, reloading", "file change detected, reloading...\n");
                    break;
                }
            }
        }

        // not ready from the moment workers start draining
        observe.global.setWorkers(active, false);
        stopWorkers(workers_data[0..active], threads[0..active]);
        observe.global.setWorkers(0, false);

        result.deinit();
        ast.deinit();
        allocator.free(source);

        if (!needs_restart) break;
        observe.global.reloads.add(1);
    }
    if (observe.log_json) logEvent("info", "server stopped", "");
}

// event loop (runs on each worker thread)

fn eventLoop(w: *Worker) void {
    defer @import("runtime/vm.zig").releaseThreadTypeInfo(w.vm.allocator);
    while (!queue.shutdown) {
        _ = sys.poll(w.poll_fds[0..w.n_fds], 1000) catch continue;

        if (w.poll_fds[0].revents & sys.POLL.IN != 0) {
            drainWake(w.wake_socket);
            while (queue.tryPop()) |item| {
                registerConnection(w, item.conn);
            }
        }

        // process ready connections
        var i: usize = 1;
        while (i < w.n_fds) : (i += 1) {
            const revents = w.poll_fds[i].revents;
            if (revents == 0) continue;

            if (revents & (sys.POLL.ERR | sys.POLL.HUP) != 0) {
                if (w.conns[i]) |*c| c.state = .closing;
                continue;
            }

            if (revents & (sys.POLL.IN | sys.POLL.OUT) != 0) {
                if (w.conns[i]) |*c| {
                    switch (c.state) {
                        .tls_handshaking => processTlsHandshake(w, c, i),
                        .http_reading => processHttpRead(w, c),
                        .h2_active => {
                            processH2Read(w, c);
                            // output the socket couldn't take yet goes out once it is writable
                            if (c.h2_session) |session| {
                                w.poll_fds[i].events = if (session.hasPendingOutput()) sys.POLL.IN | sys.POLL.OUT else sys.POLL.IN;
                            }
                        },
                        .ws_idle => processWsRead(w, c),
                        .closing => {},
                    }
                }
            }
        }

        closeIdleConnections(w);
        compactConnections(w);
        if (w.stats) |s| s.connections.set(w.n_fds - 1);
    }
}

// a client still reading a request (or still in the TLS handshake) that has
// been silent past the idle timeout is dropped. established WebSocket and
// HTTP/2 sessions are the application's business and are left alone
fn closeIdleConnections(w: *Worker) void {
    if (w.idle_timeout_ms <= 0) return;
    const now = platform.milliTimestamp();
    var i: usize = 1;
    while (i < w.n_fds) : (i += 1) {
        if (w.conns[i]) |*c| {
            if (c.state != .http_reading and c.state != .tls_handshaking) continue;
            if (now - c.last_activity_ms > w.idle_timeout_ms) c.state = .closing;
        }
    }
}

fn registerConnection(w: *Worker, server_conn: net.Server.Connection) void {
    if (w.n_fds >= MAX_CONNS + 1) {
        if (w.stats) |s| s.connections_dropped.add(1);
        server_conn.stream.close();
        return;
    }
    platform.setNonBlocking(server_conn.stream.handle, true) catch {
        server_conn.stream.close();
        return;
    };
    var ssl_ptr: ?*tls.SSL = null;
    var initial_state: ConnState = .http_reading;
    var poll_events: i16 = sys.POLL.IN;
    if (w.tls_ctx) |ctx| {
        ssl_ptr = tls.beginAccept(ctx, server_conn.stream.handle) orelse {
            server_conn.stream.close();
            return;
        };
        switch (tls.continueAccept(ssl_ptr.?)) {
            .complete => {},
            .want_read => {
                initial_state = .tls_handshaking;
                poll_events = sys.POLL.IN;
            },
            .want_write => {
                initial_state = .tls_handshaking;
                poll_events = sys.POLL.OUT;
            },
            .failed => {
                tls.shutdown(ssl_ptr.?);
                server_conn.stream.close();
                return;
            },
        }
    }
    var c = Connection.init(w.allocator, server_conn, ssl_ptr) catch {
        if (ssl_ptr) |s| tls.shutdown(s);
        server_conn.stream.close();
        return;
    };
    c.state = initial_state;
    const slot = w.n_fds;
    w.poll_fds[slot] = .{ .fd = c.fd, .events = poll_events, .revents = 0 };
    w.conns[slot] = c;
    w.n_fds += 1;
}

fn compactConnections(w: *Worker) void {
    var i: usize = 1;
    while (i < w.n_fds) {
        if (w.conns[i]) |*c| {
            if (c.state == .closing) {
                if (c.ws_obj) |ws_obj| {
                    ws_obj.set(w.allocator, "__ws_closed", .{ .bool = true }) catch {};
                    ws_obj.native.ptr = 0;
                    if (w.vm.functions.contains("ws_onClose")) {
                        _ = w.vm.callByName("ws_onClose", &.{Value{ .object = ws_obj }}) catch {};
                    }
                }
                if (c.h2_session) |session| session.submitGoaway();
                c.deinit(w.allocator);
                const last = w.n_fds - 1;
                if (i != last) {
                    w.poll_fds[i] = w.poll_fds[last];
                    w.conns[i] = w.conns[last];
                }
                w.conns[last] = null;
                w.poll_fds[last] = .{ .fd = no_socket, .events = 0, .revents = 0 };
                w.n_fds -= 1;
                continue;
            }
        }
        i += 1;
    }
}

fn shiftBuffer(c: *Connection, consumed: usize) void {
    if (consumed < c.buffered) {
        std.mem.copyForwards(u8, c.buf[0 .. c.buffered - consumed], c.buf[consumed..c.buffered]);
        c.buffered -= consumed;
    } else {
        c.buffered = 0;
    }
}

const ChunkedResult = struct { body_len: usize, raw_len: usize };

const ChunkedDecode = union(enum) { need_more, malformed, done: ChunkedResult };

// decodes in place. a chunk size that is not hex, exceeds the body limit, or
// would overflow the buffer arithmetic is malformed rather than a reason to
// keep waiting; chunk extensions after ';' are ignored
fn decodeChunkedBody(data: []u8) ChunkedDecode {
    var read_pos: usize = 0;
    var write_pos: usize = 0;

    while (read_pos < data.len) {
        const size_end = std.mem.indexOfPos(u8, data, read_pos, "\r\n") orelse return .need_more;
        var size_str: []const u8 = data[read_pos..size_end];
        if (std.mem.indexOfScalar(u8, size_str, ';')) |ext| size_str = size_str[0..ext];
        size_str = std.mem.trim(u8, size_str, " \t");
        if (size_str.len == 0 or size_str.len > 16) return .malformed;
        const chunk_len = std.fmt.parseInt(usize, size_str, 16) catch return .malformed;
        if (chunk_len > MAX_BODY_BYTES or write_pos + chunk_len > MAX_BODY_BYTES) return .malformed;

        if (chunk_len == 0) {
            const final_end = size_end + 2;
            if (final_end + 2 > data.len) return .need_more;
            if (!std.mem.eql(u8, data[final_end .. final_end + 2], "\r\n")) return .malformed;
            return .{ .done = .{ .body_len = write_pos, .raw_len = final_end + 2 } };
        }

        const chunk_start = size_end + 2;
        const chunk_end = chunk_start + chunk_len;
        if (chunk_end + 2 > data.len) return .need_more;
        if (!std.mem.eql(u8, data[chunk_end .. chunk_end + 2], "\r\n")) return .malformed;

        std.mem.copyForwards(u8, data[write_pos .. write_pos + chunk_len], data[chunk_start..chunk_end]);
        write_pos += chunk_len;
        read_pos = chunk_end + 2;
    }

    return .need_more;
}

const ContentLength = union(enum) { none, invalid, value: usize };

// RFC 9112: more than one Content-Length with differing values, or a value
// that is not a plain decimal, is a request the server must reject
fn contentLengthOf(req: *const Request) ContentLength {
    var found: ?usize = null;
    for (req.headers[0..req.header_count]) |h| {
        if (!std.ascii.eqlIgnoreCase(h.name, "Content-Length")) continue;
        const text = std.mem.trim(u8, h.value, " \t");
        if (text.len == 0 or text.len > 19) return .invalid;
        for (text) |ch| if (!std.ascii.isDigit(ch)) return .invalid;
        const n = std.fmt.parseInt(usize, text, 10) catch return .invalid;
        if (found) |prev| if (prev != n) return .invalid;
        found = n;
    }
    return if (found) |n| .{ .value = n } else .none;
}

fn rejectRequest(w: *Worker, c: *Connection, req: *const Request, code: i64, body: []const u8) void {
    const trace = beginTrace(w, req, c.bytes_out);
    writeResponse(c, code, "text/plain", null, body, false, false, w.allocator, trace.id_header) catch {};
    endTrace(w, &trace, req, "HTTP/1.1", c.addr_bytes, code, c.bytes_out);
    c.state = .closing;
}

// TLS handshake continuation

fn processTlsHandshake(w: *Worker, conn: *Connection, poll_idx: usize) void {
    const ssl = conn.ssl orelse {
        conn.state = .closing;
        return;
    };
    switch (tls.continueAccept(ssl)) {
        .complete => {
            if (tls.getAlpnProtocol(ssl) == .h2) {
                const session = w.allocator.create(h2.H2Session) catch {
                    conn.state = .closing;
                    return;
                };
                session.initSession(w.allocator, ssl, conn.fd) catch {
                    w.allocator.destroy(session);
                    conn.state = .closing;
                    return;
                };
                conn.h2_session = session;
                conn.state = .h2_active;
                session.flush() catch {
                    conn.state = .closing;
                };
            } else {
                conn.state = .http_reading;
            }
            w.poll_fds[poll_idx].events = sys.POLL.IN;
        },
        .want_read => w.poll_fds[poll_idx].events = sys.POLL.IN,
        .want_write => w.poll_fds[poll_idx].events = sys.POLL.OUT,
        .failed => conn.state = .closing,
    }
}

// HTTP processing

fn processHttpRead(w: *Worker, c: *Connection) void {
    const n = c.ioRead(c.buf[c.buffered..]) catch |err| {
        if (err == error.WouldBlock) return;
        c.state = .closing;
        return;
    };
    if (n == 0) {
        c.state = .closing;
        return;
    }
    c.buffered += n;
    c.last_activity_ms = platform.milliTimestamp();

    const raw = c.buf[0..c.buffered];
    const hdr_end_pos = std.mem.indexOf(u8, raw, "\r\n\r\n") orelse return;
    const header_end = hdr_end_pos + 4;

    var req = parseRequest(raw);

    const is_chunked = blk: {
        const te = req.getHeader("Transfer-Encoding") orelse break :blk false;
        break :blk std.mem.indexOf(u8, te, "chunked") != null;
    };

    var body_len: usize = 0;
    var consumed: usize = undefined;

    if (is_chunked) {
        const body_start = raw[header_end..c.buffered];
        const decoded_len = switch (decodeChunkedBody(body_start)) {
            .need_more => return,
            .malformed => return rejectRequest(w, c, &req, 400, "Malformed chunked body"),
            .done => |d| d,
        };
        body_len = decoded_len.body_len;
        consumed = header_end + decoded_len.raw_len;
        req.body = raw[header_end .. header_end + body_len];
    } else {
        switch (contentLengthOf(&req)) {
            .none => {},
            .invalid => return rejectRequest(w, c, &req, 400, "Invalid Content-Length"),
            .value => |declared| body_len = declared,
        }
        if (body_len > MAX_BODY_BYTES) return rejectRequest(w, c, &req, 413, "Request body too large");
        consumed = header_end + body_len;
        if (c.buffered < consumed) return;
    }

    const conn_hdr = req.getHeader("Connection");
    c.keep_alive = if (conn_hdr) |h| !std.ascii.eqlIgnoreCase(h, "close") else true;

    // websocket upgrade
    if (w.ws_enabled) {
        const upgrade_hdr = req.getHeader("Upgrade");
        if (upgrade_hdr != null and std.ascii.eqlIgnoreCase(upgrade_hdr.?, "websocket")) {
            const ws_key = req.getHeader("Sec-WebSocket-Key") orelse {
                c.state = .closing;
                return;
            };
            const ws_trace = beginTrace(w, &req, c.bytes_out);
            handleWsUpgrade(w, c, ws_key, ws_trace.id_header);
            endTrace(w, &ws_trace, &req, "HTTP/1.1", c.addr_bytes, if (c.state == .ws_idle) 101 else 500, c.bytes_out);
            shiftBuffer(c, consumed);
            return;
        }
    }

    const trace = beginTrace(w, &req, c.bytes_out);

    if (cli_server_routing) {
        var cli_dispatch: Dispatch = undefined;
        switch (cliServerRoute(w, c, &req, trace.id_header, &cli_dispatch)) {
            .sent => |status| {
                endTrace(w, &trace, &req, "HTTP/1.1", c.addr_bytes, status, c.bytes_out);
                shiftBuffer(c, consumed);
                if (!c.keep_alive) c.state = .closing;
                return;
            },
            .script => return runDispatch(w, c, &req, &trace, consumed, cli_dispatch),
        }
    }

    // static file
    if (tryServeStatic(w.allocator, c, w.doc_root, &req, c.keep_alive, trace.id_header)) |status| {
        endTrace(w, &trace, &req, "HTTP/1.1", c.addr_bytes, status, c.bytes_out);
        shiftBuffer(c, consumed);
        if (!c.keep_alive) c.state = .closing;
        return;
    }

    // PHP execution - php-fpm dispatch: an existing .php file runs directly,
    // anything else routes to the front-controller entry
    runDispatch(w, c, &req, &trace, consumed, resolveDispatch(w, &req));
}

fn runDispatch(w: *Worker, c: *Connection, req_in: *const Request, trace: *const Trace, consumed: usize, dispatch_in: Dispatch) void {
    var req = req_in.*;
    Umask.restore(w.umask);
    w.vm.reset();
    // php -S's names move into the request's strings, which live until the
    // next reset
    var dispatch = dispatch_in;
    if (dispatch.script_name) |name| {
        defer w.allocator.free(name);
        defer w.allocator.free(dispatch_in.path_info);
        dispatch.script_name = requestString(&w.vm, name);
        dispatch.path_info = requestString(&w.vm, dispatch_in.path_info) orelse "";
    }
    const mock_conn = net.Server.Connection{
        .stream = c.stream,
        .address = net.Address{ .in = .{ .sa = .{ .port = 0, .addr = c.addr_bytes, .zero = @as([8]u8, @splat(0)) } } },
    };
    populateSuperglobals(&w.vm, &req, mock_conn, w.port, if (w.env_snapshot) |*s| s else null, w.doc_root, dispatch, w.request_id.id()) catch |err| {
        logRequestError(w, "could not set up the request", @errorName(err));
        endTrace(w, trace, &req, "HTTP/1.1", c.addr_bytes, 500, c.bytes_out);
        c.state = .closing;
        return;
    };
    @import("stdlib/zlib_output.zig").requestStartup(&w.vm) catch {};

    w.vm.interpret(dispatch.result) catch |interp_err| {
        // exit() / die() is an orderly script exit, not a 500. flush
        // whatever was buffered + any headers/status the script set and
        // return like a normal response
        if (w.vm.exit_requested) {
            // fall through to the normal response-write path below
        } else if (w.vm.pending_exception != null) {
            // an uncaught exception is reported as php-fpm does: logged, shown
            // in the page per display_errors, and answered with a 500
            reportUncaught(w);
        } else {
            // include diagnostics so the harness can see WHY a 500 fired
            var err_buf: [4096]u8 = undefined;
            const exc_class: ?[]const u8 = if (w.vm.pending_exception) |ex|
                if (ex == .object) ex.object.class_name else null
            else
                null;
            const exc_msg: ?[]const u8 = if (w.vm.pending_exception) |ex|
                if (ex == .object) (if (ex.object.get("message") == .string) ex.object.get("message").string.bytes() else null) else null
            else
                null;
            const body: []const u8 = std.fmt.bufPrint(&err_buf, "500 Internal Server Error\nzig_err={s}\nerror_msg={s}\nexception={s}: {s}\n", .{
                @errorName(interp_err),
                w.vm.error_msg orelse "(none)",
                exc_class orelse "(none)",
                exc_msg orelse "(none)",
            }) catch "500 Internal Server Error";
            logRequestError(w, "request failed", @errorName(interp_err));
            writeResponse(c, 500, "text/plain", null, body, c.keep_alive, false, w.allocator, trace.id_header) catch {};
            endTrace(w, trace, &req, "HTTP/1.1", c.addr_bytes, 500, c.bytes_out);
            shiftBuffer(c, consumed);
            if (!c.keep_alive) c.state = .closing;
            return;
        }
    };

    // run user-registered shutdown callbacks before sending the response.
    // PHP calls these after script return regardless of how the script ended
    // (normal fall-off, exit(), or fatal). CLI mode runs them from main.zig;
    // serve mode never did, which meant WP / Laravel / Symfony shutdown hooks
    // (session save, cache flush, profiler stop, etc.) silently never fired
    // an uncaught exception from one is reported like the script's own
    @import("stdlib/session.zig").afterBailout(&w.vm);
    w.vm.runShutdownCallbacks() catch {
        if (w.vm.pending_exception != null) reportUncaught(w);
    };
    // php_request_shutdown then flushes every output buffer through its
    // handler (ob_gzhandler compresses the body here)
    @import("stdlib/output_control.zig").endAll(&w.vm) catch {
        if (w.vm.pending_exception != null) reportUncaught(w);
    };

    // the modules' RSHUTDOWN: an active session is written and closed
    @import("stdlib/session.zig").flushAtShutdown(&w.vm) catch {
        if (w.vm.pending_exception != null) reportUncaught(w);
    };
    @import("stdlib/session.zig").requestShutdown(&w.vm);
    w.vm.releaseAfterShutdown();
    @import("extension.zig").endRequest(&w.vm);
    @import("stdlib/syslog.zig").endRequest();

    const ct = http.responseContentType(&w.vm);
    const code = w.vm.response_code;
    const extra_headers = w.vm.response_headers;

    writeResponse(c, code, ct, extra_headers, w.vm.output.items, c.keep_alive, acceptsGzip(&req), w.allocator, trace.id_header) catch {};
    endTrace(w, trace, &req, "HTTP/1.1", c.addr_bytes, code, c.bytes_out);
    shiftBuffer(c, consumed);
    if (!c.keep_alive) c.state = .closing;
}

fn reportUncaught(w: *Worker) void {
    const vm = &w.vm;
    vm.dispatchUncaught();
    if (vm.pending_exception == null) return;
    logUncaught(w);
    if ((vm.error_reporting_level & 1) != 0) {
        const description = @import("stdlib/exceptions.zig").uncaughtDescription(vm, w.allocator);
        defer if (description) |text| w.allocator.free(text);
        if (vm.logErrorsEnabled()) {
            const log_copy = error_format.formatUncaught(w.allocator, vm, .log, description);
            defer w.allocator.free(log_copy);
            vm.writeLog(log_copy);
        }
        switch (vm.displayTarget()) {
            .none => {},
            .stdout => {
                const display_copy = error_format.formatUncaught(w.allocator, vm, .display, description);
                defer w.allocator.free(display_copy);
                vm.output.append(vm.allocator, '\n') catch {};
                vm.output.appendSlice(vm.allocator, display_copy) catch {};
            },
            .stderr => {
                const display_copy = error_format.formatUncaught(w.allocator, vm, .display, description);
                defer w.allocator.free(display_copy);
                _ = platform.write(std.Io.File.stderr(), display_copy) catch {};
            },
        }
    }
    // php_error_cb: only a response still at 200 whose error isn't displayed
    // becomes a 500 (a redirect set before the error stays a redirect)
    if (vm.response_code == 200 and vm.displayTarget() == .none) vm.response_code = 500;
}

// HTTP/2 processing

fn processH2Read(w: *Worker, conn: *Connection) void {
    const session = conn.h2_session orelse {
        conn.state = .closing;
        return;
    };

    session.flushBuffered() catch {
        conn.state = .closing;
        return;
    };

    const n = conn.ioRead(conn.buf[conn.buffered..]) catch |err| {
        if (err == error.WouldBlock) {
            // woken to write: send what the session still has
            session.flush() catch {
                conn.state = .closing;
            };
            return;
        }
        conn.state = .closing;
        return;
    };
    if (n == 0) {
        conn.state = .closing;
        return;
    }
    conn.buffered += n;

    const consumed = session.recv(conn.buf[0..conn.buffered]);
    if (consumed < 0) {
        conn.state = .closing;
        return;
    }
    const uconsumed: usize = @intCast(consumed);
    if (uconsumed > 0) shiftBuffer(conn, uconsumed);

    while (session.findCompletedStream()) |stream| {
        handleH2Request(w, conn, session, stream);
    }

    session.flush() catch {
        conn.state = .closing;
    };
}

fn handleH2Request(w: *Worker, conn: *Connection, session: *h2.H2Session, stream: *h2.H2Stream) void {
    const stream_id = stream.stream_id;

    // build Request from h2 stream
    var req = Request{
        .method = stream.method,
        .uri = stream.path,
        .path = stream.path,
        .query_string = "",
    };
    if (std.mem.indexOf(u8, stream.path, "?")) |q| {
        req.path = stream.path[0..q];
        req.query_string = stream.path[q + 1 ..];
    }
    for (stream.headers[0..stream.header_count], 0..) |hdr, i| {
        if (i < 64) {
            req.headers[i] = .{ .name = hdr.name, .value = hdr.value };
        }
    }
    req.header_count = stream.header_count;
    req.body = stream.body.items;

    const trace = beginTrace(w, &req, 0);
    const rid = w.request_id.id();

    // try static file
    if (w.doc_root.len > 0) {
        if (tryServeStaticH2(w.allocator, session, stream_id, w.doc_root, &req, rid)) |sent| {
            endTrace(w, &trace, &req, "HTTP/2.0", conn.addr_bytes, 200, sent);
            stream.resetRequest(w.allocator);
            return;
        }
    }

    // PHP execution - php-fpm dispatch (see HTTP/1.1 path)
    const dispatch = resolveDispatch(w, &req);
    Umask.restore(w.umask);
    w.vm.reset();
    const mock_conn = net.Server.Connection{
        .stream = conn.stream,
        .address = net.Address{ .in = .{ .sa = .{ .port = 0, .addr = conn.addr_bytes, .zero = @as([8]u8, @splat(0)) } } },
    };
    w.vm.response_headers_dropped = true;
    populateSuperglobals(&w.vm, &req, mock_conn, w.port, if (w.env_snapshot) |*s| s else null, w.doc_root, dispatch, rid) catch |err| {
        logRequestError(w, "could not set up the request", @errorName(err));
        session.submitResponse(stream_id, 500, "text/plain", "Internal Server Error", rid);
        endTrace(w, &trace, &req, "HTTP/2.0", conn.addr_bytes, 500, "Internal Server Error".len);
        stream.resetRequest(w.allocator);
        return;
    };
    // override SERVER_PROTOCOL for h2
    if (w.vm.request_vars.get("$_SERVER")) |sv| {
        if (sv == .array) sv.array.set(w.allocator, .{ .string = Value.String.borrowed("SERVER_PROTOCOL") }, .{ .string = Value.String.borrowed("HTTP/2.0") }) catch {};
    }
    // set Host from :authority if not already set by header
    if (stream.authority.len > 0) {
        if (w.vm.request_vars.get("$_SERVER")) |sv| {
            if (sv == .array) sv.array.set(w.allocator, .{ .string = Value.String.borrowed("HTTP_HOST") }, .{ .string = Value.String.borrowed(stream.authority) }) catch {};
        }
    }

    w.vm.interpret(dispatch.result) catch |interp_err| {
        if (w.vm.pending_exception != null) {
            reportUncaught(w);
        } else if (!w.vm.exit_requested) {
            logRequestError(w, "request failed", @errorName(interp_err));
            session.submitResponse(stream_id, 500, "text/plain", "Internal Server Error", rid);
            endTrace(w, &trace, &req, "HTTP/2.0", conn.addr_bytes, 500, "Internal Server Error".len);
            stream.resetRequest(w.allocator);
            return;
        }
    };

    @import("stdlib/session.zig").requestShutdown(&w.vm);
    w.vm.releaseAfterShutdown();
    @import("extension.zig").endRequest(&w.vm);
    @import("stdlib/syslog.zig").endRequest();

    const ct = http.responseContentType(&w.vm);
    const code: u16 = std.math.cast(u16, w.vm.response_code) orelse 200;

    session.submitResponse(stream_id, code, ct, w.vm.output.items, rid);
    endTrace(w, &trace, &req, "HTTP/2.0", conn.addr_bytes, code, w.vm.output.items.len);
    stream.resetRequest(w.allocator);
}

// the body size when the file was served, null when it is not a static file
fn tryServeStaticH2(allocator: Allocator, session: *h2.H2Session, stream_id: i32, doc_root: []const u8, req: *const Request, request_id: []const u8) ?usize {
    const path = req.path;
    if (std.mem.endsWith(u8, path, ".php")) return null;
    if (path.len <= 1) return null;
    const rel = if (path[0] == '/') path[1..] else path;
    if (rel.len == 0) return null;
    if (std.mem.indexOf(u8, rel, "..") != null) return null;

    const file_path = std.fs.path.join(allocator, &.{ doc_root, rel }) catch return null;
    defer allocator.free(file_path);
    const file = std.Io.Dir.cwd().openFile(platform.io, file_path, .{}) catch return null;
    defer file.close(platform.io);
    const stat = file.stat(platform.io) catch return null;
    if (stat.kind != .file) return null;

    const size: usize = @intCast(stat.size);
    if (size > 10 * 1024 * 1024) return null;

    const body = allocator.alloc(u8, size) catch return null;
    defer allocator.free(body);
    const bytes_read = platform.readAll(file, body) catch return null;

    const mime = mimeType(rel);
    session.submitResponse(stream_id, 200, mime, body[0..bytes_read], request_id);
    return bytes_read;
}

// WebSocket processing

fn handleWsUpgrade(w: *Worker, c: *Connection, ws_key: []const u8, id_header: []const u8) void {
    var accept_buf: [28]u8 = undefined;
    const accept = ws_proto.computeAcceptKey(ws_key, &accept_buf);
    ws_proto.writeHandshakeResponse(c, accept, id_header) catch {
        c.state = .closing;
        return;
    };

    if (!w.ws_initialized) {
        Umask.restore(w.umask);
        w.vm.reset();
        w.vm.interpret(w.result) catch {
            c.state = .closing;
            return;
        };
        w.ws_initialized = true;
    }

    const ws_obj = w.allocator.create(PhpObject) catch {
        c.state = .closing;
        return;
    };
    ws_obj.* = .{
        .class_name = "WebSocketConnection",
        .native = .{ .kind = .websocket, .ptr = NativeHandle.addr(c.ssl), .aux = @intCast(platform.socketToInt(c.fd)) },
    };
    ws_obj.set(w.allocator, "__ws_closed", .{ .bool = false }) catch {
        c.state = .closing;
        return;
    };
    w.vm.objects.append(w.vm.untracked, ws_obj) catch {
        c.state = .closing;
        return;
    };
    c.ws_obj = ws_obj;
    c.state = .ws_idle;
    c.buffered = 0;

    if (w.vm.functions.contains("ws_onOpen")) {
        _ = w.vm.callByName("ws_onOpen", &.{Value{ .object = ws_obj }}) catch {};
    }
}

fn processWsRead(w: *Worker, c: *Connection) void {
    const max_msg_size: usize = 1024 * 1024;

    const n = c.ioRead(c.buf[c.buffered..]) catch |err| {
        if (err == error.WouldBlock) return;
        c.state = .closing;
        return;
    };
    if (n == 0) {
        c.state = .closing;
        return;
    }
    c.buffered += n;

    // parse all complete frames from buffer, defer shift to end
    var consumed_total: usize = 0;
    while (true) {
        const remaining = c.buf[consumed_total..c.buffered];
        const parsed_opt = ws_proto.tryParseFrame(remaining, max_msg_size) catch {
            // protocol error or oversized message - close the connection
            ws_proto.writeCloseFrame(c, 1002) catch {};
            c.state = .closing;
            break;
        };
        const parsed = parsed_opt orelse break;

        switch (parsed.frame.opcode) {
            .text, .binary => {
                const data = w.allocator.dupe(u8, parsed.frame.payload) catch break;
                w.vm.strings.append(w.allocator, data) catch {
                    w.allocator.free(data);
                    break;
                };
                const ws_val = Value{ .object = c.ws_obj.? };
                _ = w.vm.callByName("ws_onMessage", &.{ ws_val, Value{ .string = Value.String.borrowed(data) } }) catch {};
            },
            .ping => {
                ws_proto.writeFrame(c, .pong, parsed.frame.payload) catch {
                    c.state = .closing;
                    break;
                };
            },
            .close => {
                ws_proto.writeCloseFrame(c, 1000) catch {};
                c.state = .closing;
                break;
            },
            .pong, .continuation => {},
            _ => {
                c.state = .closing;
                break;
            },
        }

        consumed_total += parsed.consumed;
    }

    if (consumed_total > 0) shiftBuffer(c, consumed_total);
}

// unchanged helper functions below

fn parseRequest(raw: []const u8) Request {
    var req = Request{ .raw = raw };
    const line_end = std.mem.indexOf(u8, raw, "\r\n") orelse raw.len;
    const line = raw[0..line_end];
    const method_end = std.mem.indexOf(u8, line, " ") orelse return req;
    req.method = line[0..method_end];
    const uri_start = method_end + 1;
    const uri_end = std.mem.indexOfPos(u8, line, uri_start, " ") orelse line.len;
    req.uri = line[uri_start..uri_end];
    if (std.mem.indexOf(u8, req.uri, "?")) |q| {
        req.path = req.uri[0..q];
        req.query_string = req.uri[q + 1 ..];
    } else {
        req.path = req.uri;
    }
    var pos = line_end + 2;
    while (pos < raw.len) {
        const hdr_end = std.mem.indexOfPos(u8, raw, pos, "\r\n") orelse break;
        if (hdr_end == pos) {
            pos = hdr_end + 2;
            break;
        }
        const hdr_line = raw[pos..hdr_end];
        if (std.mem.indexOf(u8, hdr_line, ": ")) |sep| {
            if (req.header_count < 64) {
                req.headers[req.header_count] = .{ .name = hdr_line[0..sep], .value = hdr_line[sep + 2 ..] };
                req.header_count += 1;
            }
        }
        pos = hdr_end + 2;
    }
    if (pos < raw.len) req.body = raw[pos..];
    return req;
}

fn populateSuperglobals(vm: *VM, req: *const Request, conn: net.Server.Connection, port: u16, env_snapshot: ?*const env.EnvSnapshot, doc_root: []const u8, dispatch: Dispatch, request_id: []const u8) !void {
    const script_filename = dispatch.script_filename;
    const front_controller = dispatch.front_controller;
    const a = vm.allocator;
    const server_arr = try vm.allocArray();

    try server_arr.set(a, .{ .string = Value.String.borrowed("REQUEST_METHOD") }, .{ .string = Value.String.borrowed(req.method) });
    try server_arr.set(a, .{ .string = Value.String.borrowed("REQUEST_URI") }, .{ .string = Value.String.borrowed(req.uri) });
    try server_arr.set(a, .{ .string = Value.String.borrowed("QUERY_STRING") }, .{ .string = Value.String.borrowed(req.query_string) });
    try server_arr.set(a, .{ .string = Value.String.borrowed("SERVER_PROTOCOL") }, .{ .string = Value.String.borrowed("HTTP/1.1") });
    var port_buf: [8]u8 = undefined;
    const port_str = std.fmt.bufPrint(&port_buf, "{d}", .{port}) catch "8080";
    try server_arr.set(a, .{ .string = Value.String.borrowed("SERVER_PORT") }, .{ .string = Value.String.borrowed(port_str) });
    // PHP-FPM behind apache/nginx with mod_rewrite (the conventional deploy
    // shape) sets SCRIPT_NAME to the front controller (e.g. /index.php) for
    // EVERY request, regardless of the URL the user hit. WordPress, Laravel,
    // Symfony all read this and would otherwise treat the URL itself as the
    // script - WP in particular runs its canonical_url logic and 301-redirects
    // when SCRIPT_NAME equals REQUEST_URI but doesn't end in index.php, which
    // bricks every request behind a Location-less redirect. match the deploy
    // shape: SCRIPT_NAME = /<basename of entry script>, SCRIPT_FILENAME = full
    // entry path, PHP_SELF = SCRIPT_NAME + PATH_INFO (which for rewritten URLs
    // is the request path - that's what apache writes too)
    var script_name: []const u8 = undefined;
    var php_self: []const u8 = undefined;
    var path_info: []const u8 = undefined;
    if (front_controller) {
        // rewritten front controller: SCRIPT_NAME = /<entry basename> for every
        // URL, PHP_SELF = SCRIPT_NAME + request path, PATH_INFO = request path
        const entry_base = std.fs.path.basename(script_filename);
        script_name = try std.fmt.allocPrint(a, "/{s}", .{entry_base});
        try vm.strings.append(a, script_name);
        php_self = try std.fmt.allocPrint(a, "{s}{s}", .{ script_name, req.path });
        try vm.strings.append(a, php_self);
        path_info = req.path;
    } else if (dispatch.script_name) |name| {
        // php -S: the script the path led to, and what followed it
        script_name = name;
        path_info = dispatch.path_info;
        php_self = try std.fmt.allocPrint(a, "{s}{s}", .{ script_name, path_info });
        try vm.strings.append(a, php_self);
    } else {
        // direct .php execution (php-fpm style): SCRIPT_NAME and PHP_SELF are the
        // request path to the script itself, no PATH_INFO. wp-login.php and other
        // standalone scripts read these and must NOT see the front-controller shape
        script_name = req.path;
        php_self = req.path;
        path_info = "";
    }
    try server_arr.set(a, .{ .string = Value.String.borrowed("SCRIPT_NAME") }, .{ .string = Value.String.borrowed(script_name) });
    try server_arr.set(a, .{ .string = Value.String.borrowed("SCRIPT_FILENAME") }, .{ .string = Value.String.borrowed(script_filename) });
    try server_arr.set(a, .{ .string = Value.String.borrowed("DOCUMENT_ROOT") }, .{ .string = Value.String.borrowed(doc_root) });
    try server_arr.set(a, .{ .string = Value.String.borrowed("PHP_SELF") }, .{ .string = Value.String.borrowed(php_self) });
    // php -S sets PATH_INFO only when the path went past the script
    if (dispatch.script_name == null or path_info.len > 0)
        try server_arr.set(a, .{ .string = Value.String.borrowed("PATH_INFO") }, .{ .string = Value.String.borrowed(path_info) });
    // SCRIPT_FILENAME + DOCUMENT_ROOT + GATEWAY_INTERFACE + SERVER_SOFTWARE -
    // WordPress / Symfony / Laravel all read these during request setup
    try server_arr.set(a, .{ .string = Value.String.borrowed("SERVER_SOFTWARE") }, .{ .string = Value.String.borrowed("zphp") });
    try server_arr.set(a, .{ .string = Value.String.borrowed("GATEWAY_INTERFACE") }, .{ .string = Value.String.borrowed("CGI/1.1") });
    try server_arr.set(a, .{ .string = Value.String.borrowed("SERVER_NAME") }, .{ .string = Value.String.borrowed("localhost") });
    try server_arr.set(a, .{ .string = Value.String.borrowed("HTTPS") }, .{ .string = Value.String.borrowed("") });
    try server_arr.set(a, .{ .string = Value.String.borrowed("REQUEST_SCHEME") }, .{ .string = Value.String.borrowed("http") });

    if (req.getHeader("Host")) |host| try server_arr.set(a, .{ .string = Value.String.borrowed("HTTP_HOST") }, .{ .string = Value.String.borrowed(host) });
    if (req.getHeader("User-Agent")) |ua| try server_arr.set(a, .{ .string = Value.String.borrowed("HTTP_USER_AGENT") }, .{ .string = Value.String.borrowed(ua) });
    if (req.getHeader("Content-Type")) |ct| try server_arr.set(a, .{ .string = Value.String.borrowed("CONTENT_TYPE") }, .{ .string = Value.String.borrowed(ct) });
    if (req.getHeader("Content-Length")) |cl| try server_arr.set(a, .{ .string = Value.String.borrowed("CONTENT_LENGTH") }, .{ .string = Value.String.borrowed(cl) });

    const addr_bytes = conn.address.in.sa.addr;
    var addr_buf: [16]u8 = undefined;
    const addr_str = std.fmt.bufPrint(&addr_buf, "{d}.{d}.{d}.{d}", .{
        @as(u8, @truncate(addr_bytes)),
        @as(u8, @truncate(addr_bytes >> 8)),
        @as(u8, @truncate(addr_bytes >> 16)),
        @as(u8, @truncate(addr_bytes >> 24)),
    }) catch "0.0.0.0";
    const addr_owned = try a.dupe(u8, addr_str);
    try vm.strings.append(a, addr_owned);
    try server_arr.set(a, .{ .string = Value.String.borrowed("REMOTE_ADDR") }, .{ .string = Value.String.borrowed(addr_owned) });
    // the worker owns the id's bytes until its next request, like the
    // connection buffer the other borrowed values point into
    if (request_id.len > 0) try server_arr.set(a, .{ .string = Value.String.borrowed("REQUEST_ID") }, .{ .string = Value.String.borrowed(request_id) });

    try vm.putRequestVar("$_SERVER", .{ .array = server_arr });

    const get_arr = try vm.allocArray();
    parseQueryString(a, vm, get_arr, req.query_string) catch {};
    try vm.putRequestVar("$_GET", .{ .array = get_arr });

    const post_arr = try vm.allocArray();

    const files_arr = try vm.allocArray();

    if (req.getHeader("Content-Type")) |ct| {
        if (std.mem.startsWith(u8, ct, "application/x-www-form-urlencoded")) {
            parseQueryString(a, vm, post_arr, req.body) catch {};
        } else if (std.mem.startsWith(u8, ct, "multipart/form-data")) {
            if (extractBoundary(ct)) |boundary| {
                parseMultipart(a, vm, req.body, boundary, post_arr, files_arr) catch {};
            }
        }
    }
    try vm.putRequestVar("$_POST", .{ .array = post_arr });
    try vm.putRequestVar("$_FILES", .{ .array = files_arr });

    const request_arr = try vm.allocArray();
    for (get_arr.entries.items) |entry| try request_arr.set(a, entry.key, entry.value);
    for (post_arr.entries.items) |entry| try request_arr.set(a, entry.key, entry.value);
    try vm.putRequestVar("$_REQUEST", .{ .array = request_arr });

    const cookie_arr = try vm.allocArray();
    if (req.getHeader("Cookie")) |cookies| parseCookies(a, vm, cookie_arr, cookies) catch {};
    try vm.putRequestVar("$_COOKIE", .{ .array = cookie_arr });

    try env.populateEnvSuperglobal(vm, a, env_snapshot);

    // raw body for php://input
    if (req.body.len > 0) {
        const body_copy = try a.dupe(u8, req.body);
        try vm.strings.append(a, body_copy);
        try vm.putRequestVar("__raw_body", .{ .string = Value.String.borrowed(body_copy) });
    }
}

fn parseQueryString(a: Allocator, vm: *VM, arr: *PhpArray, qs: []const u8) !void {
    if (qs.len == 0) return;
    var iter = std.mem.splitScalar(u8, qs, '&');
    while (iter.next()) |pair| {
        if (pair.len == 0) continue;
        if (std.mem.indexOf(u8, pair, "=")) |eq| {
            const key = try urlDecode(a, pair[0..eq]);
            try vm.strings.append(a, key);
            const val = try urlDecode(a, pair[eq + 1 ..]);
            try vm.strings.append(a, val);
            try arr.set(a, .{ .string = Value.String.borrowed(key) }, .{ .string = Value.String.borrowed(val) });
        } else {
            const key = try urlDecode(a, pair);
            try vm.strings.append(a, key);
            try arr.set(a, .{ .string = Value.String.borrowed(key) }, .{ .string = Value.String.borrowed("") });
        }
    }
}

fn parseCookies(a: Allocator, vm: *VM, arr: *PhpArray, cookies: []const u8) !void {
    var iter = std.mem.splitSequence(u8, cookies, "; ");
    while (iter.next()) |pair| {
        if (std.mem.indexOf(u8, pair, "=")) |eq| {
            const key = try a.dupe(u8, pair[0..eq]);
            try vm.strings.append(a, key);
            const val = try a.dupe(u8, pair[eq + 1 ..]);
            try vm.strings.append(a, val);
            try arr.set(a, .{ .string = Value.String.borrowed(key) }, .{ .string = Value.String.borrowed(val) });
        }
    }
}

fn extractBoundary(ct: []const u8) ?[]const u8 {
    const marker = "boundary=";
    const pos = std.mem.indexOf(u8, ct, marker) orelse return null;
    const start = pos + marker.len;
    if (start >= ct.len) return null;
    const rest = ct[start..];
    if (rest.len > 0 and rest[0] == '"') {
        const end = std.mem.indexOfPos(u8, rest, 1, "\"") orelse return null;
        return rest[1..end];
    }
    if (std.mem.indexOfScalar(u8, rest, ';')) |end| return rest[0..end];
    return std.mem.trimEnd(u8, rest, " \t\r\n");
}

fn parseMultipart(a: Allocator, vm: *VM, body: []const u8, boundary: []const u8, post_arr: *PhpArray, files_arr: *PhpArray) !void {
    const delim = try std.mem.concat(a, u8, &.{ "--", boundary });
    defer a.free(delim);

    var pos: usize = 0;
    // skip preamble - find first boundary
    pos = (std.mem.indexOf(u8, body, delim) orelse return) + delim.len;
    if (pos + 2 <= body.len and body[pos] == '\r' and body[pos + 1] == '\n') pos += 2;

    while (pos < body.len) {
        const next = std.mem.indexOfPos(u8, body, pos, delim) orelse break;
        // part data ends 2 bytes before boundary (the \r\n before delimiter)
        const part_end = if (next >= 2) next - 2 else next;
        const part = body[pos..part_end];

        // parse part headers
        const hdr_end_pos = std.mem.indexOf(u8, part, "\r\n\r\n") orelse {
            pos = next + delim.len + 2;
            continue;
        };
        const headers = part[0..hdr_end_pos];
        const part_body = part[hdr_end_pos + 4 ..];

        const disposition = findPartHeader(headers, "Content-Disposition") orelse {
            pos = next + delim.len + 2;
            continue;
        };

        const name = extractParam(disposition, "name") orelse {
            pos = next + delim.len + 2;
            continue;
        };

        const name_owned = try a.dupe(u8, name);
        try vm.strings.append(a, name_owned);

        if (extractParam(disposition, "filename")) |filename| {
            const part_ct = findPartHeader(headers, "Content-Type") orelse "application/octet-stream";

            const file_entry = try vm.allocArray();

            const fname = try a.dupe(u8, filename);
            try vm.strings.append(a, fname);
            try file_entry.set(a, .{ .string = Value.String.borrowed("name") }, .{ .string = Value.String.borrowed(fname) });

            const mime = try a.dupe(u8, part_ct);
            try vm.strings.append(a, mime);
            try file_entry.set(a, .{ .string = Value.String.borrowed("type") }, .{ .string = Value.String.borrowed(mime) });

            try file_entry.set(a, .{ .string = Value.String.borrowed("size") }, .{ .int = @intCast(part_body.len) });
            try file_entry.set(a, .{ .string = Value.String.borrowed("error") }, .{ .int = 0 });

            // write to temp file
            const tmp_path = writeTempFile(a, part_body) catch blk: {
                try file_entry.set(a, .{ .string = Value.String.borrowed("error") }, .{ .int = 6 }); // UPLOAD_ERR_NO_TMP_DIR
                break :blk try a.dupe(u8, "");
            };
            try vm.strings.append(a, tmp_path);
            try file_entry.set(a, .{ .string = Value.String.borrowed("tmp_name") }, .{ .string = Value.String.borrowed(tmp_path) });

            try files_arr.set(a, .{ .string = Value.String.borrowed(name_owned) }, .{ .array = file_entry });
        } else {
            const val = try a.dupe(u8, part_body);
            try vm.strings.append(a, val);
            try post_arr.set(a, .{ .string = Value.String.borrowed(name_owned) }, .{ .string = Value.String.borrowed(val) });
        }

        // advance past delimiter
        pos = next + delim.len;
        if (pos + 2 <= body.len and body[pos] == '-' and body[pos + 1] == '-') break;
        if (pos + 2 <= body.len and body[pos] == '\r' and body[pos + 1] == '\n') pos += 2;
    }
}

fn findPartHeader(headers: []const u8, name: []const u8) ?[]const u8 {
    var iter = std.mem.splitSequence(u8, headers, "\r\n");
    while (iter.next()) |line| {
        const sep = std.mem.indexOf(u8, line, ": ") orelse continue;
        if (std.ascii.eqlIgnoreCase(line[0..sep], name)) return line[sep + 2 ..];
    }
    return null;
}

fn extractParam(header: []const u8, name: []const u8) ?[]const u8 {
    // look for name="value" pattern
    var search_buf: [64]u8 = undefined;
    const needle = std.fmt.bufPrint(&search_buf, "{s}=\"", .{name}) catch return null;
    const start = (std.mem.indexOf(u8, header, needle) orelse return null) + needle.len;
    const end = std.mem.indexOfPos(u8, header, start, "\"") orelse return null;
    return header[start..end];
}

fn uploadTempPath(a: Allocator) ![]const u8 {
    const dir = platform.tempDir();
    const sep = if (dir.len > 0 and platform.isSep(dir[dir.len - 1])) "" else platform.sep_str;
    return std.fmt.allocPrint(a, "{s}{s}zphp_upload_{x:0>16}", .{ dir, sep, platform.random.int(u64) });
}

const UploadTempFile = struct { path: []const u8, file: std.Io.File };

fn createUploadTempFile(a: Allocator) !UploadTempFile {
    var attempts: usize = 0;
    while (attempts < 64) : (attempts += 1) {
        const path = try uploadTempPath(a);
        const file = std.Io.Dir.cwd().createFile(platform.io, path, .{ .exclusive = true, .permissions = platform.permissionsFromMode(0o600) }) catch |err| {
            a.free(path);
            if (err == error.PathAlreadyExists) continue;
            return error.TempFileCreation;
        };
        return .{ .path = path, .file = file };
    }
    return error.TempFileCreation;
}

fn writeTempFile(a: Allocator, data: []const u8) ![]const u8 {
    const temp = try createUploadTempFile(a);
    const written = platform.writeAll(temp.file, data);
    temp.file.close(platform.io);
    written catch {
        std.Io.Dir.cwd().deleteFile(platform.io, temp.path) catch {};
        a.free(temp.path);
        return error.TempFileWrite;
    };
    return temp.path;
}

fn urlDecode(a: Allocator, input: []const u8) ![]const u8 {
    var buf = std.ArrayListUnmanaged(u8).empty;
    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '%' and i + 2 < input.len) {
            const hi = std.fmt.charToDigit(input[i + 1], 16) catch {
                try buf.append(a, input[i]);
                i += 1;
                continue;
            };
            const lo = std.fmt.charToDigit(input[i + 2], 16) catch {
                try buf.append(a, input[i]);
                i += 1;
                continue;
            };
            try buf.append(a, hi * 16 + lo);
            i += 3;
        } else if (input[i] == '+') {
            try buf.append(a, ' ');
            i += 1;
        } else {
            try buf.append(a, input[i]);
            i += 1;
        }
    }
    return buf.toOwnedSlice(a);
}

// the status sent when the path was a static file, null when it was not
fn tryServeStatic(allocator: Allocator, conn: *Connection, doc_root: []const u8, req: *const Request, keep_alive: bool, id_header: []const u8) ?u16 {
    const path = req.path;
    if (std.mem.endsWith(u8, path, ".php")) return null;
    if (path.len <= 1) return null;
    const rel = if (path.len > 0 and path[0] == '/') path[1..] else path;
    if (rel.len == 0) return null;
    if (std.mem.indexOf(u8, rel, "..") != null) return null;

    const file_path = std.fs.path.join(allocator, &.{ doc_root, rel }) catch return null;
    defer allocator.free(file_path);
    const file = std.Io.Dir.cwd().openFile(platform.io, file_path, .{}) catch return null;
    defer file.close(platform.io);
    const stat = file.stat(platform.io) catch return null;
    if (stat.kind != .file) return null;

    const size = stat.size;
    const mime = mimeType(rel);

    var etag_buf: [64]u8 = undefined;
    const mtime_s: u64 = @intCast(@divFloor(stat.mtime.nanoseconds, 1_000_000_000));
    const etag = std.fmt.bufPrint(&etag_buf, "\"{x}-{x}\"", .{ size, mtime_s }) catch return null;

    if (req.getHeader("If-None-Match")) |inm| {
        if (std.mem.eql(u8, inm, etag)) {
            const conn_val = if (keep_alive) "keep-alive" else "close";
            var hdr_buf: [512]u8 = undefined;
            const hdr = std.fmt.bufPrint(&hdr_buf, "HTTP/1.1 304 Not Modified\r\nETag: {s}\r\n{s}Connection: {s}\r\n\r\n", .{ etag, id_header, conn_val }) catch return null;
            conn.writeAll(hdr) catch return null;
            return 304;
        }
    }

    const conn_val = if (keep_alive) "keep-alive" else "close";
    const use_gzip = acceptsGzip(req) and isCompressible(mime) and size <= 1024 * 1024;

    if (use_gzip) {
        const raw = allocator.alloc(u8, size) catch return null;
        defer allocator.free(raw);
        const bytes_read = platform.readAll(file, raw) catch return null;
        if (gzipCompress(allocator, raw[0..bytes_read])) |compressed| {
            defer allocator.free(compressed);
            var hdr_buf: [512]u8 = undefined;
            const hdr = std.fmt.bufPrint(&hdr_buf, "HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nContent-Encoding: gzip\r\nETag: {s}\r\nCache-Control: public, max-age=3600\r\nVary: Accept-Encoding\r\n{s}Connection: {s}\r\n\r\n", .{ mime, compressed.len, etag, id_header, conn_val }) catch return null;
            conn.writeAll(hdr) catch return null;
            conn.writeAll(compressed) catch return 200;
            return 200;
        }
    }

    var hdr_buf: [512]u8 = undefined;
    const hdr = std.fmt.bufPrint(&hdr_buf, "HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nETag: {s}\r\nCache-Control: public, max-age=3600\r\n{s}Connection: {s}\r\n\r\n", .{ mime, size, etag, id_header, conn_val }) catch return null;
    conn.writeAll(hdr) catch return null;

    var fbuf: [32768]u8 = undefined;
    var remaining: u64 = size;
    while (remaining > 0) {
        const to_read = @min(remaining, fbuf.len);
        const nr = platform.read(file, fbuf[0..to_read]) catch return 200;
        if (nr == 0) break;
        conn.writeAll(fbuf[0..nr]) catch return 200;
        remaining -= nr;
    }
    return 200;
}

fn mimeType(path: []const u8) []const u8 {
    const ext = std.fs.path.extension(path);
    if (ext.len == 0) return "application/octet-stream";
    if (std.mem.eql(u8, ext, ".html") or std.mem.eql(u8, ext, ".htm")) return "text/html; charset=utf-8";
    if (std.mem.eql(u8, ext, ".css")) return "text/css; charset=utf-8";
    if (std.mem.eql(u8, ext, ".js") or std.mem.eql(u8, ext, ".mjs")) return "application/javascript; charset=utf-8";
    if (std.mem.eql(u8, ext, ".json")) return "application/json; charset=utf-8";
    if (std.mem.eql(u8, ext, ".xml")) return "application/xml; charset=utf-8";
    if (std.mem.eql(u8, ext, ".txt")) return "text/plain; charset=utf-8";
    if (std.mem.eql(u8, ext, ".csv")) return "text/csv; charset=utf-8";
    if (std.mem.eql(u8, ext, ".png")) return "image/png";
    if (std.mem.eql(u8, ext, ".jpg") or std.mem.eql(u8, ext, ".jpeg")) return "image/jpeg";
    if (std.mem.eql(u8, ext, ".gif")) return "image/gif";
    if (std.mem.eql(u8, ext, ".svg")) return "image/svg+xml";
    if (std.mem.eql(u8, ext, ".ico")) return "image/x-icon";
    if (std.mem.eql(u8, ext, ".webp")) return "image/webp";
    if (std.mem.eql(u8, ext, ".avif")) return "image/avif";
    if (std.mem.eql(u8, ext, ".woff")) return "font/woff";
    if (std.mem.eql(u8, ext, ".woff2")) return "font/woff2";
    if (std.mem.eql(u8, ext, ".ttf")) return "font/ttf";
    if (std.mem.eql(u8, ext, ".otf")) return "font/otf";
    if (std.mem.eql(u8, ext, ".pdf")) return "application/pdf";
    if (std.mem.eql(u8, ext, ".zip")) return "application/zip";
    if (std.mem.eql(u8, ext, ".wasm")) return "application/wasm";
    if (std.mem.eql(u8, ext, ".map")) return "application/json";
    return "application/octet-stream";
}

fn statusText(code: i64, buf: *[32]u8) []const u8 {
    return switch (code) {
        200 => "200 OK",
        201 => "201 Created",
        202 => "202 Accepted",
        203 => "203 Non-Authoritative Information",
        204 => "204 No Content",
        301 => "301 Moved Permanently",
        302 => "302 Found",
        303 => "303 See Other",
        304 => "304 Not Modified",
        307 => "307 Temporary Redirect",
        308 => "308 Permanent Redirect",
        400 => "400 Bad Request",
        401 => "401 Unauthorized",
        403 => "403 Forbidden",
        404 => "404 Not Found",
        405 => "405 Method Not Allowed",
        409 => "409 Conflict",
        413 => "413 Content Too Large",
        422 => "422 Unprocessable Entity",
        429 => "429 Too Many Requests",
        500 => "500 Internal Server Error",
        502 => "502 Bad Gateway",
        503 => "503 Service Unavailable",
        else => std.fmt.bufPrint(buf, "{d} Unknown", .{code}) catch "500 Internal Server Error",
    };
}

// id_header is the server's X-Request-Id line, or empty; a request id the
// application sets with header() takes its place
fn writeResponse(conn: *Connection, code: i64, content_type: []const u8, extra_headers: ?*PhpArray, body: []const u8, keep_alive: bool, use_gzip: bool, allocator: Allocator, id_header: []const u8) !void {
    var app_set_id = false;
    var status_buf: [32]u8 = undefined;
    const status_text = statusText(code, &status_buf);

    // a body the script encoded itself (ob_gzhandler) is sent as it is
    const compressed = if (use_gzip and body.len > 0 and isCompressible(content_type) and !hasHeader(extra_headers, "Content-Encoding")) gzipCompress(allocator, body) else null;
    defer if (compressed) |c| allocator.free(c);

    const actual_body = if (compressed) |c| c else body;
    var hdr_buf: [4096]u8 = undefined;
    var pos: usize = 0;
    const conn_val = if (keep_alive) "keep-alive" else "close";
    const base = std.fmt.bufPrint(&hdr_buf, "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nConnection: {s}\r\n", .{ status_text, content_type, actual_body.len, conn_val }) catch return;
    pos = base.len;

    if (compressed != null) {
        // ob_gzhandler sends its own Vary when the request named no coding
        // it knows
        const enc_hdr = if (varyNamesAcceptEncoding(extra_headers)) "Content-Encoding: gzip\r\n" else "Content-Encoding: gzip\r\nVary: Accept-Encoding\r\n";
        if (pos + enc_hdr.len < hdr_buf.len) {
            @memcpy(hdr_buf[pos .. pos + enc_hdr.len], enc_hdr);
            pos += enc_hdr.len;
        }
    }

    if (extra_headers) |hdrs| {
        for (hdrs.entries.items) |entry| {
            if (entry.value == .string) {
                const hdr = entry.value.string.bytes();
                // Content-Type is already in the base headers above
                if (http.isContentTypeHeader(hdr)) continue;
                // so is the body's real length: a script's own Content-Length
                // would be a second one (and wrong once the body is gzipped)
                if (std.ascii.startsWithIgnoreCase(hdr, "content-length:")) continue;
                // header("HTTP/1.1 N ...") is PHP's way to set the status code,
                // NOT a real header. PHP keeps it in headers_list (so user code
                // can introspect) but does not emit it on the wire - the wire
                // status line comes from the response code, period. emitting
                // an HTTP/1.1 line mid-response confuses every HTTP parser
                // (curl truncates the rest of the headers at that point)
                if (std.mem.startsWith(u8, hdr, "HTTP/")) continue;
                if (std.mem.indexOfScalar(u8, hdr, '\r') != null or std.mem.indexOfScalar(u8, hdr, '\n') != null) continue;
                if (pos + hdr.len + 2 < hdr_buf.len) {
                    @memcpy(hdr_buf[pos .. pos + hdr.len], hdr);
                    pos += hdr.len;
                    hdr_buf[pos] = '\r';
                    hdr_buf[pos + 1] = '\n';
                    pos += 2;
                    if (id_header.len > 0 and std.ascii.startsWithIgnoreCase(hdr, "x-request-id:")) app_set_id = true;
                }
            }
        }
    }

    if (id_header.len > 0 and !app_set_id and pos + id_header.len < hdr_buf.len) {
        @memcpy(hdr_buf[pos .. pos + id_header.len], id_header);
        pos += id_header.len;
    }

    if (pos + 2 <= hdr_buf.len) {
        hdr_buf[pos] = '\r';
        hdr_buf[pos + 1] = '\n';
        pos += 2;
    }
    conn.writeAll(hdr_buf[0..pos]) catch return;
    if (actual_body.len > 0) conn.writeAll(actual_body) catch return;
}

fn hasHeader(headers: ?*PhpArray, name: []const u8) bool {
    const arr = headers orelse return false;
    for (arr.entries.items) |entry| {
        if (entry.value != .string) continue;
        const hdr = entry.value.string.bytes();
        if (hdr.len > name.len and hdr[name.len] == ':' and std.ascii.eqlIgnoreCase(hdr[0..name.len], name)) return true;
    }
    return false;
}

fn varyNamesAcceptEncoding(headers: ?*PhpArray) bool {
    const arr = headers orelse return false;
    for (arr.entries.items) |entry| {
        if (entry.value != .string) continue;
        const hdr = entry.value.string.bytes();
        if (!std.ascii.startsWithIgnoreCase(hdr, "vary:")) continue;
        if (std.ascii.findIgnoreCase(hdr["vary:".len..], "accept-encoding") != null) return true;
    }
    return false;
}

fn acceptsGzip(req: *const Request) bool {
    const enc = req.getHeader("Accept-Encoding") orelse return false;
    return std.mem.indexOf(u8, enc, "gzip") != null;
}

fn isCompressible(mime: []const u8) bool {
    return std.mem.startsWith(u8, mime, "text/") or
        std.mem.startsWith(u8, mime, "application/javascript") or
        std.mem.startsWith(u8, mime, "application/json") or
        std.mem.startsWith(u8, mime, "application/xml") or
        std.mem.startsWith(u8, mime, "image/svg+xml");
}

fn gzipCompress(allocator: Allocator, input: []const u8) ?[]u8 {
    if (input.len == 0) return null;
    const bound: usize = @intCast(zlib.compressBound(@intCast(input.len)));
    const out = allocator.alloc(u8, bound) catch return null;

    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.deflateInit2(&stream, zlib.Z_DEFAULT_COMPRESSION, zlib.Z_DEFLATED, 15 + 16, 8, zlib.Z_DEFAULT_STRATEGY) != zlib.Z_OK) {
        allocator.free(out);
        return null;
    }

    stream.next_in = @constCast(input.ptr);
    stream.avail_in = @intCast(input.len);
    stream.next_out = out.ptr;
    stream.avail_out = @intCast(out.len);

    const rc = zlib.deflate(&stream, zlib.Z_FINISH);
    _ = zlib.deflateEnd(&stream);

    if (rc != zlib.Z_STREAM_END) {
        allocator.free(out);
        return null;
    }

    const compressed_len = out.len - stream.avail_out;
    if (compressed_len >= input.len) {
        allocator.free(out);
        return null;
    }

    if (allocator.resize(out, compressed_len)) return out[0..compressed_len];
    const exact = allocator.alloc(u8, compressed_len) catch {
        allocator.free(out);
        return null;
    };
    @memcpy(exact, out[0..compressed_len]);
    allocator.free(out);
    return exact;
}

// the address `-S host:port` listens on: an ip literal, or localhost
fn cliServerAddress(host: []const u8, port: u16) net.Address {
    if (std.ascii.eqlIgnoreCase(host, "localhost")) return net.Address.initIp4(.{ 127, 0, 0, 1 }, port);
    const bare = if (host.len > 2 and host[0] == '[' and host[host.len - 1] == ']') host[1 .. host.len - 1] else host;
    return net.Address.parseIp(bare, port) catch {
        writeStderr("Failed to listen on ") catch {};
        writeStderr(host) catch {};
        writeStderr(" (reason: Address not available)\n") catch {};
        std.process.exit(1);
    };
}

// php's cli server banner, which tools (and php's own tests) wait for
fn announceCliServer(host: []const u8, port: u16) !void {
    const secs = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(@divFloor(platform.milliTimestamp(), 1000), 0)) };
    const epoch_day = secs.getEpochDay();
    const year_day = epoch_day.calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_secs = secs.getDaySeconds();
    const days = [_][]const u8{ "Thu", "Fri", "Sat", "Sun", "Mon", "Tue", "Wed" };
    const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    var buf: [256]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "[{s} {s} {d:0>2} {d:0>2}:{d:0>2}:{d:0>2} {d}] PHP {s} Development Server (http://{s}:{d}) started\n", .{
        days[@intCast(@mod(epoch_day.day, 7))],
        months[month_day.month.numeric() - 1],
        month_day.day_index + 1,
        day_secs.getHoursIntoDay(),
        day_secs.getMinutesIntoHour(),
        day_secs.getSecondsIntoMinute(),
        year_day.year,
        @import("php_version.zig").string,
        host,
        port,
    }) catch return;
    try writeStderr(line);
}

fn writeStderr(msg: []const u8) !void {
    try platform.writeAll(std.Io.File.stderr(), msg);
}

test "worker startup keeps only the workers that came up and stops cleanly" {
    const testing = std.testing;
    var ast = try parser.parse(testing.allocator, "<?php echo 1;");
    defer ast.deinit();
    var result = try compiler.compileWithPath(&ast, testing.allocator, "serve_test.php");
    defer result.deinit();
    var workers: [2]Worker = undefined;
    var threads: [2]std.Thread = undefined;

    var probe = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = std.math.maxInt(usize) });
    queue.reset();
    const all = try startWorkers(probe.allocator(), &workers, &threads, &result, ".", 0, false, null, 0);
    try testing.expectEqual(@as(usize, 2), all);
    stopWorkers(workers[0..all], threads[0..all]);
    const per_worker = probe.alloc_index / 2;

    // the first allocation of the second worker: its VM never gets past
    // the first registration, so only the slot bookkeeping is under test
    var partial = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = per_worker });
    queue.reset();
    const some = try startWorkers(partial.allocator(), &workers, &threads, &result, ".", 0, false, null, 0);
    try testing.expectEqual(@as(usize, 1), some);
    stopWorkers(workers[0..some], threads[0..some]);

    var none = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = 0 });
    queue.reset();
    try testing.expectError(error.NoWorkersStarted, startWorkers(none.allocator(), &workers, &threads, &result, ".", 0, false, null, 0));
}
