// php's ext/intl/dateformat/dateformat_create.cpp: datefmt_create() and
// IntlDateFormatter's constructor
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const tz_class = @import("timezone_class.zig");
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

pub const UDAT_FULL = 0;
pub const UDAT_PATTERN = -2;

// INTL_UDATE_FMT_OK
fn styleOk(i: i64) bool {
    return switch (i) {
        0, 1, 2, 3, 128, 129, 130, 131, -1, -2 => true,
        else => false,
    };
}

// datefmt_ctor: false when it failed
fn ctor(ctx: *NativeContext, args: []const Value, obj: *PhpObject) RuntimeError!bool {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_arg = try call.strOrNull(0);
    const date_type: i64 = if (call.has(1)) try call.long(1) else UDAT_FULL;
    const time_type: i64 = if (call.has(2)) try call.long(2) else UDAT_FULL;
    const tz_arg = try tz_class.tzArg(call, 3);
    const cal_arg = try helpers.calArg(call, 4);
    const pattern = try call.strOrNull(5);

    const dfo = try df_class.fetch(ctx.vm, obj);
    if (dfo.udatf != null) {
        try intl_error.errorsSet(ctx.vm, &dfo.err, icu.U_ILLEGAL_ARGUMENT_ERROR, "cannot call constructor twice");
        return false;
    }
    if (!styleOk(date_type)) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "invalid date format style");
        return false;
    }
    if (!styleOk(time_type)) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "invalid time format style");
        return false;
    }
    if (date_type == UDAT_PATTERN and time_type != UDAT_PATTERN) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "datefmt_create: time format must be IntlDateFormatter::PATTERN if date format is IntlDateFormatter::PATTERN");
        return false;
    }
    const locale_len = if (locale_arg) |l| l.len else 0;
    if (locale_len > php_intl.max_locale_len) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Locale string too long, should be no longer than {d} characters", .{php_intl.max_locale_len});
        defer ctx.allocator.free(msg);
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
        return false;
    }
    const locale_str: [:0]const u8 = if (locale_len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(locale_arg.?);
    const canonicalized = try php_intl.canonicalizeLocale(ctx.allocator, locale_str);
    defer if (canonicalized) |c| ctx.allocator.free(c);
    const final_locale: [:0]const u8 = canonicalized orelse locale_str;

    var bogus: i32 = 0;
    var iso3_len: i32 = 0;
    icu.zphp_locale_check(final_locale.ptr, &bogus, &iso3_len);
    if (bogus != 0 or (locale_len == 1 and locale_str[0] != 'C') or (locale_len > 1 and iso3_len == 0)) {
        const e = call.argumentError("ValueError", 1, "\"{s}\" is invalid", .{locale_str});
        if (e == error.OutOfMemory) return e;
        return false;
    }

    const processed = (try helpers.processCalendarArg(ctx, cal_arg, final_locale, &dfo.err)) orelse return false;
    var cal_owned = processed.owned;
    defer if (cal_owned) icu.zphp_cal_delete(processed.cal);

    var zone: ?*icu.TimeZone = null;
    defer if (zone) |z| icu.zphp_tz_delete(z);
    if (tz_arg != .none or cal_owned) {
        zone = (try tz_class.processArgument(ctx, tz_arg, &dfo.err, 4)) orelse return false;
    }

    var svalue: ?[]u16 = null;
    defer if (svalue) |s| intl_convert.freeUtf16(ctx.allocator, s);
    if (pattern) |p| if (p.len > 0) {
        svalue = (try intl_convert.utf8ToUtf16(ctx.allocator, p, &dfo.err.code)) orelse {
            try intl_error.set(ctx.vm, null, dfo.err.code, "error converting pattern to UTF-16");
            return false;
        };
    };

    const pat_ptr: ?[*]const u16 = if (svalue) |s| s.ptr else null;
    const pat_len: i32 = if (svalue) |s| @intCast(s.len) else 0;
    dfo.udatf = icu.zphp_datefmt_open(@intCast(time_type), @intCast(date_type), final_locale.ptr, pat_ptr, pat_len, &dfo.err.code);
    if (svalue) |s| {
        if (dfo.udatf) |f| icu.zphp_datefmt_apply_pattern(f, 1, s.ptr, @intCast(s.len));
        if (icu.failure(dfo.err.code)) {
            try intl_error.set(ctx.vm, null, dfo.err.code, "error applying pattern");
            return finished(ctx);
        }
    }
    if (!icu.failure(dfo.err.code)) {
        const f = dfo.udatf.?;
        if (cal_owned) {
            icu.zphp_datefmt_adopt_calendar(f, processed.cal);
            cal_owned = false;
        } else icu.zphp_datefmt_set_calendar(f, processed.cal);
        if (zone) |z| {
            icu.zphp_datefmt_adopt_time_zone(f, z);
            zone = null;
        }
    } else {
        try intl_error.set(ctx.vm, null, dfo.err.code, "date formatter creation failed");
        return finished(ctx);
    }
    dfo.date_type = date_type;
    dfo.time_type = time_type;
    dfo.calendar = processed.cal_int_type;
    if (dfo.requested_locale) |l| dfo.a.free(l);
    dfo.requested_locale = try dfo.a.dupeSentinel(u8, final_locale, 0);
    return finished(ctx);
}

// `U_FAILURE(intl_error_get_code(NULL)) ? FAILURE : SUCCESS`
fn finished(ctx: *NativeContext) bool {
    return !icu.failure(intl_error.getCode(ctx.vm, null));
}

pub fn create(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.createObject(df_class.class_name);
    if (!try ctor(ctx, args, obj)) {
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.scalar(.null);
    }
    return NativeResult.borrowed(.{ .object = obj });
}

pub fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    _ = try ctor(ctx, args, obj);
    return NativeResult.scalar(.null);
}
