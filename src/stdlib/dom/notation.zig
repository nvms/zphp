// php's ext/dom/notation.c: DOMNotation, a notation declaration of a dtd

const dom = @import("php_dom.zig");
const c = dom.c;
const node = @import("node.zig");
const documenttype = @import("documenttype.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

pub fn publicIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e: *c.xmlEntity = @ptrCast(try dom.propNode(ctx, i));
    return documenttype.strOrEmpty(ctx, e.ExternalID);
}

pub fn systemIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e: *c.xmlEntity = @ptrCast(try dom.propNode(ctx, i));
    return documenttype.strOrEmpty(ctx, e.SystemID);
}

pub const props = [_]dom.Prop{
    .{ .name = "publicId", .read = publicIdRead, .decl = "DOMNotation" },
    .{ .name = "systemId", .read = systemIdRead, .decl = "DOMNotation" },
} ++ node.props;
