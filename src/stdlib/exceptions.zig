const NativeResult = @import("../runtime/native_result.zig").NativeResult;
const std = @import("std");
const Value = @import("../runtime/value.zig").Value;
const PhpObject = @import("../runtime/value.zig").PhpObject;
const vm_mod = @import("../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const ClassDef = vm_mod.ClassDef;
const PhpArray = @import("../runtime/value.zig").PhpArray;
const class_names = @import("../runtime/class_names.zig");
const Args = @import("string_ports.zig").Args;

const Allocator = std.mem.Allocator;
const RuntimeError = error{ RuntimeError, OutOfMemory };

// Exception's and Error's properties as php declares them
fn appendThrowableProperties(a: Allocator, def: *ClassDef, trace_default: *PhpArray) !void {
    const empty: Value = .{ .string = Value.String.borrowed("") };
    try def.properties.append(a, .{ .name = "message", .default = empty, .has_default = true, .visibility = .protected });
    try def.properties.append(a, .{ .name = "string", .default = empty, .has_default = true, .type_str = "string", .visibility = .private });
    try def.properties.append(a, .{ .name = "code", .default = .{ .int = 0 }, .has_default = true, .visibility = .protected });
    try def.properties.append(a, .{ .name = "file", .default = empty, .has_default = true, .type_str = "string", .visibility = .protected });
    try def.properties.append(a, .{ .name = "line", .default = .{ .int = 0 }, .has_default = true, .type_str = "int", .visibility = .protected });
    try def.properties.append(a, .{ .name = "trace", .default = .{ .array = trace_default }, .has_default = true, .type_str = "array", .visibility = .private });
    try def.properties.append(a, .{ .name = "previous", .default = .null, .has_default = true, .type_str = "?Throwable", .visibility = .private });
}

pub fn register(vm: *VM, a: Allocator) !void {
    var throwable = vm_mod.InterfaceDef{ .name = "Throwable", .parent = "Stringable" };
    try throwable.parents.append(a, "Stringable");
    inline for (.{ "getMessage", "getCode", "getFile", "getLine", "getTrace", "getPrevious", "getTraceAsString" }) |method| {
        try throwable.methods.append(a, method);
    }
    try vm.interfaces.put(a, "Throwable", throwable);

    const trace_default = try vm.allocArray();

    var exc_def = ClassDef{ .name = "Exception" };
    try appendThrowableProperties(a, &exc_def, trace_default);
    exc_def.slot_layout = try vm.buildSlotLayout(&exc_def);
    try exc_def.interfaces.append(a, "Throwable");
    try exc_def.methods.put(a, "__clone", .{ .name = "__clone", .arity = 0, .visibility = .private });
    try exc_def.methods.put(a, "__construct", .{ .name = "__construct", .arity = 3 });
    try exc_def.methods.put(a, "__wakeup", .{ .name = "__wakeup", .arity = 0 });
    try exc_def.methods.put(a, "getMessage", .{ .name = "getMessage", .arity = 0, .is_final = true });
    try exc_def.methods.put(a, "getCode", .{ .name = "getCode", .arity = 0, .is_final = true });
    try exc_def.methods.put(a, "getPrevious", .{ .name = "getPrevious", .arity = 0, .is_final = true });
    try exc_def.methods.put(a, "getFile", .{ .name = "getFile", .arity = 0, .is_final = true });
    try exc_def.methods.put(a, "getLine", .{ .name = "getLine", .arity = 0, .is_final = true });
    try exc_def.methods.put(a, "getTrace", .{ .name = "getTrace", .arity = 0, .is_final = true });
    try exc_def.methods.put(a, "getTraceAsString", .{ .name = "getTraceAsString", .arity = 0, .is_final = true });
    try exc_def.methods.put(a, "__toString", .{ .name = "__toString", .arity = 0 });
    try exc_def.interfaces.append(a, "Stringable");
    try vm.classes.put(a, "Exception", exc_def);

    try vm.native_fns.put(a, "Exception::__clone", exceptionClone);
    try vm.native_fns.put(a, "Exception::__construct", exceptionConstruct);
    try vm.native_fns.put(a, "Exception::__wakeup", exceptionWakeup);
    try vm.native_fns.put(a, "Exception::getMessage", exceptionGetMessage);
    try vm.native_fns.put(a, "Exception::getCode", exceptionGetCode);
    try vm.native_fns.put(a, "Exception::getPrevious", exceptionGetPrevious);
    try vm.native_fns.put(a, "Exception::getFile", exceptionGetFile);
    try vm.native_fns.put(a, "Exception::getLine", exceptionGetLine);
    try vm.native_fns.put(a, "Exception::getTrace", exceptionGetTrace);
    try vm.native_fns.put(a, "Exception::getTraceAsString", exceptionGetTraceAsString);
    try vm.native_fns.put(a, "Exception::__toString", exceptionToString);

    var err_def = ClassDef{ .name = "Error" };
    try appendThrowableProperties(a, &err_def, trace_default);
    err_def.slot_layout = try vm.buildSlotLayout(&err_def);
    try err_def.interfaces.append(a, "Throwable");
    try err_def.methods.put(a, "__clone", .{ .name = "__clone", .arity = 0, .visibility = .private });
    try err_def.methods.put(a, "__construct", .{ .name = "__construct", .arity = 3 });
    try err_def.methods.put(a, "__wakeup", .{ .name = "__wakeup", .arity = 0 });
    try err_def.methods.put(a, "getMessage", .{ .name = "getMessage", .arity = 0, .is_final = true });
    try err_def.methods.put(a, "getCode", .{ .name = "getCode", .arity = 0, .is_final = true });
    try err_def.methods.put(a, "getPrevious", .{ .name = "getPrevious", .arity = 0, .is_final = true });
    try err_def.methods.put(a, "getFile", .{ .name = "getFile", .arity = 0, .is_final = true });
    try err_def.methods.put(a, "getLine", .{ .name = "getLine", .arity = 0, .is_final = true });
    try err_def.methods.put(a, "getTrace", .{ .name = "getTrace", .arity = 0, .is_final = true });
    try err_def.methods.put(a, "getTraceAsString", .{ .name = "getTraceAsString", .arity = 0, .is_final = true });
    try err_def.methods.put(a, "__toString", .{ .name = "__toString", .arity = 0 });
    try err_def.interfaces.append(a, "Stringable");
    try vm.classes.put(a, "Error", err_def);

    try vm.native_fns.put(a, "Error::__clone", exceptionClone);
    try vm.native_fns.put(a, "Error::__construct", exceptionConstruct);
    try vm.native_fns.put(a, "Error::__wakeup", exceptionWakeup);
    try vm.native_fns.put(a, "Error::getMessage", exceptionGetMessage);
    try vm.native_fns.put(a, "Error::getCode", exceptionGetCode);
    try vm.native_fns.put(a, "Error::getPrevious", exceptionGetPrevious);
    try vm.native_fns.put(a, "Error::getFile", exceptionGetFile);
    try vm.native_fns.put(a, "Error::getLine", exceptionGetLine);
    try vm.native_fns.put(a, "Error::getTrace", exceptionGetTrace);
    try vm.native_fns.put(a, "Error::getTraceAsString", exceptionGetTraceAsString);
    try vm.native_fns.put(a, "Error::__toString", exceptionToString);

    const subclasses = .{
        .{ "RuntimeException", "Exception" },
        .{ "LogicException", "Exception" },
        .{ "InvalidArgumentException", "LogicException" },
        .{ "BadFunctionCallException", "LogicException" },
        .{ "BadMethodCallException", "BadFunctionCallException" },
        .{ "LengthException", "LogicException" },
        .{ "DomainException", "LogicException" },
        .{ "OutOfRangeException", "LogicException" },
        .{ "OverflowException", "RuntimeException" },
        .{ "RangeException", "RuntimeException" },
        .{ "UnexpectedValueException", "RuntimeException" },
        .{ "OutOfBoundsException", "RuntimeException" },
        .{ "UnderflowException", "RuntimeException" },
        .{ "PDOException", "RuntimeException" },
        .{ "JsonException", "Exception" },
        .{ "RequestParseBodyException", "Exception" },
        .{ "DOMException", "Exception" },
        .{ "TypeError", "Error" },
        .{ "ArgumentCountError", "TypeError" },
        .{ "ArithmeticError", "Error" },
        .{ "DivisionByZeroError", "ArithmeticError" },
        .{ "AssertionError", "Error" },
        .{ "FiberError", "Error" },
        .{ "ClosedGeneratorException", "Exception" },
        .{ "ValueError", "Error" },
        .{ "UnhandledMatchError", "Error" },
        .{ "CompileError", "Error" },
        .{ "ParseError", "CompileError" },
        // PHP 8.3 date hierarchy: DateError -> Error; the three concrete
        // subclasses extend it. add the legacy DateInvalidOperationException
        // alias (PHP 8.2) at the same level
        .{ "DateError", "Error" },
        .{ "DateObjectError", "DateError" },
        .{ "DateRangeError", "DateError" },
        .{ "DateException", "Exception" },
        .{ "DateInvalidTimeZoneException", "DateException" },
        .{ "DateInvalidOperationException", "DateException" },
        .{ "DateMalformedStringException", "DateException" },
        .{ "DateMalformedIntervalStringException", "DateException" },
        .{ "DateMalformedPeriodStringException", "DateException" },
        .{ "SodiumException", "Exception" },
        .{ "IntlException", "Exception" },
    };

    inline for (subclasses) |entry| {
        var def = ClassDef{ .name = entry[0] };
        def.parent = entry[1];
        // the subclasses that redeclare a property, as php's do
        if (comptime std.mem.eql(u8, entry[0], "DOMException")) {
            def.is_final = true;
            try def.properties.append(a, .{ .name = "code", .default = .{ .int = 0 }, .has_default = true });
        } else if (comptime std.mem.eql(u8, entry[0], "PDOException")) {
            try def.properties.append(a, .{ .name = "code", .default = .{ .int = 0 }, .has_default = true, .visibility = .protected });
            try def.properties.append(a, .{ .name = "errorInfo", .default = .null, .has_default = true, .type_str = "?array" });
        }
        // a redeclared property's slot names this class as its declarer
        if (def.properties.items.len > 0) def.slot_layout = try vm.buildSlotLayout(&def);
        try vm.classes.put(a, entry[0], def);
    }

    // ErrorException: extends Exception, adds $severity + getSeverity()
    var ee_def = ClassDef{ .name = "ErrorException" };
    ee_def.parent = "Exception";
    try ee_def.properties.append(a, .{ .name = "severity", .default = .{ .int = 1 }, .has_default = true, .type_str = "int", .visibility = .protected });
    try ee_def.methods.put(a, "__construct", .{ .name = "__construct", .arity = 0 });
    try ee_def.methods.put(a, "getSeverity", .{ .name = "getSeverity", .arity = 0 });
    try vm.classes.put(a, "ErrorException", ee_def);
    try vm.native_fns.put(a, "ErrorException::__construct", errorExceptionConstruct);
    try vm.native_fns.put(a, "ErrorException::getSeverity", errorExceptionGetSeverity);

    // the engine makes FiberErrors without calling the constructor, which
    // refuses everyone else
    if (vm.classes.getPtr("FiberError")) |fiber_error| {
        try fiber_error.methods.put(a, "__construct", .{ .name = "__construct", .arity = 0 });
        fiber_error.is_final = true;
    }
    try vm.native_fns.put(a, "FiberError::__construct", fiberErrorConstruct);
}

fn fiberErrorConstruct(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    try ctx.vm.setPendingException("Error", "The \"FiberError\" class is reserved for internal use and cannot be manually instantiated");
    return error.RuntimeError;
}

fn errorExceptionConstruct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    const obj = this_val.object;
    // zend_parse_parameters "|SllS!l!O!": every argument is parsed before
    // any property is set
    const a = Args.init(ctx, "ErrorException::__construct", args);
    const message = if (args.len >= 1) try a.str(0, "message") else null;
    const code = if (args.len >= 2) try a.long(1, "code") else null;
    const severity = if (args.len >= 3) try a.long(2, "severity") else null;
    const file = if (args.len >= 4) try a.strOrNull(3, "filename") else null;
    const line = if (args.len >= 5) try a.longOrNull(4, "line") else null;
    const previous = if (args.len >= 6) try a.objectOrNull(5, "previous", "Throwable") else null;
    if (message) |m| try setMessage(ctx, obj, args[0], m);
    if (code) |c| try setCode(ctx, obj, c);
    if (severity) |sv| try obj.set(ctx.allocator, "severity", .{ .int = sv });
    // a filename without a line puts the line at 0
    if (file) |f| {
        try obj.setCopiedString(ctx.allocator, "file", f);
        try obj.set(ctx.allocator, "line", .{ .int = line orelse 0 });
    } else if (line) |l| try obj.set(ctx.allocator, "line", .{ .int = l });
    if (previous) |p| try obj.set(ctx.allocator, "previous", .{ .object = p });
    return NativeResult.scalar(.null);
}

// zend_update_property_ex: a subclass may redeclare $code with a set hook,
// which runs (and may throw, ending the constructor)
fn setCode(ctx: *NativeContext, obj: *PhpObject, code: i64) RuntimeError!void {
    if (ctx.vm.hasPropHook(obj.class_name, "code", .set) and !ctx.vm.inPropHook(obj, "code")) {
        if (try ctx.vm.callPropHook(obj, "code", .set, .{ .int = code })) |r| ctx.vm.releaseValue(r);
        if (ctx.vm.pending_exception != null) return error.RuntimeError;
        return;
    }
    try obj.set(ctx.allocator, "code", .{ .int = code });
}

// the message argument, shared when it already is a string
fn setMessage(ctx: *NativeContext, obj: *PhpObject, arg: Value, text: []const u8) RuntimeError!void {
    if (arg == .string) return obj.set(ctx.allocator, "message", arg);
    try obj.setCopiedString(ctx.allocator, "message", text);
}

fn errorExceptionGetSeverity(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.{ .int = 0 });
    if (this_val != .object) return NativeResult.scalar(.{ .int = 0 });
    const sev = this_val.object.get("severity");
    return NativeResult.scalar(if (sev == .int) sev else .{ .int = 0 });
}

fn exceptionConstruct(ctx: *NativeContext, args: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    const obj = this_val.object;
    // zend_parse_parameters "|SlO!" in the name of the base class
    const a = Args.init(ctx, if (ctx.vm.isInstanceOf(obj.class_name, "Error")) "Error::__construct" else "Exception::__construct", args);
    const message = if (args.len >= 1) try a.str(0, "message") else null;
    const code = if (args.len >= 2) try a.long(1, "code") else null;
    const previous = if (args.len >= 3) try a.objectOrNull(2, "previous", "Throwable") else null;
    if (message) |m| try setMessage(ctx, obj, args[0], m);
    if (code) |c| try setCode(ctx, obj, c);
    if (previous) |p| try obj.set(ctx.allocator, "previous", .{ .object = p });
    return NativeResult.scalar(.null);
}

// declared private, as php's, so nothing outside can call it: an exception
// is uncloneable before any __clone runs
fn exceptionClone(_: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    return NativeResult.scalar(.null);
}

// php's Exception::__wakeup: an unserialized message or code of the wrong
// type is removed; the typed properties enforce the rest
fn exceptionWakeup(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    const obj = this_val.object;
    for ([_]struct { []const u8, std.meta.Tag(Value) }{ .{ "message", .string }, .{ "code", .int } }) |check| {
        if (obj.isUnset(check[0])) continue;
        const v = obj.get(check[0]);
        if (v == .null or v == check[1]) continue;
        if (obj.ref_mirrored) ctx.vm.detachPropRefs(obj, check[0], null);
        try obj.markUnset(ctx.allocator, check[0]);
        if (obj.slots) |slots| if (obj.getSlotIndex(check[0])) |idx| {
            ctx.vm.releaseValue(slots[idx]);
            slots[idx] = .null;
        };
    }
    return NativeResult.scalar(.null);
}

fn exceptionGetMessage(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    if (this_val.object.isUnset("message")) {
        // removed by __wakeup: php's read warns, and the string return is empty
        try undefinedThrowableProperty(ctx, this_val.object, "message");
        return NativeResult.literal("");
    }
    const message = this_val.object.get("message");
    if (message == .string) return NativeResult.shareString(message.string);
    // RETURN_STR(zval_get_string(prop))
    return NativeResult.copyString(ctx.allocator, try ctx.vm.valueToString(message));
}

fn undefinedThrowableProperty(ctx: *NativeContext, obj: *PhpObject, name: []const u8) RuntimeError!void {
    const base: []const u8 = if (ctx.vm.isInstanceOf(obj.class_name, "Exception")) "Exception" else "Error";
    const msg = try std.fmt.allocPrint(ctx.allocator, "Undefined property: {s}::${s}", .{ base, name });
    defer ctx.allocator.free(msg);
    try ctx.vm.raiseError(2, msg);
}

// php's Exception::__toString: the throwable and each previous one, the
// innermost first and every later one after "Next"
fn exceptionToString(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.literal("");
    if (this_val != .object) return NativeResult.literal("");
    const text = try Value.String.adopt(ctx.allocator, try describe(ctx, this_val.object));
    // php keeps the result in the base class's private $string
    const obj = this_val.object;
    const base: []const u8 = if (ctx.vm.isInstanceOf(obj.class_name, "Exception")) "Exception" else "Error";
    obj.setForScope(ctx.vm.allocator, "string", .{ .string = text }, base) catch {
        text.release();
        return error.OutOfMemory;
    };
    return NativeResult.takeString(text);
}

// what php prints after "Uncaught ": the pending throwable's __toString, a
// user override included. when __toString throws, what it threw becomes the
// pending throwable and is described instead. null when nothing is pending
// or __toString returns no string. the caller owns the text
pub fn uncaughtDescription(vm: *VM, allocator: std.mem.Allocator) ?[]u8 {
    var engine = vm.engineCall();
    vm.native_call = &engine;
    defer vm.native_call = engine.outer;
    // zend_exception_error runs once the script stopped: no user code is
    // executing, so what is thrown converting it names "[no active file]"
    const outer_finished = vm.finished_frames;
    vm.finished_frames = vm.frame_count;
    defer vm.finished_frames = outer_finished;
    var attempts: usize = 0;
    while (attempts < 8) : (attempts += 1) {
        const exc = vm.pending_exception orelse return null;
        if (exc != .object) return null;
        vm.pending_exception = null;
        const result = vm.callMethod(exc.object, "__toString", &.{}) catch {
            if (vm.pending_exception != null) {
                vm.stackRelease(exc);
                continue;
            }
            vm.pending_exception = exc;
            return null;
        };
        vm.pending_exception = exc;
        if (result != .string) return null;
        return allocator.dupe(u8, result.string.bytes()) catch null;
    }
    return null;
}

pub fn describe(ctx: *NativeContext, throwable: *PhpObject) RuntimeError![]u8 {
    var text: []u8 = try ctx.allocator.alloc(u8, 0);
    errdefer ctx.allocator.free(text);
    var current: Value = .{ .object = throwable };
    while (current == .object and ctx.vm.isInstanceOf(current.object.class_name, "Throwable")) {
        const e = current.object;
        const trace = try traceString(ctx, e);
        defer ctx.allocator.free(trace);
        if (e.isUnset("message")) try undefinedThrowableProperty(ctx, e, "message");
        const message = e.get("message");
        // zval_get_string: a message that isn't a string is converted
        const message_text = switch (message) {
            .string => |s| s.bytes(),
            .null => "",
            else => try ctx.vm.valueToString(message),
        };
        const file = e.get("file");
        const line = e.get("line");
        const where = .{ if (file == .string) file.string.bytes() else "", if (line == .int) line.int else 0 };
        const next: []const u8 = if (text.len > 0) "\n\nNext " else "";
        // a call's argument error says where the function is defined too
        const defined: []const u8 = if ((std.mem.eql(u8, e.class_name, "TypeError") or std.mem.eql(u8, e.class_name, "ArgumentCountError")) and std.mem.indexOf(u8, message_text, ", called in ") != null) " and defined" else "";
        const described = if (message_text.len > 0)
            try std.fmt.allocPrint(ctx.allocator, "{s}: {s}{s} in {s}:{d}\nStack trace:\n{s}{s}{s}", .{ class_names.display(e.class_name), message_text, defined, where[0], where[1], trace, next, text })
        else
            try std.fmt.allocPrint(ctx.allocator, "{s} in {s}:{d}\nStack trace:\n{s}{s}{s}", .{ class_names.display(e.class_name), where[0], where[1], trace, next, text });
        ctx.allocator.free(text);
        text = described;
        current = e.get("previous");
    }
    return text;
}

fn exceptionGetCode(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    if (this_val.object.isUnset("code")) {
        try undefinedThrowableProperty(ctx, this_val.object, "code");
        return NativeResult.scalar(.null);
    }
    const value = this_val.object.get("code");
    return if (value == .string) NativeResult.shareString(value.string) else NativeResult.borrowed(value);
}

fn exceptionGetPrevious(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    return NativeResult.borrowed(this_val.object.get("previous"));
}

fn exceptionGetFile(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    const v = this_val.object.get("file");
    return if (v == .string) NativeResult.shareString(v.string) else NativeResult.literal("");
}

fn exceptionGetLine(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.scalar(.null);
    if (this_val != .object) return NativeResult.scalar(.null);
    const v = this_val.object.get("line");
    return NativeResult.scalar(if (v == .int) v else .{ .int = 0 });
}

fn exceptionGetTrace(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse {
        const arr = try ctx.vm.allocArray();
        return NativeResult.borrowed(.{ .array = arr });
    };
    if (this_val == .object) {
        const t = this_val.object.getForScope("trace", ctx.vm.exceptionTraceScope(this_val.object));
        if (t == .array) return NativeResult.borrowed(t);
    }
    const arr = try ctx.vm.allocArray();
    return NativeResult.borrowed(.{ .array = arr });
}

fn exceptionGetTraceAsString(ctx: *NativeContext, _: []const Value) RuntimeError!NativeResult {
    const this_val = ctx.vm.currentFrame().vars.get("$this") orelse return NativeResult.literal("");
    if (this_val != .object) return NativeResult.literal("");
    return NativeResult.takeString(try Value.String.adopt(ctx.allocator, try traceString(ctx, this_val.object)));
}

fn traceString(ctx: *NativeContext, throwable: *PhpObject) RuntimeError![]u8 {
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    errdefer buf.deinit(ctx.allocator);
    const Warner = struct {
        vm: *VM,
        pub fn warn(self: @This(), msg: []const u8) void {
            self.vm.emitWarning(msg) catch {};
        }
    };
    @import("../error_format.zig").writeTrace(&buf, ctx.allocator, throwable.getForScope("trace", ctx.vm.exceptionTraceScope(throwable)), Warner{ .vm = ctx.vm });
    return buf.toOwnedSlice(ctx.allocator);
}
