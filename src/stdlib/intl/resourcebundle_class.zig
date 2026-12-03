// php's ext/intl/resourcebundle/resourcebundle_class.cpp and
// resourcebundle.cpp: ResourceBundle objects, their [] reads and the
// resourcebundle_* functions
const std = @import("std");
const builtin = @import("builtin");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_data = @import("intl_data.zig");
const intl_convert = @import("intl_convert.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

pub const class_name = "ResourceBundle";

// MAXPATHLEN
const max_path_len: usize = if (builtin.os.tag == .macos) 1024 else 4096;

// ResourceBundle_object: the bundle, and the child the last read loaded
pub const ResourceBundleObject = struct {
    a: Allocator,
    err: IntlError = .{},
    me: ?*icu.UResourceBundle = null,
    child: ?*icu.UResourceBundle = null,
};

pub fn state(obj: *PhpObject) ?*ResourceBundleObject {
    if (obj.native.kind != .intl_resource_bundle or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*ResourceBundleObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(ResourceBundleObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .intl_resource_bundle, .ptr = @intFromPtr(s) };
    return s;
}

// RESOURCEBUNDLE_METHOD_FETCH_OBJECT
fn fetch(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*ResourceBundleObject {
    const rb = try peek(ctx.vm, obj);
    intl_error.reset(ctx.vm, &rb.err);
    if (rb.me == null) return php_intl.throwError(ctx, "Error", "Found unconstructed ResourceBundle", .{});
    return rb;
}

pub fn cleanup(obj: *PhpObject) bool {
    const rb = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    rb.err.deinit();
    if (rb.me) |m| icu.zphp_icu_ures_close(m);
    if (rb.child) |c| icu.zphp_icu_ures_close(c);
    rb.a.destroy(rb);
    obj.native = .{};
    return true;
}

// resourcebundle_ctor: false when the bundle isn't made (the error, or an
// exception, says why)
fn ctor(ctx: *NativeContext, args: []const Value, obj: *PhpObject) RuntimeError!bool {
    const rb = try peek(ctx.vm, obj);
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_arg = try call.strOrNull(0);
    const bundlename = try call.strOrNull(1);
    const fallback = if (call.has(2)) try call.boolean(2) else true;
    if (rb.me != null) {
        try intl_error.throwChained(ctx.vm, "Error", "ResourceBundle object is already constructed");
        return false;
    }
    const locale_len = if (locale_arg) |l| l.len else 0;
    if (!try intl_data.checkLocaleLen(ctx, locale_len)) return false;
    const locale: [:0]const u8 = if (locale_arg) |l| try ctx.vm.transientZ(l) else try php_intl.localeGetDefault(ctx.vm);
    if ((if (bundlename) |b| b.len else 0) >= max_path_len) return call.argumentError("ValueError", 2, "is too long", .{});
    const bundle_z: ?[:0]const u8 = if (bundlename) |b| try ctx.vm.transientZ(b) else null;
    const path: ?[*:0]const u8 = if (bundle_z) |b| b.ptr else null;
    rb.me = if (fallback) icu.zphp_icu_ures_open(path, locale.ptr, &rb.err.code) else icu.zphp_icu_ures_openDirect(path, locale.ptr, &rb.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &rb.err, "Cannot load libICU resource bundle")) return false;
    if (!fallback and (rb.err.code == icu.U_USING_FALLBACK_WARNING or rb.err.code == icu.U_USING_DEFAULT_WARNING)) {
        intl_error.errorsSetCode(ctx.vm, null, rb.err.code);
        const actual = icu.zphp_icu_ures_getLocaleByType(rb.me.?, icu.ULOC_ACTUAL_LOCALE, &rb.err.code);
        const msg = try std.fmt.allocPrint(ctx.allocator, "Cannot load libICU resource '{s}' without fallback from {s} to {s}", .{
            if (bundle_z) |b| std.mem.span(b.ptr) else "(default data)",
            std.mem.span(locale.ptr),
            if (actual) |l| std.mem.span(l) else "",
        });
        defer ctx.allocator.free(msg);
        try intl_error.errorsSetCustomMsg(ctx.vm, &rb.err, msg);
        return false;
    }
    return true;
}

fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    _ = try ctor(ctx, args, obj);
    return NativeResult.scalar(.null);
}

fn create(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.createObject(class_name);
    const ok = ctor(ctx, args, obj) catch |e| {
        ctx.vm.discardOrphan(.{ .object = obj });
        return e;
    };
    if (!ok) {
        ctx.vm.discardOrphan(.{ .object = obj });
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.scalar(.null);
    }
    return NativeResult.borrowed(.{ .object = obj });
}

// resourcebundle_extract_value: the child's value. strings come back as
// transients, a table or array as a new bundle that takes the child
pub fn extractValue(ctx: *NativeContext, source: *ResourceBundleObject) RuntimeError!Value {
    const child = source.child.?;
    var len: i32 = 0;
    switch (icu.zphp_icu_ures_getType(child)) {
        icu.URES_STRING => {
            const ufield = icu.zphp_icu_ures_getString(child, &len, &source.err.code);
            if (!try intl_data.methodCheckStatus(ctx.vm, &source.err, "Failed to retrieve string value")) return .{ .bool = false };
            const out = (try intl_convert.utf16ToUtf8(ctx.allocator, ufield.?[0..@intCast(len)], &source.err.code));
            if (!try intl_data.methodCheckStatus(ctx.vm, &source.err, "Error converting value to UTF-8")) {
                if (out) |o| ctx.allocator.free(o);
                return .{ .bool = false };
            }
            defer ctx.allocator.free(out.?);
            return .{ .string = try ctx.vm.transientBytes(out.?) };
        },
        icu.URES_BINARY => {
            const bfield = icu.zphp_icu_ures_getBinary(child, &len, &source.err.code);
            if (!try intl_data.methodCheckStatus(ctx.vm, &source.err, "Failed to retrieve binary value")) return .{ .bool = false };
            const bytes: []const u8 = if (bfield) |b| b[0..@intCast(len)] else "";
            return .{ .string = try ctx.vm.transientBytes(bytes) };
        },
        icu.URES_INT => {
            const lfield = icu.zphp_icu_ures_getInt(child, &source.err.code);
            if (!try intl_data.methodCheckStatus(ctx.vm, &source.err, "Failed to retrieve integer value")) return .{ .bool = false };
            return .{ .int = lfield };
        },
        icu.URES_INT_VECTOR => {
            const vfield = icu.zphp_icu_ures_getIntVector(child, &len, &source.err.code);
            if (!try intl_data.methodCheckStatus(ctx.vm, &source.err, "Failed to retrieve vector value")) return .{ .bool = false };
            const arr = try ctx.createArray();
            if (vfield) |v| for (v[0..@intCast(len)]) |n| try arr.append(ctx.allocator, .{ .int = n });
            return .{ .array = arr };
        },
        icu.URES_ARRAY, icu.URES_TABLE => {
            const obj = try ctx.createObject(class_name);
            const newrb = try peek(ctx.vm, obj);
            newrb.me = source.child;
            source.child = null;
            intl_error.errorsReset(ctx.vm, &source.err);
            return .{ .object = obj };
        },
        else => return .null,
    }
}

// resource_bundle_array_fetch: null with an exception pending for a bad
// offset; arg_num numbers the offset argument (0 for $rb[...])
fn arrayFetch(ctx: *NativeContext, obj: *PhpObject, offset_str: ?[]const u8, offset_int: i64, fallback: bool, call: ?Call, arg_num: usize) RuntimeError!?Value {
    const rb = try peek(ctx.vm, obj);
    intl_error.reset(ctx.vm, null);
    intl_error.reset(ctx.vm, &rb.err);
    var index: i32 = 0;
    var key_z: [:0]const u8 = "";
    if (offset_str) |key| {
        if (key.len == 0) {
            if (call) |c| return c.argumentError("ValueError", arg_num, "must not be empty", .{});
            try intl_error.throwChained(ctx.vm, "ValueError", "Offset must not be empty");
            return error.RuntimeError;
        }
        key_z = try ctx.vm.transientZ(key);
        rb.child = icu.zphp_icu_ures_getByKey(rb.me, key_z.ptr, rb.child, &rb.err.code);
    } else {
        if (offset_int < std.math.minInt(i32) or offset_int > std.math.maxInt(i32)) {
            if (call) |c| return c.argumentError("ValueError", arg_num, "index must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
            return php_intl.throwError(ctx, "ValueError", "Index must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
        }
        index = @intCast(offset_int);
        rb.child = icu.zphp_icu_ures_getByIndex(rb.me, index, rb.child, &rb.err.code);
    }
    intl_error.setCode(ctx.vm, null, rb.err.code);
    const key = std.mem.span(key_z.ptr);
    if (icu.failure(rb.err.code)) {
        const msg = if (offset_str == null)
            try std.fmt.allocPrint(ctx.allocator, "Cannot load resource element {d}", .{index})
        else
            try std.fmt.allocPrint(ctx.allocator, "Cannot load resource element '{s}'", .{key});
        defer ctx.allocator.free(msg);
        try intl_error.errorsSetCustomMsg(ctx.vm, &rb.err, msg);
        return .null;
    }
    if (!fallback and (rb.err.code == icu.U_USING_FALLBACK_WARNING or rb.err.code == icu.U_USING_DEFAULT_WARNING)) {
        var icuerror: icu.UErrorCode = icu.U_ZERO_ERROR;
        const locale = icu.zphp_icu_ures_getLocaleByType(rb.me.?, icu.ULOC_ACTUAL_LOCALE, &icuerror);
        const loc: []const u8 = if (locale) |l| std.mem.span(l) else "";
        const msg = if (offset_str == null)
            try std.fmt.allocPrint(ctx.allocator, "Cannot load element {d} without fallback to {s}", .{ index, loc })
        else
            try std.fmt.allocPrint(ctx.allocator, "Cannot load element '{s}' without fallback to {s}", .{ key, loc });
        defer ctx.allocator.free(msg);
        try intl_error.errorsSetCustomMsg(ctx.vm, &rb.err, msg);
        return .null;
    }
    return try extractValue(ctx, rb);
}

// zend_zval_value_name, for an offset's type in messages
fn valueName(v: Value) []const u8 {
    return switch (v) {
        .object => |o| o.class_name,
        .float => "float",
        .bool => "bool",
        .null, .undef => "null",
        .array => "array",
        .int => "int",
        .string => "string",
        else => "mixed",
    };
}

// resourcebundle_array_get: the read_dimension handler
fn readDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, quiet: bool) RuntimeError!?Value {
    _ = quiet;
    switch (offset) {
        .undef => return php_intl.throwError(ctx, "Error", "Cannot apply [] to ResourceBundle object", .{}),
        .int => |n| return (try arrayFetch(ctx, obj, null, n, true, null, 0)) orelse .null,
        .string => |s| return (try arrayFetch(ctx, obj, s.bytes(), 0, true, null, 0)) orelse .null,
        else => return php_intl.throwError(ctx, "TypeError", "Cannot access offset of type {s} on {s}", .{ valueName(offset), obj.class_name }),
    }
}

// the standard has_dimension: an object without ArrayAccess refuses
// isset() and empty()
fn hasDimension(_: *NativeContext, _: *PhpObject, _: Value, _: bool) RuntimeError!?bool {
    return null;
}

// Z_PARAM_STR_OR_LONG
const StrOrLong = struct { str: ?[]const u8, long: i64 };

fn strOrLong(call: Call, i: usize) RuntimeError!StrOrLong {
    const v = call.arg(i);
    return switch (v) {
        .int => |n| .{ .str = null, .long = n },
        .string => |s| .{ .str = s.bytes(), .long = 0 },
        .float, .bool, .null => .{ .str = null, .long = try call.zpp().longAs(call.index(i), call.paramName(call.index(i)), "string|int") },
        else => .{ .str = try call.zpp().strAs(call.index(i), call.paramName(call.index(i)), "string|int"), .long = 0 },
    };
}

fn getProcedural(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(class_name);
    const offset = try strOrLong(call, 0);
    const fallback = if (call.has(1)) try call.boolean(1) else true;
    const v = (try arrayFetch(ctx, obj, offset.str, offset.long, fallback, call, 2)) orelse return error.RuntimeError;
    return php_intl.finish(ctx, NativeResult.share(v));
}

fn get(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const offset = try strOrLong(call, 0);
    const fallback = if (call.has(1)) try call.boolean(1) else true;
    const v = (try arrayFetch(ctx, obj, offset.str, offset.long, fallback, call, 1)) orelse return error.RuntimeError;
    return php_intl.finish(ctx, NativeResult.share(v));
}

fn count(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(class_name);
    const rb = try fetch(ctx, obj);
    return php_intl.longResult(icu.zphp_icu_ures_getSize(rb.me.?));
}

fn locales(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const bundlename = try call.str(0);
    if (bundlename.len >= max_path_len) return call.argumentError("ValueError", 1, "is too long", .{});
    const path: ?[*:0]const u8 = if (bundlename.len == 0) null else (try ctx.vm.transientZ(bundlename)).ptr;
    var icuerror: icu.UErrorCode = icu.U_ZERO_ERROR;
    const icuenum = icu.zphp_icu_ures_openAvailableLocales(path, &icuerror);
    if (!try intl_data.checkStatus(ctx.vm, icuerror, "Cannot fetch locales list")) return php_intl.boolResult(false);
    defer icu.zphp_icu_uenum_close(icuenum.?);
    icu.zphp_icu_uenum_reset(icuenum.?, &icuerror);
    if (!try intl_data.checkStatus(ctx.vm, icuerror, "Cannot iterate locales list")) return php_intl.boolResult(false);
    _ = icu.zphp_icu_uenum_count(icuenum.?, &icuerror);
    icuerror = icu.U_ZERO_ERROR;
    const arr = try ctx.createArray();
    while (true) {
        var len: i32 = 0;
        const entry = icu.zphp_icu_uenum_next(icuenum.?, &len, &icuerror) orelse break;
        try arr.appendCopiedString(ctx.allocator, entry[0..@intCast(len)]);
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(class_name);
    const rb = try peek(ctx.vm, obj);
    return php_intl.longResult(rb.err.code);
}

fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(class_name);
    const rb = try peek(ctx.vm, obj);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &rb.err));
}

fn getIterator(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    // zend_create_internal_iterator_zval: get_iterator, held by an
    // InternalIterator
    const it = try @import("../spl_fixedarray.zig").internalIterator(ctx, obj);
    try @import("resourcebundle_iterator.zig").funcs.init(ctx, obj, it);
    return NativeResult.borrowed(.{ .object = it });
}

fn reset(comptime f: php_intl.NativeFn) php_intl.NativeFn {
    return php_intl.withErrorReset(f);
}

const Method = struct { []const u8, ?[]const u8, php_intl.NativeFn, bool };

const methods = [_]Method{
    .{ "__construct", null, php_intl.plain(construct), false },
    .{ "create", "resourcebundle_create", php_intl.plain(create), true },
    .{ "get", null, php_intl.plain(get), false },
    .{ "count", "resourcebundle_count", reset(count), false },
    .{ "getLocales", "resourcebundle_locales", reset(locales), true },
    .{ "getErrorCode", "resourcebundle_get_error_code", reset(getErrorCode), false },
    .{ "getErrorMessage", "resourcebundle_get_error_message", reset(getErrorMessage), false },
    .{ "getIterator", null, php_intl.plain(getIterator), false },
};

pub const entries = blk: {
    var list: [methods.len]php_intl.Entry = undefined;
    var n: usize = 0;
    for (methods) |m| if (m[1]) |f| {
        list[n] = .{ f, m[2] };
        n += 1;
    };
    list[n] = .{ "resourcebundle_get", php_intl.plain(getProcedural) };
    n += 1;
    break :blk list[0..n].*;
};

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .native_cleanup = cleanup,
        .uncloneable = true,
        .native_read_dimension = readDimension,
        .native_has_dimension = hasDimension,
    };
    try def.interfaces.append(a, "IteratorAggregate");
    try def.interfaces.append(a, "Countable");
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = m[3] });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], m[2]);
    }
    try vm.classes.put(a, class_name, def);
}
