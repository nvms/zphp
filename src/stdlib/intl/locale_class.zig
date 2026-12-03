// php's ext/intl/locale/locale_class.cpp and locale.stub.php: the Locale
// class, whose static methods alias the locale_* functions
const std = @import("std");
const methods = @import("locale_methods.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;

pub const class_name = "Locale";

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name };
    try def.constants.put(a, "ACTUAL_LOCALE", .{ .int = 0 });
    try def.constants.put(a, "VALID_LOCALE", .{ .int = 1 });
    try def.constants.put(a, "DEFAULT_LOCALE", .null);
    const tags = .{
        .{ "LANG_TAG", methods.LOC_LANG_TAG },
        .{ "EXTLANG_TAG", methods.LOC_EXTLANG_TAG },
        .{ "SCRIPT_TAG", methods.LOC_SCRIPT_TAG },
        .{ "REGION_TAG", methods.LOC_REGION_TAG },
        .{ "VARIANT_TAG", methods.LOC_VARIANT_TAG },
        .{ "GRANDFATHERED_LANG_TAG", methods.LOC_GRANDFATHERED_LANG_TAG },
        .{ "PRIVATE_TAG", methods.LOC_PRIVATE_TAG },
    };
    inline for (tags) |c| try def.constants.put(a, c[0], .{ .string = Value.String.borrowed(c[1]) });
    inline for (.{ "ACTUAL_LOCALE", "VALID_LOCALE", "DEFAULT_LOCALE", "LANG_TAG", "EXTLANG_TAG", "SCRIPT_TAG", "REGION_TAG", "VARIANT_TAG", "GRANDFATHERED_LANG_TAG", "PRIVATE_TAG" }) |n| try def.constant_order.append(a, n);
    inline for (methods.methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = true });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], m[2]);
    }
    try vm.classes.put(a, class_name, def);
}
