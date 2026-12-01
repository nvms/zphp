// port of libmbfl/filters/mbfilter_ucs2.c: UCS-2, UCS-2BE, UCS-2LE
const mbfl = @import("mbfl.zig");

pub const mbfl_encoding_ucs2 = mbfl.Encoding{
    .no_encoding = .ucs2,
    .name = "UCS-2",
    .mime_name = "UCS-2",
    .aliases = &.{ "ISO-10646-UCS-2", "UCS2", "UNICODE" },
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS2,
    .to_wchar = &mb_ucs2_to_wchar,
    .from_wchar = &mb_wchar_to_ucs2be,
};

// php once had 'byte2be'/'byte2le', which truncated code points above 0xFFFF;
// they live on as aliases
pub const mbfl_encoding_ucs2be = mbfl.Encoding{
    .no_encoding = .ucs2be,
    .name = "UCS-2BE",
    .mime_name = "UCS-2BE",
    .aliases = &.{"byte2be"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS2,
    .to_wchar = &mb_ucs2be_to_wchar,
    .from_wchar = &mb_wchar_to_ucs2be,
};

pub const mbfl_encoding_ucs2le = mbfl.Encoding{
    .no_encoding = .ucs2le,
    .name = "UCS-2LE",
    .mime_name = "UCS-2LE",
    .aliases = &.{"byte2le"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS2,
    .to_wchar = &mb_ucs2le_to_wchar,
    .from_wchar = &mb_wchar_to_ucs2le,
};

const DETECTED_BE: u32 = 1;
const DETECTED_LE: u32 = 2;

pub fn mb_ucs2_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    var dummy: u32 = 0;
    if (state.* == DETECTED_BE) {
        return mb_ucs2be_to_wchar(in, buf, &dummy);
    } else if (state.* == DETECTED_LE) {
        return mb_ucs2le_to_wchar(in, buf, &dummy);
    } else if (in.*.len >= 2) {
        const w = (@as(u32, in.*[0]) << 8) | in.*[1];
        if (w == 0xFFFE) {
            // little-endian bom
            in.* = in.*[2..];
            state.* = DETECTED_LE;
            return mb_ucs2le_to_wchar(in, buf, &dummy);
        } else if (w == 0xFEFF) {
            // big-endian bom; not sent to output
            in.* = in.*[2..];
        }
    }
    state.* = DETECTED_BE;
    return mb_ucs2be_to_wchar(in, buf, &dummy);
}

pub fn mb_ucs2be_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    const e = s.len & ~@as(usize, 1);
    var out_i: usize = 0;
    while (p < e and out_i < buf.len) {
        const c1 = s[p];
        const c2 = s[p + 1];
        p += 2;
        buf[out_i] = (@as(u32, c1) << 8) | c2;
        out_i += 1;
    }
    if (p == e and (s.len & 1) != 0 and out_i < buf.len) {
        // one trailing byte which shouldn't be there
        buf[out_i] = mbfl.BAD_INPUT;
        out_i += 1;
        p += 1;
    }
    in.* = s[p..];
    return out_i;
}

pub fn mb_wchar_to_ucs2be(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < mbfl.WCSPLANE_UCS2MAX) {
            try buf.add2((w >> 8) & 0xFF, w & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_ucs2be);
        }
    }
}

pub fn mb_ucs2le_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    const e = s.len & ~@as(usize, 1);
    var out_i: usize = 0;
    while (p < e and out_i < buf.len) {
        const c1 = s[p];
        const c2 = s[p + 1];
        p += 2;
        buf[out_i] = (@as(u32, c2) << 8) | c1;
        out_i += 1;
    }
    if (p == e and (s.len & 1) != 0 and out_i < buf.len) {
        // one trailing byte which shouldn't be there
        buf[out_i] = mbfl.BAD_INPUT;
        out_i += 1;
        p += 1;
    }
    in.* = s[p..];
    return out_i;
}

pub fn mb_wchar_to_ucs2le(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < mbfl.WCSPLANE_UCS2MAX) {
            try buf.add2(w & 0xFF, (w >> 8) & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_ucs2le);
        }
    }
}
