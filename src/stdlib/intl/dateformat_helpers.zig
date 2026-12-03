// php's ext/intl/dateformat/dateformat_helpers.cpp: the calendar argument of
// IntlDateFormatter's constructor and setCalendar()
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const cal_class = @import("calendar_class.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

pub const UCAL_TRADITIONAL = 0;
pub const UCAL_GREGORIAN = 1;
// a pure proleptic gregorian calendar (ICU has no such type)
pub const UCAL_PHP_PROLEPTIC_GREGORIAN = -16;

// Z_PARAM_OBJ_OF_CLASS_OR_LONG_OR_NULL(IntlCalendar)
pub const CalArg = union(enum) { none, object: *PhpObject, long: i64 };

pub fn calArg(call: Call, i: usize) RuntimeError!CalArg {
    if (!call.has(i)) return .none;
    const v = call.arg(i);
    switch (v) {
        .null, .undef => return .none,
        .object => |o| if (call.vm().isInstanceOf(o.class_name, cal_class.class_name)) return .{ .object = o },
        else => {},
    }
    if (v == .object or v == .array) return call.zpp().typeError(call.index(i), call.paramName(call.index(i)), "IntlCalendar|int|null");
    return .{ .long = try call.zpp().longAs(call.index(i), call.paramName(call.index(i)), "IntlCalendar|int|null") };
}

pub const Processed = struct { cal: *icu.Calendar, cal_int_type: i64, owned: bool };

// datefmt_process_calendar_arg: null after setting err
pub fn processCalendarArg(ctx: *NativeContext, arg: CalArg, locale: [:0]const u8, err: ?*IntlError) RuntimeError!?Processed {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    var out: Processed = undefined;
    var cal: ?*icu.Calendar = null;
    switch (arg) {
        .none => {
            cal = icu.zphp_gregcal_create_for_locale(locale.ptr, &status);
            out.owned = true;
            out.cal_int_type = UCAL_GREGORIAN;
        },
        .long => |v| {
            if (v != UCAL_TRADITIONAL and v != UCAL_GREGORIAN and v != UCAL_PHP_PROLEPTIC_GREGORIAN) {
                try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Invalid value for calendar type; it must be one of " ++
                    "IntlDateFormatter::TRADITIONAL (locale's default calendar) or" ++
                    " IntlDateFormatter::GREGORIAN or IntlDateFormatter::PROLEPTIC_GREGORIAN." ++
                    " Alternatively, it can be an " ++
                    "IntlCalendar object");
                return null;
            } else if (v == UCAL_TRADITIONAL) {
                cal = icu.zphp_cal_create_for_locale(locale.ptr, &status);
            } else {
                cal = icu.zphp_gregcal_create_for_locale(locale.ptr, &status);
                if (v == UCAL_PHP_PROLEPTIC_GREGORIAN) if (cal) |c| icu.zphp_gregcal_make_proleptic(c, &status);
            }
            out.owned = true;
            out.cal_int_type = v;
        },
        .object => |o| {
            cal = cal_class.nativeCalendar(o) orelse {
                try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Found unconstructed IntlCalendar object");
                return null;
            };
            out.owned = false;
            out.cal_int_type = -1;
        },
    }
    if (cal == null and !icu.failure(status)) status = icu.U_MEMORY_ALLOCATION_ERROR;
    if (icu.failure(status)) {
        if (out.owned) if (cal) |c| icu.zphp_cal_delete(c);
        try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Failure instantiating calendar");
        return null;
    }
    out.cal = cal.?;
    return out;
}
