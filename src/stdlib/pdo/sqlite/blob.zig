// pdo_sqlite.c's blob stream (php_stream_pdosqlite3_ops) and
// Pdo\Sqlite::openBlob
const std = @import("std");
const c = @import("c.zig");
const pdo_driver = @import("../driver.zig");
const dbh_mod = @import("../dbh.zig");
const sqlite_driver = @import("driver.zig");
const value_mod = @import("../../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../../runtime/native_result.zig").NativeResult;
const streams = @import("../../streams.zig");
const sic = @import("../../spl_iterator_classes.zig");
const Args = @import("../../string_ports.zig").Args;

const RuntimeError = pdo_driver.RuntimeError;

// php_stream_pdosqlite3_data
const Data = struct {
    blob: *c.Blob,
    position: usize = 0,
    size: usize = 0,
    flags: i64 = 0,
    allocator: std.mem.Allocator,
};

fn dataOf(p: *anyopaque) *Data {
    return @ptrCast(@alignCast(p));
}

fn streamWrite(ctx: *NativeContext, raw: *anyopaque, s: *streams.Stream, buf: []const u8) RuntimeError!isize {
    const d = dataOf(raw);
    if (d.flags & c.OPEN_READONLY != 0) {
        try dbh_mod.docref(ctx, VM.E_WARNING, "Can't write to blob stream: is open as read only", .{});
        return -1;
    }
    if (d.position + buf.len > d.size) {
        try dbh_mod.docref(ctx, VM.E_WARNING, "It is not possible to increase the size of a BLOB", .{});
        return -1;
    }
    if (c.sqlite3_blob_write(d.blob, buf.ptr, @intCast(buf.len), @intCast(d.position)) != c.OK) return -1;
    if (d.position + buf.len >= d.size) {
        s.eof = true;
        d.position = d.size;
    } else d.position += buf.len;
    return @intCast(buf.len);
}

fn streamRead(_: *NativeContext, raw: *anyopaque, s: *streams.Stream, dest: []u8) RuntimeError!isize {
    const d = dataOf(raw);
    var count = dest.len;
    if (d.position + count >= d.size) {
        count = d.size - d.position;
        s.eof = true;
    }
    if (count > 0) {
        if (c.sqlite3_blob_read(d.blob, dest.ptr, @intCast(count), @intCast(d.position)) != c.OK) return -1;
        d.position += count;
    }
    return @intCast(count);
}

// php_pdosqlite3_stream_seek: a refused seek leaves the position where php
// puts it and answers null (php's -1 with *newoffs = -1)
fn streamSeek(raw: *anyopaque, s: *streams.Stream, offset: i64, whence: u2) ?i64 {
    const d = dataOf(raw);
    const size: i128 = @intCast(d.size);
    const pos: i128 = @intCast(d.position);
    const off: i128 = offset;
    switch (whence) {
        1 => {
            if (off < 0) {
                if (pos < -off) {
                    d.position = 0;
                    return null;
                }
            } else if (pos + off > size) {
                d.position = d.size;
                return null;
            }
            d.position = @intCast(pos + off);
        },
        0 => {
            // (size_t)offset: a negative offset is past any blob
            if (off < 0 or size < off) {
                d.position = d.size;
                return null;
            }
            d.position = @intCast(off);
        },
        2 => {
            if (off > 0) {
                d.position = d.size;
                return null;
            }
            if (size < -off) {
                d.position = 0;
                return null;
            }
            d.position = @intCast(size + off);
        },
        else => return null,
    }
    s.eof = false;
    return @intCast(d.position);
}

fn streamClose(raw: *anyopaque) void {
    const d = dataOf(raw);
    _ = c.sqlite3_blob_close(d.blob);
    d.allocator.destroy(d);
}

const ops: streams.NativeOps = .{
    .read = streamRead,
    .write = streamWrite,
    .seek = streamSeek,
    .close = streamClose,
};

// Pdo\Sqlite::openBlob
pub fn openBlob(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = sic.thisObj(ctx) orelse return error.RuntimeError;
    const dbh = (try dbh_mod.constructCheck(ctx, obj)) orelse return error.RuntimeError;
    const H = sqlite_driver.handleOf(dbh);
    const a = Args.init(ctx, dbh_mod.label(ctx), args);
    const table = try a.path(0, "table");
    const column = try a.path(1, "column");
    const rowid = try a.long(2, "rowid");
    const dbname = if (args.len > 3 and args[3] != .null) try a.path(3, "dbname") else "main";
    const flags = try a.optLong(4, "flags", c.OPEN_READONLY);
    const sqlite_flags: c_int = if (flags & c.OPEN_READWRITE != 0) 1 else 0;

    const db_z = try ctx.allocator.dupeSentinel(u8, dbname, 0);
    defer ctx.allocator.free(db_z);
    const table_z = try ctx.allocator.dupeSentinel(u8, table, 0);
    defer ctx.allocator.free(table_z);
    const column_z = try ctx.allocator.dupeSentinel(u8, column, 0);
    defer ctx.allocator.free(column_z);
    var blob: ?*c.Blob = null;
    if (c.sqlite3_blob_open(H.db.?, db_z.ptr, table_z.ptr, column_z.ptr, rowid, sqlite_flags, &blob) != c.OK) {
        // zend_error: no function name before the message
        const msg = try std.fmt.allocPrint(ctx.allocator, "Unable to open blob: {s}", .{std.mem.span(c.sqlite3_errmsg(H.db.?))});
        defer ctx.allocator.free(msg);
        try ctx.vm.raiseError(VM.E_WARNING, msg);
        return NativeResult.scalar(.{ .bool = false });
    }
    const d = try ctx.vm.allocator.create(Data);
    d.* = .{ .blob = blob.?, .flags = flags, .size = @intCast(@max(c.sqlite3_blob_bytes(blob.?), 0)), .allocator = ctx.vm.allocator };

    const res = try ctx.createResource("FileHandle");
    const s = try streams.attach(ctx, res, .{});
    s.native_ops = &ops;
    s.native_data = d;
    s.backend_cache = null;
    try res.set(ctx.allocator, "__open", .{ .bool = true });
    try res.set(ctx.allocator, "__mode", .{ .string = Value.String.borrowed(if (sqlite_flags != 0) "r+b" else "rb") });
    try res.set(ctx.allocator, "__stream_type", .{ .string = Value.String.borrowed("PDOSQLite") });
    return NativeResult.borrowed(.{ .resource = res });
}
