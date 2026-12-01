// port of libmbfl's mbfilter_utf7.c (UTF-7, rfc 2152): the new-style
// converters only, plus utf7_helper.h
const mbfl = @import("mbfl.zig");
const tables = @import("tables/mbfilter_utf7_c.zig");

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

pub const mbfl_encoding_utf7 = mbfl.Encoding{
    .no_encoding = .utf7,
    .name = "UTF-7",
    .mime_name = "UTF-7",
    .aliases = &.{"utf7"},
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_utf7_to_wchar,
    .from_wchar = &mb_wchar_to_utf7,
    .check = &mb_check_utf7,
    .cut = null,
};

inline fn is_base64_end(c: u8) bool {
    return c >= DASH;
}

// characters that may be either base64-encoded or directly encoded
fn is_optional_direct(c: u8) bool {
    return c == '!' or c == '"' or c == '#' or c == '$' or c == '%' or c == '&' or c == '*' or c == ';' or c == '<' or
        c == '=' or c == '>' or c == '@' or c == '[' or c == ']' or c == '^' or c == '_' or c == '`' or c == '{' or
        c == '|' or c == '}';
}

fn can_end_base64(c: u32) bool {
    return c == ' ' or c == '\t' or c == '\r' or c == '\n' or c == '\'' or c == '(' or c == ')' or c == ',' or c == '.' or c == ':' or c == '?';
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
    } else if (c == '/') {
        return 63;
    } else if (c == '-') {
        return DASH;
    } else if (can_end_base64(c) or is_optional_direct(c) or c == 0) {
        return DIRECT;
    } else if (c <= 0x7F) {
        return ASCII;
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
        } else {
            out[oi.*] = cp;
            oi.* += 1;
        }
        return;
    }
}

fn handle_base64_end(n: u8, p: *usize, out: []u32, oi: *usize, base64: *bool, abrupt: bool, surrogate1: *u16) void {
    if (abrupt or surrogate1.* != 0) {
        out[oi.*] = mbfl.BAD_INPUT;
        oi.* += 1;
        surrogate1.* = 0;
    }

    if (n == ILLEGAL) {
        out[oi.*] = mbfl.BAD_INPUT;
        oi.* += 1;
    } else if (n == DIRECT or n == ASCII) {
        p.* -= 1; // unconsume byte
    }

    base64.* = false;
}

// one pass of the main loop can emit 5 code points, so `buf` must hold at least 5
fn mb_utf7_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    const s = in.*;
    const e = s.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len;

    var base64 = (state.* & 1) != 0;
    var surrogate1: u16 = @truncate(state.* >> 1); // first half of a surrogate pair still needing its 2nd half

    while (p < e and out < limit) {
        if (base64) {
            if ((limit - out) < 5) break;

            const n1 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n1)) {
                handle_base64_end(n1, &p, buf, &out, &base64, false, &surrogate1);
                continue;
            } else if (p == e) {
                handle_base64_end(n1, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n2 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n2) or p == e) {
                handle_base64_end(n2, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n3 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n3)) {
                handle_base64_end(n3, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            handle_utf16_cp(@truncate((@as(u32, n1) << 10) | (@as(u32, n2) << 4) | ((n3 & 0x3C) >> 2)), buf, &out, &surrogate1);
            if (p == e) {
                // trailing padding bits must be zero, and a surrogate pair can't be left open
                if ((n3 & 0x3) != 0 or surrogate1 != 0) {
                    buf[out] = mbfl.BAD_INPUT;
                    out += 1;
                    surrogate1 = 0;
                }
                break;
            }

            const n4 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n4)) {
                handle_base64_end(n4, &p, buf, &out, &base64, (n3 & 0x3) != 0, &surrogate1);
                continue;
            } else if (p == e) {
                handle_base64_end(n4, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n5 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n5) or p == e) {
                handle_base64_end(n5, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n6 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n6)) {
                handle_base64_end(n6, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            handle_utf16_cp(@truncate((@as(u32, n3) << 14) | (@as(u32, n4) << 8) | (@as(u32, n5) << 2) | ((n6 & 0x30) >> 4)), buf, &out, &surrogate1);
            if (p == e) {
                if ((n6 & 0xF) != 0 or surrogate1 != 0) {
                    buf[out] = mbfl.BAD_INPUT;
                    out += 1;
                    surrogate1 = 0;
                }
                break;
            }

            const n7 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n7)) {
                handle_base64_end(n7, &p, buf, &out, &base64, (n6 & 0xF) != 0, &surrogate1);
                continue;
            } else if (p == e) {
                handle_base64_end(n7, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            const n8 = decode_base64(s[p]);
            p += 1;
            if (is_base64_end(n8)) {
                handle_base64_end(n8, &p, buf, &out, &base64, true, &surrogate1);
                continue;
            }
            handle_utf16_cp(@truncate((@as(u32, n6) << 12) | (@as(u32, n7) << 6) | n8), buf, &out, &surrogate1);
        } else {
            // ascii text section
            const c = s[p];
            p += 1;

            if (c == '+') {
                if (p < e) {
                    if (s[p] == '-') {
                        buf[out] = '+';
                        out += 1;
                        p += 1;
                    } else {
                        base64 = true;
                    }
                }
                // a '+' at the very end of the input is ignored
            } else if (c <= 0x7F) {
                buf[out] = c;
                out += 1;
            } else {
                buf[out] = mbfl.BAD_INPUT;
                out += 1;
            }
        }
    }

    if (p == e and surrogate1 != 0) {
        buf[out] = mbfl.BAD_INPUT;
        out += 1;
    }

    state.* = (@as(u32, surrogate1) << 1) | @intFromBool(base64);
    in.* = s[p..];
    return out;
}

fn should_direct_encode(c: u32) bool {
    return (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == 0 or c == '/' or c == '-' or can_end_base64(c);
}

fn mb_wchar_to_utf7(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    var base64: bool = undefined;
    var nbits: u8 = undefined; // number of cached bits; 0, 2 or 4
    var cache: u8 = undefined;
    // RESTORE_CONVERSION_STATE
    base64 = (buf.state & 1) != 0;
    nbits = @truncate((buf.state >> 1) & 0x7);
    cache = @truncate(buf.state >> 4);

    var i: usize = 0;
    while (i < in.len) {
        var w = in[i];
        i += 1;
        if (base64) {
            if (should_direct_encode(w)) {
                // end of base64 section: drain cached bits and close it
                base64 = false;
                i -= 1; // unconsume; the ascii branch below handles it
                if (nbits != 0) {
                    try buf.add(mbfl_base64_table[(@as(u32, cache) << @intCast(6 - nbits)) & 0x3F]);
                }
                nbits = 0;
                cache = 0;
                if (!can_end_base64(w)) {
                    try buf.add('-');
                }
            } else if (w >= mbfl.WCSPLANE_UTF32MAX) {
                // recursive call to add an error marker
                buf.state = (@as(u32, cache) << 4) | (@as(u32, nbits) << 1) | @intFromBool(base64);
                try buf.illegal(w, &mb_wchar_to_utf7);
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
            if (should_direct_encode(w)) {
                try buf.add(w);
            } else if (w >= mbfl.WCSPLANE_UTF32MAX) {
                buf.state = 0;
                try buf.illegal(w, &mb_wchar_to_utf7);
                base64 = (buf.state & 1) != 0;
                nbits = @truncate((buf.state >> 1) & 0x7);
                cache = @truncate(buf.state >> 4);
            } else {
                try buf.add('+');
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
    } else {
        // 2nd half of a surrogate pair came unexpectedly
        return !(cp >= 0xDC00 and cp <= 0xDFFF);
    }
}

fn can_encode_directly(c: u8) bool {
    return should_direct_encode(c) or is_optional_direct(c) or c == 0;
}

fn mb_check_utf7(in: []const u8) bool {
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
            if (p == e) {
                // trailing padding bits must be zero, and a surrogate pair can't be left open
                return !((n3 & 0x3) != 0 or is_surrogate);
            }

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
            if (p == e) {
                return !((n6 & 0xF) != 0 or is_surrogate);
            }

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

            if (c == '+') {
                if (p == e) {
                    base64 = true;
                    return !is_surrogate;
                }
                const n = decode_base64(in[p]);
                if (n == DASH) {
                    p += 1;
                } else if (n > DASH) {
                    // '+' followed by something that is neither base64 nor '-'
                    return false;
                } else {
                    base64 = true;
                }
            } else if (can_encode_directly(c)) {
                continue;
            } else {
                return false;
            }
        }
    }
    return !is_surrogate;
}
