// ports of libmbfl's mbfilter_7bit.c, mbfilter_8bit.c, mbfilter_pass.c and
// mbfilter_wchar.c
const mbfl = @import("mbfl.zig");

pub const mbfl_encoding_7bit = mbfl.Encoding{
    .no_encoding = .@"7bit",
    .name = "7bit",
    .mime_name = "7bit",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_SBCS,
    .to_wchar = &mb_7bit_to_wchar,
    .from_wchar = &mb_wchar_to_7bit,
    .check = null,
    .cut = null,
};

fn mb_7bit_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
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

fn mb_wchar_to_7bit(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w <= 0x7F) {
            try buf.add(w);
        } else {
            try buf.illegal(w, &mb_wchar_to_7bit);
        }
    }
}

pub const mbfl_encoding_8bit = mbfl.Encoding{
    .no_encoding = .@"8bit",
    .name = "8bit",
    .mime_name = "8bit",
    .aliases = &.{"binary"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_SBCS,
    .to_wchar = &mb_8bit_to_wchar,
    .from_wchar = &mb_wchar_to_8bit,
    .check = null,
    .cut = null,
};

fn mb_8bit_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const p_in = in.*;
    var p: usize = 0;
    var out_i: usize = 0;
    while (p < p_in.len and out_i < buf.len) {
        const c: u32 = p_in[p];
        p += 1;
        buf[out_i] = c;
        out_i += 1;
    }
    in.* = p_in[p..];
    return out_i;
}

fn mb_wchar_to_8bit(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    for (in) |w| {
        if (w <= 0xFF) {
            try buf.add(w);
        } else {
            try buf.illegal(w, &mb_wchar_to_8bit);
        }
    }
}

// pass and wchar have no new-style converters of their own
pub const mbfl_encoding_pass = mbfl.Encoding{
    .no_encoding = .pass,
    .name = "pass",
    .mime_name = null,
    .aliases = &.{"none"},
    .mblen_table = null,
    .flag = 0,
    .to_wchar = null,
    .from_wchar = null,
    .check = null,
    .cut = null,
};

pub const mbfl_encoding_wchar = mbfl.Encoding{
    .no_encoding = .wchar,
    .name = "wchar",
    .mime_name = null,
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_WCS4,
    .to_wchar = null,
    .from_wchar = null,
    .check = null,
    .cut = null,
};
