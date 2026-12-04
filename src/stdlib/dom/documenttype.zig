// php's ext/dom/documenttype.c: DOMDocumentType, which only describes a dtd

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

pub fn strOrEmpty(ctx: *NativeContext, s: [*c]const u8) RuntimeError!Value {
    return dom.ownedString(ctx, if (s != null) span(s) else "");
}

pub fn nameRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    return strOrEmpty(ctx, (try dtd(ctx, i)).name);
}

// dom_get_dtd_namednodemap_ce: by the class of the doctype object
fn dtdMapClass(ctx: *NativeContext, i: *DomObject) []const u8 {
    return if (ctx.vm.isInstanceOf(i.obj().class_name, "Dom\\DocumentType")) "Dom\\DtdNamedNodeMap" else "DOMNamedNodeMap";
}

pub fn entitiesRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const d = try dtd(ctx, i);
    return node.newMap(ctx, dtdMapClass(ctx, i), i, @ptrCast(d.entities), null, null, &obj_map.entities);
}

pub fn notationsRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const d = try dtd(ctx, i);
    return node.newMap(ctx, dtdMapClass(ctx, i), i, @ptrCast(d.notations), null, null, &obj_map.notations);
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
