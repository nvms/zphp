// php's ext/dom/lexbor/selectors-adapted/selectors.c: lexbor's selector
// matcher adapted to walk libxml trees. a state machine over entries that
// mirror the parsed selector chain, nested machines for :has/:is/:not and
// nth-child "of", all allocated from lexbor dobjects

const std = @import("std");
const dom = @import("php_dom.zig");
const c = dom.c;
const lx = @import("c_lexbor");
const libxml = dom.libxml;
const nsc = @import("namespace_compat.zig");
const NativeContext = @import("../../runtime/vm.zig").NativeContext;

const Node = c.xmlNode;
const Selector = lx.lxb_css_selector_t;
const SelectorList = lx.lxb_css_selector_list_t;

pub const Status = lx.lxb_status_t;
pub const status_ok: Status = lx.LXB_STATUS_OK;
pub const status_error: Status = lx.LXB_STATUS_ERROR;
pub const status_stop: Status = lx.LXB_STATUS_STOP;

pub const opt_default: u32 = 0;
pub const opt_match_root: u32 = 1 << 1;
pub const opt_match_first: u32 = 1 << 2;
pub const opt_quirks_mode: u32 = 1 << 3;

const comb_descendant = lx.LXB_CSS_SELECTOR_COMBINATOR_DESCENDANT;
const comb_close = lx.LXB_CSS_SELECTOR_COMBINATOR_CLOSE;
const comb_child = lx.LXB_CSS_SELECTOR_COMBINATOR_CHILD;
const comb_sibling = lx.LXB_CSS_SELECTOR_COMBINATOR_SIBLING;
const comb_following = lx.LXB_CSS_SELECTOR_COMBINATOR_FOLLOWING;

pub const Callback = *const fn (node: *const Node, spec: lx.lxb_css_selector_specificity_t, ctx: ?*anyopaque) Status;
const StateFn = *const fn (selectors: *Selectors, entry: *Entry) ?*Entry;

// lxb_selectors_adapted_id
const AdaptedId = struct {
    name: [*c]const u8 = null,
    attr_case_insensitive: bool = false,
};

// lxb_selectors_entry
const Entry = struct {
    id: AdaptedId = .{},
    combinator: lx.lxb_css_selector_combinator_t = 0,
    selector: *const Selector = undefined,
    node: ?*const Node = null,
    next: ?*Entry = null,
    prev: ?*Entry = null,
    following: ?*Entry = null,
    nested: ?*Nested = null,
};

// lxb_selectors_nested
const Nested = struct {
    entry: *Entry = undefined,
    return_state: StateFn = stateFind,
    cb: Callback = cbOk,
    ctx: ?*anyopaque = null,
    root: ?*const Node = null,
    parent: ?*Nested = null,
    first: *Entry = undefined,
    top: *Entry = undefined,
    index: usize = 0,
    forward: bool = false,
};

// lxb_selectors
pub const Selectors = struct {
    state: StateFn = stateFind,
    objs: [*c]lx.lexbor_dobject_t = null,
    nested: [*c]lx.lexbor_dobject_t = null,
    current: *Nested = undefined,
    options: u32 = opt_default,
    status: Status = status_ok,
    // where :blank's DOMException goes
    native: *NativeContext,

    // lxb_selectors_init
    pub fn init(self: *Selectors) Status {
        self.objs = lx.lexbor_dobject_create();
        var status = lx.lexbor_dobject_init(self.objs, 128, @sizeOf(Entry));
        if (status != status_ok) return status;
        self.nested = lx.lexbor_dobject_create();
        status = lx.lexbor_dobject_init(self.nested, 64, @sizeOf(Nested));
        if (status != status_ok) return status;
        self.options = opt_default;
        return status_ok;
    }

    // lxb_selectors_clean
    pub fn clean(self: *Selectors) void {
        lx.lexbor_dobject_clean(self.objs);
        lx.lexbor_dobject_clean(self.nested);
    }

    // lxb_selectors_destroy
    pub fn destroy(self: *Selectors) void {
        self.objs = lx.lexbor_dobject_destroy(self.objs, true);
        self.nested = lx.lexbor_dobject_destroy(self.nested, true);
    }

    fn newEntry(self: *Selectors) *Entry {
        const p = lx.lexbor_dobject_calloc(self.objs) orelse @panic("out of memory");
        const e: *Entry = @ptrCast(@alignCast(p));
        e.* = .{};
        return e;
    }

    fn newNested(self: *Selectors) *Nested {
        const p = lx.lexbor_dobject_calloc(self.nested) orelse @panic("out of memory");
        const n: *Nested = @ptrCast(@alignCast(p));
        n.* = .{};
        return n;
    }
};

fn isElement(node: *const Node) bool {
    return node.type == c.XML_ELEMENT_NODE;
}

fn parentOf(node: *const Node) ?*const Node {
    return node.parent;
}

fn nextOf(node: *const Node) ?*const Node {
    return node.next;
}

fn prevOf(node: *const Node) ?*const Node {
    return node.prev;
}

fn childrenOf(node: *const Node) ?*const Node {
    return node.children;
}

fn prevSel(s: *const Selector) ?*const Selector {
    return s.prev;
}

fn nextSel(s: *const Selector) ?*const Selector {
    return s.next;
}

fn listOf(s: *const Selector) *const SelectorList {
    return s.list;
}

fn zspan(p: [*c]const u8) []const u8 {
    if (p == null) return "";
    return std.mem.span(@as([*:0]const u8, @ptrCast(p)));
}

fn str(s: lx.lexbor_str_t) []const u8 {
    if (s.data == null) return "";
    return s.data[0..s.length];
}

// lxb_selectors_str_cmp_loright: lhs lowercased equals rhs
fn strCmpLoright(lhs: []const u8, rhs: []const u8) bool {
    if (lhs.len != rhs.len) return false;
    for (lhs, rhs) |l, r| {
        if (r != std.ascii.toLower(l)) return false;
    }
    return true;
}

// `name` is lowercase
fn cmpHtmlNameLit(node: *const Node, name: []const u8) bool {
    return std.mem.eql(u8, zspan(node.name), name);
}

fn adaptedCmpNs(a: *const Node, b: *const Node) bool {
    // namespace uris aren't interned, so compare the hrefs
    const an: ?*c.xmlNs = a.ns;
    const bn: ?*c.xmlNs = b.ns;
    if (an == bn) return true;
    return an != null and bn != null and c.xmlStrEqual(an.?.href, bn.?.href) != 0;
}

fn adaptedCmpLocalNameId(node: *const Node, id: *const AdaptedId) bool {
    if (nsc.isHtmlAndDocumentIsHtml(node)) {
        // https://html.spec.whatwg.org/#case-sensitivity-of-selectors: the
        // selector is lowercased, then compared case sensitively
        return strCmpLoright(zspan(id.name), zspan(node.name));
    }
    return std.mem.eql(u8, zspan(node.name), zspan(id.name));
}

fn adaptedAttr(node: *const Node, name: [*:0]const u8) ?*const c.xmlAttr {
    var attr: ?*const c.xmlAttr = null;
    if (nsc.isHtmlAndDocumentIsHtml(node)) {
        // html has no dtd entities to look through
        var cur: ?*const c.xmlAttr = node.properties;
        while (cur) |a| : (cur = a.next) {
            if (strCmpLoright(std.mem.span(name), zspan(a.name))) {
                attr = a;
                break;
            }
        }
    } else {
        attr = c.xmlHasProp(node, name);
    }
    if (attr) |a| if (a.ns != null) return null;
    return attr;
}

fn adaptedHasAttr(node: *const Node, name: [*:0]const u8) bool {
    return adaptedAttr(node, name) != null;
}

// dom_lxb_str_wrapper
const AttrValue = struct {
    value: []const u8,
    raw: [*:0]const u8,
    free: bool,

    fn of(attr: *const c.xmlAttr) AttrValue {
        const v = libxml.attrValue(attr);
        return .{ .value = std.mem.span(v.value), .raw = v.value, .free = v.free };
    }

    fn release(self: AttrValue) void {
        if (self.free) c.xmlFree.?(@ptrCast(@constCast(self.raw)));
    }
};

fn ncasecmp(a: []const u8, b: []const u8) bool {
    return std.ascii.eqlIgnoreCase(a, b);
}

fn attribNameCmp(selector: *const Selector, name: []const u8) bool {
    return selector.name.length == name.len and lx.lexbor_str_data_nlocmp_right(name.ptr, selector.name.data, name.len);
}

// https://html.spec.whatwg.org/#case-sensitivity-of-selectors: attributes
// whose values html elements in html documents compare case-insensitively
const lowercased_html_attrib_names = [_][]const u8{
    "accept",   "accept-charset", "align",  "alink",    "axis",      "bgcolor",    "charset",  "checked",
    "clear",    "codetype",       "color",  "compact",  "declare",   "defer",      "dir",      "direction",
    "disabled", "enctype",        "face",   "frame",    "hreflang",  "http-equiv", "lang",     "language",
    "link",     "media",          "method", "multiple", "nohref",    "noresize",   "noshade",  "nowrap",
    "readonly", "rel",            "rev",    "rules",    "scope",     "scrolling",  "selected", "shape",
    "target",   "text",           "type",   "valign",   "valuetype", "vlink",
};

fn isLowercasedHtmlAttribName(selector: *const Selector) bool {
    for (lowercased_html_attrib_names) |n| {
        if (attribNameCmp(selector, n)) return true;
    }
    return false;
}

fn setEntryId(entry: *Entry, selector: *const Selector) void {
    if (entry.id.name == null) {
        entry.id.attr_case_insensitive = isLowercasedHtmlAttribName(selector);
        entry.id.name = selector.name.data;
    }
}

// lxb_selectors_state_entry_create
fn stateEntryCreate(selectors: *Selectors, selector_in: *const Selector, root: *Entry, node: ?*const Node) *Entry {
    const combinator = selector_in.combinator;
    var selector = selector_in;
    var entry: *Entry = undefined;
    while (true) {
        selector = prevSel(selector).?;
        entry = selectors.newEntry();
        entry.combinator = selector.combinator;
        entry.selector = selector;
        entry.node = node;
        if (root.prev) |rp| {
            rp.next = entry;
            entry.prev = rp;
        }
        entry.next = root;
        root.prev = entry;
        if (!(selector.combinator == comb_close and prevSel(selector) != null)) break;
    }
    entry.combinator = combinator;
    return entry;
}

// lxb_selectors_state_entry_create_forward
fn stateEntryCreateForward(selectors: *Selectors, selector_in: *const Selector, root: *Entry, node: ?*const Node) *Entry {
    const selector = nextSel(selector_in).?;
    const entry = selectors.newEntry();
    entry.combinator = selector.combinator;
    entry.selector = selector;
    entry.node = node;
    entry.prev = root;
    root.next = entry;
    return entry;
}

// lxb_selectors_entry_make_first
fn entryMakeFirst(selectors: *Selectors, selector_in: *const Selector) *Entry {
    var selector = selector_in;
    var prev: ?*Entry = null;
    while (true) {
        const entry = selectors.newEntry();
        entry.selector = selector;
        entry.combinator = comb_close;
        if (prev) |p| {
            p.next = entry;
            entry.prev = p;
        }
        if (selector.combinator != comb_close or prevSel(selector) == null) return entry;
        prev = entry;
        selector = prevSel(selector).?;
    }
}

fn descendant(selectors: *Selectors, entry: *Entry, node_in: *const Node) ?*const Node {
    var node = parentOf(node_in);
    while (node) |n| : (node = parentOf(n)) {
        if (isElement(n) and match(selectors, entry, n)) return n;
    }
    return null;
}

fn descendantForward(selectors: *Selectors, entry: *Entry, start: *const Node) ?*const Node {
    const root: ?*const Node = if (entry.prev) |p| p.node else selectors.current.root;
    var node = start;
    var descend = true;
    while (true) {
        if (descend and childrenOf(node) != null) {
            node = childrenOf(node).?;
        } else {
            while (node != root and nextOf(node) == null) {
                node = parentOf(node) orelse return null;
            }
            if (node == root) return null;
            node = nextOf(node).?;
        }
        if (!isElement(node)) {
            descend = false;
            continue;
        }
        descend = true;
        if (match(selectors, entry, node)) return node;
    }
}

fn close(selectors: *Selectors, entry: *Entry, node: *const Node) ?*const Node {
    return if (match(selectors, entry, node)) node else null;
}

fn child(selectors: *Selectors, entry: *Entry, node: *const Node) ?*const Node {
    const root = parentOf(node) orelse return null;
    if (isElement(root) and match(selectors, entry, root)) return root;
    return null;
}

fn childForward(selectors: *Selectors, entry: *Entry, root_in: *const Node) ?*const Node {
    var root: ?*const Node = undefined;
    if (entry.prev) |p| {
        root = if (p.node == root_in) childrenOf(root_in) else nextOf(root_in);
    } else if (selectors.current.root == root_in) {
        root = childrenOf(root_in);
    } else {
        root = nextOf(root_in);
    }
    while (root) |r| : (root = nextOf(r)) {
        if (isElement(r) and match(selectors, entry, r)) return r;
    }
    return null;
}

fn sibling(selectors: *Selectors, entry: *Entry, node_in: *const Node) ?*const Node {
    var node = prevOf(node_in);
    while (node) |n| : (node = prevOf(n)) {
        if (isElement(n)) return if (match(selectors, entry, n)) n else null;
    }
    return null;
}

fn siblingForward(selectors: *Selectors, entry: *Entry, node_in: *const Node) ?*const Node {
    var node = nextOf(node_in);
    while (node) |n| : (node = nextOf(n)) {
        if (isElement(n)) return if (match(selectors, entry, n)) n else null;
    }
    return null;
}

fn following(selectors: *Selectors, entry: *Entry, node_in: *const Node) ?*const Node {
    var node = prevOf(node_in);
    while (node) |n| : (node = prevOf(n)) {
        if (isElement(n) and match(selectors, entry, n)) return n;
    }
    return null;
}

fn followingForward(selectors: *Selectors, entry: *Entry, node_in: *const Node) ?*const Node {
    var node = nextOf(node_in);
    while (node) |n| : (node = nextOf(n)) {
        if (isElement(n) and match(selectors, entry, n)) return n;
    }
    return null;
}

fn switchToFoundCheck(selectors: *Selectors, current: *Nested) void {
    selectors.state = if (current.forward) stateFoundCheckForward else stateFoundCheck;
}

fn switchToNotFound(selectors: *Selectors, current: *Nested) void {
    selectors.state = if (current.forward) stateNotFoundForward else stateNotFound;
}

// lxb_selectors_find
pub fn find(selectors: *Selectors, root: *const Node, list: *const SelectorList, cb: Callback, ctx: ?*anyopaque) Status {
    const entry = entryMakeFirst(selectors, list.last);
    var nested: Nested = .{ .entry = entry, .first = entry, .top = entry, .cb = cb, .ctx = ctx, .forward = false };
    selectors.current = &nested;
    selectors.status = status_ok;
    return tree(selectors, root);
}

// lxb_selectors_match_node
pub fn matchNode(selectors: *Selectors, node: *const Node, list: *const SelectorList, cb: Callback, ctx: ?*anyopaque) Status {
    if (!isElement(node)) return status_ok;
    const entry = entryMakeFirst(selectors, list.last);
    var nested: Nested = .{ .entry = entry, .first = entry, .top = entry, .cb = cb, .ctx = ctx, .forward = false };
    selectors.current = &nested;
    selectors.status = status_ok;
    const status = run(selectors, node);
    selectors.clean();
    return status;
}

// lxb_selectors_tree
fn tree(selectors: *Selectors, root: *const Node) Status {
    var node = childrenOf(root) orelse {
        selectors.clean();
        return status_ok;
    };
    while (true) {
        var descend = false;
        if (isElement(node)) {
            const status = run(selectors, node);
            if (status != status_ok) {
                if (status == status_stop) break;
                selectors.clean();
                return status;
            }
            descend = true;
        }
        if (descend and childrenOf(node) != null) {
            node = childrenOf(node).?;
        } else {
            while (node != root and nextOf(node) == null) {
                node = parentOf(node) orelse break;
            }
            if (node == root or nextOf(node) == null) break;
            node = nextOf(node).?;
        }
    }
    selectors.clean();
    return status_ok;
}

// lxb_selectors_run
fn run(selectors: *Selectors, node: *const Node) Status {
    const current = selectors.current;
    var entry: ?*Entry = current.entry;
    entry.?.node = node;
    current.root = node;
    selectors.state = stateFind;
    while (entry) |e| entry = selectors.state(selectors, e);
    current.first = current.top;
    current.entry = current.top;
    return selectors.status;
}

// lxb_selectors_state_find
fn stateFind(selectors: *Selectors, entry: *Entry) ?*Entry {
    selectors.state = stateFoundCheck;
    const at = entry.node.?;
    const node: ?*const Node = switch (entry.combinator) {
        comb_descendant => descendant(selectors, entry, at),
        comb_close => close(selectors, entry, at),
        comb_child => child(selectors, entry, at),
        comb_sibling => sibling(selectors, entry, at),
        comb_following => following(selectors, entry, at),
        else => {
            selectors.status = status_error;
            return null;
        },
    };
    if (node) |n| {
        selectors.current.entry.node = n;
    } else {
        selectors.state = stateNotFound;
    }
    return selectors.current.entry;
}

// lxb_selectors_state_find_forward
fn stateFindForward(selectors: *Selectors, entry_in: *Entry) ?*Entry {
    var entry = entry_in;
    selectors.state = stateFoundCheckForward;
    const at = entry.node.?;
    const node: ?*const Node = switch (entry.combinator) {
        comb_descendant => descendantForward(selectors, entry, at),
        comb_close => close(selectors, entry, at),
        comb_child => childForward(selectors, entry, at),
        comb_sibling => siblingForward(selectors, entry, at),
        comb_following => followingForward(selectors, entry, at),
        else => {
            selectors.status = status_error;
            return null;
        },
    };
    if (node) |n| {
        selectors.current.entry.node = n;
        return selectors.current.entry;
    }
    while (true) {
        while (true) {
            entry = entry.prev orelse return nextListForward(selectors, entry);
            if (entry.combinator != comb_close) break;
        }
        if (entry.combinator != comb_sibling) break;
    }
    selectors.current.entry = entry;
    selectors.state = stateFindForward;
    return selectors.current.entry;
}

// lxb_selectors_done
fn done(selectors: *Selectors) ?*Entry {
    const current = selectors.current;
    const parent = current.parent orelse return null;
    selectors.current = parent;
    return parent.entry;
}

// lxb_selectors_exit
fn exit(selectors: *Selectors) ?*Entry {
    const current = selectors.current;
    if (current.parent == null) return null;
    selectors.state = current.return_state;
    return current.entry;
}

// lxb_selectors_state_found_check
fn stateFoundCheck(selectors: *Selectors, _: *Entry) ?*Entry {
    const current = selectors.current;
    const entry = current.entry;
    const node = entry.node;
    if (entry.prev) |prev| {
        selectors.state = stateFind;
        current.entry = prev;
        prev.node = node;
        return prev;
    }
    var selector = entry.selector;
    while (selector.combinator == comb_close and prevSel(selector) != null) {
        selector = prevSel(selector).?;
    }
    if (prevSel(selector) == null) return stateFound(selectors, entry);
    const prev = stateEntryCreate(selectors, selector, entry, node);
    current.entry = prev;
    selectors.state = stateFind;
    return prev;
}

// lxb_selectors_state_found_check_forward
fn stateFoundCheckForward(selectors: *Selectors, _: *Entry) ?*Entry {
    const current = selectors.current;
    const entry = current.entry;
    const node = entry.node;
    if (entry.next) |next| {
        selectors.state = stateFindForward;
        current.entry = next;
        next.node = node;
        return next;
    }
    const selector = entry.selector;
    if (nextSel(selector) == null) return stateFoundForward(selectors, entry);
    const next = stateEntryCreateForward(selectors, selector, entry, node);
    current.entry = next;
    selectors.state = stateFindForward;
    return next;
}

fn foundCommon(selectors: *Selectors, forward: bool) ?*Entry {
    const current = selectors.current;
    const selector = current.entry.selector;
    selectors.state = if (forward) stateFindForward else stateFind;
    selectors.status = current.cb(current.root.?, listOf(selector).specificity, current.ctx);
    if (selectors.options & opt_match_first == 0 and current.parent == null) {
        if (selectors.status == status_ok) {
            const entry = selectors.current.first;
            return if (forward) nextListForward(selectors, entry) else nextList(selectors, entry);
        }
    }
    return done(selectors);
}

// lxb_selectors_state_found
fn stateFound(selectors: *Selectors, _: *Entry) ?*Entry {
    return foundCommon(selectors, false);
}

// lxb_selectors_state_found_forward
fn stateFoundForward(selectors: *Selectors, _: *Entry) ?*Entry {
    return foundCommon(selectors, true);
}

// lxb_selectors_state_not_found
fn stateNotFound(selectors: *Selectors, _: *Entry) ?*Entry {
    const current = selectors.current;
    var entry = current.entry;
    outer: while (true) {
        entry = entry.next orelse return nextList(selectors, entry);
        while (entry.combinator == comb_close) {
            entry = entry.next orelse continue :outer;
        }
        switch (entry.combinator) {
            comb_sibling, comb_child, comb_close => continue :outer,
            else => break,
        }
    }
    current.entry = entry;
    selectors.state = stateFind;
    return entry;
}

// lxb_selectors_state_not_found_forward
fn stateNotFoundForward(selectors: *Selectors, entry_in: *Entry) ?*Entry {
    var entry = entry_in;
    outer: while (true) {
        if (entry.prev == null) return nextListForward(selectors, entry);
        while (entry.combinator == comb_close) {
            entry = entry.prev orelse continue :outer;
        }
        if (entry.combinator == comb_sibling) {
            if (entry.prev) |p| entry = p;
            continue :outer;
        }
        break;
    }
    selectors.current.entry = entry;
    selectors.state = stateFindForward;
    return entry;
}

// lxb_selectors_next_list
fn nextList(selectors: *Selectors, entry: *Entry) ?*Entry {
    if (listOf(entry.selector).next == null) return exit(selectors);
    selectors.state = stateFind;
    // try the following selectors from the selector list
    return makeFollowing(selectors, entry);
}

// lxb_selectors_next_list_forward
fn nextListForward(selectors: *Selectors, entry: *Entry) ?*Entry {
    if (listOf(entry.selector).next == null) return exit(selectors);
    selectors.state = stateFindForward;
    return makeFollowingForward(selectors, entry);
}

// lxb_selectors_make_following
fn makeFollowing(selectors: *Selectors, entry: *Entry) ?*Entry {
    const current = selectors.current;
    if (entry.following) |f| {
        f.node = current.root;
        current.first = f;
        current.entry = f;
        return f;
    }
    const next_list: *const SelectorList = listOf(entry.selector).next;
    const next = entryMakeFirst(selectors, next_list.last);
    next.node = current.root;
    entry.following = next;
    current.first = next;
    current.entry = next;
    return next;
}

// lxb_selectors_make_following_forward
fn makeFollowingForward(selectors: *Selectors, entry: *Entry) ?*Entry {
    const current = selectors.current;
    if (entry.following) |f| {
        f.node = current.root;
        current.first = f;
        current.entry = f;
        return f;
    }
    const next_list: *const SelectorList = listOf(entry.selector).next;
    const next = selectors.newEntry();
    next.selector = next_list.first;
    next.node = current.root;
    next.combinator = next.selector.combinator;
    entry.following = next;
    current.first = next;
    current.entry = next;
    return next;
}

// lxb_selectors_state_after_find
fn stateAfterFind(selectors: *Selectors, _: *Entry) ?*Entry {
    selectors.current = selectors.current.parent.?;
    switchToNotFound(selectors, selectors.current);
    return selectors.current.entry;
}

// lxb_selectors_state_after_not
fn stateAfterNot(selectors: *Selectors, _: *Entry) ?*Entry {
    selectors.current = selectors.current.parent.?;
    switchToFoundCheck(selectors, selectors.current);
    return selectors.current.entry;
}

fn pseudoOf(selector: *const Selector) *const lx.lxb_css_selector_pseudo_t {
    return &selector.u.pseudo;
}

fn anbOf(pseudo: *const lx.lxb_css_selector_pseudo_t) *const lx.lxb_css_selector_anb_of_t {
    return @ptrCast(@alignCast(pseudo.data.?));
}

fn nthChildNode(pseudo: *const lx.lxb_css_selector_pseudo_t, node_in: *const Node) ?*const Node {
    const backwards = pseudo.type == lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NTH_CHILD;
    var node = if (backwards) prevOf(node_in) else nextOf(node_in);
    while (node) |n| {
        if (isElement(n)) return n;
        node = if (backwards) prevOf(n) else nextOf(n);
    }
    return null;
}

fn nthChildDone(selectors: *Selectors, pseudo: *const lx.lxb_css_selector_pseudo_t, index: usize) ?*Entry {
    if (anbCalc(anbOf(pseudo), index)) {
        switchToFoundCheck(selectors, selectors.current);
    } else {
        switchToNotFound(selectors, selectors.current);
    }
    return selectors.current.entry;
}

// lxb_selectors_state_after_nth_child
fn stateAfterNthChild(selectors: *Selectors, entry: *Entry) ?*Entry {
    const current = selectors.current;
    if (current.index == 0) {
        selectors.current = current.parent.?;
        switchToNotFound(selectors, selectors.current);
        return selectors.current.entry;
    }
    const pseudo = pseudoOf(current.parent.?.entry.selector);
    const node = nthChildNode(pseudo, current.root.?) orelse {
        selectors.current = current.parent.?;
        return nthChildDone(selectors, pseudo, current.index);
    };
    current.root = node;
    current.entry.node = node;
    selectors.state = stateFind;
    return entry;
}

// lxb_selectors_state_nth_child_found
fn stateNthChildFound(selectors: *Selectors, entry: *Entry) ?*Entry {
    const current = entry.nested.?;
    const pseudo = pseudoOf(entry.selector);
    const node = nthChildNode(pseudo, current.root.?) orelse return nthChildDone(selectors, pseudo, current.index);
    current.root = node;
    current.entry.node = node;
    selectors.current = current;
    selectors.state = stateFind;
    return current.entry;
}

// lxb_selectors_match
fn match(selectors: *Selectors, entry: *Entry, node: *const Node) bool {
    const selector = entry.selector;
    switch (selector.type) {
        lx.LXB_CSS_SELECTOR_TYPE_ANY => return true,
        lx.LXB_CSS_SELECTOR_TYPE_ELEMENT => {
            setEntryId(entry, selector);
            return adaptedCmpLocalNameId(node, &entry.id);
        },
        lx.LXB_CSS_SELECTOR_TYPE_ID => return matchId(selector, node, selectors.options & opt_quirks_mode != 0),
        lx.LXB_CSS_SELECTOR_TYPE_CLASS => {
            const dom_attr = adaptedAttr(node, "class") orelse return false;
            const trg = AttrValue.of(dom_attr);
            defer trg.release();
            if (trg.value.len == 0) return false;
            return matchClass(trg.value, str(selector.name), selectors.options & opt_quirks_mode != 0);
        },
        lx.LXB_CSS_SELECTOR_TYPE_ATTRIBUTE => return matchAttribute(selector, node, entry),
        lx.LXB_CSS_SELECTOR_TYPE_PSEUDO_CLASS => return pseudoClass(selectors, selector, node),
        lx.LXB_CSS_SELECTOR_TYPE_PSEUDO_CLASS_FUNCTION => return pseudoClassFunction(selectors, selector, node),
        else => return false,
    }
}

fn matchId(selector: *const Selector, node: *const Node, quirks: bool) bool {
    const dom_attr = adaptedAttr(node, "id") orelse return false;
    const src = str(selector.name);
    const trg = AttrValue.of(dom_attr);
    defer trg.release();
    if (trg.value.len != src.len) return false;
    return if (quirks) ncasecmp(trg.value, src) else std.mem.eql(u8, trg.value, src);
}

fn isWhitespace(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\n' or ch == 0x0c or ch == '\r';
}

fn cmpMaybeCase(a: []const u8, b: []const u8, insensitive: bool) bool {
    return if (insensitive) ncasecmp(a, b) else std.mem.eql(u8, a, b);
}

// lxb_selectors_match_class: src as one of target's whitespace separated words
fn matchClass(target: []const u8, src: []const u8, quirks: bool) bool {
    if (target.len < src.len) return false;
    var pos: usize = 0;
    for (target, 0..) |ch, i| {
        if (isWhitespace(ch)) {
            if (i - pos == src.len and cmpMaybeCase(target[pos..i], src, quirks)) return true;
            if (target.len - i < src.len) return false;
            pos = i + 1;
        }
    }
    if (target.len - pos == src.len and src.len != 0) {
        return cmpMaybeCase(target[pos..], src, quirks);
    }
    return false;
}

fn matchAttributeValue(attr: *const lx.lxb_css_selector_attribute_t, force_modifier_i: bool, trg: []const u8, src: []const u8) bool {
    const ins = attr.modifier == lx.LXB_CSS_SELECTOR_MODIFIER_I or force_modifier_i;
    switch (attr.match) {
        lx.LXB_CSS_SELECTOR_MATCH_EQUAL => return trg.len == src.len and cmpMaybeCase(trg, src, ins),
        lx.LXB_CSS_SELECTOR_MATCH_INCLUDE => return matchClass(trg, src, ins),
        lx.LXB_CSS_SELECTOR_MATCH_DASH => {
            if (trg.len == src.len) return cmpMaybeCase(trg, src, ins);
            if (trg.len > src.len) {
                return cmpMaybeCase(trg[0..src.len], src, ins) and trg[src.len] == '-';
            }
            return false;
        },
        lx.LXB_CSS_SELECTOR_MATCH_PREFIX => return src.len != 0 and trg.len >= src.len and cmpMaybeCase(trg[0..src.len], src, ins),
        lx.LXB_CSS_SELECTOR_MATCH_SUFFIX => return src.len != 0 and trg.len >= src.len and cmpMaybeCase(trg[trg.len - src.len ..], src, ins),
        lx.LXB_CSS_SELECTOR_MATCH_SUBSTRING => {
            if (src.len == 0) return false;
            if (ins) return lx.lexbor_str_data_ncasecmp_contain(trg.ptr, trg.len, src.ptr, src.len);
            return std.mem.indexOf(u8, trg, src) != null;
        },
        else => return false,
    }
}

fn matchAttribute(selector: *const Selector, node: *const Node, entry: *Entry) bool {
    const attr = &selector.u.attribute;
    setEntryId(entry, selector);
    const dom_attr = adaptedAttr(node, @ptrCast(entry.id.name)) orelse return false;
    if (attr.value.data == null) return true;
    const trg = AttrValue.of(dom_attr);
    defer trg.release();
    return matchAttributeValue(attr, entry.id.attr_case_insensitive and nsc.isHtmlAndDocumentIsHtml(node), trg.value, str(attr.value));
}

fn isHtml(node: *const Node) bool {
    return nsc.isFast(node, nsc.html_token);
}

fn nameIn(node: *const Node, names: []const []const u8) bool {
    for (names) |n| {
        if (cmpHtmlNameLit(node, n)) return true;
    }
    return false;
}

// lxb_selectors_pseudo_class
fn pseudoClass(selectors: *Selectors, selector: *const Selector, node: *const Node) bool {
    const pseudo = pseudoOf(selector);
    switch (pseudo.type) {
        // https://drafts.csswg.org/selectors/#the-any-link-pseudo and
        // https://html.spec.whatwg.org/multipage/semantics-other.html#selector-link
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_ANY_LINK, lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_LINK => {
            if (isHtml(node) and nameIn(node, &.{ "a", "area" })) return adaptedHasAttr(node, "href");
            return false;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_BLANK => {
            if (selectors.native.vm.pending_exception == null) {
                dom.throwErrorMsg(selectors.native, .not_supported, ":blank selector is not implemented because CSSWG has not yet decided its semantics (https://github.com/w3c/csswg-drafts/issues/1967)", true) catch {};
            }
            return false;
        },
        // https://drafts.csswg.org/selectors/#checked
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_CHECKED => {
            if (!isHtml(node)) return false;
            if (cmpHtmlNameLit(node, "input")) {
                const dom_attr = adaptedAttr(node, "type") orelse return false;
                const v = AttrValue.of(dom_attr);
                defer v.release();
                if (ncasecmp(v.value, "checkbox") or ncasecmp(v.value, "radio")) return adaptedHasAttr(node, "checked");
                return false;
            } else if (cmpHtmlNameLit(node, "option")) {
                return adaptedHasAttr(node, "selected");
            }
            return false;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_DISABLED => return pseudoClassDisabled(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_EMPTY => {
            // what browsers do (https://developer.mozilla.org/en-US/docs/Web/CSS/:empty),
            // not the selectors level 4 draft nobody implements
            var cur = childrenOf(node);
            while (cur) |n| : (cur = nextOf(n)) {
                if (n.type != c.XML_COMMENT_NODE and n.type != c.XML_PI_NODE) return false;
            }
            return true;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_ENABLED => return !pseudoClassDisabled(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FIRST_CHILD => return firstChild(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FIRST_OF_TYPE => return firstOfType(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_LAST_CHILD => return lastChild(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_LAST_OF_TYPE => return lastOfType(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_ONLY_CHILD => return firstChild(node) and lastChild(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_ONLY_OF_TYPE => return firstOfType(node) and lastOfType(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_OPTIONAL => {
            if (isHtml(node) and nameIn(node, &.{ "input", "select", "textarea" })) return !adaptedHasAttr(node, "required");
            return false;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_PLACEHOLDER_SHOWN => {
            if (isHtml(node) and nameIn(node, &.{ "input", "textarea" })) return adaptedHasAttr(node, "placeholder");
            return false;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_READ_ONLY => return !readWrite(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_READ_WRITE => return readWrite(node),
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_REQUIRED => {
            if (isHtml(node) and nameIn(node, &.{ "input", "select", "textarea" })) return adaptedHasAttr(node, "required");
            return false;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_ROOT => {
            const p = parentOf(node) orelse return false;
            return p.type == c.XML_DOCUMENT_FRAG_NODE or p.type == c.XML_DOCUMENT_NODE or p.type == c.XML_HTML_DOCUMENT_NODE;
        },
        else => return false,
    }
}

// lxb_selectors_nested_make
fn nestedMake(selectors: *Selectors, node: *const Node, selector: *const Selector, forward: bool) *Nested {
    const entry = selectors.current.entry;
    entry.node = node;
    if (entry.nested == null) {
        var next: *Entry = undefined;
        if (!forward) {
            next = entryMakeFirst(selectors, selector);
        } else {
            next = selectors.newEntry();
            next.combinator = selector.combinator;
            next.selector = selector;
        }
        const n = selectors.newNested();
        n.top = next;
        n.parent = selectors.current;
        n.forward = forward;
        entry.nested = n;
    }
    const n = entry.nested.?;
    selectors.current = n;
    n.entry = n.top;
    n.first = n.top;
    n.root = node;
    n.ctx = selectors;
    return n;
}

fn listData(pseudo: *const lx.lxb_css_selector_pseudo_t) *const SelectorList {
    return @ptrCast(@alignCast(pseudo.data.?));
}

// lxb_selectors_pseudo_class_function
fn pseudoClassFunction(selectors: *Selectors, selector: *const Selector, node_in: *const Node) bool {
    const pseudo = pseudoOf(selector);
    switch (pseudo.type) {
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_HAS => {
            const current = nestedMake(selectors, node_in, listData(pseudo).first, true);
            current.cb = cbOk;
            current.return_state = stateAfterFind;
            selectors.state = stateFindForward;
            return true;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_CURRENT, lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_IS, lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_WHERE => {
            const current = nestedMake(selectors, node_in, listData(pseudo).last, false);
            current.cb = cbOk;
            current.return_state = stateAfterFind;
            selectors.state = stateFind;
            return true;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NOT => {
            const current = nestedMake(selectors, node_in, listData(pseudo).last, false);
            current.cb = cbNot;
            current.return_state = stateAfterNot;
            selectors.state = stateFind;
            return true;
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NTH_CHILD, lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NTH_LAST_CHILD => {
            const anb = anbOf(pseudo);
            if (anb.of != null) {
                const of: *const SelectorList = anb.of;
                const current = nestedMake(selectors, node_in, of.last, false);
                current.return_state = stateAfterNthChild;
                current.cb = cbNthOk;
                current.index = 0;
                selectors.state = stateFind;
                return true;
            }
            const backwards = pseudo.type == lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NTH_CHILD;
            var index: usize = 0;
            var node: ?*const Node = node_in;
            while (node) |n| : (node = if (backwards) prevOf(n) else nextOf(n)) {
                if (isElement(n)) index += 1;
            }
            return anbCalc(anb, index);
        },
        lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NTH_OF_TYPE, lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NTH_LAST_OF_TYPE => {
            const backwards = pseudo.type == lx.LXB_CSS_SELECTOR_PSEUDO_CLASS_FUNCTION_NTH_OF_TYPE;
            var index: usize = 0;
            var node: ?*const Node = node_in;
            while (node) |n| : (node = if (backwards) prevOf(n) else nextOf(n)) {
                if (sameType(n, node_in)) index += 1;
            }
            return anbCalc(anbOf(pseudo), index);
        },
        else => return false,
    }
}

fn sameType(n: *const Node, base: *const Node) bool {
    return isElement(n) and c.xmlStrEqual(n.name, base.name) != 0 and adaptedCmpNs(n, base);
}

// https://html.spec.whatwg.org/multipage/semantics-other.html#concept-element-disabled
fn pseudoClassDisabled(node: *const Node) bool {
    if (!isHtml(node)) return false;
    if (adaptedHasAttr(node, "disabled") and nameIn(node, &.{ "button", "input", "select", "textarea", "optgroup", "fieldset" })) return true;
    if (cmpHtmlNameLit(node, "fieldset")) {
        const fieldset = node;
        var cur = parentOf(node);
        while (cur) |anc| : (cur = parentOf(anc)) {
            if (!isElement(anc)) break;
            // a disabled fieldset ancestor disables it unless it sits inside
            // that fieldset's first legend
            if (isHtml(anc) and cmpHtmlNameLit(anc, "fieldset") and adaptedHasAttr(anc, "disabled")) {
                var search = childrenOf(anc);
                while (search) |s| : (search = nextOf(s)) {
                    if (s.type == c.XML_ELEMENT_NODE and isHtml(s) and cmpHtmlNameLit(s, "legend")) {
                        var inner: ?*const Node = fieldset;
                        while (inner) |in| : (inner = parentOf(in)) {
                            if (in == s) return false;
                        }
                        return true;
                    }
                }
            }
        }
    }
    return false;
}

fn firstChild(node: *const Node) bool {
    var cur = prevOf(node);
    while (cur) |n| : (cur = prevOf(n)) {
        if (isElement(n)) return false;
    }
    return true;
}

fn firstOfType(node: *const Node) bool {
    var cur = prevOf(node);
    while (cur) |n| : (cur = prevOf(n)) {
        if (sameType(n, node)) return false;
    }
    return true;
}

fn lastChild(node: *const Node) bool {
    var cur = nextOf(node);
    while (cur) |n| : (cur = nextOf(n)) {
        if (isElement(n)) return false;
    }
    return true;
}

fn lastOfType(node: *const Node) bool {
    var cur = nextOf(node);
    while (cur) |n| : (cur = nextOf(n)) {
        if (sameType(n, node)) return false;
    }
    return true;
}

// https://drafts.csswg.org/selectors/#rw-pseudos
fn readWrite(node: *const Node) bool {
    if (!isHtml(node)) return false;
    if (nameIn(node, &.{ "input", "textarea" })) {
        return !adaptedHasAttr(node, "readonly") and !adaptedHasAttr(node, "disabled");
    }
    const attr = adaptedAttr(node, "contenteditable") orelse return false;
    return !dom.compareValue(attr, "false");
}

// lxb_selectors_anb_calc
fn anbCalc(anb: *const lx.lxb_css_selector_anb_of_t, index: usize) bool {
    if (anb.anb.a == 0) {
        return anb.anb.b >= 0 and @as(usize, @intCast(anb.anb.b)) == index;
    }
    const num = (@as(f64, @floatFromInt(index)) - @as(f64, @floatFromInt(anb.anb.b))) / @as(f64, @floatFromInt(anb.anb.a));
    return num >= 0.0 and num - @trunc(num) == 0.0;
}

fn selectorsOf(ctx: ?*anyopaque) *Selectors {
    return @ptrCast(@alignCast(ctx.?));
}

fn cbOk(_: *const Node, _: lx.lxb_css_selector_specificity_t, ctx: ?*anyopaque) Status {
    const selectors = selectorsOf(ctx);
    switchToFoundCheck(selectors, selectors.current.parent.?);
    return status_ok;
}

fn cbNot(_: *const Node, _: lx.lxb_css_selector_specificity_t, ctx: ?*anyopaque) Status {
    const selectors = selectorsOf(ctx);
    switchToNotFound(selectors, selectors.current.parent.?);
    return status_ok;
}

fn cbNthOk(_: *const Node, _: lx.lxb_css_selector_specificity_t, ctx: ?*anyopaque) Status {
    const selectors = selectorsOf(ctx);
    selectors.current.index += 1;
    selectors.state = stateNthChildFound;
    return status_ok;
}
