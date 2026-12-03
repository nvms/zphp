// php's ext/pdo_sqlite/pdo_sqlite.c: the Pdo\Sqlite class and its methods,
// and the PDO::sqliteCreate* methods a sqlite handle answers
// (sqlite_driver.c's PDO_SQLite_Ext)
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
const sic = @import("../../spl_iterator_classes.zig");
const Args = @import("../../string_ports.zig").Args;

const RuntimeError = pdo_driver.RuntimeError;

fn boolResult(ctx: *NativeContext, ok: bool) RuntimeError!NativeResult {
    if (dbh_mod.pending(ctx)) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = ok });
}

pub fn createFunction(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return boolResult(ctx, try sqlite_driver.createFunctionInternal(ctx, args));
}

pub fn createAggregate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return boolResult(ctx, try sqlite_driver.createAggregateInternal(ctx, args));
}

pub fn createCollation(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return boolResult(ctx, try sqlite_driver.createCollationInternal(ctx, args));
}

// the PDO_SQLite_Ext methods exist only on a sqlite handle (dbh_method_get)
fn driverMethodGate(ctx: *NativeContext, comptime name: []const u8) RuntimeError!void {
    const obj = sic.thisObj(ctx) orelse return error.RuntimeError;
    if (pdo_driver.dbhOf(obj)) |dbh| if (dbh.driver) |d| if (d == &sqlite_driver.pdo_sqlite_driver) return;
    try dbh_mod.throwError(ctx, "Error", "Call to undefined method {s}::" ++ name ++ "()", .{obj.class_name});
    return error.RuntimeError;
}

pub fn sqliteCreateFunction(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try driverMethodGate(ctx, "sqliteCreateFunction");
    return createFunction(ctx, args);
}

pub fn sqliteCreateAggregate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try driverMethodGate(ctx, "sqliteCreateAggregate");
    return createAggregate(ctx, args);
}

pub fn sqliteCreateCollation(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    try driverMethodGate(ctx, "sqliteCreateCollation");
    return createCollation(ctx, args);
}

fn constructedHandle(ctx: *NativeContext) RuntimeError!*sqlite_driver.Handle {
    const obj = sic.thisObj(ctx) orelse return error.RuntimeError;
    const dbh = (try dbh_mod.constructCheck(ctx, obj)) orelse return error.RuntimeError;
    return sqlite_driver.handleOf(dbh);
}

// Pdo\Sqlite::loadExtension
pub fn loadExtension(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const a = Args.init(ctx, dbh_mod.label(ctx), args);
    const extension = try a.path(0, "name");
    if (extension.len == 0) {
        try dbh_mod.argumentValueError(ctx, 1, "must not be empty", .{});
        return error.RuntimeError;
    }
    const H = try constructedHandle(ctx);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const fullpath = @import("../../../platform.zig").realpath(extension, &buf) catch {
        try dbh_mod.throwError(ctx, "PDOException", "Unable to load extension \"{s}\"", .{extension});
        return error.RuntimeError;
    };
    const z = try ctx.allocator.dupeSentinel(u8, fullpath, 0);
    defer ctx.allocator.free(z);
    const db = H.db.?;
    // this only enables extension loading for the C api, not for SQL
    _ = c.sqlite3_db_config(db, c.DBCONFIG_ENABLE_LOAD_EXTENSION, @as(c_int, 1), @as(?*c_int, null));
    var errtext: ?[*:0]u8 = null;
    if (c.sqlite3_load_extension(db, z.ptr, null, &errtext) != c.OK) {
        defer c.sqlite3_free(errtext);
        try dbh_mod.throwError(ctx, "PDOException", "Unable to load extension \"{s}\"", .{if (errtext) |e| std.mem.span(e) else ""});
        _ = c.sqlite3_db_config(db, c.DBCONFIG_ENABLE_LOAD_EXTENSION, @as(c_int, 0), @as(?*c_int, null));
        return error.RuntimeError;
    }
    _ = c.sqlite3_db_config(db, c.DBCONFIG_ENABLE_LOAD_EXTENSION, @as(c_int, 0), @as(?*c_int, null));
    return NativeResult.scalar(.null);
}

// Pdo\Sqlite::setAuthorizer
pub fn setAuthorizer(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const callable: ?Value = if (args.len > 0 and args[0] != .null) args[0] else null;
    const H = try constructedHandle(ctx);
    sqlite_driver.setAuthorizerCallable(H, callable);
    return NativeResult.scalar(.null);
}
