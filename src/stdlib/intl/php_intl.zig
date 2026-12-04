// php's ext/intl/php_intl.c and common/common_error.cpp: the module's
// globals and ini settings (intl.default_locale, intl.error_level,
// intl.use_exceptions), its constants, the global error functions, and the
// argument parsing the extension's functions and methods share
const std = @import("std");
const icu = @import("icu.zig");
const intl_error = @import("intl_error.zig");
const value_mod = @import("../../runtime/value.zig");
const Value = value_mod.Value;
const PhpObject = value_mod.PhpObject;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const native_params = @import("../native_params.zig");
const Args = @import("../string_ports.zig").Args;
const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };
pub const NativeFn = *const fn (*NativeContext, []const Value) RuntimeError!NativeResult;
pub const Entry = struct { []const u8, NativeFn };

// zend_intl_globals: the global error, and the settings a constructor
// overrides while it runs (they throw, whatever the ini says)
pub const Globals = struct {
    g_error: intl_error.IntlError = .{},
    override: ?Override = null,
    // grapheme_*'s character break iterator, cloned for each use
    grapheme_iterator: ?*icu.UBreakIterator = null,

    pub const Override = struct { use_exceptions: bool, error_level: i64 };
};

pub fn globals(vm: *VM) RuntimeError!*Globals {
    if (vm.intl_globals) |p| return @ptrCast(@alignCast(p));
    const g = try vm.allocator.create(Globals);
    g.* = .{};
    vm.intl_globals = g;
    return g;
}

// RSHUTDOWN: the global error goes with the request
pub fn requestShutdown(vm: *VM) void {
    const p = vm.intl_globals orelse return;
    const g: *Globals = @ptrCast(@alignCast(p));
    g.g_error.deinit();
    if (g.grapheme_iterator) |bi| icu.zphp_icu_ubrk_close(bi);
    vm.allocator.destroy(g);
    vm.intl_globals = null;
}

// zend_ini_parse_bool
fn iniBool(text: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(text, "true") or std.ascii.eqlIgnoreCase(text, "yes") or std.ascii.eqlIgnoreCase(text, "on")) return true;
    return (std.fmt.parseInt(i64, std.mem.trim(u8, text, " "), 10) catch 0) != 0;
}

pub fn useExceptions(vm: *VM) bool {
    if (vm.intl_globals) |p| {
        const g: *Globals = @ptrCast(@alignCast(p));
        if (g.override) |o| return o.use_exceptions;
    }
    return iniBool(vm.ini_settings.get("intl.use_exceptions") orelse return false);
}

pub fn errorLevel(vm: *VM) i64 {
    if (vm.intl_globals) |p| {
        const g: *Globals = @ptrCast(@alignCast(p));
        if (g.override) |o| return o.error_level;
    }
    const text = vm.ini_settings.get("intl.error_level") orelse return 0;
    return @import("../../runtime/memory.zig").parseQuantity(text).value;
}

// the constructors' `INTL_G(use_exceptions) = true; INTL_G(error_level) = 0;`
// and the restore after: start returns what end puts back
pub fn overrideForConstructor(vm: *VM) RuntimeError!?Globals.Override {
    const g = try globals(vm);
    const saved = g.override;
    g.override = .{ .use_exceptions = true, .error_level = 0 };
    return saved;
}

pub fn restoreOverride(vm: *VM, saved: ?Globals.Override) void {
    const g = globals(vm) catch return;
    g.override = saved;
}

// OnUpdateErrorLevel: a non-zero level is deprecated
pub fn iniUpdateErrorLevel(vm: *VM, value: []const u8) RuntimeError!void {
    if (@import("../../runtime/memory.zig").parseQuantity(value).value != 0) {
        try vm.raiseError(VM.E_DEPRECATED, "ini_set(): Using a value different than 0 for intl.error_level is deprecated," ++
            " as the intl.error_level INI setting is deprecated." ++
            " Instead the intl.use_exceptions INI setting should be enabled to throw exceptions on errors" ++
            " or intl_get_error_code()/intl_get_error_message() should be used to manually deal with errors");
    }
}

// intl_locale_get_default: intl.default_locale, else ICU's default
pub fn localeGetDefault(vm: *VM) RuntimeError![:0]const u8 {
    if (vm.ini_settings.get("intl.default_locale")) |loc| if (loc.len > 0) return vm.transientZ(loc);
    return std.mem.span(icu.zphp_uloc_getDefault());
}

// canonicalize_locale_string: uloc_canonicalize, or null when it fails
pub fn canonicalizeLocale(a: Allocator, locale: [:0]const u8) Allocator.Error!?[:0]u8 {
    var buf: [icu.ULOC_FULLNAME_CAPACITY]u8 = undefined;
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    const len = icu.zphp_uloc_canonicalize(locale.ptr, &buf, buf.len, &status);
    if (icu.failure(status) or len <= 0) return null;
    return try a.dupeSentinel(u8, buf[0..@intCast(len)], 0);
}

// INTL_MAX_LOCALE_LEN
pub const max_locale_len = icu.ULOC_FULLNAME_CAPACITY - 1;

// ---------------------------------------------------------------- argument parsing

// one call of a function or method: php's zend_parse_method_parameters takes
// the object from $this for a method call and as argument #1 for the
// procedural form, so a parameter's number counts that object
pub const Call = struct {
    ctx: *NativeContext,
    label: []const u8,
    args: []const Value,
    has_this: bool,
    // the position of the method's first parameter in args' numbering
    base: usize,

    pub fn init(ctx: *NativeContext, args: []const Value) Call {
        const call = ctx.vm.native_call;
        const label = if (call) |c| c.label else "";
        const has_this = if (call) |c| c.instance else false;
        return .{ .ctx = ctx, .label = label, .args = args, .has_this = has_this, .base = 0 };
    }

    pub fn vm(self: Call) *VM {
        return self.ctx.vm;
    }

    // the zpp of this call's arguments, positions as php numbers them
    pub fn zpp(self: Call) Args {
        return Args.init(self.ctx, self.label, self.args);
    }

    // the method's i-th parameter (0-based, after the object)
    pub fn index(self: Call, i: usize) usize {
        return self.base + i;
    }

    pub fn has(self: Call, i: usize) bool {
        return self.base + i < self.args.len;
    }

    pub fn arg(self: Call, i: usize) Value {
        return if (self.base + i < self.args.len) self.args[self.base + i] else .null;
    }

    pub fn paramName(self: Call, full_index: usize) []const u8 {
        if (native_params.get(self.label)) |sig| if (full_index < sig.params.len) return sig.params[full_index].name;
        return "";
    }

    // "O" of zend_parse_method_parameters: $this, or argument #1 checked
    // against the class
    pub fn object(self: *Call, class: []const u8) RuntimeError!*PhpObject {
        if (self.has_this) {
            if (thisObject(self.ctx)) |o| return o;
        }
        self.base = 1;
        const v = if (self.args.len > 0) self.args[0] else Value.null;
        if (v == .object and self.ctx.vm.isInstanceOf(v.object.class_name, class)) return v.object;
        return self.zpp().typeError(0, self.paramName(0), class);
    }

    pub fn long(self: Call, i: usize) RuntimeError!i64 {
        return self.zpp().long(self.base + i, self.paramName(self.base + i));
    }

    pub fn longOrNull(self: Call, i: usize) RuntimeError!?i64 {
        return self.zpp().longOrNull(self.base + i, self.paramName(self.base + i));
    }

    pub fn double(self: Call, i: usize) RuntimeError!f64 {
        return self.zpp().double(self.base + i, self.paramName(self.base + i));
    }

    pub fn doubleOrNull(self: Call, i: usize) RuntimeError!?f64 {
        return self.zpp().doubleOrNull(self.base + i, self.paramName(self.base + i));
    }

    pub fn boolean(self: Call, i: usize) RuntimeError!bool {
        return self.zpp().boolean(self.base + i, self.paramName(self.base + i), false);
    }

    pub fn str(self: Call, i: usize) RuntimeError![]const u8 {
        return self.zpp().str(self.base + i, self.paramName(self.base + i));
    }

    pub fn strOrNull(self: Call, i: usize) RuntimeError!?[]const u8 {
        return self.zpp().strOrNull(self.base + i, self.paramName(self.base + i));
    }

    // Z_PARAM_PATH
    pub fn path(self: Call, i: usize) RuntimeError![]const u8 {
        return self.zpp().path(self.base + i, self.paramName(self.base + i));
    }

    // Z_PARAM_PATH_OR_NULL
    pub fn pathOrNull(self: Call, i: usize) RuntimeError!?[]const u8 {
        const s = (try self.strOrNull(i)) orelse return null;
        if (std.mem.indexOfScalar(u8, s, 0) != null) return self.zpp().valueError(self.base + i, self.paramName(self.base + i), "must not contain any null bytes");
        return s;
    }

    // Z_PARAM_ARRAY
    pub fn array(self: Call, i: usize) RuntimeError!*value_mod.PhpArray {
        const v = self.arg(i);
        if (v == .array) return v.array;
        return self.zpp().typeError(self.base + i, self.paramName(self.base + i), "array");
    }

    // Z_PARAM_OBJECT_OF_CLASS for a parameter after the object
    pub fn objectOf(self: Call, i: usize, class: []const u8) RuntimeError!*PhpObject {
        return self.zpp().object(self.base + i, self.paramName(self.base + i), class);
    }

    // zend_argument_value_error / zend_argument_type_error with php's
    // 1-based number in this call's numbering
    pub fn argumentError(self: Call, class: []const u8, number: usize, comptime fmt: []const u8, fmt_args: anytype) RuntimeError {
        const msg = try std.fmt.allocPrint(self.ctx.allocator, fmt, fmt_args);
        defer self.ctx.allocator.free(msg);
        const name = self.paramName(number - 1);
        const full = if (name.len > 0)
            try std.fmt.allocPrint(self.ctx.allocator, "{s}(): Argument #{d} (${s}) {s}", .{ self.label, number, name, msg })
        else
            try std.fmt.allocPrint(self.ctx.allocator, "{s}(): Argument #{d} {s}", .{ self.label, number, msg });
        defer self.ctx.allocator.free(full);
        try self.ctx.vm.setPendingException(class, full);
        return error.RuntimeError;
    }

    // the macros' `hasThis() ? pos - 1 : pos`, pos counting the object
    pub fn position(self: Call, pos_with_object: usize) usize {
        return if (self.has_this) pos_with_object - 1 else pos_with_object;
    }

    pub fn valueError(self: Call, pos_with_object: usize, comptime fmt: []const u8, fmt_args: anytype) RuntimeError {
        return self.argumentError("ValueError", self.position(pos_with_object), fmt, fmt_args);
    }
};

// zval_try_get_long: null when the value has no integer reading (or a
// warning it raised threw)
pub fn tryGetLong(ctx: *NativeContext, v: Value) RuntimeError!?i64 {
    switch (v) {
        .int => |n| return n,
        .null, .undef => return 0,
        .bool => |b| return @intFromBool(b),
        .float => |f| {
            const l = try dvalToLvalSafe(ctx, f);
            if (ctx.vm.pending_exception != null) return null;
            return l;
        },
        .string => |s| {
            const bytes = s.bytes();
            if (!Value.isNumericString(bytes)) return null;
            const trimmed = std.mem.trim(u8, bytes, " \t\n\r\x0b\x0c");
            if (std.fmt.parseInt(i64, trimmed, 10)) |n| return n else |_| {}
            const d = Value.toFloat(v);
            const l: i64 = if (!std.math.isFinite(d)) 0 else if (!Value.floatFitsInt(d)) (if (d > 0) std.math.maxInt(i64) else std.math.minInt(i64)) else @intFromFloat(d);
            if (@as(f64, @floatFromInt(l)) != d) {
                const msg = try std.fmt.allocPrint(ctx.allocator, "Implicit conversion from float-string \"{s}\" to int loses precision", .{bytes});
                defer ctx.allocator.free(msg);
                try ctx.vm.raiseError(VM.E_DEPRECATED, msg);
                if (ctx.vm.pending_exception != null) return null;
            }
            return l;
        },
        else => return null,
    }
}

// zend_dval_to_lval_safe: a float an int can't hold warns (and wraps), a
// fractional one is deprecated
pub fn dvalToLvalSafe(ctx: *NativeContext, d: f64) RuntimeError!i64 {
    var buf: [64]u8 = undefined;
    if (!Value.floatFitsInt(d)) {
        const shown: []const u8 = if (std.math.isNan(d)) "NAN" else if (std.math.isInf(d)) (if (d < 0) "-INF" else "INF") else @import("../formatted_print.zig").gcvt(d, -1, '.', 'E', &buf);
        const msg = try std.fmt.allocPrint(ctx.allocator, "The float {s} is not representable as an int, cast occurred", .{shown});
        defer ctx.allocator.free(msg);
        try ctx.vm.emitWarning(msg);
        return Value.dvalToLval(d);
    }
    const l: i64 = @intFromFloat(d);
    if (@as(f64, @floatFromInt(l)) != d) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Implicit conversion from float {s} to int loses precision", .{@import("../formatted_print.zig").gcvt(d, -1, '.', 'E', &buf)});
        defer ctx.allocator.free(msg);
        try ctx.vm.raiseError(VM.E_DEPRECATED, msg);
    }
    return l;
}

pub fn thisObject(ctx: *NativeContext) ?*PhpObject {
    if (ctx.vm.frame_count == 0) return null;
    const v = ctx.vm.currentFrame().vars.get("$this") orelse return null;
    return if (v == .object) v.object else null;
}

// a class's own zend_object_iterator (get_iterator), which foreach and the
// InternalIterator getIterator() returns both drive. its fields live on a
// holder object (foreach's marker, or the InternalIterator); key null means
// the iterator's index is the key
pub const ObjectIterator = struct {
    init: *const fn (*NativeContext, *PhpObject, *PhpObject) RuntimeError!void,
    rewind: *const fn (*NativeContext, *PhpObject, *PhpObject) RuntimeError!void,
    valid: *const fn (*NativeContext, *PhpObject, *PhpObject) RuntimeError!bool,
    current: *const fn (*NativeContext, *PhpObject, *PhpObject) RuntimeError!Value,
    key: ?*const fn (*NativeContext, *PhpObject, *PhpObject) RuntimeError!Value = null,
    next: *const fn (*NativeContext, *PhpObject, *PhpObject) RuntimeError!void,
    // get_iterator makes a new zend_object_iterator (a handle of its own);
    // false when it hands out one the object keeps
    fresh: bool = true,
    // no rewind function (dom's): InternalIterator::rewind() refuses once
    // the iteration moved
    no_rewind: bool = false,
};

// the intl class whose get_iterator an object uses: none once a subclass
// declares its own getIterator() (zend_implement_aggregate switches to the
// user's)
pub fn objectIterator(vm: *VM, obj: *PhpObject) ?*const ObjectIterator {
    // an IntlIterator (not an aggregate) is its own, unless a subclass
    // overrides a method
    const common_enum = @import("common_enum.zig");
    if (vm.isInstanceOf(obj.class_name, common_enum.class_name)) {
        return if (common_enum.userIterated(vm, obj.class_name)) null else &common_enum.object_funcs;
    }
    const Provider = struct { []const u8, *const ObjectIterator };
    const providers = [_]Provider{
        .{ "ResourceBundle", &@import("resourcebundle_iterator.zig").funcs },
        .{ "IntlBreakIterator", &@import("breakiterator_iterators.zig").funcs },
        // dom's php_dom_get_iterator shares the mechanism
        .{ "DOMNodeList", &@import("../dom/dom_iterators.zig").funcs },
        .{ "DOMNamedNodeMap", &@import("../dom/dom_iterators.zig").funcs },
        .{ "Dom\\NodeList", &@import("../dom/dom_iterators.zig").funcs },
        .{ "Dom\\NamedNodeMap", &@import("../dom/dom_iterators.zig").funcs },
        .{ "Dom\\DtdNamedNodeMap", &@import("../dom/dom_iterators.zig").funcs },
        .{ "Dom\\HTMLCollection", &@import("../dom/dom_iterators.zig").funcs },
        .{ "Dom\\TokenList", &@import("../dom/token_list.zig").funcs },
    };
    for (providers) |p| {
        if (!vm.isInstanceOf(obj.class_name, p[0])) continue;
        const owner = vm.findMethodInfo(obj.class_name, "getIterator") orelse return p[1];
        if (!std.ascii.eqlIgnoreCase(owner.defining, p[0])) return null;
        return p[1];
    }
    return null;
}

// php_error_docref(NULL, E_WARNING, ...): the message after the active
// function's name
pub fn docrefWarning(ctx: *NativeContext, comptime fmt: []const u8, args: anytype) RuntimeError!void {
    const func = intl_error.activeFunction(ctx.vm);
    const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): " ++ fmt, .{func} ++ args);
    defer ctx.allocator.free(msg);
    try ctx.vm.emitWarning(msg);
}

// zend_throw_error(NULL, ...)
pub fn throwError(ctx: *NativeContext, class: []const u8, comptime fmt: []const u8, args: anytype) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, fmt, args);
    defer ctx.allocator.free(msg);
    try intl_error.throwChained(ctx.vm, class, msg);
    return error.RuntimeError;
}

// a result, or the exception a function raised on its way to it
pub fn finish(ctx: *NativeContext, result: NativeResult) RuntimeError!NativeResult {
    if (ctx.vm.pending_exception != null) {
        if (result.value == .string) result.value.string.release();
        return error.RuntimeError;
    }
    return result;
}

pub fn boolResult(b: bool) NativeResult {
    return NativeResult.scalar(.{ .bool = b });
}

pub fn longResult(n: i64) NativeResult {
    return NativeResult.scalar(.{ .int = n });
}

pub fn doubleResult(d: f64) NativeResult {
    return NativeResult.scalar(.{ .float = d });
}

pub fn stringResult(ctx: *NativeContext, s: []const u8) RuntimeError!NativeResult {
    return NativeResult.copyString(ctx.allocator, s);
}

// a string the native allocated with ctx.allocator
pub fn ownedStringResult(ctx: *NativeContext, s: []u8) RuntimeError!NativeResult {
    if (s.len == 0) {
        ctx.allocator.free(s);
        return NativeResult.literal("");
    }
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, s));
}

// PHP_INTL_FUNCTION_WITH_ERROR_RESET
pub fn withErrorReset(comptime inner: NativeFn) NativeFn {
    return struct {
        fn wrapped(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
            intl_error.reset(ctx.vm, null);
            return finish(ctx, try inner(ctx, args));
        }
    }.wrapped;
}

// a function whose body resets the error itself (or doesn't)
pub fn plain(comptime inner: NativeFn) NativeFn {
    return struct {
        fn wrapped(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
            return finish(ctx, try inner(ctx, args));
        }
    }.wrapped;
}

// ---------------------------------------------------------------- common_error.cpp

fn intlGetErrorCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return longResult(intl_error.getCode(ctx.vm, null));
}

fn intlGetErrorMessage(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return ownedStringResult(ctx, try intl_error.globalMessage(ctx.vm, ctx.allocator));
}

fn intlIsFailure(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const code = try Args.init(ctx, "intl_is_failure", args).long(0, "errorCode");
    return boolResult(@as(i32, @truncate(code)) > 0);
}

fn intlErrorName(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const code = try Args.init(ctx, "intl_error_name", args).long(0, "errorCode");
    return stringResult(ctx, std.mem.span(icu.zphp_u_error_name(@truncate(code))));
}

pub const entries = [_]Entry{
    .{ "intl_get_error_code", plain(intlGetErrorCode) },
    .{ "intl_get_error_message", plain(intlGetErrorMessage) },
    .{ "intl_is_failure", plain(intlIsFailure) },
    .{ "intl_error_name", plain(intlErrorName) },
} ++ @import("calendar_methods.zig").entries ++
    @import("gregoriancalendar_methods.zig").entries ++
    @import("timezone_methods.zig").entries ++
    @import("dateformat.zig").entries ++
    @import("collator.zig").entries ++
    @import("locale_methods.zig").entries ++
    @import("formatter.zig").entries ++
    @import("msgformat.zig").entries ++
    @import("normalizer_normalize.zig").entries ++
    @import("idn.zig").entries ++
    @import("transliterator_methods.zig").entries ++
    @import("grapheme_string.zig").entries ++
    @import("resourcebundle_class.zig").entries;

// ---------------------------------------------------------------- registration

pub fn registerConstants(vm: *VM, a: Allocator) !void {
    const c = &vm.php_constants;
    try c.put(a, "INTL_MAX_LOCALE_LEN", .{ .int = max_locale_len });
    try c.put(a, "INTL_ICU_VERSION", .{ .string = Value.String.borrowed(std.mem.span(icu.zphp_icu_version())) });
    if (icu.zphp_icu_data_version()) |v| try c.put(a, "INTL_ICU_DATA_VERSION", .{ .string = Value.String.borrowed(std.mem.span(v)) });
    try c.put(a, "GRAPHEME_EXTR_COUNT", .{ .int = 0 });
    try c.put(a, "GRAPHEME_EXTR_MAXBYTES", .{ .int = 1 });
    try c.put(a, "GRAPHEME_EXTR_MAXCHARS", .{ .int = 2 });
    const n = icu.zphp_icu_constant_count();
    var i: i32 = 0;
    while (i < n) : (i += 1) {
        try c.put(a, std.mem.span(icu.zphp_icu_constant_name(i)), .{ .int = icu.zphp_icu_constant_value(i) });
    }
}

pub fn register(vm: *VM, a: Allocator) !void {
    try registerConstants(vm, a);
    try @import("common_enum.zig").register(vm, a);
    try @import("breakiterator_class.zig").register(vm, a);
    try @import("breakiterator_iterators.zig").registerParts(vm, a);
    try @import("uchar.zig").register(vm, a);
    try @import("timezone_class.zig").register(vm, a);
    try @import("calendar_class.zig").register(vm, a);
    try @import("dateformat_class.zig").register(vm, a);
    try @import("datepatterngenerator.zig").register(vm, a);
    try @import("collator_class.zig").register(vm, a);
    try @import("locale_class.zig").register(vm, a);
    try @import("formatter_class.zig").register(vm, a);
    try @import("msgformat_class.zig").register(vm, a);
    try @import("listformatter_class.zig").register(vm, a);
    try @import("rangeformatter_class.zig").register(vm, a);
    try @import("normalizer_class.zig").register(vm, a);
    try @import("transliterator_class.zig").register(vm, a);
    try @import("spoofchecker_class.zig").register(vm, a);
    try @import("resourcebundle_class.zig").register(vm, a);
    try @import("converter.zig").register(vm, a);
}

// the objects a script never let go of, when the vm goes
pub fn cleanupResources(objects: std.ArrayListUnmanaged(*PhpObject)) void {
    for (objects.items) |obj| {
        if (obj.pooled) continue;
        switch (obj.native.kind) {
            .calendar => _ = @import("calendar_class.zig").cleanup(obj),
            .intl_timezone => _ = @import("timezone_class.zig").cleanup(obj),
            .date_formatter => _ = @import("dateformat_class.zig").cleanup(obj),
            .intl_date_pattern_generator => _ = @import("datepatterngenerator.zig").cleanup(obj),
            .intl_iterator => _ = @import("common_enum.zig").cleanup(obj),
            .collator => _ = @import("collator_class.zig").cleanup(obj),
            .number_formatter => _ = @import("formatter_class.zig").cleanup(obj),
            .intl_message_formatter => _ = @import("msgformat_class.zig").cleanup(obj),
            .list_formatter => _ = @import("listformatter_class.zig").cleanup(obj),
            .intl_range_formatter => _ = @import("rangeformatter_class.zig").cleanup(obj),
            .transliterator => _ = @import("transliterator_class.zig").cleanup(obj),
            .intl_spoofchecker => _ = @import("spoofchecker_class.zig").cleanup(obj),
            .intl_resource_bundle => _ = @import("resourcebundle_class.zig").cleanup(obj),
            .intl_converter => _ = @import("converter.zig").cleanup(obj),
            .break_iterator => _ = @import("breakiterator_class.zig").cleanup(obj),
            else => {},
        }
    }
}
