// php's ext/intl/msgformat/msgformat.cpp, msgformat_attr.cpp,
// msgformat_format.cpp and msgformat_parse.cpp: MessageFormatter and the
// msgfmt_* functions
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const mf_class = @import("msgformat_class.zig");
const helpers = @import("msgformat_helpers.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;
const MessageFormatObject = mf_class.MessageFormatObject;
const CLASS = mf_class.class_name;

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

// the pattern's UTF-16 form, null for an empty pattern; false when it isn't
// UTF-8 (status says why)
const Pattern = union(enum) { none, units: []u16, invalid };

fn convertPattern(ctx: *NativeContext, pattern: []const u8, status: *icu.UErrorCode) RuntimeError!Pattern {
    if (pattern.len == 0) return .none;
    const u = (try intl_convert.utf8ToUtf16(ctx.allocator, pattern, status)) orelse return .invalid;
    return .{ .units = u };
}

fn freePattern(ctx: *NativeContext, p: Pattern) void {
    if (p == .units) intl_convert.freeUtf16(ctx.allocator, p.units);
}

fn openFormat(locale: [:0]const u8, p: Pattern, pe: ?*icu.UParseError, status: *icu.UErrorCode) ?*icu.UMessageFormat {
    const ptr: ?[*]const u16 = if (p == .units) p.units.ptr else null;
    const len: i32 = if (p == .units) @intCast(p.units.len) else 0;
    return icu.zphp_mf_open(ptr, len, locale.ptr, pe, status);
}

// "pattern syntax error (...)"
fn syntaxErrorMessage(ctx: *NativeContext, pe: *const icu.UParseError) RuntimeError![]u8 {
    const detail = try intl_data.parseErrorToString(ctx.allocator, pe);
    defer ctx.allocator.free(detail);
    return std.fmt.allocPrint(ctx.allocator, "pattern syntax error ({s})", .{detail});
}

// msgfmt_ctor: false when it failed
fn ctor(ctx: *NativeContext, args: []const Value, obj: *PhpObject) RuntimeError!bool {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_arg = try call.str(0);
    const pattern = try call.str(1);
    if (!try intl_data.checkLocaleLen(ctx, locale_arg.len)) return false;
    const mfo = try mf_class.fetch(ctx.vm, obj);
    const spattern = try convertPattern(ctx, pattern, &mfo.err.code);
    defer freePattern(ctx, spattern);
    if (spattern == .invalid) {
        _ = try intl_data.methodCheckStatus(ctx.vm, &mfo.err, "error converting pattern to UTF-16");
        return false;
    }
    const locale: [:0]const u8 = if (locale_arg.len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(locale_arg);
    if (mfo.orig_format != null) mfo.free();
    mfo.orig_format = try mfo.a.dupe(u8, pattern);
    var pe: icu.UParseError = .{};
    mfo.umsgf = openFormat(locale, spattern, &pe, &mfo.err.code);
    if (mfo.err.code == icu.U_PATTERN_SYNTAX_ERROR) {
        const msg = try syntaxErrorMessage(ctx, &pe);
        defer ctx.allocator.free(msg);
        intl_error.setCode(ctx.vm, null, mfo.err.code);
        try intl_error.errorsSetCustomMsg(ctx.vm, &mfo.err, msg);
        return false;
    }
    return intl_data.methodCheckStatus(ctx.vm, &mfo.err, "message formatter creation failed");
}

fn create(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = try ctx.createObject(CLASS);
    if (!try ctor(ctx, args, obj)) {
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.scalar(.null);
    }
    return NativeResult.borrowed(.{ .object = obj });
}

fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = php_intl.thisObject(ctx) orelse return error.RuntimeError;
    const saved = try php_intl.overrideForConstructor(ctx.vm);
    defer php_intl.restoreOverride(ctx.vm, saved);
    _ = try ctor(ctx, args, obj);
    return NativeResult.scalar(.null);
}

fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const mfo = try mf_class.peek(ctx.vm, try call.object(CLASS));
    return php_intl.longResult(mfo.err.code);
}

fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const mfo = try mf_class.peek(ctx.vm, try call.object(CLASS));
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &mfo.err));
}

// ---------------------------------------------------------------- msgformat_attr.cpp

fn fetchThis(ctx: *NativeContext, args: []const Value) RuntimeError!struct { Call, *PhpObject } {
    var call = Call.init(ctx, args);
    const obj = try call.object(CLASS);
    return .{ call, obj };
}

fn getPattern(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const obj = try fetchThis(ctx, args);
    const mfo = try mf_class.fetchConstructed(ctx, obj);
    if (mfo.orig_format) |o| return php_intl.stringResult(ctx, o);
    return falseResult();
}

fn setPattern(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const value = try call.str(0);
    const mfo = try mf_class.fetchConstructed(ctx, obj);
    const spattern = (try intl_convert.utf8ToUtf16(ctx.allocator, value, &mfo.err.code)) orelse {
        _ = try intl_data.methodCheckStatus(ctx.vm, &mfo.err, "Error converting pattern to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, spattern);
    intl_error.setCode(ctx.vm, null, mfo.err.code);
    var pe: icu.UParseError = .{};
    icu.zphp_mf_apply_pattern(mfo.umsgf.?, spattern.ptr, @intCast(spattern.len), &pe, &mfo.err.code);
    if (icu.failure(mfo.err.code)) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Error setting symbol value at line {d}, offset {d}", .{ pe.line, pe.offset });
        defer ctx.allocator.free(msg);
        try intl_error.errorsSetCustomMsg(ctx.vm, &mfo.err, msg);
        return falseResult();
    }
    if (mfo.orig_format) |o| mfo.a.free(o);
    mfo.orig_format = try mfo.a.dupe(u8, value);
    // the cached argument types belong to the old pattern
    mfo.dropArgTypes();
    return php_intl.boolResult(true);
}

fn getLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    _, const obj = try fetchThis(ctx, args);
    const mfo = try mf_class.fetchConstructed(ctx, obj);
    return php_intl.stringResult(ctx, std.mem.span(icu.zphp_mf_get_locale(mfo.umsgf.?)));
}

// ---------------------------------------------------------------- msgformat_format.cpp

// msgfmt_do_format
fn doFormat(ctx: *NativeContext, mfo: *MessageFormatObject, args: *PhpArray) RuntimeError!NativeResult {
    const formatted = (try helpers.formatHelper(ctx, mfo, args)) orelse return falseResult();
    defer ctx.allocator.free(formatted);
    if (icu.failure(mfo.err.code)) return falseResult();
    return intl_data.retvalUtf8(ctx, &mfo.err, formatted);
}

fn format(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const values = try call.array(0);
    const mfo = try mf_class.fetchConstructed(ctx, obj);
    return doFormat(ctx, mfo, values);
}

// a formatter that lives for one call
fn tempFormatter(ctx: *NativeContext) MessageFormatObject {
    return .{ .a = ctx.vm.allocator };
}

fn formatMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const slocale = try call.str(0);
    const pattern = try call.str(1);
    const values = try call.array(2);
    if (!try intl_data.checkLocaleLen(ctx, slocale.len)) return NativeResult.scalar(.null);
    var mf = tempFormatter(ctx);
    defer mf.free();
    const mfo = &mf;
    const spattern = try convertPattern(ctx, pattern, &mfo.err.code);
    defer freePattern(ctx, spattern);
    if (spattern == .invalid) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "error converting pattern to UTF-16");
        return falseResult();
    }
    const locale: [:0]const u8 = if (slocale.len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(slocale);
    var pe: icu.UParseError = .{};
    mfo.umsgf = openFormat(locale, spattern, &pe, &mfo.err.code);
    if (icu.failure(mfo.err.code)) {
        if (mfo.err.code == icu.U_PATTERN_SYNTAX_ERROR) {
            const msg = try syntaxErrorMessage(ctx, &pe);
            defer ctx.allocator.free(msg);
            intl_error.setCode(ctx.vm, null, mfo.err.code);
            try intl_error.errorsSetCustomMsg(ctx.vm, null, msg);
        } else {
            try intl_error.errorsSetCustomMsg(ctx.vm, null, "Creating message formatter failed");
        }
        return falseResult();
    }
    return doFormat(ctx, mfo, values);
}

// ---------------------------------------------------------------- msgformat_parse.cpp

// msgfmt_do_parse
fn doParse(ctx: *NativeContext, mfo: *MessageFormatObject, source: []const u8) RuntimeError!NativeResult {
    const usource = (try intl_convert.utf8ToUtf16(ctx.allocator, source, &mfo.err.code)) orelse {
        _ = try intl_data.methodCheckStatus(ctx.vm, &mfo.err, "Converting parse string failed");
        return falseResult();
    };
    defer intl_convert.freeUtf16(ctx.allocator, usource);
    intl_error.setCode(ctx.vm, null, mfo.err.code);
    const out = try ctx.createArray();
    helpers.parseHelper(ctx, mfo.umsgf.?, usource, out, &mfo.err.code) catch |e| {
        ctx.vm.releaseUnheldArray(out);
        return e;
    };
    if (!try intl_data.methodCheckStatus(ctx.vm, &mfo.err, "Parsing failed")) {
        ctx.vm.releaseUnheldArray(out);
        return falseResult();
    }
    return NativeResult.borrowed(.{ .array = out });
}

fn parse(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call, const obj = try fetchThis(ctx, args);
    const source = try call.str(0);
    const mfo = try mf_class.fetchConstructed(ctx, obj);
    return doParse(ctx, mfo, source);
}

fn parseMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const slocale = try call.str(0);
    const pattern = try call.str(1);
    const source = try call.str(2);
    if (!try intl_data.checkLocaleLen(ctx, slocale.len)) return NativeResult.scalar(.null);
    var mf = tempFormatter(ctx);
    defer mf.free();
    const mfo = &mf;
    const spattern = try convertPattern(ctx, pattern, &mfo.err.code);
    defer freePattern(ctx, spattern);
    if (spattern == .invalid) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "error converting pattern to UTF-16");
        return falseResult();
    }
    const locale: [:0]const u8 = if (slocale.len == 0) try php_intl.localeGetDefault(ctx.vm) else try ctx.vm.transientZ(slocale);
    mfo.umsgf = openFormat(locale, spattern, null, &mfo.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &mfo.err, "Creating message formatter failed")) return falseResult();
    return doParse(ctx, mfo, source);
}

const reset = php_intl.withErrorReset;
const plain = php_intl.plain;

const Entry = struct { []const u8, ?[]const u8, php_intl.NativeFn, bool };

// method, the function sharing it (null for a method only), implementation,
// static
const methods = [_]Entry{
    .{ "__construct", null, plain(construct), false },
    .{ "create", "msgfmt_create", plain(create), true },
    .{ "format", "msgfmt_format", reset(format), false },
    .{ "formatMessage", "msgfmt_format_message", plain(formatMessage), true },
    .{ "parse", "msgfmt_parse", reset(parse), false },
    .{ "parseMessage", "msgfmt_parse_message", plain(parseMessage), true },
    .{ "setPattern", "msgfmt_set_pattern", reset(setPattern), false },
    .{ "getPattern", "msgfmt_get_pattern", reset(getPattern), false },
    .{ "getLocale", "msgfmt_get_locale", reset(getLocale), false },
    .{ "getErrorCode", "msgfmt_get_error_code", plain(getErrorCode), false },
    .{ "getErrorMessage", "msgfmt_get_error_message", plain(getErrorMessage), false },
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
