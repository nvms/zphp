// port of libmbfl/filters/mbfilter_utf32.c: UTF-32, UTF-32BE, UTF-32LE
const mbfl = @import("mbfl.zig");

pub const mbfl_encoding_utf32 = mbfl.Encoding{
    .no_encoding = .utf32,
    .name = "UTF-32",
    .mime_name = "UTF-32",
    .aliases = &.{"utf32"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS4,
    .to_wchar = &mb_utf32_to_wchar,
    .from_wchar = &mb_wchar_to_utf32be,
};

pub const mbfl_encoding_utf32be = mbfl.Encoding{
    .no_encoding = .utf32be,
    .name = "UTF-32BE",
    .mime_name = "UTF-32BE",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS4,
    .to_wchar = &mb_utf32be_to_wchar,
    .from_wchar = &mb_wchar_to_utf32be,
};

pub const mbfl_encoding_utf32le = mbfl.Encoding{
    .no_encoding = .utf32le,
    .name = "UTF-32LE",
    .mime_name = "UTF-32LE",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS4,
    .to_wchar = &mb_utf32le_to_wchar,
    .from_wchar = &mb_wchar_to_utf32le,
};

const DETECTED_BE: u32 = 1;
const DETECTED_LE: u32 = 2;

pub fn mb_utf32_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    var dummy: u32 = 0;
    if (state.* == DETECTED_BE) {
        return mb_utf32be_to_wchar(in, buf, &dummy);
    } else if (state.* == DETECTED_LE) {
        return mb_utf32le_to_wchar(in, buf, &dummy);
    } else if (in.*.len >= 4) {
        const s = in.*;
        const w = (@as(u32, s[0]) << 24) | (@as(u32, s[1]) << 16) | (@as(u32, s[2]) << 8) | s[3];
        if (w == 0xFFFE0000) {
            // little-endian bom
            in.* = s[4..];
            state.* = DETECTED_LE;
            return mb_utf32le_to_wchar(in, buf, &dummy);
        } else if (w == 0xFEFF) {
            // big-endian bom; not sent to output
            in.* = s[4..];
        }
    }
    state.* = DETECTED_BE;
    return mb_utf32be_to_wchar(in, buf, &dummy);
}

pub fn mb_utf32be_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    const e = s.len & ~@as(usize, 3);
    var out_i: usize = 0;
    while (p < e and out_i < buf.len) {
        const w = (@as(u32, s[p]) << 24) | (@as(u32, s[p + 1]) << 16) | (@as(u32, s[p + 2]) << 8) | s[p + 3];
        p += 4;
        if (w < mbfl.WCSPLANE_UTF32MAX and (w < 0xD800 or w > 0xDFFF)) {
            buf[out_i] = w;
        } else {
            buf[out_i] = mbfl.BAD_INPUT;
        }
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

pub fn mb_wchar_to_utf32be(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < mbfl.WCSPLANE_UTF32MAX) {
            try buf.add4((w >> 24) & 0xFF, (w >> 16) & 0xFF, (w >> 8) & 0xFF, w & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_utf32be);
        }
    }
}

pub fn mb_utf32le_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    const e = s.len & ~@as(usize, 3);
    var out_i: usize = 0;
    while (p < e and out_i < buf.len) {
        const w = (@as(u32, s[p + 3]) << 24) | (@as(u32, s[p + 2]) << 16) | (@as(u32, s[p + 1]) << 8) | s[p];
        p += 4;
        if (w < mbfl.WCSPLANE_UTF32MAX and (w < 0xD800 or w > 0xDFFF)) {
            buf[out_i] = w;
        } else {
            buf[out_i] = mbfl.BAD_INPUT;
        }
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

pub fn mb_wchar_to_utf32le(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < mbfl.WCSPLANE_UTF32MAX) {
            try buf.add4(w & 0xFF, (w >> 8) & 0xFF, (w >> 16) & 0xFF, (w >> 24) & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_utf32le);
        }
    }
}
