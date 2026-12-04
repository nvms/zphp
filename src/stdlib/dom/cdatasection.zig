// php's ext/dom/cdatasection.c: DOMCdataSection, a text node with its own
// constructor
const dom = @import("php_dom.zig");
const c = dom.c;
const node = @import("node.zig");
const characterdata = @import("characterdata.zig");
const text = @import("text.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const s = try dom.args(ctx, a).str(0, "data");
    const z = try dom.zstr(ctx, s);
    return characterdata.constructWith(ctx, c.xmlNewCDataBlock(null, z.ptr, @intCast(@min(s.len, characterdata.int_max))));
}

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
};

pub const props = text.props;
