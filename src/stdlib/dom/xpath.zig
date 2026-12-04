// php's ext/dom/xpath.c: DOMXPath

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const callbacks = @import("xpath_callbacks.zig");
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpArray = dom.PhpArray;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

const allocator = std.heap.c_allocator;

// dom_xpath_object's own fields; the context is php's dom.ptr
pub const XPathState = struct {
    ctx: ?*c.xmlXPathContext = null,
    callbacks: callbacks.Callbacks = .{},
    evaluation_depth: u32 = 0,
    register_node_ns: bool = true,
};

// dom_xpath_objects_new
pub fn objectsNew(_: *VM, i: *DomObject) RuntimeError!void {
    const x = allocator.create(XPathState) catch return error.OutOfMemory;
    x.* = .{};
    i.xpath = x;
}

// dom_xpath_objects_free_storage
pub fn objectsFree(vm: ?*VM, i: *DomObject) void {
    const x = i.xpath orelse return;
    if (x.ctx) |ctx| {
        c.xmlXPathFreeContext(ctx);
        _ = libxml.decrementDocRef(&i.nobj);
    }
    x.callbacks.deinit(vm);
    allocator.destroy(x);
    i.xpath = null;
}

fn internFromEntry(entry: Value, doc: *c.xmlDoc) ?*DomObject {
    switch (entry) {
        .object => |o| if (dom.intern(o)) |obj| {
            if (obj.nobj.document) |d| if (d.ptr == doc) return obj;
        },
        .array => |arr| for (arr.entries.items) |e| {
            if (internFromEntry(if (e.ref) |r| r.* else e.value, doc)) |obj| return obj;
        },
        else => {},
    }
    return null;
}

// dom_xpath_intern_for_doc: an object of the node's document, for the
// classmap and document a new object takes
fn internForDoc(i: *DomObject, doc: ?*c.xmlDoc) *DomObject {
    const d = doc orelse return i;
    if (i.nobj.document) |ref| if (ref.ptr == d) return i;
    if (i.xpath) |x| if (x.callbacks.node_list) |list| {
        for (list.entries.items) |e| {
            if (internFromEntry(if (e.ref) |r| r.* else e.value, d)) |obj| return obj;
        }
    };
    return i;
}

// dom_xpath_proxy_factory
fn proxyFactory(ctx: *NativeContext, node: *c.xmlNode, i: *DomObject) RuntimeError!Value {
    return dom.createObject(ctx, node, internForDoc(i, node.doc));
}

fn extFetchIntern(ctxt: *c.xmlXPathParserContext) ?*DomObject {
    if (libxml.activeVm() == null) return null;
    const ud = ctxt.context.*.userData orelse return null;
    return @ptrCast(@alignCast(ud));
}

fn extFunctionPhp(ctxt_opt: ?*c.xmlXPathParserContext, nargs: c_int, mode: callbacks.EvaluationMode) void {
    const ctxt = ctxt_opt orelse return;
    const vm = libxml.activeVm() orelse return callbacks.cleanArgumentStack(ctxt, @intCast(nargs));
    const i = extFetchIntern(ctxt) orelse return callbacks.cleanArgumentStack(ctxt, @intCast(nargs));
    var ctx = vm.makeContext(libxml.activeFunction(vm));
    callbacks.callPhpNs(&ctx, &i.xpath.?.callbacks, ctxt, nargs, mode, i, proxyFactory) catch {};
}

fn extFunctionStringPhp(ctxt: ?*c.xmlXPathParserContext, nargs: c_int) callconv(.c) void {
    extFunctionPhp(ctxt, nargs, .nodeset_to_string);
}

fn extFunctionObjectPhp(ctxt: ?*c.xmlXPathParserContext, nargs: c_int) callconv(.c) void {
    extFunctionPhp(ctxt, nargs, .nodeset_to_nodeset);
}

fn extFunctionTrampoline(ctxt_opt: ?*c.xmlXPathParserContext, nargs: c_int) callconv(.c) void {
    const ctxt = ctxt_opt orelse return;
    const vm = libxml.activeVm() orelse return callbacks.cleanArgumentStack(ctxt, @intCast(nargs));
    const i = extFetchIntern(ctxt) orelse return callbacks.cleanArgumentStack(ctxt, @intCast(nargs));
    var ctx = vm.makeContext(libxml.activeFunction(vm));
    callbacks.callCustomNs(&ctx, &i.xpath.?.callbacks, ctxt, nargs, .nodeset_to_nodeset, i, proxyFactory) catch {};
}

fn xpathOf(ctx: *NativeContext) RuntimeError!*DomObject {
    libxml.activate(ctx.vm);
    return dom.ensure(ctx.vm, dom.thisObject(ctx).?);
}

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return constructAs(ctx, a, "DOMDocument");
}

pub fn modernConstruct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return constructAs(ctx, a, "Dom\\Document");
}

fn constructAs(ctx: *NativeContext, a: []const Value, document_ce: []const u8) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const doc = try p.object(0, "document", document_ce);
    const register_node_ns = if (p.has(1)) try p.boolean(1, "registerNodeNS", true) else true;
    const i = try xpathOf(ctx);
    const x = i.xpath.?;
    if (x.evaluation_depth > 0) {
        return dom.throwFmt(ctx, "Error", "Cannot call {s}::__construct() while an XPath evaluation is in progress", .{dom.thisObject(ctx).?.class_name});
    }
    const got = try dom.getObj(ctx, doc);
    const docp: *c.xmlDoc = @ptrCast(got.node);
    const xctx = c.xmlXPathNewContext(docp) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    if (x.ctx) |oldctx| {
        _ = libxml.decrementDocRef(&i.nobj);
        c.xmlXPathFreeContext(oldctx);
        x.callbacks.deinit(ctx.vm);
        x.callbacks = .{};
    }
    _ = c.xmlXPathRegisterFuncNS(xctx, "functionString", "http://php.net/xpath", extFunctionStringPhp);
    _ = c.xmlXPathRegisterFuncNS(xctx, "function", "http://php.net/xpath", extFunctionObjectPhp);
    x.ctx = xctx;
    xctx.*.userData = i;
    i.nobj.document = got.intern.nobj.document;
    x.register_node_ns = register_node_ns;
    _ = libxml.incrementDocRef(&i.nobj, docp);
    return dom.null_result;
}

pub fn documentRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    var docp: ?*c.xmlDoc = null;
    if (i.xpath) |x| if (x.ctx) |xc| {
        docp = xc.*.doc;
    };
    const d = docp orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    return dom.createObject(ctx, @ptrCast(d), i);
}

pub fn registerNodeNsRead(_: *NativeContext, i: *DomObject) RuntimeError!Value {
    return .{ .bool = if (i.xpath) |x| x.register_node_ns else true };
}

pub fn registerNodeNsWrite(_: *NativeContext, i: *DomObject, v: Value) RuntimeError!void {
    if (i.xpath) |x| x.register_node_ns = v.isTruthy();
}

fn invalidContext(ctx: *NativeContext) RuntimeError!NativeResult {
    return dom.throwFmt(ctx, "Error", "Invalid XPath Context", .{});
}

pub fn registerNamespace(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const prefix = try dom.zstr(ctx, try p.str(0, "prefix"));
    const ns_uri = try dom.zstr(ctx, try p.str(1, "namespace"));
    const i = try xpathOf(ctx);
    const xc = i.xpath.?.ctx orelse return invalidContext(ctx);
    return dom.boolResult(c.xmlXPathRegisterNs(xc, prefix.ptr, ns_uri.ptr) == 0);
}

const EvalType = enum { query, evaluate };

// php_xpath_eval
fn xpathEval(ctx: *NativeContext, a: []const Value, eval_type: EvalType, modern: bool) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const i = try xpathOf(ctx);
    const x = i.xpath.?;
    const expr = try dom.zstr(ctx, try p.str(0, "expression"));
    const context = if (p.has(1)) (if (modern) try p.objectOrNull(1, "contextNode", "Dom\\Node") else try p.objectOrNull(1, "contextNode", "DOMNode")) else null;
    const register_node_ns = if (p.has(2)) try p.boolean(2, "registerNodeNS", true) else x.register_node_ns;
    const ctxp = x.ctx orelse return invalidContext(ctx);
    const docp: *c.xmlDoc = ctxp.*.doc orelse {
        if (modern) return dom.throwFmt(ctx, "Error", "Invalid XPath Document Pointer", .{});
        try dom.warn(ctx, "Invalid XPath Document Pointer", .{});
        return dom.false_result;
    };
    var nodep: ?*c.xmlNode = null;
    if (context) |cobj| nodep = (try dom.getObj(ctx, cobj)).node;
    if (nodep == null) nodep = c.xmlDocGetRootElement(docp);
    if (nodep) |n| if (n.doc != docp) return dom.throwFmt(ctx, "Error", "Node from wrong document", .{});

    const old_node = ctxp.*.node;
    const old_namespaces = ctxp.*.namespaces;
    const old_nsnr = ctxp.*.nsNr;
    ctxp.*.node = nodep;
    var in_scope: ?dom.nsc.InScopeNs = null;
    if (register_node_ns and nodep != null) {
        in_scope = if (modern) dom.nsc.getInScopeNs(dom.nsc.getNsMapper(i), nodep.?, false) else dom.nsc.getInScopeNsLegacy(nodep.?);
        ctxp.*.namespaces = @ptrCast(in_scope.?.list.ptr);
        ctxp.*.nsNr = @intCast(in_scope.?.list.len);
    }
    x.evaluation_depth += 1;
    const xpathobjp = c.xmlXPathEvalExpression(expr.ptr, ctxp);
    x.evaluation_depth -= 1;
    ctxp.*.node = old_node;
    ctxp.*.namespaces = old_namespaces;
    ctxp.*.nsNr = old_nsnr;
    if (in_scope) |*s| s.deinit();
    try dom.checkDeferred(ctx);

    const obj = xpathobjp orelse {
        if (modern) {
            if (ctx.vm.pending_exception == null) return dom.throwFmt(ctx, "Error", "Could not evaluate XPath expression", .{});
            return error.RuntimeError;
        }
        // libxml already warned
        return dom.false_result;
    };
    defer c.xmlXPathFreeObject(obj);
    const xpath_type: @TypeOf(obj.*.type) = if (eval_type == .query) @intCast(c.XPATH_NODESET) else obj.*.type;
    switch (xpath_type) {
        c.XPATH_NODESET => {
            const arr = try ctx.vm.allocArray();
            arr.retain();
            var arr_owned = true;
            defer if (arr_owned) ctx.vm.releaseValue(.{ .array = arr });
            if (obj.*.type == c.XPATH_NODESET) if (obj.*.nodesetval) |set| {
                for (0..@intCast(set.*.nodeNr)) |idx| {
                    const node: *c.xmlNode = set.*.nodeTab[idx];
                    var child: Value = undefined;
                    if (node.type == c.XML_NAMESPACE_DECL and modern) {
                        if (ctx.vm.pending_exception == null) {
                            try dom.throwErrorMsg(ctx, .not_supported, "The namespace axis is not well-defined in the living DOM specification. Use Dom\\Element::getInScopeNamespaces() or Dom\\Element::getDescendantNamespaces() instead.", true);
                        }
                        break;
                    }
                    if (node.type == c.XML_NAMESPACE_DECL) {
                        const nsparent: *c.xmlNode = @ptrCast(@alignCast(node._private));
                        const original: *c.xmlNs = @ptrCast(node);
                        // the parent's object outlives the fake declaration
                        const parent_v = try dom.createObject(ctx, nsparent, internForDoc(i, nsparent.doc));
                        parent_v.object.retain();
                        child = try dom.createFakeNamespaceDecl(ctx, nsparent, original, dom.intern(parent_v.object).?);
                    } else {
                        child = try dom.createObject(ctx, node, internForDoc(i, node.doc));
                    }
                    try arr.append(ctx.allocator, child);
                }
            };
            const list = try ctx.createObject(if (modern) "Dom\\NodeList" else "DOMNodeList");
            const li = try dom.ensure(ctx.vm, list);
            const map = li.map.?;
            map.array = arr;
            arr_owned = false;
            map.handler = &obj_map.nodeset;
            return NativeResult.borrowed(.{ .object = list });
        },
        c.XPATH_BOOLEAN => return dom.boolResult(obj.*.boolval != 0),
        c.XPATH_NUMBER => return NativeResult.scalar(.{ .float = obj.*.floatval }),
        c.XPATH_STRING => return dom.cstrResult(ctx, obj.*.stringval),
        else => return dom.null_result,
    }
}

pub fn query(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return xpathEval(ctx, a, .query, false);
}

pub fn evaluate(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return xpathEval(ctx, a, .evaluate, false);
}

pub fn modernQuery(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return xpathEval(ctx, a, .query, true);
}

pub fn modernEvaluate(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return xpathEval(ctx, a, .evaluate, true);
}

pub fn registerPhpFunctions(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const i = try xpathOf(ctx);
    const arg: Value = if (a.len > 0) a[0] else .null;
    var name: ?[]const u8 = null;
    var ht: ?*PhpArray = null;
    switch (arg) {
        .null => {},
        .array => |arr| ht = arr,
        else => name = try dom.args(ctx, a).strAs(0, "restrict", "array|string|null"),
    }
    try callbacks.updateMethodHandler(ctx, &i.xpath.?.callbacks, i.xpath.?.ctx, null, name, ht, .nulls, null);
    return dom.null_result;
}

fn registerFuncInCtx(ctxt: ?*c.xmlXPathContext, ns: ?[]const u8, name: []const u8) void {
    var nbuf: [512]u8 = undefined;
    var sbuf: [2048]u8 = undefined;
    const name_z = std.fmt.bufPrintSentinel(&nbuf, "{s}", .{name}, 0) catch return;
    const ns_z = std.fmt.bufPrintSentinel(&sbuf, "{s}", .{ns orelse ""}, 0) catch return;
    _ = c.xmlXPathRegisterFuncNS(ctxt, name_z.ptr, ns_z.ptr, extFunctionTrampoline);
}

pub fn registerPhpFunctionNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const namespace = try p.path(0, "namespaceURI");
    const name = try p.path(1, "name");
    const callable: Value = if (a.len > 2) a[2] else .null;
    const i = try xpathOf(ctx);
    if (std.mem.eql(u8, namespace, "http://php.net/xpath")) {
        return p.valueError(0, "namespaceURI", "must not be \"http://php.net/xpath\" because it is reserved by PHP");
    }
    try callbacks.updateSingleMethodHandler(ctx, &i.xpath.?.callbacks, i.xpath.?.ctx, namespace, name, callable, .ncname, registerFuncInCtx);
    return dom.null_result;
}

pub fn quote(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const input = try dom.args(ctx, a).path(0, "str");
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(ctx.allocator);
    if (std.mem.indexOfScalar(u8, input, '\'') == null) {
        try out.append(ctx.allocator, '\'');
        try out.appendSlice(ctx.allocator, input);
        try out.append(ctx.allocator, '\'');
    } else if (std.mem.indexOfScalar(u8, input, '"') == null) {
        try out.append(ctx.allocator, '"');
        try out.appendSlice(ctx.allocator, input);
        try out.append(ctx.allocator, '"');
    } else {
        // the concat() trick
        try out.appendSlice(ctx.allocator, "concat(");
        var ptr: usize = 0;
        while (ptr < input.len) {
            const rest = input[ptr..];
            const to_single = std.mem.indexOfScalar(u8, rest, '\'') orelse rest.len;
            const to_double = std.mem.indexOfScalar(u8, rest, '"') orelse rest.len;
            const until = @max(to_single, to_double);
            const q: u8 = if (to_single > to_double) '\'' else '"';
            try out.append(ctx.allocator, q);
            try out.appendSlice(ctx.allocator, rest[0..until]);
            try out.append(ctx.allocator, q);
            ptr += until;
            try out.append(ctx.allocator, ',');
        }
        out.items[out.items.len - 1] = ')';
    }
    return dom.strResult(ctx, out.items);
}

pub const props = [_]dom.Prop{
    .{ .name = "document", .read = documentRead, .decl = "DOMXPath" },
    .{ .name = "registerNodeNamespaces", .read = registerNodeNsRead, .write = registerNodeNsWrite, .type = "bool", .decl = "DOMXPath" },
};

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
    .{ .name = "evaluate", .func = evaluate },
    .{ .name = "query", .func = query },
    .{ .name = "registerNamespace", .func = registerNamespace },
    .{ .name = "registerPhpFunctions", .func = registerPhpFunctions },
    .{ .name = "registerPhpFunctionNS", .func = registerPhpFunctionNS },
    .{ .name = "quote", .func = quote, .is_static = true },
};
