// php's ext/dom/infra.c: the WHATWG infra standard's string helpers

const std = @import("std");

// https://infra.spec.whatwg.org/#ascii-whitespace
pub const ascii_whitespace = "\x09\x0A\x0C\x0D\x20";

pub fn isAsciiWhitespace(ch: u8) bool {
    return std.mem.indexOfScalar(u8, ascii_whitespace, ch) != null;
}

// strspn over the whitespace
pub fn spanWhitespace(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len and isAsciiWhitespace(s[n])) n += 1;
    return n;
}

// strcspn over the whitespace; a NUL ends the C string php walks
pub fn cspanWhitespace(s: []const u8) usize {
    var n: usize = 0;
    while (n < s.len and s[n] != 0 and !isAsciiWhitespace(s[n])) n += 1;
    return n;
}

pub fn containsAsciiWhitespace(s: []const u8) bool {
    // strpbrk stops at the first NUL
    for (std.mem.sliceTo(s, 0)) |ch| if (isAsciiWhitespace(ch)) return true;
    return false;
}

// dom_strip_and_collapse_ascii_whitespace: in place, returning the new length
pub fn stripAndCollapseAsciiWhitespace(input: []u8) []u8 {
    var write: usize = 0;
    var cur: usize = spanWhitespace(input);
    while (cur < input.len) {
        const n = cspanWhitespace(input[cur..]);
        if (n == 0) {
            // a NUL: php's strcspn stops there as at whitespace
            cur += 1;
            continue;
        }
        if (write != cur) std.mem.copyForwards(u8, input[write .. write + n], input[cur .. cur + n]);
        cur += n;
        write += n;
        cur += spanWhitespace(input[cur..]);
        if (cur < input.len) {
            input[write] = ' ';
            write += 1;
        }
    }
    return input[0..write];
}
