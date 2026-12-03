// php's ext/intl/dateformat/dateformat.cpp: IntlDateFormatter's error
// getters, and the table of its methods and the datefmt_* functions
const std = @import("std");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const df_class = @import("dateformat_class.zig");
const create = @import("dateformat_create.zig");
const attr = @import("dateformat_attr.zig");
const fmt = @import("dateformat_format.zig");
const parse = @import("dateformat_parse.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const CLASS = df_class.class_name;

fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const dfo = try df_class.peek(ctx.vm, obj);
    return php_intl.longResult(dfo.err.code);
}

fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    const dfo = try df_class.peek(ctx.vm, obj);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &dfo.err));
}

const reset = php_intl.withErrorReset;
const plain = php_intl.plain;

const Entry = struct { []const u8, ?[]const u8, php_intl.NativeFn, bool };

// method, the function sharing it (null for a method only), implementation,
// static
const methods = [_]Entry{
    .{ "__construct", null, plain(create.construct), false },
    .{ "create", "datefmt_create", plain(create.create), true },
    .{ "getDateType", "datefmt_get_datetype", reset(attr.getDateType), false },
    .{ "getTimeType", "datefmt_get_timetype", reset(attr.getTimeType), false },
    .{ "getCalendar", "datefmt_get_calendar", reset(attr.getCalendar), false },
    .{ "setCalendar", "datefmt_set_calendar", reset(attr.setCalendar), false },
    .{ "getTimeZoneId", "datefmt_get_timezone_id", reset(attr.getTimeZoneId), false },
    .{ "getCalendarObject", "datefmt_get_calendar_object", reset(attr.getCalendarObject), false },
    .{ "getTimeZone", "datefmt_get_timezone", reset(attr.getTimeZone), false },
    .{ "setTimeZone", null, reset(attr.setTimeZoneMethod), false },
    .{ "setPattern", "datefmt_set_pattern", reset(attr.setPattern), false },
    .{ "getPattern", "datefmt_get_pattern", reset(attr.getPattern), false },
    .{ "getLocale", "datefmt_get_locale", reset(attr.getLocale), false },
    .{ "setLenient", "datefmt_set_lenient", reset(attr.setLenient), false },
    .{ "isLenient", "datefmt_is_lenient", reset(attr.isLenient), false },
    .{ "format", "datefmt_format", reset(fmt.format), false },
    .{ "formatObject", "datefmt_format_object", plain(fmt.formatObject), true },
    .{ "parse", "datefmt_parse", reset(parse.parse), false },
    .{ "parseToCalendar", null, reset(parse.parseToCalendar), false },
    .{ "localtime", "datefmt_localtime", reset(parse.localtime), false },
    .{ "getErrorCode", "datefmt_get_error_code", reset(getErrorCode), false },
    .{ "getErrorMessage", "datefmt_get_error_message", reset(getErrorMessage), false },
};

pub const entries = blk: {
    var n: usize = 1;
    for (methods) |m| {
        if (m[1] != null) n += 1;
    }
    var list: [n]php_intl.Entry = undefined;
    var i: usize = 0;
    for (methods) |m| if (m[1]) |f| {
        list[i] = .{ f, m[2] };
        i += 1;
    };
    list[i] = .{ "datefmt_set_timezone", reset(attr.setTimeZoneFunction) };
    break :blk list;
};

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    inline for (methods) |m| {
        try def.methods.put(a, m[0], .{ .name = m[0], .arity = 0, .is_static = m[3] });
        try vm.native_fns.put(a, CLASS ++ "::" ++ m[0], m[2]);
    }
}
