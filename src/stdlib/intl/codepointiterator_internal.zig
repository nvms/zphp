// php's ext/intl/breakiterator/codepointiterator_internal.cpp: PHP's own
// BreakIterator with a boundary at every code point. php walks a UTF-8
// UText; here the same walk runs over the bytes the object's text holds,
// positions in bytes, an ill-formed sequence one U+FFFD as ICU's UTF-8
// UText reads it
const std = @import("std");
const nn = @import("normalizer_normalize.zig");

pub const DONE: i32 = -1;
// U_SENTINEL
const SENTINEL: i32 = -1;

pub const CodePointIterator = struct {
    // the object's current text (it outlives the iterator's use of it)
    text: []const u8 = "",
    index: usize = 0,
    last_code_point: i32 = SENTINEL,

    pub fn setText(self: *CodePointIterator, text: []const u8) void {
        self.text = text;
        self.index = 0;
    }

    // UTEXT_NEXT32: the code point at the index, the index moved past it
    fn next32(self: *CodePointIterator) i32 {
        if (self.index >= self.text.len) return SENTINEL;
        const c = nn.u8Next(self.text, &self.index);
        return if (c < 0) 0xfffd else c;
    }

    // UTEXT_PREVIOUS32: the code point before the index, the index moved
    // to its start
    fn previous32(self: *CodePointIterator) i32 {
        if (self.index == 0) return SENTINEL;
        const end = self.index;
        // a lead byte up to three bytes back whose sequence ends here
        var back: usize = 1;
        while (back <= 4 and back <= end) : (back += 1) {
            const start = end - back;
            const b = self.text[start];
            if (b & 0xc0 == 0x80 and back < 4) continue;
            var i = start;
            const c = nn.u8Next(self.text[0..end], &i);
            if (i == end) {
                self.index = start;
                return if (c < 0) 0xfffd else c;
            }
            break;
        }
        self.index = end - 1;
        return 0xfffd;
    }

    // utext_setNativeIndex: pinned to the text, moved back to the start of
    // the code point it falls in
    fn setIndex(self: *CodePointIterator, offset: i64) void {
        if (offset <= 0) {
            self.index = 0;
            return;
        }
        var idx: usize = @intCast(@min(offset, @as(i64, @intCast(self.text.len))));
        if (idx < self.text.len and self.text[idx] & 0xc0 == 0x80) {
            var back: usize = 1;
            while (back <= 3 and back <= idx) : (back += 1) {
                const start = idx - back;
                var i = start;
                _ = nn.u8Next(self.text, &i);
                if (i > idx) {
                    idx = start;
                    break;
                }
                if (self.text[start] & 0xc0 != 0x80) break;
            }
        }
        self.index = idx;
    }

    pub fn first(self: *CodePointIterator) i32 {
        self.index = 0;
        self.last_code_point = SENTINEL;
        return 0;
    }

    pub fn last(self: *CodePointIterator) i32 {
        self.index = self.text.len;
        self.last_code_point = SENTINEL;
        return @intCast(self.text.len);
    }

    pub fn previous(self: *CodePointIterator) i32 {
        self.last_code_point = self.previous32();
        if (self.last_code_point == SENTINEL) return DONE;
        return @intCast(self.index);
    }

    pub fn next(self: *CodePointIterator) i32 {
        self.last_code_point = self.next32();
        if (self.last_code_point == SENTINEL) return DONE;
        return @intCast(self.index);
    }

    pub fn current(self: *const CodePointIterator) i32 {
        return @intCast(self.index);
    }

    // utext_next32From
    pub fn following(self: *CodePointIterator, offset: i32) i32 {
        self.setIndex(offset);
        self.last_code_point = self.next32();
        if (self.last_code_point == SENTINEL) return DONE;
        return @intCast(self.index);
    }

    // utext_previous32From
    pub fn preceding(self: *CodePointIterator, offset: i32) i32 {
        self.setIndex(offset);
        self.last_code_point = self.previous32();
        if (self.last_code_point == SENTINEL) return DONE;
        return @intCast(self.index);
    }

    // has the side effect of moving to the offset, as php's does
    pub fn isBoundary(self: *CodePointIterator, offset: i32) bool {
        self.setIndex(offset);
        return offset >= 0 and @as(usize, @intCast(offset)) == self.index;
    }

    // utext_moveIndex32, then UTEXT_CURRENT32
    pub fn nextN(self: *CodePointIterator, n_in: i32) i32 {
        var n = n_in;
        var moved = true;
        while (n > 0) : (n -= 1) {
            if (self.index >= self.text.len) {
                moved = false;
                break;
            }
            _ = self.next32();
        }
        while (n < 0) : (n += 1) {
            if (self.index == 0) {
                moved = false;
                break;
            }
            _ = self.previous32();
        }
        if (!moved) {
            self.last_code_point = SENTINEL;
            return DONE;
        }
        var probe = self.*;
        self.last_code_point = probe.next32();
        return @intCast(self.index);
    }

    pub fn getLastCodePoint(self: *const CodePointIterator) i32 {
        return self.last_code_point;
    }

    // CodePointBreakIterator::operator==: utext_equals, the same text at the
    // same position. php compares the buffers' addresses, which interned
    // literals share; zphp copies a literal it holds, so the bytes decide
    pub fn equals(self: *const CodePointIterator, other: *const CodePointIterator) bool {
        return std.mem.eql(u8, self.text, other.text) and self.index == other.index;
    }
};
