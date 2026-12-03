// php's ext/pdo/pdo_stmt.c: the PDOStatement class, the fetch modes, bound
// parameters and columns, the statement's iterator, and PDORow (FETCH_LAZY)
//
// value ownership here: a value fetchValue hands back holds its own
// reference when it is a string (release it with dropValue); arrays and
// objects made for a row start at refcount 0 like every fresh native result
const std = @import("std");
const driver = @import("driver.zig");
const dbh_mod = @import("dbh.zig");
const sql_parser = @import("sql_parser.zig");
const legacy = @import("legacy.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const object_properties = @import("../../runtime/object_properties.zig");
const sic = @import("../spl_iterator_classes.zig");
const Args = @import("../string_ports.zig").Args;
const streams = @import("../streams.zig");

const Dbh = driver.Dbh;
const Stmt = driver.Stmt;
const BoundParam = driver.BoundParam;
const ParamTable = driver.ParamTable;
const RuntimeError = driver.RuntimeError;

const label = dbh_mod.label;
const pending = dbh_mod.pending;
const throwError = dbh_mod.throwError;

pub fn dropValue(vm: *VM, v: Value) void {
    if (v == .string) v.string.release() else if (v == .resource) vm.releaseValue(v);
}

// a value fetchValue made, as a native result
fn resultOf(v: Value) NativeResult {
    if (v == .string) return NativeResult.takeString(v.string);
    return NativeResult.borrowed(v);
}

// a fetched value handed to code that takes its own reference
fn transient(vm: *VM, v: Value) Value {
    if (v == .string) return .{ .string = vm.transientOwned(v.string) };
    return v;
}

// PHP_STMT_GET_OBJ
fn getStmt(ctx: *NativeContext) RuntimeError!*Stmt {
    const obj = sic.thisObj(ctx) orelse return error.RuntimeError;
    if (driver.stmtOf(obj)) |s| if (s.dbh != null) return s;
    try throwError(ctx, "Error", "{s} object is uninitialized", .{obj.class_name});
    return error.RuntimeError;
}

fn thisObj(ctx: *NativeContext) ?*PhpObject {
    return sic.thisObj(ctx);
}

// PDO_HANDLE_STMT_ERR
pub fn handleStmtErr(ctx: *NativeContext, stmt: *Stmt) RuntimeError!void {
    if (!driver.isErrNone(&stmt.error_code)) try dbh_mod.handleError(ctx, stmt.dbh.?, stmt);
}

fn clearErr(stmt: *Stmt) void {
    stmt.error_code = driver.ERR_NONE;
}

// a method's false, or its exception
fn falseOrThrow(ctx: *NativeContext) RuntimeError!NativeResult {
    if (pending(ctx)) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = false });
}

// ==========================================
// parameters
// ==========================================

// rewrite_name_to_position
fn rewriteNameToPosition(ctx: *NativeContext, stmt: *Stmt, param: *BoundParam) RuntimeError!bool {
    const map = stmt.bound_param_map orelse return true;
    // rewriting :name to ? style: a name used twice can't be bound safely
    if (stmt.named_rewrite_template != null) return true;
    if (param.name == null) {
        // do the reverse; map the parameter number to the name
        if (map.by_index.get(param.paramno)) |name| {
            param.name = try stmt.vm.allocator.dupe(u8, name);
            return true;
        }
        try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY093", "parameter was not defined");
        return false;
    }
    var position: i64 = 0;
    for (map.by_index.values()) |name| {
        if (!std.mem.eql(u8, name, param.name.?)) {
            position += 1;
            continue;
        }
        if (param.paramno >= 0) {
            try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "IM001", "PDO refuses to handle repeating the same :named parameter for multiple positions with this driver, as it might be unsafe to do so.  Consider using a separate name for each parameter instead");
            return false;
        }
        param.paramno = position;
        return true;
    }
    try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY093", "parameter was not defined");
    return false;
}

fn disallowReentrantParamEvent(ctx: *NativeContext, stmt: *Stmt) RuntimeError!void {
    if (stmt.in_param_event) {
        try throwError(ctx, "Error", "Cannot modify a PDOStatement while parameter hooks are running", .{});
        return error.RuntimeError;
    }
}

// dispatch_param_event
fn dispatchParamEvent(ctx: *NativeContext, stmt: *Stmt, event: driver.ParamEvent) RuntimeError!bool {
    if (stmt.dbh.?.skip_param_evt & (@as(u8, 1) << @backingInt(event)) != 0) return true;
    const hook = stmt.methods.?.param_hook orelse return true;
    stmt.in_param_event = true;
    defer stmt.in_param_event = false;
    inline for (.{ "bound_params", "bound_columns" }) |field| {
        if (@field(stmt, field)) |t| {
            var i: usize = 0;
            while (i < t.items.items.len) : (i += 1) {
                if (!try hook(ctx, stmt, t.items.items[i].param, event)) return false;
            }
        }
    }
    return true;
}

// pdo_stmt_describe_columns
pub fn describeColumns(ctx: *NativeContext, stmt: *Stmt) RuntimeError!bool {
    const a = stmt.vm.allocator;
    const n: usize = @intCast(@max(stmt.column_count, 0));
    const cols = try a.alloc(driver.Column, n);
    for (cols) |*c| c.* = .{};
    stmt.columns = cols;
    const dbh = stmt.dbh.?;
    for (0..n) |col| {
        if (!try stmt.methods.?.describer(ctx, stmt, col)) return false;
        // if we are applying case conversions on column names, do so now
        if (dbh.native_case != dbh.desired_case and dbh.desired_case != driver.CASE_NATURAL) {
            const name = cols[col].name;
            switch (dbh.desired_case) {
                driver.CASE_LOWER => for (name) |*ch| {
                    ch.* = std.ascii.toLower(ch.*);
                },
                driver.CASE_UPPER => for (name) |*ch| {
                    ch.* = std.ascii.toUpper(ch.*);
                },
                else => {},
            }
        }
        // update the column index on named bound parameters
        if (stmt.bound_columns) |bc| if (bc.find(.{ .name = cols[col].name })) |param| {
            param.paramno = @intCast(col);
        };
    }
    return true;
}

fn resetColumns(stmt: *Stmt) void {
    if (stmt.columns) |cols| {
        for (cols) |c| if (c.name.len > 0) stmt.vm.allocator.free(c.name);
        stmt.vm.allocator.free(cols);
    }
    stmt.columns = null;
    stmt.column_count = 0;
}

// php_pdo_stmt_set_column_count
pub fn setColumnCount(stmt: *Stmt, new_count: i32) void {
    // columns not yet described
    if (stmt.columns == null) {
        stmt.column_count = new_count;
        return;
    }
    if (new_count == stmt.column_count) return;
    resetColumns(stmt);
    stmt.column_count = new_count;
}

fn columnName(stmt: *Stmt, i: usize) []const u8 {
    return stmt.columns.?[i].name;
}

// pdo_get_lazy_object
fn getLazyObject(ctx: *NativeContext, stmt: *Stmt) RuntimeError!*PhpObject {
    if (stmt.lazy_object_ref) |row| return row;
    const row = try ctx.vm.allocObject(.{ .class_name = "PDORow" });
    const stmt_obj = stmt.object.?;
    VM.retainValue(.{ .object = stmt_obj });
    row.native = .{ .kind = .pdo_row, .ptr = @intFromPtr(stmt), .aux = @intFromPtr(stmt_obj) };
    stmt.lazy_object_ref = row;
    return row;
}

fn freeParam(stmt: *Stmt, param: *BoundParam) void {
    const vm = stmt.vm;
    if (param.name) |n| vm.allocator.free(n);
    param.name = null;
    if (param.cell) |c| vm.releaseNativeCell(c);
    param.cell = null;
    if (param.parameter != .undef) vm.releaseValue(param.parameter);
    param.parameter = .undef;
    if (param.driver_params != .undef) vm.releaseValue(param.driver_params);
    param.driver_params = .undef;
}

// param_dtor: tell the driver it is going away, then free it
fn paramDtor(ctx: ?*NativeContext, stmt: *Stmt, param: *BoundParam) void {
    if (stmt.methods) |m| if (m.param_hook) |hook| if (ctx) |c| {
        _ = hook(c, stmt, param, .free) catch {};
    };
    freeParam(stmt, param);
    stmt.vm.allocator.destroy(param);
}

fn destroyTable(ctx: ?*NativeContext, stmt: *Stmt, table: *ParamTable) void {
    for (table.items.items) |e| {
        if (e.key == .name) stmt.vm.allocator.free(e.key.name);
        paramDtor(ctx, stmt, e.param);
    }
    table.items.deinit(stmt.vm.allocator);
    stmt.vm.allocator.destroy(table);
}

fn tableRemove(ctx: ?*NativeContext, stmt: *Stmt, table: *ParamTable, key: driver.ParamKey) void {
    for (table.items.items, 0..) |e, i| if (e.key.eql(key)) {
        const removed = table.items.orderedRemove(i);
        if (removed.key == .name) stmt.vm.allocator.free(removed.key.name);
        paramDtor(ctx, stmt, removed.param);
        return;
    };
}

// zend_hash_update_mem: the stored copy, in the old entry's place when the
// key was there
fn tableUpdate(stmt: *Stmt, table: *ParamTable, key: driver.ParamKey, param: BoundParam) RuntimeError!*BoundParam {
    const a = stmt.vm.allocator;
    const stored = try a.create(BoundParam);
    stored.* = param;
    for (table.items.items) |*e| if (e.key.eql(key)) {
        paramDtor(null, stmt, e.param);
        e.param = stored;
        return stored;
    };
    const owned_key: driver.ParamKey = switch (key) {
        .int => key,
        .name => |n| .{ .name = try a.dupe(u8, n) },
    };
    try table.items.append(a, .{ .key = owned_key, .param = stored });
    return stored;
}

// convert_to_string on what a parameter holds: false with the exception
fn convertParam(ctx: *NativeContext, param: *BoundParam, comptime kind: enum { string, long, boolean }) RuntimeError!bool {
    const v = param.value();
    const converted: Value = switch (kind) {
        .string => blk: {
            if (v == .string) return true;
            const text = (try dbh_mod.valueToString(ctx, v)) orelse return false;
            defer ctx.allocator.free(text);
            break :blk .{ .string = try Value.String.create(ctx.vm.allocator, text) };
        },
        .long => .{ .int = Value.toInt(v) },
        .boolean => .{ .bool = v.isTruthy() },
    };
    if (param.cell) |c| {
        try ctx.vm.writeReference(c, converted);
        if (converted == .string) converted.string.release();
    } else {
        ctx.vm.releaseValue(param.parameter);
        param.parameter = converted;
    }
    return true;
}

// really_register_bound_param: param is consumed (stored, or freed on failure)
fn reallyRegisterBoundParam(ctx: *NativeContext, param_in: BoundParam, stmt: *Stmt, is_param: bool) RuntimeError!bool {
    var param = param_in;
    const a = stmt.vm.allocator;
    const field_ptr = if (is_param) &stmt.bound_params else &stmt.bound_columns;
    if (field_ptr.* == null) {
        const t = try a.create(ParamTable);
        t.* = .{};
        field_ptr.* = t;
    }
    const hash = field_ptr.*.?;

    var ok = true;
    const v = param.value();
    if (driver.paramType(param.param_type) == driver.PARAM_STR and param.max_value_len <= 0 and v != .null) {
        ok = try convertParam(ctx, &param, .string);
    } else if (driver.paramType(param.param_type) == driver.PARAM_INT and v == .bool) {
        ok = try convertParam(ctx, &param, .long);
    } else if (driver.paramType(param.param_type) == driver.PARAM_BOOL and v == .int) {
        ok = try convertParam(ctx, &param, .boolean);
    }
    if (!ok) {
        freeParam(stmt, &param);
        return false;
    }

    param.is_param = is_param;

    if (!is_param and param.name != null and stmt.columns != null) {
        // try to map the name to the column
        for (0..@intCast(stmt.column_count)) |i| {
            if (std.mem.eql(u8, columnName(stmt, i), param.name.?)) {
                param.paramno = @intCast(i);
                break;
            }
        }
        // prepared and then executed with an array of params keyed by names
        // reaches this, which we don't want
        if (param.paramno == -1) {
            const tmp = try std.fmt.allocPrint(ctx.allocator, "Did not find column name '{s}' in the defined columns; it will not be bound", .{param.name.?});
            defer ctx.allocator.free(tmp);
            try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY000", tmp);
            freeParam(stmt, &param);
            return false;
        }
    }

    if (param.name) |name| if (is_param and (name.len == 0 or name[0] != ':')) {
        const temp = try a.alloc(u8, name.len + 1);
        temp[0] = ':';
        @memcpy(temp[1..], name);
        a.free(name);
        param.name = temp;
    };

    if (is_param and !try rewriteNameToPosition(ctx, stmt, &param)) {
        freeParam(stmt, &param);
        return false;
    }

    // the driver normalizes the parameter name; it may not keep param
    if (stmt.methods.?.param_hook) |hook| {
        if (!try hook(ctx, stmt, &param, .normalize)) {
            try handleStmtErr(ctx, stmt);
            freeParam(stmt, &param);
            return false;
        }
    }

    // delete any other parameter registered with this number; a named one is
    // replaced by the update that follows
    if (param.paramno >= 0) tableRemove(ctx, stmt, hash, .{ .int = param.paramno });

    // storage for the parameter, keyed by its canonical name
    const key: driver.ParamKey = if (param.name) |n| .{ .name = n } else .{ .int = param.paramno };
    const pparam = try tableUpdate(stmt, hash, key, param);

    // tell the driver we just created a parameter
    if (stmt.methods.?.param_hook) |hook| {
        if (!try hook(ctx, stmt, pparam, .alloc)) {
            try handleStmtErr(ctx, stmt);
            tableRemove(ctx, stmt, hash, key);
            return false;
        }
    }
    return true;
}

// ==========================================
// execute
// ==========================================

pub fn execute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtExecute(ctx, obj, args);
    var input_params: ?*PhpArray = null;
    if (args.len > 0 and args[0] != .null) {
        if (args[0] != .array) return Args.init(ctx, label(ctx), args).typeError(0, "params", "?array");
        input_params = args[0].array;
    }
    const stmt = try getStmt(ctx);
    try disallowReentrantParamEvent(ctx, stmt);

    if (stmt.executed) if (stmt.methods.?.cursor_closer) |closer| {
        _ = try closer(ctx, stmt);
    };
    stmt.execute_incomplete = true;
    clearErr(stmt);

    if (input_params) |params| {
        if (stmt.bound_params) |t| {
            destroyTable(ctx, stmt, t);
            stmt.bound_params = null;
        }
        VM.retainValue(.{ .array = params });
        defer ctx.vm.releaseValue(.{ .array = params });
        for (params.entries.items) |entry| {
            var param: BoundParam = .{};
            switch (entry.key) {
                .string => |s| {
                    param.name = try stmt.vm.allocator.dupe(u8, s.bytes());
                    param.paramno = -1;
                },
                .int => |i| param.paramno = i,
            }
            param.param_type = driver.PARAM_STR;
            const v = if (entry.ref) |r| r.* else entry.value;
            VM.retainValue(v);
            param.parameter = v;
            if (!try reallyRegisterBoundParam(ctx, param, stmt, true)) return falseOrThrow(ctx);
        }
    }

    var ret = true;
    if (stmt.supports_placeholders == driver.PLACEHOLDER_NONE) {
        // emulated prepares: active_query_string holds the query with the
        // binds expanded and quoted
        if (stmt.active_query_string) |s| {
            s.release();
            stmt.active_query_string = null;
        }
        var out: ?[]u8 = null;
        const r = try sql_parser.parseParams(ctx, stmt, stmt.query_string.?.bytes(), &out);
        if (r == 0) {
            stmt.query_string.?.retain();
            stmt.active_query_string = stmt.query_string;
        } else if (r == -1) {
            return falseOrThrow(ctx);
        } else {
            defer ctx.allocator.free(out.?);
            stmt.active_query_string = try Value.String.create(stmt.vm.allocator, out.?);
        }
    } else if (!try dispatchParamEvent(ctx, stmt, .exec_pre)) {
        try handleStmtErr(ctx, stmt);
        return falseOrThrow(ctx);
    }
    if (try stmt.methods.?.executer(ctx, stmt)) {
        stmt.execute_incomplete = false;
        if (!stmt.executed) {
            // for "big boy" drivers, allocate memory to fetch the results into
            if (stmt.dbh.?.alloc_own_columns and stmt.columns == null) ret = try describeColumns(ctx, stmt);
            stmt.executed = true;
        }
        if (ret and !try dispatchParamEvent(ctx, stmt, .exec_post)) {
            try handleStmtErr(ctx, stmt);
            return falseOrThrow(ctx);
        }
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.scalar(.{ .bool = ret });
    }
    try handleStmtErr(ctx, stmt);
    return falseOrThrow(ctx);
}

// ==========================================
// fetching
// ==========================================

// a LOB column's string as a read-only memory stream (php_stream_memory_open)
fn lobStream(ctx: *NativeContext, bytes: []const u8) RuntimeError!Value {
    const stream = try ctx.callFunction("fopen", &.{ .{ .string = Value.String.borrowed("php://memory") }, .{ .string = Value.String.borrowed("w+b") } });
    if (stream != .resource) return .{ .string = try Value.String.create(ctx.vm.allocator, bytes) };
    VM.retainValue(stream);
    const data = try Value.String.create(ctx.vm.allocator, bytes);
    defer data.release();
    _ = try ctx.callFunction("fwrite", &.{ stream, .{ .string = data } });
    _ = try ctx.callFunction("rewind", &.{stream});
    if (streams.memoryOf(stream.resource)) |m| m.mode = .readonly;
    return stream;
}

// fetch_value: the column's value with the type override and the handle's
// null and stringify rules applied; null and a ValueError for a bad column
pub fn fetchValue(ctx: *NativeContext, stmt: *Stmt, colno: i64, type_override_in: ?i64) RuntimeError!Value {
    if (colno < 0) {
        try throwError(ctx, "ValueError", "Column index must be greater than or equal to 0", .{});
        return .null;
    }
    if (colno >= stmt.column_count) {
        try throwError(ctx, "ValueError", "Invalid column index", .{});
        return .null;
    }
    var dest: Value = .null;
    _ = try stmt.methods.?.get_col(ctx, stmt, @intCast(colno), &dest);
    const dbh = stmt.dbh.?;
    if (dest == .string and dest.string.bytes().len == 0 and dbh.oracle_nulls == driver.NULL_EMPTY_STRING) {
        dest.string.release();
        dest = .null;
    }
    // stringification overrides the type
    const type_override: ?i64 = if (dbh.stringify) driver.PARAM_STR else type_override_in;
    if (type_override) |t| if (dest != .null) {
        switch (t) {
            driver.PARAM_INT => {
                const n = Value.toInt(dest);
                dropValue(ctx.vm, dest);
                dest = .{ .int = n };
            },
            driver.PARAM_BOOL => {
                const b = dest.isTruthy();
                dropValue(ctx.vm, dest);
                dest = .{ .bool = b };
            },
            driver.PARAM_STR => {
                if (dest == .bool and !dest.bool) {
                    // "0" rather than "", as drivers without a boolean type give
                    dest = .{ .string = try Value.String.create(ctx.vm.allocator, "0") };
                } else if (dest == .resource) {
                    const bytes = try streams.copyToMem(ctx, dest.resource, null);
                    defer if (bytes) |b| ctx.allocator.free(b);
                    ctx.vm.releaseValue(dest);
                    dest = .{ .string = try Value.String.create(ctx.vm.allocator, bytes orelse "") };
                } else if (dest != .string) {
                    const text = (try dbh_mod.valueToString(ctx, dest)) orelse "";
                    defer if (text.len > 0) ctx.allocator.free(text);
                    dropValue(ctx.vm, dest);
                    dest = .{ .string = try Value.String.create(ctx.vm.allocator, text) };
                }
            },
            driver.PARAM_NULL => {
                dropValue(ctx.vm, dest);
                dest = .null;
            },
            driver.PARAM_LOB => if (dest == .string) {
                defer dest.string.release();
                dest = try lobStream(ctx, dest.string.bytes());
            },
            else => {},
        }
    };
    if (dest == .null and dbh.oracle_nulls == driver.NULL_TO_STRING) dest = .{ .string = try Value.String.create(ctx.vm.allocator, "") };
    return dest;
}

// do_fetch_common
fn doFetchCommon(ctx: *NativeContext, stmt: *Stmt, ori: i64, offset: i64) RuntimeError!bool {
    if (!stmt.executed or stmt.execute_incomplete) return false;
    if (!try dispatchParamEvent(ctx, stmt, .fetch_pre)) return false;
    if (!try stmt.methods.?.fetcher(ctx, stmt, ori, offset)) return false;
    // some drivers might need to describe the columns now
    if (stmt.columns == null and !try describeColumns(ctx, stmt)) return false;
    if (!try dispatchParamEvent(ctx, stmt, .fetch_post)) return false;
    if (stmt.bound_columns) |bc| {
        // update those bound column variables now
        var i: usize = 0;
        while (i < bc.items.items.len) : (i += 1) {
            const param = bc.items.items[i].param;
            if (param.paramno < 0) continue;
            const cell = param.cell orelse continue;
            const v = try fetchValue(ctx, stmt, param.paramno, param.param_type);
            defer dropValue(ctx.vm, v);
            try ctx.vm.writeReference(cell, v);
        }
    }
    return true;
}

fn arrayKeyOf(ctx: *NativeContext, v: Value) RuntimeError!PhpArray.Key {
    _ = ctx;
    return switch (v) {
        .int => |i| .{ .int = i },
        else => Value.toArrayKey(v),
    };
}

// pdo_do_key_pair_fetch
fn doKeyPairFetch(ctx: *NativeContext, stmt: *Stmt, ori: i64, offset: i64, container: *PhpArray) RuntimeError!bool {
    if (!try doFetchCommon(ctx, stmt, ori, offset)) return false;
    if (stmt.column_count != 2) {
        try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY000", "PDO::FETCH_KEY_PAIR fetch mode requires the result set to contain exactly 2 columns.");
        return false;
    }
    const key = try fetchValue(ctx, stmt, 0, null);
    defer dropValue(ctx.vm, key);
    const val = try fetchValue(ctx, stmt, 1, null);
    defer dropValue(ctx.vm, val);
    if (key == .int) {
        try container.set(ctx.allocator, .{ .int = key.int }, val);
    } else {
        const text = (try dbh_mod.valueToString(ctx, key)) orelse return false;
        defer ctx.allocator.free(text);
        const s = try Value.String.create(ctx.vm.allocator, text);
        defer s.release();
        // zend_symtable_update: a numeric string key is an integer
        try container.set(ctx.allocator, Value.toArrayKey(.{ .string = s }), val);
    }
    return true;
}

// zend_update_property_ex from the scope `scope` (null: the global scope)
fn updateProperty(ctx: *NativeContext, scope: ?[]const u8, obj: *PhpObject, name: []const u8, val: Value) RuntimeError!void {
    const vm = ctx.vm;
    var decl = vm.propertyDeclaration(obj.class_name, name);
    // an ancestor's private property is invisible outside that ancestor: the
    // name is undeclared there (zend_get_property_offset)
    if (decl.declared and decl.visibility == .private and !std.ascii.eqlIgnoreCase(decl.defining_class, obj.class_name)) {
        const in_scope = if (scope) |s| std.ascii.eqlIgnoreCase(s, decl.defining_class) else false;
        if (!in_scope) decl.declared = false;
    }
    if (decl.declared) {
        const accessible = switch (decl.visibility) {
            .public => true,
            .protected => if (scope) |s| vm.isInstanceOf(s, decl.defining_class) or vm.isInstanceOf(decl.defining_class, s) else false,
            .private => if (scope) |s| std.ascii.eqlIgnoreCase(s, decl.defining_class) else false,
        };
        if (!accessible) {
            if (vm.magicApplies(obj, name, .set)) {
                _ = try vm.callMagicProperty(obj, .set, name, val);
                return;
            }
            const vis = if (decl.visibility == .private) "private" else "protected";
            try throwError(ctx, "Error", "Cannot access {s} property {s}::${s}", .{ vis, obj.class_name, name });
            return;
        }
        var v = val;
        if (decl.type_str.len > 0) {
            v = (try vm.propertyTypeAccepts(val, decl.type_str, decl.defining_class, false)) orelse {
                if (pending(ctx)) return;
                const shown = try vm.propertyTypeText(decl.type_str, decl.defining_class);
                try throwError(ctx, "TypeError", "Cannot assign {s} to property {s}::${s} of type {s}", .{ val.valueName(), decl.defining_class, name, shown });
                return;
            };
        }
        try obj.setForScope(ctx.allocator, name, v, decl.defining_class);
        return;
    }
    if (vm.magicApplies(obj, name, .set)) {
        _ = try vm.callMagicProperty(obj, .set, name, val);
        return;
    }
    switch (vm.dynamicPropertyRule(obj)) {
        .allowed => {},
        .forbidden => {
            try throwError(ctx, "Error", "Cannot create dynamic property {s}::${s}", .{ obj.class_name, name });
            return;
        },
        .deprecated => {
            const msg = try std.fmt.allocPrint(ctx.allocator, "Creation of dynamic property {s}::${s} is deprecated", .{ obj.class_name, name });
            defer ctx.allocator.free(msg);
            try vm.raiseError(VM.E_DEPRECATED, msg);
            if (pending(ctx)) return;
        },
    }
    if (obj.getSlotIndex(name) != null) try obj.setDynamic(ctx.allocator, name, val) else try obj.set(ctx.allocator, name, val);
}

// pdo_call_fetch_object_constructor: true when it failed
fn callFetchObjectConstructor(ctx: *NativeContext, ctor_args: ?*PhpArray, obj: *PhpObject) RuntimeError!bool {
    return !try dbh_mod.callConstructor(ctx, obj, ctor_args);
}

// the class's unserialize handler for FETCH_SERIALIZE: a class implementing
// Serializable has one
fn hasUnserialize(vm: *VM, class: []const u8) bool {
    return vm.isInstanceOf(class, "Serializable");
}

// do_fetch: the row in out per `how`; false when there is none or it failed
fn doFetch(ctx: *NativeContext, stmt: *Stmt, how_in: i64, ori: i64, offset: i64, group_key: ?*Value, out: *Value) RuntimeError!bool {
    var how = how_in;
    if (how == driver.FETCH_USE_DEFAULT) how = stmt.default_fetch_type;
    const flags = how & driver.FETCH_FLAGS;
    how = how & ~driver.FETCH_FLAGS;

    if (!try doFetchCommon(ctx, stmt, ori, offset)) return false;

    if (how == driver.FETCH_BOUND) {
        out.* = .{ .bool = true };
        return true;
    }
    if (how == driver.FETCH_LAZY) {
        out.* = .{ .object = try getLazyObject(ctx, stmt) };
        return true;
    }

    // a column fetch is one value fetch
    if (how == driver.FETCH_COLUMN) {
        var colno = stmt.fetch.column;
        if ((flags & (driver.FETCH_GROUP | driver.FETCH_UNIQUE)) != 0 and stmt.fetch.column == -1) colno = 1;
        if (colno < 0) {
            try throwError(ctx, "ValueError", "Column index must be greater than or equal to 0", .{});
            return false;
        }
        if (colno >= stmt.column_count) {
            try throwError(ctx, "ValueError", "Invalid column index", .{});
            return false;
        }
        if (flags == driver.FETCH_GROUP and stmt.fetch.column == -1) {
            out.* = try fetchValue(ctx, stmt, 1, null);
        } else if (flags == driver.FETCH_GROUP and colno != 0) {
            out.* = try fetchValue(ctx, stmt, 0, null);
        } else {
            out.* = try fetchValue(ctx, stmt, colno, null);
        }
        if (group_key) |gk| {
            const k = if (flags == driver.FETCH_GROUP and stmt.fetch.column > 0)
                try fetchValue(ctx, stmt, colno, null)
            else
                try fetchValue(ctx, stmt, 0, null);
            gk.* = try toStringValue(ctx, k);
        }
        return true;
    }

    stmt.in_fetch = true;
    defer stmt.in_fetch = false;
    var ce: ?[]const u8 = null;
    var ctor_arguments: ?*PhpArray = null;
    var column_index: i64 = 0;
    var func_params: std.ArrayListUnmanaged(Value) = .empty;
    defer {
        for (func_params.items) |v| dropValue(ctx.vm, v);
        func_params.deinit(ctx.allocator);
    }
    var result: Value = .null;

    switch (how) {
        driver.FETCH_USE_DEFAULT, driver.FETCH_ASSOC, driver.FETCH_BOTH, driver.FETCH_NUM, driver.FETCH_NAMED => {
            result = .{ .array = try ctx.createArray() };
        },
        driver.FETCH_OBJ => {
            ce = "stdClass";
            result = .{ .object = try ctx.createObject("stdClass") };
        },
        driver.FETCH_CLASS => {
            ce = stmt.fetch.cls_ce;
            if (flags & driver.FETCH_CLASSTYPE != 0) {
                const name_v = try fetchValue(ctx, stmt, column_index, null);
                column_index += 1;
                defer dropValue(ctx.vm, name_v);
                // a name no class has is stdClass; no name keeps the fetch class
                if (name_v == .string) ce = try dbh_mod.lookupClass(ctx, name_v.string.bytes());
                if (pending(ctx)) return false;
                if (ce == null) ce = "stdClass";
            } else if (ce == null) {
                // the fetch flags can come from ATTR_DEFAULT_FETCH_MODE
                try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY000", "No fetch class specified");
                return false;
            }
            ctor_arguments = stmt.fetch.cls_ctor_args;
            if (flags & driver.FETCH_SERIALIZE != 0) {
                if (!hasUnserialize(ctx.vm, ce.?)) {
                    // deprecated, so the message names no class
                    try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY000", "cannot unserialize class");
                    return false;
                }
            } else {
                const made = (try dbh_mod.objectInitEx(ctx, ce.?)) orelse return false;
                result = .{ .object = made };
                if (dbh_mod.constructorOf(ctx.vm, ce.?) != null and (flags & driver.FETCH_PROPS_LATE) != 0) {
                    if (try callFetchObjectConstructor(ctx, ctor_arguments, made)) {
                        dbh_mod.discardObject(ctx.vm, made);
                        return false;
                    }
                }
            }
        },
        driver.FETCH_INTO => {
            const into = stmt.fetch.into orelse {
                try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY000", "No fetch-into object specified.");
                return false;
            };
            result = .{ .object = into };
            // fetching into an object writes from the global scope
            ce = null;
        },
        driver.FETCH_FUNC => {
            if (stmt.fetch.func == .undef) {
                try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "HY000", "No fetch function specified");
                return false;
            }
        },
        else => unreachable,
    }

    if (group_key) |gk| {
        const k = try fetchValue(ctx, stmt, column_index, null);
        gk.* = try toStringValue(ctx, k);
        column_index += 1;
    }

    if (how == driver.FETCH_CLASS and (flags & driver.FETCH_SERIALIZE) != 0) {
        const s = try fetchValue(ctx, stmt, column_index, null);
        defer dropValue(ctx.vm, s);
        const made = (try dbh_mod.objectInitEx(ctx, ce.?)) orelse return false;
        const data: Value = if (s == .string) s else .{ .string = Value.String.borrowed("") };
        _ = ctx.callMethod(made, "unserialize", &.{data}) catch {
            dbh_mod.discardObject(ctx.vm, made);
            return false;
        };
        result = .{ .object = made };
        column_index += 1;
    }

    const in_class_scope = how == driver.FETCH_CLASS or how == driver.FETCH_OBJ;
    while (column_index < stmt.column_count) : (column_index += 1) {
        const val = try fetchValue(ctx, stmt, column_index, null);
        const column_name = columnName(stmt, @intCast(column_index));
        switch (how) {
            driver.FETCH_ASSOC => {
                defer dropValue(ctx.vm, val);
                try symtableUpdate(ctx, result.array, column_name, val);
            },
            driver.FETCH_USE_DEFAULT, driver.FETCH_BOTH => {
                defer dropValue(ctx.vm, val);
                try symtableUpdate(ctx, result.array, column_name, val);
                // zend_hash_index_add: an existing index is kept
                if (!result.array.contains(.{ .int = column_index })) try result.array.set(ctx.allocator, .{ .int = column_index }, val);
            },
            driver.FETCH_NAMED => {
                defer dropValue(ctx.vm, val);
                const key = try Value.String.create(ctx.vm.allocator, column_name);
                defer key.release();
                if (result.array.getPtr(.{ .string = key })) |entry| {
                    if (entry.value != .array) {
                        const arr = try ctx.createArray();
                        try arr.append(ctx.allocator, entry.value);
                        try arr.append(ctx.allocator, val);
                        try result.array.set(ctx.allocator, .{ .string = key }, .{ .array = arr });
                    } else {
                        try entry.value.array.append(ctx.allocator, val);
                    }
                } else {
                    try result.array.set(ctx.allocator, .{ .string = key }, val);
                }
            },
            driver.FETCH_NUM => {
                defer dropValue(ctx.vm, val);
                try result.array.append(ctx.allocator, val);
            },
            driver.FETCH_CLASS, driver.FETCH_OBJ, driver.FETCH_INTO => {
                defer dropValue(ctx.vm, val);
                try updateProperty(ctx, if (in_class_scope) ce else null, result.object, column_name, val);
                if (pending(ctx)) {
                    if (how != driver.FETCH_INTO) dbh_mod.discardObject(ctx.vm, result.object);
                    return false;
                }
            },
            driver.FETCH_FUNC => try func_params.append(ctx.allocator, val),
            else => unreachable,
        }
    }

    // run the constructor if not already run and not unserialized
    if (how == driver.FETCH_CLASS and dbh_mod.constructorOf(ctx.vm, ce.?) != null and (flags & (driver.FETCH_PROPS_LATE | driver.FETCH_SERIALIZE)) == 0) {
        if (try callFetchObjectConstructor(ctx, ctor_arguments, result.object)) {
            dbh_mod.discardObject(ctx.vm, result.object);
            return false;
        }
    } else if (how == driver.FETCH_FUNC) {
        const r = ctx.invokeCallable(stmt.fetch.func, func_params.items) catch return false;
        // the result is the call's to drop: a string takes a reference of
        // our own, as fetchValue's do
        if (r == .string) r.string.retain();
        out.* = r;
        return true;
    }
    out.* = result;
    return true;
}

fn symtableUpdate(ctx: *NativeContext, arr: *PhpArray, name: []const u8, val: Value) RuntimeError!void {
    const key = try Value.String.create(ctx.vm.allocator, name);
    defer key.release();
    try arr.set(ctx.allocator, Value.toArrayKey(.{ .string = key }), val);
}

// convert_to_string on a group key; consumes v
fn toStringValue(ctx: *NativeContext, v: Value) RuntimeError!Value {
    if (v == .string) return v;
    defer dropValue(ctx.vm, v);
    const text = (try dbh_mod.valueToString(ctx, v)) orelse return .{ .string = try Value.String.create(ctx.vm.allocator, "") };
    defer ctx.allocator.free(text);
    return .{ .string = try Value.String.create(ctx.vm.allocator, text) };
}

// pdo_verify_fetch_mode
fn verifyFetchMode(ctx: *NativeContext, default_mode_and_flags: i64, mode_and_flags: i64, mode_arg_num: u32, fetch_all: bool) RuntimeError!bool {
    if (mode_and_flags < 0 or mode_and_flags >= driver.FIRST_INVALID_FLAG) {
        try dbh_mod.argumentValueError(ctx, mode_arg_num, "must be a bitmask of PDO::FETCH_* constants", .{});
        return false;
    }
    var flags = mode_and_flags & driver.FETCH_FLAGS;
    var mode = mode_and_flags & ~driver.FETCH_FLAGS;
    if (mode == driver.FETCH_USE_DEFAULT) {
        flags = default_mode_and_flags & driver.FETCH_FLAGS;
        mode = default_mode_and_flags & ~driver.FETCH_FLAGS;
    }
    if (flags != 0) {
        const has_class_flags = (flags & (driver.FETCH_CLASSTYPE | driver.FETCH_PROPS_LATE | driver.FETCH_SERIALIZE)) != 0;
        if (has_class_flags and mode != driver.FETCH_CLASS) {
            try dbh_mod.argumentValueError(ctx, mode_arg_num, "cannot use PDO::FETCH_CLASSTYPE, PDO::FETCH_PROPS_LATE, or PDO::FETCH_SERIALIZE fetch flags with a fetch mode other than PDO::FETCH_CLASS", .{});
            return false;
        }
        if (flags & driver.FETCH_SERIALIZE != 0) {
            try dbh_mod.docref(ctx, VM.E_DEPRECATED, "The PDO::FETCH_SERIALIZE mode is deprecated", .{});
            if (pending(ctx)) return false;
        }
    }
    switch (mode) {
        driver.FETCH_FUNC => {
            if (!fetch_all) {
                try dbh_mod.argumentValueError(ctx, mode_arg_num, "PDO::FETCH_FUNC can only be used with PDOStatement::fetchAll()", .{});
                return false;
            }
            return true;
        },
        driver.FETCH_LAZY => {
            if (fetch_all) {
                try dbh_mod.argumentValueError(ctx, mode_arg_num, "PDO::FETCH_LAZY cannot be used with PDOStatement::fetchAll()", .{});
                return false;
            }
            return true;
        },
        driver.FETCH_INTO => {
            if (fetch_all) {
                try dbh_mod.argumentValueError(ctx, mode_arg_num, "PDO::FETCH_INTO cannot be used with PDOStatement::fetchAll()", .{});
                return false;
            }
            return true;
        },
        driver.FETCH_ASSOC, driver.FETCH_NUM, driver.FETCH_BOTH, driver.FETCH_OBJ, driver.FETCH_BOUND, driver.FETCH_COLUMN, driver.FETCH_CLASS, driver.FETCH_NAMED, driver.FETCH_KEY_PAIR => return true,
        else => {
            try dbh_mod.argumentValueError(ctx, mode_arg_num, "must be a bitmask of PDO::FETCH_* constants", .{});
            return false;
        },
    }
}

pub fn fetch(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtFetch(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const how = try a.optLong(0, "mode", driver.FETCH_USE_DEFAULT);
    const ori = try a.optLong(1, "cursorOrientation", driver.FETCH_ORI_NEXT);
    const off = try a.optLong(2, "cursorOffset", 0);
    const stmt = try getStmt(ctx);
    clearErr(stmt);
    if (!try verifyFetchMode(ctx, stmt.default_fetch_type, how, 1, false)) return error.RuntimeError;

    if ((how & ~driver.FETCH_FLAGS) == driver.FETCH_KEY_PAIR) {
        const arr = try ctx.createArray();
        if (!try doKeyPairFetch(ctx, stmt, ori, off, arr)) {
            try handleStmtErr(ctx, stmt);
            return falseOrThrow(ctx);
        }
        return NativeResult.borrowed(.{ .array = arr });
    }
    var out: Value = .null;
    if (!try doFetch(ctx, stmt, how, ori, off, null, &out)) {
        try handleStmtErr(ctx, stmt);
        return falseOrThrow(ctx);
    }
    if (pending(ctx)) {
        dropValue(ctx.vm, out);
        return error.RuntimeError;
    }
    return resultOf(out);
}

pub fn fetchObject(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtFetchObject(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    var ce: ?[]const u8 = null;
    if (args.len > 0 and args[0] != .null) {
        const name = try a.strAs(0, "class", "?string");
        ce = (try dbh_mod.lookupClass(ctx, name)) orelse {
            if (pending(ctx)) return error.RuntimeError;
            return a.typeError(0, "class", "a valid class name, " ++ "");
        };
    }
    var ctor_args: ?*PhpArray = null;
    if (args.len > 1) {
        if (args[1] != .array) return a.typeError(1, "constructorArgs", "array");
        ctor_args = args[1].array;
    }
    const stmt = try getStmt(ctx);
    clearErr(stmt);
    const old_ce = stmt.fetch.cls_ce;
    const old_ctor_args = stmt.fetch.cls_ctor_args;
    const class = ce orelse "stdClass";
    if (ctor_args) |ca| if (ca.entries.items.len > 0 and dbh_mod.constructorOf(ctx.vm, class) == null) {
        try dbh_mod.argumentValueError(ctx, 2, "must be empty when class provided in argument #1 ($class) does not have a constructor", .{});
        return error.RuntimeError;
    };
    stmt.fetch.cls_ce = class;
    stmt.fetch.cls_ctor_args = ctor_args;
    defer {
        stmt.fetch.cls_ce = old_ce;
        stmt.fetch.cls_ctor_args = old_ctor_args;
    }
    var out: Value = .null;
    if (!try doFetch(ctx, stmt, driver.FETCH_CLASS, driver.FETCH_ORI_NEXT, 0, null, &out)) {
        try handleStmtErr(ctx, stmt);
        return falseOrThrow(ctx);
    }
    return resultOf(out);
}

pub fn fetchColumn(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtFetchColumn(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const col_n = try a.optLong(0, "column", 0);
    const stmt = try getStmt(ctx);
    clearErr(stmt);
    if (!try doFetchCommon(ctx, stmt, driver.FETCH_ORI_NEXT, 0)) {
        try handleStmtErr(ctx, stmt);
        return falseOrThrow(ctx);
    }
    const v = try fetchValue(ctx, stmt, col_n, null);
    if (pending(ctx)) {
        dropValue(ctx.vm, v);
        return error.RuntimeError;
    }
    return resultOf(v);
}

// pdo_get_fcc_from_zval
fn fccFromZval(ctx: *NativeContext, callable: ?Value) RuntimeError!bool {
    const c = callable orelse {
        try dbh_mod.argumentTypeError(ctx, 2, "must be a callable, null given", .{});
        return false;
    };
    const callables = @import("../../runtime/callables.zig");
    switch (try callables.resolveCallback(ctx.vm, c, .{})) {
        .callee => return true,
        .failure => |failure| {
            if (pending(ctx)) return false;
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            defer buf.deinit(ctx.allocator);
            try callables.writeReason(failure, &buf, ctx.allocator);
            try throwError(ctx, "TypeError", "{s}", .{buf.items});
            return false;
        },
    }
}

pub fn fetchAll(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtFetchAll(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    var how = try a.optLong(0, "mode", driver.FETCH_USE_DEFAULT);
    const arg2: ?Value = if (args.len > 1 and args[1] != .null) args[1] else null;
    var ctor_args: ?*PhpArray = null;
    if (args.len > 2 and args[2] != .null) {
        if (args[2] != .array) {
            try throwError(ctx, "TypeError", "{s}(): Argument #3 must be of type ?array, {s} given", .{ label(ctx), args[2].valueName() });
            return error.RuntimeError;
        }
        ctor_args = args[2].array;
    }
    if (args.len > 3) {
        try dbh_mod.argumentCountError(ctx, "{s}() expects at most 3 arguments, {d} given", .{ label(ctx), args.len });
        return error.RuntimeError;
    }
    const stmt = try getStmt(ctx);
    if (!try verifyFetchMode(ctx, stmt.default_fetch_type, how, 1, true)) return error.RuntimeError;

    var fetch_mode = how & ~driver.FETCH_FLAGS;
    var flags = how & driver.FETCH_FLAGS;
    const old_ce = stmt.fetch.cls_ce;
    const old_ctor_args = stmt.fetch.cls_ctor_args;
    const old_func = stmt.fetch.func;

    switch (fetch_mode) {
        driver.FETCH_CLASS => {
            var fetch_class: []const u8 = "stdClass";
            if (arg2) |v| {
                if (v != .string) {
                    try dbh_mod.argumentTypeError(ctx, 2, "must be of type string, {s} given", .{v.valueName()});
                    return error.RuntimeError;
                }
                fetch_class = (try dbh_mod.lookupClass(ctx, v.string.bytes())) orelse {
                    if (pending(ctx)) return error.RuntimeError;
                    try dbh_mod.argumentTypeError(ctx, 2, "must be a valid class", .{});
                    return error.RuntimeError;
                };
            }
            if (ctor_args) |ca| if (ca.entries.items.len > 0) {
                if (dbh_mod.constructorOf(ctx.vm, fetch_class) == null) {
                    try dbh_mod.argumentValueError(ctx, 3, "must be empty when class provided in argument #2 ($class) does not have a constructor", .{});
                    return error.RuntimeError;
                }
                stmt.fetch.cls_ctor_args = ca;
            };
            stmt.fetch.cls_ce = fetch_class;
        },
        driver.FETCH_FUNC => {
            if (args.len != 2) {
                try dbh_mod.argumentCountError(ctx, "{s}() expects exactly 2 argument for PDO::FETCH_FUNC, {d} given", .{ label(ctx), args.len });
                return error.RuntimeError;
            }
            if (!try fccFromZval(ctx, arg2)) return error.RuntimeError;
            stmt.fetch.func = arg2.?;
        },
        driver.FETCH_COLUMN => {
            if (args.len > 2) {
                try dbh_mod.argumentCountError(ctx, "{s}() expects at most 2 argument for the fetch mode provided, {d} given", .{ label(ctx), args.len });
                return error.RuntimeError;
            }
            if (arg2) |v| {
                if (v != .int) {
                    try dbh_mod.argumentTypeError(ctx, 2, "must be of type int, {s} given", .{v.valueName()});
                    return error.RuntimeError;
                }
                if (v.int < 0) {
                    try dbh_mod.argumentValueError(ctx, 2, "must be greater than or equal to 0", .{});
                    return error.RuntimeError;
                }
                stmt.fetch.column = v.int;
            } else {
                stmt.fetch.column = if (flags & (driver.FETCH_GROUP | driver.FETCH_UNIQUE) != 0) -1 else 0;
            }
        },
        else => if (args.len > 1) {
            try dbh_mod.argumentCountError(ctx, "{s}() expects exactly 1 argument for the fetch mode provided, {d} given", .{ label(ctx), args.len });
            return error.RuntimeError;
        },
    }
    // the defaults FETCH_CLASS and FETCH_FUNC changed come back
    defer {
        stmt.fetch.cls_ce = old_ce;
        stmt.fetch.cls_ctor_args = old_ctor_args;
        stmt.fetch.func = old_func;
    }

    if (fetch_mode == driver.FETCH_USE_DEFAULT) {
        flags |= stmt.default_fetch_type & driver.FETCH_FLAGS;
        fetch_mode = stmt.default_fetch_type & ~driver.FETCH_FLAGS;
        how = fetch_mode | flags;
    }
    clearErr(stmt);

    const result = try ctx.createArray();
    if (fetch_mode == driver.FETCH_KEY_PAIR) {
        while (try doKeyPairFetch(ctx, stmt, driver.FETCH_ORI_NEXT, 0, result)) {}
        try handleStmtErr(ctx, stmt);
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.borrowed(.{ .array = result });
    }

    var data: Value = .null;
    if ((flags & driver.FETCH_GROUP) != 0 or (flags & driver.FETCH_UNIQUE) != 0) {
        var group_key: Value = .null;
        while (try doFetch(ctx, stmt, how | flags, driver.FETCH_ORI_NEXT, 0, &group_key, &data)) {
            defer dropValue(ctx.vm, group_key);
            defer dropValue(ctx.vm, data);
            const key = Value.toArrayKey(group_key);
            if ((flags & driver.FETCH_UNIQUE) == driver.FETCH_UNIQUE) {
                try result.set(ctx.allocator, key, data);
            } else {
                const group = result.get(key);
                if (group == .array) {
                    try group.array.append(ctx.allocator, data);
                } else {
                    const fresh = try ctx.createArray();
                    try fresh.append(ctx.allocator, data);
                    try result.set(ctx.allocator, key, .{ .array = fresh });
                }
            }
        }
    } else {
        while (try doFetch(ctx, stmt, how, driver.FETCH_ORI_NEXT, 0, null, &data)) {
            defer dropValue(ctx.vm, data);
            try result.append(ctx.allocator, data);
            if (pending(ctx)) break;
        }
    }

    if (!driver.isErrNone(&stmt.error_code)) {
        try dbh_mod.handleError(ctx, stmt.dbh.?, stmt);
        if (pending(ctx)) return error.RuntimeError;
        return NativeResult.borrowed(.{ .array = try ctx.createArray() });
    }
    if (pending(ctx)) return error.RuntimeError;
    return NativeResult.borrowed(.{ .array = result });
}

// register_bound_param: bindParam (is_param) and bindColumn
fn registerBoundParam(ctx: *NativeContext, args: []const Value, is_param: bool) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return NativeResult.scalar(.{ .bool = true });
    const a = Args.init(ctx, label(ctx), args);
    var param: BoundParam = .{};
    const first_name = if (is_param) "param" else "column";
    var name: ?[]const u8 = null;
    switch (args[0]) {
        .string => |s| name = s.bytes(),
        .int => |i| param.paramno = i,
        else => if (args[0] == .float or args[0] == .bool or (args[0] == .null and !ctx.vm.topFrameStrict())) {
            param.paramno = try a.longAs(0, first_name, "string|int");
        } else return a.typeError(0, first_name, "string|int"),
    }
    const param_type = try a.optLong(2, "type", driver.PARAM_STR);
    param.max_value_len = try a.optLong(3, "maxLength", 0);
    const driver_params: ?Value = if (args.len > 4 and args[4] != .null) args[4] else null;

    const stmt = try getStmt(ctx);
    try disallowReentrantParamEvent(ctx, stmt);
    param.param_type = @as(i32, @truncate(param_type));

    if (name) |n| {
        if (n.len == 0) {
            try dbh_mod.argumentValueError(ctx, 1, "must not be empty", .{});
            return error.RuntimeError;
        }
        param.paramno = -1;
        param.name = try stmt.vm.allocator.dupe(u8, n);
    } else if (param.paramno > 0) {
        param.paramno -= 1;
    } else {
        try dbh_mod.argumentValueError(ctx, 1, "must be greater than or equal to 1", .{});
        return error.RuntimeError;
    }

    if (driver_params) |dp| {
        VM.retainValue(dp);
        param.driver_params = dp;
    }
    // the variable itself, by reference
    if (try ctx.vm.retainNativeArgCell(1, args.len)) |cell| {
        param.cell = cell;
    } else {
        VM.retainValue(args[1]);
        param.parameter = args[1];
    }
    if (!try reallyRegisterBoundParam(ctx, param, stmt, is_param)) return falseOrThrow(ctx);
    return NativeResult.scalar(.{ .bool = true });
}

pub fn bindParam(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return registerBoundParam(ctx, args, true);
}

pub fn bindColumn(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return registerBoundParam(ctx, args, false);
}

pub fn bindValue(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return NativeResult.scalar(.{ .bool = true });
    const a = Args.init(ctx, label(ctx), args);
    var param: BoundParam = .{};
    var name: ?[]const u8 = null;
    switch (args[0]) {
        .string => |s| name = s.bytes(),
        .int => |i| param.paramno = i,
        else => if (args[0] == .float or args[0] == .bool or (args[0] == .null and !ctx.vm.topFrameStrict())) {
            param.paramno = try a.longAs(0, "param", "string|int");
        } else return a.typeError(0, "param", "string|int"),
    }
    const param_type = try a.optLong(2, "type", driver.PARAM_STR);
    const stmt = try getStmt(ctx);
    try disallowReentrantParamEvent(ctx, stmt);
    param.param_type = @as(i32, @truncate(param_type));
    if (name) |n| {
        if (n.len == 0) {
            try dbh_mod.argumentValueError(ctx, 1, "must not be empty", .{});
            return error.RuntimeError;
        }
        param.paramno = -1;
        param.name = try stmt.vm.allocator.dupe(u8, n);
    } else if (param.paramno > 0) {
        param.paramno -= 1;
    } else {
        try dbh_mod.argumentValueError(ctx, 1, "must be greater than or equal to 1", .{});
        return error.RuntimeError;
    }
    VM.retainValue(args[1]);
    param.parameter = args[1];
    if (!try reallyRegisterBoundParam(ctx, param, stmt, true)) return falseOrThrow(ctx);
    return NativeResult.scalar(.{ .bool = true });
}

pub fn rowCount(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtRowCount(obj);
    const stmt = try getStmt(ctx);
    return NativeResult.scalar(.{ .int = stmt.row_count });
}

pub fn errorCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.errorCode(obj);
    const stmt = try getStmt(ctx);
    if (stmt.error_code[0] == 0) return NativeResult.scalar(.null);
    return NativeResult.copyString(ctx.allocator, driver.errorText(&stmt.error_code));
}

pub fn errorInfo(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtErrorInfo(ctx, obj);
    const stmt = try getStmt(ctx);
    const arr = try ctx.createArray();
    try arr.appendCopiedString(ctx.allocator, driver.errorText(&stmt.error_code));
    if (!driver.isErrNone(&stmt.error_code)) {
        if (stmt.dbh.?.methods.?.fetch_err) |f| try f(ctx, stmt.dbh.?, stmt, arr);
    }
    while (arr.entries.items.len < 3) try arr.append(ctx.allocator, .null);
    return NativeResult.borrowed(.{ .array = arr });
}

pub fn setAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const a = Args.init(ctx, label(ctx), args);
    const attr = try a.long(0, "attribute");
    const value = args[1];
    const stmt = try getStmt(ctx);
    const set_attribute = stmt.methods.?.set_attribute orelse {
        try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "IM001", "This driver doesn't support setting attributes");
        return falseOrThrow(ctx);
    };
    clearErr(stmt);
    if (try set_attribute(ctx, stmt, attr, value)) return NativeResult.scalar(.{ .bool = true });
    if (pending(ctx)) return error.RuntimeError;
    try handleStmtErr(ctx, stmt);
    return falseOrThrow(ctx);
}

// generic_stmt_attr_get
fn genericAttrGet(stmt: *Stmt, attr: i64) ?Value {
    if (attr == driver.ATTR_EMULATE_PREPARES) return .{ .bool = stmt.supports_placeholders == driver.PLACEHOLDER_NONE };
    return null;
}

pub fn getAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const a = Args.init(ctx, label(ctx), args);
    const attr = try a.long(0, "name");
    const stmt = try getStmt(ctx);
    const get_attribute = stmt.methods.?.get_attribute orelse {
        if (genericAttrGet(stmt, attr)) |v| return NativeResult.scalar(v);
        try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "IM001", "This driver doesn't support getting attributes");
        return falseOrThrow(ctx);
    };
    clearErr(stmt);
    var out: Value = .null;
    switch (try get_attribute(ctx, stmt, attr, &out)) {
        -1 => {
            try handleStmtErr(ctx, stmt);
            return falseOrThrow(ctx);
        },
        0 => {
            if (pending(ctx)) return error.RuntimeError;
            if (genericAttrGet(stmt, attr)) |v| return NativeResult.scalar(v);
            try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "IM001", "driver doesn't support getting that attribute");
            return falseOrThrow(ctx);
        },
        else => return resultOf(out),
    }
}

pub fn columnCount(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtColumnCount(obj);
    const stmt = try getStmt(ctx);
    return NativeResult.scalar(.{ .int = stmt.column_count });
}

pub fn getColumnMeta(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return NativeResult.scalar(.{ .bool = false });
    const a = Args.init(ctx, label(ctx), args);
    const colno = try a.long(0, "column");
    const stmt = try getStmt(ctx);
    if (colno < 0) {
        try dbh_mod.argumentValueError(ctx, 1, "must be greater than or equal to 0", .{});
        return error.RuntimeError;
    }
    const meta_fn = stmt.methods.?.get_column_meta orelse {
        try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "IM001", "driver doesn't support meta data");
        return falseOrThrow(ctx);
    };
    clearErr(stmt);
    const meta = try ctx.createArray();
    if (!try meta_fn(ctx, stmt, colno, meta)) {
        try handleStmtErr(ctx, stmt);
        return falseOrThrow(ctx);
    }
    if (stmt.columns == null or colno >= stmt.column_count) {
        try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "07009", "invalid column index");
        return falseOrThrow(ctx);
    }
    // add stock items
    const col = stmt.columns.?[@intCast(colno)];
    try meta.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("name") }, col.name);
    try meta.set(ctx.allocator, .{ .string = Value.String.borrowed("len") }, .{ .int = col.maxlen });
    try meta.set(ctx.allocator, .{ .string = Value.String.borrowed("precision") }, .{ .int = @bitCast(col.precision) });
    return NativeResult.borrowed(.{ .array = meta });
}

// pdo_stmt_free_default_fetch_mode
fn freeDefaultFetchMode(stmt: *Stmt) void {
    const vm = stmt.vm;
    const mode = stmt.default_fetch_type & ~driver.FETCH_FLAGS;
    if (mode == driver.FETCH_INTO) {
        if (stmt.fetch.into) |o| vm.releaseValue(.{ .object = o });
    } else if (mode == driver.FETCH_CLASS) {
        if (stmt.fetch.cls_ctor_args) |ca| vm.releaseValue(.{ .array = ca });
    }
    stmt.fetch = .{};
}

// pdo_stmt_setup_fetch_mode: args are the variadic arguments after the mode
pub fn setupFetchMode(ctx: *NativeContext, stmt: *Stmt, mode: i64, mode_arg_num: u32, args: []const Value) RuntimeError!bool {
    const arg1_arg_num = mode_arg_num + 1;
    const constructor_arg_num = mode_arg_num + 2;
    const total_num_args = mode_arg_num + @as(u32, @intCast(args.len));
    const fetch_type = mode & ~driver.FETCH_FLAGS;
    const flags = mode & driver.FETCH_FLAGS;
    var fetch_column: i64 = 0;
    var fetch_class: ?[]const u8 = null;
    var fetch_ctor_args: ?*PhpArray = null;
    var fetch_into: ?*PhpObject = null;

    if (!try verifyFetchMode(ctx, stmt.dbh.?.default_fetch_type, mode, mode_arg_num, false)) return false;

    switch (fetch_type) {
        driver.FETCH_USE_DEFAULT, driver.FETCH_LAZY, driver.FETCH_ASSOC, driver.FETCH_NUM, driver.FETCH_BOTH, driver.FETCH_OBJ, driver.FETCH_BOUND, driver.FETCH_NAMED, driver.FETCH_KEY_PAIR => {
            if (args.len != 0) {
                try dbh_mod.argumentCountError(ctx, "{s}() expects exactly {d} arguments for the fetch mode provided, {d} given", .{ label(ctx), mode_arg_num, total_num_args });
                return false;
            }
        },
        driver.FETCH_COLUMN => {
            if (args.len != 1) {
                try dbh_mod.argumentCountError(ctx, "{s}() expects exactly {d} arguments for the fetch mode provided, {d} given", .{ label(ctx), arg1_arg_num, total_num_args });
                return false;
            }
            if (args[0] != .int) {
                try dbh_mod.argumentTypeError(ctx, arg1_arg_num, "must be of type int, {s} given", .{args[0].valueName()});
                return false;
            }
            if (args[0].int < 0) {
                try dbh_mod.argumentValueError(ctx, arg1_arg_num, "must be greater than or equal to 0", .{});
                return false;
            }
            fetch_column = args[0].int;
        },
        driver.FETCH_CLASS => {
            // the class name comes from the first column
            if ((flags & driver.FETCH_CLASSTYPE) == driver.FETCH_CLASSTYPE) {
                if (args.len != 0) {
                    try dbh_mod.argumentCountError(ctx, "{s}() expects exactly {d} arguments for the fetch mode provided, {d} given", .{ label(ctx), mode_arg_num, total_num_args });
                    return false;
                }
            } else {
                if (args.len == 0) {
                    try dbh_mod.argumentCountError(ctx, "{s}() expects at least {d} arguments for the fetch mode provided, {d} given", .{ label(ctx), arg1_arg_num, total_num_args });
                    return false;
                }
                // constructor_arguments can be null/not passed
                if (args.len > 2) {
                    try dbh_mod.argumentCountError(ctx, "{s}() expects at most {d} arguments for the fetch mode provided, {d} given", .{ label(ctx), constructor_arg_num, total_num_args });
                    return false;
                }
                if (args[0] != .string) {
                    try dbh_mod.argumentTypeError(ctx, arg1_arg_num, "must be of type string, {s} given", .{args[0].valueName()});
                    return false;
                }
                const cep = (try dbh_mod.lookupClass(ctx, args[0].string.bytes())) orelse {
                    if (pending(ctx)) return false;
                    try dbh_mod.argumentTypeError(ctx, arg1_arg_num, "must be a valid class", .{});
                    return false;
                };
                if (args.len == 2) {
                    if (args[1] != .null and args[1] != .array) {
                        try dbh_mod.argumentTypeError(ctx, constructor_arg_num, "must be of type ?array, {s} given", .{args[1].valueName()});
                        return false;
                    }
                    if (args[1] == .array and args[1].array.entries.items.len > 0) {
                        if (dbh_mod.constructorOf(ctx.vm, cep) == null) {
                            try dbh_mod.argumentValueError(ctx, 3, "must be empty when class provided in argument #2 ($class) does not have a constructor", .{});
                            return false;
                        }
                        fetch_ctor_args = args[1].array;
                    }
                }
                fetch_class = cep;
            }
        },
        driver.FETCH_INTO => {
            if (total_num_args != arg1_arg_num) {
                try dbh_mod.argumentCountError(ctx, "{s}() expects exactly {d} arguments for the fetch mode provided, {d} given", .{ label(ctx), arg1_arg_num, total_num_args });
                return false;
            }
            if (args[0] != .object) {
                try dbh_mod.argumentTypeError(ctx, arg1_arg_num, "must be of type object, {s} given", .{args[0].valueName()});
                return false;
            }
            fetch_into = args[0].object;
        },
        else => {
            try dbh_mod.argumentValueError(ctx, mode_arg_num, "must be one of the PDO::FETCH_* constants", .{});
            return false;
        },
    }

    var old_into: ?*PhpObject = null;
    var old_ctor_args: ?*PhpArray = null;
    if ((stmt.default_fetch_type & ~driver.FETCH_FLAGS) == driver.FETCH_INTO) {
        old_into = stmt.fetch.into;
    } else if ((stmt.default_fetch_type & ~driver.FETCH_FLAGS) == driver.FETCH_CLASS) {
        old_ctor_args = stmt.fetch.cls_ctor_args;
    }
    stmt.fetch = .{};
    switch (fetch_type) {
        driver.FETCH_COLUMN => stmt.fetch.column = fetch_column,
        driver.FETCH_CLASS => {
            stmt.fetch.cls_ce = fetch_class;
            if (fetch_ctor_args) |ca| {
                VM.retainValue(.{ .array = ca });
                stmt.fetch.cls_ctor_args = ca;
            }
        },
        driver.FETCH_INTO => {
            VM.retainValue(.{ .object = fetch_into.? });
            stmt.fetch.into = fetch_into;
        },
        else => {},
    }
    stmt.default_fetch_type = if (fetch_type == driver.FETCH_USE_DEFAULT) stmt.dbh.?.default_fetch_type else mode;
    if (old_into) |o| ctx.vm.releaseValue(.{ .object = o });
    if (old_ctor_args) |ca| ctx.vm.releaseValue(.{ .array = ca });
    return true;
}

pub fn setFetchMode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtSetFetchMode(ctx, obj, args);
    const a = Args.init(ctx, label(ctx), args);
    const fetch_mode = try a.long(0, "mode");
    const stmt = try getStmt(ctx);
    if (stmt.in_fetch) {
        try throwError(ctx, "Error", "Cannot change default fetch mode while fetching", .{});
        return error.RuntimeError;
    }
    if (!try setupFetchMode(ctx, stmt, fetch_mode, 1, args[1..])) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = true });
}

// pdo_stmt_do_next_rowset
fn doNextRowset(ctx: *NativeContext, stmt: *Stmt) RuntimeError!bool {
    resetColumns(stmt);
    if (!try stmt.methods.?.next_rowset.?(ctx, stmt)) {
        // reallocate columns on the next execute
        stmt.executed = false;
        return false;
    }
    _ = try describeColumns(ctx, stmt);
    return true;
}

pub fn nextRowset(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return NativeResult.scalar(.{ .bool = false });
    const stmt = try getStmt(ctx);
    if (stmt.methods.?.next_rowset == null) {
        try dbh_mod.raiseImplError(ctx, stmt.dbh.?, stmt, "IM001", "driver does not support multiple rowsets");
        return falseOrThrow(ctx);
    }
    clearErr(stmt);
    if (!try doNextRowset(ctx, stmt)) {
        try handleStmtErr(ctx, stmt);
        return falseOrThrow(ctx);
    }
    return NativeResult.scalar(.{ .bool = true });
}

pub fn closeCursor(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return legacy.stmtCloseCursor(ctx, obj);
    const stmt = try getStmt(ctx);
    try disallowReentrantParamEvent(ctx, stmt);
    const closer = stmt.methods.?.cursor_closer orelse {
        // emulate it by fetching and discarding rows
        while (true) {
            while (try stmt.methods.?.fetcher(ctx, stmt, driver.FETCH_ORI_NEXT, 0)) {}
            if (stmt.methods.?.next_rowset == null) break;
            if (!try doNextRowset(ctx, stmt)) break;
        }
        stmt.executed = false;
        return NativeResult.scalar(.{ .bool = true });
    };
    clearErr(stmt);
    if (!try closer(ctx, stmt)) {
        try handleStmtErr(ctx, stmt);
        return falseOrThrow(ctx);
    }
    stmt.executed = false;
    return NativeResult.scalar(.{ .bool = true });
}

pub fn debugDumpParams(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (legacy.owns(obj)) return NativeResult.scalar(.null);
    const stmt = try getStmt(ctx);
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(ctx.allocator);
    const w = &out;
    const a = ctx.allocator;
    const qs = stmt.query_string.?.bytes();
    try w.print(a, "SQL: [{d}] {s}\n", .{ qs.len, qs });
    // the parsed SQL with emulated prepares; PDO::query() leaves them equal
    if (stmt.active_query_string) |aq| if (aq.owner != stmt.query_string.?.owner or aq.bytes().ptr != qs.ptr) {
        try w.print(a, "Sent SQL: [{d}] {s}\n", .{ aq.bytes().len, aq.bytes() });
    };
    const params = stmt.bound_params;
    try w.print(a, "Params:  {d}\n", .{if (params) |p| p.count() else 0});
    if (params) |p| for (p.items.items) |e| {
        switch (e.key) {
            .name => |n| try w.print(a, "Key: Name: [{d}] {s}\n", .{ n.len, n }),
            .int => |i| try w.print(a, "Key: Position #{d}:\n", .{i}),
        }
        const name = e.param.name orelse "";
        try w.print(a, "paramno={d}\nname=[{d}] \"{s}\"\nis_param={d}\nparam_type={d}\n", .{ e.param.paramno, name.len, name, @intFromBool(e.param.is_param), e.param.param_type });
    };
    try ctx.vm.output.appendSlice(ctx.allocator, out.items);
    return NativeResult.scalar(.null);
}

pub fn getIterator(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = thisObj(ctx) orelse return NativeResult.scalar(.null);
    const it = try @import("../spl_fixedarray.zig").internalIterator(ctx, obj);
    // the iterator is made as php's get_iterator makes it: the first row
    // is fetched now
    if (!try iterBegin(ctx, obj, it)) return error.RuntimeError;
    return NativeResult.borrowed(.{ .object = it });
}

// ==========================================
// the statement's iterator (pdo_stmt_iter_*), state on a holder object:
// the loop's marker, or the InternalIterator getIterator() made
// ==========================================

const iter_ahead = "__pdo_ahead";
const iter_key = "__pdo_key";

fn dropAhead(ctx: *NativeContext, holder: *PhpObject) void {
    if (holder.removeProperty(ctx.allocator, iter_ahead)) |old| ctx.vm.releaseValue(old);
}

fn iterFetchAhead(ctx: *NativeContext, obj: *PhpObject, holder: *PhpObject) RuntimeError!void {
    if (legacy.owns(obj)) {
        const row = try legacy.iterFetch(ctx, obj);
        if (row) |r| {
            try holder.set(ctx.allocator, iter_ahead, r);
            try holder.set(ctx.allocator, iter_key, .{ .int = holder.get(iter_key).toInt() + 1 });
        } else {
            dropAhead(ctx, holder);
            try holder.set(ctx.allocator, iter_key, .{ .int = -1 });
        }
        return;
    }
    const stmt = driver.stmtOf(obj).?;
    var out: Value = .null;
    if (!try doFetch(ctx, stmt, driver.FETCH_USE_DEFAULT, driver.FETCH_ORI_NEXT, 0, null, &out)) {
        try handleStmtErr(ctx, stmt);
        dropAhead(ctx, holder);
        try holder.set(ctx.allocator, iter_key, .{ .int = -1 });
        return;
    }
    try holder.set(ctx.allocator, iter_ahead, out);
    dropValue(ctx.vm, out);
    try holder.set(ctx.allocator, iter_key, .{ .int = holder.get(iter_key).toInt() + 1 });
}

// pdo_stmt_iter_get; false with the exception pending
pub fn iterBegin(ctx: *NativeContext, obj: *PhpObject, holder: *PhpObject) RuntimeError!bool {
    if (!legacy.owns(obj)) {
        const stmt = driver.stmtOf(obj);
        if (stmt == null or stmt.?.dbh == null) {
            try throwError(ctx, "Error", "{s} object is uninitialized", .{obj.class_name});
            return false;
        }
    }
    try holder.set(ctx.allocator, iter_key, .{ .int = -1 });
    try iterFetchAhead(ctx, obj, holder);
    return !pending(ctx);
}

pub fn iterValid(holder: *PhpObject) bool {
    return holder.get(iter_ahead) != .null or holder.properties.contains(iter_ahead);
}

pub fn iterCurrent(holder: *PhpObject) Value {
    return holder.get(iter_ahead);
}

pub fn iterKey(holder: *PhpObject) Value {
    const k = holder.get(iter_key).toInt();
    return if (k < 0) .null else .{ .int = k };
}

pub fn iterNext(ctx: *NativeContext, obj: *PhpObject, holder: *PhpObject) RuntimeError!void {
    dropAhead(ctx, holder);
    try iterFetchAhead(ctx, obj, holder);
}

// ==========================================
// PDORow
// ==========================================

fn rowStmt(row: *PhpObject) ?*Stmt {
    return row.native.get(Stmt, .pdo_row);
}

fn rowReadColumnName(ctx: *NativeContext, stmt: *Stmt, name: []const u8) RuntimeError!?Value {
    for (0..@intCast(stmt.column_count)) |colno| {
        if (std.mem.eql(u8, columnName(stmt, colno), name)) return try fetchValue(ctx, stmt, @intCast(colno), null);
    }
    return null;
}

fn rowReadColumnNumber(ctx: *NativeContext, stmt: *Stmt, column: i64) RuntimeError!?Value {
    if (column >= 0 and column < stmt.column_count) return try fetchValue(ctx, stmt, column, null);
    return null;
}

// row_prop_read; an owned value
fn rowPropRead(ctx: *NativeContext, row: *PhpObject, name: []const u8) RuntimeError!Value {
    const stmt = rowStmt(row) orelse return .null;
    if (std.mem.eql(u8, name, "queryString")) {
        const v = stmt.object.?.get("queryString");
        VM.retainValue(v);
        return v;
    }
    const got = if (dbh_mod.numericLong(name)) |l|
        try rowReadColumnNumber(ctx, stmt, l)
    else
        try rowReadColumnName(ctx, stmt, name);
    return got orelse .null;
}

fn rowGet(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const row = thisObj(ctx) orelse return NativeResult.scalar(.null);
    const name = (try offsetName(ctx, if (args.len > 0) args[0] else .null)) orelse return error.RuntimeError;
    defer ctx.allocator.free(name);
    const v = try rowPropRead(ctx, row, name);
    if (pending(ctx)) {
        dropValue(ctx.vm, v);
        return error.RuntimeError;
    }
    return resultOf(v);
}

fn rowSet(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    try throwError(ctx, "Error", "Cannot write to PDORow property", .{});
    return error.RuntimeError;
}

fn rowUnset(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    try throwError(ctx, "Error", "Cannot unset PDORow property", .{});
    return error.RuntimeError;
}

// row_prop_exists
fn rowPropExists(ctx: *NativeContext, row: *PhpObject, name: []const u8, check_empty: bool) RuntimeError!bool {
    const stmt = rowStmt(row) orelse return false;
    const got = if (dbh_mod.numericLong(name)) |l|
        try rowReadColumnNumber(ctx, stmt, l)
    else
        try rowReadColumnName(ctx, stmt, name);
    const v = got orelse return false;
    defer dropValue(ctx.vm, v);
    return if (check_empty) v.isTruthy() else v != .null;
}

fn rowIsset(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const row = thisObj(ctx) orelse return NativeResult.scalar(.{ .bool = false });
    const name = (try offsetName(ctx, if (args.len > 0) args[0] else .null)) orelse return error.RuntimeError;
    defer ctx.allocator.free(name);
    return NativeResult.scalar(.{ .bool = try rowPropExists(ctx, row, name, false) });
}

fn offsetName(ctx: *NativeContext, offset: Value) RuntimeError!?[]u8 {
    return dbh_mod.valueToString(ctx, offset);
}

fn rowReadDimension(ctx: *NativeContext, row: *PhpObject, offset: Value, _: bool) RuntimeError!?Value {
    const stmt = rowStmt(row) orelse return .null;
    if (offset == .int) {
        var v: Value = .null;
        if (offset.int >= 0 and offset.int < stmt.column_count) v = try fetchValue(ctx, stmt, offset.int, null);
        return transient(ctx.vm, v);
    }
    const name = (try offsetName(ctx, offset)) orelse return error.RuntimeError;
    defer ctx.allocator.free(name);
    return transient(ctx.vm, try rowPropRead(ctx, row, name));
}

fn rowWriteDimension(ctx: *NativeContext, _: *PhpObject, offset: Value, _: Value) RuntimeError!bool {
    if (offset == .null) {
        try throwError(ctx, "Error", "Cannot append to PDORow offset", .{});
    } else try throwError(ctx, "Error", "Cannot write to PDORow offset", .{});
    return error.RuntimeError;
}

fn rowHasDimension(ctx: *NativeContext, row: *PhpObject, offset: Value, check_empty: bool) RuntimeError!?bool {
    const stmt = rowStmt(row) orelse return false;
    if (offset == .int) {
        const column = offset.int;
        if (!check_empty) return column >= 0 and column < stmt.column_count;
        const v = (try rowReadColumnNumber(ctx, stmt, column)) orelse return false;
        defer dropValue(ctx.vm, v);
        return v.isTruthy();
    }
    const name = (try offsetName(ctx, offset)) orelse return false;
    defer ctx.allocator.free(name);
    return try rowPropExists(ctx, row, name, check_empty);
}

fn rowUnsetDimension(ctx: *NativeContext, _: *PhpObject, _: Value) RuntimeError!bool {
    try throwError(ctx, "Error", "Cannot unset PDORow offset", .{});
    return error.RuntimeError;
}

// row_get_properties_for: the debug view is the statement's properties and
// the row's columns
fn rowProperties(ctx: *NativeContext, row: *PhpObject, purpose: object_properties.Purpose) RuntimeError!?*PhpArray {
    if (purpose != .debug) return null;
    const stmt = rowStmt(row) orelse return null;
    const t = try object_properties.ownTable(ctx.vm, stmt.object.?);
    for (0..@intCast(stmt.column_count)) |i| {
        const name = columnName(stmt, i);
        if (std.mem.eql(u8, name, "queryString")) continue;
        const v = try fetchValue(ctx, stmt, @intCast(i), null);
        defer dropValue(ctx.vm, v);
        try t.setCopiedKey(ctx.allocator, name, v);
    }
    return t;
}

// pdo_row_free_storage
fn rowCleanup(row: *PhpObject) bool {
    const stmt = rowStmt(row) orelse return true;
    const stmt_obj: *PhpObject = @ptrFromInt(row.native.aux);
    row.native = .{};
    stmt.lazy_object_ref = null;
    stmt.vm.releaseValue(.{ .object = stmt_obj });
    return true;
}

// ==========================================
// freeing
// ==========================================

// php_pdo_free_statement
pub fn freeStatement(stmt: *Stmt, ctx: ?*NativeContext) void {
    const vm = stmt.vm;
    if (stmt.bound_params) |t| destroyTable(ctx, stmt, t);
    stmt.bound_params = null;
    if (stmt.bound_param_map) |m| {
        m.deinit(vm.allocator);
        vm.allocator.destroy(m);
    }
    stmt.bound_param_map = null;
    if (stmt.bound_columns) |t| destroyTable(ctx, stmt, t);
    stmt.bound_columns = null;
    if (stmt.methods) |m| m.dtor(stmt);
    stmt.methods = null;
    if (stmt.active_query_string) |s| s.release();
    if (stmt.query_string) |s| s.release();
    resetColumns(stmt);
    freeDefaultFetchMode(stmt);
    if (stmt.database_object_handle) |h| {
        stmt.database_object_handle = null;
        vm.releaseValue(.{ .object = h });
    }
    vm.allocator.destroy(stmt);
}

fn stmtCleanup(obj: *PhpObject) bool {
    if (legacy.isStatement(obj)) {
        legacy.cleanup(obj);
        return true;
    }
    const stmt = driver.stmtOf(obj) orelse return obj.native.kind == .none;
    obj.native = .{};
    var ctx = stmt.vm.makeContext(null);
    freeStatement(stmt, &ctx);
    return true;
}

// ==========================================
// registration
// ==========================================

const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = "PDOStatement", .native_cleanup = stmtCleanup, .uncloneable = true };
    try def.interfaces.append(a, "IteratorAggregate");
    try def.interfaces.append(a, "Traversable");
    try def.properties.append(a, .{ .name = "queryString", .default = .undef, .type_str = "string" });
    const methods = .{
        .{ "bindColumn", bindColumn },       .{ "bindParam", bindParam },
        .{ "bindValue", bindValue },         .{ "closeCursor", closeCursor },
        .{ "columnCount", columnCount },     .{ "debugDumpParams", debugDumpParams },
        .{ "errorCode", errorCode },         .{ "errorInfo", errorInfo },
        .{ "execute", execute },             .{ "fetch", fetch },
        .{ "fetchAll", fetchAll },           .{ "fetchColumn", fetchColumn },
        .{ "fetchObject", fetchObject },     .{ "getAttribute", getAttribute },
        .{ "getColumnMeta", getColumnMeta }, .{ "nextRowset", nextRowset },
        .{ "rowCount", rowCount },           .{ "setAttribute", setAttribute },
        .{ "setFetchMode", setFetchMode },   .{ "getIterator", getIterator },
    };
    inline for (methods) |m| {
        try def.methods.put(a, m[0], .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, "PDOStatement::" ++ m[0], m[1]);
    }
    // queryString is the first property a subclass's object lists
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, "PDOStatement", def);

    var row = ClassDef{
        .name = "PDORow",
        .construct_refusal_class = "PDOException",
        .is_final = true,
        .uncloneable = true,
        .native_cleanup = rowCleanup,
        .native_properties = rowProperties,
        .native_read_dimension = rowReadDimension,
        .native_write_dimension = rowWriteDimension,
        .native_has_dimension = rowHasDimension,
        .native_unset_dimension = rowUnsetDimension,
    };
    const row_methods = .{ .{ "__get", rowGet }, .{ "__set", rowSet }, .{ "__isset", rowIsset }, .{ "__unset", rowUnset } };
    inline for (row_methods) |m| {
        try row.methods.put(a, m[0], .{ .name = m[0], .arity = 1, .hidden = true });
        try vm.native_fns.put(a, "PDORow::" ++ m[0], m[1]);
    }
    try vm.classes.put(a, "PDORow", row);
}
