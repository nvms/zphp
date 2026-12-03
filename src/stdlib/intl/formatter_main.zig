// php's ext/intl/formatter/formatter_main.cpp: numfmt_create(),
// NumberFormatter's constructor and the error getters
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const nf_class = @import("formatter_class.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

// numfmt_ctor: false when it failed
fn ctor(ctx: *NativeContext, args: []const Value, obj: *PhpObject) RuntimeError!bool {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_arg = try call.str(0);
    const style = try call.long(1);
    const pattern = try call.strOrNull(2);
    if (!try intl_data.checkLocaleLen(ctx, locale_arg.len)) return false;
    const nfo = try nf_class.fetch(ctx.vm, obj);
    if (nfo.unum != null) return php_intl.throwError(ctx, "Error", "NumberFormatter object is already constructed", .{});

    var upattern: ?[]u16 = null;
    defer if (upattern) |u| intl_convert.freeUtf16(ctx.allocator, u);
    if (pattern) |p| if (p.len > 0) {
        upattern = try intl_convert.utf8ToUtf16(ctx.allocator, p, &nfo.err.code);
        if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "error converting pattern to UTF-16")) return false;
    };
    const locale: [:0]const u8 = if (locale_arg.len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(locale_arg);
    var bogus: i32 = 0;
    var iso3_len: i32 = 0;
    icu.zphp_locale_check(locale.ptr, &bogus, &iso3_len);
    if (iso3_len == 0) return call.argumentError("ValueError", 1, "\"{s}\" is invalid", .{locale});
    const canonicalized = try php_intl.canonicalizeLocale(ctx.allocator, locale);
    defer if (canonicalized) |c| ctx.allocator.free(c);
    const final_locale: [:0]const u8 = canonicalized orelse locale;
    const pat_ptr: ?[*]const u16 = if (upattern) |u| u.ptr else null;
    const pat_len: i32 = if (upattern) |u| @intCast(u.len) else 0;
    nfo.unum = icu.zphp_numfmt_create(final_locale.ptr, @truncate(style), pat_ptr, pat_len, &nfo.err.code);
    return intl_data.methodCheckStatus(ctx.vm, &nfo.err, "number formatter creation failed");
}

pub fn create(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.createObject(nf_class.class_name);
    if (!try ctor(ctx, args, obj)) {
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.scalar(.null);
    }
    return NativeResult.borrowed(.{ .object = obj });
}

pub fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    _ = try ctor(ctx, args, obj);
    return NativeResult.scalar(.null);
}

pub fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(nf_class.class_name);
    const nfo = try nf_class.peek(ctx.vm, obj);
    return php_intl.longResult(nfo.err.code);
}

pub fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(nf_class.class_name);
    const nfo = try nf_class.peek(ctx.vm, obj);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &nfo.err));
}
