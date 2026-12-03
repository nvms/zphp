// php's ext/intl/breakiterator/codepointiterator_methods.cpp:
// IntlCodePointBreakIterator::getLastCodePoint
const std = @import("std");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const bc = @import("breakiterator_class.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

fn getLastCodePoint(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const bio = try bc.fetch(ctx, obj);
    return switch (bio.biter.?) {
        .codepoint => |c| php_intl.longResult(c.getLastCodePoint()),
        .icu => error.RuntimeError,
    };
}

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    try def.addMethod(a, .{ .name = "getLastCodePoint", .arity = 0 });
    try vm.native_fns.put(a, bc.cpbi_class_name ++ "::getLastCodePoint", php_intl.plain(getLastCodePoint));
}
