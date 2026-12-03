// php's ext/intl/breakiterator/rulebasedbreakiterator_methods.cpp:
// IntlRuleBasedBreakIterator, from source or compiled rules
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const bc = @import("breakiterator_class.zig");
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

fn this(ctx: *NativeContext) RuntimeError!*PhpObject {
    return php_intl.thisObject(ctx) orelse error.RuntimeError;
}

// the object's ICU iterator (only rule based ones get this class)
fn fetchRbbi(ctx: *NativeContext) RuntimeError!struct { bio: *bc.BreakIteratorObject, rbbi: *icu.UBreakIterator } {
    intl_error.reset(ctx.vm, null);
    const bio = try bc.fetch(ctx, try this(ctx));
    return switch (bio.biter.?) {
        .icu => |b| .{ .bio = bio, .rbbi = b },
        .codepoint => error.RuntimeError,
    };
}

fn construct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const rules = try call.str(0);
    const rules_val = call.arg(0);
    const compiled = if (call.has(1)) try call.boolean(1) else false;
    const obj = try this(ctx);
    const bio = try bc.fetchNoCheck(ctx.vm, obj);
    if (bio.biter != null) return php_intl.throwError(ctx, "Error", "IntlRuleBasedBreakIterator object is already constructed", .{});
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    if (!compiled) {
        const rules_str = (try intl_convert.utf8ToUtf16(ctx.allocator, rules, &status)) orelse {
            try intl_error.throwException(ctx.vm, "IntlRuleBasedBreakIterator::__construct(): rules were not a valid UTF-8 string");
            return error.RuntimeError;
        };
        defer intl_convert.freeUtf16(ctx.allocator, rules_str);
        var parse_error: icu.UParseError = std.mem.zeroes(icu.UParseError);
        const rbbi = icu.zphp_icu_ubrk_openRules(rules_str.ptr, @intCast(rules_str.len), &parse_error, &status);
        intl_error.setCode(ctx.vm, null, status);
        if (icu.failure(status)) {
            if (rbbi) |r| icu.zphp_icu_ubrk_close(r);
            const pe = try intl_data.parseErrorToString(ctx.allocator, &parse_error);
            defer ctx.allocator.free(pe);
            const msg = try std.fmt.allocPrint(ctx.allocator, "IntlRuleBasedBreakIterator::__construct(): unable to create RuleBasedBreakIterator from rules ({s})", .{pe});
            defer ctx.allocator.free(msg);
            try intl_error.throwException(ctx.vm, msg);
            return error.RuntimeError;
        }
        bc.objectConstruct(bio, .{ .icu = rbbi.? });
    } else {
        // ICU reads compiled rules in place: the object holds them
        const held: Value.String = if (rules_val == .string and rules_val.string.owner != null) blk: {
            rules_val.string.retain();
            break :blk rules_val.string;
        } else try Value.String.create(bio.a, rules);
        const bytes = held.bytes();
        const rbbi = icu.zphp_icu_ubrk_openBinaryRules(bytes.ptr, @intCast(bytes.len), &status);
        if (icu.failure(status)) {
            if (rbbi) |r| icu.zphp_icu_ubrk_close(r);
            held.release();
            try intl_error.throwException(ctx.vm, "IntlRuleBasedBreakIterator::__construct(): unable to create instance from compiled rules");
            return error.RuntimeError;
        }
        bc.objectConstruct(bio, .{ .icu = rbbi.? });
        bio.compiled_rules = held;
    }
    return NativeResult.scalar(.null);
}

fn getRules(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const r = try fetchRbbi(ctx);
    const rules = icu.zphp_brkx_get_rules(r.rbbi);
    const u8str = (try intl_data.takeUstrUtf8(ctx.allocator, rules, &r.bio.err.code)) orelse {
        try intl_error.errorsSet(ctx.vm, &r.bio.err, r.bio.err.code, "Error converting result to UTF-8 string");
        return php_intl.boolResult(false);
    };
    return php_intl.ownedStringResult(ctx, u8str);
}

fn getRuleStatus(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const r = try fetchRbbi(ctx);
    return php_intl.longResult(icu.zphp_icu_ubrk_getRuleStatus(r.rbbi));
}

fn getRuleStatusVec(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const r = try fetchRbbi(ctx);
    const num_rules = icu.zphp_icu_ubrk_getRuleStatusVec(r.rbbi, null, 0, &r.bio.err.code);
    r.bio.err.code = icu.U_ZERO_ERROR;
    const rules = try ctx.allocator.alloc(i32, @intCast(@max(num_rules, 0)));
    defer ctx.allocator.free(rules);
    const n = icu.zphp_icu_ubrk_getRuleStatusVec(r.rbbi, rules.ptr, num_rules, &r.bio.err.code);
    if (icu.failure(r.bio.err.code)) {
        try intl_error.errorsSet(ctx.vm, &r.bio.err, r.bio.err.code, "failed obtaining the status values");
        return php_intl.boolResult(false);
    }
    const arr = try ctx.createArray();
    for (rules[0..@intCast(n)]) |v| try arr.append(ctx.allocator, .{ .int = v });
    return NativeResult.borrowed(.{ .array = arr });
}

fn getBinaryRules(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const r = try fetchRbbi(ctx);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const len = icu.zphp_icu_ubrk_getBinaryRules(r.rbbi, null, 0, &status);
    if (len > std.math.maxInt(i32) - 1) {
        try intl_error.errorsSet(ctx.vm, &r.bio.err, r.bio.err.code, "the rules are too large");
        return php_intl.boolResult(false);
    }
    const buf = try ctx.allocator.alloc(u8, @intCast(@max(len, 0)));
    status = icu.U_ZERO_ERROR;
    _ = icu.zphp_icu_ubrk_getBinaryRules(r.rbbi, buf.ptr, len, &status);
    return php_intl.ownedStringResult(ctx, buf);
}

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    const methods = .{
        .{ "__construct", construct },
        .{ "getBinaryRules", getBinaryRules },
        .{ "getRules", getRules },
        .{ "getRuleStatus", getRuleStatus },
        .{ "getRuleStatusVec", getRuleStatusVec },
    };
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0 });
        try vm.native_fns.put(a, bc.rbbi_class_name ++ "::" ++ m[0], php_intl.plain(m[1]));
    }
}
