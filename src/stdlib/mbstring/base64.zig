// port of libmbfl's mbfilter_base64.c (BASE64): the new-style converters only.
// the "code points" on the wchar side are raw bytes 0x00-0xFF
const mbfl = @import("mbfl.zig");
const tables = @import("tables/mbfilter_base64_c.zig");

const mbfl_base64_table = tables.mbfl_base64_table;

pub const mbfl_encoding_base64 = mbfl.Encoding{
    .no_encoding = .base64,
    .name = "BASE64",
    .mime_name = "BASE64",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_base64_to_wchar,
    .from_wchar = &mb_wchar_to_base64,
    .check = null,
    .cut = null,
};

// php takes a (signed) char here, so bytes >= 0x80 also land on -1
fn decode_base64(c: u8) i32 {
    if (c >= 'A' and c <= 'Z') {
        return @as(i32, c) - 'A';
    } else if (c >= 'a' and c <= 'z') {
        return @as(i32, c) - 'a' + 26;
    } else if (c >= '0' and c <= '9') {
        return @as(i32, c) - '0' + 52;
    } else if (c == '+') {
        return 62;
    } else if (c == '/') {
        return 63;
    }
    return -1;
}

fn mb_base64_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const s = in.*;
    const e = s.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len;

    var bits: u32 = state.* & 0xFF;
    var cache: u32 = state.* >> 8;

    while (p < e and (limit - out) >= 3) {
        const c = s[p];
        p += 1;

        if (c == '\r' or c == '\n' or c == ' ' or c == '\t' or c == '=') continue;

        const value = decode_base64(c);

        if (value == -1) {
            buf[out] = mbfl.BAD_INPUT;
            out += 1;
        } else {
            bits += 6;
            cache = (cache << 6) | @as(u32, @intCast(value & 0x3F));
            if (bits == 24) {
                buf[out] = (cache >> 16) & 0xFF;
                buf[out + 1] = (cache >> 8) & 0xFF;
                buf[out + 2] = cache & 0xFF;
                out += 3;
                bits = 0;
                cache = 0;
            }
        }
    }

    if (p == e) {
        if (bits != 0) {
            // at least 3 slots are still free in `buf` here
            if (bits == 18) {
                buf[out] = (cache >> 10) & 0xFF;
                buf[out + 1] = (cache >> 2) & 0xFF;
                out += 2;
            } else if (bits == 12) {
                buf[out] = (cache >> 4) & 0xFF;
                out += 1;
            }
        }
        // php leaves *state untouched once all input is consumed
    } else {
        state.* = (cache << 8) | (bits & 0xFF);
    }

    in.* = s[p..];
    return out;
}

fn mb_wchar_to_base64(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var bits: u32 = (buf.state & 0x3) * 8;
    var chars_output: u32 = ((buf.state >> 2) & 0x3F) * 4;
    var cache: u32 = buf.state >> 8;

    for (in) |w| {
        cache = (cache << 8) | (w & 0xFF);
        bits += 8;
        if (bits == 24) {
            if (chars_output > 72) {
                try buf.add2('\r', '\n');
                chars_output = 0;
            }
            try buf.add4(
                mbfl_base64_table[(cache >> 18) & 0x3F],
                mbfl_base64_table[(cache >> 12) & 0x3F],
                mbfl_base64_table[(cache >> 6) & 0x3F],
                mbfl_base64_table[cache & 0x3F],
            );
            chars_output += 4;
            bits = 0;
            cache = 0;
        }
    }

    if (end and bits != 0) {
        if (chars_output > 72) {
            try buf.add2('\r', '\n');
            chars_output = 0;
        }
        if (bits == 8) {
            try buf.add4(mbfl_base64_table[(cache >> 2) & 0x3F], mbfl_base64_table[(cache & 0x3) << 4], '=', '=');
        } else {
            try buf.add4(mbfl_base64_table[(cache >> 10) & 0x3F], mbfl_base64_table[(cache >> 4) & 0x3F], mbfl_base64_table[(cache & 0xF) << 2], '=');
        }
    } else {
        buf.state = (cache << 8) | (((chars_output / 4) & 0x3F) << 2) | ((bits / 8) & 0x3);
    }
}
