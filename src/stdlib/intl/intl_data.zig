// php's ext/intl/intl_data.h and intl_error.c's intl_parse_error_to_string:
// the status checks every class's methods share
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const IntlError = intl_error.IntlError;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

// INTL_CHECK_STATUS / INTL_CHECK_STATUS_OR_NULL: false when the caller
// returns
pub fn checkStatus(vm: *VM, code: icu.UErrorCode, msg: []const u8) RuntimeError!bool {
    intl_error.setCode(vm, null, code);
    if (icu.failure(code)) {
        try intl_error.setCustomMsg(vm, null, msg);
        return false;
    }
    return true;
}

// INTL_METHOD_CHECK_STATUS and INTL_CTOR_CHECK_STATUS
pub fn methodCheckStatus(vm: *VM, err: *IntlError, msg: []const u8) RuntimeError!bool {
    intl_error.setCode(vm, null, err.code);
    if (icu.failure(err.code)) {
        try intl_error.errorsSetCustomMsg(vm, err, msg);
        return false;
    }
    return true;
}

// INTL_METHOD_RETVAL_UTF8
pub fn retvalUtf8(ctx: *NativeContext, err: *IntlError, units: []const u16) RuntimeError!NativeResult {
    const out = try intl_convert.utf16ToUtf8(ctx.allocator, units, &err.code);
    if (!try methodCheckStatus(ctx.vm, err, "Error converting value to UTF-8")) {
        if (out) |o| ctx.allocator.free(o);
        return php_intl.boolResult(false);
    }
    return php_intl.ownedStringResult(ctx, out.?);
}

// INTL_CHECK_LOCALE_LEN / _OR_FAILURE: false when the locale is too long
// (the global error says so)
pub fn checkLocaleLen(ctx: *NativeContext, len: usize) RuntimeError!bool {
    if (len > php_intl.max_locale_len) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Locale string too long, should be no longer than {d} characters", .{php_intl.max_locale_len});
        defer ctx.allocator.free(msg);
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
        return false;
    }
    return true;
}

// a NUL-terminated UTF-16 context buffer's UTF-8 form
fn contextUtf8(a: Allocator, ctx_units: []const u16) Allocator.Error!?[]u8 {
    const n = std.mem.indexOfScalar(u16, ctx_units, 0) orelse ctx_units.len;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    return intl_convert.utf16ToUtf8(a, ctx_units[0..n], &status);
}

// intl_parse_error_to_string
pub fn parseErrorToString(a: Allocator, pe: *const icu.UParseError) Allocator.Error![]u8 {
    var ret: std.ArrayListUnmanaged(u8) = .empty;
    errdefer ret.deinit(a);
    var any = false;
    try ret.appendSlice(a, "parse error ");
    if (pe.line > 0) {
        try ret.print(a, "on line {d}", .{pe.line});
        any = true;
    }
    if (pe.offset >= 0) {
        try ret.appendSlice(a, if (any) ", " else "at ");
        try ret.print(a, "offset {d}", .{pe.offset});
        any = true;
    }
    if (pe.preContext[0] != 0) {
        if (any) try ret.appendSlice(a, ", ");
        try ret.appendSlice(a, "after \"");
        if (try contextUtf8(a, &pe.preContext)) |u| {
            defer a.free(u);
            try ret.appendSlice(a, u);
        } else try ret.appendSlice(a, "(could not convert parser error pre-context to UTF-8)");
        try ret.appendSlice(a, "\"");
        any = true;
    }
    if (pe.postContext[0] != 0) {
        if (any) try ret.appendSlice(a, ", ");
        try ret.appendSlice(a, "before or at \"");
        if (try contextUtf8(a, &pe.postContext)) |u| {
            defer a.free(u);
            try ret.appendSlice(a, u);
        } else try ret.appendSlice(a, "(could not convert parser error post-context to UTF-8)");
        try ret.appendSlice(a, "\"");
        any = true;
    }
    if (!any) {
        ret.clearRetainingCapacity();
        try ret.appendSlice(a, "no parse error");
    }
    return ret.toOwnedSlice(a);
}

// a UStr's UTF-8 form (intl_charFromString), freeing the UStr
pub fn takeUstrUtf8(a: Allocator, s: *icu.UStr, status: *icu.UErrorCode) Allocator.Error!?[]u8 {
    defer icu.zphp_ustr_free(s);
    return intl_convert.charFromString(a, s, status);
}
