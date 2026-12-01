// port of libmbfl/filters/mbfilter_ucs4.c: UCS-4, UCS-4BE, UCS-4LE
const mbfl = @import("mbfl.zig");

pub const mbfl_encoding_ucs4 = mbfl.Encoding{
    .no_encoding = .ucs4,
    .name = "UCS-4",
    .mime_name = "UCS-4",
    .aliases = &.{ "ISO-10646-UCS-4", "UCS4" },
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS4,
    .to_wchar = &mb_ucs4_to_wchar,
    .from_wchar = &mb_wchar_to_ucs4be,
};

// php once had 'byte4be'/'byte4le', nearly the same as UCS-4; they live on
// as aliases
pub const mbfl_encoding_ucs4be = mbfl.Encoding{
    .no_encoding = .ucs4be,
    .name = "UCS-4BE",
    .mime_name = "UCS-4BE",
    .aliases = &.{"byte4be"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS4,
    .to_wchar = &mb_ucs4be_to_wchar,
    .from_wchar = &mb_wchar_to_ucs4be,
};

pub const mbfl_encoding_ucs4le = mbfl.Encoding{
    .no_encoding = .ucs4le,
    .name = "UCS-4LE",
    .mime_name = "UCS-4LE",
    .aliases = &.{"byte4le"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS4,
    .to_wchar = &mb_ucs4le_to_wchar,
    .from_wchar = &mb_wchar_to_ucs4le,
};

const DETECTED_BE: u32 = 1;
const DETECTED_LE: u32 = 2;

pub fn mb_ucs4_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    var dummy: u32 = 0;
    if (state.* == DETECTED_BE) {
        return mb_ucs4be_to_wchar(in, buf, &dummy);
    } else if (state.* == DETECTED_LE) {
        return mb_ucs4le_to_wchar(in, buf, &dummy);
    } else if (in.*.len >= 4) {
        const s = in.*;
        const w = (@as(u32, s[0]) << 24) | (@as(u32, s[1]) << 16) | (@as(u32, s[2]) << 8) | s[3];
        if (w == 0xFFFE0000) {
            // little-endian bom
            in.* = s[4..];
            state.* = DETECTED_LE;
            return mb_ucs4le_to_wchar(in, buf, &dummy);
        } else if (w == 0xFEFF) {
            // big-endian bom; not sent to output
            in.* = s[4..];
        }
    }
    state.* = DETECTED_BE;
    return mb_ucs4be_to_wchar(in, buf, &dummy);
}

pub fn mb_ucs4be_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    const e = s.len & ~@as(usize, 3);
    var out_i: usize = 0;
    while (p < e and out_i < buf.len) {
        const w = (@as(u32, s[p]) << 24) | (@as(u32, s[p + 1]) << 16) | (@as(u32, s[p + 2]) << 8) | s[p + 3];
        p += 4;
        buf[out_i] = w;
        out_i += 1;
    }
    if (p == e and (s.len & 3) != 0 and out_i < buf.len) {
        // 1-3 trailing bytes which shouldn't be there
        buf[out_i] = mbfl.BAD_INPUT;
        out_i += 1;
        p = s.len;
    }
    in.* = s[p..];
    return out_i;
}

pub fn mb_wchar_to_ucs4be(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w != mbfl.BAD_INPUT) {
            try buf.add4((w >> 24) & 0xFF, (w >> 16) & 0xFF, (w >> 8) & 0xFF, w & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_ucs4be);
        }
    }
}

pub fn mb_ucs4le_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    const e = s.len & ~@as(usize, 3);
    var out_i: usize = 0;
    while (p < e and out_i < buf.len) {
        const w = (@as(u32, s[p + 3]) << 24) | (@as(u32, s[p + 2]) << 16) | (@as(u32, s[p + 1]) << 8) | s[p];
        p += 4;
        buf[out_i] = w;
        out_i += 1;
    }
    if (p == e and (s.len & 3) != 0 and out_i < buf.len) {
        // 1-3 trailing bytes which shouldn't be there
        buf[out_i] = mbfl.BAD_INPUT;
        out_i += 1;
        p = s.len;
    }
    in.* = s[p..];
    return out_i;
}

pub fn mb_wchar_to_ucs4le(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w != mbfl.BAD_INPUT) {
            try buf.add4(w & 0xFF, (w >> 8) & 0xFF, (w >> 16) & 0xFF, (w >> 24) & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_ucs4le);
        }
    }
}
