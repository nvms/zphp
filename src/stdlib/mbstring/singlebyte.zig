// port of libmbfl/filters/mbfilter_singlebyte.c: ascii, iso-8859-x, the
// windows/dos/koi8 code pages and armscii-8
const mbfl = @import("mbfl.zig");
const tables = @import("tables/mbfilter_singlebyte_c.zig");

inline fn coalesce(a: u32, b: u32) u32 {
    return if (a != 0) a else b;
}

// DEF_SB_TBL: bytes below tbl_min map to themselves, the rest go through tbl;
// a 0 entry in tbl is an unmapped byte
fn sbTbl(comptime tbl_min: u32, comptime tbl: []const u16) type {
    return struct {
        fn to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
            _ = state;
            const p_in = in.*;
            var p: usize = 0;
            var out_i: usize = 0;
            while (p < p_in.len and out_i < buf.len) {
                const c: u32 = p_in[p];
                p += 1;
                buf[out_i] = if (c < tbl_min) c else coalesce(tbl[c - tbl_min], mbfl.BAD_INPUT);
                out_i += 1;
            }
            in.* = p_in[p..];
            return out_i;
        }

        fn from_wchar(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
            _ = end;
            for (in) |w| {
                if (w < tbl_min) {
                    try buf.add(w & 0xFF);
                } else next_iteration: {
                    var i: u32 = 0;
                    while (i < 256 - tbl_min) : (i += 1) {
                        if (w == tbl[i]) {
                            try buf.add(i + tbl_min);
                            break :next_iteration;
                        }
                    }
                    try buf.illegal(w, &from_wchar);
                }
            }
        }
    };
}

// DEF_SB: the descriptor every single-byte encoding shares
fn defSb(
    comptime id: mbfl.NoEncoding,
    comptime name: []const u8,
    comptime mime_name: ?[]const u8,
    comptime aliases: []const []const u8,
    comptime to_wchar: mbfl.ToWcharFn,
    comptime from_wchar: mbfl.FromWcharFn,
) mbfl.Encoding {
    return .{
        .no_encoding = id,
        .name = name,
        .mime_name = mime_name,
        .aliases = aliases,
        .mblen_table = null,
        .flag = mbfl.ENCTYPE_SBCS,
        .to_wchar = to_wchar,
        .from_wchar = from_wchar,
        .check = null,
        .cut = null,
    };
}

// the grand-daddy of them all: ascii
pub const mbfl_encoding_ascii = defSb(.ascii, "ASCII", "US-ASCII", &.{ "ANSI_X3.4-1968", "iso-ir-6", "ANSI_X3.4-1986", "ISO_646.irv:1991", "US-ASCII", "ISO646-US", "us", "IBM367", "IBM-367", "cp367", "csASCII" }, &mb_ascii_to_wchar, &mb_wchar_to_ascii);

fn mb_ascii_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const p_in = in.*;
    var p: usize = 0;
    var out_i: usize = 0;
    while (p < p_in.len and out_i < buf.len) {
        const c: u32 = p_in[p];
        p += 1;
        buf[out_i] = if (c < 0x80) c else mbfl.BAD_INPUT;
        out_i += 1;
    }
    in.* = p_in[p..];
    return out_i;
}

fn mb_wchar_to_ascii(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < 0x80) {
            try buf.add(w & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_ascii);
        }
    }
}

// iso-8859-x

pub const mbfl_encoding_8859_1 = defSb(.@"8859_1", "ISO-8859-1", "ISO-8859-1", &.{ "ISO8859-1", "latin1" }, &mb_8859_1_to_wchar, &mb_wchar_to_8859_1);

fn mb_8859_1_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const p_in = in.*;
    var p: usize = 0;
    var out_i: usize = 0;
    while (p < p_in.len and out_i < buf.len) {
        buf[out_i] = p_in[p];
        out_i += 1;
        p += 1;
    }
    in.* = p_in[p..];
    return out_i;
}

fn mb_wchar_to_8859_1(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < 0x100) {
            try buf.add(w);
        } else {
            try buf.illegal(w, &mb_wchar_to_8859_1);
        }
    }
}

const sb_8859_2 = sbTbl(0xA0, &tables.iso8859_2_ucs_table);
pub const mbfl_encoding_8859_2 = defSb(.@"8859_2", "ISO-8859-2", "ISO-8859-2", &.{ "ISO8859-2", "latin2" }, &sb_8859_2.to_wchar, &sb_8859_2.from_wchar);

const sb_8859_3 = sbTbl(0xA0, &tables.iso8859_3_ucs_table);
pub const mbfl_encoding_8859_3 = defSb(.@"8859_3", "ISO-8859-3", "ISO-8859-3", &.{ "ISO8859-3", "latin3" }, &sb_8859_3.to_wchar, &sb_8859_3.from_wchar);

const sb_8859_4 = sbTbl(0xA0, &tables.iso8859_4_ucs_table);
pub const mbfl_encoding_8859_4 = defSb(.@"8859_4", "ISO-8859-4", "ISO-8859-4", &.{ "ISO8859-4", "latin4" }, &sb_8859_4.to_wchar, &sb_8859_4.from_wchar);

const sb_8859_5 = sbTbl(0xA0, &tables.iso8859_5_ucs_table);
pub const mbfl_encoding_8859_5 = defSb(.@"8859_5", "ISO-8859-5", "ISO-8859-5", &.{ "ISO8859-5", "cyrillic" }, &sb_8859_5.to_wchar, &sb_8859_5.from_wchar);

const sb_8859_6 = sbTbl(0xA0, &tables.iso8859_6_ucs_table);
pub const mbfl_encoding_8859_6 = defSb(.@"8859_6", "ISO-8859-6", "ISO-8859-6", &.{ "ISO8859-6", "arabic" }, &sb_8859_6.to_wchar, &sb_8859_6.from_wchar);

const sb_8859_7 = sbTbl(0xA0, &tables.iso8859_7_ucs_table);
pub const mbfl_encoding_8859_7 = defSb(.@"8859_7", "ISO-8859-7", "ISO-8859-7", &.{ "ISO8859-7", "greek" }, &sb_8859_7.to_wchar, &sb_8859_7.from_wchar);

const sb_8859_8 = sbTbl(0xA0, &tables.iso8859_8_ucs_table);
pub const mbfl_encoding_8859_8 = defSb(.@"8859_8", "ISO-8859-8", "ISO-8859-8", &.{ "ISO8859-8", "hebrew" }, &sb_8859_8.to_wchar, &sb_8859_8.from_wchar);

const sb_8859_9 = sbTbl(0xA0, &tables.iso8859_9_ucs_table);
pub const mbfl_encoding_8859_9 = defSb(.@"8859_9", "ISO-8859-9", "ISO-8859-9", &.{ "ISO8859-9", "latin5" }, &sb_8859_9.to_wchar, &sb_8859_9.from_wchar);

const sb_8859_10 = sbTbl(0xA0, &tables.iso8859_10_ucs_table);
pub const mbfl_encoding_8859_10 = defSb(.@"8859_10", "ISO-8859-10", "ISO-8859-10", &.{ "ISO8859-10", "latin6" }, &sb_8859_10.to_wchar, &sb_8859_10.from_wchar);

const sb_8859_13 = sbTbl(0xA0, &tables.iso8859_13_ucs_table);
pub const mbfl_encoding_8859_13 = defSb(.@"8859_13", "ISO-8859-13", "ISO-8859-13", &.{"ISO8859-13"}, &sb_8859_13.to_wchar, &sb_8859_13.from_wchar);

const sb_8859_14 = sbTbl(0xA0, &tables.iso8859_14_ucs_table);
pub const mbfl_encoding_8859_14 = defSb(.@"8859_14", "ISO-8859-14", "ISO-8859-14", &.{ "ISO8859-14", "latin8" }, &sb_8859_14.to_wchar, &sb_8859_14.from_wchar);

const sb_8859_15 = sbTbl(0xA0, &tables.iso8859_15_ucs_table);
pub const mbfl_encoding_8859_15 = defSb(.@"8859_15", "ISO-8859-15", "ISO-8859-15", &.{"ISO8859-15"}, &sb_8859_15.to_wchar, &sb_8859_15.from_wchar);

const sb_8859_16 = sbTbl(0xA0, &tables.iso8859_16_ucs_table);
pub const mbfl_encoding_8859_16 = defSb(.@"8859_16", "ISO-8859-16", "ISO-8859-16", &.{"ISO8859-16"}, &sb_8859_16.to_wchar, &sb_8859_16.from_wchar);

const sb_cp1251 = sbTbl(0x80, &tables.cp1251_ucs_table);
pub const mbfl_encoding_cp1251 = defSb(.cp1251, "Windows-1251", "Windows-1251", &.{ "CP1251", "CP-1251", "WINDOWS-1251" }, &sb_cp1251.to_wchar, &sb_cp1251.from_wchar);

// mbfilter_singlebyte.c's own cp1252_ucs_table (0x81, 0x8d, ... map to
// themselves), not the one in unicode_table_cp1252.h
pub const mbfl_encoding_cp1252 = defSb(.cp1252, "Windows-1252", "Windows-1252", &.{"cp1252"}, &mb_cp1252_to_wchar, &mb_wchar_to_cp1252);

fn mb_cp1252_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const p_in = in.*;
    var p: usize = 0;
    var out_i: usize = 0;
    while (p < p_in.len and out_i < buf.len) {
        const c: u32 = p_in[p];
        p += 1;
        if (c >= 0x80 and c < 0xA0) {
            buf[out_i] = coalesce(tables.cp1252_ucs_table[c - 0x80], mbfl.BAD_INPUT);
        } else {
            buf[out_i] = c;
        }
        out_i += 1;
    }
    in.* = p_in[p..];
    return out_i;
}

fn mb_wchar_to_cp1252(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| continue_cp1252: {
        if (w >= 0x100) {
            var i: u32 = 0;
            while (i < 32) : (i += 1) {
                if (w == tables.cp1252_ucs_table[i]) {
                    try buf.add(i + 0x80);
                    break :continue_cp1252;
                }
            }
            try buf.illegal(w, &mb_wchar_to_cp1252);
        } else if (w <= 0x7F or w >= 0xA0 or w == 0x81 or w == 0x8D or w == 0x8F or w == 0x90 or w == 0x9D) {
            try buf.add(w);
        } else {
            try buf.illegal(w, &mb_wchar_to_cp1252);
        }
    }
}

const sb_cp1254 = sbTbl(0x80, &tables.cp1254_ucs_table);
pub const mbfl_encoding_cp1254 = defSb(.cp1254, "Windows-1254", "Windows-1254", &.{ "CP1254", "CP-1254", "WINDOWS-1254" }, &sb_cp1254.to_wchar, &sb_cp1254.from_wchar);

const sb_cp866 = sbTbl(0x80, &tables.cp866_ucs_table);
pub const mbfl_encoding_cp866 = defSb(.cp866, "CP866", "CP866", &.{ "CP-866", "IBM866", "IBM-866" }, &sb_cp866.to_wchar, &sb_cp866.from_wchar);

const sb_cp850 = sbTbl(0x80, &tables.cp850_ucs_table);
pub const mbfl_encoding_cp850 = defSb(.cp850, "CP850", "CP850", &.{ "CP-850", "IBM850", "IBM-850" }, &sb_cp850.to_wchar, &sb_cp850.from_wchar);

const sb_koi8r = sbTbl(0x80, &tables.koi8r_ucs_table);
pub const mbfl_encoding_koi8r = defSb(.koi8r, "KOI8-R", "KOI8-R", &.{"KOI8R"}, &sb_koi8r.to_wchar, &sb_koi8r.from_wchar);

const sb_koi8u = sbTbl(0x80, &tables.koi8u_ucs_table);
pub const mbfl_encoding_koi8u = defSb(.koi8u, "KOI8-U", "KOI8-U", &.{"KOI8U"}, &sb_koi8u.to_wchar, &sb_koi8u.from_wchar);

pub const mbfl_encoding_armscii8 = defSb(.armscii8, "ArmSCII-8", "ArmSCII-8", &.{ "ArmSCII8", "ARMSCII-8", "ARMSCII8" }, &mb_armscii8_to_wchar, &mb_wchar_to_armscii8);

fn mb_armscii8_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const p_in = in.*;
    var p: usize = 0;
    var out_i: usize = 0;
    while (p < p_in.len and out_i < buf.len) {
        const c: u32 = p_in[p];
        p += 1;
        buf[out_i] = if (c < 0xA0) c else coalesce(tables.armscii8_ucs_table[c - 0xA0], mbfl.BAD_INPUT);
        out_i += 1;
    }
    in.* = p_in[p..];
    return out_i;
}

fn mb_wchar_to_armscii8(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| continue_armscii8: {
        if (w >= 0x28 and w <= 0x2F) {
            try buf.add(tables.ucs_armscii8_table[w - 0x28]);
        } else if (w < 0xA0) {
            try buf.add(w);
        } else {
            var i: u32 = 0;
            while (i < 0x60) : (i += 1) {
                if (w == tables.armscii8_ucs_table[i]) {
                    try buf.add(0xA0 + i);
                    break :continue_armscii8;
                }
            }
            try buf.illegal(w, &mb_wchar_to_armscii8);
        }
    }
}
