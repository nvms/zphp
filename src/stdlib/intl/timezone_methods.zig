// php's ext/intl/timezone/timezone_methods.cpp: IntlTimeZone's methods and
// the intltz_* functions
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const common_date = @import("common_date.zig");
const common_enum = @import("common_enum.zig");
const tz_class = @import("timezone_class.zig");
const datetime = @import("../datetime.zig");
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

const reset = php_intl.withErrorReset;
const plain = php_intl.plain;
const CLASS = tz_class.class_name;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// intl_stringFromChar for an id; null after setting the global error
fn idToUtf16(ctx: *NativeContext, id: []const u8, comptime on_fail: []const u8) RuntimeError!?[]u16 {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    if (try intl_convert.utf8ToUtf16(ctx.allocator, id, &status)) |u| return u;
    try intl_error.set(ctx.vm, null, status, on_fail);
    return null;
}

// a UStr's UTF-8 result; false with `msg` when it doesn't convert
fn ustrResult(ctx: *NativeContext, s: *icu.UStr, err: ?*intl_error.IntlError, comptime msg: []const u8) RuntimeError!NativeResult {
    defer icu.zphp_ustr_free(s);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const out = try intl_convert.utf16ToUtf8(ctx.allocator, icu.ustrSlice(s), &status);
    if (err) |e| {
        e.code = status;
        intl_error.setCode(ctx.vm, null, status);
        if (icu.failure(status)) {
            try intl_error.errorsSetCustomMsg(ctx.vm, e, msg);
            return falseResult();
        }
    } else {
        intl_error.setCode(ctx.vm, null, status);
        if (icu.failure(status)) {
            try intl_error.setCustomMsg(ctx.vm, null, msg);
            return falseResult();
        }
    }
    return php_intl.ownedStringResult(ctx, out.?);
}

// INTL_CHECK_STATUS: the global error from status, false when it failed
fn checkStatus(ctx: *NativeContext, status: icu.UErrorCode, comptime msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, status);
    if (icu.failure(status)) {
        try intl_error.setCustomMsg(ctx.vm, null, msg);
        return false;
    }
    return true;
}

// INTL_METHOD_CHECK_STATUS
fn checkObjectStatus(ctx: *NativeContext, err: *intl_error.IntlError, comptime msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, err.code);
    if (icu.failure(err.code)) {
        try intl_error.errorsSetCustomMsg(ctx.vm, err, msg);
        return false;
    }
    return true;
}

fn createTimeZone(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str_id = try call.str(0);
    const id = (try idToUtf16(ctx, str_id, "could not convert time zone id to UTF-16")) orelse return NativeResult.scalar(.null);
    defer intl_convert.freeUtf16(ctx.allocator, id);
    // GMT when the id isn't understood
    const zone = icu.zphp_tz_create(id.ptr, @intCast(id.len)) orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(try tz_class.construct(ctx, zone));
}

fn fromDateTimeZone(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const obj = try call.objectOf(0, "DateTimeZone");
    const info = datetime.zoneInfo(obj) orelse return php_intl.throwError(ctx, "Error", "DateTimeZone object is unconstructed", .{});
    const zone = (try common_date.convertDateTimeZone(ctx, info, null)) orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(try tz_class.construct(ctx, zone));
}

fn createDefault(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const zone = icu.zphp_tz_create_default() orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(try tz_class.construct(ctx, zone));
}

fn getGMT(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.borrowed(try tz_class.construct(ctx, icu.zphp_tz_gmt().?));
}

fn getUnknown(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.borrowed(try tz_class.construct(ctx, icu.zphp_tz_unknown().?));
}

fn createEnumeration(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const v = call.arg(0);
    const se: ?*icu.StringEnumeration = switch (v) {
        .null, .undef => icu.zphp_tz_create_enumeration(),
        .int => |n| blk: {
            if (n < std.math.minInt(i32) or n > std.math.maxInt(i32)) return call.argumentError("ValueError", 1, "must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
            break :blk icu.zphp_tz_create_enumeration_offset(@intCast(n));
        },
        // Z_PARAM_STR_OR_LONG_OR_NULL: a float or bool is a long, the rest a string
        .float, .bool => blk: {
            const n = try call.long(0);
            if (n < std.math.minInt(i32) or n > std.math.maxInt(i32)) return call.argumentError("ValueError", 1, "must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
            break :blk icu.zphp_tz_create_enumeration_offset(@intCast(n));
        },
        else => blk: {
            const s = try call.zpp().strAs(0, call.paramName(0), "string|int|null");
            const z = try ctx.vm.transientZ(s);
            break :blk icu.zphp_tz_create_enumeration_country(z.ptr);
        },
    };
    if (se) |e| return NativeResult.borrowed(try common_enum.fromStringEnumeration(ctx, e));
    try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "error obtaining enumeration");
    return falseResult();
}

fn countEquivalentIDs(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const id = (try idToUtf16(ctx, try call.str(0), "could not convert time zone id to UTF-16")) orelse return falseResult();
    defer intl_convert.freeUtf16(ctx.allocator, id);
    return php_intl.longResult(icu.zphp_tz_count_equivalent_ids(id.ptr, @intCast(id.len)));
}

fn createTimeZoneIDEnumeration(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const zone_type = try call.long(0);
    const region = try call.strOrNull(1);
    const offset_arg = try call.longOrNull(2);
    if (zone_type != 0 and zone_type != 1 and zone_type != 2) {
        return call.argumentError("ValueError", 1, "must be one of IntlTimeZone::TYPE_ANY, IntlTimeZone::TYPE_CANONICAL, or IntlTimeZone::TYPE_CANONICAL_LOCATION", .{});
    }
    var offset: i32 = 0;
    var offsetp: ?*const i32 = null;
    if (offset_arg) |o| {
        if (o < std.math.minInt(i32) or o > std.math.maxInt(i32)) return call.argumentError("ValueError", 3, "must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
        offset = @intCast(o);
        offsetp = &offset;
    }
    const region_z: ?[*:0]const u8 = if (region) |r| (try ctx.vm.transientZ(r)).ptr else null;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const se = icu.zphp_tz_create_id_enumeration(@intCast(zone_type), region_z, offsetp, &status);
    if (!try checkStatus(ctx, status, "error obtaining time zone id enumeration")) return falseResult();
    return NativeResult.borrowed(try common_enum.fromStringEnumeration(ctx, se.?));
}

fn getCanonicalID(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const id = (try idToUtf16(ctx, try call.str(0), "could not convert time zone id to UTF-16")) orelse return falseResult();
    defer intl_convert.freeUtf16(ctx.allocator, id);
    var is_system: i32 = 0;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const result = icu.zphp_tz_get_canonical_id(id.ptr, @intCast(id.len), &is_system, &status);
    if (!try checkStatus(ctx, status, "error obtaining canonical ID")) {
        icu.zphp_ustr_free(result);
        return falseResult();
    }
    const ret = try ustrResult(ctx, result, null, "could not convert time zone id to UTF-16");
    if (ret.value == .bool) return ret;
    if (args.len > 1) ctx.setCallerVar(1, args.len, .{ .bool = is_system != 0 });
    return ret;
}

fn getRegion(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const id = (try idToUtf16(ctx, try call.str(0), "could not convert time zone id to UTF-16")) orelse return falseResult();
    defer intl_convert.freeUtf16(ctx.allocator, id);
    var buf: [3]u8 = undefined;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const len = icu.zphp_tz_get_region(id.ptr, @intCast(id.len), &buf, buf.len, &status);
    if (!try checkStatus(ctx, status, "error obtaining region")) return falseResult();
    return php_intl.stringResult(ctx, buf[0..@intCast(@min(len, 3))]);
}

fn getTZDataVersion(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const res = icu.zphp_tz_get_tz_data_version(&status);
    if (!try checkStatus(ctx, status, "error obtaining time zone data version")) return falseResult();
    return php_intl.stringResult(ctx, std.mem.span(res));
}

fn getEquivalentID(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str_id = try call.str(0);
    const index = try call.long(1);
    if (index < std.math.minInt(i32) or index > std.math.maxInt(i32)) return call.argumentError("ValueError", 2, "must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
    const id = (try idToUtf16(ctx, str_id, "could not convert time zone id to UTF-16")) orelse return falseResult();
    defer intl_convert.freeUtf16(ctx.allocator, id);
    return ustrResult(ctx, icu.zphp_tz_get_equivalent_id(id.ptr, @intCast(id.len), @intCast(index)), null, "could not convert resulting time zone id to UTF-16");
}

fn getIanaID(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const id = (try idToUtf16(ctx, try call.str(0), "could not convert time zone id to UTF-16")) orelse return falseResult();
    defer intl_convert.freeUtf16(ctx.allocator, id);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const result = icu.zphp_tz_get_iana_id(id.ptr, @intCast(id.len), &status);
    if (!try checkStatus(ctx, status, "error obtaining IANA ID")) {
        icu.zphp_ustr_free(result);
        return falseResult();
    }
    return ustrResult(ctx, result, null, "could not convert time zone id to UTF-16");
}

fn getID(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const to = try tz_class.fetchConstructed(ctx, obj);
    return ustrResult(ctx, icu.zphp_tz_get_id(to.utimezone.?), &to.err, "could not convert id to UTF-8");
}

fn useDaylightTime(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const to = try tz_class.fetchConstructed(ctx, obj);
    return php_intl.boolResult(icu.zphp_tz_use_daylight_time(to.utimezone.?) != 0);
}

fn getOffset(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const date = try call.double(0);
    const local = try call.boolean(1);
    const to = try tz_class.fetchConstructed(ctx, obj);
    var raw: i32 = 0;
    var dst: i32 = 0;
    icu.zphp_tz_get_offset(to.utimezone.?, date, @intFromBool(local), &raw, &dst, &to.err.code);
    if (!try checkObjectStatus(ctx, &to.err, "error obtaining offset")) return falseResult();
    ctx.setCallerVar(call.index(2), args.len, .{ .int = raw });
    ctx.setCallerVar(call.index(3), args.len, .{ .int = dst });
    return php_intl.boolResult(true);
}

fn getRawOffset(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const to = try tz_class.fetchConstructed(ctx, obj);
    return php_intl.longResult(icu.zphp_tz_get_raw_offset(to.utimezone.?));
}

fn hasSameRules(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const other = try call.objectOf(0, CLASS);
    const to = try tz_class.fetchConstructed(ctx, obj);
    const other_zone = if (tz_class.state(other)) |s| s.utimezone else null;
    if (other_zone == null) {
        try intl_error.errorsSet(ctx.vm, &to.err, icu.U_ILLEGAL_ARGUMENT_ERROR, "The second IntlTimeZone is unconstructed");
        return falseResult();
    }
    return php_intl.boolResult(icu.zphp_tz_has_same_rules(to.utimezone.?, other_zone.?) != 0);
}

// TimeZone::EDisplayType values php accepts
const display_types = [_]i64{ 1, 2, 3, 4, 5, 6, 7, 8 };

fn getDisplayName(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const daylight = if (call.has(0)) try call.boolean(0) else false;
    const display_type: i64 = if (call.has(1)) try call.long(1) else 2;
    const locale_arg = try call.strOrNull(2);
    const to = try tz_class.fetchConstructed(ctx, obj);
    if (std.mem.indexOfScalar(i64, &display_types, display_type) == null) {
        try intl_error.errorsSet(ctx.vm, &to.err, icu.U_ILLEGAL_ARGUMENT_ERROR, "wrong display type");
        return falseResult();
    }
    const locale = if (locale_arg) |l| try ctx.vm.transientZ(l) else try php_intl.localeGetDefault(ctx.vm);
    const result = icu.zphp_tz_get_display_name(to.utimezone.?, @intFromBool(daylight), @intCast(display_type), locale.ptr);
    return ustrResult(ctx, result, &to.err, "could not convert resulting time zone id to UTF-16");
}

fn getDSTSavings(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const to = try tz_class.fetchConstructed(ctx, obj);
    return php_intl.longResult(icu.zphp_tz_get_dst_savings(to.utimezone.?));
}

fn toDateTimeZone(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const to = try tz_class.fetchConstructed(ctx, obj);
    const ret = (try tz_class.convertToDateTimeZone(ctx, to.utimezone.?, &to.err)) orelse return falseResult();
    return NativeResult.borrowed(ret);
}

fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const to = try tz_class.peek(ctx.vm, obj);
    return php_intl.longResult(to.err.code);
}

fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const to = try tz_class.peek(ctx.vm, obj);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &to.err));
}

fn getWindowsID(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const id = (try idToUtf16(ctx, try call.str(0), "could not convert time zone id to UTF-16")) orelse return falseResult();
    defer intl_convert.freeUtf16(ctx.allocator, id);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const win = icu.zphp_tz_get_windows_id(id.ptr, @intCast(id.len), &status);
    if (!try checkStatus(ctx, status, "Unable to get timezone from windows ID")) {
        icu.zphp_ustr_free(win);
        return falseResult();
    }
    if (icu.ustrSlice(win).len == 0) {
        icu.zphp_ustr_free(win);
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "unknown system timezone");
        return falseResult();
    }
    return ustrResult(ctx, win, null, "could not convert time zone id to UTF-8");
}

fn getIDForWindowsID(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const win_id = try call.str(0);
    const region = try call.strOrNull(1);
    const id = (try idToUtf16(ctx, win_id, "could not convert time zone id to UTF-16")) orelse return falseResult();
    defer intl_convert.freeUtf16(ctx.allocator, id);
    const region_z: ?[*:0]const u8 = if (region) |r| (try ctx.vm.transientZ(r)).ptr else null;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const result = icu.zphp_tz_get_id_for_windows_id(id.ptr, @intCast(id.len), region_z, &status);
    if (!try checkStatus(ctx, status, "unable to get windows ID for timezone")) {
        icu.zphp_ustr_free(result);
        return falseResult();
    }
    if (icu.ustrSlice(result).len == 0) {
        icu.zphp_ustr_free(result);
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "unknown windows timezone");
        return falseResult();
    }
    return ustrResult(ctx, result, null, "could not convert time zone id to UTF-8");
}

// the functions and the methods they back; `static` marks static methods
const Entry = struct { []const u8, []const u8, ?php_intl.NativeFn, bool };

const methods = [_]Entry{
    .{ "countEquivalentIDs", "intltz_count_equivalent_ids", reset(countEquivalentIDs), true },
    .{ "createDefault", "intltz_create_default", reset(createDefault), true },
    .{ "createEnumeration", "intltz_create_enumeration", reset(createEnumeration), true },
    .{ "createTimeZone", "intltz_create_time_zone", reset(createTimeZone), true },
    .{ "createTimeZoneIDEnumeration", "intltz_create_time_zone_id_enumeration", reset(createTimeZoneIDEnumeration), true },
    .{ "fromDateTimeZone", "intltz_from_date_time_zone", reset(fromDateTimeZone), true },
    .{ "getCanonicalID", "intltz_get_canonical_id", reset(getCanonicalID), true },
    .{ "getDisplayName", "intltz_get_display_name", reset(getDisplayName), false },
    .{ "getDSTSavings", "intltz_get_dst_savings", reset(getDSTSavings), false },
    .{ "getEquivalentID", "intltz_get_equivalent_id", reset(getEquivalentID), true },
    .{ "getErrorCode", "intltz_get_error_code", reset(getErrorCode), false },
    .{ "getErrorMessage", "intltz_get_error_message", reset(getErrorMessage), false },
    .{ "getGMT", "intltz_get_gmt", reset(getGMT), true },
    .{ "getIanaID", "intltz_get_iana_id", reset(getIanaID), true },
    .{ "getID", "intltz_get_id", reset(getID), false },
    .{ "getOffset", "intltz_get_offset", reset(getOffset), false },
    .{ "getRawOffset", "intltz_get_raw_offset", reset(getRawOffset), false },
    .{ "getRegion", "intltz_get_region", reset(getRegion), true },
    .{ "getTZDataVersion", "intltz_get_tz_data_version", reset(getTZDataVersion), true },
    .{ "getUnknown", "intltz_get_unknown", reset(getUnknown), true },
    .{ "getWindowsID", "intltz_get_windows_id", plain(getWindowsID), true },
    .{ "getIDForWindowsID", "intltz_get_id_for_windows_id", plain(getIDForWindowsID), true },
    .{ "hasSameRules", "intltz_has_same_rules", reset(hasSameRules), false },
    .{ "toDateTimeZone", "intltz_to_date_time_zone", reset(toDateTimeZone), false },
    .{ "useDaylightTime", "intltz_use_daylight_time", reset(useDaylightTime), false },
};

fn constructRefused(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return php_intl.throwError(ctx, "Exception", "An object of this type cannot be created with the new operator", .{});
}

pub const entries = blk: {
    var list: [methods.len]php_intl.Entry = undefined;
    for (methods, 0..) |m, i| list[i] = .{ m[1], m[2].? };
    break :blk list;
};

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    try def.methods.put(a, "__construct", .{ .name = "__construct", .arity = 0, .visibility = .private });
    try vm.native_fns.put(a, CLASS ++ "::__construct", constructRefused);
    inline for (methods) |m| {
        try def.methods.put(a, m[0], .{ .name = m[0], .arity = 0, .is_static = m[3] });
        try vm.native_fns.put(a, CLASS ++ "::" ++ m[0], m[2].?);
    }
}
