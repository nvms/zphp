// php's ext/mbstring/php_unicode.c: unicode properties and case mapping
// (full and simple upper, lower, title and fold), from unicode_data.h
const std = @import("std");
const mbfl = @import("mbfl.zig");
const encodings = @import("encodings.zig");
const ud = @import("tables/unicode_data_h.zig");
const Encoding = mbfl.Encoding;

pub const UC_MN = 0;
pub const UC_MC = 1;
pub const UC_ME = 2;
pub const UC_ND = 3;
pub const UC_NL = 4;
pub const UC_NO = 5;
pub const UC_ZS = 6;
pub const UC_ZL = 7;
pub const UC_ZP = 8;
pub const UC_OS = 9;
pub const UC_CO = 10;
pub const UC_CN = 11;
pub const UC_LU = 12;
pub const UC_LL = 13;
pub const UC_LT = 14;
pub const UC_LM = 15;
pub const UC_LO = 16;
pub const UC_SM = 17;
pub const UC_SC = 18;
pub const UC_SK = 19;
pub const UC_SO = 20;
pub const UC_L = 21;
pub const UC_R = 22;
pub const UC_EN = 23;
pub const UC_ES = 24;
pub const UC_ET = 25;
pub const UC_AN = 26;
pub const UC_CS = 27;
pub const UC_B = 28;
pub const UC_S = 29;
pub const UC_WS = 30;
pub const UC_ON = 31;
pub const UC_AL = 32;
pub const UC_C = 33;
pub const UC_P = 34;
pub const UC_CASED = 35;
pub const UC_CASE_IGNORABLE = 36;

pub const CaseMode = enum(u8) {
    upper = 0,
    lower,
    title,
    fold,
    upper_simple,
    lower_simple,
    title_simple,
    fold_simple,
};

fn propLookup(code: u32, n: usize) bool {
    var l: i64 = ud._ucprop_offsets[n];
    var r: i64 = @as(i64, ud._ucprop_offsets[n + 1]) - 1;
    while (l <= r) {
        var m = (l + r) >> 1;
        m -= (m & 1);
        if (code > ud._ucprop_ranges[@intCast(m + 1)]) {
            l = m + 2;
        } else if (code < ud._ucprop_ranges[@intCast(m)]) {
            r = m - 2;
        } else return true;
    }
    return false;
}

pub fn isProp1(code: u32, prop: usize) bool {
    return propLookup(code, prop);
}

pub fn isProp(code: u32, props: []const usize) bool {
    for (props) |p| if (propLookup(code, p)) return true;
    return false;
}

pub fn isCased(code: u32) bool {
    return propLookup(code, UC_CASED);
}

pub fn isCaseIgnorable(code: u32) bool {
    return propLookup(code, UC_CASE_IGNORABLE);
}

pub fn isLower(code: u32) bool {
    if (code < 0x80) return code >= 0x61 and code <= 0x7A;
    return propLookup(code, UC_LL);
}

pub fn isUpper(code: u32) bool {
    if (code < 0x80) return code >= 0x41 and code <= 0x5A;
    return propLookup(code, UC_LU);
}

inline fn mphHash(d: u32, x_in: u32) u32 {
    var x = x_in ^ d;
    x = ((x >> 16) ^ x) *% 0x45d9f3b;
    return x;
}

const CODE_NOT_FOUND: u32 = 0xFFFF_FFFF;

fn mphLookup(code: u32, g_table: []const i16, g_table_size: u32, table: []const u32, table_size: u32) u32 {
    const g = g_table[mphHash(0, code) % g_table_size];
    const idx: u32 = if (g <= 0) @intCast(-@as(i32, g)) else mphHash(@intCast(g), code) % table_size;
    if (table[2 * idx] == code) return table[2 * idx + 1];
    return CODE_NOT_FOUND;
}

fn lookupUpper(code: u32) u32 {
    return mphLookup(code, &ud._uccase_upper_g, ud._uccase_upper_g_size, &ud._uccase_upper_table, ud._uccase_upper_table_size);
}
fn lookupLower(code: u32) u32 {
    return mphLookup(code, &ud._uccase_lower_g, ud._uccase_lower_g_size, &ud._uccase_lower_table, ud._uccase_lower_table_size);
}
fn lookupTitle(code: u32) u32 {
    return mphLookup(code, &ud._uccase_title_g, ud._uccase_title_g_size, &ud._uccase_title_table, ud._uccase_title_table_size);
}
fn lookupFold(code: u32) u32 {
    return mphLookup(code, &ud._uccase_fold_g, ud._uccase_fold_g_size, &ud._uccase_fold_table, ud._uccase_fold_table_size);
}

fn isTurkish(enc: *const Encoding) bool {
    return enc.no_encoding == .@"8859_9";
}

pub fn toupperRaw(code: u32, enc: *const Encoding) u32 {
    // after ascii, the first code point with an uppercase form is U+B5
    if (code < 0xB5) {
        if (code >= 0x61 and code <= 0x7A) {
            if (isTurkish(enc) and code == 0x69) return 0x130;
            return code - 0x20;
        }
        return code;
    }
    const new_code = lookupUpper(code);
    return if (new_code != CODE_NOT_FOUND) new_code else code;
}

pub fn tolowerRaw(code: u32, enc: *const Encoding) u32 {
    if (code < 0xC0) {
        if (code >= 0x41 and code <= 0x5A) {
            if (isTurkish(enc) and code == 0x49) return 0x131;
            return code + 0x20;
        }
        return code;
    }
    const new_code = lookupLower(code);
    if (new_code != CODE_NOT_FOUND) {
        if (isTurkish(enc) and code == 0x130) return 0x69;
        return new_code;
    }
    return code;
}

pub fn totitleRaw(code: u32, enc: *const Encoding) u32 {
    const new_code = lookupTitle(code);
    if (new_code != CODE_NOT_FOUND) return new_code;
    return toupperRaw(code, enc);
}

pub fn tofoldRaw(code: u32, enc: *const Encoding) u32 {
    if (code < 0xB5) {
        if (code >= 0x41 and code <= 0x5A) {
            if (isTurkish(enc) and code == 0x49) return 0x131;
            return code + 0x20;
        }
        return code;
    }
    const new_code = lookupFold(code);
    if (new_code != CODE_NOT_FOUND) {
        if (isTurkish(enc) and code == 0x130) return 0x69;
        return new_code;
    }
    return code;
}

inline fn simple(code: u32) u32 {
    if (code > 0xffffff) return ud._uccase_extra_table[code & 0xffffff];
    return code;
}

pub fn tolowerSimple(code: u32, enc: *const Encoding) u32 {
    return simple(tolowerRaw(code, enc));
}
pub fn toupperSimple(code: u32, enc: *const Encoding) u32 {
    return simple(toupperRaw(code, enc));
}
pub fn totitleSimple(code: u32, enc: *const Encoding) u32 {
    return simple(totitleRaw(code, enc));
}
pub fn tofoldSimple(code: u32, enc: *const Encoding) u32 {
    return simple(tofoldRaw(code, enc));
}

fn emitSpecialCasingSequence(w: u32, out: []u32, p: *usize) void {
    var n = w >> 24;
    var idx: usize = w & 0xFFFFFF;
    while (n > 0) : (n -= 1) {
        idx += 1;
        out[p.*] = ud._uccase_extra_table[idx];
        p.* += 1;
    }
}

fn scanAheadForCasedLetter(in_start: []const u8, state_in: u32, encoding: *const Encoding) bool {
    var wchar_buf: [64]u32 = undefined;
    var in = in_start;
    var state = state_in;
    while (in.len > 0) {
        const out_len = encoding.to_wchar.?(&in, &wchar_buf, &state);
        for (wchar_buf[0..out_len]) |w| {
            if (isCased(w)) return true;
            if (!isCaseIgnorable(w)) return false;
        }
    }
    return false;
}

// scans converted_buf[begin..end) backwards: what the previous chunk left
// behind the current write position
fn scanBackForCasedLetter(buf: []const u32, begin: usize, end: ?usize) bool {
    if (end) |e_in| {
        var e = e_in;
        while (e > begin) {
            e -= 1;
            const w = buf[e];
            if (isCased(w)) return true;
            if (!isCaseIgnorable(w)) return false;
        }
    }
    return false;
}

// whether a capital sigma at wchar_buf[i] ends a word (U+03C2)
fn finalSigma(wchar_buf: []const u32, i: usize, converted: []const u32, p: usize, converted_end: ?usize, rest: []const u8, state: u32, enc: *const Encoding) bool {
    var j: i64 = @as(i64, @intCast(i)) - 1;
    while (j >= 0 and isCaseIgnorable(wchar_buf[@intCast(j)])) j -= 1;
    const before = if (j >= 0) isCased(wchar_buf[@intCast(j)]) else scanBackForCasedLetter(converted, p, converted_end);
    if (!before) return false;
    var k = i + 1;
    while (k < wchar_buf.len and isCaseIgnorable(wchar_buf[k])) k += 1;
    return if (k >= wchar_buf.len) !scanAheadForCasedLetter(rest, state, enc) else !isCased(wchar_buf[k]);
}

// php_unicode_convert_case
pub fn convertCase(allocator: mbfl.Allocator, case_mode: CaseMode, src: []const u8, src_encoding: *const Encoding, dst_encoding: *const Encoding, illegal_mode: u32, illegal_substchar: u32) mbfl.Error![]u8 {
    var wchar_buf: [64]u32 = undefined;
    var converted_buf: [192]u32 = undefined;
    var state: u32 = 0;
    var title_mode = false;
    var in = src;
    var converted_end: ?usize = null;

    var buf = try mbfl.ConvertBuf.init(allocator, src.len + 1, illegal_substchar, illegal_mode);
    errdefer buf.deinit();

    while (in.len > 0) {
        const out_len = src_encoding.to_wchar.?(&in, &wchar_buf, &state);
        const wb = wchar_buf[0..out_len];
        var p: usize = 0;
        switch (case_mode) {
            .upper_simple => for (wb) |w| {
                converted_buf[p] = if (w > 0xFFFFFF) w else toupperSimple(w, src_encoding);
                p += 1;
            },
            .lower_simple => for (wb) |w| {
                converted_buf[p] = if (w > 0xFFFFFF) w else tolowerSimple(w, src_encoding);
                p += 1;
            },
            .fold_simple => for (wb) |w| {
                converted_buf[p] = if (w > 0xFFFFFF) w else tofoldSimple(w, src_encoding);
                p += 1;
            },
            .title_simple => for (wb) |w| {
                if (w > 0xFFFFFF) {
                    converted_buf[p] = w;
                    p += 1;
                    continue;
                }
                converted_buf[p] = if (title_mode) tolowerSimple(w, src_encoding) else totitleSimple(w, src_encoding);
                p += 1;
                if (!isCaseIgnorable(w)) title_mode = isCased(w);
            },
            .upper, .fold => for (wb) |w_in| {
                if (w_in > 0xFFFFFF) {
                    converted_buf[p] = w_in;
                    p += 1;
                    continue;
                }
                const w = if (case_mode == .upper) toupperRaw(w_in, src_encoding) else tofoldRaw(w_in, src_encoding);
                if (w > 0xFFFFFF) {
                    emitSpecialCasingSequence(w, &converted_buf, &p);
                } else {
                    converted_buf[p] = w;
                    p += 1;
                }
            },
            .lower => for (wb, 0..) |w_in, i| {
                if (w_in > 0xFFFFFF) {
                    converted_buf[p] = w_in;
                    p += 1;
                    continue;
                }
                if (w_in == 0x3A3 and finalSigma(wb, i, &converted_buf, p, converted_end, in, state, src_encoding)) {
                    converted_buf[p] = 0x3C2;
                    p += 1;
                    continue;
                }
                const w = tolowerRaw(w_in, src_encoding);
                if (w > 0xFFFFFF) {
                    emitSpecialCasingSequence(w, &converted_buf, &p);
                } else {
                    converted_buf[p] = w;
                    p += 1;
                }
            },
            .title => for (wb, 0..) |w, i| {
                if (w > 0xFFFFFF) {
                    converted_buf[p] = w;
                    p += 1;
                    continue;
                }
                emit: {
                    var w2: u32 = undefined;
                    if (title_mode) {
                        if (w == 0x3A3 and finalSigma(wb, i, &converted_buf, p, converted_end, in, state, src_encoding)) {
                            converted_buf[p] = 0x3C2;
                            p += 1;
                            break :emit;
                        }
                        w2 = tolowerRaw(w, src_encoding);
                    } else {
                        w2 = totitleRaw(w, src_encoding);
                    }
                    if (w2 > 0xFFFFFF) {
                        emitSpecialCasingSequence(w2, &converted_buf, &p);
                    } else {
                        converted_buf[p] = w2;
                        p += 1;
                    }
                }
                if (!isCaseIgnorable(w)) title_mode = isCased(w);
            },
        }
        converted_end = p;
        try dst_encoding.from_wchar.?(converted_buf[0..p], &buf, in.len == 0);
    }
    return buf.result();
}

test "case lookups" {
    const utf8 = encodings.utf_8;
    try std.testing.expectEqual(@as(u32, 'A'), toupperRaw('a', utf8));
    try std.testing.expectEqual(@as(u32, 0x3C3), tolowerRaw(0x3A3, utf8));
}
