// php's ext/intl/collator/collator_is_numeric.cpp: whether a UTF-16 string
// spells a number, after php 6's zend_u_strtol and zend_u_strtod
const std = @import("std");
const icu = @import("icu.zig");

pub const Number = union(enum) { long: i64, double: f64 };

fn isSpace(c: u16) bool {
    return icu.zphp_coll_isspace(c) != 0;
}

fn isDigit(c: u16) bool {
    return c >= '0' and c <= '9';
}

// collator_u_strtod: the value and where it stopped (start when nothing
// numeric was read)
fn strtod(s: [:0]const u16, start: usize) struct { f64, usize } {
    var u = start;
    while (isSpace(s[u])) u += 1;
    const nstart = u;
    var any = false;
    if (s[u] == '-' or s[u] == '+') u += 1;
    while (isDigit(s[u])) : (u += 1) any = true;
    if (s[u] == '.') {
        u += 1;
        while (isDigit(s[u])) : (u += 1) any = true;
    }
    if ((s[u] == 'e' or s[u] == 'E') and any) {
        const e = u;
        var any_exp = false;
        u += 1;
        if (s[u] == '-' or s[u] == '+') u += 1;
        while (isDigit(s[u])) : (u += 1) any_exp = true;
        if (!any_exp) u = e;
    }
    if (!any) return .{ 0, start };
    var buf: [64]u8 = undefined;
    var heap: ?[]u8 = null;
    defer if (heap) |h| std.heap.page_allocator.free(h);
    const len = u - nstart;
    const num: []u8 = if (len < buf.len) buf[0..len] else blk: {
        heap = std.heap.page_allocator.alloc(u8, len) catch return .{ 0, start };
        break :blk heap.?;
    };
    for (s[nstart..u], 0..) |c, i| num[i] = @truncate(c);
    return .{ zendStrtod(num), u };
}

// zend_strtod over an ascii number the scan above accepted
fn zendStrtod(text: []const u8) f64 {
    var t = text;
    var neg = false;
    if (t.len > 0 and (t[0] == '-' or t[0] == '+')) {
        neg = t[0] == '-';
        t = t[1..];
    }
    const v = std.fmt.parseFloat(f64, t) catch 0;
    return if (neg) -v else v;
}

// collator_u_strtol in base 10: the value, where it stopped, and whether it
// overflowed (errno ERANGE)
fn strtol(s: [:0]const u16) struct { i64, usize, bool } {
    var i: usize = 0;
    var c: u16 = undefined;
    while (true) {
        c = s[i];
        i += 1;
        if (!isSpace(c)) break;
    }
    var neg = false;
    if (c == '-') {
        neg = true;
        c = s[i];
        i += 1;
    } else if (c == '+') {
        c = s[i];
        i += 1;
    }
    const cutoff: u64 = if (neg) @as(u64, 1) << 63 else std.math.maxInt(i64);
    const cutlim = cutoff % 10;
    const cut = cutoff / 10;
    var acc: u64 = 0;
    var any: i32 = 0;
    while (true) {
        var d: u16 = undefined;
        if (c >= '0' and c <= '9') d = c - '0' else if (c >= 'A' and c <= 'Z') d = c - 'A' + 10 else if (c >= 'a' and c <= 'z') d = c - 'a' + 10 else break;
        if (d >= 10) break;
        if (any < 0 or acc > cut or (acc == cut and d > cutlim)) any = -1 else {
            any = 1;
            acc = acc * 10 + d;
        }
        c = s[i];
        i += 1;
    }
    const end = if (any != 0) i - 1 else 0;
    if (any < 0) return .{ if (neg) std.math.minInt(i64) else std.math.maxInt(i64), end, true };
    const v: i64 = if (neg) @bitCast(0 -% acc) else @bitCast(acc);
    return .{ v, end, false };
}

fn skipWs(s: [:0]const u16, p: usize) usize {
    var i = p;
    while (isSpace(s[i])) i += 1;
    return i;
}

// collator_is_numeric with allow_errors false
pub fn isNumeric(s: [:0]const u16) ?Number {
    if (s.len == 0) return null;
    const lval, var end_long, const overflow = strtol(s);
    if (!overflow) {
        end_long = skipWs(s, end_long);
        if (end_long == s.len) return .{ .long = lval };
        if (end_long == 0 and s[0] != 0 and s[0] != '.' and s[0] != '-') return null;
    }
    const dval, const end_double = strtod(s, 0);
    if (!(dval == 0 and end_double == 0)) {
        if (skipWs(s, end_double) == s.len) {
            if (!std.math.isFinite(dval)) return null;
            return .{ .double = dval };
        }
    }
    return null;
}
