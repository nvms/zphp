// php's ext/intl/transliterator/transliterator_methods.cpp: the
// transliterator_* functions and the Transliterator methods they back
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const tc = @import("transliterator_class.zig");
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

// create_transliterator: a new Transliterator, or null with the global
// error set (and an exception pending for a bad direction)
fn createTransliterator(ctx: *NativeContext, call: Call, str_id: []const u8, direction: i64) RuntimeError!?*PhpObject {
    intl_error.reset(ctx.vm, null);
    if (direction != tc.FORWARD and direction != tc.REVERSE) {
        return call.argumentError("ValueError", 2, "must be either Transliterator::FORWARD or Transliterator::REVERSE", .{});
    }
    const obj = try ctx.createObject(tc.class_name);
    // zval_ptr_dtor(object) on every failure
    if (try openById(ctx, obj, str_id, direction)) return obj;
    ctx.vm.discardOrphan(.{ .object = obj });
    return null;
}

fn openById(ctx: *NativeContext, obj: *PhpObject, str_id: []const u8, direction: i64) RuntimeError!bool {
    const to = try tc.fetchNoCheck(ctx.vm, obj);
    const ustr_id = (try intl_convert.utf8ToUtf16(ctx.allocator, str_id, &to.err.code)) orelse {
        intl_error.setCode(ctx.vm, null, to.err.code);
        try intl_error.setCustomMsg(ctx.vm, null, "String conversion of id to UTF-16 failed");
        return false;
    };
    var parse_error: icu.UParseError = std.mem.zeroes(icu.UParseError);
    const utrans = icu.zphp_icu_utrans_openU(ustr_id.ptr, @intCast(ustr_id.len), @intCast(direction), null, -1, &parse_error, &to.err.code);
    intl_convert.freeUtf16(ctx.allocator, ustr_id);
    if (icu.failure(to.err.code)) {
        intl_error.setCode(ctx.vm, null, to.err.code);
        const msg = try std.fmt.allocPrint(ctx.allocator, "unable to open ICU transliterator with id \"{s}\"", .{cstr(str_id)});
        defer ctx.allocator.free(msg);
        try intl_error.setCustomMsg(ctx.vm, null, msg);
        return false;
    }
    if (!try tc.objectConstruct(ctx, obj, utrans.?, &to.err.code) or icu.failure(to.err.code)) {
        intl_error.setCode(ctx.vm, null, to.err.code);
        try intl_error.setCustomMsg(ctx.vm, null, "internal constructor call failed");
        return false;
    }
    return true;
}

// a %s of a C string stops at its first NUL
fn cstr(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, 0) orelse s.len];
}

fn create(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str_id = try call.str(0);
    const direction: i64 = if (call.has(1)) try call.long(1) else tc.FORWARD;
    const obj = (try createTransliterator(ctx, call, str_id, direction)) orelse return NativeResult.scalar(.null);
    return NativeResult.borrowed(.{ .object = obj });
}

fn createFromRules(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str_rules = try call.str(0);
    const direction: i64 = if (call.has(1)) try call.long(1) else tc.FORWARD;
    if (direction != tc.FORWARD and direction != tc.REVERSE) {
        return call.argumentError("ValueError", 2, "must be either Transliterator::FORWARD or Transliterator::REVERSE", .{});
    }
    const obj = try ctx.createObject(tc.class_name);
    if (try openFromRules(ctx, obj, str_rules, direction)) return NativeResult.borrowed(.{ .object = obj });
    ctx.vm.discardOrphan(.{ .object = obj });
    return NativeResult.scalar(.null);
}

fn openFromRules(ctx: *NativeContext, obj: *PhpObject, str_rules: []const u8, direction: i64) RuntimeError!bool {
    const to = try tc.fetchNoCheck(ctx.vm, obj);
    const ustr_rules = (try intl_convert.utf8ToUtf16(ctx.allocator, str_rules, &to.err.code)) orelse {
        _ = try intl_data.methodCheckStatus(ctx.vm, &to.err, "String conversion of rules to UTF-16 failed");
        return false;
    };
    // "RulesTransPHP"
    const id = [_]u16{ 'R', 'u', 'l', 'e', 's', 'T', 'r', 'a', 'n', 's', 'P', 'H', 'P' };
    var parse_error: icu.UParseError = std.mem.zeroes(icu.UParseError);
    const utrans = icu.zphp_icu_utrans_openU(&id, id.len, @intCast(direction), ustr_rules.ptr, @intCast(ustr_rules.len), &parse_error, &to.err.code);
    intl_convert.freeUtf16(ctx.allocator, ustr_rules);
    intl_error.setCode(ctx.vm, null, to.err.code);
    if (icu.failure(to.err.code)) {
        const pe = try intl_data.parseErrorToString(ctx.allocator, &parse_error);
        defer ctx.allocator.free(pe);
        const msg = try std.fmt.allocPrint(ctx.allocator, "unable to create ICU transliterator from rules ({s})", .{pe});
        defer ctx.allocator.free(msg);
        try intl_error.errorsSetCustomMsg(ctx.vm, &to.err, msg);
        return false;
    }
    _ = try tc.objectConstruct(ctx, obj, utrans.?, &to.err.code);
    return intl_data.methodCheckStatus(ctx.vm, &to.err, "internal constructor call failed");
}

fn createInverse(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const orig_obj = try call.object(tc.class_name);
    const to_orig = try tc.fetch(ctx, orig_obj);
    const obj = try ctx.createObject(tc.class_name);
    const to = try tc.fetchNoCheck(ctx.vm, obj);
    const utrans = icu.zphp_icu_utrans_openInverse(to_orig.utrans.?, &to.err.code);
    if (try intl_data.methodCheckStatus(ctx.vm, &to.err, "could not create inverse ICU transliterator")) {
        _ = try tc.objectConstruct(ctx, obj, utrans.?, &to.err.code);
        if (try intl_data.methodCheckStatus(ctx.vm, &to.err, "internal constructor call failed")) return NativeResult.borrowed(.{ .object = obj });
    }
    ctx.vm.discardOrphan(.{ .object = obj });
    return NativeResult.scalar(.null);
}

fn listIDs(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const en = icu.zphp_icu_utrans_openIDs(&status);
    if (!try intl_data.checkStatus(ctx.vm, status, "Failed to obtain registered transliterators")) return php_intl.boolResult(false);
    defer icu.zphp_icu_uenum_close(en.?);
    _ = icu.zphp_icu_uenum_count(en.?, &status);
    if (icu.failure(status)) status = icu.U_ZERO_ERROR;
    const arr = try ctx.createArray();
    while (true) {
        var len: i32 = 0;
        const elem = icu.zphp_icu_uenum_unext(en.?, &len, &status) orelse break;
        const el = (try intl_convert.utf16ToUtf8(ctx.allocator, elem[0..@intCast(len)], &status)) orelse break;
        defer ctx.allocator.free(el);
        try arr.appendCopiedString(ctx.allocator, el);
    }
    intl_error.setCode(ctx.vm, null, status);
    if (icu.failure(status)) {
        try intl_error.setCustomMsg(ctx.vm, null, "Failed to build array of registered transliterators");
        return php_intl.boolResult(false);
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn transliterate(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const is_method = call.has_this and php_intl.thisObject(ctx) != null;
    var obj: *PhpObject = undefined;
    var str: []const u8 = undefined;
    var start: i64 = 0;
    var limit: i64 = -1;
    var tmp_object: ?*PhpObject = null;
    if (!is_method) {
        // the procedural form takes a transliterator or an id
        call.base = 1;
        const arg1 = call.args[0];
        const arg1_obj: ?*PhpObject = if (arg1 == .object and ctx.vm.isInstanceOf(arg1.object.class_name, tc.class_name)) arg1.object else null;
        const arg1_str: ?[]const u8 = if (arg1_obj == null) try call.zpp().strAs(0, call.paramName(0), "Transliterator|string") else null;
        str = try call.str(0);
        if (call.has(1)) start = try call.long(1);
        if (call.has(2)) limit = try call.long(2);
        if (arg1_str) |id| {
            tmp_object = (try createTransliterator(ctx, call, id, tc.FORWARD)) orelse {
                if (ctx.vm.pending_exception == null) {
                    const message = try intl_error.globalMessage(ctx.vm, ctx.allocator);
                    defer ctx.allocator.free(message);
                    try php_intl.docrefWarning(ctx, "Could not create transliterator with ID \"{s}\" ({s})", .{ cstr(id), message });
                }
                return php_intl.boolResult(false);
            };
            obj = tmp_object.?;
        } else obj = arg1_obj.?;
    }
    // the transliterator made from an id goes with the call
    defer if (tmp_object) |t| ctx.vm.discardOrphan(.{ .object = t });
    if (is_method) {
        obj = php_intl.thisObject(ctx).?;
        str = try call.str(0);
        if (call.has(1)) start = try call.long(1);
        if (call.has(2)) limit = try call.long(2);
    }
    // positions as php numbers them: the procedural form's object is #1
    const shift: usize = if (is_method) 0 else 1;
    if (limit < -1) return call.argumentError("ValueError", 3 + shift, "must be greater than or equal to -1", .{});
    if (start < 0) return call.argumentError("ValueError", 2 + shift, "must be greater than or equal to 0", .{});
    if (limit != -1 and start > limit) return call.argumentError("ValueError", 2 + shift, "must be less than or equal to argument #{d} ($end)", .{3 + shift});
    const to = try tc.fetch(ctx, obj);
    const a = ctx.allocator;
    const ustr = (try intl_convert.utf8ToUtf16(a, str, &to.err.code)) orelse {
        _ = try intl_data.methodCheckStatus(ctx.vm, &to.err, "String conversion of string to UTF-16 failed");
        return php_intl.boolResult(false);
    };
    defer intl_convert.freeUtf16(a, ustr);
    const ustr_len: i64 = @intCast(ustr.len);
    if (start > ustr_len or (limit != -1 and limit > ustr_len)) {
        const msg = try std.fmt.allocPrint(a, "Neither \"start\" nor the \"end\" arguments can exceed the number of UTF-16 code units (in this case, {d})", .{ustr_len});
        defer a.free(msg);
        try intl_error.errorsSet(ctx.vm, &to.err, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
        return php_intl.boolResult(false);
    }
    var uresult = try a.alloc(u16, ustr.len + 1);
    defer a.free(uresult);
    var capacity: i32 = @intCast(ustr.len + 1);
    var uresult_len: i32 = 0;
    while (true) {
        var temp_limit: i32 = if (limit == -1) @intCast(ustr.len) else @intCast(limit);
        @memcpy(uresult[0..ustr.len], ustr);
        uresult_len = @intCast(ustr.len);
        icu.zphp_icu_utrans_transUChars(to.utrans.?, uresult.ptr, &uresult_len, capacity, @intCast(start), &temp_limit, &to.err.code);
        if (to.err.code == icu.U_BUFFER_OVERFLOW_ERROR) {
            a.free(uresult);
            uresult = try a.alloc(u16, @as(usize, @intCast(uresult_len)) + 1);
            capacity = uresult_len + 1;
            intl_error.reset(ctx.vm, &to.err);
        } else if (to.err.code == icu.U_STRING_NOT_TERMINATED_WARNING) {
            intl_error.reset(ctx.vm, &to.err);
            break;
        } else if (icu.failure(to.err.code)) {
            intl_error.setCode(ctx.vm, null, to.err.code);
            try intl_error.errorsSetCustomMsg(ctx.vm, &to.err, "transliteration failed");
            return php_intl.boolResult(false);
        } else break;
    }
    return intl_data.retvalUtf8(ctx, &to.err, uresult[0..@intCast(uresult_len)]);
}

fn construct(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return php_intl.throwError(ctx, "Exception", "An object of this type cannot be created with the new operator.", .{});
}

fn getErrorCode(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(tc.class_name);
    const to = try tc.peek(ctx.vm, obj);
    return php_intl.longResult(to.err.code);
}

fn getErrorMessage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    var call = Call.init(ctx, args);
    const obj = try call.object(tc.class_name);
    const to = try tc.peek(ctx.vm, obj);
    return php_intl.ownedStringResult(ctx, try intl_error.getMessage(ctx.allocator, &to.err));
}

// every function starts with TRANSLITERATOR_METHOD_INIT_VARS, which resets
// the global error
fn reset(comptime f: php_intl.NativeFn) php_intl.NativeFn {
    return php_intl.withErrorReset(f);
}

const Method = struct { []const u8, []const u8, php_intl.NativeFn, bool };

const methods = [_]Method{
    .{ "create", "transliterator_create", reset(create), true },
    .{ "createFromRules", "transliterator_create_from_rules", reset(createFromRules), true },
    .{ "createInverse", "transliterator_create_inverse", reset(createInverse), false },
    .{ "listIDs", "transliterator_list_ids", reset(listIDs), true },
    .{ "transliterate", "transliterator_transliterate", reset(transliterate), false },
    .{ "getErrorCode", "transliterator_get_error_code", reset(getErrorCode), false },
    .{ "getErrorMessage", "transliterator_get_error_message", reset(getErrorMessage), false },
};

pub const entries = blk: {
    var list: [methods.len]php_intl.Entry = undefined;
    for (methods, 0..) |m, i| list[i] = .{ m[1], m[2] };
    break :blk list;
};

pub fn registerMethods(vm: *VM, a: Allocator, def: *ClassDef) !void {
    try def.addMethod(a, .{ .name = "__construct", .arity = 0, .visibility = .private, .is_final = true });
    try vm.native_fns.put(a, tc.class_name ++ "::__construct", php_intl.plain(construct));
    inline for (methods) |m| {
        try def.addMethod(a, .{ .name = m[0], .arity = 0, .is_static = m[3] });
        try vm.native_fns.put(a, tc.class_name ++ "::" ++ m[0], m[2]);
    }
}
