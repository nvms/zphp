// php's ext/intl/locale/locale_methods.cpp: the locale_* functions, which
// Locale's static methods alias
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const intl_data = @import("intl_data.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpArray = value_mod.PhpArray;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

pub const LOC_LANG_TAG = "language";
pub const LOC_SCRIPT_TAG = "script";
pub const LOC_REGION_TAG = "region";
pub const LOC_VARIANT_TAG = "variant";
pub const LOC_EXTLANG_TAG = "extlang";
pub const LOC_GRANDFATHERED_LANG_TAG = "grandfathered";
pub const LOC_PRIVATE_TAG = "private";
const LOC_CANONICALIZE_TAG = "canonicalize";
const DISP_NAME = "name";

const MAX_NO_VARIANT = 15;
const MAX_NO_EXTLANG = 3;
const MAX_NO_PRIVATE = 15;

// the IANA registry's grandfathered and redundant tags, and the preferred
// value of each (null: none)
const LOC_GRANDFATHERED = [_][]const u8{
    "art-lojban", "cel-gaulish", "en-GB-oed",   "i-ami",  "i-bnn",    "i-default", "i-enochian", "i-hak",      "i-klingon", "i-lux",
    "i-mingo",    "i-navajo",    "i-pwn",       "i-tao",  "i-tay",    "i-tsu",     "no-bok",     "no-nyn",     "sgn-BE-FR", "sgn-BE-NL",
    "sgn-BR",     "sgn-CH-DE",   "sgn-CO",      "sgn-DE", "sgn-DK",   "sgn-ES",    "sgn-FR",     "sgn-GB",     "sgn-GR",    "sgn-IE",
    "sgn-IT",     "sgn-JP",      "sgn-MX",      "sgn-NI", "sgn-NL",   "sgn-NO",    "sgn-PT",     "sgn-SE",     "sgn-US",    "sgn-ZA",
    "zh-cmn",     "zh-cmn-Hans", "zh-cmn-Hant", "zh-gan", "zh-guoyu", "zh-hakka",  "zh-min",     "zh-min-nan", "zh-wuu",    "zh-xiang",
};

const LOC_PREFERRED_GRANDFATHERED = [_]?[]const u8{
    "jbo", null,       "en-GB-oxendict", "ami", "bnn", null,  null,  "hak", "tlh", "lb",
    null,  "nv",       "pwn",            "tao", "tay", "tsu", "nb",  "nn",  "sfb", "vgt",
    "bzs", "sgg",      "csn",            "gsg", "dsl", "ssp", "fsl", "bfi", "gss", "isg",
    "ise", "jsl",      "mfs",            "ncs", "dse", "nsl", "psr", "swl", "ase", "sfs",
    "cmn", "cmn-Hans", "cmn-Hant",       "gan", "cmn", "hak", null,  "nan", "wuu", "hsn",
};

fn isIDSeparator(c: u8) bool {
    return c == '_' or c == '-';
}

fn isKeywordSeparator(c: u8) bool {
    return c == '@';
}

fn isPrefixLetter(c: u8) bool {
    return c == 'x' or c == 'X' or c == 'i' or c == 'I';
}

// the byte at i of a C string, its terminator past the end
fn at(s: []const u8, i: usize) u8 {
    return if (i < s.len) s[i] else 0;
}

// findOffset: the tag's index in the list, compared without case
fn findOffset(list: []const []const u8, key: []const u8) ?usize {
    for (list, 0..) |item, i| if (std.ascii.eqlIgnoreCase(item, key)) return i;
    return null;
}

fn isGrandfathered(loc: []const u8) bool {
    return findOffset(&LOC_GRANDFATHERED, loc) != null;
}

// getPreferredTag
fn getPreferredTag(gf_tag: []const u8) ?[]const u8 {
    const off = findOffset(&LOC_GRANDFATHERED, gf_tag) orelse return null;
    return LOC_PREFERRED_GRANDFATHERED[off] orelse LOC_GRANDFATHERED[off];
}

// getStrrtokenPos: the position of the previous token for lookup, or -1
fn getStrrtokenPos(str: []const u8, saved_pos: isize) isize {
    var result: isize = -1;
    var i: isize = saved_pos - 1;
    while (i >= 0) : (i -= 1) {
        const c = str[@intCast(i)];
        if (isIDSeparator(c) or isKeywordSeparator(c)) {
            // a singleton: the token before it
            result = if (i >= 2 and isIDSeparator(str[@intCast(i - 2)])) i - 2 else i;
            break;
        }
    }
    // an invalid locale like '-x-xyz' or '-sl_Latn'
    if (result < 1) result = -1;
    return result;
}

// getSingletonPos: the position of a singleton, or -1
fn getSingletonPos(str: []const u8) isize {
    const len = str.len;
    var i: usize = 0;
    while (i < len) : (i += 1) {
        if (isIDSeparator(str[i])) {
            // x-avy or a-prv1
            if (i == 1) return 0;
            if (i + 2 < len and isIDSeparator(str[i + 2])) return @intCast(i + 1);
        }
    }
    return -1;
}

// the C string up to its first NUL
fn cstr(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, 0) orelse s.len];
}

fn tagWhich(tag_name: []const u8) i32 {
    if (std.mem.eql(u8, tag_name, LOC_SCRIPT_TAG)) return 0;
    if (std.mem.eql(u8, tag_name, LOC_LANG_TAG)) return 1;
    if (std.mem.eql(u8, tag_name, LOC_REGION_TAG)) return 2;
    if (std.mem.eql(u8, tag_name, LOC_VARIANT_TAG)) return 3;
    return 4;
}

// get_icu_value_internal: the tag's value (the caller frees it), with
// result 1 when found, -1 when the locale has none, 0 on error (left as it
// was where php leaves it)
fn getIcuValueInternal(ctx: *NativeContext, loc_name_in: []const u8, tag_name: []const u8, result: *i32, from_parse_locale: bool) RuntimeError!?[]u8 {
    const a = ctx.allocator;
    const loc_name = cstr(loc_name_in);
    if (loc_name.len > php_intl.max_locale_len) return null;
    var mod_loc_name: []const u8 = loc_name;
    if (!std.mem.eql(u8, tag_name, LOC_CANONICALIZE_TAG)) {
        if (isGrandfathered(loc_name)) {
            if (std.mem.eql(u8, tag_name, LOC_LANG_TAG)) return try a.dupe(u8, loc_name);
            return null;
        }
        if (from_parse_locale) {
            if (std.mem.eql(u8, tag_name, LOC_LANG_TAG)) {
                if (loc_name.len > 1 and isPrefixLetter(loc_name[0]) and isIDSeparator(loc_name[1])) return try a.dupe(u8, loc_name);
            }
            const singleton_pos = getSingletonPos(loc_name);
            if (singleton_pos == 0) return null;
            if (singleton_pos > 0) mod_loc_name = loc_name[0..@intCast(singleton_pos - 1)];
        }
    }
    const loc_z = try ctx.vm.transientZ(mod_loc_name);
    const which = tagWhich(tag_name);
    var buf = try a.alloc(u8, 512);
    errdefer a.free(buf);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    var buflen = icu.zphp_loc_get_tag(which, loc_z.ptr, buf.ptr, @intCast(buf.len), &status);
    if (status == icu.U_BUFFER_OVERFLOW_ERROR) {
        status = icu.U_ZERO_ERROR;
        buf = try a.realloc(buf, @intCast(buflen + 1));
        buflen = icu.zphp_loc_get_tag(which, loc_z.ptr, buf.ptr, @intCast(buf.len), &status);
    }
    if (icu.failure(status)) {
        result.* = 0;
        a.free(buf);
        return null;
    }
    if (buflen == 0) {
        result.* = -1;
        a.free(buf);
        return null;
    }
    result.* = 1;
    return try a.realloc(buf, @intCast(buflen));
}

fn localeArg(ctx: *NativeContext, s: []const u8) RuntimeError![]const u8 {
    if (s.len == 0) return php_intl.localeGetDefault(ctx.vm);
    return s;
}

// get_icu_value_src_php
fn getIcuValueSrcPhp(ctx: *NativeContext, args: []const Value, tag_name: []const u8) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const loc_name = try localeArg(ctx, try call.path(0));
    if (!try intl_data.checkLocaleLen(ctx, loc_name.len)) return NativeResult.scalar(.null);
    var result: i32 = 0;
    const tag_value = try getIcuValueInternal(ctx, loc_name, tag_name, &result, false);
    if (result == -1) {
        if (tag_value) |t| ctx.allocator.free(t);
        return NativeResult.literal("");
    }
    if (tag_value) |t| return php_intl.ownedStringResult(ctx, t);
    if (result == 0) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "unable to get locale {s}", .{tag_name});
        defer ctx.allocator.free(msg);
        try intl_error.set(ctx.vm, null, icu.U_ZERO_ERROR, msg);
    }
    return NativeResult.scalar(.null);
}

fn getScript(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuValueSrcPhp(ctx, args, LOC_SCRIPT_TAG);
}

fn getRegion(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuValueSrcPhp(ctx, args, LOC_REGION_TAG);
}

fn getPrimaryLanguage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuValueSrcPhp(ctx, args, LOC_LANG_TAG);
}

fn canonicalize(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuValueSrcPhp(ctx, args, LOC_CANONICALIZE_TAG);
}

// the display name loop's UTF-16 result, converted; false (with the error
// set) when ICU or the conversion failed
fn displayResult(ctx: *NativeContext, tag_name: []const u8, comptime call_icu: anytype, call_args: anytype) RuntimeError!NativeResult {
    const a = ctx.allocator;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    var buf = try a.alloc(u16, 512);
    defer a.free(buf);
    var buflen = @call(.auto, call_icu, call_args ++ .{ buf.ptr, @as(i32, @intCast(buf.len)), &status });
    if (status == icu.U_BUFFER_OVERFLOW_ERROR) {
        status = icu.U_ZERO_ERROR;
        buf = try a.realloc(buf, @intCast(buflen));
        buflen = @call(.auto, call_icu, call_args ++ .{ buf.ptr, @as(i32, @intCast(buf.len)), &status });
    }
    // U_STRING_NOT_TERMINATED_WARNING is admissible here
    if (icu.failure(status)) {
        const msg = try std.fmt.allocPrint(a, "unable to get locale {s}", .{tag_name});
        defer a.free(msg);
        try intl_error.set(ctx.vm, null, status, msg);
        return php_intl.boolResult(false);
    }
    const out = (try intl_convert.utf16ToUtf8(a, buf[0..@intCast(buflen)], &status)) orelse {
        const msg = try std.fmt.allocPrint(a, "error converting display name for {s} to UTF-8", .{tag_name});
        defer a.free(msg);
        try intl_error.set(ctx.vm, null, status, msg);
        return php_intl.boolResult(false);
    };
    return php_intl.ownedStringResult(ctx, out);
}

fn dispWhich(tag_name: []const u8) i32 {
    if (std.mem.eql(u8, tag_name, LOC_LANG_TAG)) return 0;
    if (std.mem.eql(u8, tag_name, LOC_SCRIPT_TAG)) return 1;
    if (std.mem.eql(u8, tag_name, LOC_REGION_TAG)) return 2;
    if (std.mem.eql(u8, tag_name, LOC_VARIANT_TAG)) return 3;
    return 4;
}

// get_icu_disp_value_src_php
fn getIcuDispValueSrcPhp(ctx: *NativeContext, args: []const Value, tag_name: []const u8) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    var loc_name = try call.path(0);
    const disp_arg = try call.pathOrNull(1);
    // bug 67397: overlong names trouble uloc_getDisplayName
    if (loc_name.len > icu.ULOC_FULLNAME_CAPACITY) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "name too long");
        return php_intl.boolResult(false);
    }
    if (loc_name.len == 0) loc_name = try php_intl.localeGetDefault(ctx.vm);
    var mod_loc_name: []const u8 = loc_name;
    if (!std.mem.eql(u8, tag_name, DISP_NAME)) {
        if (isGrandfathered(loc_name)) {
            if (std.mem.eql(u8, tag_name, LOC_LANG_TAG)) {
                mod_loc_name = getPreferredTag(loc_name).?;
            } else return php_intl.boolResult(false);
        }
    }
    const disp: []const u8 = disp_arg orelse try php_intl.localeGetDefault(ctx.vm);
    const loc_z = try ctx.vm.transientZ(mod_loc_name);
    const disp_z = try ctx.vm.transientZ(disp);
    return displayResult(ctx, tag_name, icu.zphp_loc_get_display, .{ dispWhich(tag_name), loc_z.ptr, disp_z.ptr });
}

fn getDisplayName(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuDispValueSrcPhp(ctx, args, DISP_NAME);
}

fn getDisplayLanguage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuDispValueSrcPhp(ctx, args, LOC_LANG_TAG);
}

fn getDisplayScript(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuDispValueSrcPhp(ctx, args, LOC_SCRIPT_TAG);
}

fn getDisplayRegion(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuDispValueSrcPhp(ctx, args, LOC_REGION_TAG);
}

fn getDisplayVariant(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return getIcuDispValueSrcPhp(ctx, args, LOC_VARIANT_TAG);
}

// get_icu_disp_keyword_value_src_php for the keyword's display label
fn getDisplayKeyword(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    const keyword = try call.path(0);
    const disp_arg = try call.pathOrNull(1);
    const disp: []const u8 = disp_arg orelse try php_intl.localeGetDefault(ctx.vm);
    const kw_z = try ctx.vm.transientZ(keyword);
    const disp_z = try ctx.vm.transientZ(disp);
    return displayResult(ctx, "keyword", icu.zphp_loc_get_display_keyword, .{ kw_z.ptr, disp_z.ptr });
}

// and for the keyword value's
fn getDisplayKeywordValue(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    intl_error.reset(ctx.vm, null);
    const call = Call.init(ctx, args);
    var loc_name = try call.path(0);
    const keyword = try call.path(1);
    const disp_arg = try call.pathOrNull(2);
    if (loc_name.len > icu.ULOC_FULLNAME_CAPACITY) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "name too long");
        return php_intl.boolResult(false);
    }
    if (loc_name.len == 0) loc_name = try php_intl.localeGetDefault(ctx.vm);
    const disp: []const u8 = disp_arg orelse try php_intl.localeGetDefault(ctx.vm);
    const loc_z = try ctx.vm.transientZ(loc_name);
    const kw_z = try ctx.vm.transientZ(keyword);
    const disp_z = try ctx.vm.transientZ(disp);
    return displayResult(ctx, "keyword_value", icu.zphp_loc_get_display_keyword_value, .{ loc_z.ptr, kw_z.ptr, disp_z.ptr });
}

fn getKeywords(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    var loc_name = try call.path(0);
    if (!try intl_data.checkLocaleLen(ctx, loc_name.len)) return NativeResult.scalar(.null);
    if (loc_name.len == 0) loc_name = try php_intl.localeGetDefault(ctx.vm);
    const loc_z = try ctx.vm.transientZ(loc_name);
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const e = icu.zphp_loc_open_keywords(loc_z.ptr, &status) orelse return NativeResult.scalar(.null);
    defer icu.zphp_uenum_close(e);
    const out = try ctx.createArray();
    var kw_len: i32 = 0;
    while (icu.zphp_uenum_next(e, &kw_len, &status)) |kw_key| {
        var buf: [100]u8 = undefined;
        var heap: ?[]u8 = null;
        defer if (heap) |h| ctx.allocator.free(h);
        var value_len = icu.zphp_loc_get_keyword_value(loc_z.ptr, kw_key, &buf, buf.len, &status);
        var value: []const u8 = undefined;
        if (status == icu.U_BUFFER_OVERFLOW_ERROR) {
            status = icu.U_ZERO_ERROR;
            heap = try ctx.allocator.alloc(u8, @intCast(value_len + 1));
            value_len = icu.zphp_loc_get_keyword_value(loc_z.ptr, kw_key, heap.?.ptr, value_len + 1, &status);
            value = heap.?[0..@intCast(@max(value_len, 0))];
        } else value = buf[0..@intCast(@max(@min(value_len, buf.len), 0))];
        if (icu.failure(status)) {
            try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "Error encountered while getting the keyword value for the keyword");
            ctx.vm.releaseUnheldArray(out);
            return php_intl.boolResult(false);
        }
        try setString(ctx, out, std.mem.span(kw_key), value);
    }
    return NativeResult.borrowed(.{ .array = out });
}

// ---------------------------------------------------------------- compose

const AppendResult = enum { success, failure, not_found };

// the array element for a key, references followed
fn findDeref(arr: *PhpArray, key: []const u8) ?Value {
    const e = arr.getPtr(.{ .string = Value.String.borrowed(key) }) orelse return null;
    return if (e.ref) |cell| cell.* else e.value;
}

// append_key_value
fn appendKeyValue(a: Allocator, loc_name: *std.ArrayListUnmanaged(u8), arr: *PhpArray, key_name: []const u8) RuntimeError!AppendResult {
    const v = findDeref(arr, key_name) orelse return .not_found;
    if (v != .string) return .failure;
    if (!std.mem.eql(u8, key_name, LOC_LANG_TAG) and !std.mem.eql(u8, key_name, LOC_GRANDFATHERED_LANG_TAG)) try loc_name.append(a, '_');
    try loc_name.appendSlice(a, v.string.bytes());
    return .success;
}

// add_prefix: private subtags get an x
fn addPrefix(a: Allocator, loc_name: *std.ArrayListUnmanaged(u8), key_name: []const u8) RuntimeError!void {
    if (std.mem.startsWith(u8, key_name, LOC_PRIVATE_TAG)) try loc_name.appendSlice(a, "_x");
}

// append_multiple_key_values
fn appendMultipleKeyValues(a: Allocator, loc_name: *std.ArrayListUnmanaged(u8), arr: *PhpArray, key_name: []const u8) RuntimeError!AppendResult {
    if (findDeref(arr, key_name)) |v| {
        if (v == .string) {
            try addPrefix(a, loc_name, key_name);
            try loc_name.append(a, '_');
            try loc_name.appendSlice(a, v.string.bytes());
            return .success;
        }
        if (v == .array) {
            var first = true;
            for (v.array.entries.items) |e| {
                const data = if (e.ref) |cell| cell.* else e.value;
                if (data != .string) return .failure;
                if (first) try addPrefix(a, loc_name, key_name);
                first = false;
                try loc_name.append(a, '_');
                try loc_name.appendSlice(a, data.string.bytes());
            }
            return .success;
        }
        return .failure;
    }
    const max_value: usize = if (std.mem.eql(u8, key_name, LOC_VARIANT_TAG)) MAX_NO_VARIANT else if (std.mem.eql(u8, key_name, LOC_EXTLANG_TAG)) MAX_NO_EXTLANG else if (std.mem.eql(u8, key_name, LOC_PRIVATE_TAG)) MAX_NO_PRIVATE else 0;
    var first = true;
    var i: usize = 0;
    while (i < max_value) : (i += 1) {
        var kbuf: [32]u8 = undefined;
        const cur_key_name = std.fmt.bufPrint(&kbuf, "{s}{d}", .{ key_name, i }) catch unreachable;
        const v = findDeref(arr, cur_key_name) orelse continue;
        if (v != .string) return .failure;
        if (first) try addPrefix(a, loc_name, cur_key_name);
        first = false;
        try loc_name.append(a, '_');
        try loc_name.appendSlice(a, v.string.bytes());
    }
    return .success;
}

// handleAppendResult: false when the compose stops
fn handleAppendResult(ctx: *NativeContext, result: AppendResult) RuntimeError!bool {
    intl_error.reset(ctx.vm, null);
    if (result == .failure) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "parameter array element is not a string");
        return false;
    }
    return true;
}

fn compose(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const arr = try call.array(0);
    if (arr.entries.items.len == 0) return php_intl.boolResult(false);
    const a = ctx.allocator;
    var loc_name: std.ArrayListUnmanaged(u8) = .empty;
    defer loc_name.deinit(a);

    var result = try appendKeyValue(a, &loc_name, arr, LOC_GRANDFATHERED_LANG_TAG);
    if (result == .success) return php_intl.stringResult(ctx, loc_name.items);
    if (!try handleAppendResult(ctx, result)) return php_intl.boolResult(false);

    result = try appendKeyValue(a, &loc_name, arr, LOC_LANG_TAG);
    if (result == .not_found) return call.argumentError("ValueError", 1, "must contain a \"{s}\" key", .{LOC_LANG_TAG});
    if (!try handleAppendResult(ctx, result)) return php_intl.boolResult(false);

    result = try appendMultipleKeyValues(a, &loc_name, arr, LOC_EXTLANG_TAG);
    if (!try handleAppendResult(ctx, result)) return php_intl.boolResult(false);
    result = try appendKeyValue(a, &loc_name, arr, LOC_SCRIPT_TAG);
    if (!try handleAppendResult(ctx, result)) return php_intl.boolResult(false);
    result = try appendKeyValue(a, &loc_name, arr, LOC_REGION_TAG);
    if (!try handleAppendResult(ctx, result)) return php_intl.boolResult(false);
    result = try appendMultipleKeyValues(a, &loc_name, arr, LOC_VARIANT_TAG);
    if (!try handleAppendResult(ctx, result)) return php_intl.boolResult(false);
    result = try appendMultipleKeyValues(a, &loc_name, arr, LOC_PRIVATE_TAG);
    if (!try handleAppendResult(ctx, result)) return php_intl.boolResult(false);
    return php_intl.stringResult(ctx, loc_name.items);
}

// ---------------------------------------------------------------- parse

// get_private_subtags: what follows the private-use singleton, or null
fn getPrivateSubtags(loc_name_in: []const u8) ?[]const u8 {
    var mod_loc_name = cstr(loc_name_in);
    if (mod_loc_name.len == 0) return null;
    while (true) {
        const singleton_pos = getSingletonPos(mod_loc_name);
        if (singleton_pos < 0) return null;
        const p: usize = @intCast(singleton_pos);
        const c = mod_loc_name[p];
        if (c == 'x' or c == 'X') {
            // ends with '-x-'
            if (p + 2 == mod_loc_name.len) return null;
            return mod_loc_name[@min(p + 2, mod_loc_name.len)..];
        }
        if (p + 1 >= mod_loc_name.len) return null;
        mod_loc_name = mod_loc_name[p + 1 ..];
    }
}

// php_strtok_r over "-_"
const Tokens = struct {
    s: []const u8,
    i: usize = 0,

    fn next(self: *Tokens) ?[]const u8 {
        while (self.i < self.s.len and isIDSeparator(self.s[self.i])) self.i += 1;
        if (self.i >= self.s.len) return null;
        const start = self.i;
        while (self.i < self.s.len and !isIDSeparator(self.s[self.i])) self.i += 1;
        const tok = self.s[start..self.i];
        if (self.i < self.s.len) self.i += 1;
        return tok;
    }
};

fn setString(ctx: *NativeContext, arr: *PhpArray, key: []const u8, value: []const u8) RuntimeError!void {
    const v = try Value.String.create(ctx.allocator, value);
    defer v.release();
    try arr.setCopiedKey(ctx.allocator, key, .{ .string = v });
}

// add_array_entry
fn addArrayEntry(ctx: *NativeContext, loc_name: []const u8, arr: *PhpArray, key_name: []const u8) RuntimeError!void {
    var result: i32 = 0;
    var owned: ?[]u8 = null;
    defer if (owned) |o| ctx.allocator.free(o);
    var key_value: ?[]const u8 = null;
    if (std.mem.eql(u8, key_name, LOC_PRIVATE_TAG)) {
        key_value = getPrivateSubtags(loc_name);
        result = 1;
    } else {
        owned = try getIcuValueInternal(ctx, loc_name, key_name, &result, true);
        key_value = owned;
    }
    if (std.mem.eql(u8, key_name, LOC_PRIVATE_TAG) or std.mem.eql(u8, key_name, LOC_VARIANT_TAG)) {
        if (result > 0) if (key_value) |kv| {
            var toks = Tokens{ .s = kv };
            var cnt: usize = 0;
            var kbuf: [32]u8 = undefined;
            const first = toks.next() orelse return;
            try setString(ctx, arr, std.fmt.bufPrint(&kbuf, "{s}{d}", .{ key_name, cnt }) catch unreachable, first);
            cnt += 1;
            // stop at a singleton
            while (toks.next()) |tok| {
                if (tok.len <= 1) break;
                try setString(ctx, arr, std.fmt.bufPrint(&kbuf, "{s}{d}", .{ key_name, cnt }) catch unreachable, tok);
                cnt += 1;
            }
        };
        return;
    }
    if (result == 1) try setString(ctx, arr, key_name, key_value.?);
}

fn parse(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    var loc_name = try call.path(0);
    if (!try intl_data.checkLocaleLen(ctx, loc_name.len)) return NativeResult.scalar(.null);
    if (loc_name.len == 0) loc_name = try php_intl.localeGetDefault(ctx.vm);
    const out = try ctx.createArray();
    if (isGrandfathered(loc_name)) {
        try setString(ctx, out, LOC_GRANDFATHERED_LANG_TAG, loc_name);
    } else {
        try addArrayEntry(ctx, loc_name, out, LOC_LANG_TAG);
        try addArrayEntry(ctx, loc_name, out, LOC_SCRIPT_TAG);
        try addArrayEntry(ctx, loc_name, out, LOC_REGION_TAG);
        try addArrayEntry(ctx, loc_name, out, LOC_VARIANT_TAG);
        try addArrayEntry(ctx, loc_name, out, LOC_PRIVATE_TAG);
    }
    return NativeResult.borrowed(.{ .array = out });
}

fn getAllVariants(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const loc_name = try localeArg(ctx, try call.path(0));
    if (!try intl_data.checkLocaleLen(ctx, loc_name.len)) return NativeResult.scalar(.null);
    const out = try ctx.createArray();
    if (!isGrandfathered(loc_name)) {
        var result: i32 = 0;
        const variant = try getIcuValueInternal(ctx, loc_name, LOC_VARIANT_TAG, &result, false);
        defer if (variant) |v| ctx.allocator.free(v);
        if (result > 0) if (variant) |v| {
            var toks = Tokens{ .s = v };
            if (toks.next()) |first| {
                try out.appendCopiedString(ctx.allocator, first);
                while (toks.next()) |tok| {
                    if (tok.len <= 1) break;
                    try out.appendCopiedString(ctx.allocator, tok);
                }
            }
        };
    }
    return NativeResult.borrowed(.{ .array = out });
}

// ---------------------------------------------------------------- matching

// strToMatch: lowercase, hyphens as underscores; null for an empty string
fn strToMatch(a: Allocator, s_in: []const u8) Allocator.Error!?[]u8 {
    const s = cstr(s_in);
    if (s.len == 0) return null;
    const out = try a.alloc(u8, s.len);
    for (s, 0..) |c, i| out[i] = if (c == '-') '_' else std.ascii.toLower(c);
    return out;
}

fn filterMatches(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const a = ctx.allocator;
    const call = Call.init(ctx, args);
    const lang_tag = try call.path(0);
    var loc_range = try call.path(1);
    const canonical = try call.boolean(2);
    if (loc_range.len == 0) loc_range = try php_intl.localeGetDefault(ctx.vm);
    if (std.mem.eql(u8, loc_range, "*")) return php_intl.boolResult(true);
    if (!try intl_data.checkLocaleLen(ctx, loc_range.len)) return NativeResult.scalar(.null);
    if (!try intl_data.checkLocaleLen(ctx, lang_tag.len)) return NativeResult.scalar(.null);

    var cur_lang_tag: ?[]u8 = null;
    var cur_loc_range: ?[]u8 = null;
    defer if (cur_lang_tag) |t| a.free(t);
    defer if (cur_loc_range) |t| a.free(t);
    var range_len: usize = loc_range.len;
    if (canonical) {
        var result: i32 = 0;
        const can_loc_range = try getIcuValueInternal(ctx, loc_range, LOC_CANONICALIZE_TAG, &result, false);
        defer if (can_loc_range) |c| a.free(c);
        if (result <= 0) {
            try intl_error.set(ctx.vm, null, icu.U_ZERO_ERROR, "unable to canonicalize loc_range");
            return php_intl.boolResult(false);
        }
        const can_lang_tag = try getIcuValueInternal(ctx, lang_tag, LOC_CANONICALIZE_TAG, &result, false);
        defer if (can_lang_tag) |c| a.free(c);
        if (result <= 0) {
            try intl_error.set(ctx.vm, null, icu.U_ZERO_ERROR, "unable to canonicalize lang_tag");
            return php_intl.boolResult(false);
        }
        cur_lang_tag = (try strToMatch(a, can_lang_tag.?)) orelse return php_intl.boolResult(false);
        cur_loc_range = (try strToMatch(a, can_loc_range.?)) orelse return php_intl.boolResult(false);
        range_len = can_loc_range.?.len;
    } else {
        cur_lang_tag = (try strToMatch(a, lang_tag)) orelse return php_intl.boolResult(false);
        cur_loc_range = (try strToMatch(a, loc_range)) orelse return php_intl.boolResult(false);
    }
    const t = cur_lang_tag.?;
    const r = cur_loc_range.?;
    if (std.mem.startsWith(u8, t, r)) {
        const chrcheck = at(t, range_len);
        if (isIDSeparator(chrcheck) or chrcheck == 0 or (canonical and isKeywordSeparator(chrcheck))) return php_intl.boolResult(true);
    }
    return php_intl.boolResult(false);
}

// lookup_loc_range: the best match, owned by the caller, or null (an error
// may be set or thrown)
fn lookupLocRange(ctx: *NativeContext, call: Call, loc_range_in: []const u8, arr: *PhpArray, canon: bool) RuntimeError!?[]u8 {
    const a = ctx.allocator;
    const n = arr.entries.items.len;
    // each element lowered (and canonicalized), and its original
    const lowered = try a.alloc(?[]u8, n);
    defer {
        for (lowered) |l| if (l) |x| a.free(x);
        a.free(lowered);
    }
    @memset(lowered, null);
    const originals = try a.alloc([]const u8, n);
    defer a.free(originals);
    for (arr.entries.items, 0..) |e, i| {
        const v = if (e.ref) |cell| cell.* else e.value;
        if (v != .string) {
            return call.argumentError("TypeError", 2, "must only contain string values", .{});
        }
        if (std.mem.indexOfScalar(u8, v.string.bytes(), 0) != null) {
            return call.argumentError("ValueError", 2, "must not contain any null bytes", .{});
        }
        originals[i] = v.string.bytes();
        lowered[i] = (try strToMatch(a, v.string.bytes())) orelse {
            try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "unable to canonicalize lang_tag");
            return null;
        };
    }
    if (canon) {
        for (lowered) |*l| {
            var result: i32 = 0;
            const lang_tag = try getIcuValueInternal(ctx, l.*.?, LOC_CANONICALIZE_TAG, &result, false);
            defer if (lang_tag) |t| a.free(t);
            if (result != 1 or lang_tag == null or lang_tag.?.len == 0) {
                try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "unable to canonicalize lang_tag");
                return null;
            }
            const m = (try strToMatch(a, lang_tag.?)) orelse {
                try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "unable to canonicalize lang_tag");
                return null;
            };
            a.free(l.*.?);
            l.* = m;
        }
    }
    var loc_range: []const u8 = loc_range_in;
    var can_loc_range: ?[]u8 = null;
    defer if (can_loc_range) |c| a.free(c);
    if (canon) {
        var result: i32 = 0;
        can_loc_range = try getIcuValueInternal(ctx, loc_range, LOC_CANONICALIZE_TAG, &result, false);
        if (result != 1 or can_loc_range == null or can_loc_range.?.len == 0) {
            try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "unable to canonicalize loc_range");
            return null;
        }
        loc_range = can_loc_range.?;
    }
    const cur_loc_range = (try strToMatch(a, loc_range)) orelse {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "unable to canonicalize lang_tag");
        return null;
    };
    defer a.free(cur_loc_range);
    var saved_pos: isize = @intCast(cur_loc_range.len);
    while (saved_pos > 0) {
        const pos: usize = @intCast(saved_pos);
        for (lowered, 0..) |l, i| {
            const cand = l.?;
            if (cand.len == pos and std.mem.eql(u8, cur_loc_range[0..pos], cand)) {
                return try a.dupe(u8, if (canon) cand else originals[i]);
            }
        }
        saved_pos = getStrrtokenPos(cur_loc_range, saved_pos);
    }
    return null;
}

fn lookup(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const arr = try call.array(0);
    var loc_range = try call.path(1);
    const canon = try call.boolean(2);
    const fallback = try call.pathOrNull(3);
    if (loc_range.len == 0) loc_range = fallback orelse try php_intl.localeGetDefault(ctx.vm);
    if (!try intl_data.checkLocaleLen(ctx, loc_range.len)) return NativeResult.scalar(.null);
    if (arr.entries.items.len == 0) return NativeResult.literal("");
    const result = try lookupLocRange(ctx, call, loc_range, arr, canon);
    if (ctx.vm.pending_exception != null) {
        if (result) |r| ctx.allocator.free(r);
        return error.RuntimeError;
    }
    if (icu.failure(intl_error.getCode(ctx.vm, null))) {
        if (result) |r| ctx.allocator.free(r);
        return NativeResult.scalar(.null);
    }
    if (result == null or result.?.len == 0) {
        if (result) |r| ctx.allocator.free(r);
        if (fallback) |f| return php_intl.stringResult(ctx, f);
        return NativeResult.literal("");
    }
    return php_intl.ownedStringResult(ctx, result.?);
}

fn acceptFromHttp(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const http_accept = try call.str(0);
    if (http_accept.len > icu.ULOC_FULLNAME_CAPACITY) {
        // each fragment must fit (bug #72533)
        var it = std.mem.splitScalar(u8, http_accept, ',');
        while (it.next()) |frag| {
            if (frag.len > icu.ULOC_FULLNAME_CAPACITY) {
                try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "locale string too long");
                return php_intl.boolResult(false);
            }
        }
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const available = icu.zphp_ures_open_available_locales(&status);
    if (!try intl_data.checkStatus(ctx.vm, status, "failed to retrieve locale list")) return php_intl.boolResult(false);
    var buf: [php_intl.max_locale_len + 1]u8 = undefined;
    var out_result: i32 = 0;
    const http_z = try ctx.vm.transientZ(http_accept);
    const len = icu.zphp_loc_accept_language_from_http(&buf, php_intl.max_locale_len, &out_result, http_z.ptr, available, &status);
    icu.zphp_uenum_close(available);
    if (!try intl_data.checkStatus(ctx.vm, status, "failed to find acceptable locale")) return php_intl.boolResult(false);
    if (len < 0 or out_result == icu.zphp_loc_accept_failed()) return php_intl.boolResult(false);
    return php_intl.stringResult(ctx, buf[0..@intCast(len)]);
}

fn isRightToLeft(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const locale = try localeArg(ctx, try call.path(0));
    return php_intl.boolResult(icu.zphp_loc_is_right_to_left((try ctx.vm.transientZ(locale)).ptr) != 0);
}

fn likelyOrMinimized(ctx: *NativeContext, args: []const Value, comptime f: anytype) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const locale = try localeArg(ctx, try call.path(0));
    var buf: [icu.ULOC_FULLNAME_CAPACITY]u8 = undefined;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const len = f((try ctx.vm.transientZ(locale)).ptr, &buf, buf.len, &status);
    if (!try intl_data.checkStatus(ctx.vm, status, "invalid locale")) return php_intl.boolResult(false);
    if (len < 0) return php_intl.boolResult(false);
    return php_intl.stringResult(ctx, buf[0..@intCast(@min(len, buf.len))]);
}

fn addLikelySubtags(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return likelyOrMinimized(ctx, args, icu.zphp_loc_add_likely_subtags);
}

fn minimizeSubtags(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return likelyOrMinimized(ctx, args, icu.zphp_loc_minimize_subtags);
}

fn getDefault(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return php_intl.stringResult(ctx, try php_intl.localeGetDefault(ctx.vm));
}

// sets intl.default_locale (ICU's default for ""), never ICU's process
// default
fn setDefault(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const name = try Call.init(ctx, args).path(0);
    const value = if (name.len == 0) std.mem.span(icu.zphp_uloc_getDefault()) else name;
    _ = try ctx.vm.setIni("intl.default_locale", value);
    return php_intl.boolResult(true);
}

const reset = php_intl.withErrorReset;
const plain = php_intl.plain;

const Entry = struct { []const u8, []const u8, php_intl.NativeFn };

// method, the function it aliases, implementation
pub const methods = [_]Entry{
    .{ "getDefault", "locale_get_default", plain(getDefault) },
    .{ "setDefault", "locale_set_default", plain(setDefault) },
    .{ "getPrimaryLanguage", "locale_get_primary_language", plain(getPrimaryLanguage) },
    .{ "getScript", "locale_get_script", plain(getScript) },
    .{ "getRegion", "locale_get_region", plain(getRegion) },
    .{ "getKeywords", "locale_get_keywords", reset(getKeywords) },
    .{ "getDisplayScript", "locale_get_display_script", plain(getDisplayScript) },
    .{ "getDisplayRegion", "locale_get_display_region", plain(getDisplayRegion) },
    .{ "getDisplayName", "locale_get_display_name", plain(getDisplayName) },
    .{ "getDisplayLanguage", "locale_get_display_language", plain(getDisplayLanguage) },
    .{ "getDisplayVariant", "locale_get_display_variant", plain(getDisplayVariant) },
    .{ "getDisplayKeyword", "locale_get_display_keyword", plain(getDisplayKeyword) },
    .{ "getDisplayKeywordValue", "locale_get_display_keyword_value", plain(getDisplayKeywordValue) },
    .{ "composeLocale", "locale_compose", reset(compose) },
    .{ "parseLocale", "locale_parse", reset(parse) },
    .{ "getAllVariants", "locale_get_all_variants", reset(getAllVariants) },
    .{ "filterMatches", "locale_filter_matches", reset(filterMatches) },
    .{ "lookup", "locale_lookup", reset(lookup) },
    .{ "canonicalize", "locale_canonicalize", plain(canonicalize) },
    .{ "acceptFromHttp", "locale_accept_from_http", plain(acceptFromHttp) },
    .{ "isRightToLeft", "locale_is_right_to_left", plain(isRightToLeft) },
    .{ "addLikelySubtags", "locale_add_likely_subtags", plain(addLikelySubtags) },
    .{ "minimizeSubtags", "locale_minimize_subtags", plain(minimizeSubtags) },
};

pub const entries = blk: {
    var list: [methods.len]php_intl.Entry = undefined;
    for (methods, 0..) |m, i| list[i] = .{ m[1], m[2] };
    break :blk list;
};
