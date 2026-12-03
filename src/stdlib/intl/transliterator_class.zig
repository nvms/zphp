// php's ext/intl/transliterator/transliterator_class.cpp: Transliterator
// objects, whose readonly $id names the ICU transliterator they hold
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const class_name = "Transliterator";

pub const FORWARD = 0;
pub const REVERSE = 1;

// Transliterator_object
pub const TransliteratorObject = struct {
    a: Allocator,
    err: IntlError = .{},
    utrans: ?*icu.UTransliterator = null,
};

pub fn state(obj: *PhpObject) ?*TransliteratorObject {
    if (obj.native.kind != .transliterator or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

// the object's state, made on first use, without resetting its error
pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*TransliteratorObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(TransliteratorObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .transliterator, .ptr = @intFromPtr(s) };
    return s;
}

// TRANSLITERATOR_METHOD_FETCH_OBJECT_NO_CHECK
pub fn fetchNoCheck(vm: *VM, obj: *PhpObject) RuntimeError!*TransliteratorObject {
    const to = try peek(vm, obj);
    intl_error.reset(vm, &to.err);
    return to;
}

// TRANSLITERATOR_METHOD_FETCH_OBJECT
pub fn fetch(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*TransliteratorObject {
    const to = try fetchNoCheck(ctx.vm, obj);
    if (to.utrans == null) return php_intl.throwError(ctx, "Error", "Found unconstructed transliterator", .{});
    return to;
}

// transliterator_object_construct: the object takes the transliterator
// (even when the id fails to convert) and gets its id
pub fn objectConstruct(ctx: *NativeContext, obj: *PhpObject, utrans: *icu.UTransliterator, status: *icu.UErrorCode) RuntimeError!bool {
    const to = try peek(ctx.vm, obj);
    to.utrans = utrans;
    var len: i32 = 0;
    const id = icu.zphp_icu_utrans_getUnicodeID(utrans, &len);
    const u8str = (try intl_convert.utf16ToUtf8(ctx.allocator, id[0..@intCast(len)], status)) orelse return false;
    defer ctx.allocator.free(u8str);
    try obj.setCopiedString(ctx.allocator, "id", u8str);
    return true;
}

pub fn cleanup(obj: *PhpObject) bool {
    const to = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (to.utrans) |t| icu.zphp_icu_utrans_close(t);
    to.err.deinit();
    to.a.destroy(to);
    obj.native = .{};
    return true;
}

// Transliterator_clone_obj: the members are copied already
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    copy.native = .{};
    const s = vm.allocator.create(TransliteratorObject) catch return false;
    s.* = .{ .a = vm.allocator };
    copy.native = .{ .kind = .transliterator, .ptr = @intFromPtr(s) };
    const orig = state(src);
    if (orig == null or orig.?.utrans == null) {
        vm.setPendingException("Error", "Cannot clone uninitialized Transliterator") catch {};
        return false;
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const utrans = icu.zphp_icu_utrans_clone(orig.?.utrans.?, &status);
    if (icu.failure(status)) {
        if (utrans) |t| icu.zphp_icu_utrans_close(t);
        vm.setPendingException("Error", "Failed to clone Transliterator") catch {};
        return false;
    }
    s.utrans = utrans;
    return true;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .native_clone = cloneHook };
    inline for (.{ .{ "FORWARD", FORWARD }, .{ "REVERSE", REVERSE } }) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    try def.properties.append(a, .{ .name = "id", .default = .undef, .is_readonly = true, .set_visibility = .protected, .type_str = "string" });
    try @import("transliterator_methods.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);
}
