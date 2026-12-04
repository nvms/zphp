// php's ext/dom/token_list.c: Dom\TokenList, an element's classList. the
// token set is an insertion-ordered set with php's hash table positions, so
// an iteration that outlives changes to the set moves as php's does

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const infra = @import("infra.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

const allocator = std.heap.c_allocator;

// a HashTable of strings as php lays it out: buckets in insertion order,
// deleted ones left as holes until the table is compacted
pub const TokenSet = struct {
    buckets: std.ArrayListUnmanaged(?[]u8) = .empty,
    index: std.StringHashMapUnmanaged(u32) = .empty,
    // nTableSize; 0 before the first insert
    table_size: u32 = 0,
    count: u32 = 0,

    pub fn deinit(self: *TokenSet) void {
        for (self.buckets.items) |b| if (b) |s| allocator.free(s);
        self.buckets.deinit(allocator);
        self.index.deinit(allocator);
        self.* = .{};
    }

    pub fn used(self: *const TokenSet) u32 {
        return @intCast(self.buckets.items.len);
    }

    pub fn contains(self: *const TokenSet, token: []const u8) bool {
        return self.index.contains(token);
    }

    // zend_hash_add: nothing when present
    pub fn add(self: *TokenSet, token: []const u8) void {
        if (self.index.contains(token)) return;
        if (self.table_size == 0) self.table_size = 8;
        if (self.used() >= self.table_size) {
            // zend_hash_do_resize: compact when holes make up enough of it
            if (self.count + (self.count >> 5) < self.used()) self.compact() else self.table_size *= 2;
        }
        const copy = allocator.dupe(u8, token) catch @panic("out of memory");
        self.buckets.append(allocator, copy) catch @panic("out of memory");
        self.index.put(allocator, copy, self.used() - 1) catch @panic("out of memory");
        self.count += 1;
    }

    fn compact(self: *TokenSet) void {
        var j: u32 = 0;
        for (self.buckets.items) |b| if (b) |s| {
            self.buckets.items[j] = s;
            self.index.put(allocator, s, j) catch @panic("out of memory");
            j += 1;
        };
        self.buckets.shrinkRetainingCapacity(j);
    }

    fn delBucket(self: *TokenSet, idx: u32) void {
        const s = self.buckets.items[idx].?;
        _ = self.index.remove(s);
        allocator.free(s);
        self.buckets.items[idx] = null;
        self.count -= 1;
        // _zend_hash_del_el_ex: trailing holes come off nNumUsed
        if (idx + 1 == self.used()) {
            while (self.buckets.items.len > 0 and self.buckets.items[self.buckets.items.len - 1] == null) self.buckets.items.len -= 1;
        }
    }

    pub fn remove(self: *TokenSet, token: []const u8) void {
        const idx = self.index.get(token) orelse return;
        self.delBucket(idx);
    }

    // zend_hash_set_bucket_key: false when the new key exists already
    fn setBucketKey(self: *TokenSet, idx: u32, new_key: []const u8) bool {
        if (self.index.contains(new_key)) return false;
        const old = self.buckets.items[idx].?;
        _ = self.index.remove(old);
        allocator.free(old);
        const copy = allocator.dupe(u8, new_key) catch @panic("out of memory");
        self.buckets.items[idx] = copy;
        self.index.put(allocator, copy, idx) catch @panic("out of memory");
        return true;
    }

    // zend_hash_get_current_pos_ex: the first live bucket at or after pos
    pub fn validPos(self: *const TokenSet, pos_in: u32) u32 {
        var pos = pos_in;
        while (pos < self.used() and self.buckets.items[pos] == null) pos += 1;
        return pos;
    }

    pub fn nth(self: *const TokenSet, n: usize) ?[]const u8 {
        var k: usize = 0;
        for (self.buckets.items) |b| if (b) |s| {
            if (k == n) return s;
            k += 1;
        };
        return null;
    }
};

// dom_ordered_set_parser: https://dom.spec.whatwg.org/#concept-ordered-set-parser
pub fn orderedSetParser(set: *TokenSet, input_in: []const u8, to_lowercase: bool) void {
    // php reads a C string
    const input = std.mem.sliceTo(input_in, 0);
    var pos: usize = 0;
    pos += infra.spanWhitespace(input[pos..]);
    while (pos < input.len) {
        const start = pos;
        pos += infra.cspanWhitespace(input[pos..]);
        const token = input[start..pos];
        if (to_lowercase) {
            const lower = allocator.alloc(u8, token.len) catch @panic("out of memory");
            defer allocator.free(lower);
            set.add(std.ascii.lowerString(lower, token));
        } else {
            set.add(token);
        }
        pos += infra.spanWhitespace(input[pos..]);
    }
}

pub fn orderedSetParserNew(input: []const u8, to_lowercase: bool) *TokenSet {
    const set = allocator.create(TokenSet) catch @panic("out of memory");
    set.* = .{};
    orderedSetParser(set, input, to_lowercase);
    return set;
}

// dom_ordered_set_all_contained: every token of the set is in value
pub fn orderedSetAllContained(set: *const TokenSet, value_in: []const u8, to_lowercase: bool) bool {
    const value = std.mem.sliceTo(value_in, 0);
    var seen = std.AutoHashMapUnmanaged(u32, void).empty;
    defer seen.deinit(allocator);
    var still_needed = set.count;
    var pos: usize = infra.spanWhitespace(value);
    var lower_buf: std.ArrayListUnmanaged(u8) = .empty;
    defer lower_buf.deinit(allocator);
    while (pos < value.len and still_needed > 0) {
        const start = pos;
        pos += infra.cspanWhitespace(value[pos..]);
        var token = value[start..pos];
        if (to_lowercase) {
            lower_buf.resize(allocator, token.len) catch @panic("out of memory");
            token = std.ascii.lowerString(lower_buf.items, token);
        }
        if (set.index.get(token)) |idx| {
            const gop = seen.getOrPut(allocator, idx) catch @panic("out of memory");
            if (!gop.found_existing) still_needed -= 1;
        }
        pos += infra.spanWhitespace(value[pos..]);
    }
    return still_needed == 0;
}

// dom_ordered_set_serializer
fn orderedSetSerializer(set: *const TokenSet) []u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    for (set.buckets.items) |b| if (b) |s| {
        if (out.items.len > 0) out.append(allocator, ' ') catch @panic("out of memory");
        out.appendSlice(allocator, s) catch @panic("out of memory");
    };
    return out.toOwnedSlice(allocator) catch @panic("out of memory");
}

// dom_token_list_object
pub const TokenList = struct {
    token_set: TokenSet = .{},
    // the class value the set was parsed from; null for no attribute
    cached_string: ?[]u8 = null,
    cache_tag: libxml.CacheTag = .{},
};

fn element(i: *DomObject) *c.xmlNode {
    return i.nobj.node.?.node.?;
}

fn classAttr(i: *DomObject) ?*c.xmlAttr {
    return c.xmlHasNsProp(element(i), "class", null);
}

// dom_token_list_get_class_value
fn classValue(attr: ?*c.xmlAttr) ?struct { value: [*:0]const u8, free: bool } {
    const a = attr orelse return null;
    if (a.children == null) return null;
    const v = libxml.attrValue(a);
    return .{ .value = v.value, .free = v.free };
}

fn freeValue(v: anytype) void {
    if (v) |x| if (x.free) c.xmlFree.?(@ptrCast(@constCast(x.value)));
}

fn setCached(tl: *TokenList, s: ?[]const u8) void {
    if (tl.cached_string) |old| allocator.free(old);
    tl.cached_string = if (s) |x| allocator.dupe(u8, x) catch @panic("out of memory") else null;
}

// dom_token_list_update_set
fn updateSet(i: *DomObject, tl: *TokenList) void {
    const value = classValue(classAttr(i));
    defer freeValue(value);
    if (value) |v| {
        orderedSetParser(&tl.token_set, std.mem.span(v.value), false);
        setCached(tl, std.mem.span(v.value));
    } else {
        setCached(tl, null);
    }
}

// dom_token_list_ensure_set_up_to_date: the attribute may have changed
// behind the list's back
fn ensureSetUpToDate(i: *DomObject) *TokenList {
    const tl = i.token_list.?;
    const value = classValue(classAttr(i));
    defer freeValue(value);
    const now: ?[*:0]const u8 = if (value) |v| v.value else null;
    var cached_z: ?[:0]u8 = null;
    defer if (cached_z) |z| allocator.free(z);
    if (tl.cached_string) |s| cached_z = allocator.dupeSentinel(u8, s, 0) catch @panic("out of memory");
    if (c.xmlStrEqual(now, if (cached_z) |z| z.ptr else null) == 0) {
        libxml.invalidateCacheTag(&tl.cache_tag);
        tl.token_set.deinit();
        updateSet(i, tl);
    }
    return tl;
}

// dom_token_list_update: https://dom.spec.whatwg.org/#concept-dtl-update
fn update(i: *DomObject, tl: *TokenList) void {
    const attr = classAttr(i);
    libxml.invalidateCacheTag(&tl.cache_tag);
    libxml.invalidateNodeListCache(i.nobj.document);
    if (attr == null and tl.token_set.count == 0) return;
    const value = orderedSetSerializer(&tl.token_set);
    defer allocator.free(value);
    const z = allocator.dupeSentinel(u8, value, 0) catch @panic("out of memory");
    defer allocator.free(z);
    _ = dom.setAttributeValue(element(i), null, "class", z.ptr);
    setCached(tl, value);
}

// dom_token_list_ctor: the list holds the element's node and document
pub fn ctor(ctx: *NativeContext, intern: *DomObject, element_obj: *DomObject) RuntimeError!void {
    _ = ctx;
    const ptr = element_obj.nobj.node.?;
    ptr.refcount += 1;
    intern.nobj.node = ptr;
    element_obj.nobj.document.?.refcount += 1;
    intern.nobj.document = element_obj.nobj.document;
    const tl = allocator.create(TokenList) catch return error.OutOfMemory;
    tl.* = .{};
    intern.token_list = tl;
    updateSet(intern, tl);
}

// dom_token_list_free_obj
pub fn freeObj(vm: ?*VM, i: *DomObject) void {
    _ = vm;
    const tl = i.token_list orelse return;
    i.token_list = null;
    if (i.nobj.node) |ptr| {
        const node = ptr.node;
        if (libxml.decrementNodePtrRef(ptr) == 0) libxml.nodeFreeResource(node);
        i.nobj.node = null;
    }
    _ = libxml.decrementDocRef(&i.nobj);
    tl.token_set.deinit();
    if (tl.cached_string) |s| allocator.free(s);
    allocator.destroy(tl);
}

fn thisList(ctx: *NativeContext) RuntimeError!*DomObject {
    libxml.activate(ctx.vm);
    const obj = dom.thisObject(ctx).?;
    return dom.intern(obj) orelse dom.throwFmt(ctx, "Error", "Couldn't fetch {s}", .{obj.class_name});
}

fn itemValue(ctx: *NativeContext, i: *DomObject, index: i64) RuntimeError!Value {
    const tl = ensureSetUpToDate(i);
    if (index < 0 or index >= tl.token_set.count) return .null;
    return .{ .string = try ctx.vm.transientBytes(tl.token_set.nth(@intCast(index)).?) };
}

// dom_token_list_offset_convert_to_long: null when the offset can't be one
fn offsetToLong(ctx: *NativeContext, offset: Value) RuntimeError!?i64 {
    return switch (offset) {
        .string => |s| blk: {
            const key = dom.PhpArray.normalizeKey(.{ .string = s });
            break :blk if (key == .int) key.int else null;
        },
        .float => |f| try @import("../intl/php_intl.zig").dvalToLvalSafe(ctx, f),
        .int => |n| n,
        .bool => |b| @intFromBool(b),
        .resource => |r| blk: {
            try ctx.vm.warnResourceOffset(offset);
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            break :blk r.id;
        },
        else => null,
    };
}

pub fn readDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, quiet: bool) RuntimeError!?Value {
    libxml.activate(ctx.vm);
    if (offset == .undef) return dom.throwFmt(ctx, "Error", "Cannot append to Dom\\TokenList", .{});
    const index = try offsetToLong(ctx, offset) orelse return dom.illegalContainerOffset(ctx, obj.class_name, offset, quiet);
    return try itemValue(ctx, dom.intern(obj).?, index);
}

pub fn hasDimension(ctx: *NativeContext, obj: *PhpObject, offset: Value, check_empty: bool) RuntimeError!?bool {
    libxml.activate(ctx.vm);
    const index = try offsetToLong(ctx, offset) orelse return dom.illegalContainerOffset(ctx, obj.class_name, offset, true);
    const i = dom.intern(obj).?;
    if (check_empty) {
        const v = try itemValue(ctx, i, index);
        return v.isTruthy();
    }
    const tl = ensureSetUpToDate(i);
    return index >= 0 and index < tl.token_set.count;
}

pub fn lengthRead(_: *NativeContext, i: *DomObject) RuntimeError!Value {
    return .{ .int = ensureSetUpToDate(i).token_set.count };
}

pub fn valueRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const value = classValue(classAttr(i));
    defer freeValue(value);
    return dom.ownedString(ctx, if (value) |v| std.mem.span(v.value) else "");
}

pub fn valueWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const s: []const u8 = if (newval == .string) newval.string.bytes() else "";
    if (std.mem.indexOfScalar(u8, s, 0) != null) return dom.throwFmt(ctx, "ValueError", "Value must not contain any null bytes", .{});
    libxml.invalidateNodeListCache(i.nobj.document);
    const z = try dom.zstr(ctx, s);
    // the set catches up lazily
    _ = dom.setAttributeValue(element(i), null, "class", z.ptr);
}

pub fn item(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const index = try dom.args(ctx, a).long(0, "index");
    const i = try thisList(ctx);
    const v = try itemValue(ctx, i, index);
    if (v == .string) return dom.strResult(ctx, v.string.bytes());
    return dom.null_result;
}

pub fn contains(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const token = try dom.args(ctx, a).path(0, "token");
    const i = try thisList(ctx);
    return dom.boolResult(ensureSetUpToDate(i).token_set.contains(token));
}

// dom_validate_token
fn validateToken(ctx: *NativeContext, s: []const u8) RuntimeError!bool {
    if (s.len == 0) {
        try dom.throwErrorMsg(ctx, .syntax, "The empty string is not a valid token", true);
        return false;
    }
    if (infra.containsAsciiWhitespace(s)) {
        try dom.throwErrorMsg(ctx, .invalid_character, "The token must not contain any ASCII whitespace", true);
        return false;
    }
    return true;
}

fn validateTokensVarargs(ctx: *NativeContext, a: []const Value) RuntimeError!bool {
    for (a, 0..) |v, idx| {
        if (v != .string) {
            // variadic args have no name in zend_wrong_parameter_type_error
            return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #{d} must be of type string, {s} given", .{ dom.label(ctx), idx + 1, @import("../types.zig").phpTypeName(v) });
        }
        if (std.mem.indexOfScalar(u8, v.string.bytes(), 0) != null) {
            return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #{d} must not contain any null bytes", .{ dom.label(ctx), idx + 1 });
        }
        if (!try validateToken(ctx, v.string.bytes())) return false;
    }
    return true;
}

pub fn add(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    if (!try validateTokensVarargs(ctx, a)) return error.RuntimeError;
    const i = try thisList(ctx);
    const tl = ensureSetUpToDate(i);
    for (a) |v| tl.token_set.add(v.string.bytes());
    update(i, tl);
    return dom.null_result;
}

pub fn remove(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    if (!try validateTokensVarargs(ctx, a)) return error.RuntimeError;
    const i = try thisList(ctx);
    const tl = ensureSetUpToDate(i);
    for (a) |v| tl.token_set.remove(v.string.bytes());
    update(i, tl);
    return dom.null_result;
}

pub fn toggle(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const token = try p.path(0, "token");
    const force: ?bool = if (p.has(1) and a[1] != .null) try p.boolean(1, "force", false) else null;
    if (!try validateToken(ctx, token)) return error.RuntimeError;
    const i = try thisList(ctx);
    const tl = ensureSetUpToDate(i);
    if (tl.token_set.index.get(token)) |idx| {
        if (force == null or !force.?) {
            tl.token_set.delBucket(idx);
            update(i, tl);
            return dom.false_result;
        }
        return dom.true_result;
    } else if (force == null or force.?) {
        tl.token_set.add(token);
        update(i, tl);
        return dom.true_result;
    }
    return dom.false_result;
}

pub fn replace(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const token = try p.path(0, "token");
    const new_token = try p.path(1, "newToken");
    if (!try validateToken(ctx, token) or !try validateToken(ctx, new_token)) return error.RuntimeError;
    const i = try thisList(ctx);
    const tl = ensureSetUpToDate(i);
    const idx = tl.token_set.index.get(token) orelse return dom.false_result;
    if (!tl.token_set.setBucketKey(idx, new_token)) tl.token_set.delBucket(idx);
    update(i, tl);
    return dom.true_result;
}

pub fn supports(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    _ = try dom.args(ctx, a).path(0, "token");
    return dom.throwFmt(ctx, "TypeError", "Attribute \"class\" does not define any supported tokens", .{});
}

pub fn count(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try @import("node.zig").noArgs(ctx, a);
    const i = try thisList(ctx);
    return dom.longResult(ensureSetUpToDate(i).token_set.count);
}

pub fn getIterator(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try @import("node.zig").noArgs(ctx, a);
    const obj = dom.thisObject(ctx).?;
    const it = try @import("../spl_fixedarray.zig").internalIterator(ctx, obj);
    try iterInit(ctx, obj, it);
    return NativeResult.borrowed(.{ .object = it });
}

// ---------------------------------------------------------------- the iterator (dom_token_list_it)

fn holderInt(it: *PhpObject, name: []const u8) i64 {
    const v = it.get(name);
    return if (v == .int) v.int else 0;
}

fn iterInit(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    libxml.activate(ctx.vm);
    const i = dom.intern(obj).?;
    const tl = ensureSetUpToDate(i);
    try it.set(ctx.allocator, "__tl_pos", .{ .int = tl.token_set.validPos(0) });
    try it.set(ctx.allocator, "__tl_tag", .{ .int = @intCast(tl.cache_tag.modification_nr) });
    try it.set(ctx.allocator, "__tl_index", .{ .int = 0 });
}

fn iterRewind(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    const tl = dom.intern(obj).?.token_list.?;
    try it.set(ctx.allocator, "__tl_pos", .{ .int = tl.token_set.validPos(0) });
    try it.set(ctx.allocator, "__tl_index", .{ .int = 0 });
}

fn iterValid(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!bool {
    const tl = ensureSetUpToDate(dom.intern(obj).?);
    const pos = tl.token_set.validPos(@intCast(holderInt(it, "__tl_pos")));
    try it.set(ctx.allocator, "__tl_pos", .{ .int = pos });
    return pos < tl.token_set.used();
}

fn iterCurrent(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!Value {
    const tl = ensureSetUpToDate(dom.intern(obj).?);
    const pos: u32 = @intCast(holderInt(it, "__tl_pos"));
    if (pos >= tl.token_set.used()) return .null;
    const s = tl.token_set.buckets.items[pos] orelse return .null;
    return .{ .string = try ctx.vm.transientBytes(s) };
}

fn iterKey(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!Value {
    const tl = ensureSetUpToDate(dom.intern(obj).?);
    const tag: usize = @intCast(holderInt(it, "__tl_tag"));
    if (tl.cache_tag.modification_nr != tag) {
        // count the live buckets before the position
        const pos: u32 = @intCast(holderInt(it, "__tl_pos"));
        var index: i64 = 0;
        var p = tl.token_set.validPos(0);
        while (p != pos and p < tl.token_set.used()) {
            index += 1;
            p = tl.token_set.validPos(p + 1);
        }
        try it.set(ctx.allocator, "__tl_index", .{ .int = index });
    }
    return .{ .int = holderInt(it, "__tl_index") };
}

fn iterNext(ctx: *NativeContext, obj: *PhpObject, it: *PhpObject) RuntimeError!void {
    const tl = ensureSetUpToDate(dom.intern(obj).?);
    const current: u32 = @intCast(holderInt(it, "__tl_pos"));
    const validated = tl.token_set.validPos(current);
    // moved already by the user's changes: stay on the first valid position
    const next = if (validated != current) validated else tl.token_set.validPos(current + 1);
    try it.set(ctx.allocator, "__tl_pos", .{ .int = next });
    try it.set(ctx.allocator, "__tl_index", .{ .int = holderInt(it, "__tl_index") + 1 });
}

pub const funcs = @import("../intl/php_intl.zig").ObjectIterator{
    .init = iterInit,
    .rewind = iterRewind,
    .valid = iterValid,
    .current = iterCurrent,
    .key = iterKey,
    .next = iterNext,
};

pub const props = [_]dom.Prop{
    .{ .name = "length", .read = lengthRead, .decl = "Dom\\TokenList" },
    .{ .name = "value", .read = valueRead, .write = valueWrite, .type = "string", .decl = "Dom\\TokenList" },
};

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = @import("node.zig").modernConstruct, .visibility = .private },
    .{ .name = "item", .func = item },
    .{ .name = "contains", .func = contains },
    .{ .name = "add", .func = add },
    .{ .name = "remove", .func = remove },
    .{ .name = "toggle", .func = toggle },
    .{ .name = "replace", .func = replace },
    .{ .name = "supports", .func = supports },
    .{ .name = "count", .func = count },
    .{ .name = "getIterator", .func = getIterator },
};
