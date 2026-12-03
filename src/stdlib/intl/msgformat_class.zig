// php's ext/intl/msgformat/msgformat_class.cpp and msgformat_data.cpp:
// MessageFormatter objects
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

pub const class_name = "MessageFormatter";

// the Formattable::Type each argument a pattern declares takes, by number
// and (as UTF-16 bytes) by name
pub const ArgTypes = struct {
    by_index: std.AutoHashMapUnmanaged(u64, i32) = .empty,
    by_name: std.StringHashMapUnmanaged(i32) = .empty,

    pub fn deinit(self: *ArgTypes, a: Allocator) void {
        var it = self.by_name.keyIterator();
        while (it.next()) |k| a.free(k.*);
        self.by_name.deinit(a);
        self.by_index.deinit(a);
    }
};

// msgformat_data
pub const MessageFormatObject = struct {
    a: Allocator,
    err: IntlError = .{},
    umsgf: ?*icu.UMessageFormat = null,
    orig_format: ?[]u8 = null,
    arg_types: ?*ArgTypes = null,
    // the time zone was given to the date subformats
    tz_set: bool = false,

    pub fn dropArgTypes(self: *MessageFormatObject) void {
        if (self.arg_types) |t| {
            t.deinit(self.a);
            self.a.destroy(t);
        }
        self.arg_types = null;
    }

    // msgformat_data_free
    pub fn free(self: *MessageFormatObject) void {
        if (self.umsgf) |f| icu.zphp_mf_close(f);
        self.umsgf = null;
        if (self.orig_format) |o| self.a.free(o);
        self.orig_format = null;
        self.dropArgTypes();
        self.err.deinit();
        self.err = .{};
    }

    pub fn deinit(self: *MessageFormatObject) void {
        self.free();
    }
};

pub fn state(obj: *PhpObject) ?*MessageFormatObject {
    if (obj.native.kind != .intl_message_formatter or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*MessageFormatObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(MessageFormatObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .intl_message_formatter, .ptr = @intFromPtr(s) };
    return s;
}

// MSG_FORMAT_METHOD_FETCH_OBJECT_NO_CHECK
pub fn fetch(vm: *VM, obj: *PhpObject) RuntimeError!*MessageFormatObject {
    const mfo = try peek(vm, obj);
    intl_error.reset(vm, &mfo.err);
    return mfo;
}

// MSG_FORMAT_METHOD_FETCH_OBJECT
pub fn fetchConstructed(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*MessageFormatObject {
    const mfo = try fetch(ctx.vm, obj);
    if (mfo.umsgf == null) return php_intl.throwError(ctx, "Error", "Found unconstructed MessageFormatter", .{});
    return mfo;
}

pub fn cleanup(obj: *PhpObject) bool {
    const mfo = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    mfo.deinit();
    mfo.a.destroy(mfo);
    obj.native = .{};
    return true;
}

// MessageFormatter_object_clone
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    const s = vm.allocator.create(MessageFormatObject) catch return false;
    s.* = .{ .a = vm.allocator };
    copy.native = .{ .kind = .intl_message_formatter, .ptr = @intFromPtr(s) };
    const orig = state(src) orelse {
        vm.setPendingException("Error", "Cannot clone uninitialized MessageFormatter") catch {};
        return false;
    };
    if (orig.orig_format) |o| s.orig_format = vm.allocator.dupe(u8, o) catch return false;
    s.tz_set = orig.tz_set;
    const f = orig.umsgf orelse {
        vm.setPendingException("Error", "Cannot clone uninitialized MessageFormatter") catch {};
        return false;
    };
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    s.umsgf = icu.zphp_mf_clone(f, &status);
    if (icu.failure(status)) {
        vm.setPendingException("Error", "Failed to clone MessageFormatter") catch {};
        return false;
    }
    return true;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .native_clone = cloneHook };
    try @import("msgformat.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);
}
