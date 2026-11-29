const std = @import("std");
const Allocator = std.mem.Allocator;

// the offsets where a source's lines start (the first is always 0), so a
// byte offset's line is a binary search instead of a count of the newlines
// before it, which made every line lookup in a large file linear
pub fn build(allocator: Allocator, source: []const u8) Allocator.Error![]u32 {
    var count: usize = 1;
    for (source) |c| count += @intFromBool(c == '\n');
    const starts = try allocator.alloc(u32, count);
    starts[0] = 0;
    var n: usize = 1;
    for (source, 0..) |c, i| if (c == '\n') {
        starts[n] = @intCast(i + 1);
        n += 1;
    };
    return starts;
}

// one plus the newlines before offset (an offset past the end counts the
// whole source), as counting them would give
pub fn lineAt(starts: []const u32, offset: u32) u32 {
    var lo: usize = 0;
    var hi: usize = starts.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        if (starts[mid] <= offset) lo = mid + 1 else hi = mid;
    }
    return @intCast(@max(lo, 1));
}

// the line of offset in source, through starts when there are any
pub fn lineIn(starts: []const u32, source: []const u8, offset: u32) u32 {
    if (starts.len > 0) return lineAt(starts, @min(offset, source.len));
    var line: u32 = 1;
    for (source[0..@min(offset, source.len)]) |c| line += @intFromBool(c == '\n');
    return line;
}

test "lines match a newline count" {
    const a = std.testing.allocator;
    const src = "a\nbc\n\nd\n";
    const starts = try build(a, src);
    defer a.free(starts);
    for (0..src.len + 3) |off| {
        var want: u32 = 1;
        for (src[0..@min(off, src.len)]) |c| want += @intFromBool(c == '\n');
        try std.testing.expectEqual(want, lineIn(starts, src, @intCast(off)));
        try std.testing.expectEqual(want, lineIn(&.{}, src, @intCast(off)));
    }
}
