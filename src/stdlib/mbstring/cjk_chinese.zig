// port of the chinese and korean converters in libmbfl's mbfilter_cjk.c:
// EUC-CN, EUC-TW, EUC-KR, UHC (CP949), GB18030, CP936, GB18030-2022,
// BIG-5, CP950 and HZ (new-style converters only)
const mbfl = @import("mbfl.zig");
const common = @import("cjk_common.zig");
const ct = @import("tables/mbfilter_cjk_c.zig");
const cp936 = @import("tables/unicode_table_cp936_h.zig");
const gb18030 = @import("tables/unicode_table_gb18030_h.zig");
const gb2312 = @import("tables/unicode_table_gb2312_h.zig");
const big5 = @import("tables/unicode_table_big5_h.zig");
const cns = @import("tables/unicode_table_cns11643_h.zig");
const uhc = @import("tables/unicode_table_uhc_h.zig");

const BAD = mbfl.BAD_INPUT;

// the C headers define the _max/_size bounds with sizeof, which the generated
// tables don't carry, so they're rebuilt here from the array lengths
const cp936_ucs_table_size: u32 = cp936.cp936_ucs_table.len;
const ucs_a1_cp936_table_min: u32 = cp936.ucs_a1_cp936_table_min;
const ucs_a1_cp936_table_max: u32 = ucs_a1_cp936_table_min + @as(u32, cp936.ucs_a1_cp936_table.len);
const ucs_a2_cp936_table_min: u32 = cp936.ucs_a2_cp936_table_min;
const ucs_a2_cp936_table_max: u32 = ucs_a2_cp936_table_min + @as(u32, cp936.ucs_a2_cp936_table.len);
const ucs_a3_cp936_table_min: u32 = cp936.ucs_a3_cp936_table_min;
const ucs_a3_cp936_table_max: u32 = ucs_a3_cp936_table_min + @as(u32, cp936.ucs_a3_cp936_table.len);
const ucs_i_cp936_table_min: u32 = cp936.ucs_i_cp936_table_min;
const ucs_i_cp936_table_max: u32 = ucs_i_cp936_table_min + @as(u32, cp936.ucs_i_cp936_table.len);
const ucs_ci_cp936_table_min: u32 = cp936.ucs_ci_cp936_table_min;
const ucs_ci_cp936_table_max: u32 = cp936.ucs_ci_cp936_table_max;
const ucs_cf_cp936_table_min: u32 = cp936.ucs_cf_cp936_table_min;
const ucs_cf_cp936_table_max: u32 = ucs_cf_cp936_table_min + @as(u32, cp936.ucs_cf_cp936_table.len);
const ucs_sfv_cp936_table_min: u32 = cp936.ucs_sfv_cp936_table_min;
const ucs_sfv_cp936_table_max: u32 = ucs_sfv_cp936_table_min + @as(u32, cp936.ucs_sfv_cp936_table.len);
const ucs_hff_cp936_table_min: u32 = cp936.ucs_hff_cp936_table_min;
const ucs_hff_cp936_table_max: u32 = cp936.ucs_hff_cp936_table_max;
const mbfl_cp936_pua_tbl_max: u32 = cp936.mbfl_cp936_pua_tbl.len;

const ucs_i_gb2312_table_min: u32 = gb2312.ucs_i_gb2312_table_min;
const ucs_i_gb2312_table_max: u32 = ucs_i_gb2312_table_min + @as(u32, gb2312.ucs_i_gb2312_table.len);

const mbfl_gb18030_c_tbl_max: u32 = gb18030.mbfl_gb18030_c_tbl_key.len;
const mbfl_gb18030_pua_tbl_max: u32 = gb18030.mbfl_gb18030_pua_tbl.len;
const mbfl_gb18030_2022_pua_tbl_max: u32 = gb18030.mbfl_gb18030_2022_pua_tbl.len;
const mbfl_gb_uni_max: usize = gb18030.mbfl_gb_uni_ofst.len;
const mbfl_gb2022_uni_max: usize = gb18030.mbfl_gb2022_uni_ofst.len;

const big5_ucs_table_size: u32 = big5.big5_ucs_table.len;
const ucs_a1_big5_table_min: u32 = big5.ucs_a1_big5_table_min;
const ucs_a1_big5_table_max: u32 = ucs_a1_big5_table_min + @as(u32, big5.ucs_a1_big5_table.len);
const ucs_a2_big5_table_min: u32 = big5.ucs_a2_big5_table_min;
const ucs_a2_big5_table_max: u32 = ucs_a2_big5_table_min + @as(u32, big5.ucs_a2_big5_table.len);
const ucs_a3_big5_table_min: u32 = big5.ucs_a3_big5_table_min;
const ucs_a3_big5_table_max: u32 = ucs_a3_big5_table_min + @as(u32, big5.ucs_a3_big5_table.len);
const ucs_i_big5_table_min: u32 = big5.ucs_i_big5_table_min;
const ucs_i_big5_table_max: u32 = ucs_i_big5_table_min + @as(u32, big5.ucs_i_big5_table.len);
const ucs_r1_big5_table_min: u32 = big5.ucs_r1_big5_table_min;
const ucs_r1_big5_table_max: u32 = ucs_r1_big5_table_min + @as(u32, big5.ucs_r1_big5_table.len);
const ucs_r2_big5_table_min: u32 = big5.ucs_r2_big5_table_min;
const ucs_r2_big5_table_max: u32 = ucs_r2_big5_table_min + @as(u32, big5.ucs_r2_big5_table.len);

const cns11643_1_ucs_table_size: u32 = cns.cns11643_1_ucs_table.len;
const cns11643_2_ucs_table_size: u32 = cns.cns11643_2_ucs_table.len;
const cns11643_14_ucs_table_size: u32 = cns.cns11643_14_ucs_table.len;
const ucs_a1_cns11643_table_min: u32 = cns.ucs_a1_cns11643_table_min;
const ucs_a1_cns11643_table_max: u32 = ucs_a1_cns11643_table_min + @as(u32, cns.ucs_a1_cns11643_table.len);
const ucs_a2_cns11643_table_min: u32 = cns.ucs_a2_cns11643_table_min;
const ucs_a2_cns11643_table_max: u32 = ucs_a2_cns11643_table_min + @as(u32, cns.ucs_a2_cns11643_table.len);
const ucs_a3_cns11643_table_min: u32 = cns.ucs_a3_cns11643_table_min;
const ucs_a3_cns11643_table_max: u32 = ucs_a3_cns11643_table_min + @as(u32, cns.ucs_a3_cns11643_table.len);
const ucs_i_cns11643_table_min: u32 = cns.ucs_i_cns11643_table_min;
const ucs_i_cns11643_table_max: u32 = ucs_i_cns11643_table_min + @as(u32, cns.ucs_i_cns11643_table.len);
const ucs_r_cns11643_table_min: u32 = cns.ucs_r_cns11643_table_min;
const ucs_r_cns11643_table_max: u32 = ucs_r_cns11643_table_min + @as(u32, cns.ucs_r_cns11643_table.len);

const ucs_a1_uhc_table_min: u32 = uhc.ucs_a1_uhc_table_min;
const ucs_a1_uhc_table_max: u32 = ucs_a1_uhc_table_min + @as(u32, uhc.ucs_a1_uhc_table.len);
const ucs_a2_uhc_table_min: u32 = uhc.ucs_a2_uhc_table_min;
const ucs_a2_uhc_table_max: u32 = ucs_a2_uhc_table_min + @as(u32, uhc.ucs_a2_uhc_table.len);
const ucs_a3_uhc_table_min: u32 = uhc.ucs_a3_uhc_table_min;
const ucs_a3_uhc_table_max: u32 = ucs_a3_uhc_table_min + @as(u32, uhc.ucs_a3_uhc_table.len);
const ucs_i_uhc_table_min: u32 = uhc.ucs_i_uhc_table_min;
const ucs_i_uhc_table_max: u32 = ucs_i_uhc_table_min + @as(u32, uhc.ucs_i_uhc_table.len);
const ucs_s_uhc_table_min: u32 = uhc.ucs_s_uhc_table_min;
const ucs_s_uhc_table_max: u32 = ucs_s_uhc_table_min + @as(u32, uhc.ucs_s_uhc_table.len);
const ucs_r1_uhc_table_min: u32 = uhc.ucs_r1_uhc_table_min;
const ucs_r1_uhc_table_max: u32 = ucs_r1_uhc_table_min + @as(u32, uhc.ucs_r1_uhc_table.len);
const ucs_r2_uhc_table_min: u32 = uhc.ucs_r2_uhc_table_min;
const ucs_r2_uhc_table_max: u32 = ucs_r2_uhc_table_min + @as(u32, uhc.ucs_r2_uhc_table.len);

// hz shift states (#define ASCII 0 / GB2312 1 just above mb_hz_to_wchar)
const ASCII: u32 = 0;
const GB2312: u32 = 1;

// mb_euccn_to_wchar
fn mb_euccn_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c < 0x80) {
            buf[o] = c;
            o += 1;
        } else if (((c >= 0xA1 and c <= 0xA9) or (c >= 0xB0 and c <= 0xF7)) and p < e) {
            const c2 = s_in[p];
            p += 1;

            if (c2 >= 0xA1 and c2 <= 0xFE) {
                var w: u32 = (@as(u32, c) - 0x81) * 192 + c2 - 0x40;
                if (w == 0x1864) {
                    w = 0x30FB;
                } else if (w == 0x186A) {
                    w = 0x2015;
                } else if ((w >= 0x1921 and w <= 0x192A) or w == 0x1963 or (w >= 0x1C59 and w <= 0x1C7E) or (w >= 0x1DBB and w <= 0x1DC4)) {
                    w = 0;
                } else {
                    w = cp936.cp936_ucs_table[w];
                }

                if (w == 0) w = BAD;
                buf[o] = w;
                o += 1;
            } else {
                buf[o] = BAD;
                o += 1;
            }
        } else {
            buf[o] = BAD;
            o += 1;
        }
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_euccn
fn mb_wchar_to_euccn(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_cp936_table_min and w < ucs_a1_cp936_table_max) {
            if (w != 0xB7 and w != 0x144 and w != 0x148 and w != 0x251 and w != 0x261) {
                s = cp936.ucs_a1_cp936_table[w - ucs_a1_cp936_table_min];
            }
        } else if (w >= ucs_a2_cp936_table_min and w < ucs_a2_cp936_table_max) {
            if (w == 0x2015) {
                s = 0xA1AA;
            } else if (w != 0x2014 and (w < 0x2170 or w > 0x2179)) {
                s = cp936.ucs_a2_cp936_table[w - ucs_a2_cp936_table_min];
            }
        } else if (w >= ucs_a3_cp936_table_min and w < ucs_a3_cp936_table_max) {
            if (w == 0x30FB) {
                s = 0xA1A4;
            } else {
                s = cp936.ucs_a3_cp936_table[w - ucs_a3_cp936_table_min];
            }
        } else if (w >= ucs_i_cp936_table_min and w < ucs_i_cp936_table_max) {
            s = cp936.ucs_i_cp936_table[w - ucs_i_cp936_table_min];
        } else if (w >= ucs_hff_cp936_table_min and w < ucs_hff_cp936_table_max) {
            if (w == 0xFF04) {
                s = 0xA1E7;
            } else if (w == 0xFF5E) {
                s = 0xA1AB;
            } else if (w >= 0xFF01 and w <= 0xFF5D) {
                s = w - 0xFF01 + 0xA3A1;
            } else if (w >= 0xFFE0 and w <= 0xFFE5) {
                s = cp936.ucs_hff_s_cp936_table[w - 0xFFE0];
            }
        }

        // exclude cp936 extensions
        if (((s >> 8) & 0xFF) < 0xA1 or (s & 0xFF) < 0xA1) {
            s = 0;
        }

        if (s == 0) {
            if (w < 0x80) {
                try buf.add(w);
            } else {
                try buf.illegal(w, &mb_wchar_to_euccn);
            }
        } else if (s < 0x80) {
            try buf.add(s);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// mb_euctw_to_wchar
fn mb_euctw_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c < 0x80) {
            buf[o] = c;
            o += 1;
        } else if (((c >= 0xA1 and c <= 0xA6) or (c >= 0xC2 and c <= 0xFD)) and c != 0xC3 and p < e) {
            const c2 = s_in[p];
            p += 1;

            if (c2 >= 0xA1 and c2 <= 0xFE) {
                var w: u32 = (@as(u32, c) - 0xA1) * 94 + (@as(u32, c2) - 0xA1);
                if (w < cns11643_1_ucs_table_size) {
                    w = cns.cns11643_1_ucs_table[w];
                } else {
                    w = 0;
                }
                if (w == 0) w = BAD;
                buf[o] = w;
                o += 1;
            } else {
                buf[o] = BAD;
                o += 1;
            }
        } else if (c == 0x8E and p < e) {
            const c2 = s_in[p];
            p += 1;

            if ((c2 == 0xA1 or c2 == 0xA2 or c2 == 0xAE) and p < e) {
                // the cns-11643 plane minus one
                const plane: u32 = @as(u32, c2) - 0xA1;
                const c3 = s_in[p];
                p += 1;

                if (c3 >= 0xA1 and ((plane == 0 and ((c3 >= 0xA1 and c3 <= 0xA6) or (c3 >= 0xC2 and c3 <= 0xFD)) and c3 != 0xC3) or (plane == 1 and c3 <= 0xF2) or (plane == 13 and c3 <= 0xE7)) and p < e) {
                    const c4 = s_in[p];
                    p += 1;

                    if (c2 <= 0xAE and c4 > 0xA0 and c4 < 0xFF) {
                        const s: u32 = (@as(u32, c3) - 0xA1) * 94 + c4 - 0xA1;
                        var w: u32 = 0;

                        // only the older cns-11643 with "plane 14" is supported, like glibc 2.2 iconv
                        if (plane == 0 and s < cns11643_1_ucs_table_size) {
                            w = cns.cns11643_1_ucs_table[s];
                        } else if (plane == 1 and s < cns11643_2_ucs_table_size) {
                            w = cns.cns11643_2_ucs_table[s];
                        } else if (plane == 13 and s < cns11643_14_ucs_table_size) {
                            w = cns.cns11643_14_ucs_table[s];
                        }

                        if (w == 0) w = BAD;
                        buf[o] = w;
                        o += 1;
                        continue;
                    }
                }
            }

            buf[o] = BAD;
            o += 1;
        } else {
            buf[o] = BAD;
            o += 1;
        }
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_euctw
fn mb_wchar_to_euctw(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_cns11643_table_min and w < ucs_a1_cns11643_table_max) {
            s = cns.ucs_a1_cns11643_table[w - ucs_a1_cns11643_table_min];
        } else if (w >= ucs_a2_cns11643_table_min and w < ucs_a2_cns11643_table_max) {
            s = cns.ucs_a2_cns11643_table[w - ucs_a2_cns11643_table_min];
        } else if (w >= ucs_a3_cns11643_table_min and w < ucs_a3_cns11643_table_max) {
            s = cns.ucs_a3_cns11643_table[w - ucs_a3_cns11643_table_min];
        } else if (w >= ucs_i_cns11643_table_min and w < ucs_i_cns11643_table_max) {
            s = cns.ucs_i_cns11643_table[w - ucs_i_cns11643_table_min];
        } else if (w >= ucs_r_cns11643_table_min and w < ucs_r_cns11643_table_max) {
            s = cns.ucs_r_cns11643_table[w - ucs_r_cns11643_table_min];
        }

        if (s == 0) {
            if (w == 0) {
                try buf.add(0);
            } else {
                try buf.illegal(w, &mb_wchar_to_euctw);
            }
        } else {
            const plane = s >> 16;
            if (plane <= 1) {
                if (s < 0x80) {
                    try buf.add(s);
                } else {
                    try buf.add2(((s >> 8) & 0xFF) | 0x80, (s & 0xFF) | 0x80);
                }
            } else {
                try buf.add4(0x8E, 0xA0 + plane, ((s >> 8) & 0xFF) | 0x80, (s & 0xFF) | 0x80);
            }
        }
    }
}

// mb_euckr_to_wchar
fn mb_euckr_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c < 0x80) {
            buf[o] = c;
            o += 1;
        } else if (((c >= 0xA1 and c <= 0xAC) or (c >= 0xB0 and c <= 0xFD)) and c != 0xC9 and p < e) {
            const c2 = s_in[p];
            p += 1;
            if (c2 < 0xA1 or c2 == 0xFF) {
                buf[o] = BAD;
                o += 1;
                continue;
            }

            if (c <= 0xC6) {
                var w: u32 = (@as(u32, c) - 0x81) * 190 + c2 - 0x41;
                w = uhc.uhc1_ucs_table[w];
                if (w == 0) w = BAD;
                buf[o] = w;
                o += 1;
            } else {
                var w: u32 = (@as(u32, c) - 0xC7) * 94 + c2 - 0xA1;
                w = uhc.uhc3_ucs_table[w];
                if (w == 0) w = BAD;
                buf[o] = w;
                o += 1;
            }
        } else {
            buf[o] = BAD;
            o += 1;
        }
    }

    in.* = s_in[p..];
    return o;
}

// the ucs -> uhc lookup shared by mb_wchar_to_euckr and mb_wchar_to_uhc
inline fn ucsToUhc(w: u32) u32 {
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
    return s;
}

// mb_wchar_to_euckr
fn mb_wchar_to_euckr(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s = ucsToUhc(w);

        // exclude the uhc extension area (the uhc tables are reused)
        if (((s >> 8) & 0xFF) < 0xA1 or (s & 0xFF) < 0xA1) {
            s = 0;
        }

        if (s == 0) {
            if (w < 0x80) {
                try buf.add(w);
            } else {
                try buf.illegal(w, &mb_wchar_to_euckr);
            }
        } else if (s < 0x80) {
            try buf.add(s);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// mb_uhc_to_wchar
fn mb_uhc_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    // php points e one byte before the end; with no input nothing happens
    if (s_in.len == 0) return 0;
    var p: usize = 0;
    // stop the main loop 1 byte short of the end of the input
    const e = s_in.len - 1;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c < 0x80) {
            buf[o] = c;
            o += 1;
        } else if (c > 0x80 and c < 0xFE) {
            // in bounds because e stops 1 byte short
            const c2 = s_in[p];
            p += 1;
            if (c2 < 0x41 or c2 == 0xFF) {
                buf[o] = BAD;
                o += 1;
                continue;
            }
            var w: u32 = 0;

            if (c <= 0xC6) {
                w = (@as(u32, c) - 0x81) * 190 + c2 - 0x41;
                w = uhc.uhc1_ucs_table[w];
            } else if (c2 >= 0xA1) {
                w = (@as(u32, c) - 0xC7) * 94 + c2 - 0xA1;
                w = uhc.uhc3_ucs_table[w];
            }
            if (w == 0) {
                // 0xC9 never starts a 2-byte char; fixed up here off the hot path
                if (c == 0xC9) {
                    p -= 1;
                }
                w = BAD;
            }
            buf[o] = w;
            o += 1;
        } else {
            buf[o] = BAD;
            o += 1;
        }
    }

    // finish up last byte of input string if there is one
    if (p == e and o < buf.len) {
        const c = s_in[p];
        p += 1;
        buf[o] = if (c < 0x80) c else BAD;
        o += 1;
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_uhc
fn mb_wchar_to_uhc(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        const s = ucsToUhc(w);

        if (s == 0) {
            if (w == 0) {
                try buf.add(0);
            } else {
                try buf.illegal(w, &mb_wchar_to_uhc);
            }
        } else if (s < 0x80) {
            try buf.add(s);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// GB18030/CP936

// the 4-byte BMP index w (0..39419) mapped through mbfl_gb2uni_tbl
inline fn gbBmpToUni(w: u32) u32 {
    const i = common.bisecSrch(w, &gb18030.mbfl_gb2uni_tbl, mbfl_gb_uni_max);
    return w + gb18030.mbfl_gb_uni_ofst[@intCast(i)];
}

// the 4-byte gb18030 code for linear index c1 with first byte base `first`
inline fn gbFourByte(c1_in: u32, first: u32) u32 {
    var c1 = c1_in;
    var s: u32 = (c1 % 10) + 0x30;
    c1 /= 10;
    s |= ((c1 % 126) + 0x81) << 8;
    c1 /= 126;
    s |= ((c1 % 10) + 0x30) << 16;
    c1 /= 10;
    s |= (c1 + first) << 24;
    return s;
}

// U+E000-U+E765 in gb18030/cp936 user-defined areas
inline fn gbUdaFromUni(w: u32) u32 {
    var s: u32 = undefined;
    if (w < 0xE4C6) {
        var c1 = w - 0xE000;
        s = (c1 % 94) + 0xA1;
        c1 /= 94;
        s |= (c1 + @as(u32, if (c1 < 0x06) 0xAA else 0xF2)) << 8;
    } else {
        var c1 = w - 0xE4C6;
        s = ((c1 / 96) + 0xA1) << 8;
        c1 %= 96;
        s |= c1 + @as(u32, if (c1 >= 0x3F) 0x41 else 0x40);
    }
    return s;
}

// binary search over a [k][3] pua range table (U+E766-U+E864)
inline fn gbPuaSearch(w: u32, tbl: []const [3]u16, max: u32) u32 {
    var k1: u32 = 0;
    var k2: u32 = max;
    while (k1 < k2) {
        const k = (k1 + k2) >> 1;
        if (w < tbl[k][0]) {
            k2 = k;
        } else if (w > tbl[k][1]) {
            k1 = k + 1;
        } else {
            return w - tbl[k][0] + tbl[k][2];
        }
    }
    return 0;
}

// mb_gb18030_to_wchar
fn mb_gb18030_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c < 0x80) {
            buf[o] = c;
            o += 1;
        } else if (c == 0x80 or c == 0xFF) {
            buf[o] = BAD;
            o += 1;
        } else {
            if (p == e) {
                buf[o] = BAD;
                o += 1;
                break;
            }
            const c2 = s_in[p];
            p += 1;

            if (((c >= 0x81 and c <= 0x84) or (c >= 0x90 and c <= 0xE3)) and c2 >= 0x30 and c2 <= 0x39) {
                if (p >= e) {
                    buf[o] = BAD;
                    o += 1;
                    break;
                }
                const c3 = s_in[p];
                p += 1;

                if (c3 >= 0x81 and c3 <= 0xFE and p < e) {
                    const c4 = s_in[p];
                    p += 1;

                    if (c4 >= 0x30 and c4 <= 0x39) {
                        if (c >= 0x90 and c <= 0xE3) {
                            const w: u32 = ((((@as(u32, c) - 0x90) * 10 + (@as(u32, c2) - 0x30)) * 126 + (@as(u32, c3) - 0x81))) * 10 + (@as(u32, c4) - 0x30) + 0x10000;
                            buf[o] = if (w > 0x10FFFF) BAD else w;
                            o += 1;
                        } else {
                            // unicode bmp
                            const w: u32 = (((@as(u32, c) - 0x81) * 10 + (@as(u32, c2) - 0x30)) * 126 + (@as(u32, c3) - 0x81)) * 10 + (@as(u32, c4) - 0x30);
                            if (w <= 39419) {
                                buf[o] = gbBmpToUni(w);
                                o += 1;
                            } else {
                                buf[o] = BAD;
                                o += 1;
                            }
                        }
                    } else {
                        buf[o] = BAD;
                        o += 1;
                    }
                } else {
                    buf[o] = BAD;
                    o += 1;
                }
            } else if (((c >= 0xAA and c <= 0xAF) or (c >= 0xF8 and c <= 0xFE)) and (c2 >= 0xA1 and c2 <= 0xFE)) {
                // uda part 1, 2: U+E000-U+E4C5
                buf[o] = 94 * (if (c >= 0xF8) @as(u32, c) - 0xF2 else @as(u32, c) - 0xAA) + (@as(u32, c2) - 0xA1) + 0xE000;
                o += 1;
            } else if (c >= 0xA1 and c <= 0xA7 and c2 >= 0x40 and c2 < 0xA1 and c2 != 0x7F) {
                // uda part 3: U+E4C6-U+E765
                buf[o] = 96 * (@as(u32, c) - 0xA1) + c2 - @as(u32, if (c2 >= 0x80) 0x41 else 0x40) + 0xE4C6;
                o += 1;
            } else if (c2 >= 0x40 and c2 != 0x7F and c2 != 0xFF) {
                const w: u32 = (@as(u32, c) - 0x81) * 192 + c2 - 0x40;

                if (w >= 0x192B) {
                    if (w <= 0x1EBE) {
                        if (w != 0x1963 and w != 0x1DBF and (w < 0x1E49 or w > 0x1E55) and w != 0x1E7F) {
                            buf[o] = cp936.cp936_pua_tbl1[w - 0x192B];
                            o += 1;
                            continue;
                        }
                    } else if (w >= 0x413A) {
                        if (w <= 0x413E) {
                            buf[o] = cp936.cp936_pua_tbl2[w - 0x413A];
                            o += 1;
                            continue;
                        } else if (w >= 0x5DD0 and w <= 0x5E20) {
                            const pua: u32 = ct.gb18030_pua_tbl3[w - 0x5DD0];
                            if (pua != 0) {
                                buf[o] = pua;
                                o += 1;
                                continue;
                            }
                        }
                    }
                }

                if ((c >= 0x81 and c <= 0xA9) or (c >= 0xB0 and c <= 0xF7 and c2 >= 0xA1) or (c >= 0xAA and c <= 0xFE and c2 <= 0xA0)) {
                    buf[o] = cp936.cp936_ucs_table[w];
                    o += 1;
                } else {
                    buf[o] = BAD;
                    o += 1;
                }
            } else {
                buf[o] = BAD;
                o += 1;
            }
        }
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_gb18030
fn mb_wchar_to_gb18030(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w == 0) {
            try buf.add(0);
            continue;
        } else if (w >= ucs_a1_cp936_table_min and w < ucs_a1_cp936_table_max) {
            if (w == 0x1F9) {
                s = 0xA8BF;
            } else {
                s = cp936.ucs_a1_cp936_table[w - ucs_a1_cp936_table_min];
            }
        } else if (w >= ucs_a2_cp936_table_min and w < ucs_a2_cp936_table_max) {
            if (w == 0x20AC) { // euro sign
                s = 0xA2E3;
            } else {
                s = cp936.ucs_a2_cp936_table[w - ucs_a2_cp936_table_min];
            }
        } else if (w >= ucs_a3_cp936_table_min and w < ucs_a3_cp936_table_max) {
            s = cp936.ucs_a3_cp936_table[w - ucs_a3_cp936_table_min];
        } else if (w >= ucs_i_cp936_table_min and w < ucs_i_cp936_table_max) {
            s = cp936.ucs_i_cp936_table[w - ucs_i_cp936_table_min];
        } else if (w >= ucs_ci_cp936_table_min and w < ucs_ci_cp936_table_max) {
            // U+F900-U+FA2F cjk compatibility ideographs
            if (w == 0xF92C) {
                s = 0xFD9C;
            } else if (w == 0xF979) {
                s = 0xFD9D;
            } else if (w == 0xF995) {
                s = 0xFD9E;
            } else if (w == 0xF9E7) {
                s = 0xFD9F;
            } else if (w == 0xF9F1) {
                s = 0xFDA0;
            } else if (w >= 0xFA0C and w <= 0xFA29) {
                s = cp936.ucs_ci_s_cp936_table[w - 0xFA0C];
            }
        } else if (w >= ucs_cf_cp936_table_min and w < ucs_cf_cp936_table_max) {
            // cjk compatibility forms
            s = cp936.ucs_cf_cp936_table[w - ucs_cf_cp936_table_min];
        } else if (w >= ucs_sfv_cp936_table_min and w < ucs_sfv_cp936_table_max) {
            // U+FE50-U+FE6F small form variants
            s = cp936.ucs_sfv_cp936_table[w - ucs_sfv_cp936_table_min];
        } else if (w >= ucs_hff_cp936_table_min and w < ucs_hff_cp936_table_max) {
            // U+FF00-U+FFFF hw/fw forms
            if (w == 0xFF04) {
                s = 0xA1E7;
            } else if (w == 0xFF5E) {
                s = 0xA1AB;
            } else if (w >= 0xFF01 and w <= 0xFF5D) {
                s = w - 0xFF01 + 0xA3A1;
            } else if (w >= 0xFFE0 and w <= 0xFFE5) {
                s = cp936.ucs_hff_s_cp936_table[w - 0xFFE0];
            }
        } else if (w >= 0xE000 and w <= 0xE864) {
            // pua
            if (w < 0xE766) {
                s = gbUdaFromUni(w);
            } else {
                // U+E766-U+E864
                s = gbPuaSearch(w, &gb18030.mbfl_gb18030_pua_tbl, mbfl_gb18030_pua_tbl_max);
            }
        }

        // gb18030 and cp936 differ on some mappings; check the table of those
        if (s == 0 and w >= gb18030.mbfl_gb18030_c_tbl_key[0] and w <= gb18030.mbfl_gb18030_c_tbl_key[mbfl_gb18030_c_tbl_max - 1]) {
            const i = common.bisecSrch2(w, &gb18030.mbfl_gb18030_c_tbl_key, mbfl_gb18030_c_tbl_max);
            if (i >= 0) {
                s = gb18030.mbfl_gb18030_c_tbl_val[@intCast(i)];
            }
        }

        // anything still unmapped needs a 4-byte code
        if (s == 0 and w >= 0x80 and w <= 0xFFFF) {
            // bmp
            const i = common.bisecSrch(w, &gb18030.mbfl_uni2gb_tbl, mbfl_gb_uni_max);
            if (i >= 0) {
                s = gbFourByte(w - gb18030.mbfl_gb_uni_ofst[@intCast(i)], 0x81);
            }
        } else if (w >= 0x10000 and w <= 0x10FFFF) {
            // code set 3: U+10000-U+10FFFF
            s = gbFourByte(w - 0x10000, 0x90);
        }

        if (s == 0) {
            try buf.illegal(w, &mb_wchar_to_gb18030);
        } else if (s < 0x80) {
            try buf.add(s);
        } else if (s > 0xFFFFFF) {
            try buf.add4((s >> 24) & 0xFF, (s >> 16) & 0xFF, (s >> 8) & 0xFF, s & 0xFF);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// mb_cp936_to_wchar
fn mb_cp936_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c < 0x80) {
            buf[o] = c;
            o += 1;
        } else if (c == 0x80) {
            buf[o] = 0x20AC; // euro sign
            o += 1;
        } else if (c < 0xFF) {
            if (p >= e) {
                buf[o] = BAD;
                o += 1;
                continue;
            }

            const c2 = s_in[p];
            p += 1;
            if (c2 < 0x40 or c2 == 0x7F or c2 == 0xFF) {
                buf[o] = BAD;
                o += 1;
                continue;
            }

            if (((c >= 0xAA and c <= 0xAF) or (c >= 0xF8 and c <= 0xFE)) and c2 >= 0xA1) {
                // uda part 1, 2: U+E000-U+E4C5
                buf[o] = 94 * (if (c >= 0xF8) @as(u32, c) - 0xF2 else @as(u32, c) - 0xAA) + (@as(u32, c2) - 0xA1) + 0xE000;
                o += 1;
            } else if (c >= 0xA1 and c <= 0xA7 and c2 < 0xA1) {
                // uda part 3: U+E4C6-U+E765
                buf[o] = 96 * (@as(u32, c) - 0xA1) + c2 - @as(u32, if (c2 >= 0x80) 0x41 else 0x40) + 0xE4C6;
                o += 1;
            } else {
                // gb 2312 table lookup index
                const w: u32 = (@as(u32, c) - 0x81) * 192 + c2 - 0x40;

                // some gb 2312 combinations map to pua codepoints for cp936/gb18030 but
                // not for hz/euc-cn; these auxiliary tables cover those index ranges
                if (w >= 0x192B) {
                    if (w <= 0x1EBE) {
                        buf[o] = cp936.cp936_pua_tbl1[w - 0x192B];
                        o += 1;
                        continue;
                    } else if (w >= 0x413A) {
                        if (w <= 0x413E) {
                            buf[o] = cp936.cp936_pua_tbl2[w - 0x413A];
                            o += 1;
                            continue;
                        } else if (w >= 0x5DD0 and w <= 0x5E20) {
                            buf[o] = cp936.cp936_pua_tbl3[w - 0x5DD0];
                            o += 1;
                            continue;
                        }
                    }
                }

                buf[o] = cp936.cp936_ucs_table[w];
                o += 1;
            }
        } else {
            buf[o] = 0xF8F5;
            o += 1;
        }
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_cp936
fn mb_wchar_to_cp936(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_cp936_table_min and w < ucs_a1_cp936_table_max) {
            // U+0000-U+0451
            s = cp936.ucs_a1_cp936_table[w - ucs_a1_cp936_table_min];
        } else if (w >= ucs_a2_cp936_table_min and w < ucs_a2_cp936_table_max) {
            // U+2000-U+26FF
            if (w == 0x203E) {
                s = 0xA3FE;
            } else if (w == 0x2218) {
                s = 0xA1E3;
            } else if (w == 0x223C) {
                s = 0xA1AB;
            } else {
                s = cp936.ucs_a2_cp936_table[w - ucs_a2_cp936_table_min];
            }
        } else if (w >= ucs_a3_cp936_table_min and w < ucs_a3_cp936_table_max) {
            // U+2F00-U+33FF
            s = cp936.ucs_a3_cp936_table[w - ucs_a3_cp936_table_min];
        } else if (w >= ucs_i_cp936_table_min and w < ucs_i_cp936_table_max) {
            // U+4D00-9FFF cjk unified ideographs (+ extension a)
            s = cp936.ucs_i_cp936_table[w - ucs_i_cp936_table_min];
        } else if (w >= 0xE000 and w <= 0xE864) {
            // pua
            if (w < 0xe766) {
                s = gbUdaFromUni(w);
            } else {
                // U+E766-U+E864
                s = gbPuaSearch(w, &cp936.mbfl_cp936_pua_tbl, mbfl_cp936_pua_tbl_max);
            }
        } else if (w == 0xF8F5) {
            s = 0xFF;
        } else if (w >= ucs_ci_cp936_table_min and w < ucs_ci_cp936_table_max) {
            // U+F900-U+FA2F cjk compatibility ideographs
            s = cp936.ucs_ci_cp936_table[w - ucs_ci_cp936_table_min];
        } else if (w >= ucs_cf_cp936_table_min and w < ucs_cf_cp936_table_max) {
            s = cp936.ucs_cf_cp936_table[w - ucs_cf_cp936_table_min];
        } else if (w >= ucs_sfv_cp936_table_min and w < ucs_sfv_cp936_table_max) {
            // U+FE50-U+FE6F small form variants
            s = cp936.ucs_sfv_cp936_table[w - ucs_sfv_cp936_table_min];
        } else if (w >= ucs_hff_cp936_table_min and w < ucs_hff_cp936_table_max) {
            // U+FF00-U+FFFF hw/fw forms
            if (w == 0xFF04) {
                s = 0xA1E7;
            } else if (w == 0xFF5E) {
                s = 0xA1AB;
            } else if (w >= 0xFF01 and w <= 0xFF5D) {
                s = w - 0xFF01 + 0xA3A1;
            } else if (w >= 0xFFE0 and w <= 0xFFE5) {
                s = cp936.ucs_hff_s_cp936_table[w - 0xFFE0];
            }
        }

        if (s == 0) {
            if (w == 0) {
                try buf.add(0);
            } else {
                try buf.illegal(w, &mb_wchar_to_cp936);
            }
        } else if (s <= 0x80 or s == 0xFF) {
            try buf.add(s);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// mb_gb18030_2022_to_wchar
fn mb_gb18030_2022_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c < 0x80) {
            buf[o] = c;
            o += 1;
        } else if (c == 0x80 or c == 0xFF) {
            buf[o] = BAD;
            o += 1;
        } else {
            if (p == e) {
                buf[o] = BAD;
                o += 1;
                break;
            }
            const c2 = s_in[p];
            p += 1;

            if (((c >= 0x81 and c <= 0x84) or (c >= 0x90 and c <= 0xE3)) and c2 >= 0x30 and c2 <= 0x39) {
                if (p >= e) {
                    buf[o] = BAD;
                    o += 1;
                    break;
                }
                const c3 = s_in[p];
                p += 1;

                if (c3 >= 0x81 and c3 <= 0xFE and p < e) {
                    const c4 = s_in[p];
                    p += 1;

                    if (c4 >= 0x30 and c4 <= 0x39) {
                        if (c >= 0x90 and c <= 0xE3) {
                            const w: u32 = ((((@as(u32, c) - 0x90) * 10 + (@as(u32, c2) - 0x30)) * 126 + (@as(u32, c3) - 0x81))) * 10 + (@as(u32, c4) - 0x30) + 0x10000;
                            buf[o] = if (w > 0x10FFFF) BAD else w;
                            o += 1;
                        } else {
                            // unicode bmp
                            const w: u32 = (((@as(u32, c) - 0x81) * 10 + (@as(u32, c2) - 0x30)) * 126 + (@as(u32, c3) - 0x81)) * 10 + (@as(u32, c4) - 0x30);
                            const r: u32 = if (w == 0x98A4)
                                0xE78D
                            else if (w == 0x98A6)
                                0xE78E
                            else if (w == 0x98A5)
                                0xE78F
                            else if (w >= 0x98A7 and w <= 0x98AD)
                                w + (0xE790 - 0x98A7)
                            else if (w == 0x1D21)
                                0xE7C7
                            else if (w == 0x4A71)
                                0xE81E
                            else if (w == 0x4A72)
                                0xE826
                            else if (w >= 0x4A73 and w <= 0x4A74)
                                w + (0xE82B - 0x4A73)
                            else if (w == 0x4A75)
                                0xE832
                            else if (w == 0x4A76)
                                0xE843
                            else if (w == 0x4A77)
                                0xE854
                            else if (w == 0x4A78)
                                0xE864
                            else if (w <= 0x99FB)
                                gbBmpToUni(w)
                            else
                                BAD;
                            buf[o] = r;
                            o += 1;
                        }
                    } else {
                        buf[o] = BAD;
                        o += 1;
                    }
                } else {
                    buf[o] = BAD;
                    o += 1;
                }
            } else if (((c >= 0xAA and c <= 0xAF) or (c >= 0xF8 and c <= 0xFE)) and (c2 >= 0xA1 and c2 <= 0xFE)) {
                // uda part 1, 2: U+E000-U+E4C5
                buf[o] = 94 * (if (c >= 0xF8) @as(u32, c) - 0xF2 else @as(u32, c) - 0xAA) + (@as(u32, c2) - 0xA1) + 0xE000;
                o += 1;
            } else if (c >= 0xA1 and c <= 0xA7 and c2 >= 0x40 and c2 < 0xA1 and c2 != 0x7F) {
                // uda part 3: U+E4C6-U+E765
                buf[o] = 96 * (@as(u32, c) - 0xA1) + c2 - @as(u32, if (c2 >= 0x80) 0x41 else 0x40) + 0xE4C6;
                o += 1;
            } else if (c2 >= 0x40 and c2 != 0x7F and c2 != 0xFF) {
                const w: u32 = (@as(u32, c) - 0x81) * 192 + c2 - 0x40;

                if (w >= 0x192B) {
                    if (w <= 0x1EBE) {
                        if (w != 0x1963 and w != 0x1DBF and (w < 0x1E49 or w > 0x1E55) and w != 0x1E7F) {
                            buf[o] = gb18030.gb18030_2022_pua_tbl1[w - 0x192B];
                            o += 1;
                            continue;
                        }
                    } else if (w >= 0x413A) {
                        if (w <= 0x413E) {
                            buf[o] = cp936.cp936_pua_tbl2[w - 0x413A];
                            o += 1;
                            continue;
                        } else if (w >= 0x5DD0 and w <= 0x5E20) {
                            const pua: u32 = ct.gb18030_2022_pua_tbl3[w - 0x5DD0];
                            if (pua != 0) {
                                buf[o] = pua;
                                o += 1;
                                continue;
                            }
                        }
                    }
                }

                if ((c >= 0x81 and c <= 0xA9) or (c >= 0xB0 and c <= 0xF7 and c2 >= 0xA1) or (c >= 0xAA and c <= 0xFE and c2 <= 0xA0)) {
                    buf[o] = cp936.cp936_ucs_table[w];
                    o += 1;
                } else {
                    buf[o] = BAD;
                    o += 1;
                }
            } else {
                buf[o] = BAD;
                o += 1;
            }
        }
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_gb18030_2022
fn mb_wchar_to_gb18030_2022(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s: u32 = 0;

        if (w == 0) {
            try buf.add(0);
            continue;
        } else if (w >= ucs_a1_cp936_table_min and w < ucs_a1_cp936_table_max) {
            if (w == 0x1F9) {
                s = 0xA8BF;
            } else {
                s = cp936.ucs_a1_cp936_table[w - ucs_a1_cp936_table_min];
            }
        } else if (w >= ucs_a2_cp936_table_min and w < ucs_a2_cp936_table_max) {
            if (w == 0x20AC) { // euro sign
                s = 0xA2E3;
            } else {
                s = cp936.ucs_a2_cp936_table[w - ucs_a2_cp936_table_min];
            }
        } else if (w >= ucs_a3_cp936_table_min and w < ucs_a3_cp936_table_max) {
            s = cp936.ucs_a3_cp936_table[w - ucs_a3_cp936_table_min];
        } else if (w >= 0x9FB4 and w <= 0x9FBB) {
            // newly mapped in gb18030-2022
            if (w == 0x9FB4) {
                s = 0xFE59;
            } else if (w == 0x9FB5) {
                s = 0xFE61;
            } else if (w == 0x9FB6) {
                s = 0xFE66;
            } else if (w == 0x9FB7) {
                s = 0xFE67;
            } else if (w == 0x9FB8) {
                s = 0xFE6D;
            } else if (w == 0x9FB9) {
                s = 0xFE7E;
            } else if (w == 0x9FBA) {
                s = 0xFE90;
            } else {
                s = 0xFEA0;
            }
        } else if (w >= ucs_i_cp936_table_min and w < ucs_i_cp936_table_max) {
            s = cp936.ucs_i_cp936_table[w - ucs_i_cp936_table_min];
        } else if (w >= ucs_ci_cp936_table_min and w < ucs_ci_cp936_table_max) {
            // U+F900-U+FA2F cjk compatibility ideographs
            if (w == 0xF92C) {
                s = 0xFD9C;
            } else if (w == 0xF979) {
                s = 0xFD9D;
            } else if (w == 0xF995) {
                s = 0xFD9E;
            } else if (w == 0xF9E7) {
                s = 0xFD9F;
            } else if (w == 0xF9F1) {
                s = 0xFDA0;
            } else if (w >= 0xFA0C and w <= 0xFA29) {
                s = cp936.ucs_ci_s_cp936_table[w - 0xFA0C];
            }
        } else if (w >= ucs_cf_cp936_table_min and w < ucs_cf_cp936_table_max) {
            // cjk compatibility forms
            s = cp936.ucs_cf_cp936_table[w - ucs_cf_cp936_table_min];
        } else if (w >= ucs_sfv_cp936_table_min and w < ucs_sfv_cp936_table_max) {
            // U+FE50-U+FE6F small form variants
            s = cp936.ucs_sfv_cp936_table[w - ucs_sfv_cp936_table_min];
        } else if (w >= ucs_hff_cp936_table_min and w < ucs_hff_cp936_table_max) {
            // U+FF00-U+FFFF hw/fw forms
            if (w == 0xFF04) {
                s = 0xA1E7;
            } else if (w == 0xFF5E) {
                s = 0xA1AB;
            } else if (w >= 0xFF01 and w <= 0xFF5D) {
                s = w - 0xFF01 + 0xA3A1;
            } else if (w >= 0xFFE0 and w <= 0xFFE5) {
                s = cp936.ucs_hff_s_cp936_table[w - 0xFFE0];
            }
        } else if (w >= 0xE000 and w <= 0xE864) {
            // pua
            if (w < 0xE766) {
                s = gbUdaFromUni(w);
            } else {
                // U+E766-U+E864
                s = gbPuaSearch(w, &gb18030.mbfl_gb18030_2022_pua_tbl, mbfl_gb18030_2022_pua_tbl_max);
            }
        } else if (w >= 0xFE10 and w <= 0xFE19) {
            // newly mapped in gb18030-2022
            if (w == 0xFE11) {
                s = 0xA6DB;
            } else if (w == 0xFE12) {
                s = 0xA6DA;
            } else if (w <= 0xFE16) {
                s = w - (0xFE10 - 0xA6D9);
            } else if (w <= 0xFE18) {
                s = w - (0xFE17 - 0xA6EC);
            } else {
                s = 0xA6F3;
            }
        } else if (w == 0x1E3F) {
            // newly mapped in gb18030-2022
            s = 0xA8BC;
        }

        // gb18030 and cp936 differ on some mappings; check the table of those
        if (s == 0 and w >= gb18030.mbfl_gb18030_c_tbl_key[0] and w <= gb18030.mbfl_gb18030_c_tbl_key[mbfl_gb18030_c_tbl_max - 1]) {
            const i = common.bisecSrch2(w, &gb18030.mbfl_gb18030_c_tbl_key, mbfl_gb18030_c_tbl_max);
            if (i >= 0) {
                s = gb18030.mbfl_gb18030_c_tbl_val[@intCast(i)];
            }
        }

        // anything still unmapped needs a 4-byte code
        if (s == 0 and w >= 0x80 and w <= 0xFFFF) {
            // bmp
            const i = common.bisecSrch(w, &gb18030.mbfl_uni2gb2022_tbl, mbfl_gb2022_uni_max);
            if (i >= 0) {
                s = gbFourByte(w - gb18030.mbfl_gb2022_uni_ofst[@intCast(i)], 0x81);
            }
        } else if (w >= 0x10000 and w <= 0x10FFFF) {
            // code set 3: U+10000-U+10FFFF
            s = gbFourByte(w - 0x10000, 0x90);
        }

        if (s == 0) {
            // php passes the plain gb18030 encoder for the error marker here too
            try buf.illegal(w, &mb_wchar_to_gb18030);
        } else if (s < 0x80) {
            try buf.add(s);
        } else if (s > 0xFFFFFF) {
            try buf.add4((s >> 24) & 0xFF, (s >> 16) & 0xFF, (s >> 8) & 0xFF, s & 0xFF);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// step_through_gb18030_str: the last index at or before `limit` that falls
// directly after the end of a (single or multi-byte) character
inline fn step_through_gb18030_str(str: []const u8, p_in: usize, limit: usize) usize {
    var p = p_in;
    while (p < limit) {
        const c = str[p];
        if (c < 0x81 or c == 0xFF) {
            p += 1;
        } else {
            if (limit - p == 1) {
                break;
            }
            const c2 = str[p + 1];
            // a 4-byte char has 0x30-0x39 as its 2nd byte
            const w: usize = if (c2 >= 0x30 and c2 <= 0x39) 4 else 2;
            if (limit - p < w) {
                break;
            }
            p += w;
        }
    }
    return p;
}

// mb_cut_gb18030
fn mb_cut_gb18030(allocator: mbfl.Allocator, str: []const u8, from: usize, len_in: usize) mbfl.Error![]u8 {
    var len = len_in;
    const end = str.len;
    const start = step_through_gb18030_str(str, 0, from);
    // str + from + len > end, without overflowing
    if (len > end - from) {
        len = end - from;
    }
    if (start + len >= end) {
        return allocator.dupe(u8, str[start..end]);
    } else {
        const _end = step_through_gb18030_str(str, start, start + len);
        return allocator.dupe(u8, str[start.._end]);
    }
}

// BIG5/CP950

// is_in_cp950_pua
inline fn is_in_cp950_pua(c1: i32, c: i32) bool {
    if ((c1 >= 0xfa and c1 <= 0xfe) or (c1 >= 0x8e and c1 <= 0xa0) or (c1 >= 0x81 and c1 <= 0x8d) or (c1 >= 0xc7 and c1 <= 0xc8)) {
        return (c >= 0x40 and c <= 0x7e) or (c >= 0xa1 and c <= 0xfe);
    } else if (c1 == 0xc6) {
        return c >= 0xa1 and c <= 0xfe;
    }
    return false;
}

// mb_big5_to_wchar
fn mb_big5_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    // php points e one byte before the end; with no input nothing happens
    if (s_in.len == 0) return 0;
    var p: usize = 0;
    // stop the main loop 1 byte short of the end of the input
    const e = s_in.len - 1;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c <= 0x7F) {
            buf[o] = c;
            o += 1;
        } else if (c > 0xA0 and c <= 0xF9) {
            // in bounds because e stops 1 byte short
            const c2 = s_in[p];
            p += 1;

            if ((c2 >= 0x40 and c2 <= 0x7E) or (c2 >= 0xA1 and c2 <= 0xFE)) {
                var w: u32 = (@as(u32, c) - 0xA1) * 157 + c2 - @as(u32, if (c2 <= 0x7E) 0x40 else 0xA1 - 0x3F);
                w = big5.big5_ucs_table[w];
                if (w == 0) {
                    if (c == 0xC8) {
                        p -= 1;
                    }
                    w = BAD;
                }
                buf[o] = w;
                o += 1;
            } else {
                buf[o] = BAD;
                o += 1;
            }
        } else {
            buf[o] = BAD;
            o += 1;
        }
    }

    // finish up last byte of input string if there is one
    if (p == e and o < buf.len) {
        const c = s_in[p];
        p += 1;
        buf[o] = if (c <= 0x7F) c else BAD;
        o += 1;
    }

    in.* = s_in[p..];
    return o;
}

// the ucs -> big5 lookup shared by mb_wchar_to_big5 and mb_wchar_to_cp950
inline fn ucsToBig5(w: u32) u32 {
    var s: u32 = 0;
    if (w >= ucs_a1_big5_table_min and w < ucs_a1_big5_table_max) {
        s = big5.ucs_a1_big5_table[w - ucs_a1_big5_table_min];
    } else if (w >= ucs_a2_big5_table_min and w < ucs_a2_big5_table_max) {
        s = big5.ucs_a2_big5_table[w - ucs_a2_big5_table_min];
    } else if (w >= ucs_a3_big5_table_min and w < ucs_a3_big5_table_max) {
        s = big5.ucs_a3_big5_table[w - ucs_a3_big5_table_min];
    } else if (w >= ucs_i_big5_table_min and w < ucs_i_big5_table_max) {
        s = big5.ucs_i_big5_table[w - ucs_i_big5_table_min];
    } else if (w >= ucs_r1_big5_table_min and w < ucs_r1_big5_table_max) {
        s = big5.ucs_r1_big5_table[w - ucs_r1_big5_table_min];
    } else if (w >= ucs_r2_big5_table_min and w < ucs_r2_big5_table_max) {
        s = big5.ucs_r2_big5_table[w - ucs_r2_big5_table_min];
    }
    return s;
}

// mb_wchar_to_big5
fn mb_wchar_to_big5(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        const s = ucsToBig5(w);

        if (s == 0) {
            if (w == 0) {
                try buf.add(0);
            } else {
                try buf.illegal(w, &mb_wchar_to_big5);
            }
        } else if (s <= 0x80) {
            try buf.add(s);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// mb_cp950_to_wchar
fn mb_cp950_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c <= 0x7F) {
            buf[o] = c;
            o += 1;
        } else if (c > 0x80 and c <= 0xFE and p < e) {
            const c2 = s_in[p];
            p += 1;

            if ((c2 >= 0x40 and c2 <= 0x7E) or (c2 >= 0xA1 and c2 <= 0xFE)) {
                // c below 0xA1 makes this negative in C's int math, wrapping huge as unsigned
                const wi: i32 = ((@as(i32, c) - 0xA1) * 157) + c2 - @as(i32, if (c2 <= 0x7E) 0x40 else 0xA1 - 0x3F);
                var w: u32 = @bitCast(wi);
                w = if (w < big5_ucs_table_size) big5.big5_ucs_table[w] else 0;

                // pua for cp950
                if (is_in_cp950_pua(c, c2)) {
                    const s: u32 = (@as(u32, c) << 8) | c2;

                    var k: usize = 0;
                    while (k < ct.cp950_pua_tbl.len) : (k += 1) {
                        if (s >= ct.cp950_pua_tbl[k][2] and s <= ct.cp950_pua_tbl[k][3]) {
                            break;
                        }
                    }

                    const row = ct.cp950_pua_tbl[k];
                    if ((row[2] & 0xFF) == 0x40) {
                        w = 157 * (@as(u32, c) - (row[2] >> 8)) + c2 - @as(u32, if (c2 >= 0xA1) 0x62 else 0x40) + row[0];
                    } else {
                        w = s - row[2] + row[0];
                    }
                } else if (c == 0xA1) {
                    if (c2 == 0x45) {
                        w = 0x2027;
                    } else if (c2 == 0x4E) {
                        w = 0xFE51;
                    } else if (c2 == 0x5A) {
                        w = 0x2574;
                    } else if (c2 == 0xC2) {
                        w = 0x00AF;
                    } else if (c2 == 0xC3) {
                        w = 0xFFE3;
                    } else if (c2 == 0xC5) {
                        w = 0x02CD;
                    } else if (c2 == 0xE3) {
                        w = 0xFF5E;
                    } else if (c2 == 0xF2) {
                        w = 0x2295;
                    } else if (c2 == 0xF3) {
                        w = 0x2299;
                    } else if (c2 == 0xFE) {
                        w = 0xFF0F;
                    }
                } else if (c == 0xA2) {
                    if (c2 == 0x40) {
                        w = 0xFF3C;
                    } else if (c2 == 0x41) {
                        w = 0x2215;
                    } else if (c2 == 0x42) {
                        w = 0xFE68;
                    } else if (c2 == 0x46) {
                        w = 0xFFE0;
                    } else if (c2 == 0x47) {
                        w = 0xFFE1;
                    } else if (c2 == 0xCC) {
                        w = 0x5341;
                    } else if (c2 == 0xCE) {
                        w = 0x5345;
                    }
                }

                if (w == 0) w = BAD;
                buf[o] = w;
                o += 1;
            } else {
                buf[o] = BAD;
                o += 1;
            }
        } else {
            buf[o] = BAD;
            o += 1;
        }
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_cp950
fn mb_wchar_to_cp950(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        var s = ucsToBig5(w);

        if (w >= 0xE000 and w <= 0xF848) {
            var k: usize = 0;
            while (k < ct.cp950_pua_tbl.len) : (k += 1) {
                if (w <= ct.cp950_pua_tbl[k][1]) {
                    break;
                }
            }

            const row = ct.cp950_pua_tbl[k];
            var c1: u32 = w - row[0];
            if ((row[2] & 0xFF) == 0x40) {
                const c2: u32 = row[2] >> 8;
                s = ((c1 / 157) + c2) << 8;
                c1 %= 157;
                s |= c1 + @as(u32, if (c1 >= 0x3F) 0x62 else 0x40);
            } else {
                s = c1 + row[2];
            }
        } else if (w == 0xA2 or w == 0xA3 or w == 0x401 or (w >= 0x414 and w <= 0x41C) or (w >= 0x423 and w <= 0x44F) or w == 0x451 or w == 0x2022 or w == 0x203E or w == 0x223C or (w >= 0x2460 and w <= 0x247D) or w == 0x2609 or w == 0x2641 or w == 0x3005 or (w >= 0x302A and w <= 0x30FF) or w == 0xFF64) {
            s = 0;
        } else if (w == 0xAF) {
            s = 0xA1C2;
        } else if (w == 0x2CD) {
            s = 0xA1C5;
        } else if (w == 0x2027) {
            s = 0xA145;
        } else if (w == 0x2215) {
            s = 0xA241;
        } else if (w == 0x2295) {
            s = 0xA1F2;
        } else if (w == 0x2299) {
            s = 0xA1F3;
        } else if (w == 0x2574) {
            s = 0xA15A;
        } else if (w == 0xFE51) {
            s = 0xA14E;
        } else if (w == 0xFE68) {
            s = 0xA242;
        } else if (w == 0xFF3C) {
            s = 0xA240;
        } else if (w == 0xFF5E) {
            s = 0xA1E3;
        } else if (w == 0xFFE0) {
            s = 0xA246;
        } else if (w == 0xFFE1) {
            s = 0xA247;
        } else if (w == 0xFFE3) {
            s = 0xA1C3;
        } else if (w == 0xFF0F) {
            s = 0xA1FE;
        }

        if (s == 0) {
            if (w == 0) {
                try buf.add(0);
            } else {
                // php passes the big5 encoder for the error marker
                try buf.illegal(w, &mb_wchar_to_big5);
            }
        } else if (s <= 0x80) {
            try buf.add(s);
        } else {
            try buf.add2((s >> 8) & 0xFF, s & 0xFF);
        }
    }
}

// HZ

// mb_hz_to_wchar
fn mb_hz_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const s_in = in.*;
    var p: usize = 0;
    const e = s_in.len;
    var o: usize = 0;

    while (p < e and o < buf.len) {
        const c = s_in[p];
        p += 1;

        if (c == '~') {
            // a trailing '~' is consumed with no output, as in php
            if (p == e) {
                break;
            }
            const c2 = s_in[p];
            p += 1;

            if (c2 == '}' and state.* == GB2312) {
                state.* = ASCII;
            } else if (c2 == '{' and state.* == ASCII) {
                state.* = GB2312;
            } else if (c2 == '~' and state.* == ASCII) {
                buf[o] = '~';
                o += 1;
            } else if (c2 == '\n') {
                // "~\n" is a line continuation: no output, no mode shift
            } else {
                // invalid character after ~
                buf[o] = BAD;
                o += 1;
            }
        } else if (((c > 0x20 and c <= 0x29) or (c >= 0x30 and c <= 0x77)) and p < e and state.* == GB2312) {
            const c2 = s_in[p];
            p += 1;

            if (c > 0x20 and c < 0x7F and c2 > 0x20 and c2 < 0x7F) {
                var s: u32 = (@as(u32, c) - 1) * 192 + c2 + 0x40;

                if (s == 0x1864) {
                    s = 0x30FB;
                } else if (s == 0x186A) {
                    s = 0x2015;
                } else if (s == 0x186C) {
                    s = 0x2225;
                } else if ((s >= 0x1920 and s <= 0x192A) or s == 0x1963 or (s >= 0x1C60 and s <= 0x1C7F) or (s >= 0x1DBB and s <= 0x1DC4)) {
                    s = 0;
                } else {
                    s = cp936.cp936_ucs_table[s];
                }
                if (s == 0) s = BAD;
                buf[o] = s;
                o += 1;
            } else {
                buf[o] = BAD;
                o += 1;
            }
        } else if (c < 0x80 and state.* == ASCII) {
            buf[o] = c;
            o += 1;
        } else {
            buf[o] = BAD;
            o += 1;
        }
    }

    in.* = s_in[p..];
    return o;
}

// mb_wchar_to_hz
fn mb_wchar_to_hz(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    for (in) |w| {
        var s: u32 = 0;

        if (w >= ucs_a1_cp936_table_min and w < ucs_a1_cp936_table_max) {
            if (w == 0xB7 or w == 0x144 or w == 0x148 or w == 0x251 or w == 0x261 or w == 0x2CA or w == 0x2CB or w == 0x2D9) {
                s = 0;
            } else {
                s = cp936.ucs_a1_cp936_table[w - ucs_a1_cp936_table_min];
            }
        } else if (w >= ucs_a2_cp936_table_min and w < ucs_a2_cp936_table_max) {
            if (w == 0x2015) {
                s = 0xA1AA;
            } else if (w == 0x2010 or w == 0x2013 or w == 0x2014 or w == 0x2016 or w == 0x2025 or w == 0x2035 or w == 0x2105 or w == 0x2109 or w == 0x2121 or (w >= 0x2170 and w <= 0x2179) or (w >= 0x2196 and w <= 0x2199) or w == 0x2215 or w == 0x221F or w == 0x2223 or w == 0x2252 or w == 0x2266 or w == 0x2267 or w == 0x2295 or (w >= 0x2550 and w <= 0x2573) or w == 0x22BF or w == 0x2609 or (w >= 0x2581 and w <= 0x258F) or (w >= 0x2593 and w <= 0x2595) or w == 0x25BC or w == 0x25BD or (w >= 0x25E2 and w <= 0x25E5)) {
                s = 0;
            } else {
                s = cp936.ucs_a2_cp936_table[w - ucs_a2_cp936_table_min];
            }
        } else if (w >= ucs_a3_cp936_table_min and w < ucs_a3_cp936_table_max) {
            if (w == 0x30FB) {
                s = 0xA1A4;
            } else if (w == 0x3006 or w == 0x3007 or w == 0x3012 or w == 0x3231 or w == 0x32A3 or w >= 0x3300 or (w >= 0x3018 and w <= 0x3040) or (w >= 0x309B and w <= 0x309E) or (w >= 0x30FC and w <= 0x30FE)) {
                s = 0;
            } else {
                s = cp936.ucs_a3_cp936_table[w - ucs_a3_cp936_table_min];
            }
        } else if (w >= ucs_i_gb2312_table_min and w < ucs_i_gb2312_table_max) {
            s = gb2312.ucs_i_gb2312_table[w - ucs_i_gb2312_table_min];
        } else if (w >= ucs_hff_cp936_table_min and w < ucs_hff_cp936_table_max) {
            if (w == 0xFF04) {
                s = 0xA1E7;
            } else if (w == 0xFF5E) {
                s = 0xA1AB;
            } else if (w >= 0xFF01 and w <= 0xFF5D) {
                s = w - 0xFF01 + 0xA3A1;
            } else if (w == 0xFFE0 or w == 0xFFE1 or w == 0xFFE3 or w == 0xFFE5) {
                s = cp936.ucs_hff_s_cp936_table[w - 0xFFE0];
            }
        }

        s &= ~@as(u32, 0x8080);

        if ((s == 0 and w != 0) or (s >= 0x80 and s < 0x2121)) {
            try buf.illegal(w, &mb_wchar_to_hz);
        } else if (s < 0x80) {
            // ascii
            if (buf.state != ASCII) {
                try buf.add2('~', '}');
                buf.state = ASCII;
            }
            if (s == '~') {
                try buf.add2('~', '~');
            } else {
                try buf.add(s);
            }
        } else {
            // gb 2312-80
            if (buf.state != GB2312) {
                try buf.add2('~', '{');
                buf.state = GB2312;
            }
            try buf.add2((s >> 8) & 0x7F, s & 0x7F);
        }
    }

    if (end and buf.state != ASCII) {
        // close the gb2312 run; php leaves buf.state as it is
        try buf.add2('~', '}');
    }
}

pub const mbfl_encoding_euc_cn = mbfl.Encoding{
    .no_encoding = .euc_cn,
    .name = "EUC-CN",
    .mime_name = "CN-GB",
    .aliases = &.{ "CN-GB", "EUC_CN", "eucCN", "x-euc-cn", "gb2312" },
    .mblen_table = &ct.mblen_table_euccn,
    .flag = 0,
    .to_wchar = &mb_euccn_to_wchar,
    .from_wchar = &mb_wchar_to_euccn,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_euc_tw = mbfl.Encoding{
    .no_encoding = .euc_tw,
    .name = "EUC-TW",
    .mime_name = "EUC-TW",
    .aliases = &.{ "EUC_TW", "eucTW", "x-euc-tw" },
    .mblen_table = &ct.mblen_table_euccn,
    .flag = 0,
    .to_wchar = &mb_euctw_to_wchar,
    .from_wchar = &mb_wchar_to_euctw,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_euc_kr = mbfl.Encoding{
    .no_encoding = .euc_kr,
    .name = "EUC-KR",
    .mime_name = "EUC-KR",
    .aliases = &.{ "EUC_KR", "eucKR", "x-euc-kr" },
    .mblen_table = &ct.mblen_table_euccn,
    .flag = 0,
    .to_wchar = &mb_euckr_to_wchar,
    .from_wchar = &mb_wchar_to_euckr,
    .check = null,
    .cut = null,
};

// UHC (CP949): EUC-KR plus 8,822 characters to complete johab
pub const mbfl_encoding_uhc = mbfl.Encoding{
    .no_encoding = .uhc,
    .name = "UHC",
    .mime_name = "UHC",
    .aliases = &.{"CP949"},
    .mblen_table = &ct.mblen_table_81_to_fe,
    .flag = 0,
    .to_wchar = &mb_uhc_to_wchar,
    .from_wchar = &mb_wchar_to_uhc,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_gb18030 = mbfl.Encoding{
    .no_encoding = .gb18030,
    .name = "GB18030",
    .mime_name = "GB18030",
    .aliases = &.{ "gb-18030", "gb-18030-2000" },
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_gb18030_to_wchar,
    .from_wchar = &mb_wchar_to_gb18030,
    .check = null,
    .cut = &mb_cut_gb18030,
};

pub const mbfl_encoding_cp936 = mbfl.Encoding{
    .no_encoding = .cp936,
    .name = "CP936",
    .mime_name = "CP936",
    .aliases = &.{ "CP-936", "GBK" },
    .mblen_table = &ct.mblen_table_81_to_fe,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_cp936_to_wchar,
    .from_wchar = &mb_wchar_to_cp936,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_gb18030_2022 = mbfl.Encoding{
    .no_encoding = .gb18030_2022,
    .name = "GB18030-2022",
    .mime_name = "GB18030-2022",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_gb18030_2022_to_wchar,
    .from_wchar = &mb_wchar_to_gb18030_2022,
    .check = null,
    .cut = &mb_cut_gb18030,
};

pub const mbfl_encoding_big5 = mbfl.Encoding{
    .no_encoding = .big5,
    .name = "BIG-5",
    .mime_name = "BIG5",
    .aliases = &.{ "CN-BIG5", "BIG-FIVE", "BIGFIVE" },
    .mblen_table = &ct.mblen_table_81_to_fe,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_big5_to_wchar,
    .from_wchar = &mb_wchar_to_big5,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_cp950 = mbfl.Encoding{
    .no_encoding = .cp950,
    .name = "CP950",
    .mime_name = "BIG5",
    .aliases = &.{},
    .mblen_table = &ct.mblen_table_81_to_fe,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_cp950_to_wchar,
    .from_wchar = &mb_wchar_to_cp950,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_hz = mbfl.Encoding{
    .no_encoding = .hz,
    .name = "HZ",
    .mime_name = "HZ-GB-2312",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_hz_to_wchar,
    .from_wchar = &mb_wchar_to_hz,
    .check = null,
    .cut = null,
};
