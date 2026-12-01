// zend.multibyte's script filter (zend_language_scanner.l with mbstring's
// encodings): a script's encoding is found from its byte order mark or its
// NUL bytes (zend.detect_unicode) or zend.script_encoding, and the script is
// converted as zend_multibyte_set_filter decides: to the internal encoding
// when the lexer can read that one, else to UTF-8 with its string literals
// converted on to the internal encoding (the scanner's output filter)
const std = @import("std");
const mbfl = @import("../stdlib/mbstring/mbfl.zig");
const encodings = @import("../stdlib/mbstring/encodings.zig");

pub const Encoding = *const mbfl.Encoding;

// zend_multibyte_check_lexer_compatibility (mbstring's checker): an
// encoding whose bytes in the ascii range are always ascii
fn lexerCompatible(e: Encoding) bool {
    return e.flag & mbfl.ENCTYPE_GL_UNSAFE == 0;
}

// set at startup from the ini, like CG(script_encoding_list) and
// CG(detect_unicode)
pub var script_encoding: ?Encoding = null;
pub var detect_unicode: bool = true;
pub var internal_encoding: ?Encoding = null;

fn internal() Encoding {
    return internal_encoding orelse encodings.utf_8;
}

// how the literals of the script just filtered are converted (php's
// LANG_SCNG(output_filter)), for the compile that follows; taken by it
pub const LiteralFilter = struct { from: Encoding, to: Encoding };
pub threadlocal var literal_encoding: ?LiteralFilter = null;

// the literal filter of the script being compiled
pub threadlocal var active_literal_encoding: ?LiteralFilter = null;

pub fn takeLiteralEncoding() ?LiteralFilter {
    defer literal_encoding = null;
    return literal_encoding;
}

// the script as it was before the input filter converted it, which
// zend_get_scanned_file_offset maps offsets back into; set by filterScript,
// taken (and freed) by the compile that follows
pub const Original = struct { bytes: []u8, from: Encoding, to: Encoding, allocator: std.mem.Allocator };
pub threadlocal var filtered_original: ?Original = null;
pub threadlocal var active_original: ?Original = null;

pub fn takeOriginal() ?Original {
    defer filtered_original = null;
    return filtered_original;
}

pub fn freeOriginal(o: ?Original) void {
    if (o) |x| x.allocator.free(x.bytes);
}

// zend_get_scanned_file_offset: the offset in the unfiltered script whose
// prefix filters to `offset` bytes
pub fn originalOffset(offset_in: usize) usize {
    const o = active_original orelse return offset_in;
    const target = offset_in;
    var offset = @min(offset_in, o.bytes.len);
    var steps: usize = 0;
    while (steps <= o.bytes.len + 1) : (steps += 1) {
        const converted = convert(o.allocator, o.bytes[0..offset], o.from, o.to) catch return offset_in;
        const length = converted.len;
        o.allocator.free(converted);
        if (length == target) return offset;
        if (length > target) {
            if (offset == 0) return offset_in;
            offset -= 1;
        } else {
            if (offset >= o.bytes.len) return offset_in;
            offset += 1;
        }
    }
    return offset_in;
}

fn keepOriginal(allocator: std.mem.Allocator, script: []const u8, from: Encoding, to: Encoding) !void {
    freeOriginal(filtered_original);
    filtered_original = .{ .bytes = try allocator.dupe(u8, script), .from = from, .to = to, .allocator = allocator };
}

// a string literal's text as the output filter gives it
pub fn convertLiteral(allocator: std.mem.Allocator, text: []const u8, filter: LiteralFilter) ![]u8 {
    return convert(allocator, text, filter.from, filter.to);
}

// a name in zend.script_encoding mbstring doesn't know, which php warns
// about at startup
pub var invalid_script_encoding: ?[]const u8 = null;

// the ini settings the filter reads: zend.script_encoding (a list, as
// php_mb_parse_encoding_list reads it; the first entry is used),
// zend.detect_unicode, and the internal encoding mbstring starts with
// (mbstring.internal_encoding, internal_encoding, default_charset; UTF-8
// for a name it doesn't know)
pub fn configure(get: *const fn ([]const u8) ?[]const u8) void {
    if (get("zend.detect_unicode")) |v| detect_unicode = iniTrue(v);
    const name = blk: {
        for ([_][]const u8{ "mbstring.internal_encoding", "internal_encoding", "default_charset" }) |n| {
            if (get(n)) |v| if (v.len > 0) break :blk v;
        }
        break :blk "UTF-8";
    };
    internal_encoding = encodings.byName(name) orelse encodings.utf_8;
    script_encoding = null;
    invalid_script_encoding = null;
    const raw = get("zend.script_encoding") orelse return;
    var list = raw;
    if (list.len > 2 and list[0] == '"' and list[list.len - 1] == '"') list = list[1 .. list.len - 1];
    var names = std.mem.splitScalar(u8, list, ',');
    var first: ?Encoding = null;
    while (names.next()) |entry| {
        const item = std.mem.trim(u8, entry, " \t");
        if (item.len == 0 and list.len == 0) break;
        if (std.ascii.eqlIgnoreCase(item, "auto")) continue;
        const e = encodings.byName(item) orelse {
            invalid_script_encoding = item;
            return;
        };
        if (first == null) first = e;
    }
    script_encoding = first;
}

// an id for the compile cache's key
pub fn cacheId(e: ?Encoding) u8 {
    const x = e orelse return 0;
    return @intCast(@intFromEnum(x.no_encoding) + 2);
}

fn iniTrue(v: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(v, "true") or std.ascii.eqlIgnoreCase(v, "yes") or std.ascii.eqlIgnoreCase(v, "on")) return true;
    return (std.fmt.parseInt(i64, std.mem.trim(u8, v, " "), 10) catch 0) != 0;
}

// mbstring's name lookup: the canonical names, mime names and aliases, in
// any case
pub fn knownEncoding(name: []const u8) bool {
    return encodings.byName(name) != null;
}

const bom_utf32be = "\x00\x00\xfe\xff";
const bom_utf32le = "\xff\xfe\x00\x00";
const bom_utf16be = "\xfe\xff";
const bom_utf16le = "\xff\xfe";
const bom_utf8 = "\xef\xbb\xbf";

const Detected = struct { encoding: Encoding, bom: usize };

// zend_multibyte_detect_unicode
fn detectUnicode(script: []const u8) ?Detected {
    if (script.len < bom_utf32le.len) return null;
    const boms = [_]struct { []const u8, Encoding }{
        .{ bom_utf32be, encodings.utf_32be }, .{ bom_utf32le, encodings.utf_32le }, .{ bom_utf16be, encodings.utf_16be }, .{ bom_utf16le, encodings.utf_16le }, .{ bom_utf8, encodings.utf_8 },
    };
    for (boms) |b| if (std.mem.startsWith(u8, script, b[0])) return .{ .encoding = b[1], .bom = b[0].len };
    const nul = std.mem.indexOfScalar(u8, script, 0) orelse return null;
    if (haltCompilerBefore(script, nul)) return null;
    return .{ .encoding = detectUtfEncoding(script), .bom = 0 };
}

// a NUL byte after `__HALT_COMPILER();` is the script's data, not a wide
// character
fn haltCompilerBefore(script: []const u8, nul: usize) bool {
    var pos: usize = 0;
    while (nul - pos >= "__HALT_COMPILER();".len) {
        const underscore = std.mem.indexOfScalarPos(u8, script[0..nul], pos, '_') orelse return false;
        pos = underscore + 1;
        if (!std.ascii.startsWithIgnoreCase(script[pos..], "_HALT_COMPILER")) continue;
        var p = pos + "_HALT_COMPILER".len;
        p = skipSpace(script, p);
        if (p >= script.len or script[p] != '(') continue;
        p = skipSpace(script, p + 1);
        if (p >= script.len or script[p] != ')') continue;
        p = skipSpace(script, p + 1);
        if (p < script.len and script[p] == ';') return true;
    }
    return false;
}

fn skipSpace(script: []const u8, from: usize) usize {
    var p = from;
    while (p < script.len and (script[p] == ' ' or script[p] == '\t' or script[p] == '\r' or script[p] == '\n')) p += 1;
    return p;
}

// zend_multibyte_detect_utf_encoding
fn detectUtfEncoding(script: []const u8) Encoding {
    var wchar_size: usize = 2;
    var offset: usize = 0;
    while (offset < script.len and script.len - offset > 2) {
        const at = std.mem.indexOfScalar(u8, script[offset .. script.len - 2], 0) orelse break;
        const p = offset + at;
        if (script[p + 1] == 0 and script[p + 2] == 0) {
            wchar_size = 4;
            break;
        }
        offset = p + 4;
    }
    var le = false;
    offset = 0;
    while (script.len - offset >= wchar_size) {
        const first = script[offset];
        const last = script[offset + wchar_size - 1];
        if (first == 0 and last != 0) {
            le = false;
            break;
        } else if (first != 0 and last == 0) {
            le = true;
            break;
        }
        offset += wchar_size;
    }
    if (wchar_size == 2) return if (le) encodings.utf_16le else encodings.utf_16be;
    return if (le) encodings.utf_32le else encodings.utf_32be;
}

// the script as the lexer reads it, or null when it is read as it is
// (zend_multibyte_set_filter's input filter)
pub fn filterScript(allocator: std.mem.Allocator, source: []const u8) !?[]u8 {
    var script = source;
    var encoding: ?Encoding = null;
    if (detect_unicode) if (detectUnicode(script)) |d| {
        encoding = d.encoding;
        script = script[d.bom..];
    };
    // a declare(encoding=...) opening the script names its encoding from
    // there on (the scanner filters the rest again)
    if (declaredEncoding(script)) |declared| encoding = declared;
    if (encoding == null) encoding = script_encoding;
    const from = encoding orelse return null;
    const unchanged = if (script.len == source.len) null else try allocator.dupe(u8, script);
    const to = internal();
    if (from == to) {
        if (lexerCompatible(from)) return unchanged;
        // lexed through UTF-8, its literals converted back
        if (unchanged) |u| allocator.free(u);
        literal_encoding = .{ .from = encodings.utf_8, .to = from };
        try keepOriginal(allocator, script, from, encodings.utf_8);
        return try convert(allocator, script, from, encodings.utf_8);
    }
    if (lexerCompatible(to)) {
        if (unchanged) |u| allocator.free(u);
        try keepOriginal(allocator, script, from, to);
        return try convert(allocator, script, from, to);
    }
    if (lexerCompatible(from)) {
        literal_encoding = .{ .from = from, .to = to };
        return unchanged;
    }
    if (unchanged) |u| allocator.free(u);
    literal_encoding = .{ .from = encodings.utf_8, .to = to };
    try keepOriginal(allocator, script, from, encodings.utf_8);
    return try convert(allocator, script, from, encodings.utf_8);
}

// the encoding a `declare(encoding='...')` at the start of the script names
fn declaredEncoding(script: []const u8) ?Encoding {
    var p: usize = 0;
    if (std.mem.startsWith(u8, script, "#!")) p = (std.mem.indexOfScalar(u8, script, '\n') orelse return null) + 1;
    if (!std.ascii.startsWithIgnoreCase(script[p..], "<?php")) return null;
    p += 5;
    p = skipSpace(script, p);
    if (!std.ascii.startsWithIgnoreCase(script[p..], "declare")) return null;
    p = skipSpace(script, p + 7);
    if (p >= script.len or script[p] != '(') return null;
    p = skipSpace(script, p + 1);
    if (!std.ascii.startsWithIgnoreCase(script[p..], "encoding")) return null;
    p = skipSpace(script, p + 8);
    if (p >= script.len or script[p] != '=') return null;
    p = skipSpace(script, p + 1);
    if (p >= script.len or (script[p] != '\'' and script[p] != '"')) return null;
    const quote = script[p];
    const end = std.mem.indexOfScalarPos(u8, script, p + 1, quote) orelse return null;
    const name = script[p + 1 .. end];
    return encodings.byName(name);
}

// php_mb_zend_encoding_converter: mb_fast_convert with the default
// substitute, '?'
fn convert(allocator: std.mem.Allocator, input: []const u8, from: Encoding, to: Encoding) ![]u8 {
    return encodings.convert(allocator, input, from, to, '?', mbfl.ILLEGAL_MODE_CHAR, null);
}

test "a byte order mark names the script's encoding and goes" {
    const a = std.testing.allocator;
    script_encoding = null;
    internal_encoding = encodings.iso8859_1;
    defer internal_encoding = null;
    // the unfiltered script is kept for the compile that would follow
    defer freeOriginal(takeOriginal());
    const utf8 = (try filterScript(a, "\xef\xbb\xbf<?php echo 1;")).?;
    defer a.free(utf8);
    try std.testing.expectEqualStrings("<?php echo 1;", utf8);
    const utf16 = (try filterScript(a, "\xff\xfe<\x00?\x00\xe9\x00\n")).?;
    defer a.free(utf16);
    try std.testing.expectEqualStrings("<?\xe9?", utf16);
    try std.testing.expect((try filterScript(a, "<?php echo 1;")) == null);
}
