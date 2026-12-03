// php's ext/intl/collator/collator_class.cpp and collator_class.h: Collator
// objects
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const class_name = "Collator";

// Collator_object
pub const CollatorObject = struct {
    a: Allocator,
    err: IntlError = .{},
    ucoll: ?*icu.UCollator = null,
};

pub fn state(obj: *PhpObject) ?*CollatorObject {
    if (obj.native.kind != .collator or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*CollatorObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(CollatorObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .collator, .ptr = @intFromPtr(s) };
    return s;
}

// COLLATOR_METHOD_FETCH_OBJECT
pub fn fetch(vm: *VM, obj: *PhpObject) RuntimeError!*CollatorObject {
    const co = try peek(vm, obj);
    intl_error.reset(vm, &co.err);
    return co;
}

// collator_check_initialized
pub fn checkInitialized(ctx: *NativeContext, co: *CollatorObject) RuntimeError!void {
    if (co.ucoll != null) return;
    intl_error.setCode(ctx.vm, null, co.err.code);
    try intl_error.errorsSetCustomMsg(ctx.vm, &co.err, "Object not initialized");
    return php_intl.throwError(ctx, "Error", "Object not initialized", .{});
}

pub fn cleanup(obj: *PhpObject) bool {
    const co = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (co.ucoll) |c| icu.zphp_coll_close(c);
    co.err.deinit();
    co.a.destroy(co);
    obj.native = .{};
    return true;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .uncloneable = true };
    const consts = .{
        .{ "DEFAULT_VALUE", -1 }, .{ "PRIMARY", 0 },                  .{ "SECONDARY", 1 },
        .{ "TERTIARY", 2 },       .{ "DEFAULT_STRENGTH", 2 },         .{ "QUATERNARY", 3 },
        .{ "IDENTICAL", 15 },     .{ "OFF", 16 },                     .{ "ON", 17 },
        .{ "SHIFTED", 20 },       .{ "NON_IGNORABLE", 21 },           .{ "LOWER_FIRST", 24 },
        .{ "UPPER_FIRST", 25 },   .{ "FRENCH_COLLATION", 0 },         .{ "ALTERNATE_HANDLING", 1 },
        .{ "CASE_FIRST", 2 },     .{ "CASE_LEVEL", 3 },               .{ "NORMALIZATION_MODE", 4 },
        .{ "STRENGTH", 5 },       .{ "HIRAGANA_QUATERNARY_MODE", 6 }, .{ "NUMERIC_COLLATION", 7 },
        .{ "SORT_REGULAR", 0 },   .{ "SORT_STRING", 1 },              .{ "SORT_NUMERIC", 2 },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    try @import("collator.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);
}
