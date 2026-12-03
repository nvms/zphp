// php's ext/intl/normalizer/normalizer_class.cpp: the Normalizer class
const std = @import("std");
const php_intl = @import("php_intl.zig");
const nn = @import("normalizer_normalize.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;

pub const class_name = "Normalizer";

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name };
    const consts = .{
        .{ "FORM_D", nn.FORM_D },         .{ "NFD", nn.FORM_D },
        .{ "FORM_KD", nn.FORM_KD },       .{ "NFKD", nn.FORM_KD },
        .{ "FORM_C", nn.FORM_C },         .{ "NFC", nn.FORM_C },
        .{ "FORM_KC", nn.FORM_KC },       .{ "NFKC", nn.FORM_KC },
        .{ "FORM_KC_CF", nn.FORM_KC_CF }, .{ "NFKC_CF", nn.FORM_KC_CF },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    inline for (nn.methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = true });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], m[2]);
    }
    try vm.classes.put(a, class_name, def);
}
