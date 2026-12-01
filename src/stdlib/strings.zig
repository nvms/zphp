const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const std = @import("std");
const platform = @import("../platform.zig");

extern "c" fn snprintf(buf: [*c]u8, size: usize, fmt: [*c]const u8, ...) c_int;
const Value = @import("../runtime/value.zig").Value;
const PhpArray = @import("../runtime/value.zig").PhpArray;
const PhpObject = @import("../runtime/value.zig").PhpObject;
const NativeContext = @import("../runtime/vm.zig").NativeContext;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const phpTypeName = @import("types.zig").phpTypeName;
const html = @import("html.zig");
const url_parse = @import("url.zig");

pub const entries = .{
    .{ "substr", substr },
    .{ "strtolower", strtolower },
    .{ "strtoupper", strtoupper },
    .{ "str_contains", str_contains },
    .{ "str_starts_with", str_starts_with },
    .{ "str_ends_with", str_ends_with },
    .{ "str_repeat", str_repeat },
    .{ "str_shuffle", str_shuffle },
    .{ "ucfirst", ucfirst },
    .{ "lcfirst", lcfirst },
    .{ "str_split", native_str_split },
    .{ "addslashes", native_addslashes },
    .{ "hex2bin", native_hex2bin },
    .{ "bin2hex", native_bin2hex },
    .{ "utf8_encode", native_utf8_encode },
    .{ "utf8_decode", native_utf8_decode },
    .{ "iconv", native_iconv },
    .{ "iconv_strlen", native_mb_strlen },
    .{ "iconv_strpos", native_mb_strpos },
    .{ "iconv_strrpos", native_mb_strrpos },
    .{ "iconv_substr", native_mb_substr },
    .{ "str_getcsv", @import("csv.zig").str_getcsv },
    .{ "base64_encode", native_base64_encode },
    .{ "base64_decode", native_base64_decode },
    .{ "urlencode", native_urlencode },
    .{ "urldecode", native_urldecode },
    .{ "rawurlencode", native_rawurlencode },
    .{ "rawurldecode", native_rawurldecode },
    .{ "md5", native_md5 },
    .{ "sha1", native_sha1 },
    .{ "strrev", native_strrev },
    .{ "crc32", native_crc32 },
    .{ "str_rot13", native_str_rot13 },
    .{ "quotemeta", native_quotemeta },
    .{ "strip_tags", native_strip_tags },
    .{ "http_build_query", native_http_build_query },
    .{ "quoted_printable_decode", native_qp_decode },
    .{ "parse_url", native_parse_url },
    .{ "parse_str", native_parse_str },
    .{ "levenshtein", native_levenshtein },
    .{ "similar_text", native_similar_text },
    .{ "strcspn", native_strcspn },
    .{ "strspn", native_strspn },
} ++ @import("html.zig").entries;

fn substr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.literal("");
    if (try rejectArrayParam(ctx, args[0], "substr")) return error.RuntimeError;
    const s = try coerceToString(ctx, args[0]);
    const slen: i64 = @intCast(s.len);
    var start = Value.toInt(args[1]);
    if (start < 0) start = @max(0, slen + start);
    if (start >= slen) return NativeResult.literal("");
    const ustart: usize = @intCast(start);

    if (args.len >= 3 and args[2] != .null) {
        var length = Value.toInt(args[2]);
        if (length < 0) {
            length = @max(0, slen - @as(i64, @intCast(ustart)) + length);
        }
        const end: usize = @min(s.len, ustart + @as(usize, @intCast(@max(0, length))));
        if (args[0] == .string) return NativeResult.shareString(args[0].string.borrowedSlice(ustart, end));
        return NativeResult.copyString(ctx.allocator, s[ustart..end]);
    }
    if (args[0] == .string) return NativeResult.shareString(args[0].string.borrowedSlice(ustart, s.len));
    return NativeResult.copyString(ctx.allocator, s[ustart..]);
}

const ReplaceResult = struct { str: Value.String, count: i64 };



const default_trim_chars = " \x0c\t\n\r\x0b\x00";



fn strtolower(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    if (try rejectArrayParam(ctx, args[0], "strtolower")) return error.RuntimeError;
    const s = try coerceToString(ctx, args[0]);
    const buf = try ctx.allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| buf[i] = std.ascii.toLower(c);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

fn strtoupper(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len != 1) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "strtoupper() expects exactly 1 argument, {d} given", .{args.len});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("ArgumentCountError", msg);
        return error.RuntimeError;
    }
    if (try rejectArrayParam(ctx, args[0], "strtoupper")) return error.RuntimeError;
    const s = try coerceToString(ctx, args[0]);
    const buf = try ctx.allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| buf[i] = std.ascii.toUpper(c);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

fn str_contains(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.scalar(.{ .bool = false });
    const haystack = try coerceToString(ctx, args[0]);
    const needle = try coerceToString(ctx, args[1]);
    if (needle.len == 0) return NativeResult.scalar(.{ .bool = true });
    return NativeResult.scalar(.{ .bool = std.mem.indexOf(u8, haystack, needle) != null });
}

fn str_starts_with(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.scalar(.{ .bool = false });
    const haystack = try coerceToString(ctx, args[0]);
    const needle = try coerceToString(ctx, args[1]);
    return NativeResult.scalar(.{ .bool = std.mem.startsWith(u8, haystack, needle) });
}

fn str_ends_with(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.scalar(.{ .bool = false });
    const haystack = try coerceToString(ctx, args[0]);
    const needle = try coerceToString(ctx, args[1]);
    return NativeResult.scalar(.{ .bool = std.mem.endsWith(u8, haystack, needle) });
}

fn str_shuffle(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    if (s.len <= 1) return if (args[0] == .string) NativeResult.share(args[0]) else NativeResult.copyString(ctx.allocator, s);
    const buf = try ctx.allocator.alloc(u8, s.len);
    @memcpy(buf, s);
    // php_binary_string_shuffle over the default engine, mt_rand's
    _ = @import("math.zig").defaultEngine(ctx);
    var n_left: usize = buf.len - 1;
    while (n_left > 0) : (n_left -= 1) {
        const j: usize = @intCast(ctx.vm.mt19937.nextRange(0, @intCast(n_left)));
        if (j != n_left) std.mem.swap(u8, &buf[n_left], &buf[j]);
    }
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

fn str_repeat(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    const raw_times = Value.toInt(args[1]);
    if (raw_times < 0) {
        try ctx.vm.setPendingException("ValueError", "str_repeat(): Argument #2 ($times) must be greater than or equal to 0");
        return error.RuntimeError;
    }
    const times: usize = std.math.cast(usize, raw_times) orelse return error.OutOfMemory;
    if (times == 0 or s.len == 0) return NativeResult.literal("");
    const length = std.math.mul(usize, s.len, times) catch return error.OutOfMemory;
    const result = try ctx.allocator.alloc(u8, length);
    for (0..times) |i| @memcpy(result[i * s.len ..][0..s.len], s);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}

fn ucfirst(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    if (s.len == 0) return NativeResult.literal("");
    const buf = try ctx.allocator.alloc(u8, s.len);
    @memcpy(buf, s);
    buf[0] = std.ascii.toUpper(buf[0]);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

fn lcfirst(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    if (s.len == 0) return NativeResult.literal("");
    const buf = try ctx.allocator.alloc(u8, s.len);
    @memcpy(buf, s);
    buf[0] = std.ascii.toLower(buf[0]);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

fn native_str_split(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.null);
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.scalar(.null);
    if (args.len >= 2) {
        const len = Value.toInt(args[1]);
        if (len <= 0) {
            try ctx.vm.setPendingException("ValueError", "str_split(): Argument #2 ($length) must be greater than 0");
            return error.RuntimeError;
        }
    }
    const chunk_len: usize = if (args.len >= 2) @intCast(@max(1, Value.toInt(args[1]))) else 1;

    var arr = try ctx.createArray();
    var i: usize = 0;
    while (i < s.len) {
        const end = @min(i + chunk_len, s.len);
        const part = try Value.String.create(ctx.allocator, s[i..end]);
        defer part.release();
        try arr.append(ctx.allocator, .{ .string = part });
        i = end;
    }
    return NativeResult.borrowed(.{ .array = arr });
}


fn native_addslashes(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    for (s) |c| {
        if (c == 0) {
            // PHP encodes NUL as the literal sequence "\0" (backslash + zero digit)
            try buf.append(ctx.allocator, '\\');
            try buf.append(ctx.allocator, '0');
            continue;
        }
        if (c == '\'' or c == '"' or c == '\\') {
            try buf.append(ctx.allocator, '\\');
        }
        try buf.append(ctx.allocator, c);
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}


fn native_hex2bin(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    const s = try coerceToString(ctx, args[0]);
    if (s.len % 2 != 0) {
        try ctx.vm.emitWarning("hex2bin(): Hexadecimal input string must have an even length");
        return NativeResult.scalar(.{ .bool = false });
    }
    const out_len = s.len / 2;
    const buf = try ctx.allocator.alloc(u8, out_len);
    for (0..out_len) |j| {
        const hi = hexVal(s[j * 2]) orelse {
            ctx.allocator.free(buf);
            try ctx.vm.emitWarning("hex2bin(): Input string must be hexadecimal string");
            return NativeResult.scalar(.{ .bool = false });
        };
        const lo = hexVal(s[j * 2 + 1]) orelse {
            ctx.allocator.free(buf);
            try ctx.vm.emitWarning("hex2bin(): Input string must be hexadecimal string");
            return NativeResult.scalar(.{ .bool = false });
        };
        buf[j] = (hi << 4) | lo;
    }
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

fn hexVal(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    return null;
}

fn native_bin2hex(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    const hex_chars = "0123456789abcdef";
    const buf = try ctx.allocator.alloc(u8, s.len * 2);
    for (s, 0..) |c, j| {
        buf[j * 2] = hex_chars[c >> 4];
        buf[j * 2 + 1] = hex_chars[c & 0x0f];
    }
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}


fn native_mb_strlen(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .int = 0 });
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.scalar(Value{ .int = 0 });
    if (args.len >= 2 and args[1] == .string) {
        const enc = args[1].string.bytes();
        if (std.ascii.eqlIgnoreCase(enc, "8bit") or std.ascii.eqlIgnoreCase(enc, "binary")) {
            return NativeResult.scalar(.{ .int = @intCast(s.len) });
        }
    }
    return NativeResult.scalar(.{ .int = mbCharCount(s) });
}













fn unicodeToUpper(cp: u21) u21 {
    // latin-1 supplement: a-with-grave through o-with-diaeresis
    if (cp >= 0x00E0 and cp <= 0x00F6) return cp - 0x20;
    // latin-1 supplement: o-with-slash through thorn
    if (cp >= 0x00F8 and cp <= 0x00FE) return cp - 0x20;
    // latin extended-a: pairing alternates per subrange. 0100-0137 and
    // 014A-0177 pair even-upper/odd-lower; 0139-0148 and 0179-017E pair
    // odd-upper/even-lower. 0138 (kra) and 0149 have no uppercase pair
    if (cp >= 0x0100 and cp <= 0x0137 and cp % 2 == 1) return cp - 1;
    if (cp >= 0x014A and cp <= 0x0177 and cp % 2 == 1) return cp - 1;
    if (cp >= 0x013A and cp <= 0x0148 and cp % 2 == 0) return cp - 1;
    if (cp >= 0x017A and cp <= 0x017E and cp % 2 == 0) return cp - 1;
    switch (cp) {
        0x00FF => return 0x0178, // y with diaeresis
        0x01C6, 0x01C5 => return 0x01C4, // dž digraph
        0x01C9, 0x01C8 => return 0x01C7, // lj digraph
        0x01CC, 0x01CB => return 0x01CA, // nj digraph
        0x01F3, 0x01F2 => return 0x01F1, // dz digraph
        else => {},
    }
    // greek lowercase to uppercase (03B1-03C9 -> 0391-03A9)
    if (cp >= 0x03B1 and cp <= 0x03C9) return cp - 0x20;
    // greek precomposed lowercase letters with tonos
    switch (cp) {
        0x03AC => return 0x0386, // ά -> Ά
        0x03AD => return 0x0388, // έ -> Έ
        0x03AE => return 0x0389, // ή -> Ή
        0x03AF => return 0x038A, // ί -> Ί
        0x03CC => return 0x038C, // ό -> Ό
        0x03CD => return 0x038E, // ύ -> Ύ
        0x03CE => return 0x038F, // ώ -> Ώ
        0x03CA => return 0x03AA, // ϊ -> Ϊ
        0x03CB => return 0x03AB, // ϋ -> Ϋ
        else => {},
    }
    // cyrillic lowercase to uppercase (0430-044F -> 0410-042F)
    if (cp >= 0x0430 and cp <= 0x044F) return cp - 0x20;
    return cp;
}

pub fn unicodeToLower(cp: u21) u21 {
    // latin-1 supplement: A-with-grave through O-with-diaeresis
    if (cp >= 0x00C0 and cp <= 0x00D6) return cp + 0x20;
    // latin-1 supplement: O-with-slash through Thorn
    if (cp >= 0x00D8 and cp <= 0x00DE) return cp + 0x20;
    // latin extended-a: pairing alternates per subrange (see unicodeToUpper)
    if (cp >= 0x0100 and cp <= 0x0137 and cp % 2 == 0) return cp + 1;
    if (cp >= 0x014A and cp <= 0x0177 and cp % 2 == 0) return cp + 1;
    if (cp >= 0x0139 and cp <= 0x0147 and cp % 2 == 1) return cp + 1;
    if (cp >= 0x0179 and cp <= 0x017D and cp % 2 == 1) return cp + 1;
    switch (cp) {
        0x0178 => return 0x00FF, // Y with diaeresis
        0x01C4, 0x01C5 => return 0x01C6, // DŽ digraph
        0x01C7, 0x01C8 => return 0x01C9, // LJ digraph
        0x01CA, 0x01CB => return 0x01CC, // NJ digraph
        0x01F1, 0x01F2 => return 0x01F3, // DZ digraph
        else => {},
    }
    // greek uppercase to lowercase (0391-03A9 -> 03B1-03C9)
    if (cp >= 0x0391 and cp <= 0x03A9) return cp + 0x20;
    // greek precomposed uppercase letters with tonos
    switch (cp) {
        0x0386 => return 0x03AC,
        0x0388 => return 0x03AD,
        0x0389 => return 0x03AE,
        0x038A => return 0x03AF,
        0x038C => return 0x03CC,
        0x038E => return 0x03CD,
        0x038F => return 0x03CE,
        0x03AA => return 0x03CA,
        0x03AB => return 0x03CB,
        else => {},
    }
    // cyrillic uppercase to lowercase (0410-042F -> 0430-044F)
    if (cp >= 0x0410 and cp <= 0x042F) return cp + 0x20;
    return cp;
}


fn encodingMatches(name: []const u8, options: anytype) bool {
    var buf: [32]u8 = undefined;
    const n = @min(name.len, buf.len);
    for (0..n) |i| buf[i] = std.ascii.toLower(name[i]);
    const lower = buf[0..n];
    inline for (options) |opt| {
        if (std.mem.eql(u8, lower, opt)) return true;
    }
    return false;
}

fn isUtf8Encoding(name: []const u8) bool {
    return encodingMatches(name, .{ "utf-8", "utf8" });
}

fn isLatin1Encoding(name: []const u8) bool {
    return encodingMatches(name, .{ "iso-8859-1", "iso8859-1", "latin1" });
}

fn isAsciiEncoding(name: []const u8) bool {
    return encodingMatches(name, .{ "ascii", "us-ascii" });
}

fn isUtf16Encoding(name: []const u8) bool {
    return encodingMatches(name, .{ "utf-16", "utf16", "utf-16be", "utf16be", "utf-16le", "utf16le" });
}

fn isUtf16LE(name: []const u8) bool {
    return encodingMatches(name, .{ "utf-16le", "utf16le" });
}

fn isUtf32Encoding(name: []const u8) bool {
    return encodingMatches(name, .{ "utf-32", "utf32", "utf-32be", "utf32be", "utf-32le", "utf32le" });
}

fn isUtf32LE(name: []const u8) bool {
    return encodingMatches(name, .{ "utf-32le", "utf32le" });
}

fn convertUtf8ToUtf16(allocator: std.mem.Allocator, input: []const u8, little_endian: bool) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        const b = input[i];
        const len = utf8CharLen(b);
        if (i + len > input.len) break;
        var cp: u21 = 0;
        switch (len) {
            1 => cp = b,
            2 => cp = (@as(u21, b & 0x1f) << 6) | @as(u21, input[i + 1] & 0x3f),
            3 => cp = (@as(u21, b & 0x0f) << 12) | (@as(u21, input[i + 1] & 0x3f) << 6) | @as(u21, input[i + 2] & 0x3f),
            4 => cp = (@as(u21, b & 0x07) << 18) | (@as(u21, input[i + 1] & 0x3f) << 12) | (@as(u21, input[i + 2] & 0x3f) << 6) | @as(u21, input[i + 3] & 0x3f),
            else => cp = '?',
        }
        if (cp <= 0xFFFF) {
            try appendU16(&out, allocator, @intCast(cp), little_endian);
        } else {
            const adjusted: u21 = cp - 0x10000;
            const high: u16 = 0xD800 + @as(u16, @intCast(adjusted >> 10));
            const low: u16 = 0xDC00 + @as(u16, @intCast(adjusted & 0x3FF));
            try appendU16(&out, allocator, high, little_endian);
            try appendU16(&out, allocator, low, little_endian);
        }
        i += len;
    }
    return try out.toOwnedSlice(allocator);
}

fn appendU16(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, val: u16, little_endian: bool) !void {
    if (little_endian) {
        try out.append(allocator, @intCast(val & 0xFF));
        try out.append(allocator, @intCast(val >> 8));
    } else {
        try out.append(allocator, @intCast(val >> 8));
        try out.append(allocator, @intCast(val & 0xFF));
    }
}

fn convertUtf16ToUtf8(allocator: std.mem.Allocator, input: []const u8, little_endian: bool) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i + 1 < input.len) : (i += 2) {
        const hi: u16 = if (little_endian)
            @as(u16, input[i]) | (@as(u16, input[i + 1]) << 8)
        else
            (@as(u16, input[i]) << 8) | @as(u16, input[i + 1]);
        var cp: u21 = hi;
        if (hi >= 0xD800 and hi <= 0xDBFF and i + 3 < input.len) {
            const lo: u16 = if (little_endian)
                @as(u16, input[i + 2]) | (@as(u16, input[i + 3]) << 8)
            else
                (@as(u16, input[i + 2]) << 8) | @as(u16, input[i + 3]);
            if (lo >= 0xDC00 and lo <= 0xDFFF) {
                cp = 0x10000 + ((@as(u21, hi) - 0xD800) << 10) + (@as(u21, lo) - 0xDC00);
                i += 2;
            }
        }
        try appendUtf8(&out, allocator, cp);
    }
    return try out.toOwnedSlice(allocator);
}

fn appendUtf8(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, cp: u21) !void {
    if (cp < 0x80) {
        try out.append(allocator, @intCast(cp));
    } else if (cp < 0x800) {
        try out.append(allocator, @intCast(0xc0 | (cp >> 6)));
        try out.append(allocator, @intCast(0x80 | (cp & 0x3f)));
    } else if (cp < 0x10000) {
        try out.append(allocator, @intCast(0xe0 | (cp >> 12)));
        try out.append(allocator, @intCast(0x80 | ((cp >> 6) & 0x3f)));
        try out.append(allocator, @intCast(0x80 | (cp & 0x3f)));
    } else {
        try out.append(allocator, @intCast(0xf0 | (cp >> 18)));
        try out.append(allocator, @intCast(0x80 | ((cp >> 12) & 0x3f)));
        try out.append(allocator, @intCast(0x80 | ((cp >> 6) & 0x3f)));
        try out.append(allocator, @intCast(0x80 | (cp & 0x3f)));
    }
}

fn convertUtf8ToUtf32(allocator: std.mem.Allocator, input: []const u8, little_endian: bool) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        const b = input[i];
        const len = utf8CharLen(b);
        if (i + len > input.len) break;
        var cp: u32 = 0;
        switch (len) {
            1 => cp = b,
            2 => cp = (@as(u32, b & 0x1f) << 6) | @as(u32, input[i + 1] & 0x3f),
            3 => cp = (@as(u32, b & 0x0f) << 12) | (@as(u32, input[i + 1] & 0x3f) << 6) | @as(u32, input[i + 2] & 0x3f),
            4 => cp = (@as(u32, b & 0x07) << 18) | (@as(u32, input[i + 1] & 0x3f) << 12) | (@as(u32, input[i + 2] & 0x3f) << 6) | @as(u32, input[i + 3] & 0x3f),
            else => cp = '?',
        }
        try appendU32(&out, allocator, cp, little_endian);
        i += len;
    }
    return try out.toOwnedSlice(allocator);
}

fn appendU32(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, val: u32, little_endian: bool) !void {
    var bytes: [4]u8 = undefined;
    if (little_endian) {
        bytes[0] = @intCast(val & 0xFF);
        bytes[1] = @intCast((val >> 8) & 0xFF);
        bytes[2] = @intCast((val >> 16) & 0xFF);
        bytes[3] = @intCast((val >> 24) & 0xFF);
    } else {
        bytes[0] = @intCast((val >> 24) & 0xFF);
        bytes[1] = @intCast((val >> 16) & 0xFF);
        bytes[2] = @intCast((val >> 8) & 0xFF);
        bytes[3] = @intCast(val & 0xFF);
    }
    try out.appendSlice(allocator, &bytes);
}

fn convertUtf32ToUtf8(allocator: std.mem.Allocator, input: []const u8, little_endian: bool) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i + 3 < input.len) : (i += 4) {
        const cp: u32 = if (little_endian)
            @as(u32, input[i]) | (@as(u32, input[i + 1]) << 8) | (@as(u32, input[i + 2]) << 16) | (@as(u32, input[i + 3]) << 24)
        else
            (@as(u32, input[i]) << 24) | (@as(u32, input[i + 1]) << 16) | (@as(u32, input[i + 2]) << 8) | @as(u32, input[i + 3]);
        if (cp > 0x10FFFF) {
            try appendUtf8(&out, allocator, '?');
        } else {
            try appendUtf8(&out, allocator, @intCast(cp));
        }
    }
    return try out.toOwnedSlice(allocator);
}

fn convertUtf8ToLatin1(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) {
        const b = input[i];
        if (b < 0x80) {
            try out.append(allocator, b);
            i += 1;
        } else if ((b & 0xe0) == 0xc0 and i + 1 < input.len) {
            const b2 = input[i + 1];
            const cp: u21 = (@as(u21, b & 0x1f) << 6) | @as(u21, b2 & 0x3f);
            try out.append(allocator, if (cp < 0x100) @intCast(cp) else '?');
            i += 2;
        } else {
            try out.append(allocator, '?');
            i += utf8CharLen(b);
        }
    }
    return try out.toOwnedSlice(allocator);
}

fn convertLatin1ToUtf8(allocator: std.mem.Allocator, input: []const u8) ![]u8 {
    var out = std.ArrayListUnmanaged(u8).empty;
    errdefer out.deinit(allocator);
    for (input) |b| {
        if (b < 0x80) {
            try out.append(allocator, b);
        } else {
            try out.append(allocator, 0xc0 | (b >> 6));
            try out.append(allocator, 0x80 | (b & 0x3f));
        }
    }
    return try out.toOwnedSlice(allocator);
}

fn native_utf8_encode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const out = convertLatin1ToUtf8(ctx.allocator, args[0].string.bytes()) catch return NativeResult.scalar(.{ .bool = false });
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
}

// php_utf8_decode: each character php_next_utf8_char reads, '?' for an
// ill-formed sequence or one past latin-1
fn native_utf8_decode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const input = args[0].string.bytes();
    var out = try std.ArrayListUnmanaged(u8).initCapacity(ctx.allocator, input.len);
    errdefer out.deinit(ctx.allocator);
    var pos: usize = 0;
    while (pos < input.len) {
        const c = html.nextUtf8Char(input, &pos);
        out.appendAssumeCapacity(if (c) |cp| (if (cp > 0xFF) '?' else @as(u8, @intCast(cp))) else '?');
    }
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, try out.toOwnedSlice(ctx.allocator)));
}



fn native_mb_convert_encoding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    const to = args[1].string.bytes();
    const from: []const u8 = if (args.len >= 3 and args[2] == .string) args[2].string.bytes() else "UTF-8";
    // ill-formed UTF-8 converts as '?', whatever the target
    const sanitized = if (isUtf8Encoding(from)) try sanitizeUtf8(ctx.allocator, args[0].string.bytes()) else null;
    defer if (sanitized) |b| ctx.allocator.free(b);
    const input = sanitized orelse args[0].string.bytes();
    if (sanitized != null and isUtf8Encoding(to)) return NativeResult.copyString(ctx.allocator, input);

    if ((isUtf8Encoding(from) and isUtf8Encoding(to)) or
        (isLatin1Encoding(from) and isLatin1Encoding(to)) or
        (isAsciiEncoding(from) and isAsciiEncoding(to)))
    {
        return NativeResult.share(args[0]);
    }
    if (isUtf8Encoding(from) and isLatin1Encoding(to)) {
        const out = convertUtf8ToLatin1(ctx.allocator, input) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    if (isLatin1Encoding(from) and isUtf8Encoding(to)) {
        const out = convertLatin1ToUtf8(ctx.allocator, input) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    if (isAsciiEncoding(from) and (isUtf8Encoding(to) or isLatin1Encoding(to))) {
        return NativeResult.share(args[0]); // ascii is a subset of both
    }
    if ((isUtf8Encoding(from) or isLatin1Encoding(from)) and isAsciiEncoding(to)) {
        // strip non-ascii bytes
        var out = std.ArrayListUnmanaged(u8).empty;
        errdefer out.deinit(ctx.allocator);
        var i: usize = 0;
        while (i < input.len) {
            const b = input[i];
            if (b < 0x80) {
                try out.append(ctx.allocator, b);
                i += 1;
            } else if (isUtf8Encoding(from)) {
                try out.append(ctx.allocator, '?');
                i += utf8CharLen(b);
            } else {
                try out.append(ctx.allocator, '?');
                i += 1;
            }
        }
        const owned = try out.toOwnedSlice(ctx.allocator);
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, owned));
    }
    // UTF-8/Latin1/ASCII <-> UTF-16{,BE,LE}. "UTF-16" without suffix is BE
    if (isUtf8Encoding(from) and isUtf16Encoding(to)) {
        const out = convertUtf8ToUtf16(ctx.allocator, input, isUtf16LE(to)) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    if (isUtf16Encoding(from) and isUtf8Encoding(to)) {
        const out = convertUtf16ToUtf8(ctx.allocator, input, isUtf16LE(from)) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    if (isUtf8Encoding(from) and isUtf32Encoding(to)) {
        const out = convertUtf8ToUtf32(ctx.allocator, input, isUtf32LE(to)) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    if (isUtf32Encoding(from) and isUtf8Encoding(to)) {
        const out = convertUtf32ToUtf8(ctx.allocator, input, isUtf32LE(from)) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    if (isLatin1Encoding(from) and isUtf16Encoding(to)) {
        const tmp = convertLatin1ToUtf8(ctx.allocator, input) catch return NativeResult.scalar(.{ .bool = false });
        defer ctx.allocator.free(tmp);
        const out = convertUtf8ToUtf16(ctx.allocator, tmp, isUtf16LE(to)) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    if (isUtf16Encoding(from) and isLatin1Encoding(to)) {
        const tmp = convertUtf16ToUtf8(ctx.allocator, input, isUtf16LE(from)) catch return NativeResult.scalar(.{ .bool = false });
        defer ctx.allocator.free(tmp);
        const out = convertUtf8ToLatin1(ctx.allocator, tmp) catch return NativeResult.scalar(.{ .bool = false });
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, out));
    }
    // unknown encoding pair - pass through
    return NativeResult.share(args[0]);
}

fn native_iconv(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 3 or args[0] != .string or args[1] != .string or args[2] != .string) return NativeResult.scalar(.{ .bool = false });
    const from = args[0].string.bytes();
    const to_raw = args[1].string.bytes();
    // iconv supports "//IGNORE" and "//TRANSLIT" suffixes after the target
    // encoding. IGNORE drops un-convertible chars instead of substituting
    // with '?'; TRANSLIT does a best-effort replacement (currently mapped
    // to IGNORE since the full transliteration tables aren't shipped here)
    var to = to_raw;
    var ignore = false;
    var translit = false;
    if (std.mem.indexOf(u8, to_raw, "//")) |sep| {
        to = to_raw[0..sep];
        const suffix = to_raw[sep + 2 ..];
        if (std.mem.indexOf(u8, suffix, "IGNORE") != null) ignore = true;
        if (std.mem.indexOf(u8, suffix, "TRANSLIT") != null) translit = true;
    }

    // ill-formed UTF-8 input fails the conversion; //IGNORE skips an illegal
    // sequence but never one cut short by the end of the input
    var cleaned: std.ArrayListUnmanaged(u8) = .empty;
    defer cleaned.deinit(ctx.allocator);
    var source = args[2];
    if (isUtf8Encoding(from) and !std.unicode.utf8ValidateSlice(args[2].string.bytes())) {
        const raw = args[2].string.bytes();
        var i: usize = 0;
        while (i < raw.len) {
            const step = utf8Step(raw, i);
            if (!step.valid) {
                if (step.truncated) {
                    try ctx.vm.raiseError(8, "iconv(): Detected an incomplete multibyte character in input string");
                    return NativeResult.scalar(.{ .bool = false });
                }
                if (!ignore) {
                    try ctx.vm.raiseError(8, "iconv(): Detected an illegal character in input string");
                    return NativeResult.scalar(.{ .bool = false });
                }
            } else try cleaned.appendSlice(ctx.allocator, raw[i .. i + step.len]);
            i += step.len;
        }
        source = .{ .string = Value.String.borrowed(cleaned.items) };
    }

    // a character the target cannot hold fails the conversion unless
    // //TRANSLIT approximates it or //IGNORE drops it
    var representable: std.ArrayListUnmanaged(u8) = .empty;
    defer representable.deinit(ctx.allocator);
    if (!translit and isUtf8Encoding(from) and (isLatin1Encoding(to) or isAsciiEncoding(to))) {
        const limit: u21 = if (isAsciiEncoding(to)) 0x7F else 0xFF;
        const input = source.string.bytes();
        var i: usize = 0;
        while (i < input.len) {
            const len = utf8Step(input, i).len;
            const cp: u21 = if (len == 1) input[i] else std.unicode.utf8Decode(input[i .. i + len]) catch unreachable;
            if (cp <= limit) {
                try representable.appendSlice(ctx.allocator, input[i .. i + len]);
            } else if (!ignore) {
                try ctx.vm.raiseError(8, "iconv(): Detected an illegal character in input string");
                return NativeResult.scalar(.{ .bool = false });
            }
            i += len;
        }
        source = .{ .string = Value.String.borrowed(representable.items) };
    }

    // fast path for IGNORE/TRANSLIT when going to ASCII: drop non-ASCII bytes
    // directly so callers don't get the '?' substitutions
    if ((ignore or translit) and isAsciiEncoding(to) and (isUtf8Encoding(from) or isLatin1Encoding(from))) {
        const input = source.string.bytes();
        var out = std.ArrayListUnmanaged(u8).empty;
        errdefer out.deinit(ctx.allocator);
        var i: usize = 0;
        while (i < input.len) {
            const b = input[i];
            if (b < 0x80) {
                try out.append(ctx.allocator, b);
                i += 1;
            } else if (isUtf8Encoding(from)) {
                i += utf8CharLen(b);
            } else {
                i += 1;
            }
        }
        const owned = try out.toOwnedSlice(ctx.allocator);
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, owned));
    }

    const args2 = [_]Value{ source, .{ .string = Value.String.borrowed(to) }, .{ .string = Value.String.borrowed(from) } };
    return try native_mb_convert_encoding(ctx, &args2);
}

fn native_mb_strpos(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    const haystack = args[0].string.bytes();
    const needle = args[1].string.bytes();
    const byte_offset: usize = if (args.len >= 3) blk: {
        const off = Value.toInt(args[2]);
        if (off < 0) break :blk 0;
        var bo: usize = 0;
        var chars: usize = 0;
        while (bo < haystack.len and chars < @as(usize, @intCast(off))) {
            bo += utf8CharLen(haystack[bo]);
            chars += 1;
        }
        break :blk bo;
    } else 0;
    if (byte_offset >= haystack.len) return NativeResult.scalar(.{ .bool = false });
    if (std.mem.indexOf(u8, haystack[byte_offset..], needle)) |pos| {
        var char_pos: i64 = 0;
        var j: usize = 0;
        while (j < byte_offset + pos) {
            j += utf8CharLen(haystack[j]);
            char_pos += 1;
        }
        return NativeResult.scalar(.{ .int = char_pos });
    }
    return NativeResult.scalar(.{ .bool = false });
}

fn native_mb_strrpos(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    const haystack = args[0].string.bytes();
    const needle = args[1].string.bytes();
    if (std.mem.lastIndexOf(u8, haystack, needle)) |pos| {
        var char_pos: i64 = 0;
        var j: usize = 0;
        while (j < pos) {
            j += utf8CharLen(haystack[j]);
            char_pos += 1;
        }
        return NativeResult.scalar(.{ .int = char_pos });
    }
    return NativeResult.scalar(.{ .bool = false });
}


// mbfl_name2encoding: an encoding by its name, then its MIME name, then
// its aliases, each matched case-insensitively
pub fn mbEncodingByName(name: []const u8) ?[]const u8 {
    const table = @import("mb_encodings_generated.zig").encodings;
    for (table) |e| if (std.ascii.eqlIgnoreCase(e.name, name)) return e.name;
    for (table) |e| if (e.mime.len > 0 and std.ascii.eqlIgnoreCase(e.mime, name)) return e.name;
    for (table) |e| for (e.aliases) |a| if (std.ascii.eqlIgnoreCase(a, name)) return e.name;
    return null;
}

// MBSTRG(current_internal_encoding): what mb_internal_encoding() set, else
// the ini settings php_get_internal_encoding reads, UTF-8 for an unknown name
pub fn mbInternalEncoding(ctx: *NativeContext) []const u8 {
    if (ctx.vm.mb_internal_encoding) |e| return e;
    const ini = @import("../ini_config.zig");
    const get = struct {
        fn f(c: *NativeContext, key: []const u8) []const u8 {
            return c.vm.ini_settings.get(key) orelse ini.get(key) orelse "";
        }
    }.f;
    var name = get(ctx, "mbstring.internal_encoding");
    if (name.len == 0) name = get(ctx, "internal_encoding");
    if (name.len == 0) name = get(ctx, "default_charset");
    if (name.len == 0) return "UTF-8";
    return mbEncodingByName(name) orelse "UTF-8";
}























// mbstring's encodings in mb_list_encodings() order
pub const mb_encoding_names = [_][]const u8{
        "BASE64",       "UUENCODE",            "HTML-ENTITIES",       "Quoted-Printable",        "7bit",                  "8bit",
        "UCS-4",        "UCS-4BE",             "UCS-4LE",             "UCS-2",                   "UCS-2BE",               "UCS-2LE",
        "UTF-32",       "UTF-32BE",            "UTF-32LE",            "UTF-16",                  "UTF-16BE",              "UTF-16LE",
        "UTF-8",        "UTF-7",               "UTF7-IMAP",           "ASCII",                   "EUC-JP",                "SJIS",
        "eucJP-win",    "EUC-JP-2004",         "SJIS-Mobile#DOCOMO",  "SJIS-Mobile#KDDI",        "SJIS-Mobile#SOFTBANK",  "SJIS-mac",
        "SJIS-2004",    "UTF-8-Mobile#DOCOMO", "UTF-8-Mobile#KDDI-A", "UTF-8-Mobile#KDDI-B",     "UTF-8-Mobile#SOFTBANK", "CP932",
        "SJIS-win",     "CP51932",             "JIS",                 "ISO-2022-JP",             "ISO-2022-JP-MS",        "GB18030",
        "GB18030-2022", "Windows-1252",        "Windows-1254",        "ISO-8859-1",              "ISO-8859-2",            "ISO-8859-3",
        "ISO-8859-4",   "ISO-8859-5",          "ISO-8859-6",          "ISO-8859-7",              "ISO-8859-8",            "ISO-8859-9",
        "ISO-8859-10",  "ISO-8859-13",         "ISO-8859-14",         "ISO-8859-15",             "ISO-8859-16",           "EUC-CN",
        "CP936",        "HZ",                  "EUC-TW",              "BIG-5",                   "CP950",                 "EUC-KR",
        "UHC",          "ISO-2022-KR",         "Windows-1251",        "CP866",                   "KOI8-R",                "KOI8-U",
        "ArmSCII-8",    "CP850",               "ISO-2022-JP-2004",    "ISO-2022-JP-MOBILE#KDDI", "CP50220",               "CP50221",
        "CP50222",
};

// a name mbfl_name2encoding knows: an encoding's name or a common alias,
// in any case
pub fn mbEncodingKnown(name: []const u8) bool {
    for (mb_encoding_names) |n| if (std.ascii.eqlIgnoreCase(n, name)) return true;
    for ([_][]const u8{ "utf8", "latin1", "us-ascii", "shift_jis", "big5", "euc_jp", "cp1252", "cp1251", "cp1254" }) |n| if (std.ascii.eqlIgnoreCase(n, name)) return true;
    return false;
}




fn utf8CharLen(byte: u8) usize {
    if (byte < 0x80) return 1;
    if (byte < 0xE0) return 2;
    if (byte < 0xF0) return 3;
    return 4;
}

const base64_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

fn native_base64_encode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    if (s.len == 0) return NativeResult.literal("");

    const out_len = ((s.len + 2) / 3) * 4;
    const buf = try ctx.allocator.alloc(u8, out_len);
    var di: usize = 0;
    var si: usize = 0;
    while (si + 3 <= s.len) {
        const n: u24 = @as(u24, s[si]) << 16 | @as(u24, s[si + 1]) << 8 | @as(u24, s[si + 2]);
        buf[di] = base64_chars[@intCast((n >> 18) & 0x3f)];
        buf[di + 1] = base64_chars[@intCast((n >> 12) & 0x3f)];
        buf[di + 2] = base64_chars[@intCast((n >> 6) & 0x3f)];
        buf[di + 3] = base64_chars[@intCast(n & 0x3f)];
        si += 3;
        di += 4;
    }
    const remaining = s.len - si;
    if (remaining == 1) {
        const n: u24 = @as(u24, s[si]) << 16;
        buf[di] = base64_chars[@intCast((n >> 18) & 0x3f)];
        buf[di + 1] = base64_chars[@intCast((n >> 12) & 0x3f)];
        buf[di + 2] = '=';
        buf[di + 3] = '=';
    } else if (remaining == 2) {
        const n: u24 = @as(u24, s[si]) << 16 | @as(u24, s[si + 1]) << 8;
        buf[di] = base64_chars[@intCast((n >> 18) & 0x3f)];
        buf[di + 1] = base64_chars[@intCast((n >> 12) & 0x3f)];
        buf[di + 2] = base64_chars[@intCast((n >> 6) & 0x3f)];
        buf[di + 3] = '=';
    }
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

// php_base64_decode_impl: whitespace (tab, lf, cr, space) is always
// skipped; non-strict skips any other unknown byte, strict fails on it, on
// data after padding, on a truncated last group, and on wrong padding
fn native_base64_decode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.scalar(Value{ .bool = false });
    const strict = args.len >= 2 and args[1] == .bool and args[1].bool;

    var buf = try ctx.allocator.alloc(u8, (s.len / 4) * 3 + 3);
    var j: usize = 0;
    var i: usize = 0;
    var padding: usize = 0;
    for (s) |c| {
        if (c == '=') {
            padding += 1;
            continue;
        }
        const ch: i32 = switch (c) {
            'A'...'Z' => c - 'A',
            'a'...'z' => c - 'a' + 26,
            '0'...'9' => c - '0' + 52,
            '+' => 62,
            '/' => 63,
            '\t', '\n', '\r', ' ' => -1,
            else => -2,
        };
        if (!strict) {
            if (ch < 0) continue;
        } else {
            if (ch == -1) continue;
            if (ch == -2 or padding != 0) {
                ctx.allocator.free(buf);
                return NativeResult.scalar(.{ .bool = false });
            }
        }
        const v: u8 = @intCast(ch);
        switch (i % 4) {
            0 => buf[j] = v << 2,
            1 => {
                buf[j] |= v >> 4;
                j += 1;
                buf[j] = (v & 0x0f) << 4;
            },
            2 => {
                buf[j] |= v >> 2;
                j += 1;
                buf[j] = (v & 0x03) << 6;
            },
            else => {
                buf[j] |= v;
                j += 1;
            },
        }
        i += 1;
    }
    if (strict and (i % 4 == 1 or (padding != 0 and (padding > 2 or (i + padding) % 4 != 0)))) {
        ctx.allocator.free(buf);
        return NativeResult.scalar(.{ .bool = false });
    }
    if (j == 0) {
        ctx.allocator.free(buf);
        return NativeResult.literal("");
    }
    buf = try ctx.allocator.realloc(buf, j);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}


fn native_urlencode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    const hex = "0123456789ABCDEF";
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.') {
            try buf.append(ctx.allocator, c);
        } else if (c == ' ') {
            try buf.append(ctx.allocator, '+');
        } else {
            try buf.append(ctx.allocator, '%');
            try buf.append(ctx.allocator, hex[c >> 4]);
            try buf.append(ctx.allocator, hex[c & 0x0f]);
        }
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}

fn native_urldecode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '%' and i + 2 < s.len) {
            const hi = hexVal(s[i + 1]) orelse {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            const lo = hexVal(s[i + 2]) orelse {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            try buf.append(ctx.allocator, (hi << 4) | lo);
            i += 3;
        } else if (s[i] == '+') {
            try buf.append(ctx.allocator, ' ');
            i += 1;
        } else {
            try buf.append(ctx.allocator, s[i]);
            i += 1;
        }
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}

fn native_rawurlencode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    const hex = "0123456789ABCDEF";
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or c == '~') {
            try buf.append(ctx.allocator, c);
        } else {
            try buf.append(ctx.allocator, '%');
            try buf.append(ctx.allocator, hex[c >> 4]);
            try buf.append(ctx.allocator, hex[c & 0x0f]);
        }
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}

fn native_rawurldecode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '%' and i + 2 < s.len) {
            const hi = hexVal(s[i + 1]) orelse {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            const lo = hexVal(s[i + 2]) orelse {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            try buf.append(ctx.allocator, (hi << 4) | lo);
            i += 3;
        } else {
            try buf.append(ctx.allocator, s[i]);
            i += 1;
        }
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}

/// PHP's `string` parameter type rejects arrays with a TypeError. Most native
/// string functions in this file go through coerceToString which silently
/// returns "" for arrays; call this first to match PHP behavior on the strict
/// parameters
fn rejectArrayParam(ctx: *NativeContext, v: Value, comptime func_name: []const u8) !bool {
    // PHP throws TypeError on any non-stringable: array, closure, and any
    // object without __toString (objects WITH __toString stringify normally).
    // emit the same 'must be of type string, <type> given' format
    const bad_type: ?[]const u8 = switch (v) {
        .array => "array",
        .object => |o| if (ctx.vm.hasMethod(o.class_name, "__toString")) null else o.class_name,
        else => null,
    };
    if (bad_type) |bt| {
        const msg = try std.fmt.allocPrint(
            ctx.allocator,
            "{s}(): Argument #1 ($string) must be of type string, {s} given",
            .{ func_name, bt },
        );
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return true;
    }
    return false;
}

pub fn coerceToString(ctx: *NativeContext, v: Value) ![]const u8 {
    return switch (v) {
        .string => |s| s.bytes(),
        .int => (try ctx.vm.transientFormatted(v)).bytes(),
        .float => (try ctx.vm.transientFormatted(v)).bytes(),
        .bool => |b| if (b) "1" else "",
        .null => "",
        .object => |o| blk: {
            if (ctx.vm.hasMethod(o.class_name, "__toString")) {
                const r = try ctx.vm.callMethod(o, "__toString", &.{});
                if (r == .string) break :blk r.string.bytes();
            }
            break :blk "";
        },
        else => "",
    };
}

// a `string` parameter as php's argument parsing takes it: scalars and
// Stringable objects convert in weak mode, null is deprecated there, and
// anything else is a TypeError
pub fn stringParam(ctx: *NativeContext, comptime func: []const u8, args: []const Value, index: usize, comptime name: []const u8) RuntimeError![]const u8 {
    const v: Value = if (index < args.len) args[index] else .null;
    if (v == .string) return v.string.bytes();
    const strict = ctx.vm.script_strict_types;
    switch (v) {
        .null, .undef => if (!strict) {
            const msg = try std.fmt.allocPrint(ctx.allocator, func ++ "(): Passing null to parameter #{d} ($" ++ name ++ ") of type string is deprecated", .{index + 1});
            defer ctx.allocator.free(msg);
            try ctx.vm.raiseError(8192, msg);
            return "";
        },
        .int, .float, .bool => if (!strict) {
            if (v == .float and std.math.isNan(v.float)) try ctx.vm.emitWarning("unexpected NAN value was coerced to string");
            return coerceToString(ctx, v);
        },
        .object => |o| if (!strict and ctx.vm.hasMethod(o.class_name, "__toString")) return ctx.vm.objectToString(o),
        else => {},
    }
    const msg = try std.fmt.allocPrint(ctx.allocator, func ++ "(): Argument #{d} ($" ++ name ++ ") must be of type string, {s} given", .{ index + 1, phpTypeName(v) });
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("TypeError", msg);
    return error.RuntimeError;
}

fn native_md5(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    const raw_output = args.len >= 2 and args[1].isTruthy();
    var hash: [16]u8 = undefined;
    std.crypto.hash.Md5.hash(s, &hash, .{});
    if (raw_output) return NativeResult.copyString(ctx.allocator, &hash);
    const hex = "0123456789abcdef";
    var buf: [32]u8 = undefined;
    for (hash, 0..) |byte, i| {
        buf[i * 2] = hex[byte >> 4];
        buf[i * 2 + 1] = hex[byte & 0x0f];
    }
    return NativeResult.copyString(ctx.allocator, &buf);
}

fn native_sha1(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    const raw_output = args.len >= 2 and args[1].isTruthy();
    var hash: [20]u8 = undefined;
    std.crypto.hash.Sha1.hash(s, &hash, .{});
    if (raw_output) return NativeResult.copyString(ctx.allocator, &hash);
    const hex = "0123456789abcdef";
    var buf: [40]u8 = undefined;
    for (hash, 0..) |byte, i| {
        buf[i * 2] = hex[byte >> 4];
        buf[i * 2 + 1] = hex[byte & 0x0f];
    }
    return NativeResult.copyString(ctx.allocator, &buf);
}

fn native_mb_substr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    const char_count = mbCharCount(s);
    var start = Value.toInt(args[1]);
    if (start < 0) start = @max(0, char_count + start);
    if (start >= char_count) return NativeResult.literal("");

    var length = if (args.len >= 3 and args[2] != .null) Value.toInt(args[2]) else char_count - start;
    if (length < 0) length = @max(0, char_count - start + length);
    if (length <= 0) return NativeResult.literal("");

    var bi: usize = 0;
    var ci: i64 = 0;
    while (bi < s.len and ci < start) : (ci += 1) bi += utf8Step(s, bi).len;

    // php decodes the input: an ill-formed sequence comes out as '?'
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(ctx.allocator);
    var remaining = length;
    while (bi < s.len and remaining > 0) : (remaining -= 1) {
        const step = utf8Step(s, bi);
        if (step.valid) try out.appendSlice(ctx.allocator, s[bi .. bi + step.len]) else try out.append(ctx.allocator, '?');
        bi += step.len;
    }
    return NativeResult.copyString(ctx.allocator, out.items);
}

fn mbCharCount(s: []const u8) i64 {
    var count: i64 = 0;
    var i: usize = 0;
    while (i < s.len) : (count += 1) i += utf8Step(s, i).len;
    return count;
}

const Utf8Step = struct {
    len: usize,
    valid: bool,
    // ill-formed only because the input ended mid-sequence
    truncated: bool = false,
};

// s with each ill-formed sequence replaced by '?', the way mbstring decodes
// it; null when s is already well formed
fn sanitizeUtf8(allocator: std.mem.Allocator, s: []const u8) !?[]u8 {
    if (std.unicode.utf8ValidateSlice(s)) return null;
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < s.len) {
        const step = utf8Step(s, i);
        if (step.valid) try out.appendSlice(allocator, s[i .. i + step.len]) else try out.append(allocator, '?');
        i += step.len;
    }
    return try out.toOwnedSlice(allocator);
}


// one character of s at i, decoded the way php's mbstring does (the WHATWG
// rules): a well-formed sequence, or the maximal ill-formed prefix of one,
// which counts as a single character
fn utf8Step(s: []const u8, i: usize) Utf8Step {
    const b0 = s[i];
    if (b0 < 0x80) return .{ .len = 1, .valid = true };
    const need: usize, const lo: u8, const hi: u8 = switch (b0) {
        0xC2...0xDF => .{ 1, 0x80, 0xBF },
        0xE0 => .{ 2, 0xA0, 0xBF },
        0xE1...0xEC, 0xEE...0xEF => .{ 2, 0x80, 0xBF },
        0xED => .{ 2, 0x80, 0x9F },
        0xF0 => .{ 3, 0x90, 0xBF },
        0xF1...0xF3 => .{ 3, 0x80, 0xBF },
        0xF4 => .{ 3, 0x80, 0x8F },
        else => return .{ .len = 1, .valid = false },
    };
    var k: usize = 1;
    while (k <= need) : (k += 1) {
        if (i + k >= s.len) return .{ .len = k, .valid = false, .truncated = true };
        const b = s[i + k];
        const first_lo: u8 = if (k == 1) lo else 0x80;
        const first_hi: u8 = if (k == 1) hi else 0xBF;
        if (b < first_lo or b > first_hi) return .{ .len = k, .valid = false };
    }
    return .{ .len = need + 1, .valid = true };
}

fn native_strrev(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = try coerceToString(ctx, args[0]);
    if (s.len == 0) return NativeResult.literal("");
    const buf = try ctx.allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| buf[s.len - 1 - i] = c;
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}






fn native_crc32(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .int = 0 });
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.scalar(Value{ .int = 0 });
    const result = std.hash.Crc32.hash(s);
    // PHP returns the unsigned 32-bit value (zero-extended into signed 64-bit)
    return NativeResult.scalar(.{ .int = @as(i64, result) });
}

fn native_str_rot13(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    if (s.len == 0) return NativeResult.literal("");
    const buf = try ctx.allocator.alloc(u8, s.len);
    for (s, 0..) |c, i| {
        buf[i] = if (c >= 'a' and c <= 'z')
            (c - 'a' + 13) % 26 + 'a'
        else if (c >= 'A' and c <= 'Z')
            (c - 'A' + 13) % 26 + 'A'
        else
            c;
    }
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

// PHP's default Unicode-whitespace set for mb_trim family. matches what PHP
// docs list as "characters with the White_Space property", restricted to the
// ones PHP actually uses
const DEFAULT_MB_TRIM_CPS = [_]u21{
    0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020,
    0x0085, 0x00A0, 0x1680, 0x2000, 0x2001, 0x2002,
    0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008,
    0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F,
    0x3000, 0xFEFF,
};









fn native_quotemeta(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    const s = if (args[0] == .string) args[0].string.bytes() else return NativeResult.literal("");
    if (s.len == 0) return NativeResult.literal("");
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    for (s) |c| {
        if (c == '.' or c == '\\' or c == '+' or c == '*' or c == '?' or
            c == '[' or c == '^' or c == ']' or c == '(' or c == ')' or
            c == '$')
        {
            try buf.append(ctx.allocator, '\\');
        }
        try buf.append(ctx.allocator, c);
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}




fn native_strip_tags(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const params = html.Params{ .ctx = ctx, .func = "strip_tags", .args = args };
    const s = try params.string(0, "string", "");
    var tags: std.ArrayListUnmanaged(u8) = .empty;
    defer tags.deinit(ctx.allocator);
    var allow: ?[]const u8 = null;
    if (args.len >= 2) switch (args[1]) {
        .null, .undef => {},
        // php joins an array's tags into one "<a><b>" string
        .array => |arr| {
            for (arr.entries.items) |entry| {
                if (entry.value == .array) try ctx.vm.emitWarning("Array to string conversion");
                const tag = if (entry.value == .array) "Array" else try coerceToString(ctx, entry.value);
                try tags.append(ctx.allocator, '<');
                try tags.appendSlice(ctx.allocator, tag);
                try tags.append(ctx.allocator, '>');
            }
            if (tags.items.len > 0) allow = tags.items;
        },
        .string => |str| allow = str.bytes(),
        .int, .float, .bool => allow = try coerceToString(ctx, args[1]),
        .object => |o| if (ctx.vm.hasMethod(o.class_name, "__toString")) {
            allow = try coerceToString(ctx, args[1]);
        } else return params.typeError(1, "allowed_tags", "array|string|null"),
        else => return params.typeError(1, "allowed_tags", "array|string|null"),
    };
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(ctx.allocator);
    try stripTags(ctx.allocator, s, allow, false, &out);
    return NativeResult.copyString(ctx.allocator, out.items);
}

// php's php_tag_find: the tag in tbuf ("<a href=...>", "</a>") normalized to
// "<a>" and looked up in the lowercased allow set, which php searches with
// strstr, so it ends at a nul
fn tagAllowed(allocator: std.mem.Allocator, tag: []const u8, set: []const u8) !bool {
    if (tag.len == 0) return false;
    var norm: std.ArrayListUnmanaged(u8) = .empty;
    defer norm.deinit(allocator);
    // the tag buffer is nul-terminated in php, so reads past its end see 0
    const at = struct {
        fn f(t: []const u8, i: usize) u8 {
            return if (i < t.len) toLowerAscii(t[i]) else 0;
        }
    }.f;
    var t: usize = 0;
    var state: u8 = 0;
    var done = false;
    while (!done) {
        const c = at(tag, t);
        switch (c) {
            '<' => try norm.append(allocator, c),
            '>' => done = true,
            else => {
                if (!isCSpace(c)) {
                    if (state == 0) state = 1;
                    const prev: u8 = if (t > 0) tag[t - 1] else 0;
                    if (c != '/' or (prev != '<' and at(tag, t + 1) != '>')) try norm.append(allocator, c);
                } else if (state == 1) done = true;
            },
        }
        t += 1;
    }
    try norm.append(allocator, '>');
    const haystack = if (std.mem.indexOfScalar(u8, set, 0)) |nul| set[0..nul] else set;
    // php's normalized tag is a c string too
    const needle = if (std.mem.indexOfScalar(u8, norm.items, 0)) |nul| norm.items[0..nul] else norm.items;
    return std.mem.indexOf(u8, haystack, needle) != null;
}

fn isCSpace(c: u8) bool {
    return c == ' ' or (c >= '\t' and c <= '\r');
}

// php's php_strip_tags_ex state machine: 0 is output, 1 inside an html tag,
// 2 inside php code, 3 inside <! (comments and doctype), 4 inside <!-- -->
pub fn stripTags(allocator: std.mem.Allocator, buf: []const u8, allow_in: ?[]const u8, allow_tag_spaces: bool, out: *std.ArrayListUnmanaged(u8)) !void {
    var allow_lower: ?[]u8 = null;
    defer if (allow_lower) |a| allocator.free(a);
    if (allow_in) |a| {
        allow_lower = try allocator.alloc(u8, a.len);
        for (a, 0..) |c, i| allow_lower.?[i] = toLowerAscii(c);
    }
    const allow = allow_lower;
    var tbuf: std.ArrayListUnmanaged(u8) = .empty;
    defer tbuf.deinit(allocator);
    const end = buf.len;
    // reads at the end see the c string's terminator
    const byteAt = struct {
        fn f(b: []const u8, i: usize) u8 {
            return if (i < b.len) b[i] else 0;
        }
    }.f;
    var p: usize = 0;
    var lc: u8 = 0;
    var br: i64 = 0;
    var depth: i64 = 0;
    var in_q: u8 = 0;
    var state: u8 = 0;
    var is_xml = false;
    while (p < end) {
        const c = buf[p];
        switch (state) {
            0 => switch (c) {
                0 => {},
                '<' => {
                    if (in_q != 0) {} else if (isCSpace(byteAt(buf, p + 1)) and !allow_tag_spaces) {
                        try out.append(allocator, c);
                    } else {
                        lc = '<';
                        state = 1;
                        if (allow != null) try tbuf.append(allocator, '<');
                    }
                },
                '>' => {
                    if (depth != 0) {
                        depth -= 1;
                    } else if (in_q == 0) try out.append(allocator, c);
                },
                else => try out.append(allocator, c),
            },
            1 => reg: {
                switch (c) {
                    0 => break :reg,
                    '<' => {
                        if (in_q != 0) break :reg;
                        if (!(isCSpace(byteAt(buf, p + 1)) and !allow_tag_spaces)) {
                            depth += 1;
                            break :reg;
                        }
                    },
                    '>' => {
                        if (depth != 0) {
                            depth -= 1;
                            break :reg;
                        }
                        if (in_q != 0) break :reg;
                        lc = '>';
                        if (is_xml and p >= 1 and buf[p - 1] == '-') break :reg;
                        in_q = 0;
                        state = 0;
                        is_xml = false;
                        if (allow) |set| {
                            try tbuf.append(allocator, '>');
                            if (try tagAllowed(allocator, tbuf.items, set)) try out.appendSlice(allocator, tbuf.items);
                            tbuf.clearRetainingCapacity();
                        }
                        break :reg;
                    },
                    '"', '\'' => {
                        if (p != 0 and (in_q == 0 or c == in_q)) in_q = if (in_q != 0) 0 else c;
                    },
                    '!' => if (p >= 1 and buf[p - 1] == '<') {
                        state = 3;
                        lc = c;
                        break :reg;
                    },
                    '?' => if (p >= 1 and buf[p - 1] == '<') {
                        br = 0;
                        state = 2;
                        break :reg;
                    },
                    else => {},
                }
                if (allow != null) try tbuf.append(allocator, c);
            },
            2 => switch (c) {
                '(' => if (lc != '"' and lc != '\'') {
                    lc = '(';
                    br += 1;
                },
                ')' => if (lc != '"' and lc != '\'') {
                    lc = ')';
                    br -= 1;
                },
                '>' => {
                    if (depth != 0) {
                        depth -= 1;
                    } else if (in_q == 0 and br == 0 and p >= 1 and lc != '"' and buf[p - 1] == '?') {
                        in_q = 0;
                        state = 0;
                        tbuf.clearRetainingCapacity();
                    }
                },
                '"', '\'' => if (p >= 1 and buf[p - 1] != '\\') {
                    if (lc == c) {
                        lc = 0;
                    } else if (lc != '\\') lc = c;
                    if (p != 0 and (in_q == 0 or c == in_q)) in_q = if (in_q != 0) 0 else c;
                },
                'l', 'L' => if (p > 4 and (buf[p - 1] == 'm' or buf[p - 1] == 'M') and (buf[p - 2] == 'x' or buf[p - 2] == 'X') and buf[p - 3] == '?' and buf[p - 4] == '<') {
                    // <?xml is markup, not php
                    state = 1;
                    is_xml = true;
                },
                else => {},
            },
            3 => switch (c) {
                '>' => {
                    if (depth != 0) {
                        depth -= 1;
                    } else if (in_q == 0) {
                        state = 0;
                        tbuf.clearRetainingCapacity();
                    }
                },
                '"', '\'' => if (p != 0 and buf[p - 1] != '\\' and (in_q == 0 or c == in_q)) {
                    in_q = if (in_q != 0) 0 else c;
                },
                '-' => if (p >= 2 and buf[p - 1] == '-' and buf[p - 2] == '!') {
                    state = 4;
                },
                'E', 'e' => if (p > 6 and std.ascii.eqlIgnoreCase(buf[p - 6 .. p], "doctyp")) {
                    // <!DOCTYPE is an html tag
                    state = 1;
                },
                else => {},
            },
            else => if (c == '>' and in_q == 0 and p >= 2 and buf[p - 1] == '-' and buf[p - 2] == '-') {
                in_q = 0;
                state = 0;
                tbuf.clearRetainingCapacity();
            },
        }
        p += 1;
    }
}

fn toLowerAscii(c: u8) u8 {
    return if (c >= 'A' and c <= 'Z') c + 32 else c;
}

// http_build_query: php_url_encode_hash_ex over the array, or over the
// properties of an object the calling scope can see
fn native_http_build_query(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = html.Params{ .ctx = ctx, .func = "http_build_query", .args = args };
    const data: Value = if (args.len > 0) args[0] else .null;
    if (data != .array and data != .object) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "http_build_query(): Argument #1 ($data) must be of type array, {s} given", .{data.valueName()});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    }
    const prefix = try p.string(1, "numeric_prefix", "");
    const sep_arg: ?[]const u8 = if (args.len > 2 and args[2] != .null) try p.string(2, "arg_separator", "") else null;
    const enc_type = try p.int(3, "encoding_type", 1);
    if (data == .object) if (ctx.vm.classes.get(data.object.class_name)) |cd| if (cd.is_enum) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "http_build_query(): Argument #1 ($data) must not be an enum, {s} given", .{ctx.vm.declaredClassName(data.object.class_name)});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    };
    if (data == .object) {
        try @import("filesystem.zig").deprecatedDocref(ctx, "Passing an object for argument #1 $data to http_build_query() is deprecated, call get_object_vars() first instead", .{});
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
    }
    var sep: []const u8 = sep_arg orelse (ctx.vm.ini_settings.get("arg_separator.output") orelse "&");
    if (sep.len == 0) sep = "&";
    var q = QueryBuilder{ .ctx = ctx, .sep = sep, .rfc3986 = enc_type == 2 };
    defer q.buf.deinit(ctx.allocator);
    defer q.visited.deinit(ctx.allocator);
    try q.encode(data, if (prefix.len > 0) prefix else null, null);
    const result = try q.buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}

const QueryBuilder = struct {
    ctx: *NativeContext,
    sep: []const u8,
    rfc3986: bool,
    buf: std.ArrayListUnmanaged(u8) = .empty,
    visited: std.ArrayListUnmanaged(usize) = .empty,

    fn encode(self: *QueryBuilder, container: Value, num_prefix: ?[]const u8, key_prefix: ?[]const u8) RuntimeError!void {
        const a = self.ctx.allocator;
        const id: usize = switch (container) {
            .array => |arr| @intFromPtr(arr),
            .object => |o| @intFromPtr(o),
            else => return,
        };
        // a container already being encoded is skipped, as php's recursion guard does
        for (self.visited.items) |v| if (v == id) return;
        // php_url_encode_hash_ex: very deep data could overflow the stack
        if (@import("../runtime/stack_limit.zig").overflowed()) {
            try self.ctx.vm.setPendingException("Error", "Maximum call stack size reached.");
            return error.RuntimeError;
        }
        try self.visited.append(a, id);
        defer _ = self.visited.pop();
        var owned: ?*PhpArray = null;
        const arr: *PhpArray = switch (container) {
            .array => |x| x,
            .object => |o| blk: {
                const r = try native_get_object_vars_for(self.ctx, o);
                owned = r;
                break :blk r;
            },
            else => unreachable,
        };
        defer if (owned) |o| self.ctx.vm.releaseUnheldArray(o);
        for (arr.entries.items) |entry| {
            const v = if (entry.ref) |r| r.* else entry.value;
            var idx_buf: [32]u8 = undefined;
            const is_str = entry.key == .string;
            const name: []const u8 = switch (entry.key) {
                .string => |k| k.bytes(),
                .int => |n| std.fmt.bufPrint(&idx_buf, "{d}", .{n}) catch unreachable,
            };
            const is_enum = v == .object and if (self.ctx.vm.classes.get(v.object.class_name)) |cd| cd.is_enum else false;
            if (v == .array or (v == .object and !is_enum)) {
                if (v == .object) {
                    try @import("filesystem.zig").deprecatedDocref(self.ctx, "object values within argument #1 $data to http_build_query() being interpreted as arrays is deprecated, instead the $data argument should be preprocessed with get_object_vars()", .{});
                    if (self.ctx.vm.pending_exception != null) return error.RuntimeError;
                }
                var new_prefix: std.ArrayListUnmanaged(u8) = .empty;
                defer new_prefix.deinit(a);
                if (is_str) {
                    if (key_prefix) |kp| try new_prefix.appendSlice(a, kp);
                    try appendUrlEncodedMode(&new_prefix, a, name, self.rfc3986);
                    try new_prefix.appendSlice(a, if (key_prefix != null) "%5D%5B" else "%5B");
                } else {
                    if (key_prefix) |kp| try new_prefix.appendSlice(a, kp);
                    if (num_prefix) |np| try new_prefix.appendSlice(a, np);
                    try new_prefix.appendSlice(a, name);
                    try new_prefix.appendSlice(a, if (key_prefix != null) "%5D%5B" else "%5B");
                }
                try self.encode(v, null, new_prefix.items);
                continue;
            }
            if (v == .null or v == .resource) continue;
            if (self.buf.items.len > 0) try self.buf.appendSlice(a, self.sep);
            if (key_prefix) |kp| try self.buf.appendSlice(a, kp);
            if (is_str) {
                try appendUrlEncodedMode(&self.buf, a, name, self.rfc3986);
            } else {
                if (num_prefix) |np| try self.buf.appendSlice(a, np);
                try self.buf.appendSlice(a, name);
            }
            if (key_prefix != null) try self.buf.appendSlice(a, "%5D");
            try self.buf.append(a, '=');
            var scalar = v;
            if (is_enum) {
                const cd = self.ctx.vm.classes.get(v.object.class_name).?;
                if (cd.backed_type == .none) {
                    const msg = try std.fmt.allocPrint(a, "Unbacked enum {s} cannot be converted to a string", .{self.ctx.vm.declaredClassName(v.object.class_name)});
                    defer a.free(msg);
                    try self.ctx.vm.setPendingException("ValueError", msg);
                    return error.RuntimeError;
                }
                scalar = v.object.get("value");
            }
            switch (scalar) {
                .string => |str| try appendUrlEncodedMode(&self.buf, a, str.bytes(), self.rfc3986),
                .bool => |b| try self.buf.append(a, if (b) '1' else '0'),
                else => {
                    var tmp = std.ArrayListUnmanaged(u8).empty;
                    defer tmp.deinit(a);
                    try scalar.format(&tmp, a);
                    try appendUrlEncodedMode(&self.buf, a, tmp.items, self.rfc3986);
                },
            }
        }
    }
};

// the properties of o the calling scope can see, as get_object_vars lists them
fn native_get_object_vars_for(ctx: *NativeContext, o: *PhpObject) RuntimeError!*PhpArray {
    const r = try @import("types.zig").getObjectVars(ctx, o);
    return r;
}


fn appendUrlEncodedMode(buf: *std.ArrayListUnmanaged(u8), a: std.mem.Allocator, s: []const u8, rfc3986: bool) !void {
    for (s) |c| {
        if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c == '.' or (c == '~' and rfc3986)) {
            try buf.append(a, c);
        } else if (c == ' ' and !rfc3986) {
            try buf.append(a, '+');
        } else {
            try buf.append(a, '%');
            const hex = "0123456789ABCDEF";
            try buf.append(a, hex[c >> 4]);
            try buf.append(a, hex[c & 0xf]);
        }
    }
}

fn native_qp_decode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.literal("");
    const s = args[0].string.bytes();
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '=' and i + 2 < s.len) {
            if (s[i + 1] == '\r' or s[i + 1] == '\n') {
                i += 2;
                if (i < s.len and s[i] == '\n') i += 1;
                continue;
            }
            const hi = std.fmt.charToDigit(s[i + 1], 16) catch {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            const lo = std.fmt.charToDigit(s[i + 2], 16) catch {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            try buf.append(ctx.allocator, hi * 16 + lo);
            i += 3;
        } else {
            try buf.append(ctx.allocator, s[i]);
            i += 1;
        }
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, result));
}

fn native_parse_url(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const url = url_parse.parse(args[0].string.bytes()) orelse return NativeResult.scalar(.{ .bool = false });
    const key: i64 = if (args.len >= 2 and args[1] == .int) args[1].int else -1;

    if (key > -1) {
        const part: ?[]const u8 = switch (key) {
            0 => url.scheme,
            1 => url.host,
            2 => return if (url.has_port) NativeResult.scalar(.{ .int = url.port }) else NativeResult.scalar(.null),
            3 => url.user,
            4 => url.pass,
            5 => url.path,
            6 => url.query,
            7 => url.fragment,
            else => {
                const msg = try std.fmt.allocPrint(ctx.allocator, "parse_url(): Argument #2 ($component) must be a valid URL component identifier, {d} given", .{key});
                defer ctx.allocator.free(msg);
                try ctx.vm.setPendingException("ValueError", msg);
                return error.RuntimeError;
            },
        };
        const bytes = part orelse return NativeResult.scalar(.null);
        const copy = try ctx.allocator.dupe(u8, bytes);
        url_parse.replaceControlChars(copy);
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, copy));
    }

    var arr = try ctx.createArray();
    if (url.scheme) |s| try setUrlComponent(ctx, arr, "scheme", s);
    if (url.host) |h| try setUrlComponent(ctx, arr, "host", h);
    if (url.has_port) try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("port") }, .{ .int = url.port });
    if (url.user) |u| try setUrlComponent(ctx, arr, "user", u);
    if (url.pass) |p| try setUrlComponent(ctx, arr, "pass", p);
    if (url.path) |p| try setUrlComponent(ctx, arr, "path", p);
    if (url.query) |q| try setUrlComponent(ctx, arr, "query", q);
    if (url.fragment) |f| try setUrlComponent(ctx, arr, "fragment", f);
    return NativeResult.borrowed(.{ .array = arr });
}

pub fn urlDecodeSlice(ctx: *NativeContext, s: []const u8) !Value.String {
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '%' and i + 2 < s.len) {
            const hi = hexVal(s[i + 1]) orelse {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            const lo = hexVal(s[i + 2]) orelse {
                try buf.append(ctx.allocator, s[i]);
                i += 1;
                continue;
            };
            try buf.append(ctx.allocator, (hi << 4) | lo);
            i += 3;
        } else if (s[i] == '+') {
            try buf.append(ctx.allocator, ' ');
            i += 1;
        } else {
            try buf.append(ctx.allocator, s[i]);
            i += 1;
        }
    }
    const result = try buf.toOwnedSlice(ctx.allocator);
    return Value.String.adopt(ctx.allocator, result);
}

fn native_parse_str(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.null);
    const s = args[0].string.bytes();
    if (std.mem.indexOfScalar(u8, s, 0) != null) {
        try ctx.vm.setPendingException("ValueError", "parse_str(): Argument #1 ($string) must not contain any null bytes");
        return error.RuntimeError;
    }

    const arr = try ctx.createArray();
    // php_default_treat_data splits at any character of arg_separator.input
    const separators = ctx.vm.ini_settings.get("arg_separator.input") orelse @import("../ini_config.zig").get("arg_separator.input") orelse "&";
    var rest = s;
    while (rest.len > 0) {
        var pair: []const u8 = undefined;
        if (std.mem.indexOfAny(u8, rest, separators)) |pos| {
            pair = rest[0..pos];
            rest = rest[pos + 1 ..];
        } else {
            pair = rest;
            rest = rest[rest.len..];
        }
        if (pair.len == 0) continue;

        var key: []const u8 = undefined;
        var val: []const u8 = "";
        if (std.mem.indexOf(u8, pair, "=")) |eq| {
            key = pair[0..eq];
            val = pair[eq + 1 ..];
        } else {
            key = pair;
        }

        const decoded_key = try urlDecodeSlice(ctx, key);
        defer decoded_key.release();
        const decoded_val = try urlDecodeSlice(ctx, val);
        defer decoded_val.release();
        try insertParsedKey(ctx, arr, decoded_key.bytes(), .{ .string = decoded_val });
    }
    if (args.len >= 2) {
        ctx.setCallerVar(1, args.len, .{ .array = arr });
    }
    return NativeResult.scalar(.null);
}

// PHP coerces invalid PHP-variable chars in the base part of parse_str keys
// (the bit before the first '[') to underscores: space, '.', '['. The chars
// inside brackets are kept as-is.
fn sanitizeParseStrKey(ctx: *NativeContext, name: []const u8) !Value.String {
    var needs_fix = false;
    for (name) |c| {
        if (c == ' ' or c == '.' or c == '[') {
            needs_fix = true;
            break;
        }
    }
    if (!needs_fix) return Value.String.create(ctx.allocator, name);
    const buf = try ctx.allocator.alloc(u8, name.len);
    for (name, 0..) |c, i| {
        buf[i] = if (c == ' ' or c == '.' or c == '[') '_' else c;
    }
    return Value.String.adopt(ctx.allocator, buf);
}

pub fn insertParsedKey(ctx: *NativeContext, root: *PhpArray, key_in: []const u8, value: Value) !void {
    // php_register_variable_ex ignores leading spaces in the name, and a
    // name that is then empty
    const key = std.mem.trimStart(u8, key_in, " ");
    if (key.len == 0) return;
    // split "a[b][c]" -> base="a", segs=["b","c"]. an empty segment "[]" means append.
    const open = std.mem.indexOfScalar(u8, key, '[');
    const raw_base = if (open) |o| key[0..o] else key;
    // PHP drops keys with empty base name when bracket segments follow (e.g. "[a]=1")
    if (raw_base.len == 0 and open != null) return;
    // php_register_variable_ex: a first `[` without its `]` is no index; it
    // and every later `[` become `_` in a plain name
    if (open) |o| if (std.mem.indexOfScalarPos(u8, key, o + 1, ']') == null) {
        const plain = try sanitizeParseStrKey(ctx, key);
        defer plain.release();
        try setParsedEntry(ctx, root, .{ .string = plain }, value);
        return;
    };
    const base_name = try sanitizeParseStrKey(ctx, raw_base);
    defer base_name.release();
    if (open == null) {
        try setParsedEntry(ctx, root, .{ .string = base_name }, value);
        return;
    }
    var segments: [16][]const u8 = undefined;
    var seg_count: usize = 0;
    var pos: usize = open.?;
    while (pos < key.len and seg_count < segments.len) {
        if (key[pos] != '[') break;
        const close = std.mem.indexOfScalarPos(u8, key, pos + 1, ']') orelse break;
        segments[seg_count] = key[pos + 1 .. close];
        seg_count += 1;
        pos = close + 1;
    }

    const base_key: PhpArray.Key = .{ .string = base_name };
    var current_arr: *PhpArray = root;
    var current_key: PhpArray.Key = base_key;
    var i: usize = 0;
    while (i < seg_count) : (i += 1) {
        const cur_v = current_arr.get(current_key);
        const next_arr: *PhpArray = blk: {
            if (cur_v == .array) break :blk cur_v.array;
            const new_a = try ctx.createArray();
            try setParsedEntry(ctx, current_arr, current_key, .{ .array = new_a });
            break :blk new_a;
        };
        const seg = segments[i];
        if (seg.len == 0) {
            // append: next_arr.append decides the int key
            current_arr = next_arr;
            // pre-compute next int key
            var max_int: i64 = -1;
            for (next_arr.entries.items) |e| {
                if (e.key == .int and e.key.int > max_int) max_int = e.key.int;
            }
            current_key = .{ .int = max_int + 1 };
        } else {
            current_arr = next_arr;
            if (std.fmt.parseInt(i64, seg, 10)) |n| {
                current_key = .{ .int = n };
            } else |_| {
                current_key = .{ .string = Value.String.borrowed(seg) };
            }
        }
    }
    try setParsedEntry(ctx, current_arr, current_key, value);
}

fn native_levenshtein(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .int = -1 });
    const s1 = args[0].string.bytes();
    const s2 = args[1].string.bytes();

    // PHP 8 lifted the historical 255-char cap; computes regardless of length.
    if (s1.len == 0) return NativeResult.scalar(.{ .int = @intCast(s2.len) });
    if (s2.len == 0) return NativeResult.scalar(.{ .int = @intCast(s1.len) });

    const cost_ins: i64 = if (args.len >= 3) Value.toInt(args[2]) else 1;
    const cost_rep: i64 = if (args.len >= 4) Value.toInt(args[3]) else 1;
    const cost_del: i64 = if (args.len >= 5) Value.toInt(args[4]) else 1;

    const rows = s1.len + 1;
    const cols = s2.len + 1;
    var prev = try ctx.allocator.alloc(i64, cols);
    defer ctx.allocator.free(prev);
    var curr = try ctx.allocator.alloc(i64, cols);
    defer ctx.allocator.free(curr);

    for (0..cols) |j| prev[j] = @as(i64, @intCast(j)) * cost_ins;

    for (0..s1.len) |i| {
        curr[0] = @as(i64, @intCast(i + 1)) * cost_del;
        for (0..s2.len) |j| {
            if (s1[i] == s2[j]) {
                curr[j + 1] = prev[j];
            } else {
                const ins = curr[j] + cost_ins;
                const del = prev[j + 1] + cost_del;
                const rep = prev[j] + cost_rep;
                curr[j + 1] = @min(ins, @min(del, rep));
            }
        }
        const tmp = prev;
        prev = curr;
        curr = tmp;
    }

    _ = rows;
    return NativeResult.scalar(.{ .int = prev[s2.len] });
}

fn similarTextImpl(s1: []const u8, s2: []const u8, longest: *i64) void {
    var max_len: i64 = 0;
    var best_s1: usize = 0;
    var best_s2: usize = 0;

    for (0..s1.len) |i| {
        for (0..s2.len) |j| {
            var l: usize = 0;
            while (i + l < s1.len and j + l < s2.len and s1[i + l] == s2[j + l]) l += 1;
            if (@as(i64, @intCast(l)) > max_len) {
                max_len = @intCast(l);
                best_s1 = i;
                best_s2 = j;
            }
        }
    }

    longest.* += max_len;
    if (max_len > 0) {
        if (best_s1 > 0 and best_s2 > 0) {
            similarTextImpl(s1[0..best_s1], s2[0..best_s2], longest);
        }
        const end1 = best_s1 + @as(usize, @intCast(max_len));
        const end2 = best_s2 + @as(usize, @intCast(max_len));
        if (end1 < s1.len and end2 < s2.len) {
            similarTextImpl(s1[end1..], s2[end2..], longest);
        }
    }
}

fn native_similar_text(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .int = 0 });
    const s1 = args[0].string.bytes();
    const s2 = args[1].string.bytes();

    var matching: i64 = 0;
    similarTextImpl(s1, s2, &matching);

    if (args.len >= 3) {
        const total: f64 = @floatFromInt(s1.len + s2.len);
        const pct: f64 = if (total > 0) @as(f64, @floatFromInt(matching * 2)) * 100.0 / total else 0.0;
        ctx.setCallerVar(2, args.len, .{ .float = pct });
    }

    return NativeResult.scalar(.{ .int = matching });
}

fn spanResolveRange(slen: i64, args: []const Value) struct { start: usize, end: usize } {
    var s_off: i64 = if (args.len >= 3) Value.toInt(args[2]) else 0;
    if (s_off < 0) s_off = @max(0, slen + s_off);
    if (s_off > slen) s_off = slen;
    const has_len = args.len >= 4 and args[3] != .null;
    var l_val: i64 = if (has_len) Value.toInt(args[3]) else slen - s_off;
    if (l_val < 0) l_val = @max(0, slen - s_off + l_val);
    var end_i: i64 = s_off + l_val;
    if (end_i > slen) end_i = slen;
    return .{ .start = @intCast(s_off), .end = @intCast(end_i) };
}

fn native_strcspn(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .int = 0 });
    const s = args[0].string.bytes();
    const chars = args[1].string.bytes();
    const r = spanResolveRange(@intCast(s.len), args);

    for (r.start..r.end) |i| {
        for (chars) |c| {
            if (s[i] == c) return NativeResult.scalar(.{ .int = @intCast(i - r.start) });
        }
    }
    return NativeResult.scalar(.{ .int = @intCast(r.end - r.start) });
}

fn native_strspn(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .int = 0 });
    const s = args[0].string.bytes();
    const chars = args[1].string.bytes();
    const r = spanResolveRange(@intCast(s.len), args);

    for (r.start..r.end) |i| {
        var found = false;
        for (chars) |c| {
            if (s[i] == c) {
                found = true;
                break;
            }
        }
        if (!found) return NativeResult.scalar(.{ .int = @intCast(i - r.start) });
    }
    return NativeResult.scalar(.{ .int = @intCast(r.end - r.start) });
}










fn setParsedEntry(ctx: *NativeContext, array: *PhpArray, key: PhpArray.Key, value: Value) !void {
    if (key == .string) {
        const owned = try Value.String.create(ctx.allocator, key.string.bytes());
        defer owned.release();
        try ctx.vm.arraySetOwned(array, .{ .string = owned }, value);
    } else {
        try ctx.vm.arraySetOwned(array, key, value);
    }
}

fn setUrlComponent(ctx: *NativeContext, array: *PhpArray, comptime name: []const u8, bytes: []const u8) !void {
    const copy = try ctx.allocator.dupe(u8, bytes);
    url_parse.replaceControlChars(copy);
    const value = try Value.String.adopt(ctx.allocator, copy);
    defer value.release();
    try array.set(ctx.allocator, .{ .string = Value.String.borrowed(name) }, .{ .string = value });
}
