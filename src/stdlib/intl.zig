const std = @import("std");
const Value = @import("../runtime/value.zig").Value;
const PhpArray = @import("../runtime/value.zig").PhpArray;
const PhpObject = @import("../runtime/value.zig").PhpObject;
const NativeHandle = @import("../runtime/value.zig").NativeHandle;
const vm_mod = @import("../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
const strings_mod = @import("strings.zig");
const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const intl_error = @import("intl/intl_error.zig");
const php_intl = @import("intl/php_intl.zig");

// libicu uses preprocessor macros to rename its API per ABI version
// (u_strFromUTF8 -> u_strFromUTF8_77 on linux distros). zig's @cImport doesn't
// apply these renames consistently, so we hand-declare extern functions that
// point at unversioned zphp_* wrappers compiled by the C preprocessor.
// see src/stdlib/icu_shim.c

const UChar = u16;
const UNormalizer2 = opaque {};
const UCollator = opaque {};
const UTransliterator = opaque {};

// every ICU function returns negative on success, positive on warning,
// > U_ZERO_ERROR == > 0 on real error. U_ZERO_ERROR itself is 0
const UErrorCode = i32;
const U_INVALID_CHAR_FOUND: UErrorCode = 10;
const U_ZERO_ERROR: UErrorCode = 0;
const U_BUFFER_OVERFLOW_ERROR: UErrorCode = 15;

extern fn zphp_u_strFromUTF8(dest: [*]UChar, cap: i32, plen: *i32, src: [*]const u8, srcLen: i32, err: *UErrorCode) [*]UChar;
extern fn zphp_u_strToUTF8(dest: [*]u8, cap: i32, plen: *i32, src: [*]const UChar, srcLen: i32, err: *UErrorCode) [*]u8;

extern fn zphp_unorm2_getNFCInstance(err: *UErrorCode) ?*const UNormalizer2;
extern fn zphp_unorm2_getNFDInstance(err: *UErrorCode) ?*const UNormalizer2;
extern fn zphp_unorm2_getNFKCInstance(err: *UErrorCode) ?*const UNormalizer2;
extern fn zphp_unorm2_getNFKDInstance(err: *UErrorCode) ?*const UNormalizer2;
extern fn zphp_unorm2_getNFKCCasefoldInstance(err: *UErrorCode) ?*const UNormalizer2;
extern fn zphp_unorm2_normalize(n: *const UNormalizer2, src: [*]const UChar, srcLen: i32, dest: [*]UChar, cap: i32, err: *UErrorCode) i32;
extern fn zphp_unorm2_isNormalized(n: *const UNormalizer2, src: [*]const UChar, srcLen: i32, err: *UErrorCode) u8;

extern fn zphp_ucol_open(loc: [*:0]const u8, err: *UErrorCode) ?*UCollator;
extern fn zphp_ucol_close(c: *UCollator) void;
extern fn zphp_ucol_strcoll(c: *const UCollator, a: [*]const UChar, aLen: i32, b: [*]const UChar, bLen: i32) i32;

extern fn zphp_utrans_openU(id: [*]const UChar, idLen: i32, dir: i32, rules: ?[*]const UChar, rulesLen: i32, parseErr: ?*anyopaque, err: *UErrorCode) ?*UTransliterator;
extern fn zphp_utrans_close(t: *UTransliterator) void;
extern fn zphp_utrans_clone(t: *const UTransliterator, err: *UErrorCode) ?*UTransliterator;
extern fn zphp_utrans_transUChars(t: *const UTransliterator, text: [*]UChar, textLen: *i32, textCap: i32, start: i32, limit: *i32, err: *UErrorCode) void;

const UDateFormat = opaque {};
extern fn zphp_udat_open(timeStyle: i32, dateStyle: i32, locale: [*:0]const u8, tzId: ?[*]const UChar, tzIdLen: i32, pattern: ?[*]const UChar, patternLen: i32, err: *UErrorCode) ?*UDateFormat;
extern fn zphp_udat_close(f: *UDateFormat) void;
extern fn zphp_udat_clone(f: *const UDateFormat, err: *UErrorCode) ?*UDateFormat;
extern fn zphp_udat_format(f: *const UDateFormat, date: f64, result: [*]UChar, resultLen: i32, pos: ?*anyopaque, err: *UErrorCode) i32;
extern fn zphp_udat_parse(f: *const UDateFormat, text: [*]const UChar, textLen: i32, parsePos: ?*i32, err: *UErrorCode) f64;
extern fn zphp_udat_applyPattern(f: *UDateFormat, localized: u8, pattern: [*]const UChar, patternLen: i32) void;
extern fn zphp_udat_toPattern(f: *const UDateFormat, localized: u8, result: [*]UChar, resultLen: i32, err: *UErrorCode) i32;

const UIDNA = opaque {};
const UCalendar = opaque {};

extern fn zphp_ucal_open(zoneID: ?[*]const UChar, len: i32, locale: [*:0]const u8, cal_type: c_int, err: *UErrorCode) ?*UCalendar;
extern fn zphp_ucal_close(cal: *UCalendar) void;
extern fn zphp_ucal_get(cal: *const UCalendar, field: c_int, err: *UErrorCode) i32;
extern fn zphp_ucal_set(cal: *UCalendar, field: c_int, value: i32) void;
extern fn zphp_ucal_add(cal: *UCalendar, field: c_int, amount: i32, err: *UErrorCode) void;
extern fn zphp_ucal_roll(cal: *UCalendar, field: c_int, amount: i32, err: *UErrorCode) void;
extern fn zphp_ucal_getMillis(cal: *const UCalendar, err: *UErrorCode) f64;
extern fn zphp_ucal_setMillis(cal: *UCalendar, dateTime: f64, err: *UErrorCode) void;
extern fn zphp_ucal_setDate(cal: *UCalendar, year: i32, month: i32, date: i32, err: *UErrorCode) void;
extern fn zphp_ucal_setDateTime(cal: *UCalendar, y: i32, mo: i32, d: i32, h: i32, mi: i32, s: i32, err: *UErrorCode) void;
extern fn zphp_ucal_inDaylightTime(cal: *const UCalendar, err: *UErrorCode) u8;
extern fn zphp_ucal_isSet(cal: *const UCalendar, field: c_int) u8;
extern fn zphp_ucal_clear(cal: *UCalendar) void;
extern fn zphp_ucal_clearField(cal: *UCalendar, field: c_int) void;
extern fn zphp_ucal_getLimit(cal: *const UCalendar, field: c_int, limit_type: c_int, err: *UErrorCode) i32;
extern fn zphp_ucal_equivalentTo(a: *const UCalendar, b: *const UCalendar) u8;
extern fn zphp_ucal_getType(cal: *const UCalendar, buf: [*]u8, buf_len: i32, err: *UErrorCode) i32;
extern fn zphp_ucal_getLocaleByType(cal: *const UCalendar, ltype: c_int, buf: [*]u8, buf_len: i32, err: *UErrorCode) i32;
extern fn zphp_ucal_getTimeZoneID(cal: *const UCalendar, buf: [*]UChar, cap: i32, err: *UErrorCode) i32;
extern fn zphp_ucal_setTimeZone(cal: *UCalendar, zoneID: [*]const UChar, len: i32, err: *UErrorCode) void;
extern fn zphp_ucal_getFirstDayOfWeek(cal: *const UCalendar, err: *UErrorCode) i32;
extern fn zphp_ucal_setFirstDayOfWeek(cal: *UCalendar, day: i32) void;
extern fn zphp_ucal_isWeekend(cal: *const UCalendar, date: f64, err: *UErrorCode) u8;
extern fn zphp_ucal_clone(cal: *const UCalendar, err: *UErrorCode) ?*UCalendar;
extern fn zphp_ucal_getLenient(cal: *const UCalendar) u8;
extern fn zphp_ucal_setLenient(cal: *UCalendar, lenient: i32) void;

const ZphpBrk = opaque {};
extern fn zphp_ubrk_open(brk_type: c_int, locale: [*:0]const u8, err: *UErrorCode) ?*ZphpBrk;
extern fn zphp_ubrk_close(w: *ZphpBrk) void;
extern fn zphp_ubrk_clone(w: *const ZphpBrk, err: *UErrorCode) ?*ZphpBrk;
extern fn zphp_ubrk_setText(w: *ZphpBrk, text: [*]const u8, len: i32, err: *UErrorCode) void;
extern fn zphp_ubrk_getText(w: *ZphpBrk, len: *i32) [*:0]const u8;
extern fn zphp_ubrk_first(w: *ZphpBrk) i32;
extern fn zphp_ubrk_last(w: *ZphpBrk) i32;
extern fn zphp_ubrk_next(w: *ZphpBrk) i32;
extern fn zphp_ubrk_previous(w: *ZphpBrk) i32;
extern fn zphp_ubrk_current(w: *ZphpBrk) i32;
extern fn zphp_ubrk_following(w: *ZphpBrk, off: i32) i32;
extern fn zphp_ubrk_preceding(w: *ZphpBrk, off: i32) i32;
extern fn zphp_ubrk_isBoundary(w: *ZphpBrk, off: i32) u8;
extern fn zphp_ubrk_getRuleStatus(w: *ZphpBrk) i32;
extern fn zphp_ubrk_getLocaleByType(w: *ZphpBrk, ltype: c_int, buf: [*]u8, buf_len: i32, err: *UErrorCode) i32;
extern fn zphp_uidna_openUTS46(options: u32, err: *UErrorCode) ?*UIDNA;
extern fn zphp_uidna_close(idna: *UIDNA) void;
extern fn zphp_uidna_nameToASCII(idna: *const UIDNA, name: [*]const UChar, nameLen: i32, dest: [*]UChar, cap: i32, info: *anyopaque, err: *UErrorCode) i32;
extern fn zphp_uidna_nameToUnicode(idna: *const UIDNA, name: [*]const UChar, nameLen: i32, dest: [*]UChar, cap: i32, info: *anyopaque, err: *UErrorCode) i32;
extern fn zphp_uidna_info_size() usize;
extern fn zphp_uidna_info_init(info: *anyopaque) void;

// ---------------- helpers ----------------

fn dupZ(ctx: *NativeContext, s: []const u8) ![:0]const u8 {
    return ctx.vm.transientZ(s);
}

// an empty locale is intl_locale_get_default()
fn localeZ(ctx: *NativeContext, locale: []const u8) ![:0]const u8 {
    if (locale.len == 0) return php_intl.localeGetDefault(ctx.vm);
    return dupZ(ctx, locale);
}

fn cstrLen(p: [*:0]const u8) usize {
    var i: usize = 0;
    while (p[i] != 0) : (i += 1) {}
    return i;
}

fn getThis(ctx: *NativeContext) ?*PhpObject {
    if (ctx.vm.frame_count == 0) return null;
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    if (v != .object) return null;
    return v.object;
}

fn handle(kind: NativeHandle.Kind, ptr: anytype) NativeHandle {
    return .{ .kind = kind, .ptr = @intFromPtr(ptr) };
}

fn cloneHook(comptime T: type, comptime kind: NativeHandle.Kind, comptime dupFn: anytype, comptime closeFn: anytype) fn (*VM, *PhpObject, *PhpObject) bool {
    return struct {
        fn hook(_: *VM, src: *PhpObject, copy: *PhpObject) bool {
            const p = src.native.get(T, kind) orelse return false;
            var status: UErrorCode = U_ZERO_ERROR;
            const dup = dupFn(p, &status);
            if (status > U_ZERO_ERROR) {
                if (dup) |d| closeFn(d);
                return false;
            }
            copy.native = handle(kind, dup orelse return false);
            return true;
        }
    }.hook;
}

// the cleanup of a class whose handle is one ICU object: closed when the
// object dies, so the request-end sweep finds nothing left
fn closeHook(comptime T: type, comptime kind: NativeHandle.Kind, comptime closeFn: anytype) fn (*PhpObject) bool {
    return struct {
        fn hook(obj: *PhpObject) bool {
            if (obj.native.get(T, kind)) |p| closeFn(p);
            obj.native = .{};
            return true;
        }
    }.hook;
}

const closeBrk = closeHook(ZphpBrk, .break_iterator, zphp_ubrk_close);

const cloneBrk = cloneHook(ZphpBrk, .break_iterator, zphp_ubrk_clone, zphp_ubrk_close);

// utf-8 → utf-16. shrinks to actual length so caller can free the returned slice
fn utf8ToU16(ctx: *NativeContext, s: []const u8) ![]u16 {
    if (s.len == 0) return try ctx.allocator.alloc(u16, 0);
    const cap: i32 = @intCast(s.len * 2 + 1);
    var buf = try ctx.allocator.alloc(u16, @intCast(cap));
    errdefer ctx.allocator.free(buf);
    var actual: i32 = 0;
    var status: UErrorCode = U_ZERO_ERROR;
    _ = zphp_u_strFromUTF8(buf.ptr, cap, &actual, s.ptr, @intCast(s.len), &status);
    if (intlRecord(ctx.vm, status)) {
        ctx.input_rejected = true;
        return error.RuntimeError;
    }
    buf = try ctx.allocator.realloc(buf, @intCast(actual));
    return buf;
}

fn u16ToOwned(ctx: *NativeContext, s: []const u16) ![]u8 {
    const cap: i32 = @intCast(s.len * 3 + 4);
    var buf = try ctx.allocator.alloc(u8, @intCast(cap));
    errdefer ctx.allocator.free(buf);
    var actual: i32 = 0;
    var status: UErrorCode = U_ZERO_ERROR;
    _ = zphp_u_strToUTF8(buf.ptr, cap, &actual, s.ptr, @intCast(s.len), &status);
    if (intlRecord(ctx.vm, status)) return error.RuntimeError;
    buf = try ctx.allocator.realloc(buf, @intCast(actual));
    return buf;
}

fn u16ToResult(ctx: *NativeContext, s: []const u16) !NativeResult {
    if (s.len == 0) return NativeResult.literal("");
    const buf = try u16ToOwned(ctx, s);
    errdefer ctx.allocator.free(buf);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, buf));
}

// ---------------- Normalizer ----------------

fn getBrk(obj: *const PhpObject) ?*ZphpBrk {
    return obj.native.get(ZphpBrk, .break_iterator);
}

fn openBrk(ctx: *NativeContext, brk_type: c_int, locale: []const u8) !?*ZphpBrk {
    var status: UErrorCode = U_ZERO_ERROR;
    const loc_z = try localeZ(ctx, locale);
    const w = zphp_ubrk_open(brk_type, loc_z.ptr, &status);
    if (intlRecord(ctx.vm, status)) return null;
    return w;
}

fn brkMakeInstance(ctx: *NativeContext, brk_type: c_int, locale: []const u8) RuntimeError!NativeResult {
    const w = (try openBrk(ctx, brk_type, locale)) orelse return NativeResult.scalar(.null);
    const obj = try ctx.createObject("IntlBreakIterator");
    obj.native = handle(.break_iterator, w);
    try obj.set(ctx.allocator, "__type", .{ .int = @intCast(brk_type) });
    try obj.setCopiedString(ctx.allocator, "__locale", locale);
    return NativeResult.borrowed(.{ .object = obj });
}

fn brkCreateWord(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const locale = if (args.len > 0 and args[0] == .string) args[0].string.bytes() else "";
    return brkMakeInstance(ctx, 1, locale);
}

fn brkCreateChar(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const locale = if (args.len > 0 and args[0] == .string) args[0].string.bytes() else "";
    return brkMakeInstance(ctx, 0, locale);
}

fn brkCreateLine(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const locale = if (args.len > 0 and args[0] == .string) args[0].string.bytes() else "";
    return brkMakeInstance(ctx, 2, locale);
}

fn brkCreateSentence(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const locale = if (args.len > 0 and args[0] == .string) args[0].string.bytes() else "";
    return brkMakeInstance(ctx, 3, locale);
}

fn brkCreateTitle(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const locale = if (args.len > 0 and args[0] == .string) args[0].string.bytes() else "";
    return brkMakeInstance(ctx, 4, locale);
}

fn brkSetText(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .bool = false });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .bool = false });
    var status: UErrorCode = U_ZERO_ERROR;
    const txt = args[0].string.bytes();
    const ptr: [*]const u8 = if (txt.len > 0) txt.ptr else @ptrCast(""[0..]);
    zphp_ubrk_setText(w, ptr, @intCast(txt.len), &status);
    if (intlRecord(ctx.vm, status)) return NativeResult.scalar(.{ .bool = false });
    // also store the text so getText round-trips without losing it
    try obj.setCopiedString(ctx.allocator, "__text", txt);
    return NativeResult.scalar(.{ .bool = true });
}

fn brkGetText(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return NativeResult.scalar(.null);
    const v = obj.get("__text");
    if (v == .string) return NativeResult.share(v);
    return try NativeResult.copyString(ctx.allocator, "");
}

fn brkFirst(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = -1 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = -1 });
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_first(w)) });
}

fn brkLast(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = -1 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = -1 });
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_last(w)) });
}

fn brkNext(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = -1 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = -1 });
    // PHP's next($offset) advances by that many boundaries when given
    if (args.len > 0 and args[0] == .int) {
        const n = args[0].int;
        var last: i32 = zphp_ubrk_current(w);
        if (n > 0) {
            var i: i64 = 0;
            while (i < n) : (i += 1) {
                last = zphp_ubrk_next(w);
                if (last == -1) break;
            }
        } else if (n < 0) {
            var i: i64 = 0;
            while (i < -n) : (i += 1) {
                last = zphp_ubrk_previous(w);
                if (last == -1) break;
            }
        }
        return NativeResult.scalar(.{ .int = @intCast(last) });
    }
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_next(w)) });
}

fn brkPrevious(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = -1 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = -1 });
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_previous(w)) });
}

fn brkCurrent(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = -1 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = -1 });
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_current(w)) });
}

fn brkFollowing(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.scalar(.{ .int = -1 });
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = -1 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = -1 });
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_following(w, @intCast(args[0].int))) });
}

fn brkPreceding(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.scalar(.{ .int = -1 });
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = -1 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = -1 });
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_preceding(w, @intCast(args[0].int))) });
}

fn brkIsBoundary(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .int) return NativeResult.scalar(.{ .bool = false });
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .bool = false });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = zphp_ubrk_isBoundary(w, @intCast(args[0].int)) != 0 });
}

fn brkGetRuleStatus(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return NativeResult.scalar(.{ .int = 0 });
    const w = getBrk(obj) orelse return NativeResult.scalar(.{ .int = 0 });
    return NativeResult.scalar(.{ .int = @intCast(zphp_ubrk_getRuleStatus(w)) });
}

fn brkGetLocale(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const obj = getThis(ctx) orelse return try NativeResult.copyString(ctx.allocator, "");
    const w = getBrk(obj) orelse return try NativeResult.copyString(ctx.allocator, "");
    var buf: [128]u8 = undefined;
    var status: UErrorCode = U_ZERO_ERROR;
    const ltype: c_int = if (args.len > 0 and args[0] == .int) @intCast(args[0].int) else 0;
    const n = zphp_ubrk_getLocaleByType(w, ltype, &buf, @intCast(buf.len), &status);
    if (status > U_ZERO_ERROR or n <= 0) return try NativeResult.copyString(ctx.allocator, "");
    return try NativeResult.copyString(ctx.allocator, buf[0..@intCast(n)]);
}

// ---------------- registration ----------------

const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;

// every intl op resets the global error on entry (intl_error_reset)
// intl functions refuse input that is not UTF-8, recording the conversion
// error; their wrapper turns the refusal into the function's failure value
fn rejectIllFormed(ctx: *NativeContext, s: []const u8) RuntimeError!void {
    if (std.unicode.utf8ValidateSlice(s)) return;
    _ = intlRecord(ctx.vm, U_INVALID_CHAR_FOUND);
    ctx.input_rejected = true;
    return error.RuntimeError;
}

fn intlWrap(comptime inner: NativeFn) NativeFn {
    return intlWrapFailing(inner, .{ .bool = false });
}

// input that is not valid UTF-8 makes an intl function answer `failure`,
// with the conversion error left for intl_get_error_code
fn intlWrapFailing(comptime inner: NativeFn, comptime failure: Value) NativeFn {
    return struct {
        fn wrapped(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
            intl_error.reset(ctx.vm, null);
            return inner(ctx, args) catch |err| {
                if (!ctx.input_rejected or ctx.vm.pending_exception != null) return err;
                ctx.input_rejected = false;
                return NativeResult.scalar(failure);
            };
        }
    }.wrapped;
}

// the status as the global error, without a message
pub fn intlRecord(vm: *@import("../runtime/vm.zig").VM, status: UErrorCode) bool {
    intl_error.reset(vm, null);
    intl_error.setCode(vm, null, status);
    return status > U_ZERO_ERROR;
}

pub const entries = .{};

pub fn register(vm: *VM, a: Allocator) !void {
    try registerBreakIteratorClass(vm, a);
    try @import("intlchar.zig").register(vm, a);
}

fn registerBreakIteratorClass(vm: *VM, a: Allocator) !void {
    inline for (.{ "IntlBreakIterator", "IntlRuleBasedBreakIterator", "IntlCodePointBreakIterator" }) |cls_name| {
        var def = ClassDef{ .name = cls_name, .native_cleanup = closeBrk, .native_clone = cloneBrk };
        if (comptime !std.mem.eql(u8, cls_name, "IntlBreakIterator")) {
            def.parent = "IntlBreakIterator";
        }
        try def.methods.put(a, "createWordInstance", .{ .name = "createWordInstance", .arity = 0, .is_static = true });
        try def.methods.put(a, "createCharacterInstance", .{ .name = "createCharacterInstance", .arity = 0, .is_static = true });
        try def.methods.put(a, "createLineInstance", .{ .name = "createLineInstance", .arity = 0, .is_static = true });
        try def.methods.put(a, "createSentenceInstance", .{ .name = "createSentenceInstance", .arity = 0, .is_static = true });
        try def.methods.put(a, "createTitleInstance", .{ .name = "createTitleInstance", .arity = 0, .is_static = true });
        try def.methods.put(a, "setText", .{ .name = "setText", .arity = 1 });
        try def.methods.put(a, "getText", .{ .name = "getText", .arity = 0 });
        try def.methods.put(a, "first", .{ .name = "first", .arity = 0 });
        try def.methods.put(a, "last", .{ .name = "last", .arity = 0 });
        try def.methods.put(a, "next", .{ .name = "next", .arity = 0 });
        try def.methods.put(a, "previous", .{ .name = "previous", .arity = 0 });
        try def.methods.put(a, "current", .{ .name = "current", .arity = 0 });
        try def.methods.put(a, "following", .{ .name = "following", .arity = 1 });
        try def.methods.put(a, "preceding", .{ .name = "preceding", .arity = 1 });
        try def.methods.put(a, "isBoundary", .{ .name = "isBoundary", .arity = 1 });
        try def.methods.put(a, "getRuleStatus", .{ .name = "getRuleStatus", .arity = 0 });
        try def.methods.put(a, "getLocale", .{ .name = "getLocale", .arity = 0 });

        try def.constant_order.append(a, "DONE");
        try def.constants.put(a, "DONE", .{ .int = -1 });
        // rule status tag ranges (PHP exposes these constants on the class)
        const tag_consts = .{
            .{ "WORD_NONE", 0 },      .{ "WORD_NONE_LIMIT", 100 },
            .{ "WORD_NUMBER", 100 },  .{ "WORD_NUMBER_LIMIT", 200 },
            .{ "WORD_LETTER", 200 },  .{ "WORD_LETTER_LIMIT", 300 },
            .{ "WORD_KANA", 300 },    .{ "WORD_KANA_LIMIT", 400 },
            .{ "WORD_IDEO", 400 },    .{ "WORD_IDEO_LIMIT", 500 },
            .{ "LINE_SOFT", 0 },      .{ "LINE_SOFT_LIMIT", 100 },
            .{ "LINE_HARD", 100 },    .{ "LINE_HARD_LIMIT", 200 },
            .{ "SENTENCE_TERM", 0 },  .{ "SENTENCE_TERM_LIMIT", 100 },
            .{ "SENTENCE_SEP", 100 }, .{ "SENTENCE_SEP_LIMIT", 200 },
        };
        inline for (tag_consts) |k| {
            try def.constant_order.append(a, k[0]);
            try def.constants.put(a, k[0], .{ .int = k[1] });
        }

        try vm.classes.put(a, cls_name, def);

        try vm.native_fns.put(a, cls_name ++ "::createWordInstance", intlWrap(brkCreateWord));
        try vm.native_fns.put(a, cls_name ++ "::createCharacterInstance", intlWrap(brkCreateChar));
        try vm.native_fns.put(a, cls_name ++ "::createLineInstance", intlWrap(brkCreateLine));
        try vm.native_fns.put(a, cls_name ++ "::createSentenceInstance", intlWrap(brkCreateSentence));
        try vm.native_fns.put(a, cls_name ++ "::createTitleInstance", intlWrap(brkCreateTitle));
        try vm.native_fns.put(a, cls_name ++ "::setText", intlWrap(brkSetText));
        try vm.native_fns.put(a, cls_name ++ "::getText", intlWrap(brkGetText));
        try vm.native_fns.put(a, cls_name ++ "::first", intlWrap(brkFirst));
        try vm.native_fns.put(a, cls_name ++ "::last", intlWrap(brkLast));
        try vm.native_fns.put(a, cls_name ++ "::next", intlWrap(brkNext));
        try vm.native_fns.put(a, cls_name ++ "::previous", intlWrap(brkPrevious));
        try vm.native_fns.put(a, cls_name ++ "::current", intlWrap(brkCurrent));
        try vm.native_fns.put(a, cls_name ++ "::following", intlWrap(brkFollowing));
        try vm.native_fns.put(a, cls_name ++ "::preceding", intlWrap(brkPreceding));
        try vm.native_fns.put(a, cls_name ++ "::isBoundary", intlWrap(brkIsBoundary));
        try vm.native_fns.put(a, cls_name ++ "::getRuleStatus", intlWrap(brkGetRuleStatus));
        try vm.native_fns.put(a, cls_name ++ "::getLocale", intlWrap(brkGetLocale));
    }
}

pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled) continue;
        switch (obj.native.kind) {
            .break_iterator => if (getBrk(obj)) |w| zphp_ubrk_close(w),
            else => {},
        }
    }
}
