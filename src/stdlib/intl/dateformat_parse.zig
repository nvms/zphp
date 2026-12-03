// php's ext/intl/dateformat/dateformat_parse.cpp: datefmt_parse(),
// datefmt_localtime() and IntlDateFormatter::parseToCalendar()
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const df_class = @import("dateformat_class.zig");
const attr = @import("dateformat_attr.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const DateFormatObject = df_class.DateFormatObject;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// the position argument's checks; null means the function answers false
const Pos = union(enum) { none, pos: i32, refused };

fn parsePos(call: Call, v: Value, text_len: usize, number: usize, allow_minus_one: bool) RuntimeError!Pos {
    const long_pos = (try php_intl.tryGetLong(call.ctx, v)) orelse {
        if (call.vm().pending_exception != null) return error.RuntimeError;
        return call.argumentError("TypeError", number, "must be of type int, {s} given", .{v.valueName()});
    };
    if (long_pos < std.math.minInt(i32) or long_pos > std.math.maxInt(i32)) {
        intl_error.setCode(call.vm(), null, icu.U_ILLEGAL_ARGUMENT_ERROR);
        try intl_error.setCustomMsg(call.vm(), null, "String index is out of valid range.");
        return .refused;
    }
    const pos: i32 = @intCast(long_pos);
    if (allow_minus_one and pos == -1) return .{ .pos = pos };
    // (size_t)parse_pos > text_len
    if (pos < 0 or @as(usize, @intCast(pos)) > text_len) return .refused;
    return .{ .pos = pos };
}

// internal_parse_to_timestamp
fn parseToTimestamp(ctx: *NativeContext, dfo: *DateFormatObject, text: []const u8, parse_pos: ?*i32, update_calendar: bool) RuntimeError!NativeResult {
    const utext = (try intl_convert.utf8ToUtf16(ctx.allocator, text, &dfo.err.code)) orelse {
        _ = try attr.checkStatus(ctx, dfo, "Error converting timezone to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, utext);
    if (parse_pos) |p| if (!intl_convert.utf8OffsetToUtf16(text, p, &dfo.err.code)) {
        _ = try attr.checkStatus(ctx, dfo, "Invalid UTF-8 offset");
        return falseResult();
    };
    var timestamp: f64 = 0;
    if (update_calendar) {
        icu.zphp_datefmt_parse_calendar(dfo.udatf.?, utext.ptr, @intCast(utext.len), parse_pos, &dfo.err.code);
        if (parse_pos) |p| p.* = intl_convert.utf16OffsetToUtf8(utext, p.*);
        if (!try attr.checkStatus(ctx, dfo, "Calendar parsing failed")) return falseResult();
        timestamp = icu.zphp_fmtcal_get_millis(icu.zphp_datefmt_calendar(dfo.udatf.?), &dfo.err.code);
    } else {
        timestamp = icu.zphp_datefmt_parse(dfo.udatf.?, utext.ptr, @intCast(utext.len), parse_pos, &dfo.err.code);
        if (parse_pos) |p| p.* = intl_convert.utf16OffsetToUtf8(utext, p.*);
    }
    if (!try attr.checkStatus(ctx, dfo, "Date parsing failed")) return falseResult();
    // seconds
    const result = timestamp / 1000.0;
    if (result > 9.223372036854775807e18 or result < -9.223372036854775808e18) {
        return php_intl.doubleResult(if (result < 0) @ceil(result) else @floor(result));
    }
    return php_intl.longResult(@intFromFloat(result));
}

pub fn parse(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(df_class.class_name);
    const text = try call.str(0);
    const zpos: Value = if (call.has(1)) call.arg(1) else .null;
    const dfo = try df_class.fetchConstructed(ctx, obj);
    var pos: i32 = -1;
    const has_pos = call.has(1);
    if (has_pos) switch (try parsePos(call, zpos, text.len, if (call.has_this) 2 else 3, false)) {
        .pos => |p| pos = p,
        .refused => return falseResult(),
        .none => {},
    };
    const result = try parseToTimestamp(ctx, dfo, text, if (has_pos) &pos else null, false);
    if (has_pos) ctx.setCallerVar(call.index(1), args.len, .{ .int = pos });
    return result;
}

pub fn parseToCalendar(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const text = try call.str(0);
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const dfo = try df_class.fetchConstructed(ctx, obj);
    var pos: i32 = -1;
    const has_pos = call.has(1);
    if (has_pos) switch (try parsePos(call, call.arg(1), text.len, 2, true)) {
        .pos => |p| pos = p,
        .refused => return falseResult(),
        .none => {},
    };
    const result = try parseToTimestamp(ctx, dfo, text, if (has_pos) &pos else null, true);
    if (has_pos) ctx.setCallerVar(1, args.len, .{ .int = pos });
    return result;
}

const localtime_fields = [_]struct { i32, []const u8 }{
    .{ 13, "tm_sec" },
    .{ 12, "tm_min" },
    .{ 11, "tm_hour" },
    .{ 1, "tm_year" },
    .{ 5, "tm_mday" },
    .{ 7, "tm_wday" },
    .{ 6, "tm_yday" },
    .{ 2, "tm_mon" },
};

// internal_parse_to_localtime
fn parseToLocaltime(ctx: *NativeContext, dfo: *DateFormatObject, text: []const u8, parse_pos: ?*i32) RuntimeError!NativeResult {
    const utext = (try intl_convert.utf8ToUtf16(ctx.allocator, text, &dfo.err.code)) orelse {
        _ = try attr.checkStatus(ctx, dfo, "Error converting timezone to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, utext);
    if (parse_pos) |p| if (!intl_convert.utf8OffsetToUtf16(text, p, &dfo.err.code)) {
        _ = try attr.checkStatus(ctx, dfo, "Invalid UTF-8 offset");
        return falseResult();
    };
    icu.zphp_datefmt_parse_calendar(dfo.udatf.?, utext.ptr, @intCast(utext.len), parse_pos, &dfo.err.code);
    if (parse_pos) |p| p.* = intl_convert.utf16OffsetToUtf8(utext, p.*);
    if (!try attr.checkStatus(ctx, dfo, "Date parsing failed")) return falseResult();
    const cal = icu.zphp_datefmt_calendar(dfo.udatf.?);
    const out = try ctx.createArray();
    for (localtime_fields) |f| {
        var v: i64 = icu.zphp_fmtcal_get(cal, f[0], &dfo.err.code);
        if (!try attr.checkStatus(ctx, dfo, "Date parsing - localtime failed : could not get a field from calendar")) return falseResult();
        // tm_year counts from 1900, tm_wday from 0
        if (std.mem.eql(u8, f[1], "tm_year")) v -= 1900 else if (std.mem.eql(u8, f[1], "tm_wday")) v -= 1;
        try out.set(ctx.allocator, .{ .string = Value.String.borrowed(f[1]) }, .{ .int = v });
    }
    const in_dst = icu.zphp_fmtcal_in_daylight_time(cal, &dfo.err.code);
    if (!try attr.checkStatus(ctx, dfo, "Date parsing - localtime failed : while checking if currently in DST.")) return falseResult();
    try out.set(ctx.allocator, .{ .string = Value.String.borrowed("tm_isdst") }, .{ .int = @intFromBool(in_dst == 1) });
    return NativeResult.borrowed(.{ .array = out });
}

pub fn localtime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(df_class.class_name);
    const text = try call.str(0);
    const zpos: Value = if (call.has(1)) call.arg(1) else .null;
    const dfo = try df_class.fetchConstructed(ctx, obj);
    var pos: i32 = -1;
    const has_pos = call.has(1);
    if (has_pos) switch (try parsePos(call, zpos, text.len, if (call.has_this) 2 else 3, false)) {
        .pos => |p| pos = p,
        .refused => return falseResult(),
        .none => {},
    };
    const result = try parseToLocaltime(ctx, dfo, text, if (has_pos) &pos else null);
    if (has_pos) ctx.setCallerVar(call.index(1), args.len, .{ .int = pos });
    return result;
}
