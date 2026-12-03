// php's ext/intl/dateformat/dateformat_format.cpp and
// dateformat_format_object.cpp: datefmt_format() and
// IntlDateFormatter::formatObject()
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const common_date = @import("common_date.zig");
const cal_class = @import("calendar_class.zig");
const df_class = @import("dateformat_class.zig");
const attr = @import("dateformat_attr.zig");
const sic = @import("../spl_iterator_classes.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const DateFormatObject = df_class.DateFormatObject;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// internal_format
fn internalFormat(ctx: *NativeContext, dfo: *DateFormatObject, timestamp: f64) RuntimeError!NativeResult {
    var needed: i32 = icu.zphp_datefmt_format(dfo.udatf.?, timestamp, null, 0, &dfo.err.code);
    var formatted: ?[]u16 = null;
    defer if (formatted) |f| ctx.allocator.free(f);
    if (dfo.err.code == icu.U_BUFFER_OVERFLOW_ERROR) {
        dfo.err.code = icu.U_ZERO_ERROR;
        formatted = try ctx.allocator.alloc(u16, @intCast(needed));
        needed = icu.zphp_datefmt_format(dfo.udatf.?, timestamp, formatted.?.ptr, needed, &dfo.err.code);
    }
    if (!try attr.checkStatus(ctx, dfo, "Date formatting failed")) return falseResult();
    return attr.utf8Result(ctx, dfo, if (formatted) |f| f[0..@intCast(needed)] else &.{});
}

// internal_get_arr_ele
fn arrayElement(ctx: *NativeContext, dfo: *DateFormatObject, arr: *PhpArray, comptime key_name: []const u8) RuntimeError!i32 {
    if (icu.failure(dfo.err.code)) return 0;
    const entry = arr.getPtr(.{ .string = Value.String.borrowed(key_name) }) orelse return 0;
    const v = if (entry.ref) |cell| cell.* else entry.value;
    if (v != .int) {
        try intl_error.errorsSet(ctx.vm, &dfo.err, icu.U_ILLEGAL_ARGUMENT_ERROR, "parameter array contains a non-integer element for key '" ++ key_name ++ "'");
        return 0;
    }
    if (v.int > std.math.maxInt(i32) or v.int < std.math.minInt(i32)) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "value {d} is out of bounds for a 32-bit integer in key '" ++ key_name ++ "'", .{v.int});
        defer ctx.allocator.free(msg);
        try intl_error.errorsSet(ctx.vm, &dfo.err, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
        return 0;
    }
    return @intCast(v.int);
}

// internal_get_timestamp
fn arrayTimestamp(ctx: *NativeContext, dfo: *DateFormatObject, arr: *PhpArray) RuntimeError!f64 {
    // tm_year counts from 1900, tm_mon from 0 as ICU's months do
    const year = (try arrayElement(ctx, dfo, arr, "tm_year")) +% 1900;
    const month = try arrayElement(ctx, dfo, arr, "tm_mon");
    const hour = try arrayElement(ctx, dfo, arr, "tm_hour");
    const minute = try arrayElement(ctx, dfo, arr, "tm_min");
    const second = try arrayElement(ctx, dfo, arr, "tm_sec");
    const mday = try arrayElement(ctx, dfo, arr, "tm_mday");
    if (dfo.err.code != icu.U_ZERO_ERROR) {
        // ucal_clone refuses to run on a failed status
        try intl_error.errorsSet(ctx.vm, &dfo.err, dfo.err.code, "error cloning calendar");
        return 0;
    }
    return icu.zphp_datefmt_array_millis(dfo.udatf.?, year, month, mday, hour, minute, second, &dfo.err.code);
}

pub fn format(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(df_class.class_name);
    const zarg = call.arg(0);
    const dfo = try df_class.fetchConstructed(ctx, obj);
    var timestamp: f64 = 0;
    if (zarg == .array) {
        if (zarg.array.length() == 0) return falseResult();
        timestamp = try arrayTimestamp(ctx, dfo, zarg.array);
        if (!try attr.checkStatus(ctx, dfo, "date formatting failed")) return falseResult();
    } else {
        timestamp = try common_date.zvalToMillis(ctx, zarg, &dfo.err);
        if (icu.failure(dfo.err.code)) return falseResult();
    }
    return internalFormat(ctx, dfo, timestamp);
}

// DateFormat::EStyle values formatObject() takes
fn validFormat(v: Value) bool {
    if (v != .int) return false;
    return switch (v.int) {
        -1, 0, 1, 2, 3, 128, 129, 130, 131 => true,
        else => false,
    };
}

const kDefault = 2;
const kNone = -1;
const kRelative = 128;

pub fn formatObject(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const v = call.arg(0);
    if (v != .object) return call.zpp().typeError(0, call.paramName(0), "object");
    const object = v.object;
    const format_arg: Value = if (call.has(1)) call.arg(1) else .null;
    const locale_arg = try call.strOrNull(2);
    const locale = if (locale_arg) |l| try ctx.vm.transientZ(l) else try php_intl.localeGetDefault(ctx.vm);

    var date_style: i64 = kDefault;
    var time_style: i64 = kDefault;
    var pattern: ?[]const u8 = null;
    var pattern_owned: ?Value = null;
    defer if (pattern_owned) |p| sic.releaseString(p);
    switch (format_arg) {
        .null, .undef => {},
        .array => |ht| {
            if (ht.length() != 2) {
                try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "bad format; if array, it must have two elements");
                return falseResult();
            }
            for (ht.entries.items, 0..) |e, idx| {
                const z = if (e.ref) |cell| cell.* else e.value;
                if (!validFormat(z)) {
                    try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, if (idx == 0)
                        "bad format; the date format (first element of the array) is not valid"
                    else
                        "bad format; the time format (second element of the array) is not valid");
                    return falseResult();
                }
                if (idx == 0) date_style = z.int else time_style = z.int;
            }
        },
        .int => {
            if (!validFormat(format_arg)) {
                try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "the date/time format type is invalid");
                return falseResult();
            }
            date_style = format_arg.int;
            time_style = format_arg.int;
        },
        else => {
            const s = try sic.toPhpString(ctx, format_arg);
            if (s != .string) return error.RuntimeError;
            pattern_owned = s;
            if (s.string.bytes().len == 0) {
                try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "the format is empty");
                return falseResult();
            }
            pattern = s.string.bytes();
        },
    }
    // ICU has no relative time styles
    if (time_style != kNone) time_style &= ~@as(i64, kRelative);

    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    var date: f64 = 0;
    var zone: *icu.TimeZone = undefined;
    var cal: *icu.Calendar = undefined;
    if (ctx.vm.isInstanceOf(object.class_name, cal_class.class_name)) {
        const obj_cal = cal_class.nativeCalendar(object) orelse {
            try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "bad IntlCalendar instance: not initialized properly");
            return falseResult();
        };
        zone = icu.zphp_cal_get_time_zone(obj_cal).?;
        date = icu.zphp_cal_get_time(obj_cal, &status);
        if (icu.failure(status)) {
            icu.zphp_tz_delete(zone);
            try intl_error.set(ctx.vm, null, status, "error obtaining instant from IntlCalendar");
            return falseResult();
        }
        cal = icu.zphp_cal_clone(obj_cal).?;
    } else if (ctx.vm.isInstanceOf(object.class_name, "DateTimeInterface")) {
        var tz: ?*icu.TimeZone = null;
        if (!try common_date.datetimeDecompose(ctx, object, &date, &tz, null)) return falseResult();
        zone = tz.?;
        cal = icu.zphp_gregcal_create_for_locale(locale.ptr, &status) orelse {
            icu.zphp_tz_delete(zone);
            try intl_error.set(ctx.vm, null, status, "could not create GregorianCalendar");
            return falseResult();
        };
        if (icu.failure(status)) {
            icu.zphp_cal_delete(cal);
            icu.zphp_tz_delete(zone);
            try intl_error.set(ctx.vm, null, status, "could not create GregorianCalendar");
            return falseResult();
        }
    } else {
        try intl_error.set(ctx.vm, null, status, "the passed object must be an instance of either IntlCalendar or DateTimeInterface");
        return falseResult();
    }

    var upattern: ?[]u16 = null;
    defer if (upattern) |u| intl_convert.freeUtf16(ctx.allocator, u);
    if (pattern) |p| {
        // UnicodeString::fromUTF8 substitutes what isn't UTF-8
        var st: icu.UErrorCode = icu.U_ZERO_ERROR;
        upattern = try intl_convert.utf8ToUtf16(ctx.allocator, p, &st);
        if (upattern == null) upattern = try substituteUtf16(ctx, p);
    }
    const result = icu.zphp_datefmt_format_object(
        if (upattern) |u| u.ptr else null,
        if (upattern) |u| @intCast(u.len) else 0,
        @intCast(date_style),
        @intCast(time_style),
        locale.ptr,
        cal,
        zone,
        date,
        &status,
    ) orelse {
        try intl_error.set(ctx.vm, null, status, if (pattern != null) "could not create SimpleDateFormat" else "could not create DateFormat");
        return falseResult();
    };
    defer icu.zphp_ustr_free(result);
    const out = (try intl_convert.charFromString(ctx.allocator, result, &status)) orelse {
        try intl_error.set(ctx.vm, null, status, "error converting result to UTF-8");
        return falseResult();
    };
    return php_intl.ownedStringResult(ctx, out);
}

// UTF-16 of bytes that aren't all UTF-8, U+FFFD for each bad sequence
fn substituteUtf16(ctx: *NativeContext, s: []const u8) RuntimeError![]u16 {
    var list: std.ArrayListUnmanaged(u16) = .empty;
    defer list.deinit(ctx.allocator);
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        if (n > 0 and i + n <= s.len) {
            if (std.unicode.utf8Decode(s[i .. i + n])) |cp| {
                if (cp >= 0x10000) {
                    const v = cp - 0x10000;
                    try list.append(ctx.allocator, @intCast(0xd800 + (v >> 10)));
                    try list.append(ctx.allocator, @intCast(0xdc00 + (v & 0x3ff)));
                } else try list.append(ctx.allocator, @intCast(cp));
                i += n;
                continue;
            } else |_| {}
        }
        try list.append(ctx.allocator, 0xfffd);
        i += 1;
    }
    const out = try ctx.allocator.alloc(u16, list.items.len + 1);
    @memcpy(out[0..list.items.len], list.items);
    return out[0..list.items.len];
}
