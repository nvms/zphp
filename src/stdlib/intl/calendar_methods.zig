// php's ext/intl/calendar/calendar_methods.cpp: IntlCalendar's methods and
// the intlcal_* functions
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const common_date = @import("common_date.zig");
const common_enum = @import("common_enum.zig");
const cal_class = @import("calendar_class.zig");
const tz_class = @import("timezone_class.zig");
const datetime = @import("../datetime.zig");
const sic = @import("../spl_iterator_classes.zig");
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
const CalendarObject = cal_class.CalendarObject;

const CLASS = cal_class.class_name;
const reset = php_intl.withErrorReset;
const INT32_MIN = std.math.minInt(i32);
const INT32_MAX = std.math.maxInt(i32);

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// ZEND_VALUE_ERROR_INVALID_FIELD
fn checkField(call: Call, field: i64, pos: usize) RuntimeError!void {
    if (field < 0 or field >= cal_class.fieldCount()) return call.valueError(pos, "must be a valid field", .{});
}

// ZEND_VALUE_ERROR_OUT_OF_BOUND_VALUE
fn checkInt32(call: Call, v: i64, pos: usize) RuntimeError!void {
    if (v < INT32_MIN or v > INT32_MAX) return call.valueError(pos, "must be between {d} and {d}", .{ INT32_MIN, INT32_MAX });
}

// ZEND_VALUE_ERROR_INVALID_DAY_OF_WEEK
fn checkDayOfWeek(call: Call, dow: i64, pos: usize) RuntimeError!void {
    if (dow < 1 or dow > 7) return call.valueError(pos, "must be a valid day of the week", .{});
}

// INTL_METHOD_CHECK_STATUS
fn checkStatus(ctx: *NativeContext, co: *CalendarObject, comptime msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, co.err.code);
    if (icu.failure(co.err.code)) {
        try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, msg);
        return false;
    }
    return true;
}

// the object parameter and the fetch, as zend_parse_method_parameters "O"
// and CALENDAR_METHOD_FETCH_OBJECT do
fn target(call: *Call) RuntimeError!*PhpObject {
    return call.object(CLASS);
}

fn createInstance(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const tz_arg = try tz_class.tzArg(call, 0);
    const locale_arg = try call.strOrNull(1);
    const zone = (try tz_class.processArgument(ctx, tz_arg, null, 1)) orelse return NativeResult.scalar(.null);
    const locale = if (locale_arg) |l| try ctx.vm.transientZ(l) else try php_intl.localeGetDefault(ctx.vm);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const cal = icu.zphp_cal_create_instance(zone, locale.ptr, &status) orelse {
        try intl_error.set(ctx.vm, null, status, "Error creating ICU Calendar object");
        return NativeResult.scalar(.null);
    };
    return NativeResult.borrowed(try cal_class.create(ctx, cal));
}

fn getKeywordValuesForLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const k = try ctx.vm.transientZ(try call.str(0));
    const locale = try ctx.vm.transientZ(try call.str(1));
    const common = try call.boolean(2);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const se = icu.zphp_cal_keyword_values(k.ptr, locale.ptr, @intFromBool(common), &status) orelse {
        try intl_error.set(ctx.vm, null, status, "error calling underlying method");
        return falseResult();
    };
    return NativeResult.borrowed(try common_enum.fromStringEnumeration(ctx, se));
}

fn getNow(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return php_intl.doubleResult(icu.zphp_cal_get_now());
}

fn getAvailableLocales(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const out = try ctx.createArray();
    const n = icu.zphp_cal_available_locale_count();
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        try out.appendCopiedString(ctx.allocator, std.mem.span(icu.zphp_cal_available_locale(i)));
    }
    return NativeResult.borrowed(.{ .array = out });
}

// _php_intlcal_field_uec_ret_in32t_method
fn fieldUecMethod(comptime f: fn (*const icu.Calendar, i32, *icu.UErrorCode) callconv(.c) i32) php_intl.NativeFn {
    return struct {
        fn run(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
            var call = Call.init(ctx, args);
            const obj = try target(&call);
            const field = try call.long(0);
            try checkField(call, field, 2);
            const co = try cal_class.fetchConstructed(ctx, obj);
            const result = f(co.ucal.?, @intCast(field), &co.err.code);
            if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
            return php_intl.longResult(result);
        }
    }.run;
}

// _php_intlcal_field_ret_in32t_method
fn fieldMethod(comptime f: fn (*const icu.Calendar, i32) callconv(.c) i32) php_intl.NativeFn {
    return struct {
        fn run(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
            var call = Call.init(ctx, args);
            const obj = try target(&call);
            const field = try call.long(0);
            try checkField(call, field, 2);
            const co = try cal_class.fetchConstructed(ctx, obj);
            const result = f(co.ucal.?, @intCast(field));
            if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
            return php_intl.longResult(result);
        }
    }.run;
}

fn getTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const result = icu.zphp_cal_get_time(co.ucal.?, &co.err.code);
    if (!try checkStatus(ctx, co, "error calling ICU Calendar::getTime")) return falseResult();
    return php_intl.doubleResult(result);
}

fn setTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const time = try call.double(0);
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_set_time(co.ucal.?, time, &co.err.code);
    if (!try checkStatus(ctx, co, "Call to underlying method failed")) return falseResult();
    return php_intl.boolResult(true);
}

fn add(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const field = try call.long(0);
    const amount = try call.long(1);
    try checkField(call, field, 2);
    try checkInt32(call, amount, 3);
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_add(co.ucal.?, @intCast(field), @intCast(amount), &co.err.code);
    if (!try checkStatus(ctx, co, "Call to underlying method failed")) return falseResult();
    return php_intl.boolResult(true);
}

// intlcal_set_time_zone, and the method, whose zpp takes the time zone first
fn setTimeZoneCommon(ctx: *NativeContext, call: Call, obj: *PhpObject, arg_num: usize) RuntimeError!NativeResult {
    const tz_arg = try tz_class.tzArg(call, 0);
    const co = try cal_class.fetchConstructed(ctx, obj);
    if (tz_arg == .none) return php_intl.boolResult(true);
    const zone = (try tz_class.processArgument(ctx, tz_arg, &co.err, arg_num)) orelse return falseResult();
    icu.zphp_cal_adopt_time_zone(co.ucal.?, zone);
    return php_intl.boolResult(true);
}

fn setTimeZoneFunction(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    call.has_this = false;
    const obj = try target(&call);
    return setTimeZoneCommon(ctx, call, obj, 2);
}

fn setTimeZoneMethod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const tz_arg = try tz_class.tzArg(call, 0);
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const co = try cal_class.fetchConstructed(ctx, obj);
    if (tz_arg == .none) return php_intl.boolResult(true);
    const zone = (try tz_class.processArgument(ctx, tz_arg, &co.err, 1)) orelse return falseResult();
    icu.zphp_cal_adopt_time_zone(co.ucal.?, zone);
    return php_intl.boolResult(true);
}

// _php_intlcal_before_after
fn compareMethod(comptime f: fn (*const icu.Calendar, *const icu.Calendar, *icu.UErrorCode) callconv(.c) i32, comptime msg: []const u8) php_intl.NativeFn {
    return struct {
        fn run(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
            var call = Call.init(ctx, args);
            const obj = try target(&call);
            const when = try call.objectOf(0, CLASS);
            const co = try cal_class.fetchConstructed(ctx, obj);
            const when_cal = cal_class.nativeCalendar(when) orelse return call.argumentError("Error", if (call.has_this) 1 else 2, "is uninitialized", .{});
            const res = f(co.ucal.?, when_cal, &co.err.code);
            if (!try checkStatus(ctx, co, msg)) return falseResult();
            return php_intl.boolResult(res != 0);
        }
    }.run;
}

fn set(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const arg_num = if (call.has_this) args.len else args.len -| 1;
    if (call.has_this and arg_num > 2) {
        try ctx.vm.raiseError(VM.E_DEPRECATED, "Calling IntlCalendar::set() with more than 2 arguments is deprecated, use either IntlCalendar::setDate() or IntlCalendar::setDateTime() instead");
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
    }
    if (call.has_this and (args.len < 2 or args.len > 6)) {
        const few = args.len < 2;
        const msg = try std.fmt.allocPrint(ctx.allocator, "IntlCalendar::set() expects {s} {d} arguments, {d} given", .{ if (few) "at least" else "at most", @as(usize, if (few) 2 else 6), args.len });
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("ArgumentCountError", msg);
        return error.RuntimeError;
    }
    const obj = try target(&call);
    var vals: [6]i64 = undefined;
    for (0..arg_num) |i| vals[i] = try call.long(i);
    for (0..arg_num) |i| try checkInt32(call, vals[i], i + 2);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const cal = co.ucal.?;
    switch (arg_num) {
        2 => {
            try checkField(call, vals[0], 2);
            icu.zphp_cal_set_field(cal, @intCast(vals[0]), @intCast(vals[1]));
        },
        3 => icu.zphp_cal_set3(cal, @intCast(vals[0]), @intCast(vals[1]), @intCast(vals[2])),
        4 => {
            try ctx.vm.setPendingException("ArgumentCountError", "IntlCalendar::set() has no variant with exactly 4 parameters");
            return error.RuntimeError;
        },
        5 => icu.zphp_cal_set5(cal, @intCast(vals[0]), @intCast(vals[1]), @intCast(vals[2]), @intCast(vals[3]), @intCast(vals[4])),
        else => icu.zphp_cal_set6(cal, @intCast(vals[0]), @intCast(vals[1]), @intCast(vals[2]), @intCast(vals[3]), @intCast(vals[4]), @intCast(vals[5])),
    }
    return php_intl.boolResult(true);
}

// the method-only APIs parse the object first, so their positions count it
fn setDate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const year = try call.long(0);
    const month = try call.long(1);
    const day = try call.long(2);
    try checkInt32(call, year, 2);
    try checkInt32(call, month, 3);
    try checkInt32(call, day, 4);
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_set3(co.ucal.?, @intCast(year), @intCast(month), @intCast(day));
    return NativeResult.scalar(.null);
}

fn setDateTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    var vals: [5]i64 = undefined;
    for (0..5) |i| vals[i] = try call.long(i);
    const second = try call.longOrNull(5);
    for (0..5) |i| try checkInt32(call, vals[i], i + 2);
    const co = try cal_class.fetchConstructed(ctx, obj);
    if (second) |s| {
        try checkInt32(call, s, 7);
        icu.zphp_cal_set6(co.ucal.?, @intCast(vals[0]), @intCast(vals[1]), @intCast(vals[2]), @intCast(vals[3]), @intCast(vals[4]), @intCast(s));
    } else {
        icu.zphp_cal_set5(co.ucal.?, @intCast(vals[0]), @intCast(vals[1]), @intCast(vals[2]), @intCast(vals[3]), @intCast(vals[4]));
    }
    return NativeResult.scalar(.null);
}

fn roll(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const field = try call.long(0);
    const zvalue = call.arg(1);
    const co = try cal_class.fetchConstructed(ctx, obj);
    try checkField(call, field, 2);
    var value: i64 = undefined;
    if (zvalue == .bool) {
        value = if (zvalue.bool) 1 else -1;
        const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): Passing bool is deprecated, use 1 or -1 instead", .{call.label});
        defer ctx.allocator.free(msg);
        try ctx.vm.raiseError(VM.E_DEPRECATED, msg);
    } else {
        value = Value.toInt(zvalue);
        try checkInt32(call, value, 3);
    }
    icu.zphp_cal_roll(co.ucal.?, @intCast(field), @intCast(value), &co.err.code);
    if (!try checkStatus(ctx, co, "Error calling ICU Calendar::roll")) return falseResult();
    return php_intl.boolResult(true);
}

fn clear(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const field = try call.longOrNull(0);
    const co = try cal_class.fetchConstructed(ctx, obj);
    if (field) |f| {
        try checkField(call, f, 2);
        icu.zphp_cal_clear_field(co.ucal.?, @intCast(f));
    } else icu.zphp_cal_clear(co.ucal.?);
    return php_intl.boolResult(true);
}

fn fieldDifference(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const when = try call.double(0);
    const field = try call.long(1);
    try checkField(call, field, 3);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const result = icu.zphp_cal_field_difference(co.ucal.?, when, @intCast(field), &co.err.code);
    if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
    return php_intl.longResult(result);
}

fn getDayOfWeekType(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const dow = try call.long(0);
    try checkDayOfWeek(call, dow, 2);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const result = icu.zphp_cal_get_day_of_week_type(co.ucal.?, @intCast(dow), &co.err.code);
    if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
    return php_intl.longResult(result);
}

fn getFirstDayOfWeek(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const result = icu.zphp_cal_get_first_day_of_week(co.ucal.?, &co.err.code);
    if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
    return php_intl.longResult(result);
}

fn getLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const locale_type = try call.long(0);
    if (locale_type != icu.ULOC_ACTUAL_LOCALE and locale_type != icu.ULOC_VALID_LOCALE) {
        return call.argumentError("ValueError", if (call.has_this) 1 else 2, "must be either Locale::ACTUAL_LOCALE or Locale::VALID_LOCALE", .{});
    }
    const co = try cal_class.fetchConstructed(ctx, obj);
    var buf: [icu.ULOC_FULLNAME_CAPACITY]u8 = undefined;
    icu.zphp_cal_get_locale(co.ucal.?, @intCast(locale_type), &buf, buf.len, &co.err.code);
    if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
    return php_intl.stringResult(ctx, std.mem.sliceTo(&buf, 0));
}

fn getMinimalDaysInFirstWeek(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const result = icu.zphp_cal_get_minimal_days_in_first_week(co.ucal.?);
    if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
    return php_intl.longResult(result);
}

fn getTimeZone(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const zone = icu.zphp_cal_get_time_zone(co.ucal.?) orelse {
        try intl_error.errorsSet(ctx.vm, &co.err, icu.U_MEMORY_ALLOCATION_ERROR, "could not clone TimeZone");
        return falseResult();
    };
    return NativeResult.borrowed(try tz_class.construct(ctx, zone));
}

fn getType(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.stringResult(ctx, std.mem.span(icu.zphp_cal_get_type(co.ucal.?)));
}

fn getWeekendTransition(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const dow = try call.long(0);
    try checkDayOfWeek(call, dow, 2);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const res = icu.zphp_cal_get_weekend_transition(co.ucal.?, @intCast(dow), &co.err.code);
    if (!try checkStatus(ctx, co, "Error calling ICU method")) return falseResult();
    return php_intl.longResult(res);
}

fn inDaylightTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const ret = icu.zphp_cal_in_daylight_time(co.ucal.?, &co.err.code);
    if (!try checkStatus(ctx, co, "Error calling ICU method")) return falseResult();
    return php_intl.boolResult(ret != 0);
}

fn isEquivalentTo(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const other = try call.objectOf(0, CLASS);
    const other_cal = cal_class.nativeCalendar(other) orelse return call.argumentError("Error", if (call.has_this) 1 else 2, "is uninitialized", .{});
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.boolResult(icu.zphp_cal_is_equivalent_to(co.ucal.?, other_cal) != 0);
}

fn isLenient(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.boolResult(icu.zphp_cal_is_lenient(co.ucal.?) != 0);
}

fn isSet(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const field = try call.long(0);
    try checkField(call, field, 2);
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.boolResult(icu.zphp_cal_is_set(co.ucal.?, @intCast(field)) != 0);
}

fn isWeekend(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const date = try call.doubleOrNull(0);
    const co = try cal_class.fetchConstructed(ctx, obj);
    if (date) |d| {
        const ret = icu.zphp_cal_is_weekend_at(co.ucal.?, d, &co.err.code);
        if (!try checkStatus(ctx, co, "Error calling ICU method")) return falseResult();
        return php_intl.boolResult(ret != 0);
    }
    return php_intl.boolResult(icu.zphp_cal_is_weekend(co.ucal.?) != 0);
}

fn setFirstDayOfWeek(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const dow = try call.long(0);
    try checkDayOfWeek(call, dow, 2);
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_set_first_day_of_week(co.ucal.?, @intCast(dow));
    return php_intl.boolResult(true);
}

fn setLenient(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const lenient = try call.boolean(0);
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_set_lenient(co.ucal.?, @intFromBool(lenient));
    return php_intl.boolResult(true);
}

fn setMinimalDaysInFirstWeek(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const days = try call.long(0);
    if (days < 1 or days > 7) return call.argumentError("ValueError", if (call.has_this) 1 else 2, "must be between 1 and 7", .{});
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_set_minimal_days_in_first_week(co.ucal.?, @intCast(days));
    return php_intl.boolResult(true);
}

fn equals(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const other = try call.objectOf(0, CLASS);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const other_cal = cal_class.nativeCalendar(other) orelse return call.argumentError("Error", if (call.has_this) 1 else 2, "is uninitialized", .{});
    const result = icu.zphp_cal_equals(co.ucal.?, other_cal, &co.err.code);
    if (!try checkStatus(ctx, co, "error calling ICU Calendar::equals")) return falseResult();
    return php_intl.boolResult(result != 0);
}

fn getRepeatedWallTimeOption(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.longResult(icu.zphp_cal_get_repeated_wall_time_option(co.ucal.?));
}

fn getSkippedWallTimeOption(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    return php_intl.longResult(icu.zphp_cal_get_skipped_wall_time_option(co.ucal.?));
}

fn setRepeatedWallTimeOption(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const option = try call.long(0);
    if (option != 1 and option != 0) {
        return call.argumentError("ValueError", if (call.has_this) 1 else 2, "must be either IntlCalendar::WALLTIME_FIRST or IntlCalendar::WALLTIME_LAST", .{});
    }
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_set_repeated_wall_time_option(co.ucal.?, @intCast(option));
    return php_intl.boolResult(true);
}

fn setSkippedWallTimeOption(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const option = try call.long(0);
    if (option != 1 and option != 0 and option != 2) {
        return call.argumentError("ValueError", if (call.has_this) 1 else 2, "must be one of IntlCalendar::WALLTIME_FIRST, IntlCalendar::WALLTIME_LAST, or IntlCalendar::WALLTIME_NEXT_VALID", .{});
    }
    const co = try cal_class.fetchConstructed(ctx, obj);
    icu.zphp_cal_set_skipped_wall_time_option(co.ucal.?, @intCast(option));
    return php_intl.boolResult(true);
}

fn fromDateTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const v = call.arg(0);
    var made: ?Value = null;
    defer if (made) |m| sic.unhold(ctx, m);
    const date_obj: *PhpObject = if (v == .object and ctx.vm.isInstanceOf(v.object.class_name, "DateTime")) v.object else blk: {
        if (v == .object) return call.zpp().typeError(0, call.paramName(0), "DateTime|string");
        const s = try call.zpp().strAs(0, call.paramName(0), "DateTime|string");
        const sv: Value = .{ .string = try Value.String.create(ctx.allocator, s) };
        defer sv.string.release();
        const ret = try sic.construct(ctx, "DateTime", &.{sv});
        if (ret != .object) return NativeResult.scalar(.null);
        sic.hold(ret);
        made = ret;
        break :blk ret.object;
    };
    const locale_arg = try call.strOrNull(1);
    if (!datetime.initialized(date_obj)) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "DateTime object is unconstructed");
        return NativeResult.scalar(.null);
    }
    const ts = try sic.callOn(ctx, date_obj, "getTimestamp", &.{});
    if (ctx.vm.pending_exception != null) return NativeResult.scalar(.null);
    if (ts != .int) {
        ctx.vm.releaseValue(ts);
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "bad DateTime; call to DateTime::getTimestamp() failed");
        return NativeResult.scalar(.null);
    }
    const info = datetime.zoneInfo(date_obj).?;
    const zone = (try common_date.convertDateTimeZone(ctx, info, null)) orelse return NativeResult.scalar(.null);
    const locale = if (locale_arg) |l| try ctx.vm.transientZ(l) else try php_intl.localeGetDefault(ctx.vm);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const cal = icu.zphp_cal_create_instance(zone, locale.ptr, &status) orelse {
        try intl_error.set(ctx.vm, null, status, "error creating ICU Calendar object");
        return NativeResult.scalar(.null);
    };
    icu.zphp_cal_set_time(cal, @as(f64, @floatFromInt(ts.int)) * 1000.0, &status);
    if (icu.failure(status)) {
        icu.zphp_cal_delete(cal);
        try intl_error.set(ctx.vm, null, status, "error creating ICU Calendar::setTime()");
        return NativeResult.scalar(.null);
    }
    return NativeResult.borrowed(try cal_class.create(ctx, cal));
}

fn toDateTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.fetchConstructed(ctx, obj);
    const date = icu.zphp_cal_get_time(co.ucal.?, &co.err.code) / 1000.0;
    if (!try checkStatus(ctx, co, "Call to ICU method has failed")) return falseResult();
    if (date > 9.223372036854775807e18 or date < -9.223372036854775808e18) {
        try intl_error.errorsSet(ctx.vm, &co.err, icu.U_ILLEGAL_ARGUMENT_ERROR, "The calendar date is out of the range for a 64-bit integer");
        return falseResult();
    }
    const ts: i64 = if (date >= 9.223372036854775807e18) std.math.maxInt(i64) else @intFromFloat(date);
    var buf: [32]u8 = undefined;
    const ts_str = std.fmt.bufPrint(&buf, "@{d}", .{ts}) catch unreachable;
    const tz_zval = (try tz_class.convertToDateTimeZone(ctx, icu.zphp_cal_time_zone_ref(co.ucal.?), &co.err)) orelse return falseResult();
    sic.hold(tz_zval);
    defer sic.unhold(ctx, tz_zval);
    const ts_val: Value = .{ .string = try Value.String.create(ctx.allocator, ts_str) };
    defer ts_val.string.release();
    const ret = try sic.construct(ctx, "DateTime", &.{ ts_val, tz_zval });
    if (ret != .object) return falseResult();
    // bug #40743: the zone is set again
    const r = try sic.callOn(ctx, ret.object, "setTimeZone", &.{tz_zval});
    if (r == .undef or r == .bool and !r.bool) {
        try intl_error.errorsSet(ctx.vm, &co.err, icu.U_ILLEGAL_ARGUMENT_ERROR, "call to DateTime::setTimeZone has failed");
        return falseResult();
    }
    return NativeResult.borrowed(ret);
}

fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.peek(ctx.vm, obj);
    return php_intl.longResult(co.err.code);
}

fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try target(&call);
    const co = try cal_class.peek(ctx.vm, obj);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &co.err));
}

fn constructRefused(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return php_intl.throwError(ctx, "Exception", "An object of this type cannot be created with the new operator", .{});
}

const Entry = struct { []const u8, ?[]const u8, php_intl.NativeFn, bool };

// method, the function sharing it (null for a method only), implementation,
// static
const methods = [_]Entry{
    .{ "createInstance", "intlcal_create_instance", reset(createInstance), true },
    .{ "equals", "intlcal_equals", reset(equals), false },
    .{ "fieldDifference", "intlcal_field_difference", reset(fieldDifference), false },
    .{ "add", "intlcal_add", reset(add), false },
    .{ "after", "intlcal_after", reset(compareMethod(icu.zphp_cal_after, "Error calling ICU method")), false },
    .{ "before", "intlcal_before", reset(compareMethod(icu.zphp_cal_before, "Error calling ICU method")), false },
    .{ "clear", "intlcal_clear", reset(clear), false },
    .{ "fromDateTime", "intlcal_from_date_time", reset(fromDateTime), true },
    .{ "get", "intlcal_get", reset(fieldUecMethod(icu.zphp_cal_get)), false },
    .{ "getActualMaximum", "intlcal_get_actual_maximum", reset(fieldUecMethod(icu.zphp_cal_get_actual_maximum)), false },
    .{ "getActualMinimum", "intlcal_get_actual_minimum", reset(fieldUecMethod(icu.zphp_cal_get_actual_minimum)), false },
    .{ "getAvailableLocales", "intlcal_get_available_locales", reset(getAvailableLocales), true },
    .{ "getDayOfWeekType", "intlcal_get_day_of_week_type", reset(getDayOfWeekType), false },
    .{ "getErrorCode", "intlcal_get_error_code", reset(getErrorCode), false },
    .{ "getErrorMessage", "intlcal_get_error_message", reset(getErrorMessage), false },
    .{ "getFirstDayOfWeek", "intlcal_get_first_day_of_week", reset(getFirstDayOfWeek), false },
    .{ "getGreatestMinimum", "intlcal_get_greatest_minimum", reset(fieldMethod(icu.zphp_cal_get_greatest_minimum)), false },
    .{ "getKeywordValuesForLocale", "intlcal_get_keyword_values_for_locale", reset(getKeywordValuesForLocale), true },
    .{ "getLeastMaximum", "intlcal_get_least_maximum", reset(fieldMethod(icu.zphp_cal_get_least_maximum)), false },
    .{ "getLocale", "intlcal_get_locale", reset(getLocale), false },
    .{ "getMaximum", "intlcal_get_maximum", reset(fieldMethod(icu.zphp_cal_get_maximum)), false },
    .{ "getMinimalDaysInFirstWeek", "intlcal_get_minimal_days_in_first_week", reset(getMinimalDaysInFirstWeek), false },
    .{ "setMinimalDaysInFirstWeek", "intlcal_set_minimal_days_in_first_week", reset(setMinimalDaysInFirstWeek), false },
    .{ "getMinimum", "intlcal_get_minimum", reset(fieldMethod(icu.zphp_cal_get_minimum)), false },
    .{ "getNow", "intlcal_get_now", reset(getNow), true },
    .{ "getRepeatedWallTimeOption", "intlcal_get_repeated_wall_time_option", reset(getRepeatedWallTimeOption), false },
    .{ "getSkippedWallTimeOption", "intlcal_get_skipped_wall_time_option", reset(getSkippedWallTimeOption), false },
    .{ "getTime", "intlcal_get_time", reset(getTime), false },
    .{ "getTimeZone", "intlcal_get_time_zone", reset(getTimeZone), false },
    .{ "getType", "intlcal_get_type", reset(getType), false },
    .{ "getWeekendTransition", "intlcal_get_weekend_transition", reset(getWeekendTransition), false },
    .{ "inDaylightTime", "intlcal_in_daylight_time", reset(inDaylightTime), false },
    .{ "isEquivalentTo", "intlcal_is_equivalent_to", reset(isEquivalentTo), false },
    .{ "isLenient", "intlcal_is_lenient", reset(isLenient), false },
    .{ "isWeekend", "intlcal_is_weekend", reset(isWeekend), false },
    .{ "roll", "intlcal_roll", reset(roll), false },
    .{ "isSet", "intlcal_is_set", reset(isSet), false },
    .{ "set", "intlcal_set", reset(set), false },
    .{ "setDate", null, reset(setDate), false },
    .{ "setDateTime", null, reset(setDateTime), false },
    .{ "setFirstDayOfWeek", "intlcal_set_first_day_of_week", reset(setFirstDayOfWeek), false },
    .{ "setLenient", "intlcal_set_lenient", reset(setLenient), false },
    .{ "setRepeatedWallTimeOption", "intlcal_set_repeated_wall_time_option", reset(setRepeatedWallTimeOption), false },
    .{ "setSkippedWallTimeOption", "intlcal_set_skipped_wall_time_option", reset(setSkippedWallTimeOption), false },
    .{ "setTime", "intlcal_set_time", reset(setTime), false },
    .{ "setTimeZone", null, reset(setTimeZoneMethod), false },
    .{ "toDateTime", "intlcal_to_date_time", reset(toDateTime), false },
};

pub const entries = blk: {
    var n: usize = 1;
    for (methods) |m| {
        if (m[1] != null) n += 1;
    }
    var list: [n]php_intl.Entry = undefined;
    var i: usize = 0;
    for (methods) |m| if (m[1]) |f| {
        list[i] = .{ f, m[2] };
        i += 1;
    };
    list[i] = .{ "intlcal_set_time_zone", reset(setTimeZoneFunction) };
    break :blk list;
};

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    try def.methods.put(a, "__construct", .{ .name = "__construct", .arity = 0, .visibility = .private });
    try vm.native_fns.put(a, CLASS ++ "::__construct", constructRefused);
    inline for (methods) |m| {
        try def.methods.put(a, m[0], .{ .name = m[0], .arity = 0, .is_static = m[3] });
        try vm.native_fns.put(a, CLASS ++ "::" ++ m[0], m[2]);
    }
}
