// helpers shared by the ports of libmbfl's mbfilter_cjk.c (cjk_jis.zig,
// cjk_sjis.zig, cjk_chinese.zig) and the mobile utf-8 variants
const t = @import("tables/mbfilter_cjk_c.zig");
const emoji = @import("tables/emoji2uni_h.zig");

// mbfl_bisec_srch: `tbl` holds inclusive ranges as pairs; the index of the
// pair containing w, or -1
pub fn bisecSrch(w: i64, tbl: []const u16, n: usize) i32 {
    var l: i64 = 0;
    var r: i64 = @as(i64, @intCast(n)) - 1;
    while (l <= r) {
        const probe = (l + r) >> 1;
        const lo = tbl[@intCast(2 * probe)];
        const hi = tbl[@intCast(2 * probe + 1)];
        if (w < lo) {
            r = probe - 1;
        } else if (w > hi) {
            l = probe + 1;
        } else return @intCast(probe);
    }
    return -1;
}

// mbfl_bisec_srch2: `tbl` holds single sorted values
pub fn bisecSrch2(w: i64, tbl: []const u16, n: usize) i32 {
    var l: i64 = 0;
    var r: i64 = @as(i64, @intCast(n)) - 1;
    while (l <= r) {
        const probe = (l + r) >> 1;
        const val = tbl[@intCast(probe)];
        if (w < val) {
            r = probe - 1;
        } else if (w > val) {
            l = probe + 1;
        } else return @intCast(probe);
    }
    return -1;
}

// mbfl_binary_search_paired_sorted_table: the value paired with key w
pub fn binarySearchPairedSortedTable(w: u32, tbl: []const [2]u16) ?u16 {
    var r: usize = tbl.len;
    var l: usize = 0;
    while (l < r) {
        const probe = (l + r) >> 1;
        if (w < tbl[probe][0]) {
            r = probe;
        } else if (w > tbl[probe][0]) {
            l = probe + 1;
        } else return tbl[probe][1];
    }
    return null;
}

pub const Pair = struct { s1: u32, s2: u32 };

// SJIS_ENCODE(c1, c2, s1, s2)
pub fn sjisEncode(c1: u32, c2: u32) Pair {
    const s1 = ((c1 -% 1) >> 1) +% @as(u32, if (c1 < 0x5F) 0x71 else 0xB1);
    var s2 = c2;
    if (c1 & 1 != 0) {
        if (c2 < 0x60) s2 -%= 1;
        s2 +%= 0x20;
    } else {
        s2 +%= 0x7e;
    }
    return .{ .s1 = s1, .s2 = s2 };
}

// SJIS_DECODE(c1, c2, s1, s2)
pub fn sjisDecode(c1: u32, c2: u32) Pair {
    var s1: u32 = if (c1 < 0xa0) ((c1 -% 0x81) << 1) +% 0x21 else ((c1 -% 0xc1) << 1) +% 0x21;
    var s2 = c2;
    if (c2 < 0x9f) {
        if (c2 < 0x7f) s2 +%= 1;
        s2 -%= 0x20;
    } else {
        s1 +%= 1;
        s2 -%= 0x7e;
    }
    return .{ .s1 = s1, .s2 = s2 };
}

// NFLAGS(c): an uppercase ascii letter's regional indicator
pub inline fn nflags(c: u8) u32 {
    return 0x1F1A5 + @as(u32, c);
}

pub const nflags_s = [10]*const [2]u8{ "CN", "DE", "ES", "FR", "GB", "IT", "JP", "KR", "RU", "US" };
pub const nflags_kddi = [6]*const [2]u8{ "FR", "DE", "IT", "GB", "CN", "KR" };
pub const nflags_sb = [10]*const [2]u8{ "JP", "US", "FR", "DE", "IT", "GB", "ES", "RU", "CN", "KR" };
pub const nflags_code_kddi = t.nflags_code_kddi;
pub const nflags_code_sb = t.nflags_code_sb;

// DOCOMO_KEYPAD(n)
pub inline fn docomoKeypad(n: i32) i32 {
    return if (n == 0) 0x296F else 0x2965 + n;
}
pub const DOCOMO_KEYPAD_HASH: i32 = 0x2964;

// convert_emoji_cp: tables keep 16 bits; emoji live above 0x1F000 and
// vendor-only ones in the private use area above 0xFE000
pub inline fn convertEmojiCp(cp: i32) i32 {
    if (cp > 0xF000) return cp + 0x10000;
    if (cp > 0xE000) return cp + 0xF0000;
    return cp;
}

// EMIT_KEYPAD_EMOJI / EMIT_FLAG_EMOJI: the first code point is returned,
// the second stored in snd
inline fn keypad(c: i32, snd: *i32) i32 {
    snd.* = c;
    return 0x20E3;
}

inline fn flag(country: *const [2]u8, snd: *i32) i32 {
    snd.* = @intCast(nflags(country[0]));
    return @intCast(nflags(country[1]));
}

// mbfilter_sjis_emoji_kddi2unicode
pub fn sjisEmojiKddi2unicode(s: i32, snd: *i32) i32 {
    if (s >= emoji.mb_tbl_code2uni_kddi1_min and s <= emoji.mb_tbl_code2uni_kddi1_max) {
        if (s == 0x24C0) return flag("ES", snd);
        if (s == 0x24C1) return flag("RU", snd);
        if (s >= 0x2545 and s <= 0x254A) return flag(nflags_kddi[@intCast(s - 0x2545)], snd);
        if (s == 0x25BC) return keypad('#', snd);
        snd.* = 0;
        return convertEmojiCp(emoji.mb_tbl_code2uni_kddi1[@intCast(s - emoji.mb_tbl_code2uni_kddi1_min)]);
    } else if (s >= emoji.mb_tbl_code2uni_kddi2_min and s <= emoji.mb_tbl_code2uni_kddi2_max) {
        if (s == 0x2750) return flag("JP", snd);
        if (s >= 0x27A6 and s <= 0x27AE) return keypad(s - 0x27A6 + '1', snd);
        if (s == 0x27F7) return flag("US", snd);
        if (s == 0x2830) return keypad('0', snd);
        snd.* = 0;
        return convertEmojiCp(emoji.mb_tbl_code2uni_kddi2[@intCast(s - emoji.mb_tbl_code2uni_kddi2_min)]);
    }
    return 0;
}

// mbfilter_sjis_emoji_docomo2unicode
pub fn sjisEmojiDocomo2unicode(s: i32, snd: *i32) i32 {
    if (s >= emoji.mb_tbl_code2uni_docomo1_min and s <= emoji.mb_tbl_code2uni_docomo1_max) {
        const cp = convertEmojiCp(emoji.mb_tbl_code2uni_docomo1[@intCast(s - emoji.mb_tbl_code2uni_docomo1_min)]);
        if ((s >= docomoKeypad(1) and s <= docomoKeypad(9)) or s == docomoKeypad(0) or s == DOCOMO_KEYPAD_HASH) {
            return keypad(cp, snd);
        }
        snd.* = 0;
        return cp;
    }
    return 0;
}

// mbfilter_sjis_emoji_sb2unicode
pub fn sjisEmojiSb2unicode(s: i32, snd: *i32) i32 {
    if (s >= emoji.mb_tbl_code2uni_sb1_min and s <= emoji.mb_tbl_code2uni_sb1_max) {
        if (s == 0x2817 or (s >= 0x2823 and s <= 0x282C)) {
            return keypad(emoji.mb_tbl_code2uni_sb1[@intCast(s - emoji.mb_tbl_code2uni_sb1_min)], snd);
        }
        snd.* = 0;
        return convertEmojiCp(emoji.mb_tbl_code2uni_sb1[@intCast(s - emoji.mb_tbl_code2uni_sb1_min)]);
    } else if (s >= emoji.mb_tbl_code2uni_sb2_min and s <= emoji.mb_tbl_code2uni_sb2_max) {
        snd.* = 0;
        return convertEmojiCp(emoji.mb_tbl_code2uni_sb2[@intCast(s - emoji.mb_tbl_code2uni_sb2_min)]);
    } else if (s >= emoji.mb_tbl_code2uni_sb3_min and s <= emoji.mb_tbl_code2uni_sb3_max) {
        if (s >= 0x2B02 and s <= 0x2B0B) return flag(nflags_sb[@intCast(s - 0x2B02)], snd);
        snd.* = 0;
        return convertEmojiCp(emoji.mb_tbl_code2uni_sb3[@intCast(s - emoji.mb_tbl_code2uni_sb3_min)]);
    }
    return 0;
}
