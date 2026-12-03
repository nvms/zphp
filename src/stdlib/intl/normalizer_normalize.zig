// php's ext/intl/normalizer/normalizer_normalize.cpp: normalizer_normalize,
// normalizer_is_normalized, normalizer_get_raw_decomposition and the
// Normalizer methods they back
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

// normalizer.h
pub const FORM_D = 0x4;
pub const FORM_KD = 0x8;
pub const FORM_C = 0x10;
pub const FORM_KC = 0x20;
pub const FORM_KC_CF = 0x30;
pub const DEFAULT = FORM_C;

// intl_get_normalizer
fn getNormalizer(form: i64, status: *icu.UErrorCode) ?*const icu.UNormalizer2 {
    const which: i32 = switch (form) {
        FORM_C => 0,
        FORM_D => 1,
        FORM_KC => 2,
        FORM_KD => 3,
        FORM_KC_CF => 4,
        else => {
            status.* = icu.U_ILLEGAL_ARGUMENT_ERROR;
            return null;
        },
    };
    return icu.zphp_icu_unorm2_instance(which, status);
}

// intl_normalize
fn normalizeInto(form: i64, src: []const u16, dst: []u16, status: *icu.UErrorCode) i32 {
    const norm = getNormalizer(form, status);
    if (icu.failure(status.*)) return -1;
    return icu.zphp_icu_unorm2_normalize(norm.?, src.ptr, @intCast(src.len), dst.ptr, @intCast(dst.len), status);
}

fn normalize(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const input = try call.str(0);
    const form: i64 = if (call.has(1)) try call.long(1) else DEFAULT;
    const expansion_factor: usize = switch (form) {
        FORM_D, FORM_KD => 3,
        FORM_C, FORM_KC, FORM_KC_CF => 1,
        else => return call.argumentError("ValueError", 2, "must be a valid normalization form", .{}),
    };
    const a = ctx.allocator;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const uinput = (try intl_convert.utf8ToUtf16(a, input, &status)) orelse {
        intl_error.setCode(ctx.vm, null, status);
        try intl_error.setCustomMsg(ctx.vm, null, "Error converting input string to UTF-16");
        return php_intl.boolResult(false);
    };
    defer intl_convert.freeUtf16(a, uinput);
    var uret_len = uinput.len * expansion_factor;
    var uret_buf = try a.alloc(u16, uret_len + 1);
    defer a.free(uret_buf);
    var size_needed = normalizeInto(form, uinput, uret_buf[0..uret_len], &status);
    // a short buffer and an empty input's unterminated result aren't errors
    if (icu.failure(status) and status != icu.U_BUFFER_OVERFLOW_ERROR and status != icu.U_STRING_NOT_TERMINATED_WARNING) {
        try intl_error.setCustomMsg(ctx.vm, null, "Error normalizing string");
        return php_intl.boolResult(false);
    }
    if (size_needed > uret_len) {
        a.free(uret_buf);
        uret_buf = try a.alloc(u16, @as(usize, @intCast(size_needed)) + 1);
        uret_len = @intCast(size_needed);
        status = icu.U_ZERO_ERROR;
        size_needed = normalizeInto(form, uinput, uret_buf[0..uret_len], &status);
        if (icu.failure(status)) {
            try intl_error.setCustomMsg(ctx.vm, null, "Error normalizing string");
            return php_intl.boolResult(false);
        }
    }
    const u8str = (try intl_convert.utf16ToUtf8(a, uret_buf[0..@intCast(size_needed)], &status)) orelse {
        try intl_error.set(ctx.vm, null, status, "error converting normalized text UTF-8");
        return php_intl.boolResult(false);
    };
    return php_intl.ownedStringResult(ctx, u8str);
}

fn isNormalized(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const input = try call.str(0);
    const form: i64 = if (call.has(1)) try call.long(1) else DEFAULT;
    switch (form) {
        FORM_D, FORM_KD, FORM_C, FORM_KC, FORM_KC_CF => {},
        else => return call.argumentError("ValueError", 2, "must be a valid normalization form", .{}),
    }
    const a = ctx.allocator;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const uinput = (try intl_convert.utf8ToUtf16(a, input, &status)) orelse {
        intl_error.setCode(ctx.vm, null, status);
        try intl_error.setCustomMsg(ctx.vm, null, "Error converting string to UTF-16.");
        return php_intl.boolResult(false);
    };
    defer intl_convert.freeUtf16(a, uinput);
    const norm = getNormalizer(form, &status);
    const uret = if (icu.failure(status)) false else icu.zphp_icu_unorm2_isNormalized(norm.?, uinput.ptr, @intCast(uinput.len), &status) != 0;
    if (icu.failure(status)) {
        try intl_error.setCustomMsg(ctx.vm, null, "Error testing if string is the given normalization form.");
        return php_intl.boolResult(false);
    }
    return php_intl.boolResult(uret);
}

// U8_NEXT: the code point at the start (negative for an ill-formed
// sequence) and the bytes it took, ICU's maximal-subpart rule
pub fn u8Next(s: []const u8, i: *usize) i32 {
    const c = s[i.*];
    i.* += 1;
    if (c < 0x80) return c;
    const len = s.len;
    // ICU's U8_NEXT: lead bytes e0..ef take a second byte by the
    // U8_IS_VALID_LEAD3_AND_T1 table, f0..f4 by U8_IS_VALID_LEAD4_AND_T1
    if (c >= 0xe0 and c <= 0xef) {
        if (i.* < len) {
            const t1 = s[i.*];
            if (validLead3T1(c, t1)) {
                i.* += 1;
                if (i.* < len and s[i.*] & 0xc0 == 0x80) {
                    const t2 = s[i.*];
                    i.* += 1;
                    return (@as(i32, c & 0x0f) << 12) | (@as(i32, t1 & 0x3f) << 6) | (t2 & 0x3f);
                }
            }
        }
        return -1;
    }
    if (c >= 0xc2 and c <= 0xdf) {
        if (i.* < len and s[i.*] & 0xc0 == 0x80) {
            const t1 = s[i.*];
            i.* += 1;
            return (@as(i32, c & 0x1f) << 6) | (t1 & 0x3f);
        }
        return -1;
    }
    if (c >= 0xf0 and c <= 0xf4) {
        if (i.* < len) {
            const t1 = s[i.*];
            if (validLead4T1(c, t1)) {
                i.* += 1;
                if (i.* < len and s[i.*] & 0xc0 == 0x80) {
                    const t2 = s[i.*];
                    i.* += 1;
                    if (i.* < len and s[i.*] & 0xc0 == 0x80) {
                        const t3 = s[i.*];
                        i.* += 1;
                        return (@as(i32, c & 0x07) << 18) | (@as(i32, t1 & 0x3f) << 12) | (@as(i32, t2 & 0x3f) << 6) | (t3 & 0x3f);
                    }
                }
            }
        }
        return -1;
    }
    return -1;
}

fn validLead3T1(lead: u8, t1: u8) bool {
    if (t1 & 0xc0 != 0x80) return false;
    if (lead == 0xe0) return t1 >= 0xa0;
    if (lead == 0xed) return t1 < 0xa0;
    return true;
}

fn validLead4T1(lead: u8, t1: u8) bool {
    if (t1 & 0xc0 != 0x80) return false;
    if (lead == 0xf0) return t1 >= 0x90;
    if (lead == 0xf4) return t1 < 0x90;
    return true;
}

fn getRawDecomposition(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const input = try call.str(0);
    const form: i64 = if (call.has(1)) try call.long(1) else DEFAULT;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const norm = getNormalizer(form, &status);
    // U8_NEXT reads nothing past an empty string's terminating NUL
    var offset: usize = 0;
    const codepoint: i32 = if (input.len == 0) blk: {
        offset = 1;
        break :blk 0;
    } else u8Next(input, &offset);
    if (offset != input.len) {
        intl_error.setCode(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR);
        try intl_error.setCustomMsg(ctx.vm, null, "Input string must be exactly one UTF-8 encoded code point long.");
        return NativeResult.scalar(.null);
    }
    if (codepoint < 0 or codepoint > 0x10ffff) {
        intl_error.setCode(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR);
        try intl_error.setCustomMsg(ctx.vm, null, "Code point out of range");
        return NativeResult.scalar(.null);
    }
    var decomposition: [32]u16 = undefined;
    const len = icu.zphp_icu_unorm2_getRawDecomposition(norm, codepoint, &decomposition, 32, &status);
    if (len == -1) return NativeResult.scalar(.null);
    const u8str = (try intl_convert.utf16ToUtf8(ctx.allocator, decomposition[0..@intCast(@max(len, 0))], &status)) orelse return php_intl.stringResult(ctx, "");
    return php_intl.ownedStringResult(ctx, u8str);
}

fn reset(comptime f: php_intl.NativeFn) php_intl.NativeFn {
    return php_intl.withErrorReset(f);
}

// the functions and the static methods they back
pub const methods = [_]struct { []const u8, []const u8, php_intl.NativeFn }{
    .{ "normalize", "normalizer_normalize", reset(normalize) },
    .{ "isNormalized", "normalizer_is_normalized", reset(isNormalized) },
    .{ "getRawDecomposition", "normalizer_get_raw_decomposition", reset(getRawDecomposition) },
};

pub const entries = blk: {
    var list: [methods.len]php_intl.Entry = undefined;
    for (methods, 0..) |m, i| list[i] = .{ m[1], m[2] };
    break :blk list;
};
