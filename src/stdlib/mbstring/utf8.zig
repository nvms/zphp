// port of libmbfl/filters/mbfilter_utf8.c: UTF-8 and the japanese mobile
// carriers' UTF-8 variants, which map their emoji into the private use area
const mbfl = @import("mbfl.zig");
const cjk = @import("cjk_common.zig");
const tables = @import("tables/mbfilter_utf8_c.zig");
const emoji = @import("tables/emoji2uni_h.zig");

pub const mblen_table_utf8 = tables.mblen_table_utf8;

fn mbfilter_conv_map_tbl(c: i32, w: *i32, n: u32, map: []const [3]u16) bool {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const m = map[i];
        if (m[0] <= c and c <= m[1]) {
            w.* = c - @as(i32, m[0]) + @as(i32, m[2]);
            return true;
        }
    }
    return false;
}

// the reverse direction of mbfilter_conv_map_tbl
fn mbfilter_conv_r_map_tbl(c: i32, w: *i32, n: u32, map: []const [3]u16) bool {
    var i: u32 = 0;
    while (i < n) : (i += 1) {
        const m = map[i];
        if (m[2] <= c and c <= @as(i32, m[2]) - @as(i32, m[0]) + @as(i32, m[1])) {
            w.* = c + @as(i32, m[0]) - @as(i32, m[2]);
            return true;
        }
    }
    return false;
}

const mbfl_docomo2uni_pua = tables.mbfl_docomo2uni_pua;
const mbfl_kddi2uni_pua = tables.mbfl_kddi2uni_pua;
const mbfl_kddi2uni_pua_b = tables.mbfl_kddi2uni_pua_b;
const mbfl_sb2uni_pua = tables.mbfl_sb2uni_pua;

pub const mbfl_encoding_utf8 = mbfl.Encoding{
    .no_encoding = .utf8,
    .name = "UTF-8",
    .mime_name = "UTF-8",
    .aliases = &.{"utf8"},
    .mblen_table = &mblen_table_utf8,
    .flag = 0,
    .to_wchar = &mb_utf8_to_wchar,
    .from_wchar = &mb_wchar_to_utf8,
    .check = null,
    .cut = &mb_cut_utf8,
};

pub const mbfl_encoding_utf8_docomo = mbfl.Encoding{
    .no_encoding = .utf8_docomo,
    .name = "UTF-8-Mobile#DOCOMO",
    .mime_name = "UTF-8",
    .aliases = &.{ "UTF-8-DOCOMO", "UTF8-DOCOMO" },
    .mblen_table = &mblen_table_utf8,
    .flag = 0,
    .to_wchar = &mb_utf8_docomo_to_wchar,
    .from_wchar = &mb_wchar_to_utf8_docomo,
    .check = null,
    .cut = &mb_cut_utf8,
};

pub const mbfl_encoding_utf8_kddi_a = mbfl.Encoding{
    .no_encoding = .utf8_kddi_a,
    .name = "UTF-8-Mobile#KDDI-A",
    .mime_name = "UTF-8",
    .aliases = &.{},
    .mblen_table = &mblen_table_utf8,
    .flag = 0,
    .to_wchar = &mb_utf8_kddi_a_to_wchar,
    .from_wchar = &mb_wchar_to_utf8_kddi_a,
    .check = null,
    .cut = &mb_cut_utf8,
};

pub const mbfl_encoding_utf8_kddi_b = mbfl.Encoding{
    .no_encoding = .utf8_kddi_b,
    .name = "UTF-8-Mobile#KDDI-B",
    .mime_name = "UTF-8",
    .aliases = &.{ "UTF-8-Mobile#KDDI", "UTF-8-KDDI", "UTF8-KDDI" },
    .mblen_table = &mblen_table_utf8,
    .flag = 0,
    .to_wchar = &mb_utf8_kddi_b_to_wchar,
    .from_wchar = &mb_wchar_to_utf8_kddi_b,
    .check = null,
    .cut = &mb_cut_utf8,
};

pub const mbfl_encoding_utf8_sb = mbfl.Encoding{
    .no_encoding = .utf8_sb,
    .name = "UTF-8-Mobile#SOFTBANK",
    .mime_name = "UTF-8",
    .aliases = &.{ "UTF-8-SOFTBANK", "UTF8-SOFTBANK" },
    .mblen_table = &mblen_table_utf8,
    .flag = 0,
    .to_wchar = &mb_utf8_sb_to_wchar,
    .from_wchar = &mb_wchar_to_utf8_sb,
    .check = null,
    .cut = &mb_cut_utf8,
};

pub fn mb_utf8_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const str = in.*;
    var p: usize = 0;
    const e = str.len;
    var out_i: usize = 0;

    while (p < e and out_i < buf.len) {
        const c = str[p];
        p += 1;

        if (c < 0x80) {
            buf[out_i] = c;
            out_i += 1;
        } else if (c < 0xC2) {
            buf[out_i] = mbfl.BAD_INPUT;
            out_i += 1;
        } else if (c <= 0xDF) {
            // 2 byte character
            if (p < e) {
                const c2 = str[p];
                p += 1;
                if ((c2 & 0xC0) != 0x80) {
                    buf[out_i] = mbfl.BAD_INPUT;
                    p -= 1;
                } else {
                    buf[out_i] = (@as(u32, c & 0x1F) << 6) | (c2 & 0x3F);
                }
                out_i += 1;
            } else {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
            }
        } else if (c <= 0xEF) {
            // 3 byte character
            if ((e - p) >= 2) {
                const c2 = str[p];
                const c3 = str[p + 1];
                p += 2;
                if ((c2 & 0xC0) != 0x80 or (c == 0xE0 and c2 < 0xA0) or (c == 0xED and c2 >= 0xA0)) {
                    buf[out_i] = mbfl.BAD_INPUT;
                    p -= 2;
                } else if ((c3 & 0xC0) != 0x80) {
                    buf[out_i] = mbfl.BAD_INPUT;
                    p -= 1;
                } else {
                    buf[out_i] = (@as(u32, c & 0xF) << 12) | (@as(u32, c2 & 0x3F) << 6) | (c3 & 0x3F);
                }
                out_i += 1;
            } else {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                if (p < e and (c != 0xE0 or str[p] >= 0xA0) and (c != 0xED or str[p] < 0xA0) and (str[p] & 0xC0) == 0x80) {
                    p += 1;
                    if (p < e and (str[p] & 0xC0) == 0x80) {
                        p += 1;
                    }
                }
            }
        } else if (c <= 0xF4) {
            // 4 byte character
            if ((e - p) >= 3) {
                const c2 = str[p];
                const c3 = str[p + 1];
                const c4 = str[p + 2];
                p += 3;
                // 0xF0 with c2 < 0x90 is overlong; 0xF4 with c2 >= 0x90 is
                // past U+10FFFF
                if ((c2 & 0xC0) != 0x80 or (c == 0xF0 and c2 < 0x90) or (c == 0xF4 and c2 >= 0x90)) {
                    buf[out_i] = mbfl.BAD_INPUT;
                    p -= 3;
                } else if ((c3 & 0xC0) != 0x80) {
                    buf[out_i] = mbfl.BAD_INPUT;
                    p -= 2;
                } else if ((c4 & 0xC0) != 0x80) {
                    buf[out_i] = mbfl.BAD_INPUT;
                    p -= 1;
                } else {
                    buf[out_i] = (@as(u32, c & 0x7) << 18) | (@as(u32, c2 & 0x3F) << 12) | (@as(u32, c3 & 0x3F) << 6) | (c4 & 0x3F);
                }
                out_i += 1;
            } else {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                if (p < e) {
                    const c2 = str[p];
                    if ((c == 0xF0 and c2 >= 0x90) or (c == 0xF4 and c2 < 0x90) or (c >= 0xF1 and c <= 0xF3)) {
                        while (p < e and (str[p] & 0xC0) == 0x80) {
                            p += 1;
                        }
                    }
                }
            }
        } else {
            buf[out_i] = mbfl.BAD_INPUT;
            out_i += 1;
        }
    }

    in.* = str[p..];
    return out_i;
}

pub fn mb_wchar_to_utf8(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < 0x80) {
            try buf.add(w & 0xFF);
        } else if (w < 0x800) {
            try buf.add2(((w >> 6) & 0x1F) | 0xC0, (w & 0x3F) | 0x80);
        } else if (w >= 0xD800 and w <= 0xDFFF and buf.error_mode != mbfl.ILLEGAL_MODE_BADUTF8) {
            // surrogates (from UCS-2, UCS-4 or numeric entities) aren't valid
            // utf-8; the internal BADUTF8 search mode encodes them anyway to
            // keep them distinct from the error marker
            try buf.illegal(w, &mb_wchar_to_utf8);
        } else if (w < 0x10000) {
            try buf.add3(((w >> 12) & 0xF) | 0xE0, ((w >> 6) & 0x3F) | 0x80, (w & 0x3F) | 0x80);
        } else if (w < 0x110000) {
            try buf.add4(((w >> 18) & 0x7) | 0xF0, ((w >> 12) & 0x3F) | 0x80, ((w >> 6) & 0x3F) | 0x80, (w & 0x3F) | 0x80);
        } else {
            try buf.illegal(w, &mb_wchar_to_utf8);
        }
    }
}

// continuation bytes are those below -64 as a signed char
inline fn isContinuation(b: u8) bool {
    return @as(i8, @bitCast(b)) < -64;
}

pub fn mb_cut_utf8(allocator: mbfl.Allocator, str: []const u8, from: usize, len: usize) mbfl.Error![]u8 {
    const end = str.len;
    var start = from;
    // php's string is nul-terminated, so reading at `end` sees 0
    while (start > 0 and start < end and isContinuation(str[start])) {
        start -= 1;
    }
    var _end = start +| len;
    if (_end >= end) {
        return allocator.dupe(u8, str[start..end]);
    }
    while (_end > start and isContinuation(str[_end])) {
        _end -= 1;
    }
    return allocator.dupe(u8, str[start.._end]);
}

// regional indicators U+1F1E6-1F1FF stand for A-Z; a pair of them is the
// flag of the country with that two letter code
inline fn NFLAGS(c: u8) u32 {
    return 0x1F1A5 + @as(u32, c);
}

const nflags_s = [10]*const [2]u8{ "CN", "DE", "ES", "FR", "GB", "IT", "JP", "KR", "RU", "US" };
const nflags_code_kddi = tables.nflags_code_kddi;
const nflags_code_sb = tables.nflags_code_sb;

const ConvertEmojiFn = *const fn (s: i32, snd: *i32) i32;

fn mb_mobile_utf8_to_wchar(in: *[]const u8, buf: []u32, state: *u32, emoji_map: []const [3]u16, convert_emoji: ConvertEmojiFn, n: u32) usize {
    _ = state;
    const str = in.*;
    var p: usize = 0;
    const e = str.len;
    // one short since an emoji can become two code points
    const limit = buf.len -| 1;
    var out_i: usize = 0;

    while (p < e and out_i < limit) {
        const c = str[p];
        p += 1;
        var s: u32 = 0;

        if (c <= 0x7F) {
            buf[out_i] = c;
            out_i += 1;
            continue;
        } else if (c >= 0xC2 and c <= 0xDF and p < e) {
            const c2 = str[p];
            p += 1;
            if ((c2 & 0xC0) == 0x80) {
                s = (@as(u32, c & 0x1F) << 6) | (c2 & 0x3F);
            } else {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                p -= 1;
                continue;
            }
        } else if (c >= 0xE0 and c <= 0xEF) {
            if ((e - p) < 2) {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                if (p < e and (c != 0xE0 or str[p] >= 0xA0) and (c != 0xED or str[p] < 0xA0) and (str[p] & 0xC0) == 0x80) {
                    p += 1;
                    if (p < e and (str[p] & 0xC0) == 0x80) {
                        p += 1;
                    }
                }
                continue;
            }
            const c2 = str[p];
            const c3 = str[p + 1];
            p += 2;

            if ((c2 & 0xC0) != 0x80 or (c == 0xE0 and c2 < 0xA0) or (c == 0xED and c2 >= 0xA0)) {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                p -= 2;
                continue;
            } else if ((c3 & 0xC0) != 0x80) {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                p -= 1;
                continue;
            } else {
                s = (@as(u32, c & 0xF) << 12) | (@as(u32, c2 & 0x3F) << 6) | (c3 & 0x3F);
            }
        } else if (c >= 0xF0 and c <= 0xF4) {
            if ((e - p) < 3) {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                if (p < e) {
                    const c2 = str[p];
                    if ((c == 0xF0 and c2 >= 0x90) or (c == 0xF4 and c2 < 0x90) or (c >= 0xF1 and c <= 0xF3)) {
                        while (p < e and (str[p] & 0xC0) == 0x80) {
                            p += 1;
                        }
                    }
                }
                continue;
            }
            const c2 = str[p];
            const c3 = str[p + 1];
            const c4 = str[p + 2];
            p += 3;

            if ((c2 & 0xC0) != 0x80 or (c == 0xF0 and c2 < 0x90) or (c == 0xF4 and c2 >= 0x90)) {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                p -= 3;
                continue;
            } else if ((c3 & 0xC0) != 0x80) {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                p -= 2;
                continue;
            } else if ((c4 & 0xC0) != 0x80) {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
                p -= 1;
                continue;
            } else {
                s = (@as(u32, c & 0x7) << 18) | (@as(u32, c2 & 0x3F) << 12) | (@as(u32, c3 & 0x3F) << 6) | (c4 & 0x3F);
            }
        } else {
            buf[out_i] = mbfl.BAD_INPUT;
            out_i += 1;
            continue;
        }

        var s1: i32 = 0;
        var snd: i32 = 0;
        if (mbfilter_conv_r_map_tbl(@intCast(s), &s1, n, emoji_map)) {
            s = @bitCast(convert_emoji(s1, &snd));
            if (snd != 0) {
                buf[out_i] = @bitCast(snd);
                out_i += 1;
            }
        }
        buf[out_i] = s;
        out_i += 1;
    }

    in.* = str[p..];
    return out_i;
}

// the utf-8 encoding of w, which is below 0x110000
inline fn addUtf8(buf: *mbfl.ConvertBuf, w: u32) mbfl.Error!void {
    if (w <= 0x7F) {
        try buf.add(w);
    } else if (w <= 0x7FF) {
        try buf.add2(((w >> 6) & 0x1F) | 0xC0, (w & 0x3F) | 0x80);
    } else if (w <= 0xFFFF) {
        try buf.add3(((w >> 12) & 0xF) | 0xE0, ((w >> 6) & 0x3F) | 0x80, (w & 0x3F) | 0x80);
    } else {
        try buf.add4(((w >> 18) & 0x7) | 0xF0, ((w >> 12) & 0x3F) | 0x80, ((w >> 6) & 0x3F) | 0x80, (w & 0x3F) | 0x80);
    }
}

pub fn mb_utf8_docomo_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    return mb_mobile_utf8_to_wchar(in, buf, state, &mbfl_docomo2uni_pua, &cjk.sjisEmojiDocomo2unicode, 4);
}

pub fn mb_wchar_to_utf8_docomo(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    var i: usize = 0;
    while (i < in.len) {
        var w = in[i];
        i += 1;
        var s: u32 = 0;
        var c1: i32 = 0;

        if (w < 0x110000) {
            if ((w == '#' or (w >= '0' and w <= '9')) and i < in.len) {
                const w2 = in[i];
                i += 1;
                if (w2 == 0x20E3) {
                    if (w == '#') {
                        s = 0x2964;
                    } else if (w == '0') {
                        s = 0x296F;
                    } else {
                        s = 0x2966 + (w - '1');
                    }
                } else {
                    i -= 1;
                }
            } else if (w == 0xA9) {
                // copyright sign
                s = 0x29B5;
            } else if (w == 0xAE) {
                // registered sign
                s = 0x29BA;
            } else if (w >= emoji.mb_tbl_uni_docomo2code2_min and w <= emoji.mb_tbl_uni_docomo2code2_max) {
                const k = cjk.bisecSrch2(w, &emoji.mb_tbl_uni_docomo2code2_key, emoji.mb_tbl_uni_docomo2code2_key.len);
                if (k >= 0) s = emoji.mb_tbl_uni_docomo2code2_value[@intCast(k)];
            } else if (w >= emoji.mb_tbl_uni_docomo2code3_min and w <= emoji.mb_tbl_uni_docomo2code3_max) {
                const k = cjk.bisecSrch2(w - 0x10000, &emoji.mb_tbl_uni_docomo2code3_key, emoji.mb_tbl_uni_docomo2code3_key.len);
                if (k >= 0) s = emoji.mb_tbl_uni_docomo2code3_value[@intCast(k)];
            } else if (w >= emoji.mb_tbl_uni_docomo2code5_min and w <= emoji.mb_tbl_uni_docomo2code5_max) {
                const k = cjk.bisecSrch2(w - 0xF0000, &emoji.mb_tbl_uni_docomo2code5_key, emoji.mb_tbl_uni_docomo2code5_key.len);
                if (k >= 0) s = emoji.mb_tbl_uni_docomo2code5_val[@intCast(k)];
            }

            if (s != 0 and mbfilter_conv_map_tbl(@intCast(s), &c1, 4, &mbfl_docomo2uni_pua)) {
                w = @bitCast(c1);
            }

            try addUtf8(buf, w);
        } else {
            try buf.illegal(w, &mb_wchar_to_utf8_docomo);
        }
    }
}

pub fn mb_utf8_kddi_a_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    return mb_mobile_utf8_to_wchar(in, buf, state, &mbfl_kddi2uni_pua, &cjk.sjisEmojiKddi2unicode, 7);
}

fn mb_wchar_to_utf8_kddi(in: []const u32, buf: *mbfl.ConvertBuf, end: bool, emoji_map: []const [3]u16, n: u32, error_handler: mbfl.FromWcharFn) mbfl.Error!void {
    _ = end;
    var i: usize = 0;
    while (i < in.len) {
        var w = in[i];
        i += 1;
        var s: u32 = 0;
        var c1: i32 = 0;

        if (w < 0x110000) {
            process_kuten: {
                if ((w == '#' or (w >= '0' and w <= '9')) and i < in.len) {
                    const w2 = in[i];
                    i += 1;
                    if (w2 == 0x20E3) {
                        if (w == '#') {
                            s = 0x25BC;
                        } else if (w == '0') {
                            s = 0x2830;
                        } else {
                            s = 0x27A6 + (w - '1');
                        }
                    } else {
                        i -= 1;
                    }
                } else if (w >= NFLAGS('C') and w <= NFLAGS('U')) {
                    // C for CN, U for US
                    if (i < in.len) {
                        const w2 = in[i];
                        i += 1;
                        if (w2 >= NFLAGS('B') and w2 <= NFLAGS('U')) {
                            // B for GB, U for RU
                            for (nflags_s, 0..) |fl, k| {
                                if (w == NFLAGS(fl[0]) and w2 == NFLAGS(fl[1])) {
                                    s = @intCast(nflags_code_kddi[k]);
                                    break :process_kuten;
                                }
                            }
                        }
                        i -= 1;
                    }
                    try buf.illegal(w, error_handler);
                    continue;
                } else if (w == 0xA9) {
                    // copyright sign
                    s = 0x27DC;
                } else if (w == 0xAE) {
                    // registered sign
                    s = 0x27DD;
                } else if (w >= emoji.mb_tbl_uni_kddi2code2_min and w <= emoji.mb_tbl_uni_kddi2code2_max) {
                    const k = cjk.bisecSrch2(w, &emoji.mb_tbl_uni_kddi2code2_key, emoji.mb_tbl_uni_kddi2code2_key.len);
                    if (k >= 0) s = emoji.mb_tbl_uni_kddi2code2_value[@intCast(k)];
                } else if (w >= emoji.mb_tbl_uni_kddi2code3_min and w <= emoji.mb_tbl_uni_kddi2code3_max) {
                    const k = cjk.bisecSrch2(w - 0x10000, &emoji.mb_tbl_uni_kddi2code3_key, emoji.mb_tbl_uni_kddi2code3_key.len);
                    if (k >= 0) s = emoji.mb_tbl_uni_kddi2code3_value[@intCast(k)];
                } else if (w >= emoji.mb_tbl_uni_kddi2code5_min and w <= emoji.mb_tbl_uni_kddi2code5_max) {
                    const k = cjk.bisecSrch2(w - 0xF0000, &emoji.mb_tbl_uni_kddi2code5_key, emoji.mb_tbl_uni_kddi2code5_key.len);
                    if (k >= 0) s = emoji.mb_tbl_uni_kddi2code5_val[@intCast(k)];
                }
            }

            if (s != 0 and mbfilter_conv_map_tbl(@intCast(s), &c1, n, emoji_map)) {
                w = @bitCast(c1);
            }

            try addUtf8(buf, w);
        } else {
            try buf.illegal(w, error_handler);
        }
    }
}

pub fn mb_wchar_to_utf8_kddi_a(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    return mb_wchar_to_utf8_kddi(in, buf, end, &mbfl_kddi2uni_pua, 7, &mb_wchar_to_utf8_kddi_a);
}

pub fn mb_utf8_kddi_b_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    return mb_mobile_utf8_to_wchar(in, buf, state, &mbfl_kddi2uni_pua_b, &cjk.sjisEmojiKddi2unicode, 8);
}

pub fn mb_wchar_to_utf8_kddi_b(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    return mb_wchar_to_utf8_kddi(in, buf, end, &mbfl_kddi2uni_pua_b, 8, &mb_wchar_to_utf8_kddi_b);
}

pub fn mb_utf8_sb_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    return mb_mobile_utf8_to_wchar(in, buf, state, &mbfl_sb2uni_pua, &cjk.sjisEmojiSb2unicode, 6);
}

pub fn mb_wchar_to_utf8_sb(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    var i: usize = 0;
    while (i < in.len) {
        var w = in[i];
        i += 1;
        var s: u32 = 0;
        var c1: i32 = 0;

        if (w < 0x110000) {
            process_kuten: {
                if ((w == '#' or (w >= '0' and w <= '9')) and i < in.len) {
                    const w2 = in[i];
                    i += 1;
                    if (w2 == 0x20E3) {
                        if (w == '#') {
                            s = 0x2817;
                        } else if (w == '0') {
                            s = 0x282C;
                        } else {
                            s = 0x2823 + (w - '1');
                        }
                    } else {
                        i -= 1;
                    }
                } else if (w >= NFLAGS('C') and w <= NFLAGS('U')) {
                    // C for CN, U for US
                    if (i < in.len) {
                        const w2 = in[i];
                        i += 1;
                        if (w2 >= NFLAGS('B') and w2 <= NFLAGS('U')) {
                            // B for GB, U for RU
                            for (nflags_s, 0..) |fl, k| {
                                if (w == NFLAGS(fl[0]) and w2 == NFLAGS(fl[1])) {
                                    s = @intCast(nflags_code_sb[k]);
                                    break :process_kuten;
                                }
                            }
                        }
                        i -= 1;
                    }
                    try buf.illegal(w, &mb_wchar_to_utf8_sb);
                    continue;
                } else if (w == 0xA9) {
                    // copyright sign
                    s = 0x2855;
                } else if (w == 0xAE) {
                    // registered sign
                    s = 0x2856;
                } else if (w >= emoji.mb_tbl_uni_sb2code2_min and w <= emoji.mb_tbl_uni_sb2code2_max) {
                    const k = cjk.bisecSrch2(w, &emoji.mb_tbl_uni_sb2code2_key, emoji.mb_tbl_uni_sb2code2_key.len);
                    if (k >= 0) s = emoji.mb_tbl_uni_sb2code2_value[@intCast(k)];
                } else if (w >= emoji.mb_tbl_uni_sb2code3_min and w <= emoji.mb_tbl_uni_sb2code3_max) {
                    const k = cjk.bisecSrch2(w - 0x10000, &emoji.mb_tbl_uni_sb2code3_key, emoji.mb_tbl_uni_sb2code3_key.len);
                    if (k >= 0) s = emoji.mb_tbl_uni_sb2code3_value[@intCast(k)];
                } else if (w >= emoji.mb_tbl_uni_sb2code5_min and w <= emoji.mb_tbl_uni_sb2code5_max) {
                    const k = cjk.bisecSrch2(w - 0xF0000, &emoji.mb_tbl_uni_sb2code5_key, emoji.mb_tbl_uni_sb2code5_key.len);
                    if (k >= 0) s = emoji.mb_tbl_uni_sb2code5_val[@intCast(k)];
                }
            }

            if (s != 0 and mbfilter_conv_map_tbl(@intCast(s), &c1, 6, &mbfl_sb2uni_pua)) {
                w = @bitCast(c1);
            }

            try addUtf8(buf, w);
        } else {
            try buf.illegal(w, &mb_wchar_to_utf8_sb);
        }
    }
}
