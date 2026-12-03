// php's ext/intl/intl_error.c: the last error, kept globally and in the
// object whose method failed (see php's ERROR_CONVENTIONS.md). a null
// error pointer means the global one, which is also where intl.error_level
// warns and intl.use_exceptions throws
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const UErrorCode = icu.UErrorCode;

pub const IntlError = struct {
    code: UErrorCode = icu.U_ZERO_ERROR,
    // the message with the function's name before it, owned by `a`
    custom_error_message: ?[]u8 = null,
    a: ?Allocator = null,

    pub fn deinit(self: *IntlError) void {
        self.freeMessage();
    }

    fn freeMessage(self: *IntlError) void {
        if (self.custom_error_message) |m| self.a.?.free(m);
        self.custom_error_message = null;
    }
};

fn resolve(vm: *VM, err: ?*IntlError) RuntimeError!*IntlError {
    if (err) |e| return e;
    return &(try php_intl.globals(vm)).g_error;
}

// intl_error_reset
pub fn reset(vm: *VM, err: ?*IntlError) void {
    const e = resolve(vm, err) catch return;
    e.code = icu.U_ZERO_ERROR;
    e.freeMessage();
}

// intl_error_set_code
pub fn setCode(vm: *VM, err: ?*IntlError, code: UErrorCode) void {
    const e = resolve(vm, err) catch return;
    e.code = code;
}

// intl_error_get_code
pub fn getCode(vm: *VM, err: ?*const IntlError) UErrorCode {
    if (err) |e| return e.code;
    const g = php_intl.globals(vm) catch return icu.U_ZERO_ERROR;
    return g.g_error.code;
}

// get_active_function_or_method_name
pub fn activeFunction(vm: *VM) []const u8 {
    if (vm.native_call) |call| return call.label;
    // an object handler (ResourceBundle's [] read) runs in the script's own
    // frame
    if (vm.frame_count == 0) return "";
    return if (vm.currentFrame().func) |f| f.name else "main";
}

// intl_error_set_custom_msg: the global error also warns at
// intl.error_level and throws an IntlException under intl.use_exceptions
pub fn setCustomMsg(vm: *VM, err: ?*IntlError, msg: []const u8) RuntimeError!void {
    const func = activeFunction(vm);
    const prefixed = if (func.len > 0)
        try std.fmt.allocPrint(vm.allocator, "{s}(): {s}", .{ func, msg })
    else
        try vm.allocator.dupe(u8, msg);
    errdefer vm.allocator.free(prefixed);
    if (err == null) {
        const level = php_intl.errorLevel(vm);
        if (level != 0) {
            // php_error_docref names the function itself
            const text = if (func.len > 0) try std.fmt.allocPrint(vm.allocator, "{s}(): {s}", .{ func, msg }) else try vm.allocator.dupe(u8, msg);
            defer vm.allocator.free(text);
            try vm.raiseError(level, text);
        }
        if (php_intl.useExceptions(vm)) try throwException(vm, prefixed);
    }
    const e = try resolve(vm, err);
    e.freeMessage();
    e.custom_error_message = prefixed;
    e.a = vm.allocator;
}

// zend_throw_error_exception(IntlException_ce_ptr, ...): an exception
// already thrown becomes the new one's previous
pub fn throwException(vm: *VM, msg: []const u8) RuntimeError!void {
    try throwChained(vm, "IntlException", msg);
}

pub fn throwChained(vm: *VM, class: []const u8, msg: []const u8) RuntimeError!void {
    const old = vm.takePending();
    try vm.setPendingException(class, msg);
    if (old) |o| {
        defer vm.stackRelease(o);
        if (o == .object) if (vm.pending_exception) |new| if (new == .object) {
            _ = try vm.chainPrevious(new.object, o.object);
        };
    }
}

// intl_error_set
pub fn set(vm: *VM, err: ?*IntlError, code: UErrorCode, msg: []const u8) RuntimeError!void {
    setCode(vm, err, code);
    try setCustomMsg(vm, err, msg);
}

// intl_errors_set: the object's error and the global one
pub fn errorsSet(vm: *VM, err: ?*IntlError, code: UErrorCode, msg: []const u8) RuntimeError!void {
    errorsSetCode(vm, err, code);
    try errorsSetCustomMsg(vm, err, msg);
}

// intl_errors_reset
pub fn errorsReset(vm: *VM, err: ?*IntlError) void {
    if (err) |e| reset(vm, e);
    reset(vm, null);
}

// intl_errors_set_custom_msg
pub fn errorsSetCustomMsg(vm: *VM, err: ?*IntlError, msg: []const u8) RuntimeError!void {
    if (err) |e| try setCustomMsg(vm, e, msg);
    try setCustomMsg(vm, null, msg);
}

// intl_errors_set_code
pub fn errorsSetCode(vm: *VM, err: ?*IntlError, code: UErrorCode) void {
    if (err) |e| setCode(vm, e, code);
    setCode(vm, null, code);
}

// intl_error_get_message: "<message>: <code name>", or the code's name
pub fn getMessage(a: Allocator, err: *const IntlError) Allocator.Error![]u8 {
    const name = std.mem.span(icu.zphp_u_error_name(err.code));
    if (err.custom_error_message) |m| return std.fmt.allocPrint(a, "{s}: {s}", .{ m, name });
    return a.dupe(u8, name);
}

pub fn globalMessage(vm: *VM, a: Allocator) RuntimeError![]u8 {
    const g = try php_intl.globals(vm);
    return getMessage(a, &g.g_error);
}
