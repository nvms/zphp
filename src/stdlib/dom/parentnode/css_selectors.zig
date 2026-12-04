// php's ext/dom/parentnode/css_selectors.c: querySelector(All), matches
// and closest through lexbor's css parser and php's selector matcher

const std = @import("std");
const dom = @import("../php_dom.zig");
const c = dom.c;
const vm_mod = @import("../../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../../runtime/native_result.zig").NativeResult;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

fn unavailable(ctx: *NativeContext) RuntimeError!NativeResult {
    return dom.throwFmt(ctx, "Error", "CSS selectors are not available yet", .{});
}

pub fn querySelector(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    _ = thisp;
    _ = intern;
    _ = selectors;
    return unavailable(ctx);
}

pub fn querySelectorAll(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    _ = thisp;
    _ = intern;
    _ = selectors;
    return unavailable(ctx);
}

pub fn matches(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    _ = thisp;
    _ = intern;
    _ = selectors;
    return unavailable(ctx);
}

pub fn closest(ctx: *NativeContext, thisp: *c.xmlNode, intern: *DomObject, selectors: []const u8) RuntimeError!NativeResult {
    _ = thisp;
    _ = intern;
    _ = selectors;
    return unavailable(ctx);
}
