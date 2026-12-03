// php's ext/intl/calendar/gregoriancalendar_methods.cpp:
// IntlGregorianCalendar's methods and the intlgregcal_* functions
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const cal_class = @import("calendar_class.zig");
const tz_class = @import("timezone_class.zig");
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

const CLASS = cal_class.gregorian_class_name;
const INT32_MIN = std.math.minInt(i32);
const INT32_MAX = std.math.maxInt(i32);

// this file's ZEND_VALUE_ERROR_OUT_OF_BOUND_VALUE counts plainly
fn checkInt32(call: Call, v: i64, pos: usize) RuntimeError!void {
    if (v < INT32_MIN or v > INT32_MAX) return call.argumentError("ValueError", pos, "must be between {d} and {d}", .{ INT32_MIN, INT32_MAX });
}

// set_gregorian_calendar_time_zone: php's default time zone
fn setDefaultTimeZone(ctx: *NativeContext, cal: *icu.Calendar, status: icu.UErrorCode) RuntimeError!bool {
    if (icu.failure(status)) {
        try intl_error.set(ctx.vm, null, status, "Error creating ICU GregorianCalendar from date");
        return false;
    }
    var st: icu.UErrorCode = icu.U_ZERO_ERROR;
    const id = (try intl_convert.utf8ToUtf16(ctx.allocator, ctx.vm.default_tz_name, &st)) orelse {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "Could not create UTF-8 string from PHP's default timezone name (see date_default_timezone_get())");
        return false;
    };
    defer intl_convert.freeUtf16(ctx.allocator, id);
    if (icu.zphp_tz_create(id.ptr, @intCast(id.len))) |zone| icu.zphp_cal_adopt_time_zone(cal, zone);
    return true;
}

// _php_intlgregcal_constructor_body: the calendar for obj, or false when
// it failed (an error or exception is set)
fn constructorBody(ctx: *NativeContext, args: []const Value, obj: *PhpObject, is_constructor: bool) RuntimeError!bool {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    if (is_constructor and args.len > 2) {
        try ctx.vm.raiseError(VM.E_DEPRECATED, "Calling IntlGregorianCalendar::__construct() with more than 2 arguments is deprecated, use either IntlGregorianCalendar::createFromDate() or IntlGregorianCalendar::createFromDateTime() instead");
        if (ctx.vm.pending_exception != null) return false;
    }
    if (args.len > 6) {
        try ctx.vm.setPendingException("ArgumentCountError", "Too many arguments");
        return false;
    }
    var variant = args.len;
    while (variant > 0 and (args[variant - 1] == .null or args[variant - 1] == .undef)) variant -= 1;
    if (variant == 4) {
        try ctx.vm.setPendingException("ArgumentCountError", "No variant with 4 arguments (excluding trailing NULLs)");
        return false;
    }
    var tz_arg: tz_class.TzArg = .none;
    var locale_arg: ?[]const u8 = null;
    var largs: [6]i64 = undefined;
    if (variant <= 2) {
        tz_arg = try tz_class.tzArg(call, 0);
        locale_arg = try call.strOrNull(1);
    } else {
        for (0..args.len) |i| largs[i] = try call.long(i);
    }
    const co = try cal_class.peek(ctx.vm, obj);
    if (co.ucal != null) {
        try ctx.vm.setPendingException("Error", "IntlGregorianCalendar object is already constructed");
        return false;
    }
    if (variant <= 2) {
        const zone = (try tz_class.processArgument(ctx, tz_arg, null, 1)) orelse {
            if (ctx.vm.pending_exception == null) try intl_error.throwException(ctx.vm, "Constructor failed");
            return false;
        };
        const locale = if (locale_arg) |l| try ctx.vm.transientZ(l) else try php_intl.localeGetDefault(ctx.vm);
        var status: icu.UErrorCode = icu.U_ZERO_ERROR;
        const gcal = icu.zphp_gregcal_create(zone, locale.ptr, &status);
        if (icu.failure(status)) {
            if (gcal) |g| icu.zphp_cal_delete(g);
            try intl_error.set(ctx.vm, null, status, "error creating ICU GregorianCalendar from time zone and locale");
            return false;
        }
        co.ucal = gcal;
        return true;
    }
    for (0..variant) |i| try checkInt32(call, largs[i], i + 1);
    var fields: [6]i32 = undefined;
    for (0..variant) |i| fields[i] = @intCast(largs[i]);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const gcal = icu.zphp_gregcal_create_date(@intCast(variant), &fields, &status) orelse return false;
    if (!try setDefaultTimeZone(ctx, gcal, status)) {
        icu.zphp_cal_delete(gcal);
        return false;
    }
    co.ucal = gcal;
    return true;
}

fn createInstance(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.createObject(CLASS);
    if (!try constructorBody(ctx, args, obj, false)) return NativeResult.scalar(.null);
    return NativeResult.borrowed(.{ .object = obj });
}

fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    _ = try constructorBody(ctx, args, obj, true);
    return NativeResult.scalar(.null);
}

fn createFromDate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    var vals: [3]i64 = undefined;
    for (0..3) |i| vals[i] = try call.long(i);
    for (0..3) |i| try checkInt32(call, vals[i], i + 1);
    const fields = [3]i32{ @intCast(vals[0]), @intCast(vals[1]), @intCast(vals[2]) };
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const gcal = icu.zphp_gregcal_create_date(3, &fields, &status) orelse return NativeResult.scalar(.null);
    if (!try setDefaultTimeZone(ctx, gcal, status)) {
        icu.zphp_cal_delete(gcal);
        return NativeResult.scalar(.null);
    }
    const obj = ctx.createObject(CLASS) catch |e| {
        icu.zphp_cal_delete(gcal);
        return e;
    };
    (try cal_class.peek(ctx.vm, obj)).ucal = gcal;
    return NativeResult.borrowed(.{ .object = obj });
}

fn createFromDateTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    var vals: [5]i64 = undefined;
    for (0..5) |i| vals[i] = try call.long(i);
    const second = try call.longOrNull(5);
    for (0..5) |i| try checkInt32(call, vals[i], i + 1);
    var fields: [6]i32 = undefined;
    for (0..5) |i| fields[i] = @intCast(vals[i]);
    var n: i32 = 5;
    if (second) |s| {
        try checkInt32(call, s, 6);
        fields[5] = @intCast(s);
        n = 6;
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const gcal = icu.zphp_gregcal_create_date(n, &fields, &status) orelse return NativeResult.scalar(.null);
    if (!try setDefaultTimeZone(ctx, gcal, status)) {
        icu.zphp_cal_delete(gcal);
        return NativeResult.scalar(.null);
    }
    const obj = ctx.createObject(CLASS) catch |e| {
        icu.zphp_cal_delete(gcal);
        return e;
    };
    (try cal_class.peek(ctx.vm, obj)).ucal = gcal;
    return NativeResult.borrowed(.{ .object = obj });
}

fn setGregorianChange(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const date = try call.double(0);
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_gregcal_set_gregorian_change(co.ucal.?, date, &co.err.code);
    intl_error.setCode(ctx.vm, null, co.err.code);
    if (icu.failure(co.err.code)) {
        try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, "error calling ICU method");
        return php_intl.boolResult(false);
    }
    return php_intl.boolResult(true);
}

fn getGregorianChange(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.doubleResult(icu.zphp_gregcal_get_gregorian_change(co.ucal.?));
}

fn isLeapYear(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const year = try call.long(0);
    if (year < INT32_MIN or year > INT32_MAX) return call.argumentError("ValueError", if (call.has_this) 1 else 2, "must be between {d} and {d}", .{ INT32_MIN, INT32_MAX });
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.boolResult(icu.zphp_gregcal_is_leap_year(co.ucal.?, @intCast(year)) != 0);
}

const reset = php_intl.withErrorReset;
const plain = php_intl.plain;

pub const entries = [_]php_intl.Entry{
    .{ "intlgregcal_create_instance", plain(createInstance) },
    .{ "intlgregcal_set_gregorian_change", reset(setGregorianChange) },
    .{ "intlgregcal_get_gregorian_change", reset(getGregorianChange) },
    .{ "intlgregcal_is_leap_year", reset(isLeapYear) },
};

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    const methods = .{
        .{ "createFromDate", plain(createFromDate), true },
        .{ "createFromDateTime", plain(createFromDateTime), true },
        .{ "__construct", plain(construct), false },
        .{ "setGregorianChange", reset(setGregorianChange), false },
        .{ "getGregorianChange", reset(getGregorianChange), false },
        .{ "isLeapYear", reset(isLeapYear), false },
    };
    inline for (methods) |m| {
        try def.methods.put(a, m[0], .{ .name = m[0], .arity = 0, .is_static = m[2] });
        try vm.native_fns.put(a, CLASS ++ "::" ++ m[0], m[1]);
    }
}
