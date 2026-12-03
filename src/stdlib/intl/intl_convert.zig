// php's ext/intl/intl_convert.c and intl_convertcpp.cpp: UTF-8 <-> UTF-16
// for ICU, reporting failures through a UErrorCode as php's helpers do
const std = @import("std");
const icu = @import("icu.zig");
const Allocator = std.mem.Allocator;
const UChar = icu.UChar;
const UErrorCode = icu.UErrorCode;

// intl_convert_utf8_to_utf16: the UTF-16 form (the caller frees it), or
// null with status set. ill-formed input fails with U_INVALID_CHAR_FOUND
pub fn utf8ToUtf16(a: Allocator, src: []const u8, status: *UErrorCode) Allocator.Error!?[]UChar {
    status.* = icu.U_ZERO_ERROR;
    if (src.len > std.math.maxInt(i32)) {
        status.* = icu.U_BUFFER_OVERFLOW_ERROR;
        return null;
    }
    var dst_len: i32 = 0;
    _ = icu.zphp_u_strFromUTF8(null, 0, &dst_len, src.ptr, @intCast(src.len), status);
    if (status.* != icu.U_BUFFER_OVERFLOW_ERROR and status.* != icu.U_STRING_NOT_TERMINATED_WARNING and status.* != icu.U_ZERO_ERROR) return null;
    const buf = try a.alloc(UChar, @as(usize, @intCast(dst_len)) + 1);
    status.* = icu.U_ZERO_ERROR;
    _ = icu.zphp_u_strFromUTF8(buf.ptr, dst_len + 1, null, src.ptr, @intCast(src.len), status);
    if (icu.failure(status.*)) {
        a.free(buf);
        return null;
    }
    status.* = icu.U_ZERO_ERROR;
    return buf[0..@intCast(dst_len)];
}

// frees what utf8ToUtf16 returned (it allocated one unit more)
pub fn freeUtf16(a: Allocator, s: []UChar) void {
    a.free(s.ptr[0 .. s.len + 1]);
}

// intl_convert_utf16_to_utf8: the UTF-8 form (the caller frees it), or null
// with status set
pub fn utf16ToUtf8(a: Allocator, src: []const UChar, status: *UErrorCode) Allocator.Error!?[]u8 {
    status.* = icu.U_ZERO_ERROR;
    var dst_len: i32 = 0;
    _ = icu.zphp_u_strToUTF8(null, 0, &dst_len, src.ptr, @intCast(src.len), status);
    if (status.* != icu.U_BUFFER_OVERFLOW_ERROR and status.* != icu.U_STRING_NOT_TERMINATED_WARNING and status.* != icu.U_ZERO_ERROR) return null;
    const buf = try a.alloc(u8, @intCast(dst_len));
    status.* = icu.U_ZERO_ERROR;
    if (dst_len > 0) _ = icu.zphp_u_strToUTF8(buf.ptr, dst_len, null, src.ptr, @intCast(src.len), status);
    if (icu.failure(status.*)) {
        a.free(buf);
        return null;
    }
    status.* = icu.U_ZERO_ERROR;
    return buf;
}

// intl_charFromString: a UnicodeString's UTF-8 form, null for a bogus one
pub fn charFromString(a: Allocator, s: *const icu.UStr, status: *UErrorCode) Allocator.Error!?[]u8 {
    if (icu.zphp_ustr_is_bogus(s) != 0) return null;
    const units = icu.ustrSlice(s);
    if (units.len == 0) return try a.alloc(u8, 0);
    var st: UErrorCode = icu.U_ZERO_ERROR;
    const out = try utf16ToUtf8(a, units, &st);
    if (icu.failure(st)) status.* = st;
    return out;
}

// intl_convert_utf8_offset_to_utf16: false when the prefix isn't UTF-8
pub fn utf8OffsetToUtf16(str: []const u8, position: *i32, status: *UErrorCode) bool {
    if (position.* < 0 or @as(usize, @intCast(position.*)) > str.len) return true;
    status.* = icu.U_ZERO_ERROR;
    var utf16_position: i32 = 0;
    _ = icu.zphp_u_strFromUTF8(null, 0, &utf16_position, str.ptr, position.*, status);
    if (status.* != icu.U_BUFFER_OVERFLOW_ERROR and icu.failure(status.*)) return false;
    status.* = icu.U_ZERO_ERROR;
    position.* = utf16_position;
    return true;
}

// intl_convert_utf16_offset_to_utf8
pub fn utf16OffsetToUtf8(str: []const UChar, position_in: i32) i32 {
    var position = position_in;
    if (position < 0 or position > str.len) return position;
    const p: usize = @intCast(position);
    if (p > 0 and p < str.len and isLead(str[p - 1]) and isTrail(str[p])) position -= 1;
    var status: UErrorCode = icu.U_ZERO_ERROR;
    var utf8_position: i32 = 0;
    _ = icu.zphp_u_strToUTF8(null, 0, &utf8_position, str.ptr, position, &status);
    if (status != icu.U_BUFFER_OVERFLOW_ERROR and icu.failure(status)) return position;
    return utf8_position;
}

fn isLead(c: UChar) bool {
    return c & 0xfc00 == 0xd800;
}

fn isTrail(c: UChar) bool {
    return c & 0xfc00 == 0xdc00;
}
