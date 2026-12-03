// php's ext/intl/converter/converter.cpp: UConverter. a subclass gets ICU
// callbacks that call its toUCallback()/fromUCallback() during conversions
// (and as ICU resets, clones and closes the converters)
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const nn = @import("normalizer_normalize.zig");
const IntlError = intl_error.IntlError;
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

pub const class_name = "UConverter";

// UConverterCallbackReason
const UCNV_UNASSIGNED = 0;
const UCNV_ILLEGAL = 1;
const UCNV_IRREGULAR = 2;
const UCNV_RESET = 3;
const UCNV_CLOSE = 4;
const UCNV_CLONE = 5;

// php_converter_object. the object and its vm are kept for the ICU
// callbacks, whose context this is
pub const ConverterObject = struct {
    a: Allocator,
    vm: ?*VM,
    obj: *PhpObject,
    src: ?*icu.UConverter = null,
    dest: ?*icu.UConverter = null,
    err: IntlError = .{},
    // an error a callback's php call ended in that isn't an exception
    // (exit, out of memory), for the native to return once ICU is done
    callback_failure: ?RuntimeError = null,
};

pub fn state(obj: *PhpObject) ?*ConverterObject {
    if (obj.native.kind != .intl_converter or obj.native.ptr == 0) return null;
    return @ptrFromInt(obj.native.ptr);
}

fn peek(vm: *VM, obj: *PhpObject) RuntimeError!*ConverterObject {
    if (state(obj)) |s| return s;
    const s = try vm.allocator.create(ConverterObject);
    s.* = .{ .a = vm.allocator, .vm = vm, .obj = obj };
    obj.native = .{ .kind = .intl_converter, .ptr = @intFromPtr(s) };
    return s;
}

fn this(ctx: *NativeContext) RuntimeError!*ConverterObject {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    return peek(ctx.vm, obj);
}

// php_converter_throw_failure: the object's error (when there is one) and
// the global one
fn throwFailure(vm: *VM, objval: ?*ConverterObject, code: icu.UErrorCode, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    var buf: [1024]u8 = undefined;
    const message = std.fmt.bufPrint(&buf, fmt, args) catch buf[0..];
    try intl_error.errorsSet(vm, if (objval) |o| &o.err else null, code, message);
}

// THROW_UFAILURE
fn throwUFailure(vm: *VM, objval: ?*ConverterObject, code: icu.UErrorCode) RuntimeError!void {
    try throwFailure(vm, objval, code, "returned error {d}: {s}", .{ code, std.mem.span(icu.zphp_u_error_name(code)) });
}

// ---------------------------------------------------------------- callbacks

// php_converter_default_callback: the substitution characters for an
// unassigned, illegal or irregular sequence, so a subclass can call
// parent::toUCallback()
fn defaultCallback(ctx: *NativeContext, objval: *ConverterObject, reason: i64, error_index: usize, arg_count: usize) RuntimeError!NativeResult {
    switch (reason) {
        UCNV_UNASSIGNED, UCNV_ILLEGAL, UCNV_IRREGULAR => {},
        else => return NativeResult.scalar(.null),
    }
    var chars: [127]u8 = undefined;
    var chars_len: i8 = chars.len;
    var uerror: icu.UErrorCode = icu.U_ZERO_ERROR;
    if (objval.src == null) {
        try throwFailure(ctx.vm, objval, icu.U_INVALID_STATE_ERROR, "Source Converter has not been initialized yet", .{});
        ctx.setCallerVar(error_index, arg_count, .{ .int = icu.U_INVALID_STATE_ERROR });
        return php_intl.stringResult(ctx, "\x1a");
    }
    icu.zphp_icu_ucnv_getSubstChars(objval.src.?, &chars, &chars_len, &uerror);
    if (icu.failure(uerror)) {
        try throwUFailure(ctx.vm, objval, uerror);
        chars[0] = 0x1a;
        chars_len = 1;
    }
    ctx.setCallerVar(error_index, arg_count, .{ .int = uerror });
    return php_intl.stringResult(ctx, chars[0..@intCast(chars_len)]);
}

fn toUCallbackMethod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const reason = try call.long(0);
    _ = try call.str(1);
    _ = try call.str(2);
    return defaultCallback(ctx, try this(ctx), reason, 3, args.len);
}

fn fromUCallbackMethod(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const reason = try call.long(0);
    _ = try call.array(1);
    _ = try call.long(2);
    return defaultCallback(ctx, try this(ctx), reason, 3, args.len);
}

// php_converter_check_limits
fn checkLimits(objval: *ConverterObject, available: i64, needed: i64) bool {
    if (available < needed) {
        throwFailure(objval.vm.?, objval, icu.U_BUFFER_OVERFLOW_ERROR, "Buffer overrun {d} bytes needed, {d} available", .{ needed, available }) catch {};
        return false;
    }
    return true;
}

fn targetRoomU(args: *icu.ToUnicodeArgs) i64 {
    return @divExact(@as(i64, @intCast(@intFromPtr(args.target_limit))) - @as(i64, @intCast(@intFromPtr(args.target))), 2);
}

fn targetRoomB(args: *icu.FromUnicodeArgs) i64 {
    return @as(i64, @intCast(@intFromPtr(args.target_limit))) - @as(i64, @intCast(@intFromPtr(args.target)));
}

// php_converter_append_toUnicode_target
fn appendToUnicode(val: Value, args: *icu.ToUnicodeArgs, objval: *ConverterObject) void {
    switch (val) {
        .null => {},
        .int => |lval| {
            if (lval < 0 or lval > 0x10ffff) {
                throwFailure(objval.vm.?, objval, icu.U_ILLEGAL_ARGUMENT_ERROR, "Invalid codepoint U+{x:0>4}", .{@as(u64, @bitCast(lval))}) catch {};
                return;
            }
            if (lval > 0xffff) {
                if (checkLimits(objval, targetRoomU(args), 2)) {
                    const v: u32 = @intCast(lval - 0x10000);
                    args.target[0] = @intCast(0xd800 + (v >> 10));
                    args.target[1] = @intCast(0xdc00 + (v & 0x3ff));
                    args.target += 2;
                }
                return;
            }
            if (checkLimits(objval, targetRoomU(args), 1)) {
                args.target[0] = @intCast(lval);
                args.target += 1;
            }
        },
        .string => |s| {
            // U8_NEXT, its code point stored as one unit (truncated, or
            // 0xffff for an ill-formed sequence) as php does
            const bytes = s.bytes();
            var i: usize = 0;
            while (i != bytes.len and checkLimits(objval, targetRoomU(args), 1)) {
                const c = nn.u8Next(bytes, &i);
                args.target[0] = @truncate(@as(u32, @bitCast(c)));
                args.target += 1;
            }
        },
        .array => |arr| for (arr.entries.items) |e| appendToUnicode(if (e.ref) |cell| cell.* else e.value, args, objval),
        else => throwFailure(objval.vm.?, objval, icu.U_ILLEGAL_ARGUMENT_ERROR, "toUCallback() specified illegal type for substitution character", .{}) catch {},
    }
}

// php_converter_append_fromUnicode_target
fn appendFromUnicode(val: Value, args: *icu.FromUnicodeArgs, objval: *ConverterObject) void {
    switch (val) {
        .null => {},
        .int => |lval| if (checkLimits(objval, targetRoomB(args), 1)) {
            args.target[0] = @truncate(@as(u64, @bitCast(lval)));
            args.target += 1;
        },
        .string => |s| {
            const bytes = s.bytes();
            if (checkLimits(objval, targetRoomB(args), @intCast(bytes.len))) {
                @memcpy(args.target[0..bytes.len], bytes);
                args.target += bytes.len;
            }
        },
        .array => |arr| for (arr.entries.items) |e| appendFromUnicode(if (e.ref) |cell| cell.* else e.value, args, objval),
        else => throwFailure(objval.vm.?, objval, icu.U_ILLEGAL_ARGUMENT_ERROR, "fromUCallback() specified illegal type for substitution character", .{}) catch {},
    }
}

// the callback's php call: the user's method with the error by reference.
// the error code comes back from the reference when it is still an int
fn callBack(objval: *ConverterObject, method: []const u8, args: []Value, err_code: *icu.UErrorCode) ?Value {
    const vm = objval.vm orelse return null;
    if (objval.callback_failure != null) return null;
    // a callback's exception waits while another runs, as php's do not
    // run with one pending
    if (vm.pending_exception != null) return null;
    const result = vm.callMethodRef(objval.obj, method, args) catch |e| {
        if (vm.pending_exception == null) objval.callback_failure = e;
        if (args[3] == .int) err_code.* = @truncate(args[3].int);
        return null;
    };
    if (args[3] == .int) err_code.* = @truncate(args[3].int);
    return result;
}

// php_converter_to_u_callback
fn toUCallback(context: ?*const anyopaque, args: *icu.ToUnicodeArgs, code_units: ?[*]const u8, length: i32, reason: i32, err_code: *icu.UErrorCode) callconv(.c) void {
    const objval: *ConverterObject = @ptrCast(@alignCast(@constCast(context orelse return)));
    const vm = objval.vm orelse return;
    const a = vm.allocator;
    const source: []const u8 = if (args.source) |s| s[0 .. @intFromPtr(args.source_limit.?) - @intFromPtr(s)] else "";
    const units: []const u8 = if (code_units) |c| c[0..@intCast(length)] else "";
    const source_str = Value.String.create(a, source) catch return;
    defer source_str.release();
    const units_str = Value.String.create(a, units) catch return;
    defer units_str.release();
    var zargs = [_]Value{ .{ .int = reason }, .{ .string = source_str }, .{ .string = units_str }, .{ .int = err_code.* } };
    const ret = callBack(objval, "toUCallback", &zargs, err_code) orelse return;
    appendToUnicode(ret, args, objval);
}

// php_converter_from_u_callback
fn fromUCallback(context: ?*const anyopaque, args: *icu.FromUnicodeArgs, code_units: ?[*]const u16, length: i32, code_point: i32, reason: i32, err_code: *icu.UErrorCode) callconv(.c) void {
    const objval: *ConverterObject = @ptrCast(@alignCast(@constCast(context orelse return)));
    const vm = objval.vm orelse return;
    const arr = vm.allocArray() catch return;
    VM.retainValue(.{ .array = arr });
    defer vm.releaseValue(.{ .array = arr });
    // U16_NEXT over the code units
    if (code_units) |cu| {
        const units = cu[0..@intCast(length)];
        var i: usize = 0;
        while (i < units.len) {
            var c: i64 = units[i];
            i += 1;
            if (c & 0xfc00 == 0xd800 and i < units.len and units[i] & 0xfc00 == 0xdc00) {
                c = ((c - 0xd800) << 10) + (@as(i64, units[i]) - 0xdc00) + 0x10000;
                i += 1;
            }
            arr.append(vm.allocator, .{ .int = c }) catch return;
        }
    }
    var zargs = [_]Value{ .{ .int = reason }, .{ .array = arr }, .{ .int = code_point }, .{ .int = err_code.* } };
    const ret = callBack(objval, "fromUCallback", &zargs, err_code) orelse return;
    appendFromUnicode(ret, args, objval);
}

// php_converter_set_callbacks: a plain UConverter keeps ICU's own
fn setCallbacks(vm: *VM, objval: *ConverterObject, cnv: *icu.UConverter) RuntimeError!bool {
    if (std.ascii.eqlIgnoreCase(objval.obj.class_name, class_name)) return true;
    var ret = true;
    var err: icu.UErrorCode = icu.U_ZERO_ERROR;
    icu.zphp_icu_ucnv_setToUCallBack(cnv, @ptrCast(&toUCallback), objval, &err);
    if (icu.failure(err)) {
        try throwUFailure(vm, objval, err);
        ret = false;
    }
    err = icu.U_ZERO_ERROR;
    icu.zphp_icu_ucnv_setFromUCallBack(cnv, @ptrCast(&fromUCallback), objval, &err);
    if (icu.failure(err)) {
        try throwUFailure(vm, objval, err);
        ret = false;
    }
    return ret;
}

// a callback's non-exception failure, once ICU is done
fn callbackOutcome(objval: ?*ConverterObject) RuntimeError!void {
    const o = objval orelse return;
    if (o.callback_failure) |e| {
        o.callback_failure = null;
        return e;
    }
}

// php_converter_set_encoding
fn setEncoding(vm: *VM, objval: ?*ConverterObject, pcnv: *?*icu.UConverter, enc: ?[*:0]const u8) RuntimeError!bool {
    var err: icu.UErrorCode = icu.U_ZERO_ERROR;
    const cnv = icu.zphp_icu_ucnv_open(enc, &err);
    if (err == icu.U_AMBIGUOUS_ALIAS_WARNING) {
        var getname_error: icu.UErrorCode = icu.U_ZERO_ERROR;
        const name = icu.zphp_icu_ucnv_getName(cnv.?, &getname_error);
        const actual: []const u8 = if (icu.failure(getname_error) or name == null) "(unknown)" else std.mem.span(name.?);
        const msg = try std.fmt.allocPrint(vm.allocator, "Ambiguous encoding specified, using {s}", .{actual});
        defer vm.allocator.free(msg);
        try intl_error.set(vm, null, err, msg);
    } else if (icu.failure(err)) {
        if (objval) |o| {
            try throwUFailure(vm, o, err);
        } else {
            const msg = try std.fmt.allocPrint(vm.allocator, "Error setting encoding: {d} - {s}", .{ err, std.mem.span(icu.zphp_u_error_name(err)) });
            defer vm.allocator.free(msg);
            try intl_error.set(vm, null, err, msg);
        }
        return false;
    }
    if (objval) |o| if (!try setCallbacks(vm, o, cnv.?)) return false;
    if (pcnv.*) |old| icu.zphp_icu_ucnv_close(old);
    pcnv.* = cnv;
    try callbackOutcome(objval);
    return true;
}

fn doSetEncoding(ctx: *NativeContext, args: []const Value, which: enum { src, dest }) RuntimeError!NativeResult {
    const objval = try this(ctx);
    const call = Call.init(ctx, args);
    const enc = try call.str(0);
    intl_error.errorsReset(ctx.vm, &objval.err);
    const pcnv = if (which == .src) &objval.src else &objval.dest;
    return php_intl.boolResult(try setEncoding(ctx.vm, objval, pcnv, (try ctx.vm.transientZ(enc)).ptr));
}

fn setSourceEncoding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return doSetEncoding(ctx, args, .src);
}

fn setDestinationEncoding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return doSetEncoding(ctx, args, .dest);
}

fn doGetEncoding(ctx: *NativeContext, which: enum { src, dest }) RuntimeError!NativeResult {
    const objval = try this(ctx);
    intl_error.errorsReset(ctx.vm, &objval.err);
    const cnv = (if (which == .src) objval.src else objval.dest) orelse return NativeResult.scalar(.null);
    const name = icu.zphp_icu_ucnv_getName(cnv, &objval.err.code);
    if (icu.failure(objval.err.code)) {
        try throwUFailure(ctx.vm, objval, objval.err.code);
        return php_intl.boolResult(false);
    }
    return php_intl.stringResult(ctx, std.mem.span(name.?));
}

fn getSourceEncoding(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return doGetEncoding(ctx, .src);
}

fn getDestinationEncoding(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return doGetEncoding(ctx, .dest);
}

fn doGetType(ctx: *NativeContext, which: enum { src, dest }) RuntimeError!NativeResult {
    const objval = try this(ctx);
    intl_error.errorsReset(ctx.vm, &objval.err);
    const cnv = (if (which == .src) objval.src else objval.dest) orelse return NativeResult.scalar(.null);
    const t = icu.zphp_icu_ucnv_getType(cnv);
    if (icu.failure(objval.err.code)) {
        try throwUFailure(ctx.vm, objval, objval.err.code);
        return php_intl.boolResult(false);
    }
    return php_intl.longResult(t);
}

fn getSourceType(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return doGetType(ctx, .src);
}

fn getDestinationType(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return doGetType(ctx, .dest);
}

fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const objval = try this(ctx);
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    // an explicit null opens ICU's default converter
    const dest: ?[]const u8 = if (call.has(0)) try call.strOrNull(0) else "utf-8";
    const src: ?[]const u8 = if (call.has(1)) try call.strOrNull(1) else "utf-8";
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    const src_z: ?[*:0]const u8 = if (src) |s| (try ctx.vm.transientZ(s)).ptr else null;
    if (!try setEncoding(ctx.vm, objval, &objval.src, src_z)) return NativeResult.scalar(.null);
    const dest_z: ?[*:0]const u8 = if (dest) |d| (try ctx.vm.transientZ(d)).ptr else null;
    _ = try setEncoding(ctx.vm, objval, &objval.dest, dest_z);
    return NativeResult.scalar(.null);
}

fn setSubstChars(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const objval = try this(ctx);
    const call = Call.init(ctx, args);
    const chars = try call.str(0);
    intl_error.errorsReset(ctx.vm, &objval.err);
    var ret = true;
    // php passes the length as an int8_t
    const len: i8 = @truncate(@as(isize, @bitCast(chars.len)));
    if (objval.src) |src| {
        var err: icu.UErrorCode = icu.U_ZERO_ERROR;
        icu.zphp_icu_ucnv_setSubstChars(src, chars.ptr, len, &err);
        if (icu.failure(err)) {
            try throwUFailure(ctx.vm, objval, err);
            ret = false;
        }
    } else {
        try throwFailure(ctx.vm, objval, icu.U_INVALID_STATE_ERROR, "Source Converter has not been initialized yet", .{});
        ret = false;
    }
    if (objval.dest) |dest| {
        var err: icu.UErrorCode = icu.U_ZERO_ERROR;
        icu.zphp_icu_ucnv_setSubstChars(dest, chars.ptr, len, &err);
        if (icu.failure(err)) {
            try throwUFailure(ctx.vm, objval, err);
            ret = false;
        }
    } else {
        try throwFailure(ctx.vm, objval, icu.U_INVALID_STATE_ERROR, "Destination Converter has not been initialized yet", .{});
        ret = false;
    }
    return php_intl.boolResult(ret);
}

fn getSubstChars(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const objval = try this(ctx);
    intl_error.errorsReset(ctx.vm, &objval.err);
    const src = objval.src orelse return NativeResult.scalar(.null);
    var chars: [127]u8 = undefined;
    var chars_len: i8 = chars.len;
    var err: icu.UErrorCode = icu.U_ZERO_ERROR;
    // src and dest get the same characters
    icu.zphp_icu_ucnv_getSubstChars(src, &chars, &chars_len, &err);
    if (icu.failure(err)) {
        try throwUFailure(ctx.vm, objval, err);
        return php_intl.boolResult(false);
    }
    return php_intl.stringResult(ctx, chars[0..@intCast(chars_len)]);
}

// php_converter_do_convert: null when it failed (the error says why)
fn doConvert(ctx: *NativeContext, dest_cnv: ?*icu.UConverter, src_cnv: ?*icu.UConverter, src: []const u8, objval: ?*ConverterObject) RuntimeError!?[]u8 {
    if (src_cnv == null or dest_cnv == null) {
        try throwFailure(ctx.vm, objval, icu.U_INVALID_STATE_ERROR, "Internal converters not initialized", .{});
        return null;
    }
    const a = ctx.allocator;
    const src_len: i32 = @truncate(@as(isize, @bitCast(src.len)));
    var err: icu.UErrorCode = icu.U_ZERO_ERROR;
    var temp_len = 1 + icu.zphp_icu_ucnv_toUChars(src_cnv.?, null, 0, src.ptr, src_len, &err);
    try callbackOutcome(objval);
    if (icu.failure(err) and err != icu.U_BUFFER_OVERFLOW_ERROR) {
        try throwUFailure(ctx.vm, objval, err);
        return null;
    }
    const temp = try a.alloc(u16, @intCast(@max(temp_len, 1)));
    defer a.free(temp);
    err = icu.U_ZERO_ERROR;
    temp_len = icu.zphp_icu_ucnv_toUChars(src_cnv.?, temp.ptr, temp_len, src.ptr, src_len, &err);
    try callbackOutcome(objval);
    if (icu.failure(err)) {
        try throwUFailure(ctx.vm, objval, err);
        return null;
    }
    temp[@intCast(temp_len)] = 0;
    const ret_len = icu.zphp_icu_ucnv_fromUChars(dest_cnv.?, null, 0, temp.ptr, temp_len, &err);
    try callbackOutcome(objval);
    if (icu.failure(err) and err != icu.U_BUFFER_OVERFLOW_ERROR) {
        try throwUFailure(ctx.vm, objval, err);
        return null;
    }
    const ret = try a.alloc(u8, @as(usize, @intCast(ret_len)) + 1);
    err = icu.U_ZERO_ERROR;
    const len = icu.zphp_icu_ucnv_fromUChars(dest_cnv.?, ret.ptr, ret_len + 1, temp.ptr, temp_len, &err);
    callbackOutcome(objval) catch |e| {
        a.free(ret);
        return e;
    };
    if (icu.failure(err)) {
        a.free(ret);
        try throwUFailure(ctx.vm, objval, err);
        return null;
    }
    return try a.realloc(ret, @intCast(len));
}

fn reasonText(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const reason = try call.long(0);
    intl_error.reset(ctx.vm, null);
    const text: []const u8 = switch (reason) {
        UCNV_UNASSIGNED => "REASON_UNASSIGNED",
        UCNV_ILLEGAL => "REASON_ILLEGAL",
        UCNV_IRREGULAR => "REASON_IRREGULAR",
        UCNV_RESET => "REASON_RESET",
        UCNV_CLOSE => "REASON_CLOSE",
        UCNV_CLONE => "REASON_CLONE",
        else => return call.argumentError("ValueError", 1, "must be a UConverter::REASON_* constant", .{}),
    };
    return php_intl.stringResult(ctx, text);
}

fn convert(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const objval = try this(ctx);
    const call = Call.init(ctx, args);
    const str = try call.str(0);
    const reverse = if (call.has(1)) try call.boolean(1) else false;
    intl_error.errorsReset(ctx.vm, &objval.err);
    const ret = (try doConvert(ctx, if (reverse) objval.src else objval.dest, if (reverse) objval.dest else objval.src, str, objval)) orelse return php_intl.boolResult(false);
    return php_intl.ownedStringResult(ctx, ret);
}

// php_converter_set_subst_chars
fn setSubstCharsOf(cnv: *icu.UConverter, subst: []const u8, err: *icu.UErrorCode) void {
    if (subst.len > 127) {
        err.* = icu.U_ILLEGAL_ARGUMENT_ERROR;
        return;
    }
    icu.zphp_icu_ucnv_setSubstChars(cnv, subst.ptr, @intCast(subst.len), err);
}

// zend_hash_str_find_deref for a string option
fn stringOption(options: *PhpArray, key: []const u8) ?[]const u8 {
    const e = options.getPtr(.{ .string = Value.String.borrowed(key) }) orelse return null;
    const d = if (e.ref) |cell| cell.* else e.value;
    return if (d == .string) d.string.bytes() else null;
}

fn transcode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str = try call.str(0);
    const dest = try call.str(1);
    const src = try call.str(2);
    const options: ?*PhpArray = if (call.has(3) and call.arg(3) != .null) try call.array(3) else null;
    intl_error.reset(ctx.vm, null);
    var src_cnv: ?*icu.UConverter = null;
    var dest_cnv: ?*icu.UConverter = null;
    defer if (src_cnv) |c| icu.zphp_icu_ucnv_close(c);
    defer if (dest_cnv) |c| icu.zphp_icu_ucnv_close(c);
    if (!try setEncoding(ctx.vm, null, &src_cnv, (try ctx.vm.transientZ(src)).ptr) or
        !try setEncoding(ctx.vm, null, &dest_cnv, (try ctx.vm.transientZ(dest)).ptr)) return php_intl.boolResult(false);
    var err: icu.UErrorCode = icu.U_ZERO_ERROR;
    if (options) |opts| if (opts.entries.items.len > 0) {
        if (stringOption(opts, "from_subst")) |s| setSubstCharsOf(src_cnv.?, s, &err);
        if (!icu.failure(err)) if (stringOption(opts, "to_subst")) |s| setSubstCharsOf(dest_cnv.?, s, &err);
    };
    var result: NativeResult = NativeResult.scalar(.null);
    if (!icu.failure(err)) {
        if (try doConvert(ctx, dest_cnv, src_cnv, str, null)) |ret| result = try php_intl.ownedStringResult(ctx, ret);
    }
    if (icu.failure(err)) {
        try throwUFailure(ctx.vm, null, err);
        return php_intl.boolResult(false);
    }
    return result;
}

fn getErrorCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const objval = try this(ctx);
    return php_intl.longResult(objval.err.code);
}

fn getErrorMessage(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const objval = try this(ctx);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &objval.err));
}

fn getAvailable(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const arr = try ctx.createArray();
    const n = icu.zphp_icu_ucnv_countAvailable();
    var i: i32 = 0;
    while (i < n) : (i += 1) try arr.appendCopiedString(ctx.allocator, std.mem.span(icu.zphp_icu_ucnv_getAvailableName(i)));
    return NativeResult.borrowed(.{ .array = arr });
}

fn getAliases(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const name = try ctx.vm.transientZ(try call.str(0));
    intl_error.reset(ctx.vm, null);
    var err: icu.UErrorCode = icu.U_ZERO_ERROR;
    const n = icu.zphp_icu_ucnv_countAliases(name.ptr, &err);
    if (icu.failure(err)) {
        try throwUFailure(ctx.vm, null, err);
        return php_intl.boolResult(false);
    }
    const arr = try ctx.createArray();
    var i: u16 = 0;
    while (i < n) : (i += 1) {
        err = icu.U_ZERO_ERROR;
        const alias = icu.zphp_icu_ucnv_getAlias(name.ptr, i, &err);
        if (icu.failure(err)) {
            try throwUFailure(ctx.vm, null, err);
            ctx.vm.discardOrphan(.{ .array = arr });
            return NativeResult.scalar(.null);
        }
        try arr.appendCopiedString(ctx.allocator, std.mem.span(alias.?));
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn getStandards(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const arr = try ctx.createArray();
    const n = icu.zphp_icu_ucnv_countStandards();
    var i: u16 = 0;
    while (i < n) : (i += 1) {
        var err: icu.UErrorCode = icu.U_ZERO_ERROR;
        const name = icu.zphp_icu_ucnv_getStandard(i, &err);
        if (icu.failure(err)) {
            try throwUFailure(ctx.vm, null, err);
            ctx.vm.discardOrphan(.{ .array = arr });
            return NativeResult.scalar(.null);
        }
        try arr.appendCopiedString(ctx.allocator, std.mem.span(name.?));
    }
    return NativeResult.borrowed(.{ .array = arr });
}

// ---------------------------------------------------------------- handlers

// php_converter_free_object's ucnv_close calls: with the vm, the close
// callbacks reach the object's methods while it can still be $this
fn closeConverters(objval: *ConverterObject) void {
    if (objval.src) |c| {
        objval.src = null;
        icu.zphp_icu_ucnv_close(c);
    }
    if (objval.dest) |c| {
        objval.dest = null;
        icu.zphp_icu_ucnv_close(c);
    }
}

pub fn release(vm: *VM, obj: *PhpObject) void {
    const objval = state(obj) orelse return;
    objval.vm = vm;
    closeConverters(objval);
}

pub fn cleanup(obj: *PhpObject) bool {
    const objval = state(obj) orelse {
        obj.native = .{};
        return true;
    };
    // no vm here: the callbacks keep out of php
    objval.vm = null;
    closeConverters(objval);
    objval.err.deinit();
    objval.a.destroy(objval);
    obj.native = .{};
    return true;
}

// php_converter_clone_object: ICU tells the original's callbacks about the
// clone; the copy's converters call the copy's methods
fn cloneHook(vm: *VM, src: *PhpObject, copy: *PhpObject) bool {
    copy.native = .{};
    const objval = peek(vm, copy) catch return false;
    const old = state(src) orelse {
        vm.setPendingException("Error", "Failed to clone UConverter") catch {};
        return false;
    };
    var err: icu.UErrorCode = icu.U_ZERO_ERROR;
    if (old.src) |c| objval.src = icu.zphp_icu_ucnv_clone(c, &err) else err = icu.U_ILLEGAL_ARGUMENT_ERROR;
    if (!icu.failure(err)) {
        err = icu.U_ZERO_ERROR;
        if (old.dest) |c| objval.dest = icu.zphp_icu_ucnv_clone(c, &err) else err = icu.U_ILLEGAL_ARGUMENT_ERROR;
    }
    if (icu.failure(err)) {
        vm.setPendingException("Error", "Failed to clone UConverter") catch {};
        return false;
    }
    if (objval.src) |c| _ = setCallbacks(vm, objval, c) catch {};
    if (objval.dest) |c| _ = setCallbacks(vm, objval, c) catch {};
    return vm.pending_exception == null;
}

// the copy's state is made before its members are copied
fn clonedMembers(_: *VM, _: *PhpObject, _: *PhpObject) bool {
    return true;
}

pub fn register(vm: *VM, a: Allocator) !void {
    var def = ClassDef{
        .name = class_name,
        .native_cleanup = cleanup,
        .native_release = release,
        .native_clone = clonedMembers,
        .native_clone_before_members = cloneHook,
    };
    const n = icu.zphp_icu_class_constant_count();
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        var cls: [*:0]const u8 = undefined;
        var name: [*:0]const u8 = undefined;
        var value: i64 = 0;
        icu.zphp_icu_class_constant(i, &cls, &name, &value);
        if (!std.mem.eql(u8, std.mem.span(cls), class_name)) continue;
        const key = std.mem.span(name);
        try def.constants.put(a, key, .{ .int = value });
        try def.constant_order.append(a, key);
    }
    const methods = .{
        .{ "__construct", construct, false },
        .{ "convert", convert, false },
        .{ "fromUCallback", fromUCallbackMethod, false },
        .{ "getAliases", getAliases, true },
        .{ "getAvailable", getAvailable, true },
        .{ "getDestinationEncoding", getDestinationEncoding, false },
        .{ "getDestinationType", getDestinationType, false },
        .{ "getErrorCode", getErrorCode, false },
        .{ "getErrorMessage", getErrorMessage, false },
        .{ "getSourceEncoding", getSourceEncoding, false },
        .{ "getSourceType", getSourceType, false },
        .{ "getStandards", getStandards, true },
        .{ "getSubstChars", getSubstChars, false },
        .{ "reasonText", reasonText, true },
        .{ "setDestinationEncoding", setDestinationEncoding, false },
        .{ "setSourceEncoding", setSourceEncoding, false },
        .{ "setSubstChars", setSubstChars, false },
        .{ "toUCallback", toUCallbackMethod, false },
        .{ "transcode", transcode, true },
    };
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = m[2] });
        try vm.native_fns.put(a, class_name ++ "::" ++ m[0], php_intl.plain(m[1]));
    }
    try vm.classes.put(a, class_name, def);
}
