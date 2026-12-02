// php's ext/bcmath/bcmath.c over the libbcmath port in libbcmath.zig: the
// bc* functions, bcscale() and the bcmath.scale ini, and BcMath\Number
const std = @import("std");
const bc = @import("libbcmath.zig");
const Value = @import("../runtime/value.zig").Value;
const PhpObject = @import("../runtime/value.zig").PhpObject;
const vm_mod = @import("../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeResult = vm_mod.NativeResult;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const php_types = @import("../pipeline/php_types.zig");
const sic = @import("spl_iterator_classes.zig");
const memory = @import("../runtime/memory.zig");
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Num = bc.Num;

const INT_MAX: i64 = std.math.maxInt(i32);
// BC_MATH_NUMBER_EXPAND_SCALE
const EXPAND_SCALE: usize = 10;

fn fail(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, args: anytype) RuntimeError {
    try sic.raise(ctx, class, fmt, args);
    return error.RuntimeError;
}

// php's emalloc never fails: past the hard memory limit the process ends
// with php's message, as in bcmul('0', '0', 2147483647)
fn enterInfallible(ctx: *NativeContext) void {
    if (ctx.vm.memory) |m| m.infallible += 1;
}

fn leaveInfallible(ctx: *NativeContext) void {
    if (ctx.vm.memory) |m| m.infallible -= 1;
}

// ---------------------------------------------------------------- bcmath.scale

// BCG(bc_precision): the ini value, which OnUpdateScale only lets hold a
// quantity from 0 to INT_MAX
pub fn currentScale(vm: *VM) usize {
    const text = vm.ini_settings.get("bcmath.scale") orelse return 0;
    const q = memory.parseQuantity(text).value;
    if (q < 0 or q > INT_MAX) return 0;
    return @intCast(q);
}

// OnUpdateScale for ini_set(): false when the value is refused
pub fn iniUpdateScale(vm: *VM, allocator: Allocator, text: []const u8) RuntimeError!bool {
    const report = try memory.reportQuantity(allocator, text, true);
    if (report.message) |msg| {
        defer allocator.free(msg);
        try vm.emitWarning(msg);
    }
    const value: i64 = @bitCast(report.value);
    return value >= 0 and value <= INT_MAX;
}

// ---------------------------------------------------------------- arguments

fn bcmathCheckScale(ctx: *NativeContext, scale: i64, comptime label: []const u8, comptime arg: []const u8) RuntimeError!usize {
    if (scale < 0 or scale > INT_MAX) return fail(ctx, "ValueError", label ++ "(): Argument " ++ arg ++ " must be between 0 and 2147483647", .{});
    return @intCast(scale);
}

// the optional ?int scale of a function, coerced by the vm
fn functionScale(ctx: *NativeContext, args: []const Value, idx: usize, comptime label: []const u8, comptime arg: []const u8) RuntimeError!usize {
    if (args.len <= idx or args[idx] == .null) return currentScale(ctx.vm);
    return bcmathCheckScale(ctx, args[idx].int, label, arg);
}

fn stringArg(args: []const Value, idx: usize) []const u8 {
    return if (idx < args.len and args[idx] == .string) args[idx].string.bytes() else "";
}

// php_str2num, with the argument's "is not well-formed" ValueError
fn parseArg(ctx: *NativeContext, text: []const u8, comptime label: []const u8, comptime arg: []const u8) RuntimeError!*Num {
    return (try bc.str2num(ctx.allocator, text, 0, null, true)) orelse
        fail(ctx, "ValueError", label ++ "(): Argument " ++ arg ++ " is not well-formed", .{});
}

fn stringResult(ctx: *NativeContext, num: *const Num, scale: usize) RuntimeError!NativeResult {
    const text = try bc.num2str(ctx.allocator, num, scale);
    errdefer ctx.allocator.free(text);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, text));
}

// the calling code's strict_types, as ZEND_ARG_USES_STRICT_TYPES reads it
// for a method
fn callerStrict(vm: *VM) bool {
    if (vm.frame_count == 0) return vm.script_strict_types;
    const idx = if (vm.inNativeMethodFrame()) vm.frame_count -| 2 else vm.frame_count - 1;
    if (vm.frames[idx].func) |f| return f.strict_types;
    return vm.script_strict_types;
}

fn nullDeprecated(ctx: *NativeContext, comptime label: []const u8, n: usize, pname: []const u8, comptime type_str: []const u8) RuntimeError!void {
    const msg = try std.fmt.allocPrint(ctx.allocator, label ++ "(): Passing null to parameter #{d} (${s}) of type " ++ type_str ++ " is deprecated", .{ n, pname });
    defer ctx.allocator.free(msg);
    try ctx.vm.raiseError(VM.E_DEPRECATED, msg);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
}

// Z_PARAM_LONG_OR_NULL in a method
fn longOrNullArg(ctx: *NativeContext, args: []const Value, idx: usize, comptime label: []const u8, comptime pname: []const u8) RuntimeError!?i64 {
    if (idx >= args.len) return null;
    const v = args[idx];
    switch (v) {
        .null => return null,
        .int => |i| return i,
        else => {},
    }
    if (!callerStrict(ctx.vm)) switch (v) {
        .float, .bool, .string => {
            const coerced = try ctx.vm.weakScalarHint(php_types.LONG, v);
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            if (coerced) |c| return c.int;
        },
        else => {},
    };
    return fail(ctx, "TypeError", label ++ "(): Argument #{d} ($" ++ pname ++ ") must be of type ?int, {s} given", .{ idx + 1, v.valueName() });
}

// Z_PARAM_LONG in a method
fn longArg(ctx: *NativeContext, args: []const Value, idx: usize, default: i64, comptime label: []const u8, comptime pname: []const u8) RuntimeError!i64 {
    if (idx >= args.len) return default;
    const v = args[idx];
    if (v == .int) return v.int;
    if (v == .null) {
        if (!callerStrict(ctx.vm)) {
            try nullDeprecated(ctx, label, idx + 1, pname, "int");
            return 0;
        }
    } else if (!callerStrict(ctx.vm)) switch (v) {
        .float, .bool, .string => {
            const coerced = try ctx.vm.weakScalarHint(php_types.LONG, v);
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            if (coerced) |c| return c.int;
        },
        else => {},
    };
    return fail(ctx, "TypeError", label ++ "(): Argument #{d} ($" ++ pname ++ ") must be of type int, {s} given", .{ idx + 1, v.valueName() });
}

// Z_PARAM_ENUM(mode, rounding_mode_ce)
fn roundingModeArg(ctx: *NativeContext, args: []const Value, idx: usize, comptime label: []const u8) RuntimeError!bc.RoundingMode {
    if (idx >= args.len) return .half_away_from_zero;
    const v = args[idx];
    if (v == .object and std.mem.eql(u8, v.object.class_name, "RoundingMode")) {
        const name = v.object.get("name");
        if (name == .string) {
            const table = .{
                .{ "HalfAwayFromZero", bc.RoundingMode.half_away_from_zero }, .{ "HalfTowardsZero", bc.RoundingMode.half_towards_zero },
                .{ "HalfEven", bc.RoundingMode.half_even },                   .{ "HalfOdd", bc.RoundingMode.half_odd },
                .{ "TowardsZero", bc.RoundingMode.towards_zero },             .{ "AwayFromZero", bc.RoundingMode.away_from_zero },
                .{ "NegativeInfinity", bc.RoundingMode.negative_infinity },   .{ "PositiveInfinity", bc.RoundingMode.positive_infinity },
            };
            inline for (table) |entry| if (std.mem.eql(u8, name.string.bytes(), entry[0])) return entry[1];
        }
    }
    return fail(ctx, "TypeError", label ++ "(): Argument #{d} ($mode) must be of type RoundingMode, {s} given", .{ idx + 1, v.valueName() });
}

// ---------------------------------------------------------------- functions

const BinaryFn = enum { add, sub, mul };

fn binaryFunction(ctx: *NativeContext, args: []const Value, comptime label: []const u8, comptime op: BinaryFn) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 2, label, "#3 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const first = try parseArg(ctx, stringArg(args, 0), label, "#1 ($num1)");
    defer bc.freeNum(a, first);
    const second = try parseArg(ctx, stringArg(args, 1), label, "#2 ($num2)");
    defer bc.freeNum(a, second);
    const result = switch (op) {
        .add => try bc.add(a, first, second, scale),
        .sub => try bc.sub(a, first, second, scale),
        .mul => try bc.multiply(a, first, second, scale),
    };
    defer bc.freeNum(a, result);
    return stringResult(ctx, result, scale);
}

fn bcAdd(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return binaryFunction(ctx, args, "bcadd", .add);
}

fn bcSub(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return binaryFunction(ctx, args, "bcsub", .sub);
}

fn bcMul(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return binaryFunction(ctx, args, "bcmul", .mul);
}

fn bcDiv(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 2, "bcdiv", "#3 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const first = try parseArg(ctx, stringArg(args, 0), "bcdiv", "#1 ($num1)");
    defer bc.freeNum(a, first);
    const second = try parseArg(ctx, stringArg(args, 1), "bcdiv", "#2 ($num2)");
    defer bc.freeNum(a, second);
    const result = (try bc.divide(a, first, second, scale)) orelse return fail(ctx, "DivisionByZeroError", "Division by zero", .{});
    defer bc.freeNum(a, result);
    return stringResult(ctx, result, scale);
}

fn bcMod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 2, "bcmod", "#3 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const first = try parseArg(ctx, stringArg(args, 0), "bcmod", "#1 ($num1)");
    defer bc.freeNum(a, first);
    const second = try parseArg(ctx, stringArg(args, 1), "bcmod", "#2 ($num2)");
    defer bc.freeNum(a, second);
    const result = (try bc.modulo(a, first, second, scale)) orelse return fail(ctx, "DivisionByZeroError", "Modulo by zero", .{});
    defer bc.freeNum(a, result);
    return stringResult(ctx, result, scale);
}

fn bcDivmod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 2, "bcdivmod", "#3 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const first = try parseArg(ctx, stringArg(args, 0), "bcdivmod", "#1 ($num1)");
    defer bc.freeNum(a, first);
    const second = try parseArg(ctx, stringArg(args, 1), "bcdivmod", "#2 ($num2)");
    defer bc.freeNum(a, second);
    const r = (try bc.divmod(a, first, second, true, scale)) orelse return fail(ctx, "DivisionByZeroError", "Division by zero", .{});
    defer bc.freeNum(a, r.quot.?);
    defer bc.freeNum(a, r.rem);

    const quot_text = try bc.num2str(a, r.quot.?, 0);
    const quot = Value.String.adopt(a, quot_text) catch |err| {
        a.free(quot_text);
        return err;
    };
    defer quot.release();
    const rem_text = try bc.num2str(a, r.rem, scale);
    const rem = Value.String.adopt(a, rem_text) catch |err| {
        a.free(rem_text);
        return err;
    };
    defer rem.release();
    const arr = try ctx.createArray();
    try arr.append(a, .{ .string = quot });
    try arr.append(a, .{ .string = rem });
    return NativeResult.borrowed(.{ .array = arr });
}

fn bcPowmod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 3, "bcpowmod", "#4 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const base = try parseArg(ctx, stringArg(args, 0), "bcpowmod", "#1 ($num)");
    defer bc.freeNum(a, base);
    const expo = try parseArg(ctx, stringArg(args, 1), "bcpowmod", "#2 ($exponent)");
    defer bc.freeNum(a, expo);
    const modulus = try parseArg(ctx, stringArg(args, 2), "bcpowmod", "#3 ($modulus)");
    defer bc.freeNum(a, modulus);
    switch (try bc.raisemod(a, base, expo, modulus, scale)) {
        .ok => |result| {
            defer bc.freeNum(a, result);
            return stringResult(ctx, result, scale);
        },
        .failed => |status| return switch (status) {
            .base_has_fractional => fail(ctx, "ValueError", "bcpowmod(): Argument #1 ($num) cannot have a fractional part", .{}),
            .expo_has_fractional => fail(ctx, "ValueError", "bcpowmod(): Argument #2 ($exponent) cannot have a fractional part", .{}),
            .expo_is_negative => fail(ctx, "ValueError", "bcpowmod(): Argument #2 ($exponent) must be greater than or equal to 0", .{}),
            .mod_has_fractional => fail(ctx, "ValueError", "bcpowmod(): Argument #3 ($modulus) cannot have a fractional part", .{}),
            .mod_is_zero => fail(ctx, "DivisionByZeroError", "Modulo by zero", .{}),
            .ok => unreachable,
        },
    }
}

// bc_pow_err: arg 0 is an operator
fn powError(ctx: *NativeContext, status: bc.RaiseStatus, comptime prefix: ?[]const u8) RuntimeError {
    return switch (status) {
        .divide_by_zero => fail(ctx, "DivisionByZeroError", "Negative power of zero", .{}),
        else => if (prefix) |p|
            fail(ctx, "ValueError", p ++ "exponent is too large, the number of digits overflowed", .{})
        else
            fail(ctx, "ValueError", "exponent is too large, the number of digits overflowed", .{}),
    };
}

fn bcPow(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 2, "bcpow", "#3 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const first = try parseArg(ctx, stringArg(args, 0), "bcpow", "#1 ($num)");
    defer bc.freeNum(a, first);
    const exponent_num = try parseArg(ctx, stringArg(args, 1), "bcpow", "#2 ($exponent)");
    defer bc.freeNum(a, exponent_num);
    if (exponent_num.n_scale != 0) return fail(ctx, "ValueError", "bcpow(): Argument #2 ($exponent) cannot have a fractional part", .{});
    const exponent = bc.num2long(exponent_num);
    if (exponent == 0 and (exponent_num.n_len > 1 or exponent_num.digits()[0] != 0)) return fail(ctx, "ValueError", "bcpow(): Argument #2 ($exponent) is too large", .{});
    switch (try bc.raise(a, first, exponent, scale)) {
        .ok => |result| {
            defer bc.freeNum(a, result);
            return stringResult(ctx, result, scale);
        },
        .failed => |status| return powError(ctx, status, "bcpow(): Argument #2 ($exponent) "),
    }
}

fn bcSqrt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 1, "bcsqrt", "#2 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const num = try parseArg(ctx, stringArg(args, 0), "bcsqrt", "#1 ($num)");
    defer bc.freeNum(a, num);
    const result = (try bc.sqrt(a, num, scale)) orelse return fail(ctx, "ValueError", "bcsqrt(): Argument #1 ($num) must be greater than or equal to 0", .{});
    defer bc.freeNum(a, result);
    return stringResult(ctx, result, scale);
}

fn bcComp(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const scale = try functionScale(ctx, args, 2, "bccomp", "#3 ($scale)");
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    // the operands are read only as far as the scale
    const first = (try bc.str2num(a, stringArg(args, 0), scale, null, false)) orelse return fail(ctx, "ValueError", "bccomp(): Argument #1 ($num1) is not well-formed", .{});
    defer bc.freeNum(a, first);
    const second = (try bc.str2num(a, stringArg(args, 1), scale, null, false)) orelse return fail(ctx, "ValueError", "bccomp(): Argument #2 ($num2) is not well-formed", .{});
    defer bc.freeNum(a, second);
    return NativeResult.scalar(.{ .int = bc.compare(first, second, scale) });
}

fn floorOrCeil(ctx: *NativeContext, args: []const Value, comptime label: []const u8, is_floor: bool) RuntimeError!NativeResult {
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const num = try parseArg(ctx, stringArg(args, 0), label, "#1 ($num)");
    defer bc.freeNum(a, num);
    const result = try bc.floorOrCeil(a, num, is_floor);
    defer bc.freeNum(a, result);
    return stringResult(ctx, result, 0);
}

fn bcFloor(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return floorOrCeil(ctx, args, "bcfloor", true);
}

fn bcCeil(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return floorOrCeil(ctx, args, "bcceil", false);
}

fn bcRound(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const precision: i64 = if (args.len > 1) args[1].int else 0;
    const mode = try roundingModeArg(ctx, args, 2, "bcround");
    if (precision > INT_MAX) return fail(ctx, "ValueError", "bcround(): Argument #2 ($precision) must be between -9223372036854775808 and 2147483647", .{});
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const num = try parseArg(ctx, stringArg(args, 0), "bcround", "#1 ($num)");
    defer bc.freeNum(a, num);
    const r = try bc.round(a, num, precision, mode);
    defer bc.freeNum(a, r.num);
    return stringResult(ctx, r.num, r.scale);
}

fn bcScale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const old_scale = currentScale(ctx.vm);
    if (args.len > 0 and args[0] != .null) {
        const new_scale = try bcmathCheckScale(ctx, args[0].int, "bcscale", "#1 ($scale)");
        var buf: [24]u8 = undefined;
        _ = try ctx.vm.setIni("bcmath.scale", std.fmt.bufPrint(&buf, "{d}", .{new_scale}) catch unreachable);
    }
    return NativeResult.scalar(.{ .int = @intCast(old_scale) });
}

pub const entries = .{
    .{ "bcadd", bcAdd },
    .{ "bcsub", bcSub },
    .{ "bcmul", bcMul },
    .{ "bcdiv", bcDiv },
    .{ "bcmod", bcMod },
    .{ "bcdivmod", bcDivmod },
    .{ "bcpow", bcPow },
    .{ "bcpowmod", bcPowmod },
    .{ "bcsqrt", bcSqrt },
    .{ "bccomp", bcComp },
    .{ "bcscale", bcScale },
    .{ "bcceil", bcCeil },
    .{ "bcfloor", bcFloor },
    .{ "bcround", bcRound },
};

// ---------------------------------------------------------------- BcMath\Number
//
// the value lives in the readonly `value` and `scale` properties, which is
// what php's virtual properties show; every operation reads the number back
// from `value` (bc_str2num gives back the same bc_num php keeps: its digits
// without trailing fractional zeros, `scale` the digits written). a
// constructed object carries the bcmath_number handle kind, so (bool) and
// comparisons reach the class, and a second constructor call is refused

const number_class = "BcMath\\Number";

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{ .name = number_class, .is_final = true, .is_readonly = true, .native_binop = numberBinop, .native_cast = numberCast, .native_cleanup = numberCleanup, .native_clone = numberClone };
    try def.properties.append(a, .{ .name = "value", .default = .{ .string = Value.String.borrowed("0") }, .has_default = true, .is_readonly = true, .type_str = "string" });
    try def.properties.append(a, .{ .name = "scale", .default = .{ .int = 0 }, .has_default = true, .is_readonly = true, .type_str = "int" });
    const methods = .{
        .{ "__construct", 1 }, .{ "add", 2 },     .{ "sub", 2 },        .{ "mul", 2 },         .{ "div", 2 },           .{ "mod", 2 },
        .{ "divmod", 2 },      .{ "powmod", 3 },  .{ "pow", 2 },        .{ "sqrt", 1 },        .{ "floor", 0 },         .{ "ceil", 0 },
        .{ "round", 2 },       .{ "compare", 2 }, .{ "__toString", 0 }, .{ "__serialize", 0 }, .{ "__unserialize", 1 },
    };
    inline for (methods) |m| try def.methods.put(a, m[0], .{ .name = m[0], .arity = m[1] });
    try vm.classes.put(a, number_class, def);
    const natives = .{
        .{ "__construct", numberConstruct },     .{ "add", numberAdd },         .{ "sub", numberSub },             .{ "mul", numberMul },
        .{ "div", numberDiv },                   .{ "mod", numberMod },         .{ "divmod", numberDivmod },       .{ "powmod", numberPowmod },
        .{ "pow", numberPow },                   .{ "sqrt", numberSqrt },       .{ "floor", numberFloor },         .{ "ceil", numberCeil },
        .{ "round", numberRound },               .{ "compare", numberCompare }, .{ "__toString", numberToString }, .{ "__serialize", numberSerialize },
        .{ "__unserialize", numberUnserialize },
    };
    inline for (natives) |n| try vm.native_fns.put(a, number_class ++ "::" ++ n[0], n[1]);
}

fn numberCleanup(obj: *PhpObject) bool {
    obj.native = .{};
    return true;
}

fn numberClone(_: *VM, src: *PhpObject, copy: *PhpObject) bool {
    copy.native = .{ .kind = src.native.kind };
    return true;
}

fn isNumber(v: Value) bool {
    return v == .object and std.mem.eql(u8, v.object.class_name, number_class);
}

fn valueText(obj: *PhpObject) []const u8 {
    const v = obj.get("value");
    return if (v == .string) v.string.bytes() else "0";
}

// bcmath_number_cast_object: only (bool) is the number's own
fn numberCast(obj: *PhpObject, target: @import("../runtime/value.zig").NumericCast) ?Value {
    if (target != .bool) return null;
    for (valueText(obj)) |c| if (c >= '1' and c <= '9') return .{ .bool = true };
    return .{ .bool = false };
}

// a number with its full scale (intern->num and intern->scale)
const Operand = struct { num: *Num, scale: usize };

fn objectOperand(a: Allocator, obj: *PhpObject) RuntimeError!Operand {
    var full: usize = 0;
    const num = (try bc.str2num(a, valueText(obj), 0, &full, true)) orelse try bc.zero(a);
    return .{ .num = num, .scale = full };
}

// the object a method runs on; its number is the caller's to free
fn thisOperand(ctx: *NativeContext) RuntimeError!Operand {
    const this = sic.thisObj(ctx) orelse return fail(ctx, "Error", "Non-static method cannot be called statically", .{});
    return objectOperand(ctx.allocator, this);
}

fn newNumberObject(ctx: *NativeContext, num: *const Num, scale: usize) RuntimeError!*PhpObject {
    const a = ctx.allocator;
    const text = try bc.num2str(a, num, scale);
    const owned = Value.String.adopt(a, text) catch |err| {
        a.free(text);
        return err;
    };
    defer owned.release();
    const obj = try ctx.createObject(number_class);
    try obj.set(a, "value", .{ .string = owned });
    try obj.set(a, "scale", .{ .int = @intCast(scale) });
    obj.native = .{ .kind = .bcmath_number };
    return obj;
}

fn objectResult(ctx: *NativeContext, num: *const Num, scale: usize) RuntimeError!NativeResult {
    return NativeResult.borrowed(.{ .object = try newNumberObject(ctx, num, scale) });
}

// BCMATH_PARAM_NUMBER_OR_STR_OR_LONG (and Z_PARAM_STR_OR_LONG with
// `number` false): a Number, a string, or an int, weak mode coercing a
// float, a bool or a Stringable object
const NumArg = union(enum) {
    obj: *PhpObject,
    str: Value.String,
    long: i64,

    fn release(self: NumArg) void {
        if (self == .str) self.str.release();
    }
};

fn numArg(ctx: *NativeContext, args: []const Value, idx: usize, comptime label: []const u8, comptime pname: []const u8, comptime number: bool) RuntimeError!NumArg {
    const type_str = if (number) number_class ++ "|string|int" else "string|int";
    const v = args[idx];
    switch (v) {
        .object => |o| if (number and isNumber(v)) return .{ .obj = o },
        .string => |s| {
            s.retain();
            return .{ .str = s };
        },
        .int => |i| return .{ .long = i },
        else => {},
    }
    if (!callerStrict(ctx.vm)) {
        if (v == .null) {
            try nullDeprecated(ctx, label, idx + 1, pname, type_str);
            return .{ .long = 0 };
        }
        switch (v) {
            .float, .bool, .object => {
                const coerced = try ctx.vm.weakScalarHint(php_types.LONG | php_types.STRING, v);
                if (ctx.vm.pending_exception != null) return error.RuntimeError;
                if (coerced) |c| switch (c) {
                    .int => |i| return .{ .long = i },
                    .string => |s| return .{ .str = try Value.String.create(ctx.allocator, s.bytes()) },
                    else => {},
                };
            },
            else => {},
        }
    }
    if (number) return fail(ctx, "TypeError", label ++ "(): Argument #{d} ($" ++ pname ++ ") must be of type int, string, or " ++ number_class ++ ", {s} given", .{ idx + 1, v.valueName() });
    return fail(ctx, "TypeError", label ++ "(): Argument #{d} ($" ++ pname ++ ") must be of type string|int, {s} given", .{ idx + 1, v.valueName() });
}

// bc_num_from_obj_or_str_or_long_with_err
fn numArgOperand(ctx: *NativeContext, arg: NumArg, comptime label: []const u8, comptime argtext: []const u8) RuntimeError!Operand {
    const a = ctx.allocator;
    const operand: Operand = switch (arg) {
        .obj => |o| try objectOperand(a, o),
        .str => |s| blk: {
            var full: usize = 0;
            const num = (try bc.str2num(a, s.bytes(), 0, &full, true)) orelse
                return fail(ctx, "ValueError", label ++ "(): Argument " ++ argtext ++ " is not well-formed", .{});
            break :blk .{ .num = num, .scale = full };
        },
        .long => |l| .{ .num = try bc.long2num(a, l), .scale = 0 },
    };
    if (operand.scale > INT_MAX) {
        bc.freeNum(a, operand.num);
        return fail(ctx, "ValueError", label ++ "(): Argument " ++ argtext ++ " must be between 0 and 2147483647", .{});
    }
    return operand;
}

const Op = enum { add, sub, mul, div, mod, pow };

const Calculated = struct { num: *Num, scale: usize };

// the *_internal helpers of bcmath.c. `method` names the method for the
// pow argument errors; null for an operator
fn calculate(ctx: *NativeContext, op: Op, n1: *Num, n2: *Num, n1_full_scale: usize, n2_full_scale: usize, explicit: ?usize, comptime method: ?[]const u8) RuntimeError!Calculated {
    const a = ctx.allocator;
    const auto_scale = explicit == null;
    var scale: usize = explicit orelse 0;
    switch (op) {
        .add, .sub => {
            if (auto_scale) scale = @max(n1_full_scale, n2_full_scale);
            const ret = if (op == .add) try bc.add(a, n1, n2, scale) else try bc.sub(a, n1, n2, scale);
            ret.n_scale = @min(scale, ret.n_scale);
            if (bc.isZero(ret)) ret.sign = .plus;
            bc.rmTrailingZeros(ret);
            return .{ .num = ret, .scale = scale };
        },
        .mul => {
            if (auto_scale) {
                scale = n1_full_scale +% n2_full_scale;
                if (scale > INT_MAX) return fail(ctx, "ValueError", "scale of the result is too large", .{});
            }
            const ret = try bc.multiply(a, n1, n2, scale);
            ret.n_scale = @min(scale, ret.n_scale);
            if (bc.isZero(ret)) ret.sign = .plus;
            bc.rmTrailingZeros(ret);
            return .{ .num = ret, .scale = scale };
        },
        .div => {
            if (auto_scale) {
                scale = n1_full_scale +% EXPAND_SCALE;
                if (scale > INT_MAX) return fail(ctx, "ValueError", "scale of the result is too large", .{});
            }
            const ret = (try bc.divide(a, n1, n2, scale)) orelse return fail(ctx, "DivisionByZeroError", "Division by zero", .{});
            bc.rmTrailingZeros(ret);
            if (auto_scale) {
                const diff = scale - ret.n_scale;
                scale -= @min(diff, EXPAND_SCALE);
            }
            return .{ .num = ret, .scale = scale };
        },
        .mod => {
            if (auto_scale) scale = @max(n1_full_scale, n2_full_scale);
            const ret = (try bc.modulo(a, n1, n2, scale)) orelse return fail(ctx, "DivisionByZeroError", "Modulo by zero", .{});
            bc.rmTrailingZeros(ret);
            return .{ .num = ret, .scale = scale };
        },
        .pow => {
            const prefix = if (method) |m| m ++ "(): Argument #1 ($exponent) " else "";
            if (n2.n_scale != 0) return fail(ctx, "ValueError", prefix ++ "exponent cannot have a fractional part", .{});
            const exponent = bc.num2long(n2);
            var scale_expand = false;
            if (auto_scale) {
                if (exponent > 0) {
                    scale = n1_full_scale *% @as(usize, @intCast(exponent));
                    if (scale > INT_MAX or scale < n1_full_scale) return fail(ctx, "ValueError", "scale of the result is too large", .{});
                } else if (exponent < 0) {
                    scale = n1_full_scale +% EXPAND_SCALE;
                    if (scale > INT_MAX) return fail(ctx, "ValueError", "scale of the result is too large", .{});
                    scale_expand = true;
                } else scale = 0;
            }
            // bc_num2long gives 0 for an exponent too large for a long
            if (exponent == 0 and (n2.n_len > 1 or n2.digits()[0] != 0)) return fail(ctx, "ValueError", prefix ++ "exponent is too large", .{});
            const ret = switch (try bc.raise(a, n1, exponent, scale)) {
                .ok => |r| r,
                .failed => |status| return powError(ctx, status, if (method) |m| m ++ "(): Argument #1 ($exponent) " else null),
            };
            bc.rmTrailingZeros(ret);
            if (scale_expand) {
                const diff = scale - ret.n_scale;
                scale -= @min(diff, EXPAND_SCALE);
            }
            return .{ .num = ret, .scale = scale };
        },
    }
}

fn numberConstruct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (!try sic.argCount(ctx, number_class ++ "::__construct", args.len, 1, 1)) return error.RuntimeError;
    const arg = try numArg(ctx, args, 0, number_class ++ "::__construct", "num", false);
    defer arg.release();
    const this = sic.thisObj(ctx) orelse return NativeResult.scalar(.null);
    if (this.native.kind == .bcmath_number) return fail(ctx, "Error", "Cannot modify readonly property " ++ number_class ++ "::$value", .{});
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const operand = try numArgOperand(ctx, arg, number_class ++ "::__construct", "#1 ($num)");
    defer bc.freeNum(ctx.allocator, operand.num);
    try setNumber(ctx, this, operand.num, operand.scale);
    return NativeResult.scalar(.null);
}

fn setNumber(ctx: *NativeContext, obj: *PhpObject, num: *const Num, scale: usize) RuntimeError!void {
    const a = ctx.allocator;
    const text = try bc.num2str(a, num, scale);
    const owned = Value.String.adopt(a, text) catch |err| {
        a.free(text);
        return err;
    };
    defer owned.release();
    try obj.set(a, "value", .{ .string = owned });
    try obj.set(a, "scale", .{ .int = @intCast(scale) });
    obj.native = .{ .kind = .bcmath_number };
}

fn calcMethod(ctx: *NativeContext, args: []const Value, comptime name: []const u8, comptime op: Op) RuntimeError!NativeResult {
    const label = number_class ++ "::" ++ name;
    if (!try sic.argCount(ctx, label, args.len, 1, 2)) return error.RuntimeError;
    const pname = if (op == .pow) "exponent" else "num";
    const arg = try numArg(ctx, args, 0, label, pname, true);
    defer arg.release();
    const scale_arg = try longOrNullArg(ctx, args, 1, label, "scale");

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const operand = try numArgOperand(ctx, arg, label, "#1 ($" ++ pname ++ ")");
    defer bc.freeNum(a, operand.num);
    _ = try bcmathCheckScale(ctx, scale_arg orelse 0, label, "#2 ($scale)");
    const explicit: ?usize = if (scale_arg) |s| @intCast(s) else null;
    const this = try thisOperand(ctx);
    defer bc.freeNum(a, this.num);
    const r = try calculate(ctx, op, this.num, operand.num, this.scale, operand.scale, explicit, if (op == .pow) label else null);
    defer bc.freeNum(a, r.num);
    return objectResult(ctx, r.num, r.scale);
}

fn numberAdd(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return calcMethod(ctx, args, "add", .add);
}

fn numberSub(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return calcMethod(ctx, args, "sub", .sub);
}

fn numberMul(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return calcMethod(ctx, args, "mul", .mul);
}

fn numberDiv(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return calcMethod(ctx, args, "div", .div);
}

fn numberMod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return calcMethod(ctx, args, "mod", .mod);
}

fn numberPow(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return calcMethod(ctx, args, "pow", .pow);
}

fn numberDivmod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = number_class ++ "::divmod";
    if (!try sic.argCount(ctx, label, args.len, 1, 2)) return error.RuntimeError;
    const arg = try numArg(ctx, args, 0, label, "num", true);
    defer arg.release();
    const scale_arg = try longOrNullArg(ctx, args, 1, label, "scale");

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const operand = try numArgOperand(ctx, arg, label, "#1 ($num)");
    defer bc.freeNum(a, operand.num);
    _ = try bcmathCheckScale(ctx, scale_arg orelse 0, label, "#2 ($scale)");
    const this = try thisOperand(ctx);
    defer bc.freeNum(a, this.num);
    const scale: usize = if (scale_arg) |s| @intCast(s) else @max(this.scale, operand.scale);

    const r = (try bc.divmod(a, this.num, operand.num, true, scale)) orelse return fail(ctx, "DivisionByZeroError", "Division by zero", .{});
    const quot = r.quot.?;
    defer bc.freeNum(a, quot);
    defer bc.freeNum(a, r.rem);
    bc.rmTrailingZeros(quot);
    bc.rmTrailingZeros(r.rem);

    const quot_obj = try newNumberObject(ctx, quot, 0);
    const rem_obj = try newNumberObject(ctx, r.rem, scale);
    const arr = try ctx.createArray();
    try arr.append(a, .{ .object = quot_obj });
    try arr.append(a, .{ .object = rem_obj });
    return NativeResult.borrowed(.{ .array = arr });
}

fn numberPowmod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = number_class ++ "::powmod";
    if (!try sic.argCount(ctx, label, args.len, 2, 3)) return error.RuntimeError;
    const exponent_arg = try numArg(ctx, args, 0, label, "exponent", true);
    defer exponent_arg.release();
    const modulus_arg = try numArg(ctx, args, 1, label, "modulus", true);
    defer modulus_arg.release();
    const scale_arg = try longOrNullArg(ctx, args, 2, label, "scale");

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const exponent = try numArgOperand(ctx, exponent_arg, label, "#1 ($exponent)");
    defer bc.freeNum(a, exponent.num);
    const modulus = try numArgOperand(ctx, modulus_arg, label, "#2 ($modulus)");
    defer bc.freeNum(a, modulus.num);
    const scale = try bcmathCheckScale(ctx, scale_arg orelse 0, label, "#3 ($scale)");

    const this = try thisOperand(ctx);
    defer bc.freeNum(a, this.num);
    const ret = switch (try bc.raisemod(a, this.num, exponent.num, modulus.num, scale)) {
        .ok => |r| r,
        .failed => |status| return switch (status) {
            .base_has_fractional => fail(ctx, "ValueError", "Base number cannot have a fractional part", .{}),
            .expo_has_fractional => fail(ctx, "ValueError", label ++ "(): Argument #1 ($exponent) cannot have a fractional part", .{}),
            .expo_is_negative => fail(ctx, "ValueError", label ++ "(): Argument #1 ($exponent) must be greater than or equal to 0", .{}),
            .mod_has_fractional => fail(ctx, "ValueError", label ++ "(): Argument #2 ($modulus) cannot have a fractional part", .{}),
            .mod_is_zero => fail(ctx, "DivisionByZeroError", "Modulo by zero", .{}),
            .ok => unreachable,
        },
    };
    defer bc.freeNum(a, ret);
    bc.rmTrailingZeros(ret);
    return objectResult(ctx, ret, scale);
}

fn numberSqrt(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = number_class ++ "::sqrt";
    if (!try sic.argCount(ctx, label, args.len, 0, 1)) return error.RuntimeError;
    const scale_arg = try longOrNullArg(ctx, args, 0, label, "scale");
    _ = try bcmathCheckScale(ctx, scale_arg orelse 0, label, "#1 ($scale)");

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const this = try thisOperand(ctx);
    defer bc.freeNum(a, this.num);
    var scale: usize = undefined;
    if (scale_arg) |s| {
        scale = @intCast(s);
    } else {
        scale = this.scale +% EXPAND_SCALE;
        if (scale > INT_MAX) return fail(ctx, "ValueError", "scale of the result is too large", .{});
    }
    const ret = (try bc.sqrt(a, this.num, scale)) orelse return fail(ctx, "ValueError", "Base number must be greater than or equal to 0", .{});
    defer bc.freeNum(a, ret);
    ret.n_scale = @min(scale, ret.n_scale);
    bc.rmTrailingZeros(ret);
    if (scale_arg == null) {
        const diff = scale - ret.n_scale;
        scale -= @min(diff, EXPAND_SCALE);
    }
    return objectResult(ctx, ret, scale);
}

fn numberCompare(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = number_class ++ "::compare";
    if (!try sic.argCount(ctx, label, args.len, 1, 2)) return error.RuntimeError;
    const arg = try numArg(ctx, args, 0, label, "num", true);
    defer arg.release();
    const scale_arg = try longOrNullArg(ctx, args, 1, label, "scale");

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const operand = try numArgOperand(ctx, arg, label, "#1 ($num)");
    defer bc.freeNum(a, operand.num);
    _ = try bcmathCheckScale(ctx, scale_arg orelse 0, label, "#2 ($scale)");
    const this = try thisOperand(ctx);
    defer bc.freeNum(a, this.num);
    const scale: usize = if (scale_arg) |s| @intCast(s) else @max(this.num.n_scale, operand.num.n_scale);
    return NativeResult.scalar(.{ .int = bc.compare(this.num, operand.num, scale) });
}

fn floorOrCeilMethod(ctx: *NativeContext, args: []const Value, comptime name: []const u8, is_floor: bool) RuntimeError!NativeResult {
    if (!try sic.argCount(ctx, number_class ++ "::" ++ name, args.len, 0, 0)) return error.RuntimeError;
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const this = try thisOperand(ctx);
    defer bc.freeNum(a, this.num);
    const ret = try bc.floorOrCeil(a, this.num, is_floor);
    defer bc.freeNum(a, ret);
    return objectResult(ctx, ret, 0);
}

fn numberFloor(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return floorOrCeilMethod(ctx, args, "floor", true);
}

fn numberCeil(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return floorOrCeilMethod(ctx, args, "ceil", false);
}

fn numberRound(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = number_class ++ "::round";
    if (!try sic.argCount(ctx, label, args.len, 0, 2)) return error.RuntimeError;
    const precision = try longArg(ctx, args, 0, 0, label, "precision");
    const mode = try roundingModeArg(ctx, args, 1, label);
    if (precision > INT_MAX) return fail(ctx, "ValueError", label ++ "(): Argument #1 ($precision) must be between -9223372036854775808 and 2147483647", .{});

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const this = try thisOperand(ctx);
    defer bc.freeNum(a, this.num);
    const r = try bc.round(a, this.num, precision, mode);
    defer bc.freeNum(a, r.num);
    bc.rmTrailingZeros(r.num);
    return objectResult(ctx, r.num, r.scale);
}

fn numberToString(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (!try sic.argCount(ctx, number_class ++ "::__toString", args.len, 0, 0)) return error.RuntimeError;
    const this = sic.thisObj(ctx) orelse return NativeResult.literal("");
    return NativeResult.share(this.get("value"));
}

fn numberSerialize(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (!try sic.argCount(ctx, number_class ++ "::__serialize", args.len, 0, 0)) return error.RuntimeError;
    const this = sic.thisObj(ctx) orelse return NativeResult.scalar(.null);
    const arr = try ctx.createArray();
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("value") }, this.get("value"));
    return NativeResult.borrowed(.{ .array = arr });
}

fn numberUnserialize(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const label = number_class ++ "::__unserialize";
    if (!try sic.argCount(ctx, label, args.len, 1, 1)) return error.RuntimeError;
    if (args[0] != .array) return fail(ctx, "TypeError", label ++ "(): Argument #1 ($data) must be of type array, {s} given", .{args[0].valueName()});
    const this = sic.thisObj(ctx) orelse return NativeResult.scalar(.null);
    const v = args[0].array.get(.{ .string = Value.String.borrowed("value") });
    if (v != .string or v.string.len == 0) return invalidSerialization(ctx);
    if (this.native.kind == .bcmath_number) return fail(ctx, "Error", "Cannot modify readonly property " ++ number_class ++ "::$value", .{});

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    var full: usize = 0;
    const num = (try bc.str2num(ctx.allocator, v.string.bytes(), 0, &full, true)) orelse return invalidSerialization(ctx);
    defer bc.freeNum(ctx.allocator, num);
    if (full > INT_MAX) return invalidSerialization(ctx);
    try setNumber(ctx, this, num, full);
    return NativeResult.scalar(.null);
}

fn invalidSerialization(ctx: *NativeContext) RuntimeError {
    return fail(ctx, "Exception", "Invalid serialization data for " ++ number_class ++ " object", .{});
}

// bcmath_number_parse_num for an operator's operand: null where php's
// handler fails, which leaves the operator its TypeError
const OpArg = union(enum) { obj: *PhpObject, str: []const u8, long: i64 };

fn operatorArg(ctx: *NativeContext, v: Value) RuntimeError!?OpArg {
    switch (v) {
        .object => |o| return if (isNumber(v)) .{ .obj = o } else null,
        .int => |i| return .{ .long = i },
        .string => |s| return .{ .str = s.bytes() },
        // zend_parse_arg_long_slow
        .float, .bool => {
            const coerced = try ctx.vm.weakScalarHint(php_types.LONG, v);
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            return if (coerced) |c| .{ .long = c.int } else null;
        },
        else => return null,
    }
}

fn operatorOperand(a: Allocator, arg: OpArg) RuntimeError!?Operand {
    switch (arg) {
        .obj => |o| return try objectOperand(a, o),
        .str => |s| {
            var full: usize = 0;
            const num = (try bc.str2num(a, s, 0, &full, true)) orelse return null;
            return .{ .num = num, .scale = full };
        },
        .long => |l| return .{ .num = try bc.long2num(a, l), .scale = 0 },
    }
}

// do_operation and compare: arithmetic on a Number with a Number, an int or
// a numeric string, the result a new Number. php compiles -$n as $n * -1
fn numberBinop(ctx: *NativeContext, binop: vm_mod.NativeBinop, lhs: Value, rhs_in: Value) RuntimeError!?Value {
    const rhs: Value = if (binop == .negate) .{ .int = -1 } else rhs_in;
    const op: Op = switch (binop) {
        .add => .add,
        .sub => .sub,
        .mul, .negate => .mul,
        .div => .div,
        .mod => .mod,
        .pow => .pow,
        .compare => return numberCompareValues(ctx, lhs, rhs),
        else => return null,
    };
    const arg1 = (try operatorArg(ctx, lhs)) orelse return null;
    const arg2 = (try operatorArg(ctx, rhs)) orelse return null;

    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const n1 = (try operatorOperand(a, arg1)) orelse return fail(ctx, "ValueError", "Left string operand cannot be converted to " ++ number_class, .{});
    defer bc.freeNum(a, n1.num);
    const n2 = (try operatorOperand(a, arg2)) orelse return fail(ctx, "ValueError", "Right string operand cannot be converted to " ++ number_class, .{});
    defer bc.freeNum(a, n2.num);
    if (n1.scale > INT_MAX or n2.scale > INT_MAX) return fail(ctx, "ValueError", "scale must be between 0 and 2147483647", .{});

    const r = try calculate(ctx, op, n1.num, n2.num, n1.scale, n2.scale, null, null);
    defer bc.freeNum(a, r.num);
    return .{ .object = try newNumberObject(ctx, r.num, r.scale) };
}

// bcmath_number_compare, past what zend_compare settles first (null, bools,
// the object itself); 1 is ZEND_UNCOMPARABLE
fn numberCompareValues(ctx: *NativeContext, lhs: Value, rhs: Value) RuntimeError!?Value {
    for ([_]Value{ lhs, rhs }) |v| switch (v) {
        .null, .undef, .bool => return null,
        else => {},
    };
    if (lhs == .object and rhs == .object and lhs.object == rhs.object) return .{ .int = 0 };
    const arg1 = (try operatorArg(ctx, lhs)) orelse return .{ .int = 1 };
    const arg2 = (try operatorArg(ctx, rhs)) orelse return .{ .int = 1 };
    enterInfallible(ctx);
    defer leaveInfallible(ctx);
    const a = ctx.allocator;
    const n1 = (try operatorOperand(a, arg1)) orelse return .{ .int = 1 };
    defer bc.freeNum(a, n1.num);
    const n2 = (try operatorOperand(a, arg2)) orelse return .{ .int = 1 };
    defer bc.freeNum(a, n2.num);
    if (n1.scale > INT_MAX or n2.scale > INT_MAX) return fail(ctx, "ValueError", "scale must be between 0 and 2147483647", .{});
    return .{ .int = bc.compare(n1.num, n2.num, @max(n1.num.n_scale, n2.num.n_scale)) };
}
