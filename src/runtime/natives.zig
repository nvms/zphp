const std = @import("std");
const Allocator = std.mem.Allocator;
const native_params = @import("../stdlib/native_params.zig");
const deprecations = @import("../stdlib/deprecations_generated.zig");
const byref_args = @import("../stdlib/byref_args.zig");

// the natives a VM can call, each with the argument counts php accepts for it.
// the counts come from the signature table once, at registration, so a call
// checks them without another lookup

pub fn Table(comptime NativeFn: type) type {
    return struct {
        const Self = @This();

        pub const Native = struct {
            call: NativeFn,
            arity: Arity,
            // bit i set: parameter i is `callable` or `?callable`
            callbacks: u32,
            // bit i set: parameter i is a plain `array`; bit 31: so is the
            // variadic parameter that takes the rest
            arrays: u32,
            // bit i set: parameter i is a plain `string` or `?string`
            strings: u32,
            // #[\NoDiscard]'s reason, for a native php marks with it
            no_discard: ?[]const u8,
            // what follows "is deprecated" for a native php marks #[\Deprecated]
            deprecated: ?[]const u8,
            // it takes a parameter by reference
            byref: bool,
            // the parameters php's argument parsing coerces to a scalar
            scalars: ScalarParams,
            // bit i set: parameter i takes a string and no other scalar, so
            // php's parsing writes a coerced scalar back into the argument
            string_writeback: u32,
            // bit i set: parameter i is int|float, which a numeric string or
            // a bool becomes in place
            number_writeback: u32,
        };

        map: std.StringHashMapUnmanaged(Native) = .{},

        pub fn put(self: *Self, allocator: Allocator, name: []const u8, call: NativeFn) !void {
            try self.map.put(allocator, name, .{ .call = call, .arity = Arity.of(name), .callbacks = callbackParams(name), .arrays = arrayParams(name), .strings = stringParams(name), .no_discard = no_discard.get(name), .deprecated = deprecations.functions.get(name), .byref = byref_args.hasByRefParams(name), .scalars = scalarParams(name), .string_writeback = stringWritebackParams(name), .number_writeback = numberWritebackParams(name) });
        }

        pub fn get(self: *const Self, name: []const u8) ?Native {
            return self.map.get(name);
        }

        pub fn contains(self: *const Self, name: []const u8) bool {
            return self.map.contains(name);
        }

        pub fn take(self: *Self, name: []const u8) ?Native {
            const kv = self.map.fetchRemove(name) orelse return null;
            return kv.value;
        }

        pub fn count(self: *const Self) usize {
            return self.map.count();
        }

        pub fn getKey(self: *const Self, name: []const u8) ?[]const u8 {
            return self.map.getKey(name);
        }

        pub fn keyIterator(self: *const Self) std.StringHashMapUnmanaged(Native).KeyIterator {
            return self.map.keyIterator();
        }

        pub fn deinit(self: *Self, allocator: Allocator) void {
            self.map.deinit(allocator);
        }
    };
}

// the natives php 8.5 marks #[\NoDiscard], with the reason it gives
const no_discard = std.StaticStringMap([]const u8).initComptime(.{
    .{ "DateTimeImmutable::modify", "as DateTimeImmutable::modify() does not modify the object itself" },
    .{ "DateTimeImmutable::add", "as DateTimeImmutable::add() does not modify the object itself" },
    .{ "DateTimeImmutable::sub", "as DateTimeImmutable::sub() does not modify the object itself" },
    .{ "DateTimeImmutable::setTimezone", "as DateTimeImmutable::setTimezone() does not modify the object itself" },
    .{ "DateTimeImmutable::setTime", "as DateTimeImmutable::setTime() does not modify the object itself" },
    .{ "DateTimeImmutable::setDate", "as DateTimeImmutable::setDate() does not modify the object itself" },
    .{ "DateTimeImmutable::setISODate", "as DateTimeImmutable::setISODate() does not modify the object itself" },
    .{ "DateTimeImmutable::setTimestamp", "as DateTimeImmutable::setTimestamp() does not modify the object itself" },
    .{ "DateTimeImmutable::setMicrosecond", "as DateTimeImmutable::setMicrosecond() does not modify the object itself" },
});

// internal functions whose variadic takes named arguments
// (Z_PARAM_VARIADIC_WITH_NAMED) and passes them on to what they call
pub fn acceptsNamedExtras(name: []const u8) bool {
    const accepting = [_][]const u8{ "call_user_func", "forward_static_call", "Closure::__invoke", "Closure::call", "ReflectionFunction::invoke", "ReflectionMethod::invoke", "ReflectionClass::newInstance" };
    for (accepting) |n| if (std.ascii.eqlIgnoreCase(n, name)) return true;
    return false;
}

// the parameters php checks as callbacks before the function runs
pub fn callbackParams(name: []const u8) u32 {
    // Z_PARAM_ZVAL: it reports a bad callable in its own words
    if (std.mem.eql(u8, name, "Closure::fromCallable")) return 0;
    // it checks its callbacks itself, after its deprecation
    if (std.mem.eql(u8, name, "session_set_save_handler")) return 0;
    // php 8.6's ArrayObject and ArrayIterator sorts take any value and
    // leave the check to the array function they call
    for ([_][]const u8{ "ArrayObject::uasort", "ArrayObject::uksort", "ArrayIterator::uasort", "ArrayIterator::uksort" }) |n| {
        if (std.mem.eql(u8, name, n)) return 0;
    }
    const signature = native_params.get(name) orelse return 0;
    var positions: u32 = 0;
    for (signature.params, 0..) |param, i| {
        if (i >= 32) break;
        if (std.mem.eql(u8, param.type, "callable") or std.mem.eql(u8, param.type, "?callable")) positions |= @as(u32, 1) << @intCast(i);
    }
    return positions;
}

pub const variadic_array_bit: u32 = 1 << 31;

// the parameters php's argument parsing requires to be strings, for natives
// (methods check their own)
pub fn stringParams(name: []const u8) u32 {
    if (std.mem.indexOf(u8, name, "::") != null) return 0;
    const signature = native_params.get(name) orelse return 0;
    var positions: u32 = 0;
    for (signature.params, 0..) |param, i| {
        if (i >= 31 or param.variadic) break;
        if (std.mem.eql(u8, param.type, "string") or std.mem.eql(u8, param.type, "?string")) positions |= @as(u32, 1) << @intCast(i);
    }
    return positions;
}

// the parameters, of functions and methods, whose argument parsing converts
// an int, float or bool argument to a string in place
// (zend_parse_arg_str_weak), so a trace made during the call shows the
// string: a string type, alone or with object, array, class or null types
pub fn stringWritebackParams(name: []const u8) u32 {
    const signature = native_params.get(name) orelse return 0;
    var positions: u32 = 0;
    for (signature.params, 0..) |param, i| {
        if (i >= 31 or param.variadic) break;
        if (param.by_ref) continue;
        const bare = if (param.type.len > 0 and param.type[0] == '?') param.type[1..] else param.type;
        var has_string = false;
        var other_scalar = false;
        var it = std.mem.splitScalar(u8, bare, '|');
        while (it.next()) |member| {
            if (std.mem.eql(u8, member, "string")) {
                has_string = true;
            } else if (std.mem.eql(u8, member, "int") or std.mem.eql(u8, member, "float") or std.mem.eql(u8, member, "bool") or
                std.mem.eql(u8, member, "false") or std.mem.eql(u8, member, "true") or std.mem.eql(u8, member, "mixed") or
                std.mem.eql(u8, member, "callable") or std.mem.eql(u8, member, "Stringable"))
            {
                other_scalar = true;
            }
        }
        if (has_string and !other_scalar) positions |= @as(u32, 1) << @intCast(i);
    }
    return positions;
}

// the int|float parameters (Z_PARAM_NUMBER), whose parsing converts a
// numeric string or a bool argument to a number in place
pub fn numberWritebackParams(name: []const u8) u32 {
    const signature = native_params.get(name) orelse return 0;
    var positions: u32 = 0;
    for (signature.params, 0..) |param, i| {
        if (i >= 31 or param.variadic) break;
        if (!param.by_ref and std.mem.eql(u8, param.type, "int|float")) positions |= @as(u32, 1) << @intCast(i);
    }
    return positions;
}

// the parameters a function declares as one scalar type, nullable or not
// (int, float, bool, string), which php's argument parsing coerces before
// the function runs: bit i of `positions` is parameter i, and `kinds` holds
// two bits per position. methods, by-reference and variadic parameters are
// left to the native
pub const ScalarParams = struct {
    positions: u32 = 0,
    nullable: u32 = 0,
    kinds: u64 = 0,

    pub const Kind = enum(u2) { int, float, bool, string };

    pub fn kind(self: ScalarParams, i: usize) Kind {
        return @fromBackingInt(@intCast(@as(u2, @truncate(self.kinds >> @intCast(i * 2)))));
    }

    pub fn has(self: ScalarParams, i: usize) bool {
        return i < 32 and self.positions & (@as(u32, 1) << @intCast(i)) != 0;
    }

    pub fn isNullable(self: ScalarParams, i: usize) bool {
        return self.nullable & (@as(u32, 1) << @intCast(i)) != 0;
    }
};

// parameters whose argument parsing differs from the type php's stub
// declares, which the native parses itself: number_format's $num is
// Z_PARAM_NUMBER, fputcsv's $eol Z_PARAM_STR_OR_NULL, hash_equals's two
// strings are zvals it refuses unless they are strings
const parsed_otherwise = std.StaticStringMap(u32).initComptime(.{
    .{ "number_format", 1 << 0 },
    .{ "fputcsv", 1 << 5 },
    .{ "hash_equals", 0b11 },
});

pub fn scalarParams(name: []const u8) ScalarParams {
    if (std.mem.indexOf(u8, name, "::") != null) return .{};
    const signature = native_params.get(name) orelse return .{};
    const skipped = parsed_otherwise.get(name) orelse 0;
    var out: ScalarParams = .{};
    for (signature.params, 0..) |param, i| {
        if (i >= 32 or param.variadic) break;
        if (param.by_ref or skipped & (@as(u32, 1) << @intCast(i)) != 0) continue;
        const nullable = param.type.len > 0 and param.type[0] == '?';
        const bare = if (nullable) param.type[1..] else param.type;
        const k: ScalarParams.Kind = if (std.mem.eql(u8, bare, "int"))
            .int
        else if (std.mem.eql(u8, bare, "float"))
            .float
        else if (std.mem.eql(u8, bare, "bool"))
            .bool
        else if (std.mem.eql(u8, bare, "string"))
            .string
        else
            continue;
        const bit = @as(u32, 1) << @intCast(i);
        out.positions |= bit;
        if (nullable) out.nullable |= bit;
        out.kinds |= @as(u64, @backingInt(k)) << @intCast(i * 2);
    }
    return out;
}

// the parameters php's argument parsing requires to be arrays, for natives
// (methods check their own)
pub fn arrayParams(name: []const u8) u32 {
    if (std.mem.indexOf(u8, name, "::") != null) return 0;
    // these take their callbacks off the end first and check them themselves
    if (variadic_callbacks.has(name)) return 0;
    const signature = native_params.get(name) orelse return 0;
    var positions: u32 = 0;
    for (signature.params, 0..) |param, i| {
        if (i >= 31) break;
        if (!std.mem.eql(u8, param.type, "array")) continue;
        if (param.variadic) {
            positions |= variadic_array_bit | (~@as(u32, 0) << @intCast(i) & ~variadic_array_bit);
        } else positions |= @as(u32, 1) << @intCast(i);
    }
    return positions;
}

// natives whose signature is (array $array, ...$rest) but whose argument
// parsing ("+f", "+ff") takes one or two callbacks after the arrays, so php
// counts them as required
const variadic_callbacks = std.StaticStringMap(u16).initComptime(.{
    .{ "array_udiff", 2 },
    .{ "array_udiff_assoc", 2 },
    .{ "array_udiff_uassoc", 3 },
    .{ "array_uintersect", 2 },
    .{ "array_uintersect_assoc", 2 },
    .{ "array_uintersect_uassoc", 3 },
    .{ "array_diff_ukey", 2 },
    .{ "array_diff_uassoc", 2 },
    .{ "array_intersect_ukey", 2 },
    .{ "array_intersect_uassoc", 2 },
});

// how many arguments php lets a call pass; a native without a signature
// accepts any number
pub const Arity = struct {
    min: u16 = 0,
    max: u16 = unbounded,

    pub const unbounded = std.math.maxInt(u16);

    pub fn of(name: []const u8) Arity {
        if (variadic_callbacks.get(name)) |min| return .{ .min = min, .max = unbounded };
        // tries several argument lists and words its own TypeError
        if (std.mem.eql(u8, name, "DatePeriod::__construct")) return .{};
        // count their own arguments ("Too many arguments")
        if (std.mem.eql(u8, name, "IntlGregorianCalendar::__construct") or std.mem.eql(u8, name, "intlgregcal_create_instance")) return .{};
        // deprecates more than two arguments before it counts them
        if (std.mem.eql(u8, name, "IntlCalendar::set")) return .{};
        // parses no parameters at all: it throws whatever it is given
        if (std.mem.eql(u8, name, "FiberError::__construct") or std.mem.eql(u8, name, "ReflectionAttribute::__construct")) return .{};
        // refuses an abstract method before it parses its arguments
        if (std.mem.eql(u8, name, "ReflectionMethod::invoke") or std.mem.eql(u8, name, "ReflectionMethod::invokeArgs")) return .{};
        const signature = native_params.get(name) orelse return .{};
        var arity: Arity = .{ .max = 0 };
        for (signature.params) |param| {
            if (param.variadic) return .{ .min = arity.min, .max = unbounded };
            arity.max += 1;
            if (param.default == .required) arity.min = arity.max;
        }
        return arity;
    }

    pub fn admits(self: Arity, given: usize) bool {
        return given >= self.min and (self.max == unbounded or given <= self.max);
    }

    // php's ArgumentCountError message for a call that passed `given`
    pub fn describe(self: Arity, buf: []u8, name: []const u8, given: usize) []const u8 {
        const exact = self.min == self.max;
        const bound: u16 = if (given < self.min) self.min else self.max;
        const kind = if (exact) "exactly" else if (given < self.min) "at least" else "at most";
        const noun = if (bound == 1) "argument" else "arguments";
        return std.fmt.bufPrint(buf, "{s}() expects {s} {d} {s}, {d} given", .{ name, kind, bound, noun, given }) catch "wrong argument count";
    }
};

test "arity follows the signature" {
    const strlen = Arity.of("strlen");
    try std.testing.expect(strlen.admits(1));
    try std.testing.expect(!strlen.admits(0));
    try std.testing.expect(!strlen.admits(2));
    var buf: [128]u8 = undefined;
    try std.testing.expectEqualStrings("strlen() expects exactly 1 argument, 0 given", strlen.describe(&buf, "strlen", 0));
    const sprintf = Arity.of("sprintf");
    try std.testing.expect(sprintf.admits(9));
    try std.testing.expectEqualStrings("sprintf() expects at least 1 argument, 0 given", sprintf.describe(&buf, "sprintf", 0));
    const explode = Arity.of("explode");
    try std.testing.expectEqualStrings("explode() expects at most 3 arguments, 4 given", explode.describe(&buf, "explode", 4));
    try std.testing.expect(Arity.of("zphp_unknown_native").admits(40));
}
