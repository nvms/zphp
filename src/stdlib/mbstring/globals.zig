// mbstring's module globals (MBSTRG), its languages (libmbfl's nls) and its
// ini handlers (OnUpdate_mbstring_* in mbstring.c). php applies the ini
// values at startup and copies them into the request's current_* settings,
// which the mb_* setters then change for the rest of the request
const std = @import("std");
const mbfl = @import("mbfl.zig");
const enc = @import("encodings.zig");
const Encoding = mbfl.Encoding;
const NoEncoding = mbfl.NoEncoding;
const VM = @import("../../runtime/vm.zig").VM;
const PhpArray = @import("../../runtime/value.zig").PhpArray;
const ini_config = @import("../../ini_config.zig");
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const NoLanguage = enum(i32) {
    invalid = -1,
    neutral,
    uni,
    min,
    catalan,
    danish,
    german,
    english,
    estonian,
    greek,
    spanish,
    french,
    italian,
    japanese,
    korean,
    dutch,
    polish,
    portuguese,
    swedish,
    simplified_chinese,
    traditional_chinese,
    russian,
    ukrainian,
    armenian,
    turkish,
    max,
};

pub const Language = struct {
    no_language: NoLanguage,
    name: []const u8,
    short_name: []const u8,
    aliases: []const []const u8,
    mail_charset: NoEncoding,
    mail_header_encoding: NoEncoding,
    mail_body_encoding: NoEncoding,
};

// mbfl_language_ptr_table, in php's order
pub const languages = [_]Language{
    .{ .no_language = .uni, .name = "uni", .short_name = "uni", .aliases = &.{"universal"}, .mail_charset = .utf8, .mail_header_encoding = .base64, .mail_body_encoding = .base64 },
    .{ .no_language = .japanese, .name = "Japanese", .short_name = "ja", .aliases = &.{}, .mail_charset = .@"2022jp", .mail_header_encoding = .base64, .mail_body_encoding = .@"7bit" },
    .{ .no_language = .korean, .name = "Korean", .short_name = "ko", .aliases = &.{}, .mail_charset = .@"2022kr", .mail_header_encoding = .base64, .mail_body_encoding = .@"7bit" },
    .{ .no_language = .simplified_chinese, .name = "Simplified Chinese", .short_name = "zh-cn", .aliases = &.{}, .mail_charset = .hz, .mail_header_encoding = .base64, .mail_body_encoding = .@"7bit" },
    .{ .no_language = .traditional_chinese, .name = "Traditional Chinese", .short_name = "zh-tw", .aliases = &.{}, .mail_charset = .big5, .mail_header_encoding = .base64, .mail_body_encoding = .@"8bit" },
    .{ .no_language = .english, .name = "English", .short_name = "en", .aliases = &.{}, .mail_charset = .@"8859_1", .mail_header_encoding = .qprint, .mail_body_encoding = .@"8bit" },
    .{ .no_language = .german, .name = "German", .short_name = "de", .aliases = &.{"Deutsch"}, .mail_charset = .@"8859_15", .mail_header_encoding = .qprint, .mail_body_encoding = .@"8bit" },
    .{ .no_language = .russian, .name = "Russian", .short_name = "ru", .aliases = &.{}, .mail_charset = .koi8r, .mail_header_encoding = .qprint, .mail_body_encoding = .@"8bit" },
    .{ .no_language = .ukrainian, .name = "Ukrainian", .short_name = "ua", .aliases = &.{}, .mail_charset = .koi8u, .mail_header_encoding = .qprint, .mail_body_encoding = .@"8bit" },
    .{ .no_language = .armenian, .name = "Armenian", .short_name = "hy", .aliases = &.{}, .mail_charset = .armscii8, .mail_header_encoding = .qprint, .mail_body_encoding = .@"8bit" },
    .{ .no_language = .turkish, .name = "Turkish", .short_name = "tr", .aliases = &.{}, .mail_charset = .@"8859_9", .mail_header_encoding = .qprint, .mail_body_encoding = .@"8bit" },
    .{ .no_language = .neutral, .name = "neutral", .short_name = "neutral", .aliases = &.{}, .mail_charset = .utf8, .mail_header_encoding = .base64, .mail_body_encoding = .base64 },
};

// mbfl_name2language
pub fn languageByName(name: []const u8) ?*const Language {
    for (&languages) |*l| if (std.ascii.eqlIgnoreCase(l.name, name)) return l;
    for (&languages) |*l| if (std.ascii.eqlIgnoreCase(l.short_name, name)) return l;
    for (&languages) |*l| for (l.aliases) |a| {
        if (std.ascii.eqlIgnoreCase(a, name)) return l;
    };
    return null;
}

pub fn languageByNo(no: NoLanguage) ?*const Language {
    for (&languages) |*l| if (l.no_language == no) return l;
    return null;
}

// php_mb_default_identify_list_*
const identify_ja = [_]NoEncoding{ .ascii, .jis, .utf8, .euc_jp, .sjis };
const identify_cn = [_]NoEncoding{ .ascii, .utf8, .euc_cn, .cp936, .gb18030_2022 };
const identify_tw_hk = [_]NoEncoding{ .ascii, .utf8, .euc_tw, .big5 };
const identify_kr = [_]NoEncoding{ .ascii, .utf8, .euc_kr, .uhc };
const identify_ru = [_]NoEncoding{ .ascii, .utf8, .koi8r, .cp1251, .cp866 };
const identify_hy = [_]NoEncoding{ .ascii, .utf8, .armscii8 };
const identify_tr = [_]NoEncoding{ .ascii, .utf8, .cp1254, .@"8859_9" };
const identify_ua = [_]NoEncoding{ .ascii, .utf8, .koi8u };
const identify_neut = [_]NoEncoding{ .ascii, .utf8 };

// php_mb_nls_get_default_detect_order_list
fn defaultDetectOrder(lang: NoLanguage) []const NoEncoding {
    return switch (lang) {
        .japanese => &identify_ja,
        .korean => &identify_kr,
        .traditional_chinese => &identify_tw_hk,
        .simplified_chinese => &identify_cn,
        .russian => &identify_ru,
        .armenian => &identify_hy,
        .turkish => &identify_tr,
        .ukrainian => &identify_ua,
        else => &identify_neut,
    };
}

pub const EncList = std.ArrayListUnmanaged(*const Encoding);

pub const Globals = struct {
    started: bool = false,
    request_started: bool = false,
    language: NoLanguage = .uni,
    internal_encoding: *const Encoding = enc.utf_8,
    current_internal_encoding: *const Encoding = enc.utf_8,
    http_output_encoding: *const Encoding = enc.pass,
    current_http_output_encoding: *const Encoding = enc.pass,
    http_input_identify: ?*const Encoding = null,
    http_input_identify_get: ?*const Encoding = null,
    http_input_identify_post: ?*const Encoding = null,
    http_input_identify_cookie: ?*const Encoding = null,
    http_input_identify_string: ?*const Encoding = null,
    http_input_list: EncList = .empty,
    detect_order_list: EncList = .empty,
    current_detect_order_list: EncList = .empty,
    default_detect_order_list: []const NoEncoding = &identify_neut,
    filter_illegal_mode: u32 = mbfl.ILLEGAL_MODE_CHAR,
    filter_illegal_substchar: u32 = '?',
    current_filter_illegal_mode: u32 = mbfl.ILLEGAL_MODE_CHAR,
    current_filter_illegal_substchar: u32 = '?',
    illegalchars: u64 = 0,
    encoding_translation: bool = false,
    strict_detection: bool = false,
    outconv_enabled: bool = false,
    outconv_state: u32 = 0,
    // the compiled mbstring.http_output_conv_mimetypes, as its trimmed text
    http_output_conv_mimetypes: ?[]u8 = null,
    last_used_encoding_name: ?[]u8 = null,
    last_used_encoding: ?*const Encoding = null,
    internal_encoding_set: bool = false,
    http_output_set: bool = false,
    http_input_set: bool = false,
    all_encodings_list: ?*PhpArray = null,
};

// the value of an ini setting as the request sees it: set at run time, from
// the ini file or -d, or null when php's entry has no default
pub fn iniValue(vm: *VM, name: []const u8) ?[]const u8 {
    if (vm.ini_settings.get(name)) |v| return v;
    return ini_config.get(name);
}

fn charsetDefault(vm: *VM) []const u8 {
    // an empty default_charset leaves UTF-8
    const v = iniValue(vm, "default_charset") orelse "";
    return if (v.len > 0) v else "UTF-8";
}

// php_get_internal_encoding / php_get_input_encoding / php_get_output_encoding
pub fn phpInternalEncoding(vm: *VM) []const u8 {
    const v = iniValue(vm, "internal_encoding") orelse "";
    return if (v.len > 0) v else charsetDefault(vm);
}
fn phpInputEncoding(vm: *VM) []const u8 {
    const v = iniValue(vm, "input_encoding") orelse "";
    return if (v.len > 0) v else charsetDefault(vm);
}
fn phpOutputEncoding(vm: *VM) []const u8 {
    const v = iniValue(vm, "output_encoding") orelse "";
    return if (v.len > 0) v else charsetDefault(vm);
}

// where a handler's warning goes: startup's "PHP Startup: " or the running
// function's docref prefix
pub const Stage = union(enum) { startup, runtime: []const u8 };

fn warn(vm: *VM, stage: Stage, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const body = try std.fmt.allocPrint(vm.allocator, fmt, args);
    defer vm.allocator.free(body);
    switch (stage) {
        .startup => {
            const msg = try std.fmt.allocPrint(vm.allocator, "PHP Startup: {s}", .{body});
            defer vm.allocator.free(msg);
            try vm.raiseErrorAt(2, msg, .{ .file = "Unknown", .line = 0 });
        },
        .runtime => |func| {
            const msg = try std.fmt.allocPrint(vm.allocator, "{s}(): {s}", .{ func, body });
            defer vm.allocator.free(msg);
            try vm.emitWarning(msg);
        },
    }
}

// the globals, which the vm holds by pointer so its own initializer never
// references the encodings' code
fn gp(vm: *VM) *Globals {
    return vm.mbstring.?;
}

pub fn get(vm: *VM) RuntimeError!*Globals {
    if (vm.mbstring == null) {
        const fresh = try vm.allocator.create(Globals);
        fresh.* = .{};
        vm.mbstring = fresh;
    }
    const g = gp(vm);
    if (!g.started) try moduleStartup(vm, .startup);
    if (!g.request_started) requestStartup(vm);
    return g;
}

// how php splits an encoding list ("auto" expands to the language's
// default detect order); the caller reports errors with arg_num, 0 meaning
// an ini setting (a warning instead of a ValueError)
pub const ListError = union(enum) { none, invalid: []const u8 };

pub fn parseEncodingList(allocator: std.mem.Allocator, g: *const Globals, value_in: []const u8, out: *EncList) !ListError {
    out.clearRetainingCapacity();
    if (value_in.len == 0) return .none;
    var value = value_in;
    if (value[0] == '"' and value[value.len - 1] == '"' and value.len > 2) value = value[1 .. value.len - 1];
    const size = 1 + std.mem.count(u8, value, ",") + g.default_detect_order_list.len;
    var included_auto = false;
    var p1: usize = 0;
    while (true) {
        const comma = std.mem.indexOfScalarPos(u8, value, p1, ',');
        const end = comma orelse value.len;
        var a = p1;
        var b = end;
        while (a < b and (value[a] == ' ' or value[a] == '\t')) a += 1;
        while (b > a and (value[b - 1] == ' ' or value[b - 1] == '\t')) b -= 1;
        const item = value[a..b];
        if (std.ascii.eqlIgnoreCase(item, "auto")) {
            if (!included_auto) {
                included_auto = true;
                for (g.default_detect_order_list) |no| try out.append(allocator, enc.byNo(no).?);
            }
        } else {
            const e = enc.byName(item) orelse return .{ .invalid = item };
            try out.append(allocator, e);
        }
        if (out.items.len >= size or comma == null) break;
        p1 = comma.? + 1;
    }
    return .none;
}

// php_mb_populate_current_detect_order_list
fn populateCurrentDetectOrder(vm: *VM) !void {
    const g = gp(vm);
    g.current_detect_order_list.clearRetainingCapacity();
    if (g.detect_order_list.items.len > 0) {
        try g.current_detect_order_list.appendSlice(vm.allocator, g.detect_order_list.items);
    } else {
        for (g.default_detect_order_list) |no| try g.current_detect_order_list.append(vm.allocator, enc.byNo(no).?);
    }
}

// mbfl_name2encoding, or "pass" (php_mb_get_encoding_or_pass)
pub fn encodingOrPass(name: []const u8) ?*const Encoding {
    if (std.mem.eql(u8, name, "pass")) return enc.pass;
    return enc.byName(name);
}

fn setInternalEncoding(vm: *VM, stage: Stage, value: ?[]const u8) RuntimeError!void {
    const g = gp(vm);
    var e: *const Encoding = enc.utf_8;
    if (value) |v| {
        if (v.len > 0) {
            if (enc.byName(cstr(v))) |found| {
                e = found;
            } else try warn(vm, stage, "Unknown encoding \"{s}\" in ini setting", .{cstr(v)});
        } else try warn(vm, stage, "Unknown encoding \"{s}\" in ini setting", .{v});
    }
    g.internal_encoding = e;
    g.current_internal_encoding = e;
}

fn setHttpOutput(vm: *VM, value: []const u8) bool {
    const e = encodingOrPass(value) orelse return false;
    gp(vm).http_output_encoding = e;
    gp(vm).current_http_output_encoding = e;
    return true;
}

fn setHttpInput(vm: *VM, stage: Stage, value: []const u8) RuntimeError!bool {
    const g = gp(vm);
    var list: EncList = .empty;
    errdefer list.deinit(vm.allocator);
    if (std.mem.eql(u8, value, "pass")) {
        try list.append(vm.allocator, enc.pass);
    } else {
        switch (try parseEncodingList(vm.allocator, g, value, &list)) {
            .invalid => |name| {
                try warn(vm, stage, "INI setting contains invalid encoding \"{s}\"", .{cstr(name)});
                list.deinit(vm.allocator);
                return false;
            },
            .none => {},
        }
        if (list.items.len == 0) {
            list.deinit(vm.allocator);
            return false;
        }
    }
    g.http_input_list.deinit(vm.allocator);
    g.http_input_list = list;
    return true;
}

// a C string ends at its first NUL byte
fn cstr(s: []const u8) []const u8 {
    return if (std.mem.indexOfScalar(u8, s, 0)) |i| s[0..i] else s;
}

// the OnUpdate handler for one of mbstring's settings; false refuses the
// value. `value` null is php's NULL (an entry without a default)
pub fn iniUpdate(vm: *VM, stage: Stage, name: []const u8, value: ?[]const u8) RuntimeError!bool {
    const g = gp(vm);
    if (std.mem.eql(u8, name, "mbstring.language")) {
        const lang = languageByName(cstr(value orelse "")) orelse {
            g.language = .neutral;
            return false;
        };
        g.language = lang.no_language;
        g.default_detect_order_list = defaultDetectOrder(lang.no_language);
        return true;
    }
    if (std.mem.eql(u8, name, "mbstring.detect_order")) {
        const v = value orelse {
            g.detect_order_list.clearRetainingCapacity();
            return true;
        };
        var list: EncList = .empty;
        defer list.deinit(vm.allocator);
        switch (try parseEncodingList(vm.allocator, g, v, &list)) {
            .invalid => |item| {
                try warn(vm, stage, "INI setting contains invalid encoding \"{s}\"", .{cstr(item)});
                return false;
            },
            .none => {},
        }
        if (list.items.len == 0) return false;
        std.mem.swap(EncList, &g.detect_order_list, &list);
        if (stage == .runtime) try populateCurrentDetectOrder(vm);
        return true;
    }
    if (std.mem.eql(u8, name, "mbstring.http_input")) {
        if (value == null or value.?.len == 0) {
            g.http_input_set = false;
            _ = try setHttpInput(vm, stage, phpInputEncoding(vm));
            return true;
        }
        g.http_input_set = true;
        return setHttpInput(vm, stage, value.?);
    }
    if (std.mem.eql(u8, name, "mbstring.http_output")) {
        if (value == null or value.?.len == 0) {
            g.http_output_set = false;
            _ = setHttpOutput(vm, phpOutputEncoding(vm));
            return true;
        }
        g.http_output_set = true;
        return setHttpOutput(vm, value.?);
    }
    if (std.mem.eql(u8, name, "mbstring.internal_encoding")) {
        if (value != null and value.?.len > 0) {
            g.internal_encoding_set = true;
            try setInternalEncoding(vm, stage, value);
        } else {
            g.internal_encoding_set = false;
            try setInternalEncoding(vm, stage, phpInternalEncoding(vm));
        }
        return true;
    }
    if (std.mem.eql(u8, name, "mbstring.substitute_character")) {
        if (value) |v| {
            if (std.ascii.eqlIgnoreCase(v, "none")) {
                g.filter_illegal_mode = mbfl.ILLEGAL_MODE_NONE;
            } else if (std.ascii.eqlIgnoreCase(v, "long")) {
                g.filter_illegal_mode = mbfl.ILLEGAL_MODE_LONG;
            } else if (std.ascii.eqlIgnoreCase(v, "entity")) {
                g.filter_illegal_mode = mbfl.ILLEGAL_MODE_ENTITY;
            } else {
                g.filter_illegal_mode = mbfl.ILLEGAL_MODE_CHAR;
                if (v.len > 0) {
                    // strtol(value, &end, 0) taking the whole string
                    if (strtolWhole(cstr(v), v.len)) |c| g.filter_illegal_substchar = c;
                }
            }
        } else {
            g.filter_illegal_mode = mbfl.ILLEGAL_MODE_CHAR;
            g.filter_illegal_substchar = '?';
        }
        g.current_filter_illegal_mode = g.filter_illegal_mode;
        g.current_filter_illegal_substchar = g.filter_illegal_substchar;
        return true;
    }
    if (std.mem.eql(u8, name, "mbstring.strict_detection")) {
        g.strict_detection = ini_config.iniBool(value orelse "0");
        return true;
    }
    if (std.mem.eql(u8, name, "mbstring.encoding_translation")) {
        if (value == null) return false;
        g.encoding_translation = ini_config.iniBool(value.?);
        return true;
    }
    if (std.mem.eql(u8, name, "mbstring.http_output_conv_mimetypes")) {
        const v = std.mem.trim(u8, value orelse "^(text/|application/xhtml\\+xml)", " \t\n\r\x0b\x00");
        if (g.http_output_conv_mimetypes) |old| vm.allocator.free(old);
        g.http_output_conv_mimetypes = if (v.len > 0) try vm.allocator.dupe(u8, v) else null;
        return true;
    }
    return true;
}

// strtol(s, &end, 0) when it consumes all of `s` (php then takes the low
// bits as an int); null when it stops early. a string with a NUL inside
// stops at it, so it never takes the whole string
fn strtolWhole(s: []const u8, full_len: usize) ?u32 {
    if (s.len != full_len) return null;
    var i: usize = 0;
    while (i < s.len and (s[i] == ' ' or (s[i] >= '\t' and s[i] <= '\r'))) i += 1;
    var neg = false;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) {
        neg = s[i] == '-';
        i += 1;
    }
    var base: u8 = 10;
    if (i + 1 < s.len and s[i] == '0' and (s[i + 1] == 'x' or s[i + 1] == 'X') and i + 2 < s.len and std.ascii.isHex(s[i + 2])) {
        base = 16;
        i += 2;
    } else if (i < s.len and s[i] == '0') {
        base = 8;
    }
    const start = i;
    var v: i64 = 0;
    var overflow = false;
    while (i < s.len) : (i += 1) {
        const d = std.fmt.charToDigit(s[i], base) catch break;
        if (!overflow) {
            const mul = @mulWithOverflow(v, @as(i64, base));
            const add = @addWithOverflow(mul[0], @as(i64, d));
            if (mul[1] != 0 or add[1] != 0) overflow = true else v = add[0];
        }
    }
    if (i == start) return if (s.len == 0) 0 else null;
    if (i != s.len) return null;
    if (overflow) v = std.math.maxInt(i64);
    if (neg) v = if (overflow) std.math.minInt(i64) else -v;
    // the long is stored in an int
    return @bitCast(@as(i32, @truncate(v)));
}

// the default of one of mbstring's ini entries (null: none)
pub fn iniDefault(name: []const u8) ?[]const u8 {
    for (ini_entries) |entry| if (std.mem.eql(u8, entry[0], name)) return entry[1];
    return null;
}

// each entry with php's default; a refused configured value falls back to
// the default, as zend_register_ini_entries does
const ini_entries = [_]struct { []const u8, ?[]const u8 }{
    .{ "mbstring.language", "neutral" },
    .{ "mbstring.detect_order", null },
    .{ "mbstring.http_input", null },
    .{ "mbstring.http_output", null },
    .{ "mbstring.internal_encoding", null },
    .{ "mbstring.substitute_character", null },
    .{ "mbstring.encoding_translation", "0" },
    .{ "mbstring.http_output_conv_mimetypes", "^(text/|application/xhtml\\+xml)" },
    .{ "mbstring.strict_detection", "0" },
};

// PHP_MINIT: the ini handlers run with each setting's value, then
// mbstring_internal_encoding_changed_hook
pub fn moduleStartup(vm: *VM, stage: Stage) RuntimeError!void {
    const g = gp(vm);
    g.started = true;
    for (ini_entries) |entry| {
        if (ini_config.get(entry[0])) |value| {
            // the encoding settings are deprecated whenever given, even empty
            if (std.mem.eql(u8, entry[0], "mbstring.http_input") or std.mem.eql(u8, entry[0], "mbstring.http_output") or std.mem.eql(u8, entry[0], "mbstring.internal_encoding")) {
                const msg = try std.fmt.allocPrint(vm.allocator, "PHP Startup: Use of {s} is deprecated", .{entry[0]});
                defer vm.allocator.free(msg);
                try vm.raiseErrorAt(8192, msg, .{ .file = "Unknown", .line = 0 });
            }
            if (try iniUpdate(vm, stage, entry[0], value)) continue;
        }
        _ = try iniUpdate(vm, stage, entry[0], entry[1]);
    }
    try internalEncodingChanged(vm, stage);
}

// mbstring_internal_encoding_changed_hook: internal_encoding, input_encoding,
// output_encoding or default_charset changed
pub fn internalEncodingChanged(vm: *VM, stage: Stage) RuntimeError!void {
    const g = gp(vm);
    if (!g.internal_encoding_set) try setInternalEncoding(vm, stage, phpInternalEncoding(vm));
    if (!g.http_output_set) _ = setHttpOutput(vm, phpOutputEncoding(vm));
    if (!g.http_input_set) _ = try setHttpInput(vm, stage, phpInputEncoding(vm));
}

// PHP_RINIT
fn requestStartup(vm: *VM) void {
    const g = gp(vm);
    g.request_started = true;
    g.current_internal_encoding = g.internal_encoding;
    g.current_http_output_encoding = g.http_output_encoding;
    g.current_filter_illegal_mode = g.filter_illegal_mode;
    g.current_filter_illegal_substchar = g.filter_illegal_substchar;
    g.illegalchars = 0;
    populateCurrentDetectOrder(vm) catch {};
}

// PHP_RSHUTDOWN, for serve mode's next request
pub fn requestShutdown(vm: *VM) void {
    const g = vm.mbstring orelse return;
    g.request_started = false;
    g.http_input_identify = null;
    g.http_input_identify_get = null;
    g.http_input_identify_post = null;
    g.http_input_identify_cookie = null;
    g.http_input_identify_string = null;
    if (g.last_used_encoding_name) |n| vm.allocator.free(n);
    g.last_used_encoding_name = null;
    g.last_used_encoding = null;
    g.internal_encoding_set = false;
    g.http_output_set = false;
    g.http_input_set = false;
    g.outconv_enabled = false;
    g.outconv_state = 0;
    if (g.all_encodings_list) |a| vm.releaseValue(.{ .array = a });
    g.all_encodings_list = null;
}

// frees what the globals own, when the vm goes away
pub fn deinit(vm: *VM) void {
    requestShutdown(vm);
    const g = vm.mbstring orelse return;
    g.http_input_list.deinit(vm.allocator);
    g.detect_order_list.deinit(vm.allocator);
    g.current_detect_order_list.deinit(vm.allocator);
    if (g.http_output_conv_mimetypes) |m| vm.allocator.free(m);
    vm.allocator.destroy(g);
    vm.mbstring = null;
}
