// php's ext/dom/xpath_callbacks.c: the php functions an xpath expression may
// call (php:function(), php:functionString() and registered namespaces)

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const callables = @import("../../runtime/callables.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const Value = dom.Value;
const PhpArray = dom.PhpArray;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

const allocator = std.heap.c_allocator;

pub const Mode = enum { none, all, set };
pub const EvaluationMode = enum { nodeset_to_string, nodeset_to_nodeset };
pub const NameValidation = enum { nulls, ncname };

// php_dom_xpath_callback_ns: function name to the callable, held
pub const CallbackNs = struct {
    functions: std.StringArrayHashMapUnmanaged(Value) = .empty,
    mode: Mode = .none,

    fn deinit(self: *CallbackNs, vm: ?*VM) void {
        for (self.functions.keys(), self.functions.values()) |k, v| {
            allocator.free(k);
            if (vm) |x| x.releaseValue(v);
        }
        self.functions.deinit(allocator);
    }

    fn put(self: *CallbackNs, vm: *VM, name: []const u8, callable: Value) !void {
        VM.retainValue(callable);
        if (self.functions.getPtr(name)) |slot| {
            vm.releaseValue(slot.*);
            slot.* = callable;
            return;
        }
        const key = try allocator.dupe(u8, name);
        try self.functions.put(allocator, key, callable);
    }
};

// php_dom_xpath_callbacks
pub const Callbacks = struct {
    php_ns: ?*CallbackNs = null,
    namespaces: std.StringArrayHashMapUnmanaged(*CallbackNs) = .empty,
    // the objects and arrays handed to callbacks, which the result may hold
    node_list: ?*PhpArray = null,

    // php_dom_xpath_callbacks_dtor
    pub fn deinit(self: *Callbacks, vm: ?*VM) void {
        if (self.php_ns) |ns| {
            ns.deinit(vm);
            allocator.destroy(ns);
            self.php_ns = null;
        }
        for (self.namespaces.keys(), self.namespaces.values()) |k, ns| {
            allocator.free(k);
            ns.deinit(vm);
            allocator.destroy(ns);
        }
        self.namespaces.deinit(allocator);
        self.namespaces = .empty;
        if (self.node_list) |l| {
            self.node_list = null;
            if (vm) |x| x.releaseValue(.{ .array = l });
        }
    }

    // php_dom_xpath_callbacks_get_gc: the nodes handed to callbacks and the
    // registered callables
    pub fn gcEdges(self: *const Callbacks, out: *std.ArrayListUnmanaged(Value), a: std.mem.Allocator) void {
        if (self.node_list) |list| for (list.entries.items) |e| {
            out.append(a, if (e.ref) |r| r.* else e.value) catch return;
        };
        if (self.php_ns) |ns| out.appendSlice(a, ns.functions.values()) catch return;
        for (self.namespaces.values()) |ns| out.appendSlice(a, ns.functions.values()) catch return;
    }

    fn ensureNs(self: *Callbacks, ns: ?[]const u8) !*CallbackNs {
        const name = ns orelse {
            if (self.php_ns == null) {
                const n = try allocator.create(CallbackNs);
                n.* = .{};
                self.php_ns = n;
            }
            return self.php_ns.?;
        };
        if (self.namespaces.get(name)) |n| return n;
        const n = try allocator.create(CallbackNs);
        n.* = .{};
        const key = try allocator.dupe(u8, name);
        try self.namespaces.put(allocator, key, n);
        return n;
    }

    fn keep(self: *Callbacks, vm: *VM, v: Value) !void {
        if (self.node_list == null) {
            const arr = try vm.allocArray();
            arr.retain();
            self.node_list = arr;
        }
        try self.node_list.?.append(vm.allocator, v);
    }
};

// php_dom_xpath_callbacks_clean_argument_stack
pub fn cleanArgumentStack(ctxt: *c.xmlXPathParserContext, num_args: usize) void {
    for (0..num_args) |_| {
        const obj = c.valuePop(ctxt);
        c.xmlXPathFreeObject(obj);
    }
}

fn nameValid(name: []const u8, validation: NameValidation) bool {
    if (name.len == 0) return false;
    if (std.mem.indexOfScalar(u8, name, 0) != null) return false;
    if (validation == .ncname) {
        var buf: [512]u8 = undefined;
        const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{name}, 0) catch return false;
        if (c.xmlValidateNCName(z.ptr, 0) != 0) return false;
    }
    return true;
}

fn nameValidOrThrow(ctx: *NativeContext, name: []const u8, validation: NameValidation, is_array: bool) RuntimeError!bool {
    if (nameValid(name, validation)) return true;
    if (is_array) return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($restrict) must be an array containing valid callback names", .{dom.label(ctx)});
    return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #2 ($name) must be a valid callback name", .{dom.label(ctx)});
}

pub const RegisterFn = *const fn (?*c.xmlXPathContext, ?[]const u8, []const u8) void;

// the zend_is_callable_ex error after "must be ...,"
fn callableError(ctx: *NativeContext, callable: Value) RuntimeError!?[]u8 {
    switch (try callables.resolveCallback(ctx.vm, callable, .{})) {
        .callee => return null,
        .failure => |failure| {
            if (ctx.vm.pending_exception != null) return error.RuntimeError;
            var buf: std.ArrayListUnmanaged(u8) = .empty;
            try callables.writeReason(failure, &buf, ctx.allocator);
            return try buf.toOwnedSlice(ctx.allocator);
        },
    }
}

// php_dom_xpath_callbacks_update_method_handler
pub fn updateMethodHandler(ctx: *NativeContext, registry: *Callbacks, ctxt: ?*c.xmlXPathContext, ns: ?[]const u8, name: ?[]const u8, callable_ht: ?*PhpArray, validation: NameValidation, register_func: ?RegisterFn) RuntimeError!void {
    const namespace = try registry.ensureNs(ns);
    if (callable_ht) |ht| {
        for (ht.entries.items) |e| {
            const entry = if (e.ref) |r| r.* else e.value;
            if (try callableError(ctx, entry)) |err| {
                defer ctx.allocator.free(err);
                return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($restrict) must be an array with valid callbacks as values, {s}", .{ dom.label(ctx), err });
            }
            const key: []const u8 = switch (e.key) {
                .string => |s| s.bytes(),
                // zval_try_get_tmp_string: a closure value has no name to
                // register under and throws
                .int => try ctx.vm.valueToString(entry),
            };
            if (!try nameValidOrThrow(ctx, key, validation, true)) return;
            try namespace.put(ctx.vm, key, entry);
            if (register_func) |f| f(ctxt, ns, key);
        }
        namespace.mode = .set;
    } else if (name) |n| {
        if (!nameValid(n, validation)) return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #1 ($restrict) must be a valid callback name", .{dom.label(ctx)});
        const v = try dom.ownedString(ctx, n);
        defer v.string.release();
        if (try callableError(ctx, v)) |err| {
            defer ctx.allocator.free(err);
            return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($restrict) must be a callable, {s}", .{ dom.label(ctx), err });
        }
        try namespace.put(ctx.vm, n, v);
        if (register_func) |f| f(ctxt, ns, n);
        namespace.mode = .set;
    } else {
        namespace.mode = .all;
    }
}

// php_dom_xpath_callbacks_update_single_method_handler
pub fn updateSingleMethodHandler(ctx: *NativeContext, registry: *Callbacks, ctxt: ?*c.xmlXPathContext, ns: []const u8, name: []const u8, callable: Value, validation: NameValidation, register_func: ?RegisterFn) RuntimeError!void {
    if (!try nameValidOrThrow(ctx, name, validation, false)) return;
    const namespace = try registry.ensureNs(ns);
    try namespace.put(ctx.vm, name, callable);
    if (register_func) |f| f(ctxt, ns, name);
    namespace.mode = .set;
}

pub const ProxyFactory = *const fn (*NativeContext, *c.xmlNode, *DomObject) RuntimeError!Value;

// php_dom_xpath_callback_fetch_args: popped in reverse
fn fetchArgs(ctx: *NativeContext, ctxt: *c.xmlXPathParserContext, params: []Value, mode: EvaluationMode, i: *DomObject, proxy_factory: ProxyFactory) RuntimeError!void {
    var idx = params.len;
    while (idx > 0) {
        idx -= 1;
        const obj = c.valuePop(ctxt);
        defer c.xmlXPathFreeObject(obj);
        const param = &params[idx];
        switch (obj.*.type) {
            c.XPATH_STRING => param.* = try dom.ownedString(ctx, dom.span(obj.*.stringval)),
            c.XPATH_BOOLEAN => param.* = .{ .bool = obj.*.boolval != 0 },
            c.XPATH_NUMBER => param.* = .{ .float = obj.*.floatval },
            c.XPATH_NODESET => switch (mode) {
                .nodeset_to_string => {
                    const s = c.xmlXPathCastToString(obj);
                    defer c.xmlFree.?(s);
                    param.* = try dom.ownedString(ctx, dom.span(s));
                },
                .nodeset_to_nodeset => {
                    const arr = try ctx.vm.allocArray();
                    arr.retain();
                    param.* = .{ .array = arr };
                    if (obj.*.nodesetval) |set| {
                        for (0..@intCast(set.*.nodeNr)) |j| {
                            const n: *c.xmlNode = set.*.nodeTab[j];
                            var child: Value = undefined;
                            if (n.type == c.XML_NAMESPACE_DECL) {
                                const original: *c.xmlNs = @ptrCast(n);
                                const parent_v = try proxy_factory(ctx, @ptrCast(@alignCast(n._private)), i);
                                // the fake declaration takes this reference
                                parent_v.object.retain();
                                const parent_intern = dom.intern(parent_v.object).?;
                                child = try dom.createFakeNamespaceDecl(ctx, dom.getNode(parent_intern), original, parent_intern);
                            } else {
                                child = try proxy_factory(ctx, n, i);
                            }
                            try arr.append(ctx.allocator, child);
                        }
                    }
                },
            },
            else => {
                const s = c.xmlXPathCastToString(obj);
                defer c.xmlFree.?(s);
                param.* = try dom.ownedString(ctx, dom.span(s));
            },
        }
    }
}

// php_dom_xpath_callback_cleanup_args
fn cleanupArgs(vm: *VM, registry: *Callbacks, params: []Value) void {
    for (params) |p| {
        if (p == .object or p == .array) registry.keep(vm, p) catch {};
        vm.releaseValue(p);
    }
}

fn convertToString(vm: *VM, v: Value) RuntimeError![]const u8 {
    if (v == .array) {
        try vm.emitWarning("Array to string conversion");
        return "Array";
    }
    return vm.valueToString(v);
}

// php_dom_xpath_callback_dispatch: false when it failed
fn dispatch(ctx: *NativeContext, registry: *Callbacks, ns: ?*CallbackNs, ctxt: *c.xmlXPathParserContext, params: []Value, function_name: []const u8) RuntimeError!bool {
    const vm = ctx.vm;
    const namespace = ns orelse {
        try vm.setPendingException("Error", "No callbacks were registered");
        return false;
    };
    var retval: Value = undefined;
    switch (namespace.mode) {
        .none => {
            try vm.setPendingException("Error", "No callbacks were registered");
            return false;
        },
        .all => {
            const name_v = try dom.ownedString(ctx, function_name);
            defer name_v.string.release();
            retval = ctx.invokeUncheckedCallable(name_v, params) catch return false;
            if (vm.pending_exception != null) return false;
        },
        .set => {
            const callable = namespace.functions.get(function_name) orelse {
                const msg = try std.fmt.allocPrint(ctx.allocator, "No callback handler \"{s}\" registered", .{function_name});
                defer ctx.allocator.free(msg);
                try vm.setPendingException("Error", msg);
                return false;
            };
            retval = ctx.invokeCallable(callable, params) catch return false;
        },
    }
    VM.retainValue(retval);
    defer vm.releaseValue(retval);
    switch (retval) {
        .undef => {},
        .object => |o| {
            if (vm.isInstanceOf(o.class_name, if (ctxt.*.context.*.doc != null and dom.followSpecNode(@ptrCast(ctxt.*.context.*.doc))) "Dom\\Node" else "DOMNode")) {
                try registry.keep(vm, retval);
                const nodep = dom.getNode(dom.intern(o));
                _ = c.valuePush(ctxt, c.xmlXPathNewNodeSet(nodep));
            } else {
                try vm.setPendingException("TypeError", "Only objects that are instances of DOM nodes can be converted to an XPath expression");
                return false;
            }
        },
        .bool => |b| _ = c.valuePush(ctxt, c.xmlXPathNewBoolean(@intFromBool(b))),
        else => {
            const s = try convertToString(vm, retval);
            const z = try dom.zstr(ctx, s);
            _ = c.valuePush(ctxt, c.xmlXPathNewString(z.ptr));
        },
    }
    return true;
}

fn pushSentinel(ctxt: *c.xmlXPathParserContext) void {
    _ = c.valuePush(ctxt, c.xmlXPathNewString(""));
}

// php_dom_xpath_callbacks_call_php_ns
pub fn callPhpNs(ctx: *NativeContext, registry: *Callbacks, ctxt: *c.xmlXPathParserContext, num_args: c_int, mode: EvaluationMode, i: *DomObject, proxy_factory: ProxyFactory) RuntimeError!void {
    if (num_args == 0) {
        try ctx.vm.setPendingException("Error", "Function name must be passed as the first argument");
        pushSentinel(ctxt);
        return;
    }
    const param_count: usize = @intCast(num_args - 1);
    const params = try ctx.allocator.alloc(Value, param_count);
    defer ctx.allocator.free(params);
    @memset(params, .null);
    try fetchArgs(ctx, ctxt, params, mode, i, proxy_factory);
    defer cleanupArgs(ctx.vm, registry, params);
    const obj = c.valuePop(ctxt);
    defer c.xmlXPathFreeObject(obj);
    if (obj.*.stringval == null) {
        try ctx.vm.setPendingException("TypeError", "Handler name must be a string");
        pushSentinel(ctxt);
        return;
    }
    if (!try dispatch(ctx, registry, registry.php_ns, ctxt, params, dom.span(obj.*.stringval))) pushSentinel(ctxt);
}

// php_dom_xpath_callbacks_call_custom_ns
pub fn callCustomNs(ctx: *NativeContext, registry: *Callbacks, ctxt: *c.xmlXPathParserContext, num_args: c_int, mode: EvaluationMode, i: *DomObject, proxy_factory: ProxyFactory) RuntimeError!void {
    const param_count: usize = @intCast(num_args);
    const params = try ctx.allocator.alloc(Value, param_count);
    defer ctx.allocator.free(params);
    @memset(params, .null);
    try fetchArgs(ctx, ctxt, params, mode, i, proxy_factory);
    defer cleanupArgs(ctx.vm, registry, params);
    const namespace = dom.span(ctxt.context.*.functionURI);
    const ns = registry.namespaces.get(namespace);
    if (!try dispatch(ctx, registry, ns, ctxt, params, dom.span(ctxt.context.*.function))) pushSentinel(ctxt);
}
