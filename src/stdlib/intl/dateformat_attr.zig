// php's ext/intl/dateformat/dateformat_attr.cpp and dateformat_attrcpp.cpp:
// IntlDateFormatter's getters and setters
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const tz_class = @import("timezone_class.zig");
const cal_class = @import("calendar_class.zig");
const df_class = @import("dateformat_class.zig");
const helpers = @import("dateformat_helpers.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const DateFormatObject = df_class.DateFormatObject;
const CLASS = df_class.class_name;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// INTL_METHOD_CHECK_STATUS
pub fn checkStatus(ctx: *NativeContext, dfo: *DateFormatObject, comptime msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, dfo.err.code);
    if (icu.failure(dfo.err.code)) {
        try intl_error.errorsSetCustomMsg(ctx.vm, &dfo.err, msg);
        return false;
    }
    return true;
}

// INTL_METHOD_RETVAL_UTF8
pub fn utf8Result(ctx: *NativeContext, dfo: *DateFormatObject, units: []const u16) RuntimeError!NativeResult {
    const out = try intl_convert.utf16ToUtf8(ctx.allocator, units, &dfo.err.code);
    if (!try checkStatus(ctx, dfo, "Error converting value to UTF-8")) return falseResult();
    return php_intl.ownedStringResult(ctx, out.?);
}

fn fetchThis(ctx: *NativeContext, args: []const Value) RuntimeError!struct { Call, *DateFormatObject } {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    return .{ call, try df_class.fetchConstructed(ctx, obj) };
}

pub fn getDateType(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    if (!try checkStatus(ctx, dfo, "Error getting formatter datetype.")) return falseResult();
    return php_intl.longResult(dfo.date_type);
}

pub fn getTimeType(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    if (!try checkStatus(ctx, dfo, "Error getting formatter timetype.")) return falseResult();
    return php_intl.longResult(dfo.time_type);
}

pub fn getPattern(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    var stack: [64]u16 = undefined;
    var length = icu.zphp_datefmt_to_pattern(dfo.udatf.?, 0, &stack, stack.len, &dfo.err.code);
    var heap: ?[]u16 = null;
    defer if (heap) |h| ctx.allocator.free(h);
    var value: []const u16 = undefined;
    if (dfo.err.code == icu.U_BUFFER_OVERFLOW_ERROR and length >= stack.len) {
        length += 1;
        dfo.err.code = icu.U_ZERO_ERROR;
        heap = try ctx.allocator.alloc(u16, @intCast(length));
        length = icu.zphp_datefmt_to_pattern(dfo.udatf.?, 0, heap.?.ptr, length, &dfo.err.code);
        value = heap.?[0..@intCast(@max(length, 0))];
    } else value = stack[0..@intCast(@max(@min(length, stack.len), 0))];
    if (!try checkStatus(ctx, dfo, "Error getting formatter pattern")) return falseResult();
    return utf8Result(ctx, dfo, value);
}

pub fn setPattern(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const value = try call.str(0);
    const dfo = try df_class.fetchConstructed(ctx, obj);
    const svalue = try intl_convert.utf8ToUtf16(ctx.allocator, value, &dfo.err.code);
    defer if (svalue) |s| intl_convert.freeUtf16(ctx.allocator, s);
    if (!try checkStatus(ctx, dfo, "Error converting pattern to UTF-16")) return falseResult();
    icu.zphp_datefmt_apply_pattern(dfo.udatf.?, 0, svalue.?.ptr, @intCast(svalue.?.len));
    if (!try checkStatus(ctx, dfo, "Error setting symbol value")) return falseResult();
    return php_intl.boolResult(true);
}

pub fn getLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const loc_type: i64 = if (call.has(0)) try call.long(0) else icu.ULOC_ACTUAL_LOCALE;
    const dfo = try df_class.fetchConstructed(ctx, obj);
    const loc = icu.zphp_datefmt_get_locale(dfo.udatf.?, @truncate(loc_type), &dfo.err.code);
    if (!try checkStatus(ctx, dfo, "Error getting locale")) return falseResult();
    return php_intl.stringResult(ctx, if (loc) |l| std.mem.span(l) else "");
}

pub fn isLenient(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    return php_intl.boolResult(icu.zphp_datefmt_is_lenient(dfo.udatf.?) != 0);
}

pub fn setLenient(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const lenient = try call.boolean(0);
    const dfo = try df_class.fetchConstructed(ctx, obj);
    icu.zphp_datefmt_set_lenient(dfo.udatf.?, @intFromBool(lenient));
    return NativeResult.scalar(.null);
}

pub fn getTimeZoneId(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    const id = icu.zphp_datefmt_time_zone_id(dfo.udatf.?);
    defer icu.zphp_ustr_free(id);
    const out = try intl_convert.charFromString(ctx.allocator, id, &dfo.err.code);
    if (!try checkStatus(ctx, dfo, "Could not convert time zone id to UTF-8")) {
        if (out) |o| ctx.allocator.free(o);
        return falseResult();
    }
    return php_intl.ownedStringResult(ctx, out orelse try ctx.allocator.alloc(u8, 0));
}

pub fn getTimeZone(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    const zone = icu.zphp_datefmt_get_time_zone(dfo.udatf.?) orelse {
        try intl_error.errorsSet(ctx.vm, &dfo.err, icu.U_MEMORY_ALLOCATION_ERROR, "Out of memory when cloning time zone");
        return falseResult();
    };
    return NativeResult.borrowed(try tz_class.construct(ctx, zone));
}

pub fn setTimeZoneFunction(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    call.has_this = false;
    const obj = try call.object(CLASS);
    const tz_arg = try tz_class.tzArg(call, 0);
    const dfo = try df_class.fetchConstructed(ctx, obj);
    const zone = (try tz_class.processArgument(ctx, tz_arg, &dfo.err, 2)) orelse return falseResult();
    icu.zphp_datefmt_adopt_time_zone(dfo.udatf.?, zone);
    return php_intl.boolResult(true);
}

pub fn setTimeZoneMethod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const tz_arg = try tz_class.tzArg(call, 0);
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const dfo = try df_class.fetchConstructed(ctx, obj);
    const zone = (try tz_class.processArgument(ctx, tz_arg, &dfo.err, 1)) orelse return falseResult();
    icu.zphp_datefmt_adopt_time_zone(dfo.udatf.?, zone);
    return php_intl.boolResult(true);
}

pub fn getCalendar(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    // an IntlCalendar was given to the constructor
    if (dfo.calendar == -1) return falseResult();
    return php_intl.longResult(dfo.calendar);
}

pub fn getCalendarObject(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const dfo = try fetchThis(ctx, args);
    const cal = icu.zphp_datefmt_get_calendar_clone(dfo.udatf.?) orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(try cal_class.create(ctx, cal));
}

pub fn setCalendar(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const arg = try helpers.calArg(call, 0);
    const dfo = try df_class.fetchConstructed(ctx, obj);
    // the requested locale keeps modifiers such as @calendar, which the
    // formatter's actual locale loses
    const locale: [:0]const u8 = dfo.requested_locale orelse "";
    const processed = (try helpers.processCalendarArg(ctx, arg, locale, &dfo.err)) orelse return falseResult();
    var cal = processed.cal;
    if (processed.owned) {
        // a calendar type keeps the formatter's time zone
        const old = icu.zphp_datefmt_get_time_zone(dfo.udatf.?) orelse {
            icu.zphp_cal_delete(cal);
            try intl_error.errorsSet(ctx.vm, &dfo.err, icu.U_MEMORY_ALLOCATION_ERROR, "Out of memory when cloning calendar");
            return falseResult();
        };
        icu.zphp_cal_adopt_time_zone(cal, old);
    } else {
        cal = icu.zphp_cal_clone(cal) orelse {
            try intl_error.errorsSet(ctx.vm, &dfo.err, icu.U_MEMORY_ALLOCATION_ERROR, "Out of memory when cloning calendar");
            return falseResult();
        };
    }
    icu.zphp_datefmt_adopt_calendar(dfo.udatf.?, cal);
    dfo.calendar = processed.cal_int_type;
    return php_intl.boolResult(true);
}
