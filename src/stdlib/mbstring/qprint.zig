// port of libmbfl's mbfilter_qprint.c (Quoted-Printable): the new-style
// converters only. the "code points" on the wchar side are raw bytes 0x00-0xFF
const mbfl = @import("mbfl.zig");
const tables = @import("tables/mbfilter_qprint_c.zig");

const hex2code_map = tables.hex2code_map;

pub const mbfl_encoding_qprint = mbfl.Encoding{
    .no_encoding = .qprint,
    .name = "Quoted-Printable",
    .mime_name = "Quoted-Printable",
    .aliases = &.{"qprint"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_qprint_to_wchar,
    .from_wchar = &mb_wchar_to_qprint,
    .check = null,
    .cut = null,
};

fn mb_qprint_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    const e = s.len;
    var p: usize = 0;
    var out: usize = 0;
    // one step writes up to 3 values
    const limit = buf.len - 2;

    while (p < e and out < limit) {
        const c = s[p];
        p += 1;

        if (c == '=' and p < e) {
            const c2 = s[p];
            p += 1;

            if (hex2code_map[c2] >= 0 and p < e) {
                const c3 = s[p];
                p += 1;

                if (hex2code_map[c3] >= 0) {
                    buf[out] = @intCast(hex2code_map[c2] << 4 | hex2code_map[c3]);
                    out += 1;
                } else {
                    buf[out] = '=';
                    buf[out + 1] = c2;
                    buf[out + 2] = c3;
                    out += 3;
                }
            } else if (c2 == '\r' and p < e) {
                const c3 = s[p];
                p += 1;

                if (c3 != '\n') {
                    buf[out] = c3;
                    out += 1;
                }
            } else if (c2 != '\n') {
                buf[out] = '=';
                buf[out + 1] = c2;
                out += 2;
            }
        } else {
            buf[out] = c;
            out += 1;
        }
    }

    in.* = s[p..];
    return out;
}

fn qprint_enc_nibble(nibble: u8) u8 {
    if (nibble < 10) {
        return nibble + '0';
    } else {
        return nibble - 10 + 'A';
    }
}

fn mb_wchar_to_qprint(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    var chars_output: u32 = buf.state;

    // the input "code points" are really raw bytes 0x00-0xFF
    for (in) |w| {
        if (w == 0) {
            try buf.add(0);
            chars_output = 0;
            continue;
        } else if (w == '\n') {
            try buf.add2('\r', '\n');
            chars_output = 0;
            continue;
        } else if (w == '\r') {
            // no output
            continue;
        }

        // qprint allows 76 characters per line, but mbstring stops a bit short
        if (chars_output >= 72) {
            try buf.add3('=', '\r', '\n');
            chars_output = 0;
        }

        if (w >= 0x80 or w == '=') {
            // not ascii
            try buf.add3('=', qprint_enc_nibble(@intCast((w >> 4) & 0xF)), qprint_enc_nibble(@intCast(w & 0xF)));
            chars_output +%= 3;
        } else {
            // plain ascii
            try buf.add(w);
            chars_output +%= 1;
        }
    }

    buf.state = chars_output;
}
