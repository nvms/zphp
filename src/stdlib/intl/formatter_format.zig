// php's ext/intl/formatter/formatter_format.cpp and formatter_parse.cpp:
// NumberFormatter's format, formatCurrency, parse and parseCurrency
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const nf_class = @import("formatter_class.zig");
const attr = @import("formatter_attr.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const FormatterObject = nf_class.FormatterObject;

pub const FORMAT_TYPE_DEFAULT = 0;
pub const FORMAT_TYPE_INT32 = 1;
pub const FORMAT_TYPE_INT64 = 2;
pub const FORMAT_TYPE_DOUBLE = 3;
pub const FORMAT_TYPE_CURRENCY = 4;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// a formatted UnicodeString's UTF-8 form (intl_charFromString), checked
fn ustrResult(ctx: *NativeContext, nfo: *FormatterObject, s: *icu.UStr, comptime msg: []const u8) RuntimeError!NativeResult {
    const out = try intl_data.takeUstrUtf8(ctx.allocator, s, &nfo.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, msg)) {
        if (out) |o| ctx.allocator.free(o);
        return falseResult();
    }
    return php_intl.ownedStringResult(ctx, out orelse try ctx.allocator.alloc(u8, 0));
}

// (int64_t) of a double, as x86 converts one it can't hold
fn doubleToInt64(d: f64) i64 {
    if (!Value.floatFitsInt(d)) return std.math.minInt(i64);
    return @intFromFloat(d);
}

pub fn format(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try attr.fetchThis(ctx, args);
    const number = try call.zpp().number(call.index(0), call.paramName(call.index(0)));
    var t: i64 = if (call.has(1)) try call.long(1) else FORMAT_TYPE_DEFAULT;
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    if (t == FORMAT_TYPE_DEFAULT) t = if (number == .int) FORMAT_TYPE_INT64 else FORMAT_TYPE_DOUBLE;
    const result: *icu.UStr = switch (t) {
        FORMAT_TYPE_INT32 => blk: {
            const l: i64 = if (number == .float) Value.dvalToLval(number.float) else number.int;
            break :blk icu.zphp_numfmt_format_int32(nfo.unum.?, @truncate(l), &nfo.err.code);
        },
        FORMAT_TYPE_INT64 => icu.zphp_numfmt_format_int64(nfo.unum.?, if (number == .float) doubleToInt64(number.float) else number.int, &nfo.err.code),
        FORMAT_TYPE_DOUBLE => icu.zphp_numfmt_format_double(nfo.unum.?, if (number == .float) number.float else @floatFromInt(number.int), &nfo.err.code),
        FORMAT_TYPE_CURRENCY => {
            if (call.has_this) return call.argumentError("ValueError", 2, "cannot be NumberFormatter::TYPE_CURRENCY constant, use NumberFormatter::formatCurrency() method instead", .{});
            return call.argumentError("ValueError", 3, "cannot be NumberFormatter::TYPE_CURRENCY constant, use numfmt_format_currency() function instead", .{});
        },
        else => return call.argumentError("ValueError", if (call.has_this) 2 else 3, "must be a NumberFormatter::TYPE_* constant", .{}),
    };
    if (icu.failure(nfo.err.code)) {
        icu.zphp_ustr_free(result);
        _ = try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Number formatting failed");
        return falseResult();
    }
    intl_error.setCode(ctx.vm, null, nfo.err.code);
    return ustrResult(ctx, nfo, result, "Error converting result to UTF-8");
}

pub fn formatCurrency(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try attr.fetchThis(ctx, args);
    const number = try call.double(0);
    const currency = try call.str(1);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const ucurrency = try intl_convert.utf8ToUtf16(ctx.allocator, currency, &nfo.err.code);
    defer if (ucurrency) |u| intl_convert.freeUtf16(ctx.allocator, u);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Currency conversion to UTF-16 failed")) return falseResult();
    const result = icu.zphp_numfmt_format_currency(nfo.unum.?, number, ucurrency.?.ptr, @intCast(ucurrency.?.len), &nfo.err.code) orelse {
        try intl_error.errorsSetCustomMsg(ctx.vm, &nfo.err, "Number formatting failed");
        return falseResult();
    };
    return ustrResult(ctx, nfo, result, "Error converting result to UTF-8");
}

// the offset argument's int32 range check
fn positionArg(call: Call, v: Value) RuntimeError!i32 {
    const l = Value.toInt(v);
    if (l < std.math.minInt(i32) or l > std.math.maxInt(i32)) {
        return call.argumentError("ValueError", if (call.has_this) 3 else 4, "must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
    }
    return @intCast(l);
}

// a by-reference argument the caller passed: z! sees the reference, so a
// variable holding null still counts
fn refArg(call: Call, i: usize) ?Value {
    if (!call.has(i)) return null;
    return call.arg(i);
}

pub fn parse(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try attr.fetchThis(ctx, args);
    const str = try call.str(0);
    const t: i64 = if (call.has(1)) try call.long(1) else FORMAT_TYPE_DOUBLE;
    const zposition = refArg(call, 2);
    var position: i32 = 0;
    if (zposition) |z| position = try positionArg(call, z);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const ustr = (try intl_convert.utf8ToUtf16(ctx.allocator, str, &nfo.err.code)) orelse {
        _ = try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "String conversion to UTF-16 failed");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, ustr);
    intl_error.setCode(ctx.vm, null, nfo.err.code);
    if (zposition != null and !intl_convert.utf8OffsetToUtf16(str, &position, &nfo.err.code)) {
        _ = try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Invalid UTF-8 offset");
        return falseResult();
    }
    var result = NativeResult.scalar(.null);
    switch (t) {
        FORMAT_TYPE_INT32, FORMAT_TYPE_INT64, FORMAT_TYPE_DOUBLE => {
            var index: i32 = 0;
            var error_index: i32 = 0;
            const fmtable = icu.zphp_numfmt_parse(nfo.unum.?, ustr.ptr, @intCast(ustr.len), position, &index, &error_index);
            defer icu.zphp_fmtable_delete(fmtable);
            if (error_index >= 0) {
                nfo.err.code = icu.U_PARSE_ERROR;
            } else {
                position = index;
                result = switch (t) {
                    FORMAT_TYPE_INT32 => php_intl.longResult(icu.zphp_fmtable_get_long(fmtable, &nfo.err.code)),
                    FORMAT_TYPE_INT64 => php_intl.longResult(icu.zphp_fmtable_get_int64(fmtable, &nfo.err.code)),
                    else => php_intl.doubleResult(icu.zphp_fmtable_get_double(fmtable, &nfo.err.code)),
                };
            }
        },
        FORMAT_TYPE_CURRENCY => {
            if (call.has_this) return call.argumentError("ValueError", 2, "cannot be NumberFormatter::TYPE_CURRENCY constant, use NumberFormatter::parseCurrency() method instead", .{});
            return call.argumentError("ValueError", 3, "cannot be NumberFormatter::TYPE_CURRENCY constant, use numfmt_parse_currency() function instead", .{});
        },
        else => return call.argumentError("ValueError", if (call.has_this) 2 else 3, "must be a NumberFormatter::TYPE_* constant", .{}),
    }
    if (zposition != null) {
        position = intl_convert.utf16OffsetToUtf8(ustr, position);
        ctx.setCallerVar(call.index(2), args.len, .{ .int = position });
    }
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Number parsing failed")) return falseResult();
    return result;
}

pub fn parseCurrency(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try attr.fetchThis(ctx, args);
    const str = try call.str(0);
    const zposition = refArg(call, 2);
    const nfo = try nf_class.fetchConstructed(ctx, obj);
    const ustr = (try intl_convert.utf8ToUtf16(ctx.allocator, str, &nfo.err.code)) orelse {
        _ = try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "String conversion to UTF-16 failed");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, ustr);
    intl_error.setCode(ctx.vm, null, nfo.err.code);
    var position: i32 = 0;
    if (zposition) |z| {
        position = try positionArg(call, z);
        if (!intl_convert.utf8OffsetToUtf16(str, &position, &nfo.err.code)) {
            _ = try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Invalid UTF-8 offset");
            return falseResult();
        }
    }
    var index: i32 = 0;
    var number: f64 = 0;
    var currency: ?*icu.UStr = null;
    if (icu.zphp_numfmt_parse_currency(nfo.unum.?, ustr.ptr, @intCast(ustr.len), position, &index, &number, &currency, &nfo.err.code) == 0) {
        nfo.err.code = icu.U_PARSE_ERROR;
        _ = try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Number parsing failed");
        return falseResult();
    }
    if (zposition != null) {
        ctx.setCallerVar(call.index(2), args.len, .{ .int = intl_convert.utf16OffsetToUtf8(ustr, index) });
    }
    const u8str = try intl_data.takeUstrUtf8(ctx.allocator, currency.?, &nfo.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &nfo.err, "Currency conversion to UTF-8 failed")) {
        if (u8str) |u| ctx.allocator.free(u);
        return falseResult();
    }
    const s = try Value.String.adopt(ctx.allocator, u8str orelse try ctx.allocator.alloc(u8, 0));
    ctx.setCallerVar(call.index(1), args.len, .{ .string = s });
    s.release();
    return php_intl.doubleResult(number);
}
