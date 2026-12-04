const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const std = @import("std");
const error_format = @import("../error_format.zig");
const class_names = @import("../runtime/class_names.zig");
const callables = @import("../runtime/callables.zig");
const object_properties = @import("../runtime/object_properties.zig");
const object_iter = @import("../runtime/object_iter.zig");
const paths = @import("../paths.zig");
const php_version = @import("../php_version.zig");
const bundle = @import("../bundle.zig");
const platform = @import("../platform.zig");
const Value = @import("../runtime/value.zig").Value;
const PhpArray = @import("../runtime/value.zig").PhpArray;
const PhpObject = @import("../runtime/value.zig").PhpObject;
const value_mod = @import("../runtime/value.zig");
const VM = @import("../runtime/vm.zig").VM;
const NativeContext = @import("../runtime/vm.zig").NativeContext;
const ClassDef = @import("../runtime/vm.zig").ClassDef;
const includes = @import("../runtime/includes.zig");
const spl_iterator_classes = @import("spl_iterator_classes.zig");
const open_basedir = @import("open_basedir.zig");
const RuntimeError = error{ RuntimeError, OutOfMemory };

pub const entries = .{
    .{ "count", count },
    .{ "strlen", strlen },
    .{ "intval", intval },
    .{ "floatval", floatval },
    .{ "doubleval", floatval },
    .{ "strval", strval },
    .{ "gettype", gettype },
    .{ "get_debug_type", get_debug_type },
    .{ "is_array", is_array },
    .{ "is_null", is_null },
    .{ "is_int", is_int },
    .{ "is_integer", is_int },
    .{ "is_long", is_int },
    .{ "is_float", is_float },
    .{ "is_double", is_float },
    .{ "is_string", is_string },
    .{ "is_bool", is_bool },
    .{ "is_numeric", is_numeric },
    .{ "isset", native_isset },
    .{ "empty", native_empty },
    .{ "boolval", boolval },
    .{ "define", native_define },
    .{ "defined", native_defined },
    .{ "constant", native_constant },
    .{ "get_defined_constants", native_get_defined_constants },
    .{ "is_object", is_object },
    .{ "get_class", get_class },
    .{ "get_called_class", get_called_class },
    .{ "class_exists", class_exists },
    .{ "get_declared_classes", native_get_declared_classes },
    .{ "get_declared_interfaces", native_get_declared_interfaces },
    .{ "get_declared_traits", native_get_declared_traits },
    .{ "method_exists", method_exists },
    .{ "property_exists", property_exists },
    .{ "is_callable", native_is_callable },
    .{ "settype", native_settype },
    .{ "call_user_func", native_call_user_func },
    .{ "clone", native_clone },
    .{ "forward_static_call", native_forward_static_call },
    .{ "forward_static_call_array", native_forward_static_call_array },
    .{ "call_user_func_array", native_call_user_func_array },
    .{ "function_exists", native_function_exists },
    .{ "get_object_vars", native_get_object_vars },
    .{ "get_mangled_object_vars", native_get_mangled_object_vars },
    .{ "get_class_methods", native_get_class_methods },
    .{ "get_class_vars", native_get_class_vars },
    .{ "get_parent_class", native_get_parent_class },
    .{ "is_a", native_is_a },
    .{ "is_subclass_of", native_is_subclass_of },
    .{ "spl_object_id", native_spl_object_id },
    .{ "exit", native_exit },
    .{ "die", native_exit },
    .{ "version_compare", native_version_compare },
    .{ "php_sapi_name", native_php_sapi_name },
    .{ "php_version", native_php_version },
    .{ "phpversion", native_php_version },
    .{ "zend_version", native_zend_version },
    .{ "getmypid", native_getmypid },
    .{ "getmyuid", native_getmyuid },
    .{ "getmygid", native_getmygid },
    .{ "get_current_user", native_get_current_user },
    .{ "getmyinode", native_noop_zero },
    .{ "ini_get", native_ini_get },
    .{ "ini_parse_quantity", native_ini_parse_quantity },
    .{ "ini_get_all", native_ini_get_all },
    .{ "ini_restore", native_ini_restore },
    .{ "get_cfg_var", native_get_cfg_var },
    .{ "ini_set", native_ini_set },
    .{ "ini_alter", native_ini_set },
    .{ "opcache_compile_file", native_noop_true },
    .{ "opcache_get_status", native_opcache_get_status },
    .{ "opcache_get_configuration", native_opcache_get_configuration },
    .{ "opcache_invalidate", native_noop_true },
    .{ "opcache_is_script_cached", native_noop_false },
    .{ "opcache_reset", native_noop_true },
    .{ "ignore_user_abort", native_ignore_user_abort },
    .{ "getmxrr", native_getmxrr },
    .{ "dns_get_mx", native_getmxrr },
    .{ "spl_classes", native_spl_classes },
    .{ "iconv_mime_decode", native_iconv_mime_decode },
    .{ "iconv_mime_decode_headers", native_iconv_mime_decode_headers },
    .{ "iconv_mime_encode", native_iconv_mime_encode },
    .{ "gc_status", native_gc_status },
    .{ "gc_mem_caches", native_noop_zero },
    .{ "extension_loaded", native_extension_loaded },
    .{ "get_loaded_extensions", native_get_loaded_extensions },
    .{ "get_extension_funcs", native_get_extension_funcs },
    .{ "get_included_files", native_get_included_files },
    .{ "get_required_files", native_get_included_files },
    .{ "memory_get_usage", native_memory_get_usage },
    .{ "memory_get_peak_usage", native_memory_get_peak_usage },
    .{ "memory_reset_peak_usage", native_memory_reset_peak_usage },
    .{ "eval", native_eval },
    .{ "gc_enabled", native_gc_enabled },
    .{ "gc_disable", native_gc_disable },
    .{ "gc_enable", native_gc_enable },
    .{ "gc_collect_cycles", native_gc_collect_cycles },
    .{ "set_error_handler", native_set_error_handler },
    .{ "set_exception_handler", native_set_exception_handler },
    .{ "restore_error_handler", native_restore_error_handler },
    .{ "restore_exception_handler", native_restore_exception_handler },
    .{ "get_error_handler", native_get_error_handler },
    .{ "get_exception_handler", native_get_exception_handler },
    .{ "register_shutdown_function", native_register_shutdown_function },
    .{ "register_tick_function", native_register_tick_function },
    .{ "unregister_tick_function", native_unregister_tick_function },
    .{ "error_reporting", native_error_reporting },
    .{ "error_get_last", native_error_get_last },
    .{ "error_clear_last", native_error_clear_last },
    .{ "get_include_path", native_get_include_path },
    .{ "set_include_path", native_set_include_path },
    .{ "trigger_error", native_trigger_error },
    .{ "user_error", native_trigger_error },
    .{ "error_log", native_error_log },
    .{ "__zphp_match_unhandled_msg", native_match_unhandled_msg },
    .{ "class_alias", native_class_alias },
    .{ "assert", native_assert },
    .{ "assert_options", native_assert_options },
    .{ "spl_object_hash", native_spl_object_hash },
    .{ "is_scalar", is_scalar },
    .{ "is_iterable", is_iterable },
    .{ "is_countable", is_countable },
    .{ "ctype_alpha", ctype_alpha },
    .{ "ctype_digit", ctype_digit },
    .{ "ctype_alnum", ctype_alnum },
    .{ "ctype_space", ctype_space },
    .{ "ctype_upper", ctype_upper },
    .{ "ctype_lower", ctype_lower },
    .{ "ctype_xdigit", ctype_xdigit },
    .{ "ctype_print", ctype_print },
    .{ "ctype_punct", ctype_punct },
    .{ "ctype_cntrl", ctype_cntrl },
    .{ "ctype_graph", ctype_graph },
    .{ "func_get_args", native_func_get_args },
    .{ "func_num_args", native_func_num_args },
    .{ "func_get_arg", native_func_get_arg },
    .{ "interface_exists", native_interface_exists },
    .{ "enum_exists", native_enum_exists },
    .{ "iterator_to_array", spl_iterator_classes.iteratorToArray },
    .{ "iterator_count", spl_iterator_classes.iteratorCount },
    .{ "iterator_apply", spl_iterator_classes.iteratorApplyFn },
    .{ "filter_var", native_filter_var },
    .{ "filter_id", native_filter_id },
    .{ "filter_list", native_filter_list },
    .{ "filter_has_var", native_filter_has_var },
    .{ "filter_input", native_filter_input },
    .{ "filter_input_array", native_filter_input_array },
    .{ "filter_var_array", native_filter_var_array },
    .{ "is_resource", native_is_resource },
    .{ "get_resource_type", native_get_resource_type },
    .{ "get_resources", native_get_resources },
    .{ "get_resource_id", native_get_resource_id },
};

fn native_define(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    if (args.len == 3) {
        try ctx.vm.raiseError(8192, "define(): Argument #3 ($case_insensitive) is ignored and treated as false since declaration of case-insensitive constants is no longer supported, passing the argument explicitly is unnecessary");
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
    }
    if (std.mem.indexOf(u8, args[0].string.bytes(), "::") != null) {
        try ctx.vm.setPendingException("ValueError", "define(): Argument #1 ($constant_name) cannot be a class constant");
        return error.RuntimeError;
    }
    if (args.len == 3 and args[2].isTruthy()) {
        try ctx.vm.raiseError(VM.E_WARNING, "define(): Argument #3 ($case_insensitive) is ignored since declaration of case-insensitive constants is no longer supported, this will be an error in PHP 9.0");
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
    }
    // copy_constant_array: the constant holds the values, not references
    var path: std.ArrayListUnmanaged(*PhpArray) = .empty;
    defer path.deinit(ctx.allocator);
    const value: Value = if (args[1] == .array) (if (try derefCopy(ctx, args[1].array, &path)) |copy| .{ .array = copy } else args[1]) else args[1];
    if (ctx.vm.php_constants.contains(args[0].string.bytes())) {
        _ = try ctx.vm.defineConstant(args[0].string.bytes(), value);
        return NativeResult.scalar(.{ .bool = false });
    }
    const name = try ctx.createString(args[0].string.bytes());
    if (!try ctx.vm.defineConstant(name, value)) return NativeResult.scalar(.{ .bool = false });
    try ctx.vm.user_constants.put(ctx.allocator, name, try ctx.vm.internName(ctx.vm.currentSourcePosition().file));
    return NativeResult.scalar(.{ .bool = true });
}

// a copy of arr without its references (ZVAL_COPY_DEREF), or null when it has
// none at any depth and can be shared
fn derefCopy(ctx: *NativeContext, arr: *PhpArray, path: *std.ArrayListUnmanaged(*PhpArray)) RuntimeError!?*PhpArray {
    // validate_constant_array: an array that contains itself is refused
    if (std.mem.indexOfScalar(*PhpArray, path.items, arr) != null or path.items.len > 4096) {
        try ctx.vm.setPendingException("ValueError", "define(): Argument #2 ($value) cannot be a recursive array");
        return error.RuntimeError;
    }
    try path.append(ctx.allocator, arr);
    defer path.items.len -= 1;
    var needed = false;
    var nested: std.ArrayListUnmanaged(?*PhpArray) = .empty;
    defer nested.deinit(ctx.allocator);
    for (arr.entries.items) |e| {
        if (e.ref != null) needed = true;
        const v = if (e.ref) |r| r.* else e.value;
        const inner: ?*PhpArray = if (v == .array) try derefCopy(ctx, v.array, path) else null;
        if (inner != null) needed = true;
        try nested.append(ctx.allocator, inner);
    }
    if (!needed) return null;
    const copy = try ctx.createArray();
    for (arr.entries.items, nested.items) |e, inner| {
        const v: Value = if (inner) |c| .{ .array = c } else if (e.ref) |r| r.* else e.value;
        try copy.set(ctx.allocator, e.key, v);
    }
    return copy;
}

// zend_get_class_constant_ex's zend_fetch_class: self, parent and static name
// the caller's class, its parent and its called class, and are an Error
// where there is none
fn relativeConstantClass(ctx: *NativeContext, written: []const u8) RuntimeError![]const u8 {
    inline for (.{ "self", "parent", "static" }) |word| {
        if (std.ascii.eqlIgnoreCase(written, word)) {
            const resolved = ctx.vm.resolveStaticClassName(word);
            if (!std.mem.eql(u8, resolved, word)) return resolved;
            const msg = try ctx.vm.classNotFoundMessage(word);
            defer ctx.allocator.free(msg);
            try ctx.vm.setPendingException("Error", msg);
            return error.RuntimeError;
        }
    }
    return written;
}

fn native_defined(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const name = args[0].string.bytes();
    if (ctx.vm.php_constants.contains(name)) return NativeResult.scalar(.{ .bool = true });
    // PHP treats leading-backslash and no-leading-backslash equivalently
    // for fully qualified constant lookups: defined('\M\PI') == defined('M\PI')
    if (name.len > 0 and name[0] == '\\') {
        if (ctx.vm.php_constants.contains(name[1..])) return NativeResult.scalar(.{ .bool = true });
    }
    if (std.mem.indexOf(u8, name, "::")) |sep| {
        // zend_lookup_class skips a leading backslash of the class name
        const written_class = name[0..sep];
        const class_name = try relativeConstantClass(ctx, if (written_class.len > 0 and written_class[0] == '\\') written_class[1..] else written_class);
        const prop_name = name[sep + 2 ..];
        // ZEND_FETCH_CLASS_SILENT: a constant the scope can't see isn't defined
        if (ctx.vm.getClassConstant(class_name, prop_name) != null) return NativeResult.scalar(.{ .bool = !ctx.vm.classConstantVisibility(class_name, prop_name).denied });
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
    }
    return NativeResult.scalar(.{ .bool = false });
}

fn native_constant(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.null);
    // zend_get_constant_ex: a leading backslash names the same constant
    const written = args[0].string.bytes();
    const name = if (written.len > 0 and written[0] == '\\') written[1..] else written;
    if (ctx.vm.php_constants.get(name)) |v| {
        try ctx.vm.warnDeprecatedConstant(name);
        return NativeResult.share(v);
    }
    if (std.mem.indexOf(u8, name, "::")) |sep| {
        const class_name = try relativeConstantClass(ctx, name[0..sep]);
        const prop_name = name[sep + 2 ..];
        if (ctx.vm.traits.contains(class_name)) {
            const msg = try std.fmt.allocPrint(ctx.allocator, "Cannot access trait constant {s}::{s} directly", .{ ctx.vm.declaredClassName(class_name), prop_name });
            defer ctx.allocator.free(msg);
            try ctx.vm.setPendingException("Error", msg);
            return error.RuntimeError;
        }
        const found = ctx.vm.getClassConstant(class_name, prop_name);
        if (found == null and ctx.vm.pending_exception != null) return error.RuntimeError;
        if (found) |v| {
            try ctx.vm.checkClassConstantAccess(class_name, prop_name);
            _ = try ctx.vm.warnDeprecatedClassConstant(class_name, prop_name);
            return NativeResult.share(v);
        }
        // zend_get_class_constant_ex: a class that doesn't exist is
        // zend_fetch_class's error, a missing constant names the class as given
        const relative = std.ascii.eqlIgnoreCase(class_name, "self") or std.ascii.eqlIgnoreCase(class_name, "parent") or std.ascii.eqlIgnoreCase(class_name, "static");
        if (!relative) {
            const msg = if (ctx.vm.classes.contains(class_name) or ctx.vm.interfaces.contains(class_name) or ctx.vm.traits.contains(class_name))
                try std.fmt.allocPrint(ctx.allocator, "Undefined constant {s}::{s}", .{ name[0..sep], prop_name })
            else
                try ctx.vm.classNotFoundMessage(class_name);
            defer ctx.allocator.free(msg);
            try ctx.vm.setPendingException("Error", msg);
            return error.RuntimeError;
        }
    }
    const msg = try std.fmt.allocPrint(ctx.allocator, "Undefined constant \"{s}\"", .{written});
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("Error", msg);
    return error.RuntimeError;
}

fn native_get_defined_constants(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const categorize = args.len >= 1 and args[0].isTruthy();
    if (categorize) {
        // grouped by the module that registered each constant
        const root = try ctx.createArray();
        const internal = try ctx.createArray();
        const user = try ctx.createArray();
        try root.set(ctx.allocator, .{ .string = Value.String.borrowed("Core") }, .{ .array = internal });
        const extensions = @import("extensions_generated.zig");
        var it = ctx.vm.php_constants.iterator();
        while (it.next()) |entry| {
            const name = entry.key_ptr.*;
            if (ctx.vm.user_constants.contains(name)) {
                try user.set(ctx.allocator, .{ .string = Value.String.borrowed(name) }, entry.value_ptr.*);
                continue;
            }
            // the session registers SID as it starts
            const module: []const u8 = if (std.mem.eql(u8, name, "SID") and @import("session.zig").sidDeprecated(ctx.vm)) "session" else extensions.constants.get(name) orelse "Core";
            const group: *PhpArray = if (std.mem.eql(u8, module, "Core")) internal else blk: {
                const existing = root.get(.{ .string = Value.String.borrowed(module) });
                if (existing == .array) break :blk existing.array;
                const fresh = try ctx.createArray();
                try root.set(ctx.allocator, .{ .string = Value.String.borrowed(module) }, .{ .array = fresh });
                break :blk fresh;
            };
            try group.set(ctx.allocator, .{ .string = Value.String.borrowed(name) }, entry.value_ptr.*);
        }
        try root.set(ctx.allocator, .{ .string = Value.String.borrowed("user") }, .{ .array = user });
        return NativeResult.borrowed(.{ .array = root });
    }
    const flat = try ctx.createArray();
    var it = ctx.vm.php_constants.iterator();
    while (it.next()) |entry| {
        try flat.set(ctx.allocator, .{ .string = Value.String.borrowed(entry.key_ptr.*) }, entry.value_ptr.*);
    }
    return NativeResult.borrowed(.{ .array = flat });
}

// PHP's type-name used in TypeError messages: 'string', 'int', 'float',
// 'array', 'true', 'false', 'null', or the class name for objects
pub fn phpTypeName(v: Value) []const u8 {
    return v.valueName();
}

// php warns when an object without a numeric conversion is cast to a number
fn warnObjectToNumber(ctx: *NativeContext, v: Value, comptime target: []const u8) RuntimeError!void {
    if (v != .object or @import("../runtime/value.zig").nativeCast(v.object, .number) != null) return;
    const msg = try std.fmt.allocPrint(ctx.allocator, "Object of class {s} could not be converted to " ++ target, .{v.object.class_name});
    defer ctx.allocator.free(msg);
    try ctx.vm.emitWarning(msg);
}

extern fn strtoll(s: [*:0]const u8, end: ?*[*:0]u8, base: c_int) c_longlong;

// php's intval(): zval_get_long for base 10 or a non-string, else c's
// strtol in that base, after php's own handling of a 0b prefix
fn intval(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const base = if (args.len >= 2) try @import("string_ports.zig").Args.init(ctx, "intval", args).long(1, "base") else 10;
    if (args[0] != .string or base == 10) {
        try warnObjectToNumber(ctx, args[0], "int");
        // PHP: intval(array) is 0 for empty array, 1 for non-empty
        if (args[0] == .array) {
            return NativeResult.scalar(.{ .int = if (args[0].array.entries.items.len == 0) @as(i64, 0) else @as(i64, 1) });
        }
        return NativeResult.scalar(.{ .int = Value.toInt(args[0]) });
    }
    var s = args[0].string.bytes();
    // c strings end at a nul
    if (std.mem.indexOfScalar(u8, s, 0)) |nul| s = s[0..nul];
    const a = ctx.allocator;
    if (base == 0 or base == 2) {
        var t = s;
        while (t.len > 0 and (t[0] == ' ' or (t[0] >= '\t' and t[0] <= '\r'))) t = t[1..];
        // three bytes or more cover "0b#" and "-0b"
        if (t.len > 2) {
            const offset: usize = if (t[0] == '-' or t[0] == '+') 1 else 0;
            if (t[offset] == '0' and (t[offset + 1] == 'b' or t[offset + 1] == 'B')) {
                const tmp = try a.allocSentinel(u8, t.len - 2, 0);
                defer a.free(tmp);
                if (offset == 1) tmp[0] = t[0];
                @memcpy(tmp[offset..], t[offset + 2 ..]);
                return NativeResult.scalar(.{ .int = strtoll(tmp.ptr, null, 2) });
            }
        }
    }
    const z = try a.dupeSentinel(u8, s, 0);
    defer a.free(z);
    // c's strtol takes bases 2 to 36, and 0; any other yields 0
    if (base != 0 and (base < 2 or base > 36)) return NativeResult.scalar(.{ .int = 0 });
    return NativeResult.scalar(.{ .int = strtoll(z.ptr, null, @intCast(base)) });
}

fn floatval(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .float = 0.0 });
    try warnObjectToNumber(ctx, args[0], "float");
    return NativeResult.scalar(.{ .float = Value.toFloat(args[0]) });
}

fn strval(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("");
    if (args[0] == .string) return NativeResult.share(args[0]);
    // PHP's strval on an object dispatches through __toString. Without this,
    // we'd print "Object" instead of the user-defined string form
    if (args[0] == .object) {
        const obj = args[0].object;
        if (ctx.vm.hasMethod(obj.class_name, "__toString")) {
            const r = try ctx.vm.callMethod(obj, "__toString", &.{});
            if (r == .string) return NativeResult.share(r);
        }
        // zval_get_string: an object without __toString can't be one
        const msg = try std.fmt.allocPrint(ctx.allocator, "Object of class {s} could not be converted to string", .{@import("../runtime/class_names.zig").display(obj.class_name)});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("Error", msg);
        return error.RuntimeError;
    }
    if (args[0] == .array) try ctx.vm.emitWarning("Array to string conversion");
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    try args[0].format(&buf, ctx.allocator);
    const s = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, s));
}

fn gettype(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("NULL");
    return switch (args[0]) {
        .null, .undef => NativeResult.literal("NULL"),
        .bool => NativeResult.literal("boolean"),
        .int => NativeResult.literal("integer"),
        .float => NativeResult.literal("double"),
        .string => NativeResult.literal("string"),
        .array => NativeResult.literal("array"),
        .object, .generator, .fiber => NativeResult.literal("object"),
        .resource => |r| if (value_mod.resourceClosed(r)) NativeResult.literal("resource (closed)") else NativeResult.literal("resource"),
    };
}

fn get_debug_type(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.literal("null");
    return switch (args[0]) {
        .null, .undef => NativeResult.literal("null"),
        .bool => NativeResult.literal("bool"),
        .int => NativeResult.literal("int"),
        .float => NativeResult.literal("float"),
        .string => NativeResult.literal("string"),
        .array => NativeResult.literal("array"),
        .object => |o| try NativeResult.copyString(ctx.allocator, class_names.display(o.class_name)),
        .generator => NativeResult.literal("Generator"),
        .fiber => NativeResult.literal("Fiber"),
        .resource => |r| if (value_mod.resourceClosed(r))
            NativeResult.literal("resource (closed)")
        else
            NativeResult.takeString(try Value.String.adopt(ctx.allocator, try std.fmt.allocPrint(ctx.allocator, "resource ({s})", .{value_mod.resourceTypeName(r)}))),
    };
}

fn is_array(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = args.len > 0 and args[0] == .array });
}

fn is_null(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = args.len == 0 or args[0] == .null });
}

fn is_int(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = args.len > 0 and args[0] == .int });
}

fn is_float(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = args.len > 0 and args[0] == .float });
}

fn is_string(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = args[0] == .string });
}

fn is_bool(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = args.len > 0 and args[0] == .bool });
}

fn is_numeric(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = switch (args[0]) {
        .int, .float => true,
        .string => |s| isNumericString(s.bytes()),
        else => false,
    } });
}

// PHP's is_numeric: optional sign, digits, optional fractional/exponent.
// Rejects Inf, NaN, hex/octal/binary literals, underscores - even though
// std.fmt.parseFloat accepts some of those
fn isNumericString(input: []const u8) bool {
    var s = input;
    while (s.len > 0 and (s[0] == ' ' or s[0] == '\t' or s[0] == '\n' or s[0] == '\r' or s[0] == '\x0b' or s[0] == '\x0c')) s = s[1..];
    while (s.len > 0 and (s[s.len - 1] == ' ' or s[s.len - 1] == '\t' or s[s.len - 1] == '\n' or s[s.len - 1] == '\r' or s[s.len - 1] == '\x0b' or s[s.len - 1] == '\x0c')) s = s[0 .. s.len - 1];
    if (s.len == 0) return false;

    var i: usize = 0;
    if (s[0] == '+' or s[0] == '-') i = 1;
    if (i >= s.len) return false;

    var int_digits: usize = 0;
    while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) int_digits += 1;

    var frac_digits: usize = 0;
    if (i < s.len and s[i] == '.') {
        i += 1;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) frac_digits += 1;
    }
    if (int_digits == 0 and frac_digits == 0) return false;

    if (i < s.len and (s[i] == 'e' or s[i] == 'E')) {
        i += 1;
        if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
        var exp_digits: usize = 0;
        while (i < s.len and s[i] >= '0' and s[i] <= '9') : (i += 1) exp_digits += 1;
        if (exp_digits == 0) return false;
    }
    return i == s.len;
}

fn native_isset(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = args[0] != .null });
}

fn native_empty(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = true });
    return NativeResult.scalar(.{ .bool = !args[0].isTruthy() });
}

fn strlen(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .int = 0 });
    return switch (args[0]) {
        .string => |s| NativeResult.scalar(.{ .int = @intCast(s.bytes().len) }),
        .int => |i| blk: {
            var buf: [32]u8 = undefined;
            const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch break :blk NativeResult.scalar(.{ .int = 0 });
            break :blk NativeResult.scalar(.{ .int = @intCast(s.len) });
        },
        // a float as php turns it into a string, with the precision ini
        .float => NativeResult.scalar(.{ .int = @intCast((try ctx.vm.transientFormatted(args[0])).bytes().len) }),
        .bool => |b| NativeResult.scalar(.{ .int = if (b) 1 else 0 }),
        .null => NativeResult.scalar(.{ .int = 0 }),
        .object => |obj| blk: {
            if (ctx.vm.hasMethod(obj.class_name, "__toString")) {
                const result = try ctx.vm.callMethod(obj, "__toString", &.{});
                if (result == .string) break :blk NativeResult.scalar(.{ .int = @intCast(result.string.bytes().len) });
            }
            // object without __toString: PHP throws TypeError with the class name
            const msg = try std.fmt.allocPrint(ctx.allocator, "strlen(): Argument #1 ($string) must be of type string, {s} given", .{phpTypeName(args[0])});
            defer ctx.allocator.free(msg);
            try ctx.vm.setPendingException("TypeError", msg);
            break :blk error.RuntimeError;
        },
        .array => blk: {
            try ctx.vm.setPendingException("TypeError", "strlen(): Argument #1 ($string) must be of type string, array given");
            break :blk error.RuntimeError;
        },
        else => NativeResult.scalar(.{ .int = 0 }),
    };
}

fn boolval(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = args[0].isTruthy() });
}

fn is_object(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    if (args[0] == .object) return NativeResult.scalar(.{ .bool = true });
    if (args[0] == .generator) return NativeResult.scalar(.{ .bool = true });
    if (args[0] == .fiber) return NativeResult.scalar(.{ .bool = true });
    return NativeResult.scalar(.{ .bool = false });
}

fn is_scalar(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{
        .bool = switch (args[0]) {
            .int, .float, .bool, .string => true,
            else => false,
        },
    });
}

fn is_iterable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    if (args[0] == .array or args[0] == .generator) return NativeResult.scalar(.{ .bool = true });
    if (args[0] == .object) {
        const cn = args[0].object.class_name;
        if (ctx.vm.isInstanceOf(cn, "Traversable")) return NativeResult.scalar(.{ .bool = true });
        if (ctx.vm.isInstanceOf(cn, "Iterator")) return NativeResult.scalar(.{ .bool = true });
        if (ctx.vm.isInstanceOf(cn, "IteratorAggregate")) return NativeResult.scalar(.{ .bool = true });
        if (ctx.vm.hasMethod(cn, "getIterator")) return NativeResult.scalar(.{ .bool = true });
        if (ctx.vm.hasMethod(cn, "current") and ctx.vm.hasMethod(cn, "next")) return NativeResult.scalar(.{ .bool = true });
    }
    return NativeResult.scalar(.{ .bool = false });
}

fn is_countable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    if (args[0] == .array) return NativeResult.scalar(.{ .bool = true });
    if (args[0] == .object) {
        const cn = args[0].object.class_name;
        if (ctx.vm.isInstanceOf(cn, "Countable")) return NativeResult.scalar(.{ .bool = true });
        if (ctx.vm.hasMethod(cn, "count")) return NativeResult.scalar(.{ .bool = true });
    }
    return NativeResult.scalar(.{ .bool = false });
}

fn ctypeCheck(args: []const Value, comptime pred: fn (u8) bool) Value {
    if (args.len == 0) return .{ .bool = false };
    // PHP 8.1+: int args in [-128, 255] are interpreted as a single ASCII char
    // (negative gets +256). Other ints are interpreted as the decimal string.
    if (args[0] == .int) {
        const i = args[0].int;
        if (i >= -128 and i <= 255) {
            const code: u8 = if (i < 0) @intCast(i + 256) else @intCast(i);
            return .{ .bool = pred(code) };
        }
        var buf: [32]u8 = undefined;
        const s = std.fmt.bufPrint(&buf, "{d}", .{i}) catch return Value{ .bool = false };
        for (s) |c| if (!pred(c)) return Value{ .bool = false };
        return .{ .bool = true };
    }
    if (args[0] != .string) return .{ .bool = false };
    const s = args[0].string.bytes();
    if (s.len == 0) return .{ .bool = false };
    for (s) |c| {
        if (!pred(c)) return .{ .bool = false };
    }
    return .{ .bool = true };
}

fn ctype_alpha(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isAlphabetic));
}
fn ctype_digit(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isDigit));
}
fn ctype_alnum(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isAlphanumeric));
}
fn ctype_space(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isWhitespace));
}
fn ctype_upper(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isUpper));
}
fn ctype_lower(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isLower));
}
fn ctype_xdigit(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isHex));
}
fn ctype_print(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isPrint));
}
fn ctype_punct(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, isPunct));
}
fn ctype_cntrl(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, std.ascii.isControl));
}
fn ctype_graph(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(ctypeCheck(args, isGraph));
}

fn isPunct(c: u8) bool {
    return std.ascii.isPrint(c) and !std.ascii.isAlphanumeric(c) and c != ' ';
}
fn isGraph(c: u8) bool {
    return std.ascii.isPrint(c) and c != ' ';
}

fn get_class(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) {
        // php 8.3+: the class of the calling scope, deprecated
        const scope = ctx.vm.currentDefiningClass() orelse {
            try ctx.vm.setPendingException("Error", "get_class() without arguments must be called from within a class");
            return error.RuntimeError;
        };
        try ctx.vm.raiseError(8192, "Calling get_class() without arguments is deprecated");
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return NativeResult.copyString(ctx.allocator, ctx.vm.declaredClassName(scope));
    }
    if (args[0] == .object) return NativeResult.copyString(ctx.allocator, args[0].object.class_name);
    if (args[0] == .generator) return NativeResult.literal("Generator");
    if (args[0] == .fiber) return NativeResult.literal("Fiber");
    return throwObjectArg(ctx, "get_class", args[0]);
}

// zend_get_called_scope: the calling function's own class scope only
fn get_called_class(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const frame = ctx.vm.currentFrame();
    if (frame.called_class) |cc| return NativeResult.copyString(ctx.allocator, cc);
    if (ctx.vm.currentThis()) |this| if (this == .object) return NativeResult.copyString(ctx.allocator, this.object.class_name);
    try ctx.vm.setPendingException("Error", "get_called_class() must be called from within a class");
    return error.RuntimeError;
}

// get_declared_class_impl: the class table in the order names were added;
// an alias is listed under its own name, lowercased as php keys it
fn declaredNames(ctx: *NativeContext, map: anytype, comptime kind: enum { class, interface, trait }) RuntimeError!NativeResult {
    const vm = ctx.vm;
    const arr = try ctx.createArray();
    const listed = try map.listInOrder(ctx.allocator);
    defer ctx.allocator.free(listed);
    for (listed) |entry| {
        const declared = entry.alias_of orelse entry.name;
        // vm.classes holds interfaces (and traits) too
        if (kind == .class and (vm.interfaces.map.contains(declared) or vm.traits.map.contains(declared))) continue;
        if (entry.alias_of == null) {
            try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(entry.name) });
        } else {
            const lower = try std.ascii.allocLowerString(ctx.allocator, entry.name);
            defer ctx.allocator.free(lower);
            const s = try Value.String.create(ctx.allocator, lower);
            defer s.release();
            try arr.append(ctx.allocator, .{ .string = s });
        }
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_get_declared_classes(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return declaredNames(ctx, &ctx.vm.classes, .class);
}

fn native_get_declared_interfaces(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return declaredNames(ctx, &ctx.vm.interfaces, .interface);
}

fn native_get_declared_traits(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return declaredNames(ctx, &ctx.vm.traits, .trait);
}

fn class_exists(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const raw = args[0].string.bytes();
    const name = if (raw.len > 0 and raw[0] == '\\') raw[1..] else raw;
    if (std.ascii.eqlIgnoreCase(name, "stdClass") or std.ascii.eqlIgnoreCase(name, "Attribute")) return NativeResult.scalar(.{ .bool = true });
    if (std.ascii.eqlIgnoreCase(name, "Closure") or std.ascii.eqlIgnoreCase(name, "Generator") or std.ascii.eqlIgnoreCase(name, "Fiber")) return NativeResult.scalar(.{ .bool = true });
    if (ctx.vm.interfaces.contains(name)) return NativeResult.scalar(.{ .bool = false });
    if (ctx.vm.traits.contains(name)) return NativeResult.scalar(.{ .bool = false });
    if (ctx.vm.classes.contains(name)) return NativeResult.scalar(.{ .bool = true });
    const autoload = args.len < 2 or !(args[1] == .bool and !args[1].bool);
    if (autoload and ctx.vm.autoload_callbacks.items.len > 0) {
        try ctx.vm.tryAutoload(name);
        return NativeResult.scalar(.{ .bool = ctx.vm.classes.contains(name) and !ctx.vm.interfaces.contains(name) });
    }
    return NativeResult.scalar(.{ .bool = false });
}

fn method_exists(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    var current: ?[]const u8 = if (args[0] == .object)
        args[0].object.class_name
    else if (args[0] == .generator)
        "Generator"
    else if (args[0] == .fiber)
        "Fiber"
    else if (args[0] == .string)
        args[0].string.bytes()
    else {
        const msg = try std.fmt.allocPrint(ctx.allocator, "method_exists(): Argument #1 ($object_or_class) must be of type object|string, {s} given", .{phpTypeName(args[0])});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    };
    const method_name = args[1].string.bytes();
    // Generator and Fiber are not registered as ClassDef. Hardcode their
    // method tables so method_exists works on tagged values and "Generator"/"Fiber" strings.
    if (std.mem.eql(u8, current.?, "Generator")) {
        const gen_methods = [_][]const u8{ "current", "key", "next", "rewind", "send", "throw", "getReturn", "valid" };
        for (gen_methods) |m| if (std.ascii.eqlIgnoreCase(m, method_name)) return NativeResult.scalar(.{ .bool = true });
        return NativeResult.scalar(.{ .bool = false });
    }
    if (std.mem.eql(u8, current.?, "Fiber")) {
        const fiber_methods = [_][]const u8{ "start", "resume", "throw", "getReturn", "isStarted", "isSuspended", "isRunning", "isTerminated", "suspend", "getCurrent" };
        for (fiber_methods) |m| if (std.ascii.eqlIgnoreCase(m, method_name)) return NativeResult.scalar(.{ .bool = true });
        return NativeResult.scalar(.{ .bool = false });
    }
    // a class named by string is looked up first, autoloading it, as
    // zend_lookup_class does; its ancestors are loaded with it
    if (args[0] == .string and !ctx.vm.classes.contains(current.?)) try ctx.vm.tryAutoload(current.?);
    // the object's get_method handler: a PDO handle's driver methods
    if (args[0] == .object and @import("pdo/pdo.zig").driverMethodExists(args[0].object, method_name)) return NativeResult.scalar(.{ .bool = true });
    var buf: [256]u8 = undefined;
    var depth: usize = 0;
    while (current) |cn| {
        var canonical_method = method_name;
        var private_at_this_class = false;
        if (ctx.vm.classes.get(cn)) |cls| {
            // the methods map ignores case and keeps the declared spelling
            if (cls.methods.getEntry(method_name)) |entry| {
                if (entry.value_ptr.hidden) return NativeResult.scalar(.{ .bool = false });
                canonical_method = entry.key_ptr.*;
                if (entry.value_ptr.visibility == .private) private_at_this_class = true;
            }
        }
        // an inherited private method is in the class's function table too,
        // but a class named by string doesn't count it (php's method_exists)
        if (depth > 0 and private_at_this_class and args[0] != .object) {
            // skip this class's match; continue up
        } else {
            const full = class_names.memberKey(&buf, cn, canonical_method);
            if (ctx.vm.native_fns.contains(full)) return NativeResult.scalar(.{ .bool = true });
            if (ctx.vm.functions.contains(full)) return NativeResult.scalar(.{ .bool = true });
            if (!std.mem.eql(u8, canonical_method, method_name)) return NativeResult.scalar(.{ .bool = true });
        }
        current = if (ctx.vm.classes.get(cn)) |cls| cls.parent else break;
        depth += 1;
    }
    // the object's get_method handler: the spl iterators find a method they
    // lack on the iterator they wrap (a __call trampoline doesn't count)
    if (args[0] == .object) if (ctx.vm.methodGate(args[0].object.class_name)) |gate| if (try gate(ctx.vm, args[0].object)) |msg| {
        defer ctx.vm.allocator.free(msg);
        try ctx.vm.setPendingException("Error", msg);
        return error.RuntimeError;
    };
    if (args[0] == .object) if (spl_iterator_classes.forwardFor(ctx.vm, args[0].object, method_name)) |target| {
        if (ctx.vm.hasMethod(target.class_name, method_name)) return NativeResult.scalar(.{ .bool = true });
    };
    return NativeResult.scalar(.{ .bool = false });
}

fn property_exists(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len >= 1 and args[0] != .object and args[0] != .string) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "property_exists(): Argument #1 ($object_or_class) must be of type object|string, {s} given", .{phpTypeName(args[0])});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    }
    if (args.len < 2 or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    const prop_name = args[1].string.bytes();
    if (args[0] == .object) {
        const obj = args[0].object;
        // the class's property table first: its own declarations, and an
        // ancestor's unless private to it
        var is_own = true;
        var hidden = false;
        // has_property looks the name up from the calling scope, which
        // sees its own private property on a subclass's object
        const scope = ctx.vm.currentDefiningClass();
        var current: ?[]const u8 = obj.class_name;
        while (current) |name| {
            const cls = ctx.vm.classes.get(name) orelse break;
            for (cls.properties.items) |p| {
                if (!std.mem.eql(u8, p.name, prop_name)) continue;
                if (is_own or p.visibility != .private) return NativeResult.scalar(.{ .bool = true });
                if (scope) |sc| if (std.ascii.eqlIgnoreCase(sc, name)) return NativeResult.scalar(.{ .bool = true });
                hidden = true;
            }
            if (cls.static_props.contains(prop_name)) {
                const vis = cls.static_prop_visibility.get(prop_name) orelse @as(ClassDef.Visibility, .public);
                if (is_own or vis != .private) return NativeResult.scalar(.{ .bool = true });
            }
            current = cls.parent;
            is_own = false;
        }
        // then the object's own (dynamic) properties; an ancestor's private
        // one is no property of this class
        if (!hidden) {
            if (obj.getSlotIndex(prop_name) != null) return NativeResult.scalar(.{ .bool = true });
            if (obj.properties.contains(prop_name)) return NativeResult.scalar(.{ .bool = true });
        }
        // a class's own property handlers (has_property with check_empty 2)
        if (ctx.vm.nativeProp(obj, prop_name) != null) return NativeResult.scalar(.{ .bool = true });
        // spl_array_has_property: under ARRAY_AS_PROPS, an element
        if (try @import("spl.zig").propertyAsElementExists(ctx, obj, args[1])) |found| return NativeResult.scalar(.{ .bool = found });
        return NativeResult.scalar(.{ .bool = false });
    }
    if (args[0] == .string) {
        const raw = args[0].string.bytes();
        const class_name = if (raw.len > 0 and raw[0] == '\\') raw[1..] else raw;
        // zend_lookup_class: the class may be autoloaded
        try ctx.vm.tryAutoload(raw);
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        var is_own = true;
        var current: ?[]const u8 = class_name;
        while (current) |name| {
            const cls = ctx.vm.classes.get(name) orelse break;
            for (cls.properties.items) |p| {
                if (std.mem.eql(u8, p.name, prop_name)) {
                    if (!is_own and p.visibility == .private) break;
                    return NativeResult.scalar(.{ .bool = true });
                }
            }
            if (cls.static_props.get(prop_name)) |_| {
                const vis = cls.static_prop_visibility.get(prop_name) orelse @as(ClassDef.Visibility, .public);
                if (is_own or vis != .private) return NativeResult.scalar(.{ .bool = true });
            }
            current = cls.parent;
            is_own = false;
        }
        return NativeResult.scalar(.{ .bool = false });
    }
    return NativeResult.scalar(.{ .bool = false });
}

// php's is_callable: zend_is_callable_ex against the calling scope (its
// deprecations included), or only the shape of the value with
// $syntax_only; $callable_name is always set, as zend_get_callable_name_ex
// names the value
fn native_is_callable(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const val = args[0];
    const syntax_only = args.len > 1 and args[1].isTruthy();
    if (args.len >= 3) {
        var name: std.ArrayListUnmanaged(u8) = .empty;
        defer name.deinit(ctx.allocator);
        try callableName(ctx, val, &name);
        const owned = try Value.String.create(ctx.allocator, name.items);
        defer owned.release();
        ctx.setCallerVar(2, args.len, .{ .string = owned });
    }
    if (syntax_only) {
        const ok = switch (val) {
            .string => true,
            .object => |o| std.mem.eql(u8, o.class_name, "Closure") or ctx.vm.hasMethod(o.class_name, "__invoke"),
            .array => |arr| blk: {
                if (arr.entries.items.len != 2) break :blk false;
                const target = arr.get(.{ .int = 0 });
                const method = arr.get(.{ .int = 1 });
                break :blk (target == .string or target == .object) and method == .string;
            },
            else => false,
        };
        return NativeResult.scalar(.{ .bool = ok });
    }
    if (val != .string and val != .array and val != .object) return NativeResult.scalar(.{ .bool = false });
    const resolution = try callables.resolveCallback(ctx.vm, val, .{});
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = resolution == .callee });
}

// zend_get_callable_name_ex
fn callableName(ctx: *NativeContext, val: Value, out: *std.ArrayListUnmanaged(u8)) RuntimeError!void {
    const a = ctx.allocator;
    switch (val) {
        .string => |s| try out.appendSlice(a, s.bytes()),
        .array => |arr| {
            const target = arr.get(.{ .int = 0 });
            const method = arr.get(.{ .int = 1 });
            if (arr.entries.items.len != 2 or !arr.contains(.{ .int = 0 }) or method != .string) return out.appendSlice(a, "Array");
            switch (target) {
                .string => |s| try out.print(a, "{s}::{s}", .{ s.bytes(), method.string.bytes() }),
                .object => |o| try out.print(a, "{s}::{s}", .{ o.class_name, method.string.bytes() }),
                else => try out.appendSlice(a, "Array"),
            }
        },
        .object => |o| {
            if (std.mem.eql(u8, o.class_name, "Closure")) {
                var name_buf: [512]u8 = undefined;
                return out.appendSlice(a, closureCallableName(ctx, o, &name_buf));
            }
            try out.print(a, "{s}::__invoke", .{o.class_name});
        },
        .generator, .fiber => try out.print(a, "{s}::__invoke", .{if (val == .generator) "Generator" else "Fiber"}),
        .resource => |r| try out.print(a, "Resource id #{d}", .{r.id}),
        .float => {
            if (std.math.isNan(val.float)) try ctx.vm.emitWarning("unexpected NAN value was coerced to string");
            try out.appendSlice(a, (try ctx.vm.transientFormatted(val)).bytes());
        },
        else => try val.format(out, a),
    }
}

fn closureCallableName(ctx: *NativeContext, closure: *value_mod.PhpObject, buf: []u8) []const u8 {
    if (closure.closureName()) |instance| {
        const func = ctx.vm.functions.get(instance) orelse return "{closure}";
        return if (func.display_name.len > 0) func.display_name else "{closure}";
    }
    const callable = closure.fakeCallable();
    return switch (callable) {
        .string => |s| s.bytes(),
        .object => |o| std.fmt.bufPrint(buf, "{s}::__invoke", .{o.class_name}) catch "{closure}",
        .array => |arr| blk: {
            if (arr.entries.items.len != 2) break :blk "{closure}";
            const target = arr.entries.items[0].value;
            const method = arr.entries.items[1].value;
            if (method != .string) break :blk "{closure}";
            const class = switch (target) {
                .object => |o| o.class_name,
                .string => |cs| cs.bytes(),
                else => break :blk "{closure}",
            };
            break :blk std.fmt.bufPrint(buf, "{s}::{s}", .{ class, method.string.bytes() }) catch "{closure}";
        },
        else => "{closure}",
    };
}

// the ignore_user_abort directive before the call, which a bool given sets
fn native_ignore_user_abort(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const current = ctx.vm.ini_settings.get("ignore_user_abort") orelse "0";
    const previous = std.fmt.parseInt(i64, std.mem.trim(u8, current, " "), 10) catch @as(i64, if (std.ascii.eqlIgnoreCase(current, "on") or std.ascii.eqlIgnoreCase(current, "true") or std.ascii.eqlIgnoreCase(current, "yes")) 1 else 0);
    if (args.len >= 1 and args[0] != .null) _ = try ctx.vm.setIni("ignore_user_abort", if (args[0].isTruthy()) "1" else "0");
    return NativeResult.scalar(.{ .int = previous });
}

// settype converts its by-reference argument in place: a property or a
// typed reference keeps its own type rules (zend_try_assign_typed_ref)
fn native_settype(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.scalar(.null);
    const converted = try settypeValue(ctx, args);
    defer if (converted.value == .string) converted.value.string.release();
    ctx.setCallerVar(0, args.len, converted.value);
    return NativeResult.scalar(.{ .bool = true });
}

fn settypeValue(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[1] != .string) return NativeResult.share(args[0]);
    const type_name = args[1].string.bytes();
    const val = args[0];
    const is = struct {
        fn f(name: []const u8, comptime want: []const u8) bool {
            return std.ascii.eqlIgnoreCase(name, want);
        }
    }.f;
    if (is(type_name, "int") or is(type_name, "integer")) {
        // convert_to_long: an object without a numeric form warns and is 1
        if (val == .object and @import("../runtime/value.zig").nativeCast(val.object, .int) == null) {
            try warnObjectToNumber(ctx, val, "int");
            return NativeResult.scalar(.{ .int = 1 });
        }
        // zend_dval_to_lval warns for nan, infinities and floats past the int range
        if (val == .float and !(val.float >= -9.2233720368547758e18 and val.float < 9.2233720368547758e18)) {
            var tmp: [64]u8 = undefined;
            const m = try std.fmt.allocPrint(ctx.allocator, "The float {s} is not representable as an int, cast occurred", .{@import("output.zig").formatFloat(&tmp, val.float)});
            defer ctx.allocator.free(m);
            try ctx.vm.emitWarning(m);
        }
        return NativeResult.scalar(.{ .int = Value.toInt(val) });
    }
    if (is(type_name, "float") or is(type_name, "double")) {
        if (val == .object and @import("../runtime/value.zig").nativeCast(val.object, .float) == null) {
            try warnObjectToNumber(ctx, val, "float");
            return NativeResult.scalar(.{ .float = 1 });
        }
        // convert_to_double: an array is 1.0 when it has elements
        if (val == .array) return NativeResult.scalar(.{ .float = if (val.array.entries.items.len > 0) 1 else 0 });
        return NativeResult.scalar(.{ .float = Value.toFloat(val) });
    }
    if (is(type_name, "string")) {
        if (val == .string) return NativeResult.share(val);
        if (val == .array) try ctx.vm.emitWarning("Array to string conversion");
        // __toString, or php's "could not be converted to string" Error
        if (val == .object) {
            // convert_to_string leaves an empty string after the Error
            const text = ctx.vm.objectString(val.object) catch |err| {
                if (ctx.vm.pending_exception != null) ctx.setCallerVar(0, args.len, .{ .string = Value.String.borrowed("") });
                return err;
            };
            return if (text.owner != null) NativeResult.takeString(text) else NativeResult.shareString(text);
        }
        if (val == .float and std.math.isNan(val.float)) try ctx.vm.emitWarning("unexpected NAN value was coerced to string");
        var buf = std.ArrayListUnmanaged(u8).empty;
        defer buf.deinit(ctx.allocator);
        try val.format(&buf, ctx.allocator);
        const s = try buf.toOwnedSlice(ctx.allocator);
        return NativeResult.takeString(try Value.String.adopt(ctx.allocator, s));
    }
    if (is(type_name, "bool") or is(type_name, "boolean")) {
        try ctx.vm.warnNanToBool(val);
        return NativeResult.scalar(.{ .bool = val.isTruthy() });
    }
    if (is(type_name, "null")) {
        if (val == .float and std.math.isNan(val.float)) try ctx.vm.emitWarning("unexpected NAN value was coerced to null");
        return NativeResult.scalar(.null);
    }
    if (is(type_name, "array") or is(type_name, "object")) {
        const to_array = is(type_name, "array");
        if ((to_array and val == .array) or (!to_array and val == .object)) return NativeResult.share(val);
        // convert_to_array/object warn about a NAN first, then wrap the
        // variable as the warning's handler left it, whatever it holds
        if (val == .float and std.math.isNan(val.float)) {
            try ctx.vm.emitWarning(if (to_array) "unexpected NAN value was coerced to array" else "unexpected NAN value was coerced to object");
            var now = val;
            if (ctx.byRefArg(0, args.len)) |arg| if (ctx.readByRefArg(arg)) |v| {
                now = v;
            };
            if (to_array) {
                const arr = try ctx.vm.allocArray();
                try arr.append(ctx.allocator, now);
                return NativeResult.borrowed(.{ .array = arr });
            }
            const obj = try ctx.createObject("stdClass");
            try obj.set(ctx.allocator, "scalar", now);
            return NativeResult.borrowed(.{ .object = obj });
        }
        return NativeResult.borrowed(if (to_array) try ctx.vm.castToArray(val) else try ctx.vm.castToObject(val));
    }
    if (is(type_name, "resource")) {
        try ctx.vm.setPendingException("ValueError", "Cannot convert to resource type");
        return error.RuntimeError;
    }
    try ctx.vm.setPendingException("ValueError", "settype(): Argument #2 ($type) must be a valid type");
    return error.RuntimeError;
}

// php 8.5's clone() as a function (ZEND_FUNCTION(clone)): what clone(...),
// a spread, or named arguments reach. it runs in the caller's scope, as the
// ZEND_CLONE opcode does
fn native_clone(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const vm = ctx.vm;
    if (args.len < 1 or args[0] != .object) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "clone(): Argument #1 ($object) must be of type object, {s} given", .{if (args.len > 0) phpTypeName(args[0]) else "null"});
        defer ctx.allocator.free(msg);
        try vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    }
    const with: ?*value_mod.PhpArray = if (args.len > 1) switch (args[1]) {
        .array => |a| a,
        else => {
            const msg = try std.fmt.allocPrint(ctx.allocator, "clone(): Argument #2 ($withProperties) must be of type array, {s} given", .{phpTypeName(args[1])});
            defer ctx.allocator.free(msg);
            try vm.setPendingException("TypeError", msg);
            return error.RuntimeError;
        },
    } else null;
    // an exception stays pending for the native to report: it must not
    // unwind to a catch while this call is on the stack
    const floor = vm.handler_floor;
    vm.handler_floor = vm.handler_count;
    defer vm.handler_floor = floor;
    const copy = try vm.cloneValue(args[0]);
    if (with) |props| if (props.entries.items.len > 0 and copy == .object) {
        _ = vm.applyCloneWith(copy.object, props, vm.frame_count) catch |err| {
            vm.releaseValue(copy);
            return err;
        };
    };
    // the caller takes the reference
    if (copy == .object) copy.object.refcount -= 1;
    return NativeResult.borrowed(copy);
}

fn native_call_user_func(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.null);
    if (ctx.named_args) |named| return NativeResult.share(try ctx.invokeCallableNamed(args[0], args[1..], named));
    return NativeResult.share(try ctx.invokeCallable(args[0], args[1..]));
}

// php's forward_static_call(_array): forward_static_call only from code with
// a class scope, and a static method of a class the caller's static:: extends is called with
// that called class
fn forwardStaticCallee(ctx: *NativeContext, comptime name: []const u8, callable: Value) RuntimeError!callables.Callee {
    // forward_static_call_array has no scope check
    if (comptime std.mem.eql(u8, name, "forward_static_call")) if (ctx.vm.currentDefiningClass() == null) {
        try ctx.vm.setPendingException("Error", "Cannot call " ++ name ++ "() when no class scope is active");
        return error.RuntimeError;
    };
    var callee = try ctx.vm.callbackCallee(callable);
    if (callee == .static_method) if (callables.calledScope(ctx.vm)) |called| {
        const registered = callee.static_method.registered;
        const sep = std.mem.indexOf(u8, registered, "::") orelse registered.len;
        if (ctx.vm.isInstanceOf(called, registered[0..sep])) callee.static_method.called_class = called;
    };
    return callee;
}

fn native_forward_static_call(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.null);
    const callee = try forwardStaticCallee(ctx, "forward_static_call", args[0]);
    const outer = ctx.vm.native_caller;
    ctx.vm.native_caller = .{ .name = ctx.call_name, .frames = ctx.vm.frame_count };
    defer ctx.vm.native_caller = outer;
    return NativeResult.share(try callables.invoke(ctx.vm, callee, args[1..]));
}

fn native_forward_static_call_array(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[1] != .array) return NativeResult.scalar(.null);
    const callee = try forwardStaticCallee(ctx, "forward_static_call_array", args[0]);
    const outer = ctx.vm.native_caller;
    ctx.vm.native_caller = .{ .name = ctx.call_name, .frames = ctx.vm.frame_count };
    defer ctx.vm.native_caller = outer;
    return NativeResult.share(try callables.invokeArgArrayFrom(ctx.vm, callee, args[1].array, true));
}

fn native_call_user_func_array(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2) return NativeResult.scalar(.null);
    if (args[1] != .array) return NativeResult.share(try ctx.invokeCallable(args[0], &.{}));
    const arr = args[1].array;
    // string keys name parameters
    for (arr.entries.items) |e| if (e.key == .string) return NativeResult.share(try ctx.invokeCallableArgArray(args[0], arr));
    // an element that is a reference is passed as that reference, so a
    // callback taking it by reference writes through it
    const items = arr.entries.items;
    var has_ref = false;
    for (items) |e| if (e.ref != null and e.key == .int) {
        has_ref = true;
    };
    if (has_ref and items.len <= 16) {
        var values: [16]Value = undefined;
        var is_ref: [16]bool = undefined;
        for (items, 0..) |e, i| {
            values[i] = if (e.ref) |cell| cell.* else e.value;
            is_ref[i] = e.ref != null;
        }
        const cells = try ctx.allocator.alloc(?*Value, items.len);
        defer ctx.allocator.free(cells);
        for (items, 0..) |e, i| cells[i] = e.ref;
        // a __call or __callStatic trampoline receives the references
        // themselves in its argument array
        const callee = try ctx.vm.callbackCallee(args[0]);
        if (callee == .magic) {
            const outer = ctx.vm.native_caller;
            ctx.vm.native_caller = .{ .name = ctx.call_name, .frames = ctx.vm.frame_count };
            defer ctx.vm.native_caller = outer;
            return NativeResult.share(try @import("../runtime/callables.zig").invokeMagicWithRefs(ctx.vm, callee.magic, values[0..items.len], cells));
        }
        const result = try ctx.invokeCallableRefMask(args[0], values[0..items.len], is_ref[0..items.len]);
        for (cells, 0..) |maybe, i| if (maybe) |cell| try ctx.vm.writeReference(cell, values[i]);
        return NativeResult.share(result);
    }
    var buf: [16]Value = undefined;
    const call_args = try ctx.argsFromArray(arr, &buf);
    defer ctx.freeArgs(call_args, &buf);
    // the call holds its own copies of the arguments (zend_fcall_info_args),
    // so a native changing one in place doesn't change the array's
    for (call_args) |v| VM.retainValue(v);
    defer for (call_args) |v| ctx.vm.releaseValue(v);
    return NativeResult.share(try ctx.invokeCallable(args[0], call_args));
}

fn native_function_exists(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    // methods are no functions, though zphp registers them by "C::m"
    if (std.mem.indexOf(u8, args[0].string.bytes(), "::") != null) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = ctx.vm.functionExists(args[0].string.bytes()) });
}

fn native_get_object_vars(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .object) return NativeResult.scalar(Value{ .bool = false });
    return NativeResult.borrowed(.{ .array = try getObjectVars(ctx, args[0].object) });
}

// the properties of an object the running code's class can see
pub fn getObjectVars(ctx: *NativeContext, object: *PhpObject) RuntimeError!*PhpArray {
    try ctx.vm.triggerLazyInit(object);
    const obj = object.storage();
    // a class whose handlers answer every property: its get_properties table
    if (ctx.vm.nativeObjectOwner(obj) != null) {
        if (try object_properties.table(ctx.vm, obj, .array_cast)) |t| return t;
    }
    var arr = try ctx.createArray();
    // php walks the property table as foreach does, keeping what the
    // caller's scope (bound closures included) may see; natives run inline,
    // so the caller is the current frame
    const it = try object_iter.create(ctx.vm, obj, ctx.vm.currentDefiningClass(), false);
    defer it.destroy(ctx.vm);
    var from: usize = 0;
    while (try object_iter.fetch(ctx.vm, it, obj, from)) |step| {
        from = step.index + 1;
        const name = step.raw orelse step.key.string;
        // a property another name still references stays a reference in
        // the copy (zend_std_get_properties' ZVAL_COPY of an IS_REFERENCE
        // with a refcount above one)
        if (sharedPropertyCell(ctx.vm, obj, step.key.string.bytes())) |cell| {
            const key_string = if (name.owner == null) name else try Value.String.create(ctx.allocator, name.bytes());
            defer if (name.owner != null) key_string.release();
            ctx.vm.array_ref_active = true;
            try ctx.vm.arrayAddEntry(arr, .{ .string = key_string }, .{ .key = .{ .string = key_string }, .value = step.value }, cell);
            continue;
        }
        if (name.owner == null) {
            try arr.set(ctx.allocator, .{ .string = name }, step.value);
        } else {
            try arr.setCopiedKey(ctx.allocator, name.bytes(), step.value);
        }
    }
    return arr;
}

fn sharedPropertyCell(vm: *VM, obj: *PhpObject, name: []const u8) ?*Value {
    const index = vm.ref_index orelse return null;
    const cells = index.prop_rev.get(.{ .object = obj, .class_name = "", .prop_name = name }) orelse return null;
    for (cells.items) |cell| {
        var holders = @import("../runtime/value.zig").cellOf(cell).binders;
        if (vm.last_return_ref == cell) holders -= 1;
        if (holders > 1) return cell;
    }
    return null;
}

// the object's own property table with (array)'s mangled keys, whatever the
// scope, and without what a class's get_properties_for adds (SplFixedArray's
// elements, ArrayObject's storage)
fn native_get_mangled_object_vars(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len != 1) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "get_mangled_object_vars() expects exactly 1 argument, {d} given", .{args.len});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("ArgumentCountError", msg);
        return error.RuntimeError;
    }
    if (args[0] != .object) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "get_mangled_object_vars(): Argument #1 ($object) must be of type object, {s} given", .{phpTypeName(args[0])});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    }
    const obj = args[0].object.storage();
    var listing: object_properties.Listing = .{};
    defer listing.deinit(ctx.allocator);
    try object_properties.appendOwn(ctx.vm, obj, .array_cast, &listing, ctx.allocator);
    const arr = try ctx.createArray();
    for (listing.items.items) |p| try object_properties.setMangled(ctx.vm, arr, p.key.name, p.visibility, p.declaring, p.value);
    return NativeResult.borrowed(.{ .array = arr });
}

fn isInClassHierarchy(vm: *@import("../runtime/vm.zig").VM, candidate: []const u8, target: []const u8) bool {
    if (std.mem.eql(u8, candidate, target)) return true;
    // walk target's ancestors (candidate is an ancestor of target)
    var current = vm.classes.get(target) orelse return false;
    while (current.parent) |p| {
        if (std.mem.eql(u8, p, candidate)) return true;
        current = vm.classes.get(p) orelse break;
    }
    // walk candidate's ancestors (candidate is a descendant of target)
    var c = vm.classes.get(candidate) orelse return false;
    while (c.parent) |p| {
        if (std.mem.eql(u8, p, target)) return true;
        c = vm.classes.get(p) orelse break;
    }
    return false;
}

fn native_get_class_methods(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(Value{ .bool = false });
    // Z_PARAM_OBJ_OR_CLASS_NAME: an object or the name of a class that
    // exists, autoloaded if need be
    const class_name: ?[]const u8 = if (args[0] == .object)
        args[0].object.class_name
    else if (args[0] == .generator)
        "Generator"
    else if (args[0] == .fiber)
        "Fiber"
    else if (args[0] == .string) known: {
        const raw = args[0].string.bytes();
        try ctx.vm.tryAutoload(raw);
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        const name = if (raw.len > 0 and raw[0] == '\\') raw[1..] else raw;
        if (ctx.vm.classes.contains(name) or ctx.vm.interfaces.contains(name) or ctx.vm.traits.contains(name)) break :known name;
        break :known null;
    } else null;
    if (class_name == null) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "get_class_methods(): Argument #1 ($object_or_class) must be an object or a valid class name, {s} given", .{classArgGiven(args[0])});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    }
    return getClassMethodsOf(ctx, class_name.?);
}

fn getClassMethodsOf(ctx: *NativeContext, class_name: []const u8) RuntimeError!NativeResult {

    if (std.mem.eql(u8, class_name, "Generator")) {
        var arr = try ctx.createArray();
        const methods = [_][]const u8{ "rewind", "valid", "current", "key", "next", "send", "throw", "getReturn", "__debugInfo" };
        for (methods) |m| try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(m) });
        return NativeResult.borrowed(.{ .array = arr });
    }
    if (std.mem.eql(u8, class_name, "Fiber")) {
        var arr = try ctx.createArray();
        const methods = [_][]const u8{ "__construct", "start", "resume", "throw", "isStarted", "isSuspended", "isRunning", "isTerminated", "getReturn", "getCurrent", "suspend" };
        for (methods) |m| try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(m) });
        return NativeResult.borrowed(.{ .array = arr });
    }

    // an interface's methods are its own, then those of the interfaces it
    // extends, all public
    if (ctx.vm.interfaces.get(class_name)) |_| {
        const arr = try ctx.createArray();
        var seen = std.StringHashMapUnmanaged(void){};
        defer seen.deinit(ctx.allocator);
        var pending = std.ArrayListUnmanaged([]const u8).empty;
        defer pending.deinit(ctx.allocator);
        try pending.append(ctx.allocator, class_name);
        var at: usize = 0;
        while (at < pending.items.len) : (at += 1) {
            const iface = ctx.vm.interfaces.get(pending.items[at]) orelse continue;
            for (iface.methods.items) |m| {
                // a property hook is no method of the interface
                if (std.mem.indexOf(u8, m, "$hook_") != null) continue;
                var lower_buf: [256]u8 = undefined;
                const key = if (m.len <= lower_buf.len) std.ascii.lowerString(&lower_buf, m) else m;
                if (seen.contains(key)) continue;
                try seen.put(ctx.allocator, try ctx.vm.internName(key), {});
                try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(m) });
            }
            for (iface.parents.items) |p| try pending.append(ctx.allocator, p);
            // an internal interface may name its one parent only here
            if (iface.parent) |p| if (iface.parents.items.len == 0) try pending.append(ctx.allocator, p);
        }
        return NativeResult.borrowed(.{ .array = arr });
    }

    // visibility: caller in same class sees all; subclass sees public+protected;
    // outside sees only public
    const caller = ctx.vm.currentDefiningClass();
    const arr = try ctx.createArray();
    var seen = std.StringHashMapUnmanaged(void){};
    defer seen.deinit(ctx.allocator);
    var current: ?[]const u8 = class_name;
    var depth: usize = 0;
    while (current) |cn| {
        if (ctx.vm.classes.get(cn)) |cls| {
            const emit = struct {
                fn run(c: *NativeContext, a: *@import("../runtime/value.zig").PhpArray, s: *std.StringHashMapUnmanaged(void), name: []const u8, info: anytype, d: usize, cnn: []const u8, clsn: []const u8, callr: ?[]const u8) !void {
                    if (std.mem.indexOf(u8, name, "$hook_") != null or info.hidden) return;
                    // an inherited private method stays in the function table,
                    // listed only for its own class's scope
                    _ = d;
                    const visible = switch (info.visibility) {
                        .public => true,
                        .protected => callr != null and isInClassChain(c.vm, callr.?, clsn),
                        .private => callr != null and std.mem.eql(u8, callr.?, cnn),
                    };
                    if (!visible) return;
                    if (s.contains(name)) return;
                    try s.put(c.allocator, name, {});
                    try a.append(c.allocator, .{ .string = Value.String.borrowed(name) });
                }
            }.run;
            // declaration order when available, hash order as fallback
            if (cls.method_order.items.len > 0) {
                for (cls.method_order.items) |mname| {
                    const info = cls.methods.get(mname) orelse continue;
                    try emit(ctx, arr, &seen, mname, info, depth, cn, class_name, caller);
                }
            } else {
                var iter = cls.methods.iterator();
                while (iter.next()) |entry| {
                    try emit(ctx, arr, &seen, entry.key_ptr.*, entry.value_ptr.*, depth, cn, class_name, caller);
                }
            }
            current = cls.parent;
        } else break;
        depth += 1;
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn isInClassChain(vm: *@import("../runtime/vm.zig").VM, a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, b)) return true;
    var current: ?[]const u8 = a;
    while (current) |cn| {
        if (std.mem.eql(u8, cn, b)) return true;
        current = if (vm.classes.get(cn)) |cls| cls.parent else null;
    }
    current = b;
    while (current) |cn| {
        if (std.mem.eql(u8, cn, a)) return true;
        current = if (vm.classes.get(cn)) |cls| cls.parent else null;
    }
    return false;
}

// php's get_class_vars: the class's property table as add_class_vars walks
// it, instance properties then static ones, the class's own declarations
// before the ones it inherits, each visible from the calling scope (a
// private one only to its declaring class)
fn native_get_class_vars(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(Value{ .bool = false });
    const raw = args[0].string.bytes();
    const class_name = if (raw.len > 0 and raw[0] == '\\') raw[1..] else raw;
    // Z_PARAM_CLASS: the name is looked up (autoloading) or refused
    if (!ctx.vm.classes.contains(class_name) and !ctx.vm.interfaces.contains(class_name) and !ctx.vm.traits.contains(class_name)) try ctx.vm.tryAutoload(class_name);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (!ctx.vm.classes.contains(class_name)) {
        if (ctx.vm.interfaces.contains(class_name) or ctx.vm.traits.contains(class_name)) return NativeResult.borrowed(.{ .array = try ctx.createArray() });
        const msg = try std.fmt.allocPrint(ctx.allocator, "get_class_vars(): Argument #1 ($class) must be a valid class name, \"{s}\" given", .{upToNul(raw)});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("TypeError", msg);
        return error.RuntimeError;
    }
    try ctx.vm.resolveClassDefaults(class_name);
    const caller = ctx.vm.currentDefiningClass();
    var arr = try ctx.createArray();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(ctx.allocator);
    // instance properties
    var current: ?[]const u8 = class_name;
    while (current) |name| {
        const cls = ctx.vm.classes.get(name) orelse break;
        for (cls.properties.items) |prop| {
            if ((try seen.getOrPut(ctx.allocator, prop.name)).found_existing) continue;
            if (!classVarVisible(ctx, caller, name, prop.visibility)) continue;
            // a virtual property has no default to list
            if (prop.is_virtual and ctx.vm.propertyIsVirtual(class_name, prop.name)) continue;
            try arr.set(ctx.allocator, .{ .string = Value.String.borrowed(prop.name) }, if (prop.default == .undef) .null else prop.default);
        }
        current = cls.parent;
    }
    // static properties, each from the class that declares it
    seen.clearRetainingCapacity();
    current = class_name;
    while (current) |name| {
        const cls = ctx.vm.classes.get(name) orelse break;
        var sit = cls.static_props.iterator();
        while (sit.next()) |e| {
            // class constants are also stored in static_props; skip them
            if (cls.constants.contains(e.key_ptr.*)) continue;
            const declaring = ctx.vm.staticPropDeclaringClass(name, e.key_ptr.*) orelse name;
            if (!std.mem.eql(u8, declaring, name)) continue;
            if ((try seen.getOrPut(ctx.allocator, e.key_ptr.*)).found_existing) continue;
            if (!classVarVisible(ctx, caller, name, cls.static_prop_visibility.get(e.key_ptr.*) orelse .public)) continue;
            // an uninitialized typed static property lists as null
            try arr.set(ctx.allocator, .{ .string = Value.String.borrowed(e.key_ptr.*) }, if (e.value_ptr.* == .undef) .null else e.value_ptr.*);
        }
        current = cls.parent;
    }
    return NativeResult.borrowed(.{ .array = arr });
}

// zend_check_protected for a protected property, the declaring class itself
// for a private one
fn classVarVisible(ctx: *NativeContext, caller: ?[]const u8, declaring: []const u8, visibility: @import("../runtime/vm.zig").ClassDef.Visibility) bool {
    return switch (visibility) {
        .public => true,
        .protected => caller != null and isInClassChain(ctx.vm, caller.?, declaring),
        .private => caller != null and std.ascii.eqlIgnoreCase(caller.?, declaring),
    };
}

fn upToNul(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, 0) orelse s.len];
}

threadlocal var class_arg_buf: [512]u8 = undefined;

// what zend_wrong_parameter_type_error says was given to a class name
// parameter: a string is quoted (as a C string), anything else its type
fn classArgGiven(v: Value) []const u8 {
    if (v != .string) return phpTypeName(v);
    return std.fmt.bufPrint(&class_arg_buf, "\"{s}\"", .{upToNul(v.string.bytes())}) catch "string";
}

// Z_PARAM_OBJ_OR_CLASS_NAME's TypeError
fn parentClassArgError(ctx: *NativeContext, arg: Value) RuntimeError!NativeResult {
    const msg = try std.fmt.allocPrint(ctx.allocator, "get_parent_class(): Argument #1 ($object_or_class) must be an object or a valid class name, {s} given", .{classArgGiven(arg)});
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("TypeError", msg);
    return error.RuntimeError;
}

fn native_get_parent_class(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) {
        try ctx.vm.raiseError(8192, "Calling get_parent_class() without arguments is deprecated");
        // no-arg form: use the calling class
        const caller = ctx.vm.currentDefiningClass() orelse return NativeResult.scalar(Value{ .bool = false });
        const cls = ctx.vm.classes.get(caller) orelse return NativeResult.scalar(Value{ .bool = false });
        if (cls.parent) |p| return NativeResult.copyString(ctx.allocator, p);
        return NativeResult.scalar(Value{ .bool = false });
    }
    const raw = if (args[0] == .object)
        args[0].object.class_name
    else if (args[0] == .string)
        args[0].string.bytes()
    else
        return parentClassArgError(ctx, args[0]);
    const class_name = if (raw.len > 0 and raw[0] == '\\') raw[1..] else raw;
    if (args[0] == .string and !ctx.vm.classes.contains(class_name) and !ctx.vm.interfaces.contains(class_name) and !ctx.vm.traits.contains(class_name)) try ctx.vm.tryAutoload(class_name);
    if (ctx.vm.traits.contains(class_name) or ctx.vm.interfaces.contains(class_name)) return NativeResult.scalar(.{ .bool = false });
    const cls = ctx.vm.classes.get(class_name) orelse return parentClassArgError(ctx, args[0]);
    if (cls.parent) |p| return NativeResult.copyString(ctx.allocator, p);
    return NativeResult.scalar(Value{ .bool = false });
}

fn native_is_a(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return isAImpl(ctx, args, false);
}

fn native_is_subclass_of(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return isAImpl(ctx, args, true);
}

// php's is_a_impl: a class name is accepted (and autoloaded) only with
// $allow_string, which is_subclass_of defaults to; the class to test against
// is never autoloaded
fn isAImpl(ctx: *NativeContext, args: []const Value, only_subclass: bool) RuntimeError!NativeResult {
    if (args.len < 2 or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    const raw_target = args[1].string.bytes();
    const target = if (raw_target.len > 0 and raw_target[0] == '\\') raw_target[1..] else raw_target;
    if (args[0] == .generator) {
        if (only_subclass) return NativeResult.scalar(.{ .bool = std.mem.eql(u8, target, "Iterator") or std.mem.eql(u8, target, "Traversable") });
        return NativeResult.scalar(.{ .bool = std.mem.eql(u8, target, "Generator") or std.mem.eql(u8, target, "Iterator") or std.mem.eql(u8, target, "Traversable") });
    }
    if (args[0] == .fiber) return NativeResult.scalar(.{ .bool = !only_subclass and std.mem.eql(u8, target, "Fiber") });
    const allow_string = if (args.len >= 3) args[2].isTruthy() else only_subclass;
    const instance: []const u8 = switch (args[0]) {
        .object => |o| o.class_name,
        .string => |str| blk: {
            if (!allow_string) {
                try ctx.vm.raiseError(8192, if (only_subclass) "Calling is_subclass_of() with a string when $allow_string is false" else "Calling is_a() with a string when $allow_string is false");
                if (ctx.vm.pending_exception != null) return error.RuntimeError;
                return NativeResult.scalar(.{ .bool = false });
            }
            const raw = str.bytes();
            try ctx.vm.tryAutoload(raw);
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            const name = if (raw.len > 0 and raw[0] == '\\') raw[1..] else raw;
            if (!(ctx.vm.classes.contains(name) or ctx.vm.interfaces.contains(name) or ctx.vm.traits.contains(name))) return NativeResult.scalar(.{ .bool = false });
            break :blk ctx.vm.declaredClassName(name);
        },
        else => return NativeResult.scalar(.{ .bool = false }),
    };
    if (!only_subclass and std.mem.eql(u8, instance, raw_target)) return NativeResult.scalar(.{ .bool = true });
    if (!(ctx.vm.classes.contains(target) or ctx.vm.interfaces.contains(target) or ctx.vm.traits.contains(target))) return NativeResult.scalar(.{ .bool = false });
    if (only_subclass and std.ascii.eqlIgnoreCase(instance, ctx.vm.declaredClassName(target))) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.scalar(.{ .bool = ctx.vm.isInstanceOf(instance, target) });
}

fn native_spl_object_id(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(Value{ .int = 0 });
    if (args[0] == .object) {
        if (args[0].object.id == 0) args[0].object.id = try ctx.vm.allocHandle();
        return NativeResult.scalar(.{ .int = @intCast(args[0].object.id) });
    }
    if (args[0] == .generator) return NativeResult.scalar(.{ .int = args[0].generator.handle });
    if (args[0] == .fiber) return NativeResult.scalar(.{ .int = args[0].fiber.handle });
    return throwObjectArg(ctx, "spl_object_id", args[0]);
}

fn throwObjectArg(ctx: *NativeContext, comptime func: []const u8, v: Value) RuntimeError {
    const msg = try std.fmt.allocPrint(ctx.allocator, func ++ "(): Argument #1 ($object) must be of type object, {s} given", .{v.valueName()});
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("TypeError", msg);
    return error.RuntimeError;
}

// php 8.4's exit() function: Z_PARAM_STR_OR_LONG, so a string is printed
// and anything else becomes the exit status by php's weak rules (or is
// refused in strict mode)
fn native_exit(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len > 0) {
        const arg = args[0];
        const strict = ctx.vm.topFrameStrict();
        var text: ?[]const u8 = null;
        var status: i64 = 0;
        switch (arg) {
            .string => |str| text = str.bytes(),
            .int => |i| status = i,
            .null => {
                if (strict) return exitTypeError(ctx, arg);
                try ctx.vm.raiseError(8192, "exit(): Passing null to parameter #1 ($status) of type string|int is deprecated");
                if (ctx.vm.pending_exception != null) return error.RuntimeError;
            },
            .bool => |b| {
                if (strict) return exitTypeError(ctx, arg);
                status = @intFromBool(b);
            },
            .float => |f| {
                if (strict) return exitTypeError(ctx, arg);
                if (std.math.isFinite(f) and f >= -9223372036854775808.0 and f < 9223372036854775808.0) {
                    if (f != @trunc(f)) {
                        var buf: [64]u8 = undefined;
                        const msg = try std.fmt.allocPrint(ctx.allocator, "Implicit conversion from float {s} to int loses precision", .{@import("formatted_print.zig").gcvt(f, -1, '.', 'E', &buf)});
                        defer ctx.allocator.free(msg);
                        try ctx.vm.raiseError(8192, msg);
                        if (ctx.vm.pending_exception != null) return error.RuntimeError;
                    }
                    status = @intFromFloat(@trunc(f));
                } else {
                    // too large for an int, it is read as a string
                    var buf: [64]u8 = undefined;
                    try exitWrite(ctx, @import("formatted_print.zig").gcvt(f, 14, '.', 'E', &buf));
                    ctx.vm.exit_requested = true;
                    return error.RuntimeError;
                }
            },
            .object => |o| {
                if (strict or !ctx.vm.hasMethod(o.class_name, "__toString")) return exitTypeError(ctx, arg);
                text = try ctx.vm.objectToString(o);
            },
            else => return exitTypeError(ctx, arg),
        }
        if (text) |t| {
            try exitWrite(ctx, t);
        } else {
            ctx.vm.exit_code = @truncate(status);
        }
    }
    ctx.vm.exit_requested = true;
    return error.RuntimeError;
}

// exit()'s message is an ordinary write: an output handler it runs may
// throw, and then exit returns with the exception instead of exiting
fn exitWrite(ctx: *NativeContext, text: []const u8) RuntimeError!void {
    if (text.len == 0) return;
    try ctx.vm.output.appendSlice(ctx.allocator, text);
    if (ctx.vm.ob_chunk_watch) try @import("output_control.zig").checkChunks(ctx.vm);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
}

fn exitTypeError(ctx: *NativeContext, arg: Value) RuntimeError!NativeResult {
    const given = if (arg == .object) arg.object.class_name else arg.valueName();
    const msg = try std.fmt.allocPrint(ctx.allocator, "exit(): Argument #1 ($status) must be of type string|int, {s} given", .{given});
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("TypeError", msg);
    return error.RuntimeError;
}

// php's versioning.c: php_canonicalize_version and php_version_compare
fn canonicalizeVersion(a: std.mem.Allocator, version: []const u8) ![]u8 {
    var buf = try std.ArrayListUnmanaged(u8).initCapacity(a, version.len * 2 + 1);
    errdefer buf.deinit(a);
    if (version.len == 0) return buf.toOwnedSlice(a);
    buf.appendAssumeCapacity(version[0]);
    var lp = version[0];
    for (version[1..]) |c| {
        const lq = buf.items[buf.items.len - 1];
        if (c == '-' or c == '_' or c == '+') {
            if (lq != '.') buf.appendAssumeCapacity('.');
        } else if ((versionNonDigit(lp) and versionDigit(c)) or (versionDigit(lp) and versionNonDigit(c))) {
            if (lq != '.') buf.appendAssumeCapacity('.');
            buf.appendAssumeCapacity(c);
        } else if (!std.ascii.isAlphanumeric(c)) {
            if (lq != '.') buf.appendAssumeCapacity('.');
        } else {
            buf.appendAssumeCapacity(c);
        }
        lp = c;
    }
    if (buf.items[buf.items.len - 1] == '.') buf.items.len -= 1;
    return buf.toOwnedSlice(a);
}

fn versionDigit(x: u8) bool {
    return std.ascii.isDigit(x) and x != '.';
}

fn versionNonDigit(x: u8) bool {
    return !std.ascii.isDigit(x) and x != '.';
}

fn compareSpecialVersionForms(form1: []const u8, form2: []const u8) i64 {
    const names = [_][]const u8{ "dev", "alpha", "a", "beta", "b", "RC", "rc", "#", "pl", "p" };
    const orders = [_]i64{ 0, 1, 1, 2, 2, 3, 3, 4, 5, 5 };
    var found1: i64 = -1;
    var found2: i64 = -1;
    for (names, orders) |name, order| {
        if (std.mem.startsWith(u8, form1, name)) {
            found1 = order;
            break;
        }
    }
    for (names, orders) |name, order| {
        if (std.mem.startsWith(u8, form2, name)) {
            found2 = order;
            break;
        }
    }
    return std.math.sign(found1 - found2);
}

// strtol on a segment that starts with a digit
fn versionNumber(s: []const u8) i64 {
    var n: i64 = 0;
    for (s) |c| {
        if (!std.ascii.isDigit(c)) break;
        n = std.math.mul(i64, n, 10) catch return std.math.maxInt(i64);
        n = std.math.add(i64, n, c - '0') catch return std.math.maxInt(i64);
    }
    return n;
}

pub fn phpVersionCompare(a: std.mem.Allocator, orig1_full: []const u8, orig2_full: []const u8) std.mem.Allocator.Error!i64 {
    // the c strings end at a nul byte
    const orig1 = orig1_full[0 .. std.mem.indexOfScalar(u8, orig1_full, 0) orelse orig1_full.len];
    const orig2 = orig2_full[0 .. std.mem.indexOfScalar(u8, orig2_full, 0) orelse orig2_full.len];
    if (orig1.len == 0 or orig2.len == 0) {
        if (orig1.len == 0 and orig2.len == 0) return 0;
        return if (orig1.len != 0) 1 else -1;
    }
    const ver1 = if (orig1[0] == '#') try a.dupe(u8, orig1) else try canonicalizeVersion(a, orig1);
    defer a.free(ver1);
    const ver2 = if (orig2[0] == '#') try a.dupe(u8, orig2) else try canonicalizeVersion(a, orig2);
    defer a.free(ver2);

    var p1: usize = 0;
    var p2: usize = 0;
    var n1: ?usize = 0;
    var n2: ?usize = 0;
    var compare: i64 = 0;
    while (p1 < ver1.len and p2 < ver2.len and n1 != null and n2 != null) {
        n1 = if (std.mem.indexOfScalar(u8, ver1[p1..], '.')) |i| p1 + i else null;
        n2 = if (std.mem.indexOfScalar(u8, ver2[p2..], '.')) |i| p2 + i else null;
        const seg1 = ver1[p1 .. n1 orelse ver1.len];
        const seg2 = ver2[p2 .. n2 orelse ver2.len];
        const d1 = seg1.len > 0 and std.ascii.isDigit(seg1[0]);
        const d2 = seg2.len > 0 and std.ascii.isDigit(seg2[0]);
        if (d1 and d2) {
            compare = std.math.sign(versionNumber(seg1) - versionNumber(seg2));
        } else if (!d1 and !d2) {
            compare = compareSpecialVersionForms(seg1, seg2);
        } else if (d1) {
            compare = compareSpecialVersionForms("#N#", seg2);
        } else {
            compare = compareSpecialVersionForms(seg1, "#N#");
        }
        if (compare != 0) break;
        if (n1) |n| p1 = n + 1;
        if (n2) |n| p2 = n + 1;
    }
    if (compare == 0) {
        if (n1 != null) {
            const rest = ver1[@min(p1, ver1.len)..];
            compare = if (rest.len > 0 and std.ascii.isDigit(rest[0])) 1 else try phpVersionCompare(a, rest, "#N#");
        } else if (n2 != null) {
            const rest = ver2[@min(p2, ver2.len)..];
            compare = if (rest.len > 0 and std.ascii.isDigit(rest[0])) -1 else try phpVersionCompare(a, "#N#", rest);
        }
    }
    return compare;
}

fn native_version_compare(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.null);
    const cmp = try phpVersionCompare(ctx.allocator, args[0].string.bytes(), args[1].string.bytes());
    if (args.len >= 3 and args[2] == .string) {
        const op = args[2].string.bytes();
        const eq = std.mem.eql;
        if (eq(u8, op, "<") or eq(u8, op, "lt")) return NativeResult.scalar(.{ .bool = cmp == -1 });
        if (eq(u8, op, "<=") or eq(u8, op, "le")) return NativeResult.scalar(.{ .bool = cmp != 1 });
        if (eq(u8, op, ">") or eq(u8, op, "gt")) return NativeResult.scalar(.{ .bool = cmp == 1 });
        if (eq(u8, op, ">=") or eq(u8, op, "ge")) return NativeResult.scalar(.{ .bool = cmp != -1 });
        if (eq(u8, op, "==") or eq(u8, op, "=") or eq(u8, op, "eq")) return NativeResult.scalar(.{ .bool = cmp == 0 });
        if (eq(u8, op, "!=") or eq(u8, op, "<>") or eq(u8, op, "ne")) return NativeResult.scalar(.{ .bool = cmp != 0 });
        try ctx.vm.setPendingException("ValueError", "version_compare(): Argument #3 ($operator) must be a valid comparison operator");
        return error.RuntimeError;
    }
    return NativeResult.scalar(.{ .int = cmp });
}

fn native_php_sapi_name(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.literal("cli");
}

fn native_php_version(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.literal(php_version.string);
}

// the Zend Engine's version: 4.x for php 8.x, sharing php's minor and release
fn native_zend_version(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.literal(std.fmt.comptimePrint("4.{d}.{d}", .{ php_version.minor, php_version.release }));
}

fn native_getmypid(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = platform.getpid() });
}

fn native_getmyuid(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = if (platform.is_windows) 0 else @intCast(std.c.getuid()) });
}

extern "c" fn getgid() c_uint;

fn native_getmygid(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = if (platform.is_windows) 0 else @intCast(getgid()) });
}

// a value from the loaded configuration (php.ini and -d), whether or not any
// extension registers the directive; cfg_file_path names the ini file itself
fn native_get_cfg_var(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(Value{ .bool = false });
    const ini_config = @import("../ini_config.zig");
    const name = args[0].string.bytes();
    if (std.mem.eql(u8, name, "cfg_file_path")) return NativeResult.copyString(ctx.allocator, ini_config.loadedFile() orelse return NativeResult.scalar(Value{ .bool = false }));
    // php's ini parser turns a bracketed name into an array entry, so no
    // configuration name has brackets of its own
    if (std.mem.indexOfScalar(u8, name, '[') != null) return NativeResult.scalar(Value{ .bool = false });
    if (ini_config.get(name)) |value| return NativeResult.copyString(ctx.allocator, value);
    // `name[key] = value` lines make an array (`name[] = value` appends), as
    // php's ini parser builds them
    var arr: ?*value_mod.PhpArray = null;
    for (ini_config.all()) |d| {
        if (d.name.len < name.len + 2 or !std.mem.startsWith(u8, d.name, name) or d.name[name.len] != '[' or d.name[d.name.len - 1] != ']') continue;
        const target = arr orelse blk: {
            const made = try ctx.createArray();
            arr = made;
            break :blk made;
        };
        const key = d.name[name.len + 1 .. d.name.len - 1];
        const val: Value = .{ .string = try Value.String.create(ctx.allocator, d.value) };
        defer val.string.release();
        if (key.len == 0) {
            try target.append(ctx.allocator, val);
        } else {
            try target.set(ctx.allocator, value_mod.PhpArray.normalizeKey(.{ .string = Value.String.borrowed(key) }), val);
        }
    }
    if (arr) |a| return NativeResult.borrowed(.{ .array = a });
    return NativeResult.scalar(Value{ .bool = false });
}

extern "c" fn getlogin() ?[*:0]const u8;

fn native_get_current_user(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    // PHP returns the owner of the running script. for the CLI that's the
    // current process user; for SAPIs without that distinction, it's the
    // login. fall back to USER / LOGNAME env vars when the syscall returns
    // null (containers where /etc/passwd has no matching uid)
    if (getlogin()) |raw| {
        const span = std.mem.span(raw);
        if (span.len > 0) {
            return NativeResult.copyString(ctx.allocator, span);
        }
    }
    inline for ([_][]const u8{ "USER", "LOGNAME" }) |key| {
        if (platform.getenv(key)) |val| {
            if (val.len > 0) {
                return NativeResult.copyString(ctx.allocator, val);
            }
        }
    }
    return NativeResult.literal("");
}

// directives php's build for this platform doesn't have: windows builds lack
// zend signals
pub fn directiveMissingHere(name: []const u8) bool {
    return platform.is_windows and std.mem.eql(u8, name, "zend.signal_check");
}

// the directives php registers with a NULL default (ini_get_all() reports
// null for them until something sets them; ini_get() reads "")
pub fn noBuiltinDefault(name: []const u8) bool {
    const names = std.StaticStringMap(void).initComptime(.{
        .{"assert.callback"},     .{"auto_append_file"},           .{"auto_prepend_file"},     .{"browscap"},
        .{"doc_root"},            .{"error_append_string"},        .{"error_log"},             .{"error_prepend_string"},
        .{"error_reporting"},     .{"fiber.stack_size"},           .{"filter.default_flags"},  .{"from"},
        .{"input_encoding"},      .{"internal_encoding"},          .{"mail.force_extra_parameters"}, .{"mail.log"},
        .{"memory_hard_limit_percent"}, .{"mysqlnd.debug"},        .{"mysqlnd.sha256_server_public_key"}, .{"mysqlnd.trace_alloc"},
        .{"opcache.file_cache"},  .{"open_basedir"},               .{"openssl.cafile"},        .{"openssl.capath"},
        .{"output_encoding"},     .{"output_handler"},             .{"request_order"},         .{"sendmail_from"},
        .{"sqlite3.extension_dir"}, .{"sys_temp_dir"},             .{"unserialize_callback_func"}, .{"upload_tmp_dir"},
        .{"user_agent"},          .{"user_dir"},                   .{"zend.script_encoding"},
        .{"mbstring.detect_order"}, .{"mbstring.http_input"},      .{"mbstring.http_output"},  .{"mbstring.internal_encoding"},
        .{"mbstring.substitute_character"}, .{"intl.default_locale"},
    });
    return names.has(name);
}

pub fn iniDefault(name: []const u8) ?[]const u8 {
    if (directiveMissingHere(name)) return null;
    if (std.mem.eql(u8, name, "date.timezone")) return "UTC";
    if (std.mem.eql(u8, name, "date.default_latitude")) return "31.7667";
    if (std.mem.eql(u8, name, "date.default_longitude")) return "35.2333";
    if (std.mem.eql(u8, name, "date.sunrise_zenith")) return "90.833333";
    if (std.mem.eql(u8, name, "date.sunset_zenith")) return "90.833333";
    // PHP CLI default is "-1" (no limit); web SAPI default is "128M"
    if (std.mem.eql(u8, name, "memory_limit")) return "128M";
    if (std.mem.eql(u8, name, "max_memory_limit")) return "-1";
    if (std.mem.eql(u8, name, "post_max_size")) return "8M";
    if (std.mem.eql(u8, name, "upload_max_filesize")) return "2M";
    if (std.mem.eql(u8, name, "max_input_time")) return "-1";
    if (std.mem.eql(u8, name, "max_file_uploads")) return "20";
    if (std.mem.eql(u8, name, "default_charset")) return "UTF-8";
    if (std.mem.eql(u8, name, "internal_encoding")) return "";
    if (std.mem.eql(u8, name, "input_encoding")) return "";
    if (std.mem.eql(u8, name, "output_encoding")) return "";
    if (std.mem.eql(u8, name, "default_mimetype")) return "text/html";
    if (std.mem.eql(u8, name, "session.save_handler")) return "files";
    if (std.mem.eql(u8, name, "session.save_path")) return "";
    if (std.mem.eql(u8, name, "session.gc_maxlifetime")) return "1440";
    if (std.mem.eql(u8, name, "session.cookie_lifetime")) return "0";
    if (std.mem.eql(u8, name, "session.use_cookies")) return "1";
    if (std.mem.eql(u8, name, "session.cookie_httponly")) return "1";
    if (std.mem.eql(u8, name, "session.cookie_secure")) return "0";
    if (std.mem.eql(u8, name, "session.cookie_samesite")) return "Lax";
    if (std.mem.eql(u8, name, "session.name")) return "PHPSESSID";
    if (std.mem.eql(u8, name, "session.use_only_cookies")) return "1";
    if (std.mem.eql(u8, name, "session.use_strict_mode")) return "1";
    if (std.mem.eql(u8, name, "session.use_trans_sid")) return "0";
    if (std.mem.eql(u8, name, "session.referer_check")) return "";
    if (std.mem.eql(u8, name, "session.trans_sid_tags")) return "a=href,area=href,frame=src,form=";
    if (std.mem.eql(u8, name, "session.trans_sid_hosts")) return "";
    if (std.mem.eql(u8, name, "url_rewriter.tags")) return "form=";
    if (std.mem.eql(u8, name, "url_rewriter.hosts")) return "";
    if (std.mem.eql(u8, name, "arg_separator.output")) return "&";
    if (std.mem.eql(u8, name, "arg_separator.input")) return "&";
    if (std.mem.eql(u8, name, "date.default_latitude")) return "31.7667";
    if (std.mem.eql(u8, name, "date.default_longitude")) return "35.2333";
    if (std.mem.eql(u8, name, "precision")) return "14";
    if (std.mem.eql(u8, name, "pcre.backtrack_limit")) return "1000000";
    if (std.mem.eql(u8, name, "pcre.recursion_limit")) return "100000";
    if (std.mem.eql(u8, name, "pcre.jit")) return "1";
    if (std.mem.eql(u8, name, "serialize_precision")) return "-1";
    if (std.mem.eql(u8, name, "unserialize_callback_func")) return "";
    if (std.mem.eql(u8, name, "unserialize_max_depth")) return "4096";
    if (std.mem.eql(u8, name, "ignore_user_abort")) return "0";
    if (std.mem.eql(u8, name, "docref_root")) return "";
    if (std.mem.eql(u8, name, "docref_ext")) return "";
    if (std.mem.eql(u8, name, "error_prepend_string")) return "";
    if (std.mem.eql(u8, name, "error_append_string")) return "";
    if (std.mem.eql(u8, name, "user_agent")) return "";
    if (std.mem.eql(u8, name, "auto_detect_line_endings")) return "0";
    if (std.mem.eql(u8, name, "from")) return "";
    if (std.mem.eql(u8, name, "open_basedir")) return "";
    if (std.mem.eql(u8, name, "include_path")) return includes.default_include_path;
    if (std.mem.eql(u8, name, "log_errors")) return "1";
    if (std.mem.eql(u8, name, "fatal_error_backtraces")) return "1";
    if (std.mem.eql(u8, name, "error_include_args")) return "0";
    if (std.mem.eql(u8, name, "error_log")) return "";
    if (std.mem.eql(u8, name, "html_errors")) return "0";
    if (std.mem.eql(u8, name, "ignore_repeated_errors")) return "0";
    if (std.mem.eql(u8, name, "report_memleaks")) return "1";
    if (std.mem.eql(u8, name, "ignore_repeated_source")) return "0";
    if (std.mem.eql(u8, name, "max_execution_time")) return "0";
    // one log copy on stderr and no display copy: php with display_errors=0
    // and log_errors=1, the setting the compatibility runners pin php to
    if (std.mem.eql(u8, name, "display_errors")) return "0";
    if (std.mem.eql(u8, name, "error_reporting")) return "30719";
    if (std.mem.eql(u8, name, "zend.assertions")) return "1";
    if (std.mem.eql(u8, name, "zend.enable_gc")) return "1";
    if (std.mem.eql(u8, name, "zend.exception_ignore_args")) return "0";
    if (std.mem.eql(u8, name, "zend.exception_string_param_max_len")) return "15";
    if (std.mem.eql(u8, name, "fiber.stack_size")) return "";
    if (std.mem.eql(u8, name, "assert.active")) return "1";
    if (std.mem.eql(u8, name, "assert.exception")) return "1";
    if (std.mem.eql(u8, name, "assert.bail")) return "0";
    if (std.mem.eql(u8, name, "assert.warning")) return "1";
    if (std.mem.eql(u8, name, "assert.callback")) return "";
    if (std.mem.eql(u8, name, "sendmail_path")) return @import("mail.zig").default_sendmail_path;
    if (std.mem.eql(u8, name, "sendmail_from")) return "";
    if (std.mem.eql(u8, name, "SMTP")) return "localhost";
    if (std.mem.eql(u8, name, "smtp_port")) return "25";
    if (std.mem.eql(u8, name, "mail.log")) return "";
    if (std.mem.eql(u8, name, "mail.add_x_header")) return "0";
    if (std.mem.eql(u8, name, "mail.mixed_lf_and_crlf")) return "0";
    if (std.mem.eql(u8, name, "mail.cr_lf_mode")) return "crlf";
    if (std.mem.eql(u8, name, "mail.force_extra_parameters")) return "";
    if (std.mem.eql(u8, name, "syslog.filter")) return "no-ctrl";
    if (std.mem.eql(u8, name, "syslog.ident")) return "php";
    if (std.mem.eql(u8, name, "syslog.facility")) return "LOG_USER";
    if (std.mem.eql(u8, name, "allow_url_fopen")) return "1";
    if (std.mem.eql(u8, name, "allow_url_include")) return "0";
    if (std.mem.eql(u8, name, "auto_globals_jit")) return "1";
    if (std.mem.eql(u8, name, "curl.cainfo")) return "";
    if (std.mem.eql(u8, name, "default_socket_timeout")) return "60";
    if (std.mem.eql(u8, name, "disable_functions")) return "";
    if (std.mem.eql(u8, name, "display_startup_errors")) return "1";
    if (std.mem.eql(u8, name, "enable_dl")) return "1";
    if (std.mem.eql(u8, name, "enable_post_data_reading")) return "1";
    if (std.mem.eql(u8, name, "error_log_mode")) return "0644";
    if (std.mem.eql(u8, name, "expose_php")) return "1";
    if (std.mem.eql(u8, name, "file_uploads")) return "1";
    if (std.mem.eql(u8, name, "filter.default")) return "unsafe_raw";
    if (std.mem.eql(u8, name, "hard_timeout")) return "2";
    if (std.mem.eql(u8, name, "highlight.comment")) return "#FF8000";
    if (std.mem.eql(u8, name, "highlight.default")) return "#0000BB";
    if (std.mem.eql(u8, name, "highlight.html")) return "#000000";
    if (std.mem.eql(u8, name, "highlight.keyword")) return "#007700";
    if (std.mem.eql(u8, name, "highlight.string")) return "#DD0000";
    if (std.mem.eql(u8, name, "iconv.input_encoding")) return "";
    if (std.mem.eql(u8, name, "iconv.internal_encoding")) return "";
    if (std.mem.eql(u8, name, "iconv.output_encoding")) return "";
    if (std.mem.eql(u8, name, "implicit_flush")) return "1";
    if (std.mem.eql(u8, name, "max_input_nesting_level")) return "64";
    if (std.mem.eql(u8, name, "max_input_vars")) return "1000";
    if (std.mem.eql(u8, name, "max_multipart_body_parts")) return "-1";
    if (std.mem.eql(u8, name, "mbstring.encoding_translation")) return "0";
    if (std.mem.eql(u8, name, "mbstring.http_output_conv_mimetypes")) return "^(text/|application/xhtml\\+xml)";
    if (std.mem.eql(u8, name, "mbstring.language")) return "neutral";
    if (std.mem.eql(u8, name, "mbstring.regex_retry_limit")) return "1000000";
    if (std.mem.eql(u8, name, "mbstring.regex_stack_limit")) return "100000";
    if (std.mem.eql(u8, name, "mbstring.strict_detection")) return "0";
    if (std.mem.eql(u8, name, "intl.error_level")) return "0";
    if (std.mem.eql(u8, name, "intl.use_exceptions")) return "0";
    if (std.mem.eql(u8, name, "openssl.libctx")) return "custom";
    if (std.mem.eql(u8, name, "output_buffering")) return "0";
    if (std.mem.eql(u8, name, "phar.cache_list")) return "";
    if (std.mem.eql(u8, name, "phar.readonly")) return "1";
    if (std.mem.eql(u8, name, "phar.require_hash")) return "1";
    if (std.mem.eql(u8, name, "realpath_cache_size")) return "4096K";
    if (std.mem.eql(u8, name, "realpath_cache_ttl")) return "120";
    if (std.mem.eql(u8, name, "register_argc_argv")) return "0";
    if (std.mem.eql(u8, name, "report_zend_debug")) return "0";
    if (std.mem.eql(u8, name, "session.auto_start")) return "0";
    if (std.mem.eql(u8, name, "session.cache_expire")) return "180";
    if (std.mem.eql(u8, name, "session.cache_limiter")) return "nocache";
    if (std.mem.eql(u8, name, "session.cookie_domain")) return "";
    if (std.mem.eql(u8, name, "session.cookie_partitioned")) return "0";
    if (std.mem.eql(u8, name, "session.cookie_path")) return "/";
    if (std.mem.eql(u8, name, "session.gc_divisor")) return "100";
    if (std.mem.eql(u8, name, "session.gc_probability")) return "1";
    if (std.mem.eql(u8, name, "session.lazy_write")) return "1";
    if (std.mem.eql(u8, name, "session.serialize_handler")) return "php";
    if (std.mem.eql(u8, name, "session.sid_bits_per_character")) return "4";
    if (std.mem.eql(u8, name, "session.sid_length")) return "32";
    if (std.mem.eql(u8, name, "session.upload_progress.cleanup")) return "1";
    if (std.mem.eql(u8, name, "session.upload_progress.enabled")) return "0";
    if (std.mem.eql(u8, name, "session.upload_progress.freq")) return "1%";
    if (std.mem.eql(u8, name, "session.upload_progress.min_freq")) return "1";
    if (std.mem.eql(u8, name, "session.upload_progress.name")) return "PHP_SESSION_UPLOAD_PROGRESS";
    if (std.mem.eql(u8, name, "session.upload_progress.prefix")) return "upload_progress_";
    if (std.mem.eql(u8, name, "short_open_tag")) return "1";
    if (std.mem.eql(u8, name, "user_ini.cache_ttl")) return "300";
    if (std.mem.eql(u8, name, "user_ini.filename")) return ".user.ini";
    if (std.mem.eql(u8, name, "variables_order")) return "EGPCS";
    if (std.mem.eql(u8, name, "xmlrpc_error_number")) return "0";
    if (std.mem.eql(u8, name, "xmlrpc_errors")) return "0";
    if (std.mem.eql(u8, name, "zend.detect_unicode")) return "1";
    if (std.mem.eql(u8, name, "zend.max_allowed_stack_size")) return "0";
    if (std.mem.eql(u8, name, "zend.multibyte")) return "0";
    if (std.mem.eql(u8, name, "zend.reserved_stack_size")) return "0";
    if (std.mem.eql(u8, name, "zend.signal_check")) return "0";
    if (std.mem.eql(u8, name, "zlib.output_compression")) return "0";
    if (std.mem.eql(u8, name, "zlib.output_compression_level")) return "-1";
    if (std.mem.eql(u8, name, "zlib.output_handler")) return "";
    return null;
}

// php's ini_parse_quantity: zend_ini_parse_quantity, warning with its
// complaint
fn native_ini_parse_quantity(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const text = if (args.len > 0 and args[0] == .string) args[0].string.bytes() else "";
    const report = try @import("../runtime/memory.zig").reportQuantity(ctx.allocator, text, true);
    if (report.message) |msg| {
        defer ctx.allocator.free(msg);
        try ctx.vm.emitWarning(msg);
    }
    return NativeResult.scalar(.{ .int = @bitCast(report.value) });
}

fn native_ini_get(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(Value{ .bool = false });
    const name = args[0].string.bytes();
    if (ctx.vm.ini_settings.get(name)) |stored| return NativeResult.copyString(ctx.allocator, stored);
    if (iniDefault(name)) |def| return NativeResult.copyString(ctx.allocator, def);
    // a directive with no default that nothing set reads as ""
    if (noBuiltinDefault(name) and !directiveMissingHere(name)) return NativeResult.copyString(ctx.allocator, "");
    return NativeResult.scalar(Value{ .bool = false });
}

// zend_ini_parse_bool
fn iniBoolText(v: []const u8) bool {
    if (std.ascii.eqlIgnoreCase(v, "true") or std.ascii.eqlIgnoreCase(v, "yes") or std.ascii.eqlIgnoreCase(v, "on")) return true;
    return (std.fmt.parseInt(i64, std.mem.trim(u8, v, " "), 10) catch 0) != 0;
}

fn native_ini_set(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string) return NativeResult.scalar(Value{ .bool = false });
    const name = args[0].string.bytes();
    switch (args[1]) {
        .array, .object, .resource, .generator, .fiber => {
            try ctx.vm.setPendingException("TypeError", "ini_set(): Argument #2 ($value) must be of type string|int|float|bool|null");
            return error.RuntimeError;
        },
        else => {},
    }
    // PHP rejects unknown directives. Only allow known names.
    const previous: []const u8 = if (ctx.vm.ini_settings.get(name)) |s| s else if (iniDefault(name)) |d| d else if ((std.mem.startsWith(u8, name, "mbstring.") or std.mem.eql(u8, name, "intl.default_locale")) and noBuiltinDefault(name)) "" else return NativeResult.scalar(Value{ .bool = false });
    // max_memory_limit can only be set at startup, and so can the mail
    // and syslog settings (PHP_INI_SYSTEM)
    if (std.mem.eql(u8, name, "max_memory_limit") or @import("mail.zig").isSystemIni(name) or std.mem.eql(u8, name, "syslog.facility") or std.mem.eql(u8, name, "syslog.ident") or std.mem.eql(u8, name, "arg_separator.input")) return NativeResult.scalar(Value{ .bool = false });
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    try args[1].format(&buf, ctx.allocator);
    // OnUpdateStrNotEmpty and OnUpdateStringUnempty refuse an empty value
    if (buf.items.len == 0 and (std.mem.eql(u8, name, "arg_separator.output") or std.mem.eql(u8, name, "include_path"))) return NativeResult.scalar(Value{ .bool = false });
    // php's OnUpdateAutoDetectLineEndings
    if (std.mem.eql(u8, name, "auto_detect_line_endings") and iniBoolText(buf.items)) {
        try ctx.vm.raiseError(8192, "auto_detect_line_endings is deprecated");
    }
    // php's OnUpdateAssertions: -1 (compiled out) can't be left or entered
    // at run time
    if (std.mem.eql(u8, name, "zend.assertions")) {
        const quantity = @import("../runtime/memory.zig").parseQuantity;
        const old = quantity(previous).value;
        const requested = quantity(buf.items).value;
        if (old != requested and (old < 0 or requested < 0)) {
            try ctx.vm.emitWarning("zend.assertions may be completely enabled or disabled only in php.ini");
            return NativeResult.scalar(Value{ .bool = false });
        }
    }
    // assert.c's handlers deprecate turning the assert.* settings away from
    // their defaults
    for ([_]struct { []const u8, bool }{ .{ "assert.active", false }, .{ "assert.bail", true }, .{ "assert.warning", false }, .{ "assert.exception", false } }) |entry| {
        if (std.mem.eql(u8, name, entry[0]) and iniBoolText(buf.items) == entry[1]) {
            const msg = try std.fmt.allocPrint(ctx.allocator, "ini_set(): {s} INI setting is deprecated", .{name});
            defer ctx.allocator.free(msg);
            try ctx.vm.raiseError(8192, msg);
        }
    }
    if (std.mem.eql(u8, name, "assert.callback") and (buf.items.len > 0 or ctx.vm.ini_callbacks.contains("assert.callback"))) try ctx.vm.raiseError(8192, "ini_set(): assert.callback INI setting is deprecated");
    // mbstring's handlers deprecate its encoding settings on any new value
    inline for (.{ "mbstring.http_input", "mbstring.http_output", "mbstring.internal_encoding" }) |deprecated| {
        if (std.mem.eql(u8, name, deprecated)) try ctx.vm.raiseError(8192, "ini_set(): Use of " ++ deprecated ++ " is deprecated");
    }
    // mbstring's handlers parse its settings and refuse what they can't use
    if (std.mem.startsWith(u8, name, "mbstring.")) {
        const mb = @import("mbstring/globals.zig");
        _ = try mb.get(ctx.vm);
        if (!try mb.iniUpdate(ctx.vm, .{ .runtime = "ini_set" }, name, buf.items)) return NativeResult.scalar(Value{ .bool = false });
    }
    if (std.mem.startsWith(u8, name, "session.")) {
        // the session module's handlers (and the url rewriter's for the
        // transparent session id's tags and hosts) take the value first
        const session = @import("session.zig");
        if (session.isPerDirIni(name)) return NativeResult.scalar(Value{ .bool = false });
        if (!try session.iniUpdate(ctx.vm, name, buf.items)) {
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            return NativeResult.scalar(Value{ .bool = false });
        }
    }
    // main.c's OnUpdateReportMemleaks
    if (std.mem.eql(u8, name, "report_memleaks") and !iniBoolText(buf.items)) {
        try ctx.vm.raiseError(8192, "ini_set(): Directive 'report_memleaks' is deprecated");
    }
    // php's OnUpdateFiberStackSize
    if (std.mem.eql(u8, name, "fiber.stack_size") and @import("../runtime/memory.zig").parseQuantity(buf.items).value < 0) {
        try ctx.vm.emitWarning("fiber.stack_size must be a positive number");
        return NativeResult.scalar(Value{ .bool = false });
    }
    // intl's OnUpdateStringUnempty and OnUpdateErrorLevel
    if (std.mem.eql(u8, name, "intl.default_locale") and buf.items.len == 0) return NativeResult.scalar(Value{ .bool = false });
    if (std.mem.eql(u8, name, "intl.error_level")) try @import("intl/php_intl.zig").iniUpdateErrorLevel(ctx.vm, buf.items);
    // bcmath's OnUpdateScale: a quantity from 0 to INT_MAX
    if (std.mem.eql(u8, name, "bcmath.scale") and !try @import("bcmath.zig").iniUpdateScale(ctx.vm, ctx.allocator, buf.items)) {
        return NativeResult.scalar(Value{ .bool = false });
    }
    // php's OnSetExceptionStringParamMaxLen
    if (std.mem.eql(u8, name, "zend.exception_string_param_max_len")) {
        const n = @import("../runtime/memory.zig").parseQuantity(buf.items).value;
        if (n < 0 or n > 1000000) return NativeResult.scalar(Value{ .bool = false });
    }
    if (std.mem.eql(u8, name, "memory_limit")) {
        const requested = @import("../runtime/memory.zig").parseQuantity(buf.items).value;
        if (ctx.vm.memoryLimitCap(requested)) |cap| {
            if (requested >= 0) {
                const msg = try std.fmt.allocPrint(ctx.allocator, "Failed to set memory_limit to {d} bytes. Setting to max_memory_limit instead (currently: {d} bytes)", .{ requested, cap.bytes });
                defer ctx.allocator.free(msg);
                try ctx.vm.emitWarning(msg);
            }
            buf.clearRetainingCapacity();
            try buf.appendSlice(ctx.allocator, cap.text);
        }
        if (!try setMemoryLimit(ctx, buf.items)) return NativeResult.scalar(Value{ .bool = false });
    }
    // php's OnUpdate_date_timezone: an id its database lacks is refused
    const is_tz = std.mem.eql(u8, name, "date.timezone");
    if (is_tz and !@import("tzdb.zig").isValid(buf.items)) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "ini_set(): Invalid date.timezone value '{s}', using '{s}' instead", .{ buf.items, previous });
        defer ctx.allocator.free(msg);
        try ctx.vm.emitWarning(msg);
        return NativeResult.scalar(Value{ .bool = false });
    }
    // php's OnUpdateBaseDir: at run time open_basedir may only tighten, and
    // is stored with each entry expanded
    if (std.mem.eql(u8, name, "open_basedir")) {
        const narrowed = (try open_basedir.tightened(ctx.vm, buf.items)) orelse return NativeResult.scalar(Value{ .bool = false });
        defer ctx.allocator.free(narrowed);
        buf.clearRetainingCapacity();
        try buf.appendSlice(ctx.allocator, narrowed);
    }
    // php's OnUpdateErrorLog and OnUpdateMailLog check the file at run time
    if ((std.mem.eql(u8, name, "error_log") and !std.mem.eql(u8, buf.items, "syslog") or std.mem.eql(u8, name, "mail.log")) and buf.items.len > 0) {
        if (!try open_basedir.allows(ctx.vm, "ini_set", buf.items)) return NativeResult.scalar(Value{ .bool = false });
    }
    // OnUpdate_zlib_output_compression and _output_handler at run time:
    // refused once output went out
    const zlib_compression = std.mem.eql(u8, name, "zlib.output_compression");
    if (zlib_compression or std.mem.eql(u8, name, "zlib.output_handler")) {
        try ctx.vm.noteTopLevelOutput();
        if (ctx.vm.headers_sent) {
            const msg = try std.fmt.allocPrint(ctx.allocator, "ini_set(): Cannot change {s} - headers already sent", .{name});
            defer ctx.allocator.free(msg);
            try ctx.vm.emitWarning(msg);
            return NativeResult.scalar(Value{ .bool = false });
        }
    }
    const result = try NativeResult.copyString(ctx.allocator, previous);
    const new_val = try ctx.vm.setIni(name, buf.items);
    if (zlib_compression) {
        const zlib_output = @import("zlib_output.zig");
        ctx.vm.zlib_output_compression = zlib_output.parseCompression(new_val);
        if (ctx.vm.zlib_output_compression != 0 and !@import("output_control.zig").handlerStarted(ctx.vm, zlib_output.handler_name)) zlib_output.startCompression(ctx.vm) catch |err| {
            result.value.string.release();
            return err;
        };
    }
    // the ini value is the default zone unless the script set one
    if (is_tz and ctx.vm.default_tz_name.ptr != &ctx.vm.default_tz_buf) ctx.vm.default_tz_name = @import("datetime.zig").internZoneName(new_val);
    // a few ini directives map directly to live VM state. mirror them now so
    // userland `ini_set('max_execution_time', '5')` actually arms the deadline
    if (std.mem.eql(u8, name, "max_execution_time")) {
        const seconds = std.fmt.parseInt(i64, std.mem.trim(u8, new_val, " \t\r\n"), 10) catch 0;
        ctx.vm.setExecutionLimit(seconds);
    }
    if (std.mem.eql(u8, name, "zend.enable_gc")) ctx.vm.syncGcEnabled();
    // OnUpdateErrorReporting
    if (std.mem.eql(u8, name, "error_reporting")) ctx.vm.error_reporting_level = ctx.vm.iniErrorReporting();
    // OnChangeCallback at run time: the setting replaces the callback
    // assert_options() set, and an empty one just drops it
    if (std.mem.eql(u8, name, "assert.callback")) {
        if (ctx.vm.ini_callbacks.fetchRemove("assert.callback")) |old| ctx.vm.releaseValue(old.value);
        if (new_val.len > 0) try ctx.vm.ini_callbacks.put(ctx.vm.allocator, "assert.callback", .{ .string = try Value.String.create(ctx.vm.allocator, new_val) });
    }
    if (std.mem.eql(u8, name, "precision") or std.mem.eql(u8, name, "serialize_precision")) ctx.vm.syncFloatPrecision();
    if (std.mem.eql(u8, name, "zend.exception_string_param_max_len")) ctx.vm.syncStringParamMaxLen();
    // php_internal_encoding_changed: mbstring follows these unless its own
    // settings or functions chose an encoding
    if (std.mem.eql(u8, name, "internal_encoding") or std.mem.eql(u8, name, "default_charset") or std.mem.eql(u8, name, "input_encoding") or std.mem.eql(u8, name, "output_encoding")) {
        const mb = @import("mbstring/globals.zig");
        _ = mb.get(ctx.vm) catch |err| {
            result.value.string.release();
            return err;
        };
        mb.internalEncodingChanged(ctx.vm, .{ .runtime = "ini_set" }) catch |err| {
            result.value.string.release();
            return err;
        };
    }
    return result;
}


pub const SUPPORTED_EXTENSIONS = [_][]const u8{
    "Core",      "standard",   "SPL",       "json",      "pcre",
    "PDO",       "pdo_sqlite", "pdo_mysql", "pdo_pgsql", "session",
    "mbstring",  "ctype",      "filter",    "hash",      "iconv",
    "tokenizer", "Reflection", "date",      "openssl",   "curl",
    "sodium",    "ldap",       "ftp",       "gd",        "gmp",
    "bcmath",    "libxml",     "dom",       "SimpleXML", "xml",
    "xmlreader", "xmlwriter",  "intl",      "fileinfo",  "Phar",
    "soap",      "zlib",       "posix",     "pcntl",     "random",
    "lexbor",    "uri",
};

fn native_extension_loaded(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const name = args[0].string.bytes();
    for (SUPPORTED_EXTENSIONS) |s| {
        if (std.ascii.eqlIgnoreCase(name, s)) return NativeResult.scalar(.{ .bool = true });
    }
    // also accept the historic "datetime" alias for "date"
    if (std.ascii.eqlIgnoreCase(name, "datetime")) return NativeResult.scalar(.{ .bool = true });
    return NativeResult.scalar(.{ .bool = @import("../extension.zig").isLoaded(name) });
}

fn native_get_loaded_extensions(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const arr = try ctx.createArray();
    // zend_extensions: zphp loads none (php lists Zend OPcache, Xdebug)
    if (args.len > 0 and args[0].isTruthy()) return NativeResult.borrowed(.{ .array = arr });
    for (SUPPORTED_EXTENSIONS) |s| try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(s) });
    for (@import("../extension.zig").loaded()) |ext| try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(ext.name) });
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_get_extension_funcs(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    // "zend" names the engine's own functions, extension Core
    const name = if (std.ascii.eqlIgnoreCase(args[0].string.bytes(), "zend")) "Core" else args[0].string.bytes();
    // the functions zphp has of the extension, by php's map of which
    // extension declares each; false for an extension that isn't loaded or
    // declares none
    const loaded = for (SUPPORTED_EXTENSIONS) |s| {
        if (std.ascii.eqlIgnoreCase(name, s)) break true;
    } else false;
    if (!loaded) return NativeResult.scalar(.{ .bool = false });
    const arr = try ctx.createArray();
    const extensions = @import("extensions_generated.zig");
    for (extensions.functions.keys(), extensions.functions.values()) |fname, owner| {
        if (!std.ascii.eqlIgnoreCase(owner, name)) continue;
        const canonical = ctx.vm.canonicalFunctionName(fname) orelse continue;
        try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(canonical) });
    }
    if (arr.entries.items.len == 0) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_get_included_files(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    var arr = try ctx.createArray();
    for (ctx.vm.ic.?.included.keys()) |path| {
        try arr.append(ctx.allocator, .{ .string = Value.String.borrowed(path) });
    }
    return NativeResult.borrowed(.{ .array = arr });
}

// register_tick_function: the callback and its arguments run on each tick
fn native_register_tick_function(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    const extra = try ctx.allocator.alloc(Value, args.len - 1);
    errdefer ctx.allocator.free(extra);
    @memcpy(extra, args[1..]);
    ctx.vm.tick_function_ids += 1;
    try ctx.vm.tick_functions.append(ctx.allocator, .{ .callable = args[0], .args = extra, .id = ctx.vm.tick_function_ids });
    VM.retainValue(args[0]);
    for (extra) |v| VM.retainValue(v);
    return NativeResult.scalar(.{ .bool = true });
}

// unregister_tick_function: the first registration of the same callable
// goes, unless it is running
fn native_unregister_tick_function(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.null);
    const list = &ctx.vm.tick_functions;
    // zend_fcc_equals: compared by what each resolves to, so a Closure made
    // from a callable matches the callable
    const spl_autoload = @import("spl_autoload.zig");
    const want = try spl_autoload.identity(ctx, args[0]);
    for (list.items, 0..) |entry, i| {
        const matches = if (want) |w| if (try spl_autoload.identity(ctx, entry.callable)) |have| spl_autoload.same(have, w) else false else sameCallable(entry.callable, args[0]);
        if (!matches) continue;
        if (entry.calling) {
            try ctx.vm.setPendingException("Error", "Registered tick function cannot be unregistered while it is being executed");
            return error.RuntimeError;
        }
        const removed = list.orderedRemove(i);
        ctx.vm.releaseValue(removed.callable);
        for (removed.args) |v| ctx.vm.releaseValue(v);
        ctx.allocator.free(removed.args);
        break;
    }
    return NativeResult.scalar(.null);
}

fn sameCallable(a: Value, b: Value) bool {
    return switch (a) {
        .string => |s| b == .string and std.ascii.eqlIgnoreCase(std.mem.trimStart(u8, s.bytes(), "\\"), std.mem.trimStart(u8, b.string.bytes(), "\\")),
        .object => |o| b == .object and b.object == o,
        .array => |arr| blk: {
            if (b != .array or arr.entries.items.len != 2 or b.array.entries.items.len != 2) break :blk false;
            break :blk sameCallable(arr.entries.items[0].value, b.array.entries.items[0].value) and sameCallable(arr.entries.items[1].value, b.array.entries.items[1].value);
        },
        else => false,
    };
}

// Z_PARAM_FUNC: the callback is resolved where it is registered (its
// self::, an inferred $this, the deprecations), and kept as what it
// resolved to for the call at shutdown
fn native_register_shutdown_function(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.null);
    // the callable parameter was checked, with its deprecations, before the call
    const callee = switch (try callables.resolveCallback(ctx.vm, args[0], .{ .deprecations = false })) {
        .failure => |failure| {
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            var reason: std.ArrayListUnmanaged(u8) = .empty;
            defer reason.deinit(ctx.allocator);
            try callables.writeReason(failure, &reason, ctx.allocator);
            const msg = try std.fmt.allocPrint(ctx.allocator, "register_shutdown_function(): Argument #1 ($callback) must be a valid callback, {s}", .{reason.items});
            defer ctx.allocator.free(msg);
            try ctx.vm.setPendingException("TypeError", msg);
            return error.RuntimeError;
        },
        .callee => |c| c,
    };
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    const callable: Value = switch (callee) {
        .function => |name| .{ .string = try Value.String.create(ctx.allocator, name) },
        .closure, .invoke => |obj| blk: {
            VM.retainValue(.{ .object = obj });
            break :blk .{ .object = obj };
        },
        .method => |m| try callablePair(ctx, .{ .object = m.object }, m.name),
        .static_method => |m| blk: {
            const sep = std.mem.indexOf(u8, m.registered, "::") orelse break :blk try callablePair(ctx, .{ .string = Value.String.borrowed(m.called_class) }, m.registered);
            break :blk try callablePair(ctx, .{ .string = Value.String.borrowed(m.called_class) }, m.registered[sep + 2 ..]);
        },
        .magic => |m| try callablePair(ctx, if (m.object) |o| Value{ .object = o } else Value{ .string = Value.String.borrowed(m.class) }, m.name),
        .engine => |e| try callablePair(ctx, e.target, e.name),
    };
    const extra = try ctx.allocator.alloc(Value, args.len - 1);
    errdefer ctx.allocator.free(extra);
    @memcpy(extra, args[1..]);
    try ctx.vm.shutdown_callbacks.append(ctx.allocator, .{ .callable = callable, .args = extra });
    for (extra) |v| VM.retainValue(v);
    return NativeResult.scalar(.null);
}

// [target, method] as a callable array the caller owns
fn callablePair(ctx: *NativeContext, target: Value, method: []const u8) RuntimeError!Value {
    const pair = try ctx.vm.allocArray();
    if (target == .string) {
        try pair.appendCopiedString(ctx.allocator, target.string.bytes());
    } else try pair.append(ctx.allocator, target);
    try pair.appendCopiedString(ctx.allocator, method);
    const v: Value = .{ .array = pair };
    VM.retainValue(v);
    return v;
}

fn native_memory_get_usage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const account = ctx.vm.memory orelse return NativeResult.scalar(.{ .int = 0 });
    const real = args.len > 0 and args[0].isTruthy();
    return NativeResult.scalar(.{ .int = @intCast(if (real) account.realUsage() else account.usage()) });
}

fn native_memory_get_peak_usage(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const peak = if (ctx.vm.memory) |m| m.peakUsage() else 0;
    const real = args.len > 0 and args[0].isTruthy();
    return NativeResult.scalar(.{ .int = @intCast(if (real) VM.realMemoryUsage(peak) else peak) });
}

fn native_memory_reset_peak_usage(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    if (ctx.vm.memory) |m| m.resetPeak();
    return NativeResult.scalar(.null);
}

// ini_set('memory_limit', ...): php's quantity diagnostics, and a limit below
// what is already in use is refused. false when refused
fn setMemoryLimit(ctx: *NativeContext, text: []const u8) RuntimeError!bool {
    const memory = @import("../runtime/memory.zig");
    const q = memory.parseQuantity(text);
    if (q.problem) |problem| {
        const trimmed = std.mem.trim(u8, text, " \t\n\r");
        const msg = switch (problem) {
            .no_digits => try std.fmt.allocPrint(ctx.allocator, "Invalid \"memory_limit\" setting. Invalid quantity \"{s}\": no valid leading digits, interpreting as \"0\" for backwards compatibility", .{trimmed}),
            .unknown_multiplier => |u| try std.fmt.allocPrint(ctx.allocator, "Invalid \"memory_limit\" setting. Invalid quantity \"{s}\": unknown multiplier \"{c}\", interpreting as \"{s}\" for backwards compatibility", .{ trimmed, u.multiplier, u.used }),
            .out_of_range => try std.fmt.allocPrint(ctx.allocator, "Invalid \"memory_limit\" setting. Invalid quantity \"{s}\": value is out of range, using overflow result for backwards compatibility", .{trimmed}),
        };
        defer ctx.allocator.free(msg);
        try ctx.vm.emitWarning(msg);
    }
    const account = ctx.vm.memory orelse return true;
    if (q.value >= 0) {
        const in_use = account.realUsage();
        if (@as(u64, @intCast(q.value)) < in_use) {
            const msg = try std.fmt.allocPrint(ctx.allocator, "Failed to set memory limit to {d} bytes (Current memory usage is {d} bytes)", .{ q.value, in_use });
            defer ctx.allocator.free(msg);
            try ctx.vm.emitWarning(msg);
            return false;
        }
        account.limit = @intCast(q.value);
    } else account.limit = 0;
    return true;
}

fn native_set_error_handler(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const prev = ctx.vm.user_error_handler orelse Value.null;
    // the running handler is pushed even when there is none (inside a
    // handler, where php has taken it off), so restore_error_handler
    // brings back exactly what was there
    try ctx.vm.error_handler_stack.append(ctx.allocator, .{ .handler = prev, .mask = ctx.vm.user_error_handler_mask });
    if (args.len > 0 and args[0] != .null) {
        VM.retainValue(args[0]);
        ctx.vm.user_error_handler = args[0];
    } else {
        ctx.vm.user_error_handler = null;
    }
    ctx.vm.user_error_handler_mask = if (args.len >= 2 and args[1] == .int) args[1].int else -1;
    return NativeResult.share(prev);
}

fn native_error_clear_last(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    ctx.vm.clearLastError();
    return NativeResult.scalar(.null);
}

fn native_set_exception_handler(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    // push onto stack so restore_exception_handler can pop later. PHP
    // exposes a real LIFO of installed handlers - code that inventories the
    // active handlers by repeatedly calling set then restore spins forever
    // without true pop semantics
    const prev = ctx.vm.user_exception_handler orelse Value.null;
    try ctx.vm.exception_handler_stack.append(ctx.allocator, ctx.vm.user_exception_handler);
    if (args.len > 0 and args[0] != .null) {
        VM.retainValue(args[0]);
        ctx.vm.user_exception_handler = args[0];
    } else {
        ctx.vm.user_exception_handler = null;
    }
    return NativeResult.share(prev);
}

fn native_get_error_handler(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.share(ctx.vm.user_error_handler orelse Value.null);
}

fn native_get_exception_handler(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.share(ctx.vm.user_exception_handler orelse Value.null);
}

fn native_eval(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.null);
    return NativeResult.transfer(try ctx.vm.evalSource(args[0].string.bytes()));
}

fn native_restore_exception_handler(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    if (ctx.vm.user_exception_handler) |h| ctx.vm.releaseValue(h);
    if (ctx.vm.exception_handler_stack.items.len > 0) {
        ctx.vm.user_exception_handler = ctx.vm.exception_handler_stack.pop().?;
    } else {
        ctx.vm.user_exception_handler = null;
    }
    return NativeResult.scalar(.{ .bool = true });
}

fn native_restore_error_handler(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    if (ctx.vm.user_error_handler) |h| ctx.vm.releaseValue(h);
    if (ctx.vm.error_handler_stack.items.len > 0) {
        const entry = ctx.vm.error_handler_stack.pop().?;
        ctx.vm.user_error_handler = if (entry.handler == .null) null else entry.handler;
        ctx.vm.user_error_handler_mask = entry.mask;
    } else {
        ctx.vm.user_error_handler = null;
        ctx.vm.user_error_handler_mask = -1;
    }
    return NativeResult.scalar(.{ .bool = true });
}

fn assertIni(ctx: *NativeContext, name: []const u8) bool {
    return iniBoolText(ctx.vm.ini_settings.get(name) orelse iniDefault(name) orelse "0");
}

// php's PHP_FUNCTION(assert) (ext/standard/assert.c). the compiler skips the
// call while zend.assertions isn't 1; a dynamic call checks it here
fn native_assert(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (!assertIni(ctx, "assert.active") or ctx.vm.assertionsMode() <= 0) return NativeResult.scalar(.{ .bool = true });
    if (args.len == 0 or args[0].isTruthy()) return NativeResult.scalar(.{ .bool = true });
    const description: ?[]const u8 = if (args.len >= 2 and args[1] == .string) args[1].string.bytes() else null;
    // a Throwable description is thrown as it is
    if (args.len >= 2 and args[1] == .object) {
        VM.retainValue(args[1]);
        ctx.vm.raise(args[1]);
        return error.RuntimeError;
    }
    // ASSERTG(callback), else the startup setting's ASSERTG(cb)
    const callback: ?Value = ctx.vm.ini_callbacks.get("assert.callback") orelse startupAssertCallback();
    if (callback) |cb| {
        const pos = ctx.vm.currentSourcePosition();
        var cb_args = [_]Value{ .{ .string = Value.String.borrowed(pos.file) }, .{ .int = @intCast(pos.line) }, .null, .null };
        if (description) |d| cb_args[3] = .{ .string = Value.String.borrowed(d) };
        // an exception the callback throws stays pending
        if (ctx.invokeCallable(cb, cb_args[0 .. if (description != null) @as(usize, 4) else 3])) |ret| {
            ctx.vm.releaseValue(ret);
        } else |err| if (err != error.RuntimeError) return err;
    }
    const bail = assertIni(ctx, "assert.bail");
    if (assertIni(ctx, "assert.exception")) {
        if (ctx.vm.pending_exception == null) try ctx.vm.setPendingException("AssertionError", description orelse "");
        return error.RuntimeError;
    } else if (assertIni(ctx, "assert.warning")) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "assert(): {s} failed", .{description orelse "Assertion"});
        defer ctx.allocator.free(msg);
        try ctx.vm.emitWarning(msg);
    }
    if (bail) {
        // an exception the callback threw is reported as a warning
        // (zend_exception_error with E_WARNING), then the script exits
        if (ctx.vm.takePending()) |exc| {
            defer ctx.vm.stackRelease(exc);
            if (exc == .object) {
                const text = try ctx.vm.objectToString(exc.object);
                if (ctx.vm.pending_exception != null) return error.RuntimeError;
                const file = exc.object.get("file");
                const line = exc.object.get("line");
                const msg = try std.fmt.allocPrint(ctx.allocator, "Uncaught {s}\n  thrown", .{text});
                defer ctx.allocator.free(msg);
                try ctx.vm.raiseErrorAt(2, msg, .{
                    .file = if (file == .string) file.string.bytes() else "Unknown",
                    .line = if (line == .int) line.int else 0,
                });
            }
        }
        if (ctx.vm.pending_exception == null) ctx.vm.exit_requested = true;
        return error.RuntimeError;
    }
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    return NativeResult.scalar(.{ .bool = false });
}

fn native_noop_true(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = true });
}

// ASSERTG(cb): the assert.callback the process started with
fn startupAssertCallback() ?Value {
    const text = @import("../ini_config.zig").get("assert.callback") orelse return null;
    if (text.len == 0) return null;
    return Value{ .string = Value.String.borrowed(text) };
}

// php's assert_options(): the old setting as an int (the callback as it
// was), and a new one set through the ini entry without its deprecation
fn native_assert_options(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    const opt = Value.toInt(args[0]);
    const key: []const u8 = switch (opt) {
        1 => "assert.active",
        2 => "assert.callback",
        3 => "assert.bail",
        4 => "assert.warning",
        5 => "assert.exception",
        else => {
            try ctx.vm.setPendingException("ValueError", "assert_options(): Argument #1 ($option) must be an ASSERT_* constant");
            return error.RuntimeError;
        },
    };

    if (opt == 2) {
        const prev: Value = ctx.vm.ini_callbacks.get("assert.callback") orelse startupAssertCallback() orelse .null;
        const result = NativeResult.share(prev);
        if (args.len >= 2) {
            if (ctx.vm.ini_callbacks.fetchRemove("assert.callback")) |old| ctx.vm.releaseValue(old.value);
            if (args[1] != .null) {
                VM.retainValue(args[1]);
                try ctx.vm.ini_callbacks.put(ctx.vm.allocator, "assert.callback", args[1]);
            }
        }
        return result;
    }
    const prev: i64 = if (assertIni(ctx, key)) 1 else 0;
    if (args.len >= 2) {
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        defer buf.deinit(ctx.allocator);
        try args[1].format(&buf, ctx.allocator);
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        _ = try ctx.vm.setIni(key, buf.items);
    }
    return NativeResult.scalar(.{ .int = prev });
}

fn native_noop_null(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.null);
}

fn native_noop_zero(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .int = 0 });
}

fn native_gc_enabled(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = ctx.vm.gc_enabled });
}

// php's gc_enable()/gc_disable() set zend.enable_gc
fn native_gc_disable(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    _ = try ctx.vm.setIni("zend.enable_gc", "0");
    ctx.vm.gc_enabled = false;
    return NativeResult.scalar(.null);
}

fn native_gc_enable(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    _ = try ctx.vm.setIni("zend.enable_gc", "1");
    ctx.vm.gc_enabled = true;
    return NativeResult.scalar(.null);
}

fn native_gc_collect_cycles(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const collected = ctx.vm.collectCycles();
    return NativeResult.scalar(.{ .int = @intCast(collected) });
}

fn native_noop_false(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.{ .bool = false });
}

// php's ini_get_all: the directives of one extension (or all of them),
// sorted by name, as their values or with global_value, local_value and
// access. a directive zphp has no value for is listed as null
// who may change a directive (ZEND_INI_USER 1, PERDIR 2, SYSTEM 4), as php
// registers it
pub fn iniAccess(name: []const u8) u8 {
    for (@import("extensions_generated.zig").ini) |entry| if (std.mem.eql(u8, entry[0], name)) return entry[2];
    return 7;
}

fn native_ini_get_all(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const ext: ?[]const u8 = if (args.len > 0 and args[0] == .string) args[0].string.bytes() else null;
    const details = args.len < 2 or args[1].isTruthy();
    if (ext) |name| {
        // the module registry is keyed by lowercased names, looked up as given
        const lower = for (name) |c| {
            if (std.ascii.isUpper(c)) break false;
        } else true;
        const known = lower and for (SUPPORTED_EXTENSIONS) |e| {
            if (std.ascii.eqlIgnoreCase(name, e)) break true;
        } else @import("../extension.zig").isLoaded(name);
        if (!known) {
            const msg = try std.fmt.allocPrint(ctx.allocator, "ini_get_all(): Extension \"{s}\" cannot be found", .{name});
            defer ctx.allocator.free(msg);
            try ctx.vm.emitWarning(msg);
            return NativeResult.scalar(.{ .bool = false });
        }
    }
    const generated = @import("extensions_generated.zig");
    var names: std.ArrayListUnmanaged([]const u8) = .empty;
    defer names.deinit(ctx.allocator);
    for (generated.ini) |entry| {
        if (ext) |name| if (!std.ascii.eqlIgnoreCase(entry[1], name)) continue;
        if (directiveMissingHere(entry[0])) continue;
        try names.append(ctx.allocator, entry[0]);
    }
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.lt);
    const ini_config = @import("../ini_config.zig");
    const result = try ctx.createArray();
    for (names.items) |name| {
        // a directive with no compiled-in default reads as null until set
        const builtin_text: ?[]const u8 = if (noBuiltinDefault(name)) null else iniDefault(name);
        const local_text: ?[]const u8 = ctx.vm.ini_settings.get(name) orelse ini_config.get(name) orelse builtin_text;
        const global_text: ?[]const u8 = ini_config.get(name) orelse builtin_text;
        const local: Value = if (local_text) |v| .{ .string = try Value.String.create(ctx.allocator, v) } else .null;
        defer if (local == .string) local.string.release();
        const key = PhpArray.Key{ .string = Value.String.borrowed(name) };
        if (!details) {
            try result.set(ctx.allocator, key, local);
            continue;
        }
        const global: Value = if (global_text) |v| .{ .string = try Value.String.create(ctx.allocator, v) } else .null;
        defer if (global == .string) global.string.release();
        const entry = try ctx.createArray();
        try entry.set(ctx.allocator, .{ .string = Value.String.borrowed("global_value") }, global);
        try entry.set(ctx.allocator, .{ .string = Value.String.borrowed("local_value") }, local);
        // php 8.6: the default the directive is built with, whatever the ini said
        const builtin: Value = if (builtin_text) |v| .{ .string = try Value.String.create(ctx.allocator, v) } else .null;
        defer if (builtin == .string) builtin.string.release();
        try entry.set(ctx.allocator, .{ .string = Value.String.borrowed("builtin_default_value") }, builtin);
        try entry.set(ctx.allocator, .{ .string = Value.String.borrowed("access") }, .{ .int = iniAccess(name) });
        try result.set(ctx.allocator, key, .{ .array = entry });
    }
    return NativeResult.borrowed(.{ .array = result });
}

fn native_ini_restore(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.null);
    const name = args[0].string.bytes();
    // a modified session setting goes back through its handler, which
    // may refuse it
    if (std.mem.startsWith(u8, name, "session.")) {
        if (!try @import("session.zig").iniRestore(ctx.vm, name)) {
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            return NativeResult.scalar(.null);
        }
    }
    try ctx.vm.restoreIni(name);
    // mbstring's handlers take the restored value
    if (std.mem.startsWith(u8, name, "mbstring.")) {
        const mb = @import("mbstring/globals.zig");
        _ = try mb.get(ctx.vm);
        _ = try mb.iniUpdate(ctx.vm, .{ .runtime = "ini_restore" }, name, mb.iniValue(ctx.vm, name) orelse mb.iniDefault(name));
    }
    if (std.mem.eql(u8, name, "memory_limit")) ctx.vm.applyConfiguredMemoryLimit(false);
    if (std.mem.eql(u8, name, "zend.enable_gc")) ctx.vm.syncGcEnabled();
    if (std.mem.eql(u8, name, "error_reporting")) ctx.vm.error_reporting_level = ctx.vm.iniErrorReporting();
    // OnChangeCallback at run time: the setting replaces the callback
    // assert_options() set, and an empty one just drops it
    if (std.mem.eql(u8, name, "assert.callback")) {
        const new_val = ctx.vm.ini_settings.get(name) orelse "";
        if (ctx.vm.ini_callbacks.fetchRemove("assert.callback")) |old| ctx.vm.releaseValue(old.value);
        if (new_val.len > 0) try ctx.vm.ini_callbacks.put(ctx.vm.allocator, "assert.callback", .{ .string = try Value.String.create(ctx.vm.allocator, new_val) });
    }
    if (std.mem.eql(u8, name, "precision") or std.mem.eql(u8, name, "serialize_precision")) ctx.vm.syncFloatPrecision();
    if (std.mem.eql(u8, name, "zend.exception_string_param_max_len")) ctx.vm.syncStringParamMaxLen();
    return NativeResult.scalar(.null);
}

fn native_opcache_get_status(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const arr = try ctx.createArray();
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("opcache_enabled") }, .{ .bool = false });
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_opcache_get_configuration(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const arr = try ctx.createArray();
    const directives = try ctx.createArray();
    try directives.set(ctx.allocator, .{ .string = Value.String.borrowed("opcache.enable") }, .{ .bool = false });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("directives") }, .{ .array = directives });
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_gc_status(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    // PHP 8.3+ adds several GC introspection keys (application_time,
    // collector_time, etc.). emit the full key set so callers that read
    // them via array access don't see undefined-index notices
    const arr = try ctx.createArray();
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("running") }, .{ .bool = ctx.vm.gc_active });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("protected") }, .{ .bool = false });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("full") }, .{ .bool = false });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("runs") }, .{ .int = @intCast(ctx.vm.gc_runs) });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("collected") }, .{ .int = @intCast(ctx.vm.gc_collected) });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("threshold") }, .{ .int = @intCast(ctx.vm.gc_threshold) });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("buffer_size") }, .{ .int = 16384 });
    // generators and fibers are objects to php
    const roots = ctx.vm.cycle_candidates.items.len + ctx.vm.cycle_array_candidates.items.len + ctx.vm.cycle_gen_candidates.items.len + ctx.vm.cycle_fiber_candidates.items.len;
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("roots") }, .{ .int = @intCast(roots) });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("application_time") }, .{ .float = 0 });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("collector_time") }, .{ .float = 0 });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("destructor_time") }, .{ .float = 0 });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("free_time") }, .{ .float = 0 });
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_getmxrr(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    // empty MX array, return false (no records found) - matches PHP behavior
    // when MX query fails. tools that branch on this still work.
    _ = try @import("string_ports.zig").Args.init(ctx, ctx.call_name orelse "getmxrr", args).path(0, "hostname");
    return NativeResult.scalar(.{ .bool = false });
}

fn native_spl_classes(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const arr = try ctx.createArray();
    const names = [_][]const u8{
        "AppendIterator",                  "ArrayIterator",              "ArrayObject",              "BadFunctionCallException",
        "BadMethodCallException",          "CachingIterator",            "CallbackFilterIterator",   "DirectoryIterator",
        "DomainException",                 "EmptyIterator",              "FilesystemIterator",       "FilterIterator",
        "GlobIterator",                    "InfiniteIterator",           "InvalidArgumentException", "IteratorIterator",
        "LengthException",                 "LimitIterator",              "LogicException",           "MultipleIterator",
        "NoRewindIterator",                "OuterIterator",              "OutOfBoundsException",     "OutOfRangeException",
        "OverflowException",               "ParentIterator",             "RangeException",           "RecursiveArrayIterator",
        "RecursiveCallbackFilterIterator", "RecursiveDirectoryIterator", "RecursiveFilterIterator",  "RecursiveIterator",
        "RecursiveIteratorIterator",       "RecursiveRegexIterator",     "RecursiveTreeIterator",    "RegexIterator",
        "RuntimeException",                "SeekableIterator",           "SplDoublyLinkedList",      "SplFileInfo",
        "SplFileObject",                   "SplFixedArray",              "SplHeap",                  "SplMinHeap",
        "SplMaxHeap",                      "SplObjectStorage",           "SplPriorityQueue",         "SplQueue",
        "SplStack",                        "SplTempFileObject",          "UnderflowException",       "UnexpectedValueException",
    };
    for (names) |n| try arr.set(ctx.allocator, .{ .string = Value.String.borrowed(n) }, .{ .string = Value.String.borrowed(n) });
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_iconv_mime_decode(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    // best-effort: return the input as-is, ignoring mime encoding
    if (args.len == 0 or args[0] != .string) return NativeResult.literal("");
    return NativeResult.share(args[0]);
}

fn native_iconv_mime_decode_headers(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.borrowed(.{ .array = try ctx.createArray() });
    return NativeResult.borrowed(.{ .array = try ctx.createArray() });
}

fn native_iconv_mime_encode(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    // best-effort: emit "Header: value" unencoded
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.share(args[1]);
}

fn native_get_include_path(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.copyString(ctx.allocator, includes.includePath(ctx.vm));
}

fn native_set_include_path(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    defer buf.deinit(ctx.allocator);
    try args[0].format(&buf, ctx.allocator);
    if (buf.items.len == 0) return NativeResult.scalar(.{ .bool = false });
    const previous = try NativeResult.copyString(ctx.allocator, includes.includePath(ctx.vm));
    _ = try ctx.vm.setIni("include_path", buf.items);
    return previous;
}

// php's error_reporting(): EG(error_reporting), which inside @ has only the
// fatal errors left (an error handler reads it to tell); a new level is the
// ini value too
fn native_error_reporting(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const prev = ctx.vm.error_reporting_level;
    if (args.len > 0 and args[0] != .null) {
        const level = Value.toInt(args[0]);
        if (level != prev) {
            var buf: [24]u8 = undefined;
            _ = try ctx.vm.setIni("error_reporting", std.fmt.bufPrint(&buf, "{d}", .{level}) catch unreachable);
            ctx.vm.error_reporting_level = level;
        }
    }
    return NativeResult.scalar(.{ .int = prev });
}

// runtime helper emitted by the compiler for match-without-default:
// zend_match_unhandled_error's message. a scalar or enum case as
// smart_str_append_zval writes it (strings cut at
// zend.exception_string_param_max_len), anything else, or everything under
// zend.exception_ignore_args, by its type
fn native_match_unhandled_msg(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const v = if (args.len > 0) args[0] else Value{ .null = {} };
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    try buf.appendSlice(ctx.allocator, "Unhandled match case ");
    const ignore_args = if (ctx.vm.ini_settings.get("zend.exception_ignore_args")) |set| iniBoolText(set) else false;
    const max_len: usize = if (ctx.vm.ini_settings.get("zend.exception_string_param_max_len")) |set| @intCast(@max(0, std.fmt.parseInt(i64, std.mem.trim(u8, set, " "), 10) catch 15)) else 15;
    const by_type = ignore_args or (v == .string and max_len == 0) or switch (v) {
        .null, .undef, .bool, .int, .float, .string => false,
        .object => |o| !o.enum_case,
        else => true,
    };
    if (by_type) {
        try buf.appendSlice(ctx.allocator, "of type ");
        try buf.appendSlice(ctx.allocator, switch (v) {
            .null, .undef => "null",
            .bool => "bool",
            .object => |o| o.class_name,
            .generator => "Generator",
            .fiber => "Fiber",
            else => v.typeName(),
        });
    } else switch (v) {
        .object => |o| {
            const name = o.get("name");
            try buf.print(ctx.allocator, "{s}::{s}", .{ o.class_name, if (name == .string) name.string.bytes() else "" });
        },
        .string => |str| {
            const bytes = str.bytes();
            try buf.append(ctx.allocator, '\'');
            error_format.writeEscaped(&buf, ctx.allocator, bytes[0..@min(bytes.len, max_len)]);
            try buf.appendSlice(ctx.allocator, if (bytes.len > max_len) "...'" else "'");
        },
        else => error_format.writeTraceArg(&buf, ctx.allocator, v),
    }
    const owned = try buf.toOwnedSlice(ctx.allocator);
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, owned));
}

fn native_error_log(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const message = args[0].string.bytes();
    const msg_type: i64 = if (args.len >= 2) Value.toInt(args[1]) else 0;
    // Z_PARAM_PATH_STR_OR_NULL
    if (args.len >= 3 and args[2] == .string and std.mem.indexOfScalar(u8, args[2].string.bytes(), 0) != null) {
        try ctx.vm.setPendingException("ValueError", "error_log(): Argument #3 ($destination) must not contain any null bytes");
        return error.RuntimeError;
    }
    switch (msg_type) {
        1 => {
            // _php_error_log: mailed to the destination, which must be given
            if (args.len < 3 or args[2] != .string) return NativeResult.scalar(.{ .bool = false });
            const headers: ?[]const u8 = if (args.len >= 4 and args[3] == .string and args[3].string.bytes().len > 0) args[3].string.bytes() else null;
            return NativeResult.scalar(.{ .bool = try @import("mail.zig").phpMail(ctx, args[2].string.bytes(), "PHP error_log message", message, headers, null) });
        },
        2 => {
            try ctx.vm.setPendingException("ValueError", "TCP/IP option is not available for error logging");
            return error.RuntimeError;
        },
        3 => {
            // append to the file named by arg #3; php_stream_open_wrapper
            // refuses no path at all
            if (args.len < 3 or args[2] == .null or (args[2] == .string and args[2].string.bytes().len == 0)) {
                try ctx.vm.setPendingException("ValueError", "Path must not be empty");
                return error.RuntimeError;
            }
            if (args[2] != .string) return NativeResult.scalar(.{ .bool = false });
            var path_buf: [std.fs.max_path_bytes]u8 = undefined;
            const path = paths.streamPath(&path_buf, args[2].string.bytes());
            if (open_basedir.setting(ctx.vm) != null and !paths.hasScheme(path) and !try open_basedir.allows(ctx.vm, "error_log", path)) {
                const msg = try std.fmt.allocPrint(ctx.allocator, "error_log(): Failed to open stream: Operation not permitted", .{});
                defer ctx.allocator.free(msg);
                try ctx.vm.emitWarning(msg);
                return NativeResult.scalar(.{ .bool = false });
            }
            bundle.prepareWrite(path, .edit);
            const f = std.Io.Dir.cwd().createFile(platform.io, path, .{ .truncate = false }) catch return NativeResult.scalar(.{ .bool = false });
            defer f.close(platform.io);
            platform.seekFromEnd(f, 0) catch {};
            platform.writeAll(f, message) catch return NativeResult.scalar(.{ .bool = false });
            return NativeResult.scalar(.{ .bool = true });
        },
        else => {
            // type 0 (system logger) / 4 (SAPI) - PHP's CLI SAPI writes to
            // stderr with a trailing newline. flush buffered stdout first so
            // the merged stream order matches PHP's unbuffered CLI stdout
            const vm = ctx.vm;
            vm.flushOutputToStdout();
            const line = try std.fmt.allocPrint(ctx.allocator, "{s}\n", .{message});
            defer ctx.allocator.free(line);
            vm.writeLog(line);
            return NativeResult.scalar(.{ .bool = true });
        },
    }
}

fn native_trigger_error(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const level: i64 = if (args.len >= 2) Value.toInt(args[1]) else 1024;
    switch (level) {
        256, 512, 1024, 16384 => {},
        else => {
            try ctx.vm.setPendingException("ValueError", "trigger_error(): Argument #2 ($error_level) must be one of E_USER_ERROR, E_USER_WARNING, E_USER_NOTICE, or E_USER_DEPRECATED");
            return error.RuntimeError;
        },
    }
    if (level == 256) try ctx.vm.raiseError(8192, "Passing E_USER_ERROR to trigger_error() is deprecated since 8.4, throw an exception or call exit with a string message instead");
    try ctx.vm.raiseMessageAt(level, args[0].string.bytes(), ctx.vm.currentSourcePosition());
    return NativeResult.scalar(.{ .bool = true });
}

fn native_error_get_last(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    if (ctx.vm.last_error_type == 0) return NativeResult.scalar(.null);
    var arr = try ctx.createArray();
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("type") }, .{ .int = ctx.vm.last_error_type });
    const message = try Value.String.create(ctx.allocator, ctx.vm.last_error_message);
    defer message.release();
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("message") }, .{ .string = message });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("file") }, .{ .string = Value.String.borrowed(ctx.vm.last_error_file) });
    try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("line") }, .{ .int = ctx.vm.last_error_line });
    if (ctx.vm.last_fatal_trace == .array) try arr.set(ctx.allocator, .{ .string = Value.String.borrowed("trace") }, ctx.vm.last_fatal_trace);
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_class_alias(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 2 or args[0] != .string or args[1] != .string) return NativeResult.scalar(.{ .bool = false });
    const written = args[0].string.bytes();
    const original = if (written.len > 0 and written[0] == '\\') written[1..] else written;
    const alias = args[1].string.bytes();
    const autoload = if (args.len >= 3) args[2].isTruthy() else true;
    {
        // zend_register_class_alias_ex: a reserved alias is a compile error
        const bare = if (alias.len > 0 and alias[0] == '\\') alias[1..] else alias;
        const unqualified = if (std.mem.lastIndexOfScalar(u8, bare, '\\')) |i| bare[i + 1 ..] else bare;
        if (@import("../pipeline/compiler_class.zig").isReservedClassName(bare) or
            std.ascii.eqlIgnoreCase(unqualified, "array") or std.ascii.eqlIgnoreCase(unqualified, "callable"))
        {
            const lower = try std.ascii.allocLowerString(ctx.allocator, bare);
            defer ctx.allocator.free(lower);
            const msg = try std.fmt.allocPrint(ctx.allocator, "Cannot use \"{s}\" as a class alias as it is reserved", .{lower});
            defer ctx.allocator.free(msg);
            return ctx.vm.raiseFatal(msg);
        }
        // checked on the lowercased name, as zend_register_class_alias_ex does
        if (unqualified.len <= 3) {
            var lower_buf: [3]u8 = undefined;
            const lower = std.ascii.lowerString(&lower_buf, unqualified);
            if (std.mem.eql(u8, lower, "_")) {
                try ctx.vm.raiseError(8192, "Using \"_\" as a class alias is deprecated since 8.4");
            } else if (std.mem.eql(u8, lower, "let")) {
                try ctx.vm.raiseError(8192, "Using \"let\" as a class alias is deprecated since 8.6");
            } else if (std.mem.eql(u8, lower, "is")) {
                try ctx.vm.raiseError(8192, "Using \"is\" as a class alias is deprecated since 8.6");
            }
        }
    }
    const vm = ctx.vm;
    if (autoload and !vm.classes.contains(original) and !vm.interfaces.contains(original) and !vm.traits.contains(original)) {
        try vm.tryAutoload(original);
    }
    const in_classes = vm.classes.getKey(original);
    const in_interfaces = vm.interfaces.getKey(original);
    const in_traits = vm.traits.getKey(original);
    const declared = in_classes orelse in_interfaces orelse in_traits orelse {
        const msg = try std.fmt.allocPrint(ctx.allocator, "Class \"{s}\" not found", .{written});
        defer ctx.allocator.free(msg);
        try vm.emitWarning(msg);
        return NativeResult.scalar(.{ .bool = false });
    };
    // zend_register_class_alias_ex: the alias names the class entry itself
    const bare_alias = if (alias.len > 0 and alias[0] == '\\') alias[1..] else alias;
    const taken = vm.classes.contains(bare_alias) or vm.interfaces.contains(bare_alias) or vm.traits.contains(bare_alias);
    if (if (taken) try vm.redeclarationMessageAs(declared, alias) else null) |msg| {
        defer ctx.allocator.free(msg);
        try vm.emitWarning(msg);
        return NativeResult.scalar(.{ .bool = false });
    }
    const kept = try vm.internName(bare_alias);
    if (in_classes) |name| try vm.classes.putAlias(vm.allocator, kept, name);
    if (in_interfaces) |name| try vm.interfaces.putAlias(vm.allocator, kept, name);
    if (in_traits) |name| try vm.traits.putAlias(vm.allocator, kept, name);
    return NativeResult.scalar(.{ .bool = true });
}

// a parameter's current value (php reads the CV, so a parameter the function
// changed shows its new value); an unset one is null
fn getFrameParamValue(frame: anytype, slot_names: []const []const u8, param: []const u8) Value {
    if (frame.ref_slots.get(param)) |cell| return if (cell.* == .undef) .null else cell.*;
    for (slot_names, 0..) |sn, i| {
        if (std.mem.eql(u8, sn, param)) {
            if (i < frame.locals.len) return if (frame.locals[i] == .undef) .null else frame.locals[i];
            break;
        }
    }
    const v = frame.vars.get(param) orelse return .null;
    return if (v == .undef) .null else v;
}

// php's ZEND_CALL_CODE check: the arguments functions need a function frame
fn requireFunctionFrame(ctx: *NativeContext, comptime msg: []const u8) RuntimeError!*const @import("../pipeline/bytecode.zig").ObjFunction {
    if (ctx.vm.currentFrame().func) |func| return func;
    try ctx.vm.setPendingException("Error", msg);
    return error.RuntimeError;
}

fn native_func_get_args(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const declared = try requireFunctionFrame(ctx, "func_get_args() cannot be called from the global scope");
    const arr = try ctx.createArray();

    // a resumed generator's frame has no saved arguments: its parameters
    // hold them
    const in_generator = ctx.vm.currentFrame().generator != null;
    if (if (in_generator) null else ctx.vm.getFrameArgs()) |saved_args| {
        // declared parameters as they are now, the extra ones as passed
        const frame = ctx.vm.currentFrame();
        const fixed: usize = if (declared.is_variadic) declared.arity - 1 else declared.arity;
        for (saved_args, 0..) |val, i| {
            try arr.append(ctx.allocator, if (i < fixed and i < declared.params.len) getFrameParamValue(frame, declared.slot_names, declared.params[i]) else val);
        }
        return NativeResult.borrowed(.{ .array = arr });
    }

    const frame = ctx.vm.currentFrame();
    const func = frame.func orelse return NativeResult.borrowed(.{ .array = arr });
    const slot_names = func.slot_names;
    const actual_ac: usize = if (in_generator) func.arity else if (ctx.vm.getFrameArgCount()) |ac| ac else func.arity;

    if (func.is_variadic) {
        const fixed: usize = func.arity - 1;
        for (0..@min(actual_ac, fixed)) |i| {
            const val = getFrameParamValue(frame, slot_names, func.params[i]);
            try arr.append(ctx.allocator, val);
        }
        const variadic_val = getFrameParamValue(frame, slot_names, func.params[fixed]);
        if (variadic_val == .array) {
            for (variadic_val.array.entries.items) |entry| {
                try arr.append(ctx.allocator, entry.value);
            }
        }
    } else {
        for (0..@min(actual_ac, func.arity)) |i| {
            const val = getFrameParamValue(frame, slot_names, func.params[i]);
            try arr.append(ctx.allocator, val);
        }
        if (frame.generator) |gen| for (gen.extra_args.items) |extra| try arr.append(ctx.allocator, extra);
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_func_num_args(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const frame = ctx.vm.currentFrame();
    const func = try requireFunctionFrame(ctx, "func_num_args() must be called from a function context");

    if (ctx.vm.getFrameArgCount()) |ac| return NativeResult.scalar(.{ .int = @intCast(ac) });

    if (func.is_variadic) {
        const fixed: usize = func.arity - 1;
        var total: i64 = @intCast(fixed);
        const slot_names = func.slot_names;
        const variadic_val = getFrameParamValue(frame, slot_names, func.params[fixed]);
        if (variadic_val == .array) {
            total += variadic_val.array.length();
        }
        return NativeResult.scalar(.{ .int = total });
    }
    return NativeResult.scalar(.{ .int = @intCast(func.arity) });
}

fn native_func_get_arg(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const idx = try (@import("html.zig").Params{ .ctx = ctx, .func = "func_get_arg", .args = args }).int(0, "position", 0);
    if (idx < 0) {
        try ctx.vm.setPendingException("ValueError", "func_get_arg(): Argument #1 ($position) must be greater than or equal to 0");
        return error.RuntimeError;
    }
    const declared = try requireFunctionFrame(ctx, "func_get_arg() cannot be called from the global scope");
    const index: usize = @intCast(idx);
    const passed: usize = if (ctx.vm.getFrameArgCount()) |ac| ac else declared.arity;
    if (index >= passed) {
        try ctx.vm.setPendingException("ValueError", "func_get_arg(): Argument #1 ($position) must be less than the number of the arguments passed to the currently executed function");
        return error.RuntimeError;
    }

    if (ctx.vm.getFrameArgs()) |saved_args| {
        const fixed: usize = if (declared.is_variadic) declared.arity - 1 else declared.arity;
        if (index < fixed and index < declared.params.len) return NativeResult.share(getFrameParamValue(ctx.vm.currentFrame(), declared.slot_names, declared.params[index]));
        if (index < saved_args.len) return NativeResult.share(saved_args[index]);
        return NativeResult.scalar(.null);
    }

    const frame = ctx.vm.currentFrame();
    const func = frame.func orelse return NativeResult.scalar(.{ .bool = false });
    const slot_names = func.slot_names;

    if (func.is_variadic) {
        const fixed: usize = func.arity - 1;
        if (index < fixed) {
            return NativeResult.share(getFrameParamValue(frame, slot_names, func.params[index]));
        }
        const variadic_val = getFrameParamValue(frame, slot_names, func.params[fixed]);
        if (variadic_val == .array) {
            const vi: i64 = @intCast(index - fixed);
            const result = variadic_val.array.get(.{ .int = vi });
            if (result != .null) return NativeResult.share(result);
        }
        return NativeResult.scalar(.{ .bool = false });
    }

    if (index >= func.arity) return NativeResult.scalar(.{ .bool = false });
    return NativeResult.share(getFrameParamValue(frame, slot_names, func.params[index]));
}

fn native_interface_exists(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const raw = args[0].string.bytes();
    const name = if (raw.len > 0 and raw[0] == '\\') raw[1..] else raw;
    if (ctx.vm.interfaces.contains(name)) return NativeResult.scalar(.{ .bool = true });
    const autoload = if (args.len > 1 and args[1] == .bool) args[1].bool else true;
    if (autoload) {
        try ctx.vm.tryAutoload(name);
        return NativeResult.scalar(.{ .bool = ctx.vm.interfaces.contains(name) });
    }
    return NativeResult.scalar(.{ .bool = false });
}

fn native_enum_exists(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const name = args[0].string.bytes();
    if (ctx.vm.classes.get(name)) |cls| {
        if (cls.is_enum) return NativeResult.scalar(.{ .bool = true });
    }
    const autoload = if (args.len > 1 and args[1] == .bool) args[1].bool else true;
    if (autoload) {
        try ctx.vm.tryAutoload(name);
        if (ctx.vm.classes.get(name)) |cls| {
            return NativeResult.scalar(.{ .bool = cls.is_enum });
        }
    }
    return NativeResult.scalar(.{ .bool = false });
}

fn native_filter_id(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .string) return NativeResult.scalar(.{ .bool = false });
    const name = args[0].string.bytes();
    // PHP's filter_id maps a filter name to its numeric ID (matches the
    // FILTER_VALIDATE_*/FILTER_SANITIZE_* / FILTER_DEFAULT constants)
    const Pair = struct { name: []const u8, id: i64 };
    const filters = [_]Pair{
        .{ .name = "int", .id = 257 },
        .{ .name = "boolean", .id = 258 },
        .{ .name = "float", .id = 259 },
        .{ .name = "validate_regexp", .id = 272 },
        .{ .name = "validate_domain", .id = 277 },
        .{ .name = "validate_url", .id = 273 },
        .{ .name = "validate_email", .id = 274 },
        .{ .name = "validate_ip", .id = 275 },
        .{ .name = "validate_mac", .id = 276 },
        .{ .name = "string", .id = 262 },
        .{ .name = "stripped", .id = 513 },
        .{ .name = "encoded", .id = 514 },
        .{ .name = "special_chars", .id = 515 },
        .{ .name = "full_special_chars", .id = 522 },
        .{ .name = "unsafe_raw", .id = 516 },
        .{ .name = "email", .id = 517 },
        .{ .name = "url", .id = 518 },
        .{ .name = "number_int", .id = 519 },
        .{ .name = "number_float", .id = 520 },
        .{ .name = "add_slashes", .id = 523 },
        .{ .name = "unsafe_html", .id = 521 },
        .{ .name = "callback", .id = 1024 },
    };
    for (filters) |f| if (std.mem.eql(u8, f.name, name)) return NativeResult.scalar(.{ .int = f.id });
    return NativeResult.scalar(.{ .bool = false });
}

fn native_filter_list(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const arr = try ctx.createArray();
    const names = [_][]const u8{
        "int",          "boolean",        "float",         "validate_regexp",    "validate_domain",
        "validate_url", "validate_email", "validate_ip",   "validate_mac",       "string",
        "stripped",     "encoded",        "special_chars", "full_special_chars", "unsafe_raw",
        "email",        "url",            "number_int",    "number_float",       "add_slashes",
        "callback",
    };
    var i: usize = 0;
    while (i < names.len) : (i += 1) {
        try arr.set(ctx.allocator, .{ .int = @intCast(i) }, .{ .string = Value.String.borrowed(names[i]) });
    }
    return NativeResult.borrowed(.{ .array = arr });
}

fn native_filter_has_var(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    // filter_has_var inspects INPUT_* superglobals which zphp populates per
    // request. for the CLI / generic context, returning false is the safest
    // PHP-compatible answer
    return NativeResult.scalar(.{ .bool = false });
}

fn native_filter_input(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    // CLI / no-request context: no INPUT_* values to read, return null
    return NativeResult.scalar(.null);
}

fn native_filter_input_array(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.null);
}

fn native_filter_var_array(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1 or args[0] != .array) return NativeResult.scalar(.{ .bool = false });
    const data = args[0].array;
    const result = try ctx.createArray();
    if (args.len < 2 or args[1] != .array) {
        for (data.entries.items) |entry| try result.set(ctx.allocator, entry.key, entry.value);
        return NativeResult.borrowed(.{ .array = result });
    }
    const rules = args[1].array;
    for (rules.entries.items) |rule_entry| {
        const key = rule_entry.key;
        const data_v = data.get(key);
        const sub_args = [_]Value{ data_v, rule_entry.value };
        const filtered = try native_filter_var(ctx, &sub_args);
        defer if (filtered.value == .string) filtered.value.string.release();
        try result.set(ctx.allocator, key, filtered.value);
    }
    return NativeResult.borrowed(.{ .array = result });
}

// validates the integer part of a thousands-separated number: an optional
// sign, then \d{1,3}(,\d{3})* - and no ',' anywhere after the decimal point
fn validThousandGrouping(s: []const u8) bool {
    var i: usize = 0;
    if (i < s.len and (s[i] == '+' or s[i] == '-')) i += 1;
    var int_end = i;
    while (int_end < s.len and s[int_end] != '.' and s[int_end] != 'e' and s[int_end] != 'E') int_end += 1;
    const int_part = s[i..int_end];
    if (int_part.len == 0) return false;
    var first = true;
    var it = std.mem.splitScalar(u8, int_part, ',');
    while (it.next()) |group| {
        if (group.len == 0) return false;
        for (group) |c| if (!std.ascii.isDigit(c)) return false;
        if (first) {
            if (group.len > 3) return false;
            first = false;
        } else {
            if (group.len != 3) return false;
        }
    }
    if (int_end < s.len) {
        for (s[int_end..]) |c| if (c == ',') return false;
    }
    return true;
}

fn native_filter_var(_ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len < 1) return NativeResult.scalar(.{ .bool = false });
    const value = args[0];

    if (args.len < 2) return NativeResult.share(value);

    const filter = if (args[1] == .int) args[1].int else return NativeResult.scalar(.{ .bool = false });
    const flags: i64 = if (args.len > 2 and args[2] == .int) args[2].int else 0;

    // resolve options array if 3rd arg is array: ["options" => [...], "flags" => ...]
    var opts_arr: ?*PhpArray = null;
    var opt_flags: i64 = 0;
    var default_val: ?Value = null;
    if (args.len > 2 and args[2] == .array) {
        const top = args[2].array;
        const fl = top.get(.{ .string = Value.String.borrowed("flags") });
        if (fl == .int) opt_flags = fl.int;
        const o = top.get(.{ .string = Value.String.borrowed("options") });
        if (o == .array) {
            opts_arr = o.array;
            const dv = o.array.get(.{ .string = Value.String.borrowed("default") });
            if (dv != .null) default_val = dv;
        }
    }
    const eff_flags = flags | opt_flags;
    const fail_default = default_val orelse Value{ .bool = false };

    // FILTER_REQUIRE_ARRAY (0x1000000): input must be an array; apply filter
    // to each element and return an array. FILTER_FORCE_ARRAY (0x2000000):
    // wrap scalar in single-element array, then apply per-element
    const require_array = (eff_flags & 0x01000000) != 0; // FILTER_REQUIRE_ARRAY
    const force_array = (eff_flags & 0x04000000) != 0; // FILTER_FORCE_ARRAY
    if (require_array or force_array) {
        if (value != .array) {
            if (require_array) return NativeResult.share(fail_default);
            // force_array wraps scalar
            const out = try _ctx.createArray();
            const single_flags = eff_flags & ~@as(i64, 0x05000000);
            const sub_args = [_]Value{ value, args[1], .{ .int = single_flags } };
            const filtered = try native_filter_var(_ctx, &sub_args);
            defer if (filtered.value == .string) filtered.value.string.release();
            try out.append(_ctx.allocator, filtered.value);
            return NativeResult.borrowed(.{ .array = out });
        }
        const out = try _ctx.createArray();
        const single_flags = eff_flags & ~@as(i64, 0x05000000);
        for (value.array.entries.items) |e| {
            const sub_args = [_]Value{ e.value, args[1], .{ .int = single_flags } };
            const filtered = try native_filter_var(_ctx, &sub_args);
            defer if (filtered.value == .string) filtered.value.string.release();
            try out.set(_ctx.allocator, switch (e.key) {
                .int => |i| .{ .int = i },
                .string => |s| .{ .string = s },
            }, filtered.value);
        }
        return NativeResult.borrowed(.{ .array = out });
    }

    switch (filter) {
        275 => { // FILTER_VALIDATE_IP
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            const ipv4_only = (flags & 1048576) != 0;
            const ipv6_only = (flags & 2097152) != 0;
            const no_priv = (flags & 8388608) != 0;
            const no_res = (flags & 4194304) != 0;
            if (!ipv6_only and isValidIPv4(s)) {
                if (no_priv and isPrivateIPv4(s)) return NativeResult.scalar(.{ .bool = false });
                if (no_res and isReservedIPv4(s)) return NativeResult.scalar(.{ .bool = false });
                return NativeResult.share(value);
            }
            if (ipv4_only) return NativeResult.scalar(.{ .bool = false });
            if (!ipv4_only and isValidIPv6(s)) return NativeResult.share(value);
            return NativeResult.scalar(.{ .bool = false });
        },
        274 => { // FILTER_VALIDATE_EMAIL
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            if (std.mem.indexOf(u8, s, "@")) |at| {
                if (at > 0 and at < s.len - 1 and std.mem.indexOf(u8, s[at + 1 ..], ".") != null) return NativeResult.share(value);
            }
            return NativeResult.scalar(.{ .bool = false });
        },
        273 => { // FILTER_VALIDATE_URL
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            if (std.mem.startsWith(u8, s, "http://") or std.mem.startsWith(u8, s, "https://") or std.mem.startsWith(u8, s, "ftp://")) return NativeResult.share(value);
            return NativeResult.scalar(.{ .bool = false });
        },
        257 => { // FILTER_VALIDATE_INT
            const allow_octal = (eff_flags & 1) != 0; // FILTER_FLAG_ALLOW_OCTAL
            const allow_hex = (eff_flags & 2) != 0; // FILTER_FLAG_ALLOW_HEX
            var str_buf = std.ArrayListUnmanaged(u8).empty;
            defer str_buf.deinit(_ctx.allocator);
            const n: i64 = blk: {
                if (value == .int) break :blk value.int;
                // PHP stringifies a non-string scalar then applies the string
                // filter: true->"1"->1, false->""->fail, 3.0->"3"->3, 3.7->fail
                const s: []const u8 = if (value == .string) value.string.bytes() else sblk: {
                    if (value == .bool or value == .float) {
                        value.format(&str_buf, _ctx.allocator) catch return NativeResult.share(fail_default);
                        break :sblk str_buf.items;
                    }
                    return NativeResult.share(fail_default);
                };
                const trimmed = std.mem.trim(u8, s, " \t\n\r");
                if (trimmed.len == 0) return NativeResult.share(fail_default);
                // optional sign
                var rest = trimmed;
                var sign: i64 = 1;
                if (rest[0] == '+') {
                    rest = rest[1..];
                } else if (rest[0] == '-') {
                    sign = -1;
                    rest = rest[1..];
                }
                if (rest.len == 0) return NativeResult.share(fail_default);
                // hex with ALLOW_HEX
                if (allow_hex and rest.len > 2 and rest[0] == '0' and (rest[1] == 'x' or rest[1] == 'X')) {
                    const v = std.fmt.parseInt(i64, rest[2..], 16) catch return NativeResult.share(fail_default);
                    break :blk sign * v;
                }
                // octal with ALLOW_OCTAL, "0o" prefix
                if (allow_octal and rest.len > 2 and rest[0] == '0' and (rest[1] == 'o' or rest[1] == 'O')) {
                    const v = std.fmt.parseInt(i64, rest[2..], 8) catch return NativeResult.share(fail_default);
                    break :blk sign * v;
                }
                // octal with ALLOW_OCTAL ("0" prefix)
                if (allow_octal and rest.len > 1 and rest[0] == '0' and std.ascii.isDigit(rest[1])) {
                    const v = std.fmt.parseInt(i64, rest[1..], 8) catch return NativeResult.share(fail_default);
                    break :blk sign * v;
                }
                // default: decimal, reject leading-zero ints (except plain "0")
                if (rest.len > 1 and rest[0] == '0') return NativeResult.share(fail_default);
                if (!std.ascii.isDigit(rest[0])) return NativeResult.share(fail_default);
                const parsed = std.fmt.parseInt(i64, rest, 10) catch return NativeResult.share(fail_default);
                break :blk sign * parsed;
            };
            if (opts_arr) |opts| {
                const min_v = opts.get(.{ .string = Value.String.borrowed("min_range") });
                if (min_v != .null and n < Value.toInt(min_v)) return NativeResult.share(fail_default);
                const max_v = opts.get(.{ .string = Value.String.borrowed("max_range") });
                if (max_v != .null and n > Value.toInt(max_v)) return NativeResult.share(fail_default);
            }
            return NativeResult.scalar(.{ .int = n });
        },
        259 => { // FILTER_VALIDATE_FLOAT
            if (value == .float or value == .int) return NativeResult.share(value);
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            const trimmed = std.mem.trim(u8, s, " ");
            var parse_src: []const u8 = trimmed;
            var cleaned = std.ArrayListUnmanaged(u8).empty;
            defer cleaned.deinit(_ctx.allocator);
            if (std.mem.indexOfScalar(u8, trimmed, ',') != null) {
                // a ',' is only valid with FILTER_FLAG_ALLOW_THOUSAND, and only
                // as a \d{1,3}(,\d{3})* grouping in the integer part
                if ((eff_flags & 8192) == 0) return NativeResult.scalar(.{ .bool = false });
                if (!validThousandGrouping(trimmed)) return NativeResult.scalar(.{ .bool = false });
                for (trimmed) |c| {
                    if (c != ',') cleaned.append(_ctx.allocator, c) catch return NativeResult.scalar(.{ .bool = false });
                }
                parse_src = cleaned.items;
            }
            const f = std.fmt.parseFloat(f64, parse_src) catch return NativeResult.scalar(.{ .bool = false });
            return NativeResult.scalar(.{ .float = f });
        },
        258 => { // FILTER_VALIDATE_BOOLEAN
            const null_on_fail = (eff_flags & 134217728) != 0; // FILTER_NULL_ON_FAILURE
            const fail_val: Value = if (null_on_fail) .null else .{ .bool = false };
            if (value == .bool) return NativeResult.share(value);
            if (value == .int) return NativeResult.scalar(.{ .bool = value.int != 0 });
            const s = if (value == .string) value.string.bytes() else return NativeResult.share(fail_val);
            if (std.mem.eql(u8, s, "true") or std.mem.eql(u8, s, "1") or std.mem.eql(u8, s, "yes") or std.mem.eql(u8, s, "on")) return NativeResult.scalar(.{ .bool = true });
            if (std.mem.eql(u8, s, "false") or std.mem.eql(u8, s, "0") or std.mem.eql(u8, s, "no") or std.mem.eql(u8, s, "off")) return NativeResult.scalar(.{ .bool = false });
            return NativeResult.share(fail_val);
        },
        272 => { // FILTER_VALIDATE_REGEXP
            var int_buf: [32]u8 = undefined;
            const s = if (value == .string) value.string.bytes() else if (value == .int) std.fmt.bufPrint(&int_buf, "{d}", .{value.int}) catch unreachable else return NativeResult.share(fail_default);
            if (opts_arr) |opts| {
                const re_v = opts.get(.{ .string = Value.String.borrowed("regexp") });
                if (re_v == .string) {
                    const r = _ctx.vm.callByName("preg_match", &.{ re_v, .{ .string = Value.String.borrowed(s) } }) catch return NativeResult.share(fail_default);
                    if (r == .int and r.int > 0) return NativeResult.share(value);
                }
            }
            return NativeResult.share(fail_default);
        },
        277 => { // FILTER_VALIDATE_DOMAIN
            const s = if (value == .string) value.string.bytes() else return NativeResult.share(fail_default);
            if (s.len == 0 or s.len > 253) return NativeResult.share(fail_default);
            const strict = (eff_flags & 1048576) != 0; // FILTER_FLAG_HOSTNAME
            if (strict) {
                for (s) |c| {
                    if (!std.ascii.isAlphanumeric(c) and c != '.' and c != '-') return NativeResult.share(fail_default);
                }
            }
            return NativeResult.share(value);
        },
        276 => { // FILTER_VALIDATE_MAC
            const s = if (value == .string) value.string.bytes() else return NativeResult.share(fail_default);
            // colon: 6 hex pairs separated by ":" or "-", or 3 quads of 4 hex separated by "."
            const HexHelpers = struct {
                fn isHex(c: u8) bool {
                    return std.ascii.isHex(c);
                }
            };
            const parts_colon: usize = std.mem.count(u8, s, ":") + 1;
            const parts_dash: usize = std.mem.count(u8, s, "-") + 1;
            const parts_dot: usize = std.mem.count(u8, s, ".") + 1;
            if (parts_colon == 6 or parts_dash == 6) {
                const sep: u8 = if (parts_colon == 6) ':' else '-';
                var it = std.mem.splitScalar(u8, s, sep);
                var n: usize = 0;
                while (it.next()) |p| {
                    if (p.len != 2) return NativeResult.share(fail_default);
                    if (!HexHelpers.isHex(p[0]) or !HexHelpers.isHex(p[1])) return NativeResult.share(fail_default);
                    n += 1;
                }
                if (n == 6) return NativeResult.share(value);
                return NativeResult.share(fail_default);
            }
            if (parts_dot == 3) {
                var it = std.mem.splitScalar(u8, s, '.');
                var n: usize = 0;
                while (it.next()) |p| {
                    if (p.len != 4) return NativeResult.share(fail_default);
                    for (p) |c| if (!HexHelpers.isHex(c)) return NativeResult.share(fail_default);
                    n += 1;
                }
                if (n == 3) return NativeResult.share(value);
            }
            return NativeResult.share(fail_default);
        },
        519 => { // FILTER_SANITIZE_NUMBER_INT
            const s = if (value == .string) value.string.bytes() else return NativeResult.share(fail_default);
            var buf = std.ArrayListUnmanaged(u8).empty;
            defer buf.deinit(_ctx.allocator);
            for (s) |c| {
                if (std.ascii.isDigit(c) or c == '+' or c == '-') try buf.append(_ctx.allocator, c);
            }
            const out = try buf.toOwnedSlice(_ctx.allocator);
            return NativeResult.takeString(try Value.String.adopt(_ctx.allocator, out));
        },
        520 => { // FILTER_SANITIZE_NUMBER_FLOAT
            const s = if (value == .string) value.string.bytes() else return NativeResult.share(fail_default);
            const allow_frac = (eff_flags & 4096) != 0;
            const allow_thou = (eff_flags & 8192) != 0;
            const allow_sci = (eff_flags & 16384) != 0;
            var buf = std.ArrayListUnmanaged(u8).empty;
            defer buf.deinit(_ctx.allocator);
            for (s) |c| {
                if (std.ascii.isDigit(c) or c == '+' or c == '-') {
                    try buf.append(_ctx.allocator, c);
                } else if (c == '.' and allow_frac) {
                    try buf.append(_ctx.allocator, c);
                } else if (c == ',' and allow_thou) {
                    try buf.append(_ctx.allocator, c);
                } else if ((c == 'e' or c == 'E') and allow_sci) {
                    try buf.append(_ctx.allocator, c);
                }
            }
            const out = try buf.toOwnedSlice(_ctx.allocator);
            return NativeResult.takeString(try Value.String.adopt(_ctx.allocator, out));
        },
        515 => { // FILTER_SANITIZE_SPECIAL_CHARS
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            return NativeResult.takeString(try sanitizeSpecialChars(_ctx, s));
        },
        522 => { // FILTER_SANITIZE_FULL_SPECIAL_CHARS
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            var buf = std.ArrayListUnmanaged(u8).empty;
            defer buf.deinit(_ctx.allocator);
            for (s) |c| {
                switch (c) {
                    '<' => try buf.appendSlice(_ctx.allocator, "&lt;"),
                    '>' => try buf.appendSlice(_ctx.allocator, "&gt;"),
                    '&' => try buf.appendSlice(_ctx.allocator, "&amp;"),
                    '"' => try buf.appendSlice(_ctx.allocator, "&quot;"),
                    '\'' => try buf.appendSlice(_ctx.allocator, "&#039;"),
                    else => try buf.append(_ctx.allocator, c),
                }
            }
            const out = try buf.toOwnedSlice(_ctx.allocator);
            return NativeResult.takeString(try Value.String.adopt(_ctx.allocator, out));
        },
        518 => { // FILTER_SANITIZE_URL
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            var buf = std.ArrayListUnmanaged(u8).empty;
            defer buf.deinit(_ctx.allocator);
            for (s) |c| {
                // PHP strips all chars except a-zA-Z0-9 and the URL-reserved set
                if (std.ascii.isAlphanumeric(c)) {
                    try buf.append(_ctx.allocator, c);
                    continue;
                }
                switch (c) {
                    '$', '-', '_', '.', '+', '!', '*', '\'', '(', ')', ',', '{', '}', '|', '\\', '^', '~', '[', ']', '`', '<', '>', '#', '%', '"', ';', '/', '?', ':', '@', '&', '=' => try buf.append(_ctx.allocator, c),
                    else => {},
                }
            }
            const out = try buf.toOwnedSlice(_ctx.allocator);
            return NativeResult.takeString(try Value.String.adopt(_ctx.allocator, out));
        },
        517 => { // FILTER_SANITIZE_EMAIL
            const s = if (value == .string) value.string.bytes() else return NativeResult.scalar(.{ .bool = false });
            var buf = std.ArrayListUnmanaged(u8).empty;
            defer buf.deinit(_ctx.allocator);
            for (s) |c| {
                if (std.ascii.isAlphanumeric(c) or c == '@' or c == '.' or c == '!' or c == '#' or
                    c == '$' or c == '%' or c == '&' or c == '\'' or c == '*' or c == '+' or
                    c == '-' or c == '/' or c == '=' or c == '?' or c == '^' or c == '_' or
                    c == '`' or c == '{' or c == '|' or c == '}' or c == '~' or c == '[' or c == ']')
                {
                    try buf.append(_ctx.allocator, c);
                }
            }
            const out = try buf.toOwnedSlice(_ctx.allocator);
            return NativeResult.takeString(try Value.String.adopt(_ctx.allocator, out));
        },
        1024 => { // FILTER_CALLBACK
            // options is the callable; PHP invokes it with the value and uses
            // the return as the result. unlike other filters, FILTER_CALLBACK
            // doesn't have a fail_default fallback - the callback's return is
            // what comes back (even if null/false)
            if (args.len > 2 and args[2] == .array) {
                const top = args[2].array;
                const o = top.get(.{ .string = Value.String.borrowed("options") });
                if (o != .null) {
                    return NativeResult.share(_ctx.invokeCallable(o, &.{value}) catch return NativeResult.scalar(.{ .bool = false }));
                }
            }
            return NativeResult.scalar(.{ .bool = false });
        },
        else => return NativeResult.share(value),
    }
}

fn sanitizeSpecialChars(ctx: *NativeContext, s: []const u8) !Value.String {
    var buf = std.ArrayListUnmanaged(u8).empty;
    defer buf.deinit(ctx.allocator);
    for (s) |c| {
        switch (c) {
            '<' => try buf.appendSlice(ctx.allocator, "&#60;"),
            '>' => try buf.appendSlice(ctx.allocator, "&#62;"),
            '&' => try buf.appendSlice(ctx.allocator, "&#38;"),
            '"' => try buf.appendSlice(ctx.allocator, "&#34;"),
            '\'' => try buf.appendSlice(ctx.allocator, "&#39;"),
            else => {
                if (c < 32) {
                    var tmp: [8]u8 = undefined;
                    const n = std.fmt.bufPrint(&tmp, "&#{d};", .{c}) catch continue;
                    try buf.appendSlice(ctx.allocator, n);
                } else {
                    try buf.append(ctx.allocator, c);
                }
            },
        }
    }
    const out = try buf.toOwnedSlice(ctx.allocator);
    return Value.String.adopt(ctx.allocator, out);
}

fn isValidIPv4(s: []const u8) bool {
    var parts: u8 = 0;
    var it = std.mem.splitScalar(u8, s, '.');
    while (it.next()) |part| {
        if (part.len == 0 or part.len > 3) return false;
        const n = std.fmt.parseUnsigned(u8, part, 10) catch return false;
        _ = n;
        parts += 1;
    }
    return parts == 4;
}

fn parseIPv4Octets(s: []const u8) ?[4]u8 {
    var out: [4]u8 = .{ 0, 0, 0, 0 };
    var it = std.mem.splitScalar(u8, s, '.');
    var i: usize = 0;
    while (it.next()) |part| : (i += 1) {
        if (i >= 4) return null;
        const n = std.fmt.parseInt(u16, part, 10) catch return null;
        if (n > 255) return null;
        out[i] = @intCast(n);
    }
    if (i != 4) return null;
    return out;
}

fn isPrivateIPv4(s: []const u8) bool {
    const o = parseIPv4Octets(s) orelse return false;
    if (o[0] == 10) return true;
    if (o[0] == 172 and o[1] >= 16 and o[1] <= 31) return true;
    if (o[0] == 192 and o[1] == 168) return true;
    return false;
}

fn isReservedIPv4(s: []const u8) bool {
    const o = parseIPv4Octets(s) orelse return false;
    if (o[0] == 0) return true;
    if (o[0] == 127) return true;
    if (o[0] >= 224) return true;
    if (o[0] == 169 and o[1] == 254) return true;
    return false;
}

fn isValidIPv6(s: []const u8) bool {
    if (s.len < 2) return false;
    var groups: u8 = 0;
    var has_double_colon = false;
    var it = std.mem.splitSequence(u8, s, ":");
    while (it.next()) |part| {
        if (part.len == 0) {
            if (has_double_colon) continue;
            has_double_colon = true;
            groups += 1;
            continue;
        }
        if (part.len > 4) return false;
        for (part) |c| {
            if (!std.ascii.isHex(c)) return false;
        }
        groups += 1;
    }
    if (has_double_colon) return groups <= 8;
    return groups == 8;
}

fn native_is_resource(_: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const open = args.len > 0 and args[0] == .resource and !value_mod.resourceClosed(args[0].resource);
    return NativeResult.scalar(.{ .bool = open });
}

fn native_get_resource_type(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const r = try resourceArg(ctx, "get_resource_type", args);
    return NativeResult.copyString(ctx.allocator, value_mod.resourceTypeName(r));
}

fn native_get_resource_id(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const r = try resourceArg(ctx, "get_resource_id", args);
    return NativeResult.scalar(.{ .int = r.id });
}

fn resourceArg(ctx: *NativeContext, comptime name: []const u8, args: []const Value) RuntimeError!*PhpObject {
    const v: Value = if (args.len > 0) args[0] else .null;
    if (v == .resource) return v.resource;
    const msg = try std.fmt.allocPrint(ctx.allocator, name ++ "(): Argument #1 ($resource) must be of type resource, {s} given", .{v.typeName()});
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("TypeError", msg);
    return error.RuntimeError;
}

fn native_spl_object_hash(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    if (args.len == 0) return NativeResult.scalar(.{ .bool = false });
    var id: u64 = 0;
    switch (args[0]) {
        .object => |o| {
            if (o.id == 0) o.id = try ctx.vm.allocHandle();
            id = o.id;
        },
        .generator => |g| id = g.handle,
        .fiber => |f| id = f.handle,
        else => return throwObjectArg(ctx, "spl_object_hash", args[0]),
    }
    // PHP format: 16 hex chars of id, then 16 zeros
    const hash = try std.fmt.allocPrint(ctx.allocator, "{x:0>16}0000000000000000", .{id});
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, hash));
}

// php's php_count_recursive: an array met again inside its own count warns
// and counts as nothing
fn countRecursive(ctx: *NativeContext, func: []const u8, a: *PhpArray) RuntimeError!i64 {
    const Recursion = @import("../runtime/value.zig").Recursion;
    if (@import("../runtime/vm.zig").stack_limit.overflowed()) {
        try ctx.vm.raiseStackLimit();
        return error.RuntimeError;
    }
    if (a.recursion & Recursion.gc != 0) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): Recursion detected", .{func});
        defer ctx.allocator.free(msg);
        try ctx.vm.emitWarning(msg);
        return 0;
    }
    a.recursion |= Recursion.gc;
    defer a.recursion &= ~Recursion.gc;
    var total: i64 = a.length();
    var i: usize = 0;
    while (i < a.entries.items.len) : (i += 1) {
        const entry = a.entries.items[i];
        const v = if (entry.ref) |cell| cell.* else entry.value;
        if (v == .array) total += try countRecursive(ctx, func, v.array);
    }
    return total;
}

// count() and sizeof()
pub fn countAs(ctx: *NativeContext, func: []const u8, args: []const Value) RuntimeError!NativeResult {
    const params = @import("html.zig").Params{ .ctx = ctx, .func = func, .args = args };
    const mode = try params.int(1, "mode", 0);
    if (mode != 0 and mode != 1) {
        const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): Argument #2 ($mode) must be either COUNT_NORMAL or COUNT_RECURSIVE", .{func});
        defer ctx.allocator.free(msg);
        try ctx.vm.setPendingException("ValueError", msg);
        return error.RuntimeError;
    }
    switch (args[0]) {
        .array => |a| return NativeResult.scalar(.{ .int = if (mode == 1) try countRecursive(ctx, func, a) else a.length() }),
        .object => |obj| if (ctx.vm.isInstanceOf(obj.class_name, "Countable") and ctx.vm.hasMethod(obj.class_name, "count")) {
            const r = try ctx.vm.callMethod(obj, "count", &.{});
            // zval_get_long: an object without a cast warns and counts as 1
            if (r == .object and @import("../runtime/value.zig").nativeCast(r.object, .int) == null) {
                const m = try std.fmt.allocPrint(ctx.allocator, "Object of class {s} could not be converted to int", .{r.object.class_name});
                defer ctx.allocator.free(m);
                try ctx.vm.emitWarning(m);
            }
            return NativeResult.scalar(.{ .int = switch (r) {
                .int => |n| n,
                .float => |f| if (Value.floatFitsInt(f)) @intFromFloat(@trunc(f)) else 0,
                else => Value.toInt(r),
            } });
        },
        else => {},
    }
    const msg = try std.fmt.allocPrint(ctx.allocator, "{s}(): Argument #1 ($value) must be of type Countable|array, {s} given", .{ func, phpTypeName(args[0]) });
    defer ctx.allocator.free(msg);
    try ctx.vm.setPendingException("TypeError", msg);
    return error.RuntimeError;
}

fn count(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    return countAs(ctx, "count", args);
}

// get_resources(?string $type = null): the live resources by id, of one
// type when asked ("Unknown" for the closed ones)
fn native_get_resources(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const p = @import("html.zig").Params{ .ctx = ctx, .func = "get_resources", .args = args };
    const want: ?[]const u8 = if (args.len > 0 and args[0] != .null) try p.string(0, "type", "") else null;
    if (want) |t| {
        // the resource types php registers (zend_fetch_list_dtor_id), and the
        // closed ones
        const known = [_][]const u8{ "Unknown", "stream", "persistent stream", "stream-context", "stream filter", "process", "userfilter.bucket brigade", "userfilter.bucket", "stream_wrapper" };
        var valid = false;
        for (known) |k| if (std.mem.eql(u8, k, t)) {
            valid = true;
        };
        if (!valid) {
            try ctx.vm.setPendingException("ValueError", "get_resources(): Argument #1 ($type) must be a valid resource type");
            return error.RuntimeError;
        }
    }
    var live: std.ArrayListUnmanaged(*PhpObject) = .empty;
    defer live.deinit(ctx.allocator);
    for (ctx.vm.objects.items) |obj| {
        if (!obj.resource or obj.pooled or obj.destructed or obj.id == 0) continue;
        if (want) |t| if (!std.mem.eql(u8, value_mod.resourceTypeName(obj), t)) continue;
        try live.append(ctx.allocator, obj);
    }
    std.mem.sort(*PhpObject, live.items, {}, struct {
        fn lt(_: void, a: *PhpObject, b: *PhpObject) bool {
            return a.id < b.id;
        }
    }.lt);
    const arr = try ctx.createArray();
    for (live.items) |obj| try arr.set(ctx.allocator, .{ .int = obj.id }, .{ .resource = obj });
    return NativeResult.borrowed(.{ .array = arr });
}
