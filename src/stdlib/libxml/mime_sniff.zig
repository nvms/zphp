// ext/libxml/mime_sniff.c: the charset a Content-Type header names, by the
// whatwg mime sniff algorithm, strict as php's (a malformed header names none)
const std = @import("std");
const Value = @import("../../runtime/value.zig").Value;

fn isNotSlash(ch: u8) bool {
    return ch != '/';
}

fn isNotSemicolon(ch: u8) bool {
    return ch != ';';
}

fn isNotSemicolonOrEquals(ch: u8) bool {
    return ch != ';' and ch != '=';
}

fn isNotQuoteOrBackslash(ch: u8) bool {
    return ch != '"' and ch != '\\';
}

// https://fetch.spec.whatwg.org/#http-tab-or-space
fn isHttpTabOrSpace(ch: u8) bool {
    return ch == 0x09 or ch == 0x20;
}

// https://fetch.spec.whatwg.org/#http-whitespace
fn isHttpWhitespace(ch: u8) bool {
    return ch == 0x0A or ch == 0x0D or isHttpTabOrSpace(ch);
}

// https://mimesniff.spec.whatwg.org/#http-quoted-string-token-code-point
fn isHttpQuotedStringToken(ch: u8) bool {
    return ch == 0x09 or (ch >= 0x20 and ch != 0x7F);
}

// https://mimesniff.spec.whatwg.org/#http-token-code-point
fn isHttpToken(ch: u8) bool {
    return ch == 0x21 or (ch >= 0x23 and ch <= 0x27) or ch == 0x2A or ch == 0x2B or ch == 0x2D or ch == 0x2E or
        ch == 0x5E or ch == 0x5F or ch == 0x60 or ch == 0x7C or ch == 0x7E or std.ascii.isAlphanumeric(ch);
}

// https://infra.spec.whatwg.org/#collect-a-sequence-of-code-points, as its length
fn collect(s: []const u8, pos: usize, comptime condition: fn (u8) bool) usize {
    var p = pos;
    while (p < s.len and condition(s[p])) p += 1;
    return p - pos;
}

fn emptyOrNotSolelyHttpTokens(s: []const u8) bool {
    if (s.len == 0) return true;
    for (s) |ch| if (!isHttpToken(ch)) return true;
    return false;
}

fn solelyHttpQuotedStringTokens(s: []const u8) bool {
    for (s) |ch| if (!isHttpQuotedStringToken(ch)) return false;
    return true;
}

// https://fetch.spec.whatwg.org/#collect-an-http-quoted-string with
// extract-value true; s[pos.*] is the opening quote
fn collectQuoted(buf: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, s: []const u8, pos: *usize) !void {
    var p = pos.* + 1;
    while (true) {
        const length = collect(s, p, isNotQuoteOrBackslash);
        try buf.appendSlice(allocator, s[p .. p + length]);
        p += length;
        if (p >= s.len) break;
        const quote_or_backslash = s[p];
        p += 1;
        if (quote_or_backslash == '\\') {
            if (p >= s.len) {
                try buf.append(allocator, '\\');
                break;
            }
            try buf.append(allocator, s[p]);
            p += 1;
        } else break;
    }
    pos.* = p;
}

// php_libxml_sniff_charset_from_string: the charset parameter's value, owned
// by the caller, or null
pub fn charsetFromString(allocator: std.mem.Allocator, header: []const u8) !?[]u8 {
    var start: usize = 0;
    var end: usize = header.len;
    while (start < end and isHttpWhitespace(header[start])) start += 1;
    while (start < end and isHttpWhitespace(header[end - 1])) end -= 1;
    const s = header[0..end];

    const type_length = collect(s, start, isNotSlash);
    if (emptyOrNotSolelyHttpTokens(s[start .. start + type_length])) return null;
    var pos = start + type_length;
    if (pos >= s.len) return null;
    pos += 1;

    const subtype_length = collect(s, pos, isNotSemicolon);
    if (emptyOrNotSolelyHttpTokens(s[pos .. pos + subtype_length])) return null;
    pos += subtype_length;

    var value: std.ArrayListUnmanaged(u8) = .empty;
    defer value.deinit(allocator);
    while (pos < s.len) {
        pos += 1;
        pos += collect(s, pos, isHttpWhitespace);
        const name_length = collect(s, pos, isNotSemicolonOrEquals);
        const name = s[pos .. pos + name_length];
        pos += name_length;
        if (pos < s.len) {
            if (s[pos] == ';') continue;
            pos += 1;
        } else break;

        value.clearRetainingCapacity();
        // the spec's position can run past a value that ends the header
        if (pos < s.len and s[pos] == '"') {
            try collectQuoted(&value, allocator, s, &pos);
            pos += collect(s, pos, isNotSemicolon);
        } else {
            const value_length = collect(s, pos, isNotSemicolon);
            var v = s[pos .. pos + value_length];
            pos += value_length;
            while (v.len > 0 and isHttpWhitespace(v[v.len - 1])) v = v[0 .. v.len - 1];
            if (v.len == 0) continue;
            try value.appendSlice(allocator, v);
        }

        // only charset matters, and only the first that is valid
        if (std.ascii.eqlIgnoreCase(name, "charset") and solelyHttpQuotedStringTokens(value.items)) {
            return try allocator.dupe(u8, value.items);
        }
    }
    return null;
}

// php_libxml_sniff_charset_from_stream: the last response's Content-Type in
// a stream's wrapper data (an http stream's headers, every response's after
// redirects)
pub fn charsetFromWrapperData(allocator: std.mem.Allocator, wrapperdata: Value) !?[]u8 {
    if (wrapperdata != .array) return null;
    const entries = wrapperdata.array.entries.items;
    var i = entries.len;
    while (i > 0) {
        i -= 1;
        const header = if (entries[i].ref) |r| r.* else entries[i].value;
        if (header != .string) continue;
        const line = header.string.bytes();
        // no colon, or a space before it: the status line ends the response
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse return null;
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
        if (space < colon) return null;
        if (std.ascii.startsWithIgnoreCase(line, "content-type:")) return charsetFromString(allocator, line["content-type:".len..]);
    }
    return null;
}

test "charset from content type" {
    const a = std.testing.allocator;
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "text/xml; charset=ISO-8859-1", "ISO-8859-1" },
        .{ "  text/xml;charset=\"utf\\-8\" ; x=y", "utf-8" },
        // php checks the subtype before trimming it
        .{ "text/xml ;charset=utf-8", null },
        .{ "text/xml; foo=bar; CharSet=latin1  ", "latin1" },
        .{ "text/xml; charset=", null },
        .{ "text/xml; charset", null },
        .{ "text; charset=utf-8", null },
        .{ "/xml; charset=utf-8", null },
        .{ "text/; charset=utf-8", null },
        .{ "text/xml; charset=\"unterminated", "unterminated" },
        .{ "text/xml; charset=\"a\\", "a\\" },
        .{ "text/xml", null },
    };
    for (cases) |case| {
        const got = try charsetFromString(a, case[0]);
        defer if (got) |g| a.free(g);
        if (case[1]) |want| {
            try std.testing.expectEqualStrings(want, got.?);
        } else try std.testing.expect(got == null);
    }
}
