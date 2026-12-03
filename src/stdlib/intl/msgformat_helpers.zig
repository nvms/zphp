// php's ext/intl/msgformat/msgformat_helpers.cpp: the argument types a
// pattern declares, the time zone its date subformats take, and the
// conversion of php values to ICU Formattables and back
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const common_date = @import("common_date.zig");
const tz_class = @import("timezone_class.zig");
const mf_class = @import("msgformat_class.zig");
const array_diff = @import("../array_diff.zig");
const array_sort = @import("../array_sort.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const MessageFormatObject = mf_class.MessageFormatObject;
const ArgTypes = mf_class.ArgTypes;

// Formattable::Type
pub const kDate = 0;
pub const kDouble = 1;
pub const kLong = 2;
pub const kString = 3;
pub const kArray = 4;
pub const kInt64 = 5;
pub const kObject = 6;

// UMessagePatternPartType and UMessagePatternArgType
const PART_ARG_START = 5;
const PART_ARG_NUMBER = 7;
const PART_ARG_NAME = 8;
const PART_ARG_TYPE = 9;
const PART_ARG_STYLE = 10;
const ARG_TYPE_NONE = 0;
const ARG_TYPE_SIMPLE = 1;
const ARG_TYPE_CHOICE = 2;
const ARG_TYPE_PLURAL = 3;
const ARG_TYPE_SELECT = 4;
const ARG_TYPE_SELECTORDINAL = 5;

fn unitsBytes(u: []const u16) []const u8 {
    return std.mem.sliceAsBytes(u);
}

// umsg_get_numeric_types
fn getNumericTypes(mfo: *MessageFormatObject) RuntimeError!*ArgTypes {
    if (mfo.arg_types) |t| return t;
    const a = mfo.a;
    const f = mfo.umsgf.?;
    var buf: [64]i32 = undefined;
    const count = icu.zphp_mf_arg_type_list(f, &buf, buf.len);
    var list: []i32 = buf[0..@intCast(@min(count, buf.len))];
    var heap: ?[]i32 = null;
    defer if (heap) |h| a.free(h);
    if (count > buf.len) {
        heap = try a.alloc(i32, @intCast(count));
        _ = icu.zphp_mf_arg_type_list(f, heap.?.ptr, count);
        list = heap.?;
    }
    const types = try a.create(ArgTypes);
    types.* = .{};
    for (list, 0..) |t, i| try types.by_index.put(a, i, t);
    mfo.arg_types = types;
    return types;
}

fn ustrEql(s: *icu.UStr, ascii: []const u8) bool {
    const units = icu.ustrSlice(s);
    if (units.len != ascii.len) return false;
    for (units, ascii) |u, c| if (u != c) return false;
    return true;
}

// umsg_parse_format: null when the pattern declares something php refuses
fn parseFormat(ctx: *NativeContext, mfo: *MessageFormatObject) RuntimeError!?*ArgTypes {
    const err = &mfo.err;
    if (icu.failure(err.code)) return null;
    const f = mfo.umsgf.?;
    if (icu.zphp_mf_uses_named_arguments(f) == 0) return try getNumericTypes(mfo);
    if (mfo.arg_types) |t| return t;
    const a = mfo.a;
    const types = try a.create(ArgTypes);
    types.* = .{};
    var keep = false;
    defer if (!keep) {
        types.deinit(a);
        a.destroy(types);
    };
    const parts_count = icu.zphp_mf_part_count(f);
    var i: i32 = 0;
    while (i < parts_count - 2 and !icu.failure(err.code)) : (i += 1) {
        var ptype: i32 = 0;
        var arg_type: i32 = 0;
        var value: i32 = 0;
        icu.zphp_mf_part(f, i, &ptype, &arg_type, &value);
        if (ptype != PART_ARG_START) continue;
        i += 1;
        var name_type: i32 = 0;
        var name_arg: i32 = 0;
        var name_value: i32 = 0;
        icu.zphp_mf_part(f, i, &name_type, &name_arg, &name_value);
        var stored: *i32 = undefined;
        if (name_type == PART_ARG_NAME) {
            const name = icu.zphp_mf_part_substring(f, i);
            defer icu.zphp_ustr_free(name);
            const key = unitsBytes(icu.ustrSlice(name));
            const gop = try types.by_name.getOrPut(a, key);
            if (!gop.found_existing) {
                gop.key_ptr.* = try a.dupe(u8, key);
                gop.value_ptr.* = kObject;
            }
            stored = gop.value_ptr;
        } else if (name_type == PART_ARG_NUMBER) {
            if (name_value < 0) {
                try intl_error.errorsSet(ctx.vm, err, icu.U_INVALID_FORMAT_ERROR, "Found part with negative number");
                continue;
            }
            const gop = try types.by_index.getOrPut(a, @intCast(name_value));
            if (!gop.found_existing) gop.value_ptr.* = kObject;
            stored = gop.value_ptr;
        } else {
            try intl_error.errorsSet(ctx.vm, err, icu.U_INVALID_FORMAT_ERROR, "Invalid part type encountered");
            continue;
        }

        var t: i32 = kString;
        switch (arg_type) {
            ARG_TYPE_NONE => t = kString,
            ARG_TYPE_SIMPLE => {
                i += 1;
                var type_type: i32 = 0;
                var unused1: i32 = 0;
                var unused2: i32 = 0;
                icu.zphp_mf_part(f, i, &type_type, &unused1, &unused2);
                if (type_type != PART_ARG_TYPE) {
                    try intl_error.errorsSet(ctx.vm, err, icu.U_PARSE_ERROR, "Expected UMSGPAT_PART_TYPE_ARG_TYPE part following UMSGPAT_ARG_TYPE_SIMPLE part");
                    continue;
                }
                const type_string = icu.zphp_mf_part_substring(f, i);
                defer icu.zphp_ustr_free(type_string);
                if (ustrEql(type_string, "number")) {
                    var style_type: i32 = 0;
                    icu.zphp_mf_part(f, i + 1, &style_type, &unused1, &unused2);
                    t = kDouble;
                    if (style_type == PART_ARG_STYLE) {
                        const style = icu.zphp_mf_part_substring(f, i + 1);
                        defer icu.zphp_ustr_free(style);
                        if (ustrEql(style, "integer")) t = kInt64;
                    }
                } else if (ustrEql(type_string, "date") or ustrEql(type_string, "time")) {
                    t = kDate;
                } else if (ustrEql(type_string, "spellout") or ustrEql(type_string, "ordinal") or ustrEql(type_string, "duration")) {
                    t = kDouble;
                }
            },
            ARG_TYPE_PLURAL, ARG_TYPE_CHOICE, ARG_TYPE_SELECTORDINAL => t = kDouble,
            ARG_TYPE_SELECT => t = kString,
            else => t = kString,
        }
        if (stored.* != kObject and stored.* != t) {
            try intl_error.errorsSet(ctx.vm, err, icu.U_ARGUMENT_TYPE_MISMATCH, "Inconsistent types declared for an argument");
            continue;
        }
        stored.* = t;
    }
    if (icu.failure(err.code)) return null;
    keep = true;
    mfo.arg_types = types;
    return types;
}

// umsg_set_timezone: the date subformats take the default time zone, once
fn setTimezone(ctx: *NativeContext, mfo: *MessageFormatObject) RuntimeError!void {
    if (mfo.tz_set) return;
    const err = &mfo.err;
    const f = mfo.umsgf.?;
    const dates = icu.zphp_mf_date_format_count(f);
    if (dates < 0) try intl_error.errorsSet(ctx.vm, err, icu.U_MEMORY_ALLOCATION_ERROR, "Out of memory retrieving subformats");
    if (dates > 0 and !icu.failure(err.code)) {
        if (try tz_class.processArgument(ctx, .none, err, 1)) |used_tz| {
            defer icu.zphp_tz_delete(used_tz);
            icu.zphp_mf_adopt_time_zone(f, used_tz);
        }
    }
    if (!icu.failure(err.code)) mfo.tz_set = true;
}

// a key's UTF-8 form for a message
fn keyText(ctx: *NativeContext, key: []const u16) RuntimeError!?[]u8 {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    return intl_convert.utf16ToUtf8(ctx.allocator, key, &status);
}

// umsg_format_helper: the formatted message (the caller frees it), or null
// with the object's error set
pub fn formatHelper(ctx: *NativeContext, mfo: *MessageFormatObject, args: *PhpArray) RuntimeError!?[]u16 {
    const err = &mfo.err;
    if (icu.failure(err.code)) return null;
    const a = ctx.allocator;
    const arg_count = args.entries.items.len;
    const types = try parseFormat(ctx, mfo);
    try setTimezone(ctx, mfo);

    const fargs = icu.zphp_mf_args_new(@intCast(arg_count));
    defer icu.zphp_mf_args_free(fargs);
    var arg_num: i32 = 0;
    for (args.entries.items) |entry| {
        if (icu.failure(err.code)) break;
        const elem = if (entry.ref) |cell| cell.* else entry.value;
        var key_units: []u16 = &.{};
        var key_owned: ?[]u16 = null;
        defer if (key_owned) |k| intl_convert.freeUtf16(a, k);
        var stored: ?i32 = null;
        switch (entry.key) {
            .int => |num_index| {
                // a negative key reads as too large, unsigned
                if (num_index < 0 or num_index > std.math.maxInt(i32)) {
                    try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Found negative or too large array key");
                    continue;
                }
                var tmp: [16]u8 = undefined;
                const text = std.fmt.bufPrint(&tmp, "{d}", .{num_index}) catch unreachable;
                var st: icu.UErrorCode = icu.U_ZERO_ERROR;
                key_owned = try intl_convert.utf8ToUtf16(a, text, &st);
                key_units = key_owned.?;
                if (types) |t| stored = t.by_index.get(@intCast(num_index));
            },
            .string => |s| {
                key_owned = (try intl_convert.utf8ToUtf16(a, s.bytes(), &err.code)) orelse {
                    const msg = try std.fmt.allocPrint(a, "Invalid UTF-8 data in argument key: '{s}'", .{s.bytes()});
                    defer a.free(msg);
                    try intl_error.errorsSet(ctx.vm, err, err.code, msg);
                    continue;
                };
                key_units = key_owned.?;
                if (types) |t| stored = t.by_name.get(unitsBytes(key_units));
            },
        }
        const idx = arg_num;
        icu.zphp_mf_args_set_name(fargs, idx, key_units.ptr, @intCast(key_units.len));
        const arg_type: i32 = stored orelse kObject;

        if (arg_type != kObject) {
            switch (arg_type) {
                kString => if (!try setString(ctx, mfo, fargs, idx, elem)) continue,
                kDouble => icu.zphp_mf_args_set_double(fargs, idx, try array_sort.toDouble(ctx, elem)),
                kLong => {
                    var t32: i32 = 0;
                    switch (elem) {
                        .float => |d| if (d > std.math.maxInt(i32) or d < std.math.minInt(i32)) {
                            try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Found PHP float with absolute value too large for 32 bit integer argument");
                        } else {
                            t32 = @intFromFloat(d);
                        },
                        .int => |l| if (l > std.math.maxInt(i32) or l < std.math.minInt(i32)) {
                            try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Found PHP integer with absolute value too large for 32 bit integer argument");
                        } else {
                            t32 = @intCast(l);
                        },
                        else => t32 = @truncate(Value.toInt(elem)),
                    }
                    icu.zphp_mf_args_set_long(fargs, idx, t32);
                },
                kInt64 => {
                    var t64: i64 = 0;
                    switch (elem) {
                        .float => |d| if (d > 9.223372036854775807e18 or d < -9.223372036854775808e18) {
                            try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Found PHP float with absolute value too large for 64 bit integer argument");
                        } else {
                            t64 = if (Value.floatFitsInt(d)) @intFromFloat(d) else std.math.minInt(i64);
                        },
                        .int => |l| t64 = l,
                        else => t64 = Value.toInt(elem),
                    }
                    icu.zphp_mf_args_set_int64(fargs, idx, t64);
                },
                kDate => {
                    const dd = try common_date.zvalToMillis(ctx, elem, err);
                    if (icu.failure(err.code)) {
                        if (try keyText(ctx, key_units)) |u8key| {
                            defer a.free(u8key);
                            const msg = try std.fmt.allocPrint(a, "The argument for key '{s}' cannot be used as a date or time", .{u8key});
                            defer a.free(msg);
                            try intl_error.errorsSet(ctx.vm, err, err.code, msg);
                        }
                        continue;
                    }
                    icu.zphp_mf_args_set_date(fargs, idx, dd);
                },
                else => try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, "Found unsupported argument type"),
            }
        } else {
            // an argument the pattern doesn't mention: a number if it is one
            // (or a bool or null), a string for anything else but an array
            switch (elem) {
                .float => |d| icu.zphp_mf_args_set_double(fargs, idx, d),
                .int => |l| icu.zphp_mf_args_set_int64(fargs, idx, l),
                .null, .undef => icu.zphp_mf_args_set_int64(fargs, idx, 0),
                .bool => |b| icu.zphp_mf_args_set_int64(fargs, idx, @intFromBool(b)),
                .string, .object => if (!try setString(ctx, mfo, fargs, idx, elem)) continue,
                else => if (try keyText(ctx, key_units)) |u8key| {
                    defer a.free(u8key);
                    const msg = try std.fmt.allocPrint(a, "No strategy to convert the value given for the argument with key '{s}' is available", .{u8key});
                    defer a.free(msg);
                    try intl_error.errorsSet(ctx.vm, err, icu.U_ILLEGAL_ARGUMENT_ERROR, msg);
                },
            }
        }
        arg_num += 1;
    }
    if (icu.failure(err.code)) return null;

    const result = icu.zphp_mf_format(mfo.umsgf.?, fargs, @intCast(arg_count), &err.code);
    defer icu.zphp_ustr_free(result);
    if (icu.failure(err.code)) {
        try intl_error.errorsSet(ctx.vm, err, err.code, "Call to ICU MessageFormat::format() has failed");
        return null;
    }
    return try a.dupe(u16, icu.ustrSlice(result));
}

// the string_arg path: zval_get_tmp_string, then UTF-16; false when the
// argument was refused (the error is set)
fn setString(ctx: *NativeContext, mfo: *MessageFormatObject, fargs: *icu.MfArgs, idx: i32, elem: Value) RuntimeError!bool {
    const a = ctx.allocator;
    var buf: [128]u8 = undefined;
    const s = try array_diff.tmpString(ctx, elem, &buf);
    defer s.release(ctx);
    const text = (try intl_convert.utf8ToUtf16(a, s.bytes, &mfo.err.code)) orelse {
        const msg = try std.fmt.allocPrint(a, "Invalid UTF-8 data in string argument: '{s}'", .{s.bytes});
        defer a.free(msg);
        try intl_error.errorsSet(ctx.vm, &mfo.err, mfo.err.code, msg);
        return false;
    };
    defer intl_convert.freeUtf16(a, text);
    icu.zphp_mf_args_set_string(fargs, idx, text.ptr, @intCast(text.len));
    return true;
}

// umsg_parse_helper: the parsed values, appended to out; status set on
// failure
pub fn parseHelper(ctx: *NativeContext, f: *icu.UMessageFormat, source: []const u16, out: *PhpArray, status: *icu.UErrorCode) RuntimeError!void {
    var count: i32 = 0;
    const fargs = icu.zphp_mf_parse(f, source.ptr, @intCast(source.len), &count, status);
    if (icu.failure(status.*)) return;
    const results = fargs orelse return;
    defer icu.zphp_mf_results_free(results);
    var i: i32 = 0;
    while (i < count) : (i += 1) {
        switch (icu.zphp_mf_result_type(results, i)) {
            kDate => try out.append(ctx.allocator, .{ .float = icu.zphp_mf_result_date(results, i) / 1000.0 }),
            kDouble => try out.append(ctx.allocator, .{ .float = icu.zphp_mf_result_double(results, i) }),
            kLong => try out.append(ctx.allocator, .{ .int = icu.zphp_mf_result_long(results, i) }),
            kInt64 => try out.append(ctx.allocator, .{ .int = icu.zphp_mf_result_int64(results, i) }),
            kString => {
                const s = icu.zphp_mf_result_string(results, i);
                defer icu.zphp_ustr_free(s);
                const u8str = (try intl_convert.utf16ToUtf8(ctx.allocator, icu.ustrSlice(s), status)) orelse return;
                const v = try Value.String.adopt(ctx.allocator, u8str);
                defer v.release();
                try out.append(ctx.allocator, .{ .string = v });
            },
            else => status.* = icu.U_ILLEGAL_ARGUMENT_ERROR,
        }
    }
}
