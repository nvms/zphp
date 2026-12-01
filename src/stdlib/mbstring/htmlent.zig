// port of libmbfl's mbfilter_htmlent.c (HTML-ENTITIES): the new-style
// converters only. the entity names come from html_entities.c
const std = @import("std");
const mbfl = @import("mbfl.zig");
const tables = @import("tables/mbfilter_htmlent_c.zig");
const entities = @import("tables/html_entities_c.zig");

const htmlentitifieds = tables.htmlentitifieds;
const mbfl_html_entity_list = entities.mbfl_html_entity_list;

pub const mbfl_encoding_html_ent = mbfl.Encoding{
    .no_encoding = .html_ent,
    .name = "HTML-ENTITIES",
    .mime_name = "HTML-ENTITIES",
    .aliases = &.{ "HTML", "html" },
    .mblen_table = null,
    .flag = mbfl.ENCTYPE_GL_UNSAFE,
    .to_wchar = &mb_htmlent_to_wchar,
    .from_wchar = &mb_wchar_to_htmlent,
    .check = null,
    .cut = null,
};

fn is_html_entity_char(c: u8) bool {
    return (c >= '0' and c <= '9') or (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or c == '#';
}

fn mb_htmlent_to_wchar(in: *[]const u8, buf: []u32, state: *u32) usize {
    _ = state;
    const s = in.*;
    const e = s.len;
    var p: usize = 0;
    var out: usize = 0;
    const limit = buf.len;

    while (p < e and out < limit) {
        const c = s[p];
        p += 1;

        if (c == '&') {
            // find the ; terminating the entity
            var terminator = p;
            while (terminator < e and is_html_entity_char(s[terminator])) terminator += 1;
            bad_entity: {
                if (terminator < e and s[terminator] == ';') {
                    if (s[p] == '#' and (e - p) >= 2) {
                        // numeric entity; php's unsigned int wraps on overflow
                        var value: u32 = 0;
                        var digits = p + 1;
                        if (s[digits] == 'x' or s[digits] == 'X') {
                            // hexadecimal
                            digits += 1;
                            if (digits == terminator) break :bad_entity;
                            while (digits < terminator) {
                                const digit = s[digits];
                                digits += 1;
                                if (digit >= '0' and digit <= '9') {
                                    value = (value *% 16) +% (digit - '0');
                                } else if (digit >= 'A' and digit <= 'F') {
                                    value = (value *% 16) +% (digit - 'A' + 10);
                                } else if (digit >= 'a' and digit <= 'f') {
                                    value = (value *% 16) +% (digit - 'a' + 10);
                                } else {
                                    break :bad_entity;
                                }
                            }
                        } else {
                            // decimal
                            if (digits == terminator) break :bad_entity;
                            while (digits < terminator) {
                                const digit = s[digits];
                                digits += 1;
                                if (digit >= '0' and digit <= '9') {
                                    value = (value *% 10) +% (digit - '0');
                                } else {
                                    break :bad_entity;
                                }
                            }
                        }
                        if (value > 0x10FFFF) break :bad_entity;
                        buf[out] = value;
                        out += 1;
                        p = terminator + 1;
                        continue;
                    } else if (terminator > p and terminator < e) {
                        // named entity
                        for (mbfl_html_entity_list) |entity| {
                            if (std.mem.eql(u8, s[p..terminator], entity.name)) {
                                buf[out] = @intCast(entity.code);
                                out += 1;
                                p = terminator + 1;
                                break;
                            }
                        } else break :bad_entity;
                        continue;
                    }
                }
            }
            // either there was no ; or the entity name wasn't recognized
            buf[out] = '&';
            out += 1;
            while (p < terminator and out < limit) {
                buf[out] = s[p];
                out += 1;
                p += 1;
            }
            if (terminator < e and s[terminator] == ';' and out < limit) {
                buf[out] = s[p];
                out += 1;
                p += 1;
            }
        } else {
            buf[out] = c;
            out += 1;
        }
    }

    in.* = s[p..];
    return out;
}

fn mb_wchar_to_htmlent(in: []const u32, buf: *mbfl.ConvertBuf, end: bool) mbfl.Error!void {
    _ = end;
    outer: for (in) |w_in| {
        var w = w_in;

        if (w < htmlentitifieds.len and htmlentitifieds[w] != 1) {
            // fast path for most ascii
            try buf.add(w);
        } else {
            try buf.add('&');

            // is there a matching named entity?
            for (mbfl_html_entity_list) |entity| {
                if (w == @as(u32, @bitCast(entity.code))) {
                    try buf.appends(entity.name);
                    try buf.add(';');
                    continue :outer;
                }
            }

            // no named entity; emit a numeric one instead
            try buf.add('#');

            if (w == 0) {
                try buf.add('0');
            } else {
                var digits: [12]u8 = undefined;
                var converted: usize = digits.len;
                while (w != 0) {
                    converted -= 1;
                    digits[converted] = "0123456789"[w % 10];
                    w /= 10;
                }
                try buf.appends(digits[converted..]);
            }

            try buf.add(';');
        }
    }
}
