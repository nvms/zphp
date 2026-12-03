// php's ext/intl/grapheme/grapheme_string.cpp: the grapheme_* functions,
// which count in extended grapheme clusters
const std = @import("std");
const icu = @import("icu.zig");
const php_intl = @import("php_intl.zig");
const intl_error = @import("intl_error.zig");
const intl_convert = @import("intl_convert.zig");
const gu = @import("grapheme_util.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const Call = php_intl.Call;

// grapheme.h
const EXTRACT_TYPE_COUNT = 0;
const EXTRACT_TYPE_MAXBYTES = 1;
const EXTRACT_TYPE_MAXCHARS = 2;

const int32_max = std.math.maxInt(i32);
const int32_min = std.math.minInt(i32);

fn convertError(ctx: *NativeContext, status: icu.UErrorCode, msg: []const u8) RuntimeError!void {
    intl_error.setCode(ctx.vm, null, status);
    try intl_error.setCustomMsg(ctx.vm, null, msg);
}

fn falseResult() NativeResult {
    return php_intl.boolResult(false);
}

fn strlen(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const string = try call.str(0);
    if (gu.asciiCheck(string, 0) >= 0) return php_intl.longResult(@intCast(string.len));
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const ustring = (try intl_convert.utf8ToUtf16(ctx.allocator, string, &status)) orelse {
        try convertError(ctx, status, "Error converting input string to UTF-16");
        return NativeResult.scalar(.null);
    };
    defer intl_convert.freeUtf16(ctx.allocator, ustring);
    const ret_len = try gu.splitString(ctx.vm, ustring);
    if (ret_len >= 0) return php_intl.longResult(ret_len);
    return falseResult();
}

// php_memnstr: the first needle at or after from
fn memnstr(haystack: []const u8, from: usize, needle: []const u8) ?usize {
    if (needle.len == 0) return from;
    if (from > haystack.len) return null;
    return if (std.mem.indexOf(u8, haystack[from..], needle)) |i| from + i else null;
}

const Search = struct { haystack: []const u8, needle: []const u8, loffset: i64, locale: []const u8 };

// the arguments the four position functions share
fn searchArgs(call: Call) RuntimeError!Search {
    const haystack = try call.str(0);
    const needle = try call.str(1);
    const loffset: i64 = if (call.has(2)) try call.long(2) else 0;
    const locale: []const u8 = if (call.has(3)) try call.path(3) else "";
    if (gu.outsideString(loffset, haystack.len)) return call.argumentError("ValueError", 3, "must be contained in argument #1 ($haystack)", .{});
    return .{ .haystack = haystack, .needle = needle, .loffset = loffset, .locale = locale };
}

fn posResult(ctx: *NativeContext, pos: i64) RuntimeError!NativeResult {
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (pos >= 0) return php_intl.longResult(pos);
    return falseResult();
}

fn strpos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = try searchArgs(Call.init(ctx, args));
    const offset: i32 = @intCast(s.loffset);
    const noffset: usize = if (offset >= 0) @intCast(offset) else @intCast(@as(i64, @intCast(s.haystack.len)) + offset);
    if (offset >= 0 and gu.asciiCheck(s.haystack, 0) >= 0) {
        // a quick check: the offset counts graphemes, but in ASCII they
        // are bytes
        if (memnstr(s.haystack, noffset, s.needle)) |found| return php_intl.longResult(@intCast(found));
        if (gu.asciiCheck(s.needle, 0) >= 0) return falseResult();
    }
    const r = try gu.strposUtf16(ctx, s.haystack, s.needle, offset, false, false, s.locale);
    return posResult(ctx, r.pos);
}

fn stripos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = try searchArgs(Call.init(ctx, args));
    const offset: i32 = @intCast(s.loffset);
    if (gu.asciiCheck(s.haystack, 0) >= 0) {
        const noffset: usize = if (offset >= 0) @intCast(offset) else @intCast(@as(i64, @intCast(s.haystack.len)) + offset);
        const a = ctx.allocator;
        const needle_dup = try std.ascii.allocLowerString(a, s.needle);
        defer a.free(needle_dup);
        const haystack_dup = try std.ascii.allocLowerString(a, s.haystack);
        defer a.free(haystack_dup);
        if (memnstr(haystack_dup, noffset, needle_dup)) |found| return php_intl.longResult(@intCast(found));
        if (gu.asciiCheck(s.needle, 0) >= 0) return falseResult();
    }
    const r = try gu.strposUtf16(ctx, s.haystack, s.needle, offset, true, false, s.locale);
    return posResult(ctx, r.pos);
}

fn strrpos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = try searchArgs(Call.init(ctx, args));
    const offset: i32 = @intCast(s.loffset);
    if (gu.asciiCheck(s.haystack, 0) >= 0) {
        const ret_pos = gu.strrposAscii(s.haystack, s.needle, offset);
        if (ret_pos >= 0) return php_intl.longResult(ret_pos);
        if (gu.asciiCheck(s.needle, 0) >= 0) return falseResult();
    }
    const r = try gu.strposUtf16(ctx, s.haystack, s.needle, offset, false, true, s.locale);
    return posResult(ctx, r.pos);
}

fn strripos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = try searchArgs(Call.init(ctx, args));
    const offset: i32 = @intCast(s.loffset);
    if (gu.asciiCheck(s.haystack, 0) >= 0) {
        const a = ctx.allocator;
        const needle_dup = try std.ascii.allocLowerString(a, s.needle);
        defer a.free(needle_dup);
        const haystack_dup = try std.ascii.allocLowerString(a, s.haystack);
        defer a.free(haystack_dup);
        const ret_pos = gu.strrposAscii(haystack_dup, needle_dup, offset);
        if (ret_pos >= 0) return php_intl.longResult(ret_pos);
        if (gu.asciiCheck(s.needle, 0) >= 0) return falseResult();
    }
    const r = try gu.strposUtf16(ctx, s.haystack, s.needle, offset, true, true, s.locale);
    return posResult(ctx, r.pos);
}

fn utf16Result(ctx: *NativeContext, units: []const u16) RuntimeError!NativeResult {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const u8str = (try intl_convert.utf16ToUtf8(ctx.allocator, units, &status)) orelse {
        try convertError(ctx, status, "Error converting output string to UTF-8");
        return falseResult();
    };
    return php_intl.ownedStringResult(ctx, u8str);
}

fn substr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str = try call.str(0);
    const lstart = try call.long(1);
    const length_arg: ?i64 = if (call.has(2)) try call.longOrNull(2) else null;
    if (call.has(3)) _ = try call.path(3);
    if (lstart < int32_min or lstart > int32_max) return call.argumentError("ValueError", 2, "is too large", .{});
    var start: i32 = @intCast(lstart);
    var length: i64 = length_arg orelse @intCast(str.len);
    if (length < int32_min or length > int32_max) return call.argumentError("ValueError", 3, "is too large", .{});
    if (gu.asciiCheck(str, 0) >= 0) {
        const sub = gu.substrAscii(str, start, @intCast(length)) orelse {
            try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "invalid parameters");
            return falseResult();
        };
        return php_intl.stringResult(ctx, sub);
    }
    const a = ctx.allocator;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const ustr = (try intl_convert.utf8ToUtf16(a, str, &status)) orelse {
        try convertError(ctx, status, "Error converting input string to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(a, ustr);
    const bi = (try gu.getBreakIterator(ctx.vm, &status)) orelse return falseResult();
    defer icu.zphp_icu_ubrk_close(bi);
    if (icu.failure(status)) return falseResult();
    icu.zphp_icu_ubrk_setText(bi, ustr.ptr, @intCast(ustr.len), &status);

    var sub_str_start_pos: i32 = 0;
    {
        const backward = start < 0;
        if (backward) _ = icu.zphp_icu_ubrk_last(bi);
        while (start != 0) {
            sub_str_start_pos = if (backward) icu.zphp_icu_ubrk_previous(bi) else icu.zphp_icu_ubrk_next(bi);
            if (sub_str_start_pos == icu.UBRK_DONE) break;
            start += if (backward) 1 else -1;
        }
    }
    if (start != 0) {
        if (start > 0) return php_intl.stringResult(ctx, "");
        sub_str_start_pos = 0;
        _ = icu.zphp_icu_ubrk_first(bi);
    }
    const ulen: i32 = @intCast(ustr.len);
    if (length >= @as(i32, @truncate(@as(i64, @intCast(str.len))))) {
        // no length, or more than is left: the rest of the string
        return utf16Result(ctx, ustr[@intCast(sub_str_start_pos)..]);
    }
    if (length == 0) return php_intl.stringResult(ctx, "");
    var sub_str_end_pos: i32 = 0;
    {
        const backward = length < 0;
        if (backward) _ = icu.zphp_icu_ubrk_last(bi);
        while (length != 0) {
            sub_str_end_pos = if (backward) icu.zphp_icu_ubrk_previous(bi) else icu.zphp_icu_ubrk_next(bi);
            if (sub_str_end_pos == icu.UBRK_DONE) break;
            length += if (backward) 1 else -1;
        }
    }
    if (sub_str_end_pos == icu.UBRK_DONE) {
        if (length < 0) return php_intl.stringResult(ctx, "");
        sub_str_end_pos = ulen;
    }
    if (sub_str_start_pos > sub_str_end_pos) return php_intl.stringResult(ctx, "");
    return utf16Result(ctx, ustr[@intCast(sub_str_start_pos)..@intCast(sub_str_end_pos)]);
}

// strstr_common_handler
fn strstrCommon(ctx: *NativeContext, args: []const Value, f_ignore_case: bool) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const haystack = try call.str(0);
    const needle = try call.str(1);
    const part = if (call.has(2)) try call.boolean(2) else false;
    const locale: []const u8 = if (call.has(3)) try call.path(3) else "";
    if (!f_ignore_case and gu.asciiCheck(haystack, 0) >= 0 and gu.asciiCheck(needle, 0) >= 0) {
        const found = memnstr(haystack, 0, needle) orelse return falseResult();
        return php_intl.stringResult(ctx, if (part) haystack[0..found] else haystack[found..]);
    }
    const r = try gu.strposUtf16(ctx, haystack, needle, 0, f_ignore_case, false, locale);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (r.pos < 0) return falseResult();
    // uchar_pos counts code points; U8_FWD_N finds the byte
    var ret_pos: usize = 0;
    var n = r.uchar_pos;
    while (n > 0 and ret_pos < haystack.len) : (n -= 1) gu.u8Fwd1(haystack, &ret_pos);
    return php_intl.stringResult(ctx, if (part) haystack[0..ret_pos] else haystack[ret_pos..]);
}

fn strstr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strstrCommon(ctx, args, false);
}

fn stristr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strstrCommon(ctx, args, true);
}

// grapheme_extract_charcount_iter
fn extractCharcount(bi: *icu.UBreakIterator, csize_in: i32, pstr: []const u8) i32 {
    var csize = csize_in;
    var ret_pos: i32 = 0;
    var count: i32 = 0;
    while (true) {
        const pos = icu.zphp_icu_ubrk_next(bi);
        if (pos == icu.UBRK_DONE) break;
        var break_pos: usize = @intCast(ret_pos);
        while (break_pos < pos) {
            count += 1;
            const prev = break_pos;
            gu.u8Fwd1(pstr, &break_pos);
            if (prev == break_pos) {
                // malformed UTF-8
                csize = 0;
                break;
            }
        }
        if (count > csize) break;
        ret_pos = @intCast(break_pos);
    }
    return ret_pos;
}

// grapheme_extract_bytecount_iter
fn extractBytecount(bi: *icu.UBreakIterator, bsize: i32) i32 {
    var ret_pos: i32 = 0;
    while (true) {
        const pos = icu.zphp_icu_ubrk_next(bi);
        if (pos == icu.UBRK_DONE or pos > bsize) break;
        ret_pos = pos;
    }
    return ret_pos;
}

// grapheme_extract_count_iter
fn extractCount(bi: *icu.UBreakIterator, size_in: i32) i32 {
    var size = size_in;
    var ret_pos: i32 = 0;
    while (size != 0) : (size -= 1) {
        const next_pos = icu.zphp_icu_ubrk_next(bi);
        if (next_pos == icu.UBRK_DONE) break;
        ret_pos = next_pos;
    }
    return ret_pos;
}

fn extract(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str = try call.str(0);
    const size = try call.long(1);
    const extract_type: i64 = if (call.has(2)) try call.long(2) else EXTRACT_TYPE_COUNT;
    var lstart: i64 = if (call.has(3)) try call.long(3) else 0;
    if (lstart < 0) lstart += @intCast(str.len);
    // php stores the start in $next first and the end of the extract on
    // success: one write here, of whichever php leaves there
    var next: i64 = lstart;
    const result = extractChunk(ctx, call, str, size, extract_type, lstart, &next);
    if (call.has(4)) {
        ctx.setCallerVar(4, args.len, .{ .int = next });
        if (ctx.vm.pending_exception != null) {
            if (result) |r| {
                if (r.value == .string) r.value.string.release();
            } else |_| {}
            return error.RuntimeError;
        }
    }
    return result;
}

fn extractChunk(ctx: *NativeContext, call: Call, str: []const u8, size: i64, extract_type: i64, lstart: i64, next: *i64) RuntimeError!NativeResult {
    if (extract_type < EXTRACT_TYPE_COUNT or extract_type > EXTRACT_TYPE_MAXCHARS) {
        return call.argumentError("ValueError", 3, "must be one of GRAPHEME_EXTR_COUNT, GRAPHEME_EXTR_MAXBYTES, or GRAPHEME_EXTR_MAXCHARS", .{});
    }
    if (lstart > int32_max or lstart < 0 or @as(u64, @intCast(lstart)) >= str.len) {
        try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "start not contained in string");
        return falseResult();
    }
    if (size < 0) return call.argumentError("ValueError", 2, "must be greater than or equal to 0", .{});
    if (size > int32_max) return call.argumentError("ValueError", 2, "is too large", .{});
    if (size == 0) return php_intl.stringResult(ctx, "");
    var start: usize = @intCast(lstart);
    // a start inside a character moves on to the next one
    while (!gu.u8IsSingle(str[start]) and !gu.u8IsLead(str[start])) {
        start += 1;
        if (start >= str.len) {
            try intl_error.set(ctx.vm, null, icu.U_ILLEGAL_ARGUMENT_ERROR, "grapheme_extract: invalid input string");
            return falseResult();
        }
    }
    const pstr = str[start..];
    // all ASCII up to size+1 bytes (the size-th might start a cluster)
    const check_len: usize = @intCast(@min(@as(u64, @intCast(size)) + 1, pstr.len));
    if (gu.asciiCheck(pstr[0..check_len], if (check_len < pstr.len) pstr[check_len] else 0) != -1) {
        const nsize: usize = @intCast(@min(@as(u64, @intCast(size)), pstr.len));
        next.* = @intCast(start + nsize);
        return php_intl.stringResult(ctx, pstr[0..nsize]);
    }
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const ut = icu.zphp_icu_utext_openUTF8(pstr.ptr, @intCast(pstr.len), &status);
    if (icu.failure(status)) {
        if (ut) |u| icu.zphp_icu_utext_close(u);
        try convertError(ctx, status, "Error opening UTF-8 text");
        return falseResult();
    }
    defer icu.zphp_icu_utext_close(ut.?);
    status = icu.U_ZERO_ERROR;
    const bi = (try gu.getBreakIterator(ctx.vm, &status)) orelse return falseResult();
    defer icu.zphp_icu_ubrk_close(bi);
    icu.zphp_icu_ubrk_setUText(bi, ut.?, &status);
    const s32: i32 = @intCast(size);
    const ret_pos: i32 = switch (extract_type) {
        EXTRACT_TYPE_COUNT => extractCount(bi, s32),
        EXTRACT_TYPE_MAXBYTES => extractBytecount(bi, s32),
        else => extractCharcount(bi, s32, pstr),
    };
    next.* = @as(i64, @intCast(start)) + ret_pos;
    return php_intl.stringResult(ctx, pstr[0..@intCast(ret_pos)]);
}

fn strSplit(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const str = try call.str(0);
    const split_len: i64 = if (call.has(1)) try call.long(1) else 1;
    const max_split: i64 = std.math.maxInt(u32) / 4;
    if (split_len <= 0 or split_len > max_split) return call.argumentError("ValueError", 2, "must be greater than 0 and less than or equal to {d}", .{max_split});
    const arr = try ctx.createArray();
    if (str.len == 0) return NativeResult.borrowed(.{ .array = arr });
    var ustatus: icu.UErrorCode = icu.U_ZERO_ERROR;
    const ut = icu.zphp_icu_utext_openUTF8(str.ptr, @intCast(str.len), &ustatus);
    if (icu.failure(ustatus)) {
        if (ut) |u| icu.zphp_icu_utext_close(u);
        try convertError(ctx, ustatus, "Error opening UTF-8 text");
        return falseResult();
    }
    defer icu.zphp_icu_utext_close(ut.?);
    ustatus = icu.U_ZERO_ERROR;
    const bi = (try gu.getBreakIterator(ctx.vm, &ustatus)) orelse return falseResult();
    defer icu.zphp_icu_ubrk_close(bi);
    if (icu.failure(ustatus)) return falseResult();
    icu.zphp_icu_ubrk_setUText(bi, ut.?, &ustatus);
    var pos: i32 = 0;
    var current: i32 = 0;
    var end_len: i32 = 0;
    var i: i64 = 0;
    var pstr: usize = 0;
    var end: usize = 0;
    while (pos != icu.UBRK_DONE) {
        end_len = pos - current;
        pos = icu.zphp_icu_ubrk_next(bi);
        if (i == split_len - 1) {
            if (pos != icu.UBRK_DONE) {
                const n: usize = @intCast(pos - current);
                try arr.appendCopiedString(ctx.allocator, str[pstr .. pstr + n]);
                end = pstr + n;
                i = 0;
                pstr += n;
                current = pos;
            }
        } else i += 1;
    }
    if (i != 0 and end_len != 0) try arr.appendCopiedString(ctx.allocator, str[end .. end + @as(usize, @intCast(end_len))]);
    return NativeResult.borrowed(.{ .array = arr });
}

fn levenshtein(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    var string1 = try call.str(0);
    var string2 = try call.str(1);
    const cost_ins: i64 = if (call.has(2)) try call.long(2) else 1;
    const cost_rep: i64 = if (call.has(3)) try call.long(3) else 1;
    const cost_del: i64 = if (call.has(4)) try call.long(4) else 1;
    const locale: []const u8 = if (call.has(5)) try call.path(5) else "";
    const max_cost: i64 = std.math.maxInt(u32) / 4;
    inline for (.{ .{ cost_ins, 3 }, .{ cost_rep, 4 }, .{ cost_del, 5 } }) |c| {
        if (c[0] <= 0 or c[0] > max_cost) return call.argumentError("ValueError", c[1], "must be greater than 0 and less than or equal to {d}", .{max_cost});
    }
    // equal costs make the distance symmetric: the shorter string gives
    // the rows
    if (string1.len < string2.len and cost_ins == cost_rep and cost_rep == cost_del) std.mem.swap([]const u8, &string1, &string2);
    const a = ctx.allocator;
    var ustatus: icu.UErrorCode = icu.U_ZERO_ERROR;
    const ustring1 = (try intl_convert.utf8ToUtf16(a, string1, &ustatus)) orelse {
        try convertError(ctx, ustatus, "Error converting input string to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(a, ustring1);
    const ustring2 = (try intl_convert.utf8ToUtf16(a, string2, &ustatus)) orelse {
        try convertError(ctx, ustatus, "Error converting input string to UTF-16");
        return falseResult();
    };
    defer intl_convert.freeUtf16(a, ustring2);
    const strlen_1 = try gu.splitString(ctx.vm, ustring1);
    const strlen_2 = try gu.splitString(ctx.vm, ustring2);
    if (strlen_1 < 0 or strlen_2 < 0) return falseResult();
    if (strlen_1 == 0) return php_intl.longResult(strlen_2 * cost_ins);
    if (strlen_2 == 0) return php_intl.longResult(strlen_1 * cost_del);
    const bi1 = (try gu.getBreakIterator(ctx.vm, &ustatus)) orelse null;
    defer if (bi1) |b| icu.zphp_icu_ubrk_close(b);
    if (icu.failure(ustatus) or bi1 == null) {
        try convertError(ctx, ustatus, "Error on grapheme_get_break_iterator for argument #1 ($string1)");
        return falseResult();
    }
    const bi2 = (try gu.getBreakIterator(ctx.vm, &ustatus)) orelse null;
    defer if (bi2) |b| icu.zphp_icu_ubrk_close(b);
    if (icu.failure(ustatus) or bi2 == null) {
        try convertError(ctx, ustatus, "Error on grapheme_get_break_iterator for argument #2 ($string2)");
        return falseResult();
    }
    icu.zphp_icu_ubrk_setText(bi1.?, ustring1.ptr, @intCast(ustring1.len), &ustatus);
    if (icu.failure(ustatus)) {
        try convertError(ctx, ustatus, "Error on ubrk_setText for argument #1 ($string1)");
        return falseResult();
    }
    icu.zphp_icu_ubrk_setText(bi2.?, ustring2.ptr, @intCast(ustring2.len), &ustatus);
    if (icu.failure(ustatus)) {
        try convertError(ctx, ustatus, "Error on ubrk_setText for argument #2 ($string2)");
        return falseResult();
    }
    const locale_z = try ctx.vm.transientZ(locale);
    const collator = icu.zphp_icu_ucol_open(locale_z.ptr, &ustatus);
    defer if (collator) |c| icu.zphp_icu_ucol_close(c);
    if (icu.failure(ustatus)) {
        try convertError(ctx, ustatus, "Error on ucol_open");
        return falseResult();
    }
    const n2: usize = @intCast(strlen_2);
    var p1 = try a.alloc(i64, n2 + 1);
    defer a.free(p1);
    var p2 = try a.alloc(i64, n2 + 1);
    defer a.free(p2);
    for (0..n2 + 1) |j2| p1[j2] = @as(i64, @intCast(j2)) * cost_ins;
    while (true) {
        const current1 = icu.zphp_icu_ubrk_current(bi1.?);
        const pos1 = icu.zphp_icu_ubrk_next(bi1.?);
        if (pos1 == icu.UBRK_DONE) break;
        p2[0] = p1[0] + cost_del;
        var j2: usize = 0;
        while (true) : (j2 += 1) {
            const current2 = icu.zphp_icu_ubrk_current(bi2.?);
            const pos2 = icu.zphp_icu_ubrk_next(bi2.?);
            if (pos2 == icu.UBRK_DONE) break;
            const g1 = ustring1[@intCast(current1)..@intCast(pos1)];
            const g2 = ustring2[@intCast(current2)..@intCast(pos2)];
            var c0 = if (icu.zphp_icu_ucol_strcoll(collator.?, g1.ptr, @intCast(g1.len), g2.ptr, @intCast(g2.len)) == 0) p1[j2] else p1[j2] + cost_rep;
            const c1 = p1[j2 + 1] + cost_del;
            if (c1 < c0) c0 = c1;
            const c2 = p2[j2] + cost_ins;
            if (c2 < c0) c0 = c2;
            p2[j2 + 1] = c0;
        }
        _ = icu.zphp_icu_ubrk_first(bi2.?);
        std.mem.swap([]i64, &p1, &p2);
    }
    return php_intl.longResult(p1[n2]);
}

fn strrev(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const call = Call.init(ctx, args);
    const string = try call.str(0);
    if (string.len == 0) return php_intl.stringResult(ctx, "");
    var ustatus: icu.UErrorCode = icu.U_ZERO_ERROR;
    const ut = icu.zphp_icu_utext_openUTF8(string.ptr, @intCast(string.len), &ustatus);
    defer if (ut) |u| icu.zphp_icu_utext_close(u);
    if (icu.failure(ustatus)) {
        try convertError(ctx, ustatus, "Error opening UTF-8 text");
        return falseResult();
    }
    ustatus = icu.U_ZERO_ERROR;
    const bi = (try gu.getBreakIterator(ctx.vm, &ustatus)) orelse return falseResult();
    defer icu.zphp_icu_ubrk_close(bi);
    const ret = try ctx.allocator.alloc(u8, string.len);
    var p: usize = 0;
    icu.zphp_icu_ubrk_setUText(bi, ut.?, &ustatus);
    var pos = icu.zphp_icu_ubrk_last(bi);
    if (pos != icu.UBRK_DONE) {
        var current: i32 = @intCast(string.len);
        while (pos != icu.UBRK_DONE) {
            pos = icu.zphp_icu_ubrk_previous(bi);
            if (pos == icu.UBRK_DONE) break;
            const n: usize = @intCast(current - pos);
            @memcpy(ret[p .. p + n], string[@intCast(pos)..][0..n]);
            p += n;
            current = pos;
        }
    }
    // php's buffer is the input's length whatever was copied into it
    if (p < ret.len) @memset(ret[p..], 0);
    return php_intl.ownedStringResult(ctx, ret);
}

pub const entries = [_]php_intl.Entry{
    .{ "grapheme_strlen", php_intl.plain(strlen) },
    .{ "grapheme_strpos", php_intl.plain(strpos) },
    .{ "grapheme_stripos", php_intl.plain(stripos) },
    .{ "grapheme_strrpos", php_intl.plain(strrpos) },
    .{ "grapheme_strripos", php_intl.plain(strripos) },
    .{ "grapheme_substr", php_intl.plain(substr) },
    .{ "grapheme_strstr", php_intl.plain(strstr) },
    .{ "grapheme_stristr", php_intl.plain(stristr) },
    .{ "grapheme_str_split", php_intl.plain(strSplit) },
    .{ "grapheme_levenshtein", php_intl.plain(levenshtein) },
    .{ "grapheme_strrev", php_intl.plain(strrev) },
    .{ "grapheme_extract", php_intl.plain(extract) },
};
