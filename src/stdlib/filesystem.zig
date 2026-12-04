const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const std = @import("std");
const sys = @import("../sys.zig");
const paths = @import("../paths.zig");
const platform = @import("../platform.zig");
const Value = @import("../runtime/value.zig").Value;
const PhpArray = @import("../runtime/value.zig").PhpArray;
const PhpObject = @import("../runtime/value.zig").PhpObject;
const value_mod = @import("../runtime/value.zig");
const network = @import("network.zig");
const vm_mod = @import("../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const phar = @import("phar.zig");
const phar_path = @import("phar_path.zig");
const includes = @import("../runtime/includes.zig");
const bundle = @import("../bundle.zig");
const zlib = @import("c_zlib");
const csv = @import("csv.zig");
const html = @import("html.zig");
const types = @import("types.zig");
const open_basedir = @import("open_basedir.zig");
const streams = @import("streams.zig");
const stream_filters = @import("stream_filters.zig");
const user_streams = @import("user_streams.zig");
const se = @import("stream_errors.zig");
const realpath_cache = @import("realpath_cache.zig");

const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const entries = common_entries ++ (if (platform.is_windows) @import("filesystem_win.zig").entries else posix_entries);

// natives that are posix calls here and something else on windows
const posix_entries = .{
    .{ "chown", native_chown },
    .{ "chgrp", native_chgrp },
    .{ "lchown", native_lchown },
    .{ "lchgrp", native_lchgrp },
    .{ "umask", native_umask },
    .{ "fileowner", native_fileowner },
    .{ "filegroup", native_filegroup },
    .{ "is_link", native_is_link },
    .{ "symlink", native_symlink },
    .{ "link", native_link },
    .{ "flock", native_flock },
    .{ "popen", native_popen },
    .{ "pclose", native_pclose },
    .{ "proc_open", native_proc_open },
    .{ "proc_close", native_proc_close },
    .{ "proc_get_status", native_proc_get_status },
    .{ "proc_terminate", native_proc_terminate },
    .{ "stream_set_blocking", native_stream_set_blocking },
};

const common_entries = .{
    .{ "stat", native_stat },
    .{ "lstat", native_lstat },
    .{ "gzcompress", native_gzcompress },
    .{ "gzuncompress", native_gzuncompress },
    .{ "gzdeflate", native_gzdeflate },
    .{ "gzinflate", native_gzinflate },
    .{ "gzencode", native_gzencode },
    .{ "gzdecode", native_gzdecode },
    .{ "file_get_contents", native_file_get_contents },
    .{ "get_headers", native_get_headers },
    .{ "get_meta_tags", native_get_meta_tags },
    .{ "file_put_contents", native_file_put_contents },
    .{ "file_exists", native_file_exists },
    .{ "is_file", native_is_file },
    .{ "is_dir", native_is_dir },
    .{ "basename", native_basename },
    .{ "dirname", native_dirname },
    .{ "pathinfo", native_pathinfo },
    .{ "realpath", native_realpath },
    .{ "mkdir", native_mkdir },
    .{ "rmdir", native_rmdir },
    .{ "unlink", native_unlink },
    .{ "copy", native_copy },
    .{ "rename", native_rename },
    .{ "glob", native_glob },
    .{ "fnmatch", native_fnmatch },
    .{ "scandir", native_scandir },
    .{ "opendir", native_opendir },
    .{ "dir", native_dir },
    .{ "readdir", native_readdir },
    .{ "closedir", native_closedir },
    .{ "rewinddir", native_rewinddir },
    .{ "file", native_file },
    .{ "readfile", native_readfile },
    .{ "is_readable", native_is_readable },
    .{ "is_executable", native_is_executable },
    .{ "is_writable", native_is_writable },
    .{ "is_writeable", native_is_writable },
    .{ "filesize", native_filesize },
    .{ "filemtime", native_filemtime },
    .{ "fileatime", native_fileatime },
    .{ "filectime", native_filectime },
    .{ "filetype", native_filetype },
    .{ "fileinode", native_fileinode },
    .{ "fopen", native_fopen },
    .{ "gzopen", native_gzopen },
    .{ "gzwrite", native_fwrite },
    .{ "gzputs", native_fwrite },
    .{ "gzread", native_fread },
    .{ "gzgets", native_fgets },
    .{ "gzgetc", native_fgetc },
    .{ "gzeof", native_feof },
    .{ "gzclose", native_fclose },
    .{ "gzrewind", native_rewind },
    .{ "gzseek", native_fseek },
    .{ "gztell", native_ftell },
    .{ "gzpassthru", native_fpassthru },
    .{ "gzfile", native_gzfile },
    .{ "fclose", native_fclose },
    .{ "fread", native_fread },
    .{ "fwrite", native_fwrite },
    .{ "fputs", native_fwrite },
    .{ "fpassthru", native_fpassthru },
    .{ "fgets", native_fgets },
    .{ "stream_get_line", native_stream_get_line },
    .{ "fgetc", native_fgetc },
    .{ "feof", native_feof },
    .{ "fseek", native_fseek },
    .{ "ftell", native_ftell },
    .{ "rewind", native_rewind },
    .{ "fflush", native_fflush },
    .{ "fsync", native_fsync },
    .{ "fdatasync", native_fdatasync },
    .{ "ftruncate", native_ftruncate },
    .{ "fgetcsv", csv.fgetcsv },
    .{ "fputcsv", csv.fputcsv },
    .{ "stream_get_meta_data", stream_get_meta_data },
    .{ "socket_get_status", stream_get_meta_data },
    .{ "stream_get_wrappers", stream_get_wrappers },
    .{ "stream_wrapper_register", stream_wrapper_register },
    .{ "stream_register_wrapper", stream_wrapper_register },
    .{ "stream_wrapper_unregister", stream_wrapper_unregister },
    .{ "stream_wrapper_restore", stream_wrapper_restore },
    .{ "fstat", native_fstat },
    .{ "stream_get_contents", stream_get_contents },
    .{ "stream_copy_to_stream", stream_copy_to_stream },
    .{ "stream_get_transports", native_stream_get_transports },
    .{ "touch", native_touch },
    .{ "chmod", native_chmod },
    .{ "chdir", native_chdir },
    .{ "stream_resolve_include_path", native_stream_resolve_include_path },
    .{ "stream_is_local", native_stream_is_local },
    .{ "stream_isatty", native_stream_isatty },
    .{ "stream_supports_lock", native_stream_supports_lock },
    .{ "stream_set_chunk_size", native_stream_set_chunk_size },
    .{ "stream_set_write_buffer", native_stream_set_buffer },
    .{ "clearstatcache", native_clearstatcache },
    .{ "realpath_cache_size", native_realpath_cache_size },
    .{ "realpath_cache_get", native_realpath_cache_get },
    .{ "tmpfile", native_tmpfile },
    .{ "fileperms", native_fileperms },
    .{ "readlink", native_readlink },
    .{ "socket_set_blocking", native_stream_set_blocking },
    .{ "stream_set_timeout", native_stream_set_timeout },
    .{ "socket_set_timeout", native_stream_set_timeout },
    .{ "stream_set_read_buffer", native_stream_set_read_buffer },
    .{ "set_file_buffer", native_stream_set_write_buffer },
    .{ "stream_set_write_buffer", native_stream_set_write_buffer },
    .{ "mime_content_type", native_mime_content_type },
    .{ "disk_free_space", native_disk_free_space },
    .{ "diskfreespace", native_disk_free_space },
    .{ "disk_total_space", native_disk_total_space },
    .{ "linkinfo", native_linkinfo },
    .{ "finfo_open", native_finfo_open },
    .{ "finfo_file", native_finfo_file },
    .{ "finfo_buffer", native_finfo_buffer },
    .{ "finfo_close", native_finfo_close },
};

// file handle management - store handles in PhpObjects with class "FileHandle"

// a proc_open pipe: its process is named by address (it doesn't keep the
// process alive, the process owns it), or held on windows
fn isProcPipe(obj: *PhpObject) bool {
    return obj.get("__proc_ptr") == .int or obj.get("__proc_ref") == .resource;
}

fn procOfPipe(obj: *PhpObject) ?*PhpObject {
    const ptr = obj.get("__proc_ptr");
    if (ptr == .int) return @ptrFromInt(@as(usize, @intCast(ptr.int)));
    const ref = obj.get("__proc_ref");
    return if (ref == .resource) ref.resource else null;
}

fn cleanupPoolableHandle(obj: *PhpObject) bool {
    cleanupHandle(obj);
    if (isProcPipe(obj)) return false;
    const fd = obj.get("__fd");
    return fd != .int or fd.int > 2;
}

fn cleanupClosedProcess(obj: *PhpObject) bool {
    const running = obj.get("__running");
    return running == .bool and !running.bool;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = "FileHandle", .native_cleanup = cleanupPoolableHandle };
    try def.methods.put(a, "__toString", .{ .name = "__toString", .arity = 0 });
    try vm.classes.put(a, "FileHandle", def);
    try vm.classes.put(a, "ProcessResource", ClassDef{ .name = "ProcessResource", .native_cleanup = cleanupClosedProcess });

    // finfo as an OO wrapper around finfo_* functions
    var finfo_def = ClassDef{ .name = "finfo" };
    try finfo_def.methods.put(a, "__construct", .{ .name = "__construct", .arity = 2 });
    try finfo_def.methods.put(a, "file", .{ .name = "file", .arity = 3 });
    try finfo_def.methods.put(a, "buffer", .{ .name = "buffer", .arity = 3 });
    try finfo_def.methods.put(a, "set_flags", .{ .name = "set_flags", .arity = 1 });
    try vm.classes.put(a, "finfo", finfo_def);
    try vm.native_fns.put(a, "finfo::__construct", finfoConstruct);
    try vm.native_fns.put(a, "finfo::file", finfoFile);
    try vm.native_fns.put(a, "finfo::buffer", finfoBuffer);
    try vm.native_fns.put(a, "finfo::set_flags", finfoNoop);

    // Directory class returned by dir() - thin OO wrapper. methods delegate
    // to the underlying DirectoryHandle stored in the 'handle' property. php
    // 8.5 made it final and only dir() creates one
    var dir_def = ClassDef{ .name = "Directory", .is_final = true, .uncloneable = true };
    // readonly and uninitialized until dir() fills them in
    try dir_def.properties.append(a, .{ .name = "path", .default = .undef, .is_readonly = true, .type_str = "string" });
    try dir_def.properties.append(a, .{ .name = "handle", .default = .undef, .is_readonly = true, .type_str = "mixed" });
    try dir_def.methods.put(a, "close", .{ .name = "close", .arity = 0 });
    try dir_def.methods.put(a, "rewind", .{ .name = "rewind", .arity = 0 });
    try dir_def.methods.put(a, "read", .{ .name = "read", .arity = 0 });
    dir_def.slot_layout = try vm.buildSlotLayout(&dir_def);
    try vm.classes.put(a, "Directory", dir_def);
    try vm.native_fns.put(a, "Directory::read", directoryRead);
    try vm.native_fns.put(a, "Directory::rewind", directoryRewind);
    try vm.native_fns.put(a, "Directory::close", directoryClose);

    inline for (.{ .{ "STDIN", 0, "r" }, .{ "STDOUT", 1, "w" }, .{ "STDERR", 2, "w" } }) |spec| {
        const obj = try vm.newResource("FileHandle");
        // the constants hold their streams for the whole run
        obj.retain();
        try obj.set(a, "__fd", .{ .int = spec[1] });
        try obj.set(a, "__open", .{ .bool = true });
        try obj.set(a, "__mode", .{ .string = Value.String.borrowed(spec[2]) });
        try vm.php_constants.put(a, spec[0], .{ .resource = obj });
    }
}

pub fn isNetStream(obj: *PhpObject) bool {
    const net = obj.get("__net");
    return net == .bool and net.bool;
}

// a socket is a handle of its own on windows, not a crt descriptor
pub fn getFileHandle(obj: *PhpObject) ?std.Io.File {
    const v = obj.get("__fd");
    if (v != .int or v.int < 0) return null;
    if (platform.is_windows and isNetStream(obj)) return platform.fileFromHandle(platform.socketFromInt(v.int) orelse return null);
    return platform.fileFromFd(v.int);
}

// how a stream's bytes move. sockets go through recv and send: on windows a
// socket read with ReadFile ignores the socket's non-blocking mode, so a
// non-blocking read with nothing pending would never return
pub const StreamIo = struct {
    file: std.Io.File,
    socket: bool,

    pub fn read(self: StreamIo, dest: []u8) anyerror!usize {
        if (self.socket) return sys.recv(self.sock(), dest, 0);
        return platform.read(self.file, dest);
    }

    pub fn write(self: StreamIo, data: []const u8) anyerror!usize {
        if (self.socket) return sys.send(self.sock(), data, 0);
        return platform.write(self.file, data);
    }

    pub fn sock(self: StreamIo) std.posix.socket_t {
        return if (platform.is_windows) @ptrCast(self.file.handle) else self.file.handle;
    }
};

pub fn streamIo(obj: *PhpObject) ?StreamIo {
    return .{ .file = getFileHandle(obj) orelse return null, .socket = isNetStream(obj) };
}

fn hexNibble(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

fn percentDecode(a: Allocator, s: []const u8) ![]u8 {
    var buf = std.ArrayListUnmanaged(u8).empty;
    errdefer buf.deinit(a);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '%' and i + 2 < s.len) {
            const hi = hexNibble(s[i + 1]);
            const lo = hexNibble(s[i + 2]);
            if (hi != null and lo != null) {
                try buf.append(a, (hi.? << 4) | lo.?);
                i += 3;
                continue;
            }
        }
        try buf.append(a, s[i]);
        i += 1;
    }
    return try buf.toOwnedSlice(a);
}

pub fn urlDecode(a: Allocator, s: []const u8) ![]u8 {
    return phpUrlDecode(a, s);
}

// php_url_decode: "+" is a space, "%xx" a byte
fn phpUrlDecode(a: Allocator, s: []const u8) ![]u8 {
    var buf = try a.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (s[i] == '+') {
            buf[n] = ' ';
            i += 1;
        } else if (s[i] == '%' and i + 2 < s.len and hexNibble(s[i + 1]) != null and hexNibble(s[i + 2]) != null) {
            buf[n] = (hexNibble(s[i + 1]).? << 4) | hexNibble(s[i + 2]).?;
            i += 3;
        } else {
            buf[n] = s[i];
            i += 1;
        }
    }
    return a.realloc(buf, n);
}

// php_base64_decode_ex in strict mode: whitespace is skipped, any other
// character outside the alphabet or misplaced padding fails
fn base64DecodeStrict(a: Allocator, s: []const u8) !?[]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(a);
    var acc: u32 = 0;
    var count: usize = 0;
    var padding: usize = 0;
    for (s) |c| {
        if (c == '=') {
            padding += 1;
            continue;
        }
        const v: u32 = switch (c) {
            'A'...'Z' => c - 'A',
            'a'...'z' => c - 'a' + 26,
            '0'...'9' => c - '0' + 52,
            '+' => 62,
            '/' => 63,
            ' ', '\t', '\r', '\n' => continue,
            else => {
                out.deinit(a);
                return null;
            },
        };
        if (padding > 0) {
            out.deinit(a);
            return null;
        }
        acc = (acc << 6) | v;
        count += 1;
        if (count % 4 == 0) {
            try out.appendSlice(a, &.{ @truncate(acc >> 16), @truncate(acc >> 8), @truncate(acc) });
            acc = 0;
        }
    }
    const rest = count % 4;
    if (rest == 1 or (padding > 0 and (padding > 2 or (count + padding) % 4 != 0))) {
        out.deinit(a);
        return null;
    }
    if (rest == 2) try out.append(a, @truncate(acc >> 4));
    if (rest == 3) try out.appendSlice(a, &.{ @truncate(acc >> 10), @truncate(acc >> 2) });
    return try out.toOwnedSlice(a);
}

fn resolvePharPathWithCtx(path: []const u8, ctx: ?*NativeContext) ?phar_path.Resolved {
    const aliases: ?*const phar_path.AliasMap = if (ctx) |c| &c.vm.phar_aliases else null;
    return phar_path.resolve(path, aliases);
}

// loads and parses a phar from disk. caller owns returned bytes and must
// also call phar.deinit on the returned Phar with the same allocator
const PharLoaded = struct {
    bytes: []u8,
    parsed: phar.Phar,
};

fn loadPhar(a: Allocator, archive_path: []const u8) !PharLoaded {
    const bytes = try bundle.readFileAlloc(a, archive_path, 256 * 1024 * 1024);
    errdefer a.free(bytes);
    const parsed = try phar.parse(a, bytes);
    return .{ .bytes = bytes, .parsed = parsed };
}

fn freePhar(a: Allocator, loaded: *PharLoaded) void {
    loaded.parsed.deinit(a);
    a.free(loaded.bytes);
}

// returns the raw decoded contents of the file at internal_path, or null if missing
fn normalizePharInternalPath(a: Allocator, internal_path: []const u8) ![]u8 {
    return phar_path.normalizeInternal(a, internal_path);
}

fn readPharEntry(a: Allocator, archive_path: []const u8, internal_path: []const u8) !?[]u8 {
    var loaded = loadPhar(a, archive_path) catch return null;
    defer freePhar(a, &loaded);
    const normalized = try normalizePharInternalPath(a, internal_path);
    defer a.free(normalized);
    const entry = loaded.parsed.lookup(normalized) orelse return null;
    return try phar.extract(a, &loaded.parsed, entry);
}

const DataUriError = error{ NoComma, IllegalMediaType, IllegalParameter, IllegalUrl, UnableToDecode, OutOfMemory };

// the reason php's rfc2397 wrapper gives for refusing a data: url
fn dataUriErrorText(err: DataUriError) []const u8 {
    return switch (err) {
        error.NoComma => "rfc2397: no comma in URL",
        error.IllegalMediaType => "rfc2397: illegal media type",
        error.IllegalParameter => "rfc2397: illegal parameter",
        error.IllegalUrl => "rfc2397: illegal URL",
        error.UnableToDecode => "rfc2397: unable to decode",
        error.OutOfMemory => "Out of memory",
    };
}

// the decoded payload of "data:[//][mediatype][;param=value]*[;base64],<data>",
// validated as php's rfc2397 wrapper does
// the meta data php_stream_url_wrap_rfc2397 keeps for a data: url that
// parsed: the media type, each parameter, and whether it was base64
fn dataUriMeta(ctx: *NativeContext, url: []const u8) RuntimeError!*PhpArray {
    const meta = try ctx.createArray();
    var path = url[5..];
    if (std.mem.startsWith(u8, path, "//")) path = path[2..];
    const comma = std.mem.indexOfScalar(u8, path, ',') orelse return meta;
    var head = path[0..comma];
    var base64 = false;
    if (head.len > 0) {
        const semi = std.mem.indexOfScalar(u8, head, ';');
        const sep = std.mem.indexOfScalar(u8, head, '/');
        if (semi == null) {
            try meta.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("mediatype") }, head);
            head = head[head.len..];
        } else if (sep != null and sep.? < semi.?) {
            try meta.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("mediatype") }, head[0..semi.?]);
            head = head[semi.?..];
        }
        while (head.len > 0 and head[0] == ';') {
            head = head[1..];
            const eq = std.mem.indexOfScalar(u8, head, '=');
            const next = std.mem.indexOfScalar(u8, head, ';');
            if (eq == null or (next != null and next.? < eq.?)) {
                base64 = true;
                break;
            }
            const name = head[0..eq.?];
            const vend = next orelse head.len;
            if (!std.mem.eql(u8, name, "mediatype")) {
                const v = try Value.String.create(ctx.allocator, head[eq.? + 1 .. vend]);
                defer v.release();
                try meta.setCopiedKey(ctx.allocator, name, .{ .string = v });
            }
            head = head[vend..];
        }
    }
    try meta.set(ctx.allocator, .{ .string = Value.String.borrowed("base64") }, .{ .bool = base64 });
    return meta;
}

fn parseDataUri(a: Allocator, path: []const u8) DataUriError![]u8 {
    var rest = path["data:".len..];
    if (std.mem.startsWith(u8, rest, "//")) rest = rest[2..];
    const comma = std.mem.indexOfScalar(u8, rest, ',') orelse return error.NoComma;
    var meta = rest[0..comma];
    const data = rest[comma + 1 ..];
    var is_base64 = false;
    if (meta.len > 0) {
        const semi = std.mem.indexOfScalar(u8, meta, ';');
        const sep = std.mem.indexOfScalar(u8, meta, '/');
        if (semi == null and sep == null) return error.IllegalMediaType;
        if (semi == null) {
            meta = "";
        } else if (sep != null and sep.? < semi.?) {
            meta = meta[semi.?..];
        } else if (semi.? != 0 or !std.mem.eql(u8, meta, ";base64")) {
            return error.IllegalMediaType;
        }
        // parameters, and possibly ";base64" last
        while (meta.len > 0 and meta[0] == ';') {
            meta = meta[1..];
            const eq = std.mem.indexOfScalar(u8, meta, '=');
            const next = std.mem.indexOfScalar(u8, meta, ';');
            if (eq == null or (next != null and next.? < eq.?)) {
                if (!std.mem.eql(u8, meta, "base64")) return error.IllegalParameter;
                is_base64 = true;
                meta = "";
                break;
            }
            meta = if (next) |n| meta[n..] else "";
        }
        if (meta.len > 0) return error.IllegalUrl;
    }
    if (is_base64) return (try base64DecodeStrict(a, data)) orelse error.UnableToDecode;
    return percentDecode(a, data);
}

pub fn cleanupHandle(obj: *PhpObject) void {
    if (obj.pooled or !std.mem.eql(u8, obj.class_name, "FileHandle")) return;
    streams.release(obj);
    if (isProcPipe(obj)) return;
    const fd = obj.get("__fd");
    if (fd == .int and fd.int <= 2) return;
    const open = obj.get("__open");
    if (open == .bool and open.bool) {
        if (getFileHandle(obj)) |file| {
            if (!platform.isStdio(file)) platform.closeFd(fd.int);
        }
        _ = reapPopenChild(obj);
        if (obj.properties.getPtr("__open")) |slot| slot.* = .{ .bool = false };
    }
}

pub fn cleanupHandles(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| cleanupHandle(obj);
}

// php opens streams through a context, making the default one the first time
// a call has none, and numbers every stream it opens, even one the call
// closes again before returning. these keep resource ids in step with php
fn useContext(ctx: *NativeContext, args: []const Value, index: usize) RuntimeError!void {
    _ = try network.streamContext(ctx, if (index < args.len) args[index] else null);
}

fn transientStreams(ctx: *NativeContext, count: usize) void {
    for (0..count) |_| ctx.vm.skipResourceId();
}

pub const StreamArg = struct {
    func: []const u8,
    index: usize = 0,
    param: []const u8 = "stream",
    // readdir and friends want a directory stream in particular
    directory: bool = false,
};

// the open stream a native takes at spec.index. php throws a TypeError for
// a value that is not a resource and for one that is closed or is not a stream
pub fn streamArg(ctx: *NativeContext, args: []const Value, comptime spec: StreamArg) RuntimeError!*PhpObject {
    const v: Value = if (spec.index < args.len) args[spec.index] else .null;
    const prefix = spec.func ++ "(): Argument #" ++ std.fmt.comptimePrint("{d}", .{spec.index + 1}) ++ " ($" ++ spec.param ++ ") must be ";
    if (v != .resource) return throwStreamArg(ctx, prefix ++ "of type resource, {s} given", .{v.valueName()});
    const r = v.resource;
    const is_stream = std.mem.eql(u8, r.class_name, "FileHandle") or std.mem.eql(u8, r.class_name, "DirectoryHandle");
    if (!is_stream or value_mod.resourceClosed(r)) return throwStreamArg(ctx, prefix ++ "an open stream resource", .{});
    if (spec.directory and !std.mem.eql(u8, r.class_name, "DirectoryHandle")) return throwStreamArg(ctx, prefix ++ "a valid Directory resource", .{});
    return r;
}

// the live process a proc_* native takes; a closed one is php's TypeError
pub fn processArg(ctx: *NativeContext, args: []const Value, comptime func: []const u8) RuntimeError!*PhpObject {
    const v: Value = if (args.len > 0) args[0] else .null;
    if (v != .resource) return throwStreamArg(ctx, func ++ "(): Argument #1 ($process) must be of type resource, {s} given", .{v.typeName()});
    const r = v.resource;
    if (!std.mem.eql(u8, r.class_name, "ProcessResource") or value_mod.resourceClosed(r)) return throwStreamArg(ctx, func ++ "(): supplied resource is not a valid process resource", .{});
    return r;
}

fn throwStreamArg(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("TypeError", msg);
    return error.RuntimeError;
}

fn warn(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.emitWarning(msg);
}

fn notice(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.raiseError(8, msg);
}

// php_error_docref: the message after the running function's name
pub fn warnDocref(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    return docref(ctx, 2, fmt, args);
}

pub fn deprecatedDocref(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    return docref(ctx, 8192, fmt, args);
}

pub fn noticeDocref(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    return docref(ctx, 8, fmt, args);
}

// what was php_error_docref1 ("fopen(x): ..."): php 8.6 names no parameter,
// unless error_include_args lists all of them (VM.raiseErrorAt)
pub fn warnDocrefParam(ctx: *NativeContext, param: []const u8, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    _ = param;
    return docref(ctx, 2, fmt, args);
}

fn docref(ctx: *NativeContext, level: i64, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const body = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(body);
    return docrefBody(ctx, level, body);
}

// php_error_docref(NULL, level, "%s", body): the body after the running
// function's name
pub fn docrefBody(ctx: *NativeContext, level: i64, body: []const u8) RuntimeError!void {
    var name = ctx.call_name orelse docref_fallback;
    if (ctx.vm.pending_exception != null and current_include != null and ctx.call_name != null and std.mem.eql(u8, ctx.call_name.?, current_include.?)) name = "main";
    // with no function running php names the origin itself ("Unknown: ...")
    const msg = if (ctx.call_name == null and std.mem.eql(u8, name, "Unknown"))
        try std.fmt.allocPrint(ctx.allocator, "{s}: {s}", .{ name, body })
    else
        try std.fmt.allocPrint(ctx.allocator, "{s}(): {s}", .{ name, body });
    defer ctx.allocator.free(msg);
    if (level == 2) try ctx.vm.emitWarning(msg) else try ctx.vm.raiseError(level, msg);
}

// the function php names when no native is running (a stream closed as its
// resource is freed): php's get_active_function_name for top-level code
pub threadlocal var docref_fallback: []const u8 = "main";

// the include running a stream open (php names it in the stream's warnings
// until an exception moves the engine off the include)
pub threadlocal var current_include: ?[]const u8 = null;

// php_resolve_path's check of an include_path entry a user wrapper serves:
// url_stat, quietly
pub fn wrapperUrlExists(vm: *VM, url: []const u8) bool {
    const class = userWrapperFor(vm, url) orelse return false;
    var ctx = vm.makeContext(null);
    return (user_streams.urlStat(&ctx, class, url, 2) catch null) != null;
}

// whether an include reads its file through the stream layer
pub fn includeThroughStream(vm: *VM, path: []const u8) bool {
    if (std.ascii.startsWithIgnoreCase(path, "php://filter/")) return true;
    // data: urls, through the RFC 2397 stream
    if (std.mem.startsWith(u8, path, "data:") and !isWrapperUnregistered(vm, "data")) return true;
    return userWrapperFor(vm, path) != null;
}

// the name code included through php://filter runs under: the wrapper
// hands back its resource's opened path, so a local file names it
// (__FILE__, errors); null for a resource with no path (data:, php://temp,
// a user wrapper), where php keeps the url
pub fn includeOpenedPath(allocator: std.mem.Allocator, path: []const u8) ?[]u8 {
    var inner = path;
    while (std.ascii.startsWithIgnoreCase(inner, "php://filter/")) {
        const marker = std.mem.indexOf(u8, inner["php://filter".len..], "/resource=") orelse return null;
        inner = inner["php://filter".len + marker + "/resource=".len ..];
    }
    if (inner.ptr == path.ptr or inner.len == 0) return null;
    if (std.ascii.startsWithIgnoreCase(inner, "file://")) {
        inner = inner["file://".len..];
    } else if (std.mem.indexOfScalar(u8, inner, ':')) |colon| {
        // a scheme (data:, php://, a wrapper) rather than a drive letter
        if (colon > 1) return null;
    }
    return platform.realpathAlloc(allocator, inner) catch null;
}

// the source an include reads through a stream (php_stream_open_for_zend_ex
// and zend_stream_fixup): the read buffer off, the size from the stream's
// stat, read until that size or the end, and the stream closed before the
// code runs. owned by the vm allocator
pub fn readIncludeSource(vm: *VM, path: []const u8) ?[]u8 {
    var ctx = vm.makeContext(current_include);
    const opened = (openStreamValue(&ctx, path, "rb", null) catch return null) orelse return null;
    const fh = opened.resource;
    fh.retain();
    defer vm.releaseValue(opened);
    defer _ = closeStream(&ctx, fh) catch {};
    // PHP_STREAM_OPTION_READ_BUFFER, PHP_STREAM_BUFFER_NONE
    if (fileHandleWrapper(fh)) |w| {
        _ = user_streams.setOption(&ctx, w, user_streams.OPTION_READ_BUFFER, 0, .{ .int = 8192 }) catch return null;
    } else {
        streams.setReadBuffer(&ctx, fh, true) catch return null;
    }
    // php_zend_stream_fsizer: a stream with read filters has no size to go
    // by (a filter may change the length), so it is read to its end
    const filtered = if (streams.get(fh)) |st| st.readfilters.head != null else false;
    const size: usize = if (filtered) 0 else blk: {
        switch (streams.backend(fh)) {
            .user => |w| {
                const arr = (user_streams.stat(&ctx, w) catch return null) orelse break :blk 0;
                const n = userStat(arr).size;
                break :blk if (n > 0) @intCast(n) else 0;
            },
            .memory => |m| break :blk m.data.items.len,
            .fd => |io| break :blk if (io.socket) 0 else @intCast(io.file.length(platform.io) catch 0),
            else => break :blk 0,
        }
    };
    // zend_stream_fixup: the known size, or 4 KB growing; a read that
    // fails (a filter's fatal error) fails the include
    var out = vm.allocator.alloc(u8, if (size == 0) 4096 else size) catch return null;
    var got: usize = 0;
    while (true) {
        if (got == out.len) {
            if (size != 0) break;
            out = vm.allocator.realloc(out, out.len * 2) catch {
                vm.allocator.free(out);
                return null;
            };
        }
        const n = streams.read(&ctx, fh, out[got..]) catch {
            vm.allocator.free(out);
            return null;
        };
        if (n < 0) {
            vm.allocator.free(out);
            return null;
        }
        if (n == 0) break;
        got += @intCast(n);
    }
    out = vm.allocator.realloc(out, got) catch out;
    return out[0..got];
}

fn throwValueError(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("ValueError", msg);
    return error.RuntimeError;
}

// a string parameter as php's weak-mode parsing takes it: scalars and
// stringable objects convert, null is deprecated, anything else is a
// TypeError. a path (Z_PARAM_PATH) must also be free of nul bytes
fn strArg(ctx: *NativeContext, args: []const Value, comptime func: []const u8, comptime index: usize, comptime param: []const u8, comptime path: bool) RuntimeError![]const u8 {
    const bytes = try (html.Params{ .ctx = ctx, .func = func, .args = args }).string(index, param, "");
    if (path and std.mem.indexOfScalar(u8, bytes, 0) != null) {
        return throwValueError(ctx, func ++ "(): Argument #" ++ std.fmt.comptimePrint("{d}", .{index + 1}) ++ " ($" ++ param ++ ") must not contain any null bytes", .{});
    }
    return bytes;
}

// an int parameter as php's weak-mode parsing takes it
fn intArg(ctx: *NativeContext, args: []const Value, comptime func: []const u8, comptime index: usize, comptime param: []const u8, default: i64) RuntimeError!i64 {
    return (html.Params{ .ctx = ctx, .func = func, .args = args }).int(index, param, default);
}

// php's notice when a read or write on a plain descriptor fails: the
// running function, the byte count it asked for, and errno with its text
pub fn ioFailure(ctx: *NativeContext, comptime what: []const u8, count: usize, err: anyerror) RuntimeError!void {
    const code: i64, const text: []const u8 = switch (err) {
        error.NotOpenForReading, error.NotOpenForWriting => .{ 9, "Bad file descriptor" },
        // windows refuses a read or write the handle wasn't opened for with
        // access denied, which its c runtime reports as EBADF
        error.AccessDenied => if (platform.is_windows) .{ 9, "Bad file descriptor" } else .{ 13, "Permission denied" },
        error.IsDir => .{ 21, "Is a directory" },
        error.BrokenPipe => .{ 32, "Broken pipe" },
        error.NoSpaceLeft => .{ 28, "No space left on device" },
        error.DiskQuota => .{ 122, "Disk quota exceeded" },
        error.FileTooBig => .{ 27, "File too large" },
        else => .{ 5, "Input/output error" },
    };
    try se.raise(ctx, .{ .code = if (comptime std.mem.eql(u8, what, "Read")) .ReadFailed else .WriteFailed, .wrapper = se.plainfile, .func = ctx.call_name orelse "fread", .severity = se.E_NOTICE, .terminating = false }, what ++ " of {d} bytes failed with errno={d} {s}", .{ count, code, text });
}

// php fills a stream's read buffer a chunk at a time, and that chunk is the
// count its read failure notice names
const read_chunk: usize = 8192;

// the text php prints for a failed filesystem call, strerror(errno) as glibc
// words it, from the error std reports for that errno
pub fn errorText(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "No such file or directory",
        error.PathAlreadyExists => "File exists",
        error.AccessDenied => "Permission denied",
        error.PermissionDenied => "Operation not permitted",
        // windows' c runtime refuses to open a directory with EACCES
        error.IsDir => if (platform.is_windows) "Permission denied" else "Is a directory",
        error.NotDir => "Not a directory",
        error.DirNotEmpty => "Directory not empty",
        error.NameTooLong => "File name too long",
        error.SymLinkLoop => "Too many levels of symbolic links",
        error.NoSpaceLeft => "No space left on device",
        error.DiskQuota => "Disk quota exceeded",
        error.ReadOnlyFileSystem => "Read-only file system",
        error.FileBusy, error.DeviceBusy => "Device or resource busy",
        error.CrossDevice => "Invalid cross-device link",
        error.LinkQuotaExceeded => "Too many links",
        error.NotLink, error.InvalidArgument => "Invalid argument",
        // php's windows io layer maps an invalid name (a unc path to no
        // share, say) to ENOENT
        error.BadPathName => if (platform.is_windows) "No such file or directory" else "Invalid argument",
        error.NoDevice => "No such device",
        // an unreachable \\server\share, which windows' c runtime maps to ENOENT
        error.NetworkNotFound => "No such file or directory",
        error.SystemResources => "Cannot allocate memory",
        error.ProcessFdQuotaExceeded => "Too many open files",
        error.FileTooBig => "File too large",
        else => "Unknown error",
    };
}

// file read/write

// php's get_headers: the url's wrapper data, the response headers, opened
// with STREAM_ONLY_GET_HEADERS so an error status still answers
fn native_get_headers(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const url = try strArg(ctx, args, "get_headers", 0, "url", true);
    const p = html.Params{ .ctx = ctx, .func = "get_headers", .args = args };
    const associative = try p.boolean(1, "associative", false);
    const context: Value = if (args.len > 2) args[2] else .null;
    if (context != .null and context != .resource) return throwStreamArg(ctx, "get_headers(): Argument #3 ($context) must be of type resource or null, {s} given", .{context.typeName()});
    if (!usesUrlWrapper(ctx.vm, url)) {
        try se.warn(ctx, .ProtocolUnsupported, se.plainfile, "This function may only be used against URLs", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    const http_wrapper = @import("http_wrapper.zig");
    http_wrapper.only_get_headers = true;
    const opened = openStreamValue(ctx, url, "r", context) catch |err| {
        http_wrapper.only_get_headers = false;
        return err;
    };
    http_wrapper.only_get_headers = false;
    const stream = (opened orelse return NativeResult.scalar(.{ .bool = false })).resource;
    defer _ = closeStream(ctx, stream) catch {};
    const data = (try streams.of(ctx, stream)).wrapperdata;
    if (data != .array) return NativeResult.scalar(.{ .bool = false });
    const out = try ctx.createArray();
    for (data.array.entries.items) |entry| {
        const hdr = if (entry.ref) |r| r.* else entry.value;
        if (hdr != .string) continue;
        const line = hdr.string.bytes();
        const colon = if (associative) std.mem.indexOfScalar(u8, line, ':') else null;
        const c = colon orelse {
            try out.append(ctx.allocator, hdr);
            continue;
        };
        var v = c + 1;
        while (v < line.len and std.ascii.isWhitespace(line[v])) v += 1;
        const name = line[0..c];
        if (out.getPtr(.{ .string = Value.String.borrowed(name) })) |prev| {
            // a header sent more than once collects its values in an array
            if (prev.value != .array) {
                const list = try ctx.createArray();
                try list.append(ctx.allocator, prev.value);
                try out.set(ctx.allocator, .{ .string = Value.String.borrowed(name) }, .{ .array = list });
            }
            try out.getPtr(.{ .string = Value.String.borrowed(name) }).?.value.array.appendCopiedString(ctx.allocator, line[v..]);
        } else {
            const value = try Value.String.create(ctx.allocator, line[v..]);
            defer value.release();
            try out.setCopiedKey(ctx.allocator, name, .{ .string = value });
        }
    }
    return NativeResult.borrowed(.{ .array = out });
}

fn native_file_get_contents(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const filename = try strArg(ctx, args, "file_get_contents", 0, "filename", true);
    const use_include_path = args.len > 1 and args[1].isTruthy();
    const offset = try intArg(ctx, args, "file_get_contents", 3, "offset", 0);
    const have_len = args.len >= 5 and args[4] != .null;
    const length: i64 = if (have_len) try intArg(ctx, args, "file_get_contents", 4, "length", 0) else 0;
    if (length < 0) return throwValueError(ctx, "file_get_contents(): Argument #5 ($length) must be greater than or equal to 0", .{});
    try useContext(ctx, args, 2);
    const path = try includePathLookup(ctx, filename, use_include_path);
    read_context = if (args.len > 2) args[2] else null;
    defer read_context = null;
    const content = (try readPathAs(ctx, path, "file_get_contents")) orelse return NativeResult.scalar(.{ .bool = false });
    transientStreams(ctx, 1);
    if (offset == 0 and !have_len) return NativeResult.takeString(content);

    defer content.release();
    const bytes = content.bytes();
    const total: i64 = @intCast(bytes.len);
    // a positive offset seeks from the start (past the end reads nothing), a
    // negative one from the end, and seeking before the start fails
    const start: i64 = if (offset >= 0) @min(offset, total) else total + offset;
    if (start < 0) {
        try warn(ctx, "file_get_contents(): Failed to seek to position {d} in the stream", .{offset});
        return NativeResult.scalar(.{ .bool = false });
    }
    const ustart: usize = @intCast(start);
    const finish = if (have_len) @min(bytes.len, ustart +| @as(usize, @intCast(length))) else bytes.len;
    return try NativeResult.copyString(ctx.allocator, bytes[ustart..finish]);
}

// php's get_meta_tags (file.c): the name and content attributes of the
// <meta> tags before </head>, read with php_next_meta_token's tokenizer
fn native_get_meta_tags(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const filename = try strArg(ctx, args, "get_meta_tags", 0, "filename", true);
    const use_include_path = args.len > 1 and args[1].isTruthy();
    const path = try includePathLookup(ctx, filename, use_include_path);
    if (path.len == 0) return throwValueError(ctx, "Path must not be empty", .{});
    // php reads the stream a character at a time and stops where the head
    // ends, so a stream is read only as far as the tags go
    const opened = (try openStreamValue(ctx, path, "rb", null)) orelse return NativeResult.scalar(.{ .bool = false });
    const fh = opened.resource;
    fh.retain();
    defer ctx.vm.releaseValue(opened);
    defer _ = closeStream(ctx, fh) catch {};
    const result = try ctx.createArray();
    var tz = MetaTokenizer{ .ctx = ctx, .stream = fh };
    var in_tag = false;
    var done = false;
    var looking_for_val = false;
    var have_name = false;
    var have_content = false;
    var saw_name = false;
    var saw_content = false;
    var name: std.ArrayListUnmanaged(u8) = .empty;
    defer name.deinit(ctx.allocator);
    var value: std.ArrayListUnmanaged(u8) = .empty;
    defer value.deinit(ctx.allocator);
    var tok_last: MetaToken = .eof;
    while (!done) {
        const tok = tz.next();
        if (tok == .eof) break;
        switch (tok) {
            .id => {
                const text = tz.token;
                if (tok_last == .opentag) {
                    tz.in_meta = std.ascii.eqlIgnoreCase(text, "meta");
                } else if (tok_last == .slash and in_tag) {
                    if (std.ascii.eqlIgnoreCase(text, "head")) done = true;
                } else if (tok_last == .equal and looking_for_val) {
                    if (saw_name) {
                        try setMetaName(ctx, &name, text);
                        have_name = true;
                    } else if (saw_content) {
                        value.clearRetainingCapacity();
                        try value.appendSlice(ctx.allocator, text);
                        have_content = true;
                    }
                    looking_for_val = false;
                } else if (tz.in_meta) {
                    if (std.ascii.eqlIgnoreCase(text, "name")) {
                        saw_name = true;
                        saw_content = false;
                        looking_for_val = true;
                    } else if (std.ascii.eqlIgnoreCase(text, "content")) {
                        saw_name = false;
                        saw_content = true;
                        looking_for_val = true;
                    }
                }
            },
            .string => if (tok_last == .equal and looking_for_val) {
                // a string outside a meta tag is not kept
                const text = if (tz.in_meta) tz.token else "";
                if (saw_name) {
                    try setMetaName(ctx, &name, text);
                    have_name = true;
                } else if (saw_content) {
                    value.clearRetainingCapacity();
                    try value.appendSlice(ctx.allocator, text);
                    have_content = true;
                }
                looking_for_val = false;
            },
            .opentag => {
                if (looking_for_val) {
                    looking_for_val = false;
                    have_name = false;
                    saw_name = false;
                    have_content = false;
                    saw_content = false;
                }
                in_tag = true;
            },
            .closetag => {
                if (have_name) {
                    for (name.items) |*c| c.* = std.ascii.toLower(c.*);
                    const text = try Value.String.create(ctx.allocator, if (have_content) value.items else "");
                    defer text.release();
                    try result.setCopiedKey(ctx.allocator, name.items, .{ .string = text });
                }
                name.clearRetainingCapacity();
                value.clearRetainingCapacity();
                in_tag = false;
                looking_for_val = false;
                have_name = false;
                saw_name = false;
                have_content = false;
                saw_content = false;
                tz.in_meta = false;
            },
            else => {},
        }
        tok_last = tok;
    }
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    return NativeResult.borrowed(.{ .array = result });
}

// a name attribute with PHP_META_UNSAFE characters replaced
fn setMetaName(ctx: *NativeContext, name: *std.ArrayListUnmanaged(u8), text: []const u8) RuntimeError!void {
    name.clearRetainingCapacity();
    for (text) |c| try name.append(ctx.allocator, if (std.mem.indexOfScalar(u8, ".\\+*?[^]$() ", c) != null) '_' else c);
}

const MetaToken = enum { eof, opentag, closetag, slash, equal, space, id, string, other };

// php_next_meta_token over the file's bytes: a NUL ends the reading as
// php's getc loop does, and the token buffer holds at most 8192 bytes
const MetaTokenizer = struct {
    ctx: *NativeContext,
    stream: *PhpObject,
    // php's ungetc: a character to read again
    pending: ?i32 = null,
    in_meta: bool = false,
    token: []const u8 = "",
    buf: [8192]u8 = undefined,
    // a read that failed (or threw) ends the input
    failed: bool = false,

    fn eof(self: *const MetaTokenizer) bool {
        if (self.failed) return true;
        return streams.eof(self.ctx, self.stream) catch true;
    }

    // php_stream_getc: EOF (-1) once the stream runs out
    fn getc(self: *MetaTokenizer) i32 {
        const c = streams.getc(self.ctx, self.stream) catch {
            self.failed = true;
            return -1;
        } orelse return -1;
        return c;
    }

    fn isAlnum(ch: i32) bool {
        return ch >= 0 and ch < 128 and std.ascii.isAlphanumeric(@intCast(ch));
    }

    fn next(self: *MetaTokenizer) MetaToken {
        var ch: i32 = 0;
        while (true) {
            if (self.pending == null) {
                if (self.eof()) return .eof;
                ch = self.getc();
                if (ch == 0) return .eof;
            }
            if (self.eof()) return .eof;
            if (self.pending) |p| {
                ch = p;
                self.pending = null;
            }
            switch (ch) {
                '<' => return .opentag,
                '>' => return .closetag,
                '=' => return .equal,
                '/' => return .slash,
                '\'', '"' => {
                    const quote = ch;
                    var len: usize = 0;
                    while (!self.eof()) {
                        ch = self.getc();
                        if (ch == 0 or ch == quote or ch == '<' or ch == '>') break;
                        self.buf[len] = @truncate(@as(u32, @bitCast(ch)));
                        len += 1;
                        if (len == self.buf.len) break;
                    }
                    if (ch == '<' or ch == '>') self.pending = ch;
                    self.token = self.buf[0..len];
                    return .string;
                },
                '\n', '\r', '\t' => {},
                ' ' => return .space,
                else => {
                    if (!isAlnum(ch)) return .other;
                    var len: usize = 0;
                    self.buf[len] = @intCast(ch);
                    len += 1;
                    while (!self.eof()) {
                        ch = self.getc();
                        if (ch == 0 or !(isAlnum(ch) or (ch > 0 and std.mem.indexOfScalar(u8, "-_.:", @intCast(ch)) != null))) break;
                        self.buf[len] = @intCast(ch);
                        len += 1;
                        if (len == self.buf.len) break;
                    }
                    // php's stand-in for ungetc
                    const alpha = ch >= 0 and ch < 128 and std.ascii.isAlphabetic(@intCast(ch));
                    if (!alpha and ch != '-') self.pending = ch;
                    self.token = self.buf[0..len];
                    return .id;
                },
            }
        }
    }
};

// the context file_get_contents was given, for the stream it opens
threadlocal var read_context: ?Value = null;

// the whole contents behind a path, through whichever wrapper serves it (user
// wrappers, php://, data:, phar://, compress.zlib://, http(s)://, plain files);
// null when it cannot be opened. the caller owns the returned reference
pub fn readPath(ctx: *NativeContext, raw_path: []const u8) RuntimeError!?Value.String {
    return readPathAs(ctx, raw_path, null);
}

// readPath for a php function that reports, as php's stream opener does, why
// the path could not be opened (func names it in the warning)
// set by readPathAs when the path opened but reading it failed (a
// directory), which php's read loops see as a read returning -1
pub threadlocal var read_failed: bool = false;

pub fn readPathAs(ctx: *NativeContext, raw_path: []const u8, comptime func: ?[]const u8) RuntimeError!?Value.String {
    read_failed = false;
    var path = raw_path;
    if (func != null and path.len == 0) return throwValueError(ctx, "Path must not be empty", .{});
    switch (fileUrl(path)) {
        .not_file => {},
        .local => |local| path = local,
        .remote => {
            if (func) |name| {
                try se.raise(ctx, .{ .code = .ProtocolUnsupported, .wrapper = se.plainfile, .func = name }, "Remote host file access not supported, {s}", .{path});
                try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper, .func = name }, "Failed to open stream: no suitable wrapper could be found", .{});
            }
            return null;
        },
    }
    if (std.ascii.startsWithIgnoreCase(path, "php://filter/")) {
        const opened = (try openStreamValue(ctx, path, "rb", read_context)) orelse return null;
        const fh = opened.resource;
        fh.retain();
        defer ctx.vm.releaseValue(opened);
        const data = try streams.copyToMem(ctx, fh, null);
        _ = try closeStream(ctx, fh);
        return try Value.String.adopt(ctx.allocator, data orelse try ctx.allocator.alloc(u8, 0));
    }
    var fold_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (func != null) if (try unknownWrapperPath(ctx, path, &fold_buf)) |plain| {
        path = plain;
    };
    if (userWrapperFor(ctx.vm, path)) |class_name| {
        const opened = (try openUserStream(ctx, class_name, path, "rb", user_streams.REPORT_ERRORS, read_context)) orelse return null;
        const fh = opened.resource;
        fh.retain();
        defer ctx.vm.releaseValue(opened);
        const data = try streams.copyToMem(ctx, fh, null);
        _ = try closeStream(ctx, fh);
        return try Value.String.adopt(ctx.allocator, data orelse try ctx.allocator.alloc(u8, 0));
    }
    if (extractScheme(path)) |s| {
        if (isBuiltinWrapper(s) and isWrapperUnregistered(ctx.vm, s)) return null;
    }
    if (std.mem.eql(u8, path, "php://input")) {
        const body_val = ctx.vm.request_vars.get("__raw_body") orelse return try Value.String.create(ctx.allocator, "");
        if (body_val != .string) return try Value.String.create(ctx.allocator, "");
        // the request body may be a borrowed slice; the caller needs a reference it owns
        if (body_val.string.owner == null) return try Value.String.create(ctx.allocator, body_val.string.bytes());
        body_val.string.retain();
        return body_val.string;
    }
    if (std.mem.eql(u8, path, "php://stdin")) {
        const data = platform.readToEndAlloc(std.Io.File.stdin(), ctx.allocator, std.math.maxInt(usize)) catch return null;
        return try Value.String.adopt(ctx.allocator, data);
    }
    if (std.mem.eql(u8, path, "php://stdout") or std.mem.eql(u8, path, "php://output") or std.mem.eql(u8, path, "php://stderr")) {
        return try Value.String.create(ctx.allocator, "");
    }
    if (std.mem.startsWith(u8, path, "data:")) {
        const payload = parseDataUri(ctx.allocator, path) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            if (func) |name| try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = "RFC2397", .func = name }, "Failed to open stream: {s}", .{dataUriErrorText(err)});
            return null;
        };
        return try Value.String.adopt(ctx.allocator, payload);
    }
    if (std.mem.startsWith(u8, path, "phar://")) {
        const r = resolvePharPathWithCtx(path, ctx) orelse return null;
        const payload = (readPharEntry(ctx.allocator, r.archive_path, r.internal_path) catch return null) orelse return null;
        return try Value.String.adopt(ctx.allocator, payload);
    }
    if (std.mem.startsWith(u8, path, ZLIB_PREFIX)) {
        const decoded = (try readZlibUrl(ctx, path, if (func != null) read_context else null)) orelse return null;
        return try Value.String.adopt(ctx.allocator, decoded);
    }
    if (std.ascii.startsWithIgnoreCase(path, "http://") or std.ascii.startsWithIgnoreCase(path, "https://") or ftp_wrapper.isFtpUrl(path)) {
        // the url wrapper's stream, read to its end
        const opened = (try openStreamValue(ctx, path, "rb", if (func != null) read_context else null)) orelse return null;
        const fh = opened.resource;
        fh.retain();
        defer ctx.vm.releaseValue(opened);
        const data = try streams.copyToMem(ctx, fh, null);
        _ = try closeStream(ctx, fh);
        return try Value.String.adopt(ctx.allocator, data orelse try ctx.allocator.alloc(u8, 0));
    }
    if (open_basedir.setting(ctx.vm) != null and isPlainPath(path)) {
        if (func) |name| {
            if (!try open_basedir.allows(ctx.vm, name, path)) {
                try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = name }, "Failed to open stream: Operation not permitted", .{});
                return null;
            }
        } else if (!try open_basedir.check(ctx.vm, "", path, false)) return null;
    }
    const content = bundle.readFileAlloc(ctx.allocator, path, std.math.maxInt(usize)) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            const name = func orelse return null;
            if (err == error.IsDir and !platform.is_windows) {
                // a directory opens, and the read is what fails (windows
                // refuses the open instead)
                const chunk: i64 = 8192;
                const size: i64 = if (std.mem.eql(u8, name, "file_get_contents")) (if (plainStat(path, false)) |st| st.size else 0) else 0;
                try se.raise(ctx, .{ .code = .ReadFailed, .wrapper = se.plainfile, .func = name, .severity = se.E_NOTICE, .terminating = false }, "Read of {d} bytes failed with errno=21 Is a directory", .{if (size > 0) size + chunk else chunk});
                read_failed = true;
                return try Value.String.create(ctx.allocator, "");
            }
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = name }, "Failed to open stream: {s}", .{errorText(err)});
            return null;
        },
    };
    return Value.String.adopt(ctx.allocator, content) catch |err| {
        ctx.allocator.free(content);
        return err;
    };
}

const FILE_APPEND: i64 = 8;
const LOCK_EX: i64 = 2;

fn native_file_put_contents(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const filename = try strArg(ctx, args, "file_put_contents", 0, "filename", true);
    const data_arg: Value = if (args.len > 1) args[1] else .null;
    if (data_arg == .resource and (!std.mem.eql(u8, data_arg.resource.class_name, "FileHandle") or value_mod.resourceClosed(data_arg.resource))) {
        return throwStreamArg(ctx, "file_put_contents(): supplied resource is not a valid stream resource", .{});
    }
    const flags = try intArg(ctx, args, "file_put_contents", 2, "flags", 0);
    if (args.len > 3 and args[3] == .resource and !std.mem.eql(u8, args[3].resource.class_name, "StreamContext")) {
        return throwStreamArg(ctx, "file_put_contents(): supplied resource is not a valid Stream-Context resource", .{});
    }
    try useContext(ctx, args, 3);
    if (filename.len == 0) return throwValueError(ctx, "Path must not be empty", .{});
    var rendered = std.ArrayListUnmanaged(u8).empty;
    defer rendered.deinit(ctx.allocator);
    // null when the data has no string form: the file is still opened (and
    // truncated) but nothing is written and the call fails
    const data: ?[]const u8 = try putContentsData(ctx, data_arg, &rendered);
    const result = try putContents(ctx, filename, data, flags, if (args.len > 3) args[3] else null);
    // the ftp wrapper's streams took their ids already
    if (result.value == .int and !ftpUrl(ctx.vm, filename)) transientStreams(ctx, 1);
    return result;
}

// the bytes file_put_contents writes for its data argument: a string, a
// scalar's string form, an array's elements joined, a stringable object, or
// what is left to read in a stream
fn putContentsData(ctx: *NativeContext, data: Value, out: *std.ArrayListUnmanaged(u8)) RuntimeError!?[]const u8 {
    switch (data) {
        .string => |str| return str.bytes(),
        .array => |arr| {
            for (arr.entries.items) |entry| switch (entry.value) {
                .array => {
                    try ctx.vm.emitWarning("Array to string conversion");
                    try out.appendSlice(ctx.allocator, "Array");
                },
                .object => |o| {
                    if (!ctx.vm.hasMethod(o.class_name, "__toString")) {
                        const msg = try std.fmt.allocPrint(ctx.allocator, "Object of class {s} could not be converted to string", .{o.class_name});
                        defer ctx.allocator.free(msg);
                        try ctx.vm.setPendingException("Error", msg);
                        return error.RuntimeError;
                    }
                    try out.appendSlice(ctx.allocator, try ctx.vm.objectToString(o));
                },
                else => try entry.value.format(out, ctx.allocator),
            };
            return out.items;
        },
        .object => |o| {
            if (!ctx.vm.hasMethod(o.class_name, "__toString")) return null;
            return try ctx.vm.objectToString(o);
        },
        .resource => |r| {
            var buf: [read_chunk]u8 = undefined;
            while (true) {
                const n = (try streamReadInto(ctx, r, &buf)) orelse break;
                if (n == 0) break;
                try out.appendSlice(ctx.allocator, buf[0..n]);
            }
            return out.items;
        },
        else => {
            try data.format(out, ctx.allocator);
            return out.items;
        },
    }
}

// file_put_contents's end: a short write warns, then the stream closes; a
// failed close (its final flush) fails the call too
fn putContentsFinish(ctx: *NativeContext, fh: *PhpObject, written: isize, len: usize) RuntimeError!NativeResult {
    const short = written >= 0 and written < len;
    if (short) try warn(ctx, "file_put_contents(): Only {d} of {d} bytes written, possibly out of free disk space", .{ written, len });
    const closed = try closeStream(ctx, fh);
    if (written < 0 or short or !closed) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .int = written });
}

fn putContents(ctx: *NativeContext, spelled_path: []const u8, maybe_data: ?[]const u8, flags: i64, context: ?Value) RuntimeError!NativeResult {
    if (std.ascii.startsWithIgnoreCase(spelled_path, "php://filter/") or (std.ascii.startsWithIgnoreCase(spelled_path, "data:") and !isWrapperUnregistered(ctx.vm, "data")) or ftpUrl(ctx.vm, spelled_path)) {
        const data = maybe_data orelse return NativeResult.scalar(.{ .bool = false });
        const opened = (try openStreamValue(ctx, spelled_path, if (flags & FILE_APPEND != 0) "ab" else "wb", if (ftpUrl(ctx.vm, spelled_path)) context else null)) orelse return NativeResult.scalar(.{ .bool = false });
        const fh = opened.resource;
        fh.retain();
        defer ctx.vm.releaseValue(opened);
        const written = try streams.write(ctx, fh, data);
        return putContentsFinish(ctx, fh, written, data.len);
    }
    if (userWrapperFor(ctx.vm, spelled_path)) |class_name| {
        const data = maybe_data orelse return NativeResult.scalar(.{ .bool = false });
        const opened = (try dispatchUserOpen(ctx, class_name, spelled_path, if (flags & FILE_APPEND != 0) "ab" else "wb")) orelse return NativeResult.scalar(.{ .bool = false });
        const fh = opened.resource;
        fh.retain();
        defer ctx.vm.releaseValue(opened);
        const written = try streams.write(ctx, fh, data);
        return putContentsFinish(ctx, fh, written, data.len);
    }
    if (extractScheme(spelled_path)) |s| {
        if (isBuiltinWrapper(s) and isWrapperUnregistered(ctx.vm, s)) return NativeResult.scalar(.{ .bool = false });
    }
    // an exclusive lock needs a plain file
    if (flags & FILE_APPEND == 0 and flags & LOCK_EX != 0 and paths.hasScheme(spelled_path) and !std.ascii.startsWithIgnoreCase(spelled_path, "file://")) {
        try warn(ctx, "file_put_contents(): Exclusive locks may only be set for regular files", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (std.mem.eql(u8, spelled_path, "php://stdout") or std.mem.eql(u8, spelled_path, "php://output")) {
        const data = maybe_data orelse return NativeResult.scalar(.{ .bool = false });
        if (spelled_path[6] == 'o') {
            try ctx.vm.output.appendSlice(ctx.allocator, data);
        } else try @import("output_control.zig").writeBelowBuffers(ctx.vm, data);
        return NativeResult.scalar(.{ .int = @intCast(data.len) });
    }
    if (std.mem.eql(u8, spelled_path, "php://stderr")) {
        const data = maybe_data orelse return NativeResult.scalar(.{ .bool = false });
        ctx.vm.flushOutputToStdout();
        const stderr = std.Io.File.stderr();
        const n = platform.write(stderr, data) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.scalar(.{ .int = @intCast(n) });
    }
    if (std.mem.startsWith(u8, spelled_path, ZLIB_PREFIX)) {
        const data = maybe_data orelse return NativeResult.scalar(.{ .bool = false });
        writeZlibFile(ctx.allocator, spelled_path, data) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.scalar(.{ .int = @intCast(data.len) });
    }
    var target = spelled_path;
    switch (fileUrl(target)) {
        .not_file => {},
        .local => |local| target = local,
        .remote => {
            try se.raise(ctx, .{ .code = .ProtocolUnsupported, .wrapper = se.plainfile, .func = "file_put_contents" }, "Remote host file access not supported, {s}", .{spelled_path});
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper, .func = "file_put_contents" }, "Failed to open stream: no suitable wrapper could be found", .{});
            return NativeResult.scalar(.{ .bool = false });
        },
    }
    if (try basedirDenies(ctx, "file_put_contents", target)) {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = "file_put_contents" }, "Failed to open stream: Operation not permitted", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    const append = flags & FILE_APPEND != 0;
    const lock = !append and flags & LOCK_EX != 0;
    // "a", "c" (truncated once the lock is held), or "w"
    const file = openWithMode(target, if (append) "ab" else if (lock) "cb" else "wb") catch |err| {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = "file_put_contents" }, "Failed to open stream: {s}", .{errorText(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    defer file.close(platform.io);
    if (lock) {
        if (!platform.is_windows) sys.flock(file.handle, 2) catch {
            try warn(ctx, "file_put_contents(): Exclusive locks are not supported for this stream", .{});
            return NativeResult.scalar(.{ .bool = false });
        };
        file.setLength(platform.io, 0) catch {};
    }
    const data = maybe_data orelse return NativeResult.scalar(.{ .bool = false });
    if (append) platform.seekFromEnd(file, 0) catch {};
    var written: usize = 0;
    while (written < data.len) {
        const n = platform.write(file, data[written..]) catch break;
        if (n == 0) break;
        written += n;
    }
    if (written != data.len) {
        try warn(ctx, "file_put_contents(): Only {d} of {d} bytes written, possibly out of free disk space", .{ written, data.len });
        return NativeResult.scalar(.{ .bool = false });
    }
    return NativeResult.scalar(.{ .int = @intCast(data.len) });
}

fn native_file_exists(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = localPath(try strArg(ctx, args, "file_exists", 0, "filename", true)) orelse return NativeResult.scalar(.{ .bool = false });
    if (!usablePath(spelled)) return NativeResult.scalar(.{ .bool = false });
    if (try basedirDenies(ctx, "file_exists", spelled)) return NativeResult.scalar(.{ .bool = false });
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, spelled);
    if (userWrapperFor(ctx.vm, path)) |class_name| {
        return NativeResult.scalar(.{ .bool = try userStatCached(ctx, class_name, path, 2) != null });
    }
    if (ftpUrl(ctx.vm, path)) return NativeResult.scalar(.{ .bool = try ftpStatCached(ctx, path) != null });
    var fold_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (try unknownWrapperPath(ctx, path, &fold_buf)) |plain| {
        std.Io.Dir.cwd().access(platform.io, plain, .{}) catch return NativeResult.scalar(Value{ .bool = false });
        return NativeResult.scalar(.{ .bool = true });
    }
    if (extractScheme(path)) |s| {
        if (isBuiltinWrapper(s) and isWrapperUnregistered(ctx.vm, s)) return NativeResult.scalar(.{ .bool = false });
    }
    if (std.mem.startsWith(u8, path, "phar://")) {
        const r = resolvePharPathWithCtx(path, ctx) orelse return NativeResult.scalar(.{ .bool = false });
        if (r.internal_path.len == 0) return NativeResult.scalar(.{ .bool = true }); // archive itself
        var loaded = loadPhar(ctx.allocator, r.archive_path) catch return NativeResult.scalar(Value{ .bool = false });
        defer freePhar(ctx.allocator, &loaded);
        const normalized = normalizePharInternalPath(ctx.allocator, r.internal_path) catch return NativeResult.scalar(.{ .bool = false });
        defer ctx.allocator.free(normalized);
        if (loaded.parsed.lookup(normalized) != null) return NativeResult.scalar(.{ .bool = true });
        return NativeResult.scalar(.{ .bool = loaded.parsed.isDir(normalized) });
    }
    if (std.mem.startsWith(u8, path, ZLIB_PREFIX)) {
        std.Io.Dir.cwd().access(platform.io, path[ZLIB_PREFIX.len..], .{}) catch return NativeResult.scalar(Value{ .bool = false });
        return NativeResult.scalar(.{ .bool = true });
    }
    if (bundle.find(path) != null) return NativeResult.scalar(.{ .bool = true });
    std.Io.Dir.cwd().access(platform.io, path, .{}) catch return NativeResult.scalar(Value{ .bool = false });
    return NativeResult.scalar(.{ .bool = true });
}

fn native_is_file(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const spelled = localPath(try strArg(ctx, args, "is_file", 0, "filename", true)) orelse return NativeResult.scalar(.{ .bool = false });
    if (!usablePath(spelled)) return NativeResult.scalar(.{ .bool = false });
    if (try basedirDenies(ctx, "is_file", spelled)) return NativeResult.scalar(.{ .bool = false });
    const path = bundle.osPath(&os_buf, spelled);
    if (userWrapperFor(ctx.vm, path)) |class_name| {
        const st = (try userStatCached(ctx, class_name, path, 2)) orelse return NativeResult.scalar(.{ .bool = false });
        return NativeResult.scalar(.{ .bool = (st.mode & 0o170000) == 0o100000 });
    }
    if (ftpUrl(ctx.vm, path)) {
        const st = (try ftpStatCached(ctx, path)) orelse return NativeResult.scalar(.{ .bool = false });
        return NativeResult.scalar(.{ .bool = (st.mode & 0o170000) == 0o100000 });
    }
    if (extractScheme(path)) |s| {
        if (isBuiltinWrapper(s) and isWrapperUnregistered(ctx.vm, s)) return NativeResult.scalar(.{ .bool = false });
    }
    if (std.mem.startsWith(u8, path, "phar://")) {
        const r = resolvePharPathWithCtx(path, ctx) orelse return NativeResult.scalar(.{ .bool = false });
        if (r.internal_path.len == 0) return NativeResult.scalar(.{ .bool = true });
        var loaded = loadPhar(ctx.allocator, r.archive_path) catch return NativeResult.scalar(Value{ .bool = false });
        defer freePhar(ctx.allocator, &loaded);
        const normalized = normalizePharInternalPath(ctx.allocator, r.internal_path) catch return NativeResult.scalar(.{ .bool = false });
        defer ctx.allocator.free(normalized);
        return NativeResult.scalar(.{ .bool = loaded.parsed.lookup(normalized) != null });
    }
    if (std.mem.startsWith(u8, path, ZLIB_PREFIX)) {
        const stat = std.Io.Dir.cwd().statFile(platform.io, path[ZLIB_PREFIX.len..], .{}) catch return NativeResult.scalar(Value{ .bool = false });
        return NativeResult.scalar(.{ .bool = stat.kind == .file });
    }
    if (bundle.find(path)) |hit| return NativeResult.scalar(.{ .bool = hit == .file });
    const stat = std.Io.Dir.cwd().statFile(platform.io, path, .{}) catch return NativeResult.scalar(Value{ .bool = false });
    return NativeResult.scalar(.{ .bool = stat.kind == .file });
}

fn native_is_dir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const spelled = localPath(try strArg(ctx, args, "is_dir", 0, "filename", true)) orelse return NativeResult.scalar(.{ .bool = false });
    if (!usablePath(spelled)) return NativeResult.scalar(.{ .bool = false });
    if (try basedirDenies(ctx, "is_dir", spelled)) return NativeResult.scalar(.{ .bool = false });
    const path = bundle.osPath(&os_buf, spelled);
    if (userWrapperFor(ctx.vm, path)) |class_name| {
        const st = (try userStatCached(ctx, class_name, path, 2)) orelse return NativeResult.scalar(.{ .bool = false });
        return NativeResult.scalar(.{ .bool = (st.mode & 0o170000) == 0o040000 });
    }
    if (ftpUrl(ctx.vm, path)) {
        const st = (try ftpStatCached(ctx, path)) orelse return NativeResult.scalar(.{ .bool = false });
        return NativeResult.scalar(.{ .bool = (st.mode & 0o170000) == 0o040000 });
    }
    if (extractScheme(path)) |s| {
        if (isBuiltinWrapper(s) and isWrapperUnregistered(ctx.vm, s)) return NativeResult.scalar(.{ .bool = false });
    }
    if (std.mem.startsWith(u8, path, "phar://")) {
        const r = resolvePharPathWithCtx(path, ctx) orelse return NativeResult.scalar(.{ .bool = false });
        if (r.internal_path.len == 0) return NativeResult.scalar(.{ .bool = false }); // the archive is a file, not a dir
        var loaded = loadPhar(ctx.allocator, r.archive_path) catch return NativeResult.scalar(Value{ .bool = false });
        defer freePhar(ctx.allocator, &loaded);
        const normalized = normalizePharInternalPath(ctx.allocator, r.internal_path) catch return NativeResult.scalar(.{ .bool = false });
        defer ctx.allocator.free(normalized);
        return NativeResult.scalar(.{ .bool = loaded.parsed.isDir(normalized) });
    }
    if (bundle.find(path)) |hit| if (hit == .dir) return NativeResult.scalar(.{ .bool = true });
    var dir = std.Io.Dir.cwd().openDir(platform.io, path, .{}) catch return NativeResult.scalar(Value{ .bool = false });
    dir.close(platform.io);
    return NativeResult.scalar(.{ .bool = true });
}

// the path a file:// url names (other paths as they are), or null for a
// url with a remote host
fn localPath(path: []const u8) ?[]const u8 {
    return switch (fileUrl(path)) {
        .not_file => path,
        .local => |local| local,
        .remote => null,
    };
}

// an empty path or one with a nul byte names nothing; the exists-style
// checks answer false for it without a warning
fn usablePath(path: []const u8) bool {
    return path.len > 0 and std.mem.indexOfScalar(u8, path, 0) == null;
}

// true when a path names a plain file rather than a stream wrapper's url
// (php_stream_locate_url_wrapper finding the plain files wrapper)
fn isPlainPath(path: []const u8) bool {
    if (std.mem.startsWith(u8, path, "data:")) return false;
    const scheme = extractScheme(path) orelse return true;
    if (scheme.len == 0) return true;
    for (scheme) |c| if (!(std.ascii.isAlphanumeric(c) or c == '+' or c == '-' or c == '.')) return true;
    return std.ascii.eqlIgnoreCase(scheme, "file");
}

// php's php_check_open_basedir on a plain path, with its warning; true when
// open_basedir refuses it
pub fn basedirDenies(ctx: *NativeContext, func: []const u8, path: []const u8) RuntimeError!bool {
    if (open_basedir.setting(ctx.vm) == null or !isPlainPath(path)) return false;
    return !try open_basedir.allows(ctx.vm, func, path);
}

// php_basename: the last path segment, trailing separators ignored; a
// suffix comes off when something is left. windows also splits at a drive's
// colon
pub fn phpBasename(path: []const u8, suffix: []const u8) []const u8 {
    var end = path.len;
    while (end > 0 and (platform.isSep(path[end - 1]) or (platform.is_windows and path[end - 1] == ':' and driveColon(path, end - 1)))) end -= 1;
    if (end == 0) return "";
    var start = end;
    while (start > 0 and !platform.isSep(path[start - 1])) {
        if (platform.is_windows and path[start - 1] == ':' and driveColon(path, start - 1)) break;
        start -= 1;
    }
    var name = path[start..end];
    if (suffix.len > 0 and suffix.len < name.len and std.mem.endsWith(u8, name, suffix)) name = name[0 .. name.len - suffix.len];
    return name;
}

// a colon that ends a drive letter ("c:file")
fn driveColon(path: []const u8, at: usize) bool {
    return at == 1 and std.ascii.isAlphabetic(path[0]);
}

// zend_dirname: the path without its last segment and the separators around
// it; "." when there is no separator, the separator alone for the root
pub fn phpDirname(path: []const u8) []const u8 {
    var prefix: usize = 0;
    // a windows drive spec stays as written
    if (platform.is_windows and path.len >= 2 and std.ascii.isAlphabetic(path[0]) and path[1] == ':') {
        if (path.len == 2) return path;
        prefix = 2;
    }
    if (path.len == prefix) return path[0..prefix];
    var end = path.len;
    while (end > prefix and platform.isSep(path[end - 1])) end -= 1;
    if (end == prefix) return if (prefix == 0) platform.sep_str else path[0 .. prefix + 1];
    while (end > prefix and !platform.isSep(path[end - 1])) end -= 1;
    if (end == prefix) return if (prefix == 0) "." else path[0..prefix];
    while (end > prefix and platform.isSep(path[end - 1])) end -= 1;
    if (end == prefix) return if (prefix == 0) platform.sep_str else path[0 .. prefix + 1];
    return path[0..end];
}

fn native_basename(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const path = try strArg(ctx, args, "basename", 0, "path", false);
    const suffix = try strArg(ctx, args, "basename", 1, "suffix", false);
    return NativeResult.copyString(ctx.allocator, phpBasename(path, suffix));
}

fn native_dirname(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var path = try strArg(ctx, args, "dirname", 0, "path", false);
    var levels = try intArg(ctx, args, "dirname", 1, "levels", 1);
    if (levels < 1) return throwValueError(ctx, "dirname(): Argument #2 ($levels) must be greater than or equal to 1", .{});
    if (path.len == 0) return NativeResult.literal("");
    // each level strips one more segment, until a level changes nothing
    while (levels > 0) : (levels -= 1) {
        const up = phpDirname(path);
        const shrank = up.len < path.len;
        path = up;
        if (!shrank) break;
    }
    return NativeResult.copyString(ctx.allocator, path);
}

const PATHINFO_DIRNAME: i64 = 1;
const PATHINFO_BASENAME: i64 = 2;
const PATHINFO_EXTENSION: i64 = 4;
const PATHINFO_FILENAME: i64 = 8;
const PATHINFO_ALL: i64 = 15;

// pathinfo builds every part its flags ask for, in this order; one flag (or
// several) answers with the first part built, "" when there is none
fn native_pathinfo(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const path = try strArg(ctx, args, "pathinfo", 0, "path", false);
    const opt = try intArg(ctx, args, "pathinfo", 1, "flags", PATHINFO_ALL);
    if (opt < PATHINFO_DIRNAME or opt > PATHINFO_ALL) return throwValueError(ctx, "pathinfo(): Argument #2 ($flags) must be one of the PATHINFO_* constants", .{});
    if (opt < PATHINFO_ALL and opt & (opt - 1) != 0) return throwValueError(ctx, "pathinfo(): Argument #2 ($flags) must be only one of the PATHINFO_* constants", .{});
    const base = phpBasename(path, "");
    const dot = std.mem.lastIndexOfScalar(u8, base, '.');
    const Part = struct { key: []const u8, value: []const u8 };
    var parts: [4]Part = undefined;
    var count: usize = 0;
    if (opt & PATHINFO_DIRNAME != 0 and path.len > 0) {
        parts[count] = .{ .key = "dirname", .value = phpDirname(path) };
        count += 1;
    }
    if (opt & PATHINFO_BASENAME != 0) {
        parts[count] = .{ .key = "basename", .value = base };
        count += 1;
    }
    if (opt & PATHINFO_EXTENSION != 0) if (dot) |d| {
        parts[count] = .{ .key = "extension", .value = base[d + 1 ..] };
        count += 1;
    };
    if (opt & PATHINFO_FILENAME != 0) {
        parts[count] = .{ .key = "filename", .value = base[0 .. dot orelse base.len] };
        count += 1;
    }
    if (opt != PATHINFO_ALL) return NativeResult.copyString(ctx.allocator, if (count > 0) parts[0].value else "");
    var arr = try ctx.createArray();
    for (parts[0..count]) |part| try arr.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed(part.key) }, part.value);
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_realpath(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const given = try strArg(ctx, args, "realpath", 0, "path", true);
    // an empty path resolves the working directory, as "." does
    const spelled = if (given.len == 0) "." else given;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, spelled);
    if (bundle.canonicalPath(&buf, path)) |packed_path| return NativeResult.copyString(ctx.allocator, packed_path);
    var rp_buf: [realpath_cache.max_path]u8 = undefined;
    const resolved = if (platform.is_windows)
        platform.realpath(spelled, &buf) catch return NativeResult.scalar(Value{ .bool = false })
    else
        realpath_cache.realpath(ctx.vm, given, &rp_buf) orelse return NativeResult.scalar(Value{ .bool = false });
    if (open_basedir.setting(ctx.vm) != null and !try open_basedir.allows(ctx.vm, "realpath", resolved)) return NativeResult.scalar(Value{ .bool = false });
    return NativeResult.copyString(ctx.allocator, resolved);
}

// directory operations

fn native_mkdir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = try strArg(ctx, args, "mkdir", 0, "directory", true);
    const mode_arg = try intArg(ctx, args, "mkdir", 1, "permissions", 0o777);
    const recursive = args.len >= 3 and args[2].isTruthy();
    if (userWrapperFor(ctx.vm, spelled)) |class_name| {
        const context = try network.streamContext(ctx, if (args.len > 3) args[3] else null);
        // REPORT_ERRORS, and STREAM_MKDIR_RECURSIVE when asked
        const options: i64 = 8 | @as(i64, if (recursive) 1 else 0);
        return NativeResult.scalar(.{ .bool = try user_streams.mkdir(ctx, class_name, spelled, mode_arg, options, context) });
    }
    if (ftpUrl(ctx.vm, spelled)) {
        const context = try network.streamContext(ctx, if (args.len > 3) args[3] else null);
        return NativeResult.scalar(.{ .bool = try ftp_wrapper.mkdir(ctx, spelled, recursive, user_streams.REPORT_ERRORS, context) });
    }
    try useContext(ctx, args, 3);
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    var path = bundle.osPath(&os_buf, spelled);
    path = localPath(path) orelse path;
    if (open_basedir.setting(ctx.vm) != null and isPlainPath(path)) {
        var expanded_buf: [std.fs.max_path_bytes]u8 = undefined;
        const checked = if (recursive) (paths.expand(&expanded_buf, path) orelse path) else path;
        if (!try open_basedir.allows(ctx.vm, "mkdir", checked)) return NativeResult.scalar(.{ .bool = false });
    }
    if (bundle.find(path) != null) {
        try se.raise(ctx, .{ .code = .MkdirFailed, .wrapper = se.plainfile, .func = "mkdir" }, "File exists", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    bundle.prepareWrite(path, .create);
    makeDirectory(path, @truncate(@as(u64, @bitCast(mode_arg))), recursive) catch |err| {
        try se.raise(ctx, .{ .code = .MkdirFailed, .wrapper = se.plainfile, .func = "mkdir" }, "{s}", .{errorText(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    return NativeResult.scalar(.{ .bool = true });
}

fn makeDirectory(path: []const u8, mode: u32, recursive: bool) !void {
    if (path.len == 0) return error.FileNotFound;
    if (platform.is_windows) {
        if (!recursive) return std.Io.Dir.cwd().createDir(platform.io, path, .default_dir);
        // makePath succeeds on an existing directory; php's mkdir fails
        if (std.Io.Dir.cwd().access(platform.io, path, .{})) |_| return error.PathAlreadyExists else |_| {}
        return std.Io.Dir.cwd().createDirPath(platform.io, path);
    }
    // std.fs creates directories as 0755, php passes $mode (default 0777)
    // through to mkdir(2) and lets the umask narrow it
    const m: std.posix.mode_t = @intCast(mode & 0o7777);
    if (recursive) return makePathMode(path, m);
    return sys.mkdir(path, m);
}

// every missing directory along the path gets the same mode, as in php. an
// existing parent is fine, an existing final directory fails like mkdir(2)
fn makePathMode(path: []const u8, mode: std.posix.mode_t) !void {
    const full = std.mem.trimEnd(u8, path, "/");
    if (full.len == 0) return error.PathAlreadyExists;
    var end: usize = 0;
    while (end < full.len) {
        end = std.mem.indexOfScalarPos(u8, full, end + 1, '/') orelse full.len;
        sys.mkdir(full[0..end], mode) catch |err| switch (err) {
            error.PathAlreadyExists => if (end == full.len) return err,
            else => return err,
        };
    }
}

fn native_rmdir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = try strArg(ctx, args, "rmdir", 0, "directory", true);
    if (userWrapperFor(ctx.vm, spelled)) |class_name| {
        const context = try network.streamContext(ctx, if (args.len > 1) args[1] else null);
        return NativeResult.scalar(.{ .bool = try user_streams.rmdir(ctx, class_name, spelled, user_streams.REPORT_ERRORS, context) });
    }
    if (ftpUrl(ctx.vm, spelled)) {
        const context = try network.streamContext(ctx, if (args.len > 1) args[1] else null);
        return NativeResult.scalar(.{ .bool = try ftp_wrapper.rmdir(ctx, spelled, user_streams.REPORT_ERRORS, context) });
    }
    try useContext(ctx, args, 1);
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    var path = bundle.osPath(&os_buf, spelled);
    path = localPath(path) orelse path;
    if (try basedirDenies(ctx, "rmdir", path)) return NativeResult.scalar(.{ .bool = false });
    removeDirectory(path) catch |err| {
        try se.raise(ctx, .{ .code = .RmdirFailed, .wrapper = se.plainfile, .func = "rmdir" }, "{s}", .{errorText(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    clearStatAndRealpathCache();
    return NativeResult.scalar(.{ .bool = true });
}

fn removeDirectory(path: []const u8) !void {
    if (path.len == 0) return error.FileNotFound;
    if (bundle.listDir(path)) |listing| {
        var packed_names = listing;
        if (packed_names.next() != null) return error.DirNotEmpty;
    }
    std.Io.Dir.cwd().deleteDir(platform.io, path) catch |err| {
        if (err == error.FileNotFound and bundle.find(path) != null and bundle.remove(path)) return;
        return err;
    };
    _ = bundle.remove(path);
}

fn native_unlink(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = try strArg(ctx, args, "unlink", 0, "filename", true);
    try useContext(ctx, args, 1);
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    var path = bundle.osPath(&os_buf, spelled);
    if (userWrapperFor(ctx.vm, path)) |class_name| {
        const context = try network.streamContext(ctx, if (args.len > 1) args[1] else null);
        return NativeResult.scalar(.{ .bool = try user_streams.unlink(ctx, class_name, path, context) });
    }
    if (ftpUrl(ctx.vm, path)) {
        const context = try network.streamContext(ctx, if (args.len > 1) args[1] else null);
        const ok = try ftp_wrapper.unlink(ctx, path, user_streams.REPORT_ERRORS, context);
        if (ok) clearStatAndRealpathCache();
        return NativeResult.scalar(.{ .bool = ok });
    }
    if (extractScheme(path)) |s| {
        if (isBuiltinWrapper(s) and isWrapperUnregistered(ctx.vm, s)) return NativeResult.scalar(.{ .bool = false });
    }
    path = localPath(path) orelse path;
    if (try basedirDenies(ctx, "unlink", path)) return NativeResult.scalar(.{ .bool = false });
    deletePath(path) catch |err| {
        try se.raise(ctx, .{ .code = .UnlinkFailed, .wrapper = se.plainfile, .func = "unlink" }, "{s}", .{errorText(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    clearStatAndRealpathCache();
    return NativeResult.scalar(.{ .bool = true });
}

// deletes a file, hiding a packed copy the executable's application holds
pub fn unlinkPath(path: []const u8) NativeResult {
    deletePath(path) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = true });
}

fn deletePath(path: []const u8) !void {
    if (path.len == 0) return error.FileNotFound;
    std.Io.Dir.cwd().deleteFile(platform.io, path) catch |err| {
        if (err == error.FileNotFound and packedFileAt(path) and bundle.remove(path)) return;
        return err;
    };
    _ = bundle.remove(path);
}

fn packedFileAt(path: []const u8) bool {
    const hit = bundle.find(path) orelse return false;
    return hit == .file;
}

// php_copy_file_ctx where a user wrapper is involved: the wrappers' stats
// say whether either side is a directory, then the source is copied into
// the destination stream by stream
fn copyThroughStreams(ctx: *NativeContext, source: []const u8, dest: []const u8, context: ?Value) RuntimeError!NativeResult {
    const stat_of = struct {
        fn get(c: *NativeContext, path: []const u8, flags: i64) RuntimeError!?WrapperStat {
            if (userWrapperFor(c.vm, path)) |class| {
                const arr = (try user_streams.urlStat(c, class, path, flags)) orelse return null;
                return userStat(arr);
            }
            return plainStat(path, false);
        }
    }.get;
    if (try stat_of(ctx, source, 0)) |st| if (st.mode & 0o170000 == 0o040000) {
        try warn(ctx, "copy(): The first argument to copy() function cannot be a directory", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    if (try stat_of(ctx, dest, 2)) |st| if (st.mode & 0o170000 == 0o040000) {
        try warn(ctx, "copy(): The second argument to copy() function cannot be a directory", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    const src_v = (try openStreamValue(ctx, source, "rb", context)) orelse return NativeResult.scalar(.{ .bool = false });
    const src = src_v.resource;
    src.retain();
    defer ctx.vm.releaseValue(src_v);
    const dst_v = (try openStreamValue(ctx, dest, "wb", context)) orelse {
        _ = try closeStream(ctx, src);
        return NativeResult.scalar(.{ .bool = false });
    };
    const dst = dst_v.resource;
    dst.retain();
    defer ctx.vm.releaseValue(dst_v);
    var ok = true;
    var buf: [read_chunk]u8 = undefined;
    while (true) {
        const n = try streams.read(ctx, src, &buf);
        if (n <= 0) {
            if (n < 0) ok = false;
            break;
        }
        var rest = buf[0..@intCast(n)];
        while (rest.len > 0) {
            const w = try streams.write(ctx, dst, rest);
            if (w <= 0) {
                ok = false;
                break;
            }
            rest = rest[@intCast(w)..];
        }
        if (!ok) break;
    }
    _ = try closeStream(ctx, src);
    // php_copy_file_ctx: a destination whose close (its final flush) fails
    // fails the copy
    if (!try closeStream(ctx, dst)) ok = false;
    return NativeResult.scalar(.{ .bool = ok });
}

fn native_copy(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled_source = try strArg(ctx, args, "copy", 0, "from", true);
    const spelled_dest = try strArg(ctx, args, "copy", 1, "to", true);
    try useContext(ctx, args, 2);
    var source_buf: [std.fs.max_path_bytes]u8 = undefined;
    var dest_buf: [std.fs.max_path_bytes]u8 = undefined;
    var source = paths.streamPath(&source_buf, spelled_source);
    var dest = paths.streamPath(&dest_buf, spelled_dest);
    if (userWrapperFor(ctx.vm, source) != null or userWrapperFor(ctx.vm, dest) != null) return copyThroughStreams(ctx, source, dest, if (args.len > 2) args[2] else null);
    if (std.ascii.startsWithIgnoreCase(source, "file://")) source = source[7..];
    if (std.ascii.startsWithIgnoreCase(dest, "file://")) dest = dest[7..];

    // php_copy_file_ctx: a directory on either side is refused, and a file
    // copied onto itself fails quietly
    const plain_source = !paths.hasScheme(source);
    const shown_source = localPath(spelled_source) orelse spelled_source;
    const shown_dest = localPath(spelled_dest) orelse spelled_dest;
    if (plain_source and source.len > 0 and try basedirDenies(ctx, "copy", shown_source)) return NativeResult.scalar(.{ .bool = false });
    const dest_hidden = open_basedir.setting(ctx.vm) != null and dest.len > 0 and !paths.hasScheme(dest) and !try open_basedir.check(ctx.vm, "copy", shown_dest, false);
    const source_stat: ?WrapperStat = if (bundle.find(source)) |hit| packedStat(hit) else if (plain_source and source.len > 0) plainStat(source, false) else null;
    if (source_stat) |st| if (st.mode & 0o170000 == 0o040000) {
        try warn(ctx, "copy(): The first argument to copy() function cannot be a directory", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    if (paths.hasScheme(dest)) return NativeResult.scalar(.{ .bool = false });
    const dest_stat: ?WrapperStat = if (dest.len > 0 and !dest_hidden) plainStat(dest, false) else null;
    if (dest_stat) |st| if (st.mode & 0o170000 == 0o040000) {
        try warn(ctx, "copy(): The second argument to copy() function cannot be a directory", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    if (source_stat != null and dest_stat != null) {
        if (source_stat.?.ino != 0 and dest_stat.?.ino != 0) {
            if (source_stat.?.ino == dest_stat.?.ino and source_stat.?.dev == dest_stat.?.dev) return NativeResult.scalar(.{ .bool = false });
        } else {
            // no inode numbers (windows): the same file is the same expanded
            // path, compared without case there
            var sp_buf: [std.fs.max_path_bytes]u8 = undefined;
            var dp_buf: [std.fs.max_path_bytes]u8 = undefined;
            const sp = paths.expand(&sp_buf, source) orelse return NativeResult.scalar(.{ .bool = false });
            if (paths.expand(&dp_buf, dest)) |dp| {
                const same = if (platform.is_windows) std.ascii.eqlIgnoreCase(sp, dp) else std.mem.eql(u8, sp, dp);
                if (same) return NativeResult.scalar(.{ .bool = false });
            }
        }
    }

    // the source opens first, then the destination is created or truncated
    var wrapped: ?Value.String = null;
    defer if (wrapped) |w| w.release();
    var source_file: ?std.Io.File = null;
    defer if (source_file) |f| f.close(platform.io);
    try requirePath(ctx, source);
    if (bundle.find(source)) |hit| switch (hit) {
        .file => |entry| wrapped = try Value.String.create(ctx.allocator, entry.source),
        .dir => unreachable,
    } else if (!plain_source) {
        wrapped = (try readPath(ctx, source)) orelse {
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.wrapperOf(ctx.vm, source), .func = "copy" }, "Failed to open stream: operation failed", .{});
            return NativeResult.scalar(.{ .bool = false });
        };
    } else {
        source_file = openPlain(source) catch |err| {
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = "copy" }, "Failed to open stream: {s}", .{errorText(err)});
            return NativeResult.scalar(.{ .bool = false });
        };
    }
    transientStreams(ctx, 1);
    try requirePath(ctx, dest);
    if (dest_hidden) {
        _ = try open_basedir.allows(ctx.vm, "copy", shown_dest);
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = "copy" }, "Failed to open stream: Operation not permitted", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    bundle.prepareWrite(dest, .create);
    const dest_file = createPlain(dest) catch |err| {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = "copy" }, "Failed to open stream: {s}", .{errorText(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    defer dest_file.close(platform.io);
    transientStreams(ctx, 1);
    if (wrapped) |w| {
        platform.writeAll(dest_file, w.bytes()) catch return NativeResult.scalar(.{ .bool = false });
    } else {
        var buf: [64 * 1024]u8 = undefined;
        while (true) {
            const n = platform.read(source_file.?, &buf) catch return NativeResult.scalar(.{ .bool = false });
            if (n == 0) break;
            platform.writeAll(dest_file, buf[0..n]) catch return NativeResult.scalar(.{ .bool = false });
        }
    }
    return NativeResult.scalar(.{ .bool = true });
}

// php's stream opener refuses an empty path outright
fn requirePath(ctx: *NativeContext, path: []const u8) RuntimeError!void {
    if (path.len == 0) return throwValueError(ctx, "Path must not be empty", .{});
}

// a plain file opened for reading; an empty path names nothing
fn openPlain(path: []const u8) !std.Io.File {
    if (path.len == 0) return error.FileNotFound;
    const file = try std.Io.Dir.cwd().openFile(platform.io, path, .{});
    // windows' c runtime refuses to open a directory, which posix opens
    // for reading
    if (platform.is_windows) {
        const st = file.stat(platform.io) catch return file;
        if (st.kind == .directory) {
            file.close(platform.io);
            return error.IsDir;
        }
    }
    return file;
}

// a plain file created or truncated for writing, mode "wb"
fn createPlain(path: []const u8) !std.Io.File {
    if (path.len == 0) return error.FileNotFound;
    return std.Io.Dir.cwd().createFile(platform.io, path, .{ .truncate = true });
}

fn native_rename(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled_from = try strArg(ctx, args, "rename", 0, "from", true);
    const spelled_to = try strArg(ctx, args, "rename", 1, "to", true);
    const from_class = userWrapperFor(ctx.vm, spelled_from);
    const to_class = userWrapperFor(ctx.vm, spelled_to);
    if (from_class != null or to_class != null) {
        if (from_class == null or to_class == null or !std.mem.eql(u8, from_class.?, to_class.?)) {
            try warn(ctx, "rename(): Cannot rename a file across wrapper types", .{});
            return NativeResult.scalar(.{ .bool = false });
        }
        const context = try network.streamContext(ctx, if (args.len > 2) args[2] else null);
        return NativeResult.scalar(.{ .bool = try user_streams.rename(ctx, from_class.?, spelled_from, spelled_to, context) });
    }
    // ftp:// and ftps:// are one wrapper
    if (ftpUrl(ctx.vm, spelled_from) or ftpUrl(ctx.vm, spelled_to)) {
        if (!ftpUrl(ctx.vm, spelled_from) or !ftpUrl(ctx.vm, spelled_to)) {
            try warn(ctx, "rename(): Cannot rename a file across wrapper types", .{});
            return NativeResult.scalar(.{ .bool = false });
        }
        const context = try network.streamContext(ctx, if (args.len > 2) args[2] else null);
        const ok = try ftp_wrapper.rename(ctx, spelled_from, spelled_to, user_streams.REPORT_ERRORS, context);
        if (ok) clearStatAndRealpathCache();
        return NativeResult.scalar(.{ .bool = ok });
    }
    try useContext(ctx, args, 2);
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    var to_buf: [std.fs.max_path_bytes]u8 = undefined;
    var from = bundle.osPath(&os_buf, spelled_from);
    var to = bundle.osPath(&to_buf, spelled_to);
    if (std.ascii.startsWithIgnoreCase(from, "file://")) from = from[7..];
    if (std.ascii.startsWithIgnoreCase(to, "file://")) to = to[7..];
    if (try basedirDenies(ctx, "rename", from) or try basedirDenies(ctx, "rename", to)) return NativeResult.scalar(.{ .bool = false });
    bundle.prepareWrite(to, .create);
    bundle.prepareWrite(from, .edit);
    renamePath(from, to) catch |err| {
        // php's windows build words a failed rename with the system's message
        var win_buf: [1100]u8 = undefined;
        const text = if (platform.is_windows) @import("filesystem_win.zig").errorMessage(&win_buf, @import("filesystem_win.zig").errorCode(err)) else errorText(err);
        try se.raise(ctx, .{ .code = .RenameFailed, .wrapper = se.plainfile, .func = "rename" }, "{s}", .{text});
        return NativeResult.scalar(.{ .bool = false });
    };
    _ = bundle.remove(from);
    clearStatAndRealpathCache();
    return NativeResult.scalar(.{ .bool = true });
}

fn renamePath(from: []const u8, to: []const u8) !void {
    if (from.len == 0 or to.len == 0) return error.FileNotFound;
    std.Io.Dir.cwd().rename(from, std.Io.Dir.cwd(), to, platform.io) catch |err| {
        // across filesystems php copies the file and removes the original
        if (err != error.CrossDevice) return err;
        try std.Io.Dir.cwd().copyFile(from, std.Io.Dir.cwd(), to, platform.io, .{});
        try std.Io.Dir.cwd().deleteFile(platform.io, from);
    };
}

// directory listing

fn native_scandir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    if (args[0].string.bytes().len == 0) return throwValueError(ctx, "scandir(): Argument #1 ($directory) must not be empty", .{});
    // SCANDIR_SORT_ASCENDING=0, _DESCENDING=1, _NONE=2
    const order: i64 = if (args.len >= 2) try @import("string_ports.zig").Args.init(ctx, "scandir", args).long(1, "sorting_order") else 0;
    if (order < 0 or order > 2) return throwValueError(ctx, "scandir(): Argument #2 ($sorting_order) must be one of the SCANDIR_SORT_ASCENDING, SCANDIR_SORT_DESCENDING, or SCANDIR_SORT_NONE constants", .{});
    var names = std.ArrayListUnmanaged(Value.String).empty;
    defer names.deinit(ctx.allocator);
    defer for (names.items) |name| name.release();
    if (try basedirDenies(ctx, "scandir", args[0].string.bytes())) {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = "scandir" }, "Failed to open directory: Operation not permitted", .{});
        try warn(ctx, "scandir(): (errno 1): Operation not permitted", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (!try directoryNames(ctx, args[0].string.bytes(), &names, if (args.len > 2) args[2] else null)) {
        const err = dirOpenError(args[0].string.bytes());
        if (userWrapperFor(ctx.vm, args[0].string.bytes()) == null and !ftpUrl(ctx.vm, args[0].string.bytes())) {
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = "scandir" }, "Failed to open directory: {s}", .{err.text});
        }
        try warn(ctx, "scandir(): (errno {d}): {s}", .{ err.errno, err.text });
        return NativeResult.scalar(.{ .bool = false });
    }
    transientStreams(ctx, 1);

    if (order != 2) {
        const lessAsc = struct {
            fn f(_: void, a: Value.String, b: Value.String) bool {
                return std.mem.order(u8, a.bytes(), b.bytes()) == .lt;
            }
        }.f;
        const lessDesc = struct {
            fn f(_: void, a: Value.String, b: Value.String) bool {
                return std.mem.order(u8, a.bytes(), b.bytes()) == .gt;
            }
        }.f;
        if (order == 0) std.mem.sort(Value.String, names.items, {}, lessAsc) else std.mem.sort(Value.String, names.items, {}, lessDesc);
    }

    var result = try ctx.createArray();
    for (names.items) |n| try result.append(ctx.allocator, .{ .string = n });
    return NativeResult.borrowed(.{ .array = result });
}

// the names in a directory, `.` and `..` first: the disk and the executable's
// packed application both contribute, a name once; false when neither has the
// directory
// errno and its text
const DirOpenError = struct { errno: i64, text: []const u8 };

// why the plain wrapper's opendir failed, as strerror(errno) words it
fn dirOpenError(path: []const u8) DirOpenError {
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_path = bundle.osPath(&os_buf, path);
    var dir = std.Io.Dir.cwd().openDir(platform.io, dir_path, .{ .iterate = true }) catch |err| return switch (err) {
        error.FileNotFound, error.BadPathName => .{ .errno = 2, .text = "No such file or directory" },
        error.NotDir => .{ .errno = 20, .text = "Not a directory" },
        error.AccessDenied, error.PermissionDenied => .{ .errno = 13, .text = "Permission denied" },
        error.NameTooLong => .{ .errno = 36, .text = "File name too long" },
        error.SymLinkLoop => .{ .errno = 40, .text = "Too many levels of symbolic links" },
        else => .{ .errno = 2, .text = "No such file or directory" },
    };
    dir.close(platform.io);
    return .{ .errno = 2, .text = "No such file or directory" };
}

fn directoryNames(ctx: *NativeContext, path: []const u8, names: *std.ArrayListUnmanaged(Value.String), context_arg: ?Value) RuntimeError!bool {
    // the ftp wrapper's listing; its errors are out when it fails
    if (ftpUrl(ctx.vm, path)) {
        if (try ftp_wrapper.listDir(ctx, path, 0, try network.streamContext(ctx, context_arg), names)) {
            user_streams.tidyErrors();
            return true;
        }
        try user_streams.displayErrors(ctx, path, "Failed to open directory", "operation failed", "ftp");
        return false;
    }
    if (userWrapperFor(ctx.vm, path)) |class_name| {
        const context = try network.streamContext(ctx, null);
        const dh = (try user_streams.opendir(ctx, class_name, path, 0, context)) orelse {
            try user_streams.displayErrors(ctx, path, "Failed to open directory", "operation failed", se.user_space);
            return false;
        };
        user_streams.tidyErrors();
        dh.retain();
        defer ctx.vm.releaseValue(.{ .resource = dh });
        const w = fileHandleWrapper(dh).?;
        while (try user_streams.readdir(ctx, w)) |entry| {
            try names.append(ctx.allocator, entry);
        }
        try dh.set(ctx.allocator, "__open", .{ .bool = false });
        try user_streams.closedir(ctx, w);
        return true;
    }
    // php's glob stream: the matches' base names, in glob's order, none
    // when nothing matches
    if (std.mem.startsWith(u8, path, "glob://")) {
        const matched = try ctx.vm.callByName("glob", &.{.{ .string = Value.String.borrowed(path["glob://".len..]) }});
        if (matched != .array) return false;
        for (matched.array.entries.items) |e| {
            if (e.value != .string) continue;
            const full = e.value.string.bytes();
            const sep = std.mem.lastIndexOfAny(u8, full, if (platform.is_windows) "/\\" else "/");
            try appendName(ctx, names, if (sep) |p| full[p + 1 ..] else full);
        }
        return true;
    }
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const dir_path = bundle.osPath(&os_buf, path);
    var listing = bundle.listDir(dir_path);
    var dir_opt: ?std.Io.Dir = std.Io.Dir.cwd().openDir(platform.io, dir_path, .{ .iterate = true }) catch null;
    defer if (dir_opt) |*d| d.close(platform.io);
    if (listing == null and dir_opt == null) return false;
    try names.append(ctx.allocator, Value.String.borrowed("."));
    try names.append(ctx.allocator, Value.String.borrowed(".."));
    if (dir_opt) |*dir| {
        var iter = dir.iterate();
        while (iter.next(platform.io) catch null) |entry| try appendName(ctx, names, entry.name);
    }
    if (listing) |*packed_names| while (packed_names.next()) |child| {
        if (dir_opt) |dir| if (dirHas(dir, child.name)) continue;
        try appendName(ctx, names, child.name);
    };
    return true;
}

pub fn dirHas(dir: std.Io.Dir, name: []const u8) bool {
    dir.access(platform.io, name, .{}) catch |err| return err != error.FileNotFound;
    return true;
}

fn appendName(ctx: *NativeContext, names: *std.ArrayListUnmanaged(Value.String), bytes: []const u8) RuntimeError!void {
    const name = try Value.String.create(ctx.allocator, bytes);
    names.append(ctx.allocator, name) catch |err| {
        name.release();
        return err;
    };
}

// dir($path) returns a Directory object with path, handle, and read/rewind/
// close methods that delegate to the underlying DirectoryHandle. PHP's
// 'Directory' is a thin OO wrapper around opendir/readdir/rewinddir/closedir
fn native_dir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const handle = (try openDirectory(ctx, args, "dir")).value;
    if (handle != .resource) return NativeResult.scalar(.{ .bool = false });
    const obj = try ctx.createObject("Directory");
    try obj.set(ctx.allocator, "path", .{ .string = args[0].string });
    try obj.set(ctx.allocator, "handle", handle);
    return NativeResult.borrowed(.{ .object = obj });
}

// php_dir_get_directory_stream_from_this: the handle property must still be
// an open directory stream
fn directoryHandle(ctx: *NativeContext, comptime method: []const u8) RuntimeError!Value {
    const this = ctx.vm.currentFrame().vars.get("$this") orelse return error.RuntimeError;
    const h = if (this == .object) this.object.get("handle") else Value.null;
    if (h != .resource or !std.mem.eql(u8, h.resource.class_name, "DirectoryHandle")) {
        if (h == .resource and value_mod.resourceClosed(h.resource)) {
            try ctx.vm.setPendingException("TypeError", "Directory::" ++ method ++ "(): cannot use Directory resource after it has been closed");
            return error.RuntimeError;
        }
        try ctx.vm.setPendingException("Error", "Internal directory stream has been altered");
        return error.RuntimeError;
    }
    if (value_mod.resourceClosed(h.resource)) {
        try ctx.vm.setPendingException("TypeError", "Directory::" ++ method ++ "(): cannot use Directory resource after it has been closed");
        return error.RuntimeError;
    }
    return h;
}

fn directoryRead(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return native_readdir(ctx, &.{try directoryHandle(ctx, "read")});
}
fn directoryRewind(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return native_rewinddir(ctx, &.{try directoryHandle(ctx, "rewind")});
}
fn directoryClose(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return native_closedir(ctx, &.{try directoryHandle(ctx, "close")});
}

fn native_opendir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return openDirectory(ctx, args, "opendir");
}

fn openDirectory(ctx: *NativeContext, args: []const Value, comptime func: []const u8) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    if (userWrapperFor(ctx.vm, args[0].string.bytes())) |class_name| {
        const context = try network.streamContext(ctx, if (args.len > 1) args[1] else null);
        const path = args[0].string.bytes();
        const dh = (try user_streams.opendir(ctx, class_name, path, 0, context)) orelse {
            try user_streams.displayErrors(ctx, path, "Failed to open directory", "operation failed", se.user_space);
            return NativeResult.scalar(.{ .bool = false });
        };
        user_streams.tidyErrors();
        ctx.vm.rememberLastDirectory(dh);
        return NativeResult.borrowed(.{ .resource = dh });
    }
    try useContext(ctx, args, 1);
    if (try basedirDenies(ctx, func, localPath(args[0].string.bytes()) orelse args[0].string.bytes())) {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = func }, "Failed to open directory: Operation not permitted", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    var names = std.ArrayListUnmanaged(Value.String).empty;
    defer names.deinit(ctx.allocator);
    defer for (names.items) |name| name.release();
    if (!try directoryNames(ctx, args[0].string.bytes(), &names, if (args.len > 1) args[1] else null)) {
        if (ftpUrl(ctx.vm, args[0].string.bytes())) return NativeResult.scalar(.{ .bool = false });
        const err = dirOpenError(args[0].string.bytes());
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile, .func = func }, "Failed to open directory: {s}", .{err.text});
        return NativeResult.scalar(.{ .bool = false });
    }
    const names_arr = try ctx.vm.allocArray();
    for (names.items) |name| try names_arr.append(ctx.allocator, .{ .string = name });
    const obj = try ctx.createResource("DirectoryHandle");
    try obj.set(ctx.allocator, "__entries", .{ .array = names_arr });
    try obj.set(ctx.allocator, "__pos", .{ .int = 0 });
    try obj.set(ctx.allocator, "__open", .{ .bool = true });
    ctx.vm.rememberLastDirectory(obj);
    return NativeResult.borrowed(.{ .resource = obj });
}

// the directory a dir function acts on: its argument, or the directory
// opened last when it has none
fn dirArg(ctx: *NativeContext, args: []const Value, comptime func: []const u8) RuntimeError!*PhpObject {
    if (args.len == 0 or args[0] == .null) {
        try ctx.vm.raiseError(8192, func ++ "(): Passing null is deprecated, instead the last opened directory stream should be provided");
        const last = ctx.vm.last_directory orelse return throwStreamArg(ctx, "No resource supplied", .{});
        if (value_mod.resourceClosed(last)) return throwStreamArg(ctx, func ++ "(): Argument #1 ($dir_handle) must be an open stream resource", .{});
        return last;
    }
    return streamArg(ctx, args, .{ .func = func, .param = "dir_handle", .directory = true });
}

fn native_readdir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try dirArg(ctx, args, "readdir");
    if (fileHandleWrapper(obj)) |w| {
        const name = (try user_streams.readdir(ctx, w)) orelse return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(name);
    }
    const dir_entries = obj.get("__entries");
    if (dir_entries != .array) return NativeResult.scalar(.{ .bool = false });
    const pos = Value.toInt(obj.get("__pos"));
    if (pos < 0 or pos >= dir_entries.array.length()) return NativeResult.scalar(.{ .bool = false });
    const entry = dir_entries.array.entries.items[@intCast(pos)].value;
    try obj.set(ctx.allocator, "__pos", .{ .int = pos + 1 });
    return NativeResult.share(entry);
}

fn native_closedir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try dirArg(ctx, args, "closedir");
    try obj.set(ctx.allocator, "__open", .{ .bool = false });
    if (fileHandleWrapper(obj)) |w| try user_streams.closedir(ctx, w);
    if (ctx.vm.last_directory == obj) ctx.vm.forgetLastDirectory();
    return NativeResult.scalar(.null);
}

fn native_rewinddir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try dirArg(ctx, args, "rewinddir");
    if (fileHandleWrapper(obj)) |w| {
        try user_streams.rewinddir(ctx, w);
        return NativeResult.scalar(.null);
    }
    try obj.set(ctx.allocator, "__pos", .{ .int = 0 });
    return NativeResult.scalar(.null);
}

extern "c" fn fnmatch(pattern: [*:0]const u8, string: [*:0]const u8, flags: c_int) c_int;

fn native_fnmatch(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const pattern = try strArg(ctx, args, "fnmatch", 0, "pattern", true);
    const filename = try strArg(ctx, args, "fnmatch", 1, "filename", true);
    const flags = try intArg(ctx, args, "fnmatch", 2, "flags", 0);
    if (filename.len >= std.fs.max_path_bytes) {
        try warn(ctx, "fnmatch(): Filename exceeds the maximum allowed length of {d} characters", .{std.fs.max_path_bytes});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (pattern.len >= std.fs.max_path_bytes) {
        try warn(ctx, "fnmatch(): Pattern exceeds the maximum allowed length of {d} characters", .{std.fs.max_path_bytes});
        return NativeResult.scalar(.{ .bool = false });
    }
    // windows has no fnmatch(3); php brings its own bsd-style one there
    if (platform.is_windows) return NativeResult.scalar(.{ .bool = globMatchFlags(pattern, filename, flags) });
    const pattern_z = try ctx.allocator.dupeSentinel(u8, pattern, 0);
    defer ctx.allocator.free(pattern_z);
    const filename_z = try ctx.allocator.dupeSentinel(u8, filename, 0);
    defer ctx.allocator.free(filename_z);
    return NativeResult.scalar(.{ .bool = fnmatch(pattern_z.ptr, filename_z.ptr, @truncate(flags)) == 0 });
}

fn native_glob(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const pattern = try strArg(ctx, args, "glob", 0, "pattern", true);
    const flags = try intArg(ctx, args, "glob", 1, "flags", 0);
    const GLOB_BRACE: i64 = 128;
    const GLOB_ONLYDIR: i64 = 1073741824;
    const GLOB_NOSORT: i64 = 32;

    const result = try ctx.createArray();

    if ((flags & GLOB_BRACE) != 0) {
        if (std.mem.indexOfScalar(u8, pattern, '{')) |open| {
            if (std.mem.indexOfScalarPos(u8, pattern, open, '}')) |close| {
                const prefix = pattern[0..open];
                const suffix = pattern[close + 1 ..];
                const inner = pattern[open + 1 .. close];
                var it = std.mem.splitScalar(u8, inner, ',');
                while (it.next()) |alt| {
                    const expanded = try std.fmt.allocPrint(ctx.allocator, "{s}{s}{s}", .{ prefix, alt, suffix });
                    defer ctx.allocator.free(expanded);
                    try globAppend(ctx, result, expanded, flags);
                }
                if ((flags & GLOB_NOSORT) == 0) sortArrayValues(result);
                return NativeResult.borrowed(.{ .array = result });
            }
        }
    }

    try globAppend(ctx, result, pattern, flags);
    if ((flags & GLOB_NOSORT) == 0) sortArrayValues(result);
    // GLOB_NOCHECK: when no entries matched, return the literal pattern in
    // a single-element array instead of an empty array
    const GLOB_NOCHECK: i64 = 16;
    if (result.entries.items.len == 0 and (flags & GLOB_NOCHECK) != 0) {
        try result.appendCopiedString(ctx.allocator, pattern);
    }
    if (open_basedir.setting(ctx.vm) != null and result.entries.items.len > 0) {
        var limited = false;
        var kept = try ctx.createArray();
        for (result.entries.items) |entry| {
            if (entry.value == .string and !try open_basedir.check(ctx.vm, "glob", entry.value.string.bytes(), false)) {
                limited = true;
                continue;
            }
            try kept.append(ctx.allocator, entry.value);
        }
        if (limited) {
            if (kept.entries.items.len == 0) return NativeResult.scalar(.{ .bool = false });
            return NativeResult.borrowed(.{ .array = kept });
        }
    }
    _ = GLOB_ONLYDIR;
    return NativeResult.borrowed(.{ .array = result });
}

fn globAppend(ctx: *NativeContext, result: *PhpArray, pattern: []const u8, flags: i64) RuntimeError!void {
    // a pattern without wildcards names one path, found when it exists
    // ("..", "dir/", "/" included), as glob(3) checks it with lstat
    if (pattern.len > 0 and !globHasMagic(pattern)) return globLiteral(ctx, result, pattern, flags);
    const dir_path = if (std.mem.lastIndexOf(u8, pattern, "/")) |pos| pattern[0..pos] else "";
    // glob3: a directory component with wildcards matches directories, and
    // the rest of the pattern is matched inside each of them
    if (std.mem.indexOfAny(u8, dir_path, "*?[")) |magic| {
        const comp_start = if (std.mem.lastIndexOfScalar(u8, pattern[0..magic], '/')) |s| s + 1 else 0;
        const prefix = if (comp_start == 0) "" else if (comp_start == 1) "/" else pattern[0 .. comp_start - 1];
        return globWalk(ctx, result, prefix, pattern[comp_start..], flags);
    }
    const file_pattern = if (std.mem.lastIndexOf(u8, pattern, "/")) |pos| pattern[pos + 1 ..] else pattern;
    // "/x*" lists the root directory
    return globLeaf(ctx, result, dir_path, file_pattern, dir_path.len == 0 and std.mem.startsWith(u8, pattern, "/"), flags);
}

fn globHasMagic(pattern: []const u8) bool {
    return std.mem.indexOfAny(u8, pattern, if (platform.is_windows) "*?[" else "*?[\\") != null;
}

// GLOB_MARK appends the platform's directory separator (php's DEFAULT_SLASH)
const glob_mark = if (platform.is_windows) "\\" else "/";

fn globLiteral(ctx: *NativeContext, result: *PhpArray, path: []const u8, flags: i64) RuntimeError!void {
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const os_path = bundle.osPath(&os_buf, path);
    const is_dir = if (bundle.find(os_path)) |hit| hit == .dir else if (plainStat(os_path, true)) |st| blk: {
        if (st.mode & 0o170000 == 0o120000) break :blk if (plainStat(os_path, false)) |target| target.mode & 0o170000 == 0o040000 else false;
        break :blk st.mode & 0o170000 == 0o040000;
    } else return;
    if ((flags & 1073741824) != 0 and !is_dir) return;
    if ((flags & 8) != 0 and is_dir and path[path.len - 1] != glob_mark[0]) {
        const marked = try std.fmt.allocPrint(ctx.allocator, "{s}" ++ glob_mark, .{path});
        defer ctx.allocator.free(marked);
        return result.appendCopiedString(ctx.allocator, marked);
    }
    return result.appendCopiedString(ctx.allocator, path);
}

// a path under a directory reached already: "" is the working directory
fn globJoin(ctx: *NativeContext, prefix: []const u8, name: []const u8) ![]u8 {
    if (prefix.len == 0) return ctx.allocator.dupe(u8, name);
    if (prefix[prefix.len - 1] == '/') return std.fmt.allocPrint(ctx.allocator, "{s}{s}", .{ prefix, name });
    return std.fmt.allocPrint(ctx.allocator, "{s}/{s}", .{ prefix, name });
}

// glob3 over the components of `rest` below the directory `prefix`, which
// is a path found already and never read as a pattern again
fn globWalk(ctx: *NativeContext, result: *PhpArray, prefix: []const u8, rest: []const u8, flags: i64) RuntimeError!void {
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse {
        if (rest.len == 0 or !globHasMagic(rest)) {
            const path = try globJoin(ctx, prefix, rest);
            defer ctx.allocator.free(path);
            if (rest.len == 0 and (path.len == 0 or path[path.len - 1] != '/')) {
                const dir = try std.fmt.allocPrint(ctx.allocator, "{s}/", .{path});
                defer ctx.allocator.free(dir);
                return globLiteral(ctx, result, dir, flags);
            }
            return globLiteral(ctx, result, path, flags);
        }
        const rooted = std.mem.eql(u8, prefix, "/");
        return globLeaf(ctx, result, if (rooted) "" else prefix, rest, rooted, flags);
    };
    const comp = rest[0..slash];
    const tail = rest[slash + 1 ..];
    if (std.mem.indexOfAny(u8, comp, "*?[") == null) {
        const next = try globJoin(ctx, prefix, comp);
        defer ctx.allocator.free(next);
        return globWalk(ctx, result, next, tail, flags);
    }
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const os_dir = bundle.osPath(&os_buf, if (prefix.len == 0) "." else prefix);
    var dir = std.Io.Dir.cwd().openDir(platform.io, os_dir, .{ .iterate = true }) catch return;
    defer dir.close(platform.io);
    // the matching directories, in readdir's order (the results are sorted
    // at the end); . and .. are there for a component that starts with a dot
    var names: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (names.items) |n| ctx.allocator.free(n);
        names.deinit(ctx.allocator);
    }
    if (comp[0] == '.') for ([_][]const u8{ ".", ".." }) |dot| {
        if (globMatchFlags(comp, dot, 4)) try names.append(ctx.allocator, try ctx.allocator.dupe(u8, dot));
    };
    var iter = dir.iterate();
    while (iter.next(platform.io) catch null) |entry| {
        if (!globMatchFlags(comp, entry.name, 4)) continue;
        const is_dir = entry.kind == .directory or (entry.kind == .sym_link and blk: {
            const st = dir.statFile(platform.io, entry.name, .{}) catch break :blk false;
            break :blk st.kind == .directory;
        });
        if (is_dir) try names.append(ctx.allocator, try ctx.allocator.dupe(u8, entry.name));
    }
    for (names.items) |name| {
        const next = try globJoin(ctx, prefix, name);
        defer ctx.allocator.free(next);
        try globWalk(ctx, result, next, tail, flags);
    }
}

// the last component's matches in one directory
fn globLeaf(ctx: *NativeContext, result: *PhpArray, dir_path: []const u8, file_pattern: []const u8, rooted: bool, flags: i64) RuntimeError!void {
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const os_dir = bundle.osPath(&os_buf, if (dir_path.len == 0 and !rooted) "." else if (dir_path.len == 0) "/" else dir_path);
    var dir_opt: ?std.Io.Dir = std.Io.Dir.cwd().openDir(platform.io, os_dir, .{ .iterate = true }) catch null;
    defer if (dir_opt) |*d| d.close(platform.io);
    if (dir_opt) |*dir| {
        // readdir's . and .. are there for a pattern that starts with a dot
        if (file_pattern.len > 0 and file_pattern[0] == '.') for ([_][]const u8{ ".", ".." }) |name| {
            try globAppendEntry(ctx, result, .{ .dir_path = dir_path, .pattern = file_pattern, .name = name, .is_dir = true, .flags = flags, .rooted = rooted });
        };
        var iter = dir.iterate();
        while (iter.next(platform.io) catch null) |entry| {
            try globAppendEntry(ctx, result, .{ .dir_path = dir_path, .pattern = file_pattern, .name = entry.name, .is_dir = entry.kind == .directory, .flags = flags, .rooted = rooted });
        }
    }
    // the executable's packed application contributes what the disk lacks
    var listing = bundle.listDir(os_dir) orelse return;
    while (listing.next()) |child| {
        if (dir_opt) |dir| if (dirHas(dir, child.name)) continue;
        try globAppendEntry(ctx, result, .{ .dir_path = dir_path, .pattern = file_pattern, .name = child.name, .is_dir = child.kind == .dir, .flags = flags, .rooted = rooted });
    }
}

const GlobEntry = struct { dir_path: []const u8, pattern: []const u8, name: []const u8, is_dir: bool, flags: i64, rooted: bool = false };

fn globAppendEntry(ctx: *NativeContext, result: *PhpArray, entry: GlobEntry) !void {
    const GLOB_ONLYDIR: i64 = 1073741824;
    const GLOB_MARK: i64 = 8;
    const FNM_PERIOD: i64 = 4;
    // glob excludes dotfiles unless the pattern explicitly starts with '.'
    if (!globMatchFlags(entry.pattern, entry.name, FNM_PERIOD)) return;
    if ((entry.flags & GLOB_ONLYDIR) != 0 and !entry.is_dir) return;
    var path_buf: [4096]u8 = undefined;
    const slash: []const u8 = if ((entry.flags & GLOB_MARK) != 0 and entry.is_dir) glob_mark else "";
    const full = if (entry.dir_path.len == 0 and !entry.rooted)
        std.fmt.bufPrint(&path_buf, "{s}{s}", .{ entry.name, slash }) catch return
    else
        std.fmt.bufPrint(&path_buf, "{s}/{s}{s}", .{ entry.dir_path, entry.name, slash }) catch return;
    try result.appendCopiedString(ctx.allocator, full);
}

fn sortArrayValues(arr: *PhpArray) void {
    const items = arr.entries.items;
    const Entry = PhpArray.Entry;
    std.sort.pdq(Entry, items, {}, struct {
        fn lt(_: void, a: Entry, b: Entry) bool {
            if (a.value != .string or b.value != .string) return false;
            return std.mem.order(u8, a.value.string.bytes(), b.value.string.bytes()) == .lt;
        }
    }.lt);
    for (items, 0..) |*entry, i| entry.key = .{ .int = @intCast(i) };
}

fn globMatch(pattern: []const u8, name: []const u8) bool {
    return globMatchFlags(pattern, name, 0);
}

fn globMatchFlags(pattern: []const u8, name: []const u8, flags: i64) bool {
    const FNM_PATHNAME: i64 = 2;
    const FNM_PERIOD: i64 = 4;
    const FNM_CASEFOLD: i64 = 16;
    const casefold = (flags & FNM_CASEFOLD) != 0;
    const pathname = (flags & FNM_PATHNAME) != 0;
    const period = (flags & FNM_PERIOD) != 0;

    // FNM_PERIOD: a leading '.' must be matched explicitly (not by * ? or [class])
    if (period and name.len > 0 and name[0] == '.') {
        if (pattern.len == 0 or pattern[0] != '.') return false;
    }

    const eq = struct {
        fn f(a: u8, b: u8, ci: bool) bool {
            if (a == b) return true;
            if (!ci) return false;
            const al = if (a >= 'A' and a <= 'Z') a + 32 else a;
            const bl = if (b >= 'A' and b <= 'Z') b + 32 else b;
            return al == bl;
        }
    }.f;

    var pi: usize = 0;
    var ni: usize = 0;
    var star_pi: ?usize = null;
    var star_ni: ?usize = null;

    while (ni < name.len or pi < pattern.len) {
        if (pi < pattern.len and pattern[pi] == '*') {
            star_pi = pi;
            star_ni = ni;
            pi += 1;
            continue;
        }
        if (pi < pattern.len and ni < name.len) {
            // FNM_PATHNAME: '/' in name must be matched literally; * and ? don't cross it
            if (pathname and name[ni] == '/' and pattern[pi] != '/') {
                // fall through to backtrack
            } else if (pattern[pi] == '?' or eq(pattern[pi], name[ni], casefold)) {
                pi += 1;
                ni += 1;
                continue;
            } else if (pattern[pi] == '[') {
                // a leading '!' or '^' negates the class (php_glob.c takes
                // '^' as '!' since php 8.5.13), and the class's first
                // character is itself even when it is ']'
                var negate = false;
                var class_start = pi + 1;
                if (class_start < pattern.len and (pattern[class_start] == '!' or pattern[class_start] == '^')) {
                    negate = true;
                    class_start += 1;
                }
                if (std.mem.indexOfScalarPos(u8, pattern, @min(class_start + 1, pattern.len), ']')) |close| {
                    const c = name[ni];
                    var matched = false;
                    var k = class_start;
                    while (k < close) {
                        if (k + 2 < close and pattern[k + 1] == '-') {
                            const lo = pattern[k];
                            const hi = pattern[k + 2];
                            if (c >= lo and c <= hi) matched = true;
                            if (casefold) {
                                const cl = if (c >= 'A' and c <= 'Z') c + 32 else c;
                                if (cl >= lo and cl <= hi) matched = true;
                            }
                            k += 3;
                        } else {
                            if (eq(pattern[k], c, casefold)) matched = true;
                            k += 1;
                        }
                    }
                    if (matched != negate) {
                        pi = close + 1;
                        ni += 1;
                        continue;
                    }
                }
            }
        }
        if (star_pi) |sp| {
            pi = sp + 1;
            star_ni.? += 1;
            ni = star_ni.?;
            if (ni > name.len) return false;
            continue;
        }
        return false;
    }
    return true;
}

// file info

fn native_is_readable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = localPath(try strArg(ctx, args, "is_readable", 0, "filename", true)) orelse return NativeResult.scalar(.{ .bool = false });
    if (!usablePath(spelled)) return NativeResult.scalar(.{ .bool = false });
    if (try basedirDenies(ctx, "is_readable", spelled)) return NativeResult.scalar(.{ .bool = false });
    if (std.mem.startsWith(u8, spelled, "phar://")) return native_is_file(ctx, args);
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, spelled);
    if (bundle.find(path) != null) return NativeResult.scalar(.{ .bool = true });
    std.Io.Dir.cwd().access(platform.io, path, .{ .read = true }) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = true });
}

fn native_is_writable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = localPath(try strArg(ctx, args, "is_writable", 0, "filename", true)) orelse return NativeResult.scalar(.{ .bool = false });
    if (!usablePath(spelled)) return NativeResult.scalar(.{ .bool = false });
    if (try basedirDenies(ctx, "is_writable", spelled)) return NativeResult.scalar(.{ .bool = false });
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, spelled);
    if (bundle.find(path) != null) return NativeResult.scalar(.{ .bool = writableAncestor(path) });
    std.Io.Dir.cwd().access(platform.io, path, .{ .write = true }) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = !platform.isReadOnly(path) });
}

// a packed path is writable where its copy would go: the nearest directory
// above it that the disk holds
fn writableAncestor(path: []const u8) bool {
    var dir = std.fs.path.dirname(path) orelse ".";
    while (true) {
        std.Io.Dir.cwd().access(platform.io, dir, .{ .write = true }) catch |err| {
            if (err != error.FileNotFound) return false;
            dir = std.fs.path.dirname(dir) orelse return false;
            continue;
        };
        return !platform.isReadOnly(dir);
    }
}

fn native_is_executable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = localPath(try strArg(ctx, args, "is_executable", 0, "filename", true)) orelse return NativeResult.scalar(.{ .bool = false });
    if (!usablePath(spelled)) return NativeResult.scalar(.{ .bool = false });
    if (try basedirDenies(ctx, "is_executable", spelled)) return NativeResult.scalar(.{ .bool = false });
    const path = spelled;
    if (platform.is_windows) {
        std.Io.Dir.cwd().access(platform.io, path, .{}) catch return NativeResult.scalar(.{ .bool = false });
        const ext = std.fs.path.extension(path);
        inline for (.{ ".exe", ".bat", ".cmd", ".com" }) |e| if (std.ascii.eqlIgnoreCase(ext, e)) return NativeResult.scalar(.{ .bool = true });
        return NativeResult.scalar(.{ .bool = false });
    }
    sys.access(path, std.posix.X_OK) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = true });
}

// what stat() reports for a path served by a stream wrapper; plain files
// keep the full struct stat path in native_stat
pub const WrapperStat = struct {
    dev: i64 = 0,
    ino: i64 = 0,
    mode: i64,
    nlink: i64 = 1,
    uid: i64 = 0,
    gid: i64 = 0,
    rdev: i64 = -1,
    size: i64,
    atime: i64,
    mtime: i64,
    ctime: i64,
    blksize: i64 = -1,
    blocks: i64 = -1,
};

// statbuf_from_array: the fields a user wrapper's stat array names, each
// as an int; what it leaves out is 0
pub fn userStat(arr: *PhpArray) WrapperStat {
    const f = struct {
        fn get(a: *PhpArray, name: []const u8) i64 {
            return Value.toInt(a.get(.{ .string = Value.String.borrowed(name) }));
        }
    }.get;
    return .{
        .dev = f(arr, "dev"),
        .ino = f(arr, "ino"),
        .mode = f(arr, "mode"),
        .nlink = f(arr, "nlink"),
        .uid = f(arr, "uid"),
        .gid = f(arr, "gid"),
        .rdev = f(arr, "rdev"),
        .size = f(arr, "size"),
        .atime = f(arr, "atime"),
        .mtime = f(arr, "mtime"),
        .ctime = f(arr, "ctime"),
        .blksize = f(arr, "blksize"),
        .blocks = f(arr, "blocks"),
    };
}

// the stat of a path behind a user wrapper, phar://, or compress.zlib://;
// null when the path does not use one, `missing` when it does not exist
const StatLookup = union(enum) { not_wrapped, missing, found: WrapperStat };

// packed files are read-only, their writes going to a copy on disk
fn packedStat(hit: bundle.Hit) WrapperStat {
    return switch (hit) {
        .file => |entry| .{ .mode = 0o100444, .size = @intCast(entry.source.len), .atime = entry.mtime, .mtime = entry.mtime, .ctime = entry.mtime },
        .dir => .{ .mode = 0o040555, .size = 0, .atime = 0, .mtime = 0, .ctime = 0 },
    };
}

// php_stat keeps the last path it statted and its result until
// clearstatcache() or a file operation drops it; zphp keeps it for paths a
// user wrapper serves, where the wrapper sees how often it is asked
threadlocal var stat_cache_path: ?[]u8 = null;
threadlocal var stat_cache_value: WrapperStat = undefined;
threadlocal var stat_cache_allocator: ?Allocator = null;

// the per-thread stream state a request leaves behind
pub fn resetStreamState() void {
    clearStatCache();
    user_streams.freeErrorLog();
    network.resetPersistentStreams();
}

pub fn clearStatCache() void {
    if (stat_cache_path) |p| stat_cache_allocator.?.free(p);
    stat_cache_path = null;
}

// php_clear_stat_cache(1, NULL, 0): what unlink, rename and rmdir do
pub fn clearStatAndRealpathCache() void {
    clearStatCache();
    realpath_cache.clean();
}

// php_stat for a path a user wrapper serves: the cached stat of the same
// path, else url_stat (php adds PHP_STREAM_URL_STAT_IGNORE_OPEN_BASEDIR)
// php_stat for an ftp url: the cached stat of the same path, else the
// wrapper's url_stat
fn ftpStatCached(ctx: *NativeContext, path: []const u8) RuntimeError!?WrapperStat {
    if (stat_cache_path) |cached| if (std.mem.eql(u8, cached, path)) return stat_cache_value;
    const st = (try ftp_wrapper.urlStat(ctx, path, try network.streamContext(ctx, null))) orelse return null;
    clearStatCache();
    stat_cache_path = try ctx.allocator.dupe(u8, path);
    stat_cache_allocator = ctx.allocator;
    stat_cache_value = st;
    return st;
}

fn userStatCached(ctx: *NativeContext, class_name: []const u8, path: []const u8, flags: i64) RuntimeError!?WrapperStat {
    if (stat_cache_path) |cached| if (std.mem.eql(u8, cached, path)) return stat_cache_value;
    const arr = (try dispatchUserStat(ctx, class_name, path, flags | 4)) orelse return null;
    const st = userStat(arr);
    clearStatCache();
    stat_cache_path = try ctx.allocator.dupe(u8, path);
    stat_cache_allocator = ctx.allocator;
    stat_cache_value = st;
    return st;
}

fn statWrapped(ctx: *NativeContext, path: []const u8) RuntimeError!StatLookup {
    if (bundle.find(path)) |hit| return .{ .found = packedStat(hit) };
    if (ftpUrl(ctx.vm, path)) return if (try ftpStatCached(ctx, path)) |st| .{ .found = st } else .missing;
    if (userWrapperFor(ctx.vm, path)) |class_name| {
        return if (try userStatCached(ctx, class_name, path, 0)) |st| .{ .found = st } else .missing;
    }
    if (std.mem.startsWith(u8, path, "phar://")) {
        const r = resolvePharPathWithCtx(path, ctx) orelse return .missing;
        const archive = platform.statPath(r.archive_path) catch return .missing;
        const archive_mtime: i64 = @intCast(@divFloor(archive.mtime.nanoseconds, 1_000_000_000));
        const dir = WrapperStat{ .mode = 0o040555, .size = 0, .atime = archive_mtime, .mtime = archive_mtime, .ctime = archive_mtime };
        if (r.internal_path.len == 0) return .{ .found = dir };
        var loaded = loadPhar(ctx.allocator, r.archive_path) catch return .missing;
        defer freePhar(ctx.allocator, &loaded);
        const normalized = normalizePharInternalPath(ctx.allocator, r.internal_path) catch return .missing;
        defer ctx.allocator.free(normalized);
        if (loaded.parsed.lookup(normalized)) |entry| {
            const t: i64 = entry.timestamp;
            // php reports entries without write bits under its default phar.readonly
            return .{ .found = .{ .mode = 0o100000 | @as(i64, entry.flags & 0o555), .size = entry.uncompressed_size, .atime = t, .mtime = t, .ctime = t } };
        }
        if (loaded.parsed.isDir(normalized)) return .{ .found = dir };
        return .missing;
    }
    if (std.mem.startsWith(u8, path, ZLIB_PREFIX)) {
        const st = platform.statPath(path[ZLIB_PREFIX.len..]) catch return .missing;
        const sec = struct {
            fn of(ts: std.Io.Timestamp) i64 {
                return @intCast(@divFloor(ts.nanoseconds, 1_000_000_000));
            }
        }.of;
        return .{ .found = .{ .mode = 0o100644, .size = @intCast(st.size), .atime = sec(st.atime orelse st.mtime), .mtime = sec(st.mtime), .ctime = sec(st.ctime) } };
    }
    return .not_wrapped;
}

fn fromSysStat(st: sys.Stat) WrapperStat {
    return .{
        .dev = @bitCast(st.dev),
        .ino = @bitCast(st.ino),
        .mode = st.mode,
        .nlink = @bitCast(st.nlink),
        .uid = st.uid,
        .gid = st.gid,
        .rdev = @bitCast(st.rdev),
        .size = st.size,
        .atime = st.atime,
        .mtime = st.mtime,
        .ctime = st.ctime,
        .blksize = st.blksize,
        .blocks = st.blocks,
    };
}

// the stat of a plain path; lstat when link is set. windows reports no
// owner, inode, or block accounting
fn plainStat(path: []const u8, link: bool) ?WrapperStat {
    if (platform.is_windows) {
        const st = platform.statPath(path) catch return null;
        const sec = struct {
            fn of(ts: std.Io.Timestamp) i64 {
                return @intCast(@divFloor(ts.nanoseconds, 1_000_000_000));
            }
        }.of;
        return .{ .mode = platform.modeOf(st), .size = @intCast(st.size), .rdev = 0, .atime = sec(st.atime orelse st.mtime), .mtime = sec(st.mtime), .ctime = sec(st.ctime) };
    } else {
        return fromSysStat((if (link) sys.lstat(path) else sys.stat(path)) catch return null);
    }
}

// php_stat: the stat of a path through whichever wrapper serves it, or null
// with php's "stat failed" warning (an empty name fails quietly)
fn phpStat(ctx: *NativeContext, spelled: []const u8, comptime fn_name: []const u8, comptime link: bool) RuntimeError!?WrapperStat {
    if (spelled.len == 0) return null;
    if (std.mem.indexOfScalar(u8, spelled, 0) != null) {
        try warn(ctx, fn_name ++ "(): Filename contains null byte", .{});
        return null;
    }
    if (localPath(spelled)) |local| if (try basedirDenies(ctx, fn_name, local)) return null;
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, localPath(spelled) orelse "");
    const found: ?WrapperStat = if (path.len == 0) null else switch (try statWrapped(ctx, path)) {
        .found => |st| st,
        .missing => null,
        .not_wrapped => plainStat(path, link),
    };
    if (found == null) try warn(ctx, fn_name ++ "(): " ++ (if (link) "Lstat" else "stat") ++ " failed for {s}", .{spelled});
    return found;
}

const StatField = enum { size, atime, mtime, ctime, ino, mode, uid, gid };

// filesize, fileinode, fileperms and the rest: one field of the path's stat
fn statOne(ctx: *NativeContext, args: []const Value, comptime field: StatField, comptime fn_name: []const u8) RuntimeError!NativeResult {
    const st = (try phpStat(ctx, try strArg(ctx, args, fn_name, 0, "filename", true), fn_name, false)) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .int = @field(st, @tagName(field)) });
}

fn native_filesize(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .size, "filesize");
}

fn native_filemtime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .mtime, "filemtime");
}

fn native_fileatime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .atime, "fileatime");
}

fn native_filectime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .ctime, "filectime");
}

fn native_fileinode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .ino, "fileinode");
}

fn native_filetype(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const st = (try phpStat(ctx, try strArg(ctx, args, "filetype", 0, "filename", true), "filetype", true)) orelse return NativeResult.scalar(.{ .bool = false });
    const name: []const u8 = switch (st.mode & 0o170000) {
        0o120000 => "link",
        0o010000 => "fifo",
        0o020000 => "char",
        0o040000 => "dir",
        0o060000 => "block",
        0o100000 => "file",
        0o140000 => "socket",
        else => {
            try notice(ctx, "filetype(): Unknown file type ({d})", .{st.mode & 0o170000});
            return NativeResult.literal("unknown");
        },
    };
    return .{ .value = .{ .string = Value.String.borrowed(name) } };
}

// read file into array of lines

fn native_file(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const filename = try strArg(ctx, args, "file", 0, "filename", true);
    const flags = try intArg(ctx, args, "file", 1, "flags", 0);
    // FILE_USE_INCLUDE_PATH | FILE_IGNORE_NEW_LINES | FILE_SKIP_EMPTY_LINES | FILE_NO_DEFAULT_CONTEXT
    if (flags & ~@as(i64, 23) != 0) return throwValueError(ctx, "file(): Argument #2 ($flags) must be a valid flag value", .{});
    try useContext(ctx, args, 2);
    const path = try includePathLookup(ctx, filename, (flags & FILE_USE_INCLUDE_PATH) != 0);
    const content = (try readPathAs(ctx, path, "file")) orelse return NativeResult.scalar(.{ .bool = false });
    defer content.release();
    transientStreams(ctx, 1);
    const ignore_newlines = (flags & FILE_IGNORE_NEW_LINES) != 0;
    // FILE_SKIP_EMPTY_LINES only takes effect together with FILE_IGNORE_NEW_LINES
    const skip_empty = (flags & FILE_SKIP_EMPTY_LINES) != 0 and ignore_newlines;

    const result = try ctx.createArray();
    var lines = std.mem.splitScalar(u8, content.bytes(), '\n');
    while (lines.next()) |line| {
        const last = lines.index == null;
        if (last and line.len == 0) break;
        if (!ignore_newlines) {
            try appendOwnedString(ctx, result, if (last) line else line.ptr[0 .. line.len + 1]);
            continue;
        }
        const text = if (!last and std.mem.endsWith(u8, line, "\r")) line[0 .. line.len - 1] else line;
        if (skip_empty and text.len == 0) continue;
        try appendOwnedString(ctx, result, text);
    }
    return NativeResult.borrowed(.{ .array = result });
}

fn native_readfile(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const filename = try strArg(ctx, args, "readfile", 0, "filename", true);
    try useContext(ctx, args, 2);
    const path = try includePathLookup(ctx, filename, args.len > 1 and args[1].isTruthy());
    const content = (try readPathAs(ctx, path, "readfile")) orelse return NativeResult.scalar(.{ .bool = false });
    defer content.release();
    transientStreams(ctx, 1);
    try ctx.vm.output.appendSlice(ctx.allocator, content.bytes());
    return NativeResult.scalar(.{ .int = @intCast(content.bytes().len) });
}

const FILE_USE_INCLUDE_PATH: i64 = 1;
const FILE_IGNORE_NEW_LINES: i64 = 2;
const FILE_SKIP_EMPTY_LINES: i64 = 4;

// FILE_USE_INCLUDE_PATH: a plain name is looked up the way include looks it
// up, and one include cannot find is opened as given
pub fn includePathLookup(ctx: *NativeContext, path: []const u8, use: bool) RuntimeError![]const u8 {
    if (!use or includes.hasScheme(path)) return path;
    return (try includes.resolve(ctx.vm, path)) orelse path;
}

// file handle operations (fopen/fclose/fread/fwrite/fgets/feof/fseek/ftell)

fn native_gzopen(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    // gzopen($path, $mode) opens a gzipped file with transparent compression.
    // route through fopen with the compress.zlib stream wrapper so a single
    // backend handles read/write, seek, eof, etc
    if (args.len < 2 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const path = args[0].string.bytes();
    if (std.mem.startsWith(u8, path, "compress.zlib://")) {
        return native_fopen(ctx, args);
    }
    const wrapped = try std.fmt.allocPrint(ctx.allocator, "compress.zlib://{s}", .{path});
    defer ctx.allocator.free(wrapped);
    var new_args: [4]Value = undefined;
    new_args[0] = .{ .string = Value.String.borrowed(wrapped) };
    var i: usize = 1;
    while (i < args.len and i < new_args.len) : (i += 1) new_args[i] = args[i];
    return native_fopen(ctx, new_args[0..i]);
}

fn appendOwnedString(ctx: *NativeContext, arr: *PhpArray, bytes: []const u8) !void {
    const s = try Value.String.create(ctx.allocator, bytes);
    defer s.release();
    try arr.append(ctx.allocator, .{ .string = s });
}

fn native_gzfile(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    // gzfile($path) reads the whole gzipped file and returns an array of lines
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const path = args[0].string.bytes();
    // php_stream_gzopen takes the path with or without the prefix
    const wrapped = try std.fmt.allocPrint(ctx.allocator, "compress.zlib://{s}", .{if (std.mem.startsWith(u8, path, ZLIB_PREFIX)) path[ZLIB_PREFIX.len..] else path});
    defer ctx.allocator.free(wrapped);
    var fgc_args = [_]Value{.{ .string = Value.String.borrowed(wrapped) }};
    const contents_val = (try native_file_get_contents(ctx, &fgc_args)).value;
    if (contents_val != .string) return NativeResult.scalar(.{ .bool = false });
    defer contents_val.string.release();
    const arr = try ctx.createArray();
    const contents = contents_val.string.bytes();
    var start: usize = 0;
    var pos: usize = 0;
    while (pos < contents.len) : (pos += 1) {
        if (contents[pos] == '\n') {
            try appendOwnedString(ctx, arr, contents[start .. pos + 1]);
            start = pos + 1;
        }
    }
    if (start < contents.len) try appendOwnedString(ctx, arr, contents[start..]);
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_fopen(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const result = try openWithWrapper(ctx, args);
    if (result.value == .resource) {
        try attachContext(ctx, result.value.resource, if (args.len > 3) args[3] else null);
        // a file:// url opened as a plain file keeps its spelling as the uri
        if (args[0] == .string and fileUrl(args[0].string.bytes()) == .local)
            try result.value.resource.setCopiedString(ctx.allocator, "__path", args[0].string.bytes());
    }
    return result;
}

// _php_stream_open_wrapper_ex: a stream keeps the context it was opened
// with, unless that is the default context or it has one of its own
pub fn attachContext(ctx: *NativeContext, stream: *PhpObject, arg: ?Value) RuntimeError!void {
    const v = arg orelse return;
    if (v != .resource or !std.mem.eql(u8, v.resource.class_name, "StreamContext")) return;
    if (ctx.vm.default_stream_context == v.resource) return;
    if (stream.get("__context") == .resource) return;
    try stream.set(ctx.allocator, "__context", v);
}

fn openWithWrapper(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const given_path = try strArg(ctx, args, "fopen", 0, "filename", true);
    const mode = try strArg(ctx, args, "fopen", 1, "mode", false);
    if (given_path.len == 0) return throwValueError(ctx, "Path must not be empty", .{});
    try useContext(ctx, args, 3);
    // the include path finds an existing file for any read mode, r+ included
    const reading = mode.len > 0 and mode[0] == 'r';
    var path = try includePathLookup(ctx, given_path, reading and args.len > 2 and args[2].isTruthy());

    if (userWrapperFor(ctx.vm, path)) |class_name| {
        return NativeResult.borrowed((try openUserStream(ctx, class_name, path, mode, user_streams.REPORT_ERRORS, if (args.len > 3) args[3] else null)) orelse Value{ .bool = false });
    }
    // a scheme nothing registered: php's warning, and a plain path
    var fold_buf: [std.fs.max_path_bytes]u8 = undefined;
    if (try unknownWrapperPath(ctx, path, &fold_buf)) |plain| path = plain;
    if (extractScheme(path)) |s| {
        if (isBuiltinWrapper(s) and isWrapperUnregistered(ctx.vm, s)) {
            // an unregistered wrapper's url is opened as a plain path, and
            // file:// has nothing left to fall back on
            try warnDocref(ctx, "Unable to find the wrapper \"{s}\" - did you forget to enable it when you configured PHP?", .{s});
            if (!std.ascii.eqlIgnoreCase(s, "file")) return openPlainStream(ctx, path, mode);
            try se.warn(ctx, .Disabled, se.plainfile, "file:// wrapper is disabled in the server configuration", .{});
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
            return NativeResult.scalar(.{ .bool = false });
        }
    }
    switch (fileUrl(path)) {
        .not_file => {},
        .local => |local| path = local,
        .remote => {
            try se.warn(ctx, .ProtocolUnsupported, se.plainfile, "Remote host file access not supported, {s}", .{path});
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
            return NativeResult.scalar(.{ .bool = false });
        },
    }

    if (std.mem.eql(u8, path, "php://stdout") or std.mem.eql(u8, path, "php://output")) {
        const obj = try ctx.createResource("FileHandle");
        try obj.set(ctx.allocator, "__fd", .{ .int = 1 });
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("w") });
        // php's output stream has no seek: it never moves the descriptor
        // under the output
        if (path[6] == 'o') {
            const s = try streams.of(ctx, obj);
            s.no_seek = true;
            s.php_output = true;
        }
        return NativeResult.borrowed(.{ .resource = obj });
    }
    if (std.mem.eql(u8, path, "php://stderr")) {
        const obj = try ctx.createResource("FileHandle");
        try obj.set(ctx.allocator, "__fd", .{ .int = 2 });
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("w") });
        return NativeResult.borrowed(.{ .resource = obj });
    }
    if (std.mem.eql(u8, path, "php://stdin")) {
        const obj = try ctx.createResource("FileHandle");
        try obj.set(ctx.allocator, "__fd", .{ .int = 0 });
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("r") });
        return NativeResult.borrowed(.{ .resource = obj });
    }
    if (std.mem.eql(u8, path, "php://input")) {
        const body_val = ctx.vm.request_vars.get("__raw_body");
        const body: []const u8 = if (body_val != null and body_val.? == .string) body_val.?.string.bytes() else "";
        const obj = try ctx.createResource("FileHandle");
        try setAdoptedBuffer(ctx, obj, try ctx.allocator.dupe(u8, body));
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("r") });
        return NativeResult.borrowed(.{ .resource = obj });
    }
    if (std.mem.startsWith(u8, path, "data:")) {
        // php_stream_locate_url_wrapper: data: is a url wrapper, which an
        // include may use only under allow_url_include
        if (current_include != null and !ctx.vm.iniFlagOn("allow_url_include", "0")) {
            try warnDocref(ctx, "data:// wrapper is disabled in the server configuration by allow_url_include=0", .{});
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
            return NativeResult.scalar(.{ .bool = false });
        }
        const payload = parseDataUri(ctx.allocator, path) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = "RFC2397" }, "Failed to open stream: {s}", .{dataUriErrorText(err)});
            return NativeResult.scalar(.{ .bool = false });
        };
        const obj = try ctx.createResource("FileHandle");
        try setAdoptedBuffer(ctx, obj, payload);
        const ds = streams.get(obj).?;
        ds.no_write_op = true;
        // a data: url is a php://temp stream underneath
        ds.mem.?.temp = true;
        try obj.setCopiedString(ctx.allocator, "__path", path);
        const meta = try dataUriMeta(ctx, path);
        meta.retain();
        ds.meta = .{ .array = meta };
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        try obj.setCopiedString(ctx.allocator, "__mode", mode);
        try encloseTempInner(ctx, obj);
        return NativeResult.borrowed(.{ .resource = obj });
    }
    if (std.mem.startsWith(u8, path, "phar://")) {
        const r = resolvePharPathWithCtx(path, ctx) orelse return NativeResult.scalar(.{ .bool = false });
        const payload = (readPharEntry(ctx.allocator, r.archive_path, r.internal_path) catch return NativeResult.scalar(.{ .bool = false })) orelse return NativeResult.scalar(.{ .bool = false });
        const obj = try ctx.createResource("FileHandle");
        try setAdoptedBuffer(ctx, obj, payload);
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("r") });
        return NativeResult.borrowed(.{ .resource = obj });
    }
    if (std.mem.startsWith(u8, path, ZLIB_PREFIX)) {
        const is_write = mode.len >= 1 and (mode[0] == 'w' or mode[0] == 'a' or mode[0] == 'x');
        const obj = try ctx.createResource("FileHandle");
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed(mode) });
        try obj.setCopiedString(ctx.allocator, "__zlib_path", path);
        if (is_write) {
            try obj.set(ctx.allocator, "__zlib_writing", .{ .bool = true });
            try obj.set(ctx.allocator, "__buffer", .{ .string = Value.String.borrowed("") });
            try obj.set(ctx.allocator, "__pos", .{ .int = 0 });
        } else {
            const decoded = (try readZlibUrl(ctx, path, if (args.len > 3) args[3] else null)) orelse {
                obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
                return NativeResult.scalar(.{ .bool = false });
            };
            // zlib buffers on its own: a gz stream is PHP_STREAM_FLAG_NO_BUFFER,
            // so its reads go straight to it (and never notify completion)
            defer ctx.allocator.free(decoded);
            const s = try streams.attach(ctx, obj, .{ .memory = .readonly, .no_buffer = true });
            try streams.setMemory(s, decoded);
        }
        return NativeResult.borrowed(.{ .resource = obj });
    }

    if (std.ascii.startsWithIgnoreCase(path, "http://") and !isWrapperUnregistered(ctx.vm, "http")) return openHttpStream(ctx, path, mode, if (args.len > 3) args[3] else null);
    if (std.ascii.startsWithIgnoreCase(path, "https://") and !isWrapperUnregistered(ctx.vm, "https")) return openHttpStream(ctx, path, mode, if (args.len > 3) args[3] else null);
    if (ftpUrl(ctx.vm, path)) return openFtpStream(ctx, path, mode, if (args.len > 3) args[3] else null);
    if (std.ascii.startsWithIgnoreCase(path, "php://fd/")) return openFdStream(ctx, path, mode);
    if (std.ascii.startsWithIgnoreCase(path, "php://filter/")) return openFilterStream(ctx, path, mode, if (args.len > 3) args[3] else null);
    if (std.ascii.startsWithIgnoreCase(path, "php://") and !knownPhpStream(path[6..])) {
        // php 8.6 reports "Invalid php:// URL specified" only when the opener
        // reports errors, which an open through a wrapper never asks for
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.php_wrapper }, "Failed to open stream: operation failed", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    return openPlainStream(ctx, path, mode);
}

// php://filter/[read=|write=]name|name.../resource=url: the stream url opens,
// with each named filter appended to the chains the mode (or read=/write=)
// asks for
fn openFilterStream(ctx: *NativeContext, path: []const u8, mode: []const u8, context: ?Value) RuntimeError!NativeResult {
    const spec_start = "php://filter".len;
    const marker = std.mem.indexOf(u8, path[spec_start..], "/resource=") orelse {
        try ctx.vm.setPendingException("Error", "No URL resource specified");
        return error.RuntimeError;
    };
    const inner = path[spec_start + marker + "/resource=".len ..];
    // the resource opens without reporting errors (options & ~REPORT_ERRORS)
    const opened = (try se.quietly(ctx.vm, openStreamValue, .{ ctx, inner, mode, context })) orelse {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.php_wrapper }, "Failed to open stream: operation failed", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    const obj = opened.resource;
    var read_chain = std.mem.indexOfAny(u8, mode, "r+") != null;
    var write_chain = std.mem.indexOfAny(u8, mode, "w+a") != null;
    const s = try streams.of(ctx, obj);
    // php 8.6's filter.max_filter_count context option (16 by default, a
    // deprecation past it when unset)
    const context_obj: ?*PhpObject = if (context) |cv| (if (cv == .resource) cv.resource else null) else null;
    const configured = @import("http_wrapper.zig").contextOption(context_obj, "filter", "max_filter_count");
    const max_filters: i64 = if (configured) |v| Value.toInt(v) else 16;
    // "Unable to create filter" waits for the end of the operation in php
    // 8.6, after the filter lookups' own warnings
    var failed_names: std.ArrayListUnmanaged([]u8) = .empty;
    defer {
        for (failed_names.items) |n| ctx.allocator.free(n);
        failed_names.deinit(ctx.allocator);
    }
    // php cuts the spec at "/resource=", so with nothing before it the
    // filters are read from the rest of the path (resource=..., the url's
    // own parts), which name no filter
    var parts = std.mem.tokenizeScalar(u8, if (marker > 0) path[spec_start + 1 .. spec_start + marker] else path[spec_start + 1 ..], '/');
    while (parts.next()) |part| {
        var list = part;
        var on_read = read_chain;
        var on_write = write_chain;
        if (std.ascii.startsWithIgnoreCase(part, "read=")) {
            list = part[5..];
            on_read = true;
            on_write = false;
        } else if (std.ascii.startsWithIgnoreCase(part, "write=")) {
            list = part[6..];
            on_read = false;
            on_write = true;
        }
        var names = std.mem.tokenizeScalar(u8, list, '|');
        while (names.next()) |raw_name| {
            // the stream's chains as they stand: a nested php://filter
            // resource put its own filters on the same stream
            const rc = if (on_read) chainLength(&s.readfilters) else 0;
            const wc = if (on_write) chainLength(&s.writefilters) else 0;
            if (rc == max_filters or wc == max_filters) {
                if (configured != null) {
                    _ = try closeStream(ctx, obj);
                    try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.php_wrapper }, "Failed to open stream: too many filters", .{});
                    return NativeResult.scalar(.{ .bool = false });
                }
                try ctx.vm.raiseError(VM.E_DEPRECATED, "Using more than 16 filters in a php://filter URL is deprecated, set this limit using the stream context option max_filter_count, or use stream_filter_append");
            }
            const name = try phpUrlDecode(ctx.allocator, raw_name);
            defer ctx.allocator.free(name);
            inline for (.{ true, false }) |is_read| {
                if (if (is_read) on_read else on_write) {
                    if (try stream_filters.create(ctx, name, null)) |f| {
                        const chain = if (is_read) &s.readfilters else &s.writefilters;
                        if (!try stream_filters.append(ctx, obj, chain, f)) try stream_filters.remove(ctx, f);
                    } else {
                        try failed_names.append(ctx.allocator, try ctx.allocator.dupe(u8, name));
                    }
                }
            }
        }
    }
    for (failed_names.items) |name| try se.warnNt(ctx, .CreateFailed, se.no_wrapper, "Unable to create filter ({s})", .{name});
    _ = &read_chain;
    _ = &write_chain;
    if (ctx.vm.pending_exception != null) {
        _ = try closeStream(ctx, obj);
        return error.RuntimeError;
    }
    try obj.setCopiedString(ctx.allocator, "__path", path);
    try obj.set(ctx.allocator, "__filter_wrapped", .{ .bool = true });
    return NativeResult.borrowed(opened);
}

fn chainLength(chain: *const stream_filters.Chain) i64 {
    var n: i64 = 0;
    var it = chain.head;
    while (it) |f| : (it = f.next) n += 1;
    return n;
}

// http://: the wrapper's stream (allow_url_fopen permitting)
fn openHttpStream(ctx: *NativeContext, path: []const u8, mode: []const u8, context_arg: ?Value) RuntimeError!NativeResult {
    // php names the scheme as the url spells it
    const scheme = path[0 .. std.mem.indexOf(u8, path, "://") orelse 0];
    if (!ctx.vm.iniFlagOn("allow_url_fopen", "1")) {
        try warnDocref(ctx, "{s}:// wrapper is disabled in the server configuration by allow_url_fopen=0", .{scheme});
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (current_include != null and !ctx.vm.iniFlagOn("allow_url_include", "0")) {
        try warnDocref(ctx, "{s}:// wrapper is disabled in the server configuration by allow_url_include=0", .{scheme});
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    const context = try network.streamContext(ctx, context_arg);
    const stream = (try @import("http_wrapper.zig").open(ctx, path, mode, 0, context)) orelse {
        try user_streams.displayErrors(ctx, path, "Failed to open stream", "operation failed", "http");
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    };
    user_streams.tidyErrors();
    try stream.setCopiedString(ctx.allocator, "__path", path);
    return NativeResult.borrowed(.{ .resource = stream });
}

// ftp:// and ftps://: the wrapper's data stream (allow_url_fopen permitting)
fn openFtpStream(ctx: *NativeContext, path: []const u8, mode: []const u8, context_arg: ?Value) RuntimeError!NativeResult {
    const scheme = path[0 .. std.mem.indexOf(u8, path, "://") orelse 0];
    if (!ctx.vm.iniFlagOn("allow_url_fopen", "1")) {
        try warnDocref(ctx, "{s}:// wrapper is disabled in the server configuration by allow_url_fopen=0", .{scheme});
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (current_include != null and !ctx.vm.iniFlagOn("allow_url_include", "0")) {
        try warnDocref(ctx, "{s}:// wrapper is disabled in the server configuration by allow_url_include=0", .{scheme});
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    const context = try network.streamContext(ctx, context_arg);
    const stream = (try ftp_wrapper.open(ctx, path, mode, 0, context)) orelse {
        try user_streams.displayErrors(ctx, path, "Failed to open stream", "operation failed", "ftp");
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    };
    user_streams.tidyErrors();
    // the http wrapper answered for a proxied url and named the stream itself
    if (stream.get("__path") != .string or !ftp_wrapper.isFtpUrl(stream.get("__path").string.bytes())) try stream.setCopiedString(ctx.allocator, "__path", path);
    return NativeResult.borrowed(.{ .resource = stream });
}

// opens url as fopen does, warnings and all: the stream, or null
pub fn openStreamValue(ctx: *NativeContext, url: []const u8, mode: []const u8, context: ?Value) RuntimeError!?Value {
    const args = [_]Value{ .{ .string = Value.String.borrowed(url) }, .{ .string = Value.String.borrowed(mode) }, .{ .bool = false }, context orelse .null };
    const result = try native_fopen(ctx, &args);
    if (result.value != .resource) return null;
    return result.value;
}

fn openPlainStream(ctx: *NativeContext, path: []const u8, mode: []const u8) RuntimeError!NativeResult {
    const is_memory_stream = std.mem.startsWith(u8, path, "php://temp") or std.mem.startsWith(u8, path, "php://memory");
    // a plain file opens in one of php's fopen modes
    if (!is_memory_stream and (mode.len == 0 or std.mem.indexOfScalar(u8, "rwaxc", mode[0]) == null)) {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile }, "Failed to open stream: `{s}' is not a valid mode for fopen", .{mode});
        return NativeResult.scalar(.{ .bool = false });
    }
    // the running function names the restriction (an extension opening a
    // stream for its own work, libxml's io)
    if (!is_memory_stream and try basedirDenies(ctx, ctx.call_name orelse "fopen", localPath(path) orelse path)) {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile }, "Failed to open stream: Operation not permitted", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (is_memory_stream) {
        const obj = try ctx.createResource("FileHandle");
        const memory_mode: streams.Memory.Mode = if (std.mem.indexOfScalar(u8, mode, 'a') != null) .append else if (std.mem.indexOfAny(u8, mode, "w+") != null) .default else .readonly;
        const ms = try streams.attach(ctx, obj, .{ .memory = memory_mode, .greedy = true, .no_buffer = true });
        ms.mem.?.temp = std.ascii.startsWithIgnoreCase(path, "php://temp");
        if (ms.mem.?.temp and std.ascii.startsWithIgnoreCase(path["php://temp".len..], "/maxmemory:")) {
            // ZEND_STRTOL: the leading digits
            const digits = path["php://temp/maxmemory:".len..];
            var end: usize = 0;
            while (end < digits.len and std.ascii.isDigit(digits[end])) end += 1;
            ms.mem.?.temp_max = std.fmt.parseInt(usize, digits[0..end], 10) catch if (end == 0) 0 else std.math.maxInt(usize);
        }
        try obj.set(ctx.allocator, "__open", .{ .bool = true });
        const shown_mode: []const u8 = switch (memory_mode) {
            .append => "a+b",
            .default => "w+b",
            .readonly => "rb",
        };
        try obj.setCopiedString(ctx.allocator, "__mode", shown_mode);
        try obj.setCopiedString(ctx.allocator, "__path", path);
        if (ms.mem.?.temp) try encloseTempInner(ctx, obj);
        return NativeResult.borrowed(.{ .resource = obj });
    }
    const file = openWithMode(path, mode) catch |err| {
        const reason = errorText(err);
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.plainfile }, "Failed to open stream: {s}", .{reason});
        return NativeResult.scalar(.{ .bool = false });
    };

    const obj = try ctx.createResource("FileHandle");
    try obj.set(ctx.allocator, "__fd", .{ .int = platform.fdFromFile(file) });
    try obj.set(ctx.allocator, "__open", .{ .bool = true });
    try obj.setCopiedString(ctx.allocator, "__mode", mode);
    try obj.setCopiedString(ctx.allocator, "__path", path);
    // plain files read greedily, and an append stream starts where its
    // descriptor is
    _ = try streams.attach(ctx, obj, .{ .greedy = true });
    return NativeResult.borrowed(.{ .resource = obj });
}

const FileUrl = union(enum) { not_file, local: []const u8, remote };

// a file:// url names a local path only without a host (or with localhost):
// "file:///a" and "file://localhost/a" are "/a", "file://a/b" is remote
fn fileUrl(path: []const u8) FileUrl {
    if (!std.ascii.startsWithIgnoreCase(path, "file://")) return .not_file;
    var rest = path["file://".len..];
    if (std.ascii.startsWithIgnoreCase(rest, "localhost/")) {
        rest = rest["localhost".len..];
    } else if (rest.len > 0 and rest[0] != '/' and !(platform.is_windows and rest.len > 1 and rest[1] == ':')) {
        return .remote;
    }
    // runs of slashes after the scheme collapse to one
    while (rest.len > 1 and rest[0] == '/' and rest[1] == '/') rest = rest[1..];
    return .{ .local = rest };
}

// the php:// streams php's wrapper knows, after the scheme
fn knownPhpStream(rest: []const u8) bool {
    inline for (.{ "stdin", "stdout", "stderr", "output", "input" }) |name| if (std.ascii.eqlIgnoreCase(rest, name)) return true;
    inline for (.{ "memory", "temp", "filter/" }) |prefix| if (std.ascii.startsWithIgnoreCase(rest, prefix)) return true;
    return false;
}

extern "c" fn dup(fd: c_int) c_int;

// php://fd/N: a duplicate of descriptor N, whatever the mode says. 0, 1 and 2
// stay the process's own stdio so writes keep their order with echo
fn openFdStream(ctx: *NativeContext, path: []const u8, mode: []const u8) RuntimeError!NativeResult {
    const digits = path["php://fd/".len..];
    const number = std.fmt.parseInt(i64, digits, 10) catch {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.php_wrapper }, "Failed to open stream: php://fd/ stream must be specified in the form php://fd/<orig fd>", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    if (platform.is_windows) {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.php_wrapper }, "Failed to open stream: operation failed", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    const limit: i64 = if (std.posix.getrlimit(.NOFILE)) |lim| @intCast(@min(lim.cur, std.math.maxInt(c_int))) else |_| 1024;
    if (number < 0 or number >= limit) {
        try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.php_wrapper }, "Failed to open stream: The file descriptors must be non-negative numbers smaller than {d}", .{limit});
        return NativeResult.scalar(.{ .bool = false });
    }
    const fd: i64 = if (number <= 2) number else blk: {
        const copy = dup(@intCast(number));
        if (copy < 0) {
            const code = std.c._errno().*;
            try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.php_wrapper }, "Failed to open stream: Error duping file descriptor {d}; possibly it doesn't exist: [{d}]: {s}", .{ number, code, sys.errnoText() });
            return NativeResult.scalar(.{ .bool = false });
        }
        break :blk copy;
    };
    const obj = try ctx.createResource("FileHandle");
    try obj.set(ctx.allocator, "__fd", .{ .int = fd });
    try obj.set(ctx.allocator, "__open", .{ .bool = true });
    try obj.setCopiedString(ctx.allocator, "__mode", mode);
    try obj.setCopiedString(ctx.allocator, "__path", path);
    return NativeResult.borrowed(.{ .resource = obj });
}

pub fn openWithMode(spelled: []const u8, mode: []const u8) !std.Io.File {
    var path_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = paths.streamPath(&path_buf, spelled);
    if (mode.len == 0) return error.RuntimeError;
    const has_plus = mode.len > 1 and (mode[1] == '+' or (mode.len > 2 and mode[2] == '+'));
    if (mode[0] == 'r' and !has_plus) {
        if (bundle.find(path)) |hit| return switch (hit) {
            .file => |entry| packedFile(entry.source) orelse error.SystemResources,
            .dir => error.IsDir,
        };
    } else {
        if (mode[0] == 'x' and bundle.find(path) != null) return error.PathAlreadyExists;
        bundle.prepareWrite(path, if (mode[0] == 'w' or mode[0] == 'x') .create else .edit);
    }
    return switch (mode[0]) {
        'r' => std.Io.Dir.cwd().openFile(platform.io, path, .{ .mode = if (has_plus) .read_write else .read_only }),
        'w' => blk: {
            const file = std.Io.Dir.cwd().createFile(platform.io, path, .{ .truncate = true, .read = has_plus }) catch |err| break :blk err;
            break :blk file;
        },
        'a' => blk: {
            break :blk platform.openAppend(path, has_plus);
        },
        'x' => std.Io.Dir.cwd().createFile(platform.io, path, .{ .exclusive = true, .read = has_plus }),
        'c' => blk: {
            // PHP 'c'/'c+' mode: open for writing without truncating; create
            // if it doesn't exist. position is at 0 regardless of existing
            // content (so a subsequent fwrite overwrites from the start)
            const file = std.Io.Dir.cwd().openFile(platform.io, path, .{ .mode = if (has_plus) .read_write else .write_only }) catch
                std.Io.Dir.cwd().createFile(platform.io, path, .{ .read = has_plus, .truncate = false }) catch |err| break :blk err;
            break :blk file;
        },
        else => error.RuntimeError,
    };
}

fn native_fclose(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fclose" });
    // PHP_STREAM_FLAG_NO_FCLOSE: a stream an object owns (SplFileObject's,
    // a directory iterator's), a temp stream's inner one, or one a filter or
    // user stream method is working on
    const no_fclose = obj.get("__no_fclose");
    const busy = if (streams.get(obj)) |s| s.busy > 0 else false;
    if ((no_fclose == .bool and no_fclose.bool) or busy) {
        try warn(ctx, "fclose(): cannot close the provided stream, as it must not be manually closed", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (!std.mem.eql(u8, obj.class_name, "FileHandle")) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = try closeStream(ctx, obj) });
}

// _php_stream_free: what was written is flushed (through the write
// filters), the resource closes, the handle closes, the filters go
pub fn closeStream(ctx: *NativeContext, obj: *PhpObject) RuntimeError!bool {
    // a flush that throws still closes the stream; the exception follows
    var failed: ?RuntimeError = null;
    // a close that succeeds still reports a failed flush
    const flushed = streams.beforeClose(ctx, obj) catch |err| blk: {
        failed = err;
        break :blk true;
    };
    // watchers leave the poll backends while the descriptor is still open
    if (streams.get(obj)) |s| if (s.poll_watchers.items.len > 0) @import("io_poll.zig").streamClosing(ctx.vm, obj);
    const ok = closeHandle(ctx, obj) catch |err| blk: {
        failed = failed orelse err;
        break :blk false;
    };
    streams.removeFilters(ctx, obj) catch |err| {
        failed = failed orelse err;
    };
    if (failed) |err| return err;
    return ok and flushed;
}

// _php_stream_temp_create_ex: a php://temp stream (data: is one too) keeps
// its bytes in an inner php://memory stream, a resource of its own that
// get_resources() lists after the outer one and fclose() refuses
// (php_stream_encloses sets PHP_STREAM_FLAG_NO_FCLOSE). zphp's temp stream
// holds the bytes itself; the inner resource stands for php's, takes its id,
// and closes with the outer stream
fn encloseTempInner(ctx: *NativeContext, outer: *PhpObject) RuntimeError!void {
    const inner = try ctx.createResource("FileHandle");
    try outer.set(ctx.allocator, "__inner", .{ .resource = inner });
    _ = try streams.attach(ctx, inner, .{ .memory = .default, .greedy = true, .no_buffer = true });
    try inner.set(ctx.allocator, "__open", .{ .bool = true });
    try inner.set(ctx.allocator, "__no_fclose", .{ .bool = true });
    try inner.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("w+b") });
    try inner.set(ctx.allocator, "__path", .{ .string = Value.String.borrowed("php://memory") });
    try inner.set(ctx.allocator, "__enclosed", .{ .bool = true });
}

fn closeHandle(ctx: *NativeContext, obj: *PhpObject) RuntimeError!bool {
    const inner = obj.get("__inner");
    if (inner == .resource) inner.resource.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
    // an extension's stream closes through its own ops
    if (streams.get(obj)) |s| if (s.native_ops != null) {
        streams.closeNative(s);
        obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
        return true;
    };
    if (fileHandleWrapper(obj)) |wrapper| {
        obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
        if (streams.get(obj)) |s| s.in_free = true;
        defer if (streams.get(obj)) |s| {
            s.in_free = false;
        };
        try user_streams.close(ctx, obj, wrapper);
        return true;
    }
    // closing a proc_open pipe: close our fd and detach it from the live child so
    // proc_close's wait() (cleanupStreams) won't double-close the same fd. closing
    // the stdin pipe also signals EOF to the child. each fd is owned exactly once
    const proc_role = obj.get("__proc_role");
    if (procOfPipe(obj)) |proc| if (proc_role == .int) {
        if (ctx.vm.lookupProcChild(proc)) |pc| {
            for (pc.pipe_fds.items) |*pipe| {
                if (pipe.role == proc_role.int and pipe.fd != -1) {
                    platform.closeFd(pipe.fd);
                    pipe.fd = -1;
                    break;
                }
            }
        }
        obj.set(ctx.allocator, "__fd", .{ .int = -1 }) catch {};
        obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
        return true;
    };
    const popen_cmd = obj.get("__popen_cmd");
    if (popen_cmd == .string) {
        const buf_v_p = obj.get("__buffer");
        const data: []const u8 = if (buf_v_p == .string) buf_v_p.string.bytes() else "";
        if (runShellCapture(ctx.allocator, popen_cmd.string.bytes(), data)) |r| {
            ctx.allocator.free(r.stdout);
            ctx.allocator.free(r.stderr);
        } else |_| {}
        obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
        obj.set(ctx.allocator, "__popen_cmd", .null) catch {};
        return true;
    }
    if (isZlibWriting(obj)) {
        const path_v = obj.get("__zlib_path");
        const buf_v = obj.get("__buffer");
        if (path_v == .string and buf_v == .string) {
            writeZlibFile(ctx.allocator, path_v.string.bytes(), buf_v.string.bytes()) catch {
                obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
                return false;
            };
        }
        obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
        return true;
    }
    if (getFileHandle(obj)) |file| {
        // never close stdin/stdout/stderr - they're shared with the host process
        if (isNetStream(obj)) {
            // the peer sees the close: php's cli has written every echo by
            // then, so the output before it goes out first
            ctx.vm.flushOutputToStdout();
            // the TLS session ends before its socket
            if (streams.get(obj)) |s| if (s.tls) |t| @import("openssl/xp_ssl.zig").shutdown(t);
            platform.closeSocket(obj.get("__fd").int);
            // the ftp wrapper's stream_closer, once the data connection is gone
            // (php ignores what it returns)
            if (obj.get("__ftp_control") == .resource) {
                try obj.set(ctx.allocator, "__fd", .{ .int = -1 });
                try obj.set(ctx.allocator, "__open", .{ .bool = false });
                _ = try ftp_wrapper.streamClose(ctx, obj);
                return true;
            }
        } else if (!platform.isStdio(file)) {
            platform.closeFile(file, obj.get("__fd").int);
            // a process pipe's close is pclose: its status is the close's
            // result, so fclose() reports a failing child as false
            if (reapPopenChild(obj)) |status| {
                obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
                return status == 0;
            }
        } else if (closesProcessStdin(ctx.vm, obj)) {
            // php's cli STDIN is descriptor 0 itself: fclose(STDIN) frees
            // it, and the next descriptor opened takes its number
            platform.closeFile(file, 0);
        }
    }
    obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
    return true;
}

// the STDIN constant's stream in a cli script's own thread (serve and
// worker threads share the process's descriptors with everything else)
fn closesProcessStdin(vm: *VM, obj: *PhpObject) bool {
    if (platform.is_windows or vm.serve_mode or @import("workers.zig").inWorker()) return false;
    if (obj.get("__fd") != .int or obj.get("__fd").int != 0) return false;
    const constant = vm.php_constants.get("STDIN") orelse return false;
    return constant == .resource and constant.resource == obj;
}

fn isZlibWriting(obj: *PhpObject) bool {
    const v = obj.get("__zlib_writing");
    return v == .bool and v.bool;
}

// a stream whose writes collect until it closes (compress.zlib:// for
// writing, popen with "w")
pub fn isAccumulating(obj: *PhpObject) bool {
    return isZlibWriting(obj) or obj.get("__popen_cmd") == .string;
}

pub fn accumulate(ctx: *NativeContext, obj: *PhpObject, data: []const u8) RuntimeError!usize {
    const cur = obj.get("__buffer");
    const cur_str: []const u8 = if (cur == .string) cur.string.bytes() else "";
    const combined = try ctx.allocator.alloc(u8, cur_str.len + data.len);
    @memcpy(combined[0..cur_str.len], cur_str);
    @memcpy(combined[cur_str.len..], data);
    const owned = try Value.String.adopt(ctx.allocator, combined);
    defer owned.release();
    try obj.set(ctx.allocator, "__buffer", .{ .string = owned });
    return data.len;
}

fn native_fpassthru(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fpassthru" });
    if (try plainRemainder(ctx, obj, null)) |data| {
        defer ctx.allocator.free(data);
        try ctx.vm.output.appendSlice(ctx.allocator, data);
        return NativeResult.scalar(.{ .int = @intCast(data.len) });
    }
    var total: i64 = 0;
    var buf: [read_chunk]u8 = undefined;
    while (true) {
        const n = try streams.read(ctx, obj, &buf);
        if (n <= 0) {
            if (n < 0 and total == 0) return NativeResult.scalar(.{ .int = -1 });
            break;
        }
        try ctx.vm.output.appendSlice(ctx.allocator, buf[0..@intCast(n)]);
        total += n;
    }
    return NativeResult.scalar(.{ .int = total });
}

// php maps a plain file instead of reading it (fpassthru,
// stream_copy_to_stream): the bytes from the position to the end, the
// position moved past them, and eof left as it was. null when the stream
// isn't an unfiltered, unbuffered plain file
fn plainRemainder(ctx: *NativeContext, obj: *PhpObject, maxlen: ?usize) RuntimeError!?[]u8 {
    _ = maxlen;
    const s = try streams.of(ctx, obj);
    if (!s.greedy or s.no_buffer or s.readfilters.head != null or s.writepos != s.readpos or s.position < 0) return null;
    const io = switch (streams.backend(obj)) {
        .fd => |io| io,
        else => return null,
    };
    if (io.socket or !isRegularFd(io.file)) return null;
    const size = io.file.length(platform.io) catch return null;
    const pos: u64 = @intCast(s.position);
    if (pos >= size) return try ctx.allocator.alloc(u8, 0);
    const want: usize = @intCast(size - pos);
    const buf = try ctx.allocator.alloc(u8, want);
    errdefer ctx.allocator.free(buf);
    platform.seekTo(io.file, pos) catch {
        ctx.allocator.free(buf);
        return null;
    };
    const got = platform.readAll(io.file, buf) catch {
        ctx.allocator.free(buf);
        return null;
    };
    s.position += @intCast(got);
    return try ctx.allocator.realloc(buf, got);
}

fn native_fread(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fread" });
    const length = try intArg(ctx, args, "fread", 1, "length", 0);
    if (length <= 0) return throwValueError(ctx, "fread(): Argument #2 ($length) must be greater than 0", .{});
    // php_stream_read_to_str: a buffer of the whole length up front, which
    // memory_limit counts
    const buf = try ctx.allocator.alloc(u8, @intCast(length));
    const n = streams.read(ctx, obj, buf) catch |err| {
        ctx.allocator.free(buf);
        return err;
    };
    if (n <= 0) {
        ctx.allocator.free(buf);
        if (n < 0) return NativeResult.scalar(.{ .bool = false });
        return NativeResult.literal("");
    }
    const exact = ctx.allocator.realloc(buf, @intCast(n)) catch {
        ctx.allocator.free(buf);
        return error.OutOfMemory;
    };
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, exact));
}

// one read into dest: the byte count (0 at eof or when a non-blocking stream
// has nothing yet), or null when the stream cannot be read
pub fn isRegularFile(file: std.Io.File) bool {
    return isRegularFd(file);
}

fn isRegularFd(file: std.Io.File) bool {
    const stat = file.stat(platform.io) catch return false;
    return stat.kind == .file;
}

pub fn streamReadInto(ctx: *NativeContext, obj: *PhpObject, dest: []u8) RuntimeError!?usize {
    const n = try streams.read(ctx, obj, dest);
    if (n < 0) return null;
    return @intCast(n);
}

fn native_fwrite(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fwrite" });
    var data = try @import("strings.zig").stringParam(ctx, "fwrite", args, 1, "data");
    if (args.len >= 3 and args[2] != .null) {
        // a length of zero or less writes nothing
        const lim = try intArg(ctx, args, "fwrite", 2, "length", 0);
        if (lim <= 0) return NativeResult.scalar(.{ .int = 0 });
        if (@as(u64, @intCast(lim)) < data.len) data = data[0..@intCast(lim)];
    }
    if (data.len == 0) return NativeResult.scalar(.{ .int = 0 });
    const written = try streams.write(ctx, obj, data);
    if (written < 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .int = written });
}

// one write of data through the stream: the byte count, or null when the
// stream cannot be written
pub fn streamWrite(ctx: *NativeContext, obj: *PhpObject, data: []const u8) RuntimeError!?usize {
    const n = try streams.write(ctx, obj, data);
    if (n < 0) return null;
    return @intCast(n);
}

// the raw write to a descriptor or socket: what it took, or -1
pub fn fdWrite(ctx: *NativeContext, obj: *PhpObject, io: StreamIo, data: []const u8) RuntimeError!isize {
    const file = io.file;
    // php://output is echo; php://stdout goes through the vm's output
    // too, so the order matches echo, but below the output buffers. for
    // php://stderr, flush the buffer first so anything echo'd before this
    // call lands before our stderr write
    if (!io.socket and platform.isStdout(file)) {
        if ((try streams.of(ctx, obj)).php_output) {
            try ctx.vm.output.appendSlice(ctx.allocator, data);
        } else try @import("output_control.zig").writeBelowBuffers(ctx.vm, data);
        return @intCast(data.len);
    }
    if (!io.socket and platform.isStderr(file)) ctx.vm.flushOutputToStdout();
    // windows handles have no append flag: its c runtime moves an append-mode
    // descriptor to the end before every write, as O_APPEND does elsewhere
    if (platform.is_windows and !io.socket) {
        const mode = obj.get("__mode");
        if (mode == .string and mode.string.bytes().len > 0 and mode.string.bytes()[0] == 'a') platform.seekFromEnd(file, 0) catch {};
    }
    // a blocking stream takes all of it; a non-blocking one what fits now
    var written: usize = 0;
    while (written < data.len) {
        const n = io.write(data[written..]) catch |err| {
            if (err == error.WouldBlock) break;
            if (written > 0) break;
            if (!io.socket) try ioFailure(ctx, "Write", data.len, err);
            return -1;
        };
        if (n == 0) break;
        written += n;
    }
    return @intCast(written);
}

fn native_fgets(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fgets" });
    const have_length = args.len >= 2 and args[1] != .null;
    const length = if (have_length) try intArg(ctx, args, "fgets", 1, "length", 0) else 0;
    if (have_length and length <= 0) return throwValueError(ctx, "fgets(): Argument #2 ($length) must be greater than 0", .{});
    // without a length the whole line comes back, however long; with one,
    // php's buffer of that size holds length - 1 bytes and the nul
    const line = (try streams.getLine(ctx, obj, if (have_length) @intCast(length) else null)) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, line));
}

// php_stream_get_line as a string value, or null at eof
pub fn readLine(ctx: *NativeContext, obj: *PhpObject, max_len: usize) RuntimeError!?Value.String {
    const line = (try streamReadLine(ctx, obj, max_len)) orelse return null;
    return try Value.String.adopt(ctx.allocator, line);
}

// the next line of a stream through its newline, at most max_len bytes,
// owned by the caller; null at the end of the stream
pub fn streamReadLine(ctx: *NativeContext, obj: *PhpObject, max_len: usize) RuntimeError!?[]u8 {
    return streams.getLine(ctx, obj, if (max_len == std.math.maxInt(usize)) null else max_len + 1);
}

fn native_stream_get_line(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_get_line" });
    const length = try intArg(ctx, args, "stream_get_line", 1, "length", 0);
    if (length < 0) return throwValueError(ctx, "stream_get_line(): Argument #2 ($length) must be greater than or equal to 0", .{});
    const ending = if (args.len >= 3) try @import("strings.zig").stringParam(ctx, "stream_get_line", args, 2, "ending") else "";
    const max: usize = if (length == 0) 8192 else @intCast(length);
    const rec = (try streams.getRecord(ctx, obj, max, ending)) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, rec));
}

fn native_fgetc(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fgetc" });
    const c = (try streams.getc(ctx, obj)) orelse return NativeResult.scalar(.{ .bool = false });
    return try NativeResult.copyString(ctx.allocator, &.{c});
}

fn native_feof(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "feof" });
    return NativeResult.scalar(.{ .bool = try streams.eof(ctx, obj) });
}

fn native_fseek(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fseek" });
    const offset = try intArg(ctx, args, "fseek", 1, "offset", 0);
    // SEEK_SET, SEEK_CUR, SEEK_END; lseek(2) refuses any other whence
    const whence_arg = try intArg(ctx, args, "fseek", 2, "whence", 0);
    if (whence_arg < 0 or whence_arg > 2) return NativeResult.scalar(.{ .int = -1 });
    if (std.mem.eql(u8, obj.class_name, "DirectoryHandle")) {
        // a directory stream's seek is a rewind, whatever it is asked
        if (whence_arg == 0 and offset < 0) return NativeResult.scalar(.{ .int = -1 });
        _ = try native_rewinddir(ctx, args[0..1]);
        return NativeResult.scalar(.{ .int = 0 });
    }
    return NativeResult.scalar(.{ .int = try streams.seek(ctx, obj, offset, @intCast(whence_arg)) });
}

fn native_ftell(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "ftell" });
    const pos = try streams.tell(ctx, obj);
    if (pos == -1) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .int = pos });
}

fn native_rewind(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "rewind" });
    return NativeResult.scalar(.{ .bool = try streams.seek(ctx, obj, 0, 0) == 0 });
}

fn native_fflush(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fflush" });
    return NativeResult.scalar(.{ .bool = try streams.flush(ctx, obj, false) });
}

fn native_fsync(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return syncStream(ctx, args, "fsync", false);
}

fn native_fdatasync(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return syncStream(ctx, args, "fdatasync", true);
}

extern "c" fn fsync(fd: c_int) c_int;
extern "c" fn fdatasync(fd: c_int) c_int;

// only a plain file descriptor can be synced; anything else (memory, data:,
// sockets, user streams) is php's warning
fn syncStream(ctx: *NativeContext, args: []const Value, comptime func: []const u8, comptime data_only: bool) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = func });
    const file: ?std.Io.File = switch (streams.backend(obj)) {
        .fd => |io| if (io.socket) null else io.file,
        else => null,
    };
    if (file == null) {
        // php words it as fsync for both
        try warn(ctx, func ++ "(): Can't fsync this stream!", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    _ = try streams.flush(ctx, obj, false);
    if (platform.is_windows) {
        file.?.sync(platform.io) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.scalar(.{ .bool = true });
    }
    const rc = if (data_only and !platform.is_macos) fdatasync(file.?.handle) else fsync(file.?.handle);
    return NativeResult.scalar(.{ .bool = rc == 0 });
}

fn native_ftruncate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "ftruncate" });
    const size_arg = try intArg(ctx, args, "ftruncate", 1, "size", 0);
    if (size_arg < 0) return throwValueError(ctx, "ftruncate(): Argument #2 ($size) must be greater than or equal to 0", .{});
    const size: u64 = @intCast(size_arg);
    switch (streams.backend(obj)) {
        .user => |w| {
            if (!user_streams.truncateSupported(ctx, w)) {
                try warn(ctx, "ftruncate(): Can't truncate this stream!", .{});
                return NativeResult.scalar(.{ .bool = false });
            }
            return NativeResult.scalar(.{ .bool = try user_streams.truncate(ctx, w, size_arg) == .ok });
        },
        .memory => |m| {
            if (m.mode == .readonly) return NativeResult.scalar(.{ .bool = false });
            const s = streams.get(obj).?;
            const old = m.data.items.len;
            try m.data.resize(s.allocator, size);
            if (size > old) @memset(m.data.items[old..], 0) else if (m.fpos > size) m.fpos = size;
            return NativeResult.scalar(.{ .bool = true });
        },
        .fd => |io| {
            if (io.socket) {
                try warn(ctx, "ftruncate(): Can't truncate this stream!", .{});
                return NativeResult.scalar(.{ .bool = false });
            }
            io.file.setLength(platform.io, size) catch return NativeResult.scalar(.{ .bool = false });
            return NativeResult.scalar(.{ .bool = true });
        },
        else => {
            try warn(ctx, "ftruncate(): Can't truncate this stream!", .{});
            return NativeResult.scalar(.{ .bool = false });
        },
    }
}

// php_flock_common: the operation must name LOCK_SH, LOCK_EX, or LOCK_UN
// (LOCK_NB may be or'ed in), and $would_block starts out 0. returns the
// operation's lock kind (1 shared, 2 exclusive, 3 unlock) and whether it
// must not block
// flock on a user stream: stream_lock with php's LOCK_* operation
pub fn userLock(ctx: *NativeContext, obj: *PhpObject, kind: i64, non_block: bool) RuntimeError!?NativeResult {
    const w = fileHandleWrapper(obj) orelse return null;
    const os_op: i64 = @as(i64, switch (kind) {
        1 => 1,
        2 => 2,
        else => 8,
    }) | @as(i64, if (non_block) 4 else 0);
    return NativeResult.scalar(.{ .bool = try user_streams.lock(ctx, w, os_op) == .ok });
}

// stream_set_blocking on a user stream: stream_set_option(BLOCKING)
pub fn userSetBlocking(ctx: *NativeContext, obj: *PhpObject, block: bool) RuntimeError!?NativeResult {
    const w = fileHandleWrapper(obj) orelse return null;
    const r = try user_streams.setOption(ctx, w, user_streams.OPTION_BLOCKING, if (block) 1 else 0, .null);
    return NativeResult.scalar(.{ .bool = r != .err });
}

pub fn flockOperation(ctx: *NativeContext, args: []const Value) RuntimeError!struct { kind: i64, non_block: bool } {
    const operation = try intArg(ctx, args, "flock", 1, "operation", 0);
    const kind = operation & 3;
    if (kind < 1) return throwValueError(ctx, "flock(): Argument #2 ($operation) must be one of LOCK_SH, LOCK_EX, or LOCK_UN", .{});
    if (args.len >= 3) ctx.setCallerVar(2, args.len, .{ .int = 0 });
    return .{ .kind = kind, .non_block = (operation & 4) != 0 };
}

fn native_flock(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "flock" });
    const op = try flockOperation(ctx, args);
    if (try userLock(ctx, obj, op.kind, op.non_block)) |r| return r;
    if (streams.memoryOf(obj) != null) return NativeResult.scalar(.{ .bool = false });
    const file = getFileHandle(obj) orelse return NativeResult.scalar(.{ .bool = false });
    // flock(2) numbers them LOCK_SH=1, LOCK_EX=2, LOCK_UN=8, LOCK_NB=4
    const os_op: i32 = @as(i32, switch (op.kind) {
        1 => 1,
        2 => 2,
        else => 8,
    }) | @as(i32, if (op.non_block) 4 else 0);
    sys.flock(file.handle, os_op) catch |err| {
        if (err == error.WouldBlock and args.len >= 3) ctx.setCallerVar(2, args.len, .{ .int = 1 });
        return NativeResult.scalar(.{ .bool = false });
    };
    return NativeResult.scalar(.{ .bool = true });
}

pub fn isSeekable(obj: *PhpObject) bool {
    if (streams.memoryOf(obj) != null) return true;
    if (isNetStream(obj)) return false;
    const file = getFileHandle(obj) orelse return false;
    if (platform.is_windows) {
        const stat = file.stat(platform.io) catch return false;
        return stat.kind != .named_pipe and stat.kind != .character_device;
    }
    const st = sys.fstat(file.handle) catch return false;
    return switch (st.mode & 0o170000) {
        0o010000, 0o140000 => false,
        0o020000 => @import("builtin").os.tag == .linux and memoryDevice(st.rdev),
        else => true,
    };
}

fn memoryDevice(rdev: u64) bool {
    // glibc's major() and minor() of a dev_t
    const major = ((rdev >> 8) & 0xfff) | ((rdev >> 32) & 0xfffff000);
    const minor = (rdev & 0xff) | ((rdev >> 12) & 0xffffff00);
    return major == 1 and switch (minor) {
        1, 2, 3, 4, 5, 7 => true,
        else => false,
    };
}

fn stream_get_meta_data(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_get_meta_data" });
    if (std.mem.eql(u8, obj.class_name, "DirectoryHandle")) return directoryMetaData(ctx, obj);
    const s = try streams.of(ctx, obj);
    // popen's stream: php's STDIO stream over the pipe, with the mode as
    // written and neither a wrapper nor a uri
    const popen_mode = obj.get("__popen_mode");
    const mode_val = if (popen_mode == .string) popen_mode else obj.get("__mode");
    const mode = if (mode_val == .string) mode_val.string.bytes() else "r";
    const path_val = obj.get("__path");
    const uri = if (path_val == .string) path_val.string.bytes() else "";
    // derive wrapper_type/stream_type from the URI scheme
    var wrapper_type: ?[]const u8 = "plainfile";
    var stream_type: []const u8 = "STDIO";
    const user = fileHandleWrapper(obj);
    if (user != null) {
        wrapper_type = "user-space";
        stream_type = "user-space";
    } else if (std.mem.indexOf(u8, uri, "://")) |colon| {
        const scheme = uri[0..colon];
        if (std.ascii.eqlIgnoreCase(scheme, "http") or std.ascii.eqlIgnoreCase(scheme, "https")) {
            wrapper_type = "http";
            stream_type = if (std.ascii.eqlIgnoreCase(scheme, "https")) "tcp_socket/ssl" else "tcp_socket";
        } else if (std.mem.eql(u8, scheme, "php")) {
            wrapper_type = "PHP";
            const rest = uri[colon + 3 ..];
            if (std.ascii.startsWithIgnoreCase(rest, "memory")) {
                stream_type = "MEMORY";
            } else if (std.ascii.startsWithIgnoreCase(rest, "temp")) {
                stream_type = "TEMP";
            } else if (std.ascii.startsWithIgnoreCase(rest, "input")) {
                stream_type = "Input";
            } else if (std.ascii.startsWithIgnoreCase(rest, "output")) {
                stream_type = "Output";
            } else {
                stream_type = "STDIO";
            }
        } else if (std.mem.eql(u8, scheme, "data")) {
            wrapper_type = "RFC2397";
            stream_type = "RFC2397";
        } else if (std.mem.eql(u8, scheme, "compress.zlib")) {
            wrapper_type = "ZLIB";
            stream_type = "ZLIB";
        } else if (std.mem.eql(u8, scheme, "phar")) {
            wrapper_type = "phar stream";
            stream_type = "phar stream";
        } else if (!std.ascii.eqlIgnoreCase(scheme, "file")) {
            wrapper_type = scheme;
            stream_type = scheme;
        }
    } else if (std.mem.startsWith(u8, uri, "data:")) {
        wrapper_type = "RFC2397";
        stream_type = "RFC2397";
    }
    // sockets have no wrapper and name their address; process pipes and
    // tmpfile() have neither a wrapper nor a uri
    const is_socket = isNetStream(obj);
    const is_pipe = isProcPipe(obj);
    if (is_socket) {
        const sock_type = obj.get("__sock_type");
        stream_type = if (sock_type == .string) sock_type.string.bytes() else "generic_socket";
        if (path_val != .string or !(std.mem.startsWith(u8, uri, "http") or (ftp_wrapper.isFtpUrl(uri) and obj.get("__ftp_control") == .resource))) wrapper_type = null;
        if (wrapper_type != null and ftp_wrapper.isFtpUrl(uri)) wrapper_type = "ftp";
    }
    // a temp stream's inner memory stream is made without a wrapper or a url
    const enclosed = obj.get("__enclosed") == .bool;
    if (is_pipe or enclosed or popen_mode == .string) wrapper_type = null;
    const blocking = obj.get("__blocking");
    const result = try ctx.createArray();
    const key = struct {
        fn k(name: []const u8) value_mod.PhpArray.Key {
            return .{ .string = Value.String.borrowed(name) };
        }
    }.k;
    if (s.meta == .array) {
        // php_stream_populate_meta_data: the stream's own entries, and then
        // none of the generic ones
        for (s.meta.array.entries.items) |e| try result.set(ctx.allocator, e.key, e.value);
    } else {
        // the openssl transport reports its crypto first
        if (s.tls) |t| try @import("openssl/xp_ssl.zig").metaData(ctx, t, result);
        try result.set(ctx.allocator, key("timed_out"), .{ .bool = obj.get("__timed_out") == .bool and obj.get("__timed_out").bool });
        try result.set(ctx.allocator, key("blocked"), .{ .bool = !(blocking == .bool and !blocking.bool) });
        // a socket reports the flag as it stands (its META_DATA_API); the
        // others ask php_stream_eof, which checks a socket's liveness
        try result.set(ctx.allocator, key("eof"), .{ .bool = if (is_socket) s.eof else try streams.eof(ctx, obj) });
    }
    if (user) |w| {
        try result.set(ctx.allocator, key("wrapper_data"), .{ .object = w });
    } else if (s.wrapperdata != .null) {
        try result.set(ctx.allocator, key("wrapper_data"), s.wrapperdata);
    }
    // the array outlives a stream passed straight in, so it holds copies of
    // the stream's own strings
    if (wrapper_type) |wt| try result.setCopiedString(ctx.allocator, key("wrapper_type"), wt);
    try result.setCopiedString(ctx.allocator, key("stream_type"), stream_type);
    try result.setCopiedString(ctx.allocator, key("mode"), mode);
    try result.set(ctx.allocator, key("unread_bytes"), .{ .int = @intCast(s.buffered()) });
    const seekable = switch (streams.backend(obj)) {
        .user, .memory => !s.no_seek,
        .fd => |io| !io.socket and !s.no_seek,
        else => false,
    };
    try result.set(ctx.allocator, key("seekable"), .{ .bool = seekable and popen_mode != .string });
    if (!is_pipe and !enclosed and popen_mode != .string and (!is_socket or uri.len > 0)) try result.setCopiedString(ctx.allocator, key("uri"), uri);
    return NativeResult.borrowed(.{ .array = result });
}

fn directoryMetaData(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    const key = struct {
        fn k(name: []const u8) value_mod.PhpArray.Key {
            return .{ .string = Value.String.borrowed(name) };
        }
    }.k;
    const result = try ctx.createArray();
    const user = fileHandleWrapper(obj);
    try result.set(ctx.allocator, key("timed_out"), .{ .bool = false });
    try result.set(ctx.allocator, key("blocked"), .{ .bool = true });
    try result.set(ctx.allocator, key("eof"), .{ .bool = false });
    if (user) |w| try result.set(ctx.allocator, key("wrapper_data"), .{ .object = w });
    try result.setCopiedString(ctx.allocator, key("wrapper_type"), if (user != null) "user-space" else "plainfile");
    try result.setCopiedString(ctx.allocator, key("stream_type"), if (user != null) "user-space-dir" else "dir");
    try result.setCopiedString(ctx.allocator, key("mode"), "r");
    try result.set(ctx.allocator, key("unread_bytes"), .{ .int = 0 });
    try result.set(ctx.allocator, key("seekable"), .{ .bool = true });
    const path_val = obj.get("__path");
    if (path_val == .string) try result.setCopiedString(ctx.allocator, key("uri"), path_val.string.bytes());
    return NativeResult.borrowed(.{ .array = result });
}

const builtin_wrappers = [_][]const u8{ "https", "ftps", "compress.zlib", "php", "file", "data", "http", "ftp", "phar" };

const ftp_wrapper = @import("ftp_wrapper.zig");

// an ftp:// or ftps:// url whose wrapper is registered
fn ftpUrl(vm: *VM, path: []const u8) bool {
    if (!ftp_wrapper.isFtpUrl(path)) return false;
    return !isWrapperUnregistered(vm, if (path[3] == 's' or path[3] == 'S') "ftps" else "ftp");
}

const ZLIB_PREFIX = "compress.zlib://";

// gzip-decode bytes. accepts both gzip-wrapped and zlib-wrapped streams via
// auto-detection (windowBits=15+32). caller owns the returned buffer
fn zlibDecodeWindow(a: Allocator, input: []const u8, window_bits: c_int) ![]u8 {
    if (input.len == 0) return try a.alloc(u8, 0);
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.inflateInit2_(&stream, window_bits, zlib.zlibVersion(), @sizeOf(zlib.z_stream)) != zlib.Z_OK) {
        return error.InflateInitFailed;
    }
    defer _ = zlib.inflateEnd(&stream);
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(a);
    stream.next_in = @constCast(input.ptr);
    stream.avail_in = @intCast(input.len);
    var chunk: [16 * 1024]u8 = undefined;
    while (true) {
        stream.next_out = &chunk;
        stream.avail_out = chunk.len;
        const rc = zlib.inflate(&stream, zlib.Z_NO_FLUSH);
        const produced = chunk.len - stream.avail_out;
        if (produced > 0) try out.appendSlice(a, chunk[0..produced]);
        if (rc == zlib.Z_STREAM_END) break;
        if (rc != zlib.Z_OK) return error.CorruptCompressedData;
        if (stream.avail_in == 0 and produced == 0) break;
    }
    return try out.toOwnedSlice(a);
}

fn zlibEncodeWindow(a: Allocator, input: []const u8, window_bits: c_int) ![]u8 {
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.deflateInit2_(
        &stream,
        zlib.Z_DEFAULT_COMPRESSION,
        zlib.Z_DEFLATED,
        window_bits,
        8,
        zlib.Z_DEFAULT_STRATEGY,
        zlib.zlibVersion(),
        @sizeOf(zlib.z_stream),
    ) != zlib.Z_OK) {
        return error.DeflateInitFailed;
    }
    defer _ = zlib.deflateEnd(&stream);
    const bound = zlib.deflateBound(&stream, @intCast(input.len));
    const out = try a.alloc(u8, bound + 32);
    errdefer a.free(out);
    stream.next_in = @constCast(input.ptr);
    stream.avail_in = @intCast(input.len);
    stream.next_out = out.ptr;
    stream.avail_out = @intCast(out.len);
    const rc = zlib.deflate(&stream, zlib.Z_FINISH);
    if (rc != zlib.Z_STREAM_END) return error.DeflateFailed;
    return try a.realloc(out, stream.total_out);
}

fn native_gzcompress(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const out = zlibEncodeWindow(ctx.allocator, args[0].string.bytes(), 15) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
}

fn native_gzuncompress(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const out = zlibDecodeWindow(ctx.allocator, args[0].string.bytes(), 15) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
}

fn native_gzdeflate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const out = zlibEncodeWindow(ctx.allocator, args[0].string.bytes(), -15) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
}

fn native_gzinflate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const out = zlibDecodeWindow(ctx.allocator, args[0].string.bytes(), -15) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
}

fn native_gzencode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const out = zlibEncodeWindow(ctx.allocator, args[0].string.bytes(), 15 + 16) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
}

fn native_gzdecode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const out = zlibDecodeWindow(ctx.allocator, args[0].string.bytes(), 15 + 32) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
}

fn gzipDecode(a: Allocator, input: []const u8) ![]u8 {
    if (input.len == 0) return try a.alloc(u8, 0);
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.inflateInit2_(&stream, 15 + 32, zlib.zlibVersion(), @sizeOf(zlib.z_stream)) != zlib.Z_OK) {
        return error.InflateInitFailed;
    }
    defer _ = zlib.inflateEnd(&stream);

    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(a);

    stream.next_in = @constCast(input.ptr);
    stream.avail_in = @intCast(input.len);

    var chunk: [16 * 1024]u8 = undefined;
    while (true) {
        stream.next_out = &chunk;
        stream.avail_out = chunk.len;
        const rc = zlib.inflate(&stream, zlib.Z_NO_FLUSH);
        const produced = chunk.len - stream.avail_out;
        if (produced > 0) try out.appendSlice(a, chunk[0..produced]);
        if (rc == zlib.Z_STREAM_END) break;
        if (rc != zlib.Z_OK) return error.CorruptCompressedData;
        if (stream.avail_in == 0 and produced == 0) break;
    }

    return try out.toOwnedSlice(a);
}

// gzip-encode bytes (gzip format, default compression). caller owns the buffer
fn gzipEncode(a: Allocator, input: []const u8) ![]u8 {
    var stream: zlib.z_stream = std.mem.zeroes(zlib.z_stream);
    if (zlib.deflateInit2_(
        &stream,
        zlib.Z_DEFAULT_COMPRESSION,
        zlib.Z_DEFLATED,
        15 + 16, // gzip wrapper
        8,
        zlib.Z_DEFAULT_STRATEGY,
        zlib.zlibVersion(),
        @sizeOf(zlib.z_stream),
    ) != zlib.Z_OK) {
        return error.DeflateInitFailed;
    }
    defer _ = zlib.deflateEnd(&stream);

    const bound = zlib.deflateBound(&stream, @intCast(input.len));
    const out = try a.alloc(u8, bound + 32);
    errdefer a.free(out);

    stream.next_in = @constCast(input.ptr);
    stream.avail_in = @intCast(input.len);
    stream.next_out = out.ptr;
    stream.avail_out = @intCast(out.len);

    const rc = zlib.deflate(&stream, zlib.Z_FINISH);
    if (rc != zlib.Z_STREAM_END) return error.DeflateFailed;

    return try a.realloc(out, stream.total_out);
}

// reads a `compress.zlib://` path's underlying file and inflates it. returns
// owned bytes on success. caller registers them with vm.strings if needed
// what a compress.zlib:// url reads, decompressed (owned), or null. a url
// inside opens through its wrapper, as php_stream_gzopen does (with
// STREAM_MUST_SEEK an http stream is first copied into a temporary one),
// with the context; a plain path is read directly
fn readZlibUrl(ctx: *NativeContext, path: []const u8, context: ?Value) RuntimeError!?[]u8 {
    const inner = path[ZLIB_PREFIX.len..];
    if (extractScheme(inner) == null) return readZlibFile(ctx.allocator, path) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else null;
    const opened = (try openStreamValue(ctx, inner, "rb", context)) orelse return null;
    const fh = opened.resource;
    fh.retain();
    defer ctx.vm.releaseValue(opened);
    const raw = (try streams.copyToMem(ctx, fh, null)) orelse try ctx.allocator.alloc(u8, 0);
    defer ctx.allocator.free(raw);
    _ = try closeStream(ctx, fh);
    return gzipDecode(ctx.allocator, raw) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else null;
}

fn readZlibFile(a: Allocator, path: []const u8) ![]u8 {
    const inner = path[ZLIB_PREFIX.len..];
    const raw = try bundle.readFileAlloc(a, inner, 1024 * 1024 * 256);
    defer a.free(raw);
    return try gzipDecode(a, raw);
}

// gzip-encodes data and writes it to the path under `compress.zlib://`
fn writeZlibFile(a: Allocator, path: []const u8, data: []const u8) !void {
    const inner = path[ZLIB_PREFIX.len..];
    const encoded = try gzipEncode(a, data);
    defer a.free(encoded);
    try std.Io.Dir.cwd().writeFile(platform.io, .{ .sub_path = inner, .data = encoded });
}

fn isBuiltinWrapper(p: []const u8) bool {
    for (builtin_wrappers) |w| {
        if (std.mem.eql(u8, w, p)) return true;
    }
    return false;
}

// extracts "phar" from "phar://something". returns null if no scheme.
fn extractScheme(path: []const u8) ?[]const u8 {
    // php takes "data:" as a url without the slashes too
    if (std.ascii.startsWithIgnoreCase(path, "data:") and !std.mem.startsWith(u8, path[5..], "//")) return "data";
    const idx = std.mem.indexOf(u8, path, "://") orelse return null;
    return path[0..idx];
}

// the wrapper table, with php's builtins the first time it is needed
fn wrapperTable(vm: *VM) RuntimeError!*std.StringArrayHashMapUnmanaged(vm_mod.StreamWrapperEntry) {
    if (!vm.stream_wrappers_ready) {
        for (builtin_wrappers) |w| try vm.stream_wrappers.put(vm.allocator, try vm.allocator.dupe(u8, w), .{});
        vm.stream_wrappers_ready = true;
    }
    return &vm.stream_wrappers;
}

// returns true if the protocol's builtin handling has been suppressed via
// stream_wrapper_unregister (or a user wrapper took its name)
fn isWrapperUnregistered(vm: *VM, scheme: []const u8) bool {
    if (!vm.stream_wrappers_ready) return false;
    const entry = vm.stream_wrappers.get(scheme) orelse return true;
    return entry.class != null;
}

// php_stream_locate_url_wrapper's url protection: a wrapper registered with
// STREAM_IS_URL needs allow_url_fopen, and allow_url_include inside an
// include. true (after php's warning) when the open is refused
fn urlWrapperRefused(ctx: *NativeContext, path: []const u8, options: i64) RuntimeError!bool {
    const entry = userWrapperEntry(ctx.vm, path) orelse return false;
    if (!entry.is_url) return false;
    const scheme = path[0 .. std.mem.indexOfScalar(u8, path, ':') orelse 0];
    if (!ctx.vm.iniFlagOn("allow_url_fopen", "1")) {
        if (options & user_streams.REPORT_ERRORS != 0) try warnDocref(ctx, "{s}:// wrapper is disabled in the server configuration by allow_url_fopen=0", .{scheme});
        return true;
    }
    if ((current_include != null or user_streams.in_user_include) and !ctx.vm.iniFlagOn("allow_url_include", "0")) {
        if (options & user_streams.REPORT_ERRORS != 0) try warnDocref(ctx, "{s}:// wrapper is disabled in the server configuration by allow_url_include=0", .{scheme});
        return true;
    }
    return false;
}

// STREAM_USE_URL's test: the path's wrapper is one php marks is_url (http,
// ftp, data:, or a user wrapper registered with STREAM_IS_URL)
pub fn usesUrlWrapper(vm: *VM, path: []const u8) bool {
    if (userWrapperEntry(vm, path)) |entry| if (entry.class != null) return entry.is_url;
    var n: usize = 0;
    while (n < path.len and (std.ascii.isAlphanumeric(path[n]) or path[n] == '+' or path[n] == '-' or path[n] == '.')) n += 1;
    if (n >= path.len or path[n] != ':') return false;
    const scheme = path[0..n];
    if (std.ascii.eqlIgnoreCase(scheme, "data")) return true;
    if (!std.mem.startsWith(u8, path[n + 1 ..], "//")) return false;
    for ([_][]const u8{ "http", "https", "ftp", "ftps" }) |s| if (std.ascii.eqlIgnoreCase(scheme, s)) return true;
    return false;
}

pub fn userWrapperEntry(vm: *VM, path: []const u8) ?vm_mod.StreamWrapperEntry {
    if (!vm.stream_wrappers_ready) return null;
    var n: usize = 0;
    while (n < path.len and (std.ascii.isAlphanumeric(path[n]) or path[n] == '+' or path[n] == '-' or path[n] == '.')) n += 1;
    if (n < 2 or n >= path.len or path[n] != ':') return null;
    if (!(std.mem.startsWith(u8, path[n + 1 ..], "//") or (n == 4 and std.ascii.startsWithIgnoreCase(path, "data:")))) return null;
    if (vm.stream_wrappers.get(path[0..n])) |e| return if (e.class != null) e else null;
    var lower_buf: [64]u8 = undefined;
    if (n > lower_buf.len) return null;
    const lower = std.ascii.lowerString(&lower_buf, path[0..n]);
    if (vm.stream_wrappers.get(lower)) |e| return if (e.class != null) e else null;
    return null;
}

// php_stream_locate_url_wrapper on a url whose scheme nothing registered:
// php's warning, and the path goes to the plain files wrapper, which folds
// its dots against the working directory ("x://a/../../f" is "./f"). null
// when the path names a known wrapper or none at all
fn unknownWrapperPath(ctx: *NativeContext, path: []const u8, buf: []u8) RuntimeError!?[]const u8 {
    var n: usize = 0;
    while (n < path.len and (std.ascii.isAlphanumeric(path[n]) or path[n] == '+' or path[n] == '-' or path[n] == '.')) n += 1;
    if (n < 2 or !std.mem.startsWith(u8, path[n..], "://")) return null;
    const scheme = path[0..n];
    if (std.ascii.eqlIgnoreCase(scheme, "file")) return null;
    if (userWrapperFor(ctx.vm, path) != null) return null;
    var lower_buf: [64]u8 = undefined;
    if (n <= lower_buf.len) {
        const lower = std.ascii.lowerString(&lower_buf, scheme);
        if (isBuiltinWrapper(lower)) return null;
    }
    const shown = scheme[0..@min(scheme.len, 31)];
    try warnDocref(ctx, "Unable to find the wrapper \"{s}\" - did you forget to enable it when you configured PHP?", .{shown});
    return paths.expand(buf, path) orelse path;
}

// the user wrapper class php_stream_locate_url_wrapper finds for the path's
// scheme (as written, then lowercased), or null
pub fn userWrapperFor(vm: *VM, path: []const u8) ?[]const u8 {
    if (!vm.stream_wrappers_ready) return null;
    var n: usize = 0;
    while (n < path.len and (std.ascii.isAlphanumeric(path[n]) or path[n] == '+' or path[n] == '-' or path[n] == '.')) n += 1;
    if (n < 2 or n >= path.len or path[n] != ':') return null;
    if (!(std.mem.startsWith(u8, path[n + 1 ..], "//") or (n == 4 and std.ascii.startsWithIgnoreCase(path, "data:")))) return null;
    if (vm.stream_wrappers.get(path[0..n])) |e| return e.class;
    var lower_buf: [64]u8 = undefined;
    if (n > lower_buf.len) return null;
    const lower = std.ascii.lowerString(&lower_buf, path[0..n]);
    if (vm.stream_wrappers.get(lower)) |e| return e.class;
    return null;
}

// a user wrapper's stream for path: the FileHandle its stream_open accepted,
// or null after php's "Failed to open stream" warning
fn dispatchUserOpen(ctx: *NativeContext, class_name: []const u8, path: []const u8, mode: []const u8) RuntimeError!?Value {
    return openUserStream(ctx, class_name, path, mode, user_streams.REPORT_ERRORS, null);
}

pub fn openUserStream(ctx: *NativeContext, class_name: []const u8, path: []const u8, mode: []const u8, options: i64, context_arg: ?Value) RuntimeError!?Value {
    const context = try network.streamContext(ctx, context_arg);
    if (try urlWrapperRefused(ctx, path, options)) {
        if (options & user_streams.REPORT_ERRORS != 0) try se.raise(ctx, .{ .code = .OpenFailed, .wrapper = se.no_wrapper }, "Failed to open stream: no suitable wrapper could be found", .{});
        return null;
    }
    // a local user wrapper opened for an include takes the include's limits
    // on url wrappers into its own code
    const entry = userWrapperEntry(ctx.vm, path);
    const saved_in_user_include = user_streams.in_user_include;
    if (entry != null and !entry.?.is_url and current_include != null and !ctx.vm.iniFlagOn("allow_url_include", "0")) user_streams.in_user_include = true;
    defer user_streams.in_user_include = saved_in_user_include;
    const opened = (try user_streams.open(ctx, class_name, path, mode, options & ~user_streams.REPORT_ERRORS, context)) orelse {
        if (options & user_streams.REPORT_ERRORS != 0)
            try user_streams.displayErrors(ctx, path, "Failed to open stream", "operation failed", se.user_space)
        else
            user_streams.tidyErrors();
        return null;
    };
    user_streams.tidyErrors();
    if (opened.opened_path) |p| ctx.allocator.free(p);
    const fh = opened.stream;
    // an append stream asks the wrapper where it is
    if (std.mem.indexOfScalar(u8, mode, 'a') != null) {
        const s = try streams.of(ctx, fh);
        if (s.position == 0) {
            if (try streams.rawSeek(ctx, fh, s, 0, 1)) |p| s.position = p;
        }
    }
    return Value{ .resource = fh };
}

// returns the wrapper instance attached to a FileHandle, if any
pub fn fileHandleWrapper(obj: *PhpObject) ?*PhpObject {
    const v = obj.get("__wrapper_obj");
    if (v != .object) return null;
    return v.object;
}

// calls $wrapper->url_stat(path, flags) for a registered user wrapper. returns
// the array result, or null on failure / not implemented
fn dispatchUserStat(ctx: *NativeContext, class_name: []const u8, path: []const u8, flags: i64) RuntimeError!?*PhpArray {
    return user_streams.urlStat(ctx, class_name, path, flags);
}

fn stream_get_wrappers(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const result = try ctx.createArray();
    for ((try wrapperTable(ctx.vm)).keys()) |k| try result.appendCopiedString(ctx.allocator, k);
    return NativeResult.borrowed(.{ .array = result });
}

fn stream_wrapper_register(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = html.Params{ .ctx = ctx, .func = "stream_wrapper_register", .args = args };
    const protocol = try p.string(0, "protocol", "");
    const class_arg = try p.string(1, "class", "");
    const flags = try p.int(2, "flags", 0);
    const class_like = struct {
        fn known(vm: *VM, name: []const u8) bool {
            return vm.classes.contains(name) or vm.traits.contains(name) or vm.interfaces.contains(name);
        }
    }.known;
    if (!class_like(ctx.vm, class_arg)) try ctx.vm.tryAutoload(class_arg);
    if (!class_like(ctx.vm, class_arg)) {
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return throwStreamArg(ctx, "stream_wrapper_register(): Argument #2 ($class) must be a valid class name, \"{s}\" given", .{class_arg[0 .. std.mem.indexOfScalar(u8, class_arg, 0) orelse class_arg.len]});
    }
    // php 8.6 refuses what can't be instantiated (ZEND_ACC_UNINSTANTIABLE)
    const concrete = if (ctx.vm.classes.getPtr(class_arg)) |def| !def.is_abstract and !def.is_enum else false;
    if (!concrete) {
        try ctx.vm.setPendingException("ValueError", "stream_wrapper_register(): Argument #2 ($class) must be a concrete class");
        return error.RuntimeError;
    }
    const class_name = ctx.vm.declaredClassName(class_arg);
    // the wrapper's own resource
    ctx.vm.skipResourceId();
    const table = try wrapperTable(ctx.vm);
    var valid = protocol.len > 0;
    for (protocol) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '-' and c != '.') valid = false;
    }
    if (!valid) {
        try se.raise(ctx, .{ .code = .WrapperRegistrationFailed, .wrapper = se.user_space, .func = "stream_wrapper_register" }, "Invalid protocol scheme specified. Unable to register wrapper class {s} to {s}://", .{ class_name, protocol });
        return NativeResult.scalar(.{ .bool = false });
    }
    if (table.contains(protocol)) {
        try se.raise(ctx, .{ .code = .WrapperRegistrationFailed, .wrapper = se.user_space, .func = "stream_wrapper_register" }, "Protocol {s}:// is already defined.", .{protocol});
        return NativeResult.scalar(.{ .bool = false });
    }
    try table.put(ctx.allocator, try ctx.allocator.dupe(u8, protocol), .{ .class = try ctx.allocator.dupe(u8, class_name), .is_url = flags & 1 != 0 });
    return NativeResult.scalar(.{ .bool = true });
}

fn stream_wrapper_unregister(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const protocol = try (html.Params{ .ctx = ctx, .func = "stream_wrapper_unregister", .args = args }).string(0, "protocol", "");
    const table = try wrapperTable(ctx.vm);
    const kv = table.fetchOrderedRemove(protocol) orelse {
        try se.raise(ctx, .{ .code = .WrapperUnregistrationFailed, .wrapper = se.no_wrapper, .func = "stream_wrapper_unregister" }, "Unable to unregister protocol {s}://", .{protocol});
        return NativeResult.scalar(.{ .bool = false });
    };
    ctx.allocator.free(kv.key);
    if (kv.value.class) |c| ctx.allocator.free(c);
    return NativeResult.scalar(.{ .bool = true });
}

fn stream_wrapper_restore(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const protocol = try (html.Params{ .ctx = ctx, .func = "stream_wrapper_restore", .args = args }).string(0, "protocol", "");
    if (!isBuiltinWrapper(protocol)) {
        try se.raise(ctx, .{ .code = .WrapperNotFound, .wrapper = se.user_space, .func = "stream_wrapper_restore" }, "{s}:// never existed, nothing to restore", .{protocol});
        return NativeResult.scalar(.{ .bool = false });
    }
    const table = try wrapperTable(ctx.vm);
    if (table.get(protocol)) |e| if (e.class == null) {
        try se.raise(ctx, .{ .code = .WrapperRestorationFailed, .wrapper = se.wrapperOfScheme(protocol), .func = "stream_wrapper_restore", .severity = se.E_NOTICE, .terminating = false }, "{s}:// was never changed, nothing to restore", .{protocol});
        return NativeResult.scalar(.{ .bool = true });
    };
    if (table.fetchOrderedRemove(protocol)) |kv| {
        ctx.allocator.free(kv.key);
        if (kv.value.class) |c| ctx.allocator.free(c);
    }
    try table.put(ctx.allocator, try ctx.allocator.dupe(u8, protocol), .{});
    return NativeResult.scalar(.{ .bool = true });
}

fn native_stream_get_transports(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const arr = try ctx.createArray();
    const names = [_][]const u8{ "tcp", "udp", "unix", "udg", "ssl", "tls", "tlsv1.0", "tlsv1.1", "tlsv1.2", "tlsv1.3" };
    for (names) |n| {
        // php's windows build registers no unix or udg transport
        if (platform.is_windows and (std.mem.eql(u8, n, "unix") or std.mem.eql(u8, n, "udg"))) continue;
        try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(n) });
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn stream_copy_to_stream(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const src_obj = try streamArg(ctx, args, .{ .func = "stream_copy_to_stream", .param = "from" });
    const dest = try streamArg(ctx, args, .{ .func = "stream_copy_to_stream", .index = 1, .param = "to" });
    const have_len = args.len >= 3 and args[2] != .null;
    const length: i64 = if (have_len) try intArg(ctx, args, "stream_copy_to_stream", 2, "length", 0) else -1;
    const offset: i64 = try intArg(ctx, args, "stream_copy_to_stream", 3, "offset", 0);
    if (offset > 0 and try streams.seek(ctx, src_obj, offset, 0) < 0) {
        try warn(ctx, "stream_copy_to_stream(): Failed to seek to position {d} in the stream", .{offset});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (length == 0) return NativeResult.scalar(.{ .int = 0 });
    const maxlen: ?usize = if (length < 0) null else @intCast(length);
    var buf: [read_chunk]u8 = undefined;
    var haveread: usize = 0;
    while (true) {
        var chunk: usize = buf.len;
        if (maxlen) |m| chunk = @min(chunk, m - haveread);
        const n = try streams.read(ctx, src_obj, buf[0..chunk]);
        if (n <= 0) {
            if (n < 0) return NativeResult.scalar(.{ .bool = false });
            break;
        }
        haveread += @intCast(n);
        var rest = buf[0..@intCast(n)];
        while (rest.len > 0) {
            const w = try streams.write(ctx, dest, rest);
            if (w <= 0) return NativeResult.scalar(.{ .bool = false });
            rest = rest[@intCast(w)..];
        }
        if (maxlen) |m| if (haveread == m) break;
    }
    return NativeResult.scalar(.{ .int = @intCast(haveread) });
}

fn stream_get_contents(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_get_contents" });
    const have_len = args.len >= 2 and args[1] != .null;
    const length: i64 = if (have_len) try intArg(ctx, args, "stream_get_contents", 1, "length", 0) else -1;
    if (length < -1) return throwValueError(ctx, "stream_get_contents(): Argument #2 ($length) must be greater than or equal to -1", .{});
    const desired = try intArg(ctx, args, "stream_get_contents", 2, "offset", -1);
    if (desired >= 0) {
        var seek_res: i32 = 0;
        const position = try streams.tell(ctx, obj);
        if (position >= 0 and desired > position) {
            // SEEK_CUR lets streams that can't seek emulate it
            seek_res = try streams.seek(ctx, obj, desired - position, 1);
        } else if (desired < position) {
            seek_res = try streams.seek(ctx, obj, desired, 0);
        }
        if (seek_res != 0) {
            try warn(ctx, "stream_get_contents(): Failed to seek to position {d} in the stream", .{desired});
            return NativeResult.scalar(.{ .bool = false });
        }
    }
    const data = (try streams.copyToMem(ctx, obj, if (length < 0) null else @intCast(length))) orelse return NativeResult.literal("");
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, data));
}

fn native_fstat(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "fstat" });
    switch (streams.backend(obj)) {
        .user => |w| {
            const arr = (try user_streams.stat(ctx, w)) orelse return NativeResult.scalar(.{ .bool = false });
            return NativeResult.borrowed(.{ .array = try wrapperStatArray(ctx, userStat(arr)) });
        },
        .memory => |m| {
            const mode: u32 = (if (m.mode == .readonly) @as(u32, 0o444) else 0o666) | 0o100000;
            var st = std.mem.zeroes(WrapperStat);
            st.mode = mode;
            st.size = @intCast(m.data.items.len);
            st.nlink = 1;
            st.rdev = -1;
            st.dev = 0xC;
            st.blksize = -1;
            st.blocks = -1;
            return NativeResult.borrowed(.{ .array = try wrapperStatArray(ctx, st) });
        },
        else => {},
    }
    const file = getFileHandle(obj) orelse return NativeResult.scalar(.{ .bool = false });
    if (!platform.is_windows) {
        const st = sys.fstat(file.handle) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.borrowed(.{ .array = try wrapperStatArray(ctx, fromSysStat(st)) });
    }
    const stat = file.stat(platform.io) catch return NativeResult.scalar(.{ .bool = false });
    const sec = struct {
        fn of(ts: std.Io.Timestamp) i64 {
            return @intCast(@divFloor(ts.nanoseconds, 1_000_000_000));
        }
    }.of;
    return NativeResult.borrowed(.{ .array = try wrapperStatArray(ctx, .{ .mode = platform.modeOf(stat), .size = @intCast(stat.size), .rdev = 0, .atime = sec(stat.atime orelse stat.mtime), .mtime = sec(stat.mtime), .ctime = sec(stat.ctime) }) });
}

fn native_touch(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const filename = try strArg(ctx, args, "touch", 0, "filename", true);
    const mtime_null = args.len < 2 or args[1] == .null;
    const atime_null = args.len < 3 or args[2] == .null;
    const mtime: i64 = if (mtime_null) 0 else try intArg(ctx, args, "touch", 1, "mtime", 0);
    const atime: i64 = if (atime_null) mtime else try intArg(ctx, args, "touch", 2, "atime", 0);
    if (filename.len == 0) return NativeResult.scalar(.{ .bool = false });
    if (mtime_null and !atime_null) return throwValueError(ctx, "touch(): Argument #2 ($mtime) cannot be null when argument #3 ($atime) is an integer", .{});
    if (userWrapperFor(ctx.vm, filename)) |class_name| {
        const times = try ctx.createArray();
        if (!mtime_null) {
            try times.append(ctx.allocator, .{ .int = mtime });
            try times.append(ctx.allocator, .{ .int = atime });
        }
        return NativeResult.scalar(.{ .bool = try user_streams.metadata(ctx, class_name, filename, user_streams.META_TOUCH, .{ .array = times }) });
    }
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    var path = bundle.osPath(&os_buf, filename);
    path = localPath(path) orelse path;
    if (try basedirDenies(ctx, "touch", path)) return NativeResult.scalar(.{ .bool = false });
    bundle.prepareWrite(path, .edit);

    // create the file if it doesn't exist already
    if (std.Io.Dir.cwd().access(platform.io, path, .{})) |_| {} else |_| {
        const created = std.Io.Dir.cwd().createFile(platform.io, path, .{ .truncate = true }) catch |err| {
            try warn(ctx, "touch(): Unable to create file {s} because {s}", .{ filename, errorText(err) });
            return NativeResult.scalar(.{ .bool = false });
        };
        created.close(platform.io);
    }

    const stamp = struct {
        fn of(seconds: i64) std.Io.File.SetTimestamp {
            return .{ .new = .{ .nanoseconds = @as(i96, seconds) * std.time.ns_per_s } };
        }
    }.of;
    const modify: std.Io.File.SetTimestamp = if (mtime_null) .now else stamp(mtime);
    const access: std.Io.File.SetTimestamp = if (mtime_null) .now else stamp(atime);
    if (platform.is_windows) {
        // std sets a path's times only through an open handle there
        const f = std.Io.Dir.cwd().openFile(platform.io, path, .{ .mode = .write_only }) catch return NativeResult.scalar(.{ .bool = true });
        defer f.close(platform.io);
        f.setTimestamps(platform.io, .{ .access_timestamp = access, .modify_timestamp = modify }) catch {};
        return NativeResult.scalar(.{ .bool = true });
    }
    // utime(2) on the path: setting the current time needs only ownership or
    // write permission, and directories take it too
    std.Io.Dir.cwd().setTimestamps(platform.io, path, .{ .access_timestamp = access, .modify_timestamp = modify }) catch |err| {
        try warn(ctx, "touch(): Utime failed: {s}", .{errorText(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    return NativeResult.scalar(.{ .bool = true });
}

fn native_chmod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = try strArg(ctx, args, "chmod", 0, "filename", true);
    const mode = try intArg(ctx, args, "chmod", 1, "permissions", 0);
    if (userWrapperFor(ctx.vm, spelled)) |class_name| {
        return NativeResult.scalar(.{ .bool = try user_streams.metadata(ctx, class_name, spelled, user_streams.META_ACCESS, .{ .int = mode }) });
    }
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, spelled);
    if (try basedirDenies(ctx, "chmod", localPath(path) orelse path)) return NativeResult.scalar(.{ .bool = false });
    bundle.prepareWrite(path, .edit);
    if (platform.is_windows) {
        // windows keeps only a read-only bit: no write permission sets it
        if (platform.setReadOnly(path, (mode & 0o222) == 0)) return NativeResult.scalar(.{ .bool = true });
        try warn(ctx, "chmod(): No such file or directory", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    // chmod(2) on the path, as php does: opening it first would refuse a
    // directory or a file without read and write permission
    const path_z = std.posix.toPosixPath(path) catch {
        try warn(ctx, "chmod(): File name too long", .{});
        return NativeResult.scalar(.{ .bool = false });
    };
    if (std.c.chmod(&path_z, @truncate(@as(u64, @bitCast(mode)))) != 0) {
        try warn(ctx, "chmod(): {s}", .{sys.errnoText()});
        return NativeResult.scalar(.{ .bool = false });
    }
    return NativeResult.scalar(.{ .bool = true });
}

// chown, chgrp, lchown, lchgrp: a numeric id or a user or group name,
// handed to chown(2) or lchown(2), with php's warnings when that fails
fn native_chown(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return changeOwner(ctx, args, "chown", false, false);
}

fn native_chgrp(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return changeOwner(ctx, args, "chgrp", true, false);
}

fn native_lchown(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return changeOwner(ctx, args, "lchown", false, true);
}

fn native_lchgrp(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return changeOwner(ctx, args, "lchgrp", true, true);
}

extern "c" fn chown(path: [*:0]const u8, owner: std.c.uid_t, group: std.c.gid_t) c_int;
extern "c" fn lchown(path: [*:0]const u8, owner: std.c.uid_t, group: std.c.gid_t) c_int;

fn changeOwner(ctx: *NativeContext, args: []const Value, comptime func: []const u8, comptime group: bool, comptime link: bool) RuntimeError!NativeResult {
    const filename = try strArg(ctx, args, func, 0, "filename", true);
    const param = if (group) "group" else "user";
    const id_arg: Value = if (args.len > 1) args[1] else .null;
    // string|int: a name, or an id
    const name: ?[]const u8 = switch (id_arg) {
        .string => |str| str.bytes(),
        .int, .bool, .float => null,
        else => return throwStreamArg(ctx, func ++ "(): Argument #2 ($" ++ param ++ ") must be of type string|int, {s} given", .{types.phpTypeName(id_arg)}),
    };
    if (userWrapperFor(ctx.vm, filename)) |class_name| {
        const option: i64 = if (name != null) (if (group) user_streams.META_GROUP_NAME else user_streams.META_OWNER_NAME) else (if (group) user_streams.META_GROUP else user_streams.META_OWNER);
        const value: Value = if (name) |n| .{ .string = Value.String.borrowed(n) } else .{ .int = Value.toInt(id_arg) };
        return NativeResult.scalar(.{ .bool = try user_streams.metadata(ctx, class_name, filename, option, value) });
    }
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, filename);
    const id: u32 = if (name) |n| blk: {
        const name_z = try ctx.allocator.dupeSentinel(u8, n, 0);
        defer ctx.allocator.free(name_z);
        if (group) {
            if (std.c.getgrnam(name_z.ptr)) |gr| break :blk gr.gid;
        } else {
            if (std.c.getpwnam(name_z.ptr)) |pw| break :blk pw.uid;
        }
        try warn(ctx, func ++ "(): Unable to find " ++ (if (group) "gid" else "uid") ++ " for {s}", .{n});
        return NativeResult.scalar(.{ .bool = false });
    } else @truncate(@as(u64, @bitCast(Value.toInt(id_arg))));
    if (try basedirDenies(ctx, func, localPath(path) orelse path)) return NativeResult.scalar(.{ .bool = false });
    bundle.prepareWrite(path, .edit);
    const path_z = std.posix.toPosixPath(path) catch return linkFailure(ctx, func, "File name too long");
    const keep = std.math.maxInt(u32);
    const uid: std.c.uid_t = if (group) keep else id;
    const gid: std.c.gid_t = if (group) id else keep;
    const rc = if (link) lchown(&path_z, uid, gid) else chown(&path_z, uid, gid);
    if (rc != 0) return linkFailure(ctx, func, sys.errnoText());
    return NativeResult.scalar(.{ .bool = true });
}

fn native_stat(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const st = (try phpStat(ctx, try strArg(ctx, args, "stat", 0, "filename", true), "stat", false)) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.borrowed(.{ .array = try wrapperStatArray(ctx, st) });
}

fn native_chdir(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const path = bundle.osPath(&os_buf, args[0].string.bytes());
    if (open_basedir.setting(ctx.vm) != null and !try open_basedir.allows(ctx.vm, "chdir", args[0].string.bytes())) return NativeResult.scalar(.{ .bool = false });
    bundle.ensureDir(path);
    var dir = std.Io.Dir.cwd().openDir(platform.io, path, .{}) catch {
        const err = dirOpenError(args[0].string.bytes());
        try warnDocref(ctx, "{s} (errno {d})", .{ err.text, err.errno });
        return NativeResult.scalar(.{ .bool = false });
    };
    defer dir.close(platform.io);
    std.process.setCurrentDir(platform.io, dir) catch return NativeResult.scalar(.{ .bool = false });
    ctx.vm.clearRealDirCache();
    return NativeResult.scalar(.{ .bool = true });
}

// php's answer is the wrapper's is_url flag: a stream asks the wrapper that
// opened it (sockets, pipes and tmpfile() have none), anything else is
// taken as a path and its wrapper located
fn native_stream_is_local(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    if (args[0] == .resource) {
        const obj = try streamArg(ctx, args, .{ .func = "stream_is_local" });
        if (isNetStream(obj) or isProcPipe(obj) or obj.get("__popen_cmd") != .null or obj.get("__popen_exit") != .null) return NativeResult.scalar(.{ .bool = false });
        // the standard streams and tmpfile() are plain files to php
        const path_val = obj.get("__path");
        if (path_val != .string) return NativeResult.scalar(.{ .bool = true });
        return NativeResult.scalar(.{ .bool = wrapperIsLocal(ctx.vm, path_val.string.bytes()) });
    }
    const path = try @import("strings.zig").coerceToString(ctx, args[0]);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    // locating the wrapper warns about a scheme nothing registered (php's
    // glob:// and ftp:// wrappers aside, which zphp has no stream for)
    const scheme = extractScheme(path) orelse "";
    if (!(std.ascii.eqlIgnoreCase(scheme, "glob") or std.ascii.eqlIgnoreCase(scheme, "ftp") or std.ascii.eqlIgnoreCase(scheme, "ftps"))) {
        var buf: [4096]u8 = undefined;
        _ = try unknownWrapperPath(ctx, path, &buf);
    }
    return NativeResult.scalar(.{ .bool = wrapperIsLocal(ctx.vm, path) });
}

fn wrapperIsLocal(vm: *VM, path: []const u8) bool {
    if (userWrapperEntry(vm, path)) |e| return !e.is_url;
    const scheme = extractScheme(path) orelse return true;
    const remote = [_][]const u8{ "http", "https", "ftp", "ftps", "data" };
    for (remote) |r_| if (std.ascii.eqlIgnoreCase(scheme, r_)) return false;
    return true;
}

fn native_stream_resolve_include_path(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const found = try includes.resolve(ctx.vm, args[0].string.bytes()) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.copyString(ctx.allocator, found);
}

fn native_stream_isatty(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_isatty" });
    if (!std.mem.eql(u8, obj.class_name, "FileHandle")) return NativeResult.scalar(.{ .bool = false });
    const fd_val = obj.get("__fd");
    if (fd_val != .int) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = platform.isatty(fd_val.int) });
}

fn native_clearstatcache(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const clear_realpath = args.len > 0 and args[0].isTruthy();
    const filename: []const u8 = if (args.len > 1) try strArg(ctx, args, "clearstatcache", 1, "filename", true) else "";
    clearStatCache();
    if (clear_realpath) {
        // a filename given, even empty, drops only its own entry
        if (args.len > 1) realpath_cache.del(filename) else realpath_cache.clean();
    }
    return NativeResult.scalar(.null);
}

fn native_realpath_cache_size(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = realpath_cache.size() });
}

fn native_realpath_cache_get(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const result = try ctx.createArray();
    var it: realpath_cache.Iterator = .{};
    while (it.next()) |b| {
        const e = try ctx.createArray();
        // bucket->key is unsigned: a float past ZEND_LONG_MAX
        const k: Value = if (b.key <= std.math.maxInt(i64)) .{ .int = @intCast(b.key) } else .{ .float = @floatFromInt(b.key) };
        try e.set(ctx.allocator, .{ .string = Value.String.borrowed("key") }, k);
        try e.set(ctx.allocator, .{ .string = Value.String.borrowed("is_dir") }, .{ .bool = b.is_dir });
        const rp = try Value.String.create(ctx.allocator, b.realpath);
        defer rp.release();
        try e.set(ctx.allocator, .{ .string = Value.String.borrowed("realpath") }, .{ .string = rp });
        try e.set(ctx.allocator, .{ .string = Value.String.borrowed("expires") }, .{ .int = b.expires });
        const name = try Value.String.create(ctx.allocator, b.path);
        defer name.release();
        try result.set(ctx.allocator, .{ .string = name }, .{ .array = e });
    }
    return NativeResult.borrowed(.{ .array = result });
}

fn native_stream_supports_lock(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    // local file streams (FileHandle backed by an fd from open()) support
    // flock; in-memory streams (php://memory, php://temp), HTTP/curl-backed
    // streams, and other non-fd wrappers do not. detect by inspecting the
    // path: anything starting with 'php://', 'http://', 'https://', 'data:',
    // 'ftp://' is a non-fd stream
    const obj = try streamArg(ctx, args, .{ .func = "stream_supports_lock" });
    if (!std.mem.eql(u8, obj.class_name, "FileHandle")) return NativeResult.scalar(.{ .bool = false });
    // data:, phar entries, and other in-memory payloads
    if (streams.memoryOf(obj) != null) return NativeResult.scalar(.{ .bool = false });
    if (fileHandleWrapper(obj)) |w| return NativeResult.scalar(.{ .bool = try user_streams.lock(ctx, w, 0) == .ok });
    const path_v = obj.get("__path");
    if (path_v != .string) return NativeResult.scalar(.{ .bool = true });
    const p = path_v.string.bytes();
    if (std.mem.startsWith(u8, p, "php://") or
        std.mem.startsWith(u8, p, "http://") or
        std.mem.startsWith(u8, p, "https://") or
        std.mem.startsWith(u8, p, "ftp://") or
        std.mem.startsWith(u8, p, "data:")) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = true });
}

fn native_stream_set_chunk_size(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_set_chunk_size" });
    const size = try intArg(ctx, args, "stream_set_chunk_size", 1, "size", 0);
    if (size <= 0) return throwValueError(ctx, "stream_set_chunk_size(): Argument #2 ($size) must be greater than 0", .{});
    const old = try streams.setChunkSize(ctx, obj, @intCast(size));
    return NativeResult.scalar(.{ .int = @intCast(@min(old, std.math.maxInt(i32))) });
}

fn native_stream_set_buffer(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = 0 });
}

fn native_umask(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len > 0 and args[0] == .int) {
        const old = std.c.umask(@intCast(args[0].int));
        return NativeResult.scalar(.{ .int = @intCast(old) });
    }
    const current = std.c.umask(0o022);
    _ = std.c.umask(current);
    return NativeResult.scalar(.{ .int = @intCast(current) });
}

fn native_fileperms(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .mode, "fileperms");
}

fn native_fileowner(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .uid, "fileowner");
}

fn native_filegroup(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return statOne(ctx, args, .gid, "filegroup");
}

fn native_is_link(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const spelled = localPath(try strArg(ctx, args, "is_link", 0, "filename", true)) orelse return NativeResult.scalar(.{ .bool = false });
    if (!usablePath(spelled)) return NativeResult.scalar(.{ .bool = false });
    if (try basedirDenies(ctx, "is_link", spelled)) return NativeResult.scalar(.{ .bool = false });
    const path = spelled;
    const st = sys.lstat(path) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = (st.mode & 0o170000) == 0o120000 });
}

fn native_symlink(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const target = try strArg(ctx, args, "symlink", 0, "target", true);
    const link_arg = try strArg(ctx, args, "symlink", 1, "link", true);
    // the link is made where the expanded path says; the target is stored as
    // given, relative to the link
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    var link_buf: [std.fs.max_path_bytes]u8 = undefined;
    const linkpath = if (link_arg.len == 0) null else paths.expand(&link_buf, bundle.osPath(&os_buf, link_arg));
    if (linkpath == null or target.len == 0) {
        try warn(ctx, "symlink(): No such file or directory", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    if (open_basedir.setting(ctx.vm) != null) {
        // the target is checked where it resolves, beside the link
        var joined_buf: [std.fs.max_path_bytes]u8 = undefined;
        var target_buf: [std.fs.max_path_bytes]u8 = undefined;
        var source_buf: [std.fs.max_path_bytes]u8 = undefined;
        const source = open_basedir.expand(link_arg, &source_buf) orelse linkpath.?;
        const beside = if (std.fs.path.isAbsolute(target)) target else std.fmt.bufPrint(&joined_buf, "{s}/{s}", .{ std.fs.path.dirname(source) orelse "/", target }) catch target;
        const resolved_target = open_basedir.expand(beside, &target_buf) orelse beside;
        if (!try open_basedir.allows(ctx.vm, "symlink", resolved_target)) return NativeResult.scalar(.{ .bool = false });
        if (!try open_basedir.allows(ctx.vm, "symlink", source)) return NativeResult.scalar(.{ .bool = false });
    }
    bundle.prepareWrite(linkpath.?, .create);
    const t = std.posix.toPosixPath(target) catch return linkFailure(ctx, "symlink", "File name too long");
    const l = std.posix.toPosixPath(linkpath.?) catch return linkFailure(ctx, "symlink", "File name too long");
    if (std.c.symlink(&t, &l) != 0) return linkFailure(ctx, "symlink", sys.errnoText());
    return NativeResult.scalar(.{ .bool = true });
}

fn native_link(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const target_arg = try strArg(ctx, args, "link", 0, "target", true);
    const link_arg = try strArg(ctx, args, "link", 1, "link", true);
    if (target_arg.len == 0 or link_arg.len == 0) {
        try warn(ctx, "link(): No such file or directory", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    var target_buf: [std.fs.max_path_bytes]u8 = undefined;
    const target = bundle.osPath(&target_buf, target_arg);
    var os_buf: [std.fs.max_path_bytes]u8 = undefined;
    const linkpath = bundle.osPath(&os_buf, link_arg);
    if (open_basedir.setting(ctx.vm) != null) {
        var source_buf: [std.fs.max_path_bytes]u8 = undefined;
        var dest_buf: [std.fs.max_path_bytes]u8 = undefined;
        if (!try open_basedir.allows(ctx.vm, "link", open_basedir.expand(target, &dest_buf) orelse target)) return NativeResult.scalar(.{ .bool = false });
        if (!try open_basedir.allows(ctx.vm, "link", open_basedir.expand(linkpath, &source_buf) orelse linkpath)) return NativeResult.scalar(.{ .bool = false });
    }
    bundle.prepareWrite(target, .edit);
    bundle.prepareWrite(linkpath, .create);
    const t = std.posix.toPosixPath(target) catch return linkFailure(ctx, "link", "File name too long");
    const l = std.posix.toPosixPath(linkpath) catch return linkFailure(ctx, "link", "File name too long");
    if (std.c.link(&t, &l) != 0) return linkFailure(ctx, "link", sys.errnoText());
    return NativeResult.scalar(.{ .bool = true });
}

fn linkFailure(ctx: *NativeContext, comptime func: []const u8, reason: []const u8) RuntimeError!NativeResult {
    try warn(ctx, func ++ "(): {s}", .{reason});
    return NativeResult.scalar(.{ .bool = false });
}

fn wrapperStatArray(ctx: *NativeContext, st: WrapperStat) !*PhpArray {
    const arr = try ctx.createArray();
    const names = [_][]const u8{ "dev", "ino", "mode", "nlink", "uid", "gid", "rdev", "size", "atime", "mtime", "ctime", "blksize", "blocks" };
    inline for (names, 0..) |name, i| try arr.set(ctx.allocator, .{ .int = @intCast(i) }, .{ .int = @field(st, name) });
    inline for (names) |name| try arr.set(ctx.allocator, .{ .string = Value.String.borrowed(name) }, .{ .int = @field(st, name) });
    return arr;
}

fn native_lstat(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const st = (try phpStat(ctx, try strArg(ctx, args, "lstat", 0, "filename", true), "lstat", true)) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.borrowed(.{ .array = try wrapperStatArray(ctx, st) });
}

fn native_readlink(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const path = try strArg(ctx, args, "readlink", 0, "path", true);
    if (open_basedir.setting(ctx.vm) != null and !try open_basedir.allows(ctx.vm, "readlink", path)) return NativeResult.scalar(.{ .bool = false });
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const len = (if (path.len == 0) error.FileNotFound else std.Io.Dir.cwd().readLink(platform.io, path, &buf)) catch |err| {
        try warn(ctx, "readlink(): {s}", .{errorText(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    return try NativeResult.copyString(ctx.allocator, buf[0..len]);
}

fn native_tmpfile(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const file = anonymousFile() orelse return NativeResult.scalar(.{ .bool = false });
    const obj = try ctx.createResource("FileHandle");
    try obj.set(ctx.allocator, "__fd", .{ .int = platform.fdFromFile(file) });
    try obj.set(ctx.allocator, "__open", .{ .bool = true });
    try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("r+b") });
    _ = try streams.attach(ctx, obj, .{ .greedy = true });
    return NativeResult.borrowed(.{ .resource = obj });
}

// a file of the executable's packed application, opened for reading: an
// anonymous file holding its bytes, so every stream function works on it
fn packedFile(bytes: []const u8) ?std.Io.File {
    const file = anonymousFile() orelse return null;
    platform.writeAll(file, bytes) catch {
        file.close(platform.io);
        return null;
    };
    platform.seekTo(file, 0) catch {
        file.close(platform.io);
        return null;
    };
    return file;
}

// a read-write file with no name left on disk, so it vanishes with its fd;
// backs tmpfile() and php://memory and php://temp
fn anonymousFile() ?std.Io.File {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const tmp = std.fmt.bufPrint(&buf, "{s}{c}zphp_{d}_{d}", .{ platform.tempDir(), std.fs.path.sep, @as(u64, @truncate(@as(u128, @bitCast(platform.nanoTimestamp())))), platform.random.int(u32) }) catch return null;
    const file = std.Io.Dir.cwd().createFile(platform.io, tmp, .{ .read = true, .truncate = true, .exclusive = true }) catch return null;
    std.Io.Dir.cwd().deleteFile(platform.io, tmp) catch {};
    return file;
}

const StdioBehavior = enum { capture, inherit };
const ShellResult = struct { stdout: []u8, stderr: []u8, exit: i64 };

fn runShellCapture(allocator: std.mem.Allocator, command: []const u8, stdin_data: ?[]const u8) !ShellResult {
    return runShellWith(allocator, command, stdin_data, .capture, .capture);
}

// child process runner with per-stream behavior. capture pipes the stream and
// returns it; inherit forwards to the parent's fds (matches popen('w') where
// PHP's child writes straight to the terminal)
// caller hook so callers with access to a VM can flush its output buffer
// before spawning a child with inherited stdout/stderr. without flushing, any
// preceding echo'd text lands AFTER the child's output because the child
// writes directly to fd 1 while echo still sits in vm.output
fn flushVmOutputForInheritedChild(vm: *@import("../runtime/vm.zig").VM, stdout_b: StdioBehavior, stderr_b: StdioBehavior) void {
    if (stdout_b == .capture and stderr_b == .capture) return;
    vm.flushOutputToStdout();
}

fn runShellWith(
    allocator: std.mem.Allocator,
    command: []const u8,
    stdin_data: ?[]const u8,
    stdout_b: StdioBehavior,
    stderr_b: StdioBehavior,
) !ShellResult {
    const argv = platform.shellArgv(command);
    const result = try platform.runChild(allocator, &argv, .{
        .stdin_data = stdin_data,
        .stdin = .ignore,
        .stdout = if (stdout_b == .capture) .pipe else .inherit,
        .stderr = if (stderr_b == .capture) .pipe else .inherit,
    });
    const stdout = result.stdout;
    const stderr = result.stderr;
    const exit = platform.exitStatus(result.term);
    return .{ .stdout = stdout, .stderr = stderr, .exit = exit };
}

// a read-only memory stream over bytes the stream takes
fn setAdoptedBuffer(ctx: *NativeContext, obj: *PhpObject, bytes: []u8) !void {
    defer ctx.allocator.free(bytes);
    const s = try streams.attach(ctx, obj, .{ .memory = .readonly });
    try streams.setMemory(s, bytes);
}

fn makeReadBufferHandle(ctx: *NativeContext, data: []u8) !*PhpObject {
    errdefer ctx.allocator.free(data);
    const obj = try ctx.createResource("FileHandle");
    try setAdoptedBuffer(ctx, obj, data);
    try obj.set(ctx.allocator, "__open", .{ .bool = true });
    try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("r") });
    return obj;
}

fn makePopenWriteHandle(ctx: *NativeContext, command: []const u8) !*PhpObject {
    const obj = try ctx.createResource("FileHandle");
    const cmd_str = try Value.String.create(ctx.allocator, command);
    defer cmd_str.release();
    try obj.set(ctx.allocator, "__popen_cmd", .{ .string = cmd_str });
    try obj.set(ctx.allocator, "__buffer", .{ .string = Value.String.borrowed("") });
    try obj.set(ctx.allocator, "__pos", .{ .int = 0 });
    try obj.set(ctx.allocator, "__open", .{ .bool = true });
    try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed("w") });
    return obj;
}

pub fn native_popen(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const cmd = try strArg(ctx, args, "popen", 0, "command", true);
    const mode = try strArg(ctx, args, "popen", 1, "mode", false);
    // posix popen takes no 'b'; php drops the first one and accepts only
    // what is left of "r", "rb", "w", "wb"
    var mode_buf: [3]u8 = undefined;
    var posix_mode: []const u8 = mode;
    if (!platform.is_windows and mode.len <= mode_buf.len) {
        if (std.mem.indexOfScalar(u8, mode, 'b')) |b| {
            @memcpy(mode_buf[0..b], mode[0..b]);
            @memcpy(mode_buf[b .. mode.len - 1], mode[b + 1 ..]);
            posix_mode = mode_buf[0 .. mode.len - 1];
        }
    }
    const valid = switch (posix_mode.len) {
        0 => true,
        1 => posix_mode[0] == 'r' or posix_mode[0] == 'w',
        2 => std.mem.eql(u8, posix_mode, "rb") or std.mem.eql(u8, posix_mode, "wb"),
        else => false,
    };
    if (!valid) return throwValueError(ctx, "popen(): Argument #2 ($mode) must be one of \"r\", \"rb\", \"w\", or \"wb\"", .{});
    if (!platform.is_windows) return popenPosix(ctx, cmd, mode, posix_mode);
    if (mode.len > 0 and (mode[0] == 'r')) {
        const result = runShellCapture(ctx.allocator, cmd, null) catch return NativeResult.scalar(.{ .bool = false });
        ctx.allocator.free(result.stderr);
        const obj = try makeReadBufferHandle(ctx, result.stdout);
        try obj.set(ctx.allocator, "__popen_exit", .{ .int = result.exit });
        try obj.setCopiedString(ctx.allocator, "__popen_mode", mode);
        return NativeResult.borrowed(.{ .resource = obj });
    }
    if (mode.len > 0 and (mode[0] == 'w')) {
        const obj = try makePopenWriteHandle(ctx, cmd);
        try obj.setCopiedString(ctx.allocator, "__popen_mode", mode);
        return NativeResult.borrowed(.{ .resource = obj });
    }
    return NativeResult.scalar(.{ .bool = false });
}

// libc's popen: /bin/sh -c the command with one end of a pipe as its stdin
// ("w") or stdout ("r"), everything else inherited. the stream is php's
// STDIO stream over the parent's end; closing it waits for the child
fn popenPosix(ctx: *NativeContext, cmd: []const u8, mode: []const u8, posix_mode: []const u8) RuntimeError!NativeResult {
    // glibc refuses an empty mode
    if (posix_mode.len == 0) {
        try warn(ctx, "popen(): Invalid argument", .{});
        return NativeResult.scalar(.{ .bool = false });
    }
    const reading = posix_mode[0] == 'r';
    // the child writes to the same stdout as the script's output
    ctx.vm.flushOutputToStdout();
    const specs = [_]ProcDesc{.{ .role = if (reading) 1 else 0, .action = if (reading) .pipe_w else .pipe_r }};
    var spawned = forkExecDesc(ctx.allocator, .{ .shell = cmd }, &specs, null, null) catch |err| {
        try warn(ctx, "popen(): {s}", .{spawnFailureMessage(err)});
        return NativeResult.scalar(.{ .bool = false });
    };
    defer spawned.pipe_fds.deinit(ctx.allocator);
    const fd = spawned.pipe_fds.items[0].fd;
    const obj = ctx.createResource("FileHandle") catch |err| {
        sys.close(fd);
        _ = sys.waitpid(spawned.pid, 0);
        return err;
    };
    try obj.set(ctx.allocator, "__fd", .{ .int = @intCast(fd) });
    try obj.set(ctx.allocator, "__popen_pid", .{ .int = @intCast(spawned.pid) });
    // the slot reapPopenChild fills in
    try obj.set(ctx.allocator, "__popen_exit", .{ .int = -1 });
    try obj.set(ctx.allocator, "__open", .{ .bool = true });
    try obj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed(if (reading) "r" else "w") });
    try obj.setCopiedString(ctx.allocator, "__popen_mode", mode);
    return NativeResult.borrowed(.{ .resource = obj });
}

// pclose(3) once the descriptor is closed: the child's exit code, or the raw
// wait status of a child a signal ended
fn reapPopenChild(obj: *PhpObject) ?i64 {
    if (platform.is_windows) return null;
    const pid_slot = obj.properties.getPtr("__popen_pid") orelse return null;
    if (pid_slot.* != .int or pid_slot.int <= 0) return null;
    const pid: std.posix.pid_t = @intCast(pid_slot.int);
    pid_slot.* = .{ .int = 0 };
    const res = sys.waitpid(pid, 0);
    const status: i64 = if (PosixW.IFEXITED(res.status)) PosixW.EXITSTATUS(res.status) else @intCast(res.status);
    if (obj.properties.getPtr("__popen_exit")) |slot| slot.* = .{ .int = status };
    return status;
}

pub fn native_pclose(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "pclose", .param = "handle" });
    if (obj.get("__popen_pid") == .int) {
        _ = try closeStream(ctx, obj);
        const exit_v = obj.get("__popen_exit");
        return NativeResult.scalar(.{ .int = if (exit_v == .int) exit_v.int else -1 });
    }
    const cmd_v = obj.get("__popen_cmd");
    if (cmd_v == .string) {
        const buf_v = obj.get("__buffer");
        const stdin_data: []const u8 = if (buf_v == .string) buf_v.string.bytes() else "";
        // popen('w') inherits the parent's stdout/stderr - children output goes
        // straight to the terminal, matching PHP
        flushVmOutputForInheritedChild(ctx.vm, .inherit, .inherit);
        const result = runShellWith(ctx.allocator, cmd_v.string.bytes(), stdin_data, .inherit, .inherit) catch {
            obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
            return NativeResult.scalar(.{ .int = -1 });
        };
        ctx.allocator.free(result.stdout);
        ctx.allocator.free(result.stderr);
        obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
        return NativeResult.scalar(.{ .int = result.exit });
    }
    const exit_v = obj.get("__popen_exit");
    obj.set(ctx.allocator, "__open", .{ .bool = false }) catch {};
    if (exit_v == .int) return NativeResult.scalar(.{ .int = exit_v.int });
    return NativeResult.scalar(.{ .int = 0 });
}

const FdDesc = union(enum) {
    inherit,
    pipe_r,
    pipe_w,
    socket,
    pty,
    // a descriptor the parent opened for the child (a file, /dev/null)
    opened: std.posix.fd_t,
    redirect: std.posix.fd_t,
    // the child end of an earlier descriptor of the same spec
    redirect_index: i64,
};

const ProcDesc = struct { role: i64, action: FdDesc };
const PreparedDesc = struct {
    role: i64,
    action: FdDesc,
    parent_fd: std.posix.fd_t = -1,
    child_fd: std.posix.fd_t = -1,
    aux_fd: std.posix.fd_t = -1,
};
const ProcSpawn = struct {
    pid: std.posix.pid_t,
    pipe_fds: std.ArrayListUnmanaged(@import("../runtime/vm.zig").ProcPipe),
};

extern fn openpty(master: *c_int, slave: *c_int, name: ?[*]u8, termp: ?*anyopaque, winp: ?*anyopaque) c_int;

fn setCloexec(fd: std.posix.fd_t) void {
    const flags = sys.fcntl(fd, 1, 0) catch return;
    _ = sys.fcntl(fd, 2, flags | 1) catch {};
}

fn dupCloexec(fd: std.posix.fd_t) !std.posix.fd_t {
    return @intCast(try sys.fcntl(fd, std.c.F.DUPFD_CLOEXEC, 0));
}

fn procChildDup(src: std.posix.fd_t, target: std.posix.fd_t, err_fd: std.posix.fd_t) void {
    sys.dup2(src, target) catch |e| procChildFail(err_fd, e);
}

// the child reports why exec failed as an error code; errors outside the
// exec/chdir set collapse to ProcSpawnFailed
const SpawnError = error{ FileNotFound, AccessDenied, NotDir, InvalidExe, IsDir, NameTooLong, ProcSpawnFailed };

fn spawnFailure(code: u64) SpawnError {
    const err = @errorFromInt(@as(@Int(.unsigned, @bitSizeOf(anyerror)), @intCast(code)));
    return switch (err) {
        error.FileNotFound => error.FileNotFound,
        error.AccessDenied => error.AccessDenied,
        error.NotDir => error.NotDir,
        error.InvalidExe => error.InvalidExe,
        error.IsDir => error.IsDir,
        error.NameTooLong => error.NameTooLong,
        else => error.ProcSpawnFailed,
    };
}

fn spawnFailureMessage(err: anyerror) []const u8 {
    return switch (err) {
        error.FileNotFound => "No such file or directory",
        error.AccessDenied => "Permission denied",
        error.NotDir => "Not a directory",
        error.InvalidExe => "Exec format error",
        error.IsDir => "Is a directory",
        error.NameTooLong => "File name too long",
        else => "Unknown error",
    };
}

fn procChildFail(err_fd: std.posix.fd_t, err: anyerror) noreturn {
    var buf: [8]u8 = undefined;
    std.mem.writeInt(u64, &buf, @intFromError(err), .little);
    _ = sys.write(err_fd, &buf) catch {};
    std.c._exit(1);
}

fn closePrepared(descs: []PreparedDesc) void {
    for (descs) |*d| {
        if (d.parent_fd != -1) sys.close(d.parent_fd);
        if (d.child_fd != -1) sys.close(d.child_fd);
        if (d.aux_fd != -1) sys.close(d.aux_fd);
        d.parent_fd = -1;
        d.child_fd = -1;
        d.aux_fd = -1;
    }
}

// a string runs through /bin/sh -c; an array is an argv run directly,
// found on PATH like execvp, with no shell in between
const ProcCommand = union(enum) { shell: []const u8, argv: []const []const u8 };

fn forkExecDesc(allocator: std.mem.Allocator, command: ProcCommand, specs: []const ProcDesc, cwd: ?[]const u8, env: ?[]const []const u8) !ProcSpawn {
    // descriptors the parent opened are closed here, whatever happens
    var opened_taken = false;
    errdefer if (!opened_taken) closeOpenedSpecs(specs);
    const prepared = try allocator.alloc(PreparedDesc, specs.len);
    defer allocator.free(prepared);
    for (specs, 0..) |spec, i| prepared[i] = .{ .role = spec.role, .action = spec.action, .child_fd = if (spec.action == .opened) spec.action.opened else -1 };
    // the descriptors the parent opened are the prepared list's to close now
    opened_taken = true;
    errdefer closePrepared(prepared);

    for (prepared) |*d| switch (d.action) {
        .pipe_r, .pipe_w => {
            const pair = try sys.pipeCloexec();
            if (d.action == .pipe_r) {
                d.child_fd = pair[0];
                d.parent_fd = pair[1];
            } else {
                d.child_fd = pair[1];
                d.parent_fd = pair[0];
            }
        },
        .socket => {
            var pair: [2]std.posix.fd_t = undefined;
            if (std.c.socketpair(std.posix.AF.UNIX, std.posix.SOCK.STREAM, 0, &pair) != 0) return error.ProcSpawnFailed;
            setCloexec(pair[0]);
            setCloexec(pair[1]);
            d.parent_fd = pair[0];
            d.child_fd = pair[1];
        },
        .pty => {
            // every "pty" entry is an end of the same pseudoterminal: the
            // first opens it, the rest take duplicates of its descriptors
            var shared: ?*const PreparedDesc = null;
            for (prepared) |*other| {
                if (other == d) break;
                if (other.action == .pty) {
                    shared = other;
                    break;
                }
            }
            if (shared) |first| {
                d.parent_fd = try dupCloexec(first.parent_fd);
                d.child_fd = try dupCloexec(first.child_fd);
            } else {
                var master: c_int = -1;
                var slave: c_int = -1;
                if (openpty(&master, &slave, null, null, null) != 0) return error.ProcSpawnFailed;
                setCloexec(master);
                setCloexec(slave);
                d.parent_fd = master;
                d.child_fd = slave;
            }
        },
        .inherit, .opened, .redirect, .redirect_index => {},
    };

    const xrep = try sys.pipeCloexec();
    var xrep_open = true;
    errdefer if (xrep_open) {
        sys.close(xrep[0]);
        sys.close(xrep[1]);
    };
    // everything the child needs is built before fork: allocating after it
    // is unsafe in a threaded process
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const argv: [:null]?[*:0]const u8 = switch (command) {
        .shell => |cmd| blk: {
            const list = try a.allocSentinel(?[*:0]const u8, 3, null);
            list[0] = "/bin/sh";
            list[1] = "-c";
            list[2] = (try a.dupeSentinel(u8, cmd, 0)).ptr;
            break :blk list;
        },
        .argv => |words| blk: {
            const list = try a.allocSentinel(?[*:0]const u8, words.len, null);
            for (words, 0..) |word, i| list[i] = (try a.dupeSentinel(u8, word, 0)).ptr;
            break :blk list;
        },
    };
    const envp: [*:null]const ?[*:0]const u8 = if (env) |vars| blk: {
        const list = try a.allocSentinel(?[*:0]const u8, vars.len, null);
        for (vars, 0..) |v, i| list[i] = (try a.dupeSentinel(u8, v, 0)).ptr;
        break :blk list.ptr;
    } else @ptrCast(std.c.environ);
    const cwdz: ?[:0]const u8 = if (cwd) |dir| try a.dupeSentinel(u8, dir, 0) else null;

    const pid = try sys.fork();
    if (pid == 0) {
        if (cwdz) |dirz| {
            sys.chdir(dirz.ptr) catch |err| procChildFail(xrep[1], err);
        }
        for (prepared) |d| if (d.parent_fd != -1) sys.close(d.parent_fd);
        for (prepared) |d| {
            const target: std.posix.fd_t = @intCast(d.role);
            switch (d.action) {
                .inherit => {},
                .pipe_r, .pipe_w, .socket, .pty, .opened => procChildDup(d.child_fd, target, xrep[1]),
                .redirect => |src| procChildDup(src, target, xrep[1]),
                .redirect_index => |index| for (prepared) |other| {
                    if (other.role != index) continue;
                    const src = if (other.child_fd != -1) other.child_fd else if (other.action == .redirect) other.action.redirect else continue;
                    procChildDup(src, target, xrep[1]);
                    break;
                },
            }
        }
        for (prepared) |d| {
            if (d.child_fd == -1) continue;
            var is_target = false;
            for (prepared) |other| if (d.child_fd == other.role) {
                is_target = true;
                break;
            };
            if (!is_target) sys.close(d.child_fd);
        }
        const e = switch (command) {
            .shell => sys.execve("/bin/sh", argv.ptr, envp),
            .argv => sys.execvpe(argv[0].?, argv.ptr, envp),
        };
        procChildFail(xrep[1], e);
    }

    xrep_open = false;
    sys.close(xrep[1]);
    for (prepared) |*d| {
        if (d.child_fd != -1) sys.close(d.child_fd);
        d.child_fd = -1;
    }
    var buf: [8]u8 = undefined;
    const got = std.posix.read(xrep[0], &buf) catch 0;
    sys.close(xrep[0]);
    if (got == buf.len) {
        _ = sys.waitpid(pid, 0);
        return spawnFailure(std.mem.readInt(u64, &buf, .little));
    }

    var pipes: std.ArrayListUnmanaged(@import("../runtime/vm.zig").ProcPipe) = .empty;
    errdefer pipes.deinit(allocator);
    for (prepared) |*d| if (d.parent_fd != -1) {
        try pipes.append(allocator, .{ .role = d.role, .fd = d.parent_fd });
        d.parent_fd = -1;
    };
    return .{ .pid = pid, .pipe_fds = pipes };
}

// php_stream_cast to a descriptor for someone else (not CAST_INTERNAL): the
// stream syncs its buffer, and what a pipe already read ahead never reaches
// the descriptor's new user
pub fn warnCastBufferLoss(ctx: *NativeContext, res: *PhpObject) RuntimeError!void {
    const lost = try streams.syncForCast(ctx, res);
    if (lost == 0) return;
    try se.warnNt(ctx, .BufferedDataLost, se.streamLabel(ctx.vm, res), "{d} bytes of buffered data lost during stream conversion!", .{lost});
}

fn closeOpenedSpecs(specs: []const ProcDesc) void {
    for (specs) |spec| if (spec.action == .opened) sys.close(spec.action.opened);
}

// proc_open's descriptor spec, as php's set_proc_descriptor_* read it: each
// entry is a stream or an array naming what the child gets. a bad entry is
// a ValueError (thrown, error.RuntimeError) or a warning (null), and leaves
// nothing open
fn procDescriptors(ctx: *NativeContext, spec: *PhpArray, descs: *std.ArrayListUnmanaged(ProcDesc)) RuntimeError!bool {
    errdefer closeOpenedSpecs(descs.items);
    for (spec.entries.items) |entry| {
        if (entry.key != .int) return procValueError(ctx, "proc_open(): Argument #2 ($descriptor_spec) must be an integer indexed array", .{});
        const role = entry.key.int;
        const v = if (entry.ref) |cell| cell.* else entry.value;
        const action: FdDesc = switch (v) {
            .resource => |res| blk: {
                // a descriptor given as a resource must be an open stream
                if (!std.mem.eql(u8, res.class_name, "FileHandle") or value_mod.resourceClosed(res)) {
                    return throwStreamArg(ctx, "proc_open(): supplied resource is not a valid stream resource", .{});
                }
                const fdv = res.get("__fd");
                if (fdv != .int or fdv.int < 0) continue;
                try warnCastBufferLoss(ctx, res);
                break :blk .{ .redirect = @intCast(fdv.int) };
            },
            .array => |item| (try procDescriptorFromArray(ctx, item, descs.items)) orelse {
                closeOpenedSpecs(descs.items);
                return false;
            },
            else => return procValueError(ctx, "proc_open(): Argument #2 ($descriptor_spec) must only contain arrays and streams", .{}),
        };
        try descs.append(ctx.allocator, .{ .role = role, .action = action });
    }
    return true;
}

fn procValueError(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("ValueError", msg);
    return error.RuntimeError;
}

fn procWarning(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!?FdDesc {
    const msg = try std.fmt.allocPrint(ctx.allocator, "proc_open(): " ++ fmt, args);
    defer ctx.allocator.free(msg);
    try ctx.vm.emitWarning(msg);
    return null;
}

// get_string_parameter
fn procSpecString(ctx: *NativeContext, item: *PhpArray, index: i64, comptime what: []const u8) RuntimeError![]const u8 {
    const key = PhpArray.Key{ .int = index };
    if (!item.contains(key)) return procValueError(ctx, "Missing " ++ what, .{});
    return ownedText(ctx, item.get(key));
}

fn procDescriptorFromArray(ctx: *NativeContext, item: *PhpArray, earlier: []const ProcDesc) RuntimeError!?FdDesc {
    const kind = try procSpecString(ctx, item, 0, "handle qualifier");
    if (std.mem.eql(u8, kind, "pipe")) {
        // anything but a mode starting with w is the child's to read
        const mode = try procSpecString(ctx, item, 1, "mode parameter for 'pipe'");
        return if (std.mem.startsWith(u8, mode, "w")) .pipe_w else .pipe_r;
    }
    if (std.mem.eql(u8, kind, "socket")) return .socket;
    if (std.mem.eql(u8, kind, "file")) {
        const path = try procSpecString(ctx, item, 1, "file name parameter for 'file'");
        const mode = try procSpecString(ctx, item, 2, "mode parameter for 'file'");
        const file = openWithMode(path, mode) catch |err| {
            const msg = try std.fmt.allocPrint(ctx.allocator, "proc_open(): Failed to open stream: {s}", .{if (err == error.RuntimeError) "Invalid argument" else spawnFailureMessage(err)});
            defer ctx.allocator.free(msg);
            try ctx.vm.emitWarning(msg);
            return null;
        };
        setCloexec(file.handle);
        return .{ .opened = file.handle };
    }
    if (std.mem.eql(u8, kind, "redirect")) {
        const key = PhpArray.Key{ .int = 1 };
        if (!item.contains(key)) return procValueError(ctx, "Missing redirection target", .{});
        const target_v = item.get(key);
        if (target_v != .int) return procValueError(ctx, "Redirection target must be of type int, {s} given", .{target_v.valueName()});
        const target = target_v.int;
        for (earlier) |desc| if (desc.role == target) return .{ .redirect_index = target };
        // the parent's own stdin, stdout or stderr
        if (target < 0 or target > 2) return procWarning(ctx, "Redirection target {d} not found", .{target});
        return .{ .redirect = @intCast(target) };
    }
    if (std.mem.eql(u8, kind, "null")) {
        const fd = sys.open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true }, 0) catch |err| {
            return procWarning(ctx, "Failed to open /dev/null: {s}", .{spawnFailureMessage(err)});
        };
        return .{ .opened = fd };
    }
    if (std.mem.eql(u8, kind, "pty")) return .pty;
    return procWarning(ctx, "{s} is not a valid descriptor spec/mode", .{kind});
}

// a value as text for the rest of the native call
pub fn ownedText(ctx: *NativeContext, v: Value) RuntimeError![]const u8 {
    if (v == .string) return v.string.bytes();
    return (try ctx.vm.transientFormatted(v)).bytes();
}

fn native_proc_open(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 3 or (args[0] != .string and args[0] != .array)) return NativeResult.scalar(.{ .bool = false });
    // Z_PARAM_PATH_OR_NULL, before the command is looked at
    if (args.len >= 4 and args[3] == .string and std.mem.indexOfScalar(u8, args[3].string.bytes(), 0) != null) {
        try ctx.vm.setPendingException("ValueError", "proc_open(): Argument #4 ($cwd) must not contain any null bytes");
        return error.RuntimeError;
    }
    var words: std.ArrayListUnmanaged([]const u8) = .empty;
    defer words.deinit(ctx.allocator);
    if (args[0] == .array) {
        if (args[0].array.entries.items.len == 0) {
            try ctx.vm.setPendingException("ValueError", "proc_open(): Argument #1 ($command) must not be empty");
            return error.RuntimeError;
        }
        // get_valid_arg_string
        for (args[0].array.entries.items, 1..) |entry, n| {
            const word = try ownedText(ctx, if (entry.ref) |cell| cell.* else entry.value);
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            if (n == 1 and word.len == 0) return procValueError(ctx, "First element must contain a non-empty program name", .{});
            if (std.mem.indexOfScalar(u8, word, 0) != null) return procValueError(ctx, "Command array element {d} contains a null byte", .{n});
            try words.append(ctx.allocator, word);
        }
    }
    const cmd = if (args[0] == .string) args[0].string.bytes() else try std.mem.join(ctx.allocator, " ", words.items);
    defer if (args[0] == .array) ctx.allocator.free(cmd);
    var env_vars: std.ArrayListUnmanaged([]const u8) = .empty;
    defer {
        for (env_vars.items) |v| ctx.allocator.free(v);
        env_vars.deinit(ctx.allocator);
    }
    const has_env = args.len >= 5 and args[4] == .array;
    // php_array_to_envp: every value as a string (with zval_get_string's
    // warnings), an empty one left out, one under an int key passed alone
    if (has_env) for (args[4].array.entries.items) |entry| {
        const text = try ctx.vm.valueToString(if (entry.ref) |cell| cell.* else entry.value);
        if (text.len == 0) continue;
        try env_vars.append(ctx.allocator, switch (entry.key) {
            .string => |k| if (k.bytes().len > 0) try std.fmt.allocPrint(ctx.allocator, "{s}={s}", .{ k.bytes(), text }) else try ctx.allocator.dupe(u8, text),
            .int => try ctx.allocator.dupe(u8, text),
        });
    };

    var descs: std.ArrayListUnmanaged(ProcDesc) = .empty;
    defer descs.deinit(ctx.allocator);
    if (args[1] == .array) {
        if (!try procDescriptors(ctx, args[1].array, &descs)) return NativeResult.scalar(.{ .bool = false });
    }

    // php numbers the process after its pipes
    const proc = ctx.vm.allocResource("ProcessResource") catch |err| {
        closeOpenedSpecs(descs.items);
        return err;
    };
    const cmd_str = try Value.String.create(ctx.allocator, cmd);
    defer cmd_str.release();
    try proc.set(ctx.allocator, "__cmd", .{ .string = cmd_str });
    const cmd_copy = cmd_str.bytes();
    try proc.set(ctx.allocator, "__exit", .{ .int = 0 });
    try proc.set(ctx.allocator, "__running", .{ .bool = true });

    var stdout_specified = false;
    var stderr_specified = false;
    var stdout_inherit = true;
    var stderr_inherit = true;
    for (descs.items) |desc| {
        if (desc.role == 1) {
            stdout_specified = true;
            stdout_inherit = desc.action == .inherit;
        }
        if (desc.role == 2) {
            stderr_specified = true;
            stderr_inherit = desc.action == .inherit;
        }
    }
    const inherits_out = (!stdout_specified or stdout_inherit) or (!stderr_specified or stderr_inherit);
    if (inherits_out) ctx.vm.flushOutputToStdout();

    // spawn the child live now (php spawns at proc_open, not at first read) via
    // fork/exec. the pid + parent-side pipe fds live in vm.proc_children keyed by
    // proc, so proc_close waitpid's the pid and reset/deinit reaps it. each pipe fd
    // becomes __fd on a FileHandle so fread/fwrite/stream_select use real live fds;
    // each is closed EXACTLY once: by fclose (clears pipe_fds[role]) or proc_close/reap
    const child_cwd: ?[]const u8 = if (args.len >= 4 and args[3] == .string) args[3].string.bytes() else null;
    const command: ProcCommand = if (args[0] == .array) .{ .argv = words.items } else .{ .shell = cmd_copy };
    const spawned = forkExecDesc(ctx.vm.allocator, command, descs.items, child_cwd, if (has_env) env_vars.items else null) catch |err| {
        const msg = try std.fmt.allocPrint(ctx.allocator, "proc_open(): posix_spawn() failed: {s}", .{spawnFailureMessage(err)});
        defer ctx.allocator.free(msg);
        try ctx.vm.emitWarning(msg);
        try proc.set(ctx.allocator, "__pid", .{ .int = 0 });
        try proc.set(ctx.allocator, "__reaped", .{ .bool = true });
        try proc.set(ctx.allocator, "__running", .{ .bool = false });
        try proc.set(ctx.allocator, "__exit", .{ .int = -1 });
        return NativeResult.scalar(.{ .bool = false });
    };
    try ctx.vm.registerProcChild(proc, spawned.pid, spawned.pipe_fds);
    try proc.set(ctx.allocator, "__pid", .{ .int = @intCast(spawned.pid) });
    try proc.set(ctx.allocator, "__reaped", .{ .bool = false });

    // build $pipes: one FileHandle per pipe fd, in fd order. a pipe_r fd is a write
    // handle for the caller (we write the child's stdin); pipe_w is a read handle
    const pipes = try ctx.vm.allocArray();
    for (descs.items) |desc| {
        const pmode: ?[]const u8 = switch (desc.action) {
            .pipe_r => "w",
            .pipe_w => "r",
            .socket, .pty => "r+",
            else => null,
        };
        if (pmode) |m| {
            var parent_fd: std.posix.fd_t = -1;
            for (spawned.pipe_fds.items) |pipe| if (pipe.role == desc.role) {
                parent_fd = pipe.fd;
                break;
            };
            if (parent_fd == -1) continue;
            const fobj = try ctx.createResource("FileHandle");
            try fobj.set(ctx.allocator, "__open", .{ .bool = true });
            try fobj.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed(m) });
            try fobj.set(ctx.allocator, "__fd", .{ .int = @intCast(parent_fd) });
            try fobj.set(ctx.allocator, "__proc_ptr", .{ .int = @intCast(@intFromPtr(proc)) });
            try fobj.set(ctx.allocator, "__proc_role", .{ .int = desc.role });
            try pipes.set(ctx.allocator, .{ .int = desc.role }, .{ .resource = fobj });
            ctx.vm.adoptProcPipe(proc, desc.role, fobj);
        }
    }

    ctx.vm.numberResource(proc);
    ctx.setCallerVar(2, args.len, .{ .array = pipes });
    return NativeResult.borrowed(.{ .resource = proc });
}

const PosixW = std.posix.W;

// decode a waitpid status onto the proc object's cached fields. marks __reaped so
// no later wait() runs on the same (now-consumed) pid
fn cacheProcTerm(ctx: *NativeContext, proc: *PhpObject, status: u32, reaper: enum { status_poll, close }) void {
    proc.set(ctx.allocator, "__reaped", .{ .bool = true }) catch {};
    proc.set(ctx.allocator, "__running", .{ .bool = false }) catch {};
    // proc_get_status's exitcode is set only for a normal exit; proc_close
    // returns that code, or the raw wait status of a signaled child it reaps
    // itself. php caches only a normal exit, so a signaled child that
    // proc_get_status reaped leaves proc_close nothing to wait for: -1
    if (PosixW.IFEXITED(status)) {
        const code: i64 = @intCast(PosixW.EXITSTATUS(status));
        proc.set(ctx.allocator, "__exit", .{ .int = code }) catch {};
        proc.set(ctx.allocator, "__close_status", .{ .int = code }) catch {};
    } else {
        proc.set(ctx.allocator, "__exit", .{ .int = -1 }) catch {};
        proc.set(ctx.allocator, "__close_status", .{ .int = if (reaper == .close) @intCast(status) else -1 }) catch {};
        if (PosixW.IFSIGNALED(status)) {
            proc.set(ctx.allocator, "__termsig", .{ .int = @backingInt(PosixW.TERMSIG(status)) }) catch {};
            proc.set(ctx.allocator, "__signaled", .{ .bool = true }) catch {};
        }
    }
}

// what proc_close returns once the child is reaped
fn procCloseStatus(obj: *PhpObject) i64 {
    const close = obj.get("__close_status");
    if (close == .int) return close.int;
    const exit = obj.get("__exit");
    return if (exit == .int) exit.int else 0;
}

fn native_proc_close(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try processArg(ctx, args, "proc_close");
    try obj.set(ctx.allocator, "__open", .{ .bool = false });
    const pc = ctx.vm.lookupProcChild(obj) orelse {
        // already finalized (or spawn failed) - return the cached exit
        return NativeResult.scalar(.{ .int = procCloseStatus(obj) });
    };
    // close stdin first so the child sees EOF and can finish
    for (pc.pipe_fds.items) |*pipe| if (pipe.role == 0) pipe.close();
    if (!pc.reaped) {
        // a prior proc_get_status may have already reaped via WNOHANG; if not, do a
        // blocking wait now (exactly one waitpid per pid - ECHILD is unreachable)
        const res = sys.waitpid(pc.pid, 0);
        cacheProcTerm(ctx, obj, res.status, .close);
    }
    ctx.vm.closeProcChild(obj);
    return NativeResult.scalar(.{ .int = procCloseStatus(obj) });
}

fn native_proc_get_status(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try processArg(ctx, args, "proc_get_status");
    // non-blocking liveness poll. if the child has exited, reap the zombie (mark
    // .reaped so proc_close/reap won't wait again -> ECHILD) and cache the exit,
    // but leave the pipe fds + *Child intact: the script may still read buffered
    // output, and proc_close finalizes the fds
    var running = false;
    if (ctx.vm.lookupProcChild(obj)) |pc| {
        if (!pc.reaped) {
            const res = sys.waitpid(pc.pid, PosixW.NOHANG);
            if (res.pid == 0) {
                running = true;
            } else {
                pc.reaped = true;
                cacheProcTerm(ctx, obj, res.status, .status_poll);
            }
        }
    }
    const result = try ctx.vm.allocArray();
    const cmd = obj.get("__cmd");
    const exit = obj.get("__exit");
    const pid = obj.get("__pid");
    const signaled = obj.get("__signaled");
    const termsig = obj.get("__termsig");
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("command") }, if (cmd == .string) cmd else .{ .string = Value.String.borrowed("") });
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("pid") }, if (pid == .int) pid else .{ .int = 0 });
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("running") }, .{ .bool = running });
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("signaled") }, .{ .bool = signaled == .bool and signaled.bool });
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("stopped") }, .{ .bool = false });
    // exitcode is only meaningful once the process has terminated
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("exitcode") }, if (!running and exit == .int) exit else .{ .int = -1 });
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("termsig") }, if (termsig == .int) termsig else .{ .int = 0 });
    try result.set(ctx.allocator, .{ .string = Value.String.borrowed("stopsig") }, .{ .int = 0 });
    return NativeResult.borrowed(.{ .array = result });
}

// kill(2) with any int signal, as php passes the caller's
extern "c" fn kill(pid: std.c.pid_t, sig: c_int) c_int;
const c_kill = kill;

fn native_proc_terminate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const proc = try processArg(ctx, args, "proc_terminate");
    // the signal narrows as C's int parameter does, as in php
    const sig: c_int = if (args.len >= 2 and args[1] == .int) @truncate(args[1].int) else @backingInt(std.posix.SIG.TERM);
    if (ctx.vm.lookupProcChild(proc)) |pc| {
        // a child always has a positive pid: never let 0 or -1 through to
        // kill(), which would signal the process group or every process
        if (pc.pid <= 0) return NativeResult.scalar(.{ .bool = false });
        if (c_kill(pc.pid, sig) != 0) return NativeResult.scalar(.{ .bool = false });
    }
    return NativeResult.scalar(.{ .bool = true });
}

fn native_stream_set_blocking(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_set_blocking" });
    if (args.len < 2) return NativeResult.scalar(.{ .bool = false });
    if (try userSetBlocking(ctx, obj, args[1].isTruthy())) |r| return r;
    // streams with no descriptor (memory, data:) take the option as php's
    // generic layer does
    if (streams.memoryOf(obj) != null) return NativeResult.scalar(.{ .bool = true });
    const fd = obj.get("__fd");
    if (fd != .int) return NativeResult.scalar(.{ .bool = false });
    const descriptor = platform.socketFromInt(fd.int) orelse return NativeResult.scalar(.{ .bool = false });
    platform.setNonBlocking(descriptor, !args[1].isTruthy()) catch return NativeResult.scalar(.{ .bool = false });
    try obj.set(ctx.allocator, "__blocking", .{ .bool = args[1].isTruthy() });
    return NativeResult.scalar(.{ .bool = true });
}

fn native_stream_set_timeout(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_set_timeout" });
    var seconds = try intArg(ctx, args, "stream_set_timeout", 1, "seconds", 0);
    var micro: i64 = 0;
    if (args.len > 2) {
        const given = try intArg(ctx, args, "stream_set_timeout", 2, "microseconds", 0);
        micro = @rem(given, 1000000);
        seconds += @divTrunc(given, 1000000);
    }
    if (fileHandleWrapper(obj)) |w| {
        // the wrapper sees the seconds as the value and the microseconds as ptrparam
        const r = try user_streams.setOption(ctx, w, user_streams.OPTION_READ_TIMEOUT, seconds, .{ .int = micro });
        return NativeResult.scalar(.{ .bool = r == .ok });
    }
    if (!isNetStream(obj)) return NativeResult.scalar(.{ .bool = false });
    try obj.set(ctx.allocator, "__timeout_us", .{ .int = seconds *| 1000000 +| micro });
    return NativeResult.scalar(.{ .bool = true });
}

fn native_stream_set_read_buffer(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_set_read_buffer" });
    const size = try intArg(ctx, args, "stream_set_read_buffer", 1, "size", 0);
    if (fileHandleWrapper(obj)) |w| {
        const r = try user_streams.setOption(ctx, w, user_streams.OPTION_READ_BUFFER, if (size == 0) 0 else 2, .{ .int = if (size == 0) 8192 else size });
        return NativeResult.scalar(.{ .int = if (r == .ok) 0 else -1 });
    }
    try streams.setReadBuffer(ctx, obj, size == 0);
    return NativeResult.scalar(.{ .int = 0 });
}

fn native_stream_set_write_buffer(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try streamArg(ctx, args, .{ .func = "stream_set_write_buffer" });
    const size = try intArg(ctx, args, "stream_set_write_buffer", 1, "size", 0);
    if (fileHandleWrapper(obj)) |w| {
        const r = try user_streams.setOption(ctx, w, user_streams.OPTION_WRITE_BUFFER, if (size == 0) 0 else 2, .{ .int = if (size == 0) 8192 else size });
        return NativeResult.scalar(.{ .int = if (r == .ok) 0 else -1 });
    }
    // zphp writes straight through: no write buffer to size
    return NativeResult.scalar(.{ .int = if (size == 0) 0 else -1 });
}

const MimeEntry = struct { ext: []const u8, mime: []const u8 };
const mime_table = [_]MimeEntry{
    .{ .ext = "html", .mime = "text/html" },
    .{ .ext = "htm", .mime = "text/html" },
    .{ .ext = "css", .mime = "text/css" },
    .{ .ext = "js", .mime = "application/javascript" },
    .{ .ext = "mjs", .mime = "application/javascript" },
    .{ .ext = "json", .mime = "application/json" },
    .{ .ext = "xml", .mime = "application/xml" },
    .{ .ext = "txt", .mime = "text/plain" },
    .{ .ext = "md", .mime = "text/markdown" },
    .{ .ext = "csv", .mime = "text/csv" },
    .{ .ext = "yml", .mime = "application/yaml" },
    .{ .ext = "yaml", .mime = "application/yaml" },
    .{ .ext = "png", .mime = "image/png" },
    .{ .ext = "jpg", .mime = "image/jpeg" },
    .{ .ext = "jpeg", .mime = "image/jpeg" },
    .{ .ext = "gif", .mime = "image/gif" },
    .{ .ext = "webp", .mime = "image/webp" },
    .{ .ext = "svg", .mime = "image/svg+xml" },
    .{ .ext = "ico", .mime = "image/x-icon" },
    .{ .ext = "bmp", .mime = "image/bmp" },
    .{ .ext = "tiff", .mime = "image/tiff" },
    .{ .ext = "pdf", .mime = "application/pdf" },
    .{ .ext = "zip", .mime = "application/zip" },
    .{ .ext = "tar", .mime = "application/x-tar" },
    .{ .ext = "gz", .mime = "application/gzip" },
    .{ .ext = "bz2", .mime = "application/x-bzip2" },
    .{ .ext = "7z", .mime = "application/x-7z-compressed" },
    .{ .ext = "rar", .mime = "application/vnd.rar" },
    .{ .ext = "mp3", .mime = "audio/mpeg" },
    .{ .ext = "wav", .mime = "audio/wav" },
    .{ .ext = "ogg", .mime = "audio/ogg" },
    .{ .ext = "flac", .mime = "audio/flac" },
    .{ .ext = "mp4", .mime = "video/mp4" },
    .{ .ext = "webm", .mime = "video/webm" },
    .{ .ext = "mov", .mime = "video/quicktime" },
    .{ .ext = "avi", .mime = "video/x-msvideo" },
    .{ .ext = "doc", .mime = "application/msword" },
    .{ .ext = "docx", .mime = "application/vnd.openxmlformats-officedocument.wordprocessingml.document" },
    .{ .ext = "xls", .mime = "application/vnd.ms-excel" },
    .{ .ext = "xlsx", .mime = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" },
    .{ .ext = "ppt", .mime = "application/vnd.ms-powerpoint" },
    .{ .ext = "pptx", .mime = "application/vnd.openxmlformats-officedocument.presentationml.presentation" },
    .{ .ext = "ttf", .mime = "font/ttf" },
    .{ .ext = "otf", .mime = "font/otf" },
    .{ .ext = "woff", .mime = "font/woff" },
    .{ .ext = "woff2", .mime = "font/woff2" },
    .{ .ext = "wasm", .mime = "application/wasm" },
    .{ .ext = "phar", .mime = "application/x-php" },
    .{ .ext = "php", .mime = "application/x-php" },
};

fn mimeFromExt(path: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse return "application/octet-stream";
    const ext = path[dot + 1 ..];
    var lower_buf: [16]u8 = undefined;
    if (ext.len > lower_buf.len) return "application/octet-stream";
    for (ext, 0..) |c, i| lower_buf[i] = std.ascii.toLower(c);
    const lower = lower_buf[0..ext.len];
    for (mime_table) |entry| {
        if (std.mem.eql(u8, entry.ext, lower)) return entry.mime;
    }
    return "application/octet-stream";
}

fn detectMimeFromBytes(data: []const u8) ?[]const u8 {
    if (data.len >= 8 and std.mem.eql(u8, data[0..8], "\x89PNG\r\n\x1a\n")) return "image/png";
    if (data.len >= 3 and std.mem.eql(u8, data[0..3], "\xff\xd8\xff")) return "image/jpeg";
    if (data.len >= 6 and (std.mem.eql(u8, data[0..6], "GIF87a") or std.mem.eql(u8, data[0..6], "GIF89a"))) return "image/gif";
    if (data.len >= 4 and std.mem.eql(u8, data[0..4], "%PDF")) return "application/pdf";
    if (data.len >= 4 and std.mem.eql(u8, data[0..4], "PK\x03\x04")) return "application/zip";
    if (data.len >= 2 and std.mem.eql(u8, data[0..2], "\x1f\x8b")) return "application/gzip";
    if (data.len >= 4 and std.mem.eql(u8, data[0..4], "RIFF") and data.len >= 12 and std.mem.eql(u8, data[8..12], "WEBP")) return "image/webp";
    if (data.len >= 5 and std.mem.eql(u8, data[0..5], "<?xml")) return "text/xml";
    if (data.len >= 5 and std.mem.eql(u8, data[0..5], "<?php")) return "text/x-php";
    // text heuristic: all bytes printable ASCII or common whitespace
    if (data.len > 0) {
        for (data) |b| {
            if (b == '\t' or b == '\n' or b == '\r') continue;
            if (b < 0x20 or b > 0x7e) return null;
        }
        return "text/plain";
    }
    return null;
}

fn native_mime_content_type(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const path = args[0].string.bytes();
    const file = openWithMode(path, "r") catch {
        return try NativeResult.copyString(ctx.allocator, mimeFromExt(path));
    };
    defer file.close(platform.io);
    var buf: [16]u8 = undefined;
    const n = platform.read(file, &buf) catch return try NativeResult.copyString(ctx.allocator, mimeFromExt(path));
    if (detectMimeFromBytes(buf[0..n])) |m| return try NativeResult.copyString(ctx.allocator, m);
    return try NativeResult.copyString(ctx.allocator, mimeFromExt(path));
}

extern fn zphp_disk_space(path: [*:0]const u8, free_bytes: *u64, total_bytes: *u64) c_int;

fn native_disk_free_space(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const space = (try diskSpace(ctx, args, "disk_free_space")) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .float = @floatFromInt(space.free) });
}

fn native_disk_total_space(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const space = (try diskSpace(ctx, args, "disk_total_space")) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .float = @floatFromInt(space.total) });
}

// statvfs of the filesystem holding a path, with php's warning when it fails
// (diskfreespace() names itself in it)
fn diskSpace(ctx: *NativeContext, args: []const Value, comptime func: []const u8) RuntimeError!?struct { free: u64, total: u64 } {
    const name = ctx.call_name orelse func;
    const path = try strArg(ctx, args, func, 0, "directory", false);
    if (std.mem.indexOfScalar(u8, path, 0) != null) return throwValueError(ctx, "{s}(): Argument #1 ($directory) must not contain any null bytes", .{name});
    if (open_basedir.setting(ctx.vm) != null and !try open_basedir.allows(ctx.vm, name, path)) return null;
    const path_z = try ctx.allocator.dupeSentinel(u8, path, 0);
    defer ctx.allocator.free(path_z);
    var free_bytes: u64 = 0;
    var total_bytes: u64 = 0;
    if (zphp_disk_space(path_z, &free_bytes, &total_bytes) != 0) {
        const reason = if (platform.is_windows) "No such file or directory" else sys.errnoText();
        try warn(ctx, "{s}(): {s}", .{ name, reason });
        return null;
    }
    return .{ .free = free_bytes, .total = total_bytes };
}

// the device of the link itself, -1 with a warning when it cannot be lstat'ed
fn native_linkinfo(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const path = try strArg(ctx, args, "linkinfo", 0, "path", true);
    if (path.len == 0) return throwValueError(ctx, "linkinfo(): Argument #1 ($path) must not be empty", .{});
    // php checks the directory holding the link
    if (open_basedir.setting(ctx.vm) != null and !try open_basedir.allows(ctx.vm, "linkinfo", phpDirname(path))) return NativeResult.scalar(.{ .bool = false });
    if (platform.is_windows) {
        const st = (if (path.len == 0) error.FileNotFound else platform.statPath(path)) catch |err| {
            try warn(ctx, "linkinfo(): {s}", .{errorText(err)});
            return NativeResult.scalar(.{ .int = -1 });
        };
        return NativeResult.scalar(.{ .int = @intCast(st.inode) });
    }
    const st = sys.lstat(path) catch {
        try warn(ctx, "linkinfo(): {s}", .{sys.errnoText()});
        return NativeResult.scalar(.{ .int = -1 });
    };
    return NativeResult.scalar(.{ .int = @bitCast(st.dev) });
}

fn native_finfo_open(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.vm.allocObject(.{ .class_name = "finfo" });
    return NativeResult.borrowed(.{ .object = obj });
}

fn native_finfo_file(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    try checkFinfoPath(ctx, "finfo_file(): Argument #2", args[1].string.bytes());
    return native_mime_content_type(ctx, &.{args[1]});
}

// Z_PARAM_PATH refuses a nul byte, then php_finfo_get_type an empty name,
// numbering the argument as the function or the method takes it
fn checkFinfoPath(ctx: *NativeContext, comptime arg: []const u8, path: []const u8) RuntimeError!void {
    const what = if (std.mem.indexOfScalar(u8, path, 0) != null)
        arg ++ " ($filename) must not contain any null bytes"
    else if (path.len == 0)
        arg ++ " ($filename) must not be empty"
    else
        return;
    try ctx.vm.setPendingException("ValueError", what);
    return error.RuntimeError;
}

fn native_finfo_buffer(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    if (detectMimeFromBytes(args[1].string.bytes())) |m| return try NativeResult.copyString(ctx.allocator, m);
    return NativeResult.literal("application/octet-stream");
}

fn native_finfo_close(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = true });
}

fn finfoConstruct(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.null);
}

fn finfoFile(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    try checkFinfoPath(ctx, "finfo::file(): Argument #1", args[0].string.bytes());
    return native_mime_content_type(ctx, args[0..1]);
}

fn finfoBuffer(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    if (detectMimeFromBytes(args[0].string.bytes())) |m| return try NativeResult.copyString(ctx.allocator, m);
    return NativeResult.literal("application/octet-stream");
}

fn finfoNoop(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = true });
}
