const std = @import("std");
const Allocator = std.mem.Allocator;
const Alignment = std.mem.Alignment;
const StringPool = @This();
const MemoryAccount = @import("memory.zig").MemoryAccount;
const Owner = @import("value.zig").PhpString.Owner;

backing: Allocator,
// the VM's memory account, charged for the strings handed out (not for the
// blocks kept for reuse) at the size php's zend_string takes for them
account: ?*MemoryAccount = null,
free_lists: [9][32]?[*]u8 = @splat(@splat(null)),
counts: [9]usize = @splat(0),

fn sizeClass(length: usize, alignment: Alignment) ?usize {
    if (length > 4096 or alignment.toByteUnits() > 16) return null;
    var index: usize = 0;
    while ((@as(usize, 16) << @intCast(index)) < length) : (index += 1) {}
    return index;
}

fn capacity(index: usize) usize {
    return @as(usize, 16) << @intCast(index);
}

// windows can't grow a mapping in place, so a huge block there takes whole
// 2MB chunks and grows into its spare room, as php's zend_mm_alloc_huge
// does; elsewhere a block is its length and grows by remapping
const grow_in_chunks = @import("builtin").os.tag == .windows;
const chunk_size = @import("memory.zig").chunk_size;
const page_size = 4096;

// the chunks are php's: a zend_string's whole size (phpLen) decides them, so
// a block moves exactly when php's would
fn blockCapacity(length: usize, alignment: Alignment) usize {
    const counted = phpLen(length, alignment);
    if (!grow_in_chunks or counted <= chunk_size - page_size) return length;
    return std.mem.alignForward(usize, counted, chunk_size);
}

pub fn allocator(self: *StringPool) Allocator {
    return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
}

pub fn deinit(self: *StringPool) void {
    for (&self.counts, 0..) |*count, index| {
        for (self.free_lists[index][0..count.*]) |ptr| {
            self.backing.rawFree(ptr.?[0..capacity(index)], .@"16", @returnAddress());
        }
        count.* = 0;
    }
}

// what a block is counted at: a string's bytes as php's zend_string for
// them (_ZSTR_STRUCT_SIZE: a 24-byte header, the bytes and a NUL, 8-byte
// aligned), and a string's Owner at nothing, as it stands for that header
fn phpLen(length: usize, alignment: Alignment) usize {
    if (alignment == .@"1") return std.mem.alignForward(usize, length +| 25, 8);
    if (length == @sizeOf(Owner) and alignment.toByteUnits() == @alignOf(Owner)) return 0;
    return length;
}

fn alloc(ctx: *anyopaque, length: usize, alignment: Alignment, ra: usize) ?[*]u8 {
    const self: *StringPool = @ptrCast(@alignCast(ctx));
    const account = self.account orelse return self.take(length, alignment, ra);
    const counted = phpLen(length, alignment);
    if (!account.admitLen(counted)) return null;
    const ptr = self.take(length, alignment, ra) orelse return null;
    account.chargeLen(counted);
    return ptr;
}

fn take(self: *StringPool, length: usize, alignment: Alignment, ra: usize) ?[*]u8 {
    const index = sizeClass(length, alignment) orelse return self.backing.rawAlloc(blockCapacity(length, alignment), alignment, ra);
    if (self.counts[index] > 0) {
        self.counts[index] -= 1;
        return self.free_lists[index][self.counts[index]];
    }
    return self.backing.rawAlloc(capacity(index), .@"16", ra);
}

fn resize(ctx: *anyopaque, bytes: []u8, alignment: Alignment, length: usize, ra: usize) bool {
    const self: *StringPool = @ptrCast(@alignCast(ctx));
    const account = self.account orelse return self.resizeBlock(bytes, alignment, length, ra);
    const old_counted = phpLen(bytes.len, alignment);
    const new_counted = phpLen(length, alignment);
    if (!account.admitGrowthLen(old_counted, new_counted)) return false;
    if (!self.resizeBlock(bytes, alignment, length, ra)) return false;
    account.adjustLen(old_counted, new_counted);
    return true;
}

fn resizeBlock(self: *StringPool, bytes: []u8, alignment: Alignment, length: usize, ra: usize) bool {
    const old = sizeClass(bytes.len, alignment);
    const new = sizeClass(length, alignment);
    if (old != null or new != null) return old == new;
    const old_capacity = blockCapacity(bytes.len, alignment);
    const new_capacity = blockCapacity(length, alignment);
    if (old_capacity == new_capacity) return true;
    return self.backing.rawResize(bytes.ptr[0..old_capacity], alignment, new_capacity, ra);
}

// a block outside the size classes may move (mremap for page-sized ones),
// so a string grown again and again (a long concatenation) isn't copied
// each time, as php's zend_mm_realloc_huge grows its mapping in place
fn remap(ctx: *anyopaque, bytes: []u8, alignment: Alignment, length: usize, ra: usize) ?[*]u8 {
    const self: *StringPool = @ptrCast(@alignCast(ctx));
    if (sizeClass(bytes.len, alignment) != null or sizeClass(length, alignment) != null)
        return if (resize(ctx, bytes, alignment, length, ra)) bytes.ptr else null;
    const account = self.account orelse return self.remapBlock(bytes, alignment, length, ra);
    const old_counted = phpLen(bytes.len, alignment);
    const new_counted = phpLen(length, alignment);
    if (!account.admitGrowthLen(old_counted, new_counted)) return null;
    const ptr = self.remapBlock(bytes, alignment, length, ra) orelse return null;
    account.adjustLen(old_counted, new_counted);
    return ptr;
}

fn remapBlock(self: *StringPool, bytes: []u8, alignment: Alignment, length: usize, ra: usize) ?[*]u8 {
    const old_capacity = blockCapacity(bytes.len, alignment);
    const new_capacity = blockCapacity(length, alignment);
    if (old_capacity == new_capacity) return bytes.ptr;
    return self.backing.rawRemap(bytes.ptr[0..old_capacity], alignment, new_capacity, ra);
}

fn free(ctx: *anyopaque, bytes: []u8, alignment: Alignment, ra: usize) void {
    const self: *StringPool = @ptrCast(@alignCast(ctx));
    if (self.account) |account| account.dischargeLen(phpLen(bytes.len, alignment));
    const index = sizeClass(bytes.len, alignment) orelse {
        self.backing.rawFree(bytes.ptr[0..blockCapacity(bytes.len, alignment)], alignment, ra);
        return;
    };
    if (self.counts[index] < self.free_lists[index].len) {
        self.free_lists[index][self.counts[index]] = bytes.ptr;
        self.counts[index] += 1;
    } else self.backing.rawFree(bytes.ptr[0..capacity(index)], .@"16", ra);
}

test "string pool reuses bounded blocks and preserves realloc contents" {
    var pool: StringPool = .{ .backing = std.testing.allocator };
    defer pool.deinit();
    const alloc_api = pool.allocator();
    var bytes = try alloc_api.dupe(u8, "retained value");
    bytes = try alloc_api.realloc(bytes, 100);
    try std.testing.expectEqualStrings("retained value", bytes[0..14]);
    alloc_api.free(bytes);
    var blocks: [100][]u8 = undefined;
    for (&blocks) |*block| block.* = try alloc_api.alloc(u8, 4096);
    for (blocks) |block| alloc_api.free(block);
    try std.testing.expectEqual(@as(usize, 32), pool.counts[8]);
}
