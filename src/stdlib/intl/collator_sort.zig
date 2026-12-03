// php's ext/intl/collator/collator_sort.cpp and collator_convert.cpp:
// Collator::sort(), asort(), sortWithSortKeys() and getSortKey(). the
// array's strings are compared in their UTF-16 form; the regular order
// compares two strings by collation unless both are numeric, everything
// else the way php compares values
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const coll_class = @import("collator_class.zig");
const attr = @import("collator_attr.zig");
const is_numeric = @import("collator_is_numeric.zig");
const array_diff = @import("../array_diff.zig");
const array_sort = @import("../array_sort.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const CollatorObject = coll_class.CollatorObject;

pub const SORT_REGULAR = 0;
pub const SORT_STRING = 1;
pub const SORT_NUMERIC = 2;

const Kind = enum { regular, string, numeric };

// a sorted bucket: its entry, and the UTF-16 form a string value takes for
// the sort (collator_convert_hash_from_utf8_to_utf16)
const Item = struct {
    entry: PhpArray.Entry,
    u16: ?[:0]const u16,
};

// a value as the compare functions pass it around: a UTF-16 string, a
// number a numeric string read as, or any other php value
const CVal = union(enum) {
    u16: [:0]const u16,
    long: i64,
    double: f64,
    other: Value,

    fn value(self: CVal) Value {
        return switch (self) {
            .long => |l| .{ .int = l },
            .double => |d| .{ .float = d },
            .other => |v| v,
            .u16 => unreachable,
        };
    }
};

// the sort's own error (INTL_G(current_collator_error)): its message has no
// function name yet
const SortError = struct {
    code: icu.UErrorCode = icu.U_ZERO_ERROR,
    msg: ?[]const u8 = null,
};

const SortContext = struct {
    ctx: *NativeContext,
    ucoll: *const icu.UCollator,
    kind: Kind,
    err: SortError = .{},
    // UTF-16 buffers made while comparing, freed when the sort ends
    scratch: std.ArrayListUnmanaged([]u16) = .empty,

    fn deinit(self: *SortContext) void {
        for (self.scratch.items) |s| intl_convert.freeUtf16(self.ctx.allocator, s);
        self.scratch.deinit(self.ctx.allocator);
    }

    // collator_set_conversion_error
    fn conversionError(self: *SortContext, status: icu.UErrorCode, msg: []const u8) void {
        self.err = .{ .code = if (icu.failure(status)) status else icu.U_MEMORY_ALLOCATION_ERROR, .msg = msg };
    }

    // utf8 to utf16 for a comparison; null with the conversion error set
    fn toUtf16(self: *SortContext, bytes: []const u8, msg: []const u8) RuntimeError!?[:0]const u16 {
        var status: icu.UErrorCode = icu.U_ZERO_ERROR;
        const u = (try intl_convert.utf8ToUtf16(self.ctx.allocator, bytes, &status)) orelse {
            self.conversionError(status, msg);
            return null;
        };
        try self.scratch.append(self.ctx.allocator, u);
        return u.ptr[0..u.len :0];
    }

    fn strcoll(self: *SortContext, a: [:0]const u16, b: [:0]const u16) i64 {
        return icu.zphp_coll_strcoll(self.ucoll, a.ptr, @intCast(a.len), b.ptr, @intCast(b.len));
    }

    // collator_convert_object_to_string: null on failure
    fn objectToString(self: *SortContext, v: CVal) RuntimeError!?CVal {
        if (v != .other or v.other != .object) return v;
        const o = v.other.object;
        if (!self.ctx.vm.hasMethod(o.class_name, "__toString")) return v;
        const s = self.ctx.vm.objectString(o) catch |e| {
            if (self.ctx.vm.pending_exception != null) return null;
            return e;
        };
        defer s.release();
        const u = (try self.toUtf16(s.bytes(), "Error converting object string from UTF-8 to UTF-16")) orelse return null;
        return .{ .u16 = u };
    }

    // collator_convert_string_to_number_if_possible
    fn numberIfPossible(v: CVal) ?CVal {
        if (v != .u16) return null;
        const n = is_numeric.isNumeric(v.u16) orelse return null;
        return switch (n) {
            .long => |l| .{ .long = l },
            .double => |d| .{ .double = d },
        };
    }

    // collator_normalize_sort_argument: null on failure
    fn normalize(self: *SortContext, v: CVal) RuntimeError!?Value {
        if (v != .u16) return v.value();
        if (numberIfPossible(v)) |n| return n.value();
        var status: icu.UErrorCode = icu.U_ZERO_ERROR;
        const bytes = (try intl_convert.utf16ToUtf8(self.ctx.allocator, v.u16, &status)) orelse {
            self.conversionError(status, "Error converting string from UTF-16 to UTF-8");
            return null;
        };
        return .{ .string = try Value.String.adopt(self.ctx.allocator, bytes) };
    }

    fn releaseNormalized(v: Value) void {
        if (v == .string) v.string.release();
    }

    // collator_regular_compare_function
    fn regular(self: *SortContext, a: CVal, b: CVal) RuntimeError!?i64 {
        const str1 = (try self.objectToString(a)) orelse return null;
        const str2 = (try self.objectToString(b)) orelse return null;
        if (str1 == .u16 and str2 == .u16) {
            const n1 = numberIfPossible(str1) orelse return self.strcoll(str1.u16, str2.u16);
            const n2 = numberIfPossible(str2) orelse return self.strcoll(str1.u16, str2.u16);
            return try self.ctx.vm.compareWithStringable(n1.value(), n2.value());
        }
        const norm1 = (try self.normalize(str1)) orelse return null;
        defer releaseNormalized(norm1);
        const norm2 = (try self.normalize(str2)) orelse return null;
        defer releaseNormalized(norm2);
        return try self.ctx.vm.compareWithStringable(norm1, norm2);
    }

    // collator_convert_string_to_double
    fn toDouble(self: *SortContext, v: CVal) RuntimeError!f64 {
        if (v == .u16) {
            const n = numberIfPossible(v) orelse return 0;
            return switch (n) {
                .long => |l| @floatFromInt(l),
                .double => |d| d,
                else => unreachable,
            };
        }
        return array_sort.toDouble(self.ctx, v.value());
    }

    // collator_numeric_compare_function
    fn numeric(self: *SortContext, a: CVal, b: CVal) RuntimeError!i64 {
        const d1 = try self.toDouble(a);
        const d2 = try self.toDouble(b);
        return if (d1 == d2) 0 else if (d1 < d2) -1 else 1;
    }

    // collator_zval_to_string: null on failure
    fn zvalToString(self: *SortContext, v: CVal) RuntimeError!?[:0]const u16 {
        if (v == .u16) return v.u16;
        var buf: [128]u8 = undefined;
        const s = array_diff.tmpString(self.ctx, v.value(), &buf) catch |e| {
            if (self.ctx.vm.pending_exception != null) return null;
            return e;
        };
        defer s.release(self.ctx);
        if (self.ctx.vm.pending_exception != null) return null;
        return self.toUtf16(s.bytes, "Error converting string from UTF-8 to UTF-16");
    }

    // collator_icu_compare_function
    fn icuCompare(self: *SortContext, a: CVal, b: CVal) RuntimeError!?i64 {
        const s1 = (try self.zvalToString(a)) orelse return null;
        const s2 = (try self.zvalToString(b)) orelse return null;
        return self.strcoll(s1, s2);
    }

    fn cval(item: Item) CVal {
        if (item.u16) |u| return .{ .u16 = u };
        return .{ .other = if (item.entry.ref) |cell| cell.* else item.entry.value };
    }

    // collator_compare_func
    pub fn cmp(self: *SortContext, a: Item, b: Item) RuntimeError!i32 {
        if (self.ctx.vm.pending_exception != null or icu.failure(self.err.code)) return 0;
        const r = switch (self.kind) {
            .regular => try self.regular(cval(a), cval(b)),
            .string => try self.icuCompare(cval(a), cval(b)),
            .numeric => try self.numeric(cval(a), cval(b)),
        } orelse return 0;
        return if (r < 0) -1 else if (r > 0) 1 else 0;
    }
};

fn fetchThis(ctx: *NativeContext, args: []const Value) RuntimeError!struct { Call, *CollatorObject } {
    intl_error.reset(ctx.vm, null);
    var call = Call.init(ctx, args);
    const obj = try call.object(coll_class.class_name);
    return .{ call, try coll_class.peek(ctx.vm, obj) };
}

// collator_sort_internal
fn sortInternal(ctx: *NativeContext, args: []const Value, renumber: bool) RuntimeError!NativeResult {
    const call, const co = try fetchThis(ctx, args);
    const arr = try call.array(0);
    const sort_flags: i64 = if (call.has(1)) try call.long(1) else SORT_REGULAR;
    intl_error.reset(ctx.vm, &co.err);
    const ucoll = co.ucoll orelse return php_intl.throwError(ctx, "Error", "Object not initialized", .{});

    const sorted = try ctx.vm.shallowCloneCow(arr);
    var keep = false;
    defer if (!keep and sorted.refcount == 0) ctx.vm.releaseUnheldArray(sorted);

    const n = sorted.entries.items.len;
    const items = try ctx.allocator.alloc(Item, n);
    defer ctx.allocator.free(items);
    var converted: usize = 0;
    defer for (items[0..converted]) |it| if (it.u16) |u| intl_convert.freeUtf16(ctx.allocator, @constCast(u[0..u.len]));
    for (sorted.entries.items, 0..) |e, i| {
        items[i] = .{ .entry = e, .u16 = null };
        converted = i + 1;
        if (e.ref == null and e.value == .string) {
            const u = (try intl_convert.utf8ToUtf16(ctx.allocator, e.value.string.bytes(), &co.err.code)) orelse {
                converted = i;
                _ = try attr.checkStatus(ctx, co, "Error converting hash from UTF-8 to UTF-16");
                return php_intl.boolResult(false);
            };
            items[i].u16 = u.ptr[0..u.len :0];
        }
    }
    intl_error.setCode(ctx.vm, null, co.err.code);

    var sc = SortContext{
        .ctx = ctx,
        .ucoll = ucoll,
        .kind = switch (sort_flags) {
            SORT_NUMERIC => .numeric,
            SORT_STRING => .string,
            else => .regular,
        },
    };
    defer sc.deinit();
    if (n > 1 or (renumber and n > 0)) try array_diff.zendSort(Item, items, &sc);

    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (icu.failure(sc.err.code)) {
        // collator_report_sort_error
        if (sc.err.msg) |m| try intl_error.errorsSet(ctx.vm, &co.err, sc.err.code, m) else intl_error.errorsSetCode(ctx.vm, &co.err, sc.err.code);
        return php_intl.boolResult(false);
    }
    intl_error.setCode(ctx.vm, null, co.err.code);

    // reference bindings name elements by key, which the reorder changes
    ctx.vm.detachArrayRefs(sorted);
    for (items, 0..) |item, i| sorted.entries.items[i] = item.entry;
    if (renumber) {
        for (sorted.entries.items, 0..) |*entry, i| {
            if (entry.key == .string) entry.key.string.release();
            entry.key = .{ .int = @intCast(i) };
        }
        sorted.next_int_key = @intCast(n);
        sorted.has_int_keys = true;
        sorted.string_index.clearRetainingCapacity();
    } else {
        sorted.rebuildStringIndexAssumeCapacity();
    }
    sorted.cursor = 0;
    try ctx.vm.attachArrayRefs(sorted);

    keep = true;
    ctx.setCallerVar(call.index(0), args.len, .{ .array = sorted });
    if (sorted.refcount == 0) ctx.vm.releaseUnheldArray(sorted);
    return php_intl.boolResult(true);
}

pub fn sort(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return sortInternal(ctx, args, true);
}

pub fn asort(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return sortInternal(ctx, args, false);
}

const KeyItem = struct { key: []const u8, value: Value };

const KeyContext = struct {
    pub fn cmp(_: *KeyContext, a: KeyItem, b: KeyItem) RuntimeError!i32 {
        // strcmp over the NUL-terminated keys
        const n = std.mem.indexOfScalar(u8, a.key, 0) orelse a.key.len;
        const m = std.mem.indexOfScalar(u8, b.key, 0) orelse b.key.len;
        return switch (std.mem.order(u8, a.key[0..n], b.key[0..m])) {
            .lt => -1,
            .gt => 1,
            .eq => 0,
        };
    }
};

pub fn sortWithSortKeys(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const raw = try fetchThis(ctx, args);
    const arr = try call.array(0);
    intl_error.reset(ctx.vm, &raw.err);
    try coll_class.checkInitialized(ctx, raw);
    const co = raw;
    const n = arr.entries.items.len;
    if (n == 0) return php_intl.boolResult(true);

    var keys: std.ArrayListUnmanaged(u8) = .empty;
    defer keys.deinit(ctx.allocator);
    const offsets = try ctx.allocator.alloc(usize, n + 1);
    defer ctx.allocator.free(offsets);
    const items = try ctx.allocator.alloc(KeyItem, n);
    defer ctx.allocator.free(items);
    for (arr.entries.items, 0..) |e, i| {
        offsets[i] = keys.items.len;
        var empty = [_]u16{0};
        var units: []const u16 = empty[0..0];
        var owned: ?[]u16 = null;
        defer if (owned) |o| intl_convert.freeUtf16(ctx.allocator, o);
        if (e.ref == null and e.value == .string) {
            owned = (try intl_convert.utf8ToUtf16(ctx.allocator, e.value.string.bytes(), &co.err.code)) orelse {
                intl_error.setCode(ctx.vm, null, co.err.code);
                try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, "Sort with sort keys failed");
                return php_intl.boolResult(false);
            };
            units = owned.?;
        }
        const len = icu.zphp_coll_get_sort_key(co.ucoll.?, if (units.len > 0) units.ptr else &empty, @intCast(units.len), null, 0);
        try keys.resize(ctx.allocator, keys.items.len + @as(usize, @intCast(len)));
        _ = icu.zphp_coll_get_sort_key(co.ucoll.?, if (units.len > 0) units.ptr else &empty, @intCast(units.len), keys.items[offsets[i]..].ptr, len);
        items[i] = .{ .key = undefined, .value = if (e.ref) |cell| cell.* else e.value };
    }
    offsets[n] = keys.items.len;
    for (items, 0..) |*it, i| it.key = keys.items[offsets[i]..offsets[i + 1]];
    var kc = KeyContext{};
    try array_diff.zendSort(KeyItem, items, &kc);

    const out = try ctx.createArray();
    for (items) |it| try out.append(ctx.allocator, it.value);
    ctx.setCallerVar(call.index(0), args.len, .{ .array = out });
    if (out.refcount == 0) ctx.vm.releaseUnheldArray(out);
    return php_intl.boolResult(true);
}

pub fn getSortKey(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const raw = try fetchThis(ctx, args);
    const str = try call.str(0);
    intl_error.reset(ctx.vm, &raw.err);
    try coll_class.checkInitialized(ctx, raw);
    const co = raw;
    const ustr = (try intl_convert.utf8ToUtf16(ctx.allocator, str, &co.err.code)) orelse {
        intl_error.setCode(ctx.vm, null, co.err.code);
        try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, "Error converting first argument to UTF-16");
        return php_intl.boolResult(false);
    };
    defer intl_convert.freeUtf16(ctx.allocator, ustr);
    // the length counts the key's NUL terminator
    const key_len = icu.zphp_coll_get_sort_key(co.ucoll.?, ustr.ptr, @intCast(ustr.len), null, 0);
    if (key_len == 0) return php_intl.boolResult(false);
    const buf = try ctx.allocator.alloc(u8, @intCast(key_len));
    const got = icu.zphp_coll_get_sort_key(co.ucoll.?, ustr.ptr, @intCast(ustr.len), buf.ptr, key_len);
    if (got == 0) {
        ctx.allocator.free(buf);
        return php_intl.boolResult(false);
    }
    const len: usize = @intCast(got - 1);
    if (len == buf.len) return php_intl.ownedStringResult(ctx, buf);
    defer ctx.allocator.free(buf);
    return php_intl.stringResult(ctx, buf[0..len]);
}
