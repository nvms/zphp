// php's ext/dom/document.c: DOMDocument (properties, the node factories,
// loading and saving, validation, xinclude, registerNodeClass, adoptNode)

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const obj_map = @import("obj_map.zig");
const tree = @import("parentnode/tree.zig");
const node = @import("node.zig");
const element = @import("element.zig");
const platform = @import("../../platform.zig");
const paths = @import("../../paths.zig");
const vm_mod = @import("../../runtime/vm.zig");
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const PhpObject = dom.PhpObject;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;
const span = dom.span;

fn thrown() RuntimeError!NativeResult {
    return error.RuntimeError;
}

fn docOf(ctx: *NativeContext, i: *DomObject) RuntimeError!*c.xmlDoc {
    return @ptrCast(try dom.propNode(ctx, i));
}

// ---------------------------------------------------------------- properties

pub fn doctypeRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp = try docOf(ctx, i);
    return dom.createNullableObject(ctx, @ptrCast(c.xmlGetIntSubset(docp)), i);
}

pub fn implementationRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    if (dom.probe_object) |p| return .{ .object = p };
    return .{ .object = try ctx.createObject("DOMImplementation") };
}

pub fn documentElementRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp = try docOf(ctx, i);
    return dom.createNullableObject(ctx, c.xmlDocGetRootElement(docp), i);
}

pub fn encodingRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp = try docOf(ctx, i);
    if (docp.encoding == null) return .null;
    return dom.ownedString(ctx, span(docp.encoding));
}

pub fn actualEncodingRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMDocument::$actualEncoding is deprecated");
    return encodingRead(ctx, i);
}

pub fn encodingWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const docp = try docOf(ctx, i);
    if (newval == .string) {
        const z = try dom.zstr(ctx, newval.string.bytes());
        if (c.xmlFindCharEncodingHandler(z.ptr)) |handler| {
            _ = c.xmlCharEncCloseFunc(handler);
            if (docp.encoding != null) c.xmlFree.?(@ptrCast(@constCast(docp.encoding)));
            docp.encoding = c.xmlStrdup(z.ptr);
            return;
        }
    }
    return dom.throwFmt(ctx, "ValueError", "Invalid document encoding", .{});
}

pub fn standaloneRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp = try docOf(ctx, i);
    return .{ .bool = docp.standalone > 0 };
}

pub fn standaloneWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const docp = try docOf(ctx, i);
    docp.standalone = @intFromBool(newval == .bool and newval.bool);
}

pub fn versionRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp = try docOf(ctx, i);
    if (docp.version == null) return .null;
    return dom.ownedString(ctx, span(docp.version));
}

pub fn versionWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const docp = try docOf(ctx, i);
    const s = if (newval == .string) newval.string.bytes() else "";
    if (dom.followSpecIntern(i) and !std.mem.eql(u8, s, "1.0") and !std.mem.eql(u8, s, "1.1")) {
        return dom.throwFmt(ctx, "ValueError", "Invalid XML version", .{});
    }
    const z = try dom.zstr(ctx, s);
    if (docp.version != null) c.xmlFree.?(@ptrCast(@constCast(docp.version)));
    docp.version = c.xmlStrdup(z.ptr);
}

fn boolProp(comptime field: []const u8) type {
    return struct {
        pub fn read(_: *NativeContext, i: *DomObject) RuntimeError!Value {
            return .{ .bool = @field(dom.docPropsRO(i.nobj.document), field) };
        }
        pub fn write(_: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
            if (i.nobj.document) |d| @field(dom.docProps(d), field) = newval.isTruthy();
        }
    };
}

pub fn documentUriRead(ctx: *NativeContext, i: *DomObject) RuntimeError!Value {
    const docp = try docOf(ctx, i);
    if (docp.URL == null) return if (dom.followSpecIntern(i)) dom.ownedString(ctx, "about:blank") else .null;
    return dom.ownedString(ctx, span(docp.URL));
}

pub fn documentUriWrite(ctx: *NativeContext, i: *DomObject, newval: Value) RuntimeError!void {
    const docp = try docOf(ctx, i);
    const z = try dom.zstr(ctx, if (newval == .string) newval.string.bytes() else "");
    if (docp.URL != null) c.xmlFree.?(@ptrCast(@constCast(docp.URL)));
    docp.URL = c.xmlStrdup(z.ptr);
}

pub fn configRead(ctx: *NativeContext, _: *DomObject) RuntimeError!Value {
    try dom.deprecatedProperty(ctx, "Property DOMDocument::$config is deprecated");
    return .null;
}

// ---------------------------------------------------------------- factories

fn this(ctx: *NativeContext) RuntimeError!dom.NodeAndIntern {
    return dom.getThisObj(ctx);
}

fn docThis(ctx: *NativeContext) RuntimeError!struct { doc: *c.xmlDoc, intern: *DomObject } {
    const self = try this(ctx);
    return .{ .doc = @ptrCast(self.node), .intern = self.intern };
}

fn validName(ctx: *NativeContext, name: []const u8) RuntimeError![:0]const u8 {
    return dom.zstr(ctx, name);
}

pub fn createElement(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name = try validName(ctx, try p.str(0, "localName"));
    const value: ?[:0]const u8 = if (p.has(1)) try dom.zstr(ctx, try p.str(1, "value")) else null;
    const self = try docThis(ctx);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    const n = c.xmlNewDocNode(self.doc, null, name.ptr, if (value) |v| v.ptr else null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn modernCreateElement(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name_s = try dom.args(ctx, a).str(0, "localName");
    const name = try validName(ctx, name_s);
    const self = try docThis(ctx);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, true);
        return thrown();
    }
    var n: ?*c.xmlNode = null;
    if (self.doc.type == c.XML_HTML_DOCUMENT_NODE) {
        const mapper = dom.nsc.getNsMapper(self.intern);
        const lower = try ctx.allocator.dupeSentinel(u8, std.mem.sliceTo(name_s, 0), 0);
        defer ctx.allocator.free(lower);
        _ = std.ascii.lowerString(lower, lower);
        n = c.xmlNewDocRawNode(self.doc, dom.nsc.ensureHtmlNs(mapper), lower.ptr, null);
    } else {
        n = c.xmlNewDocNode(self.doc, null, name.ptr, null);
    }
    const nn = n orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, nn, self.intern);
}

pub fn createDocumentFragment(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const self = try docThis(ctx);
    const n = c.xmlNewDocFragment(self.doc) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn createTextNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const value = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "data"));
    const self = try docThis(ctx);
    const n = c.xmlNewDocText(self.doc, value.ptr) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn createComment(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const value = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "data"));
    const self = try docThis(ctx);
    const n = c.xmlNewDocComment(self.doc, value.ptr) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn createCDATASection(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const s = try dom.args(ctx, a).str(0, "data");
    const value = try dom.zstr(ctx, s);
    const self = try docThis(ctx);
    if (dom.followSpecIntern(self.intern)) {
        if (self.doc.type == c.XML_HTML_DOCUMENT_NODE) {
            try dom.throwErrorMsg(ctx, .not_supported, "This operation is not supported for HTML documents", true);
            return thrown();
        }
        if (std.mem.indexOf(u8, s, "]]>") != null) {
            try dom.throwErrorMsg(ctx, .invalid_character, "Invalid character sequence \"]]>\" in CDATA section", true);
            return thrown();
        }
    }
    const n = c.xmlNewCDataBlock(self.doc, value.ptr, @intCast(@min(s.len, std.math.maxInt(c_int)))) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn createProcessingInstruction(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return createProcessingInstructionAs(ctx, a, false);
}

pub fn modernCreateProcessingInstruction(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return createProcessingInstructionAs(ctx, a, true);
}

fn createProcessingInstructionAs(ctx: *NativeContext, a: []const Value, modern: bool) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const name = try dom.zstr(ctx, try p.str(0, "target"));
    const value_s: ?[]const u8 = if (p.has(1)) try p.str(1, "data") else null;
    const value: ?[:0]const u8 = if (value_s) |v| try dom.zstr(ctx, v) else null;
    const self = try docThis(ctx);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    if (modern) if (value_s) |v| if (std.mem.indexOf(u8, v, "?>") != null) {
        try dom.throwErrorMsg(ctx, .invalid_character, "Invalid character sequence \"?>\" in processing instruction", true);
        return thrown();
    };
    const n = c.xmlNewDocPI(self.doc, name.ptr, if (value) |v| v.ptr else null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn createAttribute(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name = try dom.zstr(ctx, try dom.args(ctx, a).path(0, "localName"));
    const self = try docThis(ctx);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    var lower: ?[:0]u8 = null;
    defer if (lower) |l| ctx.allocator.free(l);
    if (self.doc.type == c.XML_HTML_DOCUMENT_NODE and dom.followSpecIntern(self.intern)) {
        lower = try ctx.allocator.dupeSentinel(u8, std.mem.sliceTo(name, 0), 0);
        _ = std.ascii.lowerString(lower.?, lower.?);
    }
    const n = c.xmlNewDocProp(self.doc, if (lower) |l| l.ptr else name.ptr, null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, @ptrCast(n), self.intern);
}

pub fn createEntityReference(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const name = try dom.zstr(ctx, try dom.args(ctx, a).str(0, "name"));
    const self = try docThis(ctx);
    if (c.xmlValidateName(name.ptr, 0) != 0) {
        try dom.throwError(ctx, .invalid_character, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    const n = c.xmlNewReference(self.doc, name.ptr) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn importNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const node_obj = try p.object(0, "node", "DOMNode");
    const recursive = if (p.has(1)) try p.boolean(1, "deep", false) else false;
    const self = try docThis(ctx);
    const nodep = (try dom.getObj(ctx, node_obj)).node;
    if (dom.isDocument(nodep)) {
        try dom.warn(ctx, "Cannot import: Node Type Not Supported", .{});
        return dom.false_result;
    }
    var retnodep: *c.xmlNode = undefined;
    if (nodep.doc == self.doc) {
        retnodep = nodep;
    } else {
        retnodep = dom.cloneNode(null, nodep, self.doc, recursive) orelse return dom.false_result;
        if (retnodep.type == c.XML_ATTRIBUTE_NODE and nodep.ns != null and retnodep.ns == null) {
            const root = c.xmlDocGetRootElement(self.doc);
            var nsptr = c.xmlSearchNsByHref(self.doc, root, nodep.ns.*.href);
            if (nsptr == null or nsptr.*.prefix == null) {
                var errorcode: dom.ErrorCode = .none;
                if (root) |r| {
                    nsptr = dom.getNs(r, @ptrCast(nodep.ns.*.href), &errorcode, @ptrCast(nodep.ns.*.prefix));
                } else {
                    // no root to declare it on: the document's old list keeps it
                    nsptr = c.xmlNewNs(null, nodep.ns.*.href, nodep.ns.*.prefix);
                    if (nsptr) |n| libxml.setOldNs(self.doc, n);
                }
            }
            retnodep.ns = nsptr;
        }
    }
    return dom.retObj(ctx, retnodep, self.intern);
}

// dom_modern_document_import_node
fn modernImportNodeAs(ctx: *NativeContext, a: []const Value, node_ce: []const u8) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const node_obj = try p.object(0, "node", node_ce);
    const recursive = if (p.has(1)) try p.boolean(1, "deep", false) else false;
    const self = try docThis(ctx);
    const nodep = (try dom.getObj(ctx, node_obj)).node;
    if (dom.isDocument(nodep)) {
        try dom.throwError(ctx, .not_supported, true);
        return thrown();
    }
    var retnodep: *c.xmlNode = nodep;
    if (nodep.doc != self.doc) {
        retnodep = dom.cloneNode(dom.nsc.getNsMapper(self.intern), nodep, self.doc, recursive) orelse {
            try dom.throwError(ctx, .invalid_state, true);
            return thrown();
        };
    }
    return dom.retObj(ctx, retnodep, self.intern);
}

pub fn modernImportNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return modernImportNodeAs(ctx, a, "Dom\\Node");
}

pub fn importLegacyNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return modernImportNodeAs(ctx, a, "DOMNode");
}

pub fn modernCreateElementNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name_s = try p.str(1, "qualifiedName");
    const self = try docThis(ctx);
    var q: dom.QName = .{};
    defer q.free();
    const errorcode = dom.validateAndExtract(uri, try dom.zstr(ctx, name_s), &q);
    if (errorcode != .none) {
        try dom.throwError(ctx, errorcode, dom.strictError(self.intern.nobj.document));
        return thrown();
    }
    const mapper = dom.nsc.getNsMapper(self.intern);
    const ns = dom.nsc.getNs(mapper, q.pre(), uri);
    // the local name interned when the dictionary can
    var nodep: ?*c.xmlNode = null;
    if (c.xmlDictLookup(self.doc.dict, q.localname, -1)) |interned| {
        nodep = c.xmlNewDocNodeEatName(self.doc, ns, @constCast(interned), null);
    } else {
        nodep = c.xmlNewDocNodeEatName(self.doc, ns, q.localname, null);
        q.localname = null;
    }
    const n = nodep orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return thrown();
    };
    return dom.retObj(ctx, n, self.intern);
}

pub fn createElementNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name_s = try p.str(1, "qualifiedName");
    const value: ?[:0]const u8 = if (p.has(2)) try dom.zstr(ctx, try p.str(2, "value")) else null;
    const self = try docThis(ctx);
    const name = try dom.zstr(ctx, name_s);
    var q: dom.QName = .{};
    defer q.free();
    var nodep: ?*c.xmlNode = null;
    var errorcode = dom.checkQName(name, &q, if (uri) |u| u.len else 0, name_s.len);
    if (errorcode == .none) {
        if (c.xmlValidateName(q.localname, 0) == 0) {
            nodep = c.xmlNewDocNode(self.doc, null, q.localname, if (value) |v| v.ptr else null) orelse {
                try dom.throwError(ctx, .invalid_state, true);
                return thrown();
            };
            if (uri) |u| {
                const uri_z = try dom.zstr(ctx, u);
                var nsptr = c.xmlSearchNsByHref(nodep.?.doc, nodep, uri_z.ptr);
                if (nsptr == null) nsptr = dom.getNs(nodep.?, uri_z.ptr, &errorcode, q.prefix);
                nodep.?.ns = nsptr;
            }
        } else {
            errorcode = .invalid_character;
        }
    }
    if (errorcode != .none) {
        if (nodep) |n| c.xmlFreeNode(n);
        try dom.throwError(ctx, errorcode, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    return dom.retObj(ctx, nodep.?, self.intern);
}

pub fn createAttributeNS(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const uri = try p.strOrNull(0, "namespace");
    const name_s = try p.str(1, "qualifiedName");
    const self = try docThis(ctx);
    const modern = dom.followSpecIntern(self.intern);
    const root = c.xmlDocGetRootElement(self.doc);
    if (root == null and !modern) {
        try dom.warn(ctx, "Document Missing Root Element", .{});
        return dom.false_result;
    }
    const name = try dom.zstr(ctx, name_s);
    var q: dom.QName = .{};
    defer q.free();
    var nodep: ?*c.xmlNode = null;
    var errorcode = dom.validateAndExtract(uri, name, &q);
    if (errorcode != .none) {
        // classic dom reports every failure the same way
        if (!modern) errorcode = .namespace;
    } else {
        nodep = @ptrCast(c.xmlNewDocProp(self.doc, q.localname, null) orelse {
            try dom.throwError(ctx, .invalid_state, true);
            return thrown();
        });
        if (uri) |u| if (u.len > 0 and modern) {
            nodep.?.ns = dom.nsc.getNs(dom.nsc.getNsMapper(self.intern), q.pre(), u);
        } else if (u.len > 0) {
            const uri_z = try dom.zstr(ctx, u);
            var nsptr = c.xmlSearchNsByHref(self.doc, root, uri_z.ptr);
            const prefix = q.pre();
            if (std.mem.eql(u8, name_s, "xmlns") or (prefix != null and std.mem.eql(u8, prefix.?, "xml"))) {
                if (nsptr == null) {
                    nsptr = c.xmlNewNs(null, uri_z.ptr, q.prefix);
                    if (nsptr) |n| libxml.setOldNs(self.doc, n);
                }
            } else if (nsptr == null or nsptr.*.prefix == null) {
                nsptr = dom.getNsUnchecked(root, uri_z.ptr, if (q.prefix) |pr| pr else "default");
                if (nsptr == null) errorcode = .namespace;
            }
            nodep.?.ns = nsptr;
        };
    }
    if (errorcode != .none) {
        if (nodep) |n| c.xmlFreeProp(@ptrCast(n));
        try dom.throwError(ctx, errorcode, dom.strictError(self.intern.nobj.document));
        return dom.false_result;
    }
    return dom.retObj(ctx, nodep.?, self.intern);
}

pub fn getElementById(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const idname = try dom.args(ctx, a).str(0, "elementId");
    const self = try docThis(ctx);
    if (!dom.isDocumentCacheModifiedSinceParsing(self.intern.nobj.document)) {
        // untouched since the parse: libxml's id cache is right
        const z = try dom.zstr(ctx, idname);
        const attrp = c.xmlGetID(self.doc, z.ptr);
        if (attrp) |at| if (@as(?*c.xmlNode, at.*.parent)) |parent| return dom.retObj(ctx, parent, self.intern);
        return dom.null_result;
    }
    const base: *c.xmlNode = @ptrCast(self.doc);
    var cur: ?*c.xmlNode = base.children;
    while (cur) |n| {
        if (n.type == c.XML_ELEMENT_NODE) {
            var attr: ?*c.xmlAttr = n.properties;
            while (attr) |at| : (attr = at.*.next) {
                if (at.*.atype == c.XML_ATTRIBUTE_ID and dom.compareValue(at, idname)) return dom.retObj(ctx, n, self.intern);
            }
        }
        cur = dom.nextInTreeOrder(n, base);
    }
    return dom.null_result;
}

fn transferDocumentRefSingleNode(n: *c.xmlNode, new_document: *libxml.RefObj) void {
    const ptr = libxml.nodePtrOf(n) orelse return;
    const iteration_object = ptr._private orelse return;
    // the new reference first: this may be the last holder of an equal document
    new_document.refcount += 1;
    _ = libxml.decrementDocRef(iteration_object);
    iteration_object.document = new_document;
}

fn transferDocumentRefSingleAux(n: *c.xmlNode, new_document: *libxml.RefObj) void {
    transferDocumentRefSingleNode(n, new_document);
    if (n.type == c.XML_ELEMENT_NODE) {
        var attr: ?*c.xmlAttr = n.properties;
        while (attr) |at| : (attr = at.*.next) {
            transferDocumentRefSingleNode(@ptrCast(at), new_document);
            var child: ?*c.xmlNode = at.*.children;
            while (child) |ch| : (child = ch.*.next) transferDocumentRefSingleNode(ch, new_document);
        }
    }
}

fn transferDocumentRef(base: *c.xmlNode, new_document: ?*libxml.RefObj) void {
    const doc = new_document orelse return;
    transferDocumentRefSingleAux(base, doc);
    var cur: ?*c.xmlNode = base.children;
    while (cur) |n| {
        transferDocumentRefSingleAux(n, doc);
        cur = dom.nextInTreeOrder(n, base);
    }
}

fn copyDictedString(src_dict: ?*c.xmlDict, dst_dict: ?*c.xmlDict, str: [*c]const u8) [*c]const u8 {
    if (str == null) return null;
    if (c.xmlDictOwns(src_dict, str) == 1) {
        if (dst_dict == null) return c.xmlStrdup(str);
        return c.xmlDictLookup(dst_dict, str, -1);
    }
    return str;
}

// libxml before 2.13 left adopted nodes on the old document's dictionary
fn fixupNameAndContent(src_doc: ?*c.xmlDoc, dst_doc: ?*c.xmlDoc, n: *c.xmlNode) void {
    if (n.type == c.XML_ENTITY_REF_NODE) n.children = null;
    if (src_doc) |s| if (s.dict != null) {
        n.name = copyDictedString(s.dict, if (dst_doc) |d| d.dict else null, n.name);
        n.content = @constCast(copyDictedString(s.dict, null, n.content));
    };
}

fn fixupNameAndContentOuter(src_doc: ?*c.xmlDoc, dst_doc: ?*c.xmlDoc, n: *c.xmlNode) void {
    fixupNameAndContent(src_doc, dst_doc, n);
    if (n.type == c.XML_ELEMENT_NODE) {
        var attr: ?*c.xmlAttr = n.properties;
        while (attr) |at| : (attr = at.*.next) {
            fixupNameAndContent(src_doc, dst_doc, @ptrCast(at));
            var ch: ?*c.xmlNode = at.*.children;
            while (ch) |x| : (ch = x.*.next) fixupNameAndContent(src_doc, dst_doc, x);
        }
    }
    if (n.type == c.XML_ELEMENT_NODE or n.type == c.XML_ATTRIBUTE_NODE) {
        var ch: ?*c.xmlNode = n.children;
        while (ch) |x| : (ch = x.*.next) fixupNameAndContentOuter(src_doc, dst_doc, x);
    }
}

// php_dom_adopt_node
pub fn adoptNode(nodep: *c.xmlNode, new_doc_obj: *DomObject, new_document: ?*c.xmlDoc) bool {
    const old_doc = nodep.doc;
    libxml.invalidateNodeListCacheFromDoc(old_doc);
    if (old_doc != new_document) {
        libxml.invalidateNodeListCache(new_doc_obj.nobj.document);
        if (dom.followSpecIntern(new_doc_obj)) {
            c.xmlUnlinkNode(nodep);
            _ = c.xmlSetTreeDoc(nodep, new_document);
            dom.nsc.reconcileModern(dom.nsc.getNsMapper(new_doc_obj), nodep);
        } else if (c.xmlDOMWrapAdoptNode(null, old_doc, nodep, new_document, null, 0) != 0) return false;
        if (c.LIBXML_VERSION < 21300) fixupNameAndContentOuter(old_doc, new_document, nodep);
        transferDocumentRef(nodep, new_doc_obj.nobj.document);
    } else {
        c.xmlUnlinkNode(nodep);
    }
    return true;
}

pub fn adoptNodeMethod(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return adoptNodeAs(ctx, a, false);
}

pub fn modernAdoptNode(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return adoptNodeAs(ctx, a, true);
}

fn adoptNodeAs(ctx: *NativeContext, a: []const Value, modern: bool) RuntimeError!NativeResult {
    const node_obj = try dom.args(ctx, a).object(0, "node", if (modern) "Dom\\Node" else "DOMNode");
    const got = try dom.getObj(ctx, node_obj);
    const nodep = got.node;
    switch (nodep.type) {
        c.XML_DOCUMENT_NODE, c.XML_HTML_DOCUMENT_NODE, c.XML_DOCUMENT_TYPE_NODE, c.XML_DTD_NODE, c.XML_ENTITY_NODE, c.XML_NOTATION_NODE => {
            try dom.throwError(ctx, .not_supported, dom.strictError(got.intern.nobj.document));
            return dom.false_result;
        },
        else => {},
    }
    const self = try docThis(ctx);
    if (!adoptNode(nodep, self.intern, self.doc)) {
        if (modern) {
            try dom.throwError(ctx, .invalid_state, true);
            return thrown();
        }
        return dom.false_result;
    }
    return NativeResult.borrowed(.{ .object = node_obj });
}

pub fn normalizeDocument(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const self = try docThis(ctx);
    dom.normalizeLegacy(@ptrCast(self.doc));
    try dom.takeStackOverflow(ctx, dom.normalize_overflow_msg);
    return dom.null_result;
}

pub fn construct(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const version: ?[:0]const u8 = if (p.has(0)) try dom.zstr(ctx, try p.str(0, "version")) else null;
    const encoding = if (p.has(1)) try p.str(1, "encoding") else "";
    const docp = c.xmlNewDoc(if (version) |v| v.ptr else null) orelse {
        try dom.throwError(ctx, .invalid_state, true);
        return dom.null_result;
    };
    if (encoding.len > 0) docp.*.encoding = c.xmlStrdup((try dom.zstr(ctx, encoding)).ptr);
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    if (dom.getNode(i)) |olddoc| {
        _ = libxml.decrementNodePtr(&i.nobj);
        const refcount = libxml.decrementDocRef(&i.nobj);
        if (refcount != 0) olddoc._private = null;
    }
    i.nobj.document = null;
    _ = libxml.incrementDocRef(&i.nobj, docp);
    _ = libxml.incrementNodePtr(&i.nobj, @ptrCast(docp), &i.nobj);
    return dom.null_result;
}

// dom_get_valid_file_path: the path libxml should open, or null
fn validFilePath(ctx: *NativeContext, source_in: []const u8) RuntimeError!?[:0]const u8 {
    var source = source_in;
    const src_z = try dom.zstr(ctx, source);
    const uri = c.xmlCreateURI() orelse return null;
    defer c.xmlFreeURI(uri);
    const escsource = c.xmlURIEscapeStr(src_z.ptr, ":");
    _ = c.xmlParseURIReference(uri, @ptrCast(escsource));
    c.xmlFree.?(escsource);
    var is_file_uri = false;
    if (uri.*.scheme != null) {
        // libxml only takes localhost or no host in file uris
        if (builtin.os.tag == .windows and std.ascii.startsWithIgnoreCase(source, "file://") and source.len > 8 and source[8] == ':') {
            is_file_uri = true;
            source = source[7..];
        } else if (std.ascii.startsWithIgnoreCase(source, "file:///")) {
            is_file_uri = true;
            source = source[if (builtin.os.tag == .windows) 8 else 7..];
        } else if (std.ascii.startsWithIgnoreCase(source, "file://localhost/")) {
            is_file_uri = true;
            source = source[if (builtin.os.tag == .windows) 17 else 16..];
        }
    }
    if (uri.*.scheme == null or is_file_uri) {
        // expand_filepath fails like virtual_file_ex for a path that can't
        // fit MAXPATHLEN, before anything resolves it (windows would trim a
        // path of spaces down to the working directory)
        if (source.len == 0 or source.len >= platform.php_maxpathlen - 1) return null;
        if (platform.realpathAlloc(ctx.allocator, source)) |real| {
            defer ctx.allocator.free(real);
            return try dom.zstr(ctx, real);
        } else |_| {}
        // absolute against the working directory
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const expanded = paths.expand(&buf, source) orelse source;
        return try dom.zstr(ctx, expanded);
    }
    return try dom.zstr(ctx, source);
}

pub const LoadMode = enum { string, file };

pub const ParseResult = union(enum) { failed, malformed, doc: *c.xmlDoc };

// dom_document_parser
pub fn documentParser(ctx: *NativeContext, id: ?*DomObject, mode: LoadMode, source: []const u8, options_in: c_int, encoding: ?*c.xmlCharEncodingHandler) RuntimeError!ParseResult {
    var options = options_in;
    const doc_props = dom.docPropsRO(if (id) |i| i.nobj.document else null);
    const validate_dtd = doc_props.validateonparse;
    const resolve_externals = doc_props.resolveexternals;
    const keep_blanks = doc_props.preservewhitespace;
    const substitute_ent = doc_props.substituteentities;
    const recover = doc_props.recover or (options & c.XML_PARSE_RECOVER) == c.XML_PARSE_RECOVER;

    var ctxt: ?*c.xmlParserCtxt = null;
    if (mode == .file) {
        if (std.mem.indexOfScalar(u8, source, 0) != null) {
            const argname = if (std.mem.indexOf(u8, dom.label(ctx), "createFromFile") != null) "path" else "filename";
            return dom.throwFmt(ctx, "ValueError", "{s}(): Argument #1 (${s}) must not contain any null bytes", .{ dom.label(ctx), argname });
        }
        if (try validFilePath(ctx, source)) |file_dest| ctxt = c.xmlCreateFileParserCtxt(file_dest.ptr);
    } else {
        ctxt = c.xmlCreateMemoryParserCtxt(source.ptr, @intCast(source.len));
    }
    const cx = ctxt orelse return .failed;
    defer c.xmlFreeParserCtxt(cx);
    if (encoding) |e| _ = c.xmlSwitchToEncoding(cx, e);

    // a document from memory gets the working directory as its base
    if (mode != .file) {
        if (platform.getCwdAlloc(ctx.allocator)) |cwd| {
            defer ctx.allocator.free(cwd);
            const sep: u8 = if (builtin.os.tag == .windows) '\\' else '/';
            const dir = if (cwd.len > 0 and cwd[cwd.len - 1] == sep) try dom.zstr(ctx, cwd) else blk: {
                const with = try std.fmt.allocPrint(ctx.allocator, "{s}{c}", .{ cwd, sep });
                defer ctx.allocator.free(with);
                break :blk try dom.zstr(ctx, with);
            };
            if (cx.directory != null) c.xmlFree.?(@ptrCast(@constCast(cx.directory)));
            cx.directory = @ptrCast(c.xmlCanonicPath(dir.ptr));
        } else |_| {}
    }

    cx.vctxt.@"error" = libxml.ctx_error;
    cx.vctxt.warning = libxml.ctx_warning;
    if (cx.sax) |sax| {
        sax.*.@"error" = libxml.ctx_error;
        sax.*.warning = libxml.ctx_warning;
    }
    if (validate_dtd) options |= c.XML_PARSE_DTDVALID;
    if (resolve_externals) options |= c.XML_PARSE_DTDATTR;
    if (substitute_ent) options |= c.XML_PARSE_NOENT;
    if (!keep_blanks) options |= c.XML_PARSE_NOBLANKS;
    if (recover) options |= c.XML_PARSE_RECOVER;
    if (c.LIBXML_VERSION >= 21300) {
        _ = c.xmlCtxtSetOptions(cx, options);
    } else {
        libxml.sanitizeParseCtxtOptions(cx);
        _ = c.xmlCtxtUseOptions(cx, options);
    }

    const old_error_reporting = ctx.vm.error_reporting_level;
    if (recover) ctx.vm.error_reporting_level = old_error_reporting | libxml.E_WARNING;
    defer if (recover) {
        ctx.vm.error_reporting_level = old_error_reporting;
    };
    _ = c.xmlParseDocument(cx);
    if (cx.wellFormed != 0 or recover) {
        const ret = cx.myDoc orelse return .failed;
        if (ret.*.URL == null and cx.directory != null) ret.*.URL = c.xmlStrdup(@ptrCast(cx.directory));
        cx.myDoc = null;
        return .{ .doc = ret };
    }
    c.xmlFreeDoc(cx.myDoc);
    cx.myDoc = null;
    return .malformed;
}

// php_dom_finish_loading_document
fn finishLoadingDocument(ctx: *NativeContext, newdoc_opt: ?*c.xmlDoc) RuntimeError!NativeResult {
    const newdoc = newdoc_opt orelse return dom.false_result;
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    var old_modification_nr: usize = 0;
    var class_type: libxml.ClassType = .legacy;
    var doc_prop: ?*libxml.DocProps = null;
    if (dom.getNode(i)) |docp| {
        const doc_ptr = i.nobj.document.?;
        class_type = doc_ptr.class_type;
        old_modification_nr = doc_ptr.cache_tag.modification_nr;
        _ = libxml.decrementNodePtr(&i.nobj);
        doc_prop = doc_ptr.doc_props;
        doc_ptr.doc_props = null;
        const refcount = libxml.decrementDocRef(&i.nobj);
        if (refcount != 0) docp._private = null;
    }
    i.nobj.document = null;
    _ = libxml.incrementDocRef(&i.nobj, newdoc);
    i.nobj.document.?.doc_props = doc_prop;
    i.nobj.document.?.class_type = class_type;
    _ = libxml.incrementNodePtr(&i.nobj, @ptrCast(newdoc), &i.nobj);
    // iterators must see the change: count on from the old document
    if (old_modification_nr != 0) {
        i.nobj.document.?.cache_tag.modification_nr = old_modification_nr;
        libxml.invalidateNodeListCache(i.nobj.document);
    }
    return dom.true_result;
}

fn parseDocument(ctx: *NativeContext, a: []const Value, mode: LoadMode) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const source = try p.str(0, if (mode == .file) "filename" else "source");
    const options = if (p.has(1)) try p.long(1, "options") else 0;
    if (source.len == 0) return p.valueError(0, if (mode == .file) "filename" else "source", "must not be empty");
    if (source.len > std.math.maxInt(c_int)) {
        try dom.warn(ctx, "Input string is too long", .{});
        return dom.false_result;
    }
    if (options < std.math.minInt(c_int) or options > std.math.maxInt(c_int)) {
        try dom.warn(ctx, "Invalid options", .{});
        return dom.false_result;
    }
    const i = try dom.ensure(ctx.vm, dom.thisObject(ctx).?);
    const result = try documentParser(ctx, i, mode, source, @intCast(options), null);
    try dom.checkDeferred(ctx);
    return finishLoadingDocument(ctx, switch (result) {
        .doc => |d| d,
        else => null,
    });
}

pub fn load(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return parseDocument(ctx, a, .file);
}

pub fn loadXML(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return parseDocument(ctx, a, .string);
}

pub fn save(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const file = try p.path(0, "filename");
    const options = if (p.has(1)) try p.long(1, "options") else 0;
    if (file.len == 0) return p.valueError(0, "filename", "must not be empty");
    const self = try docThis(ctx);
    const format = dom.docPropsRO(self.intern.nobj.document).formatoutput;
    const noempty = options & libxml.LIBXML_SAVE_NOEMPTYTAG != 0;
    const saveempty = if (noempty) libxml.zphp_libxml_save_no_empty_tags(1) else 0;
    defer if (noempty) {
        _ = libxml.zphp_libxml_save_no_empty_tags(saveempty);
    };
    const file_z = try dom.zstr(ctx, file);
    const bytes = handlersOf(self.intern).dump_doc_to_file(file_z.ptr, self.doc, format, self.doc.encoding);
    try dom.checkDeferred(ctx);
    if (bytes == -1) return dom.false_result;
    return dom.longResult(bytes);
}

fn handlersOf(i: *const DomObject) *const libxml.DocumentHandlers {
    return if (i.nobj.document) |d| d.handlers else &libxml.default_document_handlers;
}

pub fn saveXML(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return saveXmlAs(ctx, a, "DOMNode");
}

pub fn modernSaveXml(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return saveXmlAs(ctx, a, "Dom\\Node");
}

// dom_document_save_xml
fn saveXmlAs(ctx: *NativeContext, a: []const Value, comptime node_ce: []const u8) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const nodep = try p.objectOrNull(0, "node", node_ce);
    const options = if (p.has(1)) try p.long(1, "options") else 0;
    const self = try docThis(ctx);
    const format = dom.docPropsRO(self.intern.nobj.document).formatoutput;
    var res: ?[]u8 = null;
    const noempty: c_int = @intFromBool(options & libxml.LIBXML_SAVE_NOEMPTYTAG != 0);
    if (nodep) |n_obj| {
        const n = (try dom.getObj(ctx, n_obj)).node;
        if (n.doc != self.doc) {
            try dom.throwError(ctx, .wrong_document, dom.strictError(self.intern.nobj.document));
            return dom.false_result;
        }
        const old = libxml.zphp_libxml_save_no_empty_tags(noempty);
        res = handlersOf(self.intern).dump_node_to_str(self.doc, n, format, self.doc.encoding);
        _ = libxml.zphp_libxml_save_no_empty_tags(old);
    } else {
        var converted: c_int = c.XML_SAVE_AS_XML;
        if (options & c.XML_SAVE_NO_DECL != 0) converted |= c.XML_SAVE_NO_DECL;
        if (format) converted |= c.XML_SAVE_FORMAT;
        const old = libxml.zphp_libxml_save_no_empty_tags(noempty);
        res = handlersOf(self.intern).dump_doc_to_str(self.doc, converted, self.doc.encoding);
        _ = libxml.zphp_libxml_save_no_empty_tags(old);
    }
    try dom.takeStackOverflow(ctx, dom.normalize_overflow_msg);
    try dom.checkDeferred(ctx);
    const r = res orelse {
        if (ctx.vm.pending_exception == null) try dom.warn(ctx, "Could not save document", .{});
        return dom.false_result;
    };
    defer libxml.freeDump(r);
    return dom.strResult(ctx, r);
}

fn xincludeStripReferencesForAttributes(basep: *c.xmlNode) void {
    var prop: ?*c.xmlAttr = basep.properties;
    while (prop) |pr| : (prop = pr.*.next) {
        libxml.nodeFreeResource(@ptrCast(pr));
        var child: ?*c.xmlNode = pr.*.children;
        while (child) |ch| : (child = ch.*.next) libxml.nodeFreeResource(ch);
    }
}

fn xincludeStripReferences(basep: *c.xmlNode) void {
    libxml.nodeFreeResource(basep);
    xincludeStripReferencesForAttributes(basep);
    var current: ?*c.xmlNode = basep.children;
    while (current) |cur| {
        libxml.nodeFreeResource(cur);
        if (cur.type == c.XML_ELEMENT_NODE) xincludeStripReferencesForAttributes(cur);
        current = dom.nextInTreeOrder(cur, basep);
    }
}

// userland references to xinclude nodes go: libxml clones and removes them
fn xincludeStripFallbackReferences(basep: *c.xmlNode) void {
    var current: ?*c.xmlNode = basep.children;
    while (current) |cur| {
        if (cur.type == c.XML_ELEMENT_NODE and cur.ns != null and std.mem.eql(u8, span(cur.name), "include") and
            (std.mem.eql(u8, span(cur.ns.*.href), "http://www.w3.org/2001/XInclude") or std.mem.eql(u8, span(cur.ns.*.href), "http://www.w3.org/2003/XInclude")))
        {
            xincludeStripReferences(cur);
        }
        current = dom.nextInTreeOrder(cur, basep);
    }
}

// dom_perform_xinclude
fn performXinclude(ctx: *NativeContext, docp: *c.xmlDoc, i: *DomObject, flags_in: i64) RuntimeError!c_int {
    xincludeStripFallbackReferences(@ptrCast(docp));
    const flags = flags_in | c.XML_PARSE_NOXINCNODE;
    const saved = libxml.sanitizeGlobals();
    const err = c.xmlXIncludeProcessFlags(docp, @intCast(flags));
    libxml.restoreGlobals(saved);
    libxml.invalidateNodeListCache(i.nobj.document);
    try dom.checkDeferred(ctx);
    return err;
}

pub fn modernXinclude(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const flags = if (p.has(0)) try p.long(0, "options") else 0;
    if (flags < std.math.minInt(c_int) or flags > std.math.maxInt(c_int)) return p.valueError(0, "options", "is too large");
    const self = try docThis(ctx);
    const err = try performXinclude(ctx, self.doc, self.intern, flags);
    if (err < 0) {
        try dom.throwError(ctx, .invalid_modification, true);
        return thrown();
    }
    return dom.longResult(err);
}

pub fn xinclude(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    var flags = if (p.has(0)) try p.long(0, "options") else 0;
    if (flags < std.math.minInt(c_int) or flags > std.math.maxInt(c_int)) {
        try dom.warn(ctx, "Invalid flags", .{});
        return dom.false_result;
    }
    const self = try docThis(ctx);
    xincludeStripFallbackReferences(@ptrCast(self.doc));
    flags |= c.XML_PARSE_NOXINCNODE;
    const saved = libxml.sanitizeGlobals();
    const err = c.xmlXIncludeProcessFlags(self.doc, @intCast(flags));
    libxml.restoreGlobals(saved);
    libxml.invalidateNodeListCache(self.intern.nobj.document);
    try dom.checkDeferred(ctx);
    if (err != 0) return dom.longResult(err);
    return dom.false_result;
}

pub fn validate(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    try node.noArgs(ctx, a);
    const self = try docThis(ctx);
    const saved = libxml.sanitizeGlobals();
    defer libxml.restoreGlobals(saved);
    const cvp = c.xmlNewValidCtxt() orelse return dom.false_result;
    defer c.xmlFreeValidCtxt(cvp);
    cvp.*.userData = null;
    cvp.*.@"error" = @ptrCast(&libxml.error_handler);
    cvp.*.warning = @ptrCast(&libxml.error_handler);
    var guard = ValidateNsGuard.begin(self.doc);
    const valid = c.xmlValidateDocument(cvp, self.doc);
    guard.end();
    return dom.boolResult(valid != 0);
}

// dom_validate_ns_guard: the modern dom keeps declarations as attributes,
// so libxml's validators can't resolve prefixes used in content (an
// xs:QName value) without the nsDef links c14n also relinks
const ValidateNsGuard = struct {
    links: dom.nsc.NsLinks = .{},
    active: bool,

    fn begin(docp: *c.xmlDoc) ValidateNsGuard {
        var guard: ValidateNsGuard = .{ .active = dom.followSpecNode(@ptrCast(docp)) };
        if (guard.active) {
            if (c.xmlDocGetRootElement(docp)) |root_element| dom.nsc.relinkNsDecls(&guard.links, root_element);
        }
        return guard;
    }

    fn end(self: *ValidateNsGuard) void {
        if (!self.active) return;
        dom.nsc.unlinkNsDecls(&self.links);
        self.links.deinit();
    }
};

fn schemaValidate(ctx: *NativeContext, a: []const Value, mode: LoadMode) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const pname = if (mode == .file) "filename" else "source";
    const source = try p.str(0, pname);
    const flags = if (p.has(1)) try p.long(1, "flags") else 0;
    if (source.len == 0) return p.valueError(0, pname, "must not be empty");
    const self = try docThis(ctx);
    const saved = libxml.sanitizeGlobals();
    var parser: ?*c.xmlSchemaParserCtxt = null;
    switch (mode) {
        .file => {
            if (std.mem.indexOfScalar(u8, source, 0) != null) {
                libxml.restoreGlobals(saved);
                return p.valueError(0, pname, "must not contain any null bytes");
            }
            const valid_file = try validFilePath(ctx, source) orelse {
                libxml.restoreGlobals(saved);
                try dom.warn(ctx, "Invalid Schema file source", .{});
                return dom.false_result;
            };
            parser = c.xmlSchemaNewParserCtxt(valid_file.ptr);
        },
        .string => parser = c.xmlSchemaNewMemParserCtxt(source.ptr, @intCast(@min(source.len, std.math.maxInt(c_int)))),
    }
    c.xmlSchemaSetParserErrors(parser, @ptrCast(&libxml.error_handler), @ptrCast(&libxml.error_handler), parser);
    const sptr = c.xmlSchemaParse(parser);
    c.xmlSchemaFreeParserCtxt(parser);
    libxml.restoreGlobals(saved);
    try dom.checkDeferred(ctx);
    const schema = sptr orelse {
        if (ctx.vm.pending_exception == null) try dom.warn(ctx, "Invalid Schema", .{});
        return dom.false_result;
    };
    const docp: *c.xmlDoc = @ptrCast(dom.getNode(self.intern) orelse return dom.false_result);
    const vptr = c.xmlSchemaNewValidCtxt(schema) orelse {
        c.xmlSchemaFree(schema);
        return dom.throwFmt(ctx, "Error", "Invalid Schema Validation Context", .{});
    };
    var valid_opts: c_int = 0;
    if (flags & c.XML_SCHEMA_VAL_VC_I_CREATE != 0) valid_opts |= c.XML_SCHEMA_VAL_VC_I_CREATE;
    const saved2 = libxml.sanitizeGlobals();
    _ = c.xmlSchemaSetValidOptions(vptr, valid_opts);
    c.xmlSchemaSetValidErrors(vptr, @ptrCast(&libxml.error_handler), @ptrCast(&libxml.error_handler), vptr);
    var guard = ValidateNsGuard.begin(docp);
    const is_valid = c.xmlSchemaValidateDoc(vptr, docp);
    guard.end();
    c.xmlSchemaFree(schema);
    c.xmlSchemaFreeValidCtxt(vptr);
    libxml.restoreGlobals(saved2);
    return dom.boolResult(is_valid == 0);
}

pub fn schemaValidateFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return schemaValidate(ctx, a, .file);
}

pub fn schemaValidateSource(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return schemaValidate(ctx, a, .string);
}

fn relaxNGValidate(ctx: *NativeContext, a: []const Value, mode: LoadMode) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const pname = if (mode == .file) "filename" else "source";
    const source = try p.str(0, pname);
    if (source.len == 0) return p.valueError(0, pname, "must not be empty");
    const self = try docThis(ctx);
    var parser: ?*c.xmlRelaxNGParserCtxt = null;
    switch (mode) {
        .file => {
            if (std.mem.indexOfScalar(u8, source, 0) != null) return p.valueError(0, pname, "must not contain any null bytes");
            const valid_file = try validFilePath(ctx, source) orelse {
                try dom.warn(ctx, "Invalid RelaxNG file source", .{});
                return dom.false_result;
            };
            parser = c.xmlRelaxNGNewParserCtxt(valid_file.ptr);
        },
        .string => parser = c.xmlRelaxNGNewMemParserCtxt(source.ptr, @intCast(@min(source.len, std.math.maxInt(c_int)))),
    }
    const saved = libxml.sanitizeGlobals();
    c.xmlRelaxNGSetParserErrors(parser, @ptrCast(&libxml.error_handler), @ptrCast(&libxml.error_handler), parser);
    const sptr = c.xmlRelaxNGParse(parser);
    c.xmlRelaxNGFreeParserCtxt(parser);
    libxml.restoreGlobals(saved);
    try dom.checkDeferred(ctx);
    const schema = sptr orelse {
        try dom.warn(ctx, "Invalid RelaxNG", .{});
        return dom.false_result;
    };
    const docp: *c.xmlDoc = @ptrCast(dom.getNode(self.intern) orelse return dom.false_result);
    const vptr = c.xmlRelaxNGNewValidCtxt(schema) orelse {
        c.xmlRelaxNGFree(schema);
        return dom.throwFmt(ctx, "Error", "Invalid RelaxNG Validation Context", .{});
    };
    c.xmlRelaxNGSetValidErrors(vptr, @ptrCast(&libxml.error_handler), @ptrCast(&libxml.error_handler), vptr);
    var guard = ValidateNsGuard.begin(docp);
    const is_valid = c.xmlRelaxNGValidateDoc(vptr, docp);
    guard.end();
    c.xmlRelaxNGFree(schema);
    c.xmlRelaxNGFreeValidCtxt(vptr);
    return dom.boolResult(is_valid == 0);
}

pub fn relaxNGValidateFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return relaxNGValidate(ctx, a, .file);
}

pub fn relaxNGValidateSource(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return relaxNGValidate(ctx, a, .string);
}

fn loadHtml(ctx: *NativeContext, a: []const Value, mode: LoadMode) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const pname = if (mode == .file) "filename" else "source";
    const source = try p.str(0, pname);
    const options = if (p.has(1)) try p.long(1, "options") else 0;
    if (source.len == 0) return p.valueError(0, pname, "must not be empty");
    if (options < std.math.minInt(c_int) or options > std.math.maxInt(c_int)) {
        try dom.warn(ctx, "Invalid options", .{});
        return dom.false_result;
    }
    var ctxt: ?*c.htmlParserCtxt = null;
    if (mode == .file) {
        if (std.mem.indexOfScalar(u8, source, 0) != null) return p.valueError(0, pname, "must not contain any null bytes");
        ctxt = c.htmlCreateFileParserCtxt((try dom.zstr(ctx, source)).ptr, null);
    } else {
        if (source.len > std.math.maxInt(c_int)) {
            try dom.warn(ctx, "Input string is too long", .{});
            return dom.false_result;
        }
        ctxt = c.htmlCreateMemoryParserCtxt(source.ptr, @intCast(source.len));
    }
    const cx = ctxt orelse {
        try dom.checkDeferred(ctx);
        return dom.false_result;
    };
    cx.vctxt.@"error" = libxml.ctx_error;
    cx.vctxt.warning = libxml.ctx_warning;
    if (cx.sax) |sax| {
        sax.*.@"error" = libxml.ctx_error;
        sax.*.warning = libxml.ctx_warning;
    }
    if (c.LIBXML_VERSION >= 21400) {
        if (options != 0) _ = c.htmlCtxtSetOptions(cx, @intCast(options));
    } else {
        libxml.sanitizeParseCtxtOptions(cx);
        if (options != 0) _ = c.htmlCtxtUseOptions(cx, @intCast(options));
    }
    _ = c.htmlParseDocument(cx);
    const newdoc = cx.myDoc;
    cx.myDoc = null;
    c.htmlFreeParserCtxt(cx);
    try dom.checkDeferred(ctx);
    return finishLoadingDocument(ctx, newdoc);
}

pub fn loadHTMLFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return loadHtml(ctx, a, .file);
}

pub fn loadHTML(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return loadHtml(ctx, a, .string);
}

pub fn saveHTMLFile(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const file = try p.path(0, "filename");
    if (file.len == 0) return p.valueError(0, "filename", "must not be empty");
    const self = try docThis(ctx);
    const encoding = c.htmlGetMetaEncoding(self.doc);
    const format = dom.docPropsRO(self.intern.nobj.document).formatoutput;
    const bytes = c.htmlSaveFileFormat((try dom.zstr(ctx, file)).ptr, self.doc, @ptrCast(encoding), @intFromBool(format));
    try dom.checkDeferred(ctx);
    if (bytes == -1) return dom.false_result;
    return dom.longResult(bytes);
}

pub fn saveHTML(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const nodep = try dom.args(ctx, a).objectOrNull(0, "node", "DOMNode");
    const self = try docThis(ctx);
    const format: c_int = @intFromBool(dom.docProps(self.intern.nobj.document).formatoutput);
    if (nodep) |n_obj| {
        var n: ?*c.xmlNode = (try dom.getObj(ctx, n_obj)).node;
        if (n.?.doc != self.doc) {
            try dom.throwError(ctx, .wrong_document, dom.strictError(self.intern.nobj.document));
            return dom.false_result;
        }
        const buf = c.xmlBufferCreate() orelse {
            try dom.warn(ctx, "Could not fetch buffer", .{});
            return dom.false_result;
        };
        defer c.xmlBufferFree(buf);
        const out = c.xmlOutputBufferCreateBuffer(buf, null) orelse {
            try dom.warn(ctx, "Could not fetch output buffer", .{});
            return dom.false_result;
        };
        if (n.?.type == c.XML_DOCUMENT_FRAG_NODE) {
            n = n.?.children;
            while (n) |x| : (n = x.next) {
                c.htmlNodeDumpFormatOutput(out, self.doc, x, null, format);
                if (out.*.@"error" != 0) break;
            }
        } else {
            c.htmlNodeDumpFormatOutput(out, self.doc, n, null, format);
        }
        var result: NativeResult = dom.false_result;
        if (out.*.@"error" == 0) {
            _ = c.xmlOutputBufferFlush(out);
            const mem = c.xmlBufferContent(buf);
            if (mem != null) {
                const size: usize = @intCast(c.xmlBufferLength(buf));
                result = try dom.strResult(ctx, @as([*]const u8, @ptrCast(mem))[0..size]);
            }
        } else {
            try dom.warn(ctx, "Error dumping HTML node", .{});
        }
        _ = c.xmlOutputBufferClose(out);
        return result;
    }
    var mem: [*c]c.xmlChar = null;
    var size: c_int = 0;
    c.htmlDocDumpMemoryFormat(self.doc, &mem, &size, format);
    defer if (mem != null) c.xmlFree.?(mem);
    if (size == 0 or mem == null) return dom.false_result;
    return dom.strResult(ctx, mem[0..@intCast(size)]);
}

pub fn registerNodeClass(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return registerNodeClassAs(ctx, a, false);
}

pub fn modernRegisterNodeClass(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return registerNodeClassAs(ctx, a, true);
}

fn registerNodeClassAs(ctx: *NativeContext, a: []const Value, modern: bool) RuntimeError!NativeResult {
    const node_ce: []const u8 = if (modern) "Dom\\Node" else "DOMNode";
    const p = dom.args(ctx, a);
    const base_v = if (a.len > 0) a[0] else Value.null;
    const ext_v = if (a.len > 1) a[1] else Value.null;
    const base = try classArg(ctx, p, base_v, 0, "baseClass", false) orelse unreachable;
    const ce = try classArg(ctx, p, ext_v, 1, "extendedClass", true);
    const vm = ctx.vm;
    if (vm.classes.get(base)) |def| if (def.is_abstract) return p.valueError(0, "baseClass", "must not be an abstract class");
    if (!vm.isInstanceOf(base, node_ce)) {
        return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($baseClass) must be a class name derived from {s}, \"{s}\" given", .{ dom.label(ctx), node_ce, base });
    }
    if (ce == null or vm.isInstanceOf(ce.?, base)) {
        if (ce) |cls| if (vm.classes.get(cls)) |def| if (def.is_abstract) return p.valueError(1, "extendedClass", "must not be an abstract class");
        const i = try dom.thisIntern(ctx);
        dom.setDocClassmap(vm, i.nobj.document, base, if (ce) |cls| vm.declaredClassName(cls) else null);
        return if (modern) dom.null_result else dom.true_result;
    }
    return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #2 ($extendedClass) must be a class name derived from {s} or null, {s} given", .{ dom.label(ctx), vm.declaredClassName(base), vm.declaredClassName(ce.?) });
}

// "C": a class name the vm knows (autoloaded), its declared spelling
fn classArg(ctx: *NativeContext, p: dom.Args, v: Value, idx: usize, name: []const u8, nullable: bool) RuntimeError!?[]const u8 {
    if (nullable and v == .null) return null;
    const s = try p.str(idx, name);
    const raw = if (s.len > 0 and s[0] == '\\') s[1..] else s;
    try ctx.vm.tryAutoload(raw);
    if (ctx.vm.pending_exception != null) return error.RuntimeError;
    if (ctx.vm.classes.getEntry(raw)) |entry| return entry.key_ptr.*;
    return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #{d} (${s}) must be a valid class name, {s} given", .{ dom.label(ctx), idx + 1, name, s });
}

pub fn replaceChildren(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return tree.replaceChildrenMethod(ctx, a);
}

const format_output_prop = boolProp("formatoutput");
pub const formatOutputRead = format_output_prop.read;
pub const formatOutputWrite = format_output_prop.write;
const validate_on_parse_prop = boolProp("validateonparse");
const resolve_externals_prop = boolProp("resolveexternals");
const preserve_whitespace_prop = boolProp("preservewhitespace");
const recover_prop = boolProp("recover");
const substitute_entities_prop = boolProp("substituteentities");
const strict_error_prop = boolProp("stricterror");

pub const props = [_]dom.Prop{
    .{ .name = "doctype", .read = doctypeRead, .decl = "DOMDocument" },
    .{ .name = "implementation", .read = implementationRead, .decl = "DOMDocument" },
    .{ .name = "documentElement", .read = documentElementRead, .decl = "DOMDocument" },
    .{ .name = "actualEncoding", .read = actualEncodingRead, .decl = "DOMDocument" },
    .{ .name = "encoding", .read = encodingRead, .write = encodingWrite, .type = "?string", .decl = "DOMDocument" },
    .{ .name = "xmlEncoding", .read = encodingRead, .decl = "DOMDocument" },
    .{ .name = "standalone", .read = standaloneRead, .write = standaloneWrite, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "xmlStandalone", .read = standaloneRead, .write = standaloneWrite, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "version", .read = versionRead, .write = versionWrite, .type = "?string", .decl = "DOMDocument" },
    .{ .name = "xmlVersion", .read = versionRead, .write = versionWrite, .type = "?string", .decl = "DOMDocument" },
    .{ .name = "strictErrorChecking", .read = strict_error_prop.read, .write = strict_error_prop.write, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "documentURI", .read = documentUriRead, .write = documentUriWrite, .type = "?string", .decl = "DOMDocument" },
    .{ .name = "config", .read = configRead, .decl = "DOMDocument" },
    .{ .name = "formatOutput", .read = format_output_prop.read, .write = format_output_prop.write, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "validateOnParse", .read = validate_on_parse_prop.read, .write = validate_on_parse_prop.write, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "resolveExternals", .read = resolve_externals_prop.read, .write = resolve_externals_prop.write, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "preserveWhiteSpace", .read = preserve_whitespace_prop.read, .write = preserve_whitespace_prop.write, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "recover", .read = recover_prop.read, .write = recover_prop.write, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "substituteEntities", .read = substitute_entities_prop.read, .write = substitute_entities_prop.write, .type = "bool", .decl = "DOMDocument" },
    .{ .name = "firstElementChild", .read = tree.firstElementChildRead, .decl = "DOMDocument" },
    .{ .name = "lastElementChild", .read = tree.lastElementChildRead, .decl = "DOMDocument" },
    .{ .name = "childElementCount", .read = tree.childElementCountRead, .decl = "DOMDocument" },
} ++ node.props;

pub const methods = [_]dom.Method{
    .{ .name = "__construct", .func = construct },
    .{ .name = "createAttribute", .func = createAttribute },
    .{ .name = "createAttributeNS", .func = createAttributeNS },
    .{ .name = "createCDATASection", .func = createCDATASection },
    .{ .name = "createComment", .func = createComment },
    .{ .name = "createDocumentFragment", .func = createDocumentFragment },
    .{ .name = "createElement", .func = createElement },
    .{ .name = "createElementNS", .func = createElementNS },
    .{ .name = "createEntityReference", .func = createEntityReference },
    .{ .name = "createProcessingInstruction", .func = createProcessingInstruction },
    .{ .name = "createTextNode", .func = createTextNode },
    .{ .name = "getElementById", .func = getElementById },
    .{ .name = "getElementsByTagName", .func = element.getElementsByTagName },
    .{ .name = "getElementsByTagNameNS", .func = element.getElementsByTagNameNS },
    .{ .name = "importNode", .func = importNode },
    .{ .name = "load", .func = load },
    .{ .name = "loadXML", .func = loadXML },
    .{ .name = "normalizeDocument", .func = normalizeDocument },
    .{ .name = "registerNodeClass", .func = registerNodeClass },
    .{ .name = "save", .func = save },
    .{ .name = "loadHTML", .func = loadHTML },
    .{ .name = "loadHTMLFile", .func = loadHTMLFile },
    .{ .name = "saveHTML", .func = saveHTML },
    .{ .name = "saveHTMLFile", .func = saveHTMLFile },
    .{ .name = "saveXML", .func = saveXML },
    .{ .name = "schemaValidate", .func = schemaValidateFile },
    .{ .name = "schemaValidateSource", .func = schemaValidateSource },
    .{ .name = "relaxNGValidate", .func = relaxNGValidateFile },
    .{ .name = "relaxNGValidateSource", .func = relaxNGValidateSource },
    .{ .name = "validate", .func = validate },
    .{ .name = "xinclude", .func = xinclude },
    .{ .name = "adoptNode", .func = adoptNodeMethod },
    .{ .name = "append", .func = tree.appendMethod },
    .{ .name = "prepend", .func = tree.prependMethod },
    .{ .name = "replaceChildren", .func = replaceChildren },
};
