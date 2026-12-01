// port of the iso-2022 half of libmbfl's mbfilter_cjk.c (lines 134-4730):
// JIS, ISO-2022-JP and its KDDI/2004/MS variants, CP5022x, ISO-2022-KR,
// plus mb_convert_kana_codepoint which mb_convert_kana also uses. only the
// new-style converters; the legacy byte-at-a-time filters are left out
const std = @import("std");
const mbfl = @import("mbfl.zig");
const common = @import("cjk_common.zig");
const cjk = @import("tables/mbfilter_cjk_c.zig");
const jis = @import("tables/unicode_table_jis_h.zig");
const jis2004 = @import("tables/unicode_table_jis2004_h.zig");
const cp932 = @import("tables/unicode_table_cp932_ext_h.zig");
const emoji = @import("tables/emoji2uni_h.zig");
const uhc = @import("tables/unicode_table_uhc_h.zig");

const BAD = mbfl.BAD_INPUT;

// translit_kana_jisx0201_jisx0208.h
pub const MBFL_HAN2ZEN_ALL: u32 = 0x00001;
pub const MBFL_HAN2ZEN_ALPHA: u32 = 0x00002;
pub const MBFL_HAN2ZEN_NUMERIC: u32 = 0x00004;
pub const MBFL_HAN2ZEN_SPACE: u32 = 0x00008;
pub const MBFL_HAN2ZEN_KATAKANA: u32 = 0x00010;
pub const MBFL_HAN2ZEN_HIRAGANA: u32 = 0x00020;
pub const MBFL_HAN2ZEN_SPECIAL: u32 = 0x00040;
pub const MBFL_ZENKAKU_HIRA2KATA: u32 = 0x00080;

pub const MBFL_ZEN2HAN_ALL: u32 = 0x00100;
pub const MBFL_ZEN2HAN_ALPHA: u32 = 0x00200;
pub const MBFL_ZEN2HAN_NUMERIC: u32 = 0x00400;
pub const MBFL_ZEN2HAN_SPACE: u32 = 0x00800;
pub const MBFL_ZEN2HAN_KATAKANA: u32 = 0x01000;
pub const MBFL_ZEN2HAN_HIRAGANA: u32 = 0x02000;
pub const MBFL_ZEN2HAN_SPECIAL: u32 = 0x04000;
pub const MBFL_ZENKAKU_KATA2HIRA: u32 = 0x08000;

pub const MBFL_HAN2ZEN_GLUE: u32 = 0x10000;

// table bounds the headers compute with sizeof, as u32 so code points
// compare and subtract without casts
const jisx0208_ucs_table_size: u32 = jis.jisx0208_ucs_table.len;
const jisx0212_ucs_table_size: u32 = jis.jisx0212_ucs_table.len;
const ucs_a1_jis_table_min: u32 = @intCast(jis.ucs_a1_jis_table_min);
const ucs_a1_jis_table_max: u32 = 0x0000 + jis.ucs_a1_jis_table.len;
const ucs_a2_jis_table_min: u32 = @intCast(jis.ucs_a2_jis_table_min);
const ucs_a2_jis_table_max: u32 = 0x2000 + jis.ucs_a2_jis_table.len;
const ucs_i_jis_table_min: u32 = @intCast(jis.ucs_i_jis_table_min);
const ucs_i_jis_table_max: u32 = 0x4E00 + jis.ucs_i_jis_table.len;
const ucs_r_jis_table_min: u32 = 0xFF00;
const ucs_r_jis_table_max: u32 = 0xFF00 + jis.ucs_r_jis_table.len;

const cp932ext1_ucs_table_min: u32 = @intCast(cp932.cp932ext1_ucs_table_min);
const cp932ext1_ucs_table_max: u32 = (13 - 1) * 94 + cp932.cp932ext1_ucs_table.len;
const cp932ext2_ucs_table_min: u32 = @intCast(cp932.cp932ext2_ucs_table_min);
const cp932ext2_ucs_table_max: u32 = (89 - 1) * 94 + cp932.cp932ext2_ucs_table.len;
const cp932ext3_ucs_table_min: u32 = @intCast(cp932.cp932ext3_ucs_table_min);
const cp932ext3_ucs_table_max: u32 = (115 - 1) * 94 + cp932.cp932ext3_ucs_table.len;

const jisx0213_ucs_table_size: u32 = jis2004.jisx0213_ucs_table.len;
const jisx0213_u2_tbl_len: usize = jis2004.jisx0213_u2_key.len;
const jisx0213_u5_tbl_len: usize = jis2004.jisx0213_u5_jis_key.len;
const jisx0213_p2_ofst_len: usize = jis2004.jisx0213_p2_ofst.len;
const ucs_c1_jisx0213_tbl_len: usize = jis2004.ucs_c1_jisx0213_ofst.len;
const ucs_r2b_jisx0213_cmap_len: usize = jis2004.ucs_r2b_jisx0213_cmap_key.len;
const ucs_c1_jisx0213_min: u32 = @intCast(jis2004.ucs_c1_jisx0213_min);
const ucs_c1_jisx0213_max: u32 = @intCast(jis2004.ucs_c1_jisx0213_max);
const jisx0213_u5_tbl_min: u32 = @intCast(jis2004.jisx0213_u5_tbl_min);
const jisx0213_u5_tbl_max: u32 = @intCast(jis2004.jisx0213_u5_tbl_max);
const uni2jis_tbl = [_][]const u16{
    &jis2004.ucs_a1_jisx0213_table,
    &jis2004.ucs_hk_jisx0213_table,
    &jis2004.ucs_i_jisx0213_table,
    &jis2004.ucs_r_jisx0213_table,
    &jis2004.ucs_r2_jisx0213_table,
};
const uni2jis_tbl_len: usize = jis2004.uni2jis_tbl_range.len;

const mb_tbl_uni_kddi2code2_min: u32 = @intCast(emoji.mb_tbl_uni_kddi2code2_min);
const mb_tbl_uni_kddi2code2_max: u32 = @intCast(emoji.mb_tbl_uni_kddi2code2_max);
const mb_tbl_uni_kddi2code2_len: usize = emoji.mb_tbl_uni_kddi2code2_key.len;
const mb_tbl_uni_kddi2code3_min: u32 = @intCast(emoji.mb_tbl_uni_kddi2code3_min);
const mb_tbl_uni_kddi2code3_max: u32 = @intCast(emoji.mb_tbl_uni_kddi2code3_max);
const mb_tbl_uni_kddi2code3_len: usize = emoji.mb_tbl_uni_kddi2code3_key.len;
const mb_tbl_uni_kddi2code5_min: u32 = @intCast(emoji.mb_tbl_uni_kddi2code5_min);
const mb_tbl_uni_kddi2code5_max: u32 = @intCast(emoji.mb_tbl_uni_kddi2code5_max);
const mb_tbl_uni_kddi2code5_len: usize = emoji.mb_tbl_uni_kddi2code5_key.len;

const ucs_a1_uhc_table_min: u32 = @intCast(uhc.ucs_a1_uhc_table_min);
const ucs_a1_uhc_table_max: u32 = 0x0000 + uhc.ucs_a1_uhc_table.len;
const ucs_a2_uhc_table_min: u32 = @intCast(uhc.ucs_a2_uhc_table_min);
const ucs_a2_uhc_table_max: u32 = 0x2000 + uhc.ucs_a2_uhc_table.len;
const ucs_a3_uhc_table_min: u32 = @intCast(uhc.ucs_a3_uhc_table_min);
const ucs_a3_uhc_table_max: u32 = 0x2f00 + uhc.ucs_a3_uhc_table.len;
const ucs_i_uhc_table_min: u32 = @intCast(uhc.ucs_i_uhc_table_min);
const ucs_i_uhc_table_max: u32 = 0x4d00 + uhc.ucs_i_uhc_table.len;
const ucs_s_uhc_table_min: u32 = @intCast(uhc.ucs_s_uhc_table_min);
const ucs_s_uhc_table_max: u32 = 0xab00 + uhc.ucs_s_uhc_table.len;
const ucs_r1_uhc_table_min: u32 = @intCast(uhc.ucs_r1_uhc_table_min);
const ucs_r1_uhc_table_max: u32 = 0xf800 + uhc.ucs_r1_uhc_table.len;
const ucs_r2_uhc_table_min: u32 = @intCast(uhc.ucs_r2_uhc_table_min);
const ucs_r2_uhc_table_max: u32 = 0xff00 + uhc.ucs_r2_uhc_table.len;
const uhc1_ucs_table_size: u32 = uhc.uhc1_ucs_table.len;
const uhc3_ucs_table_size: u32 = uhc.uhc3_ucs_table.len;

inline fn nflags(c: u8) u32 {
    return common.nflags(c);
}

// iso-2022-jp, jis, cp5022x states (the C file #defines these per section)
const JP_ASCII: u32 = 0;
const JP_JISX_0201_LATIN: u32 = 1;
const JP_JISX_0201_KANA: u32 = 2;
const JP_JISX_0208: u32 = 3;
const JP_JISX_0212: u32 = 4;
const JP_JISX_0201_KANA_SO: u32 = 5;

fn mb_iso2022jp_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    std.debug.assert(buf.len >= 3);
    const src = in.*;
    var p: usize = 0;
    const e = src.len;
    var out: usize = 0;
    const limit = buf.len;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c == 0x1B) {
            // escape sequence
            if ((e - p) < 2) {
                buf[out] = BAD;
                out += 1;
                if (p != e and (src[p] == '$' or src[p] == '('))
                    p += 1;
                continue;
            }

            const c2 = src[p];
            p += 1;
            if (c2 == '$') {
                const c3 = src[p];
                p += 1;
                if (c3 == '@' or c3 == 'B') {
                    state.* = JP_JISX_0208;
                } else if (c3 == '(') {
                    if (p == e) {
                        buf[out] = BAD;
                        out += 1;
                        break;
                    }
                    const c4 = src[p];
                    p += 1;
                    if (c4 == '@' or c4 == 'B') {
                        state.* = JP_JISX_0208;
                    } else if (c4 == 'D') {
                        state.* = JP_JISX_0212;
                    } else {
                        if ((limit - out) < 3) {
                            p -= 4;
                            break;
                        }
                        buf[out] = BAD;
                        buf[out + 1] = '$';
                        buf[out + 2] = '(';
                        out += 3;
                        p -= 1;
                    }
                } else {
                    if ((limit - out) < 2) {
                        p -= 3;
                        break;
                    }
                    buf[out] = BAD;
                    buf[out + 1] = '$';
                    out += 2;
                    p -= 1;
                }
            } else if (c2 == '(') {
                const c3 = src[p];
                p += 1;
                if (c3 == 'B' or c3 == 'H') {
                    state.* = JP_ASCII;
                } else if (c3 == 'J') {
                    state.* = JP_JISX_0201_LATIN;
                } else if (c3 == 'I') {
                    state.* = JP_JISX_0201_KANA;
                } else {
                    if ((limit - out) < 2) {
                        p -= 3;
                        break;
                    }
                    buf[out] = BAD;
                    buf[out + 1] = '(';
                    out += 2;
                    p -= 1;
                }
            } else {
                buf[out] = BAD;
                out += 1;
                p -= 1;
            }
        } else if (c == 0xE) {
            // kana in; meant for jis-7/8, but iso-2022-jp accepts it too
            state.* = JP_JISX_0201_KANA;
        } else if (c == 0xF) {
            // kana out
            state.* = JP_ASCII;
        } else if (state.* == JP_JISX_0201_LATIN and c == 0x5C) { // yen sign
            buf[out] = 0xA5;
            out += 1;
        } else if (state.* == JP_JISX_0201_LATIN and c == 0x7E) { // over line
            buf[out] = 0x203E;
            out += 1;
        } else if (state.* == JP_JISX_0201_KANA and c > 0x20 and c < 0x60) {
            buf[out] = 0xFF40 + @as(u32, c);
            out += 1;
        } else if (state.* >= JP_JISX_0208 and c > 0x20 and c < 0x7F) {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            if (c2 > 0x20 and c2 < 0x7F) {
                const s: u32 = (@as(u32, c) - 0x21) * 94 + c2 - 0x21;
                var w: u32 = 0;
                if (state.* == JP_JISX_0208) {
                    if (s < jisx0208_ucs_table_size) {
                        w = jis.jisx0208_ucs_table[s];
                    }
                    if (w == 0) {
                        w = BAD;
                    }
                } else {
                    if (s < jisx0212_ucs_table_size) {
                        w = jis.jisx0212_ucs_table[s];
                    }
                    if (w == 0) {
                        w = BAD;
                    }
                }
                buf[out] = w;
                out += 1;
            } else {
                buf[out] = BAD;
                out += 1;
            }
        } else if (c < 0x80) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            // gr-invoked kana: jis8 sets the high bit instead of shifting
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

fn mb_wchar_to_iso2022jp(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
            s = jis.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
        } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
            s = jis.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
        } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
            s = jis.ucs_i_jis_table[w - ucs_i_jis_table_min];
        } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
            s = jis.ucs_r_jis_table[w - ucs_r_jis_table_min];
        }

        if (s == 0) {
            if (w == 0xA5) { // yen sign
                s = 0x1005C;
            } else if (w == 0xFF3C) { // fullwidth reverse solidus
                s = 0x2140;
            } else if (w == 0x2225) { // parallel to
                s = 0x2142;
            } else if (w == 0xFF0D) { // fullwidth hyphen-minus
                s = 0x215D;
            } else if (w == 0xFFE0) { // fullwidth cent sign
                s = 0x2171;
            } else if (w == 0xFFE1) { // fullwidth pound sign
                s = 0x2172;
            } else if (w == 0xFFE2) { // fullwidth not sign
                s = 0x224C;
            } else if (w != 0) {
                try buf.illegal(w, &mb_wchar_to_iso2022jp);
                continue;
            }
        } else if ((s >= 0x80 and s < 0x2121) or (s > 0x8080)) {
            try buf.illegal(w, &mb_wchar_to_iso2022jp);
            continue;
        }

        if (s < 0x80) { // ascii
            if (buf.state != JP_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = JP_ASCII;
            }
            try buf.add(s);
        } else if (s < 0x8080) { // jis x 0208
            if (buf.state != JP_JISX_0208) {
                try buf.add3(0x1B, '$', 'B');
                buf.state = JP_JISX_0208;
            }
            try buf.add2((s >> 8) & 0x7F, s & 0x7F);
        } else if (s < 0x10000) { // jis x 0212
            if (buf.state != JP_JISX_0212) {
                try buf.add4(0x1B, '$', '(', 'D');
                buf.state = JP_JISX_0212;
            }
            try buf.add2((s >> 8) & 0x7F, s & 0x7F);
        } else { // jis x 0201 latin
            if (buf.state != JP_JISX_0201_LATIN) {
                try buf.add3(0x1B, '(', 'J');
                buf.state = JP_JISX_0201_LATIN;
            }
            try buf.add(s & 0x7F);
        }
    }

    if (end and buf.state != JP_ASCII) {
        try buf.add3(0x1B, '(', 'B');
    }
}

fn mb_wchar_to_jis(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
            s = jis.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
        } else if (w == 0x203E) { // overline
            s = 0x1007E; // jisx 0201 overline
        } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
            s = jis.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
        } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
            s = jis.ucs_i_jis_table[w - ucs_i_jis_table_min];
        } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
            s = jis.ucs_r_jis_table[w - ucs_r_jis_table_min];
        }

        if (s == 0) {
            if (w == 0xA5) { // yen sign
                s = 0x1005C;
            } else if (w == 0xFF3C) { // fullwidth reverse solidus
                s = 0x2140;
            } else if (w == 0x2225) { // parallel to
                s = 0x2142;
            } else if (w == 0xFF0D) { // fullwidth hyphen-minus
                s = 0x215D;
            } else if (w == 0xFFE0) { // fullwidth cent sign
                s = 0x2171;
            } else if (w == 0xFFE1) { // fullwidth pound sign
                s = 0x2172;
            } else if (w == 0xFFE2) { // fullwidth not sign
                s = 0x224C;
            } else if (w != 0) {
                // php reports with the iso-2022-jp converter here too
                try buf.illegal(w, &mb_wchar_to_iso2022jp);
                continue;
            }
        }

        if (s < 0x80) { // ascii
            if (buf.state != JP_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = JP_ASCII;
            }
            try buf.add(s);
        } else if (s >= 0xA1 and s <= 0xDF) {
            if (buf.state != JP_JISX_0201_KANA) {
                try buf.add3(0x1B, '(', 'I');
                buf.state = JP_JISX_0201_KANA;
            }
            try buf.add(s & 0x7F);
        } else if (s < 0x8080) { // jis x 0208
            if (buf.state != JP_JISX_0208) {
                try buf.add3(0x1B, '$', 'B');
                buf.state = JP_JISX_0208;
            }
            try buf.add2((s >> 8) & 0x7F, s & 0x7F);
        } else if (s < 0x10000) { // jis x 0212
            if (buf.state != JP_JISX_0212) {
                try buf.add4(0x1B, '$', '(', 'D');
                buf.state = JP_JISX_0212;
            }
            try buf.add2((s >> 8) & 0x7F, s & 0x7F);
        } else { // jis x 0201 latin
            if (buf.state != JP_JISX_0201_LATIN) {
                try buf.add3(0x1B, '(', 'J');
                buf.state = JP_JISX_0201_LATIN;
            }
            try buf.add(s & 0x7F);
        }
    }

    if (end and buf.state != JP_ASCII) {
        try buf.add3(0x1B, '(', 'B');
    }
}

fn mb_check_jis(in: []const u8) bool {
    var p: usize = 0;
    const e = in.len;
    var state: u32 = JP_ASCII;

    while (p < e) {
        const c = in[p];
        p += 1;
        if (c == 0x1B) {
            // escape sequence
            if (state == JP_JISX_0201_KANA_SO) {
                return false;
            }
            if ((e - p) < 2) {
                return false;
            }
            const c2 = in[p];
            p += 1;
            if (c2 == '$') {
                const c3 = in[p];
                p += 1;
                if (c3 == '@' or c3 == 'B') {
                    state = JP_JISX_0208;
                } else if (c3 == '(') {
                    if (p == e) {
                        return false;
                    }
                    const c4 = in[p];
                    p += 1;
                    if (c4 == '@' or c4 == 'B') {
                        state = JP_JISX_0208;
                    } else if (c4 == 'D') {
                        state = JP_JISX_0212;
                    } else {
                        return false;
                    }
                } else {
                    return false;
                }
            } else if (c2 == '(') {
                const c3 = in[p];
                p += 1;
                // esc ( H means ascii for historical reasons (php-src pull 10828)
                if (c3 == 'B' or c3 == 'H') {
                    state = JP_ASCII;
                } else if (c3 == 'J') {
                    state = JP_JISX_0201_LATIN;
                } else if (c3 == 'I') {
                    state = JP_JISX_0201_KANA;
                } else {
                    return false;
                }
            } else {
                return false;
            }
        } else if (c == 0xE) {
            // kana in
            if (state != JP_ASCII) {
                return false;
            }
            state = JP_JISX_0201_KANA_SO;
        } else if (c == 0xF) {
            // kana out
            if (state != JP_JISX_0201_KANA_SO) {
                return false;
            }
            state = JP_ASCII;
        } else if ((state == JP_JISX_0208 or state == JP_JISX_0212) and (c > 0x20 and c < 0x7F)) {
            if (p == e) {
                return false;
            }
            const c2 = in[p];
            p += 1;
            if (c2 > 0x20 and c2 < 0x7F) {
                const s: u32 = (@as(u32, c) - 0x21) * 94 + c2 - 0x21;
                if (state == JP_JISX_0208) {
                    if (s < jisx0208_ucs_table_size and jis.jisx0208_ucs_table[s] != 0) {
                        continue;
                    }
                } else {
                    if (s < jisx0212_ucs_table_size and jis.jisx0212_ucs_table[s] != 0) {
                        continue;
                    }
                }
                return false;
            } else {
                return false;
            }
        } else if (c < 0x80) {
            continue;
        } else if (c >= 0xA1 and c <= 0xDF) {
            // gr-invoked kana
            continue;
        } else {
            return false;
        }
    }

    return state == JP_ASCII;
}

fn mb_check_iso2022jp(in: []const u8) bool {
    var p: usize = 0;
    const e = in.len;
    var state: u32 = JP_ASCII;

    while (p < e) {
        const c = in[p];
        p += 1;
        if (c == 0x1B) {
            // escape sequence
            if ((e - p) < 2) {
                return false;
            }
            const c2 = in[p];
            p += 1;
            if (c2 == '$') {
                const c3 = in[p];
                p += 1;
                if (c3 == '@' or c3 == 'B') {
                    state = JP_JISX_0208;
                } else {
                    return false;
                }
            } else if (c2 == '(') {
                const c3 = in[p];
                p += 1;
                if (c3 == 'B') {
                    state = JP_ASCII;
                } else if (c3 == 'J') {
                    state = JP_JISX_0201_LATIN;
                } else {
                    return false;
                }
            } else {
                return false;
            }
        } else if (c == 0xE or c == 0xF) {
            // kana in/out isn't iso-2022-jp
            return false;
        } else if (state == JP_JISX_0208 and (c > 0x20 and c < 0x7F)) {
            if (p == e) {
                return false;
            }
            const c2 = in[p];
            p += 1;
            if (c2 > 0x20 and c2 < 0x7F) {
                const s: u32 = (@as(u32, c) - 0x21) * 94 + c2 - 0x21;
                if (s < jisx0208_ucs_table_size and jis.jisx0208_ucs_table[s] != 0) {
                    continue;
                }
                return false;
            } else {
                return false;
            }
        } else if (c < 0x80) {
            continue;
        } else {
            return false;
        }
    }

    return state == JP_ASCII;
}

// iso-2022-jp-kddi states
const K_ASCII: u32 = 0;
const K_JISX0201_KANA: u32 = 0x20;
const K_JISX0208_KANJI: u32 = 0x80;

fn mb_iso2022jp_kddi_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const src = in.*;
    var p: usize = 0;
    const e = src.len;
    var out: usize = 0;
    // one slot is kept back for a flag emoji's second code point
    const limit = buf.len - 1;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c == 0x1B) {
            if ((e - p) < 2) {
                p = e;
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            const c3 = src[p + 1];
            p += 2;

            if (c2 == '$') {
                if (c3 == '@' or c3 == 'B') {
                    state.* = K_JISX0208_KANJI;
                } else if (c3 == '(') {
                    if (p == e) {
                        buf[out] = BAD;
                        out += 1;
                        break;
                    }
                    const c4 = src[p];
                    p += 1;

                    if (c4 == '@' or c4 == 'B') {
                        state.* = K_JISX0208_KANJI;
                    } else {
                        buf[out] = BAD;
                        out += 1;
                    }
                } else {
                    buf[out] = BAD;
                    out += 1;
                }
            } else if (c2 == '(') {
                if (c3 == 'B' or c3 == 'J') {
                    state.* = K_ASCII;
                } else if (c3 == 'I') {
                    state.* = K_JISX0201_KANA;
                } else {
                    buf[out] = BAD;
                    out += 1;
                }
            } else {
                p -= 1;
                buf[out] = BAD;
                out += 1;
            }
        } else if (state.* == K_JISX0201_KANA and c >= 0x21 and c <= 0x5F) {
            buf[out] = 0xFF40 + @as(u32, c);
            out += 1;
        } else if (state.* == K_JISX0208_KANJI and c >= 0x21 and c <= 0x7F) {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;

            if (c2 >= 0x21 and c2 <= 0x7E) {
                var s: u32 = ((@as(u32, c) - 0x21) * 94) + c2 - 0x21;
                var w: u32 = 0;

                if (s <= 137) {
                    if (s == 31) {
                        w = 0xFF3C; // fullwidth reverse solidus
                    } else if (s == 32) {
                        w = 0xFF5E; // fullwidth tilde
                    } else if (s == 33) {
                        w = 0x2225; // parallel to
                    } else if (s == 60) {
                        w = 0xFF0D; // fullwidth hyphen-minus
                    } else if (s == 80) {
                        w = 0xFFE0; // fullwidth cent sign
                    } else if (s == 81) {
                        w = 0xFFE1; // fullwidth pound sign
                    } else if (s == 137) {
                        w = 0xFFE2; // fullwidth not sign
                    }
                }

                if (s >= (84 * 94) and s < (91 * 94)) {
                    var snd: i32 = 0;
                    s += 22 * 94;
                    w = @bitCast(common.sjisEmojiKddi2unicode(@intCast(s), &snd));
                    if (w != 0 and snd != 0) {
                        buf[out] = @bitCast(snd);
                        out += 1;
                    }
                }

                if (w == 0) {
                    if (s >= cp932ext1_ucs_table_min and s < cp932ext1_ucs_table_max) {
                        w = cp932.cp932ext1_ucs_table[s - cp932ext1_ucs_table_min];
                    } else if (s < jisx0208_ucs_table_size) {
                        w = jis.jisx0208_ucs_table[s];
                    }
                }

                buf[out] = if (w != 0) w else BAD;
                out += 1;
            } else {
                buf[out] = BAD;
                out += 1;
            }
        } else if (c <= 0x7F) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

// a kddi emoji's (ku*94)+ten code as iso-2022-jp bytes
inline fn kddiEmojiToJis(s1: u32) u32 {
    return ((((s1 / 94) + 0x21) << 8) +% ((s1 % 94) + 0x21)) -% 0x1600;
}

fn mb_wchar_to_iso2022jp_kddi(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var i: usize = 0;
    var len: usize = in.len;

    while (len != 0) {
        len -= 1;
        const w = in[i];
        i += 1;
        var s: u32 = 0;

        if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
            s = jis.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
        } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
            s = jis.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
        } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
            s = jis.ucs_i_jis_table[w - ucs_i_jis_table_min];
        } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
            s = jis.ucs_r_jis_table[w - ucs_r_jis_table_min];
        }

        if (s == 0) {
            if (w == 0xA5) { // yen sign
                s = 0x216F; // fullwidth yen sign
            } else if (w == 0xFF3C) { // fullwidth reverse solidus
                s = 0x2140;
            } else if (w == 0x2225) { // parallel to
                s = 0x2142;
            } else if (w == 0xFF0D) { // fullwidth hyphen-minus
                s = 0x215D;
            } else if (w == 0xFFE0) { // fullwidth cent sign
                s = 0x2171;
            } else if (w == 0xFFE1) { // fullwidth pound sign
                s = 0x2172;
            } else if (w == 0xFFE2) { // fullwidth not sign
                s = 0x224C;
            }
        }

        if ((w == '#' or (w >= '0' and w <= '9')) and len != 0) {
            const w2 = in[i];
            i += 1;
            len -= 1;

            if (w2 == 0x20E3) {
                var s1: u32 = 0;
                if (w == '#') {
                    s1 = 0x25BC;
                } else if (w == '0') {
                    s1 = 0x2830;
                } else { // '1'-'9'
                    s1 = 0x27A6 + (w - '1');
                }
                s = kddiEmojiToJis(s1);
            } else {
                i -= 1;
                len += 1;
            }
        } else if (w >= nflags('C') and w <= nflags('U') and len != 0) { // C for CN, U for US
            const w2 = in[i];
            i += 1;
            len -= 1;

            found_flag_emoji: {
                if (w2 >= nflags('B') and w2 <= nflags('U')) { // B for GB, U for RU
                    for (common.nflags_s, 0..) |country, idx| {
                        if (w == nflags(country[0]) and w2 == nflags(country[1])) {
                            const s1: u32 = @intCast(common.nflags_code_kddi[idx]);
                            s = kddiEmojiToJis(s1);
                            break :found_flag_emoji;
                        }
                    }
                }

                i -= 1;
                len += 1;
            }
        }

        if (w == 0xA9) { // copyright sign
            s = kddiEmojiToJis(0x27DC);
        } else if (w == 0xAE) { // registered sign
            s = kddiEmojiToJis(0x27DD);
        } else if (w >= mb_tbl_uni_kddi2code2_min and w <= mb_tbl_uni_kddi2code2_max) {
            const k = common.bisecSrch2(w, &emoji.mb_tbl_uni_kddi2code2_key, mb_tbl_uni_kddi2code2_len);
            if (k >= 0) {
                s = kddiEmojiToJis(emoji.mb_tbl_uni_kddi2code2_value[@intCast(k)]);
            }
        } else if (w >= mb_tbl_uni_kddi2code3_min and w <= mb_tbl_uni_kddi2code3_max) {
            const k = common.bisecSrch2(@as(i64, w) - 0x10000, &emoji.mb_tbl_uni_kddi2code3_key, mb_tbl_uni_kddi2code3_len);
            if (k >= 0) {
                s = kddiEmojiToJis(emoji.mb_tbl_uni_kddi2code3_value[@intCast(k)]);
            }
        } else if (w >= mb_tbl_uni_kddi2code5_min and w <= mb_tbl_uni_kddi2code5_max) {
            const k = common.bisecSrch2(@as(i64, w) - 0xF0000, &emoji.mb_tbl_uni_kddi2code5_key, mb_tbl_uni_kddi2code5_len);
            if (k >= 0) {
                s = kddiEmojiToJis(emoji.mb_tbl_uni_kddi2code5_val[@intCast(k)]);
            }
        }

        if (s == 0 or s >= 0xA1A1) {
            s = 0;
            var j: u32 = 0;
            while (j < cp932ext1_ucs_table_max - cp932ext1_ucs_table_min) : (j += 1) {
                if (w == cp932.cp932ext1_ucs_table[j]) {
                    s = (((j / 94) + 0x2D) << 8) + (j % 94) + 0x21;
                    break;
                }
            }
            if (w == 0)
                s = 0;
        }

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_iso2022jp_kddi);
        } else if (s <= 0x7F) {
            if (buf.state != K_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = K_ASCII;
            }
            try buf.add(s);
        } else if (s >= 0xA1 and s <= 0xDF) {
            if (buf.state != K_JISX0201_KANA) {
                try buf.add3(0x1B, '(', 'I');
                buf.state = K_JISX0201_KANA;
            }
            try buf.add(s & 0x7F);
        } else if (s <= 0x7E7E) {
            if (buf.state != K_JISX0208_KANJI) {
                try buf.add3(0x1B, '$', 'B');
                buf.state = K_JISX0208_KANJI;
            }
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_iso2022jp_kddi);
        }
    }

    if (end and buf.state != K_ASCII) {
        try buf.add3(0x1B, '(', 'B');
    }
}

// iso-2022-jp-2004 states
const J4_ASCII: u32 = 0;
const J4_JISX0208: u32 = 1;
const J4_JISX0213_PLANE1: u32 = 2;
const J4_JISX0213_PLANE2: u32 = 3;

fn mb_iso2022jp2004_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const src = in.*;
    var p: usize = 0;
    const e = src.len;
    var out: usize = 0;
    // combining sequences emit two code points
    const limit = buf.len - 1;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c <= 0x7F) {
            if (c == 0x1B) {
                if ((e - p) < 2) {
                    buf[out] = BAD;
                    out += 1;
                    p = e;
                    break;
                }
                const c2 = src[p];
                const c3 = src[p + 1];
                p += 2;
                if (c2 == '$') {
                    if (c3 == 'B') {
                        state.* = J4_JISX0208;
                    } else if (c3 == '(') {
                        if (p == e) {
                            buf[out] = BAD;
                            out += 1;
                            break;
                        }
                        const c4 = src[p];
                        p += 1;
                        if (c4 == 'Q') {
                            state.* = J4_JISX0213_PLANE1;
                        } else if (c4 == 'P') {
                            state.* = J4_JISX0213_PLANE2;
                        } else {
                            buf[out] = BAD;
                            out += 1;
                        }
                    } else {
                        buf[out] = BAD;
                        out += 1;
                    }
                } else if (c2 == '(') {
                    if (c3 == 'B') {
                        state.* = J4_ASCII;
                    } else {
                        buf[out] = BAD;
                        out += 1;
                    }
                } else {
                    p -= 1;
                    buf[out] = BAD;
                    out += 1;
                }
            } else if (state.* >= J4_JISX0208 and c > 0x20 and c < 0x7F) {
                if (p == e) {
                    buf[out] = BAD;
                    out += 1;
                    break;
                }
                const c2 = src[p];
                p += 1;
                if (c2 < 0x21 or c2 > 0x7E) {
                    buf[out] = BAD;
                    out += 1;
                    continue;
                }

                if (state.* == J4_JISX0213_PLANE1) {
                    var w1: u32 = (@as(u32, c) << 8) | c2;

                    // combining characters
                    if ((w1 >= 0x2477 and w1 <= 0x2479) or (w1 >= 0x2479 and w1 <= 0x247B) or (w1 >= 0x2577 and w1 <= 0x257E) or w1 == 0x2678 or w1 == 0x2B44 or (w1 >= 0x2B48 and w1 <= 0x2B4F) or (w1 >= 0x2B65 and w1 <= 0x2B66)) {
                        const k = common.bisecSrch2(w1, &jis2004.jisx0213_u2_key, jisx0213_u2_tbl_len);
                        if (k >= 0) {
                            const ku: usize = @intCast(k);
                            buf[out] = jis2004.jisx0213_u2_tbl[2 * ku];
                            buf[out + 1] = jis2004.jisx0213_u2_tbl[2 * ku + 1];
                            out += 2;
                            continue;
                        }
                    }

                    // bmp
                    var w: u32 = 0;
                    w1 = (@as(u32, c) - 0x21) * 94 + c2 - 0x21;
                    if (w1 < jisx0213_ucs_table_size) {
                        w = jis2004.jisx0213_ucs_table[w1];
                    }

                    // cjk unified ideographs ext b (u+2xxxx)
                    if (w == 0) {
                        const k = common.bisecSrch2(w1, &jis2004.jisx0213_jis_u5_key, jisx0213_u5_tbl_len);
                        if (k >= 0) {
                            w = @as(u32, jis2004.jisx0213_jis_u5_tbl[@intCast(k)]) + 0x20000;
                        }
                    }

                    buf[out] = if (w != 0) w else BAD;
                    out += 1;
                } else if (state.* == J4_JISX0213_PLANE2) {
                    const s1: u32 = @as(u32, c) - 0x21;
                    const s2: u32 = @as(u32, c2) - 0x21;

                    if (((s1 <= 4 and s1 != 1) or s1 == 7 or (s1 >= 11 and s1 <= 14) or (s1 >= 77 and s1 < 94)) and s2 < 94) {
                        var k: i64 = 0;
                        while (k < jisx0213_p2_ofst_len) : (k += 1) {
                            if (s1 == jis2004.jisx0213_p2_ofst[@intCast(k)]) {
                                break;
                            }
                        }
                        k -= jis2004.jisx0213_p2_ofst[@intCast(k)];

                        // japanese chars in the bmp
                        const s: u32 = @intCast((@as(i64, s1) + 94 + k) * 94 + s2);
                        std.debug.assert(s < jisx0213_ucs_table_size);
                        var w: u32 = jis2004.jisx0213_ucs_table[s];

                        // japanese chars in cjk unified ideographs ext b (u+2xxxx)
                        if (w == 0) {
                            const kk = common.bisecSrch2(s, &jis2004.jisx0213_jis_u5_key, jisx0213_u5_tbl_len);
                            if (kk >= 0) {
                                w = @as(u32, jis2004.jisx0213_jis_u5_tbl[@intCast(kk)]) + 0x20000;
                            }
                        }

                        buf[out] = if (w != 0) w else BAD;
                        out += 1;
                    } else {
                        buf[out] = BAD;
                        out += 1;
                    }
                } else { // jis x 0208
                    const s: u32 = (@as(u32, c) - 0x21) * 94 + c2 - 0x21;
                    var w: u32 = 0;
                    if (s < jisx0208_ucs_table_size) {
                        w = jis.jisx0208_ucs_table[s];
                    }
                    buf[out] = if (w != 0) w else BAD;
                    out += 1;
                }
            } else {
                buf[out] = c;
                out += 1;
            }
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

fn mb_wchar_to_iso2022jp2004(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var i: usize = 0;
    var len: usize = in.len;
    var w: u32 = 0;
    // a code point that may combine with the next one was held back in
    // bits 8-15 of the state on the previous call
    var reprocess = false;
    if (buf.state & 0xFF00 != 0) {
        const k: usize = (buf.state >> 8) - 1;
        w = jis2004.jisx0213_u2_tbl[2 * k];
        buf.state &= 0xFF;
        reprocess = true;
    }

    while (true) {
        if (reprocess) {
            reprocess = false;
        } else {
            if (len == 0) break;
            len -= 1;
            w = in[i];
            i += 1;
        }
        var s: u32 = 0;

        if (w == 0xE6 or (w >= 0x254 and w <= 0x2E9) or (w >= 0x304B and w <= 0x3053) or (w >= 0x30AB and w <= 0x30C8) or w == 0x31F7) {
            var k: usize = 0;
            while (k < jisx0213_u2_tbl_len) : (k += 1) {
                if (w == jis2004.jisx0213_u2_tbl[2 * k]) {
                    if (len == 0) {
                        if (!end) {
                            buf.state |= @as(u32, @intCast(k + 1)) << 8;
                            return;
                        }
                    } else {
                        const w2 = in[i];
                        i += 1;
                        len -= 1;
                        if ((w == 0x254 or w == 0x28C or w == 0x259 or w == 0x25A) and w2 == 0x301) {
                            k += 1;
                        }
                        if (w2 == jis2004.jisx0213_u2_tbl[2 * k + 1]) {
                            s = jis2004.jisx0213_u2_key[k];
                            break;
                        }
                        i -= 1;
                        len += 1;
                    }

                    s = jis2004.jisx0213_u2_fb_tbl[k];
                    break;
                }
            }
        }

        // major japanese chars: u+4e00-u+9fff
        if (s == 0) {
            var k: usize = 0;
            while (k < uni2jis_tbl_len) : (k += 1) {
                const lo: u32 = @intCast(jis2004.uni2jis_tbl_range[k][0]);
                const hi: u32 = @intCast(jis2004.uni2jis_tbl_range[k][1]);
                if (w >= lo and w <= hi) {
                    s = uni2jis_tbl[k][w - lo];
                    break;
                }
            }
        }

        // compressed mapping area: u+1e00-u+4dbf
        if (s == 0 and w >= ucs_c1_jisx0213_min and w <= ucs_c1_jisx0213_max) {
            const k = common.bisecSrch(w, &jis2004.ucs_c1_jisx0213_tbl, ucs_c1_jisx0213_tbl_len);
            if (k >= 0) {
                const ku: usize = @intCast(k);
                s = @as(u32, jis2004.ucs_c1_jisx0213_ofst[ku]) +% w -% jis2004.ucs_c1_jisx0213_tbl[2 * ku];
            }
        }

        // cjk unified ideographs ext b (u+2xxxx)
        if (s == 0 and w >= jisx0213_u5_tbl_min and w <= jisx0213_u5_tbl_max) {
            const k = common.bisecSrch2(@as(i64, w) - 0x20000, &jis2004.jisx0213_u5_jis_key, jisx0213_u5_tbl_len);
            if (k >= 0) {
                s = jis2004.jisx0213_u5_jis_tbl[@intCast(k)];
            }
        }

        if (s == 0) {
            // cjk compatibility forms: u+fe30-u+fe4f
            if (w == 0xFE45) {
                s = 0x233E;
            } else if (w == 0xFE46) {
                s = 0x233D;
            } else if (w >= 0xF91D and w <= 0xF9DC) {
                // cjk compatibility ideographs: u+f900-u+f92a
                const k = common.bisecSrch2(w, &jis2004.ucs_r2b_jisx0213_cmap_key, ucs_r2b_jisx0213_cmap_len);
                if (k >= 0) {
                    s = jis2004.ucs_r2b_jisx0213_cmap_val[@intCast(k)];
                }
            }
        }

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_iso2022jp2004);
        } else if (s <= 0x7F) {
            if (buf.state != J4_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = J4_ASCII;
            }
            try buf.add(s);
        } else if (s <= 0xFF) {
            try buf.illegal(w, &mb_wchar_to_iso2022jp2004);
        } else if (s <= 0x7EFF) {
            if (buf.state != J4_JISX0213_PLANE1) {
                try buf.add4(0x1B, '$', '(', 'Q');
                buf.state = J4_JISX0213_PLANE1;
            }
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        } else {
            if (buf.state != J4_JISX0213_PLANE2) {
                try buf.add4(0x1B, '$', '(', 'P');
                buf.state = J4_JISX0213_PLANE2;
            }
            const s2: u32 = s & 0xFF;
            const k: usize = @intCast(@as(i32, @intCast((s >> 8) & 0xFF)) - 0x7F);
            std.debug.assert(k < jisx0213_p2_ofst_len);
            s = @as(u32, jis2004.jisx0213_p2_ofst[k]) + 0x21;
            try buf.add2(s, s2);
        }
    }

    if (end and buf.state != J4_ASCII) {
        try buf.add3(0x1B, '(', 'B');
    }
}

// Apply various transforms to an input code point, such as converting
// halfwidth katakana to fullwidth katakana. `mode` is a bitfield of the
// MBFL_HAN2ZEN_* / MBFL_ZEN2HAN_* flags and must not ask for transforms
// that cancel each other out.
//
// Successive code points may merge into one (that is what `next` is for);
// if `next` is consumed, `consumed.*` is set to true and is otherwise left
// alone. Pass 0 for `next` when there is no following code point. One code
// point may also become two, with the second stored in `second.*`.
//
// Returns the resulting code point, or `c` unchanged if no transform applies.
pub fn mb_convert_kana_codepoint(c: u32, next: u32, consumed: *bool, second: *u32, mode: u32) u32 {
    if ((mode & MBFL_HAN2ZEN_ALL) != 0 and c >= 0x21 and c <= 0x7D and c != '"' and c != '\'' and c != '\\') {
        return c + 0xFEE0;
    }
    if ((mode & MBFL_HAN2ZEN_ALPHA) != 0 and ((c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z'))) {
        return c + 0xFEE0;
    }
    if ((mode & MBFL_HAN2ZEN_NUMERIC) != 0 and c >= '0' and c <= '9') {
        return c + 0xFEE0;
    }
    if ((mode & MBFL_HAN2ZEN_SPACE) != 0 and c == ' ') {
        return 0x3000;
    }

    if ((mode & (MBFL_HAN2ZEN_KATAKANA | MBFL_HAN2ZEN_HIRAGANA)) != 0) {
        // all hankaku kana become either zenkaku katakana or zenkaku hiragana
        if ((mode & MBFL_HAN2ZEN_KATAKANA) != 0 and (mode & MBFL_HAN2ZEN_GLUE) != 0) {
            if (c >= 0xFF61 and c <= 0xFF9F) {
                const n: u32 = c - 0xFF60;

                if (next >= 0xFF61 and next <= 0xFF9F) {
                    if (next == 0xFF9E and ((n >= 22 and n <= 36) or (n >= 42 and n <= 46))) {
                        consumed.* = true;
                        return 0x3001 + @as(u32, cjk.hankana2zenkana_table[n]);
                    }
                    if (next == 0xFF9E and n == 19) {
                        consumed.* = true;
                        return 0x30F4;
                    }
                    if (next == 0xFF9F and n >= 42 and n <= 46) {
                        consumed.* = true;
                        return 0x3002 + @as(u32, cjk.hankana2zenkana_table[n]);
                    }
                }

                return 0x3000 + @as(u32, cjk.hankana2zenkana_table[n]);
            }
        }
        if ((mode & MBFL_HAN2ZEN_HIRAGANA) != 0 and (mode & MBFL_HAN2ZEN_GLUE) != 0) {
            if (c >= 0xFF61 and c <= 0xFF9F) {
                const n: u32 = c - 0xFF60;

                if (next >= 0xFF61 and next <= 0xFF9F) {
                    if (next == 0xFF9E and ((n >= 22 and n <= 36) or (n >= 42 and n <= 46))) {
                        consumed.* = true;
                        return 0x3001 + @as(u32, cjk.hankana2zenhira_table[n]);
                    }
                    if (next == 0xFF9F and n >= 42 and n <= 46) {
                        consumed.* = true;
                        return 0x3002 + @as(u32, cjk.hankana2zenhira_table[n]);
                    }
                }

                return 0x3000 + @as(u32, cjk.hankana2zenhira_table[n]);
            }
        }
        if ((mode & MBFL_HAN2ZEN_KATAKANA) != 0 and c >= 0xFF61 and c <= 0xFF9F) {
            return 0x3000 + @as(u32, cjk.hankana2zenkana_table[c - 0xFF60]);
        }
        if ((mode & MBFL_HAN2ZEN_HIRAGANA) != 0 and c >= 0xFF61 and c <= 0xFF9F) {
            return 0x3000 + @as(u32, cjk.hankana2zenhira_table[c - 0xFF60]);
        }
    }

    if ((mode & MBFL_HAN2ZEN_SPECIAL) != 0) { // special ascii to symbol
        if (c == '\\' or c == 0xA5) { // yen sign
            return 0xFFE5; // fullwidth yen sign
        }
        if (c == 0x7E or c == 0x203E) {
            return 0xFFE3; // fullwidth macron
        }
        if (c == '\'') {
            return 0x2019; // right single quotation mark
        }
        if (c == '"') {
            return 0x201D; // right double quotation mark
        }
    }

    if ((mode & (MBFL_ZEN2HAN_ALL | MBFL_ZEN2HAN_ALPHA | MBFL_ZEN2HAN_NUMERIC | MBFL_ZEN2HAN_SPACE)) != 0) {
        // zenkaku to hankaku
        if ((mode & MBFL_ZEN2HAN_ALL) != 0 and c >= 0xFF01 and c <= 0xFF5D and c != 0xFF02 and c != 0xFF07 and c != 0xFF3C) {
            // all except " ' \ ~
            return c - 0xFEE0;
        }
        if ((mode & MBFL_ZEN2HAN_ALPHA) != 0 and ((c >= 0xFF21 and c <= 0xFF3A) or (c >= 0xFF41 and c <= 0xFF5A))) {
            return c - 0xFEE0;
        }
        if ((mode & MBFL_ZEN2HAN_NUMERIC) != 0 and (c >= 0xFF10 and c <= 0xFF19)) {
            return c - 0xFEE0;
        }
        if ((mode & MBFL_ZEN2HAN_SPACE) != 0 and (c == 0x3000)) {
            return ' ';
        }
        if ((mode & MBFL_ZEN2HAN_ALL) != 0 and (c == 0x2212)) { // minus sign
            return '-';
        }
    }

    if ((mode & (MBFL_ZEN2HAN_KATAKANA | MBFL_ZEN2HAN_HIRAGANA)) != 0) {
        // zenkaku kana to hankaku kana
        if ((mode & MBFL_ZEN2HAN_KATAKANA) != 0 and c >= 0x30A1 and c <= 0x30F4) {
            const n: u32 = c - 0x30A1;
            if (cjk.zenkana2hankana_table[n][1] != 0) {
                second.* = 0xFF00 + @as(u32, cjk.zenkana2hankana_table[n][1]);
            }
            return 0xFF00 + @as(u32, cjk.zenkana2hankana_table[n][0]);
        }
        if ((mode & MBFL_ZEN2HAN_HIRAGANA) != 0 and c >= 0x3041 and c <= 0x3093) {
            const n: u32 = c - 0x3041;
            if (cjk.zenkana2hankana_table[n][1] != 0) {
                second.* = 0xFF00 + @as(u32, cjk.zenkana2hankana_table[n][1]);
            }
            return 0xFF00 + @as(u32, cjk.zenkana2hankana_table[n][0]);
        }
        if (c == 0x3001) {
            return 0xFF64; // halfwidth ideographic comma
        }
        if (c == 0x3002) {
            return 0xFF61; // halfwidth ideographic full stop
        }
        if (c == 0x300C) {
            return 0xFF62; // halfwidth left corner bracket
        }
        if (c == 0x300D) {
            return 0xFF63; // halfwidth right corner bracket
        }
        if (c == 0x309B) {
            return 0xFF9E; // halfwidth katakana voiced sound mark
        }
        if (c == 0x309C) {
            return 0xff9f; // halfwidth katakana semi-voiced sound mark
        }
        if (c == 0x30FC) {
            return 0xFF70; // halfwidth katakana-hiragana prolonged sound mark
        }
        if (c == 0x30FB) {
            return 0xFF65; // halfwidth katakana middle dot
        }
    }

    if ((mode & (MBFL_ZENKAKU_HIRA2KATA | MBFL_ZENKAKU_KATA2HIRA)) != 0) {
        if ((mode & MBFL_ZENKAKU_HIRA2KATA) != 0 and ((c >= 0x3041 and c <= 0x3093) or c == 0x309D or c == 0x309E)) {
            // zenkaku hiragana to zenkaku katakana
            return c + 0x60;
        }
        if ((mode & MBFL_ZENKAKU_KATA2HIRA) != 0 and ((c >= 0x30A1 and c <= 0x30F3) or c == 0x30FD or c == 0x30FE)) {
            // zenkaku katakana to zenkaku hiragana
            return c - 0x60;
        }
    }

    if ((mode & MBFL_ZEN2HAN_SPECIAL) != 0) { // special symbol to ascii
        if (c == 0xFFE5 or c == 0xFF3C) { // fullwidth yen sign / fullwidth reverse solidus
            return '\\';
        }
        if (c == 0xFFE3 or c == 0x203E) { // fullwidth macron / overline
            return '~';
        }
        if (c == 0x2018 or c == 0x2019) { // left/right single quotation mark
            return '\'';
        }
        if (c == 0x201C or c == 0x201D) { // left/right double quotation mark
            return '"';
        }
    }

    return c;
}

// cp5022x uses the iso-2022-jp states (JP_*)
fn mb_cp5022x_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    std.debug.assert(buf.len >= 3);
    const src = in.*;
    var p: usize = 0;
    const e = src.len;
    var out: usize = 0;
    const limit = buf.len;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c == 0x1B) {
            // escape sequence
            if ((e - p) < 2) {
                buf[out] = BAD;
                out += 1;
                // duplicates the legacy filter's error handling
                if (p < e and (src[p] == '(' or src[p] == '$'))
                    p += 1;
                continue;
            }
            const c2 = src[p];
            p += 1;
            if (c2 == '$') {
                const c3 = src[p];
                p += 1;
                if (c3 == '@' or c3 == 'B') {
                    state.* = JP_JISX_0208;
                } else if (c3 == '(') {
                    if (p == e) {
                        buf[out] = BAD;
                        out += 1;
                        break;
                    }
                    const c4 = src[p];
                    p += 1;
                    if (c4 == '@' or c4 == 'B') {
                        state.* = JP_JISX_0208;
                    } else if (c4 == 'D') {
                        state.* = JP_JISX_0212;
                    } else {
                        if ((limit - out) < 3) {
                            p -= 4;
                            break;
                        }
                        buf[out] = BAD;
                        buf[out + 1] = '$';
                        buf[out + 2] = '(';
                        out += 3;
                        p -= 1;
                    }
                } else {
                    if ((limit - out) < 2) {
                        p -= 3;
                        break;
                    }
                    buf[out] = BAD;
                    buf[out + 1] = '$';
                    out += 2;
                    p -= 1;
                }
            } else if (c2 == '(') {
                const c3 = src[p];
                p += 1;
                if (c3 == 'B' or c3 == 'H') {
                    state.* = JP_ASCII;
                } else if (c3 == 'J') {
                    state.* = JP_JISX_0201_LATIN;
                } else if (c3 == 'I') {
                    state.* = JP_JISX_0201_KANA;
                } else {
                    if ((limit - out) < 2) {
                        p -= 3;
                        break;
                    }
                    buf[out] = BAD;
                    buf[out + 1] = '(';
                    out += 2;
                    p -= 1;
                }
            } else {
                buf[out] = BAD;
                out += 1;
                p -= 1;
            }
        } else if (c == 0xE) {
            state.* = JP_JISX_0201_KANA;
        } else if (c == 0xF) {
            state.* = JP_ASCII;
        } else if (state.* == JP_JISX_0201_LATIN and c == 0x5C) { // yen sign
            buf[out] = 0xA5;
            out += 1;
        } else if (state.* == JP_JISX_0201_LATIN and c == 0x7E) { // over line
            buf[out] = 0x203E;
            out += 1;
        } else if (state.* == JP_JISX_0201_KANA and c > 0x20 and c < 0x60) {
            buf[out] = 0xFF40 + @as(u32, c);
            out += 1;
        } else if (state.* >= JP_JISX_0208 and c > 0x20 and c <= 0x97) {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            if (c2 > 0x20 and c2 < 0x7F) {
                const s: u32 = (@as(u32, c) - 0x21) * 94 + c2 - 0x21;
                var w: u32 = 0;
                if (state.* == JP_JISX_0208) {
                    if (s >= cp932ext1_ucs_table_min and s < cp932ext1_ucs_table_max) {
                        w = cp932.cp932ext1_ucs_table[s - cp932ext1_ucs_table_min];
                    } else if (s < jisx0208_ucs_table_size) {
                        w = jis.jisx0208_ucs_table[s];
                    } else if (s >= cp932ext2_ucs_table_min and s < cp932ext2_ucs_table_max) {
                        w = cp932.cp932ext2_ucs_table[s - cp932ext2_ucs_table_min];
                    } else if (s >= cp932ext3_ucs_table_min and s < cp932ext3_ucs_table_max) {
                        w = cp932.cp932ext3_ucs_table[s - cp932ext3_ucs_table_min];
                    } else if (s >= 94 * 94 and s < 114 * 94) {
                        // microsoft's user-defined area
                        w = s - 94 * 94 + 0xE000;
                    }
                    if (w == 0)
                        w = BAD;
                } else {
                    if (s < jisx0212_ucs_table_size) {
                        w = jis.jisx0212_ucs_table[s];
                    }
                    if (w == 0)
                        w = BAD;
                }
                buf[out] = w;
                out += 1;
            } else {
                buf[out] = BAD;
                out += 1;
            }
        } else if (c < 0x80) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

fn lookup_wchar(w: u32) u32 {
    var s: u32 = 0;

    if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
        s = jis.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
    } else if (w == 0x203E) { // overline
        s = 0x1007E; // jisx 0201 overline
    } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
        s = jis.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
    } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
        s = jis.ucs_i_jis_table[w - ucs_i_jis_table_min];
    } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
        s = jis.ucs_r_jis_table[w - ucs_r_jis_table_min];
    } else if (w >= 0xE000 and w <= 0xE757) {
        // private use area
        s = w - 0xE000;
        s = (((s / 94) + 0x7F) << 8) | ((s % 94) + 0x21);
    }

    if (s == 0) {
        if (w == 0xA5) { // yen sign
            s = 0x1005C;
        } else if (w == 0xFF3C) { // fullwidth reverse solidus
            s = 0x2140;
        } else if (w == 0x2225) { // parallel to
            s = 0x2142;
        } else if (w == 0xFF0D) { // fullwidth hyphen-minus
            s = 0x215D;
        } else if (w == 0xFFE0) { // fullwidth cent sign
            s = 0x2171;
        } else if (w == 0xFFE1) { // fullwidth pound sign
            s = 0x2172;
        } else if (w == 0xFFE2) { // fullwidth not sign
            s = 0x224C;
        } else if (w == 0) {
            return 0;
        }
    }

    // zero means not in jis x 0208, and high bits set on both bytes means
    // jis x 0213; either way, check microsoft's cp932 extensions
    if (s == 0 or s >= 0x8080) {
        var i: u32 = 0;
        while (i < cp932ext1_ucs_table_max - cp932ext1_ucs_table_min) : (i += 1) {
            if (w == cp932.cp932ext1_ucs_table[i]) {
                return (((i / 94) + (cp932ext1_ucs_table_min / 94) + 0x21) << 8) + (i % 94) + 0x21;
            }
        }

        i = 0;
        while (i < cp932ext2_ucs_table_max - cp932ext2_ucs_table_min) : (i += 1) {
            if (w == cp932.cp932ext2_ucs_table[i]) {
                return (((i / 94) + (cp932ext2_ucs_table_min / 94) + 0x21) << 8) + (i % 94) + 0x21;
            }
        }
    }

    return s;
}

fn mb_wchar_to_cp50220(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var i: usize = 0;
    var len: usize = in.len;
    var w: u32 = 0;
    var reprocess = false;

    if (buf.state & 0xFFFF00 != 0) {
        // a halfwidth kana held back from the previous call
        w = buf.state >> 8;
        buf.state &= 0xFF;
        reprocess = true;
    }

    while (true) {
        if (reprocess) {
            reprocess = false;
        } else {
            if (len == 0) break;
            len -= 1;
            w = in[i];
            i += 1;
        }

        if (w >= 0xFF61 and w <= 0xFF9F and len == 0 and !end) {
            // may combine with the next code point, which comes in the next call
            buf.state |= w << 8;
            break;
        }

        var consumed = false;
        var unused_second: u32 = 0;
        w = mb_convert_kana_codepoint(w, if (len != 0) in[i] else 0, &consumed, &unused_second, MBFL_HAN2ZEN_KATAKANA | MBFL_HAN2ZEN_GLUE);
        if (consumed) {
            // two code points merged into one
            i += 1;
            len -= 1;
        }

        const s = lookup_wchar(w);

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_cp50221);
        } else if (s < 0x80) {
            // ascii
            if (buf.state != JP_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = JP_ASCII;
            }
            try buf.add(s);
        } else if (s >= 0xA0 and s < 0xE0) {
            // jisx 0201 kana
            if (buf.state != JP_JISX_0201_KANA) {
                try buf.add3(0x1B, '(', 'I');
                buf.state = JP_JISX_0201_KANA;
            }
            try buf.add(s - 0x80);
        } else if (s <= 0x927E) {
            // jisx 0208 kanji
            if (buf.state != JP_JISX_0208) {
                try buf.add3(0x1B, '$', 'B');
                buf.state = JP_JISX_0208;
            }
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        } else if (s >= 0x10000) {
            // jisx 0201 latin, tagged by adding 0x10000
            if (buf.state != JP_JISX_0201_LATIN) {
                try buf.add3(0x1B, '(', 'J');
                buf.state = JP_JISX_0201_LATIN;
            }
            try buf.add(s & 0x7F);
        } else {
            try buf.illegal(w, &mb_wchar_to_cp50221);
        }
    }

    if (end and buf.state != JP_ASCII) {
        try buf.add3(0x1B, '(', 'B');
    }
}

fn mb_wchar_to_cp50221(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    for (in) |w| {
        const s = lookup_wchar(w);

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_cp50221);
        } else if (s < 0x80) {
            // ascii
            if (buf.state != JP_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = JP_ASCII;
            }
            try buf.add(s);
        } else if (s >= 0xA0 and s < 0xE0) {
            // jisx 0201 kana
            if (buf.state != JP_JISX_0201_KANA) {
                try buf.add3(0x1B, '(', 'I');
                buf.state = JP_JISX_0201_KANA;
            }
            try buf.add(s - 0x80);
        } else if (s <= 0x927E) {
            // jisx 0208 kanji
            if (buf.state != JP_JISX_0208) {
                try buf.add3(0x1B, '$', 'B');
                buf.state = JP_JISX_0208;
            }
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        } else if (s >= 0x10000) {
            // jisx 0201 latin, tagged by adding 0x10000
            if (buf.state != JP_JISX_0201_LATIN) {
                try buf.add3(0x1B, '(', 'J');
                buf.state = JP_JISX_0201_LATIN;
            }
            try buf.add(s & 0x7F);
        } else {
            try buf.illegal(w, &mb_wchar_to_cp50221);
        }
    }

    if (end and buf.state != JP_ASCII) {
        try buf.add3(0x1B, '(', 'B');
    }
}

fn mb_wchar_to_cp50222(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    for (in) |w| {
        const s = lookup_wchar(w);

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_cp50222);
        } else if (s < 0x80) {
            // ascii
            if (buf.state == JP_JISX_0201_KANA) {
                try buf.add(0xF);
                buf.state = JP_ASCII;
            } else if (buf.state != JP_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = JP_ASCII;
            }
            try buf.add(s);
        } else if (s >= 0xA0 and s < 0xE0) {
            // jisx 0201 kana
            if (buf.state != JP_JISX_0201_KANA) {
                try buf.add(0xE);
                buf.state = JP_JISX_0201_KANA;
            }
            try buf.add(s - 0x80);
        } else if (s <= 0x927E) {
            // jisx 0208 kanji
            if (buf.state == JP_JISX_0201_KANA) {
                try buf.add(0xF);
            }
            if (buf.state != JP_JISX_0208) {
                try buf.add3(0x1B, '$', 'B');
                buf.state = JP_JISX_0208;
            }
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        } else if (s >= 0x10000) {
            // jisx 0201 latin, tagged by adding 0x10000
            if (buf.state == JP_JISX_0201_KANA) {
                try buf.add(0xF);
            }
            if (buf.state != JP_JISX_0201_LATIN) {
                try buf.add3(0x1B, '(', 'J');
                buf.state = JP_JISX_0201_LATIN;
            }
            try buf.add(s & 0x7F);
        } else {
            try buf.illegal(w, &mb_wchar_to_cp50222);
        }
    }

    if (end) {
        if (buf.state == JP_JISX_0201_KANA) {
            try buf.add(0xF);
        } else if (buf.state != JP_ASCII) {
            try buf.add3(0x1B, '(', 'B');
        }
    }
}

// iso-2022-jp-ms states
const MS_ASCII: u32 = 0;
const MS_JISX0201_KANA: u32 = 0x20;
const MS_JISX0208_KANJI: u32 = 0x80;
const MS_UDC: u32 = 0xA0;

// sjistoidx(c1, c2)
fn sjistoidx(c1: i32, c2: i32) i32 {
    const off: i32 = if (c2 > 0x7e) 0x41 else 0x40;
    return if (c1 > 0x9f) (c1 - 0xc1) * 188 + c2 - off else (c1 - 0x81) * 188 + c2 - off;
}

fn cp932ext3_cp932ext2_jis(c: i32) u32 {
    var idx: i32 = sjistoidx(0xfa, 0x40) + c;
    if (idx >= sjistoidx(0xfa, 0x5c)) {
        idx -= sjistoidx(0xfa, 0x5c) - sjistoidx(0xed, 0x40);
    } else if (idx >= sjistoidx(0xfa, 0x55)) {
        idx -= sjistoidx(0xfa, 0x55) - sjistoidx(0xee, 0xfa);
    } else if (idx >= sjistoidx(0xfa, 0x40)) {
        idx -= sjistoidx(0xfa, 0x40) - sjistoidx(0xee, 0xef);
    }
    // idxtojis1(idx) << 8 | idxtojis2(idx)
    const r: i32 = ((@divTrunc(idx, 94) + 0x21) << 8) | (@rem(idx, 94) + 0x21);
    return @bitCast(r);
}

fn mb_iso2022jpms_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const src = in.*;
    var p: usize = 0;
    const e = src.len;
    var out: usize = 0;
    const limit = buf.len;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c == 0x1B) {
            if ((e - p) < 2) {
                buf[out] = BAD;
                out += 1;
                p = e;
                break;
            }
            const c2 = src[p];
            const c3 = src[p + 1];
            p += 2;

            if (c2 == '$') {
                if (c3 == '@' or c3 == 'B') {
                    state.* = MS_JISX0208_KANJI;
                } else if (c3 == '(' and p < e) {
                    const c4 = src[p];
                    p += 1;

                    if (c4 == '@' or c4 == 'B') {
                        state.* = MS_JISX0208_KANJI;
                    } else if (c4 == '?') {
                        state.* = MS_UDC;
                    } else {
                        buf[out] = BAD;
                        out += 1;
                    }
                } else {
                    buf[out] = BAD;
                    out += 1;
                }
            } else if (c2 == '(') {
                if (c3 == 'B' or c3 == 'J') {
                    state.* = MS_ASCII;
                } else if (c3 == 'I') {
                    state.* = MS_JISX0201_KANA;
                } else {
                    buf[out] = BAD;
                    out += 1;
                }
            } else {
                p -= 1;
                buf[out] = BAD;
                out += 1;
            }
        } else if (state.* == MS_JISX0201_KANA and c >= 0x21 and c <= 0x5F) {
            buf[out] = 0xFF40 + @as(u32, c);
            out += 1;
        } else if ((state.* == MS_JISX0208_KANJI or state.* == MS_UDC) and c >= 0x21 and c <= 0x7F) {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            var w: u32 = 0;

            if (c2 >= 0x21 and c2 <= 0x7E) {
                const s: u32 = ((@as(u32, c) - 0x21) * 94) + c2 - 0x21;
                if (state.* == MS_JISX0208_KANJI) {
                    if (s <= 137) {
                        if (s == 31) {
                            w = 0xFF3C; // fullwidth reverse solidus
                        } else if (s == 32) {
                            w = 0xFF5E; // fullwidth tilde
                        } else if (s == 33) {
                            w = 0x2225; // parallel to
                        } else if (s == 60) {
                            w = 0xFF0D; // fullwidth hyphen-minus
                        } else if (s == 80) {
                            w = 0xFFE0; // fullwidth cent sign
                        } else if (s == 81) {
                            w = 0xFFE1; // fullwidth pound sign
                        } else if (s == 137) {
                            w = 0xFFE2; // fullwidth not sign
                        }
                    }

                    if (w == 0) {
                        if (s >= cp932ext1_ucs_table_min and s < cp932ext1_ucs_table_max) {
                            w = cp932.cp932ext1_ucs_table[s - cp932ext1_ucs_table_min];
                        } else if (s < jisx0208_ucs_table_size) {
                            w = jis.jisx0208_ucs_table[s];
                        } else if (s >= cp932ext2_ucs_table_min and s < cp932ext2_ucs_table_max) {
                            w = cp932.cp932ext2_ucs_table[s - cp932ext2_ucs_table_min];
                        }
                    }
                } else if (c >= 0x21 and c <= 0x34) {
                    w = 0xE000 + ((@as(u32, c) - 0x21) * 94) + c2 - 0x21;
                }

                buf[out] = if (w != 0) w else BAD;
                out += 1;
            } else {
                buf[out] = BAD;
                out += 1;
            }
        } else if (c <= 0x7F) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

fn mb_wchar_to_iso2022jpms(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
            s = jis.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
        } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
            s = jis.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
        } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
            s = jis.ucs_i_jis_table[w - ucs_i_jis_table_min];
        } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
            s = jis.ucs_r_jis_table[w - ucs_r_jis_table_min];
        } else if (w >= 0xE000 and w < (0xE000 + 20 * 94)) {
            // private use area (ku 95-114)
            s = ((((w - 0xE000) / 94) + 0x7F) << 8) | (((w - 0xE000) % 94) + 0x21);
        }

        if (s == 0) {
            if (w == 0xA5) { // yen sign
                s = 0x216F; // fullwidth yen sign
            } else if (w == 0xFF3C) { // fullwidth reverse solidus
                s = 0x2140;
            } else if (w == 0x2225) { // parallel to
                s = 0x2142;
            } else if (w == 0xFF0D) { // fullwidth hyphen-minus
                s = 0x215D;
            } else if (w == 0xFFE0) { // fullwidth cent sign
                s = 0x2171;
            } else if (w == 0xFFE1) { // fullwidth pound sign
                s = 0x2172;
            } else if (w == 0xFFE2) { // fullwidth not sign
                s = 0x224C;
            }
        }

        if (s >= 0xA1A1) // jis x 0212
            s = 0;

        if (s == 0 and w != 0) {
            var i: u32 = 0;
            while (i < cp932ext1_ucs_table_max - cp932ext1_ucs_table_min) : (i += 1) {
                if (w == cp932.cp932ext1_ucs_table[i]) {
                    s = (((i / 94) + 0x2D) << 8) + (i % 94) + 0x21;
                    break;
                }
            }

            if (s == 0) {
                i = 0;
                while (i < cp932ext3_ucs_table_max - cp932ext3_ucs_table_min) : (i += 1) {
                    if (w == cp932.cp932ext3_ucs_table[i]) {
                        s = cp932ext3_cp932ext2_jis(@intCast(i));
                        break;
                    }
                }
            }
        }

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_iso2022jpms);
        } else if (s <= 0x7F) {
            if (buf.state != MS_ASCII) {
                try buf.add3(0x1B, '(', 'B');
                buf.state = MS_ASCII;
            }
            try buf.add(s);
        } else if (s >= 0xA1 and s <= 0xDF) {
            if (buf.state != MS_JISX0201_KANA) {
                try buf.add3(0x1B, '(', 'I');
                buf.state = MS_JISX0201_KANA;
            }
            try buf.add(s & 0x7F);
        } else if (s <= 0x7E7E) {
            if (buf.state != MS_JISX0208_KANJI) {
                try buf.add3(0x1B, '$', 'B');
                buf.state = MS_JISX0208_KANJI;
            }
            try buf.add2((s >> 8) & 0xFF, s & 0x7F);
        } else if (s < 0x927F) {
            if (buf.state != MS_UDC) {
                try buf.add4(0x1B, '$', '(', '?');
                buf.state = MS_UDC;
            }
            try buf.add2(((s >> 8) -% 0x5E) & 0x7F, s & 0x7F);
        } else {
            try buf.illegal(w, &mb_wchar_to_iso2022jpms);
        }
    }

    if (end and buf.state != MS_ASCII) {
        try buf.add3(0x1B, '(', 'B');
    }
}

// iso-2022-kr states; bit 0 is the shift state, EMITTED_ESC_SEQUENCE marks
// that the once-per-string designator was written
const KR_ASCII: u32 = 0;
const KR_KSC5601: u32 = 1;
const KR_EMITTED_ESC_SEQUENCE: u32 = 0x10;

fn mb_iso2022kr_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const src = in.*;
    var p: usize = 0;
    const e = src.len;
    var out: usize = 0;
    const limit = buf.len;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c == 0x1B) {
            if ((e - p) < 3) {
                buf[out] = BAD;
                out += 1;
                if (p < e) {
                    const d = src[p];
                    p += 1;
                    if (d == '$') {
                        if (p < e) {
                            p += 1;
                        }
                    }
                }
                continue;
            }
            const c2 = src[p];
            const c3 = src[p + 1];
            const c4 = src[p + 2];
            p += 3;
            if (c2 == '$' and c3 == ')' and c4 == 'C') {
                state.* = KR_ASCII;
            } else {
                if (c3 != ')') {
                    p -= 1;
                    if (c2 != '$')
                        p -= 1;
                }
                buf[out] = BAD;
                out += 1;
            }
        } else if (c == 0xF) {
            state.* = KR_ASCII;
        } else if (c == 0xE) {
            state.* = KR_KSC5601;
        } else if (c >= 0x21 and c <= 0x7E and state.* == KR_KSC5601) {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            var w: u32 = 0;

            if (c2 < 0x21 or c2 > 0x7E) {
                buf[out] = BAD;
                out += 1;
                continue;
            }

            if (c < 0x47) {
                if (c != 0x22 or c2 <= 0x65) {
                    w = (@as(u32, c) - 1) * 190 + c2 - 0x41 + 0x80;
                    std.debug.assert(w < uhc1_ucs_table_size);
                    w = uhc.uhc1_ucs_table[w];
                }
            } else if (c != 0x49 and c <= 0x7D) {
                w = (@as(u32, c) - 0x47) * 94 + c2 - 0x21;
                std.debug.assert(w < uhc3_ucs_table_size);
                w = uhc.uhc3_ucs_table[w];
            }

            if (w == 0)
                w = BAD;
            buf[out] = w;
            out += 1;
        } else if (c < 0x80 and state.* == KR_ASCII) {
            buf[out] = c;
            out += 1;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

fn mb_wchar_to_iso2022kr(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    // ESC $ ) C must come once at the start of some line before any shift
    // in/out byte; the start of the output always qualifies
    if (in.len != 0 and (buf.state & KR_EMITTED_ESC_SEQUENCE) == 0) {
        try buf.add4(0x1B, '$', ')', 'C');
        buf.state |= KR_EMITTED_ESC_SEQUENCE;
    }

    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_uhc_table_min and w < ucs_a1_uhc_table_max) {
            s = uhc.ucs_a1_uhc_table[w - ucs_a1_uhc_table_min];
        } else if (w >= ucs_a2_uhc_table_min and w < ucs_a2_uhc_table_max) {
            s = uhc.ucs_a2_uhc_table[w - ucs_a2_uhc_table_min];
        } else if (w >= ucs_a3_uhc_table_min and w < ucs_a3_uhc_table_max) {
            s = uhc.ucs_a3_uhc_table[w - ucs_a3_uhc_table_min];
        } else if (w >= ucs_i_uhc_table_min and w < ucs_i_uhc_table_max) {
            s = uhc.ucs_i_uhc_table[w - ucs_i_uhc_table_min];
        } else if (w >= ucs_s_uhc_table_min and w < ucs_s_uhc_table_max) {
            s = uhc.ucs_s_uhc_table[w - ucs_s_uhc_table_min];
        } else if (w >= ucs_r1_uhc_table_min and w < ucs_r1_uhc_table_max) {
            s = uhc.ucs_r1_uhc_table[w - ucs_r1_uhc_table_min];
        } else if (w >= ucs_r2_uhc_table_min and w < ucs_r2_uhc_table_max) {
            s = uhc.ucs_r2_uhc_table[w - ucs_r2_uhc_table_min];
        }

        if (((s >> 8) & 0xFF) < 0xA1 or (s & 0xFF) < 0xA1) {
            s = w;
        } else {
            s -%= 0x8080;
        }

        if ((s >= 0x80 and s < 0x2121) or (s > 0x8080)) {
            try buf.illegal(w, &mb_wchar_to_iso2022kr);
        } else if (s < 0x80) {
            if ((buf.state & 1) != KR_ASCII) {
                try buf.add(0xF);
                buf.state &= ~KR_KSC5601;
            }
            try buf.add(s);
        } else {
            if ((buf.state & 1) != KR_KSC5601) {
                try buf.add(0xE);
                buf.state |= KR_KSC5601;
            }
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }

    if (end and (buf.state & 1) != KR_ASCII) {
        try buf.add(0xF);
    }
}

pub const mbfl_encoding_jis = mbfl.Encoding{
    .no_encoding = .jis,
    .name = "JIS",
    .mime_name = "ISO-2022-JP",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_iso2022jp_to_wchar,
    .from_wchar = &mb_wchar_to_jis,
    .check = &mb_check_jis,
    .cut = null,
};

pub const mbfl_encoding_2022jp = mbfl.Encoding{
    .no_encoding = .@"2022jp",
    .name = "ISO-2022-JP",
    .mime_name = "ISO-2022-JP",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_iso2022jp_to_wchar,
    .from_wchar = &mb_wchar_to_iso2022jp,
    .check = &mb_check_iso2022jp,
    .cut = null,
};

pub const mbfl_encoding_2022jp_kddi = mbfl.Encoding{
    .no_encoding = .@"2022jp_kddi",
    .name = "ISO-2022-JP-MOBILE#KDDI",
    .mime_name = "ISO-2022-JP",
    .aliases = &.{"ISO-2022-JP-KDDI"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_iso2022jp_kddi_to_wchar,
    .from_wchar = &mb_wchar_to_iso2022jp_kddi,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_2022jp_2004 = mbfl.Encoding{
    .no_encoding = .@"2022jp_2004",
    .name = "ISO-2022-JP-2004",
    .mime_name = "ISO-2022-JP-2004",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_iso2022jp2004_to_wchar,
    .from_wchar = &mb_wchar_to_iso2022jp2004,
    .check = null,
    .cut = null,
};

// cp50220raw was a laxer cp50220 that only mbstring had, and JIS-ms was
// cp5022x without its halfwidth kana handling; both survive as aliases
pub const mbfl_encoding_cp50220 = mbfl.Encoding{
    .no_encoding = .cp50220,
    .name = "CP50220",
    .mime_name = "ISO-2022-JP",
    .aliases = &.{ "cp50220raw", "cp50220-raw", "JIS-ms" },
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_cp5022x_to_wchar,
    .from_wchar = &mb_wchar_to_cp50220,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_cp50221 = mbfl.Encoding{
    .no_encoding = .cp50221,
    .name = "CP50221",
    .mime_name = "ISO-2022-JP",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_cp5022x_to_wchar,
    .from_wchar = &mb_wchar_to_cp50221,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_cp50222 = mbfl.Encoding{
    .no_encoding = .cp50222,
    .name = "CP50222",
    .mime_name = "ISO-2022-JP",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_cp5022x_to_wchar,
    .from_wchar = &mb_wchar_to_cp50222,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_2022jpms = mbfl.Encoding{
    .no_encoding = .@"2022jpms",
    .name = "ISO-2022-JP-MS",
    .mime_name = "ISO-2022-JP",
    .aliases = &.{"ISO2022JPMS"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_iso2022jpms_to_wchar,
    .from_wchar = &mb_wchar_to_iso2022jpms,
    .check = null,
    .cut = null,
};

// rfc 1557; the once-per-string ESC $ ) C isn't enforced on input
pub const mbfl_encoding_2022kr = mbfl.Encoding{
    .no_encoding = .@"2022kr",
    .name = "ISO-2022-KR",
    .mime_name = "ISO-2022-KR",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_iso2022kr_to_wchar,
    .from_wchar = &mb_wchar_to_iso2022kr,
    .check = null,
    .cut = null,
};
