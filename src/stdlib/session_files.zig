// php's ext/session/mod_files.c: the files save handler. each session is a
// file sess_<id> under session.save_path ("N;MODE;/path" spreads them over
// N levels of one-character directories and creates them with MODE). an
// open session holds its file under an exclusive flock(), which serializes
// requests for one session across serve's workers and other processes
const std = @import("std");
const builtin = @import("builtin");
const platform = @import("../platform.zig");
const sys = @import("../sys.zig");
const vm_mod = @import("../runtime/vm.zig");
const VM = vm_mod.VM;
const RuntimeError = vm_mod.RuntimeError;
const session = @import("session.zig");

const is_windows = builtin.os.tag == .windows;
const c = std.c;

const file_prefix = "sess_";
const max_path_len = std.fs.max_path_bytes;
const E_WARNING: i64 = 2;
const E_NOTICE: i64 = 8;

// ps_files
pub const Data = struct {
    last_key: ?[]u8 = null,
    basedir: []u8,
    dirdepth: usize,
    st_size: u64 = 0,
    filemode: u32,
    file: ?std.Io.File = null,
};

extern "c" fn strerror(errnum: c_int) ?[*:0]const u8;

fn errno() c_int {
    if (is_windows) return 0;
    return c._errno().*;
}

fn errText(code: c_int) []const u8 {
    if (is_windows) return "Unknown error";
    const s = strerror(code) orelse return "Unknown error";
    return std.mem.span(s);
}

// ps_files_path_create: basedir/a/b/sess_ab..., or null when it can't fit
fn pathCreate(buf: []u8, data: *const Data, key: []const u8) ?[:0]u8 {
    if (key.len <= data.dirdepth or buf.len < data.basedir.len + 2 * data.dirdepth + key.len + 5 + file_prefix.len + 1) return null;
    var n: usize = 0;
    @memcpy(buf[0..data.basedir.len], data.basedir);
    n = data.basedir.len;
    buf[n] = std.fs.path.sep;
    n += 1;
    for (0..data.dirdepth) |i| {
        buf[n] = key[i];
        buf[n + 1] = std.fs.path.sep;
        n += 2;
    }
    @memcpy(buf[n..][0..file_prefix.len], file_prefix);
    n += file_prefix.len;
    @memcpy(buf[n..][0..key.len], key);
    n += key.len;
    buf[n] = 0;
    return buf[0..n :0];
}

fn closeFile(data: *Data) void {
    if (data.file) |f| f.close(platform.io);
    data.file = null;
}

// windows: the file opened for reading and writing and locked like php's
// flock emulation, LockFileEx over the whole file
fn windowsOpen(vm: *VM, data: *Data, path: []const u8) RuntimeError!void {
    const f = std.Io.Dir.cwd().createFile(platform.io, path, .{ .read = true, .truncate = false }) catch |err| {
        const e = dirOpenError(err);
        try session.docref(vm, E_WARNING, "open({s}, O_RDWR) failed: {s} ({d})", .{ path, e.text, e.code });
        return;
    };
    f.lock(platform.io, .exclusive) catch {};
    data.file = f;
}

fn windowsRead(vm: *VM, f: std.Io.File, data: *Data) RuntimeError!?[]u8 {
    const size = f.length(platform.io) catch return null;
    data.st_size = size;
    const out = try vm.allocator.alloc(u8, @intCast(size));
    const n = f.readPositionalAll(platform.io, out, 0) catch 0;
    if (n != out.len) {
        vm.allocator.free(out);
        try session.docref(vm, E_WARNING, "Read returned less bytes than requested", .{});
        return null;
    }
    return out;
}

fn windowsWrite(vm: *VM, f: std.Io.File, val: []const u8) RuntimeError!bool {
    f.setLength(platform.io, 0) catch |err| {
        const e = dirOpenError(err);
        try session.docref(vm, E_WARNING, "ftruncate() failed: {s} ({d})", .{ e.text, e.code });
        return false;
    };
    f.writePositionalAll(platform.io, val, 0) catch {
        try session.docref(vm, E_WARNING, "Write wrote less bytes than requested", .{});
        return false;
    };
    return true;
}

// ps_files_open: the session's file, opened and locked, unless it already is
fn open(vm: *VM, data: *Data, key: []const u8) RuntimeError!void {
    if (data.file != null) if (data.last_key) |last| if (std.mem.eql(u8, last, key)) return;
    if (data.last_key) |last| {
        vm.allocator.free(last);
        data.last_key = null;
    }
    closeFile(data);
    if (!session.validKey(key)) {
        try session.docref(vm, E_WARNING, "Session ID is too long or contains illegal characters. Only the A-Z, a-z, 0-9, \"-\", and \",\" characters are allowed", .{});
        return;
    }
    var buf: [max_path_len]u8 = undefined;
    const path = pathCreate(&buf, data, key) orelse {
        try session.docref(vm, E_WARNING, "Failed to create session data file path. Too short session ID, invalid save_path or path length exceeds {d} characters", .{max_path_len});
        return;
    };
    data.last_key = try vm.allocator.dupe(u8, key);
    if (comptime is_windows) try windowsOpen(vm, data, path) else try posixOpen(vm, data, path);
}

fn posixOpen(vm: *VM, data: *Data, path: [:0]const u8) RuntimeError!void {
    // O_NOFOLLOW so an evil symlink is never followed
    var flags: std.posix.O = .{ .ACCMODE = .RDWR, .CREAT = true };
    if (@hasField(std.posix.O, "NOFOLLOW")) flags.NOFOLLOW = true;
    const fd = c.open(path.ptr, flags, @as(c_uint, data.filemode));
    if (fd == -1) {
        const code = errno();
        try session.docref(vm, E_WARNING, "open({s}, O_RDWR) failed: {s} ({d})", .{ path, errText(code), code });
        return;
    }
    data.file = platform.fileFromHandle(fd);
    // a file created by another uid (another web application's session)
    // is refused, unless running as root
    const st = sys.fstat(fd) catch null;
    const uid = c.getuid();
    if (st == null or (st.?.uid != 0 and st.?.uid != uid and st.?.uid != c.geteuid() and uid != 0)) {
        closeFile(data);
        try session.docref(vm, E_WARNING, "Session data file is not created by your uid", .{});
        return;
    }
    while (true) {
        if (c.flock(fd, std.posix.LOCK.EX) == 0) break;
        if (errno() != @backingInt(std.posix.E.INTR)) break;
    }
    if (c.fcntl(fd, std.posix.F.SETFD, @as(c_int, std.posix.FD_CLOEXEC)) == -1) {
        const code = errno();
        try session.docref(vm, E_WARNING, "fcntl({d}, F_SETFD, FD_CLOEXEC) failed: {s} ({d})", .{ fd, errText(code), code });
    }
}

fn writeData(vm: *VM, data: *Data, key: []const u8, val: []const u8) RuntimeError!bool {
    // the id may have changed (session_regenerate_id()): open reopens
    try open(vm, data, key);
    const f = data.file orelse return false;
    return if (comptime is_windows) windowsWrite(vm, f, val) else posixWrite(vm, f.handle, val);
}

fn posixWrite(vm: *VM, fd: c_int, val: []const u8) RuntimeError!bool {
    if (c.ftruncate(fd, 0) != 0) {
        const code = errno();
        try session.docref(vm, E_WARNING, "ftruncate() failed: {s} ({d})", .{ errText(code), code });
        return false;
    }
    const n: isize = if (val.len == 0) 0 else c.pwrite(fd, val.ptr, val.len, 0);
    if (n < 0 or @as(usize, @intCast(n)) != val.len) {
        if (n == -1) {
            const code = errno();
            try session.docref(vm, E_WARNING, "Write failed: {s} ({d})", .{ errText(code), code });
        } else {
            try session.docref(vm, E_WARNING, "Write wrote less bytes than requested", .{});
        }
        return false;
    }
    return true;
}

fn dirOpenError(err: anyerror) struct { text: []const u8, code: i32 } {
    return switch (err) {
        // windows' crt reports a malformed name (ERROR_INVALID_NAME) as ENOENT
        error.FileNotFound, error.BadPathName => .{ .text = "No such file or directory", .code = 2 },
        error.AccessDenied, error.PermissionDenied => .{ .text = "Permission denied", .code = 13 },
        error.NotDir => .{ .text = "Not a directory", .code = 20 },
        error.NameTooLong => .{ .text = "File name too long", .code = 36 },
        error.SymLinkLoop => .{ .text = "Too many levels of symbolic links", .code = 40 },
        else => .{ .text = "Input/output error", .code = 5 },
    };
}

// ps_files_cleanup_dir: deletes the session files under dirname, at
// remaining_depth levels of subdirectories, idle longer than maxlifetime
fn cleanupDir(vm: *VM, dirname: []const u8, maxlifetime: i64, remaining_depth: usize) RuntimeError!i64 {
    var dir = std.Io.Dir.cwd().openDir(platform.io, dirname, .{ .iterate = true }) catch |err| {
        const e = dirOpenError(err);
        try session.docref(vm, E_NOTICE, "ps_files_cleanup_dir: opendir({s}) failed: {s} ({d})", .{ dirname, e.text, e.code });
        return -1;
    };
    defer dir.close(platform.io);
    if (dirname.len >= max_path_len) {
        try session.docref(vm, E_NOTICE, "ps_files_cleanup_dir: dirname({s}) is too long", .{dirname});
        return -1;
    }
    var buf: [max_path_len]u8 = undefined;
    @memcpy(buf[0..dirname.len], dirname);
    buf[dirname.len] = std.fs.path.sep;
    var nrdels: i64 = 0;
    var it = dir.iterate();
    while (it.next(platform.io) catch null) |entry| {
        const name = entry.name;
        if (std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) continue;
        if (dirname.len + 1 + name.len >= max_path_len) continue;
        @memcpy(buf[dirname.len + 1 ..][0..name.len], name);
        const full = buf[0 .. dirname.len + 1 + name.len];
        if (remaining_depth == 0) {
            if (!std.mem.startsWith(u8, name, file_prefix)) continue;
            const st = fileInfo(full) orelse continue;
            if (platform.timestamp() - st.mtime > maxlifetime) {
                std.Io.Dir.cwd().deleteFile(platform.io, full) catch {};
                nrdels += 1;
            }
        } else {
            const st = fileInfo(full) orelse continue;
            if (st.dir) {
                const sub = try vm.allocator.dupe(u8, full);
                defer vm.allocator.free(sub);
                const n = try cleanupDir(vm, sub, maxlifetime, remaining_depth - 1);
                if (n >= 0) nrdels += n;
            }
        }
    }
    return nrdels;
}

const FileInfo = struct { mtime: i64, dir: bool };

// stat(): the modification time and whether it is a directory
fn fileInfo(path: []const u8) ?FileInfo {
    if (comptime is_windows) {
        const st = platform.statPath(path) catch return null;
        return .{ .mtime = @intCast(@divFloor(st.mtime.nanoseconds, std.time.ns_per_s)), .dir = st.kind == .directory };
    } else {
        const st = sys.stat(path) catch return null;
        return .{ .mtime = st.mtime, .dir = st.mode & std.posix.S.IFMT == std.posix.S.IFDIR };
    }
}

fn keyExists(data: *const Data, key: []const u8) bool {
    var buf: [max_path_len]u8 = undefined;
    const path = pathCreate(&buf, data, key) orelse return false;
    return fileInfo(path) != null;
}

// strtol's reading of a save_path field: digits after optional space and
// sign, saturating, with whether it overflowed
fn strtol(s: []const u8, base: u8) struct { value: i64, range: bool } {
    var i: usize = 0;
    while (i < s.len and std.ascii.isWhitespace(s[i])) i += 1;
    var neg = false;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) {
        neg = s[i] == '-';
        i += 1;
    }
    var v: i128 = 0;
    var range = false;
    while (i < s.len) : (i += 1) {
        const d = std.fmt.charToDigit(s[i], base) catch break;
        v = v * base + d;
        if (v > std.math.maxInt(i64)) {
            range = true;
            v = std.math.maxInt(i64) + @as(i128, 1);
        }
    }
    if (neg) v = -v;
    if (v > std.math.maxInt(i64)) return .{ .value = std.math.maxInt(i64), .range = true };
    if (v < std.math.minInt(i64)) return .{ .value = std.math.minInt(i64), .range = true };
    return .{ .value = @intCast(v), .range = range };
}

// PS_OPEN_FUNC(files): save_path is "[dirdepth;[filemode;]]path", an empty
// one the temporary directory
pub fn openModule(vm: *VM, mod_data: *?*Data, save_path: []const u8) RuntimeError!bool {
    var used: []const u8 = save_path;
    if (save_path.len == 0) {
        used = session.temporaryDirectory(vm);
        if (!try @import("open_basedir.zig").allows(vm, session.activeLabel(vm), used)) return false;
    }
    // php reads the C string, which ends at a NUL
    if (std.mem.indexOfScalar(u8, used, 0)) |nul| used = used[0..nul];
    var argv: [3][]const u8 = undefined;
    var argc: usize = 0;
    var last: usize = 0;
    var p = std.mem.indexOfScalar(u8, used, ';');
    while (p) |at| {
        argv[argc] = used[last..at];
        argc += 1;
        last = at + 1;
        p = std.mem.indexOfScalarPos(u8, used, last, ';');
        if (argc > 1) break;
    }
    argv[argc] = used[last..];
    argc += 1;
    var dirdepth: usize = 0;
    var filemode: u32 = 0o600;
    if (argc > 1) {
        const r = strtol(argv[0], 10);
        if (r.range) {
            try session.plainError(vm, E_WARNING, "The first parameter in session.save_path is invalid");
            return false;
        }
        dirdepth = @bitCast(r.value);
    }
    if (argc > 2) {
        const r = strtol(argv[1], 8);
        const mode: i64 = @as(i32, @truncate(r.value));
        if (r.range or mode < 0 or mode > 0o7777) {
            try session.plainError(vm, E_WARNING, "The second parameter in session.save_path is invalid");
            return false;
        }
        filemode = @intCast(mode);
    }
    const data = try vm.allocator.create(Data);
    errdefer vm.allocator.destroy(data);
    data.* = .{ .basedir = try vm.allocator.dupe(u8, argv[argc - 1]), .dirdepth = dirdepth, .filemode = filemode };
    if (mod_data.*) |old| close(vm, mod_data, old);
    mod_data.* = data;
    return true;
}

// PS_CLOSE_FUNC(files)
pub fn close(vm: *VM, mod_data: *?*Data, data: *Data) void {
    closeFile(data);
    if (data.last_key) |k| vm.allocator.free(k);
    vm.allocator.free(data.basedir);
    vm.allocator.destroy(data);
    mod_data.* = null;
}

// PS_READ_FUNC(files): the file's bytes (the caller frees them), or null
pub fn read(vm: *VM, data: *Data, key: []const u8) RuntimeError!?[]u8 {
    try open(vm, data, key);
    const f = data.file orelse return null;
    return if (comptime is_windows) windowsRead(vm, f, data) else posixRead(vm, f.handle, data);
}

fn posixRead(vm: *VM, fd: c_int, data: *Data) RuntimeError!?[]u8 {
    const st = sys.fstat(fd) catch return null;
    data.st_size = @intCast(@max(st.size, 0));
    if (st.size <= 0) return try vm.allocator.alloc(u8, 0);
    const out = try vm.allocator.alloc(u8, @intCast(st.size));
    const n = c.pread(fd, out.ptr, out.len, 0);
    if (n < 0 or @as(usize, @intCast(n)) != out.len) {
        vm.allocator.free(out);
        if (n == -1) {
            const code = errno();
            try session.docref(vm, E_WARNING, "Read failed: {s} ({d})", .{ errText(code), code });
        } else {
            try session.docref(vm, E_WARNING, "Read returned less bytes than requested", .{});
        }
        return null;
    }
    return out;
}

pub fn write(vm: *VM, data: *Data, key: []const u8, val: []const u8) RuntimeError!bool {
    return writeData(vm, data, key, val);
}

// PS_UPDATE_TIMESTAMP_FUNC(files): touches the file, or writes it when it
// doesn't exist yet (a new id)
pub fn updateTimestamp(vm: *VM, data: *Data, key: []const u8, val: []const u8) RuntimeError!bool {
    var buf: [max_path_len]u8 = undefined;
    const path = pathCreate(&buf, data, key) orelse return false;
    if (platform.is_windows) {
        // std sets a path's times only through an open handle there
        const f = std.Io.Dir.cwd().openFile(platform.io, path, .{ .mode = .write_only }) catch return writeData(vm, data, key, val);
        defer f.close(platform.io);
        f.setTimestamps(platform.io, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch return writeData(vm, data, key, val);
        return true;
    }
    std.Io.Dir.cwd().setTimestamps(platform.io, path, .{ .access_timestamp = .now, .modify_timestamp = .now }) catch {
        return writeData(vm, data, key, val);
    };
    return true;
}

// PS_DESTROY_FUNC(files)
pub fn destroy(data: *Data, key: []const u8) bool {
    var buf: [max_path_len]u8 = undefined;
    const path = pathCreate(&buf, data, key) orelse return false;
    if (data.file != null) {
        closeFile(data);
        std.Io.Dir.cwd().deleteFile(platform.io, path) catch {
            // a regenerated session never written to disk is no failure
            if (fileInfo(path) != null) return false;
        };
    }
    return true;
}

// PS_GC_FUNC(files): the number of files deleted, -1 on failure
pub fn gc(vm: *VM, data: *Data, maxlifetime: i64) RuntimeError!i64 {
    return cleanupDir(vm, data.basedir, maxlifetime, data.dirdepth);
}

// PS_CREATE_SID_FUNC(files): a new id no file has yet
pub fn createSid(vm: *VM, data: ?*Data) RuntimeError!?[]u8 {
    var maxfail: i32 = 3;
    while (true) {
        const sid = try session.createId(vm);
        if (data) |d| if (keyExists(d, sid)) {
            vm.allocator.free(sid);
            maxfail -= 1;
            if (maxfail < 0) return null;
            continue;
        };
        return sid;
    }
}

// PS_VALIDATE_SID_FUNC(files): whether the session has a file
pub fn validateSid(data: ?*Data, key: []const u8) bool {
    const d = data orelse return false;
    return keyExists(d, key);
}
