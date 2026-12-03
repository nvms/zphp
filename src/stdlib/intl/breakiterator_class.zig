// php's ext/intl/breakiterator/breakiterator_class.cpp: IntlBreakIterator
// objects and their subclasses. ICU's iterators are UBreakIterator handles;
// IntlCodePointBreakIterator's is php's own code point walk
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const IntlError = intl_error.IntlError;
const cpi = @import("codepointiterator_internal.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const object_properties = @import("../../runtime/object_properties.zig");
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const class_name = "IntlBreakIterator";
pub const rbbi_class_name = "IntlRuleBasedBreakIterator";
pub const cpbi_class_name = "IntlCodePointBreakIterator";

pub const DONE = cpi.DONE;

// the iterator behind an object: an ICU one, or php's code point one
pub const BreakIterator = union(enum) {
    icu: *icu.UBreakIterator,
    codepoint: *cpi.CodePointIterator,

    pub fn first(self: BreakIterator) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_first(b),
            .codepoint => |c| c.first(),
        };
    }

    pub fn last(self: BreakIterator) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_last(b),
            .codepoint => |c| c.last(),
        };
    }

    pub fn previous(self: BreakIterator) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_previous(b),
            .codepoint => |c| c.previous(),
        };
    }

    pub fn next(self: BreakIterator) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_next(b),
            .codepoint => |c| c.next(),
        };
    }

    pub fn nextN(self: BreakIterator, n: i32) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_brkx_next_n(b, n),
            .codepoint => |c| c.nextN(n),
        };
    }

    pub fn current(self: BreakIterator) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_current(b),
            .codepoint => |c| c.current(),
        };
    }

    pub fn following(self: BreakIterator, offset: i32) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_following(b, offset),
            .codepoint => |c| c.following(offset),
        };
    }

    pub fn preceding(self: BreakIterator, offset: i32) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_preceding(b, offset),
            .codepoint => |c| c.preceding(offset),
        };
    }

    pub fn isBoundary(self: BreakIterator, offset: i32) bool {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_isBoundary(b, offset) != 0,
            .codepoint => |c| c.isBoundary(offset),
        };
    }

    // BreakIterator::getRuleStatus: 0 unless the rules tag the boundary
    pub fn ruleStatus(self: BreakIterator) i32 {
        return switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_getRuleStatus(b),
            .codepoint => 0,
        };
    }

    // BreakIterator::getLocale(type).getName(); php's own iterator has
    // none
    pub fn locale(self: BreakIterator, t: i32, buf: []u8, status: *icu.UErrorCode) []const u8 {
        switch (self) {
            .icu => |b| {
                const n = icu.zphp_brkx_get_locale(b, t, buf.ptr, @intCast(buf.len), status);
                return if (n < 0) "" else buf[0..@intCast(n)];
            },
            .codepoint => return "",
        }
    }

    pub fn destroy(self: BreakIterator, a: Allocator) void {
        switch (self) {
            .icu => |b| icu.zphp_icu_ubrk_close(b),
            .codepoint => |c| a.destroy(c),
        }
    }
};

// BreakIterator_object
pub const BreakIteratorObject = struct {
    a: Allocator,
    err: IntlError = .{},
    biter: ?BreakIterator = null,
    // the current text: ICU's UText points into its bytes, so it stays
    // held (and shared with a clone, as php's zval is)
    text: ?Value.String = null,
    // the rules a compiled iterator reads in place
    compiled_rules: ?Value.String = null,
};

pub fn state(obj: *PhpObject) ?*BreakIteratorObject {
    if (obj.native.kind != .break_iterator or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*BreakIteratorObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(BreakIteratorObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .break_iterator, .ptr = @intFromPtr(s) };
    return s;
}

// BREAKITER_METHOD_FETCH_OBJECT_NO_CHECK
pub fn fetchNoCheck(vm: *VM, obj: *PhpObject) RuntimeError!*BreakIteratorObject {
    const bio = try peek(vm, obj);
    intl_error.reset(vm, &bio.err);
    return bio;
}

// BREAKITER_METHOD_FETCH_OBJECT
pub fn fetch(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*BreakIteratorObject {
    const bio = try fetchNoCheck(ctx.vm, obj);
    if (bio.biter == null) return php_intl.throwError(ctx, "Error", "Found unconstructed BreakIterator", .{});
    return bio;
}

// breakiterator_object_create: an object of the class the iterator's ICU
// class maps to, which takes it
pub fn objectCreate(ctx: *NativeContext, biter: BreakIterator) RuntimeError!*PhpObject {
    const cls = switch (biter) {
        .icu => |b| if (icu.zphp_brkx_is_rbbi(b) != 0) rbbi_class_name else class_name,
        .codepoint => cpbi_class_name,
    };
    const obj = ctx.createObject(cls) catch |e| {
        biter.destroy(ctx.vm.allocator);
        return e;
    };
    objectConstruct(try peek(ctx.vm, obj), biter);
    return obj;
}

// breakiterator_object_construct
pub fn objectConstruct(bio: *BreakIteratorObject, biter: BreakIterator) void {
    bio.biter = biter;
}

pub fn cleanup(obj: *PhpObject) bool {
    const bio = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (bio.biter) |b| b.destroy(bio.a);
    if (bio.text) |t| t.release();
    if (bio.compiled_rules) |r| r.release();
    bio.err.deinit();
    bio.a.destroy(bio);
    obj.native = .{};
    return true;
}

// BreakIterator_clone_obj
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    copy.native = .{};
    const bio_new = peek(vm, copy) catch return false;
    const orig = state(src);
    if (orig == null or orig.?.biter == null) {
        vm.setPendingException("Error", "Cannot clone uninitialized BreakIterator") catch {};
        return false;
    }
    const bio_orig = orig.?;
    switch (bio_orig.biter.?) {
        .icu => |b| {
            var status: icu.UErrorCode = icu.U_ZERO_ERROR;
            const new_biter = icu.zphp_icu_ubrk_clone(b, &status) orelse {
                vm.setPendingException("Error", "Failed to clone BreakIterator") catch {};
                return false;
            };
            bio_new.biter = .{ .icu = new_biter };
        },
        .codepoint => |c| {
            const n = vm.allocator.create(cpi.CodePointIterator) catch return false;
            n.* = c.*;
            bio_new.biter = .{ .codepoint = n };
        },
    }
    if (bio_orig.text) |t| {
        t.retain();
        bio_new.text = t;
    }
    if (bio_orig.compiled_rules) |r| {
        r.retain();
        bio_new.compiled_rules = r;
    }
    return true;
}

// BreakIterator_compare_objects: equal iterators compare equal, anything
// else is unequal
fn compareHook(ctx: *NativeContext, op: vm_mod.NativeBinop, a: Value, b: Value) RuntimeError!?Value {
    if (op != .compare) return null;
    if (a != .object or b != .object) return null;
    if (!ctx.vm.isInstanceOf(a.object.class_name, class_name) or !ctx.vm.isInstanceOf(b.object.class_name, class_name)) return null;
    const ba: ?BreakIterator = if (state(a.object)) |s| s.biter else null;
    const bb: ?BreakIterator = if (state(b.object)) |s| s.biter else null;
    if (ba == null or bb == null) return .{ .int = if (ba == null and bb == null) 0 else 1 };
    const equal = switch (ba.?) {
        .icu => |x| switch (bb.?) {
            .icu => |y| icu.zphp_brkx_equals(x, y) != 0,
            .codepoint => false,
        },
        .codepoint => |x| switch (bb.?) {
            .codepoint => |y| x.equals(y),
            .icu => false,
        },
    };
    return .{ .int = if (equal) 0 else 1 };
}

// BreakIterator_get_debug_info: "type" is the C++ class's typeid name as
// the reference php's compiler mangles it
fn debugProperties(ctx: *NativeContext, obj: *PhpObject, purpose: object_properties.Purpose) RuntimeError!?*PhpArray {
    if (purpose != .debug) return null;
    const out = try ctx.createArray();
    const bio = state(obj);
    const biter = if (bio) |b| b.biter else null;
    if (biter == null) {
        try out.set(ctx.allocator, .{ .string = Value.String.borrowed("valid") }, .{ .bool = false });
        return out;
    }
    try out.set(ctx.allocator, .{ .string = Value.String.borrowed("valid") }, .{ .bool = true });
    if (bio.?.text) |t| {
        try out.set(ctx.allocator, .{ .string = Value.String.borrowed("text") }, .{ .string = t });
    } else try out.set(ctx.allocator, .{ .string = Value.String.borrowed("text") }, .null);
    const type_name = switch (biter.?) {
        .icu => blk: {
            const ns = std.mem.span(icu.zphp_brkx_icu_namespace());
            break :blk try std.fmt.allocPrint(ctx.allocator, "N{d}{s}22RuleBasedBreakIteratorE", .{ ns.len, ns });
        },
        .codepoint => try ctx.allocator.dupe(u8, "N3PHP22CodePointBreakIteratorE"),
    };
    defer ctx.allocator.free(type_name);
    try out.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("type") }, type_name);
    return out;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .native_cleanup = cleanup,
        .native_clone = cloneHook,
        .native_binop = compareHook,
        .native_properties = debugProperties,
    };
    try def.interfaces.append(a, "IteratorAggregate");
    const n = icu.zphp_icu_class_constant_count();
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        var cls: [*:0]const u8 = undefined;
        var name: [*:0]const u8 = undefined;
        var value: i64 = 0;
        icu.zphp_icu_class_constant(i, &cls, &name, &value);
        if (!std.mem.eql(u8, std.mem.span(cls), class_name)) continue;
        const key = std.mem.span(name);
        try def.constants.put(a, key, .{ .int = value });
        try def.constant_order.append(a, key);
    }
    try @import("breakiterator_methods.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);

    var rbbi = ClassDef{ .name = rbbi_class_name, .parent = class_name };
    try @import("rulebasedbreakiterator_methods.zig").registerMethods(vm, a, &rbbi);
    try vm.classes.put(a, rbbi_class_name, rbbi);

    var cpbi = ClassDef{ .name = cpbi_class_name, .parent = class_name };
    try @import("codepointiterator_methods.zig").registerMethods(vm, a, &cpbi);
    try vm.classes.put(a, cpbi_class_name, cpbi);
}
