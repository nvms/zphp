// port of libmbfl's mbfilter_uuencode.c (UUENCODE): the new-style converters
// only. the "code points" on the wchar side are raw bytes 0x00-0xFF
const std = @import("std");
const mbfl = @import("mbfl.zig");

pub const mbfl_encoding_uuencode = mbfl.Encoding{
    .no_encoding = .uuencode,
    .name = "UUENCODE",
    .mime_name = "x-uuencode",
    .aliases = &.{},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_SBCS,
    .to_wchar = &mb_uuencode_to_wchar,
    .from_wchar = &mb_wchar_to_uuencode,
    .check = null,
    .cut = null,
};

inline fn UUDEC(c: u8) u32 {
    return (c -% ' ') & 0o77;
}

const uuenc_begin_text = "begin ";

const uudec_state_ground: u32 = 0;
const uudec_state_inbegin: u32 = 1;
const uudec_state_until_newline: u32 = 2;
const uudec_state_size: u32 = 3;
const uudec_state_a: u32 = 4;
const uudec_state_b: u32 = 5;
const uudec_state_c: u32 = 6;
const uudec_state_d: u32 = 7;
const uudec_state_skip_newline: u32 = 8;

fn mb_uuencode_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const s = in.*;
    const e = s.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len;

    var _state: u32 = state.* & 0xFF;
    var size: u32 = state.* >> 8;

    while (p < e and (limit - out) >= 3) {
        const c = s[p];
        p += 1;

        switch (_state) {
            uudec_state_ground => {
                if (c == 'b') {
                    if ((e - p) >= 5 and std.mem.eql(u8, s[p .. p + 5], uuenc_begin_text[1..6])) {
                        p += 5;
                        // consume everything up to the newline
                        while (p < e) {
                            const ch = s[p];
                            p += 1;
                            if (ch == '\n') break;
                        }
                        _state = uudec_state_size;
                    }
                    // otherwise this wasn't "begin "
                }
            },
            uudec_state_size => {
                size = UUDEC(c);
                _state = uudec_state_a;
            },
            uudec_state_a => {
                if ((e - p) < 4) {
                    p = e;
                    continue;
                }

                const a = UUDEC(c);
                const b = UUDEC(s[p]);
                const cc = UUDEC(s[p + 1]);
                const d = UUDEC(s[p + 2]);
                p += 3;

                if (size > 0) {
                    buf[out] = ((a << 2) | (b >> 4)) & 0xFF;
                    out += 1;
                    size -= 1;
                }
                if (size > 0) {
                    buf[out] = ((b << 4) | (cc >> 2)) & 0xFF;
                    out += 1;
                    size -= 1;
                }
                if (size > 0) {
                    buf[out] = ((cc << 6) | d) & 0xFF;
                    out += 1;
                    size -= 1;
                }

                _state = if (size != 0) uudec_state_a else uudec_state_skip_newline;
            },
            uudec_state_skip_newline => {
                _state = uudec_state_size;
            },
            else => {},
        }
    }

    state.* = (size << 8) | _state;
    in.* = s[p..];
    return out;
}

fn uuencode_six_bits(bits: u32) u8 {
    if (bits == 0) {
        return '`';
    } else {
        return @truncate(bits +% 32);
    }
}

fn mb_wchar_to_uuencode(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var len: usize = in.len;
    var i: usize = 0;

    var bytes_encoded: u32 = (buf.state >> 1) & 0x7F;
    // uuencode works on groups of 3 input bytes, but a buffer needn't be a
    // multiple of 3, so bits may be left over from the previous call
    var n_cached_bits: u32 = (buf.state >> 8) & 0xFF;
    var cached_bits: u32 = buf.state >> 16;

    // set when the cached bits are flushed: php jumps straight into the loop
    // body at `possible_line_break`
    var goto_line_break = false;

    if (buf.state == 0) {
        try buf.appends("begin 0644 filename\n");
        try buf.add(@as(usize, @min(len, 45)) + 32);
        buf.state |= 1;
    } else if (len == 0 and end and bytes_encoded == 0 and n_cached_bits == 0) {
        // a final call with empty input would leave an unwanted trailing len byte
        buf.reset(buf.len() - 1);
        return;
    } else {
        // each line starts with a byte giving how many bytes it encodes; a line
        // cut off by the previous call needs its len byte fixed up
        var len_byte: usize = buf.len() - (bytes_encoded * 4 / 3) - 1;
        if (n_cached_bits != 0) {
            len_byte -= @as(usize, if (n_cached_bits == 2) 1 else 2);
        }
        const extra: usize = if (n_cached_bits != 0) @as(usize, if (n_cached_bits == 2) 1 else 2) else 0;
        buf.bytes.items[len_byte] = @intCast(@as(usize, @min(bytes_encoded + len + extra, 45)) + 32);

        if (n_cached_bits != 0) {
            // flush bits left over from the previous call
            if (n_cached_bits == 2) {
                const w = cached_bits;
                var w2: u32 = 0;
                var w3: u32 = 0;
                if (len != 0) {
                    w2 = in[i];
                    i += 1;
                    len -= 1;
                }
                if (len != 0) {
                    w3 = in[i];
                    i += 1;
                    len -= 1;
                }
                try buf.add3(uuencode_six_bits((w << 4) +% ((w2 >> 4) & 0xF)), uuencode_six_bits(((w2 & 0xF) << 2) + ((w3 >> 6) & 0x3)), uuencode_six_bits(w3 & 0x3F));
            } else {
                const w2 = cached_bits;
                var w3: u32 = 0;
                if (len != 0) {
                    w3 = in[i];
                    i += 1;
                    len -= 1;
                }
                try buf.add2(uuencode_six_bits((w2 << 2) +% ((w3 >> 6) & 0x3)), uuencode_six_bits(w3 & 0x3F));
            }
            n_cached_bits = 0;
            cached_bits = 0;
            goto_line_break = true;
        }
    }

    while (true) {
        if (!goto_line_break) {
            if (len == 0) break;
            len -= 1;

            const w = in[i];
            i += 1;
            var w2: u32 = 0;
            var w3: u32 = 0;

            if (len == 0) {
                if (!end) {
                    try buf.add(uuencode_six_bits((w >> 2) & 0x3F));
                    // cache the 2 remaining bits of `w`
                    cached_bits = w & 0x3;
                    n_cached_bits = 2;
                    break;
                }
            } else {
                w2 = in[i];
                i += 1;
                len -= 1;
            }

            if (len == 0) {
                if (!end) {
                    try buf.add2(uuencode_six_bits((w >> 2) & 0x3F), uuencode_six_bits(((w & 0x3) << 4) + ((w2 >> 4) & 0xF)));
                    // cache the 4 remaining bits of `w2`
                    cached_bits = w2 & 0xF;
                    n_cached_bits = 4;
                    break;
                }
            } else {
                w3 = in[i];
                i += 1;
                len -= 1;
            }

            try buf.add4(uuencode_six_bits((w >> 2) & 0x3F), uuencode_six_bits(((w & 0x3) << 4) + ((w2 >> 4) & 0xF)), uuencode_six_bits(((w2 & 0xF) << 2) + ((w3 >> 6) & 0x3)), uuencode_six_bits(w3 & 0x3F));
        }
        goto_line_break = false;

        // possible_line_break
        bytes_encoded += 3;

        if (bytes_encoded >= 45) {
            try buf.add('\n');
            if (len != 0 or !end) {
                try buf.add(@as(usize, @min(len, 45)) + 32);
            }
            bytes_encoded = 0;
        }
    }

    if (bytes_encoded != 0 and end) {
        try buf.add('\n');
    }

    buf.state = ((cached_bits & 0xFF) << 16) | ((n_cached_bits & 0xFF) << 8) | ((bytes_encoded & 0x7F) << 1) | (buf.state & 1);
}
