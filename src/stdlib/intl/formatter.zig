// php's ext/intl/formatter/formatter.stub.php: NumberFormatter's methods and
// the numfmt_* functions sharing them
const std = @import("std");
const php_intl = @import("php_intl.zig");
const main = @import("formatter_main.zig");
const attr = @import("formatter_attr.zig");
const fmt = @import("formatter_format.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;
const CLASS = @import("formatter_class.zig").class_name;

const reset = php_intl.withErrorReset;
const plain = php_intl.plain;

const Entry = struct { []const u8, ?[]const u8, php_intl.NativeFn, bool };

// method, the function sharing it (null for a method only), implementation,
// static. every one starts with INTL_METHOD_INIT_VARS's error reset
const methods = [_]Entry{
    .{ "__construct", null, plain(main.construct), false },
    .{ "create", "numfmt_create", plain(main.create), true },
    .{ "format", "numfmt_format", reset(fmt.format), false },
    .{ "parse", "numfmt_parse", reset(fmt.parse), false },
    .{ "formatCurrency", "numfmt_format_currency", reset(fmt.formatCurrency), false },
    .{ "parseCurrency", "numfmt_parse_currency", reset(fmt.parseCurrency), false },
    .{ "setAttribute", "numfmt_set_attribute", reset(attr.setAttribute), false },
    .{ "getAttribute", "numfmt_get_attribute", reset(attr.getAttribute), false },
    .{ "setTextAttribute", "numfmt_set_text_attribute", reset(attr.setTextAttribute), false },
    .{ "getTextAttribute", "numfmt_get_text_attribute", reset(attr.getTextAttribute), false },
    .{ "setSymbol", "numfmt_set_symbol", reset(attr.setSymbol), false },
    .{ "getSymbol", "numfmt_get_symbol", reset(attr.getSymbol), false },
    .{ "setPattern", "numfmt_set_pattern", reset(attr.setPattern), false },
    .{ "getPattern", "numfmt_get_pattern", reset(attr.getPattern), false },
    .{ "getLocale", "numfmt_get_locale", reset(attr.getLocale), false },
    .{ "getErrorCode", "numfmt_get_error_code", reset(main.getErrorCode), false },
    .{ "getErrorMessage", "numfmt_get_error_message", reset(main.getErrorMessage), false },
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
