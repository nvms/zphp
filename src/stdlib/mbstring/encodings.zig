// libmbfl's encoding list and name lookup (mbfl_encoding.c), and
// mb_fast_convert (mbfl_convert.c)
const std = @import("std");
const mbfl = @import("mbfl.zig");
const Encoding = mbfl.Encoding;

const bits = @import("bits.zig");
const sb = @import("singlebyte.zig");
const utf8 = @import("utf8.zig");
const utf16 = @import("utf16.zig");
const utf32 = @import("utf32.zig");
const ucs2 = @import("ucs2.zig");
const ucs4 = @import("ucs4.zig");
const utf7 = @import("utf7.zig");
const utf7imap = @import("utf7imap.zig");
const base64 = @import("base64.zig");
const qprint = @import("qprint.zig");
const uuencode = @import("uuencode.zig");
const htmlent = @import("htmlent.zig");
const jis = @import("cjk_jis.zig");
const sjis = @import("cjk_sjis.zig");
const chinese = @import("cjk_chinese.zig");

pub const pass = &bits.mbfl_encoding_pass;
pub const wchar = &bits.mbfl_encoding_wchar;
pub const @"8bit" = &bits.mbfl_encoding_8bit;
pub const @"7bit" = &bits.mbfl_encoding_7bit;
pub const utf_8 = &utf8.mbfl_encoding_utf8;
pub const ascii = &sb.mbfl_encoding_ascii;
pub const base64_enc = &base64.mbfl_encoding_base64;
pub const qprint_enc = &qprint.mbfl_encoding_qprint;
pub const uuencode_enc = &uuencode.mbfl_encoding_uuencode;
pub const html_ent = &htmlent.mbfl_encoding_html_ent;
pub const utf_7 = &utf7.mbfl_encoding_utf7;
pub const utf7_imap = &utf7imap.mbfl_encoding_utf7imap;
pub const utf_16 = &utf16.mbfl_encoding_utf16;
pub const utf_16be = &utf16.mbfl_encoding_utf16be;
pub const utf_16le = &utf16.mbfl_encoding_utf16le;
pub const utf_32 = &utf32.mbfl_encoding_utf32;
pub const utf_32be = &utf32.mbfl_encoding_utf32be;
pub const utf_32le = &utf32.mbfl_encoding_utf32le;
pub const ucs_2 = &ucs2.mbfl_encoding_ucs2;
pub const ucs_4 = &ucs4.mbfl_encoding_ucs4;
pub const sjis_enc = &sjis.mbfl_encoding_sjis;
pub const euc_jp = &sjis.mbfl_encoding_euc_jp;
pub const jis_enc = &jis.mbfl_encoding_jis;
pub const iso2022jp = &jis.mbfl_encoding_2022jp;
pub const cp932 = &sjis.mbfl_encoding_cp932;
pub const sjiswin = &sjis.mbfl_encoding_sjiswin;
pub const eucjp_win = &sjis.mbfl_encoding_eucjp_win;
pub const cp51932 = &sjis.mbfl_encoding_cp51932;
pub const cp50220 = &jis.mbfl_encoding_cp50220;
pub const cp50221 = &jis.mbfl_encoding_cp50221;
pub const cp50222 = &jis.mbfl_encoding_cp50222;
pub const sjis_docomo = &sjis.mbfl_encoding_sjis_docomo;
pub const sjis_kddi = &sjis.mbfl_encoding_sjis_kddi;
pub const sjis_sb = &sjis.mbfl_encoding_sjis_sb;
pub const iso2022jp_kddi = &jis.mbfl_encoding_2022jp_kddi;
pub const utf8_docomo = &utf8.mbfl_encoding_utf8_docomo;
pub const utf8_kddi_a = &utf8.mbfl_encoding_utf8_kddi_a;
pub const utf8_kddi_b = &utf8.mbfl_encoding_utf8_kddi_b;
pub const utf8_sb = &utf8.mbfl_encoding_utf8_sb;
pub const gb18030 = &chinese.mbfl_encoding_gb18030;
pub const euc_cn = &chinese.mbfl_encoding_euc_cn;
pub const euc_tw = &chinese.mbfl_encoding_euc_tw;
pub const euc_kr = &chinese.mbfl_encoding_euc_kr;
pub const big5 = &chinese.mbfl_encoding_big5;
pub const uhc = &chinese.mbfl_encoding_uhc;
pub const hz = &chinese.mbfl_encoding_hz;
pub const cp936 = &chinese.mbfl_encoding_cp936;
pub const iso8859_1 = &sb.mbfl_encoding_8859_1;
pub const iso8859_2 = &sb.mbfl_encoding_8859_2;
pub const iso8859_5 = &sb.mbfl_encoding_8859_5;
pub const iso8859_7 = &sb.mbfl_encoding_8859_7;
pub const iso8859_9 = &sb.mbfl_encoding_8859_9;
pub const iso8859_15 = &sb.mbfl_encoding_8859_15;
pub const cp1251 = &sb.mbfl_encoding_cp1251;
pub const cp1252 = &sb.mbfl_encoding_cp1252;
pub const cp1254 = &sb.mbfl_encoding_cp1254;
pub const cp866 = &sb.mbfl_encoding_cp866;
pub const koi8r = &sb.mbfl_encoding_koi8r;
pub const armscii8 = &sb.mbfl_encoding_armscii8;
pub const iso2022kr = &jis.mbfl_encoding_2022kr;

// mbfl_encoding_ptr_list, in php's order
pub const list = [_]*const Encoding{
    &base64.mbfl_encoding_base64,
    &uuencode.mbfl_encoding_uuencode,
    &htmlent.mbfl_encoding_html_ent,
    &qprint.mbfl_encoding_qprint,
    &bits.mbfl_encoding_7bit,
    &bits.mbfl_encoding_8bit,
    &ucs4.mbfl_encoding_ucs4,
    &ucs4.mbfl_encoding_ucs4be,
    &ucs4.mbfl_encoding_ucs4le,
    &ucs2.mbfl_encoding_ucs2,
    &ucs2.mbfl_encoding_ucs2be,
    &ucs2.mbfl_encoding_ucs2le,
    &utf32.mbfl_encoding_utf32,
    &utf32.mbfl_encoding_utf32be,
    &utf32.mbfl_encoding_utf32le,
    &utf16.mbfl_encoding_utf16,
    &utf16.mbfl_encoding_utf16be,
    &utf16.mbfl_encoding_utf16le,
    &utf8.mbfl_encoding_utf8,
    &utf7.mbfl_encoding_utf7,
    &utf7imap.mbfl_encoding_utf7imap,
    &sb.mbfl_encoding_ascii,
    &sjis.mbfl_encoding_euc_jp,
    &sjis.mbfl_encoding_sjis,
    &sjis.mbfl_encoding_eucjp_win,
    &sjis.mbfl_encoding_eucjp2004,
    &sjis.mbfl_encoding_sjis_docomo,
    &sjis.mbfl_encoding_sjis_kddi,
    &sjis.mbfl_encoding_sjis_sb,
    &sjis.mbfl_encoding_sjis_mac,
    &sjis.mbfl_encoding_sjis2004,
    &utf8.mbfl_encoding_utf8_docomo,
    &utf8.mbfl_encoding_utf8_kddi_a,
    &utf8.mbfl_encoding_utf8_kddi_b,
    &utf8.mbfl_encoding_utf8_sb,
    &sjis.mbfl_encoding_cp932,
    &sjis.mbfl_encoding_sjiswin,
    &sjis.mbfl_encoding_cp51932,
    &jis.mbfl_encoding_jis,
    &jis.mbfl_encoding_2022jp,
    &jis.mbfl_encoding_2022jpms,
    &chinese.mbfl_encoding_gb18030,
    &chinese.mbfl_encoding_gb18030_2022,
    &sb.mbfl_encoding_cp1252,
    &sb.mbfl_encoding_cp1254,
    &sb.mbfl_encoding_8859_1,
    &sb.mbfl_encoding_8859_2,
    &sb.mbfl_encoding_8859_3,
    &sb.mbfl_encoding_8859_4,
    &sb.mbfl_encoding_8859_5,
    &sb.mbfl_encoding_8859_6,
    &sb.mbfl_encoding_8859_7,
    &sb.mbfl_encoding_8859_8,
    &sb.mbfl_encoding_8859_9,
    &sb.mbfl_encoding_8859_10,
    &sb.mbfl_encoding_8859_13,
    &sb.mbfl_encoding_8859_14,
    &sb.mbfl_encoding_8859_15,
    &sb.mbfl_encoding_8859_16,
    &chinese.mbfl_encoding_euc_cn,
    &chinese.mbfl_encoding_cp936,
    &chinese.mbfl_encoding_hz,
    &chinese.mbfl_encoding_euc_tw,
    &chinese.mbfl_encoding_big5,
    &chinese.mbfl_encoding_cp950,
    &chinese.mbfl_encoding_euc_kr,
    &chinese.mbfl_encoding_uhc,
    &jis.mbfl_encoding_2022kr,
    &sb.mbfl_encoding_cp1251,
    &sb.mbfl_encoding_cp866,
    &sb.mbfl_encoding_koi8r,
    &sb.mbfl_encoding_koi8u,
    &sb.mbfl_encoding_armscii8,
    &sb.mbfl_encoding_cp850,
    &jis.mbfl_encoding_2022jp_2004,
    &jis.mbfl_encoding_2022jp_kddi,
    &jis.mbfl_encoding_cp50220,
    &jis.mbfl_encoding_cp50221,
    &jis.mbfl_encoding_cp50222,
};

// mbfl_name2encoding_ex: the name, then mime names, then aliases, all
// case-insensitive. the perfect hash only accepts names of 2 to 23 bytes,
// which every name in the list satisfies, so a linear search is equivalent
pub fn byName(name: []const u8) ?*const Encoding {
    if (name.len >= 2 and name.len <= 23) {
        for (list) |e| if (std.ascii.eqlIgnoreCase(e.name, name)) return e;
    }
    for (list) |e| if (e.mime_name) |m| {
        if (std.ascii.eqlIgnoreCase(m, name)) return e;
    };
    for (list) |e| for (e.aliases) |a| {
        if (std.ascii.eqlIgnoreCase(a, name)) return e;
    };
    return null;
}

// mbfl_no2encoding
pub fn byNo(no: mbfl.NoEncoding) ?*const Encoding {
    for (list) |e| if (e.no_encoding == no) return e;
    return null;
}

// mbfl_encoding_preferred_mime_name
pub fn preferredMimeName(e: *const Encoding) ?[]const u8 {
    if (e.mime_name) |m| if (m.len > 0) return m;
    return null;
}

// mb_fast_convert: base64 and quoted-printable are transfer encodings, so
// php passes the raw bytes through 8bit on the other side
pub fn convert(allocator: mbfl.Allocator, in_bytes: []const u8, from_in: *const Encoding, to_in: *const Encoding, repl_char: u32, err_mode: u32, num_errors: ?*u32) mbfl.Error![]u8 {
    var from = from_in;
    var to = to_in;
    if (to == base64_enc or to == qprint_enc) {
        from = @"8bit";
    } else if (from == base64_enc or from == qprint_enc or from == uuencode_enc) {
        to = @"8bit";
    }
    var wchar_buf: [128]u32 = undefined;
    var state: u32 = 0;
    var in = in_bytes;
    var buf = try mbfl.ConvertBuf.init(allocator, in.len, repl_char, err_mode);
    errdefer buf.deinit();
    while (in.len > 0) {
        const n = from.to_wchar.?(&in, &wchar_buf, &state);
        std.debug.assert(n <= wchar_buf.len);
        try to.from_wchar.?(wchar_buf[0..n], &buf, in.len == 0);
    }
    if (num_errors) |e| e.* = buf.errors;
    return buf.result();
}
