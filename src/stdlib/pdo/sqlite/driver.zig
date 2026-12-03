// php's ext/pdo_sqlite/sqlite_driver.c: the sqlite database handle, its
// error mapping, user functions, aggregates, collations and the authorizer
const std = @import("std");
const c = @import("c.zig");
const pdo_driver = @import("../driver.zig");
const dbh_mod = @import("../dbh.zig");
const statement = @import("statement.zig");
const sql_parser = @import("sql_parser.zig");
const value_mod = @import("../../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const paths = @import("../../../paths.zig");
const bundle = @import("../../../bundle.zig");
const open_basedir = @import("../../open_basedir.zig");

const Dbh = pdo_driver.Dbh;
const Stmt = pdo_driver.Stmt;
const RuntimeError = pdo_driver.RuntimeError;

// pdo_sqlite's driver specific attributes
pub const ATTR_OPEN_FLAGS: i64 = 1000;
pub const ATTR_READONLY_STATEMENT: i64 = 1001;
pub const ATTR_EXTENDED_RESULT_CODES: i64 = 1002;
pub const ATTR_BUSY_STATEMENT: i64 = 1003;
pub const ATTR_EXPLAIN_STATEMENT: i64 = 1004;
pub const ATTR_TRANSACTION_MODE: i64 = 1005;

pub const TRANSACTION_MODE_DEFERRED: i64 = 0;
pub const TRANSACTION_MODE_IMMEDIATE: i64 = 1;
pub const TRANSACTION_MODE_EXCLUSIVE: i64 = 2;

// pdo_sqlite_error_info
pub const ErrorInfo = struct {
    errcode: c_int = 0,
    errmsg: ?[]u8 = null,
};

// struct pdo_sqlite_func: the callables hold references
pub const Func = struct {
    next: ?*Func = null,
    argc: c_int = -1,
    funcname: [:0]u8,
    func: Value = .undef,
    step: Value = .undef,
    fini: Value = .undef,
    vm: *VM,
};

// struct pdo_sqlite_collation
pub const Collation = struct {
    next: ?*Collation = null,
    name: [:0]u8,
    callback: Value = .undef,
    vm: *VM,
};

// pdo_sqlite_db_handle
pub const Handle = struct {
    db: ?*c.Db = null,
    einfo: ErrorInfo = .{},
    funcs: ?*Func = null,
    collations: ?*Collation = null,
    authorizer: Value = .undef,
    transaction_mode: i64 = 0,
    vm: *VM,
    dbh: *Dbh,
};

pub fn handleOf(dbh: *Dbh) *Handle {
    return @ptrCast(@alignCast(dbh.driver_data.?));
}

// _pdo_sqlite_error: the handle's or the statement's SQLSTATE from sqlite's
// error code; a driver whose methods aren't set yet (still connecting) throws
pub fn sqliteError(ctx: *NativeContext, dbh: *Dbh, stmt: ?*Stmt) RuntimeError!c_int {
    const H = handleOf(dbh);
    const pdo_err = if (stmt) |s| &s.error_code else &dbh.error_code;
    const einfo = &H.einfo;
    einfo.errcode = c.sqlite3_errcode(H.db.?);
    if (einfo.errcode != c.OK) {
        if (einfo.errmsg) |m| H.vm.allocator.free(m);
        einfo.errmsg = try H.vm.allocator.dupe(u8, std.mem.span(c.sqlite3_errmsg(H.db.?)));
    } else {
        pdo_err.* = pdo_driver.ERR_NONE;
        return 0;
    }
    const state: []const u8 = switch (einfo.errcode) {
        c.NOTFOUND => "42S02",
        c.INTERRUPT => "01002",
        c.NOLFS => "HYC00",
        c.TOOBIG => "22001",
        c.CONSTRAINT => "23000",
        else => "HY000",
    };
    pdo_driver.setError(pdo_err, state);
    if (dbh.methods == null) try dbh_mod.throwException(ctx, einfo.errcode, einfo.errmsg.?, pdo_err);
    return einfo.errcode;
}

fn fetchError(ctx: *NativeContext, dbh: *Dbh, _: ?*Stmt, info: *PhpArray) RuntimeError!void {
    const einfo = &handleOf(dbh).einfo;
    if (einfo.errcode != 0) {
        try info.append(ctx.allocator, .{ .int = einfo.errcode });
        try info.appendCopiedString(ctx.allocator, einfo.errmsg orelse "");
    }
}

fn releaseCallable(vm: *VM, v: *Value) void {
    if (v.* != .undef) vm.releaseValue(v.*);
    v.* = .undef;
}

// pdo_sqlite_cleanup_callbacks
fn cleanupCallbacks(H: *Handle) void {
    const vm = H.vm;
    releaseCallable(vm, &H.authorizer);
    while (H.funcs) |func| {
        H.funcs = func.next;
        // delete the function from the handle
        if (H.db) |db| _ = c.sqlite3_create_function(db, func.funcname.ptr, func.argc, c.UTF8, func, null, null, null);
        vm.allocator.free(func.funcname);
        releaseCallable(vm, &func.func);
        releaseCallable(vm, &func.step);
        releaseCallable(vm, &func.fini);
        vm.allocator.destroy(func);
    }
    while (H.collations) |coll| {
        H.collations = coll.next;
        if (H.db) |db| _ = c.sqlite3_create_collation(db, coll.name.ptr, c.UTF8, coll, null);
        vm.allocator.free(coll.name);
        releaseCallable(vm, &coll.callback);
        vm.allocator.destroy(coll);
    }
}

fn handleCloser(dbh: *Dbh) void {
    const raw = dbh.driver_data orelse return;
    const H: *Handle = @ptrCast(@alignCast(raw));
    cleanupCallbacks(H);
    if (H.db) |db| {
        _ = c.sqlite3_close_v2(db);
        H.db = null;
    }
    if (H.einfo.errmsg) |m| H.vm.allocator.free(m);
    H.vm.allocator.destroy(H);
    dbh.driver_data = null;
}

fn handlePreparer(ctx: *NativeContext, dbh: *Dbh, sql: []const u8, stmt: *Stmt, options: ?*PhpArray) RuntimeError!bool {
    const H = handleOf(dbh);
    const S = try H.vm.allocator.create(statement.SqliteStmt);
    S.* = .{ .H = H };
    stmt.driver_data = S;
    stmt.methods = &statement.methods;
    stmt.supports_placeholders = pdo_driver.PLACEHOLDER_POSITIONAL | pdo_driver.PLACEHOLDER_NAMED;

    var cursor: i64 = pdo_driver.CURSOR_FWDONLY;
    if (options) |opts| if (opts.contains(.{ .int = pdo_driver.ATTR_CURSOR })) {
        cursor = dbh_mod.zvalGetLong(opts.get(.{ .int = pdo_driver.ATTR_CURSOR }));
    };
    if (cursor != pdo_driver.CURSOR_FWDONLY) {
        H.einfo.errcode = c.ERROR;
        _ = try sqliteError(ctx, dbh, null);
        return false;
    }
    const len = std.math.cast(c_int, sql.len) orelse std.math.maxInt(c_int);
    const rc = c.sqlite3_prepare_v2(H.db.?, sql.ptr, len, &S.stmt, null);
    if (rc == c.OK) return true;
    _ = try sqliteError(ctx, dbh, null);
    return false;
}

fn dupeZ(vm: *VM, s: []const u8) RuntimeError![:0]u8 {
    return vm.allocator.dupeSentinel(u8, s, 0);
}

fn handleDoer(ctx: *NativeContext, dbh: *Dbh, sql: []const u8) RuntimeError!i64 {
    const H = handleOf(dbh);
    const z = try dupeZ(H.vm, sql);
    defer H.vm.allocator.free(z);
    if (c.sqlite3_exec(H.db.?, z.ptr, null, null, null) != c.OK) {
        _ = try sqliteError(ctx, dbh, null);
        return -1;
    }
    return c.sqlite3_changes(H.db.?);
}

fn lastInsertId(ctx: *NativeContext, dbh: *Dbh, _: ?[]const u8) RuntimeError!?[]u8 {
    return try std.fmt.allocPrint(ctx.allocator, "{d}", .{c.sqlite3_last_insert_rowid(handleOf(dbh).db.?)});
}

// sqlite_handle_quoter: doesn't handle binary strings
fn handleQuoter(ctx: *NativeContext, dbh: *Dbh, unquoted: []const u8, _: i64) RuntimeError!?[]u8 {
    if (unquoted.len > (std.math.maxInt(c_int) - 3) / 2) return null;
    if (std.mem.indexOfScalar(u8, unquoted, 0) != null) {
        if (dbh.error_mode == pdo_driver.ERRMODE_EXCEPTION) {
            try dbh_mod.throwError(ctx, "PDOException", "SQLite PDO::quote does not support null bytes", .{});
        } else if (dbh.error_mode == pdo_driver.ERRMODE_WARNING) {
            try dbh_mod.docref(ctx, VM.E_WARNING, "SQLite PDO::quote does not support null bytes", .{});
        }
        return null;
    }
    // sqlite3_snprintf's '%q': quotes doubled
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(ctx.allocator);
    try out.append(ctx.allocator, '\'');
    for (unquoted) |ch| {
        if (ch == '\'') try out.append(ctx.allocator, '\'');
        try out.append(ctx.allocator, ch);
    }
    try out.append(ctx.allocator, '\'');
    return try out.toOwnedSlice(ctx.allocator);
}

fn execSimple(ctx: *NativeContext, dbh: *Dbh, sql: [:0]const u8) RuntimeError!bool {
    if (c.sqlite3_exec(handleOf(dbh).db.?, sql.ptr, null, null, null) != c.OK) {
        _ = try sqliteError(ctx, dbh, null);
        return false;
    }
    return true;
}

fn handleBegin(ctx: *NativeContext, dbh: *Dbh) RuntimeError!bool {
    const begin: [:0]const u8 = switch (handleOf(dbh).transaction_mode) {
        TRANSACTION_MODE_DEFERRED => "BEGIN DEFERRED TRANSACTION",
        TRANSACTION_MODE_IMMEDIATE => "BEGIN IMMEDIATE TRANSACTION",
        TRANSACTION_MODE_EXCLUSIVE => "BEGIN EXCLUSIVE TRANSACTION",
        else => "BEGIN",
    };
    return execSimple(ctx, dbh, begin);
}

fn handleCommit(ctx: *NativeContext, dbh: *Dbh) RuntimeError!bool {
    return execSimple(ctx, dbh, "COMMIT");
}

fn handleRollback(ctx: *NativeContext, dbh: *Dbh) RuntimeError!bool {
    return execSimple(ctx, dbh, "ROLLBACK");
}

fn getAttribute(ctx: *NativeContext, dbh: *Dbh, attr: i64, out: *Value) RuntimeError!i32 {
    switch (attr) {
        pdo_driver.ATTR_CLIENT_VERSION, pdo_driver.ATTR_SERVER_VERSION => {
            out.* = .{ .string = try Value.String.create(ctx.vm.allocator, std.mem.span(c.sqlite3_libversion())) };
        },
        ATTR_TRANSACTION_MODE => out.* = .{ .int = handleOf(dbh).transaction_mode },
        else => return 0,
    }
    return 1;
}

// manual transactions are the only way autocommit is off in sqlite
fn inTransaction(dbh: *Dbh) bool {
    const H = handleOf(dbh);
    return H.db != null and c.sqlite3_get_autocommit(H.db.?) == 0;
}

fn setAttribute(ctx: *NativeContext, dbh: *Dbh, attr: i64, val: Value) RuntimeError!bool {
    const H = handleOf(dbh);
    switch (attr) {
        pdo_driver.ATTR_TIMEOUT => {
            const lval = (try dbh_mod.getLongParam(ctx, val)) orelse return false;
            _ = c.sqlite3_busy_timeout(H.db.?, @truncate(lval *% 1000));
            return true;
        },
        ATTR_EXTENDED_RESULT_CODES => {
            const lval = (try dbh_mod.getLongParam(ctx, val)) orelse return false;
            _ = c.sqlite3_extended_result_codes(H.db.?, @truncate(lval));
            return true;
        },
        ATTR_TRANSACTION_MODE => {
            const lval = (try dbh_mod.getLongParam(ctx, val)) orelse return false;
            switch (lval) {
                TRANSACTION_MODE_DEFERRED, TRANSACTION_MODE_IMMEDIATE, TRANSACTION_MODE_EXCLUSIVE => {
                    H.transaction_mode = lval;
                    return true;
                },
                else => return false,
            }
        },
        else => return false,
    }
}

// ==========================================
// user functions
// ==========================================

// aggregate_context: the accumulator, a reference the step callback may
// take, and the row number
const AggregateContext = struct {
    cell: ?*Value = null,
    row: i64 = 0,
};

fn valueToPhp(vm: *VM, v: ?*c.Value) RuntimeError!Value {
    return switch (c.sqlite3_value_type(v)) {
        c.INTEGER => .{ .int = c.sqlite3_value_int64(v) },
        c.FLOAT => .{ .float = c.sqlite3_value_double(v) },
        c.NULL => .null,
        else => blk: {
            const len: usize = @intCast(@max(c.sqlite3_value_bytes(v), 0));
            const ptr = c.sqlite3_value_text(v);
            break :blk .{ .string = try Value.String.create(vm.allocator, if (ptr) |p| p[0..len] else "") };
        },
    };
}

fn setResult(vm: *VM, context: ?*c.Context, retval: Value) bool {
    switch (retval) {
        .int => |i| c.sqlite3_result_int64(context, i),
        .null => c.sqlite3_result_null(context),
        .float => |f| c.sqlite3_result_double(context, f),
        else => {
            var ctx = vm.makeContext(null);
            const text = (dbh_mod.valueToString(&ctx, retval) catch null) orelse return false;
            defer ctx.allocator.free(text);
            c.sqlite3_result_text(context, text.ptr, @intCast(text.len), c.TRANSIENT());
        },
    }
    return true;
}

// do_callback
fn doCallback(vm: *VM, callable: Value, argc: c_int, argv: ?[*c]?*c.Value, context: ?*c.Context, is_agg: bool) void {
    var ctx = vm.makeContext(null);
    const extra: usize = if (is_agg) 2 else 0;
    const n: usize = @intCast(@max(argc, 0));
    const zargs = vm.allocator.alloc(Value, n + extra) catch return;
    defer vm.allocator.free(zargs);
    var agg: ?*AggregateContext = null;
    if (is_agg) {
        const slot: ?*AggregateContext = @ptrCast(@alignCast(c.sqlite3_aggregate_context(context, @sizeOf(AggregateContext))));
        agg = slot orelse return;
        if (agg.?.cell == null) {
            const cell = vm.newRefCell() catch return;
            vm.bindCell(cell);
            agg.?.cell = cell;
        }
        zargs[0] = agg.?.cell.?.*;
        agg.?.row += 1;
        zargs[1] = .{ .int = agg.?.row };
    }
    var built: usize = 0;
    defer for (zargs[extra .. extra + built]) |v| if (v == .string) v.string.release();
    if (argv) |av| for (0..n) |i| {
        zargs[extra + i] = valueToPhp(vm, av[i]) catch return;
        built += 1;
    };

    // a callback that threw leaves nothing to call until php sees it
    var retval: ?Value = null;
    if (vm.pending_exception == null) {
        const cells = [_]?*Value{if (agg) |g| g.cell else null};
        const r = if (is_agg)
            ctx.invokeCallableWithCells(callable, zargs, 1, &cells)
        else
            ctx.invokeCallable(callable, zargs);
        if (r) |v| {
            VM.retainValue(v);
            retval = v;
        } else |_| {}
    }
    defer if (retval) |v| vm.releaseValue(v);

    if (!is_agg or argv == null) {
        // a scalar function, or an aggregate's final: the result is sqlite's
        if (retval) |v| {
            if (!setResult(vm, context, v)) {}
        } else {
            c.sqlite3_result_error(context, "failed to invoke callback", 0);
        }
        if (agg) |g| if (g.cell) |cell| {
            g.cell = null;
            vm.releaseNativeCell(cell);
        };
    } else if (agg) |g| {
        // stepping: the return value is the accumulator
        if (retval) |v| vm.writeReference(g.cell.?, v) catch {};
    }
}

fn funcCallback(context: ?*c.Context, argc: c_int, argv: [*c]?*c.Value) callconv(.c) void {
    const func: *Func = @ptrCast(@alignCast(c.sqlite3_user_data(context)));
    doCallback(func.vm, func.func, argc, argv, context, false);
}

fn stepCallback(context: ?*c.Context, argc: c_int, argv: [*c]?*c.Value) callconv(.c) void {
    const func: *Func = @ptrCast(@alignCast(c.sqlite3_user_data(context)));
    doCallback(func.vm, func.step, argc, argv, context, true);
}

fn finalCallback(context: ?*c.Context) callconv(.c) void {
    const func: *Func = @ptrCast(@alignCast(c.sqlite3_user_data(context)));
    doCallback(func.vm, func.fini, 0, null, context, true);
}

// php_sqlite3_collation_callback
pub fn collationCallback(arg: ?*anyopaque, len1: c_int, str1: ?*const anyopaque, len2: c_int, str2: ?*const anyopaque) callconv(.c) c_int {
    const coll: *Collation = @ptrCast(@alignCast(arg));
    const vm = coll.vm;
    if (vm.pending_exception != null) return 0;
    const s1: []const u8 = if (str1) |p| @as([*]const u8, @ptrCast(p))[0..@intCast(@max(len1, 0))] else "";
    const s2: []const u8 = if (str2) |p| @as([*]const u8, @ptrCast(p))[0..@intCast(@max(len2, 0))] else "";
    const a = Value.String.create(vm.allocator, s1) catch return 0;
    defer a.release();
    const b = Value.String.create(vm.allocator, s2) catch return 0;
    defer b.release();
    var ctx = vm.makeContext(null);
    const r = ctx.invokeCallable(coll.callback, &.{ .{ .string = a }, .{ .string = b } }) catch return 0;
    if (r != .int) {
        dbh_mod.throwError(&ctx, "TypeError", "{s}(): Return value of the collation callback must be of type int, {s} returned", .{ dbh_mod.label(&ctx), r.valueName() }) catch {};
        return -1;
    }
    return if (r.int < 0) -1 else if (r.int > 0) 1 else 0;
}

// the native's object handle (PDO_CONSTRUCT_CHECK_WITH_CLEANUP)
fn constructedHandle(ctx: *NativeContext) RuntimeError!*Handle {
    const obj = @import("../../spl_iterator_classes.zig").thisObj(ctx) orelse return error.RuntimeError;
    const dbh = (try dbh_mod.constructCheck(ctx, obj)) orelse return error.RuntimeError;
    return handleOf(dbh);
}

fn callableArg(args: []const Value, i: usize) Value {
    return if (i < args.len) args[i] else .null;
}

// pdo_sqlite_create_function_internal
pub fn createFunctionInternal(ctx: *NativeContext, args: []const Value) RuntimeError!bool {
    const Args = @import("../../string_ports.zig").Args;
    const a = Args.init(ctx, dbh_mod.label(ctx), args);
    const func_name = try a.str(0, if (std.mem.endsWith(u8, dbh_mod.label(ctx), "::createFunction")) "function_name" else "name");
    const callback = callableArg(args, 1);
    const argc = try a.optLong(2, if (std.mem.endsWith(u8, dbh_mod.label(ctx), "::createFunction")) "num_args" else "numArgs", -1);
    const flags = try a.optLong(3, "flags", 0);
    const H = try constructedHandle(ctx);
    const vm = H.vm;
    const func = try vm.allocator.create(Func);
    func.* = .{ .funcname = try dupeZ(vm, func_name), .vm = vm };
    const rc = c.sqlite3_create_function(H.db.?, func.funcname.ptr, @truncate(argc), @as(c_int, @truncate(flags)) | c.UTF8, func, funcCallback, null, null);
    if (rc == c.OK) {
        VM.retainValue(callback);
        func.func = callback;
        func.argc = @truncate(argc);
        func.next = H.funcs;
        H.funcs = func;
        return true;
    }
    vm.allocator.free(func.funcname);
    vm.allocator.destroy(func);
    return false;
}

// pdo_sqlite_create_aggregate_internal
pub fn createAggregateInternal(ctx: *NativeContext, args: []const Value) RuntimeError!bool {
    const Args = @import("../../string_ports.zig").Args;
    const a = Args.init(ctx, dbh_mod.label(ctx), args);
    const func_name = try a.str(0, "name");
    const step = callableArg(args, 1);
    const fini = callableArg(args, 2);
    const argc = try a.optLong(3, "numArgs", -1);
    const H = try constructedHandle(ctx);
    const vm = H.vm;
    const func = try vm.allocator.create(Func);
    func.* = .{ .funcname = try dupeZ(vm, func_name), .vm = vm };
    const rc = c.sqlite3_create_function(H.db.?, func.funcname.ptr, @truncate(argc), c.UTF8, func, null, stepCallback, finalCallback);
    if (rc == c.OK) {
        VM.retainValue(step);
        VM.retainValue(fini);
        func.step = step;
        func.fini = fini;
        func.argc = @truncate(argc);
        func.next = H.funcs;
        H.funcs = func;
        return true;
    }
    vm.allocator.free(func.funcname);
    vm.allocator.destroy(func);
    return false;
}

// pdo_sqlite_create_collation_internal
pub fn createCollationInternal(ctx: *NativeContext, args: []const Value) RuntimeError!bool {
    const Args = @import("../../string_ports.zig").Args;
    const a = Args.init(ctx, dbh_mod.label(ctx), args);
    const name = try a.str(0, "name");
    const callback = callableArg(args, 1);
    const H = try constructedHandle(ctx);
    const vm = H.vm;
    const coll = try vm.allocator.create(Collation);
    coll.* = .{ .name = try dupeZ(vm, name), .vm = vm };
    const rc = c.sqlite3_create_collation(H.db.?, coll.name.ptr, c.UTF8, coll, collationCallback);
    if (rc == c.OK) {
        VM.retainValue(callback);
        coll.callback = callback;
        coll.next = H.collations;
        H.collations = coll;
        return true;
    }
    vm.allocator.free(coll.name);
    vm.allocator.destroy(coll);
    return false;
}

// ==========================================
// connecting
// ==========================================

pub const methods: pdo_driver.DbhMethods = .{
    .closer = handleCloser,
    .preparer = handlePreparer,
    .doer = handleDoer,
    .quoter = handleQuoter,
    .begin = handleBegin,
    .commit = handleCommit,
    .rollback = handleRollback,
    .set_attribute = setAttribute,
    .last_id = lastInsertId,
    .fetch_err = fetchError,
    .get_attribute = getAttribute,
    .in_transaction = inTransaction,
    .scanner = sql_parser.scanner,
};

// make_filename_safe: the file to open (the caller frees it), or null when
// open_basedir refuses it
fn makeFilenameSafe(vm: *VM, filename: []const u8) RuntimeError!?[:0]u8 {
    if (filename.len >= 5 and std.ascii.eqlIgnoreCase(filename[0..5], "file:")) {
        if (open_basedir.setting(vm) != null) return null;
        return try dupeZ(vm, filename);
    }
    if (filename.len > 0 and !std.mem.eql(u8, filename, ":memory:")) {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const fullpath = paths.expand(&buf, filename) orelse return null;
        const func = if (vm.native_call) |call| call.label else "PDO::__construct";
        if (!try open_basedir.allows(vm, func, fullpath)) return null;
        return try dupeZ(vm, fullpath);
    }
    return try dupeZ(vm, filename);
}

// authorizer
fn authorizer(arg: ?*anyopaque, access_type: c_int, arg1: [*c]const u8, arg2: [*c]const u8, arg3: [*c]const u8, arg4: [*c]const u8) callconv(.c) c_int {
    const H: *Handle = @ptrCast(@alignCast(arg));
    const vm = H.vm;
    if (open_basedir.setting(vm) != null and access_type == c.ATTACH) {
        // no file name (a bound parameter) is no safe one
        if (arg1 == null) return c.DENY;
        const safe = makeFilenameSafe(vm, std.mem.span(@as([*:0]const u8, @ptrCast(arg1)))) catch return c.DENY;
        if (safe) |s| vm.allocator.free(s) else return c.DENY;
    }
    // access is allowed when no callback is set
    if (H.authorizer == .undef) return c.OK;
    if (vm.pending_exception != null) return c.DENY;

    var argv: [5]Value = undefined;
    argv[0] = .{ .int = access_type };
    const raw = [_][*c]const u8{ arg1, arg2, arg3, arg4 };
    var made: usize = 0;
    defer for (argv[1 .. 1 + made]) |v| if (v == .string) v.string.release();
    for (raw, 1..) |p, i| {
        argv[i] = if (p != null) .{ .string = Value.String.create(vm.allocator, std.mem.span(@as([*:0]const u8, @ptrCast(p)))) catch return c.DENY } else .null;
        made += 1;
    }
    var ctx = vm.makeContext(null);
    const r = ctx.invokeCallable(H.authorizer, &argv) catch return c.DENY;
    if (r != .int) {
        dbh_mod.throwError(&ctx, "TypeError", "{s}(): Return value of the authorizer callback must be of type int, {s} returned", .{ dbh_mod.label(&ctx), r.valueName() }) catch {};
        return c.DENY;
    }
    const authreturn = r.int;
    if (authreturn != c.OK and authreturn != c.IGNORE and authreturn != c.DENY) {
        dbh_mod.throwError(&ctx, "ValueError", "{s}(): Return value of the authorizer callback must be one of Pdo\\Sqlite::OK, Pdo\\Sqlite::DENY, or Pdo\\Sqlite::IGNORE", .{dbh_mod.label(&ctx)}) catch {};
        return c.DENY;
    }
    return @intCast(authreturn);
}

pub fn setAuthorizerCallable(H: *Handle, callable: ?Value) void {
    releaseCallable(H.vm, &H.authorizer);
    if (callable) |cb| {
        VM.retainValue(cb);
        H.authorizer = cb;
    }
}

fn optionsLval(options: ?*PhpArray, attr: i64, default: i64) i64 {
    const arr = options orelse return default;
    if (!arr.contains(.{ .int = attr })) return default;
    return dbh_mod.zvalGetLong(arr.get(.{ .int = attr }));
}

// pdo_sqlite_handle_factory
fn handleFactory(ctx: *NativeContext, dbh: *Dbh, options: ?*PhpArray) RuntimeError!bool {
    const vm = ctx.vm;
    const H = try vm.allocator.create(Handle);
    H.* = .{ .vm = vm, .dbh = dbh };
    dbh.driver_data = H;
    // skip all but this one param event
    dbh.skip_param_evt = 0x7F ^ (@as(u8, 1) << @backingInt(pdo_driver.ParamEvent.exec_pre));
    var ok = false;
    defer dbh.methods = &methods;

    const filename = (try makeFilenameSafe(vm, dbh.data_source)) orelse {
        try dbh_mod.throwError(ctx, "PDOException", "open_basedir prohibits opening {s}", .{dbh.data_source});
        return false;
    };
    defer vm.allocator.free(filename);
    var flags = optionsLval(options, ATTR_OPEN_FLAGS, c.OPEN_READWRITE | c.OPEN_CREATE);
    if (open_basedir.setting(vm) == null) flags |= c.OPEN_URI;
    bundle.prepareWrite(filename, .edit);
    const rc = c.sqlite3_open_v2(filename.ptr, &H.db, @truncate(flags), null);
    if (rc != c.OK) {
        if (H.db != null) {
            _ = try sqliteError(ctx, dbh, null);
        } else {
            try dbh_mod.throwError(ctx, "PDOException", "SQLSTATE[HY000] [{d}] out of memory", .{rc});
        }
        return false;
    }
    _ = c.sqlite3_set_authorizer(H.db.?, authorizer, H);
    const timeout = optionsLval(options, pdo_driver.ATTR_TIMEOUT, 60);
    _ = c.sqlite3_busy_timeout(H.db.?, @truncate(timeout *% 1000));
    dbh.alloc_own_columns = true;
    dbh.max_escaped_char_length = 2;
    ok = true;
    return ok;
}

pub const pdo_sqlite_driver: pdo_driver.Driver = .{
    .name = "sqlite",
    .class = "Pdo\\Sqlite",
    .handle_factory = handleFactory,
};
