// php's ext/intl/collator/collator_create.cpp: collator_create() and
// Collator's constructor
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_data = @import("intl_data.zig");
const coll_class = @import("collator_class.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

// collator_ctor: false when it failed
fn ctor(ctx: *NativeContext, args: []const Value, obj: *PhpObject) RuntimeError!bool {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_arg = try call.str(0);
    if (!try intl_data.checkLocaleLen(ctx, locale_arg.len)) return false;
    const co = try coll_class.fetch(ctx.vm, obj);
    if (co.ucoll != null) return php_intl.throwError(ctx, "Error", "Collator object is already constructed", .{});
    const locale: [:0]const u8 = if (locale_arg.len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(locale_arg);
    co.ucoll = icu.zphp_coll_open(locale.ptr, &co.err.code);
    return intl_data.methodCheckStatus(ctx.vm, &co.err, "unable to open ICU collator");
}

pub fn create(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.createObject(coll_class.class_name);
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
