const output_control = @import("stdlib/output_control.zig");
const std = @import("std");
const platform = @import("platform.zig");
const parser = @import("pipeline/parser.zig");
const compiler = @import("pipeline/compiler.zig");
const multibyte = @import("pipeline/multibyte.zig");
const runtime_value = @import("runtime/value.zig");
const VM = @import("runtime/vm.zig").VM;
const includes = @import("runtime/includes.zig");
const bundle = @import("bundle.zig");
const exceptions = @import("stdlib/exceptions.zig");
const pack = @import("pack.zig");
const Value = runtime_value.Value;
const CompileResult = @import("pipeline/compiler.zig").CompileResult;
const extension = @import("extension.zig");
const ini_config = @import("ini_config.zig");

comptime {
    if (platform.is_windows) @export(&platform.fcntlStub, .{ .name = "fcntl" });
    _ = @import("runtime/shared_exports.zig");
}
const bytecode_format = @import("bytecode_format.zig");
const error_format = @import("error_format.zig");

const max_source_size = 1024 * 1024 * 64;

// debug builds keep the checked allocator so the test suites report leaks
// and double frees; release builds use the retaining allocator, because the
// checked one hands every freed bucket back to the kernel and string churn
// turns into mmap/munmap
const release_allocator = @import("builtin").mode != .debug;

pub fn main(init: std.process.Init.Minimal) !void {
    // like php's cli: a peer closing a socket or pipe fails the write with
    // EPIPE instead of killing the process
    if (!platform.is_windows) {
        const ignore = std.posix.Sigaction{ .handler = .{ .handler = std.posix.SIG.IGN }, .mask = std.posix.sigemptyset(), .flags = 0 };
        std.posix.sigaction(std.posix.SIG.PIPE, &ignore, null);
    }
    @import("stdlib/locale.zig").resetCtype();
    var gpa: std.heap.DebugAllocator(.{}) = .init;
    defer if (!release_allocator) {
        _ = gpa.deinit();
    };
    const allocator = if (release_allocator) std.heap.smp_allocator else gpa.allocator();

    var threaded: std.Io.Threaded = .init(allocator, .{ .environ = init.environ });
    defer threaded.deinit();
    platform.io = threaded.io();

    var args_arena = std.heap.ArenaAllocator.init(allocator);
    defer args_arena.deinit();
    const raw_args = try init.args.toSlice(args_arena.allocator());

    extension.loadStatic();

    if (try mountBundle(allocator)) |packed_app| {
        bundle.active = packed_app;
        defer {
            bundle.active = null;
            packed_app.deinit();
        }
        try runBundled(allocator, packed_app, raw_args[0], if (raw_args.len > 1) raw_args[1..] else &.{});
        return;
    }

    const args = try loadStartupFlags(allocator, raw_args);
    defer allocator.free(args);

    if (args.len < 2) {
        // php's options with no script after them: the script is stdin
        if (raw_args.len >= 2) return runStdin(allocator, &.{});
        try writeStdout("zphp 0.10.0\n");
        return;
    }

    try dispatch(allocator, args);
}

// `zphp [--extension=PATH]... [--ini=PATH] [-d name=value]... <command> ...`
// loads dynamic extensions and the ini file before any VM exists. the ini
// file comes from --ini, ZPHP_INI, or php.ini in the working directory; its
// extension= lines load after the flags, -d definitions apply last, then
// ZPHP_EXTENSION_DIR adds every library in that directory. returns the args
// with the flags removed
fn loadStartupFlags(allocator: std.mem.Allocator, raw_args: []const []const u8) ![]const []const u8 {
    var args = std.ArrayListUnmanaged([]const u8).empty;
    errdefer args.deinit(allocator);
    var defines = std.ArrayListUnmanaged([]const u8).empty;
    defer defines.deinit(allocator);
    var ini_path: ?[]const u8 = null;
    var skip_ini = false;
    try args.append(allocator, raw_args[0]);
    var i: usize = 1;
    while (i < raw_args.len) : (i += 1) {
        const arg = raw_args[i];
        if (std.mem.startsWith(u8, arg, "--extension=")) {
            extension.loadDynamic(arg["--extension=".len..]);
        } else if (std.mem.eql(u8, arg, "--extension")) {
            i += 1;
            extension.loadDynamic(try flagValue(raw_args, i, "usage: zphp --extension=PATH <command>\n"));
        } else if (std.mem.startsWith(u8, arg, "--ini=")) {
            ini_path = arg["--ini=".len..];
        } else if (std.mem.eql(u8, arg, "--ini")) {
            i += 1;
            ini_path = try flagValue(raw_args, i, "usage: zphp --ini=PATH <command>\n");
        } else if (std.mem.eql(u8, arg, "-c")) {
            // php's spelling of --ini, as tools that re-launch PHP_BINARY pass it
            i += 1;
            ini_path = try flagValue(raw_args, i, "usage: zphp -c PATH <command>\n");
        } else if (std.mem.startsWith(u8, arg, "-c") and arg.len > 2) {
            ini_path = arg[2..];
        } else if (std.mem.eql(u8, arg, "-n") or std.mem.eql(u8, arg, "--no-php-ini")) {
            skip_ini = true;
        } else if (std.mem.eql(u8, arg, "-q")) {
            // php's quiet mode drops cgi headers, which the cli never prints
        } else if (std.mem.eql(u8, arg, "-e")) {
            // php's extended information for debuggers changes nothing a
            // script sees
        } else if (std.mem.eql(u8, arg, "-f")) {
            i += 1;
            try args.append(allocator, "run");
            try args.append(allocator, try flagValue(raw_args, i, "usage: zphp -f FILE [args]\n"));
            // php's option parsing ends at a "--" right after the file,
            // which the script's arguments don't include
            if (i + 1 < raw_args.len and std.mem.eql(u8, raw_args[i + 1], "--")) i += 1;
            if (i + 1 < raw_args.len) try args.appendSlice(allocator, raw_args[i + 1 ..]);
            break;
        } else if (std.mem.eql(u8, arg, "-S")) {
            i += 1;
            cli_server_address = try flagValue(raw_args, i, "usage: zphp -S <addr>:<port> [-t docroot] [router]\n");
        } else if (std.mem.startsWith(u8, arg, "-S") and arg.len > 2) {
            cli_server_address = arg[2..];
        } else if (std.mem.eql(u8, arg, "-t")) {
            i += 1;
            cli_server_docroot = try flagValue(raw_args, i, "usage: zphp -S <addr>:<port> -t <docroot> [router]\n");
        } else if (std.mem.startsWith(u8, arg, "-t") and arg.len > 2) {
            cli_server_docroot = arg[2..];
        } else if (std.mem.startsWith(u8, arg, "-d") and arg.len > 2) {
            try defines.append(allocator, arg[2..]);
        } else if (std.mem.eql(u8, arg, "-d") or std.mem.eql(u8, arg, "--define")) {
            i += 1;
            try defines.append(allocator, try flagValue(raw_args, i, "usage: zphp -d name=value <command>\n"));
        } else if (cli_server_address != null) {
            // php's built-in web server takes its router script after the
            // options
            cli_server_router = arg;
        } else {
            try args.appendSlice(allocator, raw_args[i..]);
            break;
        }
    }
    if (cli_server_address != null) try args.append(allocator, cli_server_command);
    // with no ini file php runs on its built-in defaults, where the cli
    // displays errors and logs none
    if (skip_ini) {
        ini_config.define("display_errors=1");
        ini_config.define("log_errors=0");
    } else {
        ini_config.discover(ini_path);
        ini_config.scanDirectories();
    }
    for (defines.items) |d| ini_config.define(d);
    if (ini_config.get("short_open_tag")) |v| @import("pipeline/lexer.zig").short_open_tag = ini_config.iniBool(v);
    if (ini_config.get("zend.multibyte")) |v| @import("pipeline/compiler.zig").zend_multibyte = ini_config.iniBool(v);
    multibyte.configure(ini_config.get);
    if (platform.getenv("ZPHP_EXTENSION_DIR")) |dir| extension.loadDirectory(dir);
    return args.toOwnedSlice(allocator);
}

// php's `-S addr:port [-t docroot] [router]`, collected by loadStartupFlags
var cli_server_address: ?[]const u8 = null;
var cli_server_docroot: ?[]const u8 = null;
var cli_server_router: ?[]const u8 = null;
const cli_server_command = "\x00cli-server";

fn flagValue(raw_args: []const []const u8, i: usize, usage: []const u8) ![]const u8 {
    if (i >= raw_args.len) {
        try writeStderr(usage);
        std.process.exit(1);
    }
    return raw_args[i];
}

fn dispatch(allocator: std.mem.Allocator, args: []const []const u8) !void {
    const cmd = args[1];

    if (std.mem.eql(u8, cmd, "run")) {
        try requireArg(args, 3, "usage: zphp run <file>\n");
        try runFile(allocator, args[2], if (args.len > 3) args[3..] else &.{});
    } else if (std.mem.eql(u8, cmd, "-r")) {
        try requireArg(args, 3, "usage: zphp -r <code> [args]\n");
        // php's getopt ends the options at a "--" right after the code,
        // and leaves it out of $argv
        const rest = if (args.len > 3) args[3..] else &.{};
        try runCode(allocator, args[2], if (rest.len > 0 and std.mem.eql(u8, rest[0], "--")) rest[1..] else rest);
    } else if (std.mem.eql(u8, cmd, "-i") or std.mem.eql(u8, cmd, "--info")) {
        // php_print_info(PHP_INFO_ALL & ~PHP_INFO_CREDITS)
        try runCode(allocator, "phpinfo(~INFO_CREDITS);", &.{});
    } else if (std.mem.eql(u8, cmd, "--ri") or std.mem.eql(u8, cmd, "--rextinfo")) {
        try requireArg(args, 3, "usage: zphp --ri <extension>\n");
        try printExtensionInfo(allocator, args[2]);
    } else if (std.mem.eql(u8, cmd, "-m") or std.mem.eql(u8, cmd, "--modules")) {
        // the cli's print_modules: each list sorted by name, in any case
        try runCode(allocator,
            \\$list = function ($zend) { $m = get_loaded_extensions($zend); usort($m, 'strcasecmp'); foreach ($m as $name) echo $name, "\n"; };
            \\echo "[PHP Modules]\n"; $list(false); echo "\n[Zend Modules]\n"; $list(true); echo "\n";
        , &.{});
    } else if (std.mem.eql(u8, cmd, "-a") or std.mem.eql(u8, cmd, "--interactive")) {
        // php's cli without the readline extension
        try writeStdout("Interactive shell (-a) requires the readline extension.\n");
        std.process.exit(1);
    } else if (std.mem.eql(u8, cmd, "serve")) {
        try serveCommand(allocator, args);
    } else if (std.mem.eql(u8, cmd, cli_server_command)) {
        try cliServerCommand(allocator);
    } else if (std.mem.eql(u8, cmd, "test")) {
        try @import("test_runner.zig").run(allocator, if (args.len >= 3) args[2] else null);
    } else if (std.mem.eql(u8, cmd, "install")) {
        try @import("pkg.zig").install(allocator);
    } else if (std.mem.eql(u8, cmd, "add")) {
        try requireArg(args, 3, "usage: zphp add <package>\n");
        try @import("pkg.zig").add(allocator, args[2]);
    } else if (std.mem.eql(u8, cmd, "remove")) {
        try requireArg(args, 3, "usage: zphp remove <package>\n");
        try @import("pkg.zig").remove(allocator, args[2]);
    } else if (std.mem.eql(u8, cmd, "packages")) {
        try @import("pkg.zig").packages(allocator);
    } else if (std.mem.eql(u8, cmd, "fmt")) {
        try requireArg(args, 3, "usage: zphp fmt [--check] <file>...\n");
        try @import("fmt.zig").run(allocator, args[2..]);
    } else if (std.mem.eql(u8, cmd, "build")) {
        try requireArg(args, 3, "usage: zphp build [--compile] <file>\n");
        try buildFile(allocator, args[2..]);
    } else if (std.mem.eql(u8, cmd, "version") or std.mem.eql(u8, cmd, "--version")) {
        try writeStdout("zphp 0.10.0\n");
    } else if (std.mem.eql(u8, cmd, "--")) {
        // `php -- args`: the script is stdin, the rest its arguments
        try runStdin(allocator, args[2..]);
    } else if (isScriptPath(cmd)) {
        // `zphp script.php args`, the way php is invoked and the way tools
        // re-launch PHP_BINARY
        try runFile(allocator, cmd, if (args.len > 2) args[2..] else &.{});
    } else {
        try writeStderr("unknown command: ");
        try writeStderr(cmd);
        try writeStderr("\n");
        std.process.exit(1);
    }
}

fn isScriptPath(arg: []const u8) bool {
    if (arg.len == 0 or arg[0] == '-') return false;
    const stat = std.Io.Dir.cwd().statFile(platform.io, arg, .{}) catch return false;
    return stat.kind == .file;
}

fn serveCommand(allocator: std.mem.Allocator, args: []const []const u8) !void {
    const serve = @import("serve.zig");
    try requireArg(args, 3, "usage: zphp serve <file> [--port 8080] [--workers N] [--watch] [--tls-cert FILE --tls-key FILE]\n" ++
        "                  [--admin-port N [--admin-host IP]] [--access-log] [--log-format text|json] [--log-file FILE] [--request-id]\n");
    var config = serve.ServeConfig{ .file = args[2] };
    var admin_port: ?u16 = null;
    var admin_host: ?[]const u8 = null;
    var log_format: ?serve.LogFormat = null;
    var i: usize = 3;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--admin-port")) {
            const port = std.fmt.parseInt(u16, try serveFlagValue(args, &i), 10) catch 0;
            if (port == 0) serveConfigError("--admin-port needs a port between 1 and 65535");
            admin_port = port;
            continue;
        } else if (std.mem.eql(u8, args[i], "--admin-host")) {
            admin_host = try serveFlagValue(args, &i);
            continue;
        } else if (std.mem.eql(u8, args[i], "--log-format")) {
            log_format = std.meta.stringToEnum(serve.LogFormat, try serveFlagValue(args, &i)) orelse
                serveConfigError("--log-format must be text or json");
            continue;
        } else if (std.mem.eql(u8, args[i], "--log-file")) {
            const path = try serveFlagValue(args, &i);
            if (path.len == 0) serveConfigError("--log-file needs a path");
            config.log_file = path;
            continue;
        } else if (std.mem.eql(u8, args[i], "--access-log")) {
            config.access_log = true;
            continue;
        } else if (std.mem.eql(u8, args[i], "--request-id")) {
            config.request_id = true;
            continue;
        }
        if (std.mem.eql(u8, args[i], "--port") and i + 1 < args.len) {
            config.port = std.fmt.parseInt(u16, args[i + 1], 10) catch 8080;
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--workers") and i + 1 < args.len) {
            config.workers = std.fmt.parseInt(u16, args[i + 1], 10) catch 0;
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--idle-timeout") and i + 1 < args.len) {
            config.idle_timeout_seconds = std.fmt.parseInt(u32, args[i + 1], 10) catch 60;
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--tls-cert") and i + 1 < args.len) {
            config.tls_cert = args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--tls-key") and i + 1 < args.len) {
            config.tls_key = args[i + 1];
            i += 1;
        } else if (std.mem.eql(u8, args[i], "--watch")) {
            config.watch = true;
        }
    }

    if (admin_port) |port| {
        if (port == config.port) serveConfigError("--admin-port must differ from --port");
        config.admin_address = @import("net.zig").Address.parseIp(admin_host orelse "127.0.0.1", port) catch
            serveConfigError("--admin-host must be an IPv4 or IPv6 address");
    } else if (admin_host != null) {
        serveConfigError("--admin-host requires --admin-port");
    }
    // access logs and log files are JSON Lines, which the text format is not
    const wants_json = config.access_log or config.log_file != null;
    if (log_format != null and log_format.? == .text and wants_json) serveConfigError("--access-log and --log-file write JSON lines; drop --log-format text");
    config.log_format = log_format orelse if (wants_json) .json else .text;

    try serve.serve(allocator, config);
}

// php -S: one worker serving the document root (the working directory
// unless -t names one), running the router script, or without one routing
// each request as php's built-in server does
fn cliServerCommand(allocator: std.mem.Allocator) !void {
    const serve = @import("serve.zig");
    const address = cli_server_address.?;
    const colon = std.mem.lastIndexOfScalar(u8, address, ':');
    const port = if (colon) |c| std.fmt.parseInt(u16, address[c + 1 ..], 10) catch null else null;
    if (port == null) {
        try writeStderr("Invalid address: ");
        try writeStderr(address);
        try writeStderr("\n");
        std.process.exit(1);
    }
    const host = address[0..colon.?];
    const docroot_arg = cli_server_docroot orelse ".";
    const docroot = platform.realpathAlloc(allocator, docroot_arg) catch {
        try writeStderr("Directory ");
        try writeStderr(docroot_arg);
        try writeStderr(" does not exist.\n");
        std.process.exit(1);
    };
    defer allocator.free(docroot);
    const file = if (cli_server_router) |r| try allocator.dupe(u8, r) else try std.fs.path.join(allocator, &.{ docroot, "index.php" });
    defer allocator.free(file);
    try serve.serve(allocator, .{
        .file = file,
        .document_root = docroot,
        .port = port.?,
        .workers = 1,
        .cli_server_host = if (host.len == 0) "localhost" else host,
        .cli_server_routing = cli_server_router == null,
    });
}

fn serveFlagValue(args: []const []const u8, i: *usize) ![]const u8 {
    if (i.* + 1 >= args.len) {
        try writeStderr("error: ");
        try writeStderr(args[i.*]);
        try writeStderr(" needs a value\n");
        std.process.exit(1);
    }
    i.* += 1;
    return args[i.*];
}

fn serveConfigError(msg: []const u8) noreturn {
    writeStderr("error: ") catch {};
    writeStderr(msg) catch {};
    writeStderr("\n") catch {};
    std.process.exit(1);
}

fn requireArg(args: []const []const u8, min: usize, usage: []const u8) !void {
    if (args.len < min) {
        try writeStderr(usage);
        std.process.exit(1);
    }
}

fn compileSource(allocator: std.mem.Allocator, source: []const u8, path: []const u8) !CompileResult {
    return compileFrom(allocator, source, .{ .file_path = path });
}

// the script php_execute_script runs: the main file between
// auto_prepend_file and auto_append_file ("none" or empty for neither)
fn compileMainScript(allocator: std.mem.Allocator, source: []const u8, path: []const u8) !CompileResult {
    return compileFrom(allocator, source, .{ .file_path = path, .auto_prepend = autoFile("auto_prepend_file"), .auto_append = autoFile("auto_append_file") });
}

fn autoFile(name: []const u8) []const u8 {
    const value = @import("ini_config.zig").get(name) orelse return "";
    if (std.ascii.eqlIgnoreCase(value, "none")) return "";
    return value;
}

fn compileFrom(allocator: std.mem.Allocator, source: []const u8, origin: compiler.Origin) !CompileResult {
    const path = origin.file_path;
    var ast = try parser.parse(allocator, source);
    defer ast.deinit();

    if (ast.errors.len > 0) {
        const found = try error_format.syntaxError(allocator, &ast);
        exitOnCompileFailure(allocator, "ParseError", found.message, .{ .file = path, .line = found.line }, false);
    }

    var diag: ?compiler.Diagnostic = null;
    var diagnosed = origin;
    diagnosed.diagnostic = &diag;
    return compiler.compileWithOrigin(&ast, allocator, diagnosed) catch |err| {
        const d = diag orelse return err;
        const line = error_format.compileErrorLine(&ast, d);
        reportCompileNotes(allocator, &d, path, line);
        exitOnCompileFailure(allocator, "CompileError", d.message(), .{ .file = path, .line = line }, d.trace);
    };
}

// the script never starts: php reports its syntax error or compile-time fatal
// as an uncaught ParseError or CompileError, through the same log and display
// copies as any other, and exits with 255
// the warnings php raised while compiling, before the fatal that stopped it
fn reportCompileNotes(allocator: std.mem.Allocator, d: *const compiler.Diagnostic, path: []const u8, fatal_line: i64) void {
    if (d.note_count == 0) return;
    const vm = VM.initOnHeap(allocator) catch return;
    @import("ini_config.zig").applyToVm(vm) catch {};
    for (d.noteSlice()) |*note| {
        if (@as(i64, note.line) > fatal_line) continue;
        vm.raiseErrorAt(note.level, note.text[0..note.len], .{ .file = path, .line = note.line }) catch {};
    }
    vm.flushOutputToStdout();
}

fn exitOnCompileFailure(allocator: std.mem.Allocator, class_name: []const u8, message: []const u8, at: VM.SourcePosition, trace: bool) noreturn {
    const vm = VM.initOnHeap(allocator) catch std.process.exit(255);
    report: {
        vm.setPendingException(class_name, message) catch break :report;
        const exc = vm.pending_exception orelse break :report;
        if (exc == .object) {
            exc.object.setCopiedString(vm.allocator, "file", at.file) catch break :report;
            exc.object.set(vm.allocator, "line", .{ .int = at.line }) catch break :report;
            if (!trace) exc.object.set(vm.allocator, "__no_trace", .{ .bool = true }) catch break :report;
        }
        vm.uncatchable_fatal = true;
        reportRuntimeError(allocator, vm) catch {};
    }
    vm.flushOutputToStdout();
    std.process.exit(255);
}

fn readSource(allocator: std.mem.Allocator, path: []const u8) ![]const u8 {
    const source = std.Io.Dir.cwd().readFileAlloc(platform.io, path, allocator, .limited(max_source_size)) catch |err| {
        try writeStderr("error: could not read file '");
        try writeStderr(path);
        try writeStderr("'\n");
        return err;
    };
    return multibyteFilter(allocator, source);
}

// zend.multibyte: the script converted from its encoding as the lexer reads
// it; takes the source it is given
fn multibyteFilter(allocator: std.mem.Allocator, source: []const u8) ![]const u8 {
    if (!compiler.zend_multibyte) return source;
    const filtered = (try multibyte.filterScript(allocator, source)) orelse return source;
    allocator.free(source);
    return filtered;
}

fn resolvePath(allocator: std.mem.Allocator, path: []const u8) []const u8 {
    return platform.realpathAlloc(allocator, path) catch path;
}

fn dumpProfile(vm: *@import("runtime/vm.zig").VM) void {
    const Entry = struct { name: []const u8, count: u64 };
    const a = vm.allocator;
    var list = std.ArrayListUnmanaged(Entry).empty;
    defer list.deinit(a);
    var it = vm.profile_calls.iterator();
    while (it.next()) |e| {
        list.append(a, .{ .name = e.key_ptr.*, .count = e.value_ptr.* }) catch return;
    }
    std.sort.heap(Entry, list.items, {}, struct {
        fn lt(_: void, x: Entry, y: Entry) bool {
            return x.count > y.count;
        }
    }.lt);
    const sfe = std.Io.File.stderr();
    _ = platform.write(sfe, "[profile] top callees:\n") catch {};
    const n = @min(list.items.len, 30);
    for (list.items[0..n]) |e| {
        const m = std.fmt.allocPrint(a, "  {d: >12} {s}\n", .{ e.count, e.name }) catch return;
        _ = platform.write(sfe, m) catch {};
        a.free(m);
    }
}

const compile_cache_dir = std.fmt.comptimePrint("bytecode-v{d}-{s}", .{ bytecode_format.FORMAT_VERSION, @import("compiler_hash").compiler_hash });

fn compileCachePath(allocator: std.mem.Allocator, path: []const u8, stat: std.Io.File.Stat, closure_counter: u32) ![]u8 {
    var digest: [32]u8 = undefined;
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(path);
    hasher.update(std.mem.asBytes(&stat.inode));
    hasher.update(std.mem.asBytes(&stat.size));
    hasher.update(std.mem.asBytes(&stat.mtime.nanoseconds));
    hasher.update(std.mem.asBytes(&stat.ctime.nanoseconds));
    hasher.update(std.mem.asBytes(&closure_counter));
    // the same source lexes differently with short tags off
    hasher.update(&.{@intFromBool(@import("pipeline/lexer.zig").short_open_tag)});
    // and declare(encoding) warns differently with zend.multibyte on
    hasher.update(&.{@intFromBool(@import("pipeline/compiler.zig").zend_multibyte)});
    // and the encodings its script filter converts between
    hasher.update(&.{ @intFromBool(multibyte.detect_unicode), multibyte.cacheId(multibyte.internal_encoding), multibyte.cacheId(multibyte.script_encoding) });
    hasher.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    const cache_root = try compileCacheRoot(allocator);
    return std.fmt.allocPrint(allocator, "{s}/{s}/{s}.zphpc", .{ cache_root, compile_cache_dir, hex });
}

// resolved once per process from the page allocator so the Debug allocator
// does not report a deliberate process-lifetime allocation at exit
var compile_cache_root: ?[]const u8 = null;

fn compileCacheRoot(allocator: std.mem.Allocator) ![]const u8 {
    if (compile_cache_root) |root| return root;
    _ = allocator;
    const root = try platform.appDataDir(std.heap.page_allocator, "zphp");
    compile_cache_root = root;
    return root;
}

const ResolvedSource = struct { abs_path: []const u8, stat: std.Io.File.Stat };

fn resolveSource(allocator: std.mem.Allocator, vm: *VM, path: []const u8) ?ResolvedSource {
    const canonical = includes.canonical(vm, path) catch return null;
    const abs = allocator.dupe(u8, canonical orelse return null) catch return null;
    const stat = std.Io.Dir.cwd().statFile(platform.io, abs, .{}) catch {
        allocator.free(abs);
        return null;
    };
    return .{ .abs_path = abs, .stat = stat };
}

fn loadCompileCache(allocator: std.mem.Allocator, path: []const u8, stat: std.Io.File.Stat, closure_counter: u32) ?*CompileResult {
    const cache_path = compileCachePath(allocator, path, stat, closure_counter) catch return null;
    defer allocator.free(cache_path);
    const data = std.Io.Dir.cwd().readFileAlloc(platform.io, cache_path, allocator, .limited(256 * 1024 * 1024)) catch return null;
    defer allocator.free(data);
    const result = bytecode_format.deserialize(allocator, data) catch {
        std.Io.Dir.cwd().deleteFile(platform.io, cache_path) catch {};
        return null;
    };
    const heap_result = allocator.create(CompileResult) catch {
        var owned = result;
        owned.deinit();
        return null;
    };
    heap_result.* = result;
    return heap_result;
}

fn saveCompileCache(allocator: std.mem.Allocator, path: []const u8, stat: std.Io.File.Stat, closure_counter: u32, result: *const CompileResult) void {
    const cache_path = compileCachePath(allocator, path, stat, closure_counter) catch return;
    defer allocator.free(cache_path);
    const data = bytecode_format.serialize(allocator, result) catch return;
    defer allocator.free(data);
    const io = platform.io;
    var atomic = std.Io.Dir.cwd().createFileAtomic(io, cache_path, .{ .make_path = true, .replace = true }) catch return;
    defer atomic.deinit(io);
    atomic.file.writeStreamingAll(io, data) catch return;
    atomic.replace(io) catch return;
}

fn loadFile(path: []const u8, allocator: std.mem.Allocator, vm: *@import("runtime/vm.zig").VM) ?*CompileResult {
    var abs_path: []const u8 = undefined;
    var source: []const u8 = undefined;
    var source_stat: ?std.Io.File.Stat = null;
    const closure_counter = compiler.closureCounter();

    if (std.mem.startsWith(u8, path, "phar://")) {
        const phar_path = @import("stdlib/phar_path.zig");
        const resolved_phar = phar_path.resolve(path, &vm.phar_aliases) orelse return null;
        const archive = resolved_phar.archive_path;
        const internal = resolved_phar.internal_path;

        const phar_mod = @import("stdlib/phar.zig");
        const PharCacheEntry = @import("runtime/vm.zig").PharCacheEntry;
        // cache parsed phars on the VM so 350+ require_once calls into the
        // same archive (PHPUnit's stub) don't re-read + re-parse every time
        const cached = vm.phar_cache.get(archive);
        var cache_entry: *PharCacheEntry = undefined;
        if (cached) |c| {
            cache_entry = c;
        } else {
            const archive_bytes_owned = std.Io.Dir.cwd().readFileAlloc(platform.io, archive, allocator, .limited(256 * 1024 * 1024)) catch return null;
            const parsed = phar_mod.parse(allocator, archive_bytes_owned) catch {
                allocator.free(archive_bytes_owned);
                return null;
            };
            const e = allocator.create(PharCacheEntry) catch {
                allocator.free(archive_bytes_owned);
                var p = parsed;
                p.deinit(allocator);
                return null;
            };
            e.* = .{ .bytes = archive_bytes_owned, .parsed = parsed };
            const archive_key = allocator.dupe(u8, archive) catch {
                allocator.free(archive_bytes_owned);
                var p = parsed;
                p.deinit(allocator);
                allocator.destroy(e);
                return null;
            };
            vm.phar_cache.put(allocator, archive_key, e) catch {
                allocator.free(archive_key);
                allocator.free(archive_bytes_owned);
                var p = parsed;
                p.deinit(allocator);
                allocator.destroy(e);
                return null;
            };
            cache_entry = e;
        }
        const normalized_internal = phar_path.normalizeInternal(allocator, internal) catch return null;
        defer allocator.free(normalized_internal);
        const entry = cache_entry.parsed.lookup(normalized_internal) orelse return null;
        const payload = phar_mod.extract(allocator, &cache_entry.parsed, entry) catch return null;
        source = payload;
        // synthesize a display path so error messages identify the entry inside the phar
        abs_path = std.fmt.allocPrint(allocator, "phar://{s}/{s}", .{ archive, internal }) catch {
            allocator.free(payload);
            return null;
        };
    } else if (@import("stdlib/filesystem.zig").includeThroughStream(vm, path)) {
        // php://filter and user wrappers: the source is what the stream reads
        source = @import("stdlib/filesystem.zig").readIncludeSource(vm, path) orelse return null;
        abs_path = @import("stdlib/filesystem.zig").includeOpenedPath(allocator, path) orelse allocator.dupe(u8, path) catch {
            allocator.free(source);
            return null;
        };
    } else if (bundledEntry(path)) |entry| {
        if (entry.bytecode.len > 0) return loadBundledBytecode(allocator, entry);
        source = allocator.dupe(u8, entry.source) catch return null;
        abs_path = allocator.dupe(u8, path) catch {
            allocator.free(source);
            return null;
        };
    } else {
        const resolved = resolveSource(allocator, vm, path) orelse return null;
        abs_path = resolved.abs_path;
        const stat = resolved.stat;
        if (loadCompileCache(allocator, abs_path, stat, closure_counter)) |cached| {
            allocator.free(abs_path);
            return cached;
        }
        const file = std.Io.Dir.cwd().openFile(platform.io, abs_path, .{}) catch {
            allocator.free(abs_path);
            return null;
        };
        defer file.close(platform.io);
        source = platform.readToEndAlloc(file, allocator, max_source_size) catch {
            allocator.free(abs_path);
            return null;
        };
        const read_stat = file.stat(platform.io) catch {
            allocator.free(source);
            allocator.free(abs_path);
            return null;
        };
        if (stat.inode != read_stat.inode or stat.size != read_stat.size or stat.mtime.nanoseconds != read_stat.mtime.nanoseconds or stat.ctime.nanoseconds != read_stat.ctime.nanoseconds) {
            allocator.free(source);
            allocator.free(abs_path);
            return loadFile(path, allocator, vm);
        }
        source_stat = stat;
    }
    source = multibyteFilter(allocator, source) catch {
        allocator.free(source);
        allocator.free(abs_path);
        return null;
    };

    var ast = parser.parse(allocator, source) catch {
        allocator.free(source);
        allocator.free(abs_path);
        return null;
    };

    if (ast.errors.len > 0) {
        if (error_format.syntaxError(allocator, &ast)) |found| {
            vm.recordIncludeParseError(found.message, abs_path, found.line);
            allocator.free(found.message);
        } else |_| {}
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

    // source and abs_path must stay alive - compiled bytecode references slices into them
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

    if (source_stat) |stat| saveCompileCache(allocator, abs_path, stat, closure_counter, heap_result);

    return heap_result;
}

fn bundledEntry(path: []const u8) ?bundle.Entry {
    const hit = bundle.find(path) orelse return null;
    return switch (hit) {
        .file => |entry| entry,
        .dir => null,
    };
}

fn loadBundledBytecode(allocator: std.mem.Allocator, entry: bundle.Entry) ?*CompileResult {
    const packed_app = bundle.active.?;
    const result = bytecode_format.deserializeRelocated(allocator, entry.bytecode, .{ .from = packed_app.build_root, .to = packed_app.mount }) catch return null;
    const heap_result = allocator.create(CompileResult) catch {
        var owned = result;
        owned.deinit();
        return null;
    };
    heap_result.* = result;
    return heap_result;
}

const PhpArray = @import("runtime/value.zig").PhpArray;

const env = @import("env.zig");

// variables_order names the superglobals php fills: without S, $_SERVER is
// an empty array (php_auto_globals_create_server), without E, $_ENV is
fn variablesOrderHas(vm: *VM, comptime letter: u8) bool {
    const order = vm.ini_settings.get("variables_order") orelse @import("ini_config.zig").get("variables_order") orelse "EGPCS";
    return std.mem.indexOfScalar(u8, order, letter) != null or std.mem.indexOfScalar(u8, order, std.ascii.toLower(letter)) != null;
}

fn initCliServerVars(vm: *VM, a: std.mem.Allocator) !void {
    const arr = try vm.allocArray();
    defer {
        const superglobal_names = [_][]const u8{ "$_GET", "$_POST", "$_REQUEST", "$_COOKIE", "$_FILES" };
        inline for (superglobal_names) |sg_name| {
            if (vm.allocArray()) |sg_arr| {
                vm.putRequestVar(sg_name, .{ .array = sg_arr }) catch {};
            } else |_| {}
        }
    }
    if (!variablesOrderHas(vm, 'E')) {
        try vm.putRequestVar("$_ENV", .{ .array = try vm.allocArray() });
    } else try env.populateEnvSuperglobal(vm, a, null);
    if (!variablesOrderHas(vm, 'S')) return vm.putRequestVar("$_SERVER", .{ .array = arr });

    // php's cli: the environment (php_import_environment_variables), then
    // what sapi_cli_register_variables and php_register_server_variables
    // add; initArgv fills in the script's path and arguments
    if (platform.getEnvMap(a)) |env_map| {
        defer @constCast(&env_map).deinit();
        var iter = env_map.iterator();
        while (iter.next()) |entry| {
            const key_owned = try a.dupe(u8, entry.key_ptr.*);
            try vm.strings.append(a, key_owned);
            const val_owned = try a.dupe(u8, entry.value_ptr.*);
            try vm.strings.append(a, val_owned);
            try arr.set(a, .{ .string = Value.String.borrowed(key_owned) }, .{ .string = Value.String.borrowed(val_owned) });
        }
    } else |_| {}
    inline for (.{ "PHP_SELF", "SCRIPT_NAME", "SCRIPT_FILENAME", "PATH_TRANSLATED", "DOCUMENT_ROOT" }) |key| {
        try arr.set(a, .{ .string = Value.String.borrowed(key) }, .{ .string = Value.String.borrowed("") });
    }
    const now_ns = platform.nanoTimestamp();
    try arr.set(a, .{ .string = Value.String.borrowed("REQUEST_TIME_FLOAT") }, .{ .float = @as(f64, @floatFromInt(@divTrunc(now_ns, 1000))) / 1_000_000.0 });
    try arr.set(a, .{ .string = Value.String.borrowed("REQUEST_TIME") }, .{ .int = @intCast(@divTrunc(now_ns, std.time.ns_per_s)) });
    try arr.set(a, .{ .string = Value.String.borrowed("argv") }, .null);
    try arr.set(a, .{ .string = Value.String.borrowed("argc") }, .{ .int = 0 });
    try vm.putRequestVar("$_SERVER", .{ .array = arr });
}

fn initArgv(vm: *VM, a: std.mem.Allocator, script_path: []const u8, script_args: []const []const u8) !void {
    const argv_arr = try vm.allocArray();

    try argv_arr.append(a, .{ .string = Value.String.borrowed(script_path) });
    for (script_args) |arg| {
        try argv_arr.append(a, .{ .string = Value.String.borrowed(arg) });
    }

    try vm.putRequestVar("$argv", .{ .array = argv_arr });
    try vm.putRequestVar("$argc", .{ .int = @intCast(1 + script_args.len) });

    // also update $_SERVER['argv'] and $_SERVER['argc'], plus the script-
    // path keys that CLI PHP populates for the running file
    if (!variablesOrderHas(vm, 'S')) return;
    if (vm.request_vars.get("$_SERVER")) |sv| {
        if (sv == .array) {
            try sv.array.set(a, .{ .string = Value.String.borrowed("argv") }, .{ .array = argv_arr });
            try sv.array.set(a, .{ .string = Value.String.borrowed("argc") }, .{ .int = @intCast(1 + script_args.len) });
            const dup_path = try a.dupe(u8, script_path);
            try vm.strings.append(a, dup_path);
            // code from -r or stdin has a name but no file
            const file: []const u8 = if (std.mem.eql(u8, script_path, "Standard input code")) "" else dup_path;
            try sv.array.set(a, .{ .string = Value.String.borrowed("SCRIPT_FILENAME") }, .{ .string = Value.String.borrowed(file) });
            try sv.array.set(a, .{ .string = Value.String.borrowed("SCRIPT_NAME") }, .{ .string = Value.String.borrowed(dup_path) });
            try sv.array.set(a, .{ .string = Value.String.borrowed("PHP_SELF") }, .{ .string = Value.String.borrowed(dup_path) });
            try sv.array.set(a, .{ .string = Value.String.borrowed("PATH_TRANSLATED") }, .{ .string = Value.String.borrowed(file) });
        }
    }
}

fn runFile(allocator: std.mem.Allocator, path: []const u8, script_args: []const []const u8) !void {
    if (std.mem.endsWith(u8, path, ".zphpc")) {
        const bc = std.Io.Dir.cwd().readFileAlloc(platform.io, path, allocator, .limited(256 * 1024 * 1024)) catch |err| {
            try writeStderr("error: could not read file '");
            try writeStderr(path);
            try writeStderr("'\n");
            return err;
        };
        defer allocator.free(bc);
        try runBytecode(allocator, bc, path, script_args);
        return;
    }

    const source = try readSource(allocator, path);
    defer allocator.free(source);

    const abs_path = resolvePath(allocator, path);
    defer if (abs_path.ptr != path.ptr) allocator.free(abs_path);

    var result = try compileMainScript(allocator, source, abs_path);
    defer result.deinit();

    try runWithVM(allocator, &result, path, script_args);
}

// php -r: the code has no opening tag, reports itself as "Command line
// code" and resolves __DIR__ against the working directory
fn runCode(allocator: std.mem.Allocator, code: []const u8, script_args: []const []const u8) !void {
    const source = try std.mem.concat(allocator, u8, &.{ "<?php ", code });
    defer allocator.free(source);
    const cwd = try platform.getCwdAlloc(allocator);
    defer allocator.free(cwd);
    var result = try compileFrom(allocator, source, .{ .file_path = "Command line code", .dir = cwd });
    defer result.deinit();
    try runWithVM(allocator, &result, "Standard input code", script_args);
}

// php with no script file reads one from stdin, "Standard input code" to
// itself, __DIR__ the working directory
fn runStdin(allocator: std.mem.Allocator, script_args: []const []const u8) !void {
    const stdin = platform.fileFromFd(platform.stdinFd()) orelse return error.FileNotFound;
    const source = try platform.readToEndAlloc(stdin, allocator, 256 * 1024 * 1024);
    defer allocator.free(source);
    const cwd = try platform.getCwdAlloc(allocator);
    defer allocator.free(cwd);
    var result = try compileFrom(allocator, source, .{ .file_path = "Standard input code", .dir = cwd });
    defer result.deinit();
    try runWithVM(allocator, &result, "Standard input code", script_args);
}

fn runBytecode(allocator: std.mem.Allocator, bc: []const u8, path: []const u8, script_args: []const []const u8) !void {
    var result = bytecode_format.deserialize(allocator, bc) catch {
        var buf: [std.fs.max_path_bytes + 64]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "error: invalid bytecode file '{s}'\n", .{path}) catch
            "error: invalid bytecode file\n";

        try writeStderr(msg);
        std.process.exit(1);
    };
    defer result.deinit();
    try runWithVM(allocator, &result, path, script_args);
}

fn runWithVM(allocator: std.mem.Allocator, result: *CompileResult, script_path: []const u8, script_args: []const []const u8) !void {
    env.loadEnvFile(allocator);
    const vm = VM.initOnHeap(allocator) catch {
        try writeStderr("vm init error\n");
        std.process.exit(1);
    };
    defer {
        if (platform.getenv("ZPHP_DBG_PROFILE") != null) dumpProfile(vm);
        vm.deinit();
        allocator.destroy(vm);
    }
    vm.file_loader = &loadFile;
    vm.destructors_after_shutdown = true;
    if (vm.startup_failed) {
        _ = flushScriptOutput(vm);
        std.process.exit(1);
    }
    try initCliServerVars(vm, allocator);
    try initArgv(vm, allocator, script_path, script_args);
    try @import("stdlib/output_control.zig").requestStartup(vm);
    try @import("stdlib/zlib_output.zig").requestStartup(vm);
    // php's cli resolves the script's path, which fills the realpath cache
    if (!platform.is_windows) {
        var resolved: [@import("stdlib/realpath_cache.zig").max_path]u8 = undefined;
        _ = @import("stdlib/realpath_cache.zig").realpath(vm, script_path, &resolved);
    }
    vm.interpret(result) catch {
        if (vm.exit_requested) {
            const shutdown_failed = try runShutdown(allocator, vm);
            const aborted = !flushScriptOutput(vm);
            platform.exitWithStatus(if (shutdown_failed or aborted) 255 else vm.exit_code);
        }
        // dispatch to user exception handler if one is installed and we have
        // an uncaught exception. handler runs, then we exit 0 unless it
        // threw or the script set a different exit code
        if (vm.pending_exception != null) {
            const has_handler = vm.user_exception_handler != null and !vm.uncatchable_fatal;
            vm.dispatchUncaught();
            if (has_handler) {
                // an exception the handler threw is reported before shutdown
                // functions run, as php does
                const handler_failed = vm.pending_exception != null and !vm.exit_requested;
                if (handler_failed) try reportRuntimeError(allocator, vm);
                vm.settleReportedError();
                const shutdown_failed = try runShutdown(allocator, vm);
                const aborted = !flushScriptOutput(vm);
                if (platform.getenv("ZPHP_DBG_PROFILE") != null) dumpProfile(vm);
                if (shutdown_failed or aborted) std.process.exit(255);
                if (vm.exit_requested) platform.exitWithStatus(vm.exit_code);
                if (handler_failed) std.process.exit(255);
                return;
            }
        }
        // a fatal error is php's bailout: the shutdown functions run, the
        // destructors don't. an uncaught exception ends the script cleanly
        if (vm.pending_exception == null or vm.uncatchable_fatal) vm.unclean_shutdown = true;
        try reportRuntimeError(allocator, vm);
        vm.settleReportedError();
        _ = try runShutdown(allocator, vm);
        _ = flushScriptOutput(vm);
        if (platform.getenv("ZPHP_DBG_PROFILE") != null) dumpProfile(vm);
        std.process.exit(255);
    };
    const shutdown_failed = try runShutdown(allocator, vm);
    const aborted = !flushScriptOutput(vm);
    if (shutdown_failed or aborted) std.process.exit(255);
    if (vm.exit_requested) platform.exitWithStatus(vm.exit_code);
}

// the shutdown functions. one that fails ends them as php's fatal error does:
// reported like the script's own, and the exit status is 255. exit() in one
// is no failure. true when one failed
// then, as php's php_request_shutdown, the destructors of the objects still
// alive; one that throws is reported as an uncaught exception
fn runShutdown(allocator: std.mem.Allocator, vm: *VM) !bool {
    var failed = false;
    @import("stdlib/session.zig").afterBailout(vm);
    vm.runShutdownCallbacks() catch {
        if (!vm.exit_requested or vm.pending_exception != null) {
            try reportRuntimeError(allocator, vm);
            failed = true;
        }
    };
    vm.discardPending();
    if (!vm.unclean_shutdown) {
        vm.runShutdownDestructors();
        if (vm.pending_exception != null and try handleOrReport(allocator, vm)) failed = true;
    }
    // then every output buffer is flushed through its handler. a handler
    // whose exception no exception handler takes bails out of
    // php_output_end_all: what the buffers held, and the error's display
    // copy written into them, are lost when the output layer is deactivated
    const ob_base: ?usize = if (vm.ob_stack.items.len > 0) vm.ob_stack.items[0].start else null;
    output_control.endAll(vm) catch {
        if (vm.pending_exception != null) {
            // a fatal error (php_output_lock_error) deactivates the output
            // layer before it is displayed, so its copy goes out directly
            if (vm.uncatchable_fatal or vm.user_exception_handler != null) {
                if (try handleOrReport(allocator, vm)) failed = true;
            } else {
                if (ob_base) |base| if (base <= vm.output.items.len) vm.output.shrinkRetainingCapacity(base);
                output_control.releaseAll(vm);
                display_lost = true;
                defer display_lost = false;
                try reportRuntimeError(allocator, vm);
                failed = true;
            }
        }
    };
    // the modules' RSHUTDOWN: an active session is written and closed
    const session = @import("stdlib/session.zig");
    session.flushAtShutdown(vm) catch {
        if (vm.pending_exception != null and try handleOrReport(allocator, vm)) failed = true;
    };
    session.requestShutdown(vm);
    vm.releaseAfterShutdown();
    vm.sendHeadersAtShutdown() catch {
        if (vm.pending_exception != null and try handleOrReport(allocator, vm)) failed = true;
    };
    // and the streams still open are closed, flushing their write filters
    if (@import("stdlib/streams.zig").closeAllAtShutdown(vm) and try handleOrReport(allocator, vm)) failed = true;
    return failed;
}

// a throwable that escapes code the engine runs with no frame below it (a
// destructor or an output handler at shutdown) goes to the exception handler
// when one is set, as zend_throw_exception_internal does; what is still
// pending after that is reported. true when something was reported
fn handleOrReport(allocator: std.mem.Allocator, vm: *VM) !bool {
    if (vm.user_exception_handler != null and !vm.uncatchable_fatal) {
        vm.dispatchUncaught();
        if (vm.pending_exception == null) return false;
    }
    try reportRuntimeError(allocator, vm);
    return true;
}

// the script stopped on an error: an uncaught exception is reported as php
// does, a log copy per log_errors and a display copy per display_errors;
// zphp's own fatals print their diagnostic to stderr
// the display copy joins the script's buffered output so it lands in order
// the display copy goes into an output buffer that is then discarded
var display_lost = false;

fn reportRuntimeError(allocator: std.mem.Allocator, vm: *VM) !void {
    // a check that stopped the script with a bare message is php's fatal
    // error: reported like any other, per display_errors and log_errors
    if (vm.pending_exception == null) if (vm.error_msg) |msg| if (!error_format.hasFatalPrefix(msg)) {
        _ = vm.raiseFatal(msg) catch {};
    };
    // a syntax error or compile-time fatal is reported by its message alone
    const description = if (vm.pending_exception != null and uncaughtSeverity(vm) == 1) exceptions.uncaughtDescription(vm, allocator) else null;
    defer if (description) |text| allocator.free(text);
    // php_error_cb keeps what it was given for error_get_last(), reported or not
    if (vm.pending_exception != null) if (error_format.uncaughtParts(allocator, vm, description)) |parts| {
        defer allocator.free(parts.message);
        vm.recordUncaughtError(parts.level, parts.message, parts.file, parts.line);
        // a fatal error (not an uncaught exception) keeps the stack it was
        // reported with, as php's error_get_last() lists it
        if (vm.pending_exception.? == .object and vm.fatalErrorBacktraces()) {
            const exc = vm.pending_exception.?.object;
            const compile = std.mem.eql(u8, exc.class_name, "CompileError");
            if ((compile or vm.uncatchable_fatal) and exc.get("__no_trace") != .bool) {
                vm.recordFatalTrace(exc.getForScope("trace", vm.exceptionTraceScope(exc)));
            }
        }
    };
    if ((vm.error_reporting_level & uncaughtSeverity(vm)) == 0) return;
    if (vm.pending_exception == null) {
        const msg = error_format.formatRuntimeError(allocator, vm);
        vm.flushOutputToStdout();
        try writeStderr(if (msg.len > 0) msg else vm.error_msg orelse "runtime error\n");
        return;
    }
    if (vm.logErrorsEnabled()) {
        vm.flushOutputToStdout();
        vm.writeLog(error_format.formatUncaught(allocator, vm, .log, description));
    }
    switch (vm.displayTarget()) {
        .none => {},
        .stdout => {
            if (display_lost) return;
            if (vm.htmlErrors()) if (error_format.uncaughtParts(allocator, vm, description)) |parts| {
                defer allocator.free(parts.message);
                const text = try vm.displayedError(parts.level, parts.message, parts.file, parts.line);
                defer vm.allocator.free(text);
                try vm.output.appendSlice(vm.allocator, text);
                return;
            };
            try vm.output.appendSlice(vm.allocator, vm.iniText("error_prepend_string"));
            try vm.output.append(vm.allocator, '\n');
            try vm.output.appendSlice(vm.allocator, error_format.formatUncaught(allocator, vm, .display, description));
            try vm.output.appendSlice(vm.allocator, vm.iniText("error_append_string"));
        },
        .stderr => {
            vm.flushOutputToStdout();
            try writeStderr(error_format.formatUncaught(allocator, vm, .display, description));
        },
    }
}

// the error level php reports the pending throwable at: E_PARSE for a syntax
// error, E_COMPILE_ERROR for a compile-time fatal, E_ERROR for the rest
fn uncaughtSeverity(vm: *const VM) i64 {
    const exc = vm.pending_exception orelse return 1;
    if (exc != .object) return 1;
    if (std.mem.eql(u8, exc.object.class_name, "ParseError")) return 4;
    if (std.mem.eql(u8, exc.object.class_name, "CompileError")) return 64;
    return 1;
}

fn buildFile(allocator: std.mem.Allocator, args: []const []const u8) !void {
    const usage = "usage: zphp build [--compile [--root DIR] [--exclude PATH]... [--out FILE]] <file>\n";
    var compile_exe = false;
    var file_path: ?[]const u8 = null;
    var root: ?[]const u8 = null;
    var out: ?[]const u8 = null;
    var excludes = std.ArrayListUnmanaged([]const u8).empty;
    defer excludes.deinit(allocator);
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--compile")) {
            compile_exe = true;
        } else if (std.mem.eql(u8, arg, "--root")) {
            i += 1;
            root = try flagValue(args, i, usage);
        } else if (std.mem.eql(u8, arg, "--exclude")) {
            i += 1;
            try excludes.append(allocator, try flagValue(args, i, usage));
        } else if (std.mem.eql(u8, arg, "--out") or std.mem.eql(u8, arg, "-o")) {
            i += 1;
            out = try flagValue(args, i, usage);
        } else {
            file_path = arg;
        }
    }

    const path = file_path orelse {
        try writeStderr(usage);
        std.process.exit(1);
    };

    if (compile_exe) return buildExecutable(allocator, .{ .entry = path, .root = root, .excludes = excludes.items, .out = out });

    const source = try readSource(allocator, path);
    defer allocator.free(source);

    const abs_path = resolvePath(allocator, path);
    defer if (abs_path.ptr != path.ptr) allocator.free(abs_path);

    var result = try compileSource(allocator, source, abs_path);
    defer result.deinit();

    const bc = bytecode_format.serialize(allocator, &result) catch {
        try writeStderr("serialization error\n");
        std.process.exit(1);
    };
    defer allocator.free(bc);

    const base_name = if (std.mem.endsWith(u8, path, ".php")) path[0 .. path.len - 4] else path;
    const out_path = std.fmt.allocPrint(allocator, "{s}.zphpc", .{base_name}) catch std.process.exit(1);
    defer allocator.free(out_path);
    std.Io.Dir.cwd().writeFile(platform.io, .{ .sub_path = out_path, .data = bc }) catch {
        try writeStderr("error: could not write bytecode file\n");
        std.process.exit(1);
    };
    try writeStdout("created: ");
    try writeStdout(out_path);
    try writeStdout("\n");
}

fn buildExecutable(allocator: std.mem.Allocator, options: pack.Options) !void {
    const summary = pack.build(allocator, options) catch |err| {
        const msg = switch (err) {
            error.EntryOutsideRoot => "error: the entry script is not inside the packed root\n",
            error.FileNotFound => "error: the entry script or root does not exist\n",
            error.OutputShadowsPack => "error: the executable's name matches a top-level file or directory it packs, which it would hide; choose another name with --out\n",
            else => "error: could not create executable\n",
        };
        try writeStderr(msg);
        std.process.exit(1);
    };
    defer allocator.free(summary.out);
    defer allocator.free(summary.root);
    var buf: [std.fs.max_path_bytes * 2 + 128]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, "created: {s} ({d} files from {s}, {d} compiled, {d} KB)\n", .{ summary.out, summary.files, summary.root, summary.compiled, summary.bytes / 1024 }) catch "created\n";
    try writeStdout(line);
}

// the pack appended to this executable, mounted over the directory the
// executable is in; null for a plain zphp
fn mountBundle(allocator: std.mem.Allocator) !?*bundle.Bundle {
    const exe = platform.selfExePathAlloc(allocator) catch return null;
    defer allocator.free(exe);
    const mount = std.fs.path.dirname(exe) orelse return null;
    return bundle.load(allocator, exe, mount) catch {
        try writeStderr("error: the packed application in this executable is damaged\n");
        std.process.exit(1);
    };
}

fn runBundled(allocator: std.mem.Allocator, packed_app: *bundle.Bundle, exe_arg: []const u8, script_args: []const []const u8) !void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const entry = packed_app.mounted(&buf, packed_app.entry) orelse return error.NameTooLong;
    var result = if (bundle.find(entry)) |hit| switch (hit) {
        .file => |found| try packedResult(allocator, packed_app, found, entry),
        .dir => {
            try writeStderr("error: the packed application has no entry script\n");
            std.process.exit(1);
        },
    } else try compileDiskEntry(allocator, entry);
    defer result.deinit();
    try runWithVM(allocator, &result, exe_arg, script_args);
}

fn packedResult(allocator: std.mem.Allocator, packed_app: *const bundle.Bundle, found: bundle.Entry, entry: []const u8) !CompileResult {
    if (found.bytecode.len == 0) return compileSource(allocator, found.source, entry);
    return bytecode_format.deserializeRelocated(allocator, found.bytecode, .{ .from = packed_app.build_root, .to = packed_app.mount }) catch {
        try writeStderr("error: the packed application in this executable is damaged\n");
        std.process.exit(1);
    };
}

// the disk copy next to the executable shadows the packed entry script
fn compileDiskEntry(allocator: std.mem.Allocator, entry: []const u8) !CompileResult {
    const source = try readSource(allocator, entry);
    var result = compileSource(allocator, source, entry) catch |err| {
        allocator.free(source);
        return err;
    };
    // compiled names, literals, doc comments and attribute texts are slices
    // of the source: the result owns it from here
    result.string_allocs.append(allocator, source) catch |err| {
        allocator.free(source);
        result.deinit();
        return err;
    };
    return result;
}

// the script's remaining output. a write the reader refused (a closed pipe)
// is php's aborted connection: no message, and the run ends with 255
// the cli's --ri: php_info_print_module for a loaded extension (named in
// any case), display_ini_entries(NULL) for "main"
fn printExtensionInfo(allocator: std.mem.Allocator, name: []const u8) !void {
    const vm = VM.initOnHeap(allocator) catch {
        try writeStderr("vm init error\n");
        std.process.exit(1);
    };
    defer {
        vm.deinit();
        allocator.destroy(vm);
    }
    var ctx = vm.makeContext(null);
    const phpinfo = @import("stdlib/phpinfo.zig");
    var status: u8 = 0;
    if (@import("stdlib/reflection.zig").extensionName(name)) |module| {
        try phpinfo.printModule(&ctx, module);
    } else if (std.mem.eql(u8, name, "main")) {
        try phpinfo.printMainIni(&ctx);
    } else {
        try vm.output.print(allocator, "Extension '{s}' not present.\n", .{name});
        status = 1;
    }
    _ = flushScriptOutput(vm);
    if (status != 0) std.process.exit(status);
}

fn flushScriptOutput(vm: *@import("runtime/vm.zig").VM) bool {
    if (vm.output.items.len == 0) return true;
    platform.writeAll(std.Io.File.stdout(), vm.output.items) catch return false;
    return true;
}

fn writeStdout(msg: []const u8) !void {
    try platform.writeAll(std.Io.File.stdout(), msg);
}

fn writeStderr(msg: []const u8) !void {
    try platform.writeAll(std.Io.File.stderr(), msg);
}

test {
    _ = @import("ini_config.zig");
    _ = @import("pipeline/token.zig");
    _ = @import("pipeline/lexer.zig");
    _ = @import("pipeline/ast.zig");
    _ = @import("pipeline/parser.zig");
    _ = @import("pipeline/php_syntax.zig");
    _ = @import("pipeline/bytecode.zig");
    _ = @import("pipeline/compiler.zig");
    _ = @import("runtime/value.zig");
    _ = @import("runtime/class_names.zig");
    _ = @import("stdlib/tokenizer.zig");
    _ = @import("runtime/native_result.zig");
    _ = @import("runtime/region.zig");
    _ = @import("runtime/stack_grow.zig");
    _ = @import("bundle.zig");
    _ = @import("pack.zig");
    _ = @import("runtime/memory.zig");
    _ = @import("runtime/vm.zig");
    _ = @import("stdlib/exceptions.zig");
    _ = @import("stdlib/registry.zig");
    _ = @import("stdlib/datetime.zig");
    _ = @import("stdlib/date_iso_interval.zig");
    _ = @import("stdlib/time_duration.zig");
    _ = @import("stdlib/uri_rfc3986.zig");
    _ = @import("stdlib/uri_whatwg.zig");
    _ = @import("stdlib/phar_path.zig");
    _ = @import("stdlib/libxml/mime_sniff.zig");
    _ = @import("serve.zig");
    _ = @import("observe.zig");
    _ = @import("stdlib/pcre.zig");
    _ = @import("pipeline/parser_tests.zig");
    _ = @import("integration_tests.zig");
    _ = @import("fmt.zig");
    _ = @import("websocket.zig");
    _ = @import("bytecode_format.zig");
}
