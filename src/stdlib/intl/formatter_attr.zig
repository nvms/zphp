// php's ext/intl/formatter/formatter_attr.cpp: NumberFormatter's
// attributes, symbols, pattern and locale
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const nf_class = @import("formatter_class.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const FormatterObject = nf_class.FormatterObject;

const UNUM_ROUNDING_INCREMENT = 12;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// the attributes unum_getAttribute/unum_setAttribute take as integers
fn isLongAttribute(attr: i64) bool {
    return switch (attr) {
        0...11, 13...19 => true,
        else => false,
    };
}

pub fn fetchThis(ctx: *NativeContext, args: []const Value) RuntimeError!struct { Call, *value_mod.PhpObject } {
    var call = Call.init(ctx, args);
    const obj = try call.object(nf_class.class_name);
    return .{ call, obj };
}

pub fn getAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const attribute = try call.long(0);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    var result = NativeResult.scalar(.null);
    if (isLongAttribute(attribute)) {
        const value = icu.zphp_numfmt_get_attribute(nfo.unum.?, @intCast(attribute));
        if (value == -1) nfo.err.code = icu.U_UNSUPPORTED_ERROR else result = php_intl.longResult(value);
    } else if (attribute == UNUM_ROUNDING_INCREMENT) {
        const value = icu.zphp_numfmt_get_double_attribute(nfo.unum.?, UNUM_ROUNDING_INCREMENT);
        if (value == -1) nfo.err.code = icu.U_UNSUPPORTED_ERROR else result = php_intl.doubleResult(value);
    } else nfo.err.code = icu.U_UNSUPPORTED_ERROR;
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error getting attribute value")) return falseResult();
    return result;
}

// a UTF-16 getter's value, read into 64 units and again into a buffer of
// the length it asked for
fn readUnits(ctx: *NativeContext, nfo: *FormatterObject, comptime initial: usize, comptime read: anytype, read_args: anytype) RuntimeError!?[]u16 {
    var stack: [initial]u16 = undefined;
    var length = @call(.auto, read, read_args ++ .{ @as([*]u16, &stack), @as(i32, initial), &nfo.err.code });
    if (nfo.err.code == icu.U_BUFFER_OVERFLOW_ERROR and length >= initial) {
        length += 1;
        nfo.err.code = icu.U_ZERO_ERROR;
        const heap = try ctx.allocator.alloc(u16, @intCast(length));
        length = @call(.auto, read, read_args ++ .{ heap.ptr, length, &nfo.err.code });
        if (icu.failure(nfo.err.code)) {
            ctx.allocator.free(heap);
            return null;
        }
        return try ctx.allocator.realloc(heap, @intCast(@max(length, 0)));
    }
    if (icu.failure(nfo.err.code)) return null;
    return try ctx.allocator.dupe(u16, stack[0..@intCast(@max(@min(length, initial), 0))]);
}

fn unitsResult(ctx: *NativeContext, nfo: *FormatterObject, units: ?[]u16, comptime msg: []const u8) RuntimeError!NativeResult {
    defer if (units) |u| ctx.allocator.free(u);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, msg)) return falseResult();
    return intl_data.retvalUtf8(ctx, &nfo.err, units orelse &.{});
}

pub fn getTextAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const attribute = try call.long(0);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const units = try readUnits(ctx, nfo, 64, icu.zphp_numfmt_get_text_attribute, .{ nfo.unum.?, @as(i32, @truncate(attribute)) });
    return unitsResult(ctx, nfo, units, "Error getting attribute value");
}

pub fn setAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const attribute = try call.long(0);
    const value = try call.zpp().number(call.index(1), call.paramName(call.index(1)));
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    if (isLongAttribute(attribute)) {
        const l: i64 = if (value == .float) Value.dvalToLval(value.float) else value.int;
        icu.zphp_numfmt_set_attribute(nfo.unum.?, @intCast(attribute), @truncate(l));
    } else if (attribute == UNUM_ROUNDING_INCREMENT) {
        const d: f64 = if (value == .float) value.float else @floatFromInt(value.int);
        icu.zphp_numfmt_set_double_attribute(nfo.unum.?, UNUM_ROUNDING_INCREMENT, d);
    } else nfo.err.code = icu.U_UNSUPPORTED_ERROR;
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error setting attribute value")) return falseResult();
    return php_intl.boolResult(true);
}

pub fn setTextAttribute(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const attribute = try call.long(0);
    const value = try call.str(1);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const svalue = try intl_convert.utf8ToUtf16(ctx.allocator, value, &nfo.err.code);
    defer if (svalue) |s| intl_convert.freeUtf16(ctx.allocator, s);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error converting attribute value to UTF-16")) return falseResult();
    icu.zphp_numfmt_set_text_attribute(nfo.unum.?, @truncate(attribute), svalue.?.ptr, @intCast(svalue.?.len), &nfo.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error setting text attribute")) return falseResult();
    return php_intl.boolResult(true);
}

fn symbolOk(ctx: *NativeContext, symbol: i64) RuntimeError!bool {
    if (symbol >= icu.zphp_numfmt_symbol_count() or symbol < 0) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "invalid symbol value");
        return false;
    }
    return true;
}

pub fn getSymbol(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const symbol = try call.long(0);
    if (!try symbolOk(ctx, symbol)) return falseResult();
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const units = try readUnits(ctx, nfo, 4, icu.zphp_numfmt_get_symbol, .{ nfo.unum.?, @as(i32, @intCast(symbol)) });
    return unitsResult(ctx, nfo, units, "Error getting symbol value");
}

pub fn setSymbol(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const symbol = try call.long(0);
    const value = try call.str(1);
    if (!try symbolOk(ctx, symbol)) return falseResult();
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const svalue = try intl_convert.utf8ToUtf16(ctx.allocator, value, &nfo.err.code);
    defer if (svalue) |s| intl_convert.freeUtf16(ctx.allocator, s);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error converting symbol value to UTF-16")) return falseResult();
    icu.zphp_numfmt_set_symbol(nfo.unum.?, @intCast(symbol), svalue.?.ptr, @intCast(svalue.?.len), &nfo.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error setting symbol value")) return falseResult();
    return php_intl.boolResult(true);
}

pub fn getPattern(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const obj = try fetchThis(ctx, args);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const units = try readUnits(ctx, nfo, 64, icu.zphp_numfmt_to_pattern, .{nfo.unum.?});
    return unitsResult(ctx, nfo, units, "Error getting formatter pattern");
}

pub fn setPattern(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const value = try call.str(0);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const svalue = try intl_convert.utf8ToUtf16(ctx.allocator, value, &nfo.err.code);
    defer if (svalue) |s| intl_convert.freeUtf16(ctx.allocator, s);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error converting pattern to UTF-16")) return falseResult();
    var line: i32 = 0;
    var offset: i32 = 0;
    icu.zphp_numfmt_apply_pattern(nfo.unum.?, svalue.?.ptr, @intCast(svalue.?.len), &line, &offset, &nfo.err.code);
    if (icu.failure(nfo.err.code)) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Error setting pattern value at line {d}, offset {d}", .{ line, offset });
        defer ctx.allocator.free(msg);
        try intl_error.errorsSetCustomMsg(ctx.vm, &nfo.err, msg);
        return falseResult();
    }
    return php_intl.boolResult(true);
}

pub fn getLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const t: i64 = if (call.has(0)) try call.long(0) else icu.ULOC_ACTUAL_LOCALE;
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const loc = icu.zphp_numfmt_get_locale_by_type(nfo.unum.?, @truncate(t), &nfo.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Error getting locale")) return falseResult();
    return php_intl.stringResult(ctx, if (loc) |l| std.mem.span(l) else "");
}
