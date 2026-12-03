// php's ext/intl/collator/collator.stub.php: Collator's methods and the
// collator_* functions sharing them
const std = @import("std");
const php_intl = @import("php_intl.zig");
const create = @import("collator_create.zig");
const attr = @import("collator_attr.zig");
const sort = @import("collator_sort.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;
const CLASS = @import("collator_class.zig").class_name;

const plain = php_intl.plain;

const Entry = struct { []const u8, ?[]const u8, php_intl.NativeFn, bool };

// method, the function sharing it (null for a method only), implementation,
// static
const methods = [_]Entry{
    .{ "__construct", null, plain(create.construct), false },
    .{ "create", "collator_create", plain(create.create), true },
    .{ "compare", "collator_compare", plain(attr.compare), false },
    .{ "sort", "collator_sort", plain(sort.sort), false },
    .{ "sortWithSortKeys", "collator_sort_with_sort_keys", plain(sort.sortWithSortKeys), false },
    .{ "asort", "collator_asort", plain(sort.asort), false },
    .{ "getAttribute", "collator_get_attribute", plain(attr.getAttribute), false },
    .{ "setAttribute", "collator_set_attribute", plain(attr.setAttribute), false },
    .{ "getStrength", "collator_get_strength", plain(attr.getStrength), false },
    .{ "setStrength", "collator_set_strength", plain(attr.setStrength), false },
    .{ "getLocale", "collator_get_locale", plain(attr.getLocale), false },
    .{ "getErrorCode", "collator_get_error_code", plain(attr.getErrorCode), false },
    .{ "getErrorMessage", "collator_get_error_message", plain(attr.getErrorMessage), false },
    .{ "getSortKey", "collator_get_sort_key", plain(sort.getSortKey), false },
};

pub const entries = blk: {
    var n: usize = 0;
    for (methods) |m| {
        if (m[1] != null) n += 1;
    }
    var list: [n]php_intl.Entry = undefined;
    var i: usize = 0;
    for (methods) |m| if (m[1]) |f| {
        list[i] = .{ f, m[2] };
        i += 1;
    };
    break :blk list;
};

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = m[3] });
        try vm.native_fns.put(a, CLASS ++ "::" ++ m[0], m[2]);
    }
}
