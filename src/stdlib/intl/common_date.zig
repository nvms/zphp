// php's ext/intl/common/common_date.cpp: ext/date's zones and instants as
// ICU time zones and milliseconds
const std = @import("std");
const icu = @import("icu.zig");
const intl_error = @import("intl_error.zig");
const IntlError = intl_error.IntlError;
const datetime = @import("../datetime.zig");
const dp = @import("../date_parse.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const U_MILLIS_PER_SECOND = 1000.0;

// timezone_convert_datetimezone: the zone of a DateTime or DateTimeZone
pub fn convertDateTimeZone(ctx: *NativeContext, info: datetime.ZoneInfo, outside_error: ?*IntlError) RuntimeError!?*icu.TimeZone {
    var buf: [64]u8 = undefined;
    const id: []const u8 = switch (info.kind) {
        dp.ZONETYPE_OFFSET => blk: {
            const offset_mins: i64 = @divTrunc(info.offset, 60);
            const hours = @divTrunc(offset_mins, 60);
            var minutes = offset_mins - hours * 60;
            if (minutes < 0) minutes = -minutes;
            if (offset_mins <= -24 * 60 or offset_mins >= 24 * 60) {
                try intl_error.errorsSet(ctx.vm, outside_error, icu.U_ILLEGAL_ARGUMENT_ERROR, "object has a time zone offset that is too large");
                return null;
            }
            // "GMT%+03d:%02d"
            const sign: u8 = if (hours < 0) '-' else '+';
            break :blk std.fmt.bufPrint(&buf, "GMT{c}{d:0>2}:{d:0>2}", .{ sign, @abs(hours), @as(u64, @intCast(minutes)) }) catch unreachable;
        },
        dp.ZONETYPE_ABBR => blk: {
            const n = @min(info.name.len, buf.len);
            for (info.name[0..n], 0..) |c, i| buf[i] = std.ascii.toUpper(c);
            break :blk buf[0..n];
        },
        else => info.name,
    };
    const tz = icu.zphp_tz_create_inv(id.ptr, @intCast(id.len)) orelse return null;
    if (icu.zphp_tz_is_unknown(tz) != 0) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "time zone id '{s}' extracted from ext/date DateTimeZone not recognized", .{id});
        defer ctx.allocator.free(msg);
        try intl_error.errorsSet(ctx.vm, outside_error, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
        icu.zphp_tz_delete(tz);
        return null;
    }
    return tz;
}

// DateTimeInterface::getTimestamp() through the object's own method (a
// subclass may override it)
fn callGetTimestamp(ctx: *NativeContext, obj: *PhpObject) RuntimeError!Value {
    return ctx.callMethod(obj, "getTimestamp", &.{});
}

// intl_datetime_decompose: the instant in milliseconds and the zone of a
// DateTimeInterface; false on failure
pub fn datetimeDecompose(ctx: *NativeContext, obj: *PhpObject, millis: ?*f64, tz: ?*?*icu.TimeZone, err: ?*IntlError) RuntimeError!bool {
    if (err) |e| if (icu.failure(e.code)) return false;
    if (millis) |m| m.* = std.math.nan(f64);
    if (tz) |t| t.* = null;
    if (millis) |m| {
        const ret = callGetTimestamp(ctx, obj) catch |e| {
            if (ctx.vm.pending_exception != null) return false;
            return e;
        };
        if (ctx.vm.pending_exception != null) return false;
        if (ret != .int) {
            ctx.vm.releaseValue(ret);
            const msg = try std.fmt.allocPrint(ctx.allocator, "{s}::getTimestamp() did not return an int", .{obj.class_name});
            defer ctx.allocator.free(msg);
            try intl_error.errorsSet(ctx.vm, err, icu.U_INTERNAL_PROGRAM_ERROR, msg);
            return false;
        }
        m.* = U_MILLIS_PER_SECOND * @as(f64, @floatFromInt(ret.int)) + @as(f64, @floatFromInt(@divTrunc(datetime.microseconds(obj), 1000)));
    }
    if (tz) |t| {
        const info = datetime.zoneInfo(obj) orelse {
            const msg = try std.fmt.allocPrint(ctx.allocator, "the {s} object is not properly initialized", .{obj.class_name});
            defer ctx.allocator.free(msg);
            try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
            return false;
        };
        t.* = try convertDateTimeZone(ctx, info, null);
        if (t.* == null) {
            try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "could not convert DateTime's time zone");
            return false;
        }
    }
    return true;
}

// intl_zval_to_millis
pub fn zvalToMillis(ctx: *NativeContext, z: Value, err: ?*IntlError) RuntimeError!f64 {
    var rv: f64 = std.math.nan(f64);
    if (err) |e| if (icu.failure(e.code)) return rv;
    switch (z) {
        .string => |s| {
            const bytes = s.bytes();
            if (Value.isNumericString(bytes)) {
                const trimmed = std.mem.trim(u8, bytes, " \t\n\r\x0b\x0c");
                if (std.fmt.parseInt(i64, trimmed, 10)) |lv| {
                    rv = U_MILLIS_PER_SECOND * @as(f64, @floatFromInt(lv));
                } else |_| {
                    rv = Value.toFloat(z) * U_MILLIS_PER_SECOND;
                }
            } else {
                const msg = try std.fmt.allocPrint(ctx.allocator, "string '{s}' is not numeric, which would be required for it to be a valid date", .{bytes});
                defer ctx.allocator.free(msg);
                try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
            }
        },
        .int => |n| rv = U_MILLIS_PER_SECOND * @as(f64, @floatFromInt(n)),
        .float => |f| rv = U_MILLIS_PER_SECOND * f,
        .object => |o| {
            if (ctx.vm.isInstanceOf(o.class_name, "DateTimeInterface")) {
                _ = try datetimeDecompose(ctx, o, &rv, null, err);
            } else if (ctx.vm.isInstanceOf(o.class_name, "IntlCalendar")) {
                if (@import("calendar_class.zig").nativeCalendar(o)) |cal| {
                    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
                    rv = icu.zphp_cal_get_time(cal, &status);
                    if (icu.failure(status)) try intl_error.errorsSet(ctx.vm, err, status, "call to internal Calendar::getTime() has failed");
                } else {
                    try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "IntlCalendar object is not properly constructed");
                }
            } else {
                try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "invalid object type for date/time (only IntlCalendar and DateTimeInterface permitted)");
            }
        },
        else => try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "invalid PHP type for date"),
    }
    return rv;
}
