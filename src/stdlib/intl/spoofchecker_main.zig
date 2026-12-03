// php's ext/intl/spoofchecker/spoofchecker_main.cpp and
// spoofchecker_create.cpp: the Spoofchecker methods
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const sc = @import("spoofchecker_class.zig");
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

const UBIDI_LTR = 0;
const UBIDI_RTL = 1;
// URestrictionLevel
const USPOOF_ASCII = 0x10000000;
const USPOOF_SINGLE_SCRIPT_RESTRICTIVE = 0x20000000;
const USPOOF_HIGHLY_RESTRICTIVE = 0x30000000;
const USPOOF_MODERATELY_RESTRICTIVE = 0x40000000;
const USPOOF_MINIMALLY_RESTRICTIVE = 0x50000000;
const USPOOF_UNRESTRICTIVE = 0x60000000;

fn this(ctx: *NativeContext) RuntimeError!*value_mod.PhpObject {
    return php_intl.thisObject(ctx) orelse error.RuntimeError;
}

// the "(%d) %s" warning the checks raise on an ICU failure
fn icuWarning(ctx: *NativeContext, code: icu.UErrorCode) RuntimeError!void {
    intl_error.setCode(ctx.vm, null, code);
    try php_intl.docrefWarning(ctx, "({d}) {s}", .{ code, std.mem.span(icu.zphp_u_error_name(code)) });
}

fn construct(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const co = try sc.fetchNoCheck(ctx.vm, try this(ctx));
    if (co.uspoof != null) return php_intl.throwError(ctx, "Error", "Spoofchecker object is already constructed", .{});
    co.uspoof = icu.zphp_icu_uspoof_open(&co.err.code);
    if (icu.failure(co.err.code)) {
        try intl_error.throwException(ctx.vm, "Spoofchecker::__construct(): unable to open ICU Spoof Checker");
        return error.RuntimeError;
    }
    // the default checker behaves the same across ICU versions
    co.uspoofres = icu.zphp_icu_uspoof_init_checker(co.uspoof.?, &co.err.code);
    return NativeResult.scalar(.null);
}

// the by-reference $errorCode, when one was passed
fn setErrorCode(ctx: *NativeContext, call: Call, index: usize, value: i64) void {
    if (call.has(index)) ctx.setCallerVar(call.index(index), call.args.len, .{ .int = value });
}

fn isSuspicious(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const text = try call.str(0);
    const co = try sc.fetch(ctx, try this(ctx));
    const ret = icu.zphp_icu_uspoof_check2UTF8(co.uspoof.?, text.ptr, @intCast(@min(text.len, std.math.maxInt(i32))), co.uspoofres, &co.err.code);
    if (icu.failure(co.err.code)) {
        try icuWarning(ctx, co.err.code);
        const errmask = icu.zphp_icu_uspoof_getCheckResultChecks(co.uspoofres, &co.err.code);
        if (errmask != ret) try php_intl.docrefWarning(ctx, "unexpected error ({d}), does not relate to the flags passed to setChecks ({d})", .{ ret, errmask });
        return php_intl.boolResult(true);
    }
    setErrorCode(ctx, call, 1, ret);
    return php_intl.boolResult(ret != 0);
}

fn areConfusable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const s1 = try call.str(0);
    const s2 = try call.str(1);
    const co = try sc.fetch(ctx, try this(ctx));
    var ret: i32 = 0;
    if (s1.len > std.math.maxInt(i32) or s2.len > std.math.maxInt(i32)) {
        co.err.code = icu.U_BUFFER_OVERFLOW_ERROR;
    } else {
        ret = icu.zphp_icu_uspoof_areConfusableUTF8(co.uspoof.?, s1.ptr, @intCast(s1.len), s2.ptr, @intCast(s2.len), &co.err.code);
    }
    if (icu.failure(co.err.code)) {
        try icuWarning(ctx, co.err.code);
        return php_intl.boolResult(true);
    }
    setErrorCode(ctx, call, 2, ret);
    return php_intl.boolResult(ret != 0);
}

fn setAllowedLocales(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const locales = try call.str(0);
    const co = try sc.fetch(ctx, try this(ctx));
    const z = try ctx.vm.transientZ(locales);
    icu.zphp_icu_uspoof_setAllowedLocales(co.uspoof.?, z.ptr, &co.err.code);
    if (icu.failure(co.err.code)) try icuWarning(ctx, co.err.code);
    return NativeResult.scalar(.null);
}

fn setChecks(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const checks = try call.long(0);
    const co = try sc.fetch(ctx, try this(ctx));
    icu.zphp_icu_uspoof_setChecks(co.uspoof.?, @truncate(checks), &co.err.code);
    if (icu.failure(co.err.code)) try icuWarning(ctx, co.err.code);
    return NativeResult.scalar(.null);
}

fn setRestrictionLevel(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const level = try call.long(0);
    const co = try sc.fetch(ctx, try this(ctx));
    switch (level) {
        USPOOF_ASCII, USPOOF_SINGLE_SCRIPT_RESTRICTIVE, USPOOF_HIGHLY_RESTRICTIVE, USPOOF_MODERATELY_RESTRICTIVE, USPOOF_MINIMALLY_RESTRICTIVE, USPOOF_UNRESTRICTIVE => {},
        else => return call.argumentError("ValueError", 1, "must be one of Spoofchecker::ASCII, Spoofchecker::SINGLE_SCRIPT_RESTRICTIVE, " ++
            "Spoofchecker::HIGHLY_RESTRICTIVE, Spoofchecker::MODERATELY_RESTRICTIVE, " ++
            "Spoofchecker::MINIMALLY_RESTRICTIVE, or Spoofchecker::UNRESTRICTIVE", .{}),
    }
    icu.zphp_icu_uspoof_setRestrictionLevel(co.uspoof.?, @intCast(level));
    return NativeResult.scalar(.null);
}

fn setAllowedChars(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const pattern = try call.str(0);
    const pattern_option: i64 = if (call.has(1)) try call.long(1) else 0;
    const co = try sc.fetch(ctx, try this(ctx));
    if (pattern.len > std.math.maxInt(i32)) return call.argumentError("ValueError", 1, "must be less than or equal to {d} bytes long", .{std.math.maxInt(i32)});
    // uset_applyPattern wants a set in brackets (php reads the byte before
    // an empty pattern's NUL, which is the NUL itself)
    if (pattern.len == 0 or pattern[0] != '[' or pattern[pattern.len - 1] != ']') {
        return call.argumentError("ValueError", 1, "must be a valid regular expression character set pattern", .{});
    }
    const a = ctx.allocator;
    const upattern = (try intl_convert.utf8ToUtf16(a, pattern, &co.err.code)) orelse {
        return call.argumentError("ValueError", 1, "string conversion to unicode encoding failed ({d}) {s}", .{ co.err.code, std.mem.span(icu.zphp_u_error_name(co.err.code)) });
    };
    defer intl_convert.freeUtf16(a, upattern);
    if (icu.zphp_icu_uspoof_is_allowed_chars_pattern_option(pattern_option) == 0) {
        return call.argumentError("ValueError", 2, "{s}", .{std.mem.span(icu.zphp_icu_uspoof_allowed_chars_pattern_option_error_message())});
    }
    if (icu.zphp_icu_uspoof_set_allowed_pattern(co.uspoof.?, upattern.ptr, @intCast(upattern.len), @truncate(@as(u64, @bitCast(pattern_option))), &co.err.code) != 0) {
        return call.argumentError("ValueError", 1, "must be a valid regular expression character set pattern ({d}) {s}", .{ co.err.code, std.mem.span(icu.zphp_u_error_name(co.err.code)) });
    }
    if (icu.failure(co.err.code)) try icuWarning(ctx, co.err.code);
    return NativeResult.scalar(.null);
}

const SkeletonFn = enum { plain, bidi };

// spoofchecker_skeleton: the skeleton of a UTF-8 string, preflighted, or
// null with the error set
fn skeleton(ctx: *NativeContext, co: *sc.SpoofcheckerObject, string: []const u8, kind: SkeletonFn, direction: i32) RuntimeError!?[]u8 {
    if (string.len > std.math.maxInt(i32)) {
        co.err.code = icu.U_BUFFER_OVERFLOW_ERROR;
        try intl_error.errorsSet(ctx.vm, &co.err, co.err.code, "Failed to convert input string to UTF-16");
        return null;
    }
    const len: i32 = @intCast(string.len);
    _ = icu.zphp_u_strFromUTF8(null, 0, null, string.ptr, len, &co.err.code);
    if (icu.failure(co.err.code) and co.err.code != icu.U_BUFFER_OVERFLOW_ERROR) {
        try intl_error.errorsSet(ctx.vm, &co.err, co.err.code, "Failed to convert input string to UTF-16");
        return null;
    }
    co.err.code = icu.U_ZERO_ERROR;
    var result_len = callSkeleton(co, kind, direction, string, null, 0);
    if (icu.failure(co.err.code) and co.err.code != icu.U_BUFFER_OVERFLOW_ERROR) {
        try intl_error.errorsSet(ctx.vm, &co.err, co.err.code, "Failed to generate skeleton");
        return null;
    }
    const result = try ctx.allocator.alloc(u8, @as(usize, @intCast(result_len)) + 1);
    const capacity: i32 = if (result_len < std.math.maxInt(i32)) result_len + 1 else result_len;
    co.err.code = icu.U_ZERO_ERROR;
    result_len = callSkeleton(co, kind, direction, string, result.ptr, capacity);
    if (icu.failure(co.err.code)) {
        ctx.allocator.free(result);
        try intl_error.errorsSet(ctx.vm, &co.err, co.err.code, "Failed to generate skeleton");
        return null;
    }
    co.err.code = icu.U_ZERO_ERROR;
    return try ctx.allocator.realloc(result, @intCast(result_len));
}

fn callSkeleton(co: *sc.SpoofcheckerObject, kind: SkeletonFn, direction: i32, string: []const u8, dest: ?[*]u8, cap: i32) i32 {
    return switch (kind) {
        .plain => icu.zphp_icu_uspoof_getSkeletonUTF8(co.uspoof.?, string.ptr, @intCast(string.len), dest, cap, &co.err.code),
        .bidi => icu.zphp_icu_uspoof_getBidiSkeletonUTF8(co.uspoof.?, direction, string.ptr, @intCast(string.len), dest, cap, &co.err.code),
    };
}

fn getSkeleton(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const string = try call.str(0);
    const co = try sc.fetch(ctx, try this(ctx));
    const result = (try skeleton(ctx, co, string, .plain, 0)) orelse return php_intl.boolResult(false);
    return php_intl.ownedStringResult(ctx, result);
}

fn getBidiSkeleton(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const direction = try call.long(0);
    const string = try call.str(1);
    const co = try sc.fetch(ctx, try this(ctx));
    if (direction != UBIDI_LTR and direction != UBIDI_RTL) return call.argumentError("ValueError", 1, "must be either Spoofchecker::LTR or Spoofchecker::RTL", .{});
    const result = (try skeleton(ctx, co, string, .bidi, @intCast(direction))) orelse return php_intl.boolResult(false);
    return php_intl.ownedStringResult(ctx, result);
}

fn areBidiConfusable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const direction = try call.long(0);
    const s1 = try call.str(1);
    const s2 = try call.str(2);
    const co = try sc.fetch(ctx, try this(ctx));
    if (direction != UBIDI_LTR and direction != UBIDI_RTL) return call.argumentError("ValueError", 1, "must be either Spoofchecker::LTR or Spoofchecker::RTL", .{});
    var ret: i32 = 0;
    if (s1.len > std.math.maxInt(i32) or s2.len > std.math.maxInt(i32)) {
        co.err.code = icu.U_BUFFER_OVERFLOW_ERROR;
    } else {
        ret = icu.zphp_icu_uspoof_areBidiConfusableUTF8(co.uspoof.?, @intCast(direction), s1.ptr, @intCast(s1.len), s2.ptr, @intCast(s2.len), &co.err.code);
    }
    if (icu.failure(co.err.code)) {
        try icuWarning(ctx, co.err.code);
        return php_intl.boolResult(true);
    }
    setErrorCode(ctx, call, 3, ret);
    return php_intl.boolResult(ret != 0);
}

// every method starts with SPOOFCHECKER_METHOD_INIT_VARS, which resets the
// global error
fn reset(comptime f: php_intl.NativeFn) php_intl.NativeFn {
    return php_intl.withErrorReset(f);
}

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    const methods = .{
        .{ "__construct", construct },
        .{ "isSuspicious", isSuspicious },
        .{ "areConfusable", areConfusable },
        .{ "setAllowedLocales", setAllowedLocales },
        .{ "setChecks", setChecks },
        .{ "setRestrictionLevel", setRestrictionLevel },
        .{ "setAllowedChars", setAllowedChars },
        .{ "getSkeleton", getSkeleton },
    };
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, sc.class_name ++ "::" ++ m[0], reset(m[1]));
    }
    // ICU 74 brought the bidi skeletons
    if (icu.zphp_icu_has_bidi_spoof() != 0) {
        inline for (.{ .{ "getBidiSkeleton", getBidiSkeleton }, .{ "areBidiConfusable", areBidiConfusable } }) |m| {
            try def.addMethod(a, .{ .name = m[0], .arity = 0 });
            try vm.native_fns.put(a, sc.class_name ++ "::" ++ m[0], reset(m[1]));
        }
    }
}
