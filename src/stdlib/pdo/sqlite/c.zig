// the parts of sqlite3.h pdo_sqlite uses (the system libsqlite3)
pub const Db = opaque {};
pub const Stmt = opaque {};
pub const Context = opaque {};
pub const Value = opaque {};
pub const Blob = opaque {};

pub const OK: c_int = 0;
pub const ERROR: c_int = 1;
pub const INTERRUPT: c_int = 9;
pub const NOTFOUND: c_int = 12;
pub const TOOBIG: c_int = 18;
pub const CONSTRAINT: c_int = 19;
pub const MISUSE: c_int = 21;
pub const NOLFS: c_int = 22;
pub const ROW: c_int = 100;
pub const DONE: c_int = 101;

pub const INTEGER: c_int = 1;
pub const FLOAT: c_int = 2;
pub const TEXT: c_int = 3;
pub const BLOB: c_int = 4;
pub const NULL: c_int = 5;

pub const UTF8: c_int = 1;
pub const DETERMINISTIC: c_int = 0x800;

pub const OPEN_READONLY: c_int = 0x1;
pub const OPEN_READWRITE: c_int = 0x2;
pub const OPEN_CREATE: c_int = 0x4;
pub const OPEN_URI: c_int = 0x40;

pub const DENY: c_int = 1;
pub const IGNORE: c_int = 2;
pub const ATTACH: c_int = 24;

pub const DBCONFIG_ENABLE_LOAD_EXTENSION: c_int = 1005;

// SQLITE_TRANSIENT: sqlite copies the bytes before returning
pub inline fn TRANSIENT() ?*const anyopaque {
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, -1))));
}

pub const Destructor = ?*const anyopaque;
pub const ScalarFn = *const fn (?*Context, c_int, [*c]?*Value) callconv(.c) void;
pub const FinalFn = *const fn (?*Context) callconv(.c) void;
pub const CompareFn = *const fn (?*anyopaque, c_int, ?*const anyopaque, c_int, ?*const anyopaque) callconv(.c) c_int;
pub const AuthorizerFn = *const fn (?*anyopaque, c_int, [*c]const u8, [*c]const u8, [*c]const u8, [*c]const u8) callconv(.c) c_int;

pub extern "c" fn sqlite3_open_v2(filename: [*:0]const u8, ppDb: *?*Db, flags: c_int, zVfs: ?[*:0]const u8) c_int;
pub extern "c" fn sqlite3_close_v2(db: *Db) c_int;
pub extern "c" fn sqlite3_free(ptr: ?*anyopaque) void;
pub extern "c" fn sqlite3_exec(db: *Db, sql: [*:0]const u8, callback: ?*anyopaque, arg: ?*anyopaque, errmsg: ?*?[*:0]u8) c_int;
pub extern "c" fn sqlite3_prepare_v2(db: *Db, sql: [*]const u8, nByte: c_int, ppStmt: *?*Stmt, pzTail: ?*?[*]const u8) c_int;
pub extern "c" fn sqlite3_step(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_finalize(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_reset(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_column_count(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_data_count(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_column_name(stmt: *Stmt, n: c_int) ?[*:0]const u8;
pub extern "c" fn sqlite3_column_decltype(stmt: *Stmt, n: c_int) ?[*:0]const u8;
pub extern "c" fn sqlite3_column_table_name(stmt: *Stmt, n: c_int) ?[*:0]const u8;
pub extern "c" fn sqlite3_column_type(stmt: *Stmt, n: c_int) c_int;
pub extern "c" fn sqlite3_column_int64(stmt: *Stmt, n: c_int) i64;
pub extern "c" fn sqlite3_column_double(stmt: *Stmt, n: c_int) f64;
pub extern "c" fn sqlite3_column_text(stmt: *Stmt, n: c_int) ?[*]const u8;
pub extern "c" fn sqlite3_column_blob(stmt: *Stmt, n: c_int) ?[*]const u8;
pub extern "c" fn sqlite3_column_bytes(stmt: *Stmt, n: c_int) c_int;
pub extern "c" fn sqlite3_bind_null(stmt: *Stmt, n: c_int) c_int;
pub extern "c" fn sqlite3_bind_int64(stmt: *Stmt, n: c_int, val: i64) c_int;
pub extern "c" fn sqlite3_bind_text(stmt: *Stmt, n: c_int, val: [*]const u8, nBytes: c_int, destructor: Destructor) c_int;
pub extern "c" fn sqlite3_bind_blob(stmt: *Stmt, n: c_int, val: ?*const anyopaque, nBytes: c_int, destructor: Destructor) c_int;
pub extern "c" fn sqlite3_bind_parameter_index(stmt: *Stmt, name: [*:0]const u8) c_int;
pub extern "c" fn sqlite3_changes(db: *Db) c_int;
pub extern "c" fn sqlite3_last_insert_rowid(db: *Db) i64;
pub extern "c" fn sqlite3_errmsg(db: *Db) [*:0]const u8;
pub extern "c" fn sqlite3_errcode(db: *Db) c_int;
pub extern "c" fn sqlite3_extended_result_codes(db: *Db, onoff: c_int) c_int;
pub extern "c" fn sqlite3_busy_timeout(db: *Db, ms: c_int) c_int;
pub extern "c" fn sqlite3_get_autocommit(db: *Db) c_int;
pub extern "c" fn sqlite3_libversion() [*:0]const u8;
pub extern "c" fn sqlite3_libversion_number() c_int;
pub extern "c" fn sqlite3_stmt_readonly(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_stmt_busy(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_stmt_isexplain(stmt: *Stmt) c_int;
pub extern "c" fn sqlite3_stmt_explain(stmt: *Stmt, mode: c_int) c_int;
pub extern "c" fn sqlite3_set_authorizer(db: *Db, cb: ?AuthorizerFn, arg: ?*anyopaque) c_int;
pub extern "c" fn sqlite3_snprintf(n: c_int, buf: [*]u8, fmt: [*:0]const u8, ...) ?[*:0]u8;
pub extern "c" fn sqlite3_db_config(db: *Db, op: c_int, ...) c_int;
pub extern "c" fn sqlite3_load_extension(db: *Db, file: [*:0]const u8, proc: ?[*:0]const u8, errmsg: *?[*:0]u8) c_int;

pub extern "c" fn sqlite3_create_function(db: *Db, name: [*:0]const u8, nArg: c_int, eTextRep: c_int, pApp: ?*anyopaque, xFunc: ?ScalarFn, xStep: ?ScalarFn, xFinal: ?FinalFn) c_int;
pub extern "c" fn sqlite3_create_collation(db: *Db, name: [*:0]const u8, eTextRep: c_int, pArg: ?*anyopaque, xCompare: ?CompareFn) c_int;
pub extern "c" fn sqlite3_aggregate_context(ctx: ?*Context, size: c_int) ?*anyopaque;
pub extern "c" fn sqlite3_user_data(ctx: ?*Context) ?*anyopaque;
pub extern "c" fn sqlite3_value_type(v: ?*Value) c_int;
pub extern "c" fn sqlite3_value_int64(v: ?*Value) i64;
pub extern "c" fn sqlite3_value_double(v: ?*Value) f64;
pub extern "c" fn sqlite3_value_text(v: ?*Value) ?[*]const u8;
pub extern "c" fn sqlite3_value_bytes(v: ?*Value) c_int;
pub extern "c" fn sqlite3_result_null(ctx: ?*Context) void;
pub extern "c" fn sqlite3_result_int64(ctx: ?*Context, v: i64) void;
pub extern "c" fn sqlite3_result_double(ctx: ?*Context, v: f64) void;
pub extern "c" fn sqlite3_result_text(ctx: ?*Context, v: [*]const u8, n: c_int, destructor: Destructor) void;
pub extern "c" fn sqlite3_result_error(ctx: ?*Context, msg: [*]const u8, n: c_int) void;

pub extern "c" fn sqlite3_blob_open(db: *Db, dbname: [*:0]const u8, table: [*:0]const u8, column: [*:0]const u8, row: i64, flags: c_int, blob: *?*Blob) c_int;
pub extern "c" fn sqlite3_blob_close(blob: *Blob) c_int;
pub extern "c" fn sqlite3_blob_bytes(blob: *Blob) c_int;
pub extern "c" fn sqlite3_blob_read(blob: *Blob, buf: [*]u8, n: c_int, offset: c_int) c_int;
pub extern "c" fn sqlite3_blob_write(blob: *Blob, buf: [*]const u8, n: c_int, offset: c_int) c_int;
