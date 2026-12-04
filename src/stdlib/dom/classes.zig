// php's PHP_MINIT_FUNCTION(dom) for the classic api: the classes in php's
// registration order, their property handler tables and the constants

const std = @import("std");
const dom = @import("php_dom.zig");
const c = dom.c;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const NativeResult = @import("../../runtime/native_result.zig").NativeResult;
const Value = dom.Value;
const RuntimeError = dom.RuntimeError;

const node = @import("node.zig");
const document = @import("document.zig");
const element = @import("element.zig");
const attr = @import("attr.zig");
const characterdata = @import("characterdata.zig");
const processinginstruction = @import("processinginstruction.zig");
const documentfragment = @import("documentfragment.zig");
const documenttype = @import("documenttype.zig");
const entityreference = @import("entityreference.zig");
const domimplementation = @import("domimplementation.zig");
const nodelist = @import("nodelist.zig");
const xpath = @import("xpath.zig");

const node_constants = [_]struct { []const u8, i64 }{
    .{ "DOCUMENT_POSITION_DISCONNECTED", 0x01 },
    .{ "DOCUMENT_POSITION_PRECEDING", 0x02 },
    .{ "DOCUMENT_POSITION_FOLLOWING", 0x04 },
    .{ "DOCUMENT_POSITION_CONTAINS", 0x08 },
    .{ "DOCUMENT_POSITION_CONTAINED_BY", 0x10 },
    .{ "DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC", 0x20 },
};

pub fn register(vm: *VM, a: std.mem.Allocator) !void {
    try dom.registerInterface(vm, a, "DOMParentNode", &.{ "append", "prepend", "replaceChildren" });
    try dom.registerInterface(vm, a, "DOMChildNode", &.{ "remove", "before", "after", "replaceWith" });

    try dom.registerClass(vm, a, .{ .name = "DOMImplementation", .methods = &domimplementation.methods });
    try dom.registerClass(vm, a, .{ .name = "DOMNode", .methods = &node.methods, .props = &node.props, .constants = &node_constants });
    try dom.registerClass(vm, a, .{ .name = "DOMNameSpaceNode", .methods = &.{
        .{ .name = "__sleep", .func = node.sleep },
        .{ .name = "__wakeup", .func = node.wakeup },
    }, .props = &node.namespace_node_props });
    try dom.registerClass(vm, a, .{ .name = "DOMDocumentFragment", .parent = "DOMNode", .interfaces = &.{"DOMParentNode"}, .methods = &documentfragment.methods, .props = &documentfragment.props });
    try dom.registerClass(vm, a, .{ .name = "DOMDocument", .parent = "DOMNode", .interfaces = &.{"DOMParentNode"}, .methods = &document.methods, .props = &document.props });
    try registerList(vm, a, "DOMNodeList", &nodelist.nodelist_methods, &nodelist.nodelist_props, nodelist.nodelistReadDimension, nodelist.nodelistHasDimension);
    try registerList(vm, a, "DOMNamedNodeMap", &nodelist.namednodemap_methods, &nodelist.namednodemap_props, nodelist.nodemapReadDimension, nodelist.nodemapHasDimension);
    try dom.registerClass(vm, a, .{ .name = "DOMCharacterData", .parent = "DOMNode", .interfaces = &.{"DOMChildNode"}, .methods = &characterdata.methods, .props = &characterdata.props });
    try dom.registerClass(vm, a, .{ .name = "DOMAttr", .parent = "DOMNode", .methods = &attr.methods, .props = &attr.props });
    try dom.registerClass(vm, a, .{ .name = "DOMElement", .parent = "DOMNode", .interfaces = &.{ "DOMParentNode", "DOMChildNode" }, .methods = &element.methods, .props = &element.props });
    try dom.registerClass(vm, a, .{ .name = "DOMText", .parent = "DOMCharacterData", .methods = &characterdata.text_methods, .props = &characterdata.text_props });
    try dom.registerClass(vm, a, .{ .name = "DOMComment", .parent = "DOMCharacterData", .methods = &.{
        .{ .name = "__construct", .func = characterdata.commentConstruct },
    }, .props = &characterdata.props });
    try dom.registerClass(vm, a, .{ .name = "DOMCdataSection", .parent = "DOMText", .methods = &.{
        .{ .name = "__construct", .func = characterdata.cdataConstruct },
    }, .props = &characterdata.text_props });
    try dom.registerClass(vm, a, .{ .name = "DOMDocumentType", .parent = "DOMNode", .props = &documenttype.props });
    try dom.registerClass(vm, a, .{ .name = "DOMNotation", .parent = "DOMNode", .props = &documenttype.notation_props });
    try dom.registerClass(vm, a, .{ .name = "DOMEntity", .parent = "DOMNode", .props = &documenttype.entity_props });
    try dom.registerClass(vm, a, .{ .name = "DOMEntityReference", .parent = "DOMNode", .methods = &entityreference.methods, .props = &entityreference.props });
    try dom.registerClass(vm, a, .{ .name = "DOMProcessingInstruction", .parent = "DOMNode", .methods = &processinginstruction.methods, .props = &processinginstruction.props });
    try dom.registerClass(vm, a, .{ .name = "DOMXPath", .methods = &xpath.methods, .props = &xpath.props, .uncloneable = true });

    try registerConstants(vm, a);
}

fn registerList(
    vm: *VM,
    a: std.mem.Allocator,
    comptime name: []const u8,
    comptime methods: []const dom.Method,
    comptime props: []const dom.Prop,
    read: *const fn (*NativeContext, *dom.PhpObject, Value, bool) RuntimeError!?Value,
    has: *const fn (*NativeContext, *dom.PhpObject, Value, bool) RuntimeError!?bool,
) !void {
    try dom.registerClass(vm, a, .{ .name = name, .interfaces = &.{ "IteratorAggregate", "Countable" }, .methods = methods, .props = props, .uncloneable = true });
    const def = vm.classes.getPtr(name).?;
    def.native_read_dimension = read;
    def.native_has_dimension = has;
}

fn registerConstants(vm: *VM, a: std.mem.Allocator) !void {
    const cs = &vm.php_constants;
    const longs = .{
        .{ "XML_ELEMENT_NODE", c.XML_ELEMENT_NODE },
        .{ "XML_ATTRIBUTE_NODE", c.XML_ATTRIBUTE_NODE },
        .{ "XML_TEXT_NODE", c.XML_TEXT_NODE },
        .{ "XML_CDATA_SECTION_NODE", c.XML_CDATA_SECTION_NODE },
        .{ "XML_ENTITY_REF_NODE", c.XML_ENTITY_REF_NODE },
        .{ "XML_ENTITY_NODE", c.XML_ENTITY_NODE },
        .{ "XML_PI_NODE", c.XML_PI_NODE },
        .{ "XML_COMMENT_NODE", c.XML_COMMENT_NODE },
        .{ "XML_DOCUMENT_NODE", c.XML_DOCUMENT_NODE },
        .{ "XML_DOCUMENT_TYPE_NODE", c.XML_DOCUMENT_TYPE_NODE },
        .{ "XML_DOCUMENT_FRAG_NODE", c.XML_DOCUMENT_FRAG_NODE },
        .{ "XML_NOTATION_NODE", c.XML_NOTATION_NODE },
        .{ "XML_HTML_DOCUMENT_NODE", c.XML_HTML_DOCUMENT_NODE },
        .{ "XML_DTD_NODE", c.XML_DTD_NODE },
        .{ "XML_ELEMENT_DECL_NODE", c.XML_ELEMENT_DECL },
        .{ "XML_ATTRIBUTE_DECL_NODE", c.XML_ATTRIBUTE_DECL },
        .{ "XML_ENTITY_DECL_NODE", c.XML_ENTITY_DECL },
        .{ "XML_NAMESPACE_DECL_NODE", c.XML_NAMESPACE_DECL },
        .{ "XML_LOCAL_NAMESPACE", c.XML_LOCAL_NAMESPACE },
        .{ "XML_ATTRIBUTE_CDATA", c.XML_ATTRIBUTE_CDATA },
        .{ "XML_ATTRIBUTE_ID", c.XML_ATTRIBUTE_ID },
        .{ "XML_ATTRIBUTE_IDREF", c.XML_ATTRIBUTE_IDREF },
        .{ "XML_ATTRIBUTE_IDREFS", c.XML_ATTRIBUTE_IDREFS },
        .{ "XML_ATTRIBUTE_ENTITY", c.XML_ATTRIBUTE_ENTITIES },
        .{ "XML_ATTRIBUTE_NMTOKEN", c.XML_ATTRIBUTE_NMTOKEN },
        .{ "XML_ATTRIBUTE_NMTOKENS", c.XML_ATTRIBUTE_NMTOKENS },
        .{ "XML_ATTRIBUTE_ENUMERATION", c.XML_ATTRIBUTE_ENUMERATION },
        .{ "XML_ATTRIBUTE_NOTATION", c.XML_ATTRIBUTE_NOTATION },
        .{ "DOM_PHP_ERR", 0 },
        .{ "DOM_INDEX_SIZE_ERR", 1 },
        .{ "DOMSTRING_SIZE_ERR", 2 },
        .{ "DOM_HIERARCHY_REQUEST_ERR", 3 },
        .{ "DOM_WRONG_DOCUMENT_ERR", 4 },
        .{ "DOM_INVALID_CHARACTER_ERR", 5 },
        .{ "DOM_NO_DATA_ALLOWED_ERR", 6 },
        .{ "DOM_NO_MODIFICATION_ALLOWED_ERR", 7 },
        .{ "DOM_NOT_FOUND_ERR", 8 },
        .{ "DOM_NOT_SUPPORTED_ERR", 9 },
        .{ "DOM_INUSE_ATTRIBUTE_ERR", 10 },
        .{ "DOM_INVALID_STATE_ERR", 11 },
        .{ "DOM_SYNTAX_ERR", 12 },
        .{ "DOM_INVALID_MODIFICATION_ERR", 13 },
        .{ "DOM_NAMESPACE_ERR", 14 },
        .{ "DOM_INVALID_ACCESS_ERR", 15 },
        .{ "DOM_VALIDATION_ERR", 16 },
    };
    inline for (longs) |k| try cs.put(a, k[0], .{ .int = k[1] });
}

// dom_import_simplexml
pub fn domImportSimplexml(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const v: Value = if (a.len > 0) a[0] else .null;
    if (v != .object) return p.typeError(0, "node", "object");
    dom.libxml.activate(ctx.vm);
    const nodep = dom.libxml.importNode(ctx.vm, v);
    const nodeobj = dom.libxml.nodeObjectOf(v.object);
    if (nodep) |n| if (nodeobj) |nobj| if (nobj.document) |doc| if (n.type == c.XML_ELEMENT_NODE or n.type == c.XML_ATTRIBUTE_NODE) {
        const old = doc.class_type;
        if (old != .unset and old != .legacy) {
            return dom.throwFmt(ctx, "TypeError", "dom_import_simplexml(): Argument #1 ($node) must not be already imported as a Dom\\Node", .{});
        }
        // one representation per node
        doc.class_type = .legacy;
        return NativeResult.borrowed(try dom.createObjectIn(ctx, n, nobj.document));
    };
    return dom.throwFmt(ctx, "TypeError", "dom_import_simplexml(): Argument #1 ($node) is not a valid node type", .{});
}

pub const entries = .{
    .{ "dom_import_simplexml", domImportSimplexml },
};
