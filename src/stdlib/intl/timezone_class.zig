// php's ext/intl/timezone/timezone_class.cpp: IntlTimeZone objects, the
// conversions to and from DateTimeZone, and the time zone argument the
// calendar and date format functions take
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const common_date = @import("common_date.zig");
const IntlError = intl_error.IntlError;
const datetime = @import("../datetime.zig");
const sic = @import("../spl_iterator_classes.zig");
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

pub const class_name = "IntlTimeZone";

// TimeZone_object: every zphp time zone object owns its ICU zone (php
// shares the static GMT and unknown zones; a copy behaves the same)
pub const TimeZoneObject = struct {
    a: Allocator,
    err: IntlError = .{},
    utimezone: ?*icu.TimeZone = null,
};

pub fn state(obj: *PhpObject) ?*TimeZoneObject {
    if (obj.native.kind != .intl_timezone or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

// TIMEZONE_METHOD_FETCH_OBJECT_NO_CHECK: the object's state, made on first
// use, its error reset
pub fn fetch(vm: *VM, obj: *PhpObject) RuntimeError!*TimeZoneObject {
    const to = state(obj) orelse blk: {
        const s = try vm.allocator.create(TimeZoneObject);
        s.* = .{ .a = vm.allocator };
        obj.native = .{ .kind = .intl_timezone, .ptr = @intFromPtr(s) };
        break :blk s;
    };
    intl_error.reset(vm, &to.err);
    return to;
}

// TIMEZONE_METHOD_FETCH_OBJECT: an unconstructed one throws
pub fn fetchConstructed(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*TimeZoneObject {
    const to = try fetch(ctx.vm, obj);
    if (to.utimezone == null) return php_intl.throwError(ctx, "Error", "Found unconstructed IntlTimeZone", .{});
    return to;
}

// the object's state without resetting its error (getErrorCode/Message)
pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*TimeZoneObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(TimeZoneObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .intl_timezone, .ptr = @intFromPtr(s) };
    return s;
}

// timezone_object_construct: a new IntlTimeZone that takes the zone
pub fn construct(ctx: *NativeContext, zone: *icu.TimeZone) RuntimeError!Value {
    const obj = ctx.createObject(class_name) catch |e| {
        icu.zphp_tz_delete(zone);
        return e;
    };
    const to = try fetch(ctx.vm, obj);
    to.utimezone = zone;
    return .{ .object = obj };
}

// timezone_convert_to_datetimezone
pub fn convertToDateTimeZone(ctx: *NativeContext, zone: *const icu.TimeZone, outside_error: ?*IntlError) RuntimeError!?Value {
    const id = icu.zphp_tz_get_id(zone);
    defer icu.zphp_ustr_free(id);
    if (icu.zphp_ustr_is_bogus(id) != 0) {
        try intl_error.errorsSet(ctx.vm, outside_error, icu.U_ILLEGAL_ARGUMENT_ERROR, "could not obtain TimeZone id");
        return null;
    }
    const units = icu.ustrSlice(id);
    if (units.len >= 3 and units[0] == 'G' and units[1] == 'M' and units[2] == 'T') {
        // the DateTimeZone constructor doesn't take every offset zone
        const obj = try datetime.offsetTimeZone(ctx, @divTrunc(icu.zphp_tz_get_raw_offset(zone), 1000));
        return .{ .object = obj };
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const u8str = (try intl_convert.charFromString(ctx.allocator, id, &status)) orelse {
        if (outside_error) |e| e.code = status;
        try intl_error.errorsSet(ctx.vm, outside_error, status, "could not convert id to UTF-8");
        return null;
    };
    defer ctx.allocator.free(u8str);
    const arg: Value = .{ .string = try Value.String.create(ctx.allocator, u8str) };
    defer arg.string.release();
    const ret = try sic.construct(ctx, "DateTimeZone", &.{arg});
    if (ret == .undef or ctx.vm.pending_exception != null) {
        try intl_error.throwException(ctx.vm, "DateTimeZone constructor threw exception");
        return null;
    }
    return ret;
}

// timezone_throw_exception_with_call_location
fn throwWithCallLocation(ctx: *NativeContext, msg: []const u8, add_info: ?[]const u8) RuntimeError!void {
    const func = intl_error.activeFunction(ctx.vm);
    const text = if (add_info) |info|
        try std.fmt.allocPrint(ctx.allocator, "{s}(): {s}\"{s}\"", .{ func, msg, info })
    else
        try std.fmt.allocPrint(ctx.allocator, "{s}(): {s}", .{ func, msg });
    defer ctx.allocator.free(text);
    try intl_error.throwException(ctx.vm, text);
}

// Z_PARAM_OBJ_OR_STR_OR_NULL's two halves
pub const TzArg = union(enum) { none, object: *PhpObject, string: []const u8 };

pub fn tzArg(call: php_intl.Call, i: usize) RuntimeError!TzArg {
    if (!call.has(i)) return .none;
    const v = call.arg(i);
    return switch (v) {
        .null, .undef => .none,
        .object => |o| .{ .object = o },
        // Z_PARAM_OBJ_OR_STR_OR_NULL names its own expected type
        else => .{ .string = try call.zpp().strAs(call.index(i), call.paramName(call.index(i)), "object|string|null") },
    };
}

// timezone_process_timezone_argument: the ICU zone an argument names, owned
// by the caller; null when it failed (an exception is thrown)
pub fn processArgument(ctx: *NativeContext, arg: TzArg, outside_error: ?*IntlError, arg_num: usize) RuntimeError!?*icu.TimeZone {
    var name: []const u8 = undefined;
    var owned: ?[]u8 = null;
    defer if (owned) |o| ctx.allocator.free(o);
    switch (arg) {
        .none => name = ctx.vm.default_tz_name,
        .string => |s| name = s,
        .object => |o| {
            if (ctx.vm.isInstanceOf(o.class_name, class_name)) {
                const to = state(o);
                if (to == null or to.?.utimezone == null) {
                    try throwWithCallLocation(ctx, "passed IntlTimeZone is not properly constructed", null);
                    return null;
                }
                return icu.zphp_tz_clone(to.?.utimezone.?) orelse {
                    try throwWithCallLocation(ctx, "could not clone TimeZone", null);
                    return null;
                };
            } else if (ctx.vm.isInstanceOf(o.class_name, "DateTimeZone")) {
                const info = datetime.zoneInfo(o) orelse return null;
                return common_date.convertDateTimeZone(ctx, info, outside_error);
            } else {
                if (!ctx.vm.hasMethod(o.class_name, "__toString")) {
                    if (ctx.vm.pending_exception == null) {
                        const label = intl_error.activeFunction(ctx.vm);
                        const pname = paramNameOf(label, arg_num);
                        const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): Argument #{d} (${s}) Object of class {s} could not be converted to string", .{ label, arg_num, pname, ctx.vm.declaredClassName(o.class_name) });
                        defer ctx.allocator.free(msg);
                        try ctx.vm.setPendingException("TypeError", msg);
                    }
                    return null;
                }
                const s = try sic.toPhpString(ctx, .{ .object = o });
                if (s != .string) return null;
                defer s.string.release();
                owned = try ctx.allocator.dupe(u8, s.string.bytes());
                name = owned.?;
            }
        },
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const id = (try intl_convert.utf8ToUtf16(ctx.allocator, name, &status)) orelse {
        try throwWithCallLocation(ctx, "Time zone identifier given is not a valid UTF-8 string", null);
        return null;
    };
    defer intl_convert.freeUtf16(ctx.allocator, id);
    const zone = icu.zphp_tz_create(id.ptr, @intCast(id.len)) orelse {
        try throwWithCallLocation(ctx, "Could not create time zone", null);
        return null;
    };
    if (icu.zphp_tz_is_unknown(zone) != 0) {
        icu.zphp_tz_delete(zone);
        try throwWithCallLocation(ctx, "No such time zone: ", name);
        return null;
    }
    return zone;
}

fn paramNameOf(label: []const u8, number: usize) []const u8 {
    if (@import("../native_params.zig").get(label)) |sig| if (number >= 1 and number <= sig.params.len) return sig.params[number - 1].name;
    return "";
}

// ---------------------------------------------------------------- handlers

pub fn cleanup(obj: *PhpObject) bool {
    const to = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (to.utimezone) |z| icu.zphp_tz_delete(z);
    to.err.deinit();
    const a = to.a;
    a.destroy(to);
    obj.native = .{};
    return true;
}

// TimeZone_clone_obj
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    const orig = state(src);
    if (orig == null or orig.?.utimezone == null) {
        vm.setPendingException("Error", "Cannot clone uninitialized IntlTimeZone") catch {};
        return false;
    }
    const s = vm.allocator.create(TimeZoneObject) catch return false;
    s.* = .{ .a = vm.allocator, .utimezone = icu.zphp_tz_clone(orig.?.utimezone.?) };
    copy.native = .{ .kind = .intl_timezone, .ptr = @intFromPtr(s) };
    if (s.utimezone == null) {
        vm.setPendingException("Error", "Failed to clone IntlTimeZone") catch {};
        return false;
    }
    return true;
}

// TimeZone_compare_objects: equal zones compare equal, anything else is
// uncomparable
fn compareHook(ctx: *NativeContext, op: vm_mod.NativeBinop, a: Value, b: Value) RuntimeError!?Value {
    if (op != .compare) return null;
    if (a != .object or b != .object) return null;
    if (!ctx.vm.isInstanceOf(a.object.class_name, class_name) or !ctx.vm.isInstanceOf(b.object.class_name, class_name)) return null;
    if (a.object == b.object) return .{ .int = 0 };
    const za = if (state(a.object)) |s| s.utimezone else null;
    const zb = if (state(b.object)) |s| s.utimezone else null;
    if (za == null or zb == null) {
        try ctx.vm.setPendingException("Exception", "Comparison with at least one unconstructed IntlTimeZone operand");
        return error.RuntimeError;
    }
    return .{ .int = if (icu.zphp_tz_equals(za.?, zb.?) != 0) 0 else 1 };
}

// TimeZone_get_debug_info
pub fn debugTable(ctx: *NativeContext, zone: ?*const icu.TimeZone) RuntimeError!*PhpArray {
    const out = try ctx.createArray();
    const tz = zone orelse {
        try out.set(ctx.allocator, .{ .string = Value.String.borrowed("valid") }, .{ .bool = false });
        return out;
    };
    try out.set(ctx.allocator, .{ .string = Value.String.borrowed("valid") }, .{ .bool = true });
    const id = icu.zphp_tz_get_id(tz);
    defer icu.zphp_ustr_free(id);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const u8str = (try intl_convert.utf16ToUtf8(ctx.allocator, icu.ustrSlice(id), &status)) orelse return out;
    defer ctx.allocator.free(u8str);
    try out.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("id") }, u8str);
    var raw: i32 = 0;
    var dst: i32 = 0;
    icu.zphp_tz_get_offset(tz, icu.zphp_cal_get_now(), 0, &raw, &dst, &status);
    if (icu.failure(status)) return out;
    try out.set(ctx.allocator, .{ .string = Value.String.borrowed("rawOffset") }, .{ .int = raw });
    try out.set(ctx.allocator, .{ .string = Value.String.borrowed("currentOffset") }, .{ .int = @as(i64, raw) + dst });
    return out;
}

fn debugProperties(ctx: *NativeContext, obj: *PhpObject, purpose: object_properties.Purpose) RuntimeError!?*PhpArray {
    if (purpose != .debug) return null;
    return try debugTable(ctx, if (state(obj)) |s| s.utimezone else null);
}

// ---------------------------------------------------------------- registration

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .native_cleanup = cleanup,
        .native_clone = cloneHook,
        .native_binop = compareHook,
        .native_properties = debugProperties,
    };
    const consts = .{
        .{ "DISPLAY_SHORT", 1 },               .{ "DISPLAY_LONG", 2 },
        .{ "DISPLAY_SHORT_GENERIC", 3 },       .{ "DISPLAY_LONG_GENERIC", 4 },
        .{ "DISPLAY_SHORT_GMT", 5 },           .{ "DISPLAY_LONG_GMT", 6 },
        .{ "DISPLAY_SHORT_COMMONLY_USED", 7 }, .{ "DISPLAY_GENERIC_LOCATION", 8 },
        .{ "TYPE_ANY", 0 },                    .{ "TYPE_CANONICAL", 1 },
        .{ "TYPE_CANONICAL_LOCATION", 2 },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    try @import("timezone_methods.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);
}
