// php's ext/dom/documenttype.c, entity.c and notation.c: DOMDocumentType,
// DOMEntity and DOMNotation, which only describe a dtd

const std = @import("std");
const dom = @import("php_dom.zig");
const c = dom.c;
const node = @import("node.zig");
const obj_map = @import("obj_map.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

fn dtd(ctx: *NativeContext, i: *DomObject) RuntimeError!*c.xmlDtd {
    return @ptrCast(try dom.propNode(ctx, i));
}

fn strOrEmpty(ctx: *NativeContext, s: [*c]const u8) RuntimeError!Value {
    return dom.ownedString(ctx, if (s != null) span(s) else "");
}

pub fn nameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return strOrEmpty(ctx, (try dtd(ctx, i)).name);
}

pub fn entitiesRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const d = try dtd(ctx, i);
    return node.newMap(ctx, "DOMNamedNodeMap", i, @ptrCast(d.entities), null, null, &obj_map.entities);
}

pub fn notationsRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const d = try dtd(ctx, i);
    return node.newMap(ctx, "DOMNamedNodeMap", i, @ptrCast(d.notations), null, null, &obj_map.notations);
}

pub fn publicIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return strOrEmpty(ctx, (try dtd(ctx, i)).ExternalID);
}

pub fn systemIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return strOrEmpty(ctx, (try dtd(ctx, i)).SystemID);
}

pub fn internalSubsetRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const d = try dtd(ctx, i);
    const doc: *c.xmlDoc = d.doc orelse return .null;
    const intsubset = c.xmlGetIntSubset(doc) orelse return .null;
    var buf: std.ArrayListUnmanaged(u8) = .empty;
    defer buf.deinit(ctx.allocator);
    var any = false;
    var cur: ?*c.xmlNode = intsubset.*.children;
    while (cur) |n| : (cur = n.*.next) {
        const out = c.xmlAllocOutputBuffer(null) orelse continue;
        c.xmlNodeDumpOutput(out, null, n, 0, 0, null);
        _ = c.xmlOutputBufferFlush(out);
        const size = c.xmlOutputBufferGetSize(out);
        if (size > 0) {
            try buf.appendSlice(ctx.allocator, @as([*]const u8, @ptrCast(c.xmlOutputBufferGetContent(out)))[0..size]);
            any = true;
        }
        _ = c.xmlOutputBufferClose(out);
    }
    if (!any) return .null;
    return dom.ownedString(ctx, buf.items);
}

pub const props = [_]dom.Prop{
    .{ .name = "name", .read = nameRead, .decl = "DOMDocumentType" },
    .{ .name = "entities", .read = entitiesRead, .decl = "DOMDocumentType" },
    .{ .name = "notations", .read = notationsRead, .decl = "DOMDocumentType" },
    .{ .name = "publicId", .read = publicIdRead, .decl = "DOMDocumentType" },
    .{ .name = "systemId", .read = systemIdRead, .decl = "DOMDocumentType" },
    .{ .name = "internalSubset", .read = internalSubsetRead, .decl = "DOMDocumentType" },
} ++ node.props;

// entity.c

fn entity(ctx: *NativeContext, i: *DomObject) RuntimeError!*c.xmlEntity {
    return @ptrCast(try dom.propNode(ctx, i));
}

pub fn entityPublicIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e = try entity(ctx, i);
    if (e.etype != c.XML_EXTERNAL_GENERAL_UNPARSED_ENTITY or e.ExternalID == null) return .null;
    return dom.ownedString(ctx, span(e.ExternalID));
}

pub fn entitySystemIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e = try entity(ctx, i);
    if (e.etype != c.XML_EXTERNAL_GENERAL_UNPARSED_ENTITY) return .null;
    return dom.ownedString(ctx, span(e.SystemID));
}

pub fn entityNotationNameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e = try entity(ctx, i);
    if (e.etype != c.XML_EXTERNAL_GENERAL_UNPARSED_ENTITY) return .null;
    return dom.ownedString(ctx, if (e.content != null) span(e.content) else "");
}

pub fn entityActualEncodingRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMEntity::$actualEncoding is deprecated");
    return .null;
}

pub fn entityEncodingRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMEntity::$encoding is deprecated");
    return .null;
}

pub fn entityVersionRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMEntity::$version is deprecated");
    return .null;
}

pub const entity_props = [_]dom.Prop{
    .{ .name = "publicId", .read = entityPublicIdRead, .decl = "DOMEntity" },
    .{ .name = "systemId", .read = entitySystemIdRead, .decl = "DOMEntity" },
    .{ .name = "notationName", .read = entityNotationNameRead, .decl = "DOMEntity" },
    .{ .name = "actualEncoding", .read = entityActualEncodingRead, .decl = "DOMEntity" },
    .{ .name = "encoding", .read = entityEncodingRead, .decl = "DOMEntity" },
    .{ .name = "version", .read = entityVersionRead, .decl = "DOMEntity" },
} ++ node.props;

// notation.c

pub fn notationPublicIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e: *c.xmlEntity = @ptrCast(try dom.propNode(ctx, i));
    return strOrEmpty(ctx, e.ExternalID);
}

pub fn notationSystemIdRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const e: *c.xmlEntity = @ptrCast(try dom.propNode(ctx, i));
    return strOrEmpty(ctx, e.SystemID);
}

pub const notation_props = [_]dom.Prop{
    .{ .name = "publicId", .read = notationPublicIdRead, .decl = "DOMNotation" },
    .{ .name = "systemId", .read = notationSystemIdRead, .decl = "DOMNotation" },
} ++ node.props;
