// php's ext/intl/spoofchecker/spoofchecker_class.cpp: Spoofchecker objects
// and their ICU checker, with the check result uspoof_check2 fills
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

pub const class_name = "Spoofchecker";

// Spoofchecker_object
pub const SpoofcheckerObject = struct {
    a: Allocator,
    err: IntlError = .{},
    uspoof: ?*icu.USpoofChecker = null,
    uspoofres: ?*icu.USpoofCheckResult = null,
};

pub fn state(obj: *PhpObject) ?*SpoofcheckerObject {
    if (obj.native.kind != .intl_spoofchecker or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*SpoofcheckerObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(SpoofcheckerObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .intl_spoofchecker, .ptr = @intFromPtr(s) };
    return s;
}

// SPOOFCHECKER_METHOD_FETCH_OBJECT_NO_CHECK
pub fn fetchNoCheck(vm: *VM, obj: *PhpObject) RuntimeError!*SpoofcheckerObject {
    const co = try peek(vm, obj);
    intl_error.reset(vm, &co.err);
    return co;
}

// SPOOFCHECKER_METHOD_FETCH_OBJECT
pub fn fetch(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*SpoofcheckerObject {
    const co = try fetchNoCheck(ctx.vm, obj);
    if (co.uspoof == null) return php_intl.throwError(ctx, "Error", "Found unconstructed Spoofchecker", .{});
    return co;
}

// spoofchecker_object_destroy
fn destroy(co: *SpoofcheckerObject) void {
    if (co.uspoof) |u| icu.zphp_icu_uspoof_close(u);
    co.uspoof = null;
    icu.zphp_icu_uspoof_closeCheckResult(co.uspoofres);
    co.uspoofres = null;
}

pub fn cleanup(obj: *PhpObject) bool {
    const co = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    destroy(co);
    co.err.deinit();
    co.a.destroy(co);
    obj.native = .{};
    return true;
}

// spoofchecker_clone_obj: the copy gets the checker but no check result,
// as php's does
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    copy.native = .{};
    const s = vm.allocator.create(SpoofcheckerObject) catch return false;
    s.* = .{ .a = vm.allocator };
    copy.native = .{ .kind = .intl_spoofchecker, .ptr = @intFromPtr(s) };
    const orig = state(src);
    if (orig == null or orig.?.uspoof == null) {
        vm.setPendingException("Error", "Cannot clone uninitialized SpoofChecker") catch {};
        return false;
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    s.uspoof = icu.zphp_icu_uspoof_clone(orig.?.uspoof.?, &status);
    if (icu.failure(status)) {
        destroy(s);
        vm.setPendingException("Error", "Failed to clone SpoofChecker") catch {};
        return false;
    }
    return true;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .native_clone = cloneHook };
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
    try @import("spoofchecker_main.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);
}
