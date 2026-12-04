// php's ext/dom/obj_map.c: what a DOMNodeList or DOMNamedNodeMap is a view
// of (child nodes, attributes, elements by tag name, an xpath node set, a
// dtd's entities or notations), with the cached position that makes walking
// a live list linear

const std = @import("std");
const dom = @import("php_dom.zig");
const libxml = dom.libxml;
const c = dom.c;
const vm_mod = @import("../../runtime/vm.zig");
const VM = vm_mod.VM;
const NativeContext = vm_mod.NativeContext;
const Value = dom.Value;
const PhpArray = dom.PhpArray;
const RuntimeError = dom.RuntimeError;
const DomObject = dom.DomObject;

const allocator = std.heap.c_allocator;

pub const Handler = struct {
    length: *const fn (*NNodeMap) i64,
    get_item: *const fn (*NativeContext, *NNodeMap, i64) RuntimeError!Value,
    get_ns_named_item: *const fn (*NativeContext, *NNodeMap, []const u8, ?[]const u8) RuntimeError!?*c.xmlNode,
    has_ns_named_item: *const fn (*NativeContext, *NNodeMap, []const u8, ?[]const u8) RuntimeError!bool,
    // an html collection's walk for namedItem()
    collection_named_item_iter: ?*const fn (*NNodeMap, *CollectionIter) void = null,
    use_cache: bool,
    nameless: bool,
};

// php_dom_obj_map_collection_iter
pub const CollectionIter = struct {
    cur: i64 = 0,
    next: i64 = 0,
    candidate: ?*c.xmlNode = null,
    basep: *c.xmlNode,
};

// dom_nnodemap_object
pub const NNodeMap = struct {
    baseobj: ?*DomObject = null,
    cached_length: i64 = -1,
    ht: ?*c.xmlHashTable = null,
    // an xpath node set's nodes, held
    array: ?*PhpArray = null,
    local: ?[]u8 = null,
    local_lower: ?[]u8 = null,
    ns: ?[]u8 = null,
    cache_tag: libxml.CacheTag = .{},
    cached_obj: ?*DomObject = null,
    cached_obj_index: i64 = 0,
    dict: ?*c.xmlDict = null,
    handler: *const Handler = &noop,
    // getElementsByClassName's class names (php's map->array)
    token_set: ?*@import("token_list.zig").TokenSet = null,

    pub fn create() !*NNodeMap {
        const m = try allocator.create(NNodeMap);
        m.* = .{};
        return m;
    }

    // dom_nnodemap_objects_free_storage
    pub fn destroy(self: *NNodeMap, vm: ?*VM) void {
        if (self.cached_obj) |o| if (vm) |v| v.releaseValue(.{ .object = o.obj() });
        if (self.local) |l| allocator.free(l);
        if (self.ns) |n| allocator.free(n);
        if (self.local_lower) |l| allocator.free(l);
        if (self.array) |arr| if (vm) |v| v.releaseValue(.{ .array = arr });
        if (self.baseobj) |b| if (vm) |v| v.releaseValue(.{ .object = b.obj() });
        if (self.dict) |d| c.xmlDictFree(d);
        if (self.token_set) |ts| {
            ts.deinit();
            allocator.destroy(ts);
        }
        allocator.destroy(self);
    }

    fn baseNode(self: *NNodeMap) ?*c.xmlNode {
        return dom.getNode(self.baseobj);
    }

    fn localSlice(self: *const NNodeMap) []const u8 {
        return self.local orelse "";
    }
};

fn releaseCachedObj(vm: *VM, map: *NNodeMap) void {
    if (map.cached_obj) |o| {
        map.cached_obj = null;
        map.cached_obj_index = 0;
        vm.releaseValue(.{ .object = o.obj() });
    }
}

fn resetCache(vm: *VM, map: *NNodeMap) void {
    releaseCachedObj(vm, map);
    map.cached_length = -1;
}

// php_dom_is_cache_tag_stale_from_node
fn isCacheTagStaleFromNode(tag: *const libxml.CacheTag, node: *const c.xmlNode) bool {
    const ptr = libxml.nodePtrOf(node) orelse return true;
    const object_private = ptr._private orelse return true;
    const doc = object_private.document orelse return true;
    return libxml.isCacheTagStale(tag, &doc.cache_tag);
}

fn markCacheTagUpToDateFromNode(tag: *libxml.CacheTag, node: *const c.xmlNode) void {
    const ptr = libxml.nodePtrOf(node) orelse return;
    const object_private = ptr._private orelse return;
    if (object_private.document) |doc| tag.modification_nr = doc.cache_tag.modification_nr;
}

// dom_nodelist_iter_start_first_child
pub fn iterStartFirstChild(nodep: *c.xmlNode) ?*c.xmlNode {
    if (nodep.type == c.XML_ENTITY_REF_NODE) _ = @import("entityreference.zig").fetchAndSyncDeclaration(nodep);
    return nodep.children;
}

fn xmlhtLength(map: *NNodeMap) i64 {
    return if (map.ht) |ht| c.xmlHashSize(ht) else 0;
}

fn nodesetLength(map: *NNodeMap) i64 {
    return if (map.array) |a| @intCast(a.entries.items.len) else 0;
}

fn propLength(map: *NNodeMap) i64 {
    var count: i64 = 0;
    const nodep = map.baseNode() orelse return 0;
    var cur: ?*c.xmlAttr = nodep.properties;
    while (cur) |a| : (cur = a.*.next) count += 1;
    return count;
}

fn nodesLength(map: *NNodeMap) i64 {
    var count: i64 = 0;
    const nodep = map.baseNode() orelse return 0;
    var cur = iterStartFirstChild(nodep);
    while (cur) |n| : (cur = n.next) count += 1;
    return count;
}

fn elementsLength(map: *NNodeMap) i64 {
    var count: i64 = 0;
    const nodep = map.baseNode() orelse return 0;
    var cur = iterStartFirstChild(nodep);
    while (cur) |n| : (cur = n.next) {
        if (n.type == c.XML_ELEMENT_NODE) count += 1;
    }
    return count;
}

fn byTagNameLength(map: *NNodeMap) i64 {
    var count: i64 = 0;
    const basep = map.baseNode() orelse return 0;
    _ = dom.getElementsByTagNameNsRaw(basep, dom.firstChildOfContainer(basep), map.ns, map.localSlice(), map.local_lower orelse "", &count, std.math.maxInt(i64) - 1);
    return count;
}

// dom_matches_class_name
fn matchesClassName(map: *const NNodeMap, nodep: *const c.xmlNode) bool {
    if (nodep.type != c.XML_ELEMENT_NODE) return false;
    const classes = c.xmlHasNsProp(nodep, "class", null) orelse return false;
    const v = libxml.attrValue(classes);
    defer if (v.free) c.xmlFree.?(@ptrCast(@constCast(v.value)));
    const quirks = if (map.baseobj.?.nobj.document) |d| d.quirks_mode == .quirks else false;
    return @import("token_list.zig").orderedSetAllContained(map.token_set.?, std.mem.span(v.value), quirks);
}

fn byClassNameLength(map: *NNodeMap) i64 {
    var count: i64 = 0;
    const basep = map.baseNode() orelse return 0;
    var nodep = dom.firstChildOfContainer(basep);
    while (nodep) |n| {
        if (matchesClassName(map, n)) count += 1;
        nodep = dom.nextInTreeOrder(n, basep);
    }
    return count;
}

fn zeroLength(_: *NNodeMap) i64 {
    return 0;
}

fn retNode(ctx: *NativeContext, map: *NNodeMap, node: ?*c.xmlNode) RuntimeError!Value {
    const n = node orelse return .null;
    return dom.createObject(ctx, n, map.baseobj);
}

fn entityItem(ctx: *NativeContext, map: *NNodeMap, index: i64) RuntimeError!Value {
    const node = if (map.ht) |ht| try dom.libxmlHashIter(ctx, ht, index) else null;
    return retNode(ctx, map, node);
}

fn notationItem(ctx: *NativeContext, map: *NNodeMap, index: i64) RuntimeError!Value {
    var node = if (map.ht) |ht| try dom.libxmlHashIter(ctx, ht, index) else null;
    if (node) |n| {
        const notation: *c.xmlNotation = @ptrCast(@alignCast(n));
        const dtd: ?*c.xmlDtd = @ptrCast(map.baseNode());
        node = dom.createNotation(dtd, notation.name, notation.PublicID, notation.SystemID);
    }
    return retNode(ctx, map, node);
}

fn nodesetItem(_: *NativeContext, map: *NNodeMap, index: i64) RuntimeError!Value {
    const arr = map.array orelse return .null;
    const v = arr.get(.{ .int = index });
    if (v == .undef) return .null;
    return v;
}

const StartPoint = struct { node: ?*c.xmlNode, index: i64 };

// dom_obj_map_get_start_point: the cached object for a forward walk
fn startPoint(vm: *VM, map: *NNodeMap, basep: *c.xmlNode, index: i64) StartPoint {
    if (index >= map.cached_obj_index and map.cached_obj != null and !isCacheTagStaleFromNode(&map.cache_tag, basep)) {
        if (dom.getNode(map.cached_obj)) |cached| {
            return .{ .node = cached, .index = index - map.cached_obj_index };
        }
        resetCache(vm, map);
    }
    return .{ .node = null, .index = index };
}

// dom_map_cache_obj
fn cacheObj(vm: *VM, map: *NNodeMap, itemnode: *c.xmlNode, index: i64, v: Value) void {
    if (v != .object) return;
    const cached = dom.intern(v.object) orelse return;
    v.object.retain();
    if (isCacheTagStaleFromNode(&map.cache_tag, itemnode)) {
        markCacheTagUpToDateFromNode(&map.cache_tag, itemnode);
        resetCache(vm, map);
    } else {
        releaseCachedObj(vm, map);
    }
    map.cached_obj_index = index;
    map.cached_obj = cached;
}

fn attributesItem(ctx: *NativeContext, map: *NNodeMap, index_in: i64) RuntimeError!Value {
    var itemnode: ?*c.xmlNode = null;
    if (map.baseNode()) |nodep| if (index_in >= 0) {
        var index = index_in;
        itemnode = @ptrCast(nodep.properties);
        while (index > 0 and itemnode != null) : (index -= 1) itemnode = itemnode.?.next;
    };
    return retNode(ctx, map, itemnode);
}

fn nodesItem(ctx: *NativeContext, map: *NNodeMap, index: i64) RuntimeError!Value {
    var itemnode: ?*c.xmlNode = null;
    if (map.baseNode()) |nodep| if (index >= 0) {
        var sp = startPoint(ctx.vm, map, nodep, index);
        itemnode = sp.node orelse iterStartFirstChild(nodep);
        while (sp.index > 0 and itemnode != null) : (sp.index -= 1) itemnode = itemnode.?.next;
    };
    const v = try retNode(ctx, map, itemnode);
    if (itemnode) |n| cacheObj(ctx.vm, map, n, index, v);
    return v;
}

fn elementsItem(ctx: *NativeContext, map: *NNodeMap, index: i64) RuntimeError!Value {
    var itemnode: ?*c.xmlNode = null;
    if (map.baseNode()) |nodep| if (index >= 0) {
        var sp = startPoint(ctx.vm, map, nodep, index);
        if (sp.node) |n| {
            itemnode = n;
        } else {
            itemnode = nodep.children;
            while (itemnode != null and itemnode.?.type != c.XML_ELEMENT_NODE) itemnode = itemnode.?.next;
        }
        while (sp.index > 0 and itemnode != null) : (sp.index -= 1) {
            itemnode = itemnode.?.next;
            while (itemnode != null and itemnode.?.type != c.XML_ELEMENT_NODE) itemnode = itemnode.?.next;
        }
        if (itemnode != null and itemnode.?.type != c.XML_ELEMENT_NODE) itemnode = null;
    };
    const v = try retNode(ctx, map, itemnode);
    if (itemnode) |n| cacheObj(ctx.vm, map, n, index, v);
    return v;
}

fn byTagNameItem(ctx: *NativeContext, map: *NNodeMap, index: i64) RuntimeError!Value {
    var itemnode: ?*c.xmlNode = null;
    if (map.baseNode()) |nodep| if (index >= 0) {
        var count: i64 = 0;
        const sp = startPoint(ctx.vm, map, nodep, index);
        const start = sp.node orelse dom.firstChildOfContainer(nodep);
        itemnode = dom.getElementsByTagNameNsRaw(nodep, start, map.ns, map.localSlice(), map.local_lower orelse "", &count, sp.index);
    };
    const v = try retNode(ctx, map, itemnode);
    if (itemnode) |n| cacheObj(ctx.vm, map, n, index, v);
    return v;
}

fn byClassNameItem(ctx: *NativeContext, map: *NNodeMap, index: i64) RuntimeError!Value {
    var itemnode: ?*c.xmlNode = null;
    if (map.baseNode()) |nodep| if (index >= 0) {
        var sp = startPoint(ctx.vm, map, nodep, index);
        if (sp.node) |n| {
            itemnode = n;
        } else {
            itemnode = dom.firstChildOfContainer(nodep);
            while (itemnode != null and !matchesClassName(map, itemnode.?)) itemnode = dom.nextInTreeOrder(itemnode.?, nodep);
        }
        while (sp.index > 0 and itemnode != null) : (sp.index -= 1) {
            itemnode = dom.nextInTreeOrder(itemnode.?, nodep);
            while (itemnode != null and !matchesClassName(map, itemnode.?)) itemnode = dom.nextInTreeOrder(itemnode.?, nodep);
        }
    };
    const v = try retNode(ctx, map, itemnode);
    if (itemnode) |n| cacheObj(ctx.vm, map, n, index, v);
    return v;
}

fn namedItemElementsIter(_: *NNodeMap, iter: *CollectionIter) void {
    iter.candidate = if (iter.candidate) |cand| cand.next else iter.basep.children;
    while (iter.candidate != null and iter.candidate.?.type != c.XML_ELEMENT_NODE) iter.candidate = iter.candidate.?.next;
}

fn namedItemNullIter(_: *NNodeMap, _: *CollectionIter) void {}

fn namedItemByTagNameIter(map: *NNodeMap, iter: *CollectionIter) void {
    const nodep = iter.candidate orelse iter.basep.children;
    iter.candidate = dom.getElementsByTagNameNsRaw(iter.basep, nodep, map.ns, map.localSlice(), map.local_lower orelse "", &iter.cur, iter.next);
    iter.next = iter.cur + 1;
}

fn namedItemByClassNameIter(map: *NNodeMap, iter: *CollectionIter) void {
    const basep = iter.basep;
    var nodep = if (iter.candidate) |cand| dom.nextInTreeOrder(cand, basep) else dom.firstChildOfContainer(basep);
    while (nodep != null and !matchesClassName(map, nodep.?)) nodep = dom.nextInTreeOrder(nodep.?, basep);
    iter.candidate = nodep;
}

fn nullItem(_: *NativeContext, _: *NNodeMap, _: i64) RuntimeError!Value {
    return .null;
}

// php_dom_get_nodelist_length
pub fn nodelistLength(vm: *VM, i: *DomObject) i64 {
    const map = i.map orelse return 0;
    if (map.handler.use_cache) {
        const nodep = map.baseNode() orelse return 0;
        if (!isCacheTagStaleFromNode(&map.cache_tag, nodep)) {
            if (map.cached_length >= 0) return map.cached_length;
        } else {
            markCacheTagUpToDateFromNode(&map.cache_tag, nodep);
            resetCache(vm, map);
        }
    }
    const count = map.handler.length(map);
    if (map.handler.use_cache) map.cached_length = count;
    return count;
}

// php_dom_get_namednodemap_length
pub fn namednodemapLength(i: *DomObject) i64 {
    const map = i.map orelse return 0;
    return map.handler.length(map);
}

// php_dom_create_obj_map
pub fn createObjMap(basenode: *DomObject, i: *DomObject, ht: ?*c.xmlHashTable, local: ?[]const u8, ns: ?[]const u8, handler: *const Handler) RuntimeError!void {
    const map = i.map.?;
    basenode.obj().retain();
    const doc: ?*c.xmlDoc = if (basenode.nobj.document) |d| d.ptr else null;
    map.handler = handler;
    map.baseobj = basenode;
    map.ht = ht;
    if (doc) |d| {
        map.dict = d.dict;
        _ = c.xmlDictReference(d.dict);
    }
    if (local) |l| {
        map.local = allocator.dupe(u8, l) catch return error.OutOfMemory;
        const lower = allocator.alloc(u8, l.len) catch return error.OutOfMemory;
        _ = std.ascii.lowerString(lower, l);
        map.local_lower = lower;
    }
    if (ns) |n| map.ns = allocator.dupe(u8, n) catch return error.OutOfMemory;
}

// php_dom_obj_map_get_item_into_zval
pub fn getItem(ctx: *NativeContext, map: ?*NNodeMap, index: i64) RuntimeError!Value {
    const m = map orelse return .null;
    return m.handler.get_item(ctx, m, index);
}

// php_dom_obj_map_get_ns_named_item_into_zval
pub fn getNsNamedItem(ctx: *NativeContext, map: *NNodeMap, named: []const u8, ns: ?[]const u8) RuntimeError!Value {
    const itemnode = try map.handler.get_ns_named_item(ctx, map, named, ns);
    return retNode(ctx, map, itemnode);
}

fn namedEntity(_: *NativeContext, map: *NNodeMap, named: []const u8, _: ?[]const u8) RuntimeError!?*c.xmlNode {
    const ht = map.ht orelse return null;
    var buf: [256]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{named}, 0) catch return null;
    return @ptrCast(@alignCast(c.xmlHashLookup(ht, z.ptr)));
}

fn hasNamedXmlht(ctx: *NativeContext, map: *NNodeMap, named: []const u8, ns: ?[]const u8) RuntimeError!bool {
    return (try namedEntity(ctx, map, named, ns)) != null;
}

fn namedNotation(_: *NativeContext, map: *NNodeMap, named: []const u8, _: ?[]const u8) RuntimeError!?*c.xmlNode {
    const ht = map.ht orelse return null;
    var buf: [256]u8 = undefined;
    const z = std.fmt.bufPrintSentinel(&buf, "{s}", .{named}, 0) catch return null;
    const notation: *c.xmlNotation = @ptrCast(@alignCast(c.xmlHashLookup(ht, z.ptr) orelse return null));
    const dtd: ?*c.xmlDtd = @ptrCast(map.baseNode());
    return dom.createNotation(dtd, notation.name, notation.PublicID, notation.SystemID);
}

fn namedProp(ctx: *NativeContext, map: *NNodeMap, named: []const u8, ns: ?[]const u8) RuntimeError!?*c.xmlNode {
    const nodep = map.baseNode() orelse return null;
    const name_z = try dom.zstr(ctx, named);
    if (ns) |n| {
        const ns_z = try dom.zstr(ctx, n);
        const itemnode: ?*c.xmlNode = @ptrCast(c.xmlHasNsProp(nodep, name_z.ptr, ns_z.ptr));
        if (itemnode) |it| if (it.type == c.XML_ATTRIBUTE_DECL) return null;
        return itemnode;
    }
    if (dom.followSpecIntern(map.baseobj)) return @ptrCast(dom.getAttributeNodeByName(nodep, named));
    return @ptrCast(c.xmlHasProp(nodep, name_z.ptr));
}

fn hasNamedProp(ctx: *NativeContext, map: *NNodeMap, named: []const u8, ns: ?[]const u8) RuntimeError!bool {
    return (try namedProp(ctx, map, named, ns)) != null;
}

fn namedNull(_: *NativeContext, _: *NNodeMap, _: []const u8, _: ?[]const u8) RuntimeError!?*c.xmlNode {
    return null;
}

fn hasNamedNull(_: *NativeContext, _: *NNodeMap, _: []const u8, _: ?[]const u8) RuntimeError!bool {
    return false;
}

pub const attributes = Handler{ .length = propLength, .get_item = attributesItem, .get_ns_named_item = namedProp, .has_ns_named_item = hasNamedProp, .use_cache = false, .nameless = false };
pub const by_tag_name = Handler{ .length = byTagNameLength, .get_item = byTagNameItem, .get_ns_named_item = namedNull, .has_ns_named_item = hasNamedNull, .collection_named_item_iter = namedItemByTagNameIter, .use_cache = true, .nameless = true };
pub const by_class_name = Handler{ .length = byClassNameLength, .get_item = byClassNameItem, .get_ns_named_item = namedNull, .has_ns_named_item = hasNamedNull, .collection_named_item_iter = namedItemByClassNameIter, .use_cache = true, .nameless = true };
pub const child_nodes = Handler{ .length = nodesLength, .get_item = nodesItem, .get_ns_named_item = namedNull, .has_ns_named_item = hasNamedNull, .use_cache = true, .nameless = true };
pub const nodeset = Handler{ .length = nodesetLength, .get_item = nodesetItem, .get_ns_named_item = namedNull, .has_ns_named_item = hasNamedNull, .use_cache = false, .nameless = true };
pub const entities = Handler{ .length = xmlhtLength, .get_item = entityItem, .get_ns_named_item = namedEntity, .has_ns_named_item = hasNamedXmlht, .use_cache = false, .nameless = false };
pub const notations = Handler{ .length = xmlhtLength, .get_item = notationItem, .get_ns_named_item = namedNotation, .has_ns_named_item = hasNamedXmlht, .use_cache = false, .nameless = false };
pub const child_elements = Handler{ .length = elementsLength, .get_item = elementsItem, .get_ns_named_item = namedNull, .has_ns_named_item = hasNamedNull, .collection_named_item_iter = namedItemElementsIter, .use_cache = true, .nameless = true };
pub const noop = Handler{ .length = zeroLength, .get_item = nullItem, .get_ns_named_item = namedNull, .has_ns_named_item = hasNamedNull, .collection_named_item_iter = namedItemNullIter, .use_cache = false, .nameless = true };
