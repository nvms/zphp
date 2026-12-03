// php's ext/pdo/pdo.c: the PDO extension's classes, its driver registry and
// pdo_drivers(). the core lives in dbh.zig (pdo_dbh.c), stmt.zig
// (pdo_stmt.c), sql_parser.zig and sqlstate.zig; sqlite/ is pdo_sqlite.
// the mysql and pgsql drivers still run their own code (legacy.zig)
const std = @import("std");
const build_role = @import("build_role");
const driver = @import("driver.zig");
const dbh_mod = @import("dbh.zig");
const stmt_mod = @import("stmt.zig");
const legacy = @import("legacy.zig");
const sqlite_driver = @import("sqlite/driver.zig");
const pdo_sqlite = @import("sqlite/pdo_sqlite.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;

const Allocator = std.mem.Allocator;
const RuntimeError = driver.RuntimeError;

// what pdo_mysql.zig and pdo_pgsql.zig call
pub const throwPdo = legacy.throwPdo;
pub const dupeZ = legacy.dupeZ;

fn legacyFactory(_: *NativeContext, _: *driver.Dbh, _: ?*PhpArray) RuntimeError!bool {
    return false;
}

const mysql_driver: driver.Driver = .{ .name = "mysql", .class = "Pdo\\Mysql", .handle_factory = legacyFactory };
const pgsql_driver: driver.Driver = .{ .name = "pgsql", .class = "Pdo\\Pgsql", .handle_factory = legacyFactory };

// pdo_driver_hash, in the order the drivers registered
pub const drivers = [_]*const driver.Driver{ &sqlite_driver.pdo_sqlite_driver, &mysql_driver, &pgsql_driver };

// pdo_find_driver
pub fn findDriver(name: []const u8) ?*const driver.Driver {
    for (drivers) |d| if (std.mem.eql(u8, d.name, name)) return d;
    return null;
}

pub fn driverNames(ctx: *NativeContext) RuntimeError!*PhpArray {
    const arr = try ctx.createArray();
    for (drivers) |d| try arr.appendCopiedString(ctx.allocator, d.name);
    return arr;
}

fn pdoDrivers(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.borrowed(.{ .array = try driverNames(ctx) });
}

// php_pdo_parse_data_source: the value each named option takes in a
// "name=value;name=value" DSN, ";;" standing for a literal ';'. returns how
// many it matched; values are allocated and the caller frees them
pub const DataSrcParser = struct {
    optname: []const u8,
    optval: ?[]u8 = null,
};

pub fn parseDataSource(a: Allocator, data_source: []const u8, parsed: []DataSrcParser) !usize {
    var i: usize = 0;
    var optstart: usize = 0;
    var n_matches: usize = 0;
    while (i < data_source.len) {
        // looking for NAME=
        if (data_source[i] == 0) break;
        if (data_source[i] != '=') {
            i += 1;
            continue;
        }
        i += 1;
        const valstart = i;
        // now VALUE; or just VALUE<NUL>
        var semi: ?usize = null;
        var n_semicolons: usize = 0;
        while (i < data_source.len) {
            if (data_source[i] == 0) {
                semi = i;
                i += 1;
                break;
            }
            if (data_source[i] == ';') {
                if (i + 1 >= data_source.len or data_source[i + 1] != ';') {
                    semi = i;
                    i += 1;
                    break;
                }
                n_semicolons += 1;
                i += 2;
                continue;
            }
            i += 1;
        }
        const end = semi orelse i;
        const name = data_source[optstart .. valstart - 1];
        for (parsed) |*p| {
            if (!std.mem.eql(u8, p.optname, name)) continue;
            if (p.optval) |old| a.free(old);
            var val: std.ArrayListUnmanaged(u8) = .empty;
            var j = valstart;
            while (j < end) {
                try val.append(a, data_source[j]);
                j += if (data_source[j] == ';') 2 else 1;
            }
            p.optval = try val.toOwnedSlice(a);
            n_matches += 1;
            break;
        }
        while (i < data_source.len and std.ascii.isWhitespace(data_source[i])) i += 1;
        optstart = i;
    }
    return n_matches;
}

// ==========================================
// the PDO class
// ==========================================

fn dbhCleanup(obj: *PhpObject) bool {
    if (legacy.owns(obj)) {
        legacy.cleanup(obj);
        return true;
    }
    const dbh = driver.dbhOf(obj) orelse return obj.native.kind == .none;
    obj.native = .{};
    var ctx = dbh.vm.makeContext(null);
    dbh_mod.freeStorage(&ctx, dbh);
    return true;
}

// the objects a script never let go of, when the vm goes: statements before
// the handles they use
pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled) continue;
        switch (obj.native.kind) {
            .pdo_row => obj.native = .{},
            .pdo_stmt => if (driver.stmtOf(obj)) |stmt| {
                obj.native = .{};
                stmt.lazy_object_ref = null;
                stmt_mod.freeStatement(stmt, null);
            },
            .pdo_mysql_stmt, .pdo_pgsql_stmt => legacy.cleanup(obj),
            else => {},
        }
    }
    for (objects.items) |obj| {
        if (obj.pooled) continue;
        switch (obj.native.kind) {
            .pdo_dbh => if (driver.dbhOf(obj)) |dbh| {
                obj.native = .{};
                dbh_mod.free(dbh);
            },
            .pdo_mysql, .pdo_pgsql => legacy.cleanup(obj),
            else => {},
        }
    }
}

const Const = struct { []const u8, i64 };

// PDO's own constants (pdo_dbh.stub.php), in its order
const pdo_constants = [_]Const{
    .{ "PARAM_NULL", 0 },              .{ "PARAM_BOOL", 5 },                .{ "PARAM_INT", 1 },                   .{ "PARAM_STR", 2 },
    .{ "PARAM_LOB", 3 },               .{ "PARAM_STMT", 4 },                .{ "PARAM_INPUT_OUTPUT", 2147483648 }, .{ "PARAM_STR_NATL", 1073741824 },
    .{ "PARAM_STR_CHAR", 536870912 },  .{ "PARAM_EVT_ALLOC", 0 },           .{ "PARAM_EVT_FREE", 1 },              .{ "PARAM_EVT_EXEC_PRE", 2 },
    .{ "PARAM_EVT_EXEC_POST", 3 },     .{ "PARAM_EVT_FETCH_PRE", 4 },       .{ "PARAM_EVT_FETCH_POST", 5 },        .{ "PARAM_EVT_NORMALIZE", 6 },
    .{ "FETCH_DEFAULT", 0 },           .{ "FETCH_LAZY", 1 },                .{ "FETCH_ASSOC", 2 },                 .{ "FETCH_NUM", 3 },
    .{ "FETCH_BOTH", 4 },              .{ "FETCH_OBJ", 5 },                 .{ "FETCH_BOUND", 6 },                 .{ "FETCH_COLUMN", 7 },
    .{ "FETCH_CLASS", 8 },             .{ "FETCH_INTO", 9 },                .{ "FETCH_FUNC", 10 },                 .{ "FETCH_GROUP", 32 },
    .{ "FETCH_UNIQUE", 64 },           .{ "FETCH_KEY_PAIR", 12 },           .{ "FETCH_CLASSTYPE", 128 },           .{ "FETCH_SERIALIZE", 512 },
    .{ "FETCH_PROPS_LATE", 256 },      .{ "FETCH_NAMED", 11 },              .{ "ATTR_AUTOCOMMIT", 0 },             .{ "ATTR_PREFETCH", 1 },
    .{ "ATTR_TIMEOUT", 2 },            .{ "ATTR_ERRMODE", 3 },              .{ "ATTR_SERVER_VERSION", 4 },         .{ "ATTR_CLIENT_VERSION", 5 },
    .{ "ATTR_SERVER_INFO", 6 },        .{ "ATTR_CONNECTION_STATUS", 7 },    .{ "ATTR_CASE", 8 },                   .{ "ATTR_CURSOR_NAME", 9 },
    .{ "ATTR_CURSOR", 10 },            .{ "ATTR_ORACLE_NULLS", 11 },        .{ "ATTR_PERSISTENT", 12 },            .{ "ATTR_STATEMENT_CLASS", 13 },
    .{ "ATTR_FETCH_TABLE_NAMES", 14 }, .{ "ATTR_FETCH_CATALOG_NAMES", 15 }, .{ "ATTR_DRIVER_NAME", 16 },           .{ "ATTR_STRINGIFY_FETCHES", 17 },
    .{ "ATTR_MAX_COLUMN_LEN", 18 },    .{ "ATTR_EMULATE_PREPARES", 20 },    .{ "ATTR_DEFAULT_FETCH_MODE", 19 },    .{ "ATTR_DEFAULT_STR_PARAM", 21 },
    .{ "ERRMODE_SILENT", 0 },          .{ "ERRMODE_WARNING", 1 },           .{ "ERRMODE_EXCEPTION", 2 },           .{ "CASE_NATURAL", 0 },
    .{ "CASE_LOWER", 2 },              .{ "CASE_UPPER", 1 },                .{ "NULL_NATURAL", 0 },                .{ "NULL_EMPTY_STRING", 1 },
    .{ "NULL_TO_STRING", 2 },
};

const pdo_constants_tail = [_]Const{
    .{ "FETCH_ORI_NEXT", 0 }, .{ "FETCH_ORI_PRIOR", 1 }, .{ "FETCH_ORI_FIRST", 2 }, .{ "FETCH_ORI_LAST", 3 },
    .{ "FETCH_ORI_ABS", 4 },  .{ "FETCH_ORI_REL", 5 },   .{ "CURSOR_FWDONLY", 0 },  .{ "CURSOR_SCROLL", 1 },
};

// the driver modules' deprecated aliases on PDO, in module order
// (deprecations_generated.zig's hand-merged entries say what replaces them)
const driver_aliases = [_]Const{
    .{ "SQLITE_DETERMINISTIC", 2048 },              .{ "SQLITE_ATTR_OPEN_FLAGS", 1000 },            .{ "SQLITE_OPEN_READONLY", 1 },
    .{ "SQLITE_OPEN_READWRITE", 2 },                .{ "SQLITE_OPEN_CREATE", 4 },                   .{ "SQLITE_ATTR_READONLY_STATEMENT", 1001 },
    .{ "SQLITE_ATTR_EXTENDED_RESULT_CODES", 1002 }, .{ "MYSQL_ATTR_USE_BUFFERED_QUERY", 1000 },     .{ "MYSQL_ATTR_LOCAL_INFILE", 1001 },
    .{ "MYSQL_ATTR_INIT_COMMAND", 1002 },           .{ "MYSQL_ATTR_COMPRESS", 1003 },               .{ "MYSQL_ATTR_DIRECT_QUERY", 20 },
    .{ "MYSQL_ATTR_FOUND_ROWS", 1004 },             .{ "MYSQL_ATTR_IGNORE_SPACE", 1005 },           .{ "MYSQL_ATTR_SSL_KEY", 1006 },
    .{ "MYSQL_ATTR_SSL_CERT", 1007 },               .{ "MYSQL_ATTR_SSL_CA", 1008 },                 .{ "MYSQL_ATTR_SSL_CAPATH", 1009 },
    .{ "MYSQL_ATTR_SSL_CIPHER", 1010 },             .{ "MYSQL_ATTR_SERVER_PUBLIC_KEY", 1011 },      .{ "MYSQL_ATTR_MULTI_STATEMENTS", 1012 },
    .{ "MYSQL_ATTR_SSL_VERIFY_SERVER_CERT", 1013 }, .{ "MYSQL_ATTR_LOCAL_INFILE_DIRECTORY", 1014 }, .{ "PGSQL_ATTR_DISABLE_PREPARES", 1000 },
    .{ "PGSQL_TRANSACTION_IDLE", 0 },               .{ "PGSQL_TRANSACTION_ACTIVE", 1 },             .{ "PGSQL_TRANSACTION_INTRANS", 2 },
    .{ "PGSQL_TRANSACTION_INERROR", 3 },            .{ "PGSQL_TRANSACTION_UNKNOWN", 4 },
};

fn putConstants(a: Allocator, def: *ClassDef, list: []const Const) !void {
    for (list) |entry| {
        try def.constants.put(a, entry[0], .{ .int = entry[1] });
        try def.constant_order.append(a, entry[0]);
    }
}

pub fn register(vm: *VM, a: Allocator) !void {
    var pdo_def = ClassDef{ .name = "PDO", .native_cleanup = dbhCleanup, .uncloneable = true };
    const methods = .{
        .{ "__construct", dbh_mod.construct },                   .{ "connect", dbh_mod.connect },
        .{ "beginTransaction", dbh_mod.beginTransaction },       .{ "commit", dbh_mod.commit },
        .{ "errorCode", dbh_mod.errorCode },                     .{ "errorInfo", dbh_mod.errorInfo },
        .{ "exec", dbh_mod.exec },                               .{ "getAttribute", dbh_mod.getAttribute },
        .{ "getAvailableDrivers", dbh_mod.getAvailableDrivers }, .{ "inTransaction", dbh_mod.inTransaction },
        .{ "lastInsertId", dbh_mod.lastInsertId },               .{ "prepare", dbh_mod.prepare },
        .{ "query", dbh_mod.query },                             .{ "quote", dbh_mod.quote },
        .{ "rollBack", dbh_mod.rollBack },                       .{ "setAttribute", dbh_mod.setAttribute },
    };
    inline for (methods) |m| {
        const static = comptime std.mem.eql(u8, m[0], "connect") or std.mem.eql(u8, m[0], "getAvailableDrivers");
        try pdo_def.methods.put(a, m[0], .{ .name = m[0], .arity = 0, .is_static = static });
        try vm.native_fns.put(a, "PDO::" ++ m[0], m[1]);
    }
    // a sqlite handle's driver methods (PDO_SQLite_Ext), which php's
    // get_method finds on the handle rather than the class
    const driver_methods = .{
        .{ "sqliteCreateFunction", pdo_sqlite.sqliteCreateFunction },
        .{ "sqliteCreateAggregate", pdo_sqlite.sqliteCreateAggregate },
        .{ "sqliteCreateCollation", pdo_sqlite.sqliteCreateCollation },
    };
    inline for (driver_methods) |m| {
        try pdo_def.methods.put(a, m[0], .{ .name = m[0], .arity = 0, .hidden = true });
        try vm.native_fns.put(a, "PDO::" ++ m[0], m[1]);
    }
    try putConstants(a, &pdo_def, &pdo_constants);
    try pdo_def.constants.put(a, "ERR_NONE", .{ .string = Value.String.borrowed("00000") });
    try pdo_def.constant_order.append(a, "ERR_NONE");
    try putConstants(a, &pdo_def, &pdo_constants_tail);
    try putConstants(a, &pdo_def, &driver_aliases);
    try vm.classes.put(a, "PDO", pdo_def);

    try stmt_mod.register(vm, a);

    // the driver subclasses (php_pdo_register_driver_specific_ce)
    var sqlite_def = ClassDef{ .name = "Pdo\\Sqlite", .parent = "PDO" };
    try putConstants(a, &sqlite_def, &.{
        .{ "DETERMINISTIC", 2048 },                .{ "OPEN_READONLY", 1 },             .{ "OPEN_READWRITE", 2 },
        .{ "OPEN_CREATE", 4 },                     .{ "ATTR_OPEN_FLAGS", 1000 },        .{ "ATTR_READONLY_STATEMENT", 1001 },
        .{ "ATTR_EXTENDED_RESULT_CODES", 1002 },   .{ "ATTR_BUSY_STATEMENT", 1003 },    .{ "ATTR_EXPLAIN_STATEMENT", 1004 },
        .{ "ATTR_TRANSACTION_MODE", 1005 },        .{ "TRANSACTION_MODE_DEFERRED", 0 }, .{ "TRANSACTION_MODE_IMMEDIATE", 1 },
        .{ "TRANSACTION_MODE_EXCLUSIVE", 2 },      .{ "EXPLAIN_MODE_PREPARED", 0 },     .{ "EXPLAIN_MODE_EXPLAIN", 1 },
        .{ "EXPLAIN_MODE_EXPLAIN_QUERY_PLAN", 2 }, .{ "OK", 0 },                        .{ "DENY", 1 },
        .{ "IGNORE", 2 },
    });
    const sqlite_methods = .{
        .{ "createAggregate", pdo_sqlite.createAggregate }, .{ "createCollation", pdo_sqlite.createCollation },
        .{ "createFunction", pdo_sqlite.createFunction },   .{ "openBlob", @import("sqlite/blob.zig").openBlob },
        .{ "setAuthorizer", pdo_sqlite.setAuthorizer },
    } ++ if (build_role.sqlite_load_extension) .{.{ "loadExtension", pdo_sqlite.loadExtension }} else .{};
    inline for (sqlite_methods) |m| {
        try sqlite_def.methods.put(a, m[0], .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, "Pdo\\Sqlite::" ++ m[0], m[1]);
    }
    try vm.classes.put(a, "Pdo\\Sqlite", sqlite_def);

    var mysql_def = ClassDef{ .name = "Pdo\\Mysql", .parent = "PDO" };
    try putConstants(a, &mysql_def, &.{
        .{ "ATTR_USE_BUFFERED_QUERY", 1000 },     .{ "ATTR_LOCAL_INFILE", 1001 },     .{ "ATTR_INIT_COMMAND", 1002 },
        .{ "ATTR_COMPRESS", 1003 },               .{ "ATTR_DIRECT_QUERY", 20 },       .{ "ATTR_FOUND_ROWS", 1004 },
        .{ "ATTR_IGNORE_SPACE", 1005 },           .{ "ATTR_SSL_KEY", 1006 },          .{ "ATTR_SSL_CERT", 1007 },
        .{ "ATTR_SSL_CA", 1008 },                 .{ "ATTR_SSL_CAPATH", 1009 },       .{ "ATTR_SSL_CIPHER", 1010 },
        .{ "ATTR_SERVER_PUBLIC_KEY", 1011 },      .{ "ATTR_MULTI_STATEMENTS", 1012 }, .{ "ATTR_SSL_VERIFY_SERVER_CERT", 1013 },
        .{ "ATTR_LOCAL_INFILE_DIRECTORY", 1014 },
    });
    try vm.classes.put(a, "Pdo\\Mysql", mysql_def);

    var pgsql_def = ClassDef{ .name = "Pdo\\Pgsql", .parent = "PDO" };
    try putConstants(a, &pgsql_def, &.{
        .{ "ATTR_DISABLE_PREPARES", 1000 }, .{ "ATTR_RESULT_MEMORY_SIZE", 1001 }, .{ "TRANSACTION_IDLE", 0 },
        .{ "TRANSACTION_ACTIVE", 1 },       .{ "TRANSACTION_INTRANS", 2 },        .{ "TRANSACTION_INERROR", 3 },
        .{ "TRANSACTION_UNKNOWN", 4 },
    });
    try vm.classes.put(a, "Pdo\\Pgsql", pgsql_def);

    try vm.native_fns.put(a, "pdo_drivers", pdoDrivers);
}

// dbh_method_get: a constructed handle answers its driver's methods
pub fn driverMethodExists(obj: *PhpObject, name: []const u8) bool {
    const dbh = driver.dbhOf(obj) orelse return false;
    if (dbh.driver != &sqlite_driver.pdo_sqlite_driver) return false;
    for ([_][]const u8{ "sqliteCreateFunction", "sqliteCreateAggregate", "sqliteCreateCollation" }) |m| {
        if (std.ascii.eqlIgnoreCase(m, name)) return true;
    }
    return false;
}

// the statement's own foreach iterator (pdo_stmt_iter_get), unless a
// subclass has a getIterator() of its own
pub const iterBegin = stmt_mod.iterBegin;
pub const iterValid = stmt_mod.iterValid;
pub const iterCurrent = stmt_mod.iterCurrent;
pub const iterKey = stmt_mod.iterKey;
pub const iterNext = stmt_mod.iterNext;
