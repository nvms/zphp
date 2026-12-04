// php's ext/dom/entity.c: DOMEntity, an entity declaration of a dtd

const dom = @import("php_dom.zig");
const c = dom.c;
const node = @import("node.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

fn entity(ctx: *NativeContext, i: *DomObject) RuntimeError!*c.xmlEntity {
    return @ptrCast(try dom.propNode(ctx, i));
}

pub fn publicIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e = try entity(ctx, i);
    if (e.etype != c.XML_EXTERNAL_GENERAL_UNPARSED_ENTITY or e.ExternalID == null) return .null;
    return dom.ownedString(ctx, span(e.ExternalID));
}

pub fn systemIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e = try entity(ctx, i);
    if (e.etype != c.XML_EXTERNAL_GENERAL_UNPARSED_ENTITY) return .null;
    return dom.ownedString(ctx, span(e.SystemID));
}

pub fn notationNameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e = try entity(ctx, i);
    if (e.etype != c.XML_EXTERNAL_GENERAL_UNPARSED_ENTITY) return .null;
    return dom.ownedString(ctx, if (e.content != null) span(e.content) else "");
}

pub fn actualEncodingRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMEntity::$actualEncoding is deprecated");
    return .null;
}

pub fn encodingRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMEntity::$encoding is deprecated");
    return .null;
}

pub fn versionRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMEntity::$version is deprecated");
    return .null;
}

pub const props = [_]dom.Prop{
    .{ .name = "publicId", .read = publicIdRead, .decl = "DOMEntity" },
    .{ .name = "systemId", .read = systemIdRead, .decl = "DOMEntity" },
    .{ .name = "notationName", .read = notationNameRead, .decl = "DOMEntity" },
    .{ .name = "actualEncoding", .read = actualEncodingRead, .decl = "DOMEntity" },
    .{ .name = "encoding", .read = encodingRead, .decl = "DOMEntity" },
    .{ .name = "version", .read = versionRead, .decl = "DOMEntity" },
} ++ node.props;
