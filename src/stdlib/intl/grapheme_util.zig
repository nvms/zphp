// php's ext/intl/grapheme/grapheme_util.cpp: the helpers behind the
// grapheme_* functions (ASCII fast paths, the shared character break
// iterator, UTF-16 searches counted in grapheme clusters)
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const RuntimeError = error{ RuntimeError, OutOfMemory };

// grapheme_ascii_check: the length when s is ASCII without a CRLF, else -1.
// php reads one byte past each one it tests (the string's NUL, or `next`,
// the byte after s in a longer buffer)
pub fn asciiCheck(s: []const u8, next: u8) i64 {
    for (s, 0..) |c, i| {
        const after = if (i + 1 < s.len) s[i + 1] else next;
        if (c > 0x7f or (after == '\n' and c == '\r')) return -1;
    }
    return @intCast(s.len);
}

// OUTSIDE_STRING
pub fn outsideString(offset: i64, max_len: usize) bool {
    const max: i64 = @intCast(max_len);
    return offset <= std.math.minInt(i32) or offset > std.math.maxInt(i32) or (if (offset < 0) -offset > max else offset > max);
}

// grapheme_substr_ascii: null when the string is too long for ICU
pub fn substrAscii(str: []const u8, f_in: i32, l_in: i32) ?[]const u8 {
    if (str.len > std.math.maxInt(i32)) return null;
    const str_len2: i32 = @intCast(str.len);
    var f = f_in;
    var l = l_in;
    if (f < 0) {
        f = str_len2 + f;
        if (f < 0) f = 0;
    } else if (f > str_len2) f = str_len2;
    if (l < 0) {
        l = (str_len2 - f) + l;
        if (l < 0) l = 0;
    } else if (l > str_len2 - f) l = str_len2 - f;
    const start: usize = @intCast(f);
    return str[start .. start + @as(usize, @intCast(l))];
}

// grapheme_get_break_iterator: a clone of the request's character break
// iterator
pub fn getBreakIterator(vm: *VM, status: *icu.UErrorCode) RuntimeError!?*icu.UBreakIterator {
    const g = try php_intl.globals(vm);
    if (g.grapheme_iterator == null) {
        // ICU's default locale: a character iterator doesn't depend on it
        g.grapheme_iterator = icu.zphp_icu_ubrk_open(icu.UBRK_CHARACTER, null, status);
    }
    const global = g.grapheme_iterator orelse return null;
    return icu.zphp_icu_ubrk_clone(global, status);
}

// grapheme_count_graphemes
pub fn countGraphemes(bi: *icu.UBreakIterator, s: []const u16) i32 {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    icu.zphp_icu_ubrk_setText(bi, s.ptr, @intCast(s.len), &status);
    var ret_len: i32 = 0;
    while (icu.zphp_icu_ubrk_next(bi) != icu.UBRK_DONE) ret_len += 1;
    return ret_len;
}

// grapheme_split_string's count
pub fn splitString(vm: *VM, text: []const u16) RuntimeError!i32 {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const bi = (try getBreakIterator(vm, &status)) orelse return -1;
    if (icu.failure(status)) return -1;
    defer icu.zphp_icu_ubrk_close(bi);
    icu.zphp_icu_ubrk_setText(bi, text.ptr, @intCast(text.len), &status);
    var ret_len: i32 = 0;
    while (icu.zphp_icu_ubrk_next(bi) != icu.UBRK_DONE) ret_len += 1;
    return ret_len;
}

// grapheme_get_haystack_offset: the code unit of the offset-th grapheme
// (counted from the end when negative), -1 when there are too few
pub fn getHaystackOffset(bi: *icu.UBreakIterator, offset_in: i32) i32 {
    var offset = offset_in;
    if (offset == 0) return 0;
    const backward = offset < 0;
    if (backward) _ = icu.zphp_icu_ubrk_last(bi);
    var pos: i32 = 0;
    while (pos != icu.UBRK_DONE and offset != 0) {
        pos = if (backward) icu.zphp_icu_ubrk_previous(bi) else icu.zphp_icu_ubrk_next(bi);
        if (pos != icu.UBRK_DONE) offset += if (backward) 1 else -1;
    }
    if (offset != 0) return -1;
    return pos;
}

// grapheme_strrpos_ascii
pub fn strrposAscii(haystack: []const u8, needle: []const u8, offset: i32) i64 {
    var p: usize = 0;
    var e: i64 = 0;
    const hl: i64 = @intCast(haystack.len);
    const nl: i64 = @intCast(needle.len);
    if (offset >= 0) {
        p = @intCast(offset);
        e = hl - nl;
    } else {
        p = 0;
        e = if (nl > -@as(i64, offset)) hl - nl else hl + offset;
    }
    const base: i64 = if (offset > 0) offset else 0;
    while (e >= @as(i64, @intCast(p))) : (e -= 1) {
        const at: usize = @intCast(e);
        if (std.mem.eql(u8, haystack[at .. at + needle.len], needle)) return e - @as(i64, @intCast(p)) + base;
    }
    return -1;
}

pub const StrposResult = struct { pos: i32, uchar_pos: i32 = -1 };

// grapheme_strpos_utf16: the grapheme position of needle in haystack (-1
// when absent or on error, with an exception pending for a bad offset);
// uchar_pos is the match's code point position
pub fn strposUtf16(ctx: *NativeContext, haystack: []const u8, needle: []const u8, offset: i32, f_ignore_case: bool, last: bool, locale: []const u8) RuntimeError!StrposResult {
    if (haystack.len == 0 and needle.len > 0) return .{ .pos = -1 };
    const a = ctx.allocator;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const uhaystack = (try intl_convert.utf8ToUtf16(a, haystack, &status)) orelse return checkFailed(ctx, status, "Error converting input string to UTF-16");
    defer intl_convert.freeUtf16(a, uhaystack);
    const uneedle = (try intl_convert.utf8ToUtf16(a, needle, &status)) orelse return checkFailed(ctx, status, "Error converting needle string to UTF-16");
    defer intl_convert.freeUtf16(a, uneedle);
    status = icu.U_ZERO_ERROR;
    const bi = try getBreakIterator(ctx.vm, &status);
    if (icu.failure(status) or bi == null) {
        if (bi) |b| icu.zphp_icu_ubrk_close(b);
        return checkFailed(ctx, if (icu.failure(status)) status else icu.U_MEMORY_ALLOCATION_ERROR, "Failed to get iterator");
    }
    defer icu.zphp_icu_ubrk_close(bi.?);
    status = icu.U_ZERO_ERROR;
    icu.zphp_icu_ubrk_setText(bi.?, uhaystack.ptr, @intCast(uhaystack.len), &status);
    if (icu.failure(status)) return checkFailed(ctx, status, "Failed to set up iterator");

    if (uneedle.len == 0) {
        const offset_pos = getHaystackOffset(bi.?, offset);
        if (offset_pos == -1) return offsetError(ctx);
        const ret = if (last and offset >= 0) countGraphemes(bi.?, uhaystack) else countGraphemes(bi.?, uhaystack[0..@intCast(offset_pos)]);
        return .{ .pos = ret };
    }

    status = icu.U_ZERO_ERROR;
    const locale_z = try ctx.vm.transientZ(locale);
    const src = icu.zphp_icu_usearch_open(uneedle.ptr, @intCast(uneedle.len), uhaystack.ptr, @intCast(uhaystack.len), locale_z.ptr, bi.?, &status);
    defer if (src) |s| icu.zphp_icu_usearch_close(s);
    if (icu.failure(status)) return checkFailed(ctx, status, "Error creating search object");
    if (f_ignore_case) {
        status = icu.U_ZERO_ERROR;
        icu.zphp_icu_usearch_ignore_case(src.?, &status);
        if (icu.failure(status)) return checkFailed(ctx, status, "Error setting collation strength");
    }
    var offset_pos: i32 = 0;
    if (offset != 0) {
        offset_pos = getHaystackOffset(bi.?, offset);
        if (offset_pos == -1) return offsetError(ctx);
        status = icu.U_ZERO_ERROR;
        icu.zphp_icu_usearch_setOffset(src.?, if (last) 0 else offset_pos, &status);
        if (icu.failure(status)) return checkFailed(ctx, status, "Invalid search offset");
    }
    var char_pos: i32 = undefined;
    if (last) {
        if (offset >= 0) {
            char_pos = icu.zphp_icu_usearch_last(src.?, &status);
            // the last one starts before the offset
            if (char_pos < offset_pos) char_pos = icu.USEARCH_DONE;
        } else {
            // searching backwards is broken in ICU, so php searches forwards
            var prev_pos: i32 = icu.USEARCH_DONE;
            while (true) {
                char_pos = icu.zphp_icu_usearch_next(src.?, &status);
                if (char_pos == icu.USEARCH_DONE or char_pos > offset_pos) {
                    char_pos = prev_pos;
                    break;
                }
                prev_pos = char_pos;
                const next_pos = icu.zphp_icu_ubrk_following(bi.?, char_pos);
                if (next_pos == icu.UBRK_DONE) break;
                icu.zphp_icu_usearch_setOffset(src.?, next_pos, &status);
                if (icu.failure(status)) return checkFailed(ctx, status, "Invalid search offset");
            }
        }
    } else {
        char_pos = icu.zphp_icu_usearch_next(src.?, &status);
    }
    if (icu.failure(status)) return checkFailed(ctx, status, "Error looking up string");
    if (char_pos != icu.USEARCH_DONE and icu.zphp_icu_ubrk_isBoundary(bi.?, char_pos) != 0) {
        const ret = countGraphemes(bi.?, uhaystack[0..@intCast(char_pos)]);
        return .{ .pos = ret, .uchar_pos = icu.zphp_icu_u_countChar32(uhaystack.ptr, char_pos) };
    }
    return .{ .pos = -1 };
}

// STRPOS_CHECK_STATUS
fn checkFailed(ctx: *NativeContext, status: icu.UErrorCode, msg: []const u8) RuntimeError!StrposResult {
    intl_error.setCode(ctx.vm, null, status);
    try intl_error.setCustomMsg(ctx.vm, null, msg);
    return .{ .pos = -1 };
}

fn offsetError(ctx: *NativeContext) RuntimeError!StrposResult {
    const call = php_intl.Call.init(ctx, &.{});
    return call.argumentError("ValueError", 3, "must be contained in argument #1 ($haystack)", .{});
}

// U8_IS_SINGLE / U8_IS_LEAD / U8_IS_TRAIL
pub fn u8IsSingle(b: u8) bool {
    return b < 0x80;
}

pub fn u8IsLead(b: u8) bool {
    return b >= 0xc2 and b <= 0xf4;
}

fn u8IsTrail(b: u8) bool {
    return b & 0xc0 == 0x80;
}

// U8_FWD_1: past one code point, or one byte of an ill-formed sequence
pub fn u8Fwd1(s: []const u8, i: *usize) void {
    const b = s[i.*];
    i.* += 1;
    if (!u8IsLead(b) or i.* == s.len) return;
    const t1 = s[i.*];
    if (b >= 0xe0 and b < 0xf0) {
        const ok = t1 & 0xc0 == 0x80 and (if (b == 0xe0) t1 >= 0xa0 else if (b == 0xed) t1 < 0xa0 else true);
        if (ok) {
            i.* += 1;
            if (i.* != s.len and u8IsTrail(s[i.*])) i.* += 1;
        }
    } else if (b < 0xe0) {
        if (u8IsTrail(t1)) i.* += 1;
    } else {
        const ok = t1 & 0xc0 == 0x80 and (if (b == 0xf0) t1 >= 0x90 else if (b == 0xf4) t1 < 0x90 else true);
        if (ok) {
            i.* += 1;
            if (i.* != s.len and u8IsTrail(s[i.*])) {
                i.* += 1;
                if (i.* != s.len and u8IsTrail(s[i.*])) i.* += 1;
            }
        }
    }
}
