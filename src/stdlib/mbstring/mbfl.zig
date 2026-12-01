// the core of php's libmbfl (mbfl_encoding.h, mbfl_consts.h, mbfl_convert.c):
// the encoding descriptor every filter fills in, and the output buffer the
// wchar-to-bytes converters write into. a php to_wchar function reads bytes
// into a buffer of code points (MBFL_BAD_INPUT for bytes it can't decode);
// a from_wchar function encodes code points into a ConvertBuf, reporting what
// the target can't represent through `illegal` (mb_illegal_output)
const std = @import("std");
pub const Allocator = std.mem.Allocator;
pub const Error = Allocator.Error;

// MBFL_BAD_INPUT is (-1) stored in a uint32_t
pub const BAD_INPUT: u32 = 0xFFFF_FFFF;

pub const ENCTYPE_SBCS: u32 = 0x00000001;
pub const ENCTYPE_WCS2: u32 = 0x00000002;
pub const ENCTYPE_WCS4: u32 = 0x00000004;
pub const ENCTYPE_GL_UNSAFE: u32 = 0x00004000;

pub const WCSPLANE_UCS2MAX: u32 = 0x00010000;
pub const WCSPLANE_UTF32MAX: u32 = 0x00110000;
pub const WCSPLANE_SUPMIN: u32 = 0x00010000;
pub const WCSPLANE_SUPMAX: u32 = 0x00200000;

pub const ILLEGAL_MODE_NONE: u32 = 0;
pub const ILLEGAL_MODE_CHAR: u32 = 1;
pub const ILLEGAL_MODE_LONG: u32 = 2;
pub const ILLEGAL_MODE_ENTITY: u32 = 3;
// internal only: an invalid utf-8 byte marks errors so they never match text
pub const ILLEGAL_MODE_BADUTF8: u32 = 4;

// MBSTRING_MIN_WCHAR_BUFSIZE: a to_wchar function may emit this many code
// points for one step, so callers pass buffers at least this long
pub const MIN_WCHAR_BUFSIZE = 5;

pub const NoEncoding = enum(i32) {
    invalid = -1,
    pass,
    wchar,
    base64,
    uuencode,
    html_ent,
    qprint,
    @"7bit",
    @"8bit",
    charset_min,
    ucs4,
    ucs4be,
    ucs4le,
    ucs2,
    ucs2be,
    ucs2le,
    utf32,
    utf32be,
    utf32le,
    utf16,
    utf16be,
    utf16le,
    utf8,
    utf8_docomo,
    utf8_kddi_a,
    utf8_kddi_b,
    utf8_sb,
    utf7,
    utf7imap,
    ascii,
    euc_jp,
    eucjp2004,
    sjis,
    eucjp_win,
    sjis_docomo,
    sjis_kddi,
    sjis_sb,
    sjis_mac,
    sjis2004,
    cp932,
    sjiswin,
    cp51932,
    jis,
    @"2022jp",
    @"2022jp_2004",
    @"2022jp_kddi",
    @"2022jpms",
    gb18030,
    gb18030_2022,
    cp1252,
    cp1254,
    @"8859_1",
    @"8859_2",
    @"8859_3",
    @"8859_4",
    @"8859_5",
    @"8859_6",
    @"8859_7",
    @"8859_8",
    @"8859_9",
    @"8859_10",
    @"8859_13",
    @"8859_14",
    @"8859_15",
    euc_cn,
    cp936,
    euc_tw,
    big5,
    cp950,
    euc_kr,
    @"2022kr",
    uhc,
    hz,
    cp1251,
    cp866,
    koi8r,
    koi8u,
    @"8859_16",
    armscii8,
    cp850,
    cp50220,
    cp50221,
    cp50222,
    charset_max,
};

// php: size_t to_wchar(unsigned char **in, size_t *in_len, uint32_t *buf,
// size_t bufsize, unsigned int *state). `in` is advanced past what was
// consumed; the return value is how many code points were written to `out`
pub const ToWcharFn = *const fn (in: *[]const u8, out: []u32, state: *u32) usize;
// php: void from_wchar(uint32_t *in, size_t in_len, mb_convert_buf *buf, bool end)
pub const FromWcharFn = *const fn (in: []const u32, buf: *ConvertBuf, end: bool) Error!void;
pub const CheckFn = *const fn (in: []const u8) bool;
// php: zend_string* cut(unsigned char *str, size_t from, size_t len, unsigned char *end),
// with `str` the whole string (str[0..] up to php's `end`)
pub const CutFn = *const fn (allocator: Allocator, str: []const u8, from: usize, len: usize) Error![]u8;

pub const Encoding = struct {
    no_encoding: NoEncoding,
    name: []const u8,
    mime_name: ?[]const u8,
    aliases: []const []const u8,
    mblen_table: ?*const [256]u8,
    flag: u32,
    to_wchar: ?ToWcharFn,
    from_wchar: ?FromWcharFn,
    check: ?CheckFn = null,
    cut: ?CutFn = null,
};

// mb_convert_buf: php grows a zend_string; here an array list. MB_CONVERT_BUF_ENSURE
// only reserves room, so ports drop it; mb_convert_buf_add* become add*
pub const ConvertBuf = struct {
    allocator: Allocator,
    bytes: std.ArrayListUnmanaged(u8) = .empty,
    state: u32 = 0,
    errors: u32 = 0,
    replacement_char: u32,
    error_mode: u32,

    // mb_convert_buf_init
    pub fn init(allocator: Allocator, initsize: usize, repl_char: u32, err_mode: u32) Error!ConvertBuf {
        var b = ConvertBuf{ .allocator = allocator, .replacement_char = repl_char, .error_mode = err_mode };
        try b.bytes.ensureTotalCapacity(allocator, @max(initsize, 1));
        return b;
    }

    pub fn deinit(self: *ConvertBuf) void {
        self.bytes.deinit(self.allocator);
    }

    pub inline fn add(self: *ConvertBuf, c: anytype) Error!void {
        try self.bytes.append(self.allocator, @truncate(@as(u32, @intCast(c))));
    }

    pub inline fn add2(self: *ConvertBuf, c1: anytype, c2: anytype) Error!void {
        try self.bytes.appendSlice(self.allocator, &.{ @truncate(@as(u32, @intCast(c1))), @truncate(@as(u32, @intCast(c2))) });
    }

    pub inline fn add3(self: *ConvertBuf, c1: anytype, c2: anytype, c3: anytype) Error!void {
        try self.bytes.appendSlice(self.allocator, &.{ @truncate(@as(u32, @intCast(c1))), @truncate(@as(u32, @intCast(c2))), @truncate(@as(u32, @intCast(c3))) });
    }

    pub inline fn add4(self: *ConvertBuf, c1: anytype, c2: anytype, c3: anytype, c4: anytype) Error!void {
        try self.bytes.appendSlice(self.allocator, &.{ @truncate(@as(u32, @intCast(c1))), @truncate(@as(u32, @intCast(c2))), @truncate(@as(u32, @intCast(c3))), @truncate(@as(u32, @intCast(c4))) });
    }

    // mb_convert_buf_appends / mb_convert_buf_appendn
    pub inline fn appends(self: *ConvertBuf, s: []const u8) Error!void {
        try self.bytes.appendSlice(self.allocator, s);
    }

    // mb_convert_buf_len
    pub inline fn len(self: *const ConvertBuf) usize {
        return self.bytes.items.len;
    }

    // mb_convert_buf_reset: drops output back to `n` bytes
    pub inline fn reset(self: *ConvertBuf, n: usize) void {
        self.bytes.shrinkRetainingCapacity(n);
    }

    // MB_CONVERT_ERROR / mb_illegal_output
    pub fn illegal(self: *ConvertBuf, bad_cp: u32, fnc: FromWcharFn) Error!void {
        return illegalOutput(bad_cp, fnc, self);
    }

    // mb_convert_buf_result_raw: the bytes, owned by the caller
    pub fn result(self: *ConvertBuf) Error![]u8 {
        return self.bytes.toOwnedSlice(self.allocator);
    }
};

fn convertCpToHex(cp: u32, out: []u32) usize {
    var n: usize = 0;
    var nonzero = false;
    var shift: i32 = 28;
    while (shift >= 0) : (shift -= 4) {
        const d = (cp >> @intCast(shift)) & 0xF;
        if (d != 0 or nonzero) {
            nonzero = true;
            out[n] = "0123456789ABCDEF"[d];
            n += 1;
        }
    }
    if (!nonzero) {
        out[n] = '0';
        n += 1;
    }
    return n;
}

// mb_illegal_marker
fn illegalMarker(bad_cp: u32, out: []u32, err_mode: u32, replacement_char: u32) usize {
    var n: usize = 0;
    if (bad_cp == BAD_INPUT) {
        if (err_mode != ILLEGAL_MODE_NONE) {
            out[0] = replacement_char;
            n = 1;
        }
    } else switch (err_mode) {
        ILLEGAL_MODE_CHAR => {
            out[0] = replacement_char;
            n = 1;
        },
        ILLEGAL_MODE_LONG => {
            out[0] = 'U';
            out[1] = '+';
            n = 2 + convertCpToHex(bad_cp, out[2..]);
        },
        ILLEGAL_MODE_ENTITY => {
            out[0] = '&';
            out[1] = '#';
            out[2] = 'x';
            n = 3 + convertCpToHex(bad_cp, out[3..]);
            out[n] = ';';
            n += 1;
        },
        else => {},
    }
    return n;
}

pub fn illegalOutput(bad_cp: u32, fnc: FromWcharFn, buf: *ConvertBuf) Error!void {
    buf.errors +%= 1;
    var temp: [12]u32 = undefined;
    const repl_char = buf.replacement_char;
    const err_mode = buf.error_mode;
    if (err_mode == ILLEGAL_MODE_BADUTF8) {
        try buf.add(0xFF);
        return;
    }
    const n = illegalMarker(bad_cp, &temp, err_mode, repl_char);
    // avoid an infinite loop if `fnc` can't encode `repl_char`
    if (err_mode == ILLEGAL_MODE_CHAR and repl_char != '?') {
        buf.replacement_char = '?';
    } else {
        buf.error_mode = ILLEGAL_MODE_NONE;
    }
    try fnc(temp[0..n], buf, false);
    buf.replacement_char = repl_char;
    buf.error_mode = err_mode;
}
