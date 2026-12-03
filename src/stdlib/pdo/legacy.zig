// the mysql and pgsql drivers as they were before the port of php's pdo core:
// pdo_mysql.zig and pdo_pgsql.zig keep their state in the PDO and statement
// objects themselves (native kinds pdo_mysql/pdo_pgsql and "__x"
// properties), so the core's methods hand an object of theirs to these.
// porting the two drivers onto driver.zig's method tables is the next step;
// until then this keeps their behavior unchanged
const std = @import("std");
const Value = @import("../../runtime/value.zig").Value;
const PhpArray = @import("../../runtime/value.zig").PhpArray;
const PhpObject = @import("../../runtime/value.zig").PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const NativeContext = vm_mod.NativeContext;

const pdo_mysql = @import("../pdo_mysql.zig");
const pdo_pgsql = @import("../pdo_pgsql.zig");

const RuntimeError = error{ RuntimeError, OutOfMemory };

const Driver = enum { mysql, pgsql };

fn driverOf(obj: *PhpObject) ?Driver {
    return switch (obj.native.kind) {
        .pdo_mysql, .pdo_mysql_stmt => .mysql,
        .pdo_pgsql, .pdo_pgsql_stmt => .pgsql,
        else => null,
    };
}

// a PDO or statement object one of these drivers made
pub fn owns(obj: *PhpObject) bool {
    return driverOf(obj) != null;
}

pub fn isStatement(obj: *PhpObject) bool {
    return obj.native.kind == .pdo_mysql_stmt or obj.native.kind == .pdo_pgsql_stmt;
}

fn getThis(ctx: *NativeContext) ?*PhpObject {
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    if (v != .object) return null;
    return v.object;
}

// the errors these drivers raise: a PDOException unless the object's
// ATTR_ERRMODE says otherwise
pub fn throwPdo(ctx: *NativeContext, msg: []const u8) RuntimeError!NativeResult {
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (getThis(ctx)) |obj| {
        try obj.set(ctx.allocator, "__error_code", .{ .string = Value.String.borrowed("HY000") });
        try obj.setCopiedString(ctx.allocator, "__error_message", msg);
        const mode = obj.get("__errmode");
        const m: i64 = if (mode == .int) mode.int else 2;
        if (m != 2) return NativeResult.scalar(.{ .bool = false });
    }
    _ = try ctx.vm.throwBuiltinException("PDOException", msg);
    return error.RuntimeError;
}

// a null-terminated copy for a C call; the caller frees it
pub fn dupeZ(ctx: *NativeContext, s: []const u8) ![:0]u8 {
    return ctx.allocator.dupeSentinel(u8, s, 0);
}

pub fn connect(ctx: *NativeContext, obj: *PhpObject, driver: []const u8, rest: []const u8, args: []const Value) RuntimeError!NativeResult {
    const r = if (std.mem.eql(u8, driver, "mysql"))
        try pdo_mysql.connect(ctx, obj, rest, args)
    else
        try pdo_pgsql.connect(ctx, obj, rest, args);
    if (args.len >= 4 and args[3] == .array) {
        for (args[3].array.entries.items) |entry| {
            if (entry.key != .int) continue;
            if (entry.key.int == 3) try obj.set(ctx.allocator, "__errmode", entry.value);
            if (entry.key.int == 19) try obj.set(ctx.allocator, "__default_fetch_mode", entry.value);
        }
    }
    return r;
}

fn sqlArg(ctx: *NativeContext, args: []const Value, comptime method: []const u8) RuntimeError!?[]const u8 {
    if (args.len < 1 or args[0] != .string) {
        _ = try throwPdo(ctx, "PDO::" ++ method ++ "() expects a SQL string");
        return null;
    }
    return args[0].string.bytes();
}

pub fn exec(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    const sql = (try sqlArg(ctx, args, "exec")) orelse return NativeResult.scalar(.{ .bool = false });
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.exec(ctx, obj, sql),
        .pgsql => pdo_pgsql.exec(ctx, obj, sql),
    };
}

pub fn query(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    const sql = (try sqlArg(ctx, args, "query")) orelse return NativeResult.scalar(.{ .bool = false });
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.query(ctx, obj, sql),
        .pgsql => pdo_pgsql.query(ctx, obj, sql),
    };
}

pub fn prepare(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    const sql = (try sqlArg(ctx, args, "prepare")) orelse return NativeResult.scalar(.{ .bool = false });
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.prepare(ctx, obj, sql),
        .pgsql => pdo_pgsql.prepare(ctx, obj, sql),
    };
}

pub fn lastInsertId(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.lastInsertId(ctx, obj),
        .pgsql => pdo_pgsql.lastInsertId(ctx, obj),
    };
}

pub fn beginTransaction(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    const in_tx = obj.get("__in_transaction");
    if (in_tx == .bool and in_tx.bool) {
        try ctx.vm.setPendingException("PDOException", "There is already an active transaction");
        return error.RuntimeError;
    }
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.beginTransaction(ctx, obj),
        .pgsql => pdo_pgsql.beginTransaction(ctx, obj),
    };
}

pub fn commit(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.commit(ctx, obj),
        .pgsql => pdo_pgsql.commit(ctx, obj),
    };
}

pub fn rollBack(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.rollBack(ctx, obj),
        .pgsql => pdo_pgsql.rollBack(ctx, obj),
    };
}

pub fn errorInfo(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.errorInfo(ctx, obj),
        .pgsql => pdo_pgsql.errorInfo(ctx, obj),
    };
}

pub fn errorCode(obj: *PhpObject) NativeResult {
    const code = obj.get("__error_code");
    if (code == .string) return NativeResult.share(code);
    return NativeResult.literal("00000");
}

pub fn inTransaction(obj: *PhpObject) NativeResult {
    const t = obj.get("__in_transaction");
    return NativeResult.scalar(.{ .bool = t == .bool and t.bool });
}

pub fn setAttribute(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.scalar(.{ .bool = false });
    const attr = if (args[0] == .int) args[0].int else return NativeResult.scalar(.{ .bool = false });
    if (attr == 11 and args[1] == .int and (args[1].int < 0 or args[1].int > 2)) {
        try ctx.vm.setPendingException("ValueError", "PDO::setAttribute(): Argument #2 ($value) PDO::ATTR_ORACLE_NULLS must be one of the PDO::NULL_* constants");
        return error.RuntimeError;
    }
    if (attr == 19) {
        try obj.set(ctx.allocator, "__default_fetch_mode", args[1]);
    } else if (attr == 3) {
        try obj.set(ctx.allocator, "__errmode", args[1]);
    }
    var key_buf: [32]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "__attr_{d}", .{attr}) catch return NativeResult.scalar(.{ .bool = true });
    try obj.set(ctx.allocator, key, args[1]);
    return NativeResult.scalar(.{ .bool = true });
}

pub fn getAttribute(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.scalar(.null);
    const attr = args[0].int;
    if (attr == 19) {
        const mode = obj.get("__default_fetch_mode");
        if (mode == .int) return NativeResult.share(mode);
        return NativeResult.scalar(.{ .int = 4 });
    }
    if (attr == 3) {
        const m = obj.get("__errmode");
        if (m == .int) return NativeResult.share(m);
        return NativeResult.scalar(.{ .int = 2 });
    }
    if (attr == 16) return try NativeResult.copyString(ctx.allocator, if (driverOf(obj).? == .mysql) "mysql" else "pgsql");
    if (attr == 4 or attr == 5) return NativeResult.literal("0");
    var key_buf: [32]u8 = undefined;
    const key = std.fmt.bufPrint(&key_buf, "__attr_{d}", .{attr}) catch return NativeResult.scalar(.null);
    const stored = obj.get(key);
    if (stored != .null) return NativeResult.share(stored);
    return NativeResult.scalar(.null);
}

pub fn quote(ctx: *NativeContext, input: []const u8) RuntimeError!NativeResult {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(ctx.allocator);
    try out.append(ctx.allocator, '\'');
    for (input) |c| {
        if (c == '\'') try out.append(ctx.allocator, '\'');
        try out.append(ctx.allocator, c);
    }
    try out.append(ctx.allocator, '\'');
    return NativeResult.copyString(ctx.allocator, out.items);
}

// statements

pub fn stmtExecute(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.stmtExecute(ctx, obj, args),
        .pgsql => pdo_pgsql.stmtExecute(ctx, obj, args),
    };
}

pub fn stmtFetch(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.stmtFetch(ctx, obj, args),
        .pgsql => pdo_pgsql.stmtFetch(ctx, obj, args),
    };
}

pub fn stmtFetchAll(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.stmtFetchAll(ctx, obj, args),
        .pgsql => pdo_pgsql.stmtFetchAll(ctx, obj, args),
    };
}

pub fn stmtFetchColumn(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.stmtFetchColumn(ctx, obj, args),
        .pgsql => pdo_pgsql.stmtFetchColumn(ctx, obj, args),
    };
}

pub fn stmtFetchObject(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    const row = (try stmtFetch(ctx, obj, &.{.{ .int = 2 }})).value;
    if (row != .array) return NativeResult.scalar(.{ .bool = false });
    var class_name: []const u8 = "stdClass";
    if (args.len >= 1 and args[0] == .string) class_name = args[0].string.bytes();
    const out = try ctx.createObject(class_name);
    for (row.array.entries.items) |entry| {
        if (entry.key == .string) try out.set(ctx.allocator, try ctx.vm.propertyNameFromKey(entry.key), entry.value);
    }
    return NativeResult.borrowed(.{ .object = out });
}

pub fn stmtRowCount(obj: *PhpObject) NativeResult {
    const rc = obj.get("__row_count");
    if (rc == .int) return NativeResult.share(rc);
    return NativeResult.scalar(.{ .int = 0 });
}

pub fn stmtColumnCount(obj: *PhpObject) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.stmtColumnCount(obj),
        .pgsql => pdo_pgsql.stmtColumnCount(obj),
    };
}

pub fn stmtCloseCursor(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    return switch (driverOf(obj).?) {
        .mysql => pdo_mysql.stmtCloseCursor(ctx, obj),
        .pgsql => pdo_pgsql.stmtCloseCursor(ctx, obj),
    };
}

pub fn stmtSetFetchMode(ctx: *NativeContext, obj: *PhpObject, args: []const Value) RuntimeError!NativeResult {
    const mode: Value = if (args.len >= 1) args[0] else .{ .int = 4 };
    try obj.set(ctx.allocator, "__fetch_mode", mode);
    if (mode == .int and mode.int == 9 and args.len >= 2 and args[1] == .object) try obj.set(ctx.allocator, "__fetch_into", args[1]);
    if (mode == .int and mode.int == 8 and args.len >= 2 and args[1] == .string) {
        try obj.set(ctx.allocator, "__fetch_class", args[1]);
        if (args.len >= 3 and args[2] == .array) try obj.set(ctx.allocator, "__fetch_class_args", args[2]);
    }
    return NativeResult.scalar(.{ .bool = true });
}

pub fn stmtErrorInfo(ctx: *NativeContext, obj: *PhpObject) RuntimeError!NativeResult {
    const arr = try ctx.createArray();
    const code = obj.get("__error_code");
    try arr.append(ctx.allocator, if (code == .string) code else .{ .string = Value.String.borrowed("00000") });
    const driver_code = obj.get("__driver_error_code");
    try arr.append(ctx.allocator, if (driver_code == .int) driver_code else .null);
    const msg = obj.get("__error_message");
    try arr.append(ctx.allocator, if (msg == .string) msg else .null);
    return NativeResult.borrowed(.{ .array = arr });
}

// the next row for foreach, or null past the last
pub fn iterFetch(ctx: *NativeContext, obj: *PhpObject) RuntimeError!?Value {
    const row = (try stmtFetch(ctx, obj, &.{})).value;
    if (row == .array or row == .object) return row;
    return null;
}

pub fn cleanup(obj: *PhpObject) void {
    switch (obj.native.kind) {
        .pdo_mysql_stmt => pdo_mysql.cleanupStatement(obj),
        .pdo_pgsql_stmt => pdo_pgsql.cleanupStatement(obj),
        .pdo_mysql => pdo_mysql.cleanupConnection(obj),
        .pdo_pgsql => pdo_pgsql.cleanupConnection(obj),
        else => {},
    }
}
