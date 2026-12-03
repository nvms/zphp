// php's ext/intl/collator/collator_attr.cpp, collator_locale.cpp,
// collator_error.cpp and collator_compare.cpp: Collator's attributes,
// locale, error getters and compare()
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const coll_class = @import("collator_class.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const CollatorObject = coll_class.CollatorObject;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// COLLATOR_CHECK_STATUS
pub fn checkStatus(ctx: *NativeContext, co: *CollatorObject, msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, co.err.code);
    if (icu.failure(co.err.code)) {
        try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, msg);
        return false;
    }
    return true;
}

// COLLATOR_METHOD_INIT_VARS, the parse, COLLATOR_METHOD_FETCH_OBJECT and
// collator_check_initialized
fn fetchThis(ctx: *NativeContext, args: []const Value) RuntimeError!struct { Call, *CollatorObject } {
    intl_error.reset(ctx.vm, null);
    var call = Call.init(ctx, args);
    const obj = try call.object(coll_class.class_name);
    return .{ call, try coll_class.peek(ctx.vm, obj) };
}

fn initialized(ctx: *NativeContext, co: *CollatorObject) RuntimeError!*CollatorObject {
    intl_error.reset(ctx.vm, &co.err);
    try coll_class.checkInitialized(ctx, co);
    return co;
}

pub fn getAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const raw = try fetchThis(ctx, args);
    const attribute = try call.long(0);
    const co = try initialized(ctx, raw);
    const value = icu.zphp_coll_get_attribute(co.ucoll.?, @truncate(attribute), &co.err.code);
    if (!try checkStatus(ctx, co, "Error getting attribute value")) return falseResult();
    return php_intl.longResult(value);
}

pub fn setAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const raw = try fetchThis(ctx, args);
    const attribute = try call.long(0);
    const value = try call.long(1);
    const co = try initialized(ctx, raw);
    icu.zphp_coll_set_attribute(co.ucoll.?, @truncate(attribute), @truncate(value), &co.err.code);
    if (!try checkStatus(ctx, co, "Error setting attribute value")) return falseResult();
    return php_intl.boolResult(true);
}

pub fn getStrength(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const raw = try fetchThis(ctx, args);
    const co = try initialized(ctx, raw);
    return php_intl.longResult(icu.zphp_coll_get_strength(co.ucoll.?));
}

pub fn setStrength(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const raw = try fetchThis(ctx, args);
    const strength = try call.long(0);
    const co = try initialized(ctx, raw);
    icu.zphp_coll_set_strength(co.ucoll.?, @truncate(strength));
    return php_intl.boolResult(true);
}

pub fn getLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const raw = try fetchThis(ctx, args);
    const t = try call.long(0);
    const co = try initialized(ctx, raw);
    const name = icu.zphp_coll_get_locale_by_type(co.ucoll.?, @truncate(t), &co.err.code);
    if (!try checkStatus(ctx, co, "Error getting locale by type")) return falseResult();
    return php_intl.stringResult(ctx, if (name) |n| std.mem.span(n) else "");
}

pub fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const co = try fetchThis(ctx, args);
    return php_intl.longResult(co.err.code);
}

pub fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const co = try fetchThis(ctx, args);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &co.err));
}

pub fn compare(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const raw = try fetchThis(ctx, args);
    const str1 = try call.str(0);
    const str2 = try call.str(1);
    const co = try initialized(ctx, raw);
    const ustr1 = (try intl_convert.utf8ToUtf16(ctx.allocator, str1, &co.err.code)) orelse {
        intl_error.setCode(ctx.vm, null, co.err.code);
        try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, "Error converting first argument to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, ustr1);
    const ustr2 = (try intl_convert.utf8ToUtf16(ctx.allocator, str2, &co.err.code)) orelse {
        intl_error.setCode(ctx.vm, null, co.err.code);
        try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, "Error converting second argument to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, ustr2);
    return php_intl.longResult(icu.zphp_coll_strcoll(co.ucoll.?, ustr1.ptr, @intCast(ustr1.len), ustr2.ptr, @intCast(ustr2.len)));
}
