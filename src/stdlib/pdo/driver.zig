// php's ext/pdo/php_pdo_driver.h: the database and statement handles the core
// keeps for each PDO and PDOStatement object, and the method tables a driver
// fills in. a handle hangs off its object's native pointer (kinds pdo_dbh and
// pdo_stmt); the php values a handle holds are retained here and released
// when the handle goes
const std = @import("std");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;

pub const RuntimeError = error{ RuntimeError, OutOfMemory };

// enum pdo_param_type
pub const PARAM_NULL: i64 = 0;
pub const PARAM_INT: i64 = 1;
pub const PARAM_STR: i64 = 2;
pub const PARAM_LOB: i64 = 3;
pub const PARAM_STMT: i64 = 4;
pub const PARAM_BOOL: i64 = 5;
pub const PARAM_INPUT_OUTPUT: i64 = 0x80000000;
pub const PARAM_STR_NATL: i64 = 0x40000000;
pub const PARAM_STR_CHAR: i64 = 0x20000000;
pub const PARAM_FLAGS: i64 = 0xFFFF0000;

// PDO_PARAM_TYPE: php keeps the type in an int, so only its low 32 bits count
pub fn paramType(x: i64) i64 {
    const low: u32 = @truncate(@as(u64, @bitCast(x)));
    return @as(i64, low & ~@as(u32, 0xFFFF0000));
}

// enum pdo_fetch_type
pub const FETCH_USE_DEFAULT: i64 = 0;
pub const FETCH_LAZY: i64 = 1;
pub const FETCH_ASSOC: i64 = 2;
pub const FETCH_NUM: i64 = 3;
pub const FETCH_BOTH: i64 = 4;
pub const FETCH_OBJ: i64 = 5;
pub const FETCH_BOUND: i64 = 6;
pub const FETCH_COLUMN: i64 = 7;
pub const FETCH_CLASS: i64 = 8;
pub const FETCH_INTO: i64 = 9;
pub const FETCH_FUNC: i64 = 10;
pub const FETCH_NAMED: i64 = 11;
pub const FETCH_KEY_PAIR: i64 = 12;

pub const FETCH_FLAGS: i64 = 0xFFFFFFF0;
pub const FETCH_GROUP: i64 = 1 << 5;
pub const FETCH_UNIQUE: i64 = 1 << 6;
pub const FETCH_CLASSTYPE: i64 = 1 << 7;
pub const FETCH_PROPS_LATE: i64 = 1 << 8;
pub const FETCH_SERIALIZE: i64 = 1 << 9;
pub const FIRST_INVALID_FLAG: i64 = 1 << 10;

// enum pdo_fetch_orientation
pub const FETCH_ORI_NEXT: i64 = 0;

// enum pdo_attribute_type
pub const ATTR_AUTOCOMMIT: i64 = 0;
pub const ATTR_PREFETCH: i64 = 1;
pub const ATTR_TIMEOUT: i64 = 2;
pub const ATTR_ERRMODE: i64 = 3;
pub const ATTR_SERVER_VERSION: i64 = 4;
pub const ATTR_CLIENT_VERSION: i64 = 5;
pub const ATTR_SERVER_INFO: i64 = 6;
pub const ATTR_CONNECTION_STATUS: i64 = 7;
pub const ATTR_CASE: i64 = 8;
pub const ATTR_CURSOR_NAME: i64 = 9;
pub const ATTR_CURSOR: i64 = 10;
pub const ATTR_ORACLE_NULLS: i64 = 11;
pub const ATTR_PERSISTENT: i64 = 12;
pub const ATTR_STATEMENT_CLASS: i64 = 13;
pub const ATTR_FETCH_TABLE_NAMES: i64 = 14;
pub const ATTR_FETCH_CATALOG_NAMES: i64 = 15;
pub const ATTR_DRIVER_NAME: i64 = 16;
pub const ATTR_STRINGIFY_FETCHES: i64 = 17;
pub const ATTR_MAX_COLUMN_LEN: i64 = 18;
pub const ATTR_DEFAULT_FETCH_MODE: i64 = 19;
pub const ATTR_EMULATE_PREPARES: i64 = 20;
pub const ATTR_DEFAULT_STR_PARAM: i64 = 21;
pub const ATTR_DRIVER_SPECIFIC: i64 = 1000;

pub const CURSOR_FWDONLY: i64 = 0;
pub const CURSOR_SCROLL: i64 = 1;

pub const ERRMODE_SILENT: u8 = 0;
pub const ERRMODE_WARNING: u8 = 1;
pub const ERRMODE_EXCEPTION: u8 = 2;

pub const CASE_NATURAL: u8 = 0;
pub const CASE_UPPER: u8 = 1;
pub const CASE_LOWER: u8 = 2;

pub const NULL_NATURAL: u8 = 0;
pub const NULL_EMPTY_STRING: u8 = 1;
pub const NULL_TO_STRING: u8 = 2;

// enum pdo_param_event
pub const ParamEvent = enum(u3) { alloc, free, exec_pre, exec_post, fetch_pre, fetch_post, normalize };

// enum pdo_placeholder_support
pub const PLACEHOLDER_NONE: u2 = 0;
pub const PLACEHOLDER_NAMED: u2 = 1;
pub const PLACEHOLDER_POSITIONAL: u2 = 2;

// pdo_error_type: a SQLSTATE, NUL-terminated
pub const ErrorType = [6]u8;
pub const ERR_NONE: ErrorType = "00000\x00".*;

pub fn errorText(code: *const ErrorType) []const u8 {
    return std.mem.sliceTo(code, 0);
}

pub fn setError(code: *ErrorType, state: []const u8) void {
    code.* = @splat(0);
    const n = @min(state.len, 5);
    @memcpy(code[0..n], state[0..n]);
}

pub fn isErrNone(code: *const ErrorType) bool {
    return std.mem.eql(u8, errorText(code), "00000");
}

// pdo_driver_t
pub const Driver = struct {
    name: []const u8,
    // the class connect() makes for it (php_pdo_register_driver_specific_ce)
    class: ?[]const u8,
    // db_handle_factory: false when the connection failed
    handle_factory: *const fn (ctx: *NativeContext, dbh: *Dbh, options: ?*PhpArray) RuntimeError!bool,
};

// struct pdo_dbh_methods
pub const DbhMethods = struct {
    closer: *const fn (dbh: *Dbh) void,
    preparer: *const fn (ctx: *NativeContext, dbh: *Dbh, sql: []const u8, stmt: *Stmt, options: ?*PhpArray) RuntimeError!bool,
    // the affected row count, or -1
    doer: *const fn (ctx: *NativeContext, dbh: *Dbh, sql: []const u8) RuntimeError!i64,
    // the quoted text (the caller frees it), or null
    quoter: ?*const fn (ctx: *NativeContext, dbh: *Dbh, unquoted: []const u8, param_type: i64) RuntimeError!?[]u8,
    begin: ?*const fn (ctx: *NativeContext, dbh: *Dbh) RuntimeError!bool,
    commit: ?*const fn (ctx: *NativeContext, dbh: *Dbh) RuntimeError!bool,
    rollback: ?*const fn (ctx: *NativeContext, dbh: *Dbh) RuntimeError!bool,
    set_attribute: ?*const fn (ctx: *NativeContext, dbh: *Dbh, attr: i64, value: Value) RuntimeError!bool,
    // the id text (the caller frees it), or null
    last_id: ?*const fn (ctx: *NativeContext, dbh: *Dbh, name: ?[]const u8) RuntimeError!?[]u8,
    // appends the driver's code and message to info
    fetch_err: ?*const fn (ctx: *NativeContext, dbh: *Dbh, stmt: ?*Stmt, info: *PhpArray) RuntimeError!void,
    // -1 error, 0 unknown attribute, 1 answered in out
    get_attribute: ?*const fn (ctx: *NativeContext, dbh: *Dbh, attr: i64, out: *Value) RuntimeError!i32,
    in_transaction: ?*const fn (dbh: *Dbh) bool,
    scanner: ?*const fn (s: *Scanner) Token,
};

// struct pdo_stmt_methods
pub const StmtMethods = struct {
    dtor: *const fn (stmt: *Stmt) void,
    executer: *const fn (ctx: *NativeContext, stmt: *Stmt) RuntimeError!bool,
    fetcher: *const fn (ctx: *NativeContext, stmt: *Stmt, ori: i64, offset: i64) RuntimeError!bool,
    describer: *const fn (ctx: *NativeContext, stmt: *Stmt, colno: usize) RuntimeError!bool,
    // the column's value in out (null when it fails)
    get_col: *const fn (ctx: *NativeContext, stmt: *Stmt, colno: usize, out: *Value) RuntimeError!bool,
    param_hook: ?*const fn (ctx: *NativeContext, stmt: *Stmt, param: *BoundParam, event: ParamEvent) RuntimeError!bool,
    set_attribute: ?*const fn (ctx: *NativeContext, stmt: *Stmt, attr: i64, value: Value) RuntimeError!bool,
    get_attribute: ?*const fn (ctx: *NativeContext, stmt: *Stmt, attr: i64, out: *Value) RuntimeError!i32,
    // adds the driver's items to meta; false when it fails
    get_column_meta: ?*const fn (ctx: *NativeContext, stmt: *Stmt, colno: i64, meta: *PhpArray) RuntimeError!bool,
    next_rowset: ?*const fn (ctx: *NativeContext, stmt: *Stmt) RuntimeError!bool,
    cursor_closer: ?*const fn (ctx: *NativeContext, stmt: *Stmt) RuntimeError!bool,
};

// struct _pdo_dbh_t
pub const Dbh = struct {
    vm: *VM,
    methods: ?*const DbhMethods = null,
    driver_data: ?*anyopaque = null,
    username: ?[]u8 = null,
    password: ?[]u8 = null,
    is_persistent: bool = false,
    auto_commit: bool = false,
    is_closed: bool = false,
    alloc_own_columns: bool = false,
    in_txn: bool = false,
    stringify: bool = false,
    skip_param_evt: u8 = 0,
    error_mode: u8 = ERRMODE_EXCEPTION,
    oracle_nulls: u8 = NULL_NATURAL,
    native_case: u8 = CASE_NATURAL,
    desired_case: u8 = CASE_NATURAL,
    max_escaped_char_length: u8 = 0,
    data_source: []u8 = &.{},
    error_code: ErrorType = @splat(0),
    default_fetch_type: i64 = FETCH_USE_DEFAULT,
    persistent_id: ?[]u8 = null,
    refcount: u32 = 1,
    driver: ?*const Driver = null,
    // the statement class, by its declared name, and its constructor
    // arguments (an array, or undef)
    def_stmt_ce: []const u8 = "PDOStatement",
    def_stmt_ctor_args: Value = .undef,
    // the statement a failed PDO::query() left, whose error the handle
    // reports; the object holds a reference
    query_stmt: ?*Stmt = null,
    query_stmt_obj: ?*PhpObject = null,
};

// struct pdo_column_data
pub const Column = struct {
    name: []u8 = &.{},
    maxlen: i64 = 0,
    precision: u64 = 0,
};

// struct pdo_bound_param_data. a parameter bound by reference (bindParam,
// bindColumn) keeps the reference's cell, which the statement holds a binder
// on; parameter is its value otherwise
pub const BoundParam = struct {
    parameter: Value = .undef,
    cell: ?*Value = null,
    driver_params: Value = .undef,
    paramno: i64 = 0,
    name: ?[]u8 = null,
    max_value_len: i64 = 0,
    driver_data: ?*anyopaque = null,
    param_type: i64 = PARAM_STR,
    is_param: bool = false,

    // Z_REFVAL or the value itself
    pub fn value(self: *const BoundParam) Value {
        if (self.cell) |c| return c.*;
        return self.parameter;
    }
};

// a bound parameter table's key: the name, or the position
pub const ParamKey = union(enum) {
    int: i64,
    name: []const u8,

    pub fn eql(a: ParamKey, b: ParamKey) bool {
        return switch (a) {
            .int => |i| b == .int and b.int == i,
            .name => |n| b == .name and std.mem.eql(u8, n, b.name),
        };
    }
};

// php's HashTable of pdo_bound_param_data, in insertion order
pub const ParamTable = struct {
    items: std.ArrayListUnmanaged(Entry) = .empty,

    pub const Entry = struct { key: ParamKey, param: *BoundParam };

    pub fn find(self: *ParamTable, key: ParamKey) ?*BoundParam {
        for (self.items.items) |e| if (e.key.eql(key)) return e.param;
        return null;
    }

    pub fn count(self: *const ParamTable) usize {
        return self.items.items.len;
    }
};

// the fetch mode's arguments (php's union stmt->fetch, as separate fields)
pub const FetchArgs = struct {
    column: i64 = 0,
    // the class by its declared name, or null; its constructor arguments
    cls_ce: ?[]const u8 = null,
    cls_ctor_args: ?*PhpArray = null,
    // a callable resolved for FETCH_FUNC
    func: Value = .undef,
    into: ?*PhpObject = null,
};

// struct _pdo_stmt_t
pub const Stmt = struct {
    vm: *VM,
    methods: ?*const StmtMethods = null,
    driver_data: ?*anyopaque = null,
    error_code: ErrorType = @splat(0),
    executed: bool = false,
    in_fetch: bool = false,
    supports_placeholders: u2 = PLACEHOLDER_NONE,
    in_param_event: bool = false,
    execute_incomplete: bool = false,
    bound_params: ?*ParamTable = null,
    // positions to names when named parameters were rewritten (pdo_parse_params)
    bound_param_map: ?*ParamMap = null,
    bound_columns: ?*ParamTable = null,
    columns: ?[]Column = null,
    column_count: i32 = 0,
    default_fetch_type: i64 = FETCH_USE_DEFAULT,
    fetch: FetchArgs = .{},
    // the PDORow FETCH_LAZY hands out; it holds a reference on this
    // statement's object, the statement none on it
    lazy_object_ref: ?*PhpObject = null,
    dbh: ?*Dbh = null,
    // keeps the dbh alive while the statement lives
    database_object_handle: ?*PhpObject = null,
    row_count: i64 = 0,
    query_string: ?Value.String = null,
    active_query_string: ?Value.String = null,
    named_rewrite_template: ?[]const u8 = null,
    // the statement's own object
    object: ?*PhpObject = null,
};

// stmt->bound_param_map: positions and names to the names they rewrite to
pub const ParamMap = struct {
    by_index: std.AutoArrayHashMapUnmanaged(i64, []u8) = .empty,
    by_name: std.StringArrayHashMapUnmanaged([]u8) = .empty,

    pub fn deinit(self: *ParamMap, a: std.mem.Allocator) void {
        for (self.by_index.values()) |v| a.free(v);
        self.by_index.deinit(a);
        for (self.by_name.keys(), self.by_name.values()) |k, v| {
            a.free(k);
            a.free(v);
        }
        self.by_name.deinit(a);
    }
};

// pdo_scanner_t
pub const Scanner = struct {
    // the query, which ends at its length (php's NUL past it)
    text: []const u8,
    cur: usize = 0,
    tok: usize = 0,
};

pub const Token = enum { eoi, text, bind, bind_pos, escaped_question, custom_quote };

// the handle behind a PDO object, or null when it was never constructed
pub fn dbhOf(obj: *PhpObject) ?*Dbh {
    return obj.native.get(Dbh, .pdo_dbh);
}

pub fn stmtOf(obj: *PhpObject) ?*Stmt {
    return obj.native.get(Stmt, .pdo_stmt);
}
