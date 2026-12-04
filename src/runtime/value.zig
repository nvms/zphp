const std = @import("std");
const stack_limit = @import("stack_limit.zig");
const memory = @import("memory.zig");

// the VM installs this so container stores can release the value they
// replace without knowing the VM: overwrite-release at the store choke point
pub const ReleaseHook = struct { ctx: *anyopaque, call: *const fn (*anyopaque, Value) void };
pub const RefCell = struct {
    value: Value = .null,
    binders: u32 = 0,
    scratch: i32 = 0,
    dead: bool = false,
    visited: bool = false,
    // bound to a typed property at some point (php's
    // ZEND_REF_HAS_TYPE_SOURCES): writes check the sources, which the vm
    // finds in the reference index and clears the mark when none are left
    typed: bool = false,
    // made by a by-reference foreach for the variable it iterates
    loop_made: bool = false,
};
pub fn cellOf(value: *Value) *RefCell {
    return @fieldParentPtr("value", value);
}
pub const CellUnbindHook = struct { ctx: *anyopaque, call: *const fn (*anyopaque, *Value) void };
pub const ObjectEventHook = struct { ctx: *anyopaque, call: *const fn (*anyopaque, *PhpObject) void };
fn unbindCell(value: *Value) void {
    if (hooks().cell_unbind) |hook| hook.call(hook.ctx, value);
}

// a native class whose value lives outside its properties (GMP) answers
// casts and comparisons through the vm; objects without a native handle
// never ask, so ordinary objects pay one tag check
pub const NumericCast = enum { int, float, bool, number };
pub const ObjectHooks = struct {
    ctx: *anyopaque,
    cast: *const fn (*anyopaque, *PhpObject, NumericCast) ?Value,
    compare: *const fn (*anyopaque, Value, Value) ?i64,
};

// the per-thread hooks the vm installs. the fast loop links as its own
// object and compiles this file a second time, so it reaches the main
// object's record through an exported symbol instead of its own copy
pub const Hooks = struct {
    // set by a comparison that php fails with an Error; the vm raises it
    compare_failure: CompareFailure = .none,
    // the precision and serialize_precision ini directives, which decide
    // how floats turn into text
    precision: i32 = 14,
    serialize_precision: i32 = -1,
    cell_unbind: ?CellUnbindHook = null,
    release: ?ReleaseHook = null,
    // a ghost's property table separated from its initialization snapshot
    // (PhpObject.separateTable)
    table_separate: ?ObjectEventHook = null,
    object: ?ObjectHooks = null,
    trace_obj: ?*PhpObject = null,
    trace_rc_verbose: bool = false,
};
threadlocal var hooks_record: Hooks = .{};

// why php's zend_compare gave up: an array or object met again while it was
// being compared ("Nesting level too deep"), or object comparison out of
// native stack (array comparison too, zend_hash_compare's check). compare
// returns php's ZEND_UNCOMPARABLE (1) and leaves the failure for the vm to
// throw
pub const CompareFailure = enum(u8) { none, nesting, stack, array_stack };

fn compareFailed(kind: CompareFailure) void {
    const h = hooks();
    if (h.compare_failure == .none) h.compare_failure = kind;
}

// php's recursion protection flags (GC_PROTECT_RECURSION on an array or
// object, and the per-kind recursion guards of an object whose class uses
// guards): set while a native walks the value, so meeting it again, from the
// same walk or a nested call, is recursion
pub const Recursion = struct {
    pub const gc: u8 = 1;
    pub const debug: u8 = 2;
    pub const export_: u8 = 4;
    pub const json: u8 = 8;
    // a sort is moving the array's elements (zend_sort runs over the
    // buckets in place, its hash stale until the sort ends)
    pub const sorting: u8 = 16;
};
extern fn zphp_value_hooks() callconv(.c) *anyopaque;
extern fn zphp_double_text(buf: *[1100]u8, f: f64) callconv(.c) usize;

pub inline fn hooks() *Hooks {
    if (@import("build_role").fast_loop_object) return @ptrCast(@alignCast(zphp_value_hooks()));
    return &hooks_record;
}

pub fn nativeCast(obj: *PhpObject, target: NumericCast) ?Value {
    if (obj.native.kind == .none) return null;
    const hook = hooks().object orelse return null;
    return hook.cast(hook.ctx, obj, target);
}

fn nativeCompare(a: Value, b: Value) ?i64 {
    const native = (a == .object and a.object.native.kind != .none) or (b == .object and b.object.native.kind != .none);
    // an object against a string is cast with __toString, wherever the
    // comparison is nested (zend_compare)
    const stringable = (a == .object and b == .string) or (a == .string and b == .object);
    if (!native and !stringable) return null;
    const hook = hooks().object orelse return null;
    return hook.compare(hook.ctx, a, b);
}

// ZPHP_TRACE_OBJ_CLASS: stack trace at every retain/release of one object
pub fn traceObjRc(obj: *PhpObject, what: []const u8) void {
    if (@import("builtin").mode != .debug) return;
    const h = hooks();
    if (h.trace_obj != obj or !h.trace_rc_verbose) return;
    std.debug.print("== trace {s} {s}#{d} refcount now {d}\n", .{ what, obj.class_name, obj.id, obj.refcount });
    std.debug.dumpCurrentStackTrace(.{});
}

fn releaseReplaced(old: Value) void {
    if (hooks().release) |hook| hook.call(hook.ctx, old);
}

fn retainStored(value: Value) void {
    switch (value) {
        .string => |str| str.retain(),
        .object, .resource => |o| o.retain(),
        .array => |a| a.retain(),
        .generator => |g| g.retain(),
        .fiber => |f| f.retain(),
        else => {},
    }
}

pub const PhpArray = struct {
    entries: std.ArrayListUnmanaged(Entry) = .empty,
    string_index: std.StringHashMapUnmanaged(usize) = .{},
    next_int_key: i64 = 0,
    has_int_keys: bool = false,
    cursor: usize = 0,
    // refcounting Stage 2 (array-element release): counts every live
    // reference to this array. born at 0. at 0 the array is unreachable and
    // its object elements are released so their __destruct fires promptly.
    // transient scratch field for the cycle collector's trial-decrement
    // pass. only valid while the collector holds the GC lock; otherwise its
    // value is meaningless. signed so the trial decrement can go negative
    // briefly without underflowing
    scratch_rc: i32 = 0,
    // elements_released guards against double-release / cyclic arrays
    refcount: u32 = 0,
    elements_released: bool = false,
    pooled: bool = false,
    // allocated before a serve worker's first request: never reused, since
    // a serve reset keeps it and whatever request data it would hold
    builtin: bool = false,
    cycle_queued: bool = false,
    // its place in the collector's root buffer (VM.gcTakeSlot), 0 when not
    // queued: php's GC_ADDRESS, which orders the garbage's destructors
    gc_slot: u32 = 0,
    release_queued: bool = false,
    // a weak container (WeakMap key list): its entries hold no reference to
    // the objects they name, so freeing it releases nothing and the cycle
    // collector ignores its edges
    weak: bool = false,
    // a WeakMap's table: an element a by-reference foreach bound stays a
    // reference after the loop moves on (php's refcount-1 reference), which
    // the map's debug view shows
    keeps_refs: bool = false,
    // a built-in object's internal storage (an SplObjectStorage's elements),
    // which php keeps inside the object: the cycle collector frees it with
    // the object without counting it as garbage of its own
    uncounted: bool = false,
    // liveness pins taken by natives that hold this array by reference
    // (array_walk, sort): counted in refcount but not a value copy, so a
    // write through the reference set must not separate because of them
    byref_pins: u8 = 0,
    // set when the array is pushed onto the operand stack, which holds it
    // without counting it; an in-place write then looks for it there
    // (VM.stackHoldsArray) and separates, as php's operands hold their own
    // reference. cleared by a look that finds no slot. stack_low is the
    // lowest slot it may be in while stack_held is set, so the look starts
    // there instead of at the bottom of a deep stack
    stack_held: bool = false,
    // in VM.deferred_roots: one reference is the vm's, until the result is
    // stored somewhere or dropped from the operand stack
    deferred_root: bool = false,
    stack_low: u32 = 0,
    // Recursion flags
    recursion: u8 = 0,
    // the position carrier of a foreach over an object's properties: the
    // loop's state is in the vm's object_iters, keyed by this array
    object_iter: bool = false,
    // the copy a by-reference list destructures from a call's result that
    // wasn't a reference: binding into it draws php's notice
    list_ref_copy: bool = false,
    // set while a by-reference foreach iterates the array live (php's
    // HashTable iterators): what it needs to keep its place as entries are
    // removed. allocated with the c allocator, freed with the array
    iter_log: ?*IterLog = null,
    // what the array's storage is counted at in the vm's memory account
    // above (or below) the bytes it takes: php's packed and hash tables are
    // smaller than zphp's entries, and memory_get_usage() and memory_limit
    // follow php. undone when the storage is freed
    mem_adj: i64 = 0,
    // the same for the part of it in huge blocks: php's table may be one
    // where zphp's storage is (or isn't), and memory_limit counts huge
    // blocks beside the chunks
    huge_adj: i64 = 0,
    // php's nTableSize for the array: a power of two of at least 8, doubled
    // as elements outgrow it or raised to what was reserved
    php_table: u32 = 0,

    pub const IterLog = struct {
        // names the array to the loops iterating it: an address can be
        // reused by another array once this one is freed
        serial: u64 = 0,
        // the serial of the array this one was copied from (copied_from's)
        copied_from_serial: u64 = 0,
        // by-reference loops that registered on the array and haven't ended
        loops: u32 = 0,
        // the array this one was copied from while a loop iterated it
        // (zend_array_dup copies the iterators): the loop goes on here
        copied_from: ?*const PhpArray = null,
        // and the one that array was copied from, when a write separated a
        // copy again before the loop looked
        copied_via: ?*const PhpArray = null,
        // what moved the entries since the log was made, in order
        changes: std.ArrayListUnmanaged(Change) = .empty,

        pub const Change = struct {
            kind: enum { remove, unshift, splice },
            // the removed entry, or where a splice starts
            at: u32,
            // a splice's removed and inserted runs and the length before it;
            // the entries array_unshift put in front
            removed: u32 = 0,
            inserted: u32 = 0,
            old_len: u32 = 0,

            // php_splice's walk over the old entries: a place inside the
            // removed run goes to the entry after it, and a place the walk
            // reaches moves with its entry, again if that lands it further
            // on (zend_hash_iterators_update finds it at each step)
            fn splicedPlace(c: Change, next: usize) usize {
                var p = next;
                if (p < c.at or p >= c.old_len) return p;
                if (p < c.at + c.removed) p = c.at + c.removed;
                while (p >= c.at + c.removed and p < c.old_len) {
                    const moved = p - c.removed + c.inserted;
                    if (moved == p) break;
                    const further = moved > p;
                    p = moved;
                    if (!further) break;
                }
                return p;
            }

            // the place of a loop about to read entry `next` once the
            // change is made
            pub fn apply(c: Change, next: usize) usize {
                return switch (c.kind) {
                    .remove => if (c.at < next) next - 1 else next,
                    // zend_hash_iterators_advance moves every iterator
                    .unshift => next + c.inserted,
                    .splice => splicedPlace(c, next),
                };
            }
        };

        pub fn destroy(log: *IterLog) void {
            log.changes.deinit(std.heap.c_allocator);
            std.heap.c_allocator.destroy(log);
        }
    };

    pub fn iterLog(self: *PhpArray) ?*IterLog {
        if (self.iter_log) |log| return log;
        const log = std.heap.c_allocator.create(IterLog) catch return null;
        iter_log_serial += 1;
        log.* = .{ .serial = iter_log_serial };
        self.iter_log = log;
        return log;
    }

    threadlocal var iter_log_serial: u64 = 0;

    pub const Entry = struct {
        key: Key,
        value: Value,
        // when non-null this element IS a php reference: ref points at the
        // shared *Value cell and `value` is ignored (held .null). readers
        // deref through ref, writers write the cell. defaulted so the ~645
        // existing `.{ .key, .value }` initializers stay non-breaking
        ref: ?*Value = null,
    };

    pub const Key = union(enum) {
        int: i64,
        string: PhpString,

        pub fn eql(a: Key, b: Key) bool {
            if (@intFromEnum(a) != @intFromEnum(b)) return false;
            return switch (a) {
                .int => |ai| ai == b.int,
                .string => |as_| std.mem.eql(u8, as_.bytes(), b.string.bytes()),
            };
        }
    };

    // PHP coerces array string keys that look like canonical decimal integers
    // (no leading zeros, no plus, no whitespace, fits in i64) to int keys at
    // both write and read time. This matches PHP's behavior so $arr['3'] and
    // $arr[3] address the same slot.
    pub fn normalizeKey(key: Key) Key {
        if (key != .string) return key;
        const s = key.string.bytes();
        if (s.len == 0) return key;
        var i: usize = 0;
        if (s[0] == '-') {
            if (s.len == 1) return key;
            i = 1;
        }
        if (i >= s.len) return key;
        if (s[i] == '0') {
            // "-0" stays a string key in php
            if (s.len - i != 1 or i == 1) return key;
        } else if (s[i] < '1' or s[i] > '9') {
            return key;
        }
        var j: usize = i + 1;
        while (j < s.len) : (j += 1) {
            if (s[j] < '0' or s[j] > '9') return key;
        }
        const v = std.fmt.parseInt(i64, s, 10) catch return key;
        return .{ .int = v };
    }

    pub fn deinit(self: *PhpArray, allocator: std.mem.Allocator) void {
        for (self.entries.items) |entry| {
            if (entry.key == .string) entry.key.string.release();
        }
        if (self.mem_adj != 0 or self.huge_adj != 0) {
            if (memory.accountOf(allocator)) |account| {
                account.skew(-self.mem_adj);
                account.skewHuge(-self.huge_adj);
            }
            self.mem_adj = 0;
            self.huge_adj = 0;
        }
        self.php_table = 0;
        self.entries.deinit(allocator);
        self.string_index.deinit(allocator);
        if (self.iter_log) |log| {
            log.destroy();
            self.iter_log = null;
        }
    }

    // increment the refcount (Stage 2). a method on PhpArray so value.zig
    // can refcount array elements without importing the VM
    // the bytes php's HashTable would take for this array's storage: a
    // packed table of zvals, or buckets and their hash slots, sized to the
    // power of two (at least 8) its elements fill
    fn phpTableFor(count: usize) u32 {
        const size = std.math.ceilPowerOfTwo(usize, @max(count, 8)) catch return std.math.maxInt(u32);
        return std.math.cast(u32, size) orelse std.math.maxInt(u32);
    }

    fn phpStorageBytes(size: usize, is_packed: bool) usize {
        return memory.phpSize(if (is_packed) size * 16 + 8 else size * 40);
    }

    fn rawIndexBytes(index_capacity: usize) usize {
        return if (index_capacity > 0) memory.phpSize(3 * @sizeOf(usize) + index_capacity * (1 + @sizeOf([]const u8) + @sizeOf(usize))) else 0;
    }

    fn rawStorageBytes(entry_capacity: usize, index_capacity: usize) usize {
        return memory.phpSize(entry_capacity * @sizeOf(Entry)) + rawIndexBytes(index_capacity);
    }

    fn hugePart(bytes: usize) i64 {
        return if (memory.isHuge(bytes)) @intCast(bytes) else 0;
    }

    // php's table against zphp's two blocks, for what is in huge blocks
    fn hugeSkew(php: usize, entry_capacity: usize, index_capacity: usize) i64 {
        return hugePart(php) - hugePart(memory.phpSize(entry_capacity * @sizeOf(Entry))) - hugePart(rawIndexBytes(index_capacity));
    }

    fn isPacked(self: *const PhpArray) bool {
        return self.string_index.count() == 0 and (self.entries.items.len == 0 or (self.has_int_keys and self.next_int_key == self.entries.items.len));
    }

    const IndexGrowth = struct { account: *memory.MemoryAccount, outer: ?memory.MemoryAccount.PhpRequest };

    // zphp's string index is part of php's table, which reserve() checks
    // against memory_limit: its own blocks aren't checked again
    fn beginIndexGrowth(allocator: std.mem.Allocator) ?IndexGrowth {
        const account = memory.accountOf(allocator) orelse return null;
        const growth: IndexGrowth = .{ .account = account, .outer = account.php_request };
        account.php_request = .{ .old = 0, .new = 0, .applied = true };
        return growth;
    }

    fn endIndexGrowth(growth: ?IndexGrowth) void {
        const g = growth orelse return;
        g.account.php_request = g.outer;
    }

    fn skewTo(self: *PhpArray, account: *memory.MemoryAccount, want: i64, want_huge: i64) void {
        account.skew(want - self.mem_adj);
        self.mem_adj = want;
        if (want_huge != self.huge_adj) {
            account.skewHuge(want_huge - self.huge_adj);
            self.huge_adj = want_huge;
        }
    }

    // count the storage at php's size again after it grew or shrank
    pub fn settleMemory(self: *PhpArray, allocator: std.mem.Allocator) void {
        const account = memory.accountOf(allocator) orelse return;
        if (self.entries.items.len > self.php_table) self.php_table = phpTableFor(self.entries.items.len);
        const php: usize = if (self.entries.capacity == 0) 0 else phpStorageBytes(@max(self.php_table, 8), self.isPacked());
        const index_capacity = self.string_index.capacity();
        self.skewTo(account, @as(i64, @intCast(php)) - @as(i64, @intCast(rawStorageBytes(self.entries.capacity, index_capacity))), hugeSkew(php, self.entries.capacity, index_capacity));
    }

    // room for `total` entries. the storage is counted at php's size for
    // them before the bytes are asked for, so memory_limit checks that
    // rather than zphp's larger entries
    pub fn reserve(self: *PhpArray, allocator: std.mem.Allocator, total: usize, string_key: bool) !void {
        const grew_table = total > self.php_table;
        const old_table = self.php_table;
        if (grew_table) self.php_table = phpTableFor(total);
        if (self.entries.capacity >= total) {
            if (!grew_table) return;
            // php's table doubles here though zphp's storage has room
            if (memory.accountOf(allocator)) |account| if (self.entries.capacity > 0) {
                const is_packed = !string_key and self.isPacked();
                if (!account.admitTableGrowth(phpStorageBytes(@max(old_table, 8), is_packed), phpStorageBytes(self.php_table, is_packed), is_packed)) {
                    self.php_table = old_table;
                    return error.OutOfMemory;
                }
            };
            self.settleMemory(allocator);
            return;
        }
        const account = memory.accountOf(allocator) orelse return self.entries.ensureTotalCapacity(allocator, total);
        const index_capacity = self.string_index.capacity();
        // what the table was counted at, and will be once it has grown
        const old_php: usize = if (self.entries.capacity == 0) 0 else @intCast(@max(0, self.mem_adj + @as(i64, @intCast(rawStorageBytes(self.entries.capacity, index_capacity)))));
        const capacity = std.ArrayListUnmanaged(Entry).growCapacity(total);
        const php = phpStorageBytes(self.php_table, !string_key and self.isPacked());
        const want: i64 = @as(i64, @intCast(php)) - @as(i64, @intCast(rawStorageBytes(capacity, index_capacity)));
        const want_huge = hugeSkew(php, capacity, index_capacity);
        // memory_limit checks the table php would allocate, not zphp's
        // entries, and the count moves to php's size with the allocation
        const outer = account.php_request;
        account.php_request = .{ .old = old_php, .new = php, .in_place = !string_key and self.isPacked(), .skew = want - self.mem_adj, .huge_skew = want_huge - self.huge_adj };
        defer account.php_request = outer;
        const grown = self.entries.ensureTotalCapacity(allocator, total);
        if (account.php_request.?.applied) {
            self.mem_adj = want;
            self.huge_adj = want_huge;
        }
        grown catch |err| {
            self.settleMemory(allocator);
            return err;
        };
        // a growth that took a block of another size than expected
        if (self.entries.capacity != capacity) self.settleMemory(allocator);
    }

    // room for a copy of `src`, as php's zend_array_dup allocates its table
    // at once: checked against memory_limit at php's size, with the string
    // index the copy's keys need
    pub fn reserveCopyOf(self: *PhpArray, allocator: std.mem.Allocator, src: *const PhpArray) !void {
        try self.reserve(allocator, src.entries.items.len, !src.isPacked());
        const strings = src.string_index.count();
        if (strings > 0) try self.reserveStringIndex(allocator, strings);
    }

    pub fn retain(self: *PhpArray) void {
        self.refcount +%= 1;
    }

    // php's next index is taken: maxInt is in use, and no key comes after it
    pub fn nextElementOccupied(self: *const PhpArray) bool {
        return self.has_int_keys and self.next_int_key == std.math.maxInt(i64) and self.contains(.{ .int = std.math.maxInt(i64) });
    }

    // append, or false when the next index is taken, where php's
    // zend_hash_next_index_insert fails
    pub fn appendNew(self: *PhpArray, allocator: std.mem.Allocator, value: Value) !bool {
        if (self.nextElementOccupied()) return false;
        try self.append(allocator, value);
        return true;
    }

    pub fn append(self: *PhpArray, allocator: std.mem.Allocator, value: Value) !void {
        // a store choke point: the new element takes a reference (callers
        // pass raw values, never copyValue'd ones); weak containers count nothing
        const k = if (self.has_int_keys) self.next_int_key else 0;
        if (self.has_int_keys and k == std.math.maxInt(i64)) {
            for (self.entries.items) |entry| {
                if (entry.key == .int and entry.key.int == k) return;
            }
        }
        const capacity = self.entries.capacity;
        try self.reserve(allocator, self.entries.items.len + 1, false);
        if (!self.weak) retainStored(value);
        self.entries.appendAssumeCapacity(.{ .key = .{ .int = k }, .value = value });
        self.next_int_key = if (k == std.math.maxInt(i64)) k else k + 1;
        self.has_int_keys = true;
        // php's table doubles as an element past a power of two arrives
        const n = self.entries.items.len;
        if (self.entries.capacity != capacity or n > self.php_table) self.settleMemory(allocator);
    }

    // an element holding its own counted copy of bytes the caller keeps
    pub fn appendCopiedString(self: *PhpArray, allocator: std.mem.Allocator, bytes: []const u8) !void {
        const owned = try PhpString.create(allocator, bytes);
        defer owned.release();
        try self.append(allocator, .{ .string = owned });
    }

    pub fn setCopiedString(self: *PhpArray, allocator: std.mem.Allocator, key: Key, bytes: []const u8) !void {
        const owned = try PhpString.create(allocator, bytes);
        defer owned.release();
        try self.set(allocator, key, .{ .string = owned });
    }

    // a string key from bytes the array does not own (an object's property
    // name, a buffer), stored as its own counted copy
    pub fn setCopiedKey(self: *PhpArray, allocator: std.mem.Allocator, key: []const u8, value: Value) !void {
        const owned = try PhpString.create(allocator, key);
        defer owned.release();
        try self.set(allocator, .{ .string = owned }, value);
    }

    // a property table's key: php keeps a numeric property name as a string
    // there ("0"), which only a listing of the table reads, so it goes in
    // as written. lookups normalize, so get("0") does not find it
    pub fn setPropertyName(self: *PhpArray, allocator: std.mem.Allocator, name: []const u8, value: Value) !void {
        const key: Key = .{ .string = try PhpString.create(allocator, name) };
        defer key.string.release();
        if (normalizeKey(key) == .string) return self.set(allocator, key, value);
        if (self.string_index.get(name)) |idx| {
            if (!self.weak) retainStored(value);
            const old = self.entries.items[idx].value;
            self.entries.items[idx].value = value;
            if (!self.weak) releaseReplaced(old);
            return;
        }
        const new_idx = self.entries.items.len;
        try self.reserve(allocator, new_idx + 1, true);
        try self.string_index.ensureUnusedCapacity(allocator, 1);
        if (!self.weak) retainStored(value);
        key.string.retain();
        self.entries.appendAssumeCapacity(.{ .key = key, .value = value });
        self.string_index.putAssumeCapacity(key.string.bytes(), new_idx);
        self.settleMemory(allocator);
    }

    // every int key is below next_int_key (which stops at maxInt, so a key
    // of maxInt may sit at it), and has_int_keys is false only when there
    // are none: an int key past them is absent without a scan. code that
    // adds entries directly records their int keys here
    pub fn noteIntKey(self: *PhpArray, key: i64) void {
        const next = if (key == std.math.maxInt(i64)) key else key + 1;
        self.next_int_key = if (self.has_int_keys) @max(self.next_int_key, next) else next;
        self.has_int_keys = true;
    }

    fn mayHoldInt(self: *const PhpArray, key: i64) bool {
        return self.has_int_keys and (key < self.next_int_key or self.next_int_key == std.math.maxInt(i64));
    }

    pub fn set(self: *PhpArray, allocator: std.mem.Allocator, raw_key: Key, value: Value) !void {
        // a store choke point: the element takes a new reference to the
        // value (callers pass raw values, never copyValue'd ones) and the
        // element it replaces is released through the VM's release hook.
        // weak containers ($GLOBALS view, WeakMap keys) count nothing
        const key = normalizeKey(raw_key);
        if (key == .int) {
            const idx = key.int;
            if (idx >= 0) {
                const uidx: usize = @intCast(idx);
                if (uidx < self.entries.items.len) {
                    const entry = &self.entries.items[uidx];
                    if (entry.key == .int and entry.key.int == idx) {
                        if (!self.weak) retainStored(value);
                        const old = entry.value;
                        entry.value = value;
                        const next = if (idx == std.math.maxInt(i64)) idx else idx + 1;
                        self.next_int_key = if (self.has_int_keys) @max(self.next_int_key, next) else next;
                        self.has_int_keys = true;
                        if (!self.weak) releaseReplaced(old);
                        return;
                    }
                }
            }
        }
        if (key == .string) {
            if (self.string_index.get(key.string.bytes())) |idx| {
                if (!self.weak) retainStored(value);
                const old = self.entries.items[idx].value;
                self.entries.items[idx].value = value;
                if (!self.weak) releaseReplaced(old);
                return;
            }
        } else if (self.mayHoldInt(key.int)) {
            for (self.entries.items) |*entry| {
                if (entry.key.eql(key)) {
                    if (!self.weak) retainStored(value);
                    const old = entry.value;
                    entry.value = value;
                    if (!self.weak) releaseReplaced(old);
                    return;
                }
            }
        }
        const new_idx = self.entries.items.len;
        // Capacity may grow on failure, but entries, index contents, key
        // progression and ownership remain unchanged until both reserves succeed.
        const capacity = self.entries.capacity;
        const index_capacity = self.string_index.capacity();
        try self.reserve(allocator, new_idx + 1, key == .string);
        if (key == .string) {
            const growth = beginIndexGrowth(allocator);
            defer endIndexGrowth(growth);
            try self.string_index.ensureUnusedCapacity(allocator, 1);
        }
        if (!self.weak) retainStored(value);
        if (key == .string) key.string.retain();
        self.entries.appendAssumeCapacity(.{ .key = key, .value = value });
        if (key == .int) {
            const next = if (key.int == std.math.maxInt(i64)) key.int else key.int + 1;
            self.next_int_key = if (self.has_int_keys) @max(self.next_int_key, next) else next;
            self.has_int_keys = true;
        } else if (key == .string) {
            self.string_index.putAssumeCapacity(key.string.bytes(), new_idx);
        }
        // the first string key makes a packed table a hash
        const n = new_idx + 1;
        if (self.entries.capacity != capacity or self.string_index.capacity() != index_capacity or n > self.php_table or (key == .string and new_idx > 0 and self.string_index.count() == 1)) self.settleMemory(allocator);
    }

    pub fn contains(self: *const PhpArray, raw_key: Key) bool {
        const key = normalizeKey(raw_key);
        if (key == .string) return self.string_index.contains(key.string.bytes());
        if (key == .int) {
            // mirror get()'s O(1) fast path for sequential dense int keys
            const idx = key.int;
            if (idx >= 0) {
                const uidx: usize = @intCast(idx);
                if (uidx < self.entries.items.len) {
                    const entry = &self.entries.items[uidx];
                    if (entry.key == .int and entry.key.int == idx) return true;
                }
            }
        }
        if (!self.mayHoldInt(key.int)) return false;
        for (self.entries.items) |e| if (e.key.eql(key)) return true;
        return false;
    }

    pub fn get(self: *const PhpArray, raw_key: Key) Value {
        const key = normalizeKey(raw_key);
        if (key == .int) {
            const idx = key.int;
            if (idx >= 0) {
                const uidx: usize = @intCast(idx);
                if (uidx < self.entries.items.len) {
                    const entry = &self.entries.items[uidx];
                    if (entry.key == .int and entry.key.int == idx) return entry.value;
                }
            }
        }
        if (key == .string) {
            if (self.string_index.get(key.string.bytes())) |idx| {
                return self.entries.items[idx].value;
            }
            return .null;
        }
        if (!self.mayHoldInt(key.int)) return .null;
        for (self.entries.items) |entry| {
            if (entry.key.eql(key)) return entry.value;
        }
        return .null;
    }

    // like get() but returns a mutable pointer to the entry, or null if the
    // key is absent. used to mark an element as a reference (entry.ref)
    pub fn getPtr(self: *PhpArray, raw_key: Key) ?*Entry {
        const key = normalizeKey(raw_key);
        if (key == .int) {
            const idx = key.int;
            if (idx >= 0) {
                const uidx: usize = @intCast(idx);
                if (uidx < self.entries.items.len) {
                    const entry = &self.entries.items[uidx];
                    if (entry.key == .int and entry.key.int == idx) return entry;
                }
            }
        }
        if (key == .string) {
            if (self.string_index.get(key.string.bytes())) |idx| return &self.entries.items[idx];
            return null;
        }
        if (!self.mayHoldInt(key.int)) return null;
        for (self.entries.items) |*entry| {
            if (entry.key.eql(key)) return entry;
        }
        return null;
    }

    pub fn length(self: *const PhpArray) i64 {
        return @intCast(self.entries.items.len);
    }

    // Build off to the side: a failed rebuild leaves the old index intact.
    // Callers that mutate entries first must instead preflight capacity before
    // mutation and use rebuildStringIndexAssumeCapacity for their commit.
    pub fn rebuildStringIndex(self: *PhpArray, allocator: std.mem.Allocator) !void {
        var index: std.StringHashMapUnmanaged(usize) = .{};
        errdefer index.deinit(allocator);
        {
            const growth = beginIndexGrowth(allocator);
            defer endIndexGrowth(growth);
            for (self.entries.items, 0..) |entry, i| {
                if (entry.key == .string) try index.put(allocator, entry.key.string.bytes(), i);
            }
        }
        self.string_index.deinit(allocator);
        self.string_index = index;
        self.settleMemory(allocator);
    }

    // Reserve an upper bound on the number of string-keyed entries AFTER the
    // caller's mutation. No entries or index contents change if this fails.
    pub fn reserveStringIndex(self: *PhpArray, allocator: std.mem.Allocator, string_count: usize) !void {
        const count = std.math.cast(u32, string_count) orelse return error.OutOfMemory;
        {
            const growth = beginIndexGrowth(allocator);
            defer endIndexGrowth(growth);
            try self.string_index.ensureTotalCapacity(allocator, count);
        }
        self.settleMemory(allocator);
    }

    pub fn rebuildStringIndexAssumeCapacity(self: *PhpArray) void {
        self.string_index.clearRetainingCapacity();
        for (self.entries.items, 0..) |entry, i| {
            if (entry.key == .string) self.string_index.putAssumeCapacity(entry.key.string.bytes(), i);
        }
    }

    pub fn remove(self: *PhpArray, key: Key) void {
        var remove_idx: ?usize = null;
        if (key == .string) {
            if (self.string_index.fetchRemove(key.string.bytes())) |kv| {
                remove_idx = kv.value;
            }
        }
        if (remove_idx == null) {
            var i: usize = 0;
            while (i < self.entries.items.len) {
                if (self.entries.items[i].key.eql(key)) {
                    remove_idx = i;
                    break;
                }
                i += 1;
            }
        }
        if (remove_idx) |idx| {
            const removed = self.entries.orderedRemove(idx);
            // php leaves a hole where the element was, so positions past it
            // keep naming the same elements: the internal pointer and live
            // iterators move back with the entries that shift
            if (idx < self.cursor and self.cursor != std.math.maxInt(usize)) self.cursor -= 1;
            if (self.iter_log) |log| log.changes.append(std.heap.c_allocator, .{ .kind = .remove, .at = @intCast(idx) }) catch {};
            if (removed.ref) |cell| unbindCell(cell);
            if (removed.key == .string) removed.key.string.release();
            // rebuild string index for shifted entries
            var it = self.string_index.iterator();
            while (it.next()) |entry| {
                if (entry.value_ptr.* > idx) {
                    entry.value_ptr.* -= 1;
                }
            }
        }
    }
};

const Chunk = @import("../pipeline/bytecode.zig").Chunk;
const ObjFunction = @import("../pipeline/bytecode.zig").ObjFunction;

pub const ArrayRefBinding = struct {
    cell: *Value,
    array: *PhpArray,
    key: PhpArray.Key,
};

pub const ObjectRefBinding = struct {
    cell: *Value,
    object: *PhpObject,
    prop_name: []const u8,
};

pub const StaticPropRefBinding = struct {
    cell: *Value,
    class_name: []const u8,
    prop_name: []const u8,
};

// a destination an lvalue-reference cell mirrors into. the cell pointer is the
// KEY in RefIndex.fwd, so it's not repeated here. propagateCellWrite(cell) looks
// the cell up and writes every target in its list (a cell can mirror several -
// e.g. a referenced array element that survived a `$d = $c` clone binds the
// entry in BOTH arrays)
pub const BindingTarget = union(enum) {
    array: struct { array: *PhpArray, key: PhpArray.Key },
    object: struct { object: *PhpObject, prop_name: []const u8 },
    static: struct { class_name: []const u8, prop_name: []const u8 },
    // a closure's by-reference capture: the capture entry mirrors (and owns
    // a reference to) the cell's value for the closure instance's lifetime
    capture: struct { closure: *PhpObject, var_name: []const u8 },
};

// reverse index key for the prop/static sync direction (a DIRECT write to
// $obj->prop / Class::$s must update any cell bound to it). keyed by the
// storage location, value is the list of cells mirroring it
pub const PropRefKey = struct {
    object: ?*PhpObject, // null for a static prop
    class_name: []const u8, // "" for an instance prop
    prop_name: []const u8,

    pub fn eql(a: PropRefKey, b: PropRefKey) bool {
        return a.object == b.object and
            std.mem.eql(u8, a.class_name, b.class_name) and
            std.mem.eql(u8, a.prop_name, b.prop_name);
    }
    pub fn hash(self: PropRefKey) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(std.mem.asBytes(&self.object));
        h.update(self.class_name);
        h.update(self.prop_name);
        return h.final();
    }
};

const PropRefKeyContext = struct {
    pub fn hash(_: PropRefKeyContext, k: PropRefKey) u64 {
        return k.hash();
    }
    pub fn eql(_: PropRefKeyContext, a: PropRefKey, b: PropRefKey) bool {
        return a.eql(b);
    }
};

// cell-keyed binding registry. fwd: cell -> targets it mirrors (the O(1)
// propagateCellWrite source). prop_rev: storage location -> cells mirroring it
// (the O(1) syncObjPropRefs/syncStaticPropRefs source). lives behind a pointer
// on the VM so the hot interpreter struct stays a single nullable pointer wider
pub const RefIndex = struct {
    pub const OwnerId = u64;
    pub const OwnedBinding = struct { cell: *Value, target: BindingTarget };
    // where one of the cell's bindings sits: its owner's list and index there
    const CellOwner = struct { owner: OwnerId, pos: u32 };
    // a cell's bindings; nearly every cell has one, kept inline
    const CellOwners = struct {
        first: CellOwner,
        more: std.ArrayListUnmanaged(CellOwner) = .empty,

        fn len(p: *const CellOwners) usize {
            return 1 + p.more.items.len;
        }
        fn at(p: *CellOwners, i: usize) *CellOwner {
            return if (i == 0) &p.first else &p.more.items[i - 1];
        }
        // the caller drops the whole entry instead when this is the last one
        fn removeAt(p: *CellOwners, i: usize) void {
            if (i == 0) p.first = p.more.pop().? else _ = p.more.swapRemove(i - 1);
        }
    };

    fwd: std.AutoHashMapUnmanaged(*Value, std.ArrayListUnmanaged(BindingTarget)) = .{},
    prop_rev: std.HashMapUnmanaged(PropRefKey, std.ArrayListUnmanaged(*Value), PropRefKeyContext, 80) = .{},
    by_owner: std.AutoHashMapUnmanaged(OwnerId, std.ArrayListUnmanaged(OwnedBinding)) = .{},
    // each cell's bindings by owner and position, so finding, deduplicating
    // and removing a binding touch only that cell's few entries, never every
    // binding an owner holds (a frame or the persistent owner can hold
    // thousands)
    cell_owners: std.AutoHashMapUnmanaged(*Value, CellOwners) = .{},
    // the property names bindings refer to, copied once and kept until clear,
    // so a binding never borrows bytes its creator may free
    names: std.StringHashMapUnmanaged(void) = .{},
    next_owner: OwnerId = 1,

    pub fn createOwner(self: *RefIndex) OwnerId {
        const owner = self.next_owner;
        self.next_owner += 1;
        return owner;
    }

    fn bindingAt(self: *RefIndex, at: CellOwner) OwnedBinding {
        return self.by_owner.getPtr(at.owner).?.items[at.pos];
    }

    // the index of owner's binding of cell to target in the cell's entries
    fn findBinding(self: *RefIndex, pairs: *CellOwners, owner: ?OwnerId, target: BindingTarget) ?usize {
        for (0..pairs.len()) |i| {
            const at = pairs.at(i).*;
            if (owner) |o| if (at.owner != o) continue;
            if (targetEql(self.bindingAt(at).target, target)) return i;
        }
        return null;
    }

    pub fn addOwned(self: *RefIndex, a: std.mem.Allocator, owner: OwnerId, cell: *Value, given: BindingTarget) !void {
        std.debug.assert(owner != 0);
        const target: BindingTarget = switch (given) {
            .object => |o| .{ .object = .{ .object = o.object, .prop_name = try self.keepName(a, o.prop_name) } },
            .static => |st| .{ .static = .{ .class_name = st.class_name, .prop_name = try self.keepName(a, st.prop_name) } },
            .array, .capture => given,
        };
        if (self.cell_owners.getPtr(cell)) |pairs| {
            if (self.findBinding(pairs, owner, target) != null) return;
        }
        try self.cell_owners.ensureUnusedCapacity(a, 1);
        const list = try self.by_owner.getOrPut(a, owner);
        if (!list.found_existing) list.value_ptr.* = .empty;
        const at: CellOwner = .{ .owner = owner, .pos = @intCast(list.value_ptr.items.len) };
        if (self.cell_owners.getPtr(cell)) |pairs| try pairs.more.append(a, at);
        errdefer self.dropCellEntry(a, cell, at);
        try list.value_ptr.append(a, .{ .cell = cell, .target = target });
        if (!self.cell_owners.contains(cell)) self.cell_owners.putAssumeCapacity(cell, .{ .first = at });
        try self.addForward(a, cell, target);
        switch (target) {
            .object => |o| try self.addPropRev(a, .{ .object = o.object, .class_name = "", .prop_name = o.prop_name }, cell),
            .static => |s| try self.addPropRev(a, .{ .object = null, .class_name = s.class_name, .prop_name = s.prop_name }, cell),
            .array, .capture => {},
        }
    }

    fn dropCellEntry(self: *RefIndex, a: std.mem.Allocator, cell: *Value, at: CellOwner) void {
        const pairs = self.cell_owners.getPtr(cell) orelse return;
        for (0..pairs.len()) |i| {
            if (pairs.at(i).owner != at.owner or pairs.at(i).pos != at.pos) continue;
            if (pairs.len() == 1) {
                pairs.more.deinit(a);
                _ = self.cell_owners.remove(cell);
            } else pairs.removeAt(i);
            return;
        }
    }

    // removes the binding at owner's pos, whose cell entry is already gone;
    // the binding moved into its place gets its entry's position fixed
    fn removeOwnedAt(self: *RefIndex, a: std.mem.Allocator, owner: OwnerId, pos: u32) void {
        const list = self.by_owner.getPtr(owner) orelse return;
        const last: u32 = @intCast(list.items.len - 1);
        _ = list.swapRemove(pos);
        if (pos != last) {
            const moved = list.items[pos];
            const pairs = self.cell_owners.getPtr(moved.cell).?;
            for (0..pairs.len()) |i| {
                const at = pairs.at(i);
                if (at.owner == owner and at.pos == last) {
                    at.pos = pos;
                    break;
                }
            }
        }
        if (list.items.len == 0) {
            list.deinit(a);
            _ = self.by_owner.remove(owner);
        }
    }

    // removes the cell's binding at index i of its entries
    fn removeBinding(self: *RefIndex, a: std.mem.Allocator, cell: *Value, i: usize) void {
        const pairs = self.cell_owners.getPtr(cell).?;
        const at = pairs.at(i).*;
        if (pairs.len() == 1) {
            pairs.more.deinit(a);
            _ = self.cell_owners.remove(cell);
        } else pairs.removeAt(i);
        self.removeOwnedAt(a, at.owner, at.pos);
    }

    fn keepName(self: *RefIndex, a: std.mem.Allocator, name: []const u8) ![]const u8 {
        const gop = try self.names.getOrPut(a, name);
        if (!gop.found_existing) {
            gop.key_ptr.* = a.dupe(u8, name) catch |err| {
                self.names.removeByPtr(gop.key_ptr);
                return err;
            };
        }
        return gop.key_ptr.*;
    }

    pub fn releaseOwner(self: *RefIndex, a: std.mem.Allocator, owner: OwnerId) void {
        const removed = self.by_owner.fetchRemove(owner) orelse return;
        var bindings = removed.value;
        defer bindings.deinit(a);
        for (bindings.items, 0..) |binding, pos| self.dropCellEntry(a, binding.cell, .{ .owner = owner, .pos = @intCast(pos) });
        for (bindings.items) |binding| {
            if (!self.edgeHasOwner(binding.cell, binding.target)) self.removeTarget(a, binding.cell, binding.target);
        }
    }

    pub fn transferCell(self: *RefIndex, a: std.mem.Allocator, from: OwnerId, to: OwnerId, cell: *Value) !void {
        while (self.cell_owners.getPtr(cell)) |pairs| {
            const i = for (0..pairs.len()) |i| {
                if (pairs.at(i).owner == from) break i;
            } else return;
            const target = self.bindingAt(pairs.at(i).*).target;
            try self.addOwned(a, to, cell, target);
            const now = self.findBinding(self.cell_owners.getPtr(cell).?, from, target).?;
            self.removeBinding(a, cell, now);
        }
    }

    pub fn removeOwnedTarget(self: *RefIndex, a: std.mem.Allocator, owner: OwnerId, cell: *Value, target: BindingTarget) void {
        if (self.cell_owners.getPtr(cell)) |pairs| {
            if (self.findBinding(pairs, owner, target)) |i| self.removeBinding(a, cell, i);
        }
        if (!self.edgeHasOwner(cell, target)) self.removeTarget(a, cell, target);
    }

    pub fn removeTargetAllOwners(self: *RefIndex, a: std.mem.Allocator, cell: *Value, target: BindingTarget) void {
        while (self.cell_owners.getPtr(cell)) |pairs| {
            const i = self.findBinding(pairs, null, target) orelse break;
            self.removeBinding(a, cell, i);
        }
        self.removeTarget(a, cell, target);
    }

    pub fn ownerBindings(self: *RefIndex, owner: OwnerId) ?[]const OwnedBinding {
        const list = self.by_owner.getPtr(owner) orelse return null;
        return list.items;
    }

    fn edgeHasOwner(self: *RefIndex, cell: *Value, target: BindingTarget) bool {
        const pairs = self.cell_owners.getPtr(cell) orelse return false;
        return self.findBinding(pairs, null, target) != null;
    }

    pub fn addForward(self: *RefIndex, a: std.mem.Allocator, cell: *Value, target: BindingTarget) !void {
        const gop = try self.fwd.getOrPut(a, cell);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        for (gop.value_ptr.items) |existing| {
            if (targetEql(existing, target)) return;
        }
        try gop.value_ptr.append(a, target);
        if (target == .object or target == .static) cellOf(cell).binders += 1;
    }

    pub fn addPropRev(self: *RefIndex, a: std.mem.Allocator, key: PropRefKey, cell: *Value) !void {
        const gop = try self.prop_rev.getOrPut(a, key);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        for (gop.value_ptr.items) |existing| {
            if (existing == cell) return;
        }
        try gop.value_ptr.append(a, cell);
    }

    fn targetEql(a: BindingTarget, b: BindingTarget) bool {
        if (@intFromEnum(a) != @intFromEnum(b)) return false;
        return switch (a) {
            .array => |x| x.array == b.array.array and x.key.eql(b.array.key),
            .object => |x| x.object == b.object.object and std.mem.eql(u8, x.prop_name, b.object.prop_name),
            .static => |x| std.mem.eql(u8, x.class_name, b.static.class_name) and std.mem.eql(u8, x.prop_name, b.static.prop_name),
            .capture => |x| x.closure == b.capture.closure and std.mem.eql(u8, x.var_name, b.capture.var_name),
        };
    }

    // remove ONE specific target from a cell's forward list (frame teardown of a
    // single binding, unset of one element). a cell can have several targets - a
    // referenced element that survived `$d = $c` binds the entry in BOTH arrays -
    // so this removes only the matching one, leaving the others (e.g. the clone's
    // array-lifetime binding survives the binding frame). also scrubs prop_rev
    pub fn removeTarget(self: *RefIndex, a: std.mem.Allocator, cell: *Value, target: BindingTarget) void {
        var removed = false;
        if (self.fwd.getPtr(cell)) |list| {
            var i: usize = 0;
            while (i < list.items.len) {
                if (targetEql(list.items[i], target)) {
                    _ = list.swapRemove(i);
                    removed = true;
                } else i += 1;
            }
            if (list.items.len == 0) {
                list.deinit(a);
                _ = self.fwd.remove(cell);
            }
        }
        switch (target) {
            .object => |o| self.removePropRevCell(a, .{ .object = o.object, .class_name = "", .prop_name = o.prop_name }, cell),
            .static => |s| self.removePropRevCell(a, .{ .object = null, .class_name = s.class_name, .prop_name = s.prop_name }, cell),
            .array, .capture => {},
        }
        if (removed and (target == .object or target == .static)) unbindCell(cell);
    }

    // drop every target/cell associated with this cell (frame teardown, unset,
    // generator suspend). O(targets-for-this-cell), never a global scan
    pub fn removeCell(self: *RefIndex, a: std.mem.Allocator, cell: *Value) void {
        while (self.cell_owners.contains(cell)) self.removeBinding(a, cell, 0);
        if (self.fwd.fetchRemove(cell)) |kv| {
            var list = kv.value;
            // also scrub this cell from any prop_rev lists it appears in
            for (list.items) |t| {
                switch (t) {
                    .object => |o| self.removePropRevCell(a, .{ .object = o.object, .class_name = "", .prop_name = o.prop_name }, cell),
                    .static => |s| self.removePropRevCell(a, .{ .object = null, .class_name = s.class_name, .prop_name = s.prop_name }, cell),
                    .array, .capture => {},
                }
            }
            list.deinit(a);
        }
    }

    fn removePropRevCell(self: *RefIndex, a: std.mem.Allocator, key: PropRefKey, cell: *Value) void {
        if (self.prop_rev.getPtr(key)) |list| {
            var i: usize = 0;
            while (i < list.items.len) {
                if (list.items[i] == cell) {
                    _ = list.swapRemove(i);
                } else i += 1;
            }
            if (list.items.len == 0) {
                list.deinit(a);
                _ = self.prop_rev.remove(key);
            }
        }
    }

    pub fn clear(self: *RefIndex, a: std.mem.Allocator) void {
        var owners = self.by_owner.valueIterator();
        while (owners.next()) |list| list.deinit(a);
        self.by_owner.clearRetainingCapacity();
        var cells = self.cell_owners.valueIterator();
        while (cells.next()) |pairs| pairs.more.deinit(a);
        self.cell_owners.clearRetainingCapacity();
        var it = self.fwd.valueIterator();
        while (it.next()) |list| list.deinit(a);
        self.fwd.clearRetainingCapacity();
        var it2 = self.prop_rev.valueIterator();
        while (it2.next()) |list| list.deinit(a);
        self.prop_rev.clearRetainingCapacity();
        var names = self.names.keyIterator();
        while (names.next()) |name| a.free(name.*);
        self.names.clearRetainingCapacity();
    }

    pub fn deinit(self: *RefIndex, a: std.mem.Allocator) void {
        self.clear(a);
        self.fwd.deinit(a);
        self.prop_rev.deinit(a);
        self.by_owner.deinit(a);
        self.cell_owners.deinit(a);
        self.names.deinit(a);
    }
};

pub const Generator = struct {
    // refcount Stage 2: every live Value handle bumps this. 0 means
    // unreachable; the VM runs closeGenerator + releases gen.vars at that
    // point. starts at 0; new_gen op + push retain to 1
    refcount: u32 = 0,
    // the Generator object's handle
    handle: u32 = 0,
    // the Closure object the generator came from, kept alive with it
    closure: ?*PhpObject = null,
    state: State = .created,
    func: *const ObjFunction,
    ip: usize = 0,
    vars: std.StringHashMapUnmanaged(Value) = .{},
    locals: std.ArrayListUnmanaged(Value) = .empty,
    stack: std.ArrayListUnmanaged(Value) = .empty,
    ref_slots: std.StringHashMapUnmanaged(*Value) = .{},
    // the reference index owner of its frame's bindings while it waits
    ref_owner: RefIndex.OwnerId = 0,
    // the class static:: names in its body (a static method called through
    // a subclass)
    called_class: ?[]const u8 = null,
    // the arguments passed past the declared parameters, for func_get_args
    extra_args: std.ArrayListUnmanaged(Value) = .empty,
    base_sp: usize = 0,
    current_value: Value = .null,
    current_key: Value = .null,
    // the reference cell a by-reference yield handed out, which a foreach by
    // reference binds its variable to. the generator's frame keeps it bound
    current_ref: ?*Value = null,
    return_value: Value = .null,
    implicit_key: i64 = 0,
    handler_count: usize = 0,
    saved_handlers: std.ArrayListUnmanaged(SavedHandler) = .empty,
    // the exceptions finally blocks hold while it is suspended (their
    // operand slots, as offsets from base_sp): a later exception still
    // takes them as its previous
    saved_held: std.ArrayListUnmanaged(SavedHeld) = .empty,
    delegate: ?DelegateState = null,
    // while this generator runs as the delegate of a yield from, the
    // generator waiting in it (backtraces show the chain, as php's do)
    delegator: ?*Generator = null,
    pending_throw: ?Value = null,
    // throw() stops a yield from over an array or iterator: the delegate is
    // released once the exception is in the generator's frame, so the
    // destructors it runs see that frame, as zend_generator_throw_exception
    drop_delegate_on_throw: bool = false,
    // a delegate generator whose exception is thrown into this one: freed
    // once the exception is in this generator's frame (php frees it while
    // unwinding the yield from)
    release_after_throw: ?*Generator = null,
    // the delegate it waits on in yield from was aborted without returning:
    // its next resume throws php's ClosedGeneratorException at the yield from
    pending_closed_delegate: bool = false,
    // a yield from has just taken its delegate, which gives its first value
    // when the generator's resume goes on
    delegate_pending: bool = false,
    // in the collector's candidate list
    cycle_queued: bool = false,
    // its place in the collector's root buffer (VM.gcTakeSlot), 0 when not
    // queued: php's GC_ADDRESS, which orders the garbage's destructors
    gc_slot: u32 = 0,
    // php's ZEND_GENERATOR_FORCED_CLOSE: destroyed while suspended, it runs
    // its finally blocks and may not yield again
    forced_close: bool = false,
    // php's ZEND_GENERATOR_IN_FIBER: resumed (or resumed through) inside a
    // fiber, and not back from that resume yet
    in_fiber: bool = false,
    pooled: bool = false,
    // how often it has been resumed
    resumes: u32 = 0,
    // php's AT_FIRST_YIELD: set when a method or foreach starts the
    // generator, cleared by the next resume. the only point a started
    // generator may be rewound
    at_first_yield: bool = false,
    // php's value is no longer UNDEF: the generator has yielded
    has_value: bool = false,
    // php's retval is set: the generator returned, rather than being
    // aborted by an exception or destroyed
    has_return: bool = false,

    pub const SavedHandler = struct {
        catch_ip: usize,
        sp_offset: usize,
        chunk: *const Chunk,
    };

    pub const SavedHeld = struct {
        sp_offset: usize,
        exception: *PhpObject,
    };

    pub const DelegateState = union(enum) {
        gen: *Generator,
        array: struct { arr: *PhpArray, index: usize },
        // php's zend_object_iterator over a Traversable: the Iterator, and
        // how many values it has given
        iterator: struct { obj: *PhpObject, index: usize },
    };

    pub const State = enum { created, suspended, running, completed };

    pub fn deinit(self: *Generator, allocator: std.mem.Allocator) void {
        self.extra_args.deinit(allocator);
        self.saved_handlers.deinit(allocator);
        self.saved_held.deinit(allocator);
        self.vars.deinit(allocator);
        self.locals.deinit(allocator);
        self.stack.deinit(allocator);
        var refs = self.ref_slots;
        self.ref_slots = .{};
        var rit = refs.valueIterator();
        while (rit.next()) |cell| unbindCell(cell.*);
        refs.deinit(allocator);
    }

    pub fn retain(self: *Generator) void {
        self.refcount +%= 1;
    }
};

pub const Fiber = struct {
    // refcount Stage 2: every live Value handle bumps this. 0 means
    // unreachable; the VM runs releaseFiberNative + drops saved state at
    // that point. starts at 0; new_fiber + push retain to 1
    refcount: u32 = 0,
    // the Fiber object's handle
    handle: u32 = 0,
    state: State = .created,
    callable: Value = .null,
    // the method the callable named, resolved in the scope that made the
    // fiber (zend_fcall_info_init): its function, the $this it inferred for
    // [A::class, 'm'] or "A::m" inside a method of A (held by the fiber, as
    // php 8.5.13's fci.object is), and the class static:: names
    entry_name: ?[]const u8 = null,
    entry_this: ?*PhpObject = null,
    entry_class: ?[]const u8 = null,

    suspend_value: Value = .null,
    return_value: Value = .null,
    pooled: bool = false,
    // php's ZEND_FIBER_FLAG_THREW: it ended with an exception
    threw: bool = false,
    // php's ZEND_FIBER_FLAG_BAILOUT: it ended with a fatal error
    bailed: bool = false,
    // php's ZEND_FIBER_FLAG_DESTROYED: it is being force-closed
    destroyed: bool = false,
    // in the collector's candidate list
    cycle_queued: bool = false,
    // its place in the collector's root buffer (VM.gcTakeSlot), 0 when not
    // queued: php's GC_ADDRESS, which orders the garbage's destructors
    gc_slot: u32 = 0,
    // its own error_reporting while it is suspended (php's fiber vm state),
    // and the levels its open @ regions will restore
    saved_level: ?i64 = null,
    silence_saved: std.ArrayListUnmanaged(i64) = .empty,
    // the machine stack its code runs on and what a suspension in place
    // keeps (the vm's FiberNative), from its start until it ends
    native: ?*anyopaque = null,

    pub const State = enum { created, running, suspended, terminated };

    pub fn deinit(self: *Fiber, allocator: std.mem.Allocator) void {
        self.silence_saved.deinit(allocator);
        self.silence_saved = .empty;
    }

    pub fn retain(self: *Fiber) void {
        self.refcount +%= 1;
    }
};

// the raw pointers a native class keeps on an instance, tagged with the
// binding that owns them so one binding's pointer never reaches another's
// code. up to three addresses: a libxml node with its document and an
// iteration cursor, a curl easy handle with its header list and share
pub const NativeHandle = struct {
    kind: Kind = .none,
    ptr: usize = 0,
    aux: usize = 0,
    extra: usize = 0,

    pub const Kind = enum(u32) {
        none = 0,
        curl,
        curl_share,
        curl_multi,
        dom,
        gd,
        gmp,
        collator,
        number_formatter,
        date_formatter,
        calendar,
        break_iterator,
        transliterator,
        ldap,
        ldap_result,
        mysqli,
        mysqli_result,
        // a PDO object's handle and a PDOStatement's (pdo/driver.zig), a PDORow's
        // statement
        pdo_dbh,
        pdo_stmt,
        pdo_row,
        pdo_mysql,
        pdo_mysql_stmt,
        pdo_pgsql,
        pdo_pgsql_stmt,
        simplexml,
        websocket,
        xml_reader,
        xml_writer,
        pool,
        future,
        channel,
        buffer,
        list_formatter,
        // intl's IntlTimeZone, IntlDatePatternGenerator and IntlIterator
        // (stdlib/intl/): ptr is the object's state
        intl_timezone,
        intl_date_pattern_generator,
        intl_iterator,
        // MessageFormatter and IntlNumberRangeFormatter (stdlib/intl/)
        intl_message_formatter,
        intl_range_formatter,
        // UConverter, ResourceBundle and Spoofchecker (stdlib/intl/)
        intl_converter,
        intl_resource_bundle,
        intl_spoofchecker,
        // a WeakReference: ptr is its target until the target is freed
        weak_reference,
        // a Closure: ptr and aux are the instance name the vm keys the
        // closure's function, captures and statics by
        closure,
        // a Closure made from a callable (strlen(...), fromCallable): ptr is
        // its FakeClosure
        fake_closure,
        // a stream resource's php_stream state (streams.zig)
        stream,
        // a stream filter resource, a user filter's brigade and bucket
        stream_filter,
        stream_brigade,
        stream_bucket,
        // a HashContext's algorithm, context and hmac key (hash.zig)
        hash_context,
        // a DeflateContext's or InflateContext's z_stream (zlib_context.zig)
        zlib_context,
        // an Io\Poll\Context's and an Io\Poll\Watcher's state (io_poll.zig)
        poll_context,
        poll_watcher,
        // an OpenSSLCertificate's X509, an OpenSSLCertificateSigningRequest's
        // X509_REQ, an OpenSSLAsymmetricKey's EVP_PKEY with aux 1 for a
        // private key (openssl/openssl.zig)
        x509,
        x509_request,
        openssl_pkey,
        // an Openssl\Session's SSL_SESSION (openssl/openssl.zig)
        openssl_session,
        // a Uri\Rfc3986\Uri's or Uri\WhatWg\Url's parsed uri (uri.zig)
        uri,
        // a constructed BcMath\Number (bcmath.zig): no pointer, the value is
        // its properties; the kind routes casts and comparisons to the class
        bcmath_number,
        // an XMLParser's xml_parser state (xml/xml.zig)
        xml_parser,
        _,
    };

    const extension_base: u32 = 0x10000;

    pub fn extensionKind(id: u32) Kind {
        return @enumFromInt(extension_base + id);
    }

    pub fn extensionId(self: NativeHandle) ?u32 {
        const raw = @intFromEnum(self.kind);
        return if (raw >= extension_base) raw - extension_base else null;
    }

    pub fn addr(p: anytype) usize {
        return if (p) |q| @intFromPtr(q) else 0;
    }

    pub fn get(self: NativeHandle, comptime T: type, kind: Kind) ?*T {
        if (self.kind != kind or self.ptr == 0) return null;
        return @ptrFromInt(self.ptr);
    }

    pub fn getAux(self: NativeHandle, comptime T: type, kind: Kind) ?*T {
        if (self.kind != kind or self.aux == 0) return null;
        return @ptrFromInt(self.aux);
    }

    pub fn getExtra(self: NativeHandle, comptime T: type, kind: Kind) ?*T {
        if (self.kind != kind or self.extra == 0) return null;
        return @ptrFromInt(self.extra);
    }
};

// what a Closure made from a callable calls (php's fake closure): the
// callable it was made from, resolved to its registered spelling, and the
// class static:: names when it was made through self::/parent::/static::
pub const FakeClosure = struct {
    callable: Value,
    called_class: ?[]const u8 = null,
    // a first-class callable of a method __call or __callStatic answers:
    // php's trampoline takes `mixed ...$arguments` (zend_closure_from_frame),
    // where Closure::fromCallable's takes no parameters
    variadic_trampoline: bool = false,
};

pub const PhpObject = struct {
    class_name: []const u8,
    // dynamic and undeclared properties; the object owns every key's bytes
    properties: std.StringArrayHashMapUnmanaged(Value) = .{},
    slots: ?[]Value = null,
    slot_layout: ?*SlotLayout = null,
    // tracks which named properties have been explicitly unset by user code.
    // a slot can hold a default value of `.null` AND be considered "present"
    // (no __get triggered), so we need a side-channel to distinguish "unset"
    // from "null". needed by PHP's lazy-init via `unset($this->x); ... $this->x`
    // pattern that triggers __get. owns its keys like properties
    unset_slots: std.StringHashMapUnmanaged(void) = .{},
    lazy: ?*LazyState = null,

    // the object's handle, or a resource's number
    id: u32 = 0,
    resource: bool = false,
    // object refcounting (Stage 1). counts live references to this object,
    // including operand-stack slots. born at 0: the `new` opcode pushes the
    // result and `push` retains it to 1. every push retains, every pop/drop
    // releases, copyValue retains durable copies. when the count reaches 0 the
    // object is unreachable and __destruct runs. memory itself stays
    // arena-owned and is reclaimed in bulk at request end; the refcount only
    // governs destructor timing.
    refcount: u32 = 0,
    // transient scratch field for the cycle collector's trial-decrement pass
    scratch_rc: i32 = 0,
    // set once __destruct has run, so it never runs twice (refcount-zero path
    // and the end-of-request safety sweep must not double-fire it)
    destructed: bool = false,
    // __destruct ran and the object lived on (it stored $this somewhere, or
    // its destructor suspended a fiber): it is freed later without another
    // destructor call
    destructor_called: bool = false,
    // the references a garbage cycle held to this object when the cycle
    // collector set its refcount to 0, less those released since; an object
    // its destructor revives gets them back, so a later run can collect it
    gc_internal_refs: u32 = 0,
    pooled: bool = false,
    // allocated before a serve worker's first request (see PhpArray.builtin)
    builtin: bool = false,
    cycle_queued: bool = false,
    // its place in the collector's root buffer (VM.gcTakeSlot), 0 when not
    // queued: php's GC_ADDRESS, which orders the garbage's destructors
    gc_slot: u32 = 0,
    // a reference cell has targeted one of this object's properties; the
    // release path must detach those weak mirrors before the address is reused
    ref_mirrored: bool = false,
    // a WeakReference names this object (vm.weak_references)
    weakly_referenced: bool = false,
    // an enum case's object
    enum_case: bool = false,
    // php has built the object's property table (zobj->properties): a
    // listing, foreach or dynamic property made it. its element count then
    // only drops for an unset slot once the unset has released the old value
    table_built: bool = false,
    // the table holds copies of the declared properties' values, which
    // listings show instead of the slots (VM.frozen_tables)
    detached_table: bool = false,
    // Recursion flags
    recursion: u8 = 0,
    // native pointers behind a builtin or extension class live here, never
    // in properties, so php code cannot read or forge them
    native: NativeHandle = .{},
    // what the dynamic property table is counted at in the vm's memory
    // account beyond the bytes it takes (php's property HashTable is
    // smaller); undone when the table is freed, as PhpArray.mem_adj
    mem_adj: i64 = 0,
    // its part in huge blocks, as PhpArray.huge_adj
    huge_adj: i64 = 0,
    // entries of `properties` that are zphp's own state (`__` names), which
    // php's property table doesn't hold
    hidden_props: u32 = 0,
    // declared slots being unset whose old value is still being released
    // while the table exists: var_dump's count still includes them
    // (zend_std_unset_property sets HASH_FLAG_HAS_EMPTY_IND after the dtor)
    unsetting_slots: u16 = 0,

    pub const LazyState = struct {
        initializer: Value,
        proxy: bool = false,
        backing: ?*PhpObject = null,
        pending: []bool,
        skip_serialize: bool = false,
        running: bool = false,
        // a ghost's initializer runs while zend_lazy_object_init holds a
        // snapshot of the property table the object had: the first write to
        // the dynamic part separates it (separateTable)
        table_shared: bool = false,
    };

    // zend_array_dup of a property table the lazy-init snapshot shares: the
    // copy holds the declared properties' values as they are now instead of
    // pointing at their slots, so listings show those values from then on
    pub fn separateTable(self: *PhpObject) void {
        const state = self.lazy orelse return;
        state.table_shared = false;
        if (hooks().table_separate) |hook| hook.call(hook.ctx, self);
    }

    // the instance name of a Closure made from a closure expression (or bound
    // from one); null for every other object
    pub inline fn closureName(self: *const PhpObject) ?[]const u8 {
        if (self.native.kind != .closure) return null;
        const ptr: [*]const u8 = @ptrFromInt(self.native.ptr);
        return ptr[0..self.native.aux];
    }

    pub inline fn fakeClosure(self: *const PhpObject) ?*FakeClosure {
        return self.native.get(FakeClosure, .fake_closure);
    }

    // the callable a Closure made from one calls; null for every other object
    pub inline fn fakeCallable(self: *const PhpObject) Value {
        const state = self.fakeClosure() orelse return .null;
        return state.callable;
    }

    pub fn backingValue(self: *const PhpObject) Value {
        if (self.lazy) |state| if (state.backing) |obj| return .{ .object = obj };
        return .null;
    }

    // an initialized proxy's instance, followed through proxies whose
    // instance is a proxy too
    pub fn storage(self: *PhpObject) *PhpObject {
        var obj = self;
        var depth: usize = 0;
        while (obj.lazy) |state| {
            const next = state.backing orelse break;
            if (next == obj or depth == 64) break;
            obj = next;
            depth += 1;
        }
        return obj;
    }

    pub fn ownsDestructor(self: *const PhpObject) bool {
        return self.lazyInitializer() == .null and self.backingValue() == .null;
    }

    pub fn lazyInitializer(self: *const PhpObject) Value {
        const state = self.lazy orelse return .null;
        return state.initializer;
    }

    pub fn isLazySlot(self: *const PhpObject, name: []const u8, scope: ?[]const u8) bool {
        const state = self.lazy orelse return false;
        if (state.running or state.initializer == .null) return false;
        // php initializes on any access to a property the object doesn't
        // declare: it needs the real property table for it
        const index = self.getSlotIndexForScope(name, scope) orelse return true;
        return state.pending[index];
    }

    pub const SlotLayout = struct {
        names: []const []const u8,
        // mutable: set_prop_default patches an instance-property default after
        // class_decl (when a `self::CONST` default finally resolves)
        defaults: []Value,
        // PHP keeps each declaring class's private property in its own
        // storage slot - parent's `private $foo` and child's `private $foo`
        // are NOT the same slot. these parallel arrays let getSlotIndex
        // distinguish: for is_private[i]==true entries, match (name AND
        // declaring_classes[i]==scope). public/protected slots ignore scope
        declaring_classes: []const []const u8,
        is_private: []const bool,
        // instances get their file, line and trace when created
        throwable: bool = false,
        // false until this class's and its ancestors' deferred defaults ran
        // (see VM.resolveClassDefaults)
        defaults_ready: bool = true,
        // the slots by name for a layout with many (indexNames); null means
        // named() scans
        index: ?*NameIndex = null,

        // a name's first slot, and for each slot the next one of the same
        // name (names repeat for privates of different classes)
        pub const NameIndex = struct {
            first: std.StringHashMapUnmanaged(u32) = .empty,
            next: []u32 = &.{},
        };

        const no_slot = std.math.maxInt(u32);
        const indexed_slots = 8;

        // the slots named `name`, in slot order
        pub const Named = struct {
            layout: *const SlotLayout,
            name: []const u8,
            at: u32,

            pub fn next(self: *Named) ?usize {
                const names = self.layout.names;
                if (self.layout.index) |index| {
                    if (self.at == no_slot) return null;
                    const found = self.at;
                    self.at = index.next[found];
                    return found;
                }
                while (self.at < names.len) {
                    const i = self.at;
                    self.at += 1;
                    if (names[i].ptr == self.name.ptr or std.mem.eql(u8, names[i], self.name)) return i;
                }
                return null;
            }
        };

        pub fn named(self: *const SlotLayout, name: []const u8) Named {
            const start: u32 = if (self.index) |index| index.first.get(name) orelse no_slot else 0;
            return .{ .layout = self, .name = name, .at = start };
        }

        pub fn firstNamed(self: *const SlotLayout, name: []const u8) ?usize {
            var it = self.named(name);
            return it.next();
        }

        // build the index for a layout with many slots (allocated outside
        // memory_get_usage)
        pub fn indexNames(self: *SlotLayout, allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
            if (self.names.len <= indexed_slots or self.index != null) return;
            const untracked = memory.root(allocator);
            const index = try untracked.create(NameIndex);
            index.* = .{};
            errdefer {
                index.first.deinit(untracked);
                untracked.destroy(index);
            }
            index.next = try untracked.alloc(u32, self.names.len);
            errdefer untracked.free(index.next);
            try index.first.ensureTotalCapacity(untracked, @intCast(self.names.len));
            @memset(index.next, no_slot);
            // walking backwards, each slot links to the later one of its name
            var i = self.names.len;
            while (i > 0) {
                i -= 1;
                const slot = index.first.getOrPutAssumeCapacity(self.names[i]);
                if (slot.found_existing) index.next[i] = slot.value_ptr.*;
                slot.value_ptr.* = @intCast(i);
            }
            self.index = index;
        }

        pub fn freeIndex(self: *SlotLayout, allocator: std.mem.Allocator) void {
            const index = self.index orelse return;
            const untracked = memory.root(allocator);
            untracked.free(index.next);
            index.first.deinit(untracked);
            untracked.destroy(index);
            self.index = null;
        }
    };

    pub fn deinit(self: *PhpObject, allocator: std.mem.Allocator) void {
        if (self.lazy) |state| {
            allocator.free(state.pending);
            allocator.destroy(state);
        }
        for (self.properties.keys()) |name| allocator.free(name);
        if (self.mem_adj != 0 or self.huge_adj != 0) {
            if (memory.accountOf(allocator)) |account| {
                account.skew(-self.mem_adj);
                account.skewHuge(-self.huge_adj);
            }
            self.mem_adj = 0;
            self.huge_adj = 0;
        }
        self.properties.deinit(allocator);
        var unset_names = self.unset_slots.keyIterator();
        while (unset_names.next()) |name| allocator.free(name.*);
        self.unset_slots.deinit(allocator);
        if (self.slots) |s| allocator.free(s);
    }

    // increment the refcount (Stage 1). a method on PhpObject so value.zig
    // (PhpArray) can refcount object elements without importing the VM
    pub fn retain(self: *PhpObject) void {
        self.refcount +%= 1;
        traceObjRc(self, "retain");
    }

    pub fn isUnset(self: *const PhpObject, name: []const u8) bool {
        if (self.backingValue() == .object) return self.backingValue().object.isUnset(name);
        return self.unset_slots.contains(name);
    }

    pub fn markUnset(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8) !void {
        const gop = try self.unset_slots.getOrPut(allocator, name);
        if (gop.found_existing) return;
        gop.key_ptr.* = allocator.dupe(u8, name) catch |err| {
            self.unset_slots.removeByPtr(gop.key_ptr);
            return err;
        };
    }

    pub fn clearUnset(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8) void {
        if (self.unset_slots.count() == 0) return;
        const removed = self.unset_slots.fetchRemove(name) orelse return;
        allocator.free(removed.key);
    }

    // a property holding its own counted copy of bytes the caller keeps
    pub fn setCopiedString(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8, bytes: []const u8) !void {
        const owned = try PhpString.create(allocator, bytes);
        defer owned.release();
        try self.set(allocator, name, .{ .string = owned });
    }

    // stores an already-counted value; a new property's name is copied, so
    // callers may pass bytes that die with the call
    // php's property table against zphp's entry and index blocks: the skew
    // for all of it, and for what is in huge blocks
    fn propertyTableAdjust(count: usize, capacity: usize) struct { all: i64, huge: i64 } {
        if (capacity == 0) return .{ .all = 0, .huge = 0 };
        const size = std.math.ceilPowerOfTwo(usize, @max(count, 8)) catch return .{ .all = 0, .huge = 0 };
        const entries = memory.phpSize(capacity * (@sizeOf([]const u8) + @sizeOf(Value) + @sizeOf(u32)));
        const index: usize = if (capacity > 8) memory.phpSize((std.math.ceilPowerOfTwo(usize, capacity + capacity / 4) catch capacity) * 8) else 0;
        const php = phpPropertyTable(size);
        const huge = struct {
            fn of(bytes: usize) i64 {
                return if (memory.isHuge(bytes)) @intCast(bytes) else 0;
            }
        }.of;
        return .{
            .all = @as(i64, @intCast(php)) - @as(i64, @intCast(entries + index)),
            .huge = huge(php) - huge(entries) - huge(index),
        };
    }

    // the bytes php's property table takes for `count` properties
    fn phpPropertyTable(count: usize) usize {
        const size = std.math.ceilPowerOfTwo(usize, @max(count, 8)) catch return std.math.maxInt(usize);
        return memory.phpSize(size *| 40);
    }

    const PropertyGrowth = struct {
        account: ?*memory.MemoryAccount = null,
        outer: ?memory.MemoryAccount.PhpRequest = null,
        all: i64 = 0,
        huge: i64 = 0,
    };

    // the table is about to grow: memory_limit checks php's table for it,
    // and the count moves to php's size with the allocation
    fn beginPropertyGrowth(self: *PhpObject, allocator: std.mem.Allocator, entries: usize, capacity: usize, count: usize) PropertyGrowth {
        if (entries != capacity) return .{};
        const account = memory.accountOf(allocator) orelse return .{};
        const want = propertyTableAdjust(count + 1, (entries + 1) + (entries + 1) / 2 + 8);
        const growth: PropertyGrowth = .{ .account = account, .outer = account.php_request, .all = want.all, .huge = want.huge };
        account.php_request = .{
            .old = if (capacity == 0) 0 else phpPropertyTable(count),
            .new = phpPropertyTable(count + 1),
            .in_place = false,
            .skew = want.all - self.mem_adj,
            .huge_skew = want.huge - self.huge_adj,
        };
        return growth;
    }

    fn endPropertyGrowth(self: *PhpObject, growth: PropertyGrowth) void {
        const account = growth.account orelse return;
        if (account.php_request.?.applied) {
            self.mem_adj = growth.all;
            self.huge_adj = growth.huge;
        }
        account.php_request = growth.outer;
    }

    fn skewProperties(self: *PhpObject, allocator: std.mem.Allocator, count: usize, capacity: usize) void {
        const account = memory.accountOf(allocator) orelse return;
        const want = propertyTableAdjust(count, capacity);
        account.skew(want.all - self.mem_adj);
        self.mem_adj = want.all;
        if (want.huge != self.huge_adj) {
            account.skewHuge(want.huge - self.huge_adj);
            self.huge_adj = want.huge;
        }
    }

    // a name zphp keeps its own state under (object_properties.isInternalState
    // without the class check): php's table never has it
    fn isHiddenName(name: []const u8) bool {
        return std.mem.startsWith(u8, name, "__");
    }

    // how many entries php's property table holds
    fn phpPropertyCount(self: *const PhpObject) usize {
        return self.properties.count() - self.hidden_props;
    }

    pub fn putProperty(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8, value: Value) !void {
        if (self.lazy) |state| if (state.table_shared) self.separateTable();
        self.table_built = true;
        // the table is counted at php's size for what it will hold before
        // it grows, so memory_limit checks that size
        const capacity = self.properties.capacity();
        const count = self.phpPropertyCount();
        defer if (self.properties.capacity() != capacity or (count > 8 and count & (count - 1) == 0)) self.skewProperties(allocator, self.phpPropertyCount(), self.properties.capacity());
        // php's table doubles at its own sizes, which zphp's storage may
        // have room for: memory_limit checks that growth here
        if (self.properties.count() != capacity and !isHiddenName(name) and phpPropertyTable(count) != phpPropertyTable(count + 1) and !self.properties.contains(name)) {
            if (memory.accountOf(allocator)) |account| if (!account.admitTableGrowth(phpPropertyTable(count), phpPropertyTable(count + 1), false)) return error.OutOfMemory;
        }
        const growth = self.beginPropertyGrowth(allocator, self.properties.count(), capacity, count);
        defer self.endPropertyGrowth(growth);
        const gop = try self.properties.getOrPut(allocator, name);
        if (gop.found_existing) {
            const old = gop.value_ptr.*;
            gop.value_ptr.* = value;
            releaseReplaced(old);
            return;
        }
        gop.key_ptr.* = allocator.dupe(u8, name) catch |err| {
            self.properties.swapRemoveAt(gop.index);
            return err;
        };
        gop.value_ptr.* = value;
        if (isHiddenName(name)) self.hidden_props += 1;
    }

    // a property stored under exactly this name, never in a declared slot
    // (php's property table written directly)
    pub fn setDynamic(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8, value: Value) !void {
        retainStored(value);
        try self.putProperty(allocator, name, value);
    }

    // the removed property's value, handed to the caller to release
    pub fn removeProperty(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8) ?Value {
        // unsetting a declared property empties its slot, not the table
        if (self.lazy) |state| if (state.table_shared and (self.properties.contains(name) or self.getSlotIndex(name) == null)) self.separateTable();
        const removed = self.properties.fetchOrderedRemove(name) orelse return null;
        if (isHiddenName(removed.key)) self.hidden_props -= 1;
        allocator.free(removed.key);
        return removed.value;
    }

    // removes the named properties in one pass (php's zend_hash_clean of a
    // table, where removing them one by one from the front would be
    // quadratic), handing their values to `released`; the rest keep their
    // order
    pub fn removeProperties(self: *PhpObject, allocator: std.mem.Allocator, names: *const std.StringHashMapUnmanaged(void), released: *std.ArrayListUnmanaged(Value)) !void {
        if (names.count() == 0) return;
        if (self.lazy) |state| if (state.table_shared) self.separateTable();
        try released.ensureUnusedCapacity(allocator, names.count());
        var kept: std.StringArrayHashMapUnmanaged(Value) = .{};
        try kept.ensureTotalCapacity(allocator, self.properties.count());
        // `names` may borrow the keys, so they are freed after the lookups
        for (self.properties.keys(), self.properties.values()) |name, value| {
            if (names.contains(name)) released.appendAssumeCapacity(value) else kept.putAssumeCapacity(name, value);
        }
        for (self.properties.keys()) |name| if (!kept.contains(name)) allocator.free(name);
        self.properties.deinit(allocator);
        self.properties = kept;
        self.hidden_props = 0;
        for (self.properties.keys()) |name| if (isHiddenName(name)) {
            self.hidden_props += 1;
        };
        self.skewProperties(allocator, self.phpPropertyCount(), self.properties.capacity());
    }

    // drops every property without releasing the values, which the caller
    // has already released or taken
    pub fn clearProperties(self: *PhpObject, allocator: std.mem.Allocator) void {
        for (self.properties.keys()) |name| allocator.free(name);
        self.properties.clearRetainingCapacity();
        self.hidden_props = 0;
        var unset_names = self.unset_slots.keyIterator();
        while (unset_names.next()) |name| allocator.free(name.*);
        self.unset_slots.clearRetainingCapacity();
    }

    pub fn getSlotIndex(self: *const PhpObject, name: []const u8) ?u16 {
        return self.getSlotIndexForScope(name, null);
    }

    // private props from different declaring classes are separate slots.
    // pass scope = the class doing the access (e.g. the current method's
    // class) so the right private slot is picked. scope == null falls back
    // to the FIRST matching slot (legacy callers, public access from
    // outside, native code without scope context)
    pub fn getSlotIndexForScope(self: *const PhpObject, name: []const u8, scope: ?[]const u8) ?u16 {
        const layout = self.slot_layout orelse return null;
        // first pass: exact match with scope-restricted privates
        var slots = layout.named(name);
        while (slots.next()) |i| {
            if (layout.is_private[i]) {
                if (scope) |sc| {
                    if (std.mem.eql(u8, sc, layout.declaring_classes[i])) return @intCast(i);
                }
                continue; // private slot but scope doesn't match - skip
            }
            return @intCast(i);
        }
        // second pass: scope didn't match any private, fall back to first
        // matching private (e.g. natives, reflection-like access from
        // outside a class hierarchy)
        if (scope == null) {
            if (layout.firstNamed(name)) |i| return @intCast(i);
        }
        return null;
    }

    pub fn get(self: *const PhpObject, name: []const u8) Value {
        return self.getForScope(name, null);
    }

    // an uninitialized typed property (its slot holds undef) reads as null
    // here; rawForScope tells the two apart
    pub fn getForScope(self: *const PhpObject, name: []const u8, scope: ?[]const u8) Value {
        const v = self.rawForScope(name, scope);
        return if (v == .undef) .null else v;
    }

    pub fn rawForScope(self: *const PhpObject, name: []const u8, scope: ?[]const u8) Value {
        if (self.backingValue() == .object) return self.backingValue().object.rawForScope(name, scope);
        if (self.slots) |s| {
            if (self.getSlotIndexForScope(name, scope)) |idx| return s[idx];
        }
        return self.properties.get(name) orelse .null;
    }

    pub fn set(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8, value: Value) !void {
        if (self.storage() != self) return self.storage().set(allocator, name, value);
        // the universal property-store choke point: the property takes a
        // reference to the value (callers pass raw values, never copyValue'd
        // ones) and the value it replaces is released through the VM's hook
        retainStored(value);
        // a reference bound to a private property that shadows another of
        // its name names the slot as "\x00Class\x00name"
        if (name.len > 0 and name[0] == 0) if (self.mangledPrivateSlot(name)) |idx| {
            const old = self.slots.?[idx];
            self.slots.?[idx] = value;
            releaseReplaced(old);
            return;
        };
        // a write resurrects a previously-unset property
        self.clearUnset(allocator, name);
        if (self.slots) |s| {
            if (self.getSlotIndex(name)) |idx| {
                const old = s[idx];
                s[idx] = value;
                releaseReplaced(old);
                return;
            }
        }
        try self.putProperty(allocator, name, value);
    }

    // the private slot "\x00Class\x00name" stands for
    pub fn mangledPrivateSlot(self: *const PhpObject, mangled: []const u8) ?u16 {
        const layout = self.slot_layout orelse return null;
        if (self.slots == null or mangled.len < 3 or mangled[0] != 0) return null;
        // an anonymous class's name holds a NUL of its own; the name follows the last
        const sep = 1 + (std.mem.lastIndexOfScalar(u8, mangled[1..], 0) orelse return null);
        const class = mangled[1..sep];
        const prop = mangled[sep + 1 ..];
        var slots = layout.named(prop);
        while (slots.next()) |i| {
            if (layout.is_private[i] and std.mem.eql(u8, layout.declaring_classes[i], class)) return @intCast(i);
        }
        return null;
    }

    // scope-aware variant for the set_prop opcode path where we know the
    // declaring class (private slots are picked correctly)
    pub fn setForScope(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8, value: Value, scope: ?[]const u8) !void {
        if (self.storage() != self) return self.storage().setForScope(allocator, name, value, scope);
        return self.setOwnForScope(allocator, name, value, scope);
    }

    // setForScope on the object's own table even when it is an initialized
    // proxy: a write whose target was fixed before the proxy initialized
    pub fn setOwnForScope(self: *PhpObject, allocator: std.mem.Allocator, name: []const u8, value: Value, scope: ?[]const u8) !void {
        retainStored(value);
        if (self.slots) |s| {
            if (self.getSlotIndexForScope(name, scope)) |idx| {
                self.clearUnset(allocator, name);
                const old = s[idx];
                s[idx] = value;
                releaseReplaced(old);
                return;
            }
        }
        // a dynamic property of the same name as an ancestor's private slot
        // the scope can't see leaves that slot unset
        if (self.slots == null or self.getSlotIndex(name) == null) self.clearUnset(allocator, name);
        try self.putProperty(allocator, name, value);
    }
};

pub const PhpString = struct {
    ptr: [*]const u8,
    len: usize,
    owner: ?*Owner = null,

    pub const Owner = struct {
        bytes: []u8,
        allocator: std.mem.Allocator,
        refcount: u32 = 1,
        release_queued: bool = false,
        // bytes[0..len] were found to be valid utf-8 when len == bytes.len;
        // an in-place append clears it
        utf8_valid: bool = false,
    };

    pub fn borrowed(value: []const u8) PhpString {
        return .{ .ptr = value.ptr, .len = value.len };
    }

    pub fn create(allocator: std.mem.Allocator, value: []const u8) !PhpString {
        return adopt(allocator, try allocator.dupe(u8, value));
    }

    pub fn adopt(allocator: std.mem.Allocator, value: []u8) !PhpString {
        errdefer allocator.free(value);
        const owner = try allocator.create(Owner);
        owner.* = .{ .bytes = value, .allocator = allocator };
        return .{ .ptr = value.ptr, .len = value.len, .owner = owner };
    }

    pub fn bytes(self: PhpString) []const u8 {
        return self.ptr[0..self.len];
    }

    pub fn format(self: PhpString, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll(self.bytes());
    }

    pub fn borrowedSlice(self: PhpString, start: usize, end: usize) PhpString {
        return .{ .ptr = self.ptr + start, .len = end - start, .owner = self.owner };
    }

    pub fn retainedSlice(self: PhpString, start: usize, end: usize) PhpString {
        self.retain();
        return self.borrowedSlice(start, end);
    }

    pub fn retain(self: PhpString) void {
        if (self.owner) |owner| owner.refcount += 1;
    }

    pub fn release(self: PhpString) void {
        const owner = self.owner orelse return;
        std.debug.assert(owner.refcount > 0);
        owner.refcount -= 1;
        if (owner.refcount == 0 and !owner.release_queued) destroyOwner(owner);
    }

    pub fn releaseDeferred(self: PhpString) ?*Owner {
        const owner = self.owner orelse return null;
        std.debug.assert(owner.refcount > 0);
        owner.refcount -= 1;
        return if (owner.refcount == 0) owner else null;
    }

    pub fn destroyOwner(owner: *Owner) void {
        const allocator = owner.allocator;
        allocator.free(owner.bytes);
        allocator.destroy(owner);
    }
};

// the classes that carry a resource's state, with the php type each reports
const resource_kinds = .{
    .{ "FileHandle", "stream" },
    .{ "DirectoryHandle", "stream" },
    .{ "StreamContext", "stream-context" },
    .{ "ProcessResource", "process" },
    .{ "StreamFilter", "stream filter" },
    .{ "StreamBrigade", "userfilter.bucket brigade" },
    .{ "StreamBucketResource", "userfilter.bucket" },
};

// a closed resource reports "Unknown", as php does once it is freed
pub fn resourceTypeName(r: *const PhpObject) []const u8 {
    if (resourceClosed(r)) return "Unknown";
    if (r.get("__persistent") == .bool) return "persistent stream";
    inline for (resource_kinds) |kind| if (std.mem.eql(u8, r.class_name, kind[0])) return kind[1];
    return r.class_name;
}

// unserialize must never build one of these as a plain object
pub fn isResourceClass(name: []const u8) bool {
    inline for (resource_kinds) |kind| if (std.mem.eql(u8, name, kind[0])) return true;
    return false;
}

pub fn resourceClosed(r: *const PhpObject) bool {
    const open = r.get("__open");
    return open == .bool and !open.bool;
}

// php computes powers with c's pow, whose results std.math.pow doesn't
// always reproduce (10.0 ** 23 is a tie between two doubles)
extern "c" fn pow(x: f64, y: f64) f64;
pub const c_pow = pow;

pub const Value = union(enum) {
    pub const String = PhpString;

    null,
    bool: bool,
    int: i64,
    float: f64,
    string: PhpString,
    array: *PhpArray,
    object: *PhpObject,
    generator: *Generator,
    fiber: *Fiber,
    // php's resource type (streams, contexts, processes). the payload is a
    // PhpObject so natives keep their state in its property bag, but scripts
    // never see it as an object; its id is the resource id
    resource: *PhpObject,
    // a local variable that was never assigned (or was unset): php's IS_UNDEF.
    // it lives only in a frame's local slots; every read turns it into null,
    // with "Undefined variable" where php warns, so it never reaches a value
    undef,

    // sentinel for "default = []" in function params - fillDefaults creates a fresh empty array
    var empty_array_sentinel: PhpArray = .{};
    pub const empty_array_default: Value = .{ .array = &empty_array_sentinel };

    pub fn isEmptyArrayDefault(self: Value) bool {
        return self == .array and self.array == &empty_array_sentinel;
    }

    // the instance name of a closure expression's Closure object
    pub inline fn closureName(self: Value) ?[]const u8 {
        return if (self == .object) self.object.closureName() else null;
    }

    // the type a php TypeError names: "bool" for either boolean, the class
    // for an object
    pub fn typeName(self: Value) []const u8 {
        return switch (self) {
            .bool => "bool",
            else => self.valueName(),
        };
    }

    // like typeName, but spells a boolean as its value ("true given"), as
    // php's value-name messages do
    pub fn valueName(self: Value) []const u8 {
        return switch (self) {
            .null, .undef => "null",
            .bool => |b| if (b) "true" else "false",
            .int => "int",
            .float => "float",
            .string => "string",
            .array => "array",
            // zend_zval_value_name gives a C string: an anonymous class's
            // name ends at its NUL
            .object => |o| o.class_name[0 .. std.mem.indexOfScalar(u8, o.class_name, 0) orelse o.class_name.len],
            .generator => "Generator",
            .fiber => "Fiber",
            .resource => "resource",
        };
    }

    pub fn isTruthy(self: Value) bool {
        return switch (self) {
            .null, .undef => false,
            .bool => |b| b,
            .int => |i| i != 0,
            .float => |f| f != 0.0,
            .string => |s| s.len > 0 and !std.mem.eql(u8, s.bytes(), "0"),
            .array => |a| a.entries.items.len > 0,
            .object => |o| if (nativeCast(o, .bool)) |v| v.bool else true,
            .generator, .fiber, .resource => true,
        };
    }

    pub fn isNull(self: Value) bool {
        return self == .null;
    }

    pub fn add(a: Value, b: Value) Value {
        return numericBinOp(a, b, .add);
    }

    pub fn subtract(a: Value, b: Value) Value {
        return numericBinOp(a, b, .sub);
    }

    pub fn multiply(a: Value, b: Value) Value {
        return numericBinOp(a, b, .mul);
    }

    pub fn divide(a: Value, b: Value) Value {
        const bv = toFloat(b);
        if (bv == 0.0) {
            const av = toFloat(a);
            if (av == 0.0) return .{ .float = std.math.nan(f64) };
            return .{ .float = if (av > 0.0) std.math.inf(f64) else -std.math.inf(f64) };
        }
        // operands as php converts them: a leading-numeric string ("123abc")
        // is the int its prefix spells
        const both_int = numericPromote(a) == .int_kind and numericPromote(b) == .int_kind;
        // both-int path: check exact divisibility in integer space so we don't
        // lose precision routing through f64 (PHP_INT_MAX is exactly divisible
        // by 7 but float div rounds the quotient down). PHP_INT_MIN / -1 stays
        // a float since the integer quotient overflows
        if (both_int) {
            const ai = toInt(a);
            const bi = toInt(b);
            if (bi != 0 and !(ai == std.math.minInt(i64) and bi == -1)) {
                if (@rem(ai, bi) == 0) return .{ .int = @divTrunc(ai, bi) };
            }
        }
        return .{ .float = toFloat(a) / bv };
    }

    fn isNumericIntString(s: []const u8) bool {
        if (s.len == 0) return false;
        var i: usize = 0;
        if (s[0] == '+' or s[0] == '-') i = 1;
        if (i >= s.len) return false;
        while (i < s.len) : (i += 1) {
            if (s[i] < '0' or s[i] > '9') return false;
        }
        return true;
    }

    pub fn modulo(a: Value, b: Value) Value {
        const bi = toInt(b);
        if (bi == 0) return .{ .float = std.math.nan(f64) };
        // php answers 0 for any % -1 instead of trapping on PHP_INT_MIN % -1
        if (bi == -1) return .{ .int = 0 };
        return .{ .int = @rem(toInt(a), bi) };
    }

    // php's safe_pow deprecation: the operands, as numbers, have a zero base
    // and a negative exponent (int ** non-negative int never gets there)
    pub fn powerOfZeroBase(a: Value, b: Value) bool {
        const na = numericPromote(a);
        const nb = numericPromote(b);
        if (na == .int_kind and nb == .int_kind) return nb.int_kind < 0 and na.int_kind == 0;
        return na.asFloat() == 0 and nb.asFloat() < 0;
    }

    pub fn power(a_in: Value, b_in: Value) Value {
        // operands as php's pow_function converts them: a numeric string is
        // the int or float it spells
        const na = numericPromote(a_in);
        const nb = numericPromote(b_in);
        // php's pow_function_base: int ** non-negative int by squaring, and
        // on overflow the rest in double from where it stopped
        if (na == .int_kind and nb == .int_kind and nb.int_kind >= 0) {
            var l1: i64 = 1;
            var l2: i64 = na.int_kind;
            var i: i64 = nb.int_kind;
            if (i == 0) return .{ .int = 1 };
            if (l2 == 0) return .{ .int = 0 };
            while (i >= 1) {
                if (@mod(i, 2) != 0) {
                    i -= 1;
                    const r = @mulWithOverflow(l1, l2);
                    if (r[1] != 0) return .{ .float = @as(f64, @floatFromInt(l1)) * @as(f64, @floatFromInt(l2)) * c_pow(@floatFromInt(l2), @floatFromInt(i)) };
                    l1 = r[0];
                } else {
                    i = @divTrunc(i, 2);
                    const r = @mulWithOverflow(l2, l2);
                    if (r[1] != 0) {
                        const dval = @as(f64, @floatFromInt(l2)) * @as(f64, @floatFromInt(l2));
                        return .{ .float = @as(f64, @floatFromInt(l1)) * c_pow(dval, @floatFromInt(i)) };
                    }
                    l2 = r[0];
                }
            }
            return .{ .int = l1 };
        }
        return .{ .float = c_pow(na.asFloat(), nb.asFloat()) };
    }

    pub fn negate(self: Value) Value {
        return switch (self) {
            .int => |i| if (i == std.math.minInt(i64))
                .{ .float = -@as(f64, @floatFromInt(i)) }
            else
                .{ .int = -i },
            .float => |f| .{ .float = -f },
            // php compiles -$a as $a * -1: a numeric string keeps its type
            else => numericBinOp(self, .{ .int = -1 }, .mul),
        };
    }

    fn arrayEqual(a: *PhpArray, b: *PhpArray, strict: bool) bool {
        if (a == b) return true;
        if (stack_limit.overflowed()) {
            compareFailed(.array_stack);
            return false;
        }
        // php's zend_hash_compare protects the first array only: the second
        // may be reached from the first without being recursive
        if (a.recursion & Recursion.gc != 0) {
            compareFailed(.nesting);
            return false;
        }
        a.recursion |= Recursion.gc;
        defer a.recursion &= ~Recursion.gc;
        if (a.entries.items.len != b.entries.items.len) return false;
        if (strict) {
            // strict: same key/value pairs in the same order
            for (a.entries.items, b.entries.items) |ea, eb| {
                if (!ea.key.eql(eb.key)) return false;
                if (!identical(ea.value, eb.value)) return false;
            }
            return true;
        }
        // loose: same key/value pairs regardless of order
        for (a.entries.items) |ea| {
            const bv = b.get(ea.key);
            if (bv == .null and equal(ea.value, .null)) {
                // null may legitimately equal a missing entry; need explicit presence check
                if (!hasKey(b, ea.key)) return false;
            }
            if (!equal(ea.value, bv)) return false;
        }
        return true;
    }

    fn hasKey(arr: *PhpArray, key: PhpArray.Key) bool {
        if (key == .string) return arr.string_index.contains(key.string.bytes());
        for (arr.entries.items) |e| if (e.key.eql(key)) return true;
        return false;
    }

    // php compares a resource by its id
    fn threeWay(a: f64, b: f64) i64 {
        if (a == b) return 0;
        return if (a < b) -1 else 1;
    }

    inline fn resourceAsId(v: Value) Value {
        return if (v == .resource) .{ .int = v.resource.id } else v;
    }

    pub fn equal(a_in: Value, b_in: Value) bool {
        const a = resourceAsId(a_in);
        const b = resourceAsId(b_in);
        if (a == .int and b == .int) return a.int == b.int;
        if (a == .object and b == .object) {
            if (a.object == b.object) return true;
            if (isClosureObject(a.object) or isClosureObject(b.object)) return closuresCompare(a.object, b.object) == 0;
            if (nativeCompare(a, b)) |order| return order == 0;
            if (!std.mem.eql(u8, a.object.class_name, b.object.class_name)) return false;
            return objectsCompareGuarded(a.object, b.object) == 0;
        }
        if (a == .object or b == .object or a == .fiber or b == .fiber) {
            if (nativeCompare(a, b)) |order| return order == 0;
            // zend_compare casts an object to bool against a bool
            if (a == .bool or b == .bool) return a.isTruthy() == b.isTruthy();
            return false;
        }
        if (a == .array and b == .array) return arrayEqual(a.array, b.array, false);
        if (a == .array or b == .array) {
            const arr_side = if (a == .array) a else b;
            const other = if (a == .array) b else a;
            if (other == .null) return arr_side.array.length() == 0;
            if (other == .bool) return arr_side.isTruthy() == other.bool;
            return false;
        }
        if (a == .null and b == .null) return true;
        // php 8: null compared to string converts null to "" and does string comparison
        if (a == .null and b == .string) return b.string.len == 0;
        if (b == .null and a == .string) return a.string.len == 0;
        if (a == .null) return !b.isTruthy();
        if (b == .null) return !a.isTruthy();
        // when one side is bool, both are cast to bool (PHP rule)
        if (a == .bool or b == .bool) return a.isTruthy() == b.isTruthy();
        if (a == .string and b == .string) return smartStrCompare(a.string.bytes(), b.string.bytes(), true) == 0;
        // php 8: a number against a non-numeric string compares as text;
        // an int's text is always numeric, a float's may not be (INF)
        if ((a == .int or a == .float) and b == .string and !isNumericString(b.string.bytes())) {
            var tmp_text: [1100]u8 = undefined;
            return a == .float and !std.math.isNan(a.float) and std.mem.eql(u8, doubleText(&tmp_text, a.float), b.string.bytes());
        }
        if ((b == .int or b == .float) and a == .string and !isNumericString(a.string.bytes())) {
            var tmp_text: [1100]u8 = undefined;
            return b == .float and !std.math.isNan(b.float) and std.mem.eql(u8, doubleText(&tmp_text, b.float), a.string.bytes());
        }
        return toFloat(a) == toFloat(b);
    }

    // a numeric string as _is_numeric_string_ex reads it: an integer, or a
    // double, where an integer too big for an int is a double that
    // overflowed (oflow its sign)
    const NumericText = struct { is_double: bool, lval: i64 = 0, dval: f64 = 0, oflow: i64 = 0 };

    fn numericText(s: []const u8) ?NumericText {
        if (!isNumericString(s)) return null;
        const ws = " \t\n\r\x0b\x0c";
        const t = std.mem.trim(u8, s, ws);
        const digits = if (t.len > 0 and (t[0] == '-' or t[0] == '+')) t[1..] else t;
        const integer = std.mem.indexOfAny(u8, digits, ".eE") == null;
        if (integer) {
            if (std.fmt.parseInt(i64, t, 10)) |n| return .{ .is_double = false, .lval = n, .dval = @floatFromInt(n) } else |_| {}
            return .{ .is_double = true, .dval = std.fmt.parseFloat(f64, t) catch 0, .oflow = if (t[0] == '-') -1 else 1 };
        }
        return .{ .is_double = true, .dval = std.fmt.parseFloat(f64, t) catch 0 };
    }

    // zendi_smart_streq / zendi_smart_strcmp: two numeric strings compare as
    // numbers, unless both are integers overflowed to the same side (the
    // doubles would lose the difference); anything else compares as text
    fn smartStrCompare(s1: []const u8, s2: []const u8, equality: bool) i64 {
        numeric: {
            const n1 = numericText(s1) orelse break :numeric;
            const n2 = numericText(s2) orelse break :numeric;
            if (n1.oflow != 0 and n1.oflow == n2.oflow and n1.dval - n2.dval == 0) break :numeric;
            if (n1.is_double or n2.is_double) {
                var d1 = n1.dval;
                var d2 = n2.dval;
                if (!n1.is_double) {
                    if (n2.oflow != 0) return if (equality) 1 else -n2.oflow;
                    d1 = @floatFromInt(n1.lval);
                } else if (!n2.is_double) {
                    if (n1.oflow != 0) return if (equality) 1 else n1.oflow;
                    d2 = @floatFromInt(n2.lval);
                } else if (d1 == d2 and !std.math.isFinite(d1)) break :numeric;
                if (equality) return @intFromBool(d1 != d2);
                const diff = d1 - d2;
                return if (diff > 0) 1 else if (diff < 0) -1 else 0;
            }
            return if (n1.lval > n2.lval) 1 else if (n1.lval < n2.lval) -1 else 0;
        }
        return switch (std.mem.order(u8, s1, s2)) {
            .lt => -1,
            .eq => 0,
            .gt => 1,
        };
    }

    pub fn isNumericString(s: []const u8) bool {
        var i: usize = 0;
        while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n' or s[i] == '\r' or s[i] == 0x0b or s[i] == 0x0c)) i += 1;
        if (i >= s.len) return false;
        if (s[i] == '-' or s[i] == '+') i += 1;
        if (i >= s.len) return false;
        var has_digit = false;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') {
            i += 1;
            has_digit = true;
        }
        if (i < s.len and s[i] == '.') {
            i += 1;
            while (i < s.len and s[i] >= '0' and s[i] <= '9') {
                i += 1;
                has_digit = true;
            }
        }
        if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
            i += 1;
            if (i < s.len and (s[i] == '-' or s[i] == '+')) i += 1;
            const exponent_start = i;
            while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
            if (i == exponent_start) return false;
        }
        while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n' or s[i] == '\r' or s[i] == 0x0b or s[i] == 0x0c)) i += 1;
        return has_digit and i == s.len;
    }

    pub fn identical(a: Value, b: Value) bool {
        if (@intFromEnum(a) != @intFromEnum(b)) return false;
        return switch (a) {
            .null, .undef => true,
            .bool => |ab| ab == b.bool,
            .int => |ai| ai == b.int,
            .float => |af| af == b.float,
            .string => |as_| std.mem.eql(u8, as_.bytes(), b.string.bytes()),
            .array => |ap| arrayEqual(ap, b.array, true),
            .object => |ao| ao == b.object,
            .generator => |ag| ag == b.generator,
            .fiber => |af| af == b.fiber,
            .resource => |ar| ar == b.resource,
        };
    }

    pub fn lessThan(a: Value, b: Value) bool {
        return compare(a, b) < 0;
    }

    // zend_double_to_str: a float as (string) prints it, with the precision
    // ini. the fast loop's copy of the runtime asks the main object, which
    // has the float formatter
    pub fn doubleText(buf: *[1100]u8, f: f64) []const u8 {
        if (@import("build_role").fast_loop_object) return buf[0..zphp_double_text(buf, f)];
        return doubleTextHere(buf, f);
    }

    pub fn doubleTextHere(buf: *[1100]u8, f: f64) []const u8 {
        var list: std.ArrayListUnmanaged(u8) = .initBuffer(buf);
        (Value{ .float = f }).format(&list, std.testing.failing_allocator) catch return "";
        return list.items;
    }

    pub fn compare(a_in: Value, b_in: Value) i64 {
        // zend_std_compare_objects: an object can't be cast to a resource,
        // and is the greater side
        if (a_in == .object and b_in == .resource) return 1;
        if (a_in == .resource and b_in == .object) return -1;
        // zend_compare converts a resource and a string both to numbers
        if (a_in == .resource and b_in == .string) return threeWay(@floatFromInt(a_in.resource.id), toFloat(b_in));
        if (a_in == .string and b_in == .resource) return threeWay(toFloat(a_in), @floatFromInt(b_in.resource.id));
        const a = resourceAsId(a_in);
        const b = resourceAsId(b_in);
        // zend_compare's numeric pairs: ints exactly, a float against
        // anything numeric through doubles
        if (a == .int and b == .int) return if (a.int < b.int) -1 else if (a.int > b.int) 1 else 0;
        if ((a == .float and (b == .float or b == .int)) or (a == .int and b == .float)) {
            const af: f64 = if (a == .int) @floatFromInt(a.int) else a.float;
            const bf: f64 = if (b == .int) @floatFromInt(b.int) else b.float;
            // ZEND_THREEWAY_COMPARE: a NaN on either side is "greater"
            return if (af == bf) 0 else if (af < bf) -1 else 1;
        }
        if (a == .object and b == .object) {
            if (a.object == b.object) return 0;
            if (isClosureObject(a.object) or isClosureObject(b.object)) return closuresCompare(a.object, b.object);
            if (nativeCompare(a, b)) |order| return order;
            if (!std.mem.eql(u8, a.object.class_name, b.object.class_name)) return 1;
            return objectsCompareGuarded(a.object, b.object);
        }
        if (a == .object or b == .object or a == .generator or b == .generator or a == .fiber or b == .fiber) {
            if (nativeCompare(a, b)) |order| return order;
            // zend_compare: an object is greater than null, and is cast to
            // bool against a bool
            if (a == .bool or b == .bool) return @as(i64, @intFromBool(a.isTruthy())) - @intFromBool(b.isTruthy());
            if (a == .null) return -1;
            if (b == .null) return 1;
            return 0;
        }
        if (a == .array and b == .array) {
            if (a.array == b.array) return 0;
            // php looks the keys up in the other table through its hash, which
            // a running sort of that table left stale: they aren't found
            if (b.array.recursion & Recursion.sorting != 0 and a.array.entries.items.len == b.array.entries.items.len and a.array.entries.items.len > 0) return 1;
            if (stack_limit.overflowed()) {
                compareFailed(.array_stack);
                return 1;
            }
            if (a.array.recursion & Recursion.gc != 0) {
                compareFailed(.nesting);
                return 1;
            }
            a.array.recursion |= Recursion.gc;
            defer a.array.recursion &= ~Recursion.gc;
            const al = a.array.entries.items.len;
            const bl = b.array.entries.items.len;
            if (al != bl) return if (al < bl) -1 else 1;
            for (a.array.entries.items) |entry| {
                const bv = b.array.get(entry.key);
                if (bv == .null and !arrayHasKey(b.array, entry.key)) return 1;
                const c = compare(entry.value, bv);
                if (c != 0) return c;
            }
            return 0;
        }
        if (a == .array or b == .array) {
            // zend_compare: against null or a bool both sides compare as bools
            const other = if (a == .array) b else a;
            if (other == .null or other == .undef or other == .bool) {
                const at: i64 = @intFromBool(a.isTruthy());
                const bt: i64 = @intFromBool(b.isTruthy());
                return at - bt;
            }
            return if (a == .array) 1 else -1;
        }
        if (a == .string and b == .string) return smartStrCompare(a.string.bytes(), b.string.bytes(), false);
        // PHP 8: number vs non-numeric string falls back to STRING comparison
        // (the number is stringified). Number vs numeric string still numeric.
        if ((a == .int or a == .float) and b == .string and !isNumericString(b.string.bytes())) {
            if (a == .float and std.math.isNan(a.float)) return 1;
            var buf: [1100]u8 = undefined;
            const as: []const u8 = if (a == .int) (std.fmt.bufPrint(&buf, "{d}", .{a.int}) catch "") else doubleText(&buf, a.float);
            return switch (std.mem.order(u8, as, b.string.bytes())) {
                .lt => -1,
                .eq => 0,
                .gt => 1,
            };
        }
        if ((b == .int or b == .float) and a == .string and !isNumericString(a.string.bytes())) {
            if (b == .float and std.math.isNan(b.float)) return 1;
            var buf: [1100]u8 = undefined;
            const bs: []const u8 = if (b == .int) (std.fmt.bufPrint(&buf, "{d}", .{b.int}) catch "") else doubleText(&buf, b.float);
            return switch (std.mem.order(u8, a.string.bytes(), bs)) {
                .lt => -1,
                .eq => 0,
                .gt => 1,
            };
        }
        // PHP: null vs string compares as "" vs string, so `null < 'abc'` is
        // true and `null == ''` is true
        if (a == .null and b == .string) {
            return switch (std.mem.order(u8, "", b.string.bytes())) {
                .lt => -1,
                .eq => 0,
                .gt => 1,
            };
        }
        if (a == .string and b == .null) {
            return switch (std.mem.order(u8, a.string.bytes(), "")) {
                .lt => -1,
                .eq => 0,
                .gt => 1,
            };
        }
        // PHP: when either operand is bool or null (and it isn't the
        // null-vs-string case handled above), convert both to bool and
        // compare - FALSE < TRUE. so `null < -1` is true (false < true)
        if (a == .bool or a == .null or b == .bool or b == .null) {
            const ab: i64 = if (a.isTruthy()) 1 else 0;
            const bb: i64 = if (b.isTruthy()) 1 else 0;
            return if (ab < bb) -1 else if (ab > bb) 1 else 0;
        }
        // ZEND_THREEWAY_COMPARE: a NaN on either side is "greater"
        const af = toFloat(a);
        const bf = toFloat(b);
        if (af == bf) return 0;
        return if (af < bf) -1 else 1;
    }

    fn arrayHasKey(arr: *PhpArray, key: PhpArray.Key) bool {
        for (arr.entries.items) |e| {
            switch (e.key) {
                .string => |s| if (key == .string and std.mem.eql(u8, s.bytes(), key.string.bytes())) return true,
                .int => |n| if (key == .int and n == key.int) return true,
            }
        }
        return false;
    }

    fn isClosureObject(obj: *const PhpObject) bool {
        return std.mem.eql(u8, obj.class_name, "Closure");
    }

    // zend_closure_compare: two closure expressions are never equal (only an
    // object to itself), two closures made from callables are when they call
    // the same function on the same object in the same scope; anything else
    // is uncomparable (1, so neither < nor > holds)
    fn closuresCompare(a: *PhpObject, b: *PhpObject) i64 {
        if (!isClosureObject(a) or !isClosureObject(b)) return 1;
        if (a.closureName() != null or b.closureName() != null) return 1;
        const fa = a.fakeClosure() orelse return 1;
        const fb = b.fakeClosure() orelse return 1;
        if (!sameCallable(fa.callable, fb.callable)) return 1;
        const ca = fa.called_class;
        const cb = fb.called_class;
        if ((ca == null) != (cb == null)) return 1;
        if (ca != null and !std.ascii.eqlIgnoreCase(ca.?, cb.?)) return 1;
        return 0;
    }

    fn sameCallable(a: Value, b: Value) bool {
        switch (a) {
            .string => |s| return b == .string and std.ascii.eqlIgnoreCase(s.bytes(), b.string.bytes()),
            .array => |arr| {
                if (b != .array or arr.entries.items.len != 2 or b.array.entries.items.len != 2) return false;
                const ta = arr.entries.items[0].value;
                const tb = b.array.entries.items[0].value;
                const ma = arr.entries.items[1].value;
                const mb = b.array.entries.items[1].value;
                if (ma != .string or mb != .string or !std.ascii.eqlIgnoreCase(ma.string.bytes(), mb.string.bytes())) return false;
                if (ta == .object) return tb == .object and ta.object == tb.object;
                return ta == .string and tb == .string and std.ascii.eqlIgnoreCase(ta.string.bytes(), tb.string.bytes());
            },
            else => return false,
        }
    }

    // php's zend_std_compare_objects: out of native stack is an Error, and
    // so is meeting the first object again inside its own comparison
    fn objectsCompareGuarded(a: *PhpObject, b: *PhpObject) i64 {
        if (stack_limit.overflowed()) {
            compareFailed(.stack);
            return 1;
        }
        if (a.recursion & Recursion.gc != 0) {
            compareFailed(.nesting);
            return 1;
        }
        a.recursion |= Recursion.gc;
        defer a.recursion &= ~Recursion.gc;
        return objectsCompare(a, b);
    }

    fn objectsCompare(a: *PhpObject, b: *PhpObject) i64 {
        // walk a's slots + properties; compare value-by-value
        if (a.slots) |sa| {
            const sb = b.slots orelse return 1;
            if (a.slot_layout) |la| {
                for (la.names, 0..) |name, i| {
                    if (i >= sa.len or i >= sb.len) break;
                    const va = sa[i];
                    // one layout (php's same-class case) compares slot by
                    // slot: a name repeats for privates of different classes
                    const vb = if (b.slot_layout == a.slot_layout) sb[i] else b.rawForScope(name, null);
                    // an uninitialized property only equals another one
                    if (va == .undef or vb == .undef) {
                        if (va == .undef and vb == .undef) continue;
                        return 1;
                    }
                    const c = compare(va, vb);
                    if (c != 0) return c;
                }
            }
        }
        var it = a.properties.iterator();
        while (it.next()) |entry| {
            const va = entry.value_ptr.*;
            const vb = b.get(entry.key_ptr.*);
            const c = compare(va, vb);
            if (c != 0) return c;
        }
        var it2 = b.properties.iterator();
        while (it2.next()) |entry| {
            if (a.properties.get(entry.key_ptr.*) == null) {
                // b has prop a doesn't: a < b
                return -1;
            }
        }
        return 0;
    }

    // float -> int the way PHP's zend_dval_to_lval does it: NaN/Inf become 0,
    // in-range finite floats truncate toward zero, and out-of-range floats wrap
    // modulo 2^64 rather than saturating. matches PHP for huge casts like
    // (int)9.5e18 == -8946744073709551616
    // whether a float names an int exactly enough to stand for one: finite
    // and within i64 (an int parameter accepts nothing else)
    pub fn floatFitsInt(f: f64) bool {
        return std.math.isFinite(f) and f >= -9223372036854775808.0 and f < 9223372036854775808.0;
    }

    pub fn dvalToLval(d: f64) i64 {
        if (std.math.isNan(d) or std.math.isInf(d)) return 0;
        // 2^63 as a double; any |d| below this fits an i64 directly
        if (d >= -9.2233720368547758e18 and d < 9.2233720368547758e18) {
            return @intFromFloat(@trunc(d));
        }
        const two_pow_64: f64 = 18446744073709551616.0;
        var dmod = @rem(d, two_pow_64);
        if (dmod < 0) dmod = @ceil(dmod) + two_pow_64;
        if (dmod >= two_pow_64) dmod -= two_pow_64;
        const u: u64 = @intFromFloat(dmod);
        return @bitCast(u);
    }

    pub fn toInt(v: Value) i64 {
        return switch (v) {
            .null, .undef => 0,
            .bool => |b| if (b) @as(i64, 1) else 0,
            .int => |i| i,
            .float => |f| dvalToLval(f),
            .string => |s| parseLeadingInt(s.bytes()),
            .array => |arr| if (arr.entries.items.len > 0) @as(i64, 1) else 0,
            .object => |o| if (nativeCast(o, .int)) |n| n.int else 1,
            .generator, .fiber => 1,
            .resource => |r| r.id,
        };
    }

    pub fn toFloat(v: Value) f64 {
        return switch (v) {
            .null, .undef => 0.0,
            .bool => |b| if (b) 1.0 else 0.0,
            .int => |i| @floatFromInt(i),
            .float => |f| f,
            .string => |s| parseLeadingFloat(s.bytes()),
            .object => |o| if (nativeCast(o, .float)) |n| n.float else 1.0,
            .resource => |r| @floatFromInt(r.id),
            // zval_get_double: an array is 1.0 unless empty, an object 1.0
            .array => |arr| if (arr.entries.items.len > 0) 1.0 else 0.0,
            .generator, .fiber => 1.0,
        };
    }

    fn parseLeadingInt(s: []const u8) i64 {
        var i: usize = 0;
        while (i < s.len and (s[i] == ' ' or s[i] == '\t' or s[i] == '\n' or s[i] == '\r' or s[i] == 0x0b or s[i] == 0x0c)) i += 1;
        if (i >= s.len) return 0;
        const start = i;
        var neg = false;
        if (s[i] == '-') {
            neg = true;
            i += 1;
        } else if (s[i] == '+') i += 1;
        if (i >= s.len or s[i] < '0' or s[i] > '9') return 0;
        const digits_start = i;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') i += 1;
        var is_float = false;
        if (i < s.len and s[i] == '.') is_float = true;
        if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
            var j = i + 1;
            if (j < s.len and (s[j] == '-' or s[j] == '+')) j += 1;
            if (j < s.len and s[j] >= '0' and s[j] <= '9') is_float = true;
        }
        if (is_float) {
            const f = parseLeadingFloat(s[start..]);
            if (!std.math.isFinite(f)) return 0;
            const max_f: f64 = 9.2233720368547758e18;
            if (f >= max_f) return std.math.maxInt(i64);
            if (f <= -max_f) return std.math.minInt(i64);
            return @intFromFloat(f);
        }
        // saturating parse: matches PHP's "(int)<numeric string>" which clamps
        // overflow to PHP_INT_MAX / PHP_INT_MIN rather than wrapping
        var result: i64 = 0;
        var overflow = false;
        var k = digits_start;
        while (k < s.len and s[k] >= '0' and s[k] <= '9') : (k += 1) {
            const d: i64 = s[k] - '0';
            const m = @mulWithOverflow(result, 10);
            if (m[1] != 0) {
                overflow = true;
                break;
            }
            const a = @addWithOverflow(m[0], d);
            if (a[1] != 0) {
                overflow = true;
                break;
            }
            result = a[0];
        }
        if (overflow) return if (neg) std.math.minInt(i64) else std.math.maxInt(i64);
        if (neg) {
            const n = @subWithOverflow(@as(i64, 0), result);
            if (n[1] != 0) return std.math.minInt(i64);
            return n[0];
        }
        return result;
    }

    fn parseLeadingFloat(s: []const u8) f64 {
        var start: usize = 0;
        while (start < s.len and (s[start] == ' ' or s[start] == '\t' or s[start] == '\n' or s[start] == '\r' or s[start] == 0x0b or s[start] == 0x0c)) start += 1;
        if (start >= s.len) return 0.0;
        var end = start;
        if (s[end] == '-' or s[end] == '+') end += 1;
        var has_digit = false;
        while (end < s.len and s[end] >= '0' and s[end] <= '9') {
            end += 1;
            has_digit = true;
        }
        if (end < s.len and s[end] == '.') {
            end += 1;
            while (end < s.len and s[end] >= '0' and s[end] <= '9') {
                end += 1;
                has_digit = true;
            }
        }
        if (end < s.len and (s[end] == 'e' or s[end] == 'E')) {
            // only consume the exponent when at least one exponent digit
            // follows (with an optional sign). matches PHP, which treats
            // "1e" as 1.0 and "1e+" as 1.0
            var ej = end + 1;
            if (ej < s.len and (s[ej] == '-' or s[ej] == '+')) ej += 1;
            if (ej < s.len and s[ej] >= '0' and s[ej] <= '9') {
                end = ej;
                while (end < s.len and s[end] >= '0' and s[end] <= '9') end += 1;
            }
        }
        if (!has_digit) return 0.0;
        return std.fmt.parseFloat(f64, s[start..end]) catch 0.0;
    }

    pub fn toArrayKey(v: Value) PhpArray.Key {
        return switch (v) {
            .int => |i| .{ .int = i },
            .string => |s| .{ .string = s },
            .bool => |b| .{ .int = if (b) 1 else 0 },
            .float => |f| .{ .int = dvalToLval(f) },
            .null, .undef => .{ .string = Value.String.borrowed("") },
            .resource => |r| .{ .int = r.id },
            .array, .object, .generator, .fiber => .{ .int = 0 },
        };
    }

    pub fn format(self: Value, buf: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator) !void {
        switch (self) {
            .null, .undef => {},
            .bool => |b| if (b) try buf.appendSlice(allocator, "1"),
            .int => |i| {
                var tmp: [32]u8 = undefined;
                const s = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch return;
                try buf.appendSlice(allocator, s);
            },
            .float => |f| {
                const precision = hooks().precision;
                if (precision == 14 and f == @trunc(f) and @abs(f) < 1e14) {
                    const i: i64 = @intFromFloat(f);
                    var tmp: [32]u8 = undefined;
                    const s = std.fmt.bufPrint(&tmp, "{d}", .{i}) catch return;
                    if (i == 0 and std.math.signbit(f)) try buf.append(allocator, '-');
                    try buf.appendSlice(allocator, s);
                } else {
                    // php's zend_double_to_str: %.*G with the precision ini
                    var tmp: [1100]u8 = undefined;
                    const digits: i32 = if (precision == 0) 1 else precision;
                    try buf.appendSlice(allocator, @import("../stdlib/formatted_print.zig").gcvt(f, digits, '.', 'E', &tmp));
                }
            },
            .string => |s| try buf.appendSlice(allocator, s.bytes()),
            .array => try buf.appendSlice(allocator, "Array"),
            .object => try buf.appendSlice(allocator, "Object"),
            .generator => try buf.appendSlice(allocator, ""),
            .fiber => try buf.appendSlice(allocator, ""),
            .resource => |r| {
                var tmp: [40]u8 = undefined;
                try buf.appendSlice(allocator, std.fmt.bufPrint(&tmp, "Resource id #{d}", .{r.id}) catch unreachable);
            },
        }
    }

    // overflow-safe int arithmetic, promotes to float on overflow
    pub fn intAdd(a: i64, b: i64) Value {
        const r = @addWithOverflow(a, b);
        if (r[1] == 0) return .{ .int = r[0] };
        return .{ .float = @as(f64, @floatFromInt(a)) + @as(f64, @floatFromInt(b)) };
    }
    pub fn intSub(a: i64, b: i64) Value {
        const r = @subWithOverflow(a, b);
        if (r[1] == 0) return .{ .int = r[0] };
        return .{ .float = @as(f64, @floatFromInt(a)) - @as(f64, @floatFromInt(b)) };
    }
    pub fn intMul(a: i64, b: i64) Value {
        const r = @mulWithOverflow(a, b);
        if (r[1] == 0) return .{ .int = r[0] };
        return .{ .float = @as(f64, @floatFromInt(a)) * @as(f64, @floatFromInt(b)) };
    }
    pub fn intInc(a: i64) Value {
        const r = @addWithOverflow(a, @as(i64, 1));
        if (r[1] == 0) return .{ .int = r[0] };
        return .{ .float = @as(f64, @floatFromInt(a)) + 1.0 };
    }
    pub fn intDec(a: i64) Value {
        const r = @subWithOverflow(a, @as(i64, 1));
        if (r[1] == 0) return .{ .int = r[0] };
        return .{ .float = @as(f64, @floatFromInt(a)) - 1.0 };
    }

    /// PHP `++` semantics. For non-numeric strings, applies Perl-style
    /// alphabetic increment (a->b, z->aa, AZ->BA, Zz->AAa, ''->'1'). Numeric
    /// strings increment numerically. null becomes 1. bool/array/object are
    /// returned unchanged (matches PHP's no-op + deprecation notice path).
    pub fn phpInc(a: Value, allocator: std.mem.Allocator) !Value {
        switch (a) {
            .int => |i| return intInc(i),
            .float => |f| return .{ .float = f + 1.0 },
            .null => return .{ .int = 1 },
            .string => |s| {
                if (s.len == 0) return .{ .string = Value.String.borrowed("1") };
                if (isNumericString(s.bytes())) {
                    // a numeric string may carry leading and trailing whitespace
                    const digits = std.mem.trim(u8, s.bytes(), " \t\n\r\x0b\x0c");
                    if (isNumericIntString(digits)) {
                        const parsed = std.fmt.parseInt(i64, digits, 10) catch {
                            const f = std.fmt.parseFloat(f64, digits) catch 0.0;
                            return .{ .float = f + 1.0 };
                        };
                        return intInc(parsed);
                    }
                    const f = std.fmt.parseFloat(f64, digits) catch 0.0;
                    return .{ .float = f + 1.0 };
                }
                return .{ .string = try Value.String.adopt(allocator, try incrementAlphaString(allocator, s.bytes())) };
            },
            else => return a,
        }
    }

    /// PHP `--` semantics. Non-numeric strings and null are returned unchanged
    /// (PHP 8.3+ emits a deprecation notice but keeps the value).
    pub fn phpDec(a: Value) Value {
        switch (a) {
            .int => |i| return intDec(i),
            .float => |f| return .{ .float = f - 1.0 },
            .null => return .null,
            .string => |s| {
                if (s.len == 0) return a;
                if (isNumericString(s.bytes())) {
                    // a numeric string may carry leading and trailing whitespace
                    const digits = std.mem.trim(u8, s.bytes(), " \t\n\r\x0b\x0c");
                    if (isNumericIntString(digits)) {
                        const parsed = std.fmt.parseInt(i64, digits, 10) catch {
                            const f = std.fmt.parseFloat(f64, digits) catch 0.0;
                            return .{ .float = f - 1.0 };
                        };
                        return intDec(parsed);
                    }
                    const f = std.fmt.parseFloat(f64, digits) catch 0.0;
                    return .{ .float = f - 1.0 };
                }
                return a;
            },
            else => return a,
        }
    }

    fn incrementAlphaString(allocator: std.mem.Allocator, s: []const u8) ![]u8 {
        var buf = try allocator.alloc(u8, s.len);
        @memcpy(buf, s);
        var i: usize = s.len;
        var carry = true;
        while (carry and i > 0) {
            i -= 1;
            const c = buf[i];
            if (c >= 'a' and c <= 'z') {
                if (c == 'z') {
                    buf[i] = 'a';
                } else {
                    buf[i] = c + 1;
                    carry = false;
                }
            } else if (c >= 'A' and c <= 'Z') {
                if (c == 'Z') {
                    buf[i] = 'A';
                } else {
                    buf[i] = c + 1;
                    carry = false;
                }
            } else if (c >= '0' and c <= '9') {
                if (c == '9') {
                    buf[i] = '0';
                } else {
                    buf[i] = c + 1;
                    carry = false;
                }
            } else {
                // non-alnum stops the carry without modification (PHP returns
                // the original string)
                carry = false;
            }
        }
        if (carry) {
            const first = s[0];
            const prefix: u8 = if (first >= 'a' and first <= 'z') 'a' else if (first >= 'A' and first <= 'Z') 'A' else '1';
            const grown = try allocator.alloc(u8, s.len + 1);
            grown[0] = prefix;
            @memcpy(grown[1..], buf);
            allocator.free(buf);
            return grown;
        }
        return buf;
    }

    const BinOp = enum { add, sub, mul };

    fn numericBinOp(a: Value, b: Value, op: BinOp) Value {
        const ar = numericPromote(a);
        const br = numericPromote(b);
        if (ar == .int_kind and br == .int_kind) {
            const ai = ar.int_kind;
            const bi = br.int_kind;
            switch (op) {
                .add => {
                    const r = @addWithOverflow(ai, bi);
                    if (r[1] == 0) return .{ .int = r[0] };
                },
                .sub => {
                    const r = @subWithOverflow(ai, bi);
                    if (r[1] == 0) return .{ .int = r[0] };
                },
                .mul => {
                    const r = @mulWithOverflow(ai, bi);
                    if (r[1] == 0) return .{ .int = r[0] };
                },
            }
            // overflow: promote to float
            const af: f64 = @floatFromInt(ai);
            const bf: f64 = @floatFromInt(bi);
            return .{ .float = switch (op) {
                .add => af + bf,
                .sub => af - bf,
                .mul => af * bf,
            } };
        }
        const af: f64 = switch (ar) {
            .int_kind => |i| @floatFromInt(i),
            .float_kind => |f| f,
        };
        const bf: f64 = switch (br) {
            .int_kind => |i| @floatFromInt(i),
            .float_kind => |f| f,
        };
        return .{ .float = switch (op) {
            .add => af + bf,
            .sub => af - bf,
            .mul => af * bf,
        } };
    }

    const NumericValue = union(enum) {
        int_kind: i64,
        float_kind: f64,

        fn asFloat(self: NumericValue) f64 {
            return switch (self) {
                .int_kind => |i| @floatFromInt(i),
                .float_kind => |f| f,
            };
        }
    };

    fn numericPromote(v: Value) NumericValue {
        return switch (v) {
            .int => |i| .{ .int_kind = i },
            .float => |f| .{ .float_kind = f },
            .bool => |b| .{ .int_kind = if (b) @as(i64, 1) else 0 },
            .null => .{ .int_kind = 0 },
            .string => |s| classifyNumericString(s.bytes()),
            else => .{ .int_kind = 0 },
        };
    }

    fn classifyNumericString(s: []const u8) NumericValue {
        var start: usize = 0;
        while (start < s.len and (s[start] == ' ' or s[start] == '\t' or s[start] == '\n' or s[start] == '\r' or s[start] == 0x0b or s[start] == 0x0c)) start += 1;
        var i = start;
        var has_dot = false;
        var has_exp = false;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        while (i < s.len) : (i += 1) {
            const c = s[i];
            if (c >= '0' and c <= '9') continue;
            if (c == '.' and !has_dot and !has_exp) {
                has_dot = true;
                continue;
            }
            if ((c == 'e' or c == 'E') and !has_exp and i > start) {
                var j = i + 1;
                if (j < s.len and (s[j] == '+' or s[j] == '-')) j += 1;
                if (j >= s.len or s[j] < '0' or s[j] > '9') break;
                has_exp = true;
                i = j - 1;
                continue;
            }
            break;
        }
        const num_str = s[start..i];
        if (num_str.len == 0 or std.mem.eql(u8, num_str, "+") or std.mem.eql(u8, num_str, "-")) {
            return .{ .int_kind = 0 };
        }
        if (has_dot or has_exp) {
            const f = std.fmt.parseFloat(f64, num_str) catch 0.0;
            return .{ .float_kind = f };
        }
        const n = std.fmt.parseInt(i64, num_str, 10) catch {
            const f = std.fmt.parseFloat(f64, num_str) catch 0.0;
            return .{ .float_kind = f };
        };
        return .{ .int_kind = n };
    }
};

test "numeric string exponent requires digits" {
    const invalid = [_][]const u8{
        "0e", "1e", "1e+", "1e-", "1E", "1E-", " 1e ", "-1e+\t", "1e+ 2",
    };
    for (invalid) |s| {
        try std.testing.expect(!Value.isNumericString(s));
    }

    const valid = [_][]const u8{
        "1", "1.5", "1e2", "1E+2", "1e-2", " +1E+2\t", "-1e-2\r\n",
    };
    for (valid) |s| {
        try std.testing.expect(Value.isNumericString(s));
    }
}

test "parse leading int float saturation" {
    // positive overflow
    try std.testing.expectEqual(std.math.maxInt(i64), Value.toInt(.{ .string = Value.String.borrowed("1e100") }));
    try std.testing.expectEqual(std.math.maxInt(i64), Value.toInt(.{ .string = Value.String.borrowed("1e19") }));
    try std.testing.expectEqual(std.math.maxInt(i64), Value.toInt(.{ .string = Value.String.borrowed("9.9e18") }));
    try std.testing.expectEqual(std.math.maxInt(i64), Value.toInt(.{ .string = Value.String.borrowed("9.223372036854776e18") }));
    try std.testing.expectEqual(std.math.maxInt(i64), Value.toInt(.{ .string = Value.String.borrowed("9223372036854775807.0") }));

    // negative overflow
    try std.testing.expectEqual(std.math.minInt(i64), Value.toInt(.{ .string = Value.String.borrowed("-1e100") }));
    try std.testing.expectEqual(std.math.minInt(i64), Value.toInt(.{ .string = Value.String.borrowed("-1e19") }));
    try std.testing.expectEqual(std.math.minInt(i64), Value.toInt(.{ .string = Value.String.borrowed("-9.9e18") }));
    try std.testing.expectEqual(std.math.minInt(i64), Value.toInt(.{ .string = Value.String.borrowed("-9.223372036854776e18") }));
    try std.testing.expectEqual(std.math.minInt(i64), Value.toInt(.{ .string = Value.String.borrowed("-9223372036854775808.0") }));

    // boundary and in-range cases
    try std.testing.expectEqual(@as(i64, 9223372036854774784), Value.toInt(.{ .string = Value.String.borrowed("9.223372036854775e18") }));
    try std.testing.expectEqual(@as(i64, -9223372036854774784), Value.toInt(.{ .string = Value.String.borrowed("-9.223372036854775e18") }));
    try std.testing.expectEqual(@as(i64, 100000), Value.toInt(.{ .string = Value.String.borrowed("1e5") }));
    try std.testing.expectEqual(@as(i64, 123), Value.toInt(.{ .string = Value.String.borrowed("123.456") }));
    try std.testing.expectEqual(@as(i64, -123), Value.toInt(.{ .string = Value.String.borrowed("-123.456") }));
}

test "truthiness" {
    try std.testing.expect(!Value.isTruthy(.null));
    try std.testing.expect(!Value.isTruthy(.{ .bool = false }));
    try std.testing.expect(Value.isTruthy(.{ .bool = true }));
    try std.testing.expect(!Value.isTruthy(.{ .int = 0 }));
    try std.testing.expect(Value.isTruthy(.{ .int = 1 }));
    try std.testing.expect(!Value.isTruthy(.{ .string = Value.String.borrowed("") }));
    try std.testing.expect(!Value.isTruthy(.{ .string = Value.String.borrowed("0") }));
    try std.testing.expect(Value.isTruthy(.{ .string = Value.String.borrowed("hello") }));
}

test "arithmetic" {
    const a = Value{ .int = 10 };
    const b = Value{ .int = 3 };
    try std.testing.expectEqual(@as(i64, 13), Value.add(a, b).int);
    try std.testing.expectEqual(@as(i64, 7), Value.subtract(a, b).int);
    try std.testing.expectEqual(@as(i64, 30), Value.multiply(a, b).int);
}

test "int float promotion" {
    const a = Value{ .int = 3 };
    const b = Value{ .float = 1.5 };
    try std.testing.expectEqual(@as(f64, 4.5), Value.add(a, b).float);
}

test "identical" {
    try std.testing.expect(Value.identical(.{ .int = 2 }, .{ .int = 2 }));
    try std.testing.expect(!Value.identical(.{ .int = 1 }, .{ .int = 2 }));
    try std.testing.expect(!Value.identical(.{ .int = 2 }, .{ .string = Value.String.borrowed("2") }));
}

// These tests deliberately use an owned key/value allocated independently of
// the failing allocator, so every failure in the operation can check ownership.
fn testArrayStoreFailures(allocator: std.mem.Allocator, mode: enum { append, integer, string }, weak: bool) !void {
    const key = try PhpString.create(std.testing.allocator, "owned-key");
    defer key.release();
    const value = try PhpString.create(std.testing.allocator, "owned-value");
    defer value.release();
    var arr: PhpArray = .{ .weak = weak, .cursor = 7 };
    defer arr.deinit(allocator);
    // Deinit releases keys, but the VM normally releases stored values.
    defer if (!weak) {
        for (arr.entries.items) |entry| if (entry.value == .string) {
            entry.value.string.release();
        };
    };
    const result = switch (mode) {
        .append => arr.append(allocator, .{ .string = value }),
        .integer => arr.set(allocator, .{ .int = std.math.maxInt(i64) }, .{ .string = value }),
        .string => arr.set(allocator, .{ .string = key }, .{ .string = value }),
    };
    result catch |err| {
        try std.testing.expectEqual(@as(usize, 0), arr.entries.items.len);
        try std.testing.expectEqual(@as(u32, 0), arr.string_index.count());
        try std.testing.expectEqual(@as(i64, 0), arr.next_int_key);
        try std.testing.expect(!arr.has_int_keys);
        try std.testing.expectEqual(@as(usize, 7), arr.cursor);
        try std.testing.expectEqual(@as(u32, 1), key.owner.?.refcount);
        try std.testing.expectEqual(@as(u32, 1), value.owner.?.refcount);
        return err;
    };
    try std.testing.expectEqual(@as(usize, 1), arr.entries.items.len);
    try std.testing.expectEqual(@as(u32, if (weak) 1 else 2), value.owner.?.refcount);
    try std.testing.expectEqual(@as(u32, if (mode == .string) 2 else 1), key.owner.?.refcount);
    try std.testing.expect(arr.entries.items[0].ref == null);
    if (mode == .string) {
        try std.testing.expectEqual(@as(usize, 0), arr.string_index.get(key.bytes()).?);
    } else {
        try std.testing.expect(arr.has_int_keys);
        try std.testing.expectEqual(@as(i64, if (mode == .append) 1 else std.math.maxInt(i64)), arr.next_int_key);
    }
}

test "array append and set fail atomically at every allocation" {
    inline for (.{ .append, .integer, .string }) |mode| {
        inline for (.{ false, true }) |weak| {
            try std.testing.checkAllAllocationFailures(std.testing.allocator, testArrayStoreFailures, .{ mode, weak });
        }
    }
}

fn testArrayRebuildFailures(allocator: std.mem.Allocator) !void {
    var arr: PhpArray = .{};
    defer arr.deinit(allocator);
    // Use the failing allocator for setup too; the exhaustive runner reaches
    // every growth in both the initial index and the temporary replacement.
    const keys = [_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k", "l", "m", "n", "o" };
    for (keys, 0..) |key, i| try arr.set(allocator, .{ .string = PhpString.borrowed(key) }, .{ .int = @intCast(i) });
    var cell: Value = .{ .int = 42 };
    arr.entries.items[0].ref = &cell;
    arr.cursor = 4;
    arr.rebuildStringIndex(allocator) catch |err| {
        try std.testing.expectEqual(@as(u32, keys.len), arr.string_index.count());
        for (keys, 0..) |key, i| try std.testing.expectEqual(i, arr.string_index.get(key).?);
        try std.testing.expect(arr.entries.items[0].ref == &cell);
        try std.testing.expectEqual(@as(usize, 4), arr.cursor);
        return err;
    };
    for (keys, 0..) |key, i| try std.testing.expectEqual(i, arr.string_index.get(key).?);
}

test "array index rebuild preserves old complete index on every allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, testArrayRebuildFailures, .{});
}

const ArrayStoreTestRelease = struct {
    calls: usize = 0,
    fn call(ctx: *anyopaque, value: Value) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        if (value == .string) value.string.release();
    }
};

test "array allocation-free stores preserve ownership metadata and overflow refusal" {
    const allocator = std.testing.allocator;
    var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 0 });
    const noalloc = failing.allocator();
    const value = try PhpString.create(allocator, "same value");
    defer value.release();
    var releases: ArrayStoreTestRelease = .{};
    const saved = hooks().release;
    hooks().release = .{ .ctx = &releases, .call = ArrayStoreTestRelease.call };
    defer hooks().release = saved;
    var arr: PhpArray = .{};
    defer arr.deinit(allocator);
    defer for (arr.entries.items) |entry| {
        if (entry.value == .string) entry.value.string.release();
    };
    try arr.entries.ensureUnusedCapacity(allocator, 4);
    try arr.reserveStringIndex(allocator, 2);
    try arr.append(noalloc, .{ .string = value });
    try arr.set(noalloc, .{ .string = PhpString.borrowed("0") }, .{ .string = value });
    try arr.set(noalloc, .{ .int = -5 }, .{ .string = value });
    try arr.set(noalloc, .{ .int = -5 }, .{ .string = value });
    try arr.set(noalloc, .{ .string = PhpString.borrowed("name") }, .{ .string = value });
    var cell: Value = .null;
    arr.entries.items[2].ref = &cell;
    try arr.set(noalloc, .{ .string = PhpString.borrowed("name") }, .{ .string = value });
    try std.testing.expect(arr.entries.items[2].ref == &cell);
    try arr.set(noalloc, .{ .string = PhpString.borrowed("9223372036854775807") }, .{ .string = value });
    try arr.set(noalloc, .{ .int = std.math.maxInt(i64) }, .{ .string = value });
    try arr.append(noalloc, .{ .string = value }); // refused, no retain
    try std.testing.expectEqual(@as(usize, 4), arr.entries.items.len);
    try std.testing.expectEqual(@as(u32, 5), value.owner.?.refcount);
    try std.testing.expectEqual(@as(usize, 4), releases.calls);
    try std.testing.expectEqual(std.math.maxInt(i64), arr.next_int_key);
    std.mem.swap(PhpArray.Entry, &arr.entries.items[0], &arr.entries.items[2]);
    arr.rebuildStringIndexAssumeCapacity();
    try std.testing.expectEqual(@as(usize, 0), arr.string_index.get("name").?);
    try std.testing.expect(arr.entries.items[0].ref == &cell);
    try std.testing.expect(!failing.has_induced_failure);
}

test "array failed growth preserves populated entries and reference bindings" {
    const allocator = std.testing.allocator;
    var arr: PhpArray = .{ .cursor = 3 };
    defer arr.deinit(allocator);
    var held: PhpArray = .{};
    var candidate: PhpArray = .{};
    var cell: Value = .{ .int = 99 };
    try arr.set(allocator, .{ .string = PhpString.borrowed("existing") }, .{ .array = &held });
    arr.entries.items[0].ref = &cell;
    // Force entry growth regardless of ArrayList's growth policy.
    while (arr.entries.items.len < arr.entries.capacity) try arr.append(allocator, .null);
    const len = arr.entries.items.len;
    const next = arr.next_int_key;
    var failing = std.testing.FailingAllocator.init(allocator, .{ .fail_index = 0, .resize_fail_index = 0 });
    try std.testing.expectError(error.OutOfMemory, arr.append(failing.allocator(), .{ .array = &candidate }));
    try std.testing.expectError(error.OutOfMemory, arr.set(failing.allocator(), .{ .int = -20 }, .{ .array = &candidate }));
    try std.testing.expectError(error.OutOfMemory, arr.set(failing.allocator(), .{ .string = PhpString.borrowed("new") }, .{ .array = &candidate }));
    try std.testing.expectError(error.OutOfMemory, arr.reserveStringIndex(failing.allocator(), 100));
    try std.testing.expectEqual(len, arr.entries.items.len);
    try std.testing.expectEqual(next, arr.next_int_key);
    try std.testing.expectEqual(@as(usize, 3), arr.cursor);
    try std.testing.expectEqual(@as(u32, 1), held.refcount);
    try std.testing.expectEqual(@as(u32, 0), candidate.refcount);
    try std.testing.expect(arr.entries.items[0].ref == &cell);
    try std.testing.expectEqual(@as(usize, 0), arr.string_index.get("existing").?);
    try std.testing.expect(!arr.contains(.{ .string = PhpString.borrowed("new") }));
    // A weak replacement neither retains the candidate nor releases the old.
    arr.weak = true;
    try arr.set(failing.allocator(), .{ .string = PhpString.borrowed("existing") }, .{ .array = &candidate });
    try std.testing.expectEqual(@as(u32, 0), candidate.refcount);
    try std.testing.expectEqual(@as(u32, 1), held.refcount);
    try std.testing.expect(arr.entries.items[0].ref == &cell);
}
