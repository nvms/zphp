// php's ext/pdo/pdo_dbh.c: the PDO class, its error reporting (pdo_handle_error,
// pdo_raise_impl_error) and the construction every driver goes through
const std = @import("std");
const driver = @import("driver.zig");
const sqlstate = @import("sqlstate.zig");
const stmt_mod = @import("stmt.zig");
const pdo = @import("pdo.zig");
const legacy = @import("legacy.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const sic = @import("../spl_iterator_classes.zig");
const Args = @import("../string_ports.zig").Args;
const native_params = @import("../native_params.zig");

const Dbh = driver.Dbh;
const Stmt = driver.Stmt;
const RuntimeError = driver.RuntimeError;

// ==========================================
// php api pieces the port leans on
// ==========================================

// the running native's name as php's messages give it ("PDO::query")
pub fn label(ctx: *NativeContext) []const u8 {
    if (ctx.vm.native_call) |call| if (call.label.len > 0) return call.label;
    return "PDO";
}

// php_error_docref: the message after the running function's name
pub fn docref(ctx: *NativeContext, level: i64, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    const full = try std.fmt.allocPrint(ctx.allocator, "{s}(): {s}", .{ label(ctx), msg });
    defer ctx.allocator.free(full);
    try ctx.vm.raiseError(level, full);
}

pub fn pending(ctx: *NativeContext) bool {
    return ctx.vm.pending_exception != null;
}

pub fn throwError(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    // zend_throw_exception_internal: an exception already thrown becomes
    // the new one's previous
    const old = ctx.vm.takePending();
    try ctx.vm.setPendingException(class, msg);
    if (old) |o| {
        defer ctx.vm.stackRelease(o);
        if (o == .object) if (ctx.vm.pending_exception) |new| if (new == .object) {
            _ = try ctx.vm.chainPrevious(new.object, o.object);
        };
    }
}

// the name php's arginfo gives a parameter of the running function
fn paramName(ctx: *NativeContext, arg_num: u32) []const u8 {
    if (native_params.get(label(ctx))) |sig| if (arg_num >= 1 and arg_num <= sig.params.len) return sig.params[arg_num - 1].name;
    return "";
}

// zend_argument_error_variadic: "f(): Argument #n ($name) msg", or without
// the name for a variadic position
pub fn argumentError(ctx: *NativeContext, class: []const u8, arg_num: u32, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    var variadic = false;
    if (native_params.get(label(ctx))) |sig| {
        if (sig.params.len > 0 and arg_num >= sig.params.len and sig.params[sig.params.len - 1].variadic) variadic = true;
        if (arg_num > sig.params.len and !variadic) variadic = true;
    }
    const name = paramName(ctx, arg_num);
    if (variadic or name.len == 0)
        try throwError(ctx, class, "{s}(): Argument #{d} {s}", .{ label(ctx), arg_num, msg })
    else
        try throwError(ctx, class, "{s}(): Argument #{d} (${s}) {s}", .{ label(ctx), arg_num, name, msg });
}

pub fn argumentValueError(ctx: *NativeContext, arg_num: u32, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    return argumentError(ctx, "ValueError", arg_num, fmt, args);
}

pub fn argumentTypeError(ctx: *NativeContext, arg_num: u32, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    return argumentError(ctx, "TypeError", arg_num, fmt, args);
}

// zend_argument_count_error
pub fn argumentCountError(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    return throwError(ctx, "ArgumentCountError", fmt, args);
}

// zend_zval_value_name
pub fn valueName(v: Value) []const u8 {
    return v.valueName();
}

// zval_try_get_string: the text (the caller frees it), or null with the
// conversion's exception pending
pub fn valueToString(ctx: *NativeContext, v: Value) RuntimeError!?[]u8 {
    const s = try sic.toPhpString(ctx, v);
    if (s != .string) return null;
    defer s.string.release();
    if (pending(ctx)) return null;
    return try ctx.allocator.dupe(u8, s.string.bytes());
}

// is_numeric_str_function == IS_LONG
pub fn numericLong(s: []const u8) ?i64 {
    if (!Value.isNumericString(s)) return null;
    const trimmed = std.mem.trim(u8, s, " \t\n\r\x0b\x0c");
    return std.fmt.parseInt(i64, trimmed, 10) catch null;
}

// zval_get_long
pub fn zvalGetLong(v: Value) i64 {
    return Value.toInt(v);
}

// zend_lookup_class: the class's declared name, autoloading it, or null
pub fn lookupClass(ctx: *NativeContext, name: []const u8) RuntimeError!?[]const u8 {
    const bare = if (name.len > 0 and name[0] == '\\') name[1..] else name;
    if (ctx.vm.classes.getKey(bare)) |k| return k;
    if (ctx.vm.interfaces.contains(bare) or ctx.vm.traits.contains(bare)) return null;
    try ctx.vm.tryAutoload(bare);
    if (pending(ctx)) return null;
    return ctx.vm.classes.getKey(bare);
}

// ce->constructor: the class has one, and whether it is public
pub const Ctor = struct { public: bool };

pub fn constructorOf(vm: *VM, class: []const u8) ?Ctor {
    if (!vm.hasMethod(class, "__construct")) return null;
    const vis = vm.findMethodVisibility(class, "__construct");
    return .{ .public = vis.visibility == .public };
}

// object_init_ex: its refusals, then the object with its defaults
pub fn objectInitEx(ctx: *NativeContext, class: []const u8) RuntimeError!?*PhpObject {
    if (ctx.vm.classes.get(class)) |cd| {
        if (cd.is_enum) {
            try throwError(ctx, "Error", "Cannot instantiate enum {s}", .{class});
            return null;
        }
        if (cd.is_abstract) {
            try throwError(ctx, "Error", "Cannot instantiate abstract class {s}", .{class});
            return null;
        }
    }
    const obj = try ctx.createObject(class);
    if (pending(ctx)) return null;
    return obj;
}

// drops an object nothing else holds yet
pub fn discardObject(vm: *VM, obj: *PhpObject) void {
    VM.retainValue(.{ .object = obj });
    vm.releaseValue(.{ .object = obj });
}

// zend_call_known_function on a constructor with named_params: ctor_args'
// integer keys are positional, string keys name parameters. false when it
// threw
pub fn callConstructor(ctx: *NativeContext, obj: *PhpObject, ctor_args: ?*PhpArray) RuntimeError!bool {
    const callables = @import("../../runtime/callables.zig");
    const registered = try ctx.vm.resolveMethod(obj.class_name, "__construct");
    const callee: callables.Callee = .{ .method = .{ .object = obj, .name = "__construct", .registered = registered } };
    const outer = ctx.vm.native_caller;
    ctx.vm.native_caller = .{ .name = ctx.call_name, .frames = ctx.vm.frame_count };
    defer ctx.vm.native_caller = outer;
    if (ctor_args) |arr| {
        var named = false;
        for (arr.entries.items) |e| if (e.key == .string) {
            named = true;
        };
        if (named) {
            const r = callables.invokeArgArrayFrom(ctx.vm, callee, arr, true) catch return false;
            ctx.vm.releaseValue(r);
            return !pending(ctx);
        }
        // an element that is a reference is passed as one
        var buf: [16]Value = undefined;
        const args = try ctx.argsFromArray(arr, &buf);
        defer ctx.freeArgs(args, &buf);
        var cells: [16]?*Value = @splat(null);
        var is_ref: [16]bool = @splat(false);
        const n = @min(args.len, cells.len);
        var any_ref = false;
        for (arr.entries.items[0..n], 0..) |e, i| if (e.ref) |r| {
            cells[i] = r;
            is_ref[i] = true;
            args[i] = r.*;
            any_ref = true;
        };
        try ctx.warnValuesForReferencesMask(callee, args.len, is_ref[0..n]);
        if (pending(ctx)) return false;
        if (!any_ref) {
            _ = callables.invoke(ctx.vm, callee, args) catch return false;
            return !pending(ctx);
        }
        ctx.vm.pending_arg_cells = cells[0..n];
        defer ctx.vm.pending_arg_cells = &.{};
        _ = callables.invokeRef(ctx.vm, callee, args) catch return false;
        return !pending(ctx);
    }
    _ = callables.invoke(ctx.vm, callee, &.{}) catch return false;
    return !pending(ctx);
}

// ==========================================
// errors
// ==========================================

fn newPdoException(ctx: *NativeContext, message: []const u8) RuntimeError!*PhpObject {
    const obj = try ctx.createObject("PDOException");
    try obj.setCopiedString(ctx.allocator, "message", message);
    return obj;
}

fn errorInfoArray(ctx: *NativeContext, state: []const u8) RuntimeError!*PhpArray {
    const info = try ctx.createArray();
    try info.appendCopiedString(ctx.allocator, state);
    return info;
}

// pdo_throw_exception: a driver's connect failure
pub fn throwException(ctx: *NativeContext, driver_errcode: i64, driver_errmsg: []const u8, pdo_error: *const driver.ErrorType) RuntimeError!void {
    const state = driver.errorText(pdo_error);
    const info = try errorInfoArray(ctx, state);
    try info.append(ctx.allocator, .{ .int = driver_errcode });
    try info.appendCopiedString(ctx.allocator, driver_errmsg);
    const message = try std.fmt.allocPrint(ctx.allocator, "SQLSTATE[{s}] [{d}] {s}", .{ state, driver_errcode, driver_errmsg });
    defer ctx.allocator.free(message);
    const ex = try newPdoException(ctx, message);
    try ex.set(ctx.allocator, "errorInfo", .{ .array = info });
    try ex.set(ctx.allocator, "code", .{ .int = driver_errcode });
    ctx.vm.raise(.{ .object = ex });
}

// pdo_raise_impl_error
pub fn raiseImplError(ctx: *NativeContext, dbh: *Dbh, stmt: ?*Stmt, state: []const u8, supp: ?[]const u8) RuntimeError!void {
    const pdo_err = if (stmt) |s| &s.error_code else &dbh.error_code;
    driver.setError(pdo_err, state);
    if (dbh.error_mode == driver.ERRMODE_SILENT) return;
    const code = driver.errorText(pdo_err);
    const msg = sqlstate.stateToDescription(code) orelse "<<Unknown error>>";
    const message = if (supp) |s|
        try std.fmt.allocPrint(ctx.allocator, "SQLSTATE[{s}]: {s}: {s}", .{ code, msg, s })
    else
        try std.fmt.allocPrint(ctx.allocator, "SQLSTATE[{s}]: {s}", .{ code, msg });
    defer ctx.allocator.free(message);
    if (dbh.error_mode != driver.ERRMODE_EXCEPTION) {
        try docref(ctx, VM.E_WARNING, "{s}", .{message});
        return;
    }
    const ex = try newPdoException(ctx, message);
    try ex.setCopiedString(ctx.allocator, "code", code);
    const info = try errorInfoArray(ctx, code);
    try info.append(ctx.allocator, .{ .int = 0 });
    try ex.set(ctx.allocator, "errorInfo", .{ .array = info });
    ctx.vm.raise(.{ .object = ex });
}

// pdo_handle_error
pub fn handleError(ctx: *NativeContext, dbh: *Dbh, stmt: ?*Stmt) RuntimeError!void {
    if (dbh.error_mode == driver.ERRMODE_SILENT) return;
    const pdo_err = if (stmt) |s| &s.error_code else &dbh.error_code;
    const code = driver.errorText(pdo_err);
    const msg = sqlstate.stateToDescription(code) orelse "<<Unknown error>>";
    var native_code: i64 = 0;
    var supp: ?[]const u8 = null;
    var info: ?*PhpArray = null;
    if (dbh.methods.?.fetch_err) |fetch_err| {
        const arr = try errorInfoArray(ctx, code);
        try fetch_err(ctx, dbh, stmt, arr);
        if (arr.entries.items.len > 1 and arr.entries.items[1].value == .int) native_code = arr.entries.items[1].value.int;
        if (arr.entries.items.len > 2 and arr.entries.items[2].value == .string) supp = arr.entries.items[2].value.string.bytes();
        info = arr;
    }
    const message = if (native_code != 0 and supp != null)
        try std.fmt.allocPrint(ctx.allocator, "SQLSTATE[{s}]: {s}: {d} {s}", .{ code, msg, native_code, supp.? })
    else if (supp) |s|
        try std.fmt.allocPrint(ctx.allocator, "SQLSTATE[{s}]: {s}: {s}", .{ code, msg, s })
    else
        try std.fmt.allocPrint(ctx.allocator, "SQLSTATE[{s}]: {s}", .{ code, msg });
    defer ctx.allocator.free(message);
    if (dbh.error_mode == driver.ERRMODE_WARNING) {
        try docref(ctx, VM.E_WARNING, "{s}", .{message});
    } else if (!pending(ctx)) {
        const ex = try newPdoException(ctx, message);
        try ex.setCopiedString(ctx.allocator, "code", code);
        if (info) |arr| try ex.set(ctx.allocator, "errorInfo", .{ .array = arr });
        ctx.vm.raise(.{ .object = ex });
    }
}

// PDO_DBH_CLEAR_ERR
pub fn clearErr(dbh: *Dbh) void {
    dbh.error_code = driver.ERR_NONE;
    if (dbh.query_stmt != null) {
        dbh.query_stmt = null;
        const obj = dbh.query_stmt_obj.?;
        dbh.query_stmt_obj = null;
        dbh.vm.releaseValue(.{ .object = obj });
    }
}

// PDO_HANDLE_DBH_ERR
pub fn handleDbhErr(ctx: *NativeContext, dbh: *Dbh) RuntimeError!void {
    if (!driver.isErrNone(&dbh.error_code)) try handleError(ctx, dbh, null);
}

// ==========================================
// construction
// ==========================================

fn thisObj(ctx: *NativeContext) ?*PhpObject {
    return sic.thisObj(ctx);
}

// PDO_CONSTRUCT_CHECK: the handle of a constructed object, or the Error
pub fn constructCheck(ctx: *NativeContext, obj: *PhpObject) RuntimeError!?*Dbh {
    if (driver.dbhOf(obj)) |dbh| if (dbh.driver != null) return dbh;
    try throwError(ctx, "Error", "{s} object is uninitialized", .{obj.class_name});
    return null;
}

// a method's object and its constructed handle, or the Error
fn constructed(ctx: *NativeContext) RuntimeError!*Dbh {
    const obj = thisObj(ctx) orelse return error.RuntimeError;
    return (try constructCheck(ctx, obj)) orelse error.RuntimeError;
}

// create_driver_specific_pdo_object: false when an exception was raised;
// for connect() the object it made in out
fn createDriverSpecificObject(ctx: *NativeContext, drv: *const driver.Driver, called_scope: []const u8, out: ?*?*PhpObject) RuntimeError!bool {
    const vm = ctx.vm;
    const by_driver: ?[]const u8 = drv.class;
    var by_called: ?[]const u8 = null;
    const is_pdo = std.ascii.eqlIgnoreCase(called_scope, "PDO");
    for (pdo.drivers) |d| if (d.class) |cls| {
        if (!is_pdo and vm.isInstanceOf(called_scope, cls)) {
            by_called = called_scope;
            break;
        }
    };
    const verb: []const u8 = if (out != null) "connect" else "__construct";
    if (by_called) |called| {
        if (by_driver) |dc| {
            if (!vm.isInstanceOf(called, dc)) {
                try throwError(ctx, "PDOException", "{s}::{s}() cannot be used for connecting to the \"{s}\" driver, either call {s}::{s}() or PDO::{s}() instead", .{ called, verb, drv.name, dc, verb, verb });
                return false;
            }
            if (out) |o| o.* = (try objectInitEx(ctx, called_scope)) orelse return false;
            return true;
        }
        try throwError(ctx, "PDOException", "{s}::{s}() cannot be used for connecting to an unknown driver, call PDO::{s}() instead", .{ called, verb, verb });
        return false;
    }
    // a subclass of PDO itself, constructed: the legacy behavior
    if (!is_pdo and out == null) return true;
    if (by_driver) |dc| {
        if (!is_pdo) {
            try throwError(ctx, "PDOException", "{s}::{s}() cannot be used for connecting to the \"{s}\" driver, either call {s}::{s}() or PDO::{s}() instead", .{ called_scope, verb, drv.name, dc, verb, verb });
            return false;
        }
        if (out) |o| o.* = (try objectInitEx(ctx, dc)) orelse return false;
    } else if (out) |o| {
        o.* = (try objectInitEx(ctx, called_scope)) orelse return false;
    }
    return true;
}

// the first line of what a uri: DSN names (dsn_from_uri), the caller frees it
fn dsnFromUri(ctx: *NativeContext, uri: []const u8) RuntimeError!?[]u8 {
    const r = try ctx.callFunction("file_get_contents", &.{.{ .string = Value.String.borrowed(uri) }});
    if (pending(ctx) or r != .string) return null;
    const text = r.string.bytes();
    // php_stream_get_line with a 512 byte buffer keeps the line's end
    var end: usize = @min(text.len, 511);
    if (std.mem.indexOfScalar(u8, text[0..end], '\n')) |nl| end = nl + 1;
    return try ctx.allocator.dupe(u8, text[0..end]);
}

fn optionsLval(options: ?*PhpArray, attr: i64, default: i64) i64 {
    const arr = options orelse return default;
    const v = arr.get(.{ .int = attr });
    if (v == .null and !arr.contains(.{ .int = attr })) return default;
    return zvalGetLong(v);
}

// php_pdo_internal_construct_driver
fn internalConstructDriver(ctx: *NativeContext, args: []const Value, current: ?*PhpObject, called_scope: []const u8, out: ?*?*PhpObject) RuntimeError!void {
    const a = Args.init(ctx, label(ctx), args);
    const dsn_in = try a.str(0, "dsn");
    const username = try a.strOrNull(1, "username");
    const password = try a.strOrNull(2, "password");
    var options: ?*PhpArray = null;
    if (args.len > 3 and args[3] != .null) {
        if (args[3] != .array) return a.typeError(3, "options", "?array");
        options = args[3].array;
    }

    var data_source: []const u8 = dsn_in;
    var owned_dsn: ?[]u8 = null;
    defer if (owned_dsn) |d| ctx.allocator.free(d);
    // a C string: the DSN ends at a NUL byte
    if (std.mem.indexOfScalar(u8, data_source, 0)) |nul| data_source = data_source[0..nul];
    var colon = std.mem.indexOfScalar(u8, data_source, ':');
    if (colon == null) {
        // pdo.dsn.<name> from php.ini
        const key = try std.fmt.allocPrint(ctx.allocator, "pdo.dsn.{s}", .{data_source});
        defer ctx.allocator.free(key);
        const ini = @import("../../ini_config.zig").get(key) orelse {
            try argumentError(ctx, "PDOException", 1, "must be a valid data source name", .{});
            return error.RuntimeError;
        };
        owned_dsn = try ctx.allocator.dupe(u8, ini);
        data_source = owned_dsn.?;
        colon = std.mem.indexOfScalar(u8, data_source, ':');
        if (colon == null) {
            try throwError(ctx, "PDOException", "invalid data source name (via INI: {s})", .{key});
            return error.RuntimeError;
        }
    }
    if (std.mem.startsWith(u8, data_source, "uri:")) {
        try ctx.vm.raiseError(VM.E_DEPRECATED, "Looking up the DSN from a URI is deprecated due to possible security concerns with DSNs coming from remote URIs");
        if (pending(ctx)) return error.RuntimeError;
        const line = (try dsnFromUri(ctx, data_source[4..])) orelse {
            if (!pending(ctx)) try argumentError(ctx, "PDOException", 1, "must be a valid data source URI", .{});
            return error.RuntimeError;
        };
        if (owned_dsn) |d| ctx.allocator.free(d);
        owned_dsn = line;
        data_source = line;
        colon = std.mem.indexOfScalar(u8, data_source, ':');
        if (colon == null) {
            try argumentError(ctx, "PDOException", 1, "must be a valid data source name (via URI)", .{});
            return error.RuntimeError;
        }
    }

    const drv = pdo.findDriver(data_source[0..colon.?]) orelse {
        // the data source isn't in the message: it might hold a password
        try throwError(ctx, "PDOException", "could not find driver", .{});
        return error.RuntimeError;
    };

    if (!try createDriverSpecificObject(ctx, drv, called_scope, out)) return error.RuntimeError;
    const obj = if (out) |o| o.*.? else current.?;

    // the drivers not yet on the core keep their own construction
    if (std.mem.eql(u8, drv.name, "mysql") or std.mem.eql(u8, drv.name, "pgsql")) {
        _ = try legacy.connect(ctx, obj, drv.name, data_source[colon.? + 1 ..], args);
        if (pending(ctx)) return error.RuntimeError;
        return;
    }

    const dbh = try dbhFor(ctx, obj);

    // is this supposed to be a persistent connection?
    var is_persistent = false;
    if (options) |opts| {
        const v = opts.get(.{ .int = driver.ATTR_PERSISTENT });
        if (opts.contains(.{ .int = driver.ATTR_PERSISTENT })) {
            if (v == .string and !Value.isNumericString(v.string.bytes()) and v.string.bytes().len > 0) {
                is_persistent = true;
            } else {
                is_persistent = zvalGetLong(v) != 0;
            }
        }
    }
    // zphp opens a persistent connection anew each time: the handle is
    // marked persistent, which is all php's checks look at
    dbh.is_persistent = is_persistent;

    const vm = ctx.vm;
    if (dbh.data_source.len > 0) vm.allocator.free(dbh.data_source);
    dbh.data_source = try vm.allocator.dupe(u8, data_source[colon.? + 1 ..]);
    if (dbh.username) |u| vm.allocator.free(u);
    if (dbh.password) |p| vm.allocator.free(p);
    dbh.username = if (username) |u| try vm.allocator.dupe(u8, u) else null;
    dbh.password = if (password) |p| try vm.allocator.dupe(u8, p) else null;
    dbh.default_fetch_type = driver.FETCH_BOTH;
    dbh.auto_commit = optionsLval(options, driver.ATTR_AUTOCOMMIT, 1) != 0;
    dbh.error_mode = @truncate(@as(u64, @bitCast(optionsLval(options, driver.ATTR_ERRMODE, driver.ERRMODE_EXCEPTION))));

    // a warning pdo_dbh_attribute_set raises is a PDOException in a
    // constructor (zend_replace_error_handling)
    const saved = vm.eh_throw;
    vm.eh_throw = .{ .class = "PDOException" };
    defer vm.eh_throw = saved;

    if (try drv.handle_factory(ctx, dbh, options)) {
        dbh.driver = drv;
        if (options) |opts| {
            for (opts.entries.items) |e| {
                if (e.key != .int) continue;
                const v = if (e.ref) |r| r.* else e.value;
                _ = try attributeSet(ctx, dbh, e.key.int, v, 4);
                if (pending(ctx)) break;
            }
        }
        if (pending(ctx)) return error.RuntimeError;
        return;
    }
    vm.eh_throw = saved;
    if (!pending(ctx)) try throwError(ctx, "PDOException", "Constructor failed", .{});
    return error.RuntimeError;
}

// the handle an object carries, made the first time it is constructed
// (pdo_dbh_new)
fn dbhFor(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*Dbh {
    if (driver.dbhOf(obj)) |d| {
        // constructing again drops what the last construction opened
        if (d.methods) |m| m.closer(d);
        d.methods = null;
        d.driver = null;
        return d;
    }
    const d = try ctx.vm.allocator.create(Dbh);
    d.* = .{ .vm = ctx.vm };
    obj.native = .{ .kind = .pdo_dbh, .ptr = @intFromPtr(d) };
    return d;
}

pub fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    try internalConstructDriver(ctx, args, obj, obj.class_name, null);
    return NativeResult.scalar(.null);
}

pub fn connect(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const called = ctx.vm.currentFrame().called_class orelse "PDO";
    var made: ?*PhpObject = null;
    internalConstructDriver(ctx, args, null, called, &made) catch |err| {
        if (made) |m| discardObject(ctx.vm, m);
        return err;
    };
    return NativeResult.borrowed(.{ .object = made.? });
}

// ==========================================
// statements
// ==========================================

// pdo_stmt_instantiate
fn stmtInstantiate(ctx: *NativeContext, class: []const u8, ctor_args: Value) RuntimeError!?*PhpObject {
    if (ctor_args != .undef) {
        if (constructorOf(ctx.vm, class) == null) {
            try throwError(ctx, "Error", "User-supplied statement does not accept constructor arguments", .{});
            return null;
        }
    }
    return objectInitEx(ctx, class);
}

// pdo_stmt_construct
fn stmtConstruct(ctx: *NativeContext, stmt: *Stmt, obj: *PhpObject, class: []const u8, ctor_args: ?*PhpArray) RuntimeError!void {
    try obj.set(ctx.allocator, "queryString", .{ .string = stmt.query_string.? });
    if (constructorOf(ctx.vm, class) != null) _ = try callConstructor(ctx, obj, ctor_args);
}

// the statement php's PDO::prepare() and PDO::query() begin with
fn newStatement(ctx: *NativeContext, dbh: *Dbh, dbh_obj: *PhpObject, obj: *PhpObject, sql: []const u8) RuntimeError!*Stmt {
    const stmt = try ctx.vm.allocator.create(Stmt);
    stmt.* = .{ .vm = ctx.vm, .object = obj };
    stmt.query_string = try Value.String.create(ctx.vm.allocator, sql);
    stmt.default_fetch_type = dbh.default_fetch_type;
    stmt.dbh = dbh;
    VM.retainValue(.{ .object = dbh_obj });
    stmt.database_object_handle = dbh_obj;
    obj.native = .{ .kind = .pdo_stmt, .ptr = @intFromPtr(stmt) };
    return stmt;
}

pub fn prepare(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.prepare(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const statement = try a.str(0, "query");
    var options: ?*PhpArray = null;
    if (args.len > 1) {
        if (args[1] != .array) return a.typeError(1, "options", "array");
        options = args[1].array;
    }
    const dbh = try constructed(ctx);
    if (statement.len == 0) {
        try argumentValueError(ctx, 1, "must not be empty", .{});
        return error.RuntimeError;
    }
    clearErr(dbh);

    var dbstmt_ce: []const u8 = undefined;
    var ctor_args: Value = .undef;
    if (options != null and options.?.contains(.{ .int = driver.ATTR_STATEMENT_CLASS })) {
        const value = options.?.get(.{ .int = driver.ATTR_STATEMENT_CLASS });
        if (value != .array) {
            try throwError(ctx, "TypeError", "PDO::ATTR_STATEMENT_CLASS value must be of type array, {s} given", .{valueName(value)});
            return error.RuntimeError;
        }
        if (!value.array.contains(.{ .int = 0 })) {
            try throwError(ctx, "ValueError", "PDO::ATTR_STATEMENT_CLASS value must be an array with the format array(classname, constructor_args)", .{});
            return error.RuntimeError;
        }
        const item = value.array.get(.{ .int = 0 });
        const pce = if (item == .string) try lookupClass(ctx, item.string.bytes()) else null;
        if (pce == null) {
            if (pending(ctx)) return error.RuntimeError;
            try throwError(ctx, "TypeError", "PDO::ATTR_STATEMENT_CLASS class must be a valid class", .{});
            return error.RuntimeError;
        }
        dbstmt_ce = pce.?;
        if (!ctx.vm.isInstanceOf(dbstmt_ce, "PDOStatement")) {
            try throwError(ctx, "TypeError", "PDO::ATTR_STATEMENT_CLASS class must be derived from PDOStatement", .{});
            return error.RuntimeError;
        }
        if (constructorOf(ctx.vm, dbstmt_ce)) |c| if (c.public) {
            try throwError(ctx, "TypeError", "User-supplied statement class cannot have a public constructor", .{});
            return error.RuntimeError;
        };
        if (value.array.contains(.{ .int = 1 })) {
            const args_item = value.array.get(.{ .int = 1 });
            if (args_item != .array) {
                try throwError(ctx, "TypeError", "PDO::ATTR_STATEMENT_CLASS constructor_args must be of type ?array, {s} given", .{valueName(args_item)});
                return error.RuntimeError;
            }
            ctor_args = args_item;
        }
    } else {
        dbstmt_ce = dbh.def_stmt_ce;
        ctor_args = dbh.def_stmt_ctor_args;
    }

    // the arguments stay alive while the constructor runs
    VM.retainValue(ctor_args);
    defer ctx.vm.releaseValue(ctor_args);
    const stmt_obj = (try stmtInstantiate(ctx, dbstmt_ce, ctor_args)) orelse return error.RuntimeError;
    const stmt = try newStatement(ctx, dbh, thisObj(ctx).?, stmt_obj, statement);

    if (try dbh.methods.?.preparer(ctx, dbh, statement, stmt, options)) {
        try stmtConstruct(ctx, stmt, stmt_obj, dbstmt_ce, if (ctor_args == .array) ctor_args.array else null);
        if (pending(ctx)) {
            discardObject(ctx.vm, stmt_obj);
            return error.RuntimeError;
        }
        return NativeResult.borrowed(.{ .object = stmt_obj });
    }
    try handleDbhErr(ctx, dbh);
    // kill the object handle for the stmt here
    discardObject(ctx.vm, stmt_obj);
    if (pending(ctx)) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = false });
}

pub fn query(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.query(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const statement = try a.str(0, "query");
    const fetch_mode = try a.longOrNull(1, "fetchMode");
    const extra = if (args.len > 2) args[2..] else &[_]Value{};
    const dbh = try constructed(ctx);
    if (statement.len == 0) {
        try argumentValueError(ctx, 1, "must not be empty", .{});
        return error.RuntimeError;
    }
    clearErr(dbh);

    const ctor_args = dbh.def_stmt_ctor_args;
    VM.retainValue(ctor_args);
    defer ctx.vm.releaseValue(ctor_args);
    const class = dbh.def_stmt_ce;
    const stmt_obj = (try stmtInstantiate(ctx, class, ctor_args)) orelse return error.RuntimeError;
    const stmt = try newStatement(ctx, dbh, obj, stmt_obj, statement);
    stmt.active_query_string = stmt.query_string;
    stmt.query_string.?.retain();

    if (try dbh.methods.?.preparer(ctx, dbh, statement, stmt, null)) {
        stmt.error_code = driver.ERR_NONE;
        if (fetch_mode == null or try stmt_mod.setupFetchMode(ctx, stmt, fetch_mode.?, 2, extra)) {
            // now execute the statement
            stmt.error_code = driver.ERR_NONE;
            if (try stmt.methods.?.executer(ctx, stmt)) {
                var ret = true;
                if (!stmt.executed) {
                    if (dbh.alloc_own_columns) ret = try stmt_mod.describeColumns(ctx, stmt);
                    stmt.executed = true;
                }
                if (ret) {
                    try stmtConstruct(ctx, stmt, stmt_obj, class, if (ctor_args == .array) ctor_args.array else null);
                    if (pending(ctx)) {
                        discardObject(ctx.vm, stmt_obj);
                        return error.RuntimeError;
                    }
                    return NativeResult.borrowed(.{ .object = stmt_obj });
                }
            }
        }
        // something broke: the handle reports the statement's error, and
        // keeps the statement for it without the statement keeping it
        dbh.query_stmt = stmt;
        VM.retainValue(.{ .object = stmt_obj });
        dbh.query_stmt_obj = stmt_obj;
        if (stmt.database_object_handle) |h| {
            stmt.database_object_handle = null;
            ctx.vm.releaseValue(.{ .object = h });
        }
        if (!driver.isErrNone(&stmt.error_code)) try handleError(ctx, dbh, stmt);
    } else {
        try handleDbhErr(ctx, dbh);
        discardObject(ctx.vm, stmt_obj);
    }
    if (pending(ctx)) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = false });
}

// ==========================================
// transactions
// ==========================================

fn isInTransaction(dbh: *Dbh) bool {
    if (dbh.methods.?.in_transaction) |f| return f(dbh);
    return dbh.in_txn;
}

pub fn beginTransaction(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.beginTransaction(ctx, obj);
    const dbh = try constructed(ctx);
    if (isInTransaction(dbh)) {
        try throwError(ctx, "PDOException", "There is already an active transaction", .{});
        return error.RuntimeError;
    }
    const begin = dbh.methods.?.begin orelse {
        try throwError(ctx, "PDOException", "This driver doesn't support transactions", .{});
        return error.RuntimeError;
    };
    if (try begin(ctx, dbh)) {
        dbh.in_txn = true;
        return NativeResult.scalar(.{ .bool = true });
    }
    try handleDbhErr(ctx, dbh);
    if (pending(ctx)) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = false });
}

fn endTransaction(ctx: *NativeContext, comptime which: enum { commit, rollback }) RuntimeError!NativeResult {
    const dbh = try constructed(ctx);
    if (!isInTransaction(dbh)) {
        try throwError(ctx, "PDOException", "There is no active transaction", .{});
        return error.RuntimeError;
    }
    const f = (if (which == .commit) dbh.methods.?.commit else dbh.methods.?.rollback).?;
    if (try f(ctx, dbh)) {
        dbh.in_txn = false;
        return NativeResult.scalar(.{ .bool = true });
    }
    try handleDbhErr(ctx, dbh);
    if (pending(ctx)) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = false });
}

pub fn commit(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.commit(ctx, obj);
    return endTransaction(ctx, .commit);
}

pub fn rollBack(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.rollBack(ctx, obj);
    return endTransaction(ctx, .rollback);
}

pub fn inTransaction(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.inTransaction(obj);
    const dbh = try constructed(ctx);
    return NativeResult.scalar(.{ .bool = isInTransaction(dbh) });
}

// ==========================================
// attributes
// ==========================================

// pdo_get_long_param
pub fn getLongParam(ctx: *NativeContext, value: Value) RuntimeError!?i64 {
    switch (value) {
        .int => |i| return i,
        .bool => |b| return @intFromBool(b),
        .string => |s| if (numericLong(s.bytes())) |l| return l,
        else => {},
    }
    try throwError(ctx, "TypeError", "Attribute value must be of type int for selected attribute, {s} given", .{valueName(value)});
    return null;
}

// pdo_get_bool_param
pub fn getBoolParam(ctx: *NativeContext, value: Value) RuntimeError!?bool {
    switch (value) {
        .bool => |b| return b,
        .int => |i| return i != 0,
        else => {},
    }
    try throwError(ctx, "TypeError", "Attribute value must be of type bool for selected attribute, {s} given", .{valueName(value)});
    return null;
}

// pdo_dbh_attribute_set: false on failure
pub fn attributeSet(ctx: *NativeContext, dbh: *Dbh, attr: i64, value: Value, value_arg_num: u32) RuntimeError!bool {
    switch (attr) {
        driver.ATTR_ERRMODE => {
            const lval = (try getLongParam(ctx, value)) orelse return false;
            switch (lval) {
                driver.ERRMODE_SILENT, driver.ERRMODE_WARNING, driver.ERRMODE_EXCEPTION => {
                    dbh.error_mode = @intCast(lval);
                    return true;
                },
                else => {
                    try argumentValueError(ctx, value_arg_num, "Error mode must be one of the PDO::ERRMODE_* constants", .{});
                    return false;
                },
            }
        },
        driver.ATTR_CASE => {
            const lval = (try getLongParam(ctx, value)) orelse return false;
            switch (lval) {
                driver.CASE_NATURAL, driver.CASE_UPPER, driver.CASE_LOWER => {
                    dbh.desired_case = @intCast(lval);
                    return true;
                },
                else => {
                    try argumentValueError(ctx, value_arg_num, "Case folding mode must be one of the PDO::CASE_* constants", .{});
                    return false;
                },
            }
        },
        driver.ATTR_ORACLE_NULLS => {
            const lval = (try getLongParam(ctx, value)) orelse return false;
            switch (lval) {
                driver.NULL_NATURAL, driver.NULL_EMPTY_STRING, driver.NULL_TO_STRING => {
                    dbh.oracle_nulls = @intCast(lval);
                    return true;
                },
                else => {
                    try argumentValueError(ctx, value_arg_num, "PDO::ATTR_ORACLE_NULLS must be one of the PDO::NULL_* constants", .{});
                    return false;
                },
            }
        },
        driver.ATTR_DEFAULT_FETCH_MODE => {
            var lval: i64 = undefined;
            if (value == .array) {
                const tmp = value.array.get(.{ .int = 0 });
                if (tmp == .int and (tmp.int == driver.FETCH_INTO or tmp.int == driver.FETCH_CLASS)) {
                    try argumentValueError(ctx, value_arg_num, "PDO::FETCH_INTO and PDO::FETCH_CLASS cannot be set as the default fetch mode", .{});
                    return false;
                }
                lval = zvalGetLong(value);
            } else {
                lval = (try getLongParam(ctx, value)) orelse return false;
            }
            if (lval == driver.FETCH_USE_DEFAULT) {
                try argumentValueError(ctx, value_arg_num, "Fetch mode must be a bitmask of PDO::FETCH_* constants", .{});
                return false;
            }
            // php keeps it in a uint16_t
            dbh.default_fetch_type = @as(u16, @truncate(@as(u64, @bitCast(lval))));
            return true;
        },
        driver.ATTR_STRINGIFY_FETCHES => {
            const bval = (try getBoolParam(ctx, value)) orelse return false;
            dbh.stringify = bval;
            if (dbh.methods.?.set_attribute) |f| _ = try f(ctx, dbh, attr, value);
            return true;
        },
        driver.ATTR_STATEMENT_CLASS => {
            if (dbh.is_persistent) {
                try raiseImplError(ctx, dbh, null, "HY000", "PDO::ATTR_STATEMENT_CLASS cannot be used with persistent PDO instances");
                return false;
            }
            if (value != .array) {
                try argumentTypeError(ctx, value_arg_num, "PDO::ATTR_STATEMENT_CLASS value must be of type array, {s} given", .{valueName(value)});
                return false;
            }
            if (!value.array.contains(.{ .int = 0 })) {
                try argumentValueError(ctx, value_arg_num, "PDO::ATTR_STATEMENT_CLASS value must be an array with the format array(classname, constructor_args)", .{});
                return false;
            }
            const item = value.array.get(.{ .int = 0 });
            const pce = if (item == .string) try lookupClass(ctx, item.string.bytes()) else null;
            if (pce == null) {
                if (pending(ctx)) return false;
                try argumentTypeError(ctx, value_arg_num, "PDO::ATTR_STATEMENT_CLASS class must be a valid class", .{});
                return false;
            }
            if (!ctx.vm.isInstanceOf(pce.?, "PDOStatement")) {
                try argumentTypeError(ctx, value_arg_num, "PDO::ATTR_STATEMENT_CLASS class must be derived from PDOStatement", .{});
                return false;
            }
            if (constructorOf(ctx.vm, pce.?)) |c| if (c.public) {
                try argumentTypeError(ctx, value_arg_num, "User-supplied statement class cannot have a public constructor", .{});
                return false;
            };
            const has_args = value.array.contains(.{ .int = 1 });
            const args_item = value.array.get(.{ .int = 1 });
            if (has_args and args_item != .array) {
                try argumentTypeError(ctx, value_arg_num, "PDO::ATTR_STATEMENT_CLASS constructor_args must be of type ?array, {s} given", .{valueName(args_item)});
                return false;
            }
            dbh.def_stmt_ce = pce.?;
            const old = dbh.def_stmt_ctor_args;
            dbh.def_stmt_ctor_args = .undef;
            if (has_args) {
                VM.retainValue(args_item);
                dbh.def_stmt_ctor_args = args_item;
            }
            if (old != .undef) ctx.vm.releaseValue(old);
            return true;
        },
        // not a ValueError: the attribute might be a driver specific one
        else => {},
    }

    const set_attribute = dbh.methods.?.set_attribute orelse {
        try raiseImplError(ctx, dbh, null, "IM001", "driver does not support setting attributes");
        return false;
    };
    clearErr(dbh);
    if (try set_attribute(ctx, dbh, attr, value)) return true;
    if (pending(ctx)) return false;
    try handleDbhErr(ctx, dbh);
    return false;
}

pub fn setAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.setAttribute(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const attr = try a.long(0, "attribute");
    const value = args[1];
    if (driver.dbhOf(obj)) |d| clearErr(d);
    const dbh = try constructed(ctx);
    const ok = try attributeSet(ctx, dbh, attr, value, 2);
    if (pending(ctx)) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = ok });
}

pub fn getAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.getAttribute(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const attr = try a.long(0, "attribute");
    if (driver.dbhOf(obj)) |d| clearErr(d);
    const dbh = try constructed(ctx);

    // handle generic PDO-level attributes
    switch (attr) {
        driver.ATTR_PERSISTENT => return NativeResult.scalar(.{ .bool = dbh.is_persistent }),
        driver.ATTR_CASE => return NativeResult.scalar(.{ .int = dbh.desired_case }),
        driver.ATTR_ORACLE_NULLS => return NativeResult.scalar(.{ .int = dbh.oracle_nulls }),
        driver.ATTR_ERRMODE => return NativeResult.scalar(.{ .int = dbh.error_mode }),
        driver.ATTR_DRIVER_NAME => return NativeResult.copyString(ctx.allocator, dbh.driver.?.name),
        driver.ATTR_STATEMENT_CLASS => {
            const arr = try ctx.createArray();
            try arr.appendCopiedString(ctx.allocator, dbh.def_stmt_ce);
            if (dbh.def_stmt_ctor_args != .undef) try arr.append(ctx.allocator, dbh.def_stmt_ctor_args);
            return NativeResult.borrowed(.{ .array = arr });
        },
        driver.ATTR_DEFAULT_FETCH_MODE => return NativeResult.scalar(.{ .int = dbh.default_fetch_type }),
        driver.ATTR_STRINGIFY_FETCHES => return NativeResult.scalar(.{ .bool = dbh.stringify }),
        else => {},
    }

    const get_attribute = dbh.methods.?.get_attribute orelse {
        try raiseImplError(ctx, dbh, null, "IM001", "driver does not support getting attributes");
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    };
    var out: Value = .null;
    switch (try get_attribute(ctx, dbh, attr, &out)) {
        -1 => {
            try handleDbhErr(ctx, dbh);
            if (pending(ctx)) return error.RuntimeError;
            return NativeResult.scalar(.{ .bool = false });
        },
        0 => {
            try raiseImplError(ctx, dbh, null, "IM001", "driver does not support that attribute");
            if (pending(ctx)) return error.RuntimeError;
            return NativeResult.scalar(.{ .bool = false });
        },
        else => return if (out == .string) NativeResult.takeString(out.string) else NativeResult.borrowed(out),
    }
}

// ==========================================
// the rest of PDO's methods
// ==========================================

pub fn exec(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.exec(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const statement = try a.str(0, "statement");
    if (statement.len == 0) {
        try argumentValueError(ctx, 1, "must not be empty", .{});
        return error.RuntimeError;
    }
    if (driver.dbhOf(obj)) |d| clearErr(d);
    const dbh = try constructed(ctx);
    const ret = try dbh.methods.?.doer(ctx, dbh, statement);
    if (pending(ctx)) return error.RuntimeError;
    if (ret == -1) {
        try handleDbhErr(ctx, dbh);
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    }
    return NativeResult.scalar(.{ .int = ret });
}

pub fn lastInsertId(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.lastInsertId(ctx, obj);
    const a = Args.init(ctx, label(ctx), args);
    const name = try a.strOrNull(0, "name");
    const dbh = try constructed(ctx);
    clearErr(dbh);
    const last_id = dbh.methods.?.last_id orelse {
        try raiseImplError(ctx, dbh, null, "IM001", "driver does not support lastInsertId()");
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    };
    const id = (try last_id(ctx, dbh, name)) orelse {
        try handleDbhErr(ctx, dbh);
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    };
    defer ctx.allocator.free(id);
    return NativeResult.copyString(ctx.allocator, id);
}

pub fn errorCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.errorCode(obj);
    const dbh = try constructed(ctx);
    if (dbh.query_stmt) |qs| return NativeResult.copyString(ctx.allocator, driver.errorText(&qs.error_code));
    if (dbh.error_code[0] == 0) return NativeResult.scalar(.null);
    return NativeResult.copyString(ctx.allocator, driver.errorText(&dbh.error_code));
}

pub fn errorInfo(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.errorInfo(ctx, obj);
    const dbh = try constructed(ctx);
    const arr = try ctx.createArray();
    const code = if (dbh.query_stmt) |qs| &qs.error_code else &dbh.error_code;
    try arr.appendCopiedString(ctx.allocator, driver.errorText(code));
    if (!driver.isErrNone(code)) {
        if (dbh.methods.?.fetch_err) |f| try f(ctx, dbh, dbh.query_stmt, arr);
    }
    // the same number of entries whatever the driver gave
    while (arr.entries.items.len < 3) try arr.append(ctx.allocator, .null);
    return NativeResult.borrowed(.{ .array = arr });
}

pub fn quote(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    const a = Args.init(ctx, label(ctx), args);
    const str = try a.str(0, "string");
    const paramtype = try a.optLong(1, "type", driver.PARAM_STR);
    if (legacy.owns(obj)) return legacy.quote(ctx, str);
    const dbh = try constructed(ctx);
    clearErr(dbh);
    const quoter = dbh.methods.?.quoter orelse {
        try raiseImplError(ctx, dbh, null, "IM001", "driver does not support quoting");
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    };
    const quoted = (try quoter(ctx, dbh, str, paramtype)) orelse {
        try handleDbhErr(ctx, dbh);
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = false });
    };
    defer ctx.allocator.free(quoted);
    return NativeResult.copyString(ctx.allocator, quoted);
}

pub fn getAvailableDrivers(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.borrowed(.{ .array = try pdo.driverNames(ctx) });
}

// ==========================================
// freeing
// ==========================================

// pdo_dbh_free_storage, then dbh_free
pub fn freeStorage(ctx: *NativeContext, dbh: *Dbh) void {
    if (dbh.driver_data != null and dbh.methods != null and dbh.methods.?.rollback != null and isInTransaction(dbh)) {
        _ = dbh.methods.?.rollback.?(ctx, dbh) catch {};
        dbh.in_txn = false;
    }
    free(dbh);
}

pub fn free(dbh: *Dbh) void {
    const vm = dbh.vm;
    if (dbh.query_stmt != null) {
        const o = dbh.query_stmt_obj.?;
        dbh.query_stmt = null;
        dbh.query_stmt_obj = null;
        vm.releaseValue(.{ .object = o });
    }
    if (dbh.methods) |m| m.closer(dbh);
    if (dbh.data_source.len > 0) vm.allocator.free(dbh.data_source);
    if (dbh.username) |u| vm.allocator.free(u);
    if (dbh.password) |p| vm.allocator.free(p);
    if (dbh.persistent_id) |p| vm.allocator.free(p);
    if (dbh.def_stmt_ctor_args != .undef) vm.releaseValue(dbh.def_stmt_ctor_args);
    vm.allocator.destroy(dbh);
}
