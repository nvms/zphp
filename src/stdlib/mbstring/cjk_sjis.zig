// port of the shift-jis and euc-jp families in libmbfl's mbfilter_cjk.c:
// sjis, sjis-mac, the three mobile sjis variants, sjis-2004, cp932, sjis-win,
// euc-jp, eucjp-win, cp51932 and euc-jp-2004
const mbfl = @import("mbfl.zig");
const cc = @import("cjk_common.zig");
const tables = @import("tables/mbfilter_cjk_c.zig");
const jt = @import("tables/unicode_table_jis_h.zig");
const j4 = @import("tables/unicode_table_jis2004_h.zig");
const cp = @import("tables/unicode_table_cp932_ext_h.zig");
const cpt = @import("tables/cp932_table_h.zig");
const mac = @import("tables/sjis_mac2uni_h.zig");
const emoji = @import("tables/emoji2uni_h.zig");

const BAD = mbfl.BAD_INPUT;

// sizes and bounds php computes with sizeof, which the table generator drops
const jisx0208_ucs_table_size: u32 = jt.jisx0208_ucs_table.len;
const jisx0212_ucs_table_size: u32 = jt.jisx0212_ucs_table.len;
const ucs_a1_jis_table_min: u32 = @intCast(jt.ucs_a1_jis_table_min);
const ucs_a1_jis_table_max: u32 = ucs_a1_jis_table_min + jt.ucs_a1_jis_table.len;
const ucs_a2_jis_table_min: u32 = @intCast(jt.ucs_a2_jis_table_min);
const ucs_a2_jis_table_max: u32 = ucs_a2_jis_table_min + jt.ucs_a2_jis_table.len;
const ucs_i_jis_table_min: u32 = @intCast(jt.ucs_i_jis_table_min);
const ucs_i_jis_table_max: u32 = ucs_i_jis_table_min + jt.ucs_i_jis_table.len;
// a plain (non-const) int in unicode_table_jis.h
const ucs_r_jis_table_min: u32 = 0xFF00;
const ucs_r_jis_table_max: u32 = ucs_r_jis_table_min + jt.ucs_r_jis_table.len;

const cp932ext1_ucs_table_min: u32 = @intCast(cp.cp932ext1_ucs_table_min);
const cp932ext1_ucs_table_max: u32 = cp932ext1_ucs_table_min + cp.cp932ext1_ucs_table.len;
const cp932ext2_ucs_table_min: u32 = @intCast(cp.cp932ext2_ucs_table_min);
const cp932ext2_ucs_table_max: u32 = cp932ext2_ucs_table_min + cp.cp932ext2_ucs_table.len;
const cp932ext3_ucs_table_min: u32 = @intCast(cp.cp932ext3_ucs_table_min);
const cp932ext3_ucs_table_max: u32 = cp932ext3_ucs_table_min + cp.cp932ext3_ucs_table.len;
const cp932ext3_eucjp_table_size: usize = cpt.cp932ext3_eucjp_table.len;

const jisx0213_ucs_table_size: u32 = j4.jisx0213_ucs_table.len;
const jisx0213_u2_tbl_len: usize = j4.jisx0213_u2_key.len;
const jisx0213_u5_tbl_len: usize = j4.jisx0213_u5_jis_key.len;
const jisx0213_p2_ofst_len: usize = j4.jisx0213_p2_ofst.len;
const ucs_c1_jisx0213_tbl_len: usize = j4.ucs_c1_jisx0213_ofst.len;
const ucs_r2b_jisx0213_cmap_len: usize = j4.ucs_r2b_jisx0213_cmap_key.len;
const uni2jis_tbl_len: usize = j4.uni2jis_tbl_range.len;
const uni2jis_tbl = [_][]const u16{
    &j4.ucs_a1_jisx0213_table,
    &j4.ucs_hk_jisx0213_table,
    &j4.ucs_i_jisx0213_table,
    &j4.ucs_r_jisx0213_table,
    &j4.ucs_r2_jisx0213_table,
};

// pointer arrays from sjis_mac2uni.h
const code_map = [_][]const u16{
    &mac.sjis_mac2wchar1, &mac.sjis_mac2wchar2, &mac.sjis_mac2wchar3, &mac.sjis_mac2wchar4,
    &mac.sjis_mac2wchar5, &mac.sjis_mac2wchar6, &mac.sjis_mac2wchar7, &mac.sjis_mac2wchar8,
};
const wchar2sjis_mac_code_map = [_][]const u16{
    &mac.wchar2sjis_mac4, &mac.wchar2sjis_mac7, &mac.wchar2sjis_mac8, &mac.wchar2sjis_mac9, &mac.wchar2sjis_mac10,
};
const code_tbl_m_len: usize = mac.code_tbl_m.len;
const s_form_tbl_len: usize = mac.s_form_tbl.len;

// tbl1[c] + tbl2[c2]; both are unsigned short, so the int sum never wraps
inline fn sjisIdx(tbl1: *const [256]u16, c: u8, c2: u8) u32 {
    return @as(u32, tbl1[c]) + tables.sjis_decode_tbl2[c2];
}

// kuten index to a jis row/cell pair
inline fn kuten(s: u32) u32 {
    return (((s / 94) + 0x21) << 8) | ((s % 94) + 0x21);
}

// the jis x 0208 cells that cp932 and the mobile variants map differently
inline fn mobileSpecial(w: u32) ?u32 {
    return switch (w) {
        31 => 0xFF3C, // FULLWIDTH REVERSE SOLIDUS
        32 => 0xFF5E, // FULLWIDTH TILDE
        33 => 0x2225, // PARALLEL TO
        60 => 0xFF0D, // FULLWIDTH HYPHEN-MINUS
        80 => 0xFFE0, // FULLWIDTH CENT SIGN
        81 => 0xFFE1, // FULLWIDTH POUND SIGN
        137 => 0xFFE2, // FULLWIDTH NOT SIGN
        else => null,
    };
}

// ucs_a1/a2/i/r_jis_table lookup shared by most of the encoders below
inline fn ucsJis(w: u32) ?u32 {
    if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
        return jt.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
    } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
        return jt.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
    } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
        return jt.ucs_i_jis_table[w - ucs_i_jis_table_min];
    } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
        return jt.ucs_r_jis_table[w - ucs_r_jis_table_min];
    }
    return null;
}

inline fn addSjis(buf: *mbfl.ConvertBuf, s: u32) mbfl.Error!void {
    const r = cc.sjisEncode((s >> 8) & 0xFF, s & 0xFF);
    try buf.add2(r.s1, r.s2);
}

// SJIS

pub fn mb_sjis_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    if (src.len == 0) return 0;
    var p: usize = 0;
    // stop the main loop 1 byte short of the end of the input
    const e = src.len - 1;
    var out: usize = 0;

    while (p < e and out < buf.len) {
        const c = src[p];
        p += 1;

        if (c <= 0x7F) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            // can't run off the end here thanks to the shortened e; the tables
            // are built so any illegal c or c2 gives w >= jisx0208_ucs_table_size
            const c2 = src[p];
            p += 1;
            var w = sjisIdx(&tables.sjis_decode_tbl1, c, c2);
            if (w < jisx0208_ucs_table_size) {
                w = jt.jisx0208_ucs_table[w];
                if (w == 0) w = BAD;
                buf[out] = w;
                out += 1;
            } else {
                if (c == 0x80 or c == 0xA0 or c > 0xEF) p -= 1;
                buf[out] = BAD;
                out += 1;
            }
        }
    }

    // last byte of the input, if any
    if (p == e and out < buf.len) {
        const c = src[p];
        p += 1;
        if (c <= 0x7F) {
            buf[out] = c;
        } else if (c >= 0xA1 and c <= 0xDF) {
            buf[out] = 0xFEC0 + @as(u32, c);
        } else {
            buf[out] = BAD;
        }
        out += 1;
    }

    in.* = src[p..];
    return out;
}

pub fn mb_wchar_to_sjis(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = ucsJis(w) orelse 0;

        if (s == 0) {
            if (w == 0xA5) { // YEN SIGN
                s = 0x216F; // FULLWIDTH YEN SIGN
            } else if (w == 0xAF or w == 0x203E) {
                s = 0x2131; // FULLWIDTH MACRON
            } else if (w == 0xFF3C) { // FULLWIDTH REVERSE SOLIDUS
                s = 0x2140;
            } else if (w == 0x2225) { // PARALLEL TO
                s = 0x2142;
            } else if (w == 0xFF0D) { // FULLWIDTH HYPHEN-MINUS
                s = 0x215D;
            } else if (w == 0xFFE0) { // FULLWIDTH CENT SIGN
                s = 0x2171;
            } else if (w == 0xFFE1) { // FULLWIDTH POUND SIGN
                s = 0x2172;
            } else if (w == 0xFFE2) { // FULLWIDTH NOT SIGN
                s = 0x224C;
            } else if (w != 0) {
                try buf.illegal(w, &mb_wchar_to_sjis);
                continue;
            }
        } else if (s >= 0x8080) { // jis x 0212, not supported
            try buf.illegal(w, &mb_wchar_to_sjis);
            continue;
        }

        if (s <= 0xFF) {
            try buf.add(s);
        } else {
            try addSjis(buf, s);
        }
    }
}

// SJIS-mac

pub fn mb_sjismac_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    // one sjis-mac kuten code can become up to 5 code points; callers pass >= 5
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;

    outer: while (p < e and out < buf.len) {
        const c = src[p];
        p += 1;

        if (c <= 0x80 or c == 0xA0) {
            if (c == 0x5C) {
                buf[out] = 0xA5;
            } else if (c == 0x80) {
                buf[out] = 0x5C;
            } else {
                buf[out] = c;
            }
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else if (c <= 0xED) {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            var w = sjisIdx(&tables.sjis_decode_tbl1, c, c2);

            if (w <= 0x89) {
                const x: u32 = switch (w) {
                    0x1C => 0x2014, // EM DASH
                    0x1F => 0xFF3C, // FULLWIDTH REVERSE SOLIDUS
                    0x20 => 0x301C, // FULLWIDTH TILDE
                    0x21 => 0x2016, // PARALLEL TO
                    0x3C => 0x2212, // FULLWIDTH HYPHEN-MINUS
                    0x50 => 0xA2, // FULLWIDTH CENT SIGN
                    0x51 => 0xA3, // FULLWIDTH POUND SIGN
                    0x89 => 0xAC, // FULLWIDTH NOT SIGN
                    else => 0,
                };
                if (x != 0) {
                    buf[out] = x;
                    out += 1;
                    continue;
                }
            } else {
                if (w >= 0x2F0 and w <= 0x3A3) {
                    for (0..7) |i| {
                        if (w >= mac.code_tbl[i][0] and w <= mac.code_tbl[i][1]) {
                            buf[out] = w - mac.code_tbl[i][0] + mac.code_tbl[i][2];
                            out += 1;
                            continue :outer;
                        }
                    }
                }

                if (w >= 0x340 and w <= 0x523) {
                    for (0..code_tbl_m_len) |i| {
                        if (w == mac.code_tbl_m[i][0]) {
                            var n: usize = 5;
                            if (mac.code_tbl_m[i][1] == 0xF860) {
                                n = 3;
                            } else if (mac.code_tbl_m[i][1] == 0xF861) {
                                n = 4;
                            }
                            if (buf.len - out < n) {
                                p -= 2;
                                break :outer;
                            }
                            for (1..n + 1) |j| {
                                buf[out] = mac.code_tbl_m[i][j];
                                out += 1;
                            }
                            continue :outer;
                        }
                    }
                }

                if (w >= 0x3AC and w <= 0x20A5) {
                    for (0..8) |i| {
                        if (w >= mac.code_ofst_tbl[i][0] and w <= mac.code_ofst_tbl[i][1]) {
                            const w2: u32 = code_map[i][w - mac.code_ofst_tbl[i][0]];
                            if (w2 == 0) {
                                buf[out] = BAD;
                                out += 1;
                                continue :outer;
                            }
                            if (buf.len - out < 2) {
                                p -= 2;
                                break :outer;
                            }
                            buf[out] = w2;
                            out += 1;
                            if (w >= 0x43E and w <= 0x441) {
                                buf[out] = 0xF87A;
                                out += 1;
                            } else if (w == 0x3B1 or w == 0x3B7) {
                                buf[out] = 0xF87F;
                                out += 1;
                            } else if (w == 0x4B8 or w == 0x4B9 or w == 0x4C4) {
                                buf[out] = 0x20DD;
                                out += 1;
                            } else if (w == 0x1ED9 or w == 0x1EDA or w == 0x1EE8 or w == 0x1EF3 or (w >= 0x1EF5 and w <= 0x1EFB) or w == 0x1F05 or w == 0x1F06 or w == 0x1F18 or (w >= 0x1FF2 and w <= 0x20A5)) {
                                buf[out] = 0xF87E;
                                out += 1;
                            }
                            continue :outer;
                        }
                    }
                }
            }

            if (w < jisx0208_ucs_table_size) {
                w = jt.jisx0208_ucs_table[w];
                if (w == 0) w = BAD;
                buf[out] = w;
            } else {
                buf[out] = BAD;
            }
            out += 1;
        } else if (c == 0xFD) {
            buf[out] = 0xA9;
            out += 1;
        } else if (c == 0xFE) {
            buf[out] = 0x2122;
            out += 1;
        } else if (c == 0xFF) {
            if (buf.len - out < 2) {
                p -= 1;
                break;
            }
            buf[out] = 0x2026;
            buf[out + 1] = 0xF87F;
            out += 2;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

fn process_s_form(w: u32, w2: u32, s: *u32) bool {
    if (w2 == 0xF87A) {
        for (0..4) |i| {
            if (w == mac.s_form_tbl[i + 34 + 3 + 3]) {
                s.* = mac.s_form_sjis_tbl[i + 34 + 3 + 3];
                return true;
            }
        }
    } else if (w2 == 0x20DD) {
        for (0..3) |i| {
            if (w == mac.s_form_tbl[i + 34 + 3]) {
                s.* = mac.s_form_sjis_tbl[i + 34 + 3];
                return true;
            }
        }
    } else if (w2 == 0xF87F) {
        for (0..3) |i| {
            if (w == mac.s_form_tbl[i + 34]) {
                s.* = mac.s_form_sjis_tbl[i + 34];
                return true;
            }
        }
    } else if (w2 == 0xF87E) {
        for (0..34) |i| {
            if (w == mac.s_form_tbl[i]) {
                s.* = mac.s_form_sjis_tbl[i];
                return true;
            }
        }
    }
    return false;
}

// the rest of an apple 'transcoding hint' sequence (F860-F862 then 2-4 more
// code points) once its first two code points matched code_tbl_m[i]; php's
// resume_transcoding_hint label lands here too. true if the caller must return
fn sjismacHint(in: []const u32, ii: *usize, len: *usize, buf: *mbfl.ConvertBuf, end: bool, w: u32, i: usize, start_index: usize) mbfl.Error!bool {
    var index = start_index;
    const expected: usize = @intCast(tables.transcoding_hint_cp_width[w - 0xF860]);

    while (index <= expected) {
        if (len.* == 0) {
            if (end) {
                for (1..index) |j| {
                    try buf.illegal(mac.code_tbl_m[i][j], &mb_wchar_to_sjismac);
                }
            } else {
                buf.state = (@as(u32, @intCast(i)) << 24) | (@as(u32, @intCast(index)) << 16) | (w & 0xFFFF);
            }
            return true;
        }

        const w2 = in[ii.*];
        ii.* += 1;
        len.* -= 1;

        if (w2 != mac.code_tbl_m[i][index]) {
            // didn't match
            for (1..index) |j| {
                try buf.illegal(mac.code_tbl_m[i][j], &mb_wchar_to_sjismac);
            }
            try buf.illegal(w2, &mb_wchar_to_sjismac);
            return false;
        }

        index += 1;
    }

    // successful match, emit sjis-mac bytes
    const s: u32 = mac.code_tbl_m[i][0];
    const r = cc.sjisEncode((s / 94) + 0x21, (s % 94) + 0x21);
    try buf.add2(r.s1, r.s2);
    return false;
}

pub fn mb_wchar_to_sjismac(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var ii: usize = 0;
    var len: usize = in.len;
    var w: u32 = 0;
    const Entry = enum { next, process, resume_hint };
    var entry: Entry = .next;

    if (buf.state != 0) {
        w = buf.state & 0xFFFF;
        if (buf.state & 0xFF000000 != 0) {
            entry = .resume_hint;
        } else {
            buf.state = 0;
            entry = .process;
        }
    }

    outer: while (true) {
        switch (entry) {
            .next => {
                if (len == 0) break;
                len -= 1;
                w = in[ii];
                ii += 1;
            },
            .process => entry = .next,
            .resume_hint => {
                entry = .next;
                const i: usize = buf.state >> 24;
                const index: usize = (buf.state >> 16) & 0xFF;
                buf.state = 0;
                if (try sjismacHint(in, &ii, &len, buf, end, w, i, index)) return;
                continue;
            },
        }

        var s: u32 = 0;

        if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
            if (w == 0x5C) {
                s = 0x80;
            } else if (w == 0xA9) {
                s = 0xFD;
            } else {
                s = jt.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
            }
        } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
            if (w == 0x2122) {
                s = 0xFE;
            } else if (w == 0x2014) {
                s = 0x213D;
            } else if (w == 0x2116) {
                s = 0x2C1D;
            } else {
                s = jt.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
            }
        } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
            s = jt.ucs_i_jis_table[w - ucs_i_jis_table_min];
        } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
            s = jt.ucs_r_jis_table[w - ucs_r_jis_table_min];
        }

        if (w >= 0x2000) {
            for (0..s_form_tbl_len) |i| {
                if (w == mac.s_form_tbl[i]) {
                    if (len == 0) {
                        if (end) {
                            s = mac.s_form_sjis_fallback_tbl[i];
                            if (s != 0) {
                                try buf.add2((s >> 8) & 0xFF, s & 0xFF);
                            } else {
                                try buf.illegal(w, &mb_wchar_to_sjismac);
                            }
                        } else {
                            buf.state = w;
                        }
                        return;
                    }
                    const w2 = in[ii];
                    ii += 1;
                    len -= 1;

                    if (!process_s_form(w, w2, &s)) {
                        ii -= 1;
                        len += 1;

                        for (0..s_form_tbl_len) |k| {
                            if (w == mac.s_form_tbl[k]) {
                                s = mac.s_form_sjis_fallback_tbl[k];
                                break;
                            }
                        }
                    }

                    if (s <= 0xFF) {
                        try buf.add(s);
                    } else {
                        try buf.add2((s >> 8) & 0xFF, s & 0xFF);
                    }

                    continue :outer;
                }
            }

            if (w == 0xF860 or w == 0xF861 or w == 0xF862) {
                // apple 'transcoding hint' code points (private use area)
                if (len == 0) {
                    if (end) {
                        try buf.illegal(w, &mb_wchar_to_sjismac);
                    } else {
                        buf.state = w;
                    }
                    return;
                }

                const w2 = in[ii];
                ii += 1;
                len -= 1;

                for (0..code_tbl_m_len) |i| {
                    if (w == mac.code_tbl_m[i][1] and w2 == mac.code_tbl_m[i][2]) {
                        // this might be a valid transcoding hint sequence
                        if (try sjismacHint(in, &ii, &len, buf, end, w, i, 3)) return;
                        continue :outer;
                    }
                }

                // no valid transcoding hint sequence found
                ii -= 1;
                len += 1;
                try buf.illegal(w, &mb_wchar_to_sjismac);
                continue;
            }
        }

        found_kuten_code: {
            if (s == 0) {
                if (w == 0xA0) {
                    s = 0xA0;
                } else if (w == 0xA5) { // YEN SIGN
                    // 0xA5 goes to the halfwidth yen sign; unicode has 0xFFE5 for the fullwidth one
                    s = 0x5C;
                } else if (w == 0xFF3C) { // FULLWIDTH REVERSE SOLIDUS
                    s = 0x2140;
                } else {
                    for (mac.wchar2sjis_mac_r_tbl) |row| {
                        if (w >= row[0] and w <= row[1]) {
                            s = w - row[0] + row[2];
                            s = kuten(s);
                            break :found_kuten_code;
                        }
                    }

                    for (mac.wchar2sjis_mac_r_map, 0..) |row, i| {
                        if (w >= row[0] and w <= row[1]) {
                            s = wchar2sjis_mac_code_map[i][w - row[0]];
                            if (s != 0) {
                                s = kuten(s);
                                break :found_kuten_code;
                            }
                        }
                    }

                    for (mac.wchar2sjis_mac_wchar_tbl) |row| {
                        if (w == row[0]) {
                            s = row[1];
                            s = kuten(s);
                            break :found_kuten_code;
                        }
                    }
                }
            }
        }

        if ((s == 0 and w != 0) or s >= 0x8080) {
            try buf.illegal(w, &mb_wchar_to_sjismac);
        } else if (s <= 0xFF) {
            try buf.add(s);
        } else {
            try addSjis(buf, s);
        }
    }
}

// SJIS-Mobile#DOCOMO, #KDDI, #SOFTBANK

pub fn mb_sjis_docomo_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;
    // one spare slot, since some iterations emit two code points
    const limit = buf.len - 1;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c <= 0x7F) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            // kana
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            // kanji
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            var w = sjisIdx(&tables.sjis_mobile_decode_tbl1, c, c2);

            if (w <= 137) {
                if (mobileSpecial(w)) |x| {
                    buf[out] = x;
                    out += 1;
                    continue;
                }
            }

            if (w >= emoji.mb_tbl_code2uni_docomo1_min and w <= emoji.mb_tbl_code2uni_docomo1_max) {
                var snd: i32 = 0;
                w = @intCast(cc.sjisEmojiDocomo2unicode(@intCast(w), &snd));
                if (snd != 0) {
                    buf[out] = @intCast(snd);
                    out += 1;
                }
            } else if (w >= cp932ext1_ucs_table_min and w < cp932ext1_ucs_table_max) {
                w = cp.cp932ext1_ucs_table[w - cp932ext1_ucs_table_min];
            } else if (w < jisx0208_ucs_table_size) {
                w = jt.jisx0208_ucs_table[w];
            } else if (w >= cp932ext2_ucs_table_min and w < cp932ext2_ucs_table_max) {
                w = cp.cp932ext2_ucs_table[w - cp932ext2_ucs_table_min];
            } else if (w >= cp932ext3_ucs_table_min and w < cp932ext3_ucs_table_max) {
                w = cp.cp932ext3_ucs_table[w - cp932ext3_ucs_table_min];
            } else if (w >= (94 * 94) and w < (114 * 94)) {
                w = w - (94 * 94) + 0xE000;
            } else {
                if (c == 0x80 or c == 0xA0 or c >= 0xFD) p -= 1;
                buf[out] = BAD;
                out += 1;
                continue;
            }

            buf[out] = if (w != 0) w else BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

pub fn mb_sjis_kddi_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len - 1;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c <= 0x7F) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            // kana
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            // kanji
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            var w = sjisIdx(&tables.sjis_mobile_decode_tbl1, c, c2);

            if (w <= 137) {
                if (mobileSpecial(w)) |x| {
                    buf[out] = x;
                    out += 1;
                    continue;
                }
            }

            if (w >= emoji.mb_tbl_code2uni_kddi1_min and w <= emoji.mb_tbl_code2uni_kddi2_max) {
                var snd: i32 = 0;
                w = @intCast(cc.sjisEmojiKddi2unicode(@intCast(w), &snd));
                if (w == 0) {
                    w = sjisIdx(&tables.sjis_mobile_decode_tbl1, c, c2);
                    if (w >= (94 * 94) and w < (114 * 94)) {
                        w = w - (94 * 94) + 0xE000;
                    }
                } else if (snd != 0) {
                    buf[out] = @intCast(snd);
                    out += 1;
                }
            } else if (w >= cp932ext1_ucs_table_min and w < cp932ext1_ucs_table_max) {
                w = cp.cp932ext1_ucs_table[w - cp932ext1_ucs_table_min];
            } else if (w < jisx0208_ucs_table_size) {
                w = jt.jisx0208_ucs_table[w];
            } else if (w >= cp932ext2_ucs_table_min and w < cp932ext2_ucs_table_max) {
                w = cp.cp932ext2_ucs_table[w - cp932ext2_ucs_table_min];
            } else if (w >= cp932ext3_ucs_table_min and w < cp932ext3_ucs_table_max) {
                w = cp.cp932ext3_ucs_table[w - cp932ext3_ucs_table_min];
            } else if (w >= (94 * 94) and w < (114 * 94)) {
                w = w - (94 * 94) + 0xE000;
            } else {
                if (c == 0x80 or c == 0xA0 or c >= 0xFD) p -= 1;
                buf[out] = BAD;
                out += 1;
                continue;
            }

            buf[out] = if (w != 0) w else BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

pub fn mb_sjis_sb_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len - 1;
    // a nonzero state means we stopped inside an escape sequence of
    // softbank emoji; php jumps straight into that loop
    var in_escape = state.* != 0;

    outer: while (true) {
        if (!in_escape) {
            if (!(p < e and out < limit)) break;
            const c = src[p];
            p += 1;

            if (c == 0x1B) {
                // escape sequence
                if (p == e) {
                    buf[out] = BAD;
                    out += 1;
                    continue;
                }
                const dollar = src[p];
                p += 1;
                if (dollar != '$' or p == e) {
                    buf[out] = BAD;
                    out += 1;
                    continue;
                }
                const c2 = src[p];
                p += 1;
                if ((c2 < 'E' or c2 > 'G') and (c2 < 'O' or c2 > 'Q')) {
                    buf[out] = BAD;
                    out += 1;
                    continue;
                }
                // valid escape; a run of specially encoded softbank emoji follows
                state.* = c2;
            } else if (c <= 0x7F) {
                buf[out] = c;
                out += 1;
                continue;
            } else if (c >= 0xA1 and c <= 0xDF) {
                // kana
                buf[out] = 0xFEC0 + @as(u32, c);
                out += 1;
                continue;
            } else {
                // kanji
                if (p == e) {
                    buf[out] = BAD;
                    out += 1;
                    break;
                }
                const c2 = src[p];
                p += 1;
                var w = sjisIdx(&tables.sjis_mobile_decode_tbl1, c, c2);

                if (w <= 137) {
                    if (mobileSpecial(w)) |x| {
                        buf[out] = x;
                        out += 1;
                        continue;
                    }
                }

                if (w >= emoji.mb_tbl_code2uni_sb1_min and w <= emoji.mb_tbl_code2uni_sb3_max) {
                    var snd: i32 = 0;
                    w = @intCast(cc.sjisEmojiSb2unicode(@intCast(w), &snd));
                    if (w == 0) {
                        w = sjisIdx(&tables.sjis_mobile_decode_tbl1, c, c2);
                        if (w >= cp932ext3_ucs_table_min and w < cp932ext3_ucs_table_max) {
                            w = cp.cp932ext3_ucs_table[w - cp932ext3_ucs_table_min];
                        } else if (w >= (94 * 94) and w < (114 * 94)) {
                            w = w - (94 * 94) + 0xE000;
                        }
                    } else if (snd != 0) {
                        buf[out] = @intCast(snd);
                        out += 1;
                    }
                } else if (w >= cp932ext1_ucs_table_min and w < cp932ext1_ucs_table_max) {
                    w = cp.cp932ext1_ucs_table[w - cp932ext1_ucs_table_min];
                } else if (w < jisx0208_ucs_table_size) {
                    w = jt.jisx0208_ucs_table[w];
                } else if (w >= cp932ext2_ucs_table_min and w < cp932ext2_ucs_table_max) {
                    w = cp.cp932ext2_ucs_table[w - cp932ext2_ucs_table_min];
                } else if (w >= cp932ext3_ucs_table_min and w < cp932ext3_ucs_table_max) {
                    w = cp.cp932ext3_ucs_table[w - cp932ext3_ucs_table_min];
                } else if (w >= (94 * 94) and w < (114 * 94)) {
                    w = w - (94 * 94) + 0xE000;
                } else {
                    if (c == 0x80 or c == 0xA0 or c >= 0xFD) p -= 1;
                    buf[out] = BAD;
                    out += 1;
                    continue;
                }

                buf[out] = if (w != 0) w else BAD;
                out += 1;
                continue;
            }
        }
        in_escape = false;

        // softbank_emoji_escapes
        while (p < e and out < limit) {
            const c = src[p];
            p += 1;
            if (c == 0xF) {
                state.* = 0;
                break;
            }
            var s: i32 = 0;
            if (state.* == 'G' and c >= 0x21 and c <= 0x7A) {
                s = (0x91 - 0x21) * 94;
            } else if (state.* == 'E' and c >= 0x21 and c <= 0x7A) {
                s = (0x8D - 0x21) * 94;
            } else if (state.* == 'F' and c >= 0x21 and c <= 0x7A) {
                s = (0x8E - 0x21) * 94;
            } else if (state.* == 'O' and c >= 0x21 and c <= 0x6D) {
                s = (0x92 - 0x21) * 94;
            } else if (state.* == 'P' and c >= 0x21 and c <= 0x6C) {
                s = (0x95 - 0x21) * 94;
            } else if (state.* == 'Q' and c >= 0x21 and c <= 0x5E) {
                s = (0x96 - 0x21) * 94;
            } else {
                buf[out] = BAD;
                out += 1;
                state.* = 0;
                break;
            }

            var snd: i32 = 0;
            const w = cc.sjisEmojiSb2unicode(s + @as(i32, c) - 0x21, &snd);
            if (w != 0) {
                if (snd != 0) {
                    buf[out] = @intCast(snd);
                    out += 1;
                }
                buf[out] = @intCast(w);
                out += 1;
            } else {
                buf[out] = BAD;
                out += 1;
                state.* = 0;
                break;
            }
        }
        continue :outer;
    }

    in.* = src[p..];
    return out;
}

const Vendor = enum { docomo, kddi, sb };

fn mobileFromWcharFn(comptime v: Vendor) mbfl.FromWcharFn {
    return switch (v) {
        .docomo => &mb_wchar_to_sjis_docomo,
        .kddi => &mb_wchar_to_sjis_kddi,
        .sb => &mb_wchar_to_sjis_sb,
    };
}

// mb_wchar_to_sjis_docomo, _kddi and _sb are the same function in php apart
// from the emoji tables, the keypad/flag/copyright codes, and docomo having
// no flag emoji
fn wcharToSjisMobile(comptime v: Vendor, in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    const self_fn = comptime mobileFromWcharFn(v);
    var ii: usize = 0;
    var len: usize = in.len;
    var w: u32 = 0;
    var s: u32 = 0;
    var reprocess = false;

    if (buf.state != 0) {
        // continue what we were doing on the previous call
        w = buf.state;
        buf.state = 0;
        reprocess = true;
    }

    outer: while (true) {
        if (!reprocess) {
            if (len == 0) break;
            len -= 1;
            w = in[ii];
            ii += 1;
        }
        reprocess = false;
        s = 0;

        process_emoji: {
            if (ucsJis(w)) |x| {
                s = x;
            } else if (w >= 0xE000 and w < (0xE000 + 20 * 94)) {
                // private use area (95ku - 114ku)
                s = w - 0xE000;
                s = (((s / 94) + 0x7F) << 8) | ((s % 94) + 0x21);
                break :process_emoji;
            }

            if (s == 0) {
                if (w == 0xA5) { // YEN SIGN
                    s = 0x216F; // FULLWIDTH YEN SIGN
                } else if (w == 0xFF3C) { // FULLWIDTH REVERSE SOLIDUS
                    s = 0x2140;
                } else if (w == 0x2225) { // PARALLEL TO
                    s = 0x2142;
                } else if (w == 0xFF0D) { // FULLWIDTH HYPHEN-MINUS
                    s = 0x215D;
                } else if (w == 0xFFE0) { // FULLWIDTH CENT SIGN
                    s = 0x2171;
                } else if (w == 0xFFE1) { // FULLWIDTH POUND SIGN
                    s = 0x2172;
                } else if (w == 0xFFE2) { // FULLWIDTH NOT SIGN
                    s = 0x224C;
                }
            }

            if (w != 0 and (s == 0 or s >= 0x8080)) {
                s = 0;

                for (cp.cp932ext1_ucs_table, 0..) |u, i| {
                    if (w == u) {
                        s = @intCast((((i / 94) + 0x2D) << 8) + (i % 94) + 0x21);
                        break :process_emoji;
                    }
                }

                for (cp.cp932ext2_ucs_table, 0..) |u, i| {
                    if (w == u) {
                        s = @intCast((((i / 94) + 0x79) << 8) + (i % 94) + 0x21);
                        break :process_emoji;
                    }
                }
            }
        }

        // sjis-mobile keypad emoji decode to a digit plus the combining
        // keycap U+20E3; going back, such pairs become one emoji again
        emit_output: {
            if (w == '#' or (w >= '0' and w <= '9')) {
                if (len == 0) {
                    if (end) {
                        break :emit_output;
                    } else {
                        // another buffer of code points is coming; reprocess w then
                        buf.state = w;
                        break :outer;
                    }
                }
                const w2 = in[ii];
                ii += 1;
                len -= 1;
                if (w2 == 0x20E3) {
                    const keypad: [3]u32 = switch (v) {
                        .docomo => .{ 0x2964, 0x296F, 0x2966 },
                        .kddi => .{ 0x25BC, 0x2830, 0x27A6 },
                        .sb => .{ 0x2817, 0x282c, 0x2823 },
                    };
                    if (w == '#') {
                        s = keypad[0];
                    } else if (w == '0') {
                        s = keypad[1];
                    } else { // '1'-'9'
                        s = keypad[2] + (w - '1');
                    }
                    s = kuten(s);
                } else {
                    ii -= 1;
                    len += 1;
                }
            } else if (v != .docomo and w >= cc.nflags('C') and w <= cc.nflags('U')) { // C for CN, U for US
                if (len == 0) {
                    if (end) {
                        try buf.illegal(w, self_fn);
                    } else {
                        // reprocess w when called again with another buffer
                        buf.state = w;
                    }
                    break :outer;
                }
                const w2 = in[ii];
                ii += 1;
                len -= 1;
                if (w2 >= cc.nflags('B') and w2 <= cc.nflags('U')) { // B for GB, U for RU
                    for (0..10) |i| {
                        if (w == cc.nflags(cc.nflags_s[i][0]) and w2 == cc.nflags(cc.nflags_s[i][1])) {
                            s = @intCast(if (v == .kddi) cc.nflags_code_kddi[i] else cc.nflags_code_sb[i]);
                            s = kuten(s);
                            break :emit_output;
                        }
                    }
                }
                ii -= 1;
                len += 1;
                try buf.illegal(w, self_fn);
                continue :outer;
            } else if (w == 0xA9) { // copyright sign
                s = kuten(switch (v) {
                    .docomo => 0x29B5,
                    .kddi => 0x27DC,
                    .sb => 0x2855,
                });
            } else if (w == 0xAE) { // registered sign
                s = kuten(switch (v) {
                    .docomo => 0x29BA,
                    .kddi => 0x27DD,
                    .sb => 0x2856,
                });
            } else {
                switch (v) {
                    .docomo => {
                        if (w >= emoji.mb_tbl_uni_docomo2code2_min and w <= emoji.mb_tbl_uni_docomo2code2_max) {
                            const i = cc.bisecSrch2(w, &emoji.mb_tbl_uni_docomo2code2_key, emoji.mb_tbl_uni_docomo2code2_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_docomo2code2_value[@intCast(i)]);
                        } else if (w >= emoji.mb_tbl_uni_docomo2code3_min and w <= emoji.mb_tbl_uni_docomo2code3_max) {
                            const i = cc.bisecSrch2(w - 0x10000, &emoji.mb_tbl_uni_docomo2code3_key, emoji.mb_tbl_uni_docomo2code3_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_docomo2code3_value[@intCast(i)]);
                        } else if (w >= emoji.mb_tbl_uni_docomo2code5_min and w <= emoji.mb_tbl_uni_docomo2code5_max) {
                            const i = cc.bisecSrch2(w - 0xF0000, &emoji.mb_tbl_uni_docomo2code5_key, emoji.mb_tbl_uni_docomo2code5_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_docomo2code5_val[@intCast(i)]);
                        }
                    },
                    .kddi => {
                        if (w >= emoji.mb_tbl_uni_kddi2code2_min and w <= emoji.mb_tbl_uni_kddi2code2_max) {
                            const i = cc.bisecSrch2(w, &emoji.mb_tbl_uni_kddi2code2_key, emoji.mb_tbl_uni_kddi2code2_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_kddi2code2_value[@intCast(i)]);
                        } else if (w >= emoji.mb_tbl_uni_kddi2code3_min and w <= emoji.mb_tbl_uni_kddi2code3_max) {
                            const i = cc.bisecSrch2(w - 0x10000, &emoji.mb_tbl_uni_kddi2code3_key, emoji.mb_tbl_uni_kddi2code3_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_kddi2code3_value[@intCast(i)]);
                        } else if (w >= emoji.mb_tbl_uni_kddi2code5_min and w <= emoji.mb_tbl_uni_kddi2code5_max) {
                            const i = cc.bisecSrch2(w - 0xF0000, &emoji.mb_tbl_uni_kddi2code5_key, emoji.mb_tbl_uni_kddi2code5_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_kddi2code5_val[@intCast(i)]);
                        }
                    },
                    .sb => {
                        if (w >= emoji.mb_tbl_uni_sb2code2_min and w <= emoji.mb_tbl_uni_sb2code2_max) {
                            const i = cc.bisecSrch2(w, &emoji.mb_tbl_uni_sb2code2_key, emoji.mb_tbl_uni_sb2code2_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_sb2code2_value[@intCast(i)]);
                        } else if (w >= emoji.mb_tbl_uni_sb2code3_min and w <= emoji.mb_tbl_uni_sb2code3_max) {
                            const i = cc.bisecSrch2(w - 0x10000, &emoji.mb_tbl_uni_sb2code3_key, emoji.mb_tbl_uni_sb2code3_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_sb2code3_value[@intCast(i)]);
                        } else if (w >= emoji.mb_tbl_uni_sb2code5_min and w <= emoji.mb_tbl_uni_sb2code5_max) {
                            const i = cc.bisecSrch2(w - 0xF0000, &emoji.mb_tbl_uni_sb2code5_key, emoji.mb_tbl_uni_sb2code5_key.len);
                            if (i >= 0) s = kuten(emoji.mb_tbl_uni_sb2code5_val[@intCast(i)]);
                        }
                    },
                }
            }
        }

        if (s == 0 and w != 0) {
            try buf.illegal(w, self_fn);
        } else if (s <= 0xFF) {
            try buf.add(s);
        } else {
            try addSjis(buf, s);
        }
    }
}

pub fn mb_wchar_to_sjis_docomo(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    return wcharToSjisMobile(.docomo, in, buf, end);
}

pub fn mb_wchar_to_sjis_kddi(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    return wcharToSjisMobile(.kddi, in, buf, end);
}

pub fn mb_wchar_to_sjis_sb(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    return wcharToSjisMobile(.sb, in, buf, end);
}

// SJIS-2004

pub fn mb_sjis2004_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len - 1;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c <= 0x7F) {
            if (c == 0x5C) {
                buf[out] = 0xA5;
            } else if (c == 0x7E) {
                buf[out] = 0x203E;
            } else {
                buf[out] = c;
            }
            out += 1;
        } else if (c >= 0xA1 and c <= 0xDF) {
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            const w1 = sjisIdx(&tables.sjis_mobile_decode_tbl1, c, c2);

            // combining characters
            if (w1 >= 0x0170 and w1 <= 0x03F1) {
                const k = cc.bisecSrch2(w1, &j4.jisx0213_u2_key_b, jisx0213_u2_tbl_len);
                if (k >= 0) {
                    const ku: usize = @intCast(k);
                    buf[out] = j4.jisx0213_u2_tbl[2 * ku];
                    buf[out + 1] = j4.jisx0213_u2_tbl[2 * ku + 1];
                    out += 2;
                    continue;
                }
            }

            // bmp
            if (w1 < jisx0213_ucs_table_size) {
                const w: u32 = j4.jisx0213_ucs_table[w1];
                if (w != 0) {
                    buf[out] = w;
                    out += 1;
                    continue;
                }
            }

            // cjk unified ideographs extension b (U+2XXXX)
            const k = cc.bisecSrch2(w1, &j4.jisx0213_jis_u5_key, jisx0213_u5_tbl_len);
            if (k >= 0) {
                buf[out] = @as(u32, j4.jisx0213_jis_u5_tbl[@intCast(k)]) + 0x20000;
            } else {
                if (c == 0x80 or c == 0xA0 or c >= 0xFD) p -= 1;
                buf[out] = BAD;
            }
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

// the jis x 0213 lookups shared by mb_wchar_to_sjis2004 and
// mb_wchar_to_eucjp2004, from "major japanese chars" on
inline fn jisx0213Lookup(w: u32, s0: u32) u32 {
    var s = s0;

    // major japanese chars: U+4E00-U+9FFF
    if (s == 0) {
        for (0..uni2jis_tbl_len) |k| {
            const lo: u32 = @intCast(j4.uni2jis_tbl_range[k][0]);
            const hi: u32 = @intCast(j4.uni2jis_tbl_range[k][1]);
            if (w >= lo and w <= hi) {
                s = uni2jis_tbl[k][w - lo];
                break;
            }
        }
    }

    // japanese chars in the compressed mapping area: U+1E00-U+4DBF
    if (s == 0 and w >= j4.ucs_c1_jisx0213_min and w <= j4.ucs_c1_jisx0213_max) {
        const k = cc.bisecSrch(w, &j4.ucs_c1_jisx0213_tbl, ucs_c1_jisx0213_tbl_len);
        if (k >= 0) {
            const ku: usize = @intCast(k);
            s = @as(u32, j4.ucs_c1_jisx0213_ofst[ku]) +% w -% j4.ucs_c1_jisx0213_tbl[2 * ku];
        }
    }

    // japanese chars in cjk unified ideographs ext. b (U+2XXXX)
    if (s == 0 and w >= j4.jisx0213_u5_tbl_min and w <= j4.jisx0213_u5_tbl_max) {
        const k = cc.bisecSrch2(w - 0x20000, &j4.jisx0213_u5_jis_key, jisx0213_u5_tbl_len);
        if (k >= 0) {
            s = j4.jisx0213_u5_jis_tbl[@intCast(k)];
        }
    }

    if (s == 0) {
        // cjk compatibility forms: U+FE30-U+FE4F
        if (w == 0xFE45) {
            s = 0x233E;
        } else if (w == 0xFE46) {
            s = 0x233D;
        } else if (w >= 0xF91D and w <= 0xF9DC) {
            // cjk compatibility ideographs: U+F900-U+F92A
            const k = cc.bisecSrch2(w, &j4.ucs_r2b_jisx0213_cmap_key, ucs_r2b_jisx0213_cmap_len);
            if (k >= 0) {
                s = j4.ucs_r2b_jisx0213_cmap_val[@intCast(k)];
            }
        }
    }

    return s;
}

// the combining character check at the top of mb_wchar_to_sjis2004 and
// mb_wchar_to_eucjp2004. null means php returns here, saving w in buf.state
inline fn jisx0213Combining(w: u32, in: []const u32, ii: *usize, len: *usize, buf: *mbfl.ConvertBuf, end: bool) ?u32 {
    var s: u32 = 0;
    if (w == 0xE6 or (w >= 0x254 and w <= 0x2E9) or (w >= 0x304B and w <= 0x3053) or (w >= 0x30AB and w <= 0x30C8) or w == 0x31F7) {
        var k: usize = 0;
        while (k < jisx0213_u2_tbl_len) : (k += 1) {
            if (w == j4.jisx0213_u2_tbl[2 * k]) {
                if (len.* == 0) {
                    if (!end) {
                        buf.state = w;
                        return null;
                    }
                } else {
                    const w2 = in[ii.*];
                    ii.* += 1;
                    len.* -= 1;
                    if ((w == 0x254 or w == 0x28C or w == 0x259 or w == 0x25A) and w2 == 0x301) {
                        k += 1;
                    }
                    if (w2 == j4.jisx0213_u2_tbl[2 * k + 1]) {
                        s = j4.jisx0213_u2_key[k];
                        break;
                    }
                    ii.* -= 1;
                    len.* += 1;
                }

                // fallback
                s = j4.jisx0213_u2_fb_tbl[k];
                break;
            }
        }
    }
    return s;
}

pub fn mb_wchar_to_sjis2004(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var ii: usize = 0;
    var len: usize = in.len;
    var w: u32 = 0;
    var reprocess = false;

    if (buf.state != 0) {
        w = buf.state;
        buf.state = 0;
        reprocess = true;
    }

    while (true) {
        if (!reprocess) {
            if (len == 0) break;
            len -= 1;
            w = in[ii];
            ii += 1;
        }
        reprocess = false;

        var s: u32 = jisx0213Combining(w, in, &ii, &len, buf, end) orelse return;
        s = jisx0213Lookup(w, s);

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_sjis2004);
        } else if (s <= 0xFF) {
            try buf.add(s);
        } else {
            try addSjis(buf, s);
        }
    }
}

// CP932, SJIS-win

pub fn mb_cp932_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;

    while (p < e and out < buf.len) {
        const c = src[p];
        p += 1;

        if (c < 0x80) {
            buf[out] = c;
            out += 1;
        } else if (c > 0xA0 and c < 0xE0) {
            // kana
            buf[out] = 0xFEC0 + @as(u32, c);
            out += 1;
        } else {
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            var w: u32 = 0;
            const s = sjisIdx(&tables.sjis_mobile_decode_tbl1, c, c2);

            if (s <= 137) {
                if (mobileSpecial(s)) |x| w = x;
            }

            if (w == 0) {
                if (s >= cp932ext1_ucs_table_min and s < cp932ext1_ucs_table_max) {
                    w = cp.cp932ext1_ucs_table[s - cp932ext1_ucs_table_min];
                } else if (s < jisx0208_ucs_table_size) {
                    w = jt.jisx0208_ucs_table[s];
                } else if (s >= cp932ext2_ucs_table_min and s < cp932ext2_ucs_table_max) {
                    w = cp.cp932ext2_ucs_table[s - cp932ext2_ucs_table_min];
                } else if (s >= cp932ext3_ucs_table_min and s < cp932ext3_ucs_table_max) {
                    w = cp.cp932ext3_ucs_table[s - cp932ext3_ucs_table_min];
                } else if (s >= (94 * 94) and s < (114 * 94)) {
                    w = s - (94 * 94) + 0xE000;
                }
            }

            if (w == 0) {
                if (c == 0x80 or c == 0xA0 or c >= 0xFD) p -= 1;
                w = BAD;
            }
            buf[out] = w;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

// mb_wchar_to_cp932 and mb_wchar_to_sjiswin differ only in where they send
// U+00A5 and U+203E; both report errors through mb_wchar_to_cp932
fn wcharToCp932(comptime sjiswin: bool, in: []const u32, buf: *mbfl.ConvertBuf) mbfl.Error!void {
    for (in) |w| {
        var s1: u32 = 0;
        var s2: u32 = 0;

        if (w >= ucs_a1_jis_table_min and w < ucs_a1_jis_table_max) {
            s1 = jt.ucs_a1_jis_table[w - ucs_a1_jis_table_min];
        } else if (!sjiswin and w == 0x203E) {
            s1 = 0x7E;
        } else if (w >= ucs_a2_jis_table_min and w < ucs_a2_jis_table_max) {
            s1 = jt.ucs_a2_jis_table[w - ucs_a2_jis_table_min];
        } else if (w >= ucs_i_jis_table_min and w < ucs_i_jis_table_max) {
            s1 = jt.ucs_i_jis_table[w - ucs_i_jis_table_min];
        } else if (w >= ucs_r_jis_table_min and w < ucs_r_jis_table_max) {
            s1 = jt.ucs_r_jis_table[w - ucs_r_jis_table_min];
        } else if (w >= 0xE000 and w < (0xE000 + 20 * 94)) {
            s1 = w - 0xE000;
            const c1 = s1 / 94 + 0x7F;
            const c2 = s1 % 94 + 0x21;
            s1 = (c1 << 8) | c2;
            s2 = 1;
        }

        if (w == 0xA5) { // YEN SIGN
            s1 = if (sjiswin) 0x216F else 0x5C; // sjis-win: FULLWIDTH YEN SIGN
        } else if (w == 0xFF3C) { // FULLWIDTH REVERSE SOLIDUS
            s1 = 0x2140;
        } else if (w == 0x2225) { // PARALLEL TO
            s1 = 0x2142;
        } else if (w == 0xFF0D) { // FULLWIDTH HYPHEN-MINUS
            s1 = 0x215D;
        } else if (w == 0xFFE0) { // FULLWIDTH CENT SIGN
            s1 = 0x2171;
        } else if (w == 0xFFE1) { // FULLWIDTH POUND SIGN
            s1 = 0x2172;
        } else if (w == 0xFFE2) { // FULLWIDTH NOT SIGN
            s1 = 0x224C;
        } else if (w == 0) {
            try buf.add(0);
            continue;
        }

        emit_output: {
            if (s1 == 0 or (s1 >= 0x8080 and s2 == 0)) { // not found or jis x 0212
                if (cc.binarySearchPairedSortedTable(w, &cp.cp932ext1_ucs_table_paired_sorted)) |lookup| {
                    const l: u32 = lookup;
                    s1 = ((l / 94 + 0x2D) << 8) + (l % 94 + 0x21);
                    break :emit_output;
                }

                if (cc.binarySearchPairedSortedTable(w, &cp.cp932ext3_ucs_table_paired_sorted)) |lookup| {
                    const l: u32 = lookup;
                    s1 = ((l / 94 + 0x93) << 8) + (l % 94 + 0x21);
                    break :emit_output;
                }

                try buf.illegal(w, &mb_wchar_to_cp932);
                continue;
            }
        }

        if (s1 < 0x100) {
            try buf.add(s1);
        } else {
            try addSjis(buf, s1);
        }
    }
}

pub fn mb_wchar_to_cp932(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    return wcharToCp932(false, in, buf);
}

pub fn mb_wchar_to_sjiswin(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    return wcharToCp932(true, in, buf);
}

// EUC-JP

pub fn mb_eucjp_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;

    while (p < e and out < buf.len) {
        const c = src[p];
        p += 1;

        if (c < 0x80) {
            buf[out] = c;
        } else if (c >= 0xA1 and c <= 0xFE and p < e) {
            // jis x 0208
            const c2 = src[p];
            p += 1;
            if (c2 >= 0xA1 and c2 <= 0xFE) {
                const s: u32 = (@as(u32, c) - 0xA1) * 94 + c2 - 0xA1;
                if (s < jisx0208_ucs_table_size) {
                    var w: u32 = jt.jisx0208_ucs_table[s];
                    if (w == 0) w = BAD;
                    buf[out] = w;
                } else {
                    buf[out] = BAD;
                }
            } else {
                buf[out] = BAD;
            }
        } else if (c == 0x8E and p < e) {
            // kana
            const c2 = src[p];
            p += 1;
            buf[out] = if (c2 >= 0xA1 and c2 <= 0xDF) 0xFEC0 + @as(u32, c2) else BAD;
        } else if (c == 0x8F) {
            // jis x 0212
            if (e - p >= 2) {
                const c2 = src[p];
                const c3 = src[p + 1];
                p += 2;
                if (c3 >= 0xA1 and c3 <= 0xFE and c2 >= 0xA1 and c2 <= 0xFE) {
                    const s: u32 = (@as(u32, c2) - 0xA1) * 94 + c3 - 0xA1;
                    if (s < jisx0212_ucs_table_size) {
                        var w: u32 = jt.jisx0212_ucs_table[s];
                        if (w == 0) w = BAD;
                        buf[out] = w;
                    } else {
                        buf[out] = BAD;
                    }
                } else {
                    buf[out] = BAD;
                }
            } else {
                buf[out] = BAD;
                p = e; // jump to end of string
            }
        } else {
            buf[out] = BAD;
        }
        out += 1;
    }

    in.* = src[p..];
    return out;
}

pub fn mb_wchar_to_eucjp(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w == 0xAF) { // U+00AF is MACRON
            s = 0xA2B4; // use the jis x 0212 overline
        } else if (ucsJis(w)) |x| {
            s = x;
        }

        if (s == 0) {
            if (w == 0xFF3C) { // FULLWIDTH REVERSE SOLIDUS
                s = 0x2140;
            } else if (w == 0x2225) { // PARALLEL TO
                s = 0x2142;
            } else if (w == 0xFF0D) { // FULLWIDTH HYPHEN-MINUS
                s = 0x215D;
            } else if (w == 0xFFE0) { // FULLWIDTH CENT SIGN
                s = 0x2171;
            } else if (w == 0xFFE1) { // FULLWIDTH POUND SIGN
                s = 0x2172;
            } else if (w == 0xFFE2) { // FULLWIDTH NOT SIGN
                s = 0x224C;
            } else if (w == 0) {
                try buf.add(0);
                continue;
            } else {
                try buf.illegal(w, &mb_wchar_to_eucjp);
                continue;
            }
        }

        if (s < 0x80) {
            try buf.add(s);
        } else if (s < 0x100) {
            try buf.add2(0x8E, s);
        } else if (s < 0x8080) {
            try buf.add2(((s >> 8) & 0xFF) | 0x80, (s & 0xFF) | 0x80);
        } else {
            try buf.add3(0x8F, ((s >> 8) & 0xFF) | 0x80, (s & 0xFF) | 0x80);
        }
    }
}

// eucJP-win

pub fn mb_eucjpwin_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;

    while (p < e and out < buf.len) {
        const c = src[p];
        p += 1;

        if (c < 0x80) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xFE and p < e) {
            const c2 = src[p];
            p += 1;

            if (c2 >= 0xA1 and c2 <= 0xFE) {
                const s: u32 = (@as(u32, c) - 0xA1) * 94 + c2 - 0xA1;
                var w: u32 = 0;

                if (s <= 137) {
                    if (mobileSpecial(s)) |x| w = x;
                }

                if (w == 0) {
                    if (s >= cp932ext1_ucs_table_min and s < cp932ext1_ucs_table_max) {
                        w = cp.cp932ext1_ucs_table[s - cp932ext1_ucs_table_min];
                    } else if (s < jisx0208_ucs_table_size) {
                        w = jt.jisx0208_ucs_table[s];
                    } else if (s >= (84 * 94)) {
                        w = s - (84 * 94) + 0xE000;
                    }
                }

                if (w == 0) w = BAD;
                buf[out] = w;
            } else {
                buf[out] = BAD;
            }
            out += 1;
        } else if (c == 0x8E and p < e) {
            const c2 = src[p];
            p += 1;
            if (c2 >= 0xA1 and c2 <= 0xDF) {
                buf[out] = 0xFEC0 + @as(u32, c2);
            } else {
                buf[out] = BAD;
            }
            out += 1;
        } else if (c == 0x8F and p < e) {
            const c2 = src[p];
            p += 1;
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                continue;
            }
            const c3 = src[p];
            p += 1;

            if (c2 >= 0xA1 and c2 <= 0xFE and c3 >= 0xA1 and c3 <= 0xFE) {
                var s: u32 = (@as(u32, c2) - 0xA1) * 94 + c3 - 0xA1;
                var w: u32 = 0;

                if (s < jisx0212_ucs_table_size) {
                    w = jt.jisx0212_ucs_table[s];
                    if (w == 0x7E) w = 0xFF5E; // FULLWIDTH TILDE
                } else if (s >= (82 * 94) and s < (84 * 94)) {
                    s = (@as(u32, c2) << 8) | c3;
                    for (0..cp932ext3_eucjp_table_size) |i| {
                        if (cpt.cp932ext3_eucjp_table[i] == s) {
                            w = cp.cp932ext3_ucs_table[i];
                            break;
                        }
                    }
                } else if (s >= (84 * 94)) {
                    w = s - (84 * 94) + 0xE000 + (94 * 10);
                }

                if (w == 0xA6) w = 0xFFE4; // FULLWIDTH BROKEN BAR

                if (w == 0) w = BAD;
                buf[out] = w;
            } else {
                buf[out] = BAD;
            }
            out += 1;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

pub fn mb_wchar_to_eucjpwin(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w == 0) {
            try buf.add(0);
            continue;
        } else if (w == 0xAF) { // U+00AF is MACRON
            s = 0xA2B4; // use the jis x 0212 overline
        } else if (w == 0x203E) {
            s = 0x7E;
        } else if (ucsJis(w)) |x| {
            s = x;
        } else if (w >= 0xE000 and w < (0xE000 + 10 * 94)) {
            s = w - 0xE000;
            s = ((s / 94 + 0x75) << 8) + (s % 94) + 0x21;
        } else if (w >= (0xE000 + 10 * 94) and w < (0xE000 + 20 * 94)) {
            s = w - (0xE000 + 10 * 94);
            s = ((s / 94 + 0xF5) << 8) + (s % 94) + 0xA1;
        }

        if (s == 0xA2F1) s = 0x2D62; // NUMERO SIGN

        if (s == 0) {
            if (w == 0xA5) { // YEN SIGN
                s = 0x5C;
            } else if (w == 0x2014) { // EM DASH
                s = 0x213D;
            } else if (w == 0xFF3C) { // FULLWIDTH REVERSE SOLIDUS
                s = 0x2140;
            } else if (w == 0x2225) { // PARALLEL TO
                s = 0x2142;
            } else if (w == 0xFF0D) { // FULLWIDTH HYPHEN-MINUS
                s = 0x215D;
            } else if (w == 0xFFE0) { // FULLWIDTH CENT SIGN
                s = 0x2171;
            } else if (w == 0xFFE1) { // FULLWIDTH POUND SIGN
                s = 0x2172;
            } else if (w == 0xFFE2) { // FULLWIDTH NOT SIGN
                s = 0x224C;
            } else {
                for (cp.cp932ext1_ucs_table, 0..) |u, i| {
                    if (u == w) {
                        s = @intCast((((i / 94) + (cp932ext1_ucs_table_min / 94) + 0x21) << 8) + (i % 94) + 0x21);
                        break;
                    }
                }

                if (s == 0) {
                    for (cp.cp932ext3_ucs_table, 0..) |u, i| {
                        if (u == w) {
                            s = cpt.cp932ext3_eucjp_table[i];
                            break;
                        }
                    }
                }
            }
        }

        if (s == 0) {
            try buf.illegal(w, &mb_wchar_to_eucjpwin);
        } else if (s < 0x80) {
            try buf.add(s);
        } else if (s < 0x100) {
            try buf.add2(0x8E, s);
        } else if (s < 0x8080) {
            try buf.add2(((s >> 8) & 0xFF) | 0x80, (s & 0xFF) | 0x80);
        } else {
            try buf.add3(0x8F, ((s >> 8) & 0xFF) | 0x80, (s & 0xFF) | 0x80);
        }
    }
}

// CP51932

pub fn mb_cp51932_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;

    while (p < e and out < buf.len) {
        const c = src[p];
        p += 1;

        if (c < 0x80) {
            buf[out] = c;
        } else if (c >= 0xA1 and c <= 0xFE and p < e) {
            const c2 = src[p];
            p += 1;
            if (c2 >= 0xA1 and c2 <= 0xFE) {
                const s: u32 = (@as(u32, c) - 0xA1) * 94 + c2 - 0xA1;
                var w: u32 = 0;

                if (s <= 137) {
                    if (mobileSpecial(s)) |x| w = x;
                }

                if (w == 0) {
                    if (s >= cp932ext1_ucs_table_min and s < cp932ext1_ucs_table_max) {
                        w = cp.cp932ext1_ucs_table[s - cp932ext1_ucs_table_min];
                    } else if (s < jisx0208_ucs_table_size) {
                        w = jt.jisx0208_ucs_table[s];
                    } else if (s >= cp932ext2_ucs_table_min and s < cp932ext2_ucs_table_max) {
                        w = cp.cp932ext2_ucs_table[s - cp932ext2_ucs_table_min];
                    }
                }

                if (w == 0) w = BAD;
                buf[out] = w;
            } else {
                buf[out] = BAD;
            }
        } else if (c == 0x8E and p < e) {
            const c2 = src[p];
            p += 1;
            if (c2 >= 0xA1 and c2 <= 0xDF) {
                buf[out] = 0xFEC0 + @as(u32, c2);
            } else {
                buf[out] = BAD;
            }
        } else {
            buf[out] = BAD;
        }
        out += 1;
    }

    in.* = src[p..];
    return out;
}

pub fn mb_wchar_to_cp51932(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w == 0) {
            try buf.add(0);
            continue;
        } else if (ucsJis(w)) |x| {
            s = x;
        }

        if (s >= 0x8080) s = 0; // jis x 0212 isn't supported

        if (s == 0) found_it: {
            if (w == 0xA5) { // YEN SIGN
                s = 0x216F; // FULLWIDTH YEN SIGN
            } else if (w == 0xFF3C) { // FULLWIDTH REVERSE SOLIDUS
                s = 0x2140;
            } else if (w == 0x2225) { // PARALLEL TO
                s = 0x2142;
            } else if (w == 0xFF0D) { // FULLWIDTH HYPHEN-MINUS
                s = 0x215D;
            } else if (w == 0xFFE0) { // FULLWIDTH CENT SIGN
                s = 0x2171;
            } else if (w == 0xFFE1) { // FULLWIDTH POUND SIGN
                s = 0x2172;
            } else if (w == 0xFFE2) { // FULLWIDTH NOT SIGN
                s = 0x224C;
            } else {
                for (cp.cp932ext1_ucs_table, 0..) |u, i| {
                    if (u == w) {
                        s = @intCast(((i / 94 + 0x2D) << 8) + (i % 94) + 0x21);
                        break :found_it;
                    }
                }

                for (cp.cp932ext2_ucs_table, 0..) |u, i| {
                    if (u == w) {
                        s = @intCast(((i / 94 + 0x79) << 8) + (i % 94) + 0x21);
                        break :found_it;
                    }
                }
            }
        }

        if (s == 0 or s >= 0x8080) {
            try buf.illegal(w, &mb_wchar_to_cp51932);
        } else if (s < 0x80) {
            try buf.add(s);
        } else if (s < 0x100) {
            try buf.add2(0x8E, s);
        } else {
            try buf.add2(((s >> 8) & 0xFF) | 0x80, (s & 0xFF) | 0x80);
        }
    }
}

// EUC-JP-2004

pub fn mb_eucjp2004_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const src = in.*;
    const e = src.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len - 1;

    while (p < e and out < limit) {
        const c = src[p];
        p += 1;

        if (c <= 0x7F) {
            buf[out] = c;
            out += 1;
        } else if (c >= 0xA1 and c <= 0xFE) {
            // kanji
            if (p == e) {
                buf[out] = BAD;
                out += 1;
                break;
            }
            const c2 = src[p];
            p += 1;
            if (c2 <= 0xA0 or c2 == 0xFF) {
                buf[out] = BAD;
                out += 1;
                continue;
            }

            const s1: u32 = @as(u32, c) - 0x80;
            const s2: u32 = @as(u32, c2) - 0x80;
            var w1: u32 = (s1 << 8) | s2;
            var w: u32 = 0;

            // combining characters
            if ((w1 >= 0x2477 and w1 <= 0x2479) or (w1 >= 0x2479 and w1 <= 0x247B) or (w1 >= 0x2577 and w1 <= 0x257E) or w1 == 0x2678 or w1 == 0x2B44 or (w1 >= 0x2B48 and w1 <= 0x2B4F) or (w1 >= 0x2B65 and w1 <= 0x2B66)) {
                const k = cc.bisecSrch2(w1, &j4.jisx0213_u2_key, jisx0213_u2_tbl_len);
                if (k >= 0) {
                    const ku: usize = @intCast(k);
                    buf[out] = j4.jisx0213_u2_tbl[2 * ku];
                    buf[out + 1] = j4.jisx0213_u2_tbl[2 * ku + 1];
                    out += 2;
                    continue;
                }
            }

            // bmp
            w1 = (s1 - 0x21) * 94 + s2 - 0x21;
            if (w1 < jisx0213_ucs_table_size) {
                w = j4.jisx0213_ucs_table[w1];
            }

            // cjk unified ideographs ext. b (U+2XXXX)
            if (w == 0) {
                const k = cc.bisecSrch2(w1, &j4.jisx0213_jis_u5_key, jisx0213_u5_tbl_len);
                if (k >= 0) {
                    w = @as(u32, j4.jisx0213_jis_u5_tbl[@intCast(k)]) + 0x20000;
                }
            }

            buf[out] = if (w != 0) w else BAD;
            out += 1;
        } else if (c == 0x8E and p < e) {
            // kana
            const c2 = src[p];
            p += 1;
            if (c2 >= 0xA1 and c2 <= 0xDF) {
                buf[out] = 0xFEC0 + @as(u32, c2);
            } else {
                buf[out] = BAD;
            }
            out += 1;
        } else if (c == 0x8F and p < e) {
            const c2 = src[p];
            p += 1;
            if ((c2 == 0xA1 or (c2 >= 0xA3 and c2 <= 0xA5) or c2 == 0xA8 or (c2 >= 0xAC and c2 <= 0xAF) or (c2 >= 0xEE and c2 <= 0xFE)) and p < e) {
                const c3 = src[p];
                p += 1;

                if (c3 < 0xA1 or c3 == 0xFF) {
                    buf[out] = BAD;
                    out += 1;
                    continue;
                }

                const s1: u32 = @as(u32, c2) - 0xA1;
                const s2: u32 = @as(u32, c3) - 0xA1;

                if (((s1 <= 4 and s1 != 1) or s1 == 7 or (s1 >= 11 and s1 <= 14) or (s1 >= 77 and s1 < 94)) and s2 < 94) {
                    var k: i64 = 0;
                    while (k < jisx0213_p2_ofst_len) : (k += 1) {
                        if (s1 == j4.jisx0213_p2_ofst[@intCast(k)]) break;
                    }
                    k -= j4.jisx0213_p2_ofst[@intCast(k)];

                    // japanese chars in the bmp
                    const s: u32 = @intCast((@as(i64, s1) + 94 + k) * 94 + s2);
                    var w: u32 = j4.jisx0213_ucs_table[s];

                    // japanese chars in cjk unified ideographs ext. b (U+2XXXX)
                    if (w == 0) {
                        const k2 = cc.bisecSrch2(s, &j4.jisx0213_jis_u5_key, jisx0213_u5_tbl_len);
                        if (k2 >= 0) {
                            w = @as(u32, j4.jisx0213_jis_u5_tbl[@intCast(k2)]) + 0x20000;
                        }
                    }

                    buf[out] = if (w != 0) w else BAD;
                } else {
                    buf[out] = BAD;
                }
            } else {
                buf[out] = BAD;
            }
            out += 1;
        } else {
            buf[out] = BAD;
            out += 1;
        }
    }

    in.* = src[p..];
    return out;
}

pub fn mb_wchar_to_eucjp2004(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var ii: usize = 0;
    var len: usize = in.len;
    var w: u32 = 0;
    var reprocess = false;

    if (buf.state != 0) {
        w = buf.state;
        buf.state = 0;
        reprocess = true;
    }

    while (true) {
        if (!reprocess) {
            if (len == 0) break;
            len -= 1;
            w = in[ii];
            ii += 1;
        }
        reprocess = false;

        // 1st char of combining characters
        var s: u32 = jisx0213Combining(w, in, &ii, &len, buf, end) orelse return;
        s = jisx0213Lookup(w, s);

        if (s == 0 and w != 0) {
            try buf.illegal(w, &mb_wchar_to_eucjp2004);
        } else if (s <= 0x7F) {
            try buf.add(s);
        } else if (s <= 0xFF) {
            try buf.add2(0x8E, s);
        } else if (s <= 0x7EFF) {
            try buf.add2(((s >> 8) & 0xFF) + 0x80, (s & 0xFF) + 0x80);
        } else {
            const s2 = s & 0xFF;
            const k: usize = ((s >> 8) & 0xFF) - 0x7F;
            s = @as(u32, j4.jisx0213_p2_ofst[k]) + 0x21;
            try buf.add3(0x8F, s | 0x80, s2 | 0x80);
        }
    }
}

// encoding descriptors

pub const mbfl_encoding_sjis = mbfl.Encoding{
    .no_encoding = .sjis,
    .name = "SJIS",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "x-sjis", "SHIFT-JIS" },
    .mblen_table = &tables.mblen_table_sjis,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_sjis_to_wchar,
    .from_wchar = &mb_wchar_to_sjis,
};

pub const mbfl_encoding_sjis_mac = mbfl.Encoding{
    .no_encoding = .sjis_mac,
    .name = "SJIS-mac",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "MacJapanese", "x-Mac-Japanese" },
    .mblen_table = &tables.mblen_table_sjismac,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_sjismac_to_wchar,
    .from_wchar = &mb_wchar_to_sjismac,
};

pub const mbfl_encoding_sjis_docomo = mbfl.Encoding{
    .no_encoding = .sjis_docomo,
    .name = "SJIS-Mobile#DOCOMO",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "SJIS-DOCOMO", "shift_jis-imode", "x-sjis-emoji-docomo" },
    .mblen_table = &tables.mblen_table_sjis_mobile,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_sjis_docomo_to_wchar,
    .from_wchar = &mb_wchar_to_sjis_docomo,
};

pub const mbfl_encoding_sjis_kddi = mbfl.Encoding{
    .no_encoding = .sjis_kddi,
    .name = "SJIS-Mobile#KDDI",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "SJIS-KDDI", "shift_jis-kddi", "x-sjis-emoji-kddi" },
    .mblen_table = &tables.mblen_table_sjis_mobile,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_sjis_kddi_to_wchar,
    .from_wchar = &mb_wchar_to_sjis_kddi,
};

pub const mbfl_encoding_sjis_sb = mbfl.Encoding{
    .no_encoding = .sjis_sb,
    .name = "SJIS-Mobile#SOFTBANK",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "SJIS-SOFTBANK", "shift_jis-softbank", "x-sjis-emoji-softbank" },
    .mblen_table = &tables.mblen_table_sjis_mobile,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_sjis_sb_to_wchar,
    .from_wchar = &mb_wchar_to_sjis_sb,
};

// php reads 0x5C and 0x7E as yen sign and overline but its mblen table is
// the mobile one, since sjis-2004 uses the same lead bytes
pub const mbfl_encoding_sjis2004 = mbfl.Encoding{
    .no_encoding = .sjis2004,
    .name = "SJIS-2004",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "SJIS2004", "Shift_JIS-2004" },
    .mblen_table = &tables.mblen_table_sjis_mobile,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_sjis2004_to_wchar,
    .from_wchar = &mb_wchar_to_sjis2004,
};

pub const mbfl_encoding_cp932 = mbfl.Encoding{
    .no_encoding = .cp932,
    .name = "CP932",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "MS932", "Windows-31J", "MS_Kanji" },
    .mblen_table = &tables.mblen_table_sjiswin,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_cp932_to_wchar,
    .from_wchar = &mb_wchar_to_cp932,
};

pub const mbfl_encoding_sjiswin = mbfl.Encoding{
    .no_encoding = .sjiswin,
    .name = "SJIS-win",
    .mime_name = "Shift_JIS",
    .aliases = &.{ "SJIS-ms", "SJIS-open" },
    .mblen_table = &tables.mblen_table_sjiswin,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_cp932_to_wchar,
    .from_wchar = &mb_wchar_to_sjiswin,
};

pub const mbfl_encoding_euc_jp = mbfl.Encoding{
    .no_encoding = .euc_jp,
    .name = "EUC-JP",
    .mime_name = "EUC-JP",
    .aliases = &.{ "EUC", "EUC_JP", "eucJP", "x-euc-jp" },
    .mblen_table = &tables.mblen_table_eucjp,
    .flag = 0,
    .to_wchar = &mb_eucjp_to_wchar,
    .from_wchar = &mb_wchar_to_eucjp,
};

pub const mbfl_encoding_eucjp2004 = mbfl.Encoding{
    .no_encoding = .eucjp2004,
    .name = "EUC-JP-2004",
    .mime_name = "EUC-JP",
    .aliases = &.{"EUC_JP-2004"},
    .mblen_table = &tables.mblen_table_eucjp,
    .flag = 0,
    .to_wchar = &mb_eucjp2004_to_wchar,
    .from_wchar = &mb_wchar_to_eucjp2004,
};

pub const mbfl_encoding_eucjp_win = mbfl.Encoding{
    .no_encoding = .eucjp_win,
    .name = "eucJP-win",
    .mime_name = "EUC-JP",
    .aliases = &.{ "eucJP-open", "eucJP-ms" },
    .mblen_table = &tables.mblen_table_eucjp,
    .flag = 0,
    .to_wchar = &mb_eucjpwin_to_wchar,
    .from_wchar = &mb_wchar_to_eucjpwin,
};

pub const mbfl_encoding_cp51932 = mbfl.Encoding{
    .no_encoding = .cp51932,
    .name = "CP51932",
    .mime_name = "CP51932",
    .aliases = &.{"cp51932"},
    .mblen_table = &tables.mblen_table_eucjp,
    .flag = 0,
    .to_wchar = &mb_cp51932_to_wchar,
    .from_wchar = &mb_wchar_to_cp51932,
};
