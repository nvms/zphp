// php's ext/intl/formatter/formatter_class.cpp and formatter_data.cpp:
// NumberFormatter objects
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const class_name = "NumberFormatter";

// NumberFormatter_object (formatter_data)
pub const FormatterObject = struct {
    a: Allocator,
    err: IntlError = .{},
    unum: ?*icu.NumberFormat = null,
};

pub fn state(obj: *PhpObject) ?*FormatterObject {
    if (obj.native.kind != .number_formatter or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

pub fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*FormatterObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(FormatterObject);
    s.* = .{ .a = vm.allocator };
    obj.native = .{ .kind = .number_formatter, .ptr = @intFromPtr(s) };
    return s;
}

// FORMATTER_METHOD_FETCH_OBJECT_NO_CHECK
pub fn fetch(vm: *VM, obj: *PhpObject) RuntimeError!*FormatterObject {
    const nfo = try peek(vm, obj);
    intl_error.reset(vm, &nfo.err);
    return nfo;
}

// FORMATTER_METHOD_FETCH_OBJECT
pub fn fetchConstructed(ctx: *NativeContext, obj: *PhpObject) RuntimeError!*FormatterObject {
    const nfo = try fetch(ctx.vm, obj);
    if (nfo.unum == null) return php_intl.throwError(ctx, "Error", "Found unconstructed NumberFormatter", .{});
    return nfo;
}

pub fn cleanup(obj: *PhpObject) bool {
    const nfo = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    if (nfo.unum) |f| icu.zphp_numfmt_delete(f);
    nfo.err.deinit();
    nfo.a.destroy(nfo);
    obj.native = .{};
    return true;
}

// NumberFormatter_object_clone
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    const s = vm.allocator.create(FormatterObject) catch return false;
    s.* = .{ .a = vm.allocator };
    copy.native = .{ .kind = .number_formatter, .ptr = @intFromPtr(s) };
    const orig = state(src);
    const f = (if (orig) |o| o.unum else null) orelse {
        vm.setPendingException("Error", "Cannot clone uninitialized NumberFormatter") catch {};
        return false;
    };
    s.unum = icu.zphp_numfmt_clone(f) orelse {
        vm.setPendingException("Error", "Failed to clone NumberFormatter") catch {};
        return false;
    };
    return true;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = class_name, .native_cleanup = cleanup, .native_clone = cloneHook };
    const consts = .{
        .{ "PATTERN_DECIMAL", 0 },          .{ "DECIMAL", 1 },                    .{ "DECIMAL_COMPACT_SHORT", 14 },
        .{ "DECIMAL_COMPACT_LONG", 15 },    .{ "CURRENCY", 2 },                   .{ "PERCENT", 3 },
        .{ "SCIENTIFIC", 4 },               .{ "SPELLOUT", 5 },                   .{ "ORDINAL", 6 },
        .{ "DURATION", 7 },                 .{ "PATTERN_RULEBASED", 9 },          .{ "IGNORE", 0 },
        .{ "CURRENCY_ISO", 10 },            .{ "CURRENCY_PLURAL", 11 },           .{ "CURRENCY_ACCOUNTING", 12 },
        .{ "CASH_CURRENCY", 13 },           .{ "CURRENCY_STANDARD", 16 },         .{ "DEFAULT_STYLE", 1 },
        .{ "ROUND_CEILING", 0 },            .{ "ROUND_FLOOR", 1 },                .{ "ROUND_DOWN", 2 },
        .{ "ROUND_UP", 3 },                 .{ "ROUND_TOWARD_ZERO", 2 },          .{ "ROUND_AWAY_FROM_ZERO", 3 },
        .{ "ROUND_HALFEVEN", 4 },           .{ "ROUND_HALFODD", 8 },              .{ "ROUND_HALFDOWN", 5 },
        .{ "ROUND_HALFUP", 6 },             .{ "PAD_BEFORE_PREFIX", 0 },          .{ "PAD_AFTER_PREFIX", 1 },
        .{ "PAD_BEFORE_SUFFIX", 2 },        .{ "PAD_AFTER_SUFFIX", 3 },           .{ "PARSE_INT_ONLY", 0 },
        .{ "GROUPING_USED", 1 },            .{ "DECIMAL_ALWAYS_SHOWN", 2 },       .{ "MAX_INTEGER_DIGITS", 3 },
        .{ "MIN_INTEGER_DIGITS", 4 },       .{ "INTEGER_DIGITS", 5 },             .{ "MAX_FRACTION_DIGITS", 6 },
        .{ "MIN_FRACTION_DIGITS", 7 },      .{ "FRACTION_DIGITS", 8 },            .{ "MULTIPLIER", 9 },
        .{ "GROUPING_SIZE", 10 },           .{ "ROUNDING_MODE", 11 },             .{ "ROUNDING_INCREMENT", 12 },
        .{ "FORMAT_WIDTH", 13 },            .{ "PADDING_POSITION", 14 },          .{ "SECONDARY_GROUPING_SIZE", 15 },
        .{ "SIGNIFICANT_DIGITS_USED", 16 }, .{ "MIN_SIGNIFICANT_DIGITS", 17 },    .{ "MAX_SIGNIFICANT_DIGITS", 18 },
        .{ "LENIENT_PARSE", 19 },           .{ "POSITIVE_PREFIX", 0 },            .{ "POSITIVE_SUFFIX", 1 },
        .{ "NEGATIVE_PREFIX", 2 },          .{ "NEGATIVE_SUFFIX", 3 },            .{ "PADDING_CHARACTER", 4 },
        .{ "CURRENCY_CODE", 5 },            .{ "DEFAULT_RULESET", 6 },            .{ "PUBLIC_RULESETS", 7 },
        .{ "DECIMAL_SEPARATOR_SYMBOL", 0 }, .{ "GROUPING_SEPARATOR_SYMBOL", 1 },  .{ "PATTERN_SEPARATOR_SYMBOL", 2 },
        .{ "PERCENT_SYMBOL", 3 },           .{ "ZERO_DIGIT_SYMBOL", 4 },          .{ "DIGIT_SYMBOL", 5 },
        .{ "MINUS_SIGN_SYMBOL", 6 },        .{ "PLUS_SIGN_SYMBOL", 7 },           .{ "CURRENCY_SYMBOL", 8 },
        .{ "INTL_CURRENCY_SYMBOL", 9 },     .{ "MONETARY_SEPARATOR_SYMBOL", 10 }, .{ "EXPONENTIAL_SYMBOL", 11 },
        .{ "PERMILL_SYMBOL", 12 },          .{ "PAD_ESCAPE_SYMBOL", 13 },         .{ "INFINITY_SYMBOL", 14 },
        .{ "NAN_SYMBOL", 15 },              .{ "SIGNIFICANT_DIGIT_SYMBOL", 16 },  .{ "MONETARY_GROUPING_SEPARATOR_SYMBOL", 17 },
        .{ "TYPE_DEFAULT", 0 },             .{ "TYPE_INT32", 1 },                 .{ "TYPE_INT64", 2 },
        .{ "TYPE_DOUBLE", 3 },              .{ "TYPE_CURRENCY", 4 },
    };
    inline for (consts) |c| {
        try def.constants.put(a, c[0], .{ .int = c[1] });
        try def.constant_order.append(a, c[0]);
    }
    try @import("formatter.zig").registerMethods(vm, a, &def);
    try vm.classes.put(a, class_name, def);
}
