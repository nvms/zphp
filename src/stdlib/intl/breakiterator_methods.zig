// php's ext/intl/breakiterator/breakiterator_methods.cpp: the
// IntlBreakIterator methods
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_data = @import("intl_data.zig");
const bc = @import("breakiterator_class.zig");
const cpi = @import("codepointiterator_internal.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

// IntlPartsIterator's key types
pub const PARTS_ITERATOR_KEY_SEQUENTIAL = 0;
pub const PARTS_ITERATOR_KEY_LEFT = 1;
pub const PARTS_ITERATOR_KEY_RIGHT = 2;

fn this(ctx: *NativeContext) RuntimeError!*PhpObject {
    return php_intl.thisObject(ctx) orelse error.RuntimeError;
}

fn construct(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return php_intl.throwError(ctx, "Exception", "An object of this type cannot be created with the new operator", .{});
}

// _breakiter_factory
fn factory(ctx: *NativeContext, args: []const Value, t: i32) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_arg = if (call.has(0)) try call.strOrNull(0) else null;
    const locale: [:0]const u8 = if (locale_arg) |l| try ctx.vm.transientZ(l) else try php_intl.localeGetDefault(ctx.vm);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const biter = icu.zphp_icu_ubrk_open(t, locale.ptr, &status);
    intl_error.setCode(ctx.vm, null, status);
    if (icu.failure(status)) {
        if (biter) |b| icu.zphp_icu_ubrk_close(b);
        try intl_error.setCustomMsg(ctx.vm, null, "error creating BreakIterator");
        return NativeResult.scalar(.null);
    }
    return NativeResult.borrowed(.{ .object = try bc.objectCreate(ctx, .{ .icu = biter.? }) });
}

fn createWordInstance(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return factory(ctx, args, icu.UBRK_WORD);
}

fn createLineInstance(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return factory(ctx, args, icu.UBRK_LINE);
}

fn createCharacterInstance(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return factory(ctx, args, icu.UBRK_CHARACTER);
}

fn createSentenceInstance(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return factory(ctx, args, icu.UBRK_SENTENCE);
}

fn createTitleInstance(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return factory(ctx, args, icu.UBRK_TITLE);
}

fn createCodePointInstance(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const c = try ctx.vm.allocator.create(cpi.CodePointIterator);
    c.* = .{};
    return NativeResult.borrowed(.{ .object = try bc.objectCreate(ctx, .{ .codepoint = c }) });
}

fn getText(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const bio = try bc.fetch(ctx, try this(ctx));
    const t = bio.text orelse return NativeResult.scalar(.null);
    return NativeResult.shareString(t);
}

fn setText(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const text = try call.str(0);
    const arg = call.arg(0);
    const bio = try bc.fetch(ctx, try this(ctx));
    // the bytes ICU's UText reads stay held by the object
    const held: Value.String = if (arg == .string and arg.string.owner != null) blk: {
        arg.string.retain();
        break :blk arg.string;
    } else try Value.String.create(bio.a, text);
    switch (bio.biter.?) {
        .icu => |b| {
            const bytes = held.bytes();
            const ut = icu.zphp_icu_utext_openUTF8(bytes.ptr, @intCast(bytes.len), &bio.err.code);
            if (!try intl_data.methodCheckStatus(ctx.vm, &bio.err, "error opening UText")) {
                held.release();
                return php_intl.boolResult(false);
            }
            icu.zphp_icu_ubrk_setUText(b, ut.?, &bio.err.code);
            // ICU shallow-clones the UText
            icu.zphp_icu_utext_close(ut.?);
            if (!try intl_data.methodCheckStatus(ctx.vm, &bio.err, "error calling BreakIterator::setText()")) {
                held.release();
                return php_intl.boolResult(false);
            }
        },
        .codepoint => |c| c.setText(held.bytes()),
    }
    if (bio.text) |old| old.release();
    bio.text = held;
    return php_intl.boolResult(true);
}

// _breakiter_no_args_ret_int32
fn noArgs(ctx: *NativeContext, comptime op: enum { first, last, previous, next, current }) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const bio = try bc.fetch(ctx, try this(ctx));
    const b = bio.biter.?;
    const res = switch (op) {
        .first => b.first(),
        .last => b.last(),
        .previous => b.previous(),
        .next => b.next(),
        .current => b.current(),
    };
    return php_intl.longResult(res);
}

// _breakiter_int32_ret_int32
fn int32Arg(ctx: *NativeContext, args: []const Value, comptime op: enum { next, following, preceding }) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const arg = try call.long(0);
    const bio = try bc.fetch(ctx, try this(ctx));
    if (arg < std.math.minInt(i32) or arg > std.math.maxInt(i32)) {
        return call.argumentError("ValueError", 1, "must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
    }
    const b = bio.biter.?;
    const n: i32 = @intCast(arg);
    return php_intl.longResult(switch (op) {
        .next => b.nextN(n),
        .following => b.following(n),
        .preceding => b.preceding(n),
    });
}

fn first(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return noArgs(ctx, .first);
}

fn last(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return noArgs(ctx, .last);
}

fn previous(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return noArgs(ctx, .previous);
}

fn next(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    if (!call.has(0) or call.arg(0) == .null) return noArgs(ctx, .next);
    return int32Arg(ctx, args, .next);
}

fn current(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return noArgs(ctx, .current);
}

fn following(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return int32Arg(ctx, args, .following);
}

fn preceding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return int32Arg(ctx, args, .preceding);
}

fn isBoundary(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const offset = try call.long(0);
    if (offset < std.math.minInt(i32) or offset > std.math.maxInt(i32)) {
        return call.argumentError("ValueError", 1, "must be between {d} and {d}", .{ std.math.minInt(i32), std.math.maxInt(i32) });
    }
    const bio = try bc.fetch(ctx, try this(ctx));
    return php_intl.boolResult(bio.biter.?.isBoundary(@intCast(offset)));
}

fn getLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const locale_type = try call.long(0);
    if (locale_type != icu.ULOC_ACTUAL_LOCALE and locale_type != icu.ULOC_VALID_LOCALE) {
        return call.argumentError("ValueError", 1, "must be either Locale::ACTUAL_LOCALE or Locale::VALID_LOCALE", .{});
    }
    const bio = try bc.fetch(ctx, try this(ctx));
    var buf: [icu.ULOC_FULLNAME_CAPACITY + 1]u8 = undefined;
    const name = bio.biter.?.locale(@intCast(locale_type), &buf, &bio.err.code);
    if (!try intl_data.methodCheckStatus(ctx.vm, &bio.err, "Call to ICU method has failed")) return php_intl.boolResult(false);
    return php_intl.stringResult(ctx, name);
}

fn getPartsIterator(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const key_type: i64 = if (call.has(0)) try call.long(0) else PARTS_ITERATOR_KEY_SEQUENTIAL;
    if (key_type != PARTS_ITERATOR_KEY_SEQUENTIAL and key_type != PARTS_ITERATOR_KEY_LEFT and key_type != PARTS_ITERATOR_KEY_RIGHT) {
        return call.argumentError("ValueError", 1, "must be one of IntlPartsIterator::KEY_SEQUENTIAL, IntlPartsIterator::KEY_LEFT, or IntlPartsIterator::KEY_RIGHT", .{});
    }
    const obj = try this(ctx);
    _ = try bc.fetch(ctx, obj);
    return NativeResult.borrowed(.{ .object = try @import("breakiterator_iterators.zig").partsIterator(ctx, obj, @intCast(key_type)) });
}

fn getErrorCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const bio = try bc.peek(ctx.vm, try this(ctx));
    return php_intl.longResult(bio.err.code);
}

fn getErrorMessage(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const bio = try bc.peek(ctx.vm, try this(ctx));
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &bio.err));
}

fn getIterator(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = try this(ctx);
    // zend_create_internal_iterator_zval: get_iterator, held by an
    // InternalIterator
    const it = try @import("../spl_fixedarray.zig").internalIterator(ctx, obj);
    try @import("breakiterator_iterators.zig").funcs.init(ctx, obj, it);
    return NativeResult.borrowed(.{ .object = it });
}

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    try def.addMethod(a, .{ .name = "__construct", .arity = 0, .visibility = .private });
    try vm.native_fns.put(a, bc.class_name ++ "::__construct", php_intl.plain(construct));
    const methods = .{
        .{ "createCharacterInstance", createCharacterInstance, true },
        .{ "createCodePointInstance", createCodePointInstance, true },
        .{ "createLineInstance", createLineInstance, true },
        .{ "createSentenceInstance", createSentenceInstance, true },
        .{ "createTitleInstance", createTitleInstance, true },
        .{ "createWordInstance", createWordInstance, true },
        .{ "current", current, false },
        .{ "first", first, false },
        .{ "following", following, false },
        .{ "getErrorCode", getErrorCode, false },
        .{ "getErrorMessage", getErrorMessage, false },
        .{ "getLocale", getLocale, false },
        .{ "getPartsIterator", getPartsIterator, false },
        .{ "getText", getText, false },
        .{ "isBoundary", isBoundary, false },
        .{ "last", last, false },
        .{ "next", next, false },
        .{ "preceding", preceding, false },
        .{ "previous", previous, false },
        .{ "setText", setText, false },
        .{ "getIterator", getIterator, false },
    };
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = m[2] });
        try vm.native_fns.put(a, bc.class_name ++ "::" ++ m[0], php_intl.plain(m[1]));
    }
}
