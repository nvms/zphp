// the mb_* functions: a port of php's ext/mbstring/mbstring.c on top of the
// libmbfl port in this directory
const std = @import("std");
const mbfl = @import("mbfl.zig");
const enc = @import("encodings.zig");
const globals = @import("globals.zig");
const unicode = @import("unicode.zig");
const eaw = @import("tables/eaw_table_h.zig");
const rare = @import("tables/rare_cp_bitvec_h.zig");
const Encoding = mbfl.Encoding;
const NoEncoding = mbfl.NoEncoding;
const Globals = globals.Globals;
const EncList = globals.EncList;

const Value = @import("../../runtime/value.zig").Value;
const PhpArray = @import("../../runtime/value.zig").PhpArray;
const NativeContext = @import("../../runtime/vm.zig").NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const native_params = @import("../native_params_generated.zig");
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const entries = .{
    .{ "mb_language", mb_language },
    .{ "mb_internal_encoding", mb_internal_encoding },
    .{ "mb_http_input", mb_http_input },
    .{ "mb_http_output", mb_http_output },
    .{ "mb_detect_order", mb_detect_order },
    .{ "mb_substitute_character", mb_substitute_character },
    .{ "mb_preferred_mime_name", mb_preferred_mime_name },
    .{ "mb_str_split", mb_str_split },
    .{ "mb_strlen", mb_strlen },
    .{ "mb_strpos", mb_strpos },
    .{ "mb_strrpos", mb_strrpos },
    .{ "mb_stripos", mb_stripos },
    .{ "mb_strripos", mb_strripos },
    .{ "mb_strstr", mb_strstr },
    .{ "mb_strrchr", mb_strrchr },
    .{ "mb_stristr", mb_stristr },
    .{ "mb_strrichr", mb_strrichr },
    .{ "mb_substr_count", mb_substr_count },
    .{ "mb_substr", mb_substr },
    .{ "mb_strcut", mb_strcut },
    .{ "mb_strwidth", mb_strwidth },
    .{ "mb_strimwidth", mb_strimwidth },
    .{ "mb_convert_encoding", mb_convert_encoding },
    .{ "mb_convert_case", mb_convert_case },
    .{ "mb_strtoupper", mb_strtoupper },
    .{ "mb_strtolower", mb_strtolower },
    .{ "mb_ucfirst", mb_ucfirst },
    .{ "mb_lcfirst", mb_lcfirst },
    .{ "mb_trim", mb_trim },
    .{ "mb_ltrim", mb_ltrim },
    .{ "mb_rtrim", mb_rtrim },
    .{ "mb_detect_encoding", mb_detect_encoding },
    .{ "mb_list_encodings", mb_list_encodings },
    .{ "mb_encoding_aliases", mb_encoding_aliases },
    .{ "mb_check_encoding", mb_check_encoding },
    .{ "mb_ord", mb_ord },
    .{ "mb_chr", mb_chr },
    .{ "mb_str_pad", mb_str_pad },
    .{ "mb_scrub", mb_scrub },
    .{ "mb_convert_variables", mb_convert_variables },
    .{ "mb_encode_numericentity", mb_encode_numericentity },
    .{ "mb_decode_numericentity", mb_decode_numericentity },
    .{ "mb_get_info", mb_get_info },
    .{ "mb_convert_kana", mb_convert_kana },
    .{ "mb_encode_mimeheader", mb_encode_mimeheader },
    .{ "mb_decode_mimeheader", mb_decode_mimeheader },
    .{ "mb_parse_str", mb_parse_str },
    .{ "mb_output_handler", mb_output_handler },
    .{ "mb_send_mail", mb_send_mail },
};

// MBFL_ERROR_* and MBFL_SUBSTR_UNTIL_END
const ERROR_NOT_FOUND: usize = std.math.maxInt(usize);
const ERROR_ENCODING: usize = std.math.maxInt(usize) - 3;
const ERROR_EMPTY: usize = std.math.maxInt(usize) - 7;
const ERROR_OFFSET: usize = std.math.maxInt(usize) - 15;
const SUBSTR_UNTIL_END: usize = std.math.maxInt(usize);

fn isError(n: usize) bool {
    return n >= ERROR_OFFSET;
}

// ---- argument and error helpers

fn arg(args: []const Value, i: usize) Value {
    return if (i < args.len) args[i] else .null;
}

fn optStr(args: []const Value, i: usize) ?[]const u8 {
    const v = arg(args, i);
    return if (v == .string) v.string.bytes() else null;
}

fn str(args: []const Value, i: usize) []const u8 {
    return optStr(args, i) orelse "";
}

fn optInt(args: []const Value, i: usize) ?i64 {
    const v = arg(args, i);
    return switch (v) {
        .int => |n| n,
        .null, .undef => null,
        else => Value.toInt(v),
    };
}

fn paramName(func: []const u8, arg_num: usize) []const u8 {
    if (native_params.map.get(func)) |sig| {
        if (arg_num >= 1 and arg_num <= sig.params.len) return sig.params[arg_num - 1].name;
    }
    return "";
}

// zend_argument_value_error
fn argValueError(ctx: *NativeContext, func: []const u8, arg_num: usize, comptime fmt: []const u8, fargs: anytype) RuntimeError {
    const body = try std.fmt.allocPrint(ctx.allocator, fmt, fargs);
    defer ctx.allocator.free(body);
    const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): Argument #{d} (${s}) {s}", .{ func, arg_num, paramName(func, arg_num), body });
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("ValueError", msg);
    return error.RuntimeError;
}

fn throwError(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, fargs: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, fargs);
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException(class, msg);
    return error.RuntimeError;
}

// php_error_docref(NULL, E_WARNING, ...)
fn warning(ctx: *NativeContext, func: []const u8, comptime fmt: []const u8, fargs: anytype) RuntimeError!void {
    const body = try std.fmt.allocPrint(ctx.allocator, fmt, fargs);
    defer ctx.allocator.free(body);
    const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): {s}", .{ func, body });
    defer ctx.allocator.free(msg);
    try ctx.vm.emitWarning(msg);
}

fn deprecated(ctx: *NativeContext, func: []const u8, comptime fmt: []const u8, fargs: anytype) RuntimeError!void {
    const body = try std.fmt.allocPrint(ctx.allocator, fmt, fargs);
    defer ctx.allocator.free(body);
    const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): {s}", .{ func, body });
    defer ctx.allocator.free(msg);
    try ctx.vm.raiseError(8192, msg);
}

// a C string stops at its first NUL byte (php passes ZSTR_VAL to %s and
// to mbfl_name2encoding)
fn cstr(s: []const u8) []const u8 {
    return if (std.mem.indexOfScalar(u8, s, 0)) |i| s[0..i] else s;
}

fn g(ctx: *NativeContext) RuntimeError!*Globals {
    return globals.get(ctx.vm);
}

fn ownedString(ctx: *NativeContext, bytes: []u8) RuntimeError!NativeResult {
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, bytes));
}

fn staticString(s: []const u8) NativeResult {
    return .{ .value = .{ .string = Value.String.borrowed(s) } };
}

fn boolResult(b: bool) NativeResult {
    return NativeResult.scalar(.{ .bool = b });
}

fn intResult(n: anytype) NativeResult {
    return NativeResult.scalar(.{ .int = @intCast(n) });
}

// php_mb_get_encoding: the named encoding, or the internal one for null. the
// last name looked up is remembered, so its deprecation shows only when the
// name changes
fn getEncoding(ctx: *NativeContext, func: []const u8, name_opt: ?[]const u8, arg_num: usize) RuntimeError!*const Encoding {
    const gl = try g(ctx);
    const name = name_opt orelse return gl.current_internal_encoding;
    if (gl.last_used_encoding_name) |last| {
        if (std.ascii.eqlIgnoreCase(last, name)) return gl.last_used_encoding.?;
    }
    const e = enc.byName(cstr(name)) orelse return argValueError(ctx, func, arg_num, "must be a valid encoding, \"{s}\" given", .{cstr(name)});
    if (@backingInt(e.no_encoding) <= @backingInt(NoEncoding.qprint)) {
        if (e == enc.base64_enc) {
            try deprecated(ctx, func, "Handling Base64 via mbstring is deprecated; use base64_encode/base64_decode instead", .{});
        } else if (e == enc.qprint_enc) {
            try deprecated(ctx, func, "Handling QPrint via mbstring is deprecated; use quoted_printable_encode/quoted_printable_decode instead", .{});
        } else if (e == enc.html_ent) {
            try deprecated(ctx, func, "Handling HTML entities via mbstring is deprecated; use htmlspecialchars, htmlentities, or mb_encode_numericentity/mb_decode_numericentity instead", .{});
        } else if (e == enc.uuencode_enc) {
            try deprecated(ctx, func, "Handling Uuencode via mbstring is deprecated; use convert_uuencode/convert_uudecode instead", .{});
        }
    }
    if (gl.last_used_encoding_name) |last| ctx.vm.allocator.free(last);
    gl.last_used_encoding_name = try ctx.vm.allocator.dupe(u8, name);
    gl.last_used_encoding = e;
    return e;
}

// php_mb_parse_encoding_list in a function's context
fn parseEncodingList(ctx: *NativeContext, func: []const u8, value: []const u8, arg_num: usize, out: *EncList) RuntimeError!void {
    const gl = try g(ctx);
    switch (try globals.parseEncodingList(ctx.allocator, gl, value, out)) {
        .invalid => |name| return argValueError(ctx, func, arg_num, "contains invalid encoding \"{s}\"", .{cstr(name)}),
        .none => {},
    }
}

// php_mb_parse_encoding_array
fn parseEncodingArray(ctx: *NativeContext, func: []const u8, arr: *PhpArray, arg_num: usize, out: *EncList) RuntimeError!void {
    const gl = try g(ctx);
    out.clearRetainingCapacity();
    var included_auto = false;
    for (arr.entries.items) |entry| {
        const v = if (entry.ref) |r| r.* else entry.value;
        const s = try ctx.vm.valueToString(v);
        if (std.ascii.eqlIgnoreCase(s, "auto")) {
            if (!included_auto) {
                included_auto = true;
                for (gl.default_detect_order_list) |no| try out.append(ctx.allocator, enc.byNo(no).?);
            }
        } else {
            const e = enc.byName(cstr(s)) orelse return argValueError(ctx, func, arg_num, "contains invalid encoding \"{s}\"", .{cstr(s)});
            try out.append(ctx.allocator, e);
        }
    }
}

// an array|string parameter: a Stringable object converts as php's
// Z_PARAM_ARRAY_HT_OR_STR does
fn arrayOrString(ctx: *NativeContext, v: Value) RuntimeError!Value {
    if (v == .object or v == .int or v == .float or v == .bool) {
        const s = try ctx.vm.valueToString(v);
        return .{ .string = Value.String.borrowed(s) };
    }
    return v;
}

// ---- conversion helpers

fn isUtf8No(no: NoEncoding) bool {
    const n = @backingInt(no);
    return n >= @backingInt(NoEncoding.utf8) and n <= @backingInt(NoEncoding.utf8_sb);
}

fn charLen(e: *const Encoding) u32 {
    return e.flag & (mbfl.ENCTYPE_SBCS | mbfl.ENCTYPE_WCS2 | mbfl.ENCTYPE_WCS4);
}

// mb_fast_strlen_utf8: the bytes that aren't continuation bytes
fn fastStrlenUtf8(s: []const u8) usize {
    var len = s.len;
    for (s) |c| {
        if (@as(i8, @bitCast(c)) < -64) len -= 1;
    }
    return len;
}

fn isValidUtf8(s: []const u8) bool {
    return std.unicode.utf8ValidateSlice(s);
}

// mb_get_strlen
fn getStrlen(s: []const u8, e: *const Encoding) usize {
    const cl = charLen(e);
    if (cl != 0) return s.len / cl;
    if (isUtf8No(e.no_encoding) and isValidUtf8(s)) return fastStrlenUtf8(s);
    var wchar_buf: [128]u32 = undefined;
    var in = s;
    var state: u32 = 0;
    var len: usize = 0;
    while (in.len > 0) len += e.to_wchar.?(&in, &wchar_buf, &state);
    return len;
}

fn convert(ctx: *NativeContext, s: []const u8, from: *const Encoding, to: *const Encoding, repl: u32, mode: u32, errors: ?*u32) RuntimeError![]u8 {
    return enc.convert(ctx.allocator, s, from, to, repl, mode, errors);
}

// php_mb_convert_encoding_ex
fn convertEx(ctx: *NativeContext, s: []const u8, to: *const Encoding, from: *const Encoding) RuntimeError![]u8 {
    const gl = try g(ctx);
    var errors: u32 = 0;
    const out = try convert(ctx, s, from, to, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode, &errors);
    gl.illegalchars += errors;
    return out;
}

// offset_to_pointer_utf8: an index into s, or null
fn offsetToPointerUtf8(s: []const u8, start: usize, offset_in: i64) ?usize {
    var offset = offset_in;
    if (offset < 0) {
        var pos = s.len;
        while (offset < 0) {
            if (pos <= start) return null;
            pos -= 1;
            const c = s[pos];
            if (c < 0x80 or (c & 0xC0) != 0x80) offset += 1;
        }
        return pos;
    }
    const tbl = enc.utf_8.mblen_table.?;
    var pos = start;
    while (offset > 0) : (offset -= 1) {
        if (pos >= s.len) return null;
        pos += tbl[s[pos]];
    }
    return @min(pos, s.len);
}

// zend_memnstr / zend_memnrstr over haystack[from..to)
fn memnstr(h: []const u8, from: usize, n: []const u8, to: usize) ?usize {
    if (to < from or n.len > to - from) return null;
    return if (std.mem.indexOf(u8, h[from..to], n)) |i| from + i else null;
}

fn memnrstr(h: []const u8, from: usize, n: []const u8, to: usize) ?usize {
    if (to < from or n.len > to - from) return null;
    return if (std.mem.lastIndexOf(u8, h[from..to], n)) |i| from + i else null;
}

// mb_find_strpos
fn findStrpos(ctx: *NativeContext, haystack: []const u8, needle: []const u8, e: *const Encoding, offset: i64, reverse: bool) RuntimeError!usize {
    var h = haystack;
    var n = needle;
    var h_owned: ?[]u8 = null;
    var n_owned: ?[]u8 = null;
    defer if (h_owned) |b| ctx.allocator.free(b);
    defer if (n_owned) |b| ctx.allocator.free(b);
    if (!isUtf8No(e.no_encoding)) {
        h_owned = try convert(ctx, haystack, e, enc.utf_8, 0, mbfl.ILLEGAL_MODE_BADUTF8, null);
        n_owned = try convert(ctx, needle, e, enc.utf_8, 0, mbfl.ILLEGAL_MODE_BADUTF8, null);
        h = h_owned.?;
        n = n_owned.?;
    }
    var offset_pointer = offsetToPointerUtf8(h, 0, offset) orelse return ERROR_OFFSET;
    if (h.len < n.len) return ERROR_NOT_FOUND;
    var found: ?usize = null;
    if (!reverse) {
        found = memnstr(h, offset_pointer, n, h.len);
    } else if (offset >= 0) {
        found = memnrstr(h, offset_pointer, n, h.len);
    } else {
        const needle_len = fastStrlenUtf8(n);
        offset_pointer = offsetToPointerUtf8(h, offset_pointer, @intCast(needle_len)) orelse h.len;
        found = memnrstr(h, 0, n, offset_pointer);
    }
    if (found) |pos| return fastStrlenUtf8(h[0..pos]);
    return ERROR_NOT_FOUND;
}

fn handleStrposError(ctx: *NativeContext, func: []const u8, err: usize) RuntimeError!void {
    switch (err) {
        ERROR_NOT_FOUND => {},
        ERROR_ENCODING => try warning(ctx, func, "Conversion error", .{}),
        ERROR_OFFSET => return argValueError(ctx, func, 3, "must be contained in argument #1 ($haystack)", .{}),
        else => return throwError(ctx, "ValueError", "mb_strpos(): Unknown error", .{}),
    }
}

// php_mb_stripos: simple case folding keeps offsets the same
fn stripos(ctx: *NativeContext, reverse: bool, haystack: []const u8, needle: []const u8, offset: i64, e: *const Encoding) RuntimeError!usize {
    const h = try unicode.convertCase(ctx.allocator, .fold_simple, haystack, e, enc.utf_8, mbfl.ILLEGAL_MODE_BADUTF8, 0);
    defer ctx.allocator.free(h);
    const n = try unicode.convertCase(ctx.allocator, .fold_simple, needle, e, enc.utf_8, mbfl.ILLEGAL_MODE_BADUTF8, 0);
    defer ctx.allocator.free(n);
    return findStrpos(ctx, h, n, enc.utf_8, offset, reverse);
}

// mb_get_substr_slow
fn getSubstrSlow(ctx: *NativeContext, input: []const u8, from_in: usize, len_in: usize, e: *const Encoding) RuntimeError![]u8 {
    const gl = try g(ctx);
    var from = from_in;
    var len = len_in;
    var wchar_buf: [128]u32 = undefined;
    var state: u32 = 0;
    var in = input;
    const initial = if (from > in.len) 0 else @min(len, in.len - from);
    var buf = try mbfl.ConvertBuf.init(ctx.allocator, initial, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode);
    errdefer buf.deinit();
    while (in.len > 0 and len > 0) {
        const out_len = e.to_wchar.?(&in, &wchar_buf, &state);
        if (from >= out_len) {
            from -= out_len;
        } else {
            const needed = @min(out_len - from, len);
            try e.from_wchar.?(wchar_buf[from .. from + needed], &buf, in.len == 0 or out_len >= len);
            from = 0;
            len -= needed;
        }
    }
    return buf.result();
}

// mb_get_substr
fn getSubstr(ctx: *NativeContext, input: []const u8, from_in: usize, len_in: usize, e: *const Encoding) RuntimeError![]u8 {
    var from = from_in;
    var len = len_in;
    if (len == 0 or (from >= input.len and e != &@import("cjk_sjis.zig").mbfl_encoding_sjis_mac)) {
        return ctx.allocator.alloc(u8, 0);
    }
    const flag = charLen(e);
    if (flag != 0) {
        from = std.math.mul(usize, from, flag) catch std.math.maxInt(usize);
        len = std.math.mul(usize, len, flag) catch std.math.maxInt(usize);
        if (from >= input.len) return ctx.allocator.alloc(u8, 0);
        const rest = input[from..];
        return ctx.allocator.dupe(u8, rest[0..@min(len, rest.len)]);
    }
    return getSubstrSlow(ctx, input, from, len, e);
}

// ---- functions

fn mb_language(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const name = optStr(args, 0) orelse {
        const lang = globals.languageByNo(gl.language);
        return staticString(if (lang) |l| l.name else "");
    };
    // zend_alter_ini_entry: the handler decides, and the setting keeps
    // the new value on success
    if (!try globals.iniUpdate(ctx.vm, .{ .runtime = "mb_language" }, "mbstring.language", name)) {
        return argValueError(ctx, "mb_language", 1, "must be a valid language, \"{s}\" given", .{cstr(name)});
    }
    _ = try ctx.vm.setIni("mbstring.language", name);
    return boolResult(true);
}

fn mb_internal_encoding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const name = optStr(args, 0) orelse return staticString(gl.current_internal_encoding.name);
    const e = enc.byName(cstr(name)) orelse return argValueError(ctx, "mb_internal_encoding", 1, "must be a valid encoding, \"{s}\" given", .{cstr(name)});
    gl.current_internal_encoding = e;
    gl.internal_encoding_set = true;
    return boolResult(true);
}

fn mb_http_input(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    var e: ?*const Encoding = null;
    if (optStr(args, 0)) |t| {
        if (t.len != 1) return argValueError(ctx, "mb_http_input", 1, "must be one of \"G\", \"P\", \"C\", \"S\", \"I\", or \"L\"", .{});
        switch (t[0]) {
            'G', 'g' => e = gl.http_input_identify_get,
            'P', 'p' => e = gl.http_input_identify_post,
            'C', 'c' => e = gl.http_input_identify_cookie,
            'S', 's' => e = gl.http_input_identify_string,
            'I', 'i' => {
                const arr = try ctx.createArray();
                for (gl.http_input_list.items) |x| try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(x.name) });
                return NativeResult.borrowed(.{ .array = arr });
            },
            'L', 'l' => {
                if (gl.http_input_list.items.len == 0) return boolResult(false);
                var out: std.ArrayListUnmanaged(u8) = .empty;
                errdefer out.deinit(ctx.allocator);
                for (gl.http_input_list.items, 0..) |x, i| {
                    if (i > 0) try out.append(ctx.allocator, ',');
                    try out.appendSlice(ctx.allocator, x.name);
                }
                return ownedString(ctx, try out.toOwnedSlice(ctx.allocator));
            },
            else => return argValueError(ctx, "mb_http_input", 1, "must be one of \"G\", \"P\", \"C\", \"S\", \"I\", or \"L\"", .{}),
        }
    } else {
        e = gl.http_input_identify;
    }
    if (e) |x| return staticString(x.name);
    return boolResult(false);
}

fn mb_http_output(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const name = optStr(args, 0) orelse return staticString(gl.current_http_output_encoding.name);
    // Z_PARAM_PATH refuses NUL bytes
    if (std.mem.indexOfScalar(u8, name, 0) != null) {
        return throwError(ctx, "ValueError", "mb_http_output(): Argument #1 ($encoding) must not contain any null bytes", .{});
    }
    const e = globals.encodingOrPass(name) orelse return argValueError(ctx, "mb_http_output", 1, "must be a valid encoding, \"{s}\" given", .{name});
    gl.http_output_set = true;
    gl.current_http_output_encoding = e;
    return boolResult(true);
}

fn mb_detect_order(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const v = try arrayOrString(ctx, arg(args, 0));
    if (v != .string and v != .array) {
        const arr = try ctx.createArray();
        for (gl.current_detect_order_list.items) |x| try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(x.name) });
        return NativeResult.borrowed(.{ .array = arr });
    }
    var list: EncList = .empty;
    defer list.deinit(ctx.allocator);
    if (v == .array) {
        try parseEncodingArray(ctx, "mb_detect_order", v.array, 1, &list);
    } else {
        try parseEncodingList(ctx, "mb_detect_order", v.string.bytes(), 1, &list);
    }
    if (list.items.len == 0) return argValueError(ctx, "mb_detect_order", 1, "must specify at least one encoding", .{});
    gl.current_detect_order_list.clearRetainingCapacity();
    try gl.current_detect_order_list.appendSlice(ctx.vm.allocator, list.items);
    return boolResult(true);
}

fn mb_substitute_character(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const v = arg(args, 0);
    switch (v) {
        .null, .undef => {
            return switch (gl.current_filter_illegal_mode) {
                mbfl.ILLEGAL_MODE_NONE => staticString("none"),
                mbfl.ILLEGAL_MODE_LONG => staticString("long"),
                mbfl.ILLEGAL_MODE_ENTITY => staticString("entity"),
                else => intResult(gl.current_filter_illegal_substchar),
            };
        },
        .string => |s| {
            const t = s.bytes();
            if (std.ascii.eqlIgnoreCase(t, "none")) {
                gl.current_filter_illegal_mode = mbfl.ILLEGAL_MODE_NONE;
            } else if (std.ascii.eqlIgnoreCase(t, "long")) {
                gl.current_filter_illegal_mode = mbfl.ILLEGAL_MODE_LONG;
            } else if (std.ascii.eqlIgnoreCase(t, "entity")) {
                gl.current_filter_illegal_mode = mbfl.ILLEGAL_MODE_ENTITY;
            } else {
                return argValueError(ctx, "mb_substitute_character", 1, "must be \"none\", \"long\", \"entity\" or a valid codepoint", .{});
            }
            return boolResult(true);
        },
        else => {
            const cp = Value.toInt(v);
            if (cp < 0 or cp >= 0x110000 or (cp >= 0xd800 and cp <= 0xdfff)) {
                return argValueError(ctx, "mb_substitute_character", 1, "is not a valid codepoint", .{});
            }
            gl.current_filter_illegal_mode = mbfl.ILLEGAL_MODE_CHAR;
            gl.current_filter_illegal_substchar = @intCast(cp);
            return boolResult(true);
        },
    }
}

fn mb_preferred_mime_name(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const name = cstr(str(args, 0));
    const e = enc.byName(name) orelse return argValueError(ctx, "mb_preferred_mime_name", 1, "must be a valid encoding, \"{s}\" given", .{name});
    if (enc.preferredMimeName(e)) |m| return staticString(m);
    try warning(ctx, "mb_preferred_mime_name", "No MIME preferred name corresponding to \"{s}\"", .{name});
    return boolResult(false);
}

fn appendPiece(ctx: *NativeContext, arr: *PhpArray, bytes: []const u8) RuntimeError!void {
    const s = try Value.String.create(ctx.allocator, bytes);
    defer s.release();
    try arr.append(ctx.allocator, .{ .string = s });
}

fn appendOwnedPiece(ctx: *NativeContext, arr: *PhpArray, bytes: []u8) RuntimeError!void {
    const s = try Value.String.adopt(ctx.allocator, bytes);
    defer s.release();
    try arr.append(ctx.allocator, .{ .string = s });
}

fn mb_str_split(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    var split_len: i64 = optInt(args, 1) orelse 1;
    if (split_len <= 0) return argValueError(ctx, "mb_str_split", 2, "must be greater than 0", .{});
    if (split_len > std.math.maxInt(u32) / 4) return argValueError(ctx, "mb_str_split", 2, "is too large", .{});
    if (split_len > s.len) split_len = @intCast(s.len);
    const e = try getEncoding(ctx, "mb_str_split", optStr(args, 2), 3);
    const arr = try ctx.createArray();
    const result = NativeResult.borrowed(.{ .array = arr });
    if (s.len == 0) return result;
    const n: usize = @intCast(split_len);
    const cl = charLen(e);
    if (cl != 0) {
        const chunk_len = cl * n;
        var p: usize = 0;
        while (p < s.len) : (p += chunk_len) try appendPiece(ctx, arr, s[p..@min(s.len, p + chunk_len)]);
    } else if (e.mblen_table) |tbl| {
        var p: usize = 0;
        while (p < s.len) {
            const chunk = p;
            var count: usize = 0;
            while (count < n and p < s.len) : (count += 1) p += tbl[s[p]];
            if (p > s.len) p = s.len;
            try appendPiece(ctx, arr, s[chunk..p]);
        }
    } else {
        const gl = try g(ctx);
        var wchar_buf: [128]u32 = undefined;
        var in = s;
        var state: u32 = 0;
        var char_count: usize = 0;
        var buf: mbfl.ConvertBuf = undefined;
        var buf_live = false;
        errdefer if (buf_live) buf.deinit();
        while (in.len > 0) {
            const out_len = e.to_wchar.?(&in, &wchar_buf, &state);
            var i: usize = 0;
            if (char_count > 0) {
                if (out_len >= n - char_count) {
                    try e.from_wchar.?(wchar_buf[0 .. n - char_count], &buf, true);
                    i += n - char_count;
                    char_count = 0;
                    buf_live = false;
                    try appendOwnedPiece(ctx, arr, try buf.result());
                } else {
                    try e.from_wchar.?(wchar_buf[0..out_len], &buf, in.len == 0);
                    char_count += out_len;
                    continue;
                }
            }
            while (i < out_len) {
                buf = try mbfl.ConvertBuf.init(ctx.allocator, n, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode);
                buf_live = true;
                if (out_len - i >= n) {
                    try e.from_wchar.?(wchar_buf[i .. i + n], &buf, true);
                    i += n;
                    buf_live = false;
                    try appendOwnedPiece(ctx, arr, try buf.result());
                } else {
                    try e.from_wchar.?(wchar_buf[i..out_len], &buf, in.len == 0);
                    char_count = out_len - i;
                    break;
                }
            }
        }
        if (char_count > 0) {
            buf_live = false;
            try appendOwnedPiece(ctx, arr, try buf.result());
        }
    }
    return result;
}

fn mb_strlen(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    const e = try getEncoding(ctx, "mb_strlen", optStr(args, 1), 2);
    return intResult(getStrlen(s, e));
}

fn strposCommon(ctx: *NativeContext, args: []const Value, comptime func: []const u8, comptime reverse: bool, comptime ci: bool) RuntimeError!NativeResult {
    const haystack = str(args, 0);
    const needle = str(args, 1);
    const offset = optInt(args, 2) orelse 0;
    const e = try getEncoding(ctx, func, optStr(args, 3), 4);
    const n = if (ci) try stripos(ctx, reverse, haystack, needle, offset, e) else try findStrpos(ctx, haystack, needle, e, offset, reverse);
    if (!isError(n)) return intResult(n);
    try handleStrposError(ctx, func, n);
    return boolResult(false);
}

fn mb_strpos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strposCommon(ctx, args, "mb_strpos", false, false);
}
fn mb_strrpos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strposCommon(ctx, args, "mb_strrpos", true, false);
}
fn mb_stripos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strposCommon(ctx, args, "mb_stripos", false, true);
}
fn mb_strripos(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strposCommon(ctx, args, "mb_strripos", true, true);
}

fn strstrVariant(ctx: *NativeContext, args: []const Value, comptime func: []const u8, comptime reverse: bool, comptime ci: bool) RuntimeError!NativeResult {
    const haystack = str(args, 0);
    const needle = str(args, 1);
    const part = arg(args, 2).isTruthy();
    const e = try getEncoding(ctx, func, optStr(args, 3), 4);
    const n = if (ci) try stripos(ctx, reverse, haystack, needle, 0, e) else try findStrpos(ctx, haystack, needle, e, 0, reverse);
    if (isError(n)) return boolResult(false);
    const out = if (part) try getSubstr(ctx, haystack, 0, n, e) else try getSubstr(ctx, haystack, n, SUBSTR_UNTIL_END, e);
    return ownedString(ctx, out);
}

fn mb_strstr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strstrVariant(ctx, args, "mb_strstr", false, false);
}
fn mb_strrchr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strstrVariant(ctx, args, "mb_strrchr", true, false);
}
fn mb_stristr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strstrVariant(ctx, args, "mb_stristr", false, true);
}
fn mb_strrichr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return strstrVariant(ctx, args, "mb_strrichr", true, true);
}

fn mb_substr_count(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const haystack = str(args, 0);
    const needle = str(args, 1);
    if (needle.len == 0) return argValueError(ctx, "mb_substr_count", 2, "must not be empty", .{});
    const e = try getEncoding(ctx, "mb_substr_count", optStr(args, 2), 3);
    // valid utf-8 converts to itself, so converting always gives php's
    // result for the utf-8 family
    const h = try convert(ctx, haystack, e, enc.utf_8, 0, mbfl.ILLEGAL_MODE_BADUTF8, null);
    defer ctx.allocator.free(h);
    const n = try convert(ctx, needle, e, enc.utf_8, 0, mbfl.ILLEGAL_MODE_BADUTF8, null);
    defer ctx.allocator.free(n);
    if (!isUtf8No(e.no_encoding) and n.len == 0) return argValueError(ctx, "mb_substr_count", 2, "must not be empty", .{});
    var result: usize = 0;
    if (h.len >= n.len) {
        var p: usize = 0;
        while (memnstr(h, p, n, h.len)) |at| {
            p = at + n.len;
            result += 1;
        }
    }
    return intResult(result);
}

fn mb_substr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    const from = optInt(args, 1) orelse 0;
    const len_opt = optInt(args, 2);
    if (from == std.math.minInt(i64)) return argValueError(ctx, "mb_substr", 2, "must be between {d} and {d}", .{ std.math.minInt(i64) + 1, std.math.maxInt(i64) });
    if (len_opt) |l| if (l == std.math.minInt(i64)) return argValueError(ctx, "mb_substr", 3, "must be between {d} and {d}", .{ std.math.minInt(i64) + 1, std.math.maxInt(i64) });
    const e = try getEncoding(ctx, "mb_substr", optStr(args, 3), 4);
    var mblen: usize = 0;
    if (from < 0 or (len_opt != null and len_opt.? < 0)) mblen = getStrlen(s, e);
    const real_from: usize = if (from >= 0) @intCast(from) else if (@as(u64, @intCast(-from)) < mblen) mblen - @as(usize, @intCast(-from)) else 0;
    var real_len: usize = undefined;
    if (len_opt) |len| {
        if (len >= 0) {
            real_len = @intCast(len);
        } else if (real_from < mblen and @as(u64, @intCast(-len)) < mblen - real_from) {
            real_len = (mblen - real_from) - @as(usize, @intCast(-len));
        } else real_len = 0;
    } else real_len = SUBSTR_UNTIL_END;
    return ownedString(ctx, try getSubstr(ctx, s, real_from, real_len, e));
}

fn mb_strcut(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    var from = optInt(args, 1) orelse 0;
    const e = try getEncoding(ctx, "mb_strcut", optStr(args, 3), 4);
    const slen: i64 = @intCast(s.len);
    var len = optInt(args, 2) orelse slen;
    if (from < 0) {
        from = slen + from;
        if (from < 0) from = 0;
    }
    if (len < 0) {
        len = (slen - from) + len;
        if (len < 0) len = 0;
    }
    if (from > slen or len == 0) return staticString("");
    const ufrom: usize = @intCast(from);
    const ulen: usize = @intCast(len);
    if (e.cut) |cut| return ownedString(ctx, try cut(ctx.allocator, s, ufrom, ulen));
    const cl = charLen(e);
    if (cl != 0) {
        const start = ufrom & ~@as(usize, cl - 1);
        var l = ulen;
        if (l > s.len - start) l = s.len - start;
        return NativeResult.copyString(ctx.allocator, s[start .. start + (l & ~@as(usize, cl - 1))]);
    }
    if (e.mblen_table) |tbl| {
        var p: usize = 0;
        var m: usize = 0;
        while (p < ufrom) {
            m = tbl[s[p]];
            p += m;
        }
        if (p > ufrom) p -= m;
        const start = p;
        var end: usize = undefined;
        if (ulen >= s.len - start) {
            end = s.len;
        } else {
            const q = p + ulen;
            while (p < q) {
                m = tbl[s[p]];
                p += m;
            }
            if (p > q) p -= m;
            end = p;
        }
        return NativeResult.copyString(ctx.allocator, s[start..end]);
    }
    return ownedString(ctx, try strcutStateful(ctx, s, ufrom, ulen, e));
}

// mbfl_strcut for encodings with neither a fixed width nor a length table
// (the stateful ones: UTF-7, ISO-2022-*, HZ and the transfer encodings).
// php feeds its legacy byte-at-a-time filters; this decodes prefixes with
// the new converters and keeps the longest whole-character cut whose
// encoding fits in `length` bytes
fn strcutStateful(ctx: *NativeContext, s: []const u8, from_in: usize, length_in: usize, e: *const Encoding) RuntimeError![]u8 {
    const gl = try g(ctx);
    const from = @min(from_in, s.len);
    // decode the whole string, remembering where each code point starts
    var starts: std.ArrayListUnmanaged(usize) = .empty;
    defer starts.deinit(ctx.allocator);
    var wchars: std.ArrayListUnmanaged(u32) = .empty;
    defer wchars.deinit(ctx.allocator);
    var in = s;
    var state: u32 = 0;
    var buf1: [mbfl.MIN_WCHAR_BUFSIZE]u32 = undefined;
    while (in.len > 0) {
        const before = s.len - in.len;
        // a few code points at a time, so each maps near the bytes it came from
        const n = e.to_wchar.?(&in, &buf1, &state);
        for (buf1[0..n]) |w| {
            try wchars.append(ctx.allocator, w);
            try starts.append(ctx.allocator, before);
        }
    }
    var first: usize = 0;
    while (first < starts.items.len and starts.items[first] < from) first += 1;
    var length = length_in;
    if (length > s.len - from) length = s.len - from;
    var best: []u8 = try ctx.allocator.alloc(u8, 0);
    errdefer ctx.allocator.free(best);
    var count: usize = 1;
    while (first + count <= wchars.items.len) : (count += 1) {
        var buf = try mbfl.ConvertBuf.init(ctx.allocator, length, gl.current_filter_illegal_substchar, mbfl.ILLEGAL_MODE_NONE);
        errdefer buf.deinit();
        try e.from_wchar.?(wchars.items[first .. first + count], &buf, true);
        if (buf.len() > length) {
            buf.deinit();
            break;
        }
        ctx.allocator.free(best);
        best = try buf.result();
    }
    return best;
}

// character_width
fn characterWidth(c: u32) usize {
    if (c < 0x1100) return 1;
    var lo: usize = 0;
    var hi: usize = eaw.mbfl_eaw_table.len;
    while (lo < hi) {
        const probe = (lo + hi) / 2;
        if (c < eaw.mbfl_eaw_table[probe][0]) {
            hi = probe;
        } else if (c > eaw.mbfl_eaw_table[probe][1]) {
            lo = probe + 1;
        } else return 2;
    }
    return 1;
}

fn getStrwidth(s: []const u8, e: *const Encoding) usize {
    var width: usize = 0;
    var wchar_buf: [128]u32 = undefined;
    var in = s;
    var state: u32 = 0;
    while (in.len > 0) {
        const n = e.to_wchar.?(&in, &wchar_buf, &state);
        for (wchar_buf[0..n]) |w| width += characterWidth(w);
    }
    return width;
}

fn mb_strwidth(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    const e = try getEncoding(ctx, "mb_strwidth", optStr(args, 1), 2);
    return intResult(getStrwidth(s, e));
}

// mb_trim_string
fn trimString(ctx: *NativeContext, input: []const u8, marker: []const u8, e: *const Encoding, from_in: usize, width_in: usize) RuntimeError![]u8 {
    const gl = try g(ctx);
    var from = from_in;
    var width = width_in;
    var wchar_buf: [128]u32 = undefined;
    var in = input;
    var state: u32 = 0;
    var remaining_width = width;
    var to_skip = from;
    var out_len: usize = 0;
    var first_call = true;
    var input_err = false;
    var restart: ?bool = null;
    outer: while (in.len > 0) {
        out_len = e.to_wchar.?(&in, &wchar_buf, &state);
        if (out_len <= to_skip) {
            to_skip -= out_len;
        } else {
            var i = to_skip;
            while (i < out_len) : (i += 1) {
                const w = wchar_buf[i];
                const cw = characterWidth(w);
                if (w == mbfl.BAD_INPUT) input_err = true;
                if (remaining_width < cw) {
                    const marker_width = getStrwidth(marker, e);
                    if (width <= marker_width) return ctx.allocator.dupe(u8, marker);
                    width -= marker_width;
                    restart = !first_call;
                    break :outer;
                }
                remaining_width -= cw;
            }
            to_skip = 0;
        }
        first_call = false;
    }
    const do_restart = restart orelse {
        if (!input_err) {
            if (from == 0) return ctx.allocator.dupe(u8, input);
            return getSubstr(ctx, input, from, SUBSTR_UNTIL_END, e);
        }
        return getSubstrSlow(ctx, input, from, SUBSTR_UNTIL_END, e);
    };
    var buf = try mbfl.ConvertBuf.init(ctx.allocator, width, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode);
    errdefer buf.deinit();
    if (do_restart) {
        in = input;
        state = 0;
    }
    var use_current = !do_restart;
    done: while (true) {
        if (!use_current) out_len = e.to_wchar.?(&in, &wchar_buf, &state);
        use_current = false;
        if (out_len <= from) {
            from -= out_len;
        } else {
            var i = from;
            while (i < out_len) : (i += 1) {
                const cw = characterWidth(wchar_buf[i]);
                if (width < cw) {
                    try e.from_wchar.?(wchar_buf[from..i], &buf, true);
                    break :done;
                }
                width -= cw;
            }
            try e.from_wchar.?(wchar_buf[from..out_len], &buf, false);
            from = 0;
        }
    }
    try buf.appends(marker);
    return buf.result();
}

fn mb_strimwidth(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    var from = optInt(args, 1) orelse 0;
    var width = optInt(args, 2) orelse 0;
    const marker = str(args, 3);
    const e = try getEncoding(ctx, "mb_strimwidth", optStr(args, 4), 5);
    if (from != 0) {
        const slen: i64 = @intCast(getStrlen(s, e));
        if (from < 0) from += slen;
        if (from < 0 or from > slen) return argValueError(ctx, "mb_strimwidth", 2, "is out of range", .{});
    }
    if (width < 0) {
        try deprecated(ctx, "mb_strimwidth", "passing a negative integer to argument #3 ($width) is deprecated", .{});
        width += @intCast(getStrwidth(s, e));
        if (from > 0) {
            const trimmed = try getSubstr(ctx, s, 0, @intCast(from), e);
            defer ctx.allocator.free(trimmed);
            width -= @intCast(getStrwidth(trimmed, e));
        }
        if (width < 0) return argValueError(ctx, "mb_strimwidth", 3, "is out of range", .{});
    }
    return ownedString(ctx, try trimString(ctx, s, marker, e, @intCast(from), @intCast(width)));
}

// php_mb_convert_encoding: auto-detects when given several candidates
fn convertEncoding(ctx: *NativeContext, func: []const u8, s: []const u8, to: *const Encoding, from_list: []const *const Encoding) RuntimeError!?[]u8 {
    const gl = try g(ctx);
    var from = from_list[0];
    if (from_list.len > 1) {
        const strings = [_][]const u8{s};
        from = guessEncodingForStrings(&strings, from_list, gl.strict_detection, true) orelse {
            try warning(ctx, func, "Unable to detect character encoding", .{});
            return null;
        };
    }
    return try convertEx(ctx, s, to, from);
}

fn convertRecursive(ctx: *NativeContext, input: *PhpArray, to: *const Encoding, from_list: []const *const Encoding, seen: *std.ArrayListUnmanaged(*PhpArray)) RuntimeError!?*PhpArray {
    for (seen.items) |a| if (a == input) {
        try warning(ctx, "mb_convert_encoding", "Cannot convert recursively referenced values", .{});
        return null;
    };
    try seen.append(ctx.allocator, input);
    defer _ = seen.pop();
    const output = try ctx.createArray();
    for (input.entries.items) |entry| {
        var key = entry.key;
        var key_owned: ?Value.String = null;
        defer if (key_owned) |k| k.release();
        if (key == .string) {
            const converted = (try convertEncoding(ctx, "mb_convert_encoding", key.string.bytes(), to, from_list)) orelse continue;
            key_owned = try Value.String.adopt(ctx.allocator, converted);
            key = .{ .string = key_owned.? };
        }
        const v = if (entry.ref) |r| r.* else entry.value;
        switch (v) {
            .string => |sv| {
                const converted = (try convertEncoding(ctx, "mb_convert_encoding", sv.bytes(), to, from_list)) orelse continue;
                const cs = try Value.String.adopt(ctx.allocator, converted);
                defer cs.release();
                if (!output.contains(key)) try output.set(ctx.allocator, key, .{ .string = cs });
            },
            .null, .bool, .int, .float => {
                if (!output.contains(key)) try output.set(ctx.allocator, key, v);
            },
            .array => |child| {
                const sub = (try convertRecursive(ctx, child, to, from_list, seen)) orelse try ctx.createArray();
                if (!output.contains(key)) try output.set(ctx.allocator, key, .{ .array = sub });
            },
            else => {
                try warning(ctx, "mb_convert_encoding", "Object is not supported", .{});
                continue;
            },
        }
    }
    return output;
}

// remove_non_encodings_from_elist
fn removeNonEncodings(list: *EncList) void {
    var j: usize = 0;
    for (list.items) |e| {
        if (@backingInt(e.no_encoding) <= @backingInt(NoEncoding.charset_min)) continue;
        list.items[j] = e;
        j += 1;
    }
    list.shrinkRetainingCapacity(j);
}

fn mb_convert_encoding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const input = try arrayOrString(ctx, arg(args, 0));
    const to = try getEncoding(ctx, "mb_convert_encoding", str(args, 1), 2);
    var list: EncList = .empty;
    defer list.deinit(ctx.allocator);
    const from_v = try arrayOrString(ctx, arg(args, 2));
    if (from_v == .array) {
        try parseEncodingArray(ctx, "mb_convert_encoding", from_v.array, 3, &list);
    } else if (from_v == .string) {
        try parseEncodingList(ctx, "mb_convert_encoding", from_v.string.bytes(), 3, &list);
    } else {
        try list.append(ctx.allocator, gl.current_internal_encoding);
    }
    if (list.items.len > 1) removeNonEncodings(&list);
    if (list.items.len == 0) return argValueError(ctx, "mb_convert_encoding", 3, "must specify at least one encoding", .{});
    if (input == .array) {
        var seen: std.ArrayListUnmanaged(*PhpArray) = .empty;
        defer seen.deinit(ctx.allocator);
        const out = (try convertRecursive(ctx, input.array, to, list.items, &seen)) orelse return NativeResult.scalar(.null);
        return NativeResult.borrowed(.{ .array = out });
    }
    const out = (try convertEncoding(ctx, "mb_convert_encoding", if (input == .string) input.string.bytes() else "", to, list.items)) orelse return boolResult(false);
    return ownedString(ctx, out);
}

fn convertCase(ctx: *NativeContext, mode: unicode.CaseMode, s: []const u8, e: *const Encoding) RuntimeError![]u8 {
    const gl = try g(ctx);
    return unicode.convertCase(ctx.allocator, mode, s, e, e, gl.current_filter_illegal_mode, gl.current_filter_illegal_substchar);
}

fn mb_convert_case(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    const mode = optInt(args, 1) orelse 0;
    const e = try getEncoding(ctx, "mb_convert_case", optStr(args, 2), 3);
    if (mode < 0 or mode >= 8) return argValueError(ctx, "mb_convert_case", 2, "must be one of the MB_CASE_* constants", .{});
    return ownedString(ctx, try convertCase(ctx, @fromBackingInt(@intCast(mode)), s, e));
}

fn mb_strtoupper(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const e = try getEncoding(ctx, "mb_strtoupper", optStr(args, 1), 2);
    return ownedString(ctx, try convertCase(ctx, .upper, str(args, 0), e));
}

fn mb_strtolower(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const e = try getEncoding(ctx, "mb_strtolower", optStr(args, 1), 2);
    return ownedString(ctx, try convertCase(ctx, .lower, str(args, 0), e));
}

fn ulcfirst(ctx: *NativeContext, args: []const Value, comptime func: []const u8, mode: unicode.CaseMode) RuntimeError!NativeResult {
    const s = str(args, 0);
    const e = try getEncoding(ctx, func, optStr(args, 1), 2);
    const first = try getSubstr(ctx, s, 0, 1, e);
    defer ctx.allocator.free(first);
    const head = try convertCase(ctx, mode, first, e);
    defer ctx.allocator.free(head);
    if (std.mem.eql(u8, first, head)) return NativeResult.share(args[0]);
    const second = try getSubstr(ctx, s, 1, SUBSTR_UNTIL_END, e);
    defer ctx.allocator.free(second);
    return ownedString(ctx, try std.mem.concat(ctx.allocator, u8, &.{ head, second }));
}

fn mb_ucfirst(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return ulcfirst(ctx, args, "mb_ucfirst", .title);
}

fn mb_lcfirst(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return ulcfirst(ctx, args, "mb_lcfirst", .lower);
}

const MB_LTRIM = 1;
const MB_RTRIM = 2;
const MB_BOTH_TRIM = 3;

const TrimSet = struct {
    list: []const u32,
    map: ?*const std.AutoHashMapUnmanaged(u32, void) = null,

    fn has(self: TrimSet, w: u32) bool {
        if (self.map) |m| return m.contains(w);
        return std.mem.indexOfScalar(u32, self.list, w) != null;
    }
};

// trim_each_wchar
fn trimEachWchar(ctx: *NativeContext, s: []const u8, set: TrimSet, mode_in: u32, e: *const Encoding) RuntimeError!?[]u8 {
    var mode = mode_in;
    var wchar_buf: [128]u32 = undefined;
    var in = s;
    var state: u32 = 0;
    var left: usize = 0;
    var right: usize = 0;
    var total_len: usize = 0;
    while (in.len > 0) {
        const out_len = e.to_wchar.?(&in, &wchar_buf, &state);
        total_len += out_len;
        for (wchar_buf[0..out_len]) |w| {
            if (set.has(w)) {
                if (mode & MB_LTRIM != 0) left += 1;
                if (mode & MB_RTRIM != 0) right += 1;
            } else {
                mode &= ~@as(u32, MB_LTRIM);
                if (mode & MB_RTRIM != 0) right = 0;
            }
        }
    }
    if (left == 0 and right == 0) return null;
    return try getSubstr(ctx, s, left, total_len -% (right + left), e);
}

const trim_default_chars = [_]u32{
    0x20,   0x0C,   0x0A,   0x0D,   0x09,   0x0B,   0x00,   0xA0,   0x1680,
    0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008,
    0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0x85,   0x180E,
};

fn doTrim(ctx: *NativeContext, args: []const Value, comptime func: []const u8, mode: u32) RuntimeError!NativeResult {
    const s = str(args, 0);
    const what = optStr(args, 1);
    const e = try getEncoding(ctx, func, optStr(args, 2), 3);
    var result: ?[]u8 = null;
    if (what) |w| {
        // mb_trim_what_chars: four characters or fewer are searched in a list
        var wchar_buf: [128]u32 = undefined;
        var in = w;
        var state: u32 = 0;
        var map: std.AutoHashMapUnmanaged(u32, void) = .empty;
        defer map.deinit(ctx.allocator);
        var hashed = false;
        var short: ?[]const u32 = null;
        while (in.len > 0) {
            const n = e.to_wchar.?(&in, &wchar_buf, &state);
            if (n <= 4 and !hashed) {
                short = wchar_buf[0..n];
                break;
            }
            hashed = true;
            for (wchar_buf[0..n]) |x| try map.put(ctx.allocator, x, {});
        }
        if (short) |list| {
            result = try trimEachWchar(ctx, s, .{ .list = list }, mode, e);
        } else if (hashed) {
            result = try trimEachWchar(ctx, s, .{ .list = &.{}, .map = &map }, mode, e);
        }
    } else {
        result = try trimEachWchar(ctx, s, .{ .list = &trim_default_chars }, mode, e);
    }
    if (result) |r| return ownedString(ctx, r);
    return NativeResult.share(args[0]);
}

fn mb_trim(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return doTrim(ctx, args, "mb_trim", MB_BOTH_TRIM);
}
fn mb_ltrim(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return doTrim(ctx, args, "mb_ltrim", MB_LTRIM);
}
fn mb_rtrim(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return doTrim(ctx, args, "mb_rtrim", MB_RTRIM);
}

// ---- encoding detection

// estimate_demerits
fn estimateDemerits(w: u32) u64 {
    if (w > 0xFFFF) return 40;
    if (w >= 0x21 and w <= 0x2F) return 6;
    if ((rare.rare_codepoint_bitvec[w >> 5] >> @intCast(w & 0x1F)) & 1 != 0) return 30;
    return 1;
}

const Candidate = struct {
    enc: *const Encoding,
    in: []const u8 = "",
    demerits: u64 = 0,
    state: u32 = 0,
    multiplier: f32 = 1.0,
};

// php_mb_check_encoding
pub fn checkEncoding(s: []const u8, e: *const Encoding) bool {
    if (e.check) |check| return check(s);
    var wchar_buf: [128]u32 = undefined;
    var in = s;
    var state: u32 = 0;
    // a few code points first: a wrong encoding usually shows at once
    var n = e.to_wchar.?(&in, wchar_buf[0..8], &state);
    for (wchar_buf[0..n]) |w| if (w == mbfl.BAD_INPUT) return false;
    while (in.len > 0) {
        n = e.to_wchar.?(&in, &wchar_buf, &state);
        for (wchar_buf[0..n]) |w| if (w == mbfl.BAD_INPUT) return false;
    }
    return true;
}

// mb_guess_encoding_for_strings
pub fn guessEncodingForStrings(strings: []const []const u8, elist: []const *const Encoding, strict: bool, order_significant: bool) ?*const Encoding {
    if (elist.len == 0) return null;
    if (elist.len == 1) {
        if (strict) {
            var k = strings.len;
            while (k > 0) {
                k -= 1;
                if (!checkEncoding(strings[k], elist[0])) return null;
            }
        }
        return elist[0];
    }
    if (strings.len == 1 and strings[0].len == 0) return elist[0];
    var array_buf: [96]Candidate = undefined;
    var array: []Candidate = array_buf[0..0];
    var heap: ?[]Candidate = null;
    defer if (heap) |h| std.heap.page_allocator.free(h);
    if (elist.len > array_buf.len) {
        heap = std.heap.page_allocator.alloc(Candidate, elist.len) catch return null;
        array = heap.?[0..0];
    }
    const storage = if (heap) |h| h else array_buf[0..];
    // init_candidate_array
    var length: usize = 0;
    for (elist, 0..) |e, i| {
        storage[length] = .{ .enc = e };
        if (e.check) |check| {
            var skip = false;
            for (strings) |s| {
                if (!check(s)) {
                    if (strict) {
                        skip = true;
                        break;
                    }
                    storage[length].demerits +%= 500;
                }
            }
            if (skip) continue;
        }
        storage[length].multiplier = if (order_significant) @floatCast(1.0 + ((0.3 * @as(f64, @floatFromInt(i))) / @as(f64, @floatFromInt(elist.len)))) else 1.0;
        length += 1;
    }
    array = storage[0..length];
    var k = strings.len;
    while (k > 0) {
        k -= 1;
        startString(array, strings[k]);
        length = countDemerits(storage, length, strict);
        array = storage[0..length];
        if (length == 0) return null;
    }
    var best: usize = 0;
    for (1..array.len) |i| {
        if (array[i].demerits < array[best].demerits) best = i;
    }
    return array[best].enc;
}

fn startString(array: []Candidate, s: []const u8) void {
    for (array) |*c| {
        c.in = s;
        if (c.enc == enc.utf_8) {
            if (s.len >= 3 and s[0] == 0xEF and s[1] == 0xBB and s[2] == 0xBF) c.in = s[3..];
        } else if (c.enc == enc.utf_16be) {
            if (s.len >= 2 and s[0] == 0xFE and s[1] == 0xFF) c.in = s[2..];
        } else if (c.enc == enc.utf_16le) {
            if (s.len >= 2 and s[0] == 0xFF and s[1] == 0xFE) c.in = s[2..];
        }
    }
}

fn countDemerits(array: []Candidate, length_in: usize, strict: bool) usize {
    var length = length_in;
    var wchar_buf: [128]u32 = undefined;
    var finished: usize = 0;
    for (array[0..length]) |c| {
        if (c.in.len == 0) finished += 1;
    }
    // the scaled counts compound over many strings and wrap, as php's uint64_t does
    while ((strict or length > 1) and finished < length) {
        var i = length;
        while (i > 0) {
            i -= 1;
            if (array[i].in.len == 0) continue;
            const e = array[i].enc;
            var out_len = e.to_wchar.?(&array[i].in, &wchar_buf, &array[i].state);
            var eliminated = false;
            while (out_len > 0) {
                out_len -= 1;
                const w = wchar_buf[out_len];
                if (w == mbfl.BAD_INPUT) {
                    if (strict) {
                        length -= 1;
                        if (i < length) std.mem.copyForwards(Candidate, array[i..length], array[i + 1 .. length + 1]);
                        eliminated = true;
                        break;
                    }
                    array[i].demerits +%= 1000;
                } else {
                    array[i].demerits +%= estimateDemerits(w);
                }
            }
            if (eliminated) continue;
            if (array[i].in.len == 0) finished += 1;
        }
    }
    for (array[0..length]) |*c| {
        const d = @as(f64, @floatFromInt(c.demerits)) * @as(f64, c.multiplier);
        c.demerits = if (d < @as(f64, @floatFromInt(std.math.maxInt(u64)))) @intFromFloat(d) else std.math.maxInt(u64);
    }
    return length;
}

fn mb_detect_encoding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const s = str(args, 0);
    var order_significant = true;
    var list: EncList = .empty;
    defer list.deinit(ctx.allocator);
    const v = try arrayOrString(ctx, arg(args, 1));
    if (v == .array) {
        if (gl.all_encodings_list) |all| if (all == v.array) {
            order_significant = false;
        };
        try parseEncodingArray(ctx, "mb_detect_encoding", v.array, 2, &list);
    } else if (v == .string) {
        try parseEncodingList(ctx, "mb_detect_encoding", v.string.bytes(), 2, &list);
    } else {
        try list.appendSlice(ctx.allocator, gl.current_detect_order_list.items);
    }
    if (list.items.len == 0) return argValueError(ctx, "mb_detect_encoding", 2, "must specify at least one encoding", .{});
    removeNonEncodings(&list);
    if (list.items.len == 0) return boolResult(false);
    const strict = if (args.len < 3) gl.strict_detection else arg(args, 2).isTruthy();
    const ret = if (list.items.len == 1 and list.items[0] == enc.utf_8 and isValidUtf8(s))
        enc.utf_8
    else
        guessEncodingForStrings(&.{s}, list.items, strict, order_significant);
    if (ret) |e| return staticString(e.name);
    return boolResult(false);
}

fn mb_list_encodings(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    if (gl.all_encodings_list == null) {
        const arr = try ctx.vm.allocArray();
        for (enc.list) |e| try arr.append(ctx.vm.allocator, .{ .string = Value.String.borrowed(e.name) });
        arr.retain();
        gl.all_encodings_list = arr;
    }
    return NativeResult.share(.{ .array = gl.all_encodings_list.? });
}

fn mb_encoding_aliases(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const e = try getEncoding(ctx, "mb_encoding_aliases", str(args, 0), 1);
    const arr = try ctx.createArray();
    for (e.aliases) |a| try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(a) });
    return NativeResult.borrowed(.{ .array = arr });
}

fn checkStrEncoding(s: []const u8, e: *const Encoding) bool {
    if (e == enc.utf_8) return isValidUtf8(s);
    return checkEncoding(s, e);
}

fn checkEncodingRecursive(ctx: *NativeContext, vars: *PhpArray, e: *const Encoding, seen: *std.ArrayListUnmanaged(*PhpArray)) RuntimeError!bool {
    for (seen.items) |a| if (a == vars) {
        try warning(ctx, "mb_check_encoding", "Cannot not handle circular references", .{});
        return false;
    };
    try seen.append(ctx.allocator, vars);
    defer _ = seen.pop();
    for (vars.entries.items) |entry| {
        if (entry.key == .string and !checkStrEncoding(entry.key.string.bytes(), e)) return false;
        const v = if (entry.ref) |r| r.* else entry.value;
        switch (v) {
            .string => |sv| if (!checkStrEncoding(sv.bytes(), e)) return false,
            .array => |child| if (!try checkEncodingRecursive(ctx, child, e, seen)) return false,
            .int, .float, .null, .bool => {},
            else => return false,
        }
    }
    return true;
}

fn mb_check_encoding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const e = try getEncoding(ctx, "mb_check_encoding", optStr(args, 1), 2);
    const v = try arrayOrString(ctx, arg(args, 0));
    switch (v) {
        .array => |a| {
            var seen: std.ArrayListUnmanaged(*PhpArray) = .empty;
            defer seen.deinit(ctx.allocator);
            return boolResult(try checkEncodingRecursive(ctx, a, e, &seen));
        },
        .string => |s| return boolResult(checkStrEncoding(s.bytes(), e)),
        else => {
            try deprecated(ctx, "mb_check_encoding", "Calling mb_check_encoding() without argument is deprecated", .{});
            return boolResult(gl.illegalchars == 0);
        },
    }
}

// php_mb_is_unsupported_no_encoding
fn isUnsupportedNo(no: NoEncoding) bool {
    const n = @backingInt(no);
    return (n >= @backingInt(NoEncoding.invalid) and n <= @backingInt(NoEncoding.qprint)) or
        (n >= @backingInt(NoEncoding.utf7) and n <= @backingInt(NoEncoding.utf7imap)) or
        (n >= @backingInt(NoEncoding.jis) and n <= @backingInt(NoEncoding.@"2022jpms")) or
        (n >= @backingInt(NoEncoding.cp50220) and n <= @backingInt(NoEncoding.cp50222));
}

fn mb_ord(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    if (s.len == 0) return argValueError(ctx, "mb_ord", 1, "must not be empty", .{});
    const e = try getEncoding(ctx, "mb_ord", optStr(args, 1), 2);
    if (isUnsupportedNo(e.no_encoding)) return throwError(ctx, "ValueError", "mb_ord() does not support the \"{s}\" encoding", .{e.name});
    var wchar_buf: [mbfl.MIN_WCHAR_BUFSIZE]u32 = undefined;
    var in = s;
    var state: u32 = 0;
    const n = e.to_wchar.?(&in, &wchar_buf, &state);
    if (n == 0 or wchar_buf[0] == mbfl.BAD_INPUT) return boolResult(false);
    return intResult(wchar_buf[0]);
}

fn mb_chr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const cp = optInt(args, 0) orelse 0;
    const e = try getEncoding(ctx, "mb_chr", optStr(args, 1), 2);
    if (isUnsupportedNo(e.no_encoding)) return throwError(ctx, "ValueError", "mb_chr() does not support the \"{s}\" encoding", .{e.name});
    if (cp < 0 or cp > 0x10ffff) return boolResult(false);
    const c: u32 = @intCast(cp);
    if (isUtf8No(e.no_encoding)) {
        if (c > 0xd7ff and c < 0xe000) return boolResult(false);
        var out: [4]u8 = undefined;
        const n = std.unicode.utf8Encode(@intCast(c), &out) catch return boolResult(false);
        return NativeResult.copyString(ctx.allocator, out[0..n]);
    }
    const buf = [4]u8{ @truncate(c >> 24), @truncate(c >> 16), @truncate(c >> 8), @truncate(c) };
    const orig = gl.illegalchars;
    gl.illegalchars = 0;
    const ret = try convertEx(ctx, &buf, e, &@import("ucs4.zig").mbfl_encoding_ucs4be);
    const bad = gl.illegalchars != 0;
    gl.illegalchars = orig;
    if (bad) {
        ctx.allocator.free(ret);
        return boolResult(false);
    }
    return ownedString(ctx, ret);
}

fn mb_str_pad(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const input = str(args, 0);
    const pad_to_length = optInt(args, 1) orelse 0;
    const pad = if (args.len > 2) str(args, 2) else " ";
    const pad_type = optInt(args, 3) orelse 1;
    const e = try getEncoding(ctx, "mb_str_pad", optStr(args, 4), 5);
    const input_length = getStrlen(input, e);
    if (pad_to_length < 0 or @as(u64, @intCast(pad_to_length)) <= input_length) return NativeResult.share(args[0]);
    if (pad.len == 0) return argValueError(ctx, "mb_str_pad", 3, "must not be empty", .{});
    if (pad_type < 0 or pad_type > 2) return argValueError(ctx, "mb_str_pad", 4, "must be STR_PAD_LEFT, STR_PAD_RIGHT, or STR_PAD_BOTH", .{});
    const pad_length = getStrlen(pad, e);
    if (pad_length == 0) return argValueError(ctx, "mb_str_pad", 3, "must not be empty", .{});
    const num: usize = @as(usize, @intCast(pad_to_length)) - input_length;
    var left_pad: usize = 0;
    var right_pad: usize = 0;
    switch (pad_type) {
        1 => right_pad = num,
        0 => left_pad = num,
        else => {
            left_pad = num / 2;
            right_pad = num - left_pad;
        },
    }
    const left_rest = try getSubstr(ctx, pad, 0, left_pad % pad_length, e);
    defer ctx.allocator.free(left_rest);
    const right_rest = try getSubstr(ctx, pad, 0, right_pad % pad_length, e);
    defer ctx.allocator.free(right_rest);
    const left_bytes = std.math.mul(usize, left_pad / pad_length, pad.len) catch return throwError(ctx, "Error", "String size overflow", .{});
    const right_bytes = std.math.mul(usize, right_pad / pad_length, pad.len) catch return throwError(ctx, "Error", "String size overflow", .{});
    const total = left_bytes + left_rest.len + input.len + right_bytes + right_rest.len;
    const out = try ctx.allocator.alloc(u8, total);
    var p: usize = 0;
    for (0..left_pad / pad_length) |_| {
        @memcpy(out[p .. p + pad.len], pad);
        p += pad.len;
    }
    @memcpy(out[p .. p + left_rest.len], left_rest);
    p += left_rest.len;
    @memcpy(out[p .. p + input.len], input);
    p += input.len;
    for (0..right_pad / pad_length) |_| {
        @memcpy(out[p .. p + pad.len], pad);
        p += pad.len;
    }
    @memcpy(out[p .. p + right_rest.len], right_rest);
    return ownedString(ctx, out);
}

fn mb_scrub(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    const e = try getEncoding(ctx, "mb_scrub", optStr(args, 1), 2);
    if (e == enc.utf_8 and isValidUtf8(s)) return NativeResult.share(args[0]);
    return ownedString(ctx, try convertEx(ctx, s, e, e));
}

// ---- mb_convert_variables

fn collectStrings(v: Value, out: *std.ArrayListUnmanaged([]const u8), allocator: std.mem.Allocator, seen: *std.ArrayListUnmanaged(usize)) RuntimeError!bool {
    switch (v) {
        .string => |s| try out.append(allocator, s.bytes()),
        .array => |a| {
            const id = @intFromPtr(a);
            if (std.mem.indexOfScalar(usize, seen.items, id) != null) return true;
            try seen.append(allocator, id);
            defer _ = seen.pop();
            for (a.entries.items) |entry| {
                if (try collectStrings(if (entry.ref) |r| r.* else entry.value, out, allocator, seen)) return true;
            }
        },
        .object => |o| {
            const id = @intFromPtr(o);
            if (std.mem.indexOfScalar(usize, seen.items, id) != null) return true;
            try seen.append(allocator, id);
            defer _ = seen.pop();
            const obj = o.storage();
            // the property table: declared properties, then dynamic ones
            if (obj.slots) |slots| for (slots) |pv| {
                if (try collectStrings(pv, out, allocator, seen)) return true;
            };
            for (obj.properties.values()) |pv| {
                if (try collectStrings(pv, out, allocator, seen)) return true;
            }
        },
        else => {},
    }
    return false;
}

// mb_recursive_convert_variable on a value: a converted copy (an array is
// separated as php's SEPARATE_ARRAY does; references inside it convert
// through), objects convert their properties in place and come back as
// they were. null: a recursive structure
fn convertVariable(ctx: *NativeContext, arg_num: usize, v: Value, from: *const Encoding, to: *const Encoding, seen: *std.ArrayListUnmanaged(usize)) RuntimeError!?Value {
    switch (v) {
        .string => |s| {
            const out = try convertEx(ctx, s.bytes(), to, from);
            return .{ .string = try Value.String.adopt(ctx.allocator, out) };
        },
        .array => |a| {
            const id = @intFromPtr(a);
            if (std.mem.indexOfScalar(usize, seen.items, id) != null) return null;
            try seen.append(ctx.allocator, id);
            defer _ = seen.pop();
            const copy = try ctx.createArray();
            for (a.entries.items) |entry| {
                const ev = if (entry.ref) |r| r.* else entry.value;
                const converted = (try convertVariable(ctx, arg_num, ev, from, to, seen)) orelse return null;
                if (entry.ref) |r| {
                    if (converted == .string or converted == .array) {
                        ctx.vm.releaseValue(r.*);
                        r.* = converted;
                    }
                    try copy.set(ctx.allocator, entry.key, r.*);
                } else {
                    defer if (converted == .string) converted.string.release();
                    try copy.set(ctx.allocator, entry.key, converted);
                }
            }
            return .{ .array = copy };
        },
        .object => |o| {
            try deprecated(ctx, "mb_convert_variables", "Passing an object for argument #{d} $vars to mb_convert_variables() is deprecated, call get_object_vars() first instead", .{arg_num});
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            const id = @intFromPtr(o);
            if (std.mem.indexOfScalar(usize, seen.items, id) != null) return null;
            try seen.append(ctx.allocator, id);
            defer _ = seen.pop();
            const obj = o.storage();
            // declared properties (an uninitialized typed one is skipped),
            // then dynamic ones
            if (obj.slots) |slots| for (slots) |*pv| {
                if (pv.* == .undef) continue;
                const converted = (try convertVariable(ctx, arg_num, pv.*, from, to, seen)) orelse return null;
                if (converted == .string or converted == .array) {
                    ctx.vm.releaseValue(pv.*);
                    pv.* = converted;
                }
            };
            for (obj.properties.values()) |*pv| {
                if (pv.* == .undef) continue;
                const converted = (try convertVariable(ctx, arg_num, pv.*, from, to, seen)) orelse return null;
                if (converted == .string or converted == .array) {
                    ctx.vm.releaseValue(pv.*);
                    pv.* = converted;
                }
            }
            return v;
        },
        .undef => return v,
        else => {
            try warning(ctx, "mb_convert_variables", "Argument #{d} must be of type string|array|object or only contain entries of type string|array|object, {s} given", .{ arg_num, @import("../types.zig").phpTypeName(v) });
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            return v;
        },
    }
}

fn mb_convert_variables(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const to = try getEncoding(ctx, "mb_convert_variables", str(args, 0), 1);
    var from = gl.current_internal_encoding;
    var order_significant = true;
    var list: EncList = .empty;
    defer list.deinit(ctx.allocator);
    const fv = try arrayOrString(ctx, arg(args, 1));
    if (fv == .array) {
        if (gl.all_encodings_list) |all| if (all == fv.array) {
            order_significant = false;
        };
        try parseEncodingArray(ctx, "mb_convert_variables", fv.array, 2, &list);
    } else {
        try parseEncodingList(ctx, "mb_convert_variables", str(args, 1), 2, &list);
    }
    if (list.items.len == 0) return argValueError(ctx, "mb_convert_variables", 2, "must specify at least one encoding", .{});
    var seen: std.ArrayListUnmanaged(usize) = .empty;
    defer seen.deinit(ctx.allocator);
    if (list.items.len == 1) {
        from = list.items[0];
    } else {
        var strings: std.ArrayListUnmanaged([]const u8) = .empty;
        defer strings.deinit(ctx.allocator);
        for (args[2..]) |v| {
            if (try collectStrings(v, &strings, ctx.allocator, &seen)) {
                try warning(ctx, "mb_convert_variables", "Cannot handle recursive references", .{});
                return boolResult(false);
            }
        }
        from = guessEncodingForStrings(strings.items, list.items, gl.strict_detection, order_significant) orelse {
            try warning(ctx, "mb_convert_variables", "Unable to detect encoding", .{});
            return boolResult(false);
        };
    }
    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const converted = (try convertVariable(ctx, i + 1, args[i], from, to, &seen)) orelse {
            try warning(ctx, "mb_convert_variables", "Cannot handle recursive references", .{});
            return boolResult(false);
        };
        switch (converted) {
            .string => {
                defer converted.string.release();
                ctx.setCallerVar(i, args.len, converted);
            },
            .array => ctx.setCallerVar(i, args.len, converted),
            else => {},
        }
    }
    return staticString(from.name);
}

// ---- numeric entities

// make_conversion_map
fn conversionMap(ctx: *NativeContext, func: []const u8, arr: *PhpArray) RuntimeError![]u32 {
    const n = arr.entries.items.len;
    if (n % 4 != 0) return argValueError(ctx, func, 2, "must have a multiple of 4 elements", .{});
    const map = try ctx.allocator.alloc(u32, n);
    errdefer ctx.allocator.free(map);
    for (arr.entries.items, 0..) |entry, i| {
        const v = if (entry.ref) |r| r.* else entry.value;
        const l: i64 = switch (v) {
            .null => 0,
            .bool => |b| @intFromBool(b),
            .int => |x| x,
            .float => |f| if (std.math.isFinite(f)) Value.toInt(v) else 0,
            .string => |s| blk: {
                const t = s.bytes();
                if (Value.isNumericString(t)) break :blk Value.toInt(v);
                // a leading-numeric string warns; anything else fails
                const trimmed = std.mem.trimStart(u8, t, " \t\n\r\x0b\x0c");
                if (trimmed.len > 0 and (std.ascii.isDigit(trimmed[0]) or ((trimmed[0] == '-' or trimmed[0] == '+' or trimmed[0] == '.') and trimmed.len > 1 and (std.ascii.isDigit(trimmed[1]) or trimmed[1] == '.')))) {
                    try ctx.vm.emitWarning("A non-numeric value encountered");
                    break :blk Value.toInt(v);
                }
                return argValueError(ctx, func, 2, "must only be composed of values of type int", .{});
            },
            else => return argValueError(ctx, func, 2, "must only be composed of values of type int", .{}),
        };
        map[i] = @truncate(@as(u64, @bitCast(l)));
    }
    return map;
}

fn mb_encode_numericentity(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const s = str(args, 0);
    const e = try getEncoding(ctx, "mb_encode_numericentity", optStr(args, 2), 3);
    const map = try conversionMap(ctx, "mb_encode_numericentity", arg(args, 1).array);
    defer ctx.allocator.free(map);
    const hex = arg(args, 3).isTruthy();
    var wchar_buf: [32]u32 = undefined;
    var converted: [32 * 13]u32 = undefined;
    var in = s;
    var state: u32 = 0;
    var buf = try mbfl.ConvertBuf.init(ctx.allocator, s.len, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode);
    errdefer buf.deinit();
    while (in.len > 0) {
        const out_len = e.to_wchar.?(&in, &wchar_buf, &state);
        var c: usize = 0;
        for (wchar_buf[0..out_len]) |w_in| {
            var w = w_in;
            var hit = false;
            var k: usize = 0;
            while (k + 4 <= map.len) : (k += 4) {
                if (w >= map[k] and w <= map[k + 1]) {
                    w = (w +% map[k + 2]) & map[k + 3];
                    hit = true;
                    break;
                }
            }
            if (!hit) {
                converted[c] = w;
                c += 1;
                continue;
            }
            converted[c] = '&';
            converted[c + 1] = '#';
            c += 2;
            if (hex) {
                converted[c] = 'x';
                c += 1;
            }
            if (w == 0) {
                converted[c] = '0';
                c += 1;
            } else {
                var digits: [16]u8 = undefined;
                var p: usize = digits.len;
                if (hex) {
                    while (w > 0) : (w >>= 4) {
                        p -= 1;
                        digits[p] = "0123456789ABCDEF"[w & 0xF];
                    }
                } else {
                    while (w > 0) : (w /= 10) {
                        p -= 1;
                        digits[p] = "0123456789"[w % 10];
                    }
                }
                for (digits[p..]) |d| {
                    converted[c] = d;
                    c += 1;
                }
            }
            converted[c] = ';';
            c += 1;
        }
        try e.from_wchar.?(converted[0..c], &buf, in.len == 0);
    }
    return ownedString(ctx, try buf.result());
}

fn deconvert(number: u32, map: []const u32) ?u32 {
    var k: usize = 0;
    while (k + 4 <= map.len) : (k += 4) {
        const cp = number -% map[k + 2];
        if (cp >= map[k] and cp <= map[k + 1]) return cp;
    }
    return null;
}

const DEC_ENTITY_MINLEN = 3;
const HEX_ENTITY_MINLEN = 4;
const DEC_ENTITY_MAXLEN = 12;
const HEX_ENTITY_MAXLEN = 11;

fn isHexDigit(w: u32) bool {
    return (w >= '0' and w <= '9') or (w >= 'A' and w <= 'F') or (w >= 'a' and w <= 'f');
}

fn copyRun(converted: []u32, c: *usize, src: []const u32) void {
    @memcpy(converted[c.* .. c.* + src.len], src);
    c.* += src.len;
}

// html_numeric_entity_decode
fn mb_decode_numericentity(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const s = str(args, 0);
    const e = try getEncoding(ctx, "mb_decode_numericentity", optStr(args, 2), 3);
    const map = try conversionMap(ctx, "mb_decode_numericentity", arg(args, 1).array);
    defer ctx.allocator.free(map);
    var wchar_buf: [128]u32 = undefined;
    var converted: [128]u32 = undefined;
    var in = s;
    var state: u32 = 0;
    var buf = try mbfl.ConvertBuf.init(ctx.allocator, s.len, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode);
    errdefer buf.deinit();
    var offset: usize = 0;
    while (in.len > 0) {
        var out_len = e.to_wchar.?(&in, wchar_buf[offset..127], &state);
        out_len += offset;
        wchar_buf[out_len] = '&'; // sentinel
        var p: usize = 0;
        var c: usize = 0;
        if (offset == 0) {
            while (wchar_buf[p] != '&') p += 1;
            if (p == out_len) {
                try e.from_wchar.?(wchar_buf[0..out_len], &buf, in.len == 0);
                continue;
            }
            copyRun(&converted, &c, wchar_buf[0..p]);
        }
        scan: while (true) {
            // found_ampersand: wchar_buf[p] is '&'
            var p2 = p + 1;
            if (wchar_buf[p2] == '#') {
                p2 += 1;
                if (wchar_buf[p2] == 'x') {
                    p2 += 1;
                    while (isHexDigit(wchar_buf[p2])) p2 += 1;
                    if (p2 == out_len and in.len > 0 and p2 - p <= HEX_ENTITY_MAXLEN) {
                        std.mem.copyForwards(u32, wchar_buf[0 .. p2 - p], wchar_buf[p..p2]);
                        offset = p2 - p;
                        break :scan;
                    } else if (p2 - p < HEX_ENTITY_MINLEN or p2 - p > HEX_ENTITY_MAXLEN) {
                        copyRun(&converted, &c, wchar_buf[p..p2]);
                    } else {
                        var value: u32 = 0;
                        for (wchar_buf[p + 3 .. p2]) |w| {
                            if (w <= '9') {
                                value = value *% 16 +% (w - '0');
                            } else if (w >= 'a') {
                                value = value *% 16 +% 10 +% (w - 'a');
                            } else {
                                value = value *% 16 +% 10 +% (w - 'A');
                            }
                        }
                        if (deconvert(value, map)) |cp| {
                            converted[c] = cp;
                            c += 1;
                            if (wchar_buf[p2] == ';') p2 += 1;
                        } else copyRun(&converted, &c, wchar_buf[p..p2]);
                    }
                } else {
                    while (wchar_buf[p2] >= '0' and wchar_buf[p2] <= '9') p2 += 1;
                    if (p2 == out_len and in.len > 0 and p2 - p <= DEC_ENTITY_MAXLEN) {
                        std.mem.copyForwards(u32, wchar_buf[0 .. p2 - p], wchar_buf[p..p2]);
                        offset = p2 - p;
                        break :scan;
                    } else if (p2 - p < DEC_ENTITY_MINLEN or p2 - p > DEC_ENTITY_MAXLEN) {
                        copyRun(&converted, &c, wchar_buf[p..p2]);
                    } else {
                        var value: u32 = 0;
                        var too_big = false;
                        for (wchar_buf[p + 2 .. p2]) |w| {
                            if (value > 0x19999999) {
                                too_big = true;
                                break;
                            }
                            value = value * 10 + (w - '0');
                        }
                        if (too_big) {
                            copyRun(&converted, &c, wchar_buf[p..p2]);
                        } else if (deconvert(value, map)) |cp| {
                            converted[c] = cp;
                            c += 1;
                            if (wchar_buf[p2] == ';') p2 += 1;
                        } else copyRun(&converted, &c, wchar_buf[p..p2]);
                    }
                }
            } else if (p2 == out_len and in.len > 0) {
                // a & at the end of the buffer
                wchar_buf[0] = '&';
                offset = 1;
                break :scan;
            } else {
                converted[c] = '&';
                c += 1;
            }
            p = p2;
            while (wchar_buf[p2] != '&') p2 += 1;
            if (p2 > p) {
                copyRun(&converted, &c, wchar_buf[p..p2]);
                p = p2;
            }
            if (p < out_len) continue :scan;
            offset = 0;
            break :scan;
        }
        try e.from_wchar.?(converted[0..c], &buf, in.len == 0);
    }
    return ownedString(ctx, try buf.result());
}

// ---- mb_get_info

fn substituteValue(gl: *Globals) Value {
    return switch (gl.current_filter_illegal_mode) {
        mbfl.ILLEGAL_MODE_NONE => .{ .string = Value.String.borrowed("none") },
        mbfl.ILLEGAL_MODE_LONG => .{ .string = Value.String.borrowed("long") },
        mbfl.ILLEGAL_MODE_ENTITY => .{ .string = Value.String.borrowed("entity") },
        else => .{ .int = gl.current_filter_illegal_substchar },
    };
}

fn onOff(b: bool) []const u8 {
    return if (b) "On" else "Off";
}

fn putKey(ctx: *NativeContext, a: *PhpArray, k: []const u8, v: Value) RuntimeError!void {
    try a.set(ctx.allocator, .{ .string = Value.String.borrowed(k) }, v);
}

fn strVal(v: []const u8) Value {
    return .{ .string = Value.String.borrowed(v) };
}

fn mb_get_info(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const lang = globals.languageByNo(gl.language).?;
    const t = optStr(args, 0);
    const mimetypes = globals.iniValue(ctx.vm, "mbstring.http_output_conv_mimetypes") orelse "^(text/|application/xhtml\\+xml)";
    const charset = if (enc.byNo(lang.mail_charset)) |x| x.name else "";
    const header = if (enc.byNo(lang.mail_header_encoding)) |x| x.name else "";
    const body = if (enc.byNo(lang.mail_body_encoding)) |x| x.name else "";
    if (t == null or std.ascii.eqlIgnoreCase(t.?, "all")) {
        const arr = try ctx.createArray();
        try putKey(ctx, arr, "internal_encoding", strVal(gl.current_internal_encoding.name));
        if (gl.http_input_identify) |x| try putKey(ctx, arr, "http_input", strVal(x.name));
        try putKey(ctx, arr, "http_output", strVal(gl.current_http_output_encoding.name));
        const m = try Value.String.create(ctx.allocator, mimetypes);
        defer m.release();
        try putKey(ctx, arr, "http_output_conv_mimetypes", .{ .string = m });
        try putKey(ctx, arr, "mail_charset", strVal(charset));
        try putKey(ctx, arr, "mail_header_encoding", strVal(header));
        try putKey(ctx, arr, "mail_body_encoding", strVal(body));
        try putKey(ctx, arr, "illegal_chars", .{ .int = @intCast(gl.illegalchars) });
        try putKey(ctx, arr, "encoding_translation", strVal(onOff(gl.encoding_translation)));
        try putKey(ctx, arr, "language", strVal(lang.name));
        if (gl.current_detect_order_list.items.len > 0) {
            const row = try ctx.createArray();
            for (gl.current_detect_order_list.items) |x| try row.append(ctx.allocator, strVal(x.name));
            try putKey(ctx, arr, "detect_order", .{ .array = row });
        }
        try putKey(ctx, arr, "substitute_character", substituteValue(gl));
        try putKey(ctx, arr, "strict_detection", strVal(onOff(gl.strict_detection)));
        return NativeResult.borrowed(.{ .array = arr });
    }
    const k = t.?;
    if (std.ascii.eqlIgnoreCase(k, "internal_encoding")) return staticString(gl.current_internal_encoding.name);
    if (std.ascii.eqlIgnoreCase(k, "http_input")) {
        if (gl.http_input_identify) |x| return staticString(x.name);
        return NativeResult.scalar(.null);
    }
    if (std.ascii.eqlIgnoreCase(k, "http_output")) return staticString(gl.current_http_output_encoding.name);
    if (std.ascii.eqlIgnoreCase(k, "http_output_conv_mimetypes")) return NativeResult.copyString(ctx.allocator, mimetypes);
    if (std.ascii.eqlIgnoreCase(k, "mail_charset")) return staticString(charset);
    if (std.ascii.eqlIgnoreCase(k, "mail_header_encoding")) return staticString(header);
    if (std.ascii.eqlIgnoreCase(k, "mail_body_encoding")) return staticString(body);
    if (std.ascii.eqlIgnoreCase(k, "illegal_chars")) return intResult(gl.illegalchars);
    if (std.ascii.eqlIgnoreCase(k, "encoding_translation")) return staticString(onOff(gl.encoding_translation));
    if (std.ascii.eqlIgnoreCase(k, "language")) return staticString(lang.name);
    if (std.ascii.eqlIgnoreCase(k, "detect_order")) {
        if (gl.current_detect_order_list.items.len == 0) return NativeResult.scalar(.null);
        const arr = try ctx.createArray();
        for (gl.current_detect_order_list.items) |x| try arr.append(ctx.allocator, strVal(x.name));
        return NativeResult.borrowed(.{ .array = arr });
    }
    if (std.ascii.eqlIgnoreCase(k, "substitute_character")) {
        const v = substituteValue(gl);
        return if (v == .string) staticString(v.string.bytes()) else NativeResult.scalar(v);
    }
    if (std.ascii.eqlIgnoreCase(k, "strict_detection")) return staticString(onOff(gl.strict_detection));
    try warning(ctx, "mb_get_info", "argument #1 ($type) must be a valid type", .{});
    return boolResult(false);
}

// ---- mb_convert_kana

const kana = @import("cjk_jis.zig");
const kana_flags = "ARNSKHMCarnskhmcV";

// jp_kana_convert
fn kanaConvert(ctx: *NativeContext, input: []const u8, e: *const Encoding, mode: u32) RuntimeError![]u8 {
    const gl = try g(ctx);
    var wchar_buf: [64]u32 = undefined;
    var converted: [64 * 2]u32 = undefined;
    var buf_offset: usize = 0;
    var state: u32 = 0;
    var in = input;
    var buf = try mbfl.ConvertBuf.init(ctx.allocator, input.len, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode);
    errdefer buf.deinit();
    while (in.len > 0) {
        var c: usize = 0;
        var out_len = e.to_wchar.?(&in, wchar_buf[buf_offset..], &state);
        out_len += buf_offset;
        if (out_len == 0) continue;
        emit: {
            var i: usize = 0;
            while (i < out_len - 1) : (i += 1) {
                var second: u32 = 0;
                var consumed = false;
                converted[c] = kana.mb_convert_kana_codepoint(wchar_buf[i], wchar_buf[i + 1], &consumed, &second, mode);
                c += 1;
                if (second != 0) {
                    converted[c] = second;
                    c += 1;
                }
                if (consumed) {
                    i += 1;
                    if (i == out_len - 1) {
                        buf_offset = 0;
                        break :emit;
                    }
                }
            }
            if (in.len == 0) {
                var second: u32 = 0;
                var consumed = false;
                converted[c] = kana.mb_convert_kana_codepoint(wchar_buf[out_len - 1], 0, &consumed, &second, mode);
                c += 1;
                if (second != 0) {
                    converted[c] = second;
                    c += 1;
                }
            } else {
                wchar_buf[0] = wchar_buf[out_len - 1];
                buf_offset = 1;
            }
        }
        try e.from_wchar.?(converted[0..c], &buf, in.len == 0);
    }
    return buf.result();
}

fn mb_convert_kana(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const s = str(args, 0);
    var opt: u32 = 0;
    if (arg(args, 1) == .string) {
        for (arg(args, 1).string.bytes()) |ch| {
            if (ch == 'A') {
                opt |= kana.MBFL_HAN2ZEN_ALL | kana.MBFL_HAN2ZEN_ALPHA | kana.MBFL_HAN2ZEN_NUMERIC;
            } else if (ch == 'a') {
                opt |= kana.MBFL_ZEN2HAN_ALL | kana.MBFL_ZEN2HAN_ALPHA | kana.MBFL_ZEN2HAN_NUMERIC;
            } else if (std.mem.indexOfScalar(u8, kana_flags, ch)) |i| {
                opt |= @as(u32, 1) << @intCast(i);
            } else {
                return argValueError(ctx, "mb_convert_kana", 2, "contains invalid flag: '{c}'", .{ch});
            }
        }
        if (((opt & 0xFF00) >> 8) & opt != 0) {
            var badflag = ((opt & 0xFF00) >> 8) & opt;
            var i: usize = 0;
            while (badflag & 1 == 0) : (badflag >>= 1) i += 1;
            var flag1 = kana_flags[i];
            var flag2 = kana_flags[i + 8];
            if ((flag1 == 'R' or flag1 == 'N') and opt & kana.MBFL_HAN2ZEN_ALL != 0) flag1 = 'A';
            if ((flag2 == 'r' or flag2 == 'n') and opt & kana.MBFL_ZEN2HAN_ALL != 0) flag2 = 'a';
            return argValueError(ctx, "mb_convert_kana", 2, "must not combine '{c}' and '{c}' flags", .{ flag1, flag2 });
        }
        if (opt & kana.MBFL_HAN2ZEN_HIRAGANA != 0 and opt & kana.MBFL_HAN2ZEN_KATAKANA != 0) {
            return argValueError(ctx, "mb_convert_kana", 2, "must not combine 'H' and 'K' flags", .{});
        }
        if (opt & kana.MBFL_ZEN2HAN_HIRAGANA != 0) {
            if (opt & kana.MBFL_ZENKAKU_HIRA2KATA != 0) return argValueError(ctx, "mb_convert_kana", 2, "must not combine 'h' and 'C' flags", .{});
            if (opt & kana.MBFL_ZENKAKU_KATA2HIRA != 0) return argValueError(ctx, "mb_convert_kana", 2, "must not combine 'h' and 'c' flags", .{});
        } else if (opt & kana.MBFL_ZEN2HAN_KATAKANA != 0) {
            if (opt & kana.MBFL_ZENKAKU_HIRA2KATA != 0) return argValueError(ctx, "mb_convert_kana", 2, "must not combine 'k' and 'C' flags", .{});
            if (opt & kana.MBFL_ZENKAKU_KATA2HIRA != 0) return argValueError(ctx, "mb_convert_kana", 2, "must not combine 'k' and 'c' flags", .{});
        }
    } else {
        opt = kana.MBFL_HAN2ZEN_KATAKANA | kana.MBFL_HAN2ZEN_GLUE;
    }
    const e = try getEncoding(ctx, "mb_convert_kana", optStr(args, 2), 3);
    return ownedString(ctx, try kanaConvert(ctx, s, e, opt));
}

// ---- MIME headers

const base64_table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const qencode = @import("tables/unicode_prop_h.zig").mime_char_needs_qencode;

fn needsQencode(c: u8) bool {
    return c > 0x7F or c == '=' or qencode[c] != 0;
}

// transfer_encoded_size
fn transferEncodedSize(tmp: *const mbfl.ConvertBuf, base64: bool) usize {
    if (base64) return ((tmp.len() + 2) / 3) * 4;
    var size: usize = 0;
    for (tmp.bytes.items) |c| size += if (needsQencode(c)) 3 else 1;
    return size;
}

// transfer_encode_mime_bytes
fn transferEncodeMimeBytes(tmp: *mbfl.ConvertBuf, out: *mbfl.ConvertBuf, base64: bool) mbfl.Error!void {
    const s = tmp.bytes.items;
    var p: usize = 0;
    if (base64) {
        while (s.len - p >= 3) : (p += 3) {
            const bits = (@as(u32, s[p]) << 16) | (@as(u32, s[p + 1]) << 8) | s[p + 2];
            try out.add4(base64_table[(bits >> 18) & 0x3F], base64_table[(bits >> 12) & 0x3F], base64_table[(bits >> 6) & 0x3F], base64_table[bits & 0x3F]);
        }
        if (s.len - p == 1) {
            const bits: u32 = s[p];
            try out.add4(base64_table[(bits >> 2) & 0x3F], base64_table[(bits & 0x3) << 4], '=', '=');
        } else if (s.len - p == 2) {
            const bits = (@as(u32, s[p]) << 8) | s[p + 1];
            try out.add4(base64_table[(bits >> 10) & 0x3F], base64_table[(bits >> 4) & 0x3F], base64_table[(bits & 0xF) << 2], '=');
        }
    } else {
        for (s) |c| {
            if (needsQencode(c)) {
                try out.add3('=', "0123456789ABCDEF"[(c >> 4) & 0xF], "0123456789ABCDEF"[c & 0xF]);
            } else try out.add(c);
        }
    }
    tmp.reset(0);
}

const HEADER_ENC_WCHAR_BUFSIZE = 90;

// mb_mime_header_encode; null means the input passes through unchanged
fn mimeHeaderEncode(allocator: std.mem.Allocator, input: []const u8, incode: *const Encoding, outcode: *const Encoding, base64: bool, linefeed_in: []const u8, indent_in: i64) mbfl.Error!?[]u8 {
    if (input.len == 0) return try allocator.alloc(u8, 0);
    var indent: usize = if (indent_in < 0 or indent_in >= 74) 0 else @intCast(indent_in);
    var linefeed = linefeed_in[0..@min(linefeed_in.len, 8)];
    if (std.mem.indexOfScalar(u8, linefeed, 0)) |z| linefeed = linefeed[0..z];
    const mime_name = outcode.mime_name.?;

    var state: u32 = 0;
    var wchar_buf: [HEADER_ENC_WCHAR_BUFSIZE]u32 = undefined;
    var in = input;

    // all ascii without spaces (but leading ones) passes through
    passthrough: {
        var leading = true;
        while (in.len > 0) {
            const n = incode.to_wchar.?(&in, &wchar_buf, &state);
            for (wchar_buf[0..n]) |w| {
                if (leading) {
                    if (w == ' ') continue;
                    leading = false;
                }
                if (w < 0x21 or w > 0x7E or w == '=' or w == '?' or w == '_') break :passthrough;
            }
        }
        return null;
    }
    in = input;
    state = 0;

    var buf = try mbfl.ConvertBuf.init(allocator, in.len, '?', mbfl.ILLEGAL_MODE_CHAR);
    errdefer buf.deinit();
    var offset: usize = 0;
    var line_start: usize = 0;
    var p: usize = 0;
    var e: usize = 0;

    // ascii words go out as they are until a word needs encoding
    const need_mime = ascii: while (in.len > 0) {
        const n = incode.to_wchar.?(&in, wchar_buf[offset..], &state);
        p = 0;
        e = offset + n;
        var word_start: usize = 0;
        while (p < e and wchar_buf[p] == ' ' and (p - word_start) <= 74) p += 1;
        var feed = false;
        while (p < e) {
            const w = wchar_buf[p];
            p += 1;
            if (w < 0x20 or w > 0x7E or w == '?' or w == '=' or w == '_' or (w == ' ' and (p - word_start) > 74)) {
                feed = true;
                break;
            } else if (w == ' ') {
                if (buf.len() - line_start + (p - word_start) + indent > 75) {
                    try buf.appends(linefeed);
                    try buf.add(' ');
                    indent = 0;
                    line_start = buf.len();
                } else if (buf.len() > 0) {
                    try buf.add(' ');
                }
                while (word_start < p - 1) : (word_start += 1) try buf.add(wchar_buf[word_start] & 0xFF);
                word_start += 1;
                while (p < e and wchar_buf[p] == ' ') p += 1;
            }
        }
        if (!feed) {
            if (in.len > 0) {
                if (word_start < mbfl.MIN_WCHAR_BUFSIZE) {
                    feed = true;
                } else {
                    offset = e - word_start;
                    if (offset > 0) std.mem.copyForwards(u32, wchar_buf[0..offset], wchar_buf[word_start..e]);
                    continue :ascii;
                }
            } else {
                if (word_start < e and buf.len() > 0) {
                    if (buf.len() - line_start + (p - word_start) + indent > 74) {
                        try buf.appends(linefeed);
                        try buf.add(' ');
                    } else try buf.add(' ');
                }
                while (word_start < e) : (word_start += 1) try buf.add(wchar_buf[word_start] & 0xFF);
                continue :ascii;
            }
        }
        // feed_and_mime_encode
        if (buf.len() - line_start + indent + mime_name.len > 55) {
            try buf.appends(linefeed);
            try buf.add(' ');
            indent = 0;
            line_start = buf.len();
        } else if (buf.len() > 0) {
            try buf.add(' ');
        }
        p = word_start;
        break :ascii true;
    } else false;
    if (!need_mime) return try buf.result();

    var tmpbuf = try mbfl.ConvertBuf.init(allocator, in.len, '?', mbfl.ILLEGAL_MODE_CHAR);
    defer tmpbuf.deinit();
    offset = e - p;
    var refill = true;
    if (HEADER_ENC_WCHAR_BUFSIZE - offset < mbfl.MIN_WCHAR_BUFSIZE) {
        refill = false;
    } else {
        std.mem.copyForwards(u32, wchar_buf[0..offset], wchar_buf[p..e]);
    }
    while (true) {
        if (refill) {
            const n = incode.to_wchar.?(&in, wchar_buf[offset..], &state);
            p = 0;
            e = offset + n;
        }
        refill = false;
        // start_new_line
        try buf.add2('=', '?');
        try buf.appends(mime_name);
        try buf.add3('?', @as(u8, if (base64) 'B' else 'Q'), '?');
        var n: usize = 12;
        const space_available = 73 -% indent -% (buf.len() - line_start);
        while (true) {
            const tmppos = tmpbuf.len();
            const tmpstate = tmpbuf.state;
            n = @min(n, e - p);
            try outcode.from_wchar.?(wchar_buf[p .. p + n], &tmpbuf, false);
            const tmppos2 = tmpbuf.len();
            const tmpstate2 = tmpbuf.state;
            try outcode.from_wchar.?(&.{}, &tmpbuf, true);
            if (transferEncodedSize(&tmpbuf, base64) <= space_available or (n == 1 and tmppos == 0)) {
                p += n;
                if (p == e) {
                    try transferEncodeMimeBytes(&tmpbuf, &buf, base64);
                    try buf.add2('?', '=');
                    return try buf.result();
                }
                tmpbuf.reset(tmppos2);
                tmpbuf.state = tmpstate2;
            } else {
                tmpbuf.reset(tmppos);
                tmpbuf.state = tmpstate;
                if (n == 1) {
                    try outcode.from_wchar.?(&.{}, &tmpbuf, true);
                    try transferEncodeMimeBytes(&tmpbuf, &buf, base64);
                    tmpbuf.state = 0;
                    try buf.add2('?', '=');
                    indent = 0;
                    if (in.len > 0 or p < e) {
                        try buf.appends(linefeed);
                        try buf.add(' ');
                        line_start = buf.len();
                        offset = e - p;
                        if (in.len > 0 and HEADER_ENC_WCHAR_BUFSIZE - offset >= mbfl.MIN_WCHAR_BUFSIZE) {
                            std.mem.copyForwards(u32, wchar_buf[0..offset], wchar_buf[p..e]);
                            refill = true;
                        }
                        break;
                    }
                    return try buf.result();
                } else {
                    n = @max(n >> 1, 1);
                }
            }
        }
    }
}

fn mb_encode_mimeheader(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const s = str(args, 0);
    var charset: *const Encoding = enc.pass;
    var base64 = true;
    if (optStr(args, 1)) |name| {
        charset = try getEncoding(ctx, "mb_encode_mimeheader", name, 2);
        if (charset.mime_name == null or charset.mime_name.?.len == 0 or charset == enc.qprint_enc) {
            return argValueError(ctx, "mb_encode_mimeheader", 2, "\"{s}\" cannot be used for MIME header encoding", .{cstr(name)});
        }
    } else if (globals.languageByNo(gl.language)) |lang| {
        charset = enc.byNo(lang.mail_charset).?;
        const t = enc.byNo(lang.mail_header_encoding).?.name[0];
        if (t == 'Q' or t == 'q') base64 = false;
    }
    if (optStr(args, 2)) |t| if (t.len > 0 and (t[0] == 'Q' or t[0] == 'q')) {
        base64 = false;
    };
    const linefeed = if (args.len > 3 and arg(args, 3) == .string) str(args, 3) else "\r\n";
    const indent = optInt(args, 4) orelse 0;
    const out = (try mimeHeaderEncode(ctx.allocator, s, gl.current_internal_encoding, charset, base64, linefeed, indent)) orelse return NativeResult.share(args[0]);
    return ownedString(ctx, out);
}

fn decodeBase64Char(c: u8) i8 {
    if (c >= 'A' and c <= 'Z') return @intCast(c - 'A');
    if (c >= 'a' and c <= 'z') return @intCast(c - 'a' + 26);
    if (c >= '0' and c <= '9') return @intCast(c - '0' + 52);
    if (c == '+') return 62;
    if (c == '/') return 63;
    return -1;
}

fn qprintNibble(c: u8) i8 {
    if (c >= '0' and c <= '9') return @intCast(c - '0');
    if (c >= 'A' and c <= 'F') return @intCast(c - 'A' + 10);
    if (c >= 'a' and c <= 'f') return @intCast(c - 'a' + 10);
    return -1;
}

// mime_header_decode_encoded_word: where decoding resumes, or null when
// this isn't an encoded word
fn decodeEncodedWord(allocator: std.mem.Allocator, s: []const u8, start: usize, end_in: usize, outcode: *const Encoding, outbuf: *mbfl.ConvertBuf, state: *u32) mbfl.Error!?usize {
    var e = end_in;
    if (e - start < 6) return null;
    var p = start + 2;
    const charset_end = std.mem.indexOfScalarPos(u8, s[0..e], p, '?') orelse return null;
    const encoding = charset_end + 1;
    p = encoding + 1;
    if (p >= e) return null;
    if (s[p] != '?') return null;
    p += 1;
    const incode = enc.byName(cstr(s[start + 2 .. charset_end])) orelse return null;
    if (std.mem.indexOfPos(u8, s[0..e], p, "?=")) |m| {
        e = m;
    } else if (p < e and s[e - 1] == '?') {
        e -= 1;
    }
    var bytes: std.ArrayListUnmanaged(u8) = .empty;
    defer bytes.deinit(allocator);
    const t = s[encoding];
    if (t == 'Q' or t == 'q') {
        while (p < e) {
            const c = s[p];
            p += 1;
            if (c == '_') {
                try bytes.append(allocator, ' ');
                continue;
            } else if (c == '=' and e - p >= 2) {
                const c2 = s[p];
                const c3 = s[p + 1];
                p += 2;
                if (qprintNibble(c2) >= 0 and qprintNibble(c3) >= 0) {
                    try bytes.append(allocator, @intCast((@as(u8, @intCast(qprintNibble(c2))) << 4) | @as(u8, @intCast(qprintNibble(c3)))));
                    continue;
                } else if (c2 == '\r') {
                    if (c3 != '\n') p -= 1;
                    continue;
                } else if (c2 == '\n') {
                    p -= 1;
                    continue;
                }
            }
            try bytes.append(allocator, c);
        }
    } else if (t == 'B' or t == 'b') {
        var bits: u32 = 0;
        var cache: u32 = 0;
        while (p < e) {
            const c = s[p];
            p += 1;
            if (c == '\r' or c == '\n' or c == ' ' or c == '\t' or c == '=') continue;
            const d = decodeBase64Char(c);
            if (d == -1) {
                try bytes.append(allocator, '?');
                continue;
            }
            bits += 6;
            cache = (cache << 6) | @as(u32, @intCast(d));
            if (bits == 24) {
                try bytes.appendSlice(allocator, &.{ @truncate(cache >> 16), @truncate(cache >> 8), @truncate(cache) });
                bits = 0;
                cache = 0;
            }
        }
        if (bits == 18) {
            try bytes.appendSlice(allocator, &.{ @truncate(cache >> 10), @truncate(cache >> 2) });
        } else if (bits == 12) {
            try bytes.append(allocator, @truncate(cache >> 4));
        }
    } else return null;
    var wchar_buf: [128]u32 = undefined;
    var in: []const u8 = bytes.items;
    while (in.len > 0) {
        const n = incode.to_wchar.?(&in, &wchar_buf, state);
        try outcode.from_wchar.?(wchar_buf[0..n], outbuf, false);
    }
    return e + 2;
}

fn isHeaderSpace(c: u8) bool {
    return c == '\n' or c == '\r' or c == '\t' or c == ' ';
}

// mb_mime_header_decode
fn mimeHeaderDecode(allocator: std.mem.Allocator, s: []const u8, outcode: *const Encoding) mbfl.Error![]u8 {
    var p: usize = 0;
    const e = s.len;
    var state: u32 = 0;
    var space_pending = false;
    var buf = try mbfl.ConvertBuf.init(allocator, s.len, '?', mbfl.ILLEGAL_MODE_CHAR);
    errdefer buf.deinit();
    const space = [1]u32{' '};
    while (p < e) {
        const c = s[p];
        if (c == '=' and p + 1 < e and s[p + 1] == '?' and e - p >= 6) {
            if (std.mem.indexOfScalarPos(u8, s, p + 2, '?')) |incode_end| if (e - incode_end >= 3) {
                if (try decodeEncodedWord(allocator, s, p, e, outcode, &buf, &state)) |next| {
                    p = next;
                    if (p < e and isHeaderSpace(s[p])) {
                        while (p < e and isHeaderSpace(s[p])) p += 1;
                        space_pending = true;
                    } else space_pending = false;
                    continue;
                }
            };
        }
        if (space_pending) {
            try outcode.from_wchar.?(&space, &buf, false);
            space_pending = false;
        }
        if (c != '\n' and c != '\r') {
            var end = p + 1;
            while (end < e and s[end] != '=' and s[end] != '\n' and s[end] != '\r') end += 1;
            var wchar_buf: [128]u32 = undefined;
            var in = s[p..end];
            while (in.len > 0) {
                const n = enc.ascii.to_wchar.?(&in, &wchar_buf, &state);
                try outcode.from_wchar.?(wchar_buf[0..n], &buf, false);
            }
            p = end;
        }
        if (p < e and (s[p] == '\n' or s[p] == '\r')) {
            p += 1;
            while (p < e and isHeaderSpace(s[p])) p += 1;
            if (p < e) try outcode.from_wchar.?(&space, &buf, false);
        }
    }
    try outcode.from_wchar.?(&.{}, &buf, true);
    return buf.result();
}

fn mb_decode_mimeheader(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    return ownedString(ctx, try mimeHeaderDecode(ctx.allocator, str(args, 0), gl.current_internal_encoding));
}

// ---- mb_parse_str (mb_gpc.c's _php_mb_encoding_handler_ex)

fn mb_parse_str(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const strings = @import("../strings.zig");
    const s = cstr(str(args, 0));
    const arr = try ctx.createArray();
    var detected: ?*const Encoding = null;
    parse: {
        if (s.len == 0) break :parse;
        const separators = globals.iniValue(ctx.vm, "arg_separator.input") orelse "&";
        // php_strtok_r: runs of separators make no empty pairs
        var pairs: std.ArrayListUnmanaged(Value.String) = .empty;
        defer {
            for (pairs.items) |x| x.release();
            pairs.deinit(ctx.allocator);
        }
        var it = std.mem.tokenizeAny(u8, s, cstr(separators));
        while (it.next()) |pair| {
            const eq = std.mem.indexOfScalar(u8, pair, '=');
            const key = try strings.urlDecodeSlice(ctx, if (eq) |i| pair[0..i] else pair);
            try pairs.append(ctx.allocator, key);
            const val = if (eq) |i| try strings.urlDecodeSlice(ctx, pair[i + 1 ..]) else Value.String.borrowed("");
            try pairs.append(ctx.allocator, val);
        }
        const max_vars = std.fmt.parseInt(i64, globals.iniValue(ctx.vm, "max_input_vars") orelse "1000", 10) catch 1000;
        if (@as(i64, @intCast(pairs.items.len)) > max_vars * 2) {
            try warning(ctx, "mb_parse_str", "Input variables exceeded {d}. To increase the limit change max_input_vars in php.ini.", .{max_vars});
            break :parse;
        }
        const list = gl.http_input_list.items;
        var from: *const Encoding = undefined;
        if (list.len == 0) {
            from = enc.pass;
        } else if (list.len == 1) {
            from = list[0];
        } else {
            var bytes = try ctx.allocator.alloc([]const u8, pairs.items.len);
            defer ctx.allocator.free(bytes);
            for (pairs.items, 0..) |x, i| bytes[i] = x.bytes();
            from = guessEncodingForStrings(bytes, list, gl.strict_detection, false) orelse blk: {
                try warning(ctx, "mb_parse_str", "Unable to detect encoding", .{});
                break :blk enc.pass;
            };
        }
        detected = from;
        const to = gl.current_internal_encoding;
        var i: usize = 0;
        while (i + 1 < pairs.items.len) : (i += 2) {
            if (from != enc.pass and to != enc.pass) {
                var errors: u32 = 0;
                const k = try convert(ctx, pairs.items[i].bytes(), from, to, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode, &errors);
                defer ctx.allocator.free(k);
                gl.illegalchars += errors;
                errors = 0;
                const v = try convert(ctx, pairs.items[i + 1].bytes(), from, to, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode, &errors);
                gl.illegalchars += errors;
                const vs = try Value.String.adopt(ctx.allocator, v);
                defer vs.release();
                try strings.insertParsedKey(ctx, arr, cstr(k), .{ .string = vs });
            } else {
                try strings.insertParsedKey(ctx, arr, cstr(pairs.items[i].bytes()), .{ .string = pairs.items[i + 1] });
            }
        }
    }
    gl.http_input_identify = detected;
    ctx.setCallerVar(1, args.len, .{ .array = arr });
    return boolResult(detected != null);
}

// ---- mb_output_handler

const PHP_OUTPUT_HANDLER_START = 0x01;
const PHP_OUTPUT_HANDLER_FINAL = 0x08;

fn mb_output_handler(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const vm = ctx.vm;
    const s = str(args, 0);
    const status = optInt(args, 1) orelse 0;
    const encoding = gl.current_http_output_encoding;
    if (encoding == enc.pass) return NativeResult.share(args[0]);
    if (status & PHP_OUTPUT_HANDLER_START != 0) {
        // sapi_send_headers ran with the first output: the default content
        // type went out and became the mimetype
        if (vm.headers_sent and vm.sapi_send_default_content_type) {
            vm.sapi_send_default_content_type = false;
            if (vm.sapi_mimetype == null) {
                const mimetype = globals.iniValue(vm, "default_mimetype") orelse "text/html";
                const charset = globals.iniValue(vm, "default_charset") orelse "UTF-8";
                vm.sapi_mimetype = if (charset.len > 0 and std.ascii.startsWithIgnoreCase(mimetype, "text/"))
                    try std.mem.concat(vm.allocator, u8, &.{ mimetype, "; charset=", charset })
                else
                    try vm.allocator.dupe(u8, mimetype);
            }
        }
        const send_default = vm.sapi_send_default_content_type;
        var matched = false;
        if (vm.sapi_mimetype) |m| if (gl.http_output_conv_mimetypes) |pattern| {
            matched = @import("../pcre.zig").simpleMatch(ctx, pattern, m, true) catch false;
        };
        if (send_default or matched) {
            if (encoding.mime_name != null and vm.ob_running == null) vm.sapi_send_default_content_type = false;
            gl.outconv_enabled = true;
        }
    }
    if (!gl.outconv_enabled) return NativeResult.share(args[0]);
    var buf = try mbfl.ConvertBuf.init(ctx.allocator, s.len, gl.current_filter_illegal_substchar, gl.current_filter_illegal_mode);
    errdefer buf.deinit();
    var wchar_buf: [128]u32 = undefined;
    var in = s;
    const last = status & PHP_OUTPUT_HANDLER_FINAL != 0;
    while (in.len > 0) {
        const n = gl.current_internal_encoding.to_wchar.?(&in, &wchar_buf, &gl.outconv_state);
        try encoding.from_wchar.?(wchar_buf[0..n], &buf, in.len == 0 and last);
    }
    gl.illegalchars += buf.errors;
    if (last) {
        gl.outconv_enabled = false;
        gl.outconv_state = 0;
    }
    return ownedString(ctx, try buf.result());
}

// ---- mb_send_mail

// _php_mbstr_parse_mail_headers: lowercased field names to values
fn parseMailHeaders(ctx: *NativeContext, map: *std.StringArrayHashMapUnmanaged([]const u8), s: []const u8) RuntimeError!void {
    var state: u8 = 0;
    var crlf_state: i8 = -1;
    var token: ?usize = null;
    var token_pos: usize = 0;
    var fld_name: ?[]const u8 = null;
    const put = struct {
        fn f(c: *NativeContext, m: *std.StringArrayHashMapUnmanaged([]const u8), name: []const u8, val: []const u8) !void {
            const lower = try std.ascii.allocLowerString(c.allocator, name);
            const gop = try m.getOrPut(c.allocator, lower);
            if (gop.found_existing) c.allocator.free(lower);
            gop.value_ptr.* = val;
        }
    }.f;
    var i: usize = 0;
    out: while (i < s.len) : (i += 1) {
        const ch = s[i];
        switch (ch) {
            ':' => {
                if (crlf_state == 1) token_pos += 1;
                if (state == 0 or state == 1) {
                    if (token != null and token_pos > 0) fld_name = s[token.?..][0..token_pos];
                    state = 2;
                } else token_pos += 1;
                crlf_state = 0;
            },
            '\n' => {
                if (crlf_state == -1) break :out;
                crlf_state = -1;
            },
            '\r' => {
                if (crlf_state == 1) token_pos += 1 else crlf_state = 1;
            },
            ' ', '\t' => {
                if (crlf_state == -1) {
                    state = if (state == 3) 4 else 5;
                } else {
                    if (crlf_state == 1) token_pos += 1;
                    if (state == 1 or state == 3) token_pos += 1;
                }
                crlf_state = 0;
            },
            else => {
                switch (state) {
                    0 => {
                        token = i;
                        token_pos = 0;
                        state = 1;
                    },
                    2, 3 => blk: {
                        if (state == 2 and crlf_state != -1) {
                            token = i;
                            token_pos = 0;
                            state = 3;
                            break :blk;
                        }
                        if (crlf_state == -1) {
                            const val: ?[]const u8 = if (token != null and token_pos > 0) s[token.?..][0..token_pos] else null;
                            if (fld_name) |n| if (val) |v| try put(ctx, map, n, v);
                            fld_name = null;
                            token = i;
                            token_pos = 0;
                            state = 1;
                        }
                    },
                    4 => {
                        token_pos += 1;
                        state = 3;
                    },
                    else => {},
                }
                if (crlf_state == 1) token_pos += 1;
                token_pos += 1;
                crlf_state = 0;
            },
        }
    }
    // a name with no value stores nothing
    if (state == 2) return;
    if (state == 3) {
        const val: ?[]const u8 = if (token != null and token_pos > 0) s[token.?..][0..token_pos] else null;
        if (fld_name) |n| if (val) |v| try put(ctx, map, n, v);
    }
}

fn mb_send_mail(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const gl = try g(ctx);
    const mail = @import("../mail.zig");
    var tran_cs: *const Encoding = enc.utf_8;
    var head_enc: *const Encoding = enc.base64_enc;
    var body_enc: *const Encoding = enc.base64_enc;
    if (globals.languageByNo(gl.language)) |lang| {
        tran_cs = enc.byNo(lang.mail_charset).?;
        head_enc = enc.byNo(lang.mail_header_encoding).?;
        body_enc = enc.byNo(lang.mail_body_encoding).?;
    }
    const to = str(args, 0);
    const subject_in = str(args, 1);
    const message = str(args, 2);
    // Z_PARAM_PATH: no NUL bytes
    inline for (.{ .{ 0, "to" }, .{ 1, "subject" }, .{ 2, "message" } }) |x| {
        if (std.mem.indexOfScalar(u8, str(args, x[0]), 0) != null) return throwError(ctx, "ValueError", "mb_send_mail(): Argument #{d} (${s}) must not contain any null bytes", .{ x[0] + 1, x[1] });
    }
    const extra_in = optStr(args, 4);
    if (extra_in) |x| if (std.mem.indexOfScalar(u8, x, 0) != null) return throwError(ctx, "ValueError", "mb_send_mail(): Argument #5 ($additional_params) must not contain any null bytes", .{});

    var headers_owned: ?[]u8 = null;
    defer if (headers_owned) |h| ctx.allocator.free(h);
    var str_headers: ?[]const u8 = null;
    const hv = arg(args, 3);
    if (hv == .string) {
        if (std.mem.indexOfScalar(u8, hv.string.bytes(), 0) != null) return argValueError(ctx, "mb_send_mail", 4, "must not contain any null bytes", .{});
        str_headers = std.mem.trim(u8, hv.string.bytes(), " \t\n\r\x0b\x00");
    } else if (hv == .array) {
        headers_owned = try mail.buildHeaders(ctx, hv.array);
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        str_headers = headers_owned.?;
    }
    var map: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    defer {
        for (map.keys()) |k| ctx.allocator.free(k);
        map.deinit(ctx.allocator);
    }
    if (str_headers) |h| try parseMailHeaders(ctx, &map, h);
    var suppress_content_type = false;
    var suppress_cte = false;
    if (map.get("content-type")) |ct| {
        if (std.mem.indexOfScalar(u8, ct, ';')) |semi| {
            var p = semi + 1;
            while (p < ct.len and (ct[p] == ' ' or ct[p] == '\t')) p += 1;
            if (p < ct.len) {
                var it = std.mem.tokenizeAny(u8, ct[p..], "= ");
                if (it.next()) |param| if (std.ascii.eqlIgnoreCase(param, "charset")) {
                    var rest = std.mem.tokenizeAny(u8, it.rest(), "= \"");
                    var cs: ?*const Encoding = tran_cs;
                    const charset = rest.next();
                    if (charset) |c| cs = enc.byName(c);
                    if (cs == null) {
                        try warning(ctx, "mb_send_mail", "Unsupported charset \"{s}\" - will be regarded as ascii", .{charset orelse "(null)"});
                        cs = enc.ascii;
                    }
                    tran_cs = cs.?;
                };
            }
        }
        suppress_content_type = true;
    }
    if (map.get("content-transfer-encoding")) |cte| {
        const be = enc.byName(cte);
        const no: NoEncoding = if (be) |b| b.no_encoding else .invalid;
        switch (no) {
            .base64, .@"7bit", .@"8bit" => body_enc = be.?,
            else => {
                try warning(ctx, "mb_send_mail", "Unsupported transfer encoding \"{s}\" - will be regarded as 8bit", .{cte});
                body_enc = enc.@"8bit";
            },
        }
        suppress_cte = true;
    }
    // To: trailing spaces go, control characters become spaces except a
    // folded line break
    var to_r = try ctx.allocator.dupe(u8, to);
    defer ctx.allocator.free(to_r);
    var to_len = to_r.len;
    while (to_len > 0 and std.ascii.isWhitespace(to_r[to_len - 1])) to_len -= 1;
    to_r = to_r[0..to_len];
    var i: usize = 0;
    while (i < to_r.len) : (i += 1) {
        if (std.ascii.isControl(to_r[i])) {
            if (to_r[i] == '\r' and i + 2 < to_r.len and to_r[i + 1] == '\n' and (to_r[i + 2] == ' ' or to_r[i + 2] == '\t')) {
                i += 2;
                while (i + 1 < to_r.len and (to_r[i + 1] == ' ' or to_r[i + 1] == '\t')) i += 1;
                continue;
            }
            to_r[i] = ' ';
        }
    }
    var subj_enc = gl.current_internal_encoding;
    if (subj_enc == enc.pass) subj_enc = guessEncodingForStrings(&.{subject_in}, gl.current_detect_order_list.items, gl.strict_detection, false) orelse enc.pass;
    const mixed = @import("../../ini_config.zig").iniBool(globals.iniValue(ctx.vm, "mail.mixed_lf_and_crlf") orelse "0");
    const line_sep: []const u8 = if (mixed) "\n" else "\r\n";
    const subject_owned = try mimeHeaderEncode(ctx.allocator, subject_in, subj_enc, tran_cs, head_enc == enc.base64_enc, line_sep, @intCast("Subject: [PHP-jp nnnnnnnn]".len + line_sep.len));
    defer if (subject_owned) |x| ctx.allocator.free(x);
    const subject = subject_owned orelse subject_in;
    var msg_enc = gl.current_internal_encoding;
    if (msg_enc == enc.pass) msg_enc = guessEncodingForStrings(&.{message}, gl.current_detect_order_list.items, gl.strict_detection, false) orelse enc.pass;
    const tmp = try convert(ctx, message, msg_enc, tran_cs, '?', mbfl.ILLEGAL_MODE_CHAR, null);
    defer ctx.allocator.free(tmp);
    const body = try convert(ctx, tmp, enc.@"8bit", body_enc, '?', mbfl.ILLEGAL_MODE_CHAR, null);
    defer ctx.allocator.free(body);

    var hdr: std.ArrayListUnmanaged(u8) = .empty;
    defer hdr.deinit(ctx.allocator);
    var empty = true;
    if (str_headers) |h| if (h.len > 0) {
        var l = h.len;
        if (h[l - 1] == '\n') l -= 1;
        if (l > 0 and h[l - 1] == '\r') l -= 1;
        try hdr.appendSlice(ctx.allocator, h[0..l]);
        empty = false;
    };
    if (!map.contains("mime-version")) {
        if (!empty) try hdr.appendSlice(ctx.allocator, line_sep);
        try hdr.appendSlice(ctx.allocator, "MIME-Version: 1.0");
        empty = false;
    }
    if (!suppress_content_type) {
        if (!empty) try hdr.appendSlice(ctx.allocator, line_sep);
        try hdr.appendSlice(ctx.allocator, "Content-Type: text/plain");
        if (enc.preferredMimeName(tran_cs)) |m| {
            try hdr.appendSlice(ctx.allocator, "; charset=");
            try hdr.appendSlice(ctx.allocator, m);
        }
        empty = false;
    }
    if (!suppress_cte) {
        if (!empty) try hdr.appendSlice(ctx.allocator, line_sep);
        try hdr.appendSlice(ctx.allocator, "Content-Transfer-Encoding: ");
        try hdr.appendSlice(ctx.allocator, enc.preferredMimeName(body_enc) orelse "7bit");
    }
    var extra: ?[]u8 = null;
    defer if (extra) |x| ctx.allocator.free(x);
    if (globals.iniValue(ctx.vm, "mail.force_extra_parameters")) |force| {
        if (force.len > 0) extra = try mail.escapeShellCmd(ctx, force);
    }
    if (extra == null) if (extra_in) |x| {
        extra = try mail.escapeShellCmd(ctx, x);
    };
    return boolResult(try mail.phpMail(ctx, to_r, subject, body, hdr.items, extra));
}
