// php's ext/dom/parentnode/css_selectors.c: querySelector(All), matches
// and closest through lexbor's css parser and php's selector matcher

const std = @import("std");
const dom = @import("../php_dom.zig");
const c = dom.c;
const lx = @import("c_lexbor");
const sel = @import("../lexbor_selectors.zig");
const obj_map = @import("../obj_map.zig");
const vm_mod = @import("../../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../../runtime/native_result.zig").NativeResult;
const Value = @import("../../../runtime/value.zig").Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

fn quirksOpt(options: u32, intern: *const DomObject) u32 {
    if (intern.nobj.document) |d| {
        if (d.quirks_mode != .no_quirks) return options | sel.opt_quirks_mode;
    }
    return options;
}

const AllCtx = struct {
    native: *NativeContext,
    list: *@import("../../../runtime/value.zig").PhpArray,
    intern: *DomObject,
    failed: bool = false,
};

const MatchesCtx = struct {
    reference: *const c.xmlNode,
    result: bool = false,
};

fn findSingleCallback(node: *const c.xmlNode, _: lx.lxb_css_selector_specificity_t, ctx: ?*anyopaque) sel.Status {
    const result: *?*c.xmlNode = @ptrCast(@alignCast(ctx.?));
    result.* = @constCast(node);
    return sel.status_stop;
}

fn findArrayCallback(node: *const c.xmlNode, _: lx.lxb_css_selector_specificity_t, ctx: ?*anyopaque) sel.Status {
    const qsa: *AllCtx = @ptrCast(@alignCast(ctx.?));
    const object = dom.createObject(qsa.native, @constCast(node), qsa.intern) catch {
        qsa.failed = true;
        return sel.status_stop;
    };
    qsa.list.append(qsa.native.allocator, object) catch {
        dom.dropValue(qsa.native.vm, object);
        qsa.failed = true;
        return sel.status_stop;
    };
    return sel.status_ok;
}

fn findMatchesCallback(node: *const c.xmlNode, _: lx.lxb_css_selector_specificity_t, ctx: ?*anyopaque) sel.Status {
    const m: *MatchesCtx = @ptrCast(@alignCast(ctx.?));
    if (node == m.reference) {
        m.result = true;
        return sel.status_stop;
    }
    return sel.status_ok;
}

const Parsed = struct {
    parser: lx.lxb_css_parser_t,
    selectors: sel.Selectors,
    list: ?*lx.lxb_css_selector_list_t,

    // dom_selector_cleanup
    fn deinit(self: *Parsed) void {
        if (self.list) |l| lx.lxb_css_selector_list_destroy_memory(l);
        self.selectors.destroy();
        _ = lx.lxb_css_parser_destroy(&self.parser, false);
    }
};

// dom_parse_selector
fn parseSelector(ctx: *NativeContext, p: *Parsed, selectors_str: []const u8, options: u32, intern: *const DomObject) RuntimeError!void {
    p.parser = std.mem.zeroes(lx.lxb_css_parser_t);
    std.debug.assert(lx.lxb_css_parser_init(&p.parser, null) == sel.status_ok);
    p.selectors = .{ .native = ctx };
    std.debug.assert(p.selectors.init() == sel.status_ok);
    p.selectors.options = quirksOpt(options, intern);
    p.list = lx.lxb_css_selectors_parse(&p.parser, selectors_str.ptr, selectors_str.len);
    if (p.list == null) {
        const messages = &p.parser.log.*.messages;
        if (lx.lexbor_array_obj_length_noi(messages) > 0) {
            const msg: *lx.lxb_css_log_message_t = @ptrCast(@alignCast(lx.lexbor_array_obj_get_noi(messages, 0).?));
            const text = if (msg.text.data == null) "" else msg.text.data[0..msg.text.length];
            const error_msg = std.fmt.allocPrint(ctx.allocator, "Invalid selector ({s})", .{text}) catch return error.OutOfMemory;
            defer ctx.allocator.free(error_msg);
            try dom.throwErrorMsg(ctx, .syntax, error_msg, true);
        } else {
            try dom.throwErrorMsg(ctx, .syntax, "Invalid selector", true);
        }
    }
}

// dom_check_css_execution_status
fn checkExecutionStatus(ctx: *NativeContext, status: sel.Status) RuntimeError!sel.Status {
    if (status != sel.status_ok and status != sel.status_stop) {
        return dom.args(ctx, &.{}).valueError(0, "selectors", "contains an unsupported selector");
    }
    return sel.status_ok;
}

// dom_query_selector_common
fn queryCommon(ctx: *NativeContext, root: *const c.xmlNode, intern: *const DomObject, selectors_str: []const u8, cb: sel.Callback, cb_ctx: ?*anyopaque, options: u32) RuntimeError!sel.Status {
    var p: Parsed = undefined;
    p.list = null;
    defer p.deinit();
    try parseSelector(ctx, &p, selectors_str, options, intern);
    const list = p.list orelse return sel.status_error;
    return checkExecutionStatus(ctx, sel.find(&p.selectors, root, list, cb, cb_ctx));
}

// https://dom.spec.whatwg.org/#dom-parentnode-queryselector
pub fn querySelector(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    var result: ?*c.xmlNode = null;
    const status = try queryCommon(ctx, thisp, intern, selectors, findSingleCallback, @ptrCast(&result), sel.opt_match_first);
    if (status != sel.status_ok) return dom.null_result;
    const node = result orelse return dom.null_result;
    return dom.retObj(ctx, node, intern);
}

// https://dom.spec.whatwg.org/#dom-parentnode-queryselectorall
pub fn querySelectorAll(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    const arr = try ctx.vm.allocArray();
    arr.retain();
    var arr_owned = true;
    defer if (arr_owned) ctx.vm.releaseValue(.{ .array = arr });
    var all: AllCtx = .{ .native = ctx, .list = arr, .intern = intern };
    const status = try queryCommon(ctx, thisp, intern, selectors, findArrayCallback, @ptrCast(&all), sel.opt_match_first);
    if (all.failed) return error.RuntimeError;
    if (status != sel.status_ok) return error.RuntimeError;
    const list = try ctx.createObject("Dom\\NodeList");
    const li = try dom.ensure(ctx.vm, list);
    const map = li.map.?;
    map.array = arr;
    arr_owned = false;
    map.handler = &obj_map.nodeset;
    return NativeResult.borrowed(.{ .object = list });
}

// https://dom.spec.whatwg.org/#dom-element-matches
pub fn matches(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    var m: MatchesCtx = .{ .reference = thisp };
    var p: Parsed = undefined;
    p.list = null;
    defer p.deinit();
    try parseSelector(ctx, &p, selectors, sel.opt_match_first, intern);
    const list = p.list orelse return error.RuntimeError;
    _ = try checkExecutionStatus(ctx, sel.matchNode(&p.selectors, thisp, list, findMatchesCallback, @ptrCast(&m)));
    return dom.boolResult(m.result);
}

// https://dom.spec.whatwg.org/#dom-element-closest
pub fn closest(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    var p: Parsed = undefined;
    p.list = null;
    defer p.deinit();
    try parseSelector(ctx, &p, selectors, sel.opt_match_first, intern);
    const list = p.list orelse return error.RuntimeError;
    var current: ?*c.xmlNode = thisp;
    while (current) |cur| : (current = cur.parent) {
        var m: MatchesCtx = .{ .reference = cur };
        _ = try checkExecutionStatus(ctx, sel.matchNode(&p.selectors, cur, list, findMatchesCallback, @ptrCast(&m)));
        if (m.result) return dom.retObj(ctx, cur, intern);
    }
    return dom.null_result;
}
