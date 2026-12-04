// php's ext/dom/processinginstruction.c: DOMProcessingInstruction

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const node = @import("node.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name = try dom.zstr(ctx, try p.str(0, "name"));
    const value: ?[:0]const u8 = if (p.has(1)) try dom.zstr(ctx, try p.str(1, "value")) else null;
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, true);
        return error.RuntimeError;
    }
    const nodep = c.xmlNewPI(name.ptr, if (value) |v| v.ptr else null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (dom.getNode(i) != null) libxml.nodeDecrementResource(&i.nobj);
    _ = libxml.incrementNodePtr(&i.nobj, nodep, &i.nobj);
    return dom.null_result;
}

pub fn targetRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return dom.ownedString(ctx, span(nodep.name));
}

pub fn dataRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const nodep = try dom.propNode(ctx, i);
    return dom.getContentValue(ctx, nodep, false);
}

pub fn dataWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const nodep = try dom.propNode(ctx, i);
    const s: []const u8 = if (newval == .string) newval.string.bytes() else "";
    const z = try dom.zstr(ctx, s);
    _ = c.xmlNodeSetContentLen(nodep, z.ptr, @truncate(@as(i64, @intCast(s.len))));
}

pub const props = [_]dom.Prop{
    .{ .name = "target", .read = targetRead, .decl = "DOMProcessingInstruction" },
    .{ .name = "data", .read = dataRead, .write = dataWrite, .type = "string", .decl = "DOMProcessingInstruction" },
} ++ node.props;

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
};
