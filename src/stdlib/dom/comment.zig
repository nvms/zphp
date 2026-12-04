// php's ext/dom/comment.c: DOMComment, a character data node with its own
// constructor
const dom = @import("php_dom.zig");
const c = dom.c;
const node = @import("node.zig");
const characterdata = @import("characterdata.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const value: ?[:0]const u8 = if (p.has(0)) try dom.zstr(ctx, try p.str(0, "data")) else null;
    return characterdata.constructWith(ctx, c.xmlNewComment(if (value) |v| v.ptr else null));
}

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
};

pub const props = characterdata.props;
