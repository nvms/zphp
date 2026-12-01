// port of libmbfl/filters/mbfilter_utf16.c: UTF-16, UTF-16BE, UTF-16LE.
// php has avx2 versions of the BE/LE converters; only the scalar (_default)
// path is ported, which php itself uses when avx2 is unavailable
const mbfl = @import("mbfl.zig");

pub const mbfl_encoding_utf16 = mbfl.Encoding{
    .no_encoding = .utf16,
    .name = "UTF-16",
    .mime_name = "UTF-16",
    .aliases = &.{"utf16"},
    .mblen_table = null,
    .flag = 0,
    .to_wchar = &mb_utf16_to_wchar,
    .from_wchar = &mb_wchar_to_utf16be,
    .check = null,
    .cut = &mb_cut_utf16,
};

pub const mbfl_encoding_utf16be = mbfl.Encoding{
    .no_encoding = .utf16be,
    .name = "UTF-16BE",
    .mime_name = "UTF-16BE",
    .aliases = &.{},
    .mblen_table = null,
    .flag = 0,
    .to_wchar = &mb_utf16be_to_wchar,
    .from_wchar = &mb_wchar_to_utf16be,
    .check = null,
    .cut = &mb_cut_utf16be,
};

pub const mbfl_encoding_utf16le = mbfl.Encoding{
    .no_encoding = .utf16le,
    .name = "UTF-16LE",
    .mime_name = "UTF-16LE",
    .aliases = &.{},
    .mblen_table = null,
    .flag = 0,
    .to_wchar = &mb_utf16le_to_wchar,
    .from_wchar = &mb_wchar_to_utf16le,
    .check = null,
    .cut = &mb_cut_utf16le,
};

const DETECTED_BE: u32 = 1;
const DETECTED_LE: u32 = 2;

pub fn mb_utf16_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    var dummy: u32 = 0;
    if (state.* == DETECTED_BE) {
        return mb_utf16be_to_wchar(in, buf, &dummy);
    } else if (state.* == DETECTED_LE) {
        return mb_utf16le_to_wchar(in, buf, &dummy);
    } else if (in.*.len >= 2) {
        const s = in.*;
        const n: u16 = (@as(u16, s[0]) << 8) | s[1];
        if (n == 0xFFFE) {
            // little-endian bom
            in.* = s[2..];
            state.* = DETECTED_LE;
            return mb_utf16le_to_wchar(in, buf, &dummy);
        }
        if (n == 0xFEFF) {
            // big-endian bom; not sent to output
            in.* = s[2..];
        }
    }
    state.* = DETECTED_BE;
    return mb_utf16be_to_wchar(in, buf, &dummy);
}

// mb_utf16be_to_wchar_default
pub fn mb_utf16be_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    // only whole 16-bit words; a trailing byte is handled at the end
    const e = s.len & ~@as(usize, 1);
    // one short of the buffer since one step can emit two code points
    const limit = buf.len -| 1;
    var out_i: usize = 0;

    while (p < e and out_i < limit) {
        const c1 = s[p];
        const c2 = s[p + 1];
        p += 2;
        const n: u32 = (@as(u32, c1) << 8) | c2;

        if (n >= 0xD800 and n <= 0xDBFF) {
            if (p < e) {
                const c3 = s[p];
                const c4 = s[p + 1];
                p += 2;
                const n2: u32 = (@as(u32, c3) << 8) | c4;

                if (n2 >= 0xD800 and n2 <= 0xDBFF) {
                    // another first half where the second was expected
                    buf[out_i] = mbfl.BAD_INPUT;
                    out_i += 1;
                    p -= 2;
                } else if (n2 >= 0xDC00 and n2 <= 0xDFFF) {
                    buf[out_i] = (((n & 0x3FF) << 10) | (n2 & 0x3FF)) + 0x10000;
                    out_i += 1;
                } else {
                    // first half followed by a normal code point
                    buf[out_i] = mbfl.BAD_INPUT;
                    buf[out_i + 1] = n2;
                    out_i += 2;
                }
            } else {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
            }
        } else if (n >= 0xDC00 and n <= 0xDFFF) {
            // second half came first
            buf[out_i] = mbfl.BAD_INPUT;
            out_i += 1;
        } else {
            buf[out_i] = n;
            out_i += 1;
        }
    }

    if (p == e and (s.len & 1) != 0 and out_i < limit) {
        // a trailing byte which shouldn't be there
        buf[out_i] = mbfl.BAD_INPUT;
        out_i += 1;
        p += 1;
    }

    in.* = s[p..];
    return out_i;
}

// mb_wchar_to_utf16be_default
pub fn mb_wchar_to_utf16be(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < mbfl.WCSPLANE_UCS2MAX) {
            try buf.add2((w >> 8) & 0xFF, w & 0xFF);
        } else if (w < mbfl.WCSPLANE_UTF32MAX) {
            const n1: u32 = (((w >> 10) - 0x40) | 0xD800) & 0xFFFF;
            const n2: u32 = ((w & 0x3FF) | 0xDC00) & 0xFFFF;
            try buf.add4((n1 >> 8) & 0xFF, n1 & 0xFF, (n2 >> 8) & 0xFF, n2 & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_utf16be);
        }
    }
}

// mb_utf16le_to_wchar_default
pub fn mb_utf16le_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    var p: usize = 0;
    const e = s.len & ~@as(usize, 1);
    const limit = buf.len -| 1;
    var out_i: usize = 0;

    while (p < e and out_i < limit) {
        const c1 = s[p];
        const c2 = s[p + 1];
        p += 2;
        const n: u32 = (@as(u32, c2) << 8) | c1;

        if (n >= 0xD800 and n <= 0xDBFF) {
            if (p < e) {
                const c3 = s[p];
                const c4 = s[p + 1];
                p += 2;
                const n2: u32 = (@as(u32, c4) << 8) | c3;

                if (n2 >= 0xD800 and n2 <= 0xDBFF) {
                    buf[out_i] = mbfl.BAD_INPUT;
                    out_i += 1;
                    p -= 2;
                } else if (n2 >= 0xDC00 and n2 <= 0xDFFF) {
                    buf[out_i] = (((n & 0x3FF) << 10) | (n2 & 0x3FF)) + 0x10000;
                    out_i += 1;
                } else {
                    buf[out_i] = mbfl.BAD_INPUT;
                    buf[out_i + 1] = n2;
                    out_i += 2;
                }
            } else {
                buf[out_i] = mbfl.BAD_INPUT;
                out_i += 1;
            }
        } else if (n >= 0xDC00 and n <= 0xDFFF) {
            buf[out_i] = mbfl.BAD_INPUT;
            out_i += 1;
        } else {
            buf[out_i] = n;
            out_i += 1;
        }
    }

    if (p == e and (s.len & 1) != 0 and out_i < limit) {
        buf[out_i] = mbfl.BAD_INPUT;
        out_i += 1;
        p += 1;
    }

    in.* = s[p..];
    return out_i;
}

// mb_wchar_to_utf16le_default
pub fn mb_wchar_to_utf16le(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w < mbfl.WCSPLANE_UCS2MAX) {
            try buf.add2(w & 0xFF, (w >> 8) & 0xFF);
        } else if (w < mbfl.WCSPLANE_UTF32MAX) {
            const n1: u32 = (((w >> 10) - 0x40) | 0xD800) & 0xFFFF;
            const n2: u32 = ((w & 0x3FF) | 0xDC00) & 0xFFFF;
            try buf.add4(n1 & 0xFF, (n1 >> 8) & 0xFF, n2 & 0xFF, (n2 >> 8) & 0xFF);
        } else {
            try buf.illegal(w, &mb_wchar_to_utf16le);
        }
    }
}

pub fn mb_cut_utf16be(allocator: mbfl.Allocator, str: []const u8, from_arg: usize, len_arg: usize) mbfl.Error![]u8 {
    var from = from_arg;
    var len = len_arg;
    const end = str.len;
    if (len > end -| from) len = end -| from;
    from &= ~@as(usize, 1);
    len &= ~@as(usize, 1);
    const start = from;
    if (len < 2 or (end -| start) < 2) return allocator.alloc(u8, 0);
    // is the first code unit the second half of a surrogate pair?
    if (from > 0) {
        const start_cp = (@as(u32, str[start]) << 8) + str[start + 1];
        if (start_cp >= 0xDC00 and start_cp <= 0xDFFF) {
            const preceding_cp = (@as(u32, str[start - 2]) << 8) + str[start - 1];
            if (preceding_cp >= 0xD800 and preceding_cp <= 0xDBFF) {
                // php moves `from` here but `start` was already taken, so
                // this has no effect on the result; kept for fidelity
                from -= 2;
            }
        }
    }
    // same for the ending cut point
    var _end = start + len;
    if (_end > end) _end = end;
    const ending_cp = (@as(u32, str[_end - 2]) << 8) + str[_end - 1];
    if (ending_cp >= 0xD800 and ending_cp <= 0xDBFF) _end -= 2;
    return allocator.dupe(u8, str[start.._end]);
}

pub fn mb_cut_utf16le(allocator: mbfl.Allocator, str: []const u8, from_arg: usize, len_arg: usize) mbfl.Error![]u8 {
    var from = from_arg;
    var len = len_arg;
    const end = str.len;
    if (len > end -| from) len = end -| from;
    from &= ~@as(usize, 1);
    len &= ~@as(usize, 1);
    const start = from;
    if (len < 2 or (end -| start) < 2) return allocator.alloc(u8, 0);
    if (from > 0) {
        const start_cp = (@as(u32, str[start + 1]) << 8) + str[start];
        if (start_cp >= 0xDC00 and start_cp <= 0xDFFF) {
            const preceding_cp = (@as(u32, str[start - 1]) << 8) + str[start - 2];
            if (preceding_cp >= 0xD800 and preceding_cp <= 0xDBFF) {
                // no effect on `start`, as in php
                from -= 2;
            }
        }
    }
    var _end = start + len;
    if (_end > end) _end = end;
    const ending_cp = (@as(u32, str[_end - 1]) << 8) + str[_end - 2];
    if (ending_cp >= 0xD800 and ending_cp <= 0xDBFF) _end -= 2;
    return allocator.dupe(u8, str[start.._end]);
}

pub fn mb_cut_utf16(allocator: mbfl.Allocator, str: []const u8, from_arg: usize, len: usize) mbfl.Error![]u8 {
    var from = from_arg;
    if (len < 2 or str.len < 2) return allocator.alloc(u8, 0);
    const cp = (@as(u32, str[0]) << 8) + str[1];
    if (cp == 0xFFFE) {
        // little-endian bom
        if (from < 2) from = 2;
        return mb_cut_utf16le(allocator, str, from, len);
    } else {
        if (cp == 0xFEFF and from < 2) from = 2;
        return mb_cut_utf16be(allocator, str, from, len);
    }
}
