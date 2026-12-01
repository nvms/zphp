// port of libmbfl's mbfilter_utf7imap.c (modified UTF-7 for imap mailbox
// names, rfc 3501 5.1.3): the new-style converters only, plus utf7_helper.h
const mbfl = @import("mbfl.zig");
const tables = @import("tables/mbfilter_utf7imap_c.zig");

// the from_wchar side uses the file-local table defined after it ('+', ',')
const mbfl_base64_table = tables.mbfl_base64_table;

// utf7_helper.h: ways a base64-encoded section can end
const DASH: u8 = 0xFC;
const DIRECT: u8 = 0xFD;
const ASCII: u8 = 0xFE;
const ILLEGAL: u8 = 0xFF;

fn is_base64_end_valid(n: u8, gap: bool, is_surrogate: bool) bool {
    return !(gap or is_surrogate or n == ASCII or n == ILLEGAL);
}

fn has_surrogate(cp: u16, is_surrogate: bool) bool {
    return !is_surrogate and cp >= 0xD800 and cp <= 0xDBFF;
}

pub const mbfl_encoding_utf7imap = mbfl.Encoding{
    .no_encoding = .utf7imap,
    .name = "UTF7-IMAP",
    .mime_name = null,
    .aliases = &.{"mUTF-7"},
    .mblen_table = null,
    .flag = 0,
    .to_wchar = &mb_utf7imap_to_wchar,
    .from_wchar = &mb_wchar_to_utf7imap,
    .check = &mb_check_utf7imap,
    .cut = null,
};

inline fn is_base64_end(c: u8) bool {
    return c >= DASH;
}

fn decode_base64(c: u8) u8 {
    if (c >= 'A' and c <= 'Z') {
        return c - 65;
    } else if (c >= 'a' and c <= 'z') {
        return c - 71;
    } else if (c >= '0' and c <= '9') {
        return c + 4;
    } else if (c == '+') {
        return 62;
    } else if (c == ',') {
        return 63;
    } else if (c == '-') {
        return DASH;
    }
    return ILLEGAL;
}

fn handle_utf16_cp(cp: u16, out: []u32, oi: *usize, surrogate1: *u16) void {
    while (true) {
        if (surrogate1.* != 0) {
            if (cp >= 0xDC00 and cp <= 0xDFFF) {
                out[oi.*] = (@as(u32, surrogate1.* & 0x3FF) << 10) + (cp & 0x3FF) + 0x10000;
                oi.* += 1;
                surrogate1.* = 0;
            } else {
                out[oi.*] = mbfl.BAD_INPUT;
                oi.* += 1;
                surrogate1.* = 0;
                continue;
            }
        } else if (cp >= 0xD800 and cp <= 0xDBFF) {
            surrogate1.* = cp;
        } else if (cp >= 0xDC00 and cp <= 0xDFFF) {
            // 2nd half of a surrogate pair came unexpectedly
            out[oi.*] = mbfl.BAD_INPUT;
            oi.* += 1;
        } else if (cp >= 0x20 and cp <= 0x7E and cp != '&') {
            // printable ascii must not be base64-encoded
            out[oi.*] = mbfl.BAD_INPUT;
            oi.* += 1;
        } else {
            out[oi.*] = cp;
            oi.* += 1;
        }
        return;
    }
}

fn handle_base64_end(n: u8, out: []u32, oi: *usize, base64: *bool, abrupt: bool, surrogate1: *u16) void {
    if (abrupt or n == ILLEGAL or surrogate1.* != 0) {
        out[oi.*] = mbfl.BAD_INPUT;
        oi.* += 1;
        surrogate1.* = 0;
    }

    base64.* = false;
}

// one pass of the main loop can emit several code points, so `buf` must hold at least 5
fn mb_utf7imap_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const s = in.*;
    const e = s.len;
    var p: usize = 0;
    var out: usize = 0;
    // one slot stays free for the error marker if the string ends in base64 mode
    const limit = buf.len - 1;

    var base64 = (state.* & 1) != 0;
    var surrogate1: u16 = @truncate(state.* >> 1); // first half of a surrogate pair

    while (p < e and out < limit) {
        if (base64) {
            if ((limit - out) < 4) break;

            const n1 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n1)) {
                handle_base64_end(n1, buf, &out, &base64, false, &surrogate1);
                continue;
            } else if (p == e) {
                handle_base64_end(n1, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n2 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n2) or p == e) {
                handle_base64_end(n2, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n3 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n3)) {
                handle_base64_end(n3, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            handle_utf16_cp(@truncate((@as(u32, n1) << 10) | (@as(u32, n2) << 4) | ((n3 & 0x3C) >> 2)), buf, &out, &surrogate1);
            if (p == e) {
                // trailing padding bits must be zero, and a surrogate pair can't be left open
                if ((n3 & 0x3) != 0 or surrogate1 != 0) {
                    buf[out] = mbfl.BAD_INPUT;
                    out += 1;
                }
                break;
            }

            const n4 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n4)) {
                handle_base64_end(n4, buf, &out, &base64, (n3 & 0x3) != 0, &surrogate1);
                continue;
            } else if (p == e) {
                handle_base64_end(n4, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n5 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n5) or p == e) {
                handle_base64_end(n5, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n6 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n6)) {
                handle_base64_end(n6, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            handle_utf16_cp(@truncate((@as(u32, n3) << 14) | (@as(u32, n4) << 8) | (@as(u32, n5) << 2) | ((n6 & 0x30) >> 4)), buf, &out, &surrogate1);
            if (p == e) {
                if ((n6 & 0xF) != 0 or surrogate1 != 0) {
                    buf[out] = mbfl.BAD_INPUT;
                    out += 1;
                }
                break;
            }

            const n7 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n7)) {
                handle_base64_end(n7, buf, &out, &base64, (n6 & 0xF) != 0, &surrogate1);
                continue;
            } else if (p == e) {
                handle_base64_end(n7, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n8 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n8)) {
                handle_base64_end(n8, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            handle_utf16_cp(@truncate((@as(u32, n6) << 12) | (@as(u32, n7) << 6) | n8), buf, &out, &surrogate1);
        } else {
            const c = s[p];
            p += 1;

            if (c == '&') {
                if (p < e and s[p] == '-') {
                    buf[out] = '&';
                    out += 1;
                    p += 1;
                } else {
                    base64 = true;
                }
            } else if (c >= 0x20 and c <= 0x7E) {
                buf[out] = c;
                out += 1;
            } else {
                buf[out] = mbfl.BAD_INPUT;
                out += 1;
            }
        }
    }

    if (p == e and base64) {
        // utf7-imap strings can't end in base64 mode; the slot reserved above holds this
        buf[out] = mbfl.BAD_INPUT;
        out += 1;
    }

    state.* = (@as(u32, surrogate1) << 1) | @intFromBool(base64);
    in.* = s[p..];
    return out;
}

fn mb_wchar_to_utf7imap(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    // RESTORE_CONVERSION_STATE
    var base64 = (buf.state & 1) != 0;
    var nbits: u8 = @truncate((buf.state >> 1) & 0x7); // number of cached bits; 0, 2 or 4
    var cache: u8 = @truncate(buf.state >> 4);

    var i: usize = 0;
    while (i < in.len) {
        var w = in[i];
        i += 1;
        if (base64) {
            if (w >= 0x20 and w <= 0x7E) {
                // end of base64 section: drain cached bits and close it
                base64 = false;
                i -= 1; // unconsume; the ascii branch below handles it
                if (nbits != 0) {
                    try buf.add(mbfl_base64_table[(@as(u32, cache) << @intCast(6 - nbits)) & 0x3F]);
                }
                nbits = 0;
                cache = 0;
                try buf.add('-');
            } else if (w >= mbfl.WCSPLANE_UTF32MAX) {
                // recursive call to add an error marker
                buf.state = (@as(u32, cache) << 4) | (@as(u32, nbits) << 1) | @intFromBool(base64);
                try buf.illegal(w, &mb_wchar_to_utf7imap);
                base64 = (buf.state & 1) != 0;
                nbits = @truncate((buf.state >> 1) & 0x7);
                cache = @truncate(buf.state >> 4);
            } else {
                // encode the code point, preceded by any cached bits, as base64
                var bits: u64 = undefined;
                if (w >= mbfl.WCSPLANE_SUPMIN) {
                    // needs a surrogate pair
                    w -= 0x10000;
                    bits = (@as(u64, cache) << 32) | 0xD800DC00 | (@as(u64, w & 0xFFC00) << 6) | (w & 0x3FF);
                    nbits += 32;
                } else {
                    bits = (@as(u64, cache) << 16) | w;
                    nbits += 16;
                }

                while (nbits >= 6) {
                    try buf.add(mbfl_base64_table[@intCast((bits >> @intCast(nbits - 6)) & 0x3F)]);
                    nbits -= 6;
                }
                cache = @truncate(bits);
            }
        } else {
            // ascii section
            if (w == '&') {
                try buf.add2('&', '-');
            } else if (w >= 0x20 and w <= 0x7E) {
                try buf.add(w);
            } else if (w >= mbfl.WCSPLANE_UTF32MAX) {
                buf.state = 0;
                try buf.illegal(w, &mb_wchar_to_utf7imap);
                base64 = (buf.state & 1) != 0;
                nbits = @truncate((buf.state >> 1) & 0x7);
                cache = @truncate(buf.state >> 4);
            } else {
                try buf.add('&');
                base64 = true;
                i -= 1; // unconsume; the base64 branch above handles it
            }
        }
    }

    if (end) {
        if (nbits != 0) {
            try buf.add(mbfl_base64_table[(@as(u32, cache) << @intCast(6 - nbits)) & 0x3F]);
        }
        if (base64) {
            try buf.add('-');
        }
    } else {
        buf.state = (@as(u32, cache) << 4) | (@as(u32, nbits) << 1) | @intFromBool(base64);
    }
}

fn is_utf16_cp_valid(cp: u16, is_surrogate: bool) bool {
    if (is_surrogate) {
        return cp >= 0xDC00 and cp <= 0xDFFF;
    } else if (cp >= 0xDC00 and cp <= 0xDFFF) {
        // 2nd half of a surrogate pair came unexpectedly
        return false;
    } else if (cp >= 0x20 and cp <= 0x7E and cp != '&') {
        return false;
    }
    return true;
}

fn mb_check_utf7imap(in: []const u8) bool {
    const e = in.len;
    var p: usize = 0;
    var base64 = false;
    var is_surrogate = false;

    while (p < e) {
        if (base64) {
            const n1 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n1)) {
                if (!is_base64_end_valid(n1, false, is_surrogate)) return false;
                base64 = false;
                continue;
            } else if (p == e) {
                return false;
            }
            const n2 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n2) or p == e) return false;
            const n3 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n3)) return false;
            const cp1: u16 = @truncate((@as(u32, n1) << 10) | (@as(u32, n2) << 4) | ((n3 & 0x3C) >> 2));
            if (!is_utf16_cp_valid(cp1, is_surrogate)) return false;
            is_surrogate = has_surrogate(cp1, is_surrogate);
            if (p == e) return false;

            const n4 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n4)) {
                if (!is_base64_end_valid(n4, (n3 & 0x3) != 0, is_surrogate)) return false;
                base64 = false;
                continue;
            } else if (p == e) {
                return false;
            }
            const n5 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n5) or p == e) return false;
            const n6 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n6)) return false;
            const cp2: u16 = @truncate((@as(u32, n3) << 14) | (@as(u32, n4) << 8) | (@as(u32, n5) << 2) | ((n6 & 0x30) >> 4));
            if (!is_utf16_cp_valid(cp2, is_surrogate)) return false;
            is_surrogate = has_surrogate(cp2, is_surrogate);
            if (p == e) return false;

            const n7 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n7)) {
                if (!is_base64_end_valid(n7, (n6 & 0xF) != 0, is_surrogate)) return false;
                base64 = false;
                continue;
            } else if (p == e) {
                return false;
            }
            const n8 = decode_base64(in[p]);
            p += 1;
            if (is_base64_end(n8)) return false;
            const cp3: u16 = @truncate((@as(u32, n6) << 12) | (@as(u32, n7) << 6) | n8);
            if (!is_utf16_cp_valid(cp3, is_surrogate)) return false;
            is_surrogate = has_surrogate(cp3, is_surrogate);
        } else {
            // ascii text section
            const c = in[p];
            p += 1;

            if (c == '&') {
                if (p == e) return false;
                const n = decode_base64(in[p]);
                if (n == DASH) {
                    p += 1;
                } else if (n == ILLEGAL) {
                    return false;
                } else {
                    base64 = true;
                }
            } else if (c >= 0x20 and c <= 0x7E) {
                continue;
            } else {
                return false;
            }
        }
    }
    return !base64;
}
