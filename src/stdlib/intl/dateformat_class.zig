// php's ext/intl/dateformat/dateformat_class.cpp and dateformat_data.cpp:
// IntlDateFormatter objects
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const class_name = "IntlDateFormatter";

// IntlDateFormatter_object (dateformat_data's error and formatter, the
// styles and calendar type it was made with, and the locale asked for)
pub const DateFormatObject = struct {
    a: Allocator,
    err: IntlError = .{},
    udatf: ?*icu.UDateFormat = null,
    date_type: i64 = 0,
    time_type: i64 = 0,
    calendar: i64 = -1,
    requested_locale: ?[:0]u8 = null,

    fn deinit(self: *DateFormatObject) void {
        if (self.udatf) |f| icu.zphp_datefmt_close(f);
        self.udatf = null;
        if (self.requested_locale) |l| self.a.free(l);
        self.requested_locale = null;
        self.err.deinit();
    }
};

pub fn state(obj: *PhpObject) ?*DateFormatObject {
    if (obj.native.kind != .date_formatter or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*DateFormatObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(DateFormatObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .date_formatter, .ptr = @intFromPtr(s) };
    return s;
}

// DATE_FORMAT_METHOD_FETCH_OBJECT_NO_CHECK
pub fn fetch(vm: *VM, obj: *PhpObject) RuntimeError!*DateFormatObject {
    const dfo = try peek(vm, obj);
    intl_error.reset(vm, &dfo.err);
    return dfo;
}

// DATE_FORMAT_METHOD_FETCH_OBJECT
pub fn fetchConstructed(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*DateFormatObject {
    const dfo = try fetch(ctx.vm, obj);
    if (dfo.udatf == null) return php_intl.throwError(ctx, "Error", "Found unconstructed IntlDateFormatter", .{});
    return dfo;
}

pub fn cleanup(obj: *PhpObject) bool {
    const dfo = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    dfo.deinit();
    dfo.a.destroy(dfo);
    obj.native = .{};
    return true;
}

// IntlDateFormatter_object_clone
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    const orig = state(src) orelse {
        vm.setPendingException("Error", "Cannot clone uninitialized IntlDateFormatter") catch {};
        return false;
    };
    const s = vm.allocator.create(DateFormatObject) catch return false;
    s.* = .{ .a = vm.allocator, .date_type = orig.date_type, .time_type = orig.time_type, .calendar = orig.calendar };
    copy.native = .{ .kind = .date_formatter, .ptr = @intFromPtr(s) };
    if (orig.requested_locale) |l| s.requested_locale = vm.allocator.dupeSentinel(u8, l, 0) catch null;
    const f = orig.udatf orelse {
        vm.setPendingException("Error", "Cannot clone uninitialized IntlDateFormatter") catch {};
        return false;
    };
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    s.udatf = icu.zphp_datefmt_clone(f, &status);
    if (icu.failure(status)) {
        vm.setPendingException("Error", "Failed to clone IntlDateFormatter") catch {};
        return false;
    }
    return true;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .native_clone = cloneHook };
    const consts = .{
        .{ "FULL", 0 },                  .{ "LONG", 1 },              .{ "MEDIUM", 2 },
        .{ "SHORT", 3 },                 .{ "NONE", -1 },             .{ "RELATIVE_FULL", 128 },
        .{ "RELATIVE_LONG", 129 },       .{ "RELATIVE_MEDIUM", 130 }, .{ "RELATIVE_SHORT", 131 },
        .{ "PATTERN", -2 },              .{ "GREGORIAN", 1 },         .{ "TRADITIONAL", 0 },
        .{ "PROLEPTIC_GREGORIAN", -16 },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    try @import("dateformat.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);
}
