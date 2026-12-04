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
const text = @import("text.zig");
const comment = @import("comment.zig");
const cdatasection = @import("cdatasection.zig");
const processinginstruction = @import("processinginstruction.zig");
const documentfragment = @import("documentfragment.zig");
const documenttype = @import("documenttype.zig");
const entity = @import("entity.zig");
const notation = @import("notation.zig");
const entityreference = @import("entityreference.zig");
const domimplementation = @import("domimplementation.zig");
const nodelist = @import("nodelist.zig");
const namednodemap = @import("namednodemap.zig");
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
    // the stub's @alias: one class entry under both names
    try vm.classes.putAlias(vm.allocator, try vm.internName("Dom\\DOMException"), "DOMException");
    try vm.registerStringBackedEnum("Dom\\AdjacentPosition", &.{
        .{ "BeforeBegin", "beforebegin" },
        .{ "AfterBegin", "afterbegin" },
        .{ "BeforeEnd", "beforeend" },
        .{ "AfterEnd", "afterend" },
    });
    try dom.registerInterface(vm, a, "DOMParentNode", &.{ "append", "prepend", "replaceChildren" });
    try dom.registerInterface(vm, a, "Dom\\ParentNode", &.{ "append", "prepend", "replaceChildren", "querySelector", "querySelectorAll" });
    try dom.registerInterface(vm, a, "DOMChildNode", &.{ "remove", "before", "after", "replaceWith" });
    try dom.registerInterface(vm, a, "Dom\\ChildNode", &.{ "remove", "before", "after", "replaceWith" });

    try dom.registerClass(vm, a, .{ .name = "DOMImplementation", .methods = &domimplementation.methods });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Implementation", .methods = &domimplementation.modern_methods, .uncloneable = true });
    try dom.registerClass(vm, a, .{ .name = "DOMNode", .methods = &node.methods, .props = &node.props, .constants = &node_constants });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Node", .methods = &modern_node_methods, .props = modern_node_props, .constants = &node_constants });
    try dom.registerClass(vm, a, .{ .name = "DOMNameSpaceNode", .methods = &.{
        .{ .name = "__sleep", .func = node.sleep },
        .{ .name = "__wakeup", .func = node.wakeup },
    }, .props = &node.namespace_node_props });
    try registerNamespaceInfo(vm, a);
    try dom.registerClass(vm, a, .{ .name = "DOMDocumentFragment", .parent = "DOMNode", .interfaces = &.{"DOMParentNode"}, .methods = &documentfragment.methods, .props = &documentfragment.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\DocumentFragment", .parent = "Dom\\Node", .interfaces = &.{"Dom\\ParentNode"}, .methods = &modern_fragment_methods, .props = modern_fragment_props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Document", .parent = "Dom\\Node", .interfaces = &.{"Dom\\ParentNode"}, .methods = &modern_document_methods, .props = modern_document_props, .is_abstract = true });
    try dom.registerClass(vm, a, .{ .name = "DOMDocument", .parent = "DOMNode", .interfaces = &.{"DOMParentNode"}, .methods = &document.methods, .props = &document.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\HTMLDocument", .parent = "Dom\\Document", .methods = &html_document_methods, .props = modern_document_props, .is_final = true });
    try dom.registerClass(vm, a, .{ .name = "Dom\\XMLDocument", .parent = "Dom\\Document", .methods = &xml_document_methods, .props = xml_document_props, .is_final = true });
    try registerList(vm, a, "DOMNodeList", &nodelist.methods, &nodelist.props, nodelist.readDimension, nodelist.hasDimension);
    try registerList(vm, a, "Dom\\NodeList", &nodelist.methods, &modern_nodelist_props, nodelist.modernReadDimension, nodelist.modernHasDimension);
    try registerList(vm, a, "DOMNamedNodeMap", &namednodemap.methods, &namednodemap.props, namednodemap.readDimension, namednodemap.hasDimension);
    try registerList(vm, a, "Dom\\NamedNodeMap", &namednodemap.methods, &modern_namednodemap_props, namednodemap.modernReadDimension, namednodemap.modernHasDimension);
    try registerList(vm, a, "Dom\\DtdNamedNodeMap", &namednodemap.methods, &modern_dtd_namednodemap_props, namednodemap.modernReadDimension, namednodemap.modernHasDimension);
    try registerList(vm, a, "Dom\\HTMLCollection", &html_collection.methods, &html_collection_props, html_collection.readDimension, html_collection.hasDimension);
    try dom.registerClass(vm, a, .{ .name = "DOMCharacterData", .parent = "DOMNode", .interfaces = &.{"DOMChildNode"}, .methods = &characterdata.methods, .props = &characterdata.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\CharacterData", .parent = "Dom\\Node", .interfaces = &.{"Dom\\ChildNode"}, .methods = &modern_characterdata_methods, .props = modern_characterdata_props });
    try dom.registerClass(vm, a, .{ .name = "DOMAttr", .parent = "DOMNode", .methods = &attr.methods, .props = &attr.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Attr", .parent = "Dom\\Node", .methods = &.{
        .{ .name = "isId", .func = attr.isId },
        .{ .name = "rename", .func = element.rename },
    }, .props = modern_attr_props });
    try dom.registerClass(vm, a, .{ .name = "DOMElement", .parent = "DOMNode", .interfaces = &.{ "DOMParentNode", "DOMChildNode" }, .methods = &element.methods, .props = &element.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Element", .parent = "Dom\\Node", .interfaces = &.{ "Dom\\ParentNode", "Dom\\ChildNode" }, .methods = &modern_element_methods, .props = modern_element_props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\HTMLElement", .parent = "Dom\\Element", .props = modern_element_props });
    try dom.registerClass(vm, a, .{ .name = "DOMText", .parent = "DOMCharacterData", .methods = &text.methods, .props = &text.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Text", .parent = "Dom\\CharacterData", .methods = &.{
        .{ .name = "splitText", .func = text.splitText },
    }, .props = modern_text_props });
    try dom.registerClass(vm, a, .{ .name = "DOMComment", .parent = "DOMCharacterData", .methods = &comment.methods, .props = &comment.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Comment", .parent = "Dom\\CharacterData", .props = modern_characterdata_props });
    try dom.registerClass(vm, a, .{ .name = "DOMCdataSection", .parent = "DOMText", .methods = &cdatasection.methods, .props = &cdatasection.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\CDATASection", .parent = "Dom\\Text", .props = modern_text_props });
    try dom.registerClass(vm, a, .{ .name = "DOMDocumentType", .parent = "DOMNode", .props = &documenttype.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\DocumentType", .parent = "Dom\\Node", .interfaces = &.{"Dom\\ChildNode"}, .methods = &child_node_methods, .props = modern_documenttype_props });
    try dom.registerClass(vm, a, .{ .name = "DOMNotation", .parent = "DOMNode", .props = &notation.props });
    // php registers the node table for it, not the one it builds
    try dom.registerClass(vm, a, .{ .name = "Dom\\Notation", .parent = "Dom\\Node", .props = modern_node_props });
    try dom.registerClass(vm, a, .{ .name = "DOMEntity", .parent = "DOMNode", .props = &entity.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\Entity", .parent = "Dom\\Node", .props = modern_entity_props });
    try dom.registerClass(vm, a, .{ .name = "DOMEntityReference", .parent = "DOMNode", .methods = &entityreference.methods, .props = &entityreference.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\EntityReference", .parent = "Dom\\Node", .props = entityreference.modern_props });
    try dom.registerClass(vm, a, .{ .name = "DOMProcessingInstruction", .parent = "DOMNode", .methods = &processinginstruction.methods, .props = &processinginstruction.props });
    try dom.registerClass(vm, a, .{ .name = "Dom\\ProcessingInstruction", .parent = "Dom\\CharacterData", .props = modern_pi_props });
    try dom.registerClass(vm, a, .{ .name = "DOMXPath", .methods = &xpath.methods, .props = &xpath.props, .uncloneable = true });
    try dom.registerClass(vm, a, .{ .name = "Dom\\XPath", .methods = &modern_xpath_methods, .props = &modern_xpath_props, .uncloneable = true, .is_final = true });
    try dom.registerClass(vm, a, .{ .name = "Dom\\TokenList", .interfaces = &.{ "IteratorAggregate", "Countable" }, .methods = &token_list.methods, .props = &token_list.props, .uncloneable = true, .is_final = true });
    const tl = vm.classes.getPtr("Dom\\TokenList").?;
    tl.native_read_dimension = token_list.readDimension;
    tl.native_has_dimension = token_list.hasDimension;

    try registerConstants(vm, a);
}

// ---------------------------------------------------------------- the modern classes' tables

const tree = @import("parentnode/tree.zig");
const html_document = @import("html_document.zig");
const xml_document = @import("xml_document.zig");
const inner_outer = @import("inner_outer_html_mixin.zig");
const html_collection = @import("html_collection.zig");
const token_list = @import("token_list.zig");

const modern_node_props: []const dom.Prop = &node.modern_props;

const rw_node_value: dom.Prop = .{ .name = "nodeValue", .read = node.nodeValueRead, .write = node.nodeValueWrite, .type = "?string", .decl = "Dom\\Node" };
const rw_text_content: dom.Prop = .{ .name = "textContent", .read = node.textContentRead, .write = node.textContentWrite, .type = "?string", .decl = "Dom\\Node" };

const modern_fragment_props = dom.overwriteProps(dom.mergeProps(&.{
    .{ .name = "children", .read = tree.childrenRead, .decl = "Dom\\DocumentFragment" },
    .{ .name = "firstElementChild", .read = tree.firstElementChildRead, .decl = "Dom\\DocumentFragment" },
    .{ .name = "lastElementChild", .read = tree.lastElementChildRead, .decl = "Dom\\DocumentFragment" },
    .{ .name = "childElementCount", .read = tree.childElementCountRead, .decl = "Dom\\DocumentFragment" },
}, modern_node_props), &.{rw_text_content});

const modern_document_props = dom.mergeProps(&.{
    .{ .name = "implementation", .read = html_document.modernImplementationRead, .decl = "Dom\\Document" },
    .{ .name = "URL", .read = document.documentUriRead, .write = document.documentUriWrite, .type = "string", .decl = "Dom\\Document" },
    .{ .name = "documentURI", .read = document.documentUriRead, .write = document.documentUriWrite, .type = "string", .decl = "Dom\\Document" },
    .{ .name = "characterSet", .read = document.encodingRead, .write = html_document.encodingWrite, .type = "string", .decl = "Dom\\Document" },
    .{ .name = "charset", .read = document.encodingRead, .write = html_document.encodingWrite, .type = "string", .decl = "Dom\\Document" },
    .{ .name = "inputEncoding", .read = document.encodingRead, .write = html_document.encodingWrite, .type = "string", .decl = "Dom\\Document" },
    .{ .name = "doctype", .read = document.doctypeRead, .decl = "Dom\\Document" },
    .{ .name = "documentElement", .read = document.documentElementRead, .decl = "Dom\\Document" },
    .{ .name = "children", .read = tree.childrenRead, .decl = "Dom\\Document" },
    .{ .name = "firstElementChild", .read = tree.firstElementChildRead, .decl = "Dom\\Document" },
    .{ .name = "lastElementChild", .read = tree.lastElementChildRead, .decl = "Dom\\Document" },
    .{ .name = "childElementCount", .read = tree.childElementCountRead, .decl = "Dom\\Document" },
    .{ .name = "body", .read = html_document.bodyRead, .write = html_document.bodyWrite, .type = "?Dom\\HTMLElement", .decl = "Dom\\Document" },
    .{ .name = "head", .read = html_document.headRead, .decl = "Dom\\Document" },
    .{ .name = "title", .read = html_document.titleRead, .write = html_document.titleWrite, .type = "string", .decl = "Dom\\Document" },
}, modern_node_props);

const xml_document_props = dom.mergeProps(&.{
    .{ .name = "xmlEncoding", .read = document.encodingRead, .decl = "Dom\\XMLDocument" },
    .{ .name = "xmlStandalone", .read = document.standaloneRead, .write = document.standaloneWrite, .type = "bool", .decl = "Dom\\XMLDocument" },
    .{ .name = "xmlVersion", .read = document.versionRead, .write = document.versionWrite, .type = "string", .decl = "Dom\\XMLDocument" },
    .{ .name = "formatOutput", .read = document.formatOutputRead, .write = document.formatOutputWrite, .type = "bool", .decl = "Dom\\XMLDocument" },
}, modern_document_props);

const modern_nodelist_props = [_]dom.Prop{
    .{ .name = "length", .read = nodelist.lengthRead, .decl = "Dom\\NodeList" },
};
const html_collection_props = [_]dom.Prop{
    .{ .name = "length", .read = nodelist.lengthRead, .decl = "Dom\\HTMLCollection" },
};
const modern_namednodemap_props = [_]dom.Prop{
    .{ .name = "length", .read = namednodemap.lengthRead, .decl = "Dom\\NamedNodeMap" },
};
const modern_dtd_namednodemap_props = [_]dom.Prop{
    .{ .name = "length", .read = namednodemap.lengthRead, .decl = "Dom\\DtdNamedNodeMap" },
};

const modern_characterdata_props = dom.overwriteProps(dom.mergeProps(&.{
    .{ .name = "data", .read = characterdata.dataRead, .write = characterdata.dataWrite, .type = "string", .decl = "Dom\\CharacterData" },
    .{ .name = "length", .read = characterdata.lengthRead, .decl = "Dom\\CharacterData" },
    .{ .name = "previousElementSibling", .read = node.previousElementSiblingRead, .decl = "Dom\\CharacterData" },
    .{ .name = "nextElementSibling", .read = node.nextElementSiblingRead, .decl = "Dom\\CharacterData" },
}, modern_node_props), &.{ rw_node_value, rw_text_content });

const modern_attr_props = dom.overwriteProps(dom.mergeProps(&.{
    .{ .name = "namespaceURI", .read = node.namespaceUriRead, .decl = "Dom\\Attr" },
    .{ .name = "prefix", .read = node.modernPrefixRead, .decl = "Dom\\Attr" },
    .{ .name = "localName", .read = node.localNameRead, .decl = "Dom\\Attr" },
    .{ .name = "name", .read = attr.nameRead, .decl = "Dom\\Attr" },
    .{ .name = "value", .read = attr.valueRead, .write = attr.valueWrite, .type = "string", .decl = "Dom\\Attr" },
    .{ .name = "ownerElement", .read = attr.ownerElementRead, .decl = "Dom\\Attr" },
    .{ .name = "specified", .read = attr.specifiedRead, .decl = "Dom\\Attr" },
}, modern_node_props), &.{ rw_node_value, rw_text_content });

const modern_element_props = dom.overwriteProps(dom.mergeProps(&.{
    .{ .name = "namespaceURI", .read = node.namespaceUriRead, .decl = "Dom\\Element" },
    .{ .name = "prefix", .read = node.modernPrefixRead, .decl = "Dom\\Element" },
    .{ .name = "localName", .read = node.localNameRead, .decl = "Dom\\Element" },
    .{ .name = "tagName", .read = element.tagNameRead, .decl = "Dom\\Element" },
    .{ .name = "id", .read = element.idRead, .write = element.idWrite, .type = "string", .decl = "Dom\\Element" },
    .{ .name = "className", .read = element.classNameRead, .write = element.classNameWrite, .type = "string", .decl = "Dom\\Element" },
    .{ .name = "classList", .read = element.classListRead, .decl = "Dom\\Element" },
    .{ .name = "attributes", .read = node.attributesRead, .decl = "Dom\\Element" },
    .{ .name = "children", .read = tree.childrenRead, .decl = "Dom\\Element" },
    .{ .name = "firstElementChild", .read = tree.firstElementChildRead, .decl = "Dom\\Element" },
    .{ .name = "lastElementChild", .read = tree.lastElementChildRead, .decl = "Dom\\Element" },
    .{ .name = "childElementCount", .read = tree.childElementCountRead, .decl = "Dom\\Element" },
    .{ .name = "previousElementSibling", .read = node.previousElementSiblingRead, .decl = "Dom\\Element" },
    .{ .name = "nextElementSibling", .read = node.nextElementSiblingRead, .decl = "Dom\\Element" },
    .{ .name = "innerHTML", .read = inner_outer.innerHtmlRead, .write = inner_outer.innerHtmlWrite, .type = "string", .decl = "Dom\\Element" },
    .{ .name = "outerHTML", .read = inner_outer.outerHtmlRead, .write = inner_outer.outerHtmlWrite, .type = "string", .decl = "Dom\\Element" },
    .{ .name = "substitutedNodeValue", .read = element.substitutedNodeValueRead, .write = element.substitutedNodeValueWrite, .type = "string", .decl = "Dom\\Element" },
}, modern_node_props), &.{rw_text_content});

const modern_text_props = dom.mergeProps(&.{
    .{ .name = "wholeText", .read = text.wholeTextRead, .decl = "Dom\\Text" },
}, modern_characterdata_props);

const modern_documenttype_props = dom.mergeProps(&.{
    .{ .name = "name", .read = documenttype.nameRead, .decl = "Dom\\DocumentType" },
    .{ .name = "entities", .read = documenttype.entitiesRead, .decl = "Dom\\DocumentType" },
    .{ .name = "notations", .read = documenttype.notationsRead, .decl = "Dom\\DocumentType" },
    .{ .name = "publicId", .read = documenttype.publicIdRead, .decl = "Dom\\DocumentType" },
    .{ .name = "systemId", .read = documenttype.systemIdRead, .decl = "Dom\\DocumentType" },
    .{ .name = "internalSubset", .read = documenttype.internalSubsetRead, .decl = "Dom\\DocumentType" },
}, modern_node_props);

const modern_entity_props = dom.mergeProps(&.{
    .{ .name = "publicId", .read = entity.publicIdRead, .decl = "Dom\\Entity" },
    .{ .name = "systemId", .read = entity.systemIdRead, .decl = "Dom\\Entity" },
    .{ .name = "notationName", .read = entity.notationNameRead, .decl = "Dom\\Entity" },
}, modern_node_props);

const modern_pi_props = dom.mergeProps(&.{
    .{ .name = "target", .read = processinginstruction.targetRead, .decl = "Dom\\ProcessingInstruction" },
    .{ .name = "data", .read = processinginstruction.dataRead, .write = processinginstruction.dataWrite, .type = "string", .decl = "Dom\\ProcessingInstruction" },
}, modern_characterdata_props);

const modern_xpath_props = [_]dom.Prop{
    .{ .name = "document", .read = xpath.documentRead, .decl = "Dom\\XPath" },
    .{ .name = "registerNodeNamespaces", .read = xpath.registerNodeNsRead, .write = xpath.registerNodeNsWrite, .type = "bool", .decl = "Dom\\XPath" },
};

const modern_node_methods = [_]dom.Method{
    .{ .name = "__construct", .func = node.modernConstruct, .visibility = .private, .is_final = true },
    .{ .name = "getRootNode", .func = node.getRootNode },
    .{ .name = "hasChildNodes", .func = node.hasChildNodes },
    .{ .name = "normalize", .func = node.normalize },
    .{ .name = "cloneNode", .func = node.cloneNodeMethod },
    .{ .name = "isEqualNode", .func = node.modernIsEqualNode },
    .{ .name = "isSameNode", .func = node.modernIsSameNode },
    .{ .name = "compareDocumentPosition", .func = node.modernCompareDocumentPosition },
    .{ .name = "contains", .func = node.modernContains },
    .{ .name = "lookupPrefix", .func = node.modernLookupPrefix },
    .{ .name = "lookupNamespaceURI", .func = node.lookupNamespaceURI },
    .{ .name = "isDefaultNamespace", .func = node.modernIsDefaultNamespace },
    .{ .name = "insertBefore", .func = node.modernInsertBefore },
    .{ .name = "appendChild", .func = node.modernAppendChild },
    .{ .name = "replaceChild", .func = node.modernReplaceChild },
    .{ .name = "removeChild", .func = node.modernRemoveChild },
    .{ .name = "getLineNo", .func = node.getLineNo },
    .{ .name = "getNodePath", .func = node.modernGetNodePath },
    .{ .name = "C14N", .func = node.c14n },
    .{ .name = "C14NFile", .func = node.c14nFile },
    .{ .name = "__sleep", .func = node.sleep },
    .{ .name = "__wakeup", .func = node.wakeup },
};

const child_node_methods = [_]dom.Method{
    .{ .name = "remove", .func = tree.removeMethod },
    .{ .name = "before", .func = tree.beforeMethod },
    .{ .name = "after", .func = tree.afterMethod },
    .{ .name = "replaceWith", .func = tree.replaceWithMethod },
};

const modern_fragment_methods = [_]dom.Method{
    .{ .name = "appendXml", .func = documentfragment.appendXML },
    .{ .name = "append", .func = tree.appendMethod },
    .{ .name = "prepend", .func = tree.prependMethod },
    .{ .name = "replaceChildren", .func = tree.replaceChildrenMethod },
    .{ .name = "querySelector", .func = element.querySelector },
    .{ .name = "querySelectorAll", .func = element.querySelectorAll },
};

const modern_characterdata_methods = [_]dom.Method{
    .{ .name = "substringData", .func = characterdata.substringData },
    .{ .name = "appendData", .func = characterdata.modernAppendData },
    .{ .name = "insertData", .func = characterdata.modernInsertData },
    .{ .name = "deleteData", .func = characterdata.modernDeleteData },
    .{ .name = "replaceData", .func = characterdata.modernReplaceData },
} ++ child_node_methods;

const modern_element_methods = [_]dom.Method{
    .{ .name = "hasAttributes", .func = node.hasAttributes },
    .{ .name = "getAttributeNames", .func = element.getAttributeNames },
    .{ .name = "getAttribute", .func = element.getAttribute },
    .{ .name = "getAttributeNS", .func = element.getAttributeNS },
    .{ .name = "setAttribute", .func = element.setAttribute },
    .{ .name = "setAttributeNS", .func = element.setAttributeNS },
    .{ .name = "removeAttribute", .func = element.modernRemoveAttribute },
    .{ .name = "removeAttributeNS", .func = element.removeAttributeNS },
    .{ .name = "toggleAttribute", .func = element.toggleAttribute },
    .{ .name = "hasAttribute", .func = element.hasAttribute },
    .{ .name = "hasAttributeNS", .func = element.hasAttributeNS },
    .{ .name = "getAttributeNode", .func = element.getAttributeNode },
    .{ .name = "getAttributeNodeNS", .func = element.getAttributeNodeNS },
    .{ .name = "setAttributeNode", .func = element.modernSetAttributeNodeNS },
    .{ .name = "setAttributeNodeNS", .func = element.modernSetAttributeNodeNS },
    .{ .name = "removeAttributeNode", .func = element.modernRemoveAttributeNode },
    .{ .name = "getElementsByTagName", .func = element.modernGetElementsByTagName },
    .{ .name = "getElementsByTagNameNS", .func = element.modernGetElementsByTagNameNS },
    .{ .name = "getElementsByClassName", .func = element.getElementsByClassName },
    .{ .name = "insertAdjacentElement", .func = element.modernInsertAdjacentElement },
    .{ .name = "insertAdjacentText", .func = element.modernInsertAdjacentText },
    .{ .name = "insertAdjacentHTML", .func = element.insertAdjacentHTML },
    .{ .name = "setIdAttribute", .func = element.setIdAttribute },
    .{ .name = "setIdAttributeNS", .func = element.setIdAttributeNS },
    .{ .name = "setIdAttributeNode", .func = element.modernSetIdAttributeNode },
} ++ child_node_methods ++ [_]dom.Method{
    .{ .name = "append", .func = tree.appendMethod },
    .{ .name = "prepend", .func = tree.prependMethod },
    .{ .name = "replaceChildren", .func = tree.replaceChildrenMethod },
    .{ .name = "querySelector", .func = element.querySelector },
    .{ .name = "querySelectorAll", .func = element.querySelectorAll },
    .{ .name = "closest", .func = element.closest },
    .{ .name = "matches", .func = element.matches },
    .{ .name = "getInScopeNamespaces", .func = element.getInScopeNamespaces },
    .{ .name = "getDescendantNamespaces", .func = element.getDescendantNamespaces },
    .{ .name = "rename", .func = element.rename },
};

const modern_document_methods = [_]dom.Method{
    .{ .name = "getElementsByTagName", .func = element.modernGetElementsByTagName },
    .{ .name = "getElementsByTagNameNS", .func = element.modernGetElementsByTagNameNS },
    .{ .name = "getElementsByClassName", .func = element.getElementsByClassName },
    .{ .name = "createElement", .func = document.modernCreateElement },
    .{ .name = "createElementNS", .func = document.modernCreateElementNS },
    .{ .name = "createDocumentFragment", .func = document.createDocumentFragment },
    .{ .name = "createTextNode", .func = document.createTextNode },
    .{ .name = "createCDATASection", .func = document.createCDATASection },
    .{ .name = "createComment", .func = document.createComment },
    .{ .name = "createProcessingInstruction", .func = document.modernCreateProcessingInstruction },
    .{ .name = "importNode", .func = document.modernImportNode },
    .{ .name = "adoptNode", .func = document.modernAdoptNode },
    .{ .name = "createAttribute", .func = document.createAttribute },
    .{ .name = "createAttributeNS", .func = document.createAttributeNS },
    .{ .name = "getElementById", .func = document.getElementById },
    .{ .name = "registerNodeClass", .func = document.modernRegisterNodeClass },
    .{ .name = "schemaValidate", .func = document.schemaValidateFile },
    .{ .name = "schemaValidateSource", .func = document.schemaValidateSource },
    .{ .name = "relaxNgValidate", .func = document.relaxNGValidateFile },
    .{ .name = "relaxNgValidateSource", .func = document.relaxNGValidateSource },
    .{ .name = "append", .func = tree.appendMethod },
    .{ .name = "prepend", .func = tree.prependMethod },
    .{ .name = "replaceChildren", .func = document.replaceChildren },
    .{ .name = "importLegacyNode", .func = document.importLegacyNode },
    .{ .name = "querySelector", .func = element.querySelector },
    .{ .name = "querySelectorAll", .func = element.querySelectorAll },
};

const html_document_methods = [_]dom.Method{
    .{ .name = "createEmpty", .func = html_document.createEmpty, .is_static = true },
    .{ .name = "createFromFile", .func = html_document.createFromFile, .is_static = true },
    .{ .name = "createFromString", .func = html_document.createFromString, .is_static = true },
    .{ .name = "saveXml", .func = document.modernSaveXml },
    .{ .name = "saveXmlFile", .func = document.save },
    .{ .name = "saveHtml", .func = html_document.saveHtml },
    .{ .name = "saveHtmlFile", .func = html_document.saveHtmlFile },
};

const xml_document_methods = [_]dom.Method{
    .{ .name = "createEmpty", .func = xml_document.createEmpty, .is_static = true },
    .{ .name = "createFromFile", .func = xml_document.createFromFile, .is_static = true },
    .{ .name = "createFromString", .func = xml_document.createFromString, .is_static = true },
    .{ .name = "createEntityReference", .func = document.createEntityReference },
    .{ .name = "validate", .func = document.validate },
    .{ .name = "xinclude", .func = document.modernXinclude },
    .{ .name = "saveXml", .func = document.modernSaveXml },
    .{ .name = "saveXmlFile", .func = document.save },
};

const modern_xpath_methods = [_]dom.Method{
    .{ .name = "__construct", .func = xpath.modernConstruct },
    .{ .name = "evaluate", .func = xpath.modernEvaluate },
    .{ .name = "query", .func = xpath.modernQuery },
    .{ .name = "registerNamespace", .func = xpath.registerNamespace },
    .{ .name = "registerPhpFunctions", .func = xpath.registerPhpFunctions },
    .{ .name = "registerPhpFunctionNS", .func = xpath.registerPhpFunctionNS },
    .{ .name = "quote", .func = xpath.quote, .is_static = true },
};

// readonly final class Dom\NamespaceInfo: plain readonly properties
fn registerNamespaceInfo(vm: *VM, a: std.mem.Allocator) !void {
    var def = vm_mod.ClassDef{ .name = "Dom\\NamespaceInfo", .is_final = true, .is_readonly = true, .no_dynamic_properties = true };
    try def.properties.append(a, .{ .name = "prefix", .default = .undef, .is_readonly = true, .type_str = "?string" });
    try def.properties.append(a, .{ .name = "namespaceURI", .default = .undef, .is_readonly = true, .type_str = "?string" });
    try def.properties.append(a, .{ .name = "element", .default = .undef, .is_readonly = true, .type_str = "Dom\\Element" });
    try def.addMethod(a, .{ .name = "__construct", .arity = 0, .visibility = .private });
    try vm.native_fns.put(a, "Dom\\NamespaceInfo::__construct", node.modernConstruct);
    def.slot_layout = try vm.buildSlotLayout(&def);
    try vm.classes.put(a, "Dom\\NamespaceInfo", def);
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
        .{ "Dom\\INDEX_SIZE_ERR", 1 },
        .{ "Dom\\STRING_SIZE_ERR", 2 },
        .{ "Dom\\HIERARCHY_REQUEST_ERR", 3 },
        .{ "Dom\\WRONG_DOCUMENT_ERR", 4 },
        .{ "Dom\\INVALID_CHARACTER_ERR", 5 },
        .{ "Dom\\NO_DATA_ALLOWED_ERR", 6 },
        .{ "Dom\\NO_MODIFICATION_ALLOWED_ERR", 7 },
        .{ "Dom\\NOT_FOUND_ERR", 8 },
        .{ "Dom\\NOT_SUPPORTED_ERR", 9 },
        .{ "Dom\\INUSE_ATTRIBUTE_ERR", 10 },
        .{ "Dom\\INVALID_STATE_ERR", 11 },
        .{ "Dom\\SYNTAX_ERR", 12 },
        .{ "Dom\\INVALID_MODIFICATION_ERR", 13 },
        .{ "Dom\\NAMESPACE_ERR", 14 },
        .{ "Dom\\VALIDATION_ERR", 16 },
        .{ "Dom\\HTML_NO_DEFAULT_NS", @import("html_document.zig").HTML_NO_DEFAULT_NS },
    };
    inline for (longs) |k| try cs.put(a, k[0], .{ .int = k[1] });
}

pub fn domImportSimplexml(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return importSimplexmlCommon(ctx, a, .legacy);
}

pub fn modernImportSimplexml(ctx: *NativeContext, a: []const Value) RuntimeError!NativeResult {
    return importSimplexmlCommon(ctx, a, .modern);
}

// dom_import_simplexml_common
fn importSimplexmlCommon(ctx: *NativeContext, a: []const Value, new_class: dom.libxml.ClassType) RuntimeError!NativeResult {
    const p = dom.args(ctx, a);
    const v: Value = if (a.len > 0) a[0] else .null;
    if (v != .object) return p.typeError(0, "node", "object");
    dom.libxml.activate(ctx.vm);
    const nodep = dom.libxml.importNode(ctx.vm, v);
    const nodeobj = dom.libxml.nodeObjectOf(v.object);
    if (nodep) |n| if (nodeobj) |nobj| if (nobj.document) |doc| if (n.type == c.XML_ELEMENT_NODE or n.type == c.XML_ATTRIBUTE_NODE) {
        const old = doc.class_type;
        if (old != .unset and old != new_class) {
            return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($node) must not be already imported as a {s}", .{ dom.label(ctx), if (new_class == .modern) "DOMNode" else "Dom\\Node" });
        }
        // one representation per node
        doc.class_type = new_class;
        if (old != .modern and new_class == .modern and n.doc != null) @import("xml_document.zig").convertToModern(doc, n.doc);
        return NativeResult.borrowed(try dom.createObjectIn(ctx, n, nobj.document));
    };
    return dom.throwFmt(ctx, "TypeError", "{s}(): Argument #1 ($node) is not a valid node type", .{dom.label(ctx)});
}

pub const entries = .{
    .{ "dom_import_simplexml", domImportSimplexml },
    .{ "Dom\\import_simplexml", modernImportSimplexml },
};
