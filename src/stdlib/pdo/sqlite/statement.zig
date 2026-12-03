// php's ext/pdo_sqlite/sqlite_statement.c: executing, stepping and reading a
// prepared sqlite statement for the pdo core
const std = @import("std");
const c = @import("c.zig");
const pdo_driver = @import("../driver.zig");
const dbh_mod = @import("../dbh.zig");
const stmt_mod = @import("../stmt.zig");
const sqlite_driver = @import("driver.zig");
const value_mod = @import("../../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const streams = @import("../../streams.zig");

const Stmt = pdo_driver.Stmt;
const BoundParam = pdo_driver.BoundParam;
const RuntimeError = pdo_driver.RuntimeError;

// pdo_sqlite_stmt
pub const SqliteStmt = struct {
    H: *sqlite_driver.Handle,
    stmt: ?*c.Stmt = null,
    pre_fetched: bool = false,
    done: bool = false,
};

fn S(stmt: *Stmt) *SqliteStmt {
    return @ptrCast(@alignCast(stmt.driver_data.?));
}

fn stmtError(ctx: *NativeContext, stmt: *Stmt) RuntimeError!void {
    _ = try sqlite_driver.sqliteError(ctx, stmt.dbh.?, stmt);
}

fn dtor(stmt: *Stmt) void {
    const raw = stmt.driver_data orelse return;
    const s: *SqliteStmt = @ptrCast(@alignCast(raw));
    if (s.stmt) |st| _ = c.sqlite3_finalize(st);
    s.stmt = null;
    stmt.vm.allocator.destroy(s);
    stmt.driver_data = null;
}

fn execute(ctx: *NativeContext, stmt: *Stmt) RuntimeError!bool {
    const s = S(stmt);
    if (stmt.executed and !s.done) _ = c.sqlite3_reset(s.stmt.?);
    s.done = false;
    const rc = c.sqlite3_step(s.stmt.?);
    switch (rc) {
        c.ROW => {
            s.pre_fetched = true;
            stmt_mod.setColumnCount(stmt, c.sqlite3_data_count(s.stmt.?));
            return true;
        },
        c.DONE => {
            stmt_mod.setColumnCount(stmt, c.sqlite3_column_count(s.stmt.?));
            stmt.row_count = c.sqlite3_changes(s.H.db.?);
            _ = c.sqlite3_reset(s.stmt.?);
            s.done = true;
            return true;
        },
        else => {
            _ = c.sqlite3_reset(s.stmt.?);
            try stmtError(ctx, stmt);
            return false;
        },
    }
}

// the parameter's value, converted in place the way php's convert_to_*
// changes the zval a bound parameter holds
fn replaceParam(ctx: *NativeContext, param: *BoundParam, v: Value) RuntimeError!void {
    if (param.cell) |cell| {
        try ctx.vm.writeReference(cell, v);
    } else {
        vm_mod.VM.retainValue(v);
        ctx.vm.releaseValue(param.parameter);
        param.parameter = v;
    }
}

fn paramHook(ctx: *NativeContext, stmt: *Stmt, param: *BoundParam, event: pdo_driver.ParamEvent) RuntimeError!bool {
    const s = S(stmt);
    if (event != .exec_pre) return true;
    if (stmt.executed and !s.done) {
        _ = c.sqlite3_reset(s.stmt.?);
        s.done = true;
    }
    if (!param.is_param) return true;
    if (param.paramno == -1) {
        const name = try ctx.allocator.dupeSentinel(u8, param.name.?, 0);
        defer ctx.allocator.free(name);
        param.paramno = c.sqlite3_bind_parameter_index(s.stmt.?, name.ptr) - 1;
    }
    const idx: c_int = @truncate(param.paramno + 1);
    switch (pdo_driver.paramType(param.param_type)) {
        pdo_driver.PARAM_STMT => return false,
        pdo_driver.PARAM_NULL => {
            if (c.sqlite3_bind_null(s.stmt.?, idx) == c.OK) return true;
            try stmtError(ctx, stmt);
            return false;
        },
        pdo_driver.PARAM_INT, pdo_driver.PARAM_BOOL => {
            const parameter = param.value();
            if (parameter == .null) {
                if (c.sqlite3_bind_null(s.stmt.?, idx) == c.OK) return true;
            } else {
                const n = Value.toInt(parameter);
                if (parameter != .int) try replaceParam(ctx, param, .{ .int = n });
                if (c.sqlite3_bind_int64(s.stmt.?, idx, n) == c.OK) return true;
            }
            try stmtError(ctx, stmt);
            return false;
        },
        pdo_driver.PARAM_LOB => {
            var parameter = param.value();
            if (parameter == .resource) {
                if (streams.get(parameter.resource) != null) {
                    const bytes = try streams.copyToMem(ctx, parameter.resource, null);
                    defer if (bytes) |b| ctx.allocator.free(b);
                    const str = try Value.String.create(ctx.vm.allocator, bytes orelse "");
                    defer str.release();
                    try replaceParam(ctx, param, .{ .string = str });
                    parameter = param.value();
                } else {
                    try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY105", "Expected a stream resource");
                    return false;
                }
            } else if (parameter == .null) {
                if (c.sqlite3_bind_null(s.stmt.?, idx) == c.OK) return true;
                try stmtError(ctx, stmt);
                return false;
            } else if (parameter != .string) {
                const text = (try dbh_mod.valueToString(ctx, parameter)) orelse return false;
                defer ctx.allocator.free(text);
                const str = try Value.String.create(ctx.vm.allocator, text);
                defer str.release();
                try replaceParam(ctx, param, .{ .string = str });
                parameter = param.value();
            }
            const bytes = parameter.string.bytes();
            if (c.sqlite3_bind_blob(s.stmt.?, idx, bytes.ptr, @intCast(bytes.len), c.TRANSIENT()) == c.OK) return true;
            return false;
        },
        else => {
            var parameter = param.value();
            if (parameter == .null) {
                if (c.sqlite3_bind_null(s.stmt.?, idx) == c.OK) return true;
            } else {
                if (parameter != .string) {
                    const text = (try dbh_mod.valueToString(ctx, parameter)) orelse return false;
                    defer ctx.allocator.free(text);
                    const str = try Value.String.create(ctx.vm.allocator, text);
                    defer str.release();
                    try replaceParam(ctx, param, .{ .string = str });
                    parameter = param.value();
                }
                const bytes = parameter.string.bytes();
                if (c.sqlite3_bind_text(s.stmt.?, idx, bytes.ptr, @intCast(bytes.len), c.TRANSIENT()) == c.OK) return true;
            }
            try stmtError(ctx, stmt);
            return false;
        },
    }
}

fn fetch(ctx: *NativeContext, stmt: *Stmt, _: i64, _: i64) RuntimeError!bool {
    const s = S(stmt);
    const st = s.stmt orelse return false;
    if (s.pre_fetched) {
        s.pre_fetched = false;
        return true;
    }
    if (s.done) return false;
    const rc = c.sqlite3_step(st);
    switch (rc) {
        c.ROW => return true,
        c.DONE => {
            s.done = true;
            _ = c.sqlite3_reset(st);
            return false;
        },
        else => {
            if (rc == c.ERROR) _ = c.sqlite3_reset(st);
            try stmtError(ctx, stmt);
            return false;
        },
    }
}

fn describe(ctx: *NativeContext, stmt: *Stmt, colno: usize) RuntimeError!bool {
    const s = S(stmt);
    if (colno >= @as(usize, @intCast(@max(c.sqlite3_column_count(s.stmt.?), 0)))) {
        // error invalid column
        try stmtError(ctx, stmt);
        return false;
    }
    const name = c.sqlite3_column_name(s.stmt.?, @intCast(colno));
    stmt.columns.?[colno] = .{
        .name = try stmt.vm.allocator.dupe(u8, if (name) |n| std.mem.span(n) else ""),
        .maxlen = -1,
        .precision = 0,
    };
    return true;
}

fn getCol(ctx: *NativeContext, stmt: *Stmt, colno: usize, out: *Value) RuntimeError!bool {
    const s = S(stmt);
    const st = s.stmt orelse return false;
    const col: c_int = @intCast(colno);
    if (col >= c.sqlite3_data_count(st)) {
        // error invalid column
        try stmtError(ctx, stmt);
        return false;
    }
    const a = stmt.vm.allocator;
    switch (c.sqlite3_column_type(st, col)) {
        c.NULL => out.* = .null,
        c.INTEGER => out.* = .{ .int = c.sqlite3_column_int64(st, col) },
        c.FLOAT => out.* = .{ .float = c.sqlite3_column_double(st, col) },
        c.BLOB => {
            const ptr = c.sqlite3_column_blob(st, col);
            const len: usize = @intCast(@max(c.sqlite3_column_bytes(st, col), 0));
            out.* = .{ .string = try Value.String.create(a, if (ptr) |p| p[0..len] else "") };
        },
        else => {
            const ptr = c.sqlite3_column_text(st, col) orelse {
                try stmtError(ctx, stmt);
                return false;
            };
            const len: usize = @intCast(@max(c.sqlite3_column_bytes(st, col), 0));
            out.* = .{ .string = try Value.String.create(a, ptr[0..len]) };
        },
    }
    return true;
}

fn setStr(ctx: *NativeContext, arr: *PhpArray, key: []const u8, val: []const u8) RuntimeError!void {
    const k = try Value.String.create(ctx.vm.allocator, key);
    defer k.release();
    try arr.setCopiedString(ctx.allocator, .{ .string = k }, val);
}

fn setInt(ctx: *NativeContext, arr: *PhpArray, key: []const u8, val: i64) RuntimeError!void {
    const k = try Value.String.create(ctx.vm.allocator, key);
    defer k.release();
    try arr.set(ctx.allocator, .{ .string = k }, .{ .int = val });
}

fn colMeta(ctx: *NativeContext, stmt: *Stmt, colno: i64, meta: *PhpArray) RuntimeError!bool {
    const s = S(stmt);
    const st = s.stmt orelse return false;
    if (!stmt.executed) return false;
    if (colno >= c.sqlite3_column_count(st)) {
        // error invalid column
        try stmtError(ctx, stmt);
        return false;
    }
    const col: c_int = @intCast(colno);
    const flags = try ctx.createArray();
    switch (c.sqlite3_column_type(st, col)) {
        c.NULL => {
            try setStr(ctx, meta, "native_type", "null");
            try setInt(ctx, meta, "pdo_type", pdo_driver.PARAM_NULL);
        },
        c.FLOAT => {
            try setStr(ctx, meta, "native_type", "double");
            try setInt(ctx, meta, "pdo_type", pdo_driver.PARAM_STR);
        },
        c.BLOB, c.TEXT => |t| {
            if (t == c.BLOB) try flags.appendCopiedString(ctx.allocator, "blob");
            try setStr(ctx, meta, "native_type", "string");
            try setInt(ctx, meta, "pdo_type", pdo_driver.PARAM_STR);
        },
        c.INTEGER => {
            try setStr(ctx, meta, "native_type", "integer");
            try setInt(ctx, meta, "pdo_type", pdo_driver.PARAM_INT);
        },
        else => {},
    }
    if (c.sqlite3_column_decltype(st, col)) |decl| try setStr(ctx, meta, "sqlite:decl_type", std.mem.span(decl));
    if (c.sqlite3_column_table_name(st, col)) |table| try setStr(ctx, meta, "table", std.mem.span(table));
    const k = try Value.String.create(ctx.vm.allocator, "flags");
    defer k.release();
    try meta.set(ctx.allocator, .{ .string = k }, .{ .array = flags });
    return true;
}

fn cursorCloser(_: *NativeContext, stmt: *Stmt) RuntimeError!bool {
    _ = c.sqlite3_reset(S(stmt).stmt.?);
    return true;
}

fn getAttribute(_: *NativeContext, stmt: *Stmt, attr: i64, out: *Value) RuntimeError!i32 {
    const st = S(stmt).stmt.?;
    switch (attr) {
        sqlite_driver.ATTR_READONLY_STATEMENT => out.* = .{ .bool = c.sqlite3_stmt_readonly(st) != 0 },
        sqlite_driver.ATTR_BUSY_STATEMENT => out.* = .{ .bool = c.sqlite3_stmt_busy(st) != 0 },
        sqlite_driver.ATTR_EXPLAIN_STATEMENT => out.* = .{ .int = c.sqlite3_stmt_isexplain(st) },
        else => return 0,
    }
    return 1;
}

fn setAttribute(ctx: *NativeContext, stmt: *Stmt, attr: i64, val: Value) RuntimeError!bool {
    switch (attr) {
        sqlite_driver.ATTR_EXPLAIN_STATEMENT => {
            if (val != .int) {
                try dbh_mod.throwError(ctx, "TypeError", "explain mode must be of type int, {s} given", .{val.valueName()});
                return false;
            }
            if (val.int < 0 or val.int > 2) {
                try dbh_mod.throwError(ctx, "ValueError", "explain mode must be one of the Pdo\\Sqlite::EXPLAIN_MODE_* constants", .{});
                return false;
            }
            return c.sqlite3_stmt_explain(S(stmt).stmt.?, @intCast(val.int)) == c.OK;
        },
        else => return false,
    }
}

pub const methods: pdo_driver.StmtMethods = .{
    .dtor = dtor,
    .executer = execute,
    .fetcher = fetch,
    .describer = describe,
    .get_col = getCol,
    .param_hook = paramHook,
    .set_attribute = setAttribute,
    .get_attribute = getAttribute,
    .get_column_meta = colMeta,
    .next_rowset = null,
    .cursor_closer = cursorCloser,
};
