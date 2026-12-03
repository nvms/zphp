// php's ext/intl/calendar/calendar_class.cpp: IntlCalendar and
// IntlGregorianCalendar objects
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const tz_class = @import("timezone_class.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const object_properties = @import("../../runtime/object_properties.zig");
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const class_name = "IntlCalendar";
pub const gregorian_class_name = "IntlGregorianCalendar";

// UCAL_FIELD_COUNT, which grew with ICU 73's ordinal month
pub fn fieldCount() i64 {
    return icu.zphp_ucal_field_count();
}

// Calendar_object
pub const CalendarObject = struct {
    a: Allocator,
    err: IntlError = .{},
    ucal: ?*icu.Calendar = null,
};

pub fn state(obj: *PhpObject) ?*CalendarObject {
    if (obj.native.kind != .calendar or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

// calendar_fetch_native_calendar
pub fn nativeCalendar(obj: *PhpObject) ?*icu.Calendar {
    return if (state(obj)) |s| s.ucal else null;
}

// the object's state, made on first use, without touching its error
pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*CalendarObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(CalendarObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .calendar, .ptr = @intFromPtr(s) };
    return s;
}

// CALENDAR_METHOD_FETCH_OBJECT_NO_CHECK
pub fn fetch(vm: *VM, obj: *PhpObject) RuntimeError!*CalendarObject {
    const co = try peek(vm, obj);
    intl_error.reset(vm, &co.err);
    return co;
}

// CALENDAR_METHOD_FETCH_OBJECT
pub fn fetchConstructed(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*CalendarObject {
    const co = try fetch(ctx.vm, obj);
    if (co.ucal == null) return php_intl.throwError(ctx, "Error", "Found unconstructed IntlCalendar", .{});
    return co;
}

// calendar_object_create: an IntlGregorianCalendar for a gregorian calendar,
// an IntlCalendar otherwise; it takes the calendar
pub fn create(ctx: *NativeContext, cal: *icu.Calendar) RuntimeError!Value {
    const cls = if (icu.zphp_cal_is_gregorian(cal) != 0) gregorian_class_name else class_name;
    const obj = ctx.createObject(cls) catch |e| {
        icu.zphp_cal_delete(cal);
        return e;
    };
    const co = try peek(ctx.vm, obj);
    co.ucal = cal;
    return .{ .object = obj };
}

pub fn cleanup(obj: *PhpObject) bool {
    const co = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (co.ucal) |c| icu.zphp_cal_delete(c);
    co.err.deinit();
    co.a.destroy(co);
    obj.native = .{};
    return true;
}

// Calendar_clone_obj
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    const orig = state(src);
    if (orig == null or orig.?.ucal == null) {
        vm.setPendingException("Error", "Cannot clone uninitialized IntlCalendar") catch {};
        return false;
    }
    const s = vm.allocator.create(CalendarObject) catch return false;
    s.* = .{ .a = vm.allocator, .ucal = icu.zphp_cal_clone(orig.?.ucal.?) };
    copy.native = .{ .kind = .calendar, .ptr = @intFromPtr(s) };
    if (s.ucal == null) {
        vm.setPendingException("Error", "Failed to clone IntlCalendar") catch {};
        return false;
    }
    return true;
}

const debug_info_fields = [_]struct { i32, []const u8 }{
    .{ 0, "era" },
    .{ 1, "year" },
    .{ 2, "month" },
    .{ 3, "week of year" },
    .{ 4, "week of month" },
    .{ 6, "day of year" },
    .{ 5, "day of month" },
    .{ 7, "day of week" },
    .{ 8, "day of week in month" },
    .{ 9, "AM/PM" },
    .{ 10, "hour" },
    .{ 11, "hour of day" },
    .{ 12, "minute" },
    .{ 13, "second" },
    .{ 14, "millisecond" },
    .{ 15, "zone offset" },
    .{ 16, "DST offset" },
    .{ 17, "year for week of year" },
    .{ 18, "localized day of week" },
    .{ 19, "extended year" },
    .{ 20, "julian day" },
    .{ 21, "milliseconds in day" },
    .{ 22, "is leap month" },
};

fn key(s: []const u8) PhpArray.Key {
    return .{ .string = Value.String.borrowed(s) };
}

// Calendar_get_debug_info
fn debugProperties(ctx: *NativeContext, obj: *PhpObject, purpose: object_properties.Purpose) RuntimeError!?*PhpArray {
    if (purpose != .debug) return null;
    const out = try ctx.createArray();
    const cal = nativeCalendar(obj) orelse {
        try out.set(ctx.allocator, key("valid"), .{ .bool = false });
        return out;
    };
    try out.set(ctx.allocator, key("valid"), .{ .bool = true });
    try out.setCopiedString(ctx.allocator, key("type"), std.mem.span(icu.zphp_cal_get_type(cal)));
    try out.set(ctx.allocator, key("timeZone"), .{ .array = try tz_class.debugTable(ctx, icu.zphp_cal_time_zone_ref(cal)) });
    {
        var buf: [icu.ULOC_FULLNAME_CAPACITY]u8 = undefined;
        var uec: icu.UErrorCode = icu.U_ZERO_ERROR;
        icu.zphp_cal_get_locale(cal, icu.ULOC_VALID_LOCALE, &buf, buf.len, &uec);
        const text = if (icu.failure(uec)) std.mem.span(icu.zphp_u_error_name(uec)) else std.mem.sliceTo(&buf, 0);
        try out.setCopiedString(ctx.allocator, key("locale"), text);
    }
    const fields = try ctx.createArray();
    for (debug_info_fields) |f| {
        var uec: icu.UErrorCode = icu.U_ZERO_ERROR;
        const res = icu.zphp_cal_get(cal, f[0], &uec);
        if (icu.failure(uec)) {
            try fields.setCopiedString(ctx.allocator, key(f[1]), std.mem.span(icu.zphp_u_error_name(uec)));
        } else try fields.set(ctx.allocator, key(f[1]), .{ .int = res });
    }
    try out.set(ctx.allocator, key("fields"), .{ .array = fields });
    return out;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .native_cleanup = cleanup,
        .native_clone = cloneHook,
        .native_properties = debugProperties,
    };
    const consts = .{
        .{ "FIELD_ERA", 0 },                  .{ "FIELD_YEAR", 1 },           .{ "FIELD_MONTH", 2 },
        .{ "FIELD_WEEK_OF_YEAR", 3 },         .{ "FIELD_WEEK_OF_MONTH", 4 },  .{ "FIELD_DATE", 5 },
        .{ "FIELD_DAY_OF_YEAR", 6 },          .{ "FIELD_DAY_OF_WEEK", 7 },    .{ "FIELD_DAY_OF_WEEK_IN_MONTH", 8 },
        .{ "FIELD_AM_PM", 9 },                .{ "FIELD_HOUR", 10 },          .{ "FIELD_HOUR_OF_DAY", 11 },
        .{ "FIELD_MINUTE", 12 },              .{ "FIELD_SECOND", 13 },        .{ "FIELD_MILLISECOND", 14 },
        .{ "FIELD_ZONE_OFFSET", 15 },         .{ "FIELD_DST_OFFSET", 16 },    .{ "FIELD_YEAR_WOY", 17 },
        .{ "FIELD_DOW_LOCAL", 18 },           .{ "FIELD_EXTENDED_YEAR", 19 }, .{ "FIELD_JULIAN_DAY", 20 },
        .{ "FIELD_MILLISECONDS_IN_DAY", 21 }, .{ "FIELD_IS_LEAP_MONTH", 22 },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    try def.constants.put(a, "FIELD_FIELD_COUNT", .{ .int = fieldCount() });
    try def.constant_order.append(a, "FIELD_FIELD_COUNT");
    const consts2 = .{
        .{ "FIELD_DAY_OF_MONTH", 5 }, .{ "DOW_SUNDAY", 1 },              .{ "DOW_MONDAY", 2 },
        .{ "DOW_TUESDAY", 3 },        .{ "DOW_WEDNESDAY", 4 },           .{ "DOW_THURSDAY", 5 },
        .{ "DOW_FRIDAY", 6 },         .{ "DOW_SATURDAY", 7 },            .{ "DOW_TYPE_WEEKDAY", 0 },
        .{ "DOW_TYPE_WEEKEND", 1 },   .{ "DOW_TYPE_WEEKEND_OFFSET", 2 }, .{ "DOW_TYPE_WEEKEND_CEASE", 3 },
        .{ "WALLTIME_FIRST", 1 },     .{ "WALLTIME_LAST", 0 },           .{ "WALLTIME_NEXT_VALID", 2 },
    };
    inline for (consts2) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    try @import("calendar_methods.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);

    var greg = ClassDef{
        .name = gregorian_class_name,
        .parent = class_name,
        .native_cleanup = cleanup,
        .native_clone = cloneHook,
        .native_properties = debugProperties,
    };
    try @import("gregoriancalendar_methods.zig").registerMethods(vm, a, &greg);
    try vm.classes.put(a, gregorian_class_name, greg);
}
