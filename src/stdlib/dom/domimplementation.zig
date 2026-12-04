// php's ext/dom/domimplementation.c: DOMImplementation

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;

pub fn hasFeature(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const feature = try p.str(0, "feature");
    const version = try p.str(1, "version");
    return dom.boolResult(dom.hasFeature(feature, version));
}

pub fn createDocumentType(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name_s = try p.str(0, "qualifiedName");
    const publicid = if (p.has(1)) try p.str(1, "publicId") else "";
    const systemid = if (p.has(2)) try p.str(2, "systemId") else "";
    if (name_s.len == 0) return p.valueError(0, "qualifiedName", "must not be empty");
    const pch1: ?[*:0]const u8 = if (publicid.len > 0) (try dom.zstr(ctx, publicid)).ptr else null;
    const pch2: ?[*:0]const u8 = if (systemid.len > 0) (try dom.zstr(ctx, systemid)).ptr else null;
    const name = try dom.zstr(ctx, name_s);
    if (std.mem.indexOf(u8, std.mem.span(name.ptr), "%00") != null) {
        try dom.warn(ctx, "URI must not contain percent-encoded NUL bytes", .{});
        return dom.false_result;
    }
    var localname: [*c]c.xmlChar = null;
    const uri = c.xmlParseURI(name.ptr);
    if (uri != null and uri.*.@"opaque" != null) {
        localname = c.xmlStrdup(@ptrCast(uri.*.@"opaque"));
        if (c.xmlStrchr(localname, ':') != null) {
            try dom.throwError(ctx, .namespace, true);
            c.xmlFreeURI(uri);
            c.xmlFree.?(localname);
            return dom.false_result;
        }
    } else {
        localname = c.xmlStrdup(name.ptr);
    }
    if (uri != null) c.xmlFreeURI(uri);
    const doctype = c.xmlCreateIntSubset(null, localname, pch1, pch2);
    c.xmlFree.?(localname);
    const d = doctype orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    return dom.retObj(ctx, @ptrCast(d), null);
}

pub fn createDocument(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri: ?[]const u8 = if (p.has(0)) try p.strOrNull(0, "namespace") else null;
    const name_s = if (p.has(1)) try p.str(1, "qualifiedName") else "";
    const node_obj = if (p.has(2)) try p.objectOrNull(2, "doctype", "DOMDocumentType") else null;
    var doctype: ?*c.xmlDtd = null;
    var doctobj: ?*dom.DomObject = null;
    if (node_obj) |n| {
        const got = try dom.getObj(ctx, n);
        doctype = @ptrCast(got.node);
        doctobj = got.intern;
        if (got.node.type == c.XML_DOCUMENT_TYPE_NODE) return p.valueError(2, "doctype", "is an invalid DocumentType object");
        if (got.node.doc != null) {
            // the new document is the context node, and checking is strict
            try dom.throwError(ctx, .wrong_document, true);
            return error.RuntimeError;
        }
    }
    var q: dom.QName = .{};
    defer q.free();
    var nsptr: ?*c.xmlNs = null;
    var errorcode: dom.ErrorCode = .none;
    if (name_s.len > 0) {
        const name = try dom.zstr(ctx, name_s);
        errorcode = dom.checkQName(name, &q, 1, name_s.len);
        if (errorcode == .none and uri != null and uri.?.len > 0) {
            nsptr = c.xmlNewNs(null, (try dom.zstr(ctx, uri.?)).ptr, q.prefix);
            if (nsptr == null) errorcode = .namespace;
        }
    }
    if (errorcode != .none) {
        try dom.throwError(ctx, errorcode, true);
        return error.RuntimeError;
    }
    const docp = c.xmlNewDoc(null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    if (doctype) |dt| {
        docp.*.intSubset = dt;
        dt.parent = docp;
        dt.doc = docp;
        docp.*.children = @ptrCast(dt);
        docp.*.last = @ptrCast(dt);
    }
    if (q.localname) |local| {
        const nodep = c.xmlNewDocNode(docp, nsptr, local, null) orelse {
            if (doctype) |dt| {
                docp.*.intSubset = null;
                dt.parent = null;
                dt.doc = null;
                docp.*.children = null;
                docp.*.last = null;
            }
            c.xmlFreeDoc(docp);
            try dom.throwError(ctx, .invalid_state, true);
            return error.RuntimeError;
        };
        nodep.*.nsDef = nsptr;
        _ = c.xmlDocSetRootElement(docp, nodep);
    }
    const v = try dom.createObject(ctx, @ptrCast(docp), null);
    if (doctobj) |dt| {
        dt.nobj.document = dom.intern(v.object).?.nobj.document;
        _ = libxml.incrementDocRef(&dt.nobj, docp);
    }
    return NativeResult.borrowed(v);
}

// ---------------------------------------------------------------- Dom\Implementation

pub fn modernCreateDocumentType(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name = try dom.zstr(ctx, try p.path(0, "qualifiedName"));
    const publicid = try p.path(1, "publicId");
    const systemid = try p.path(2, "systemId");
    if (c.xmlValidateQName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .namespace, true);
        return error.RuntimeError;
    }
    const pch1: ?[*:0]const u8 = if (publicid.len > 0) (try dom.zstr(ctx, publicid)).ptr else null;
    const pch2: ?[*:0]const u8 = if (systemid.len > 0) (try dom.zstr(ctx, systemid)).ptr else null;
    const doctype = c.xmlCreateIntSubset(null, name.ptr, pch1, pch2) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    const i = try dom.instantiateObjectHelper(ctx, "Dom\\DocumentType", @ptrCast(doctype), null);
    return NativeResult.borrowed(.{ .object = i.obj() });
}

pub fn modernCreateDocument(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri: ?[]const u8 = if (a.len > 0 and a[0] == .null) null else try p.path(0, "namespace");
    const qualified_name = try p.path(1, "qualifiedName");
    const dtd = if (p.has(2)) try p.objectOrNull(2, "doctype", "Dom\\DocumentType") else null;
    var doctype: ?*c.xmlDtd = null;
    if (dtd) |d| doctype = @ptrCast((try dom.getObj(ctx, d)).node);
    const pd = dom.private_data_mod.create();
    var pd_owned = true;
    defer if (pd_owned) dom.private_data_mod.destroy(pd);
    const document: *c.xmlDoc = c.xmlNewDoc("1.0") orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    document.encoding = c.xmlStrdup("UTF-8");
    var element: ?*c.xmlNode = null;
    if (qualified_name.len != 0) {
        var q: dom.QName = .{};
        defer q.free();
        const errorcode = dom.validateAndExtract(uri, try dom.zstr(ctx, qualified_name), &q);
        if (errorcode != .none) {
            c.xmlFreeDoc(document);
            try dom.throwError(ctx, errorcode, true);
            return error.RuntimeError;
        }
        const ns = dom.nsc.getNs(&pd.ns_mapper, q.pre(), uri);
        element = c.xmlNewDocNode(document, ns, q.localname, null) orelse {
            c.xmlFreeDoc(document);
            try dom.throwError(ctx, .invalid_state, true);
            return error.RuntimeError;
        };
    }
    const i = try dom.instantiateObjectHelper(ctx, "Dom\\XMLDocument", @ptrCast(document), null);
    @import("xml_document.zig").setXmlClass(i.nobj.document.?);
    i.nobj.document.?.private_data = dom.private_data_mod.header(pd);
    pd_owned = false;
    if (doctype) |dt| {
        _ = @import("document.zig").adoptNode(@ptrCast(dt), i, document);
        _ = c.xmlAddChild(@ptrCast(document), @ptrCast(dt));
        dt.doc = document;
        document.intSubset = dt;
    }
    if (element) |e| _ = c.xmlAddChild(@ptrCast(document), e);
    return NativeResult.borrowed(.{ .object = i.obj() });
}

pub fn createHTMLDocument(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const title: ?[:0]const u8 = if (p.has(0) and a[0] != .null) try dom.zstr(ctx, try p.path(0, "title")) else null;
    const doc: *c.xmlDoc = dom.createHtmlDoc() orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    };
    doc.encoding = c.xmlStrdup("UTF-8");
    const dtd = c.xmlCreateIntSubset(doc, "html", null, null);
    const pd = dom.private_data_mod.create();
    const html_ns = dom.nsc.ensureHtmlNs(&pd.ns_mapper);
    const html_element = c.xmlNewDocRawNode(doc, html_ns, "html", null);
    _ = c.xmlAddChild(@ptrCast(doc), html_element);
    const head_element = c.xmlNewDocRawNode(doc, html_ns, "head", null);
    _ = c.xmlAddChild(html_element, head_element);
    var title_element: ?*c.xmlNode = null;
    if (title) |t| {
        title_element = c.xmlNewDocRawNode(doc, html_ns, "title", t.ptr);
        _ = c.xmlAddChild(head_element, title_element);
    }
    const body_element = c.xmlNewDocRawNode(doc, html_ns, "body", null);
    _ = c.xmlAddChild(html_element, body_element);
    if (dtd == null or html_element == null or head_element == null or (title != null and title_element == null) or body_element == null) {
        c.xmlFreeDoc(doc);
        dom.private_data_mod.destroy(pd);
        try dom.throwError(ctx, .invalid_state, true);
        return error.RuntimeError;
    }
    const i = try dom.instantiateObjectHelper(ctx, "Dom\\HTMLDocument", @ptrCast(doc), null);
    @import("xml_document.zig").setXmlClass(i.nobj.document.?);
    i.nobj.document.?.private_data = dom.private_data_mod.header(pd);
    return NativeResult.borrowed(.{ .object = i.obj() });
}

pub const modern_methods = [_]dom.Method{
    .{ .name = "createDocumentType", .func = modernCreateDocumentType },
    .{ .name = "createDocument", .func = modernCreateDocument },
    .{ .name = "createHTMLDocument", .func = createHTMLDocument },
};

pub const methods = [_]dom.Method{
    .{ .name = "hasFeature", .func = hasFeature },
    .{ .name = "createDocumentType", .func = createDocumentType },
    .{ .name = "createDocument", .func = createDocument },
};
