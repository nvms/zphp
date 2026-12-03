// php's ext/intl/idn/idn.cpp: idn_to_ascii and idn_to_utf8 (UTS #46 only)
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

const INTL_IDN_VARIANT_UTS46 = 1;
const UIDNA_DEFAULT = 0;

const Mode = enum { to_ascii, to_utf8 };

// php_intl_idn_check_status
fn checkStatus(ctx: *NativeContext, err: icu.UErrorCode, msg: []const u8) RuntimeError!bool {
    intl_error.setCode(ctx.vm, null, err);
    if (icu.failure(err)) {
        try intl_error.setCustomMsg(ctx.vm, null, msg);
        return false;
    }
    return true;
}

// php_intl_idn_to_46
fn to46(ctx: *NativeContext, call: Call, domain: []const u8, option: u32, mode: Mode, want_info: bool) RuntimeError!NativeResult {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const uts46 = icu.zphp_icu_uidna_openUTS46(option, &status);
    if (!try checkStatus(ctx, status, "failed to open UIDNA instance")) return php_intl.boolResult(false);
    defer icu.zphp_icu_uidna_close(uts46.?);
    const buffer_capac: usize = if (mode == .to_ascii) 255 else 252 * 4;
    const buffer = try ctx.allocator.alloc(u8, buffer_capac + 1);
    defer ctx.allocator.free(buffer);
    var transitional: i32 = 0;
    var errors: u32 = 0;
    const len = icu.zphp_icu_uidna_name_utf8(uts46.?, @intFromBool(mode == .to_ascii), domain.ptr, @intCast(domain.len), buffer.ptr, @intCast(buffer_capac), &transitional, &errors, &status);
    if (len >= buffer_capac or !try checkStatus(ctx, status, "failed to convert name")) return php_intl.boolResult(false);
    const result = buffer[0..@intCast(len)];
    if (want_info) {
        const info = try ctx.createArray();
        try info.setCopiedString(ctx.allocator, .{ .string = Value.String.borrowed("result") }, result);
        try info.set(ctx.allocator, .{ .string = Value.String.borrowed("isTransitionalDifferent") }, .{ .bool = transitional != 0 });
        try info.set(ctx.allocator, .{ .string = Value.String.borrowed("errors") }, .{ .int = errors });
        ctx.setCallerVar(call.index(3), call.args.len, .{ .array = info });
    }
    if (errors == 0) return php_intl.stringResult(ctx, result);
    return php_intl.boolResult(false);
}

// php_intl_idn_handoff
fn handoff(ctx: *NativeContext, args: []const Value, mode: Mode) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const domain = try call.str(0);
    const option: i64 = if (call.has(1)) try call.long(1) else UIDNA_DEFAULT;
    const variant: i64 = if (call.has(2)) try call.long(2) else INTL_IDN_VARIANT_UTS46;
    const want_info = call.has(3);
    if (domain.len == 0) return call.argumentError("ValueError", 1, "must not be empty", .{});
    if (domain.len > std.math.maxInt(i32) - 1) return call.argumentError("ValueError", 1, "must be less than {d} bytes", .{std.math.maxInt(i32)});
    if (variant != INTL_IDN_VARIANT_UTS46) return call.argumentError("ValueError", 3, "must be INTL_IDNA_VARIANT_UTS46", .{});
    // zend_try_array_init: the reference holds an empty array from here on
    if (want_info) ctx.setCallerVar(call.index(3), args.len, .{ .array = try ctx.createArray() });
    // options aren't checked, as php never did
    return to46(ctx, call, domain, @truncate(@as(u64, @bitCast(option))), mode, want_info);
}

fn idnToAscii(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return handoff(ctx, args, .to_ascii);
}

fn idnToUtf8(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return handoff(ctx, args, .to_utf8);
}

pub const entries = [_]php_intl.Entry{
    .{ "idn_to_ascii", php_intl.plain(idnToAscii) },
    .{ "idn_to_utf8", php_intl.plain(idnToUtf8) },
};
