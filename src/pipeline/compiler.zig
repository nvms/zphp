const std = @import("std");
const Ast = @import("ast.zig").Ast;
const Token = @import("token.zig").Token;
const bytecode = @import("bytecode.zig");
const Chunk = bytecode.Chunk;
const OpCode = bytecode.OpCode;
const ObjFunction = bytecode.ObjFunction;
const Value = @import("../runtime/value.zig").Value;
const PhpArray = @import("../runtime/value.zig").PhpArray;
const vm_mod = @import("../runtime/vm.zig");
const stack_grow = @import("../runtime/stack_grow.zig");
const stack_limit = @import("../runtime/stack_limit.zig");
const class_names = @import("../runtime/class_names.zig");
const memory = @import("../runtime/memory.zig");

const compiler_strings = @import("compiler_strings.zig");
const multibyte = @import("multibyte.zig");
const compiler_expr = @import("compiler_expr.zig");
const compiler_stmt = @import("compiler_stmt.zig");
const compiler_class = @import("compiler_class.zig");

const Allocator = std.mem.Allocator;
const Error = Allocator.Error || error{CompileError};

// closure and anonymous class names carry a process-wide id: worker threads
// compile their own scripts and receive closures compiled on other threads,
// so two compile units must never mint the same name
var next_closure_id = std.atomic.Value(u32).init(0);

// php's zend.multibyte (CG(multibyte)), set once at startup from the ini:
// declare(encoding=...) is read only when it is on
pub var zend_multibyte: bool = false;

pub fn closureCounter() u32 {
    return next_closure_id.load(.monotonic);
}

// raises the counter past ids baked into loaded bytecode; never lowers it
pub fn setClosureCounter(value: u32) void {
    var current = next_closure_id.load(.monotonic);
    while (value > current) {
        current = next_closure_id.cmpxchgWeak(current, value, .monotonic, .monotonic) orelse return;
    }
}

pub fn allocClosureId() u32 {
    return next_closure_id.fetchAdd(1, .monotonic);
}

// CG(rtd_key_counter): the numbers php gives runtime-declared classes, which
// end an anonymous class's name. process-wide like the closure ids, so two
// threads never mint one name
var next_rtd_key = std.atomic.Value(u32).init(0);

pub fn reserveRtdKeys(count: u32) u32 {
    return next_rtd_key.fetchAdd(count, .monotonic);
}

// numbers from 0 again, for a build that compiles every file of a project
// up front: each file then names its classes as it would compiled first
pub fn resetRtdKeys() void {
    next_rtd_key.store(0, .monotonic);
}

// the number of each anonymous class in the file being compiled, by its
// `new` token; sub-compilers for function bodies read it too
pub threadlocal var anon_class_keys: std.AutoHashMapUnmanaged(u32, u32) = .{};

pub const TypeHint = struct {
    name: []const u8,
    param_types: []const []const u8 = &.{},
    return_type: []const u8 = "",
    // the function's ObjFunction.cond_id: a conditional declaration's types
    // are installed when it runs
    cond_id: u16 = 0,
};

// a warning or deprecation php raises while compiling; the runtime raises it
// each time the compiled file is about to run, at the declaration's line
pub const EarlyBindSite = struct { slot: u8, start: u32 };

pub const CompileWarning = struct {
    level: u16,
    message: []const u8,
    line: u32,
    // raised by php's scanner, which reads the whole file before anything
    // compiles: these come first
    scanner: bool = false,

    pub fn before(_: void, a: CompileWarning, b: CompileWarning) bool {
        if (a.scanner != b.scanner) return a.scanner;
        return a.line < b.line;
    }
};

pub const FunctionAttrEntry = struct {
    name: []const u8,
    attrs: []const vm_mod.AttributeDef,
};

pub const CompileResult = struct {
    chunk: Chunk,
    functions: std.ArrayListUnmanaged(ObjFunction),
    string_allocs: std.ArrayListUnmanaged([]const u8),
    allocator: Allocator,
    local_count: u16 = 0,
    slot_names: []const []const u8 = &.{},
    type_hints: std.ArrayListUnmanaged(TypeHint) = .empty,
    function_attrs: std.ArrayListUnmanaged(FunctionAttrEntry) = .empty,
    new_defaults: std.ArrayListUnmanaged(*bytecode.NewDefault) = .empty,
    deferred_exprs: std.ArrayListUnmanaged(*bytecode.DeferredExpr) = .empty,
    warnings: std.ArrayListUnmanaged(CompileWarning) = .empty,
    source: []const u8 = "",
    // where source's lines start (line_index.build), outside
    // memory_get_usage; empty when there is no source or none was built
    line_starts: []const u32 = &.{},
    file_path: []const u8 = "",
    strict_types: bool = false,

    pub fn deinit(self: *CompileResult) void {
        if (self.line_starts.len > 0) memory.root(self.allocator).free(self.line_starts);
        self.chunk.deinit(self.allocator);
        for (self.functions.items) |*f| freeFunction(self.allocator, f);
        self.functions.deinit(self.allocator);
        for (self.string_allocs.items) |s| self.allocator.free(s);
        self.string_allocs.deinit(self.allocator);
        for (self.type_hints.items) |th| {
            if (th.param_types.len > 0) self.allocator.free(th.param_types);
        }
        self.type_hints.deinit(self.allocator);
        for (self.function_attrs.items) |fa| @import("../runtime/vm.zig").ClassDef.freeFunctionAttributeDefs(self.allocator, fa.attrs);
        self.function_attrs.deinit(self.allocator);
        for (self.new_defaults.items) |nd| {
            for (nd.args) |a| freeDefaultValue(self.allocator, a);
            self.allocator.free(nd.args);
            self.allocator.destroy(nd);
        }
        self.new_defaults.deinit(self.allocator);
        // string operands are tracked elsewhere (string_allocs / nested in
        // this same list); array operands are each expression's own
        for (self.deferred_exprs.items) |de| {
            freeDefaultValue(self.allocator, de.lhs);
            freeDefaultValue(self.allocator, de.rhs);
            self.allocator.destroy(de);
        }
        self.deferred_exprs.deinit(self.allocator);
        self.warnings.deinit(self.allocator);
        if (self.slot_names.len > 0) self.allocator.free(self.slot_names);
    }
};

pub fn freeFunction(allocator: Allocator, f: *ObjFunction) void {
    f.chunk.deinit(allocator);
    allocator.free(f.params);
    freeDefaults(allocator, f.defaults);
    if (f.ref_params.len > 0) allocator.free(f.ref_params);
    if (f.param_docs.len > 0) allocator.free(f.param_docs);
    if (f.slot_names.len > 0) allocator.free(f.slot_names);
    if (f.static_vars.len > 0) {
        for (f.static_vars) |sv| freeDefaultValue(allocator, sv.initial);
        allocator.free(f.static_vars);
    }
}

pub fn freeDefaults(allocator: Allocator, defaults: []const Value) void {
    if (defaults.len == 0) return;
    for (defaults) |d| freeDefaultValue(allocator, d);
    allocator.free(defaults);
}

pub fn freeDefaultValue(allocator: Allocator, v: Value) void {
    if (stack_grow.needed()) return stack_grow.call(freeDefaultValue, .{ allocator, v }) orelse {};
    if (v == .array and !Value.isEmptyArrayDefault(v)) {
        const arr = v.array;
        for (arr.entries.items) |entry| freeDefaultValue(allocator, entry.value);
        arr.deinit(allocator);
        allocator.destroy(arr);
    }
}

pub fn compile(ast: *const Ast, allocator: Allocator) Error!CompileResult {
    return compileWithPath(ast, allocator, "");
}

pub fn compileWithPath(ast: *const Ast, allocator: Allocator, file_path: []const u8) Error!CompileResult {
    return compileWithOrigin(ast, allocator, .{ .file_path = file_path });
}

// where compiled code says it came from. dir overrides the __DIR__ derived
// from file_path, for code with no file of its own like `-r`
pub const Origin = struct {
    file_path: []const u8,
    dir: ?[]const u8 = null,
    // receives the reason when compilation stops at a php compile-time error
    diagnostic: ?*?Diagnostic = null,
    // auto_prepend_file and auto_append_file, required around the main
    // script's own code (php_execute_script)
    auto_prepend: []const u8 = "",
    auto_append: []const u8 = "",
};

// a php compile-time fatal: the message and the token it is reported at
pub const Diagnostic = struct {
    text: [256]u8 = undefined,
    len: usize = 0,
    token: u32,
    // php raises some compile errors while it parses (a modifier where none
    // is allowed); those print no stack trace
    trace: bool = true,
    // the warnings and deprecations compiled before the fatal, which php
    // has already raised by the time it stops (the first few)
    notes: [8]Note = undefined,
    note_count: u8 = 0,

    pub const Note = struct { level: u16, line: u32, text: [256]u8 = undefined, len: u16 = 0 };

    pub fn noteSlice(d: *const Diagnostic) []const Note {
        return d.notes[0..d.note_count];
    }

    pub fn message(d: *const Diagnostic) []const u8 {
        return d.text[0..d.len];
    }
};

// `require 'path';` for auto_prepend_file and auto_append_file
fn emitAutoRequire(self: *Compiler, path: []const u8) Error!void {
    try self.emitLiteral(.{ .string = Value.String.borrowed(path) });
    try self.emitOp(.require);
    try self.emitByte(0);
    try self.emitOp(.pop);
}

pub fn compileWithOrigin(ast: *const Ast, allocator: Allocator, origin: Origin) Error!CompileResult {
    const file_path = origin.file_path;
    // the multibyte filter that read this script says how its literals end
    const outer_literal_encoding = multibyte.active_literal_encoding;
    multibyte.active_literal_encoding = multibyte.takeLiteralEncoding();
    defer multibyte.active_literal_encoding = outer_literal_encoding;
    const outer_original = multibyte.active_original;
    multibyte.active_original = multibyte.takeOriginal();
    defer {
        multibyte.freeOriginal(multibyte.active_original);
        multibyte.active_original = outer_original;
    }
    var c = Compiler{
        .ast = ast,
        .chunk = .{},
        .functions = .empty,
        .string_allocs = .empty,
        .allocator = allocator,
        .scope_depth = 0,
        .loop_start = null,
        .break_jumps = .empty,
        .continue_jumps = .empty,
        .file_path = file_path,
        .file_dir = origin.dir,
        .diagnostic = origin.diagnostic,
        // seeds the closures-so-far heuristic behind the locals-only frame
        // fast path exactly as the old process counter did; names come from
        // allocClosureId
        .closure_count = closureCounter(),
    };
    defer c.deinitScratch();
    defer {
        c.use_aliases.deinit(allocator);
        c.use_fn_aliases.deinit(allocator);
        c.use_const_aliases.deinit(allocator);
    }
    errdefer c.discardOutput();
    // runs before discardOutput frees the messages
    errdefer if (origin.diagnostic) |slot| if (slot.*) |*d| {
        std.sort.block(CompileWarning, c.warnings.items, {}, CompileWarning.before);
        for (c.warnings.items) |w| {
            if (d.note_count == d.notes.len) break;
            var note: Diagnostic.Note = .{ .level = w.level, .line = w.line };
            const n = @min(w.message.len, note.text.len);
            @memcpy(note.text[0..n], w.message[0..n]);
            note.len = @intCast(n);
            d.notes[d.note_count] = note;
            d.note_count += 1;
        }
    };

    // a refusal left by some earlier walk isn't this compilation's
    _ = stack_grow.takeRefused();
    try c.checkEncodingDeclares();

    const root = ast.nodes[0];
    // PHP early-binds (relocates to before main execution) top-level class and
    // interface declarations that are self-sufficient at their declaration
    // point. emit those into a prelude first, then compile everything else with
    // the relocated declarations skipped at their original site
    c.root_stmts = ast.extraSlice(root.data.lhs);
    try c.checkNamespaceDecls(c.root_stmts);
    {
        var imports: Compiler.ImportCheck = .{ .compiler = &c };
        defer imports.deinit();
        try imports.walk(c.root_stmts, 0);
    }
    const outer_keys = anon_class_keys;
    anon_class_keys = .{};
    defer {
        anon_class_keys.deinit(allocator);
        anon_class_keys = outer_keys;
    }
    try compiler_class.assignRtdKeys(&c, ast.extraSlice(root.data.lhs), &anon_class_keys);

    // an error php's compiler raises that the parser already found
    if (ast.compile_error) |note| {
        var msg = note.message();
        var buf: [512]u8 = undefined;
        if (note.anon_tok != 0) if (compiler_class.anonymousClassNode(&c, note.anon_tok)) |anon| {
            // the anonymous class the parser could only call class@anonymous
            if (std.mem.indexOf(u8, msg, "class@anonymous")) |at| {
                const name = try compiler_class.anonymousClassName(&c, anon);
                msg = std.fmt.bufPrint(&buf, "{s}{s}{s}", .{ msg[0..at], name, msg[at + "class@anonymous".len ..] }) catch msg;
            }
        };
        if (!note.trace) return c.failParse(note.token, "{s}", .{msg});
        return c.fail(note.token, msg);
    }
    // php runs the prepended file before it compiles the script, so before
    // anything of the script is declared
    if (origin.auto_prepend.len > 0) try emitAutoRequire(&c, origin.auto_prepend);
    c.namespace = "";
    c.use_aliases.clearRetainingCapacity();
    // a hoisted class compiles under the ticks declared before it, and the
    // file then compiles from the top again
    try compiler_class.hoistEarlyClasses(&c, ast.extraSlice(root.data.lhs));
    c.ticks = 0;
    c.namespace = "";
    c.use_aliases.clearRetainingCapacity();
    c.use_fn_aliases.clearRetainingCapacity();
    c.use_const_aliases.clearRetainingCapacity();
    for (ast.extraSlice(root.data.lhs)) |stmt| {
        try c.compileNode(stmt);
    }
    try c.patchGotos();
    if (origin.auto_append.len > 0) try emitAutoRequire(&c, origin.auto_append);
    try c.emitOp(.halt);
    // a walk outside any node (the import and hoisting passes) that ran out
    if (stack_grow.takeRefused()) return c.stackExhausted();

    const slot_names = try c.buildSlotNames();
    const strict = strictTypesDeclared(ast, c.root_stmts);
    for (c.functions.items) |*f| f.strict_types = strict;
    // php's scanner deprecates the long cast spellings wherever they are
    // (a cast the parser read twice has two nodes)
    var cast_tokens: std.AutoHashMapUnmanaged(u32, void) = .{};
    defer cast_tokens.deinit(allocator);
    for (ast.nodes) |n| {
        if (n.tag != .cast_expr) continue;
        if ((try cast_tokens.getOrPut(allocator, n.main_token)).found_existing) continue;
        const name = ast.tokenSlice(n.main_token);
        const canonical: ?[]const u8 = if (std.ascii.eqlIgnoreCase(name, "integer")) "int" else if (std.ascii.eqlIgnoreCase(name, "double")) "float" else if (std.ascii.eqlIgnoreCase(name, "binary")) "string" else if (std.ascii.eqlIgnoreCase(name, "boolean")) "bool" else null;
        if (canonical) |c_name| {
            var lower: [8]u8 = undefined;
            try c.warn(n.main_token, 8192, "Non-canonical cast ({s}) is deprecated, use the ({s}) cast instead", .{ std.ascii.lowerString(&lower, name), c_name });
        }
    }

    // php's grammar deprecates `case x;` and `default;` as it reads them (a
    // label the parser read twice has its token twice)
    var case_tokens: std.AutoHashMapUnmanaged(u32, void) = .{};
    defer case_tokens.deinit(allocator);
    for (ast.case_semicolons) |tok| {
        if ((try case_tokens.getOrPut(allocator, tok)).found_existing) continue;
        try c.warn(tok, 8192, "Case statements followed by a semicolon (;) are deprecated, use a colon (:) instead", .{});
    }

    // php compiles a file top to bottom; zphp compiles early-bound classes
    // first, so its warnings are put back in source order
    std.sort.block(CompileWarning, c.warnings.items, {}, CompileWarning.before);
    var result = c.takeOutput();
    result.local_count = c.next_slot;
    result.slot_names = slot_names;
    result.source = ast.source;
    if (ast.line_starts.len > 0) result.line_starts = try memory.root(result.allocator).dupe(u32, ast.line_starts);
    result.file_path = file_path;
    result.strict_types = strict;
    // attributes a constructor call would come from
    for (result.function_attrs.items) |fa| for (fa.attrs) |*attr| {
        @constCast(attr).file = file_path;
        @constCast(attr).strict = strict;
    };
    return result;
}

// declare(strict_types=1) among the declares that open the file
pub fn strictTypesDeclared(ast: *const Ast, root_stmts: []const u32) bool {
    for (root_stmts) |idx| {
        const node = ast.nodes[idx];
        if (node.tag == .inline_html) continue;
        if (node.tag != .declare_stmt) return false;
        var t = node.main_token + 1;
        while (t + 2 < node.data.lhs) : (t += 1) {
            if (ast.tokens[t].tag != .identifier or !std.ascii.eqlIgnoreCase(ast.tokenSlice(t), "strict_types")) continue;
            if (ast.tokens[t + 1].tag != .equal or ast.tokens[t + 2].tag != .integer) continue;
            const value = std.fmt.parseInt(i64, ast.tokenSlice(t + 2), 0) catch 1;
            return value != 0;
        }
    }
    return false;
}

pub const Compiler = struct {
    ast: *const Ast,
    diagnostic: ?*?Diagnostic = null,
    chunk: Chunk,
    functions: std.ArrayListUnmanaged(ObjFunction),
    string_allocs: std.ArrayListUnmanaged([]const u8),
    allocator: Allocator,
    scope_depth: u32,
    loop_start: ?usize,
    break_jumps: std.ArrayListUnmanaged(LoopJump),
    continue_jumps: std.ArrayListUnmanaged(LoopJump),
    use_continue_jumps: bool = false,
    // when set, nullsafe operators inside the current chain forward their
    // short-circuit jumps here instead of patching them locally. lets a
    // `$x?->y()->z()` chain short-circuit ALL of `z()` (and further links)
    // when $x is null, matching PHP's nullsafe semantics
    nullsafe_chain_jumps: ?*std.ArrayListUnmanaged(usize) = null,
    // a patch made in a defer that failed, reported when the function's
    // compile finishes (buildSlotNames)
    late_error: ?Error = null,
    // set while compiling the variable of an isset, ??, or empty(): its read
    // doesn't warn when the variable holds nothing
    quiet_reads: bool = false,
    // the tokens of the `$GLOBALS` that are the container of an element
    // (`$GLOBALS[k]`, which is the global $k); any other read of $GLOBALS
    // is php's copy of the symbol table. built when first needed
    globals_dim_tokens: ?std.AutoHashMapUnmanaged(u32, void) = null,
    // php deprecates reading $http_response_header in a function (or file)
    // until something assigns it there; a parameter of that name counts
    http_response_header_assigned: bool = false,
    http_response_header_read: bool = false,
    loop_depth: u32 = 0,
    foreach_depth: u32 = 0,
    loop_is_foreach: [32]bool = @as([32]bool, @splat(false)),
    // the loop levels that are switch statements
    loop_is_switch: [32]bool = @as([32]bool, @splat(false)),
    // declare(ticks=N) in effect: a tick follows each statement
    ticks: i64 = 0,
    // where the last tick emitted ends
    tick_end: usize = std.math.maxInt(usize),
    // per-foreach: true when the iterable is anonymous (e.g. `gen()`) and
    // therefore should be closed when the loop exits. `break` uses this to
    // pick iter_end_close vs iter_end
    loop_foreach_close: [32]bool = @as([32]bool, @splat(false)),
    // per-foreach: the variable a by-reference loop iterates live, read again
    // where the loop ends so it stops counting as the array's iterator
    loop_foreach_live: [32]?LiveIterable = @as([32]?LiveIterable, @splat(null)),
    // the hidden variables by-reference loops hold their iterables in, which
    // a catch or finally the loop is unwound into drops
    foreach_holders: std.ArrayListUnmanaged(Holder) = .empty,
    closure_count: u32 = 0,
    // the static variables the function being compiled declares
    static_vars: std.ArrayListUnmanaged(bytecode.StaticVar) = .empty,
    // a closure's use list, whose names php keeps among its static variables
    lexical_uses: []const u32 = &.{},
    // the statement token of each of the first static_vars, to tell a second
    // declaration from the same one compiled again (a finally block's copies)
    static_var_tokens: [64]u32 = undefined,
    // PHP hoists (early-binds) only function declarations that are direct
    // top-level statements of a file - reachable through bare blocks and
    // namespace declarations but not through if/loops/try or another function
    // body. those compile to a declare_fn opcode and bind at runtime
    hoistable: bool = true,
    // whether the class-like declaration being entered stands where php
    // binds it at compile time (read by the declaration, set just before)
    class_decl_hoistable: bool = true,
    // the cond id the functions of a conditional class-like declaration
    // take, 0 outside one (see declare_methods)
    class_cond_id: u16 = 0,
    cond_fn_count: u16 = 0,
    // top-level class/interface declaration node indices that were emitted into
    // the early-binding prelude. compileNode skips them at their original site
    hoisted_nodes: std.AutoHashMapUnmanaged(u32, void) = .{},
    // top-level classes the prelude declares when their parent exists as
    // the file starts (php binds them while compiling it): the node's
    // early_bind slot and the prelude offset its original site runs from
    early_bind_nodes: std.AutoHashMapUnmanaged(u32, EarlyBindSite) = .{},
    early_bind_slots: u8 = 0,
    // names of classes/interfaces already hoisted, so a later declaration whose
    // parent is one of them is recognized as early-bindable too (PHP only
    // early-binds a class whose parent is already bound at its declaration point)
    hoisted_names: std.StringHashMapUnmanaged(void) = .{},
    // top-level classes with no parent, interface or trait: php binds them
    // while compiling the file, so a subclass declared before one finds it
    php_bound_names: std.StringHashMapUnmanaged(void) = .{},
    is_generator: bool = false,
    returns_ref: bool = false,
    // the declaration of the function being compiled, where php reports
    // what it checks of the function as a whole
    function_token: u32 = 0,
    namespace: []const u8 = "",
    use_aliases: std.StringHashMapUnmanaged([]const u8) = .{},
    use_fn_aliases: std.StringHashMapUnmanaged([]const u8) = .{},
    use_const_aliases: std.StringHashMapUnmanaged([]const u8) = .{},
    // set while emitGetVar emits a constant name already resolved
    const_name_resolved: bool = false,
    labels: std.StringHashMapUnmanaged(usize) = .{},
    // the token of each label's statement, telling a repeat compile of the
    // same statement from a second definition
    label_sites: std.StringHashMapUnmanaged(u32) = .{},
    // the loops, switches, and finally bodies being compiled, innermost
    // last. a goto may not jump into one it isn't in, nor out of a finally
    jump_scopes: std.ArrayListUnmanaged(JumpScope) = .empty,
    next_jump_scope: u32 = 0,
    // the scopes each label was compiled in
    label_scopes: std.StringHashMapUnmanaged([]const JumpScope) = .{},
    // where a goto enters each label: entry k pushes the handlers of the
    // label's try and catch scopes from k on, so a goto sharing the first k
    // scopes jumps there; the last entry is the label itself
    label_entries: std.StringHashMapUnmanaged([]const usize) = .{},
    // push_handler operands to point at a try's (or catch body's) handler
    // once it is compiled, by scope id
    handler_patches: std.AutoHashMapUnmanaged(u32, std.ArrayListUnmanaged(usize)) = .{},
    pending_gotos: std.ArrayListUnmanaged(PendingGoto) = .empty,
    file_path: []const u8 = "",
    file_dir: ?[]const u8 = null,
    trait_properties: std.StringHashMapUnmanaged([]const u32) = .{},
    // the trait that declares each property node in trait_properties
    trait_property_owner: std.AutoHashMapUnmanaged(u32, []const u8) = .{},
    local_slots: std.StringHashMapUnmanaged(u16) = .{},
    next_slot: u16 = 0,
    // set on an arrow-function sub-compiler: points at the enclosing
    // compiler. an arrow captures a parent variable lazily - the first time
    // its body references one - so only the variables the body actually uses
    // are captured (PHP semantics), not the whole enclosing scope
    arrow_parent: ?*Compiler = null,
    type_hints: std.ArrayListUnmanaged(TypeHint) = .empty,
    function_attrs: std.ArrayListUnmanaged(FunctionAttrEntry) = .empty,
    new_defaults: std.ArrayListUnmanaged(*bytecode.NewDefault) = .empty,
    deferred_exprs: std.ArrayListUnmanaged(*bytecode.DeferredExpr) = .empty,
    warnings: std.ArrayListUnmanaged(CompileWarning) = .empty,
    // the tokens warnOnce already warned for
    warned_once: std.AutoHashMapUnmanaged(u64, void) = .empty,
    // php compiles a finally block once; zphp compiles it once per way out
    // of the try, so only the first copy (and the closures in it) warns
    finally_compiled: std.AutoHashMapUnmanaged(u32, void) = .empty,
    mute_warnings: u32 = 0,
    current_source_offset: u32 = 0,
    current_class: []const u8 = "",
    current_parent: []const u8 = "",
    current_function: []const u8 = "",
    // compiling a class's constants or property defaults: the function the
    // class is declared in ("" at the top level), which __FUNCTION__ names
    // there while __METHOD__ is empty (zend_try_ct_eval_magic_const)
    class_body_function: ?[]const u8 = null,
    in_trait: bool = false,
    // set while the parameters and return type of a closure compile
    closure_signature: bool = false,
    // a closure's parameter defaults are being compiled
    closure_param_defaults: bool = false,
    // compiling a named function's signature: self and parent need a class
    named_signature: bool = false,
    // the type names already warned about as confusable, by token
    type_warned: std.AutoHashMapUnmanaged(u32, void) = .{},
    // a class constant's initializer: self and parent stay as written in
    // class constant fetches, resolved as it runs (its errors name them so)
    relative_const_classes: bool = false,
    // compiling a constant expression (an initializer or a global constant's
    // value): property reads follow zend_ast_evaluate's rules
    const_expr: bool = false,
    // links of long read chains that keep the plain order (by the node their
    // lhs names), so compileDelayedReadChain scans each chain once
    plain_read_links: std.AutoHashMapUnmanaged(u32, void) = .empty,
    // the token constant expression errors are reported at (the declaration)
    const_expr_at: u32 = 0,
    // compiling a trait's constant and property defaults, which php leaves
    // unevaluated until a class uses the trait: a relative ::class there
    // names itself
    trait_const_values: bool = false,
    // inside a property hook: the property and whether it is the set hook,
    // for parent::$prop::get()/set()
    hook_property: []const u8 = "",
    // the property whose default, attributes or hooks' attributes are being
    // compiled, which __PROPERTY__ names there
    current_property: []const u8 = "",
    // the declared return type of the function being compiled, for
    // zend_compile_return's checks
    declared_return: []const u8 = "",
    // the file's top-level statements, for declare(strict_types)'s placement
    root_stmts: []const u32 = &.{},
    hook_is_set: bool = false,

    pub const LoopJump = struct {
        offset: usize,
        depth: u32,
    };

    pub const PendingGoto = struct {
        // the jumps between the goto's unwinding regions, innermost scope
        // first, then the last one; owned
        jumps: []const usize,
        label: []const u8,
        source_offset: usize,
        token: u32,
        // the scopes the goto was compiled in, owned
        scopes: []const JumpScope,
    };

    pub const JumpScope = struct {
        id: u32,
        kind: Kind,
        // a loop's level (loop_depth inside it, less one)
        loop: u32 = 0,
        // a try or catch body's finally
        finally_node: u32 = 0,
        // a finally body inlined by a way out of the scope owner: the scopes
        // from the owner in were unwound before it, and pending_value says
        // a returned value waits under the finally's own operands
        owner: ?u32 = null,
        pending_value: bool = false,

        pub const Kind = enum { loop, finally_body, try_body, catch_body };

        // a try body, or a catch body with a finally, runs under a handler
        fn hasHandler(scope: JumpScope) bool {
            return scope.kind == .try_body or (scope.kind == .catch_body and scope.finally_node != 0);
        }
    };

    pub fn pushJumpScope(self: *Compiler, finally: bool) !void {
        _ = try self.pushScope(.{ .id = 0, .kind = if (finally) .finally_body else .loop, .loop = self.loop_depth -| 1 });
    }

    // a try or catch body; the result names it for handlerPatched
    pub fn pushScope(self: *Compiler, scope: JumpScope) !u32 {
        var s = scope;
        s.id = self.next_jump_scope;
        try self.jump_scopes.append(self.allocator, s);
        self.next_jump_scope += 1;
        return s.id;
    }

    // the handler of scope id starts here: point the gotos' push_handlers at it
    pub fn handlerPatched(self: *Compiler, id: u32) Error!void {
        if (self.handler_patches.fetchRemove(id)) |entry| {
            var list = entry.value;
            for (list.items) |pos| try self.patchJump(pos);
            list.deinit(self.allocator);
        }
    }

    fn sharedScopes(a: []const JumpScope, b: []const JumpScope) usize {
        var k: usize = 0;
        while (k < a.len and k < b.len and a[k].id == b[k].id) k += 1;
        return k;
    }

    // what leaving one scope takes, as zend_handle_loops_and_finally emits
    // it: a foreach frees its iterable (from under a returned value), a try
    // or catch body drops its handler and runs its finally
    fn emitScopeExit(self: *Compiler, scope: JumpScope, under_value: bool) Error!void {
        switch (scope.kind) {
            .loop => if (scope.loop < 32 and self.loop_is_foreach[scope.loop]) {
                if (under_value) {
                    try self.emitOp(.bury);
                    try self.emitByte(2);
                }
                try self.emitForeachEnd(scope.loop);
            },
            .finally_body => {},
            .try_body, .catch_body => {
                if (!scope.hasHandler()) return;
                try self.emitOp(.pop_handler);
                if (scope.finally_node != 0) try compiler_stmt.compileFinallyCopyFor(self, scope.finally_node, scope.id, under_value);
            },
        }
    }

    pub const Unwind = enum { return_, generator_return, break_, continue_ };

    // a return here leaves a foreach or a try block
    fn hasUnwindWork(self: *Compiler) bool {
        for (self.jump_scopes.items) |scope| switch (scope.kind) {
            .loop => if (scope.loop < 32 and self.loop_is_foreach[scope.loop]) return true,
            .try_body, .catch_body => if (scope.hasHandler()) return true,
            .finally_body => {},
        };
        return false;
    }

    // zend_handle_loops_and_finally: leave the scopes a return (all of
    // them), a break (the loops from target_depth in) or a continue (the
    // ones inside loop target_depth) leaves, innermost first. a finally
    // inlined for another way out has had the scopes from its owner in
    // unwound already, and a value that way out returns is discarded
    fn unwindScopes(self: *Compiler, how: Unwind, target_depth: u32, value_pushed: bool) Error!void {
        var i = self.jump_scopes.items.len;
        while (i > 0) {
            i -= 1;
            const scope = self.jump_scopes.items[i];
            switch (scope.kind) {
                .loop => {
                    switch (how) {
                        .break_ => if (scope.loop < target_depth) return,
                        .continue_ => if (scope.loop <= target_depth) return,
                        .return_ => {},
                        .generator_return => continue,
                    }
                    try self.emitScopeExit(scope, value_pushed);
                },
                .finally_body => if (scope.owner) |owner| {
                    if (scope.pending_value) {
                        if (value_pushed) try self.emitOp(.swap);
                        try self.emitOp(.pop);
                    }
                    while (i > 0 and self.jump_scopes.items[i - 1].id != owner) i -= 1;
                    // the owner's handler is gone and its finally running
                    if (i > 0) i -= 1;
                },
                .try_body, .catch_body => try self.emitScopeExit(scope, value_pushed),
            }
        }
    }

    pub fn popJumpScope(self: *Compiler) void {
        _ = self.jump_scopes.pop();
    }

    fn jumpScopesNow(self: *Compiler) ![]const JumpScope {
        return self.allocator.dupe(JumpScope, self.jump_scopes.items);
    }

    // zend_resolve_goto_label's checks: the label's scopes must all enclose
    // the goto too, and a goto in a finally body stays in it
    fn checkGoto(self: *Compiler, token: u32, from: []const JumpScope, to: []const JumpScope) error{CompileError}!void {
        for (to) |scope| {
            if (!hasJumpScope(from, scope.id)) switch (scope.kind) {
                .finally_body => return self.fail(token, "jump into a finally block is disallowed"),
                .loop => return self.fail(token, "'goto' into loop or switch statement is disallowed"),
                // a goto may enter a try or catch body
                .try_body, .catch_body => {},
            };
        }
        for (from) |scope| {
            if (scope.kind == .finally_body and !hasJumpScope(to, scope.id)) return self.fail(token, "jump out of a finally block is disallowed");
        }
    }

    fn hasJumpScope(scopes: []const JumpScope, id: u32) bool {
        for (scopes) |scope| if (scope.id == id) return true;
        return false;
    }

    // ==================================================================
    // node dispatch
    // ==================================================================

    // stop compiling at a php compile-time fatal, recording the first one
    pub fn fail(self: *Compiler, token: u32, message: []const u8) error{CompileError} {
        return self.failFmt(token, "{s}", .{message});
    }

    // declare(strict_types=...) comes before anything but other declares,
    // in the file itself, and has no body; so does declare(encoding=...)
    fn checkStrictTypesDeclare(self: *Compiler, node: Ast.Node) Error!void {
        var strict = false;
        var encoding = false;
        var t = node.main_token + 1;
        while (t < node.data.lhs) : (t += 1) {
            if (self.ast.tokens[t].tag != .identifier) continue;
            if (std.ascii.eqlIgnoreCase(self.ast.tokenSlice(t), "strict_types")) strict = true;
            if (std.ascii.eqlIgnoreCase(self.ast.tokenSlice(t), "encoding")) encoding = true;
        }
        if (!strict and !encoding) return;
        const first = for (self.root_stmts) |idx| {
            const stmt = self.ast.nodes[idx];
            if (stmt.tag == .declare_stmt and stmt.main_token == node.main_token) break true;
            if (stmt.tag != .declare_stmt) break false;
        } else false;
        if (encoding and !first) return self.fail(node.main_token, "Encoding declaration pragma must be the very first statement in the script");
        if (!strict) return;
        if (!first) return self.fail(node.main_token, "strict_types declaration must be the very first statement in the script");
        if (node.data.rhs != 0) return self.fail(node.main_token, "strict_types declaration must not use block mode");
    }

    // zend_handle_encoding_declaration, which php's parser runs on every
    // declare as it reads it: the encoding must be a literal, and with
    // zend.multibyte on one mbstring doesn't know is warned about
    fn checkEncodingDeclares(self: *Compiler) Error!void {
        const tokens = self.ast.tokens;
        var i: u32 = 0;
        while (i < tokens.len) : (i += 1) {
            if (tokens[i].tag != .kw_declare or i + 1 >= tokens.len or tokens[i + 1].tag != .l_paren) continue;
            var t = i + 2;
            while (t + 2 < tokens.len and tokens[t].tag == .identifier and tokens[t + 1].tag == .equal) {
                const name = self.ast.tokenSlice(t);
                const value = t + 2;
                // the value runs to the next comma or the closing paren
                var end = value;
                var depth: u32 = 0;
                while (end < tokens.len) : (end += 1) {
                    switch (tokens[end].tag) {
                        .l_paren, .l_bracket => depth += 1,
                        .r_paren, .r_bracket => {
                            if (depth == 0) break;
                            depth -= 1;
                        },
                        .comma => if (depth == 0) break,
                        else => {},
                    }
                }
                if (std.ascii.eqlIgnoreCase(name, "encoding")) try self.checkEncodingValue(i, value, end);
                if (end >= tokens.len or tokens[end].tag != .comma) break;
                t = end + 1;
            }
        }
    }

    fn checkEncodingValue(self: *Compiler, declare: u32, value: u32, end: u32) Error!void {
        const tok = self.ast.tokens[value];
        const text = self.ast.tokenSlice(value);
        const literal = end == value + 1 and switch (tok.tag) {
            .integer, .float => true,
            .string => text.len >= 2 and (text[0] == '\'' or (text[0] == '"' and std.mem.indexOfScalar(u8, text, '$') == null)),
            else => false,
        };
        if (!literal) return self.failParse(declare, "Encoding must be a literal", .{});
        if (!zend_multibyte) return self.warn(declare, 128, "declare(encoding=...) ignored because Zend multibyte feature is turned off by settings", .{});
        var buf: [1100]u8 = undefined;
        const name: []const u8 = switch (tok.tag) {
            .string => try compiler_strings.processEscapes(self.allocator, text[1 .. text.len - 1], text[0]),
            .integer => switch (parsePhpIntLiteral(text)) {
                .int => |n| try std.fmt.allocPrint(self.allocator, "{d}", .{n}),
                .float => |f| try self.allocator.dupe(u8, Value.doubleTextHere(&buf, f)),
                else => unreachable,
            },
            else => blk: {
                var clean: [128]u8 = undefined;
                var n: usize = 0;
                for (text) |ch| if (ch != '_' and n < clean.len) {
                    clean[n] = ch;
                    n += 1;
                };
                const f = std.fmt.parseFloat(f64, clean[0..n]) catch 0;
                break :blk try self.allocator.dupe(u8, Value.doubleTextHere(&buf, f));
            },
        };
        defer self.allocator.free(name);
        if (!multibyte.knownEncoding(name)) try self.warn(declare, 128, "Unsupported encoding [{s}]", .{name});
    }

    // zend_compile_return: a bare return in a function with a return type,
    // a value from a void one, any return from a never one
    // php 8.6's zend_compile_return deprecations: a value returned from a
    // constructor or destructor, and any return inside a finally block. a
    // finally body compiles once per way out here, so each warns once
    fn returnDeprecations(self: *Compiler, node: Ast.Node) Error!void {
        if (node.data.lhs != 0 and self.current_class.len > 0) {
            if (std.ascii.eqlIgnoreCase(self.current_function, "__construct")) {
                try self.warnOnce(node.main_token, 8192, "Returning a value from a constructor is deprecated", .{});
            } else if (std.ascii.eqlIgnoreCase(self.current_function, "__destruct")) {
                try self.warnOnce(node.main_token, 8192, "Returning a value from a destructor is deprecated", .{});
            }
        }
        for (self.jump_scopes.items) |scope| if (scope.kind == .finally_body) {
            try self.warnOnce(node.main_token, 8192, "Returning from a finally block is deprecated", .{});
            break;
        };
    }

    // warn() for a statement a finally block's copies compile again: once
    // per token and message
    pub fn warnOnce(self: *Compiler, token: u32, level: u16, comptime fmt: []const u8, args: anytype) Error!void {
        const key = (@as(u64, token) << 32) | @as(u64, @truncate(std.hash.Wyhash.hash(0, fmt)));
        const gop = try self.warned_once.getOrPut(self.allocator, key);
        if (gop.found_existing) return;
        try self.warn(token, level, fmt, args);
    }

    fn checkReturn(self: *Compiler, node: Ast.Node) Error!void {
        const t = self.declared_return;
        if (t.len == 0 or self.is_generator) return;
        // php says method for anything compiled inside a class
        const kind: []const u8 = if (self.current_class.len > 0) "method" else "function";
        if (std.ascii.eqlIgnoreCase(t, "never")) return self.failFmt(node.main_token, "A never-returning {s} must not return", .{kind});
        if (std.ascii.eqlIgnoreCase(t, "void")) {
            if (node.data.lhs == 0) return;
            const null_literal = self.ast.nodes[node.data.lhs].tag == .null_literal;
            return self.failFmt(node.main_token, "A void {s} must not return a value{s}", .{ kind, if (null_literal) " (did you mean \"return;\" instead of \"return null;\"?)" else "" });
        }
        if (node.data.lhs != 0) return;
        const allows_null = t[0] == '?' or std.ascii.eqlIgnoreCase(t, "mixed") or containsTypeName(t, "null");
        return self.failFmt(node.main_token, "A {s} with return type must return a value{s}", .{ kind, if (allows_null) " (did you mean \"return null;\" instead of \"return;\"?)" else "" });
    }

    fn containsTypeName(t: []const u8, name: []const u8) bool {
        var it = std.mem.tokenizeAny(u8, t, "|()&?");
        while (it.next()) |part| if (std.ascii.eqlIgnoreCase(part, name)) return true;
        return false;
    }

    // a compile error php's parser raises, reported without a stack trace
    pub fn failParse(self: *Compiler, token: u32, comptime fmt: []const u8, args: anytype) error{CompileError} {
        const err = self.failFmt(token, fmt, args);
        if (self.diagnostic) |slot| if (slot.*) |*d| if (d.token == token) {
            d.trace = false;
        };
        return err;
    }

    // the diagnostic keeps its own copy, so the message may name things
    // from the source
    pub fn failFmt(self: *Compiler, token: u32, comptime fmt: []const u8, args: anytype) error{CompileError} {
        if (self.diagnostic) |slot| {
            if (slot.* == null) {
                // built in place: a Diagnostic is kilobytes, and a copy on
                // the stack would be in the frame of every function this
                // inlines into, the recursive compile functions included
                slot.* = .{ .token = token };
                const d = &slot.*.?;
                // a message too long for the buffer keeps what fits
                d.len = if (std.fmt.bufPrint(&d.text, fmt, args)) |written| written.len else |_| d.text.len;
            }
        }
        return error.CompileError;
    }

    // a warning or deprecation php raises while compiling, reported at the
    // line of `token`
    pub fn warn(self: *Compiler, token: u32, level: u16, comptime fmt: []const u8, args: anytype) Error!void {
        if (self.mute_warnings > 0) return;
        try self.warnings.ensureUnusedCapacity(self.allocator, 1);
        try self.string_allocs.ensureUnusedCapacity(self.allocator, 1);
        const message = try std.fmt.allocPrint(self.allocator, fmt, args);
        self.string_allocs.appendAssumeCapacity(message);
        const line: u32 = if (token < self.ast.tokens.len) self.ast.lineOf(self.ast.tokens[token].start) else 1;
        self.warnings.appendAssumeCapacity(.{ .level = level, .message = message, .line = line });
    }

    // the same, at a line
    pub fn warnAtLine(self: *Compiler, line: u32, level: u16, comptime fmt: []const u8, args: anytype) Error!void {
        if (self.mute_warnings > 0) return;
        try self.warnings.ensureUnusedCapacity(self.allocator, 1);
        try self.string_allocs.ensureUnusedCapacity(self.allocator, 1);
        const message = try std.fmt.allocPrint(self.allocator, fmt, args);
        self.string_allocs.appendAssumeCapacity(message);
        self.warnings.appendAssumeCapacity(.{ .level = level, .message = message, .line = line });
    }

    // the same, at a byte offset of the source
    pub fn warnAtOffset(self: *Compiler, offset: usize, level: u16, comptime fmt: []const u8, args: anytype) Error!void {
        if (self.mute_warnings > 0) return;
        try self.warnings.ensureUnusedCapacity(self.allocator, 1);
        try self.string_allocs.ensureUnusedCapacity(self.allocator, 1);
        const message = try std.fmt.allocPrint(self.allocator, fmt, args);
        self.string_allocs.appendAssumeCapacity(message);
        const line = self.ast.lineOf(@intCast(@min(offset, self.ast.source.len)));
        self.warnings.appendAssumeCapacity(.{ .level = level, .message = message, .line = line });
    }

    pub fn compileNode(self: *Compiler, idx: u32) Error!void {
        // zend_check_stack_limit: nesting deeper than the running stack
        // holds goes on on more stack, or is php's compile error
        if (stack_grow.needed()) return stack_grow.call(compileNodeChecked, .{ self, idx }) orelse self.stackExhausted();
        return self.compileNodeChecked(idx);
    }

    // php's E_COMPILE_ERROR once a compiler walk can't get more stack, at
    // the line being compiled
    pub fn stackExhausted(self: *Compiler) error{CompileError} {
        _ = stack_grow.takeRefused();
        return self.failFmt(self.tokenAtOffset(self.current_source_offset), "Maximum call stack size of {d} bytes (zend.max_allowed_stack_size - zend.reserved_stack_size) reached during compilation. Try splitting expression", .{stack_limit.allowedSize()});
    }

    // the last token starting at or before a source offset
    pub fn tokenAtOffset(self: *const Compiler, offset: u32) u32 {
        const tokens = self.ast.tokens;
        var lo: usize = 0;
        var hi: usize = tokens.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (tokens[mid].start <= offset) lo = mid + 1 else hi = mid;
        }
        return @intCast(lo -| 1);
    }

    fn compileNodeChecked(self: *Compiler, idx: u32) Error!void {
        try self.compileNodeInner(idx);
        // a predicate below ran out of stack it couldn't extend
        if (stack_grow.takeRefused()) return self.stackExhausted();
        // zend_compile_stmt: a tick after each statement while declare(ticks)
        // is in effect (the declaration itself included)
        // (zend_emit_tick: never two ticks in a row)
        if (self.ticks != 0 and self.ticksAfter(idx) and self.chunk.offset() != self.tick_end and !self.endsInTick(idx)) {
            try self.emitOp(.tick);
            // ZEND_TICKS' extended_value: the declared long cut to 32 bits
            try self.emitU32(@truncate(@as(u64, @bitCast(self.ticks))));
            self.tick_end = self.chunk.offset();
        }
    }

    // an if whose last branch ends with a ticked statement: php's last
    // opcode for it is that tick, so it gets no second one
    fn endsInTick(self: *Compiler, idx: u32) bool {
        if (stack_grow.needed()) return stack_grow.call(endsInTick, .{ self, idx }) orelse false;
        const node = self.ast.nodes[idx];
        const last_branch: u32 = switch (node.tag) {
            .if_simple => node.data.rhs,
            .if_else => self.ast.extra_data[node.data.rhs + 1],
            else => return false,
        };
        if (last_branch == 0) return false;
        const branch = self.ast.nodes[last_branch];
        if (branch.tag == .block) {
            const stmts = self.ast.extraSlice(branch.data.lhs);
            if (stmts.len == 0) return false;
            const last = stmts[stmts.len - 1];
            return self.ticksAfter(last) or self.endsInTick(last);
        }
        return self.ticksAfter(last_branch) or self.endsInTick(last_branch);
    }

    // php 8.6's zend_compile_stmt returns before the tick for a statement
    // that is an `=` or `=&` assignment (compound assignments still tick)
    fn ticksAfter(self: *Compiler, idx: u32) bool {
        const node = self.ast.nodes[idx];
        if (!isTickedStatement(node.tag)) return false;
        if (node.tag != .expression_stmt or node.data.lhs == 0) return true;
        var expr = self.ast.nodes[node.data.lhs];
        while (expr.tag == .grouped_expr) expr = self.ast.nodes[expr.data.lhs];
        return !(expr.tag == .assign and self.ast.tokens[expr.main_token].tag == .equal);
    }

    fn isTickedStatement(tag: Ast.Node.Tag) bool {
        return switch (tag) {
            .expression_stmt, .echo_stmt, .return_stmt, .break_stmt, .continue_stmt, .if_simple, .if_else, .while_stmt, .do_while, .for_stmt, .foreach_stmt, .global_stmt, .static_var, .switch_stmt, .inline_html, .try_catch, .goto_stmt, .declare_stmt, .use_stmt, .use_fn_stmt, .use_const_stmt => true,
            else => false,
        };
    }

    // declare(ticks=N): N from a literal, as zend_compile_declare requires
    pub fn declaredTicks(self: *Compiler, node: Ast.Node) Error!?i64 {
        var t = node.main_token + 1;
        while (t + 2 < node.data.lhs) : (t += 1) {
            if (self.ast.tokens[t].tag != .identifier or !std.ascii.eqlIgnoreCase(self.ast.tokenSlice(t), "ticks")) continue;
            const value = t + 2;
            const after = self.ast.tokens[value + 1].tag;
            const literal = switch (self.ast.tokens[value].tag) {
                .integer, .float, .string => after == .r_paren or after == .comma,
                else => false,
            };
            if (!literal) return self.fail(node.main_token, "declare(ticks) value must be a literal");
            const n: i64 = switch (self.ast.tokens[value].tag) {
                .integer => parsePhpInt(self.ast.tokenSlice(value)),
                .float => Value.dvalToLval(std.fmt.parseFloat(f64, self.ast.tokenSlice(value)) catch 0),
                else => std.fmt.parseInt(i64, std.mem.trim(u8, self.ast.tokenSlice(value), "'\""), 10) catch 0,
            };
            return n;
        }
        return null;
    }

    fn compileNodeInner(self: *Compiler, idx: u32) Error!void {
        // early-bound class/interface declarations are relocated to a prelude
        // (see hoistEarlyClasses); their original location emits nothing
        if (self.hoisted_nodes.contains(idx)) return;
        if (self.early_bind_nodes.get(idx)) |site| {
            self.current_source_offset = self.ast.tokens[self.ast.nodes[idx].main_token].start;
            try self.emitOp(.late_bind);
            try self.emitByte(site.slot);
            try self.emitU32(site.start);
            return;
        }
        const node = self.ast.nodes[idx];
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        // function declarations stay hoistable through bare blocks and
        // namespace declarations only; descending into anything else (if,
        // loops, try, switch, match, ...) makes nested declarations
        // conditional. function_decl itself reads the flag before clearing
        const was_hoistable = self.hoistable;
        switch (node.tag) {
            .class_decl, .trait_decl, .interface_decl, .enum_decl => self.class_decl_hoistable = was_hoistable,
            else => {},
        }
        self.hoistable = switch (node.tag) {
            .block, .namespace_decl, .function_decl => was_hoistable,
            else => false,
        };
        defer self.hoistable = was_hoistable;
        if (compiler_expr.partialCallArgs(self, node)) |args| return compiler_expr.compilePartialCall(self, idx, node, args);
        switch (node.tag) {
            .expression_stmt => {
                // a bare variable statement reads nothing in php, so it never
                // warns, except $this, which php fetches
                var expr = self.ast.nodes[node.data.lhs];
                while (expr.tag == .grouped_expr) expr = self.ast.nodes[expr.data.lhs];
                if (expr.tag == .variable and !std.mem.eql(u8, self.ast.tokenSlice(expr.main_token), "$this")) {
                    // nothing to emit
                } else if (self.tryCompileLocalAssignSuper(node.data.lhs)) |emitted| {
                    if (!emitted) {
                        try self.compileNode(node.data.lhs);
                        try self.emitOp(.pop_boundary);
                    }
                } else |_| {
                    try self.compileNode(node.data.lhs);
                    try self.emitOp(.pop_boundary);
                }
            },
            .echo_stmt => {
                for (self.ast.extraSlice(node.data.lhs)) |expr| {
                    try self.compileNode(expr);
                    try self.emitOp(.echo);
                    try self.emitOp(.statement_end);
                }
            },
            .return_stmt => {
                // an arrow function declared never has its expression as a
                // statement, so reaching the end is the run-time error
                if (self.ast.tokens[node.main_token].tag == .kw_fn and node.data.lhs != 0 and std.ascii.eqlIgnoreCase(self.declared_return, "never")) {
                    try self.compileNode(node.data.lhs);
                    try self.emitOp(.pop);
                    return;
                }
                try self.returnDeprecations(node);
                try self.checkReturn(node);
                if (self.returns_ref and node.data.lhs != 0) try compiler_expr.assertNotShortCircuited(self, node.data.lhs, node.main_token);
                if (self.is_generator) {
                    if (node.data.lhs != 0) {
                        try self.compileNode(node.data.lhs);
                    } else {
                        try self.emitOp(.op_null);
                    }
                    // the finally blocks run before generator_return, as on
                    // every other way out (a generator's loops end with its
                    // frame)
                    try self.unwindScopes(.generator_return, 0, true);
                    try self.emitOp(.generator_return);
                } else {
                    // zend_compile_return: the value first, then
                    // zend_handle_loops_and_finally ends the loops and runs
                    // the finallys, innermost first. a by-reference return
                    // binds now and returns after the finally blocks, which
                    // may still write through it
                    const ref_return_emitted = self.returns_ref and node.data.lhs != 0 and
                        try self.tryBindRefReturn(node.data.lhs);
                    if (!ref_return_emitted and node.data.lhs != 0) {
                        try self.compileNode(node.data.lhs);
                    }
                    const value_pushed = !ref_return_emitted and node.data.lhs != 0;
                    // the return type is checked before anything is left
                    if (value_pushed and self.declared_return.len > 0 and self.hasUnwindWork()) try self.emitOp(.verify_return);
                    try self.unwindScopes(.return_, 0, value_pushed);
                    // a function returning by reference that returns no
                    // variable: php's notice, then the value
                    if (!ref_return_emitted and self.returns_ref and !self.isCallLike(node.data.lhs)) {
                        try self.emitOp(.return_ref_value);
                        try self.emitByte(if (node.data.lhs != 0) 0 else 2);
                    }
                    if (ref_return_emitted) {
                        try self.emitOp(.return_ref);
                        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed("$__ret_ref") }));
                    } else if (node.data.lhs != 0) {
                        try self.emitOp(.return_val);
                    } else {
                        try self.emitOp(.return_void);
                    }
                }
            },
            .break_stmt => {
                const level = try self.breakContinueLevel(node, "break");
                const target_depth = self.loop_depth -| level;
                // the try blocks and loops being left, innermost first
                try self.unwindScopes(.break_, target_depth, false);
                const j = try self.emitJump(.jump);
                try self.break_jumps.append(self.allocator, .{
                    .offset = j,
                    .depth = self.loop_depth -| (level - 1),
                });
            },
            .continue_stmt => {
                const checked_level = try self.breakContinueLevel(node, "continue");
                if (self.loop_start) |start| {
                    const level = checked_level;
                    // the try blocks and inner loops inside the loop being
                    // continued, innermost first
                    const target_depth = self.loop_depth -| level;
                    try self.unwindScopes(.continue_, target_depth, false);
                    if (level > 1) {
                        const j = try self.emitJump(.jump);
                        try self.continue_jumps.append(self.allocator, .{
                            .offset = j,
                            .depth = self.loop_depth -| (level - 1),
                        });
                    } else if (self.use_continue_jumps) {
                        const j = try self.emitJump(.jump);
                        try self.continue_jumps.append(self.allocator, .{
                            .offset = j,
                            .depth = self.loop_depth,
                        });
                    } else {
                        try self.emitLoop(start);
                    }
                }
            },
            .block => {
                // `const A = 1, B = 2;` is a block opened by the const keyword
                if (self.ast.tokens[node.main_token].tag == .kw_const) {
                    for (self.ast.attr_ranges) |ar| {
                        if (ar.target_tok == node.main_token) return self.fail(node.main_token, "Cannot apply attributes to multiple constants at once");
                    }
                }
                for (self.ast.extraSlice(node.data.lhs)) |stmt| {
                    try self.compileNode(stmt);
                }
            },
            .if_simple => try compiler_stmt.compileIfSimple(self, node),
            .if_else => try compiler_stmt.compileIfElse(self, node),
            .while_stmt => try compiler_stmt.compileWhile(self, node),
            .do_while => try compiler_stmt.compileDoWhile(self, node),
            .for_stmt => try compiler_stmt.compileFor(self, node),
            .foreach_stmt => try compiler_stmt.compileForeach(self, node),
            .function_decl => try compiler_class.compileFunction(self, node),
            .const_decl => {
                // zend_get_special_const: true, false and null can't be declared
                const declared = self.ast.tokenSlice(node.main_token);
                inline for (.{ "true", "false", "null" }) |special| if (std.ascii.eqlIgnoreCase(declared, special)) {
                    return self.failFmt(node.main_token, "Cannot redeclare constant '{s}'", .{declared});
                };
                try compiler_class.checkConstExpr(self, node.data.lhs, true, node.main_token);
                const outer_const_expr = self.const_expr;
                self.const_expr = true;
                try self.compileNode(node.data.lhs);
                self.const_expr = outer_const_expr;
                const raw = self.ast.tokenSlice(node.main_token);
                const name = if (self.namespace.len > 0)
                    try std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, raw })
                else
                    raw;
                if (self.namespace.len > 0) try self.string_allocs.append(self.allocator, name);
                // a `use const` of another constant took the name
                if (self.use_const_aliases.get(raw)) |imported| {
                    const bare = if (imported.len > 0 and imported[0] == '\\') imported[1..] else imported;
                    if (!std.mem.eql(u8, bare, name)) return self.failFmt(node.main_token, "Cannot declare const {s} because the name is already in use", .{name});
                }
                const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
                try self.emitOp(.define_const);
                try self.emitU16(name_idx);
                try compiler_class.emitConstantAttributes(self, node.main_token, name_idx);
                // php 8.5 allows #[\Deprecated] on a global constant
                if (try compiler_class.deprecationOfDecl(self, node.main_token)) |suffix| {
                    try self.emitOp(.deprecate_const);
                    try self.emitU16(name_idx);
                    try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(suffix) }));
                }
            },
            .switch_stmt => try compiler_stmt.compileSwitch(self, node),
            .switch_case, .switch_default => {},
            .match_expr => try compiler_stmt.compileMatch(self, node),
            .match_arm => {},
            .closure_expr => try compiler_class.compileClosure(self, node),
            .cast_expr => try compiler_expr.compileCast(self, node),
            .inline_html => {
                const text = self.ast.tokenSlice(node.main_token);
                try self.emitLiteral(.{ .string = Value.String.borrowed(text) });
                try self.emitOp(.echo);
            },
            .empty_stmt => {},
            .integer_literal => try self.compileInteger(node),
            .float_literal => try self.compileFloat(node),
            .string_literal => try compiler_strings.compileString(self, node),
            .interp_literal, .interp_varname, .interp_offset, .interp_dollar_brace => try compiler_strings.compileInterpPart(self, idx),
            .true_literal => try self.emitOp(.op_true),
            .false_literal => try self.emitOp(.op_false),
            .null_literal => try self.emitOp(.op_null),
            .variable => try self.compileGetVar(node),
            .variable_variable => try self.compileVariableVariable(node),
            .identifier => try self.compileGetVar(node),
            .binary_op => try compiler_expr.compileBinaryOp(self, node),
            .pipe_expr => try compiler_expr.compilePipeExpr(self, node),
            .assign => try compiler_expr.compileAssign(self, node),
            .prefix_op => try compiler_expr.compilePrefixOp(self, node),
            .postfix_op => try compiler_expr.compilePostfixOp(self, node),
            .logical_and => try compiler_expr.compileLogicalAnd(self, node),
            .logical_or => try compiler_expr.compileLogicalOr(self, node),
            .null_coalesce => try compiler_expr.compileNullCoalesce(self, node),
            .ternary => try compiler_expr.compileTernary(self, node),
            .call => try compiler_expr.compileCall(self, node),
            .callable_ref => try compiler_expr.compileCallableRef(self, node),
            .array_access => try compiler_expr.compileArrayAccess(self, node),
            // `$a[]` only means something as a write target
            .array_push_target => return self.fail(node.main_token, "Cannot use [] for reading"),
            // list() only means something as an assignment target
            .list_destructure => return self.fail(node.main_token, "Cannot use list() as standalone expression"),
            .ref_target => try self.compileNode(node.data.lhs),
            .named_arg => try self.compileNode(node.data.lhs),
            .property_access => try compiler_expr.compilePropertyAccess(self, node),
            .nullsafe_property_access => try compiler_expr.compileNullsafePropertyAccess(self, node),
            .nullsafe_method_call => try compiler_expr.compileNullsafeMethodCall(self, node),
            .throw_expr => try compiler_stmt.compileThrow(self, node),
            .print_expr => {
                try self.compileNode(node.data.lhs);
                try self.emitOp(.echo);
                try self.emitLiteral(.{ .int = 1 });
            },
            .try_catch => try compiler_stmt.compileTryCatch(self, node),
            .catch_clause => {},
            .class_decl, .interface_decl, .trait_decl, .enum_decl => {
                // zend_compile_class_decl inside a class's methods
                if (self.current_class.len > 0) return self.fail(node.main_token, "Class declarations may not be nested");
                switch (node.tag) {
                    .class_decl => try compiler_class.compileClassDecl(self, node),
                    .interface_decl => try compiler_class.compileInterfaceDecl(self, node),
                    .trait_decl => try compiler_class.compileTraitDecl(self, node),
                    else => try compiler_class.compileEnumDecl(self, node),
                }
            },
            .class_method, .class_property, .class_property_hooks, .static_class_method, .static_class_property => {},
            .interface_method => {},
            .trait_use, .trait_insteadof, .trait_as => {},
            .enum_case => {},
            .new_expr => try compiler_expr.compileNewExpr(self, node),
            .new_expr_dynamic => try compiler_expr.compileNewExprDynamic(self, node),
            .anonymous_class => try compiler_class.compileAnonymousClass(self, node),
            .method_call => try compiler_expr.compileMethodCall(self, node),
            .static_call => {
                try compiler_expr.checkClassRef(self, node.data.lhs);
                try compiler_expr.compileStaticCall(self, node);
            },
            .dynamic_static_call => {
                try compiler_expr.checkClassRef(self, node.data.lhs);
                if (node.main_token == 0) try compiler_expr.checkMethodName(self, self.ast.extraSlice(node.data.rhs)[0]);
                try compiler_expr.compileStaticMemberOnChain(self, node, compiler_expr.compileDynamicStaticCall);
            },
            .static_prop_access => {
                // ::class checks its operand itself
                if (node.main_token == 0 or !std.ascii.eqlIgnoreCase(self.ast.tokenSlice(node.main_token), "class")) try compiler_expr.checkClassRef(self, node.data.lhs);
                // a nullsafe chain skips a static property after it, not a
                // class constant
                const is_prop = node.main_token == 0 or std.mem.startsWith(u8, self.ast.tokenSlice(node.main_token), "$");
                if (is_prop) {
                    try compiler_expr.compileStaticMemberOnChain(self, node, compiler_expr.compileStaticPropAccess);
                } else try compiler_expr.compileStaticPropAccess(self, node);
            },
            .dynamic_class_const => {
                try compiler_expr.checkClassRef(self, node.data.lhs);
                try compiler_expr.compileDynamicClassConst(self, node);
            },
            .clone_with => try compiler_expr.compileCloneWith(self, node),
            .yield_expr => try compiler_expr.compileYield(self, node),
            .yield_pair_expr => try compiler_expr.compileYieldPair(self, node),
            .yield_from_expr => try compiler_expr.compileYieldFrom(self, node),
            .expr_list => {
                const exprs = self.ast.extraSlice(node.data.lhs);
                for (exprs, 0..) |expr, i| {
                    if (i > 0) try self.emitOp(.pop);
                    try self.compileNode(expr);
                }
            },
            .array_literal => {
                // a constant array naming a property is converted while
                // compiling (zend_compile_prop's convert_to_string), so its
                // warning comes before the script runs. a constant
                // expression evaluates the name when it runs
                if (!self.const_expr and self.ast.isConstArrayPropName(idx)) {
                    try self.warnOnce(node.main_token, 2, "Array to string conversion", .{});
                    return self.emitLiteral(.{ .string = Value.String.borrowed("Array") });
                }
                try compiler_expr.compileArrayLiteral(self, node);
            },
            .array_element => {},
            .array_spread => {},
            .grouped_expr => try self.compileNode(node.data.lhs),
            .global_stmt => try compiler_stmt.compileGlobal(self, node),
            .static_var => try compiler_stmt.compileStaticVar(self, node),
            .splat_expr => {},
            // only a call's argument, which compilePartialCall reads
            .placeholder_arg => return self.fail(node.main_token, "Cannot use placeholder here"),
            .require_expr => try compiler_stmt.compileRequire(self, node),
            .namespace_decl => try compiler_stmt.compileNamespace(self, node),
            .use_stmt => try compiler_stmt.compileUse(self, node),
            .use_fn_stmt => try compiler_stmt.compileUseFn(self, node),
            .use_const_stmt => try compiler_stmt.compileUseConst(self, node),
            .label_stmt => {
                const label = self.ast.tokenSlice(node.main_token);
                // finally bodies compile more than once; the same label
                // statement coming round again isn't a second definition
                const site = try self.label_sites.getOrPut(self.allocator, label);
                if (site.found_existing and site.value_ptr.* != node.main_token) return self.failFmt(node.main_token, "Label '{s}' already defined", .{label});
                site.value_ptr.* = node.main_token;
                const here = try self.jumpScopesNow();
                // a goto from outside a try or catch body the label is in
                // enters it through push_handlers placed before the label
                const entries = try self.allocator.alloc(usize, here.len + 1);
                const has_handlers = for (here) |scope| {
                    if (scope.hasHandler()) break true;
                } else false;
                if (has_handlers) {
                    const skip = try self.emitJump(.jump);
                    for (here, 0..) |scope, i| {
                        entries[i] = self.chunk.offset();
                        if (!scope.hasHandler()) continue;
                        try self.emitOp(.push_handler);
                        const gop = try self.handler_patches.getOrPut(self.allocator, scope.id);
                        if (!gop.found_existing) gop.value_ptr.* = .empty;
                        try gop.value_ptr.append(self.allocator, self.chunk.offset());
                        try self.emitU16(0xffff);
                    }
                    try self.patchJump(skip);
                }
                const target = self.chunk.offset();
                if (!has_handlers) @memset(entries, target);
                entries[here.len] = target;
                try self.labels.put(self.allocator, label, target);
                const scopes = try self.label_scopes.getOrPut(self.allocator, label);
                if (scopes.found_existing) self.allocator.free(scopes.value_ptr.*);
                scopes.value_ptr.* = here;
                const entry_slot = try self.label_entries.getOrPut(self.allocator, label);
                if (entry_slot.found_existing) self.allocator.free(entry_slot.value_ptr.*);
                entry_slot.value_ptr.* = entries;
                // forward gotos land on the label as compiled now, so a goto
                // in one copy of a finally body jumps within that copy
                var i: usize = 0;
                while (i < self.pending_gotos.items.len) {
                    const pg = self.pending_gotos.items[i];
                    if (std.mem.eql(u8, pg.label, label)) {
                        try self.checkGoto(pg.token, pg.scopes, here);
                        // the goto unwound every scope it was in, innermost
                        // first; it stops after the ones the label is not in
                        const k = sharedScopes(pg.scopes, here);
                        const leave = pg.scopes.len - k;
                        for (pg.jumps, 0..) |j, n| {
                            if (n < leave) try self.patchJumpTo(j, j + 2) else try self.patchJumpTo(j, entries[k]);
                        }
                        self.allocator.free(pg.scopes);
                        self.allocator.free(pg.jumps);
                        _ = self.pending_gotos.swapRemove(i);
                    } else i += 1;
                }
            },
            // strict_types is read from the file's tokens; ticks hold for the block, or the rest of the file
            .declare_stmt => {
                try self.checkStrictTypesDeclare(node);
                const ticks = try self.declaredTicks(node);
                if (node.data.rhs != 0) {
                    const outer_ticks = self.ticks;
                    if (ticks) |n| self.ticks = n;
                    defer self.ticks = outer_ticks;
                    try self.compileNode(node.data.rhs);
                } else if (ticks) |n| self.ticks = n;
            },
            .goto_stmt => {
                const label = self.ast.tokenSlice(node.main_token);
                // zend_compile_goto: the loops and finallys being left are
                // unwound before the jump, innermost first
                if (self.labels.get(label) != null) {
                    const to = self.label_scopes.get(label).?;
                    try self.checkGoto(node.main_token, self.jump_scopes.items, to);
                    const entries = self.label_entries.get(label).?;
                    const from = try self.jumpScopesNow();
                    defer self.allocator.free(from);
                    const k = sharedScopes(from, to);
                    var n = from.len;
                    while (n > k) {
                        n -= 1;
                        try self.emitScopeExit(from[n], false);
                    }
                    try self.emitLoop(entries[k]);
                } else {
                    // the label's scopes aren't known yet: every scope is
                    // unwound, with a jump before each that the label patches
                    // to go on or to jump there (zend_resolve_goto_label
                    // turns the frees it doesn't need into nops)
                    const from = try self.jumpScopesNow();
                    errdefer self.allocator.free(from);
                    const jumps = try self.allocator.alloc(usize, from.len + 1);
                    errdefer self.allocator.free(jumps);
                    var n = from.len;
                    var j: usize = 0;
                    while (true) {
                        jumps[j] = try self.emitJump(.jump);
                        j += 1;
                        if (n == 0) break;
                        n -= 1;
                        try self.emitScopeExit(from[n], false);
                    }
                    try self.pending_gotos.append(self.allocator, .{ .jumps = jumps, .label = label, .source_offset = self.current_source_offset, .token = node.main_token, .scopes = from });
                }
            },
            .qualified_name => {
                const parts = self.ast.extraSlice(node.data.lhs);
                const fqn = try self.buildQualifiedString(parts);
                const resolved = try self.exactConstantName(try self.resolveQualifiedNonClassName(fqn, node.data.rhs));
                // zend_compile_const: `\__COMPILER_HALT_OFFSET__` is the
                // offset too (namespace\ names another constant)
                if (self.ast.halt_offset) |offset| if (std.mem.eql(u8, std.mem.trimStart(u8, resolved, "\\"), "__COMPILER_HALT_OFFSET__")) {
                    try self.emitLiteral(.{ .int = @intCast(multibyte.originalOffset(offset)) });
                    return;
                };
                // a qualified name is no `use const` alias
                self.const_name_resolved = true;
                defer self.const_name_resolved = false;
                try self.emitGetVar(resolved);
            },
            .root => {},
        }
    }

    // ==================================================================
    // literals
    // ==================================================================

    fn compileInteger(self: *Compiler, node: Ast.Node) Error!void {
        const lexeme = self.ast.tokenSlice(node.main_token);
        // an integer literal that overflows i64 becomes a float (PHP semantics)
        try self.emitLiteral(parsePhpIntLiteral(lexeme));
    }

    fn compileFloat(self: *Compiler, node: Ast.Node) Error!void {
        const lexeme = self.ast.tokenSlice(node.main_token);
        const val = parsePhpFloat(lexeme);
        try self.emitLiteral(.{ .float = val });
    }

    // ==================================================================
    // variables
    // ==================================================================

    pub fn compileGetVar(self: *Compiler, node: Ast.Node) Error!void {
        const name = self.ast.tokenSlice(node.main_token);
        // magic constants are case-insensitive
        const magic = magicConstantName(name) orelse "";

        if (std.mem.eql(u8, magic, "__DIR__")) {
            const dir = self.getFileDir();
            try self.emitLiteral(.{ .string = Value.String.borrowed(dir) });
            return;
        }
        if (std.mem.eql(u8, magic, "__FILE__")) {
            const path = if (self.file_path.len > 0) self.file_path else "";
            try self.emitLiteral(.{ .string = Value.String.borrowed(path) });
            return;
        }
        if (std.mem.eql(u8, magic, "__FUNCTION__")) {
            try self.emitLiteral(.{ .string = Value.String.borrowed(self.class_body_function orelse self.current_function) });
            return;
        }
        if (std.mem.eql(u8, magic, "__CLASS__")) {
            // inside a trait the compile-time class is the trait name, but PHP
            // resolves __CLASS__ to the using class - defer to runtime self::class
            if (self.in_trait) {
                const class_idx = try self.addConstant(.{ .string = Value.String.borrowed("self") });
                const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed("class") });
                try self.emitOp(.get_static_prop);
                try self.emitU16(class_idx);
                try self.emitU16(prop_idx);
                return;
            }
            try self.emitLiteral(.{ .string = Value.String.borrowed(self.current_class) });
            return;
        }
        if (std.mem.eql(u8, magic, "__METHOD__")) {
            const in_closure = std.mem.startsWith(u8, self.current_function, "{closure:");
            const val = if (self.class_body_function != null)
                ""
            else if (self.current_class.len > 0 and self.current_function.len > 0 and !in_closure) blk: {
                const full = try std.fmt.allocPrint(self.allocator, "{s}::{s}", .{ self.current_class, self.current_function });
                try self.string_allocs.append(self.allocator, full);
                break :blk full;
            } else if (self.current_function.len > 0)
                self.current_function
            else
                @as([]const u8, "");
            try self.emitLiteral(.{ .string = Value.String.borrowed(val) });
            return;
        }
        if (std.mem.eql(u8, magic, "__PROPERTY__")) {
            // a property hook is named $prop::get / $prop::set
            const f = self.current_function;
            // and its method "prop$hook_get" while its attributes compile
            const val = if (self.current_property.len > 0)
                self.current_property
            else if (f.len > 1 and f[0] == '$' and (std.mem.endsWith(u8, f, "::get") or std.mem.endsWith(u8, f, "::set")))
                f[1 .. f.len - 5]
            else if (std.mem.indexOf(u8, f, "$hook_")) |at|
                (if (std.mem.lastIndexOf(u8, f[0..at], "::")) |sep| f[sep + 2 .. at] else f[0..at])
            else
                "";
            try self.emitLiteral(.{ .string = Value.String.borrowed(val) });
            return;
        }
        if (std.mem.eql(u8, magic, "__NAMESPACE__")) {
            const ns = if (self.namespace.len > 0) self.namespace else "";
            try self.emitLiteral(.{ .string = Value.String.borrowed(ns) });
            return;
        }
        if (std.mem.eql(u8, magic, "__TRAIT__")) {
            const val = if (self.in_trait) self.current_class else "";
            try self.emitLiteral(.{ .string = Value.String.borrowed(val) });
            return;
        }
        if (self.ast.halt_offset) |offset| if (std.mem.eql(u8, name, "__COMPILER_HALT_OFFSET__")) {
            try self.emitLiteral(.{ .int = @intCast(multibyte.originalOffset(offset)) });
            return;
        };
        if (std.mem.eql(u8, magic, "__LINE__")) {
            const line = self.getLineNumber();
            try self.emitLiteral(.{ .int = @intCast(line) });
            return;
        }

        // bare identifier (no $) - PHP constant resolution:
        //   1. if `use const X\Y as Z` aliases this name, use that FQN
        //   2. if in a namespace block, prefer `<namespace>\<name>` (runtime
        //      falls back to global by stripping the namespace prefix)
        if (name.len > 0 and name[0] != '$') {
            if (self.use_const_aliases.get(name)) |fqn| {
                self.const_name_resolved = true;
                defer self.const_name_resolved = false;
                try self.emitGetVar(try self.exactConstantName(fqn));
                return;
            }
            if (self.namespace.len > 0) {
                const ns_name = try std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, name });
                try self.string_allocs.append(self.allocator, ns_name);
                try self.emitGetVar(ns_name);
                return;
            }
        }

        if (std.mem.eql(u8, name, "$http_response_header") and !self.quiet_reads and !self.http_response_header_assigned) {
            // a slot made before anything read or wrote it is a parameter
            if (self.local_slots.contains(name) and !self.http_response_header_read) {
                self.http_response_header_assigned = true;
            } else {
                try self.warn(node.main_token, 8192, "The predefined locally scoped $http_response_header variable is deprecated, call http_get_last_response_headers() instead", .{});
            }
        }
        if (std.mem.eql(u8, name, "$http_response_header")) self.http_response_header_read = true;
        try self.emitGetVar(name);
        if (std.mem.eql(u8, name, "$GLOBALS") and !(try self.globalsDimToken(node.main_token))) try self.emitOp(.globals_copy);
    }

    fn globalsDimToken(self: *Compiler, token: u32) Error!bool {
        if (self.globals_dim_tokens == null) {
            var set: std.AutoHashMapUnmanaged(u32, void) = .{};
            for (self.ast.nodes) |n| {
                if (n.tag != .array_access and n.tag != .array_push_target) continue;
                const base = self.ast.nodes[n.data.lhs];
                if (base.tag == .variable and std.mem.eql(u8, self.ast.tokenSlice(base.main_token), "$GLOBALS"))
                    try set.put(self.allocator, base.main_token, {});
            }
            self.globals_dim_tokens = set;
        }
        return self.globals_dim_tokens.?.contains(token);
    }

    // the canonical spelling of a magic constant written in any case
    pub fn magicConstantName(name: []const u8) ?[]const u8 {
        const names = [_][]const u8{ "__LINE__", "__FILE__", "__DIR__", "__FUNCTION__", "__CLASS__", "__METHOD__", "__PROPERTY__", "__NAMESPACE__", "__TRAIT__" };
        for (names) |m| if (std.ascii.eqlIgnoreCase(name, m)) return m;
        return null;
    }

    pub fn compileVariableVariable(self: *Compiler, node: Ast.Node) Error!void {
        const start = self.chunk.offset();
        try self.compileNode(node.data.lhs);
        // zend_compile_simple_var_no_cv: a read of a name known while
        // compiling (`${'name'}`, `${__FUNCTION__}`) deprecates
        // $http_response_header as a plain read does
        const code = self.chunk.code.items;
        const pushed: ?usize = if (self.chunk.offset() == start + OpCode.constant.width() and bytecode.opIs(code, start, .constant))
            std.mem.readInt(u16, code[start + bytecode.op_bytes ..][0..2], .big)
        else if (self.chunk.offset() == start + OpCode.constant_w.width() and bytecode.opIs(code, start, .constant_w))
            std.mem.readInt(u32, code[start + bytecode.op_bytes ..][0..4], .big)
        else
            null;
        if (!self.quiet_reads and pushed != null) {
            const name = self.chunk.constants.items[pushed.?];
            if (name == .string and std.mem.eql(u8, name.string.bytes(), "http_response_header"))
                try self.warn(node.main_token, 8192, "The predefined locally scoped $http_response_header variable is deprecated, call http_get_last_response_headers() instead", .{});
        }
        try self.emitOp(.get_var_var);
    }

    fn getLineNumber(self: *Compiler) u32 {
        return self.ast.lineOf(@intCast(@min(self.current_source_offset, self.ast.source.len)));
    }

    fn getFileDir(self: *Compiler) []const u8 {
        if (self.file_dir) |dir| return dir;
        if (self.file_path.len == 0) return ".";
        var i: usize = self.file_path.len;
        while (i > 0) {
            i -= 1;
            if (self.file_path[i] == '/' or self.file_path[i] == '\\') {
                return if (i == 0) "/" else self.file_path[0..i];
            }
        }
        return ".";
    }

    // ==================================================================
    // destructuring
    // ==================================================================

    pub fn compileDestructure(self: *Compiler, target: Ast.Node) Error!void {
        if (stack_grow.needed()) return stack_grow.call(compileDestructure, .{ self, target }) orelse self.stackExhausted();
        for (self.ast.extraSlice(target.data.lhs)) |slot| {
            if (slot != 0) break;
        } else return self.fail(target.main_token, "Cannot use empty list");
        // zend_compile_list_assign: the first entry decides whether all are
        // keyed; no entry is empty in a keyed list, unpacked, or array()
        {
            const slots = self.ast.extraSlice(target.data.lhs);
            const keyed = for (slots) |slot| {
                if (slot == 0) continue;
                const entry = self.ast.nodes[slot];
                break entry.tag == .array_element and entry.data.rhs != 0;
            } else false;
            for (slots) |slot| {
                if (slot == 0) {
                    if (keyed) return self.fail(target.main_token, "Cannot use empty array entries in keyed array assignment");
                    continue;
                }
                const entry = self.ast.nodes[slot];
                if (entry.tag == .array_spread) return self.fail(target.main_token, "Spread operator is not supported in assignments");
                const has_key = entry.tag == .array_element and entry.data.rhs != 0;
                if (keyed != has_key) return self.fail(target.main_token, "Cannot mix keyed and unkeyed array entries in assignments");
                var inner_idx = if (entry.tag == .array_element) entry.data.lhs else slot;
                if (self.ast.nodes[inner_idx].tag == .ref_target) inner_idx = self.ast.nodes[inner_idx].data.lhs;
                const inner = self.ast.nodes[inner_idx];
                if (inner.tag == .array_literal and self.ast.tokens[inner.main_token].tag == .kw_array) return self.fail(inner.main_token, "Cannot assign to array(), use [] instead");
                // zend_verify_list_assign_target
                if (inner.tag != .array_literal and inner.tag != .list_destructure and !compiler_expr.canWriteToVariable(self, inner_idx))
                    return self.fail(target.main_token, "Assignments can only happen to writable values");
                // the element's own assignment: zend_ensure_writable_variable
                if (inner.tag != .array_literal and inner.tag != .list_destructure) try compiler_expr.ensureWritable(self, inner_idx, target.main_token);
            }
        }
        // a nested list must be written the way the outer one is
        for (self.ast.extraSlice(target.data.lhs)) |slot| {
            if (slot == 0) continue;
            var inner = self.ast.nodes[slot];
            if (inner.tag == .array_element) inner = self.ast.nodes[inner.data.lhs];
            if (inner.tag == .ref_target) inner = self.ast.nodes[inner.data.lhs];
            const nested_list = inner.tag == .list_destructure;
            const nested_short = inner.tag == .array_literal and self.ast.tokens[inner.main_token].tag == .l_bracket;
            if ((target.tag == .list_destructure and nested_short) or (target.tag == .array_literal and nested_list))
                return self.fail(inner.main_token, "Cannot mix [] and list()");
        }
        if (target.tag == .list_destructure) {
            const slots = self.ast.extraSlice(target.data.lhs);
            for (slots, 0..) |slot, i| {
                if (slot == 0) continue;
                const slot_node = self.ast.nodes[slot];
                // keyed slot: list('k' => $var) - data.lhs is the target,
                // data.rhs is the key expression
                if (slot_node.tag == .array_element) {
                    const inner_target = self.ast.nodes[slot_node.data.lhs];
                    if (inner_target.tag == .ref_target) {
                        try self.compileDestructureRefSlot(inner_target, .{ .key_node = slot_node.data.rhs });
                        continue;
                    }
                    try self.emitOp(.dup);
                    try self.compileNode(slot_node.data.rhs);
                    try self.emitOp(self.listFetchOp(slot_node.data.lhs));
                    try self.compileStoreTop(slot_node.data.lhs);
                    continue;
                }
                if (slot_node.tag == .ref_target) {
                    try self.compileDestructureRefSlot(slot_node, .{ .index = @intCast(i) });
                    continue;
                }
                try self.emitOp(.dup);
                try self.emitLiteral(.{ .int = @intCast(i) });
                try self.emitOp(self.listFetchOp(slot));
                try self.compileStoreTop(slot);
            }
        } else if (target.tag == .array_literal) {
            const elements = self.ast.extraSlice(target.data.lhs);
            for (elements, 0..) |elem_idx, i| {
                if (elem_idx == 0) continue;
                const elem = self.ast.nodes[elem_idx];
                if (elem.tag != .array_element) continue;
                const val_node = self.ast.nodes[elem.data.lhs];
                if (val_node.tag == .ref_target) {
                    if (elem.data.rhs != 0) {
                        try self.compileDestructureRefSlot(val_node, .{ .key_node = elem.data.rhs });
                    } else {
                        try self.compileDestructureRefSlot(val_node, .{ .index = @intCast(i) });
                    }
                    continue;
                }
                try self.emitOp(.dup);
                if (elem.data.rhs != 0) {
                    try self.compileNode(elem.data.rhs);
                } else {
                    try self.emitLiteral(.{ .int = @intCast(i) });
                }
                try self.emitOp(self.listFetchOp(elem.data.lhs));
                try self.compileStoreTop(elem.data.lhs);
            }
        }
    }

    // a nested list binding references fetches its container for writing
    // (zend_compile_list_assign's FETCH_DIM_W / FETCH_LIST_W): a missing or
    // null element becomes the array the references go into
    fn listFetchOp(self: *Compiler, target_idx: u32) OpCode {
        const n = self.ast.nodes[target_idx];
        if ((n.tag == .list_destructure or n.tag == .array_literal) and compiler_expr.listHasRef(self, target_idx)) return .array_get_list_w;
        return .array_get_list;
    }

    // stores the value on top of the stack into a write target (a variable,
    // property, array element or append, or a nested destructuring list) and
    // pops it: [.., value] -> [..]
    pub fn compileStoreTop(self: *Compiler, target_idx: u32) Error!void {
        const target = self.ast.nodes[target_idx];
        switch (target.tag) {
            .list_destructure, .array_literal => {
                try self.compileDestructure(target);
                try self.emitOp(.pop);
            },
            .property_access => {
                try self.compileNode(target.data.lhs);
                try self.emitOp(.swap);
                const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(target)) });
                try self.emitOp(.set_prop);
                try self.emitU16(prop_idx);
                try self.emitOp(.pop);
            },
            .array_access, .array_push_target => try self.compileDestructureArraySlot(target),
            .static_prop_access, .variable_variable => try compiler_expr.storeTopInPlace(self, target_idx),
            else => {
                try self.emitSetVar(self.ast.tokenSlice(target.main_token));
                try self.emitOp(.pop);
            },
        }
    }

    // writes the value on top of the stack into an array-access destructure
    // target ($arr[$key]). stack: [source, value] -> [source]
    fn compileDestructureArraySlot(self: *Compiler, slot_node: Ast.Node) Error!void {
        // an element of a plain variable is stored as `$v[k] = ...` stores
        // it, so a string offset write lands in the variable
        if (slot_node.tag == .array_access) {
            const root = self.ast.nodes[slot_node.data.lhs];
            if (root.tag == .variable) {
                const var_name = self.ast.tokenSlice(root.main_token);
                const slot_opt: ?u16 = if (std.mem.eql(u8, var_name, "$this"))
                    null
                else if (self.local_slots.get(var_name)) |sl|
                    sl
                else if (self.arrowCaptureSlot(var_name)) |sl|
                    sl
                else if (!isSuperglobal(var_name) and !self.inFunctionScope() and var_name.len > 0 and var_name[0] == '$')
                    self.getOrCreateSlot(var_name)
                else
                    null;
                if (slot_opt) |slot| {
                    try self.compileNode(slot_node.data.rhs);
                    try self.emitOp(.swap);
                    try self.emitOp(.array_set_local);
                    try self.emitU16(slot);
                    try self.emitOp(.pop);
                    return;
                }
            }
        }
        try compiler_expr.compileVivifyChain(self, slot_node.data.lhs);
        try self.emitOp(.swap);
        if (slot_node.tag == .array_push_target) {
            try self.emitOp(.array_push);
            try self.emitOp(.pop);
            return;
        }
        try self.compileNode(slot_node.data.rhs);
        try self.emitOp(.swap);
        try self.emitOp(.array_set);
        try self.emitOp(.pop);
    }

    const RefSlotKey = union(enum) { index: i64, key_node: u32 };

    fn compileDestructureRefSlot(self: *Compiler, ref_node: Ast.Node, key: RefSlotKey) Error!void {
        const inner = self.ast.nodes[ref_node.data.lhs];
        if (inner.tag == .property_access or inner.tag == .static_prop_access or inner.tag == .array_access or inner.tag == .array_push_target) return self.compileDestructureRefPlace(inner, key);
        if (inner.tag != .variable) return;
        const name = self.ast.tokenSlice(inner.main_token);
        const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
        try self.emitOp(.dup);
        switch (key) {
            .index => |i| {
                try self.emitLiteral(.{ .int = i });
            },
            .key_node => |kn| try self.compileNode(kn),
        }
        try self.emitOp(.bind_array_ref);
        try self.emitU16(name_idx);
    }

    // `[&$o->p] = $a` / `[&C::$p] = $a`: the element's reference goes to a
    // hidden variable, which becomes the reference source the property binds
    fn compileDestructureRefPlace(self: *Compiler, inner: Ast.Node, key: RefSlotKey) Error!void {
        const tmp_idx = try self.addConstant(.{ .string = Value.String.borrowed("\x00reference-source") });
        try self.emitOp(.dup);
        switch (key) {
            .index => |i| {
                try self.emitLiteral(.{ .int = i });
            },
            .key_node => |kn| try self.compileNode(kn),
        }
        try self.emitOp(.bind_array_ref);
        try self.emitU16(tmp_idx);
        if (inner.tag == .array_access or inner.tag == .array_push_target) {
            // the element is fetched for writing after the source, then
            // bound to the hidden variable's reference
            try compiler_expr.compileVivifyChain(self, inner.data.lhs);
            if (inner.tag == .array_push_target) {
                try self.emitOp(.array_push_bind_ref);
            } else {
                try self.compileNode(inner.data.rhs);
                try self.emitOp(.array_bind_ref);
            }
            try self.emitU16(tmp_idx);
        } else if (inner.tag == .property_access) {
            try self.compileNode(inner.data.lhs);
            const dynamic = self.isDynamicProp(inner);
            if (dynamic) try self.compileNode(inner.data.rhs);
            try self.emitOp(.reference_source);
            try self.emitU16(tmp_idx);
            if (dynamic) {
                try self.emitOp(.prop_bind_ref_source_dyn);
            } else {
                try self.emitOp(.prop_bind_ref_source);
                try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(self.propName(inner)) }));
            }
        } else {
            const class_name = try compiler_expr.resolveNodeClassName(self, self.ast.nodes[inner.data.lhs]);
            var prop_name = self.ast.tokenSlice(inner.main_token);
            if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
            try self.emitOp(.reference_source);
            try self.emitU16(tmp_idx);
            try self.emitOp(.static_prop_bind_ref_source);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
        }
        try self.emitOp(.pop);
    }

    // ==================================================================
    // const expression evaluation
    // ==================================================================

    // stringify a folded constant scalar for compile-time concat. returns null
    // for values that can't be folded here (arrays, deferred-constant /
    // deferred-new sentinel strings, float - whose display format is resolved
    // at runtime)
    fn constScalarToStr(self: *Compiler, v: Value) ?[]const u8 {
        return switch (v) {
            .string => |s| blk: {
                // reject sentinel-encoded deferred values (\x00CC.. / \x00NW..)
                if (s.len >= 3 and s.bytes()[0] == 0) break :blk null;
                break :blk s.bytes();
            },
            .int => |i| blk: {
                const buf = std.fmt.allocPrint(self.allocator, "{d}", .{i}) catch break :blk null;
                self.string_allocs.append(self.allocator, buf) catch break :blk null;
                break :blk buf;
            },
            .bool => |b| if (b) "1" else "",
            .null => "",
            else => null,
        };
    }

    // a compound const-expression default that can't be folded now (an operand
    // is a deferred constant sentinel) - heap a DeferredExpr and return its
    // sentinel; resolveDefault applies the op at call time
    fn foldableNumber(v: Value) bool {
        return switch (v) {
            .int, .float => true,
            .string => |str| str.len > 0 and str.bytes()[0] != 0 and Value.isNumericString(str.bytes()),
            else => false,
        };
    }

    fn makeDeferredExpr(self: *Compiler, op: bytecode.DeferredExpr.Op, lhs: Value, rhs: Value) Value {
        const de = self.allocator.create(bytecode.DeferredExpr) catch return Value.null;
        de.* = .{ .op = op, .lhs = lhs, .rhs = rhs };
        self.deferred_exprs.append(self.allocator, de) catch {
            self.allocator.destroy(de);
            return Value.null;
        };
        const sentinel = bytecode.encodeDeferredExprSentinel(self.allocator, de) catch return Value.null;
        self.string_allocs.append(self.allocator, sentinel) catch return Value.null;
        return .{ .string = Value.String.borrowed(sentinel) };
    }

    // a binary operation of two evaluated constant operands
    fn foldBinaryConst(self: *Compiler, op: Token.Tag, lhs: Value, rhs: Value) Value {
        if (lhs == .int and rhs == .int) {
            return switch (op) {
                .pipe => Value{ .int = lhs.int | rhs.int },
                .amp => Value{ .int = lhs.int & rhs.int },
                .caret => Value{ .int = lhs.int ^ rhs.int },
                .plus => Value{ .int = lhs.int +% rhs.int },
                .minus => Value{ .int = lhs.int -% rhs.int },
                .star => Value{ .int = lhs.int *% rhs.int },
                .lt_lt => if (rhs.int >= 0 and rhs.int < 64) Value{ .int = lhs.int << @intCast(rhs.int) } else Value.null,
                .gt_gt => if (rhs.int >= 0 and rhs.int < 64) Value{ .int = lhs.int >> @intCast(rhs.int) } else Value.null,
                .percent => if (rhs.int == -1) Value{ .int = 0 } else if (rhs.int != 0) Value{ .int = @rem(lhs.int, rhs.int) } else Value.null,
                .star_star => blk2: {
                    if (rhs.int < 0) break :blk2 Value.null;
                    var acc: i64 = 1;
                    var e: i64 = 0;
                    while (e < rhs.int) : (e += 1) acc *%= lhs.int;
                    break :blk2 Value{ .int = acc };
                },
                .lt => Value{ .bool = lhs.int < rhs.int },
                .gt => Value{ .bool = lhs.int > rhs.int },
                .lt_equal => Value{ .bool = lhs.int <= rhs.int },
                .gt_equal => Value{ .bool = lhs.int >= rhs.int },
                .equal_equal => Value{ .bool = lhs.int == rhs.int },
                .equal_equal_equal => Value{ .bool = lhs.int == rhs.int },
                .bang_equal, .lt_gt => Value{ .bool = lhs.int != rhs.int },
                .bang_equal_equal => Value{ .bool = lhs.int != rhs.int },
                .spaceship => Value{ .int = if (lhs.int < rhs.int) @as(i64, -1) else if (lhs.int > rhs.int) @as(i64, 1) else @as(i64, 0) },
                else => Value.null,
            };
        }
        // string concat in a constant default: 'a' . 'b', and chains.
        // fold when both operands are concrete scalars; otherwise defer
        // (an operand is a constant sentinel resolved at call time)
        if (op == .dot) {
            if (constScalarToStr(self, lhs)) |ls| {
                if (constScalarToStr(self, rhs)) |rs| {
                    const joined = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ ls, rs }) catch return .null;
                    self.string_allocs.append(self.allocator, joined) catch return .null;
                    return .{ .string = Value.String.borrowed(joined) };
                }
            }
            return self.makeDeferredExpr(.concat, lhs, rhs);
        }
        // php folds arithmetic that can't raise anything
        // (zend_binary_op_produces_error): numbers and numeric strings
        if (foldableNumber(lhs) and foldableNumber(rhs)) switch (op) {
            .plus => return Value.add(lhs, rhs),
            .minus => return Value.subtract(lhs, rhs),
            .star => return Value.multiply(lhs, rhs),
            else => {},
        };
        // a compound arithmetic/bitwise expression that didn't fold -
        // an operand is a deferred constant. defer the whole op
        const dop: ?bytecode.DeferredExpr.Op = switch (op) {
            .pipe => .bor,
            .amp => .band,
            .caret => .bxor,
            .plus => .add,
            .minus => .sub,
            .star => .mul,
            .slash => .div,
            .percent => .mod,
            .lt_lt => .shl,
            .gt_gt => .shr,
            .star_star => .pow,
            else => null,
        };
        if (dop) |o| return self.makeDeferredExpr(o, lhs, rhs);
        return .null;
    }

    pub fn evalConstExpr(self: *Compiler, idx: u32) Value {
        if (stack_grow.needed()) return stack_grow.call(evalConstExpr, .{ self, idx }) orelse .null;
        const n = self.ast.nodes[idx];
        return switch (n.tag) {
            .integer_literal => parsePhpIntLiteral(self.ast.tokenSlice(n.main_token)),
            .float_literal => blk: {
                const text = self.ast.tokenSlice(n.main_token);
                break :blk .{ .float = std.fmt.parseFloat(f64, text) catch 0.0 };
            },
            .string_literal => blk: {
                const tok_tag = self.ast.tokens[n.main_token].tag;
                if (tok_tag == .heredoc or tok_tag == .nowdoc) {
                    const body = compiler_strings.extractHeredocBody(self, n.main_token) catch "";
                    break :blk .{ .string = Value.String.borrowed(body) };
                }
                const raw = self.ast.tokenSlice(n.main_token);
                if (raw.len < 2) break :blk .{ .string = Value.String.borrowed(raw) };
                const quote = raw[0];
                const inner = raw[1 .. raw.len - 1];
                // process escape sequences the same way the regular string
                // compile path does - a bare quote-strip leaves '\\' / '\n'
                // literal, which is wrong (surfaces in constant-expression
                // defaults like `self::NS . '\\Default'`)
                if (quote == '\'') {
                    if (compiler_strings.processSingleQuoteEscapes(self.allocator, inner) catch null) |p| {
                        self.string_allocs.append(self.allocator, p) catch break :blk .{ .string = Value.String.borrowed(inner) };
                        break :blk .{ .string = Value.String.borrowed(p) };
                    }
                    break :blk .{ .string = Value.String.borrowed(inner) };
                }
                if (std.mem.indexOfScalar(u8, inner, '\\') != null) {
                    const p = compiler_strings.processEscapes(self.allocator, inner, quote) catch break :blk .{ .string = Value.String.borrowed(inner) };
                    self.string_allocs.append(self.allocator, p) catch break :blk .{ .string = Value.String.borrowed(inner) };
                    break :blk .{ .string = Value.String.borrowed(p) };
                }
                break :blk .{ .string = Value.String.borrowed(inner) };
            },
            .true_literal => .{ .bool = true },
            .false_literal => .{ .bool = false },
            .null_literal => .null,
            .grouped_expr => self.evalConstExpr(n.data.lhs),
            .prefix_op => blk: {
                const tok = self.ast.tokens[n.main_token];
                if (tok.tag == .minus) {
                    const inner = self.evalConstExpr(n.data.lhs);
                    switch (inner) {
                        .int => |v| break :blk Value{ .int = -v },
                        .float => |v| break :blk Value{ .float = -v },
                        // -CONST where CONST is a deferred constant sentinel
                        .string => break :blk self.makeDeferredExpr(.neg, inner, Value.null),
                        else => {},
                    }
                }
                if (tok.tag == .tilde) {
                    const inner = self.evalConstExpr(n.data.lhs);
                    switch (inner) {
                        .int => |v| break :blk Value{ .int = ~v },
                        // ~CONST, E_ALL & ~E_NOTICE
                        .string => break :blk self.makeDeferredExpr(.bnot, inner, Value.null),
                        else => {},
                    }
                }
                if (tok.tag == .bang) {
                    const inner = self.evalConstExpr(n.data.lhs);
                    switch (inner) {
                        .null, .bool, .int, .float => break :blk Value{ .bool = !inner.isTruthy() },
                        .string => |s| if (s.bytes().len == 0 or s.bytes()[0] != 0) {
                            break :blk Value{ .bool = !inner.isTruthy() };
                        } else break :blk self.makeDeferredExpr(.not, inner, Value.null),
                        else => {},
                    }
                }
                if (tok.tag == .plus) {
                    const inner = self.evalConstExpr(n.data.lhs);
                    switch (inner) {
                        .int, .float => break :blk inner,
                        // +CONST is numeric identity for an already-numeric
                        // constant - resolve to the constant value itself
                        .string => break :blk inner,
                        else => {},
                    }
                }
                break :blk .null;
            },
            .binary_op => blk: {
                // a chain's left spine (`1 + 1 + ...`) folds in a loop, the
                // operands evaluated in the recursion's order
                var spine: std.ArrayListUnmanaged(u32) = .empty;
                defer spine.deinit(self.allocator);
                var at = idx;
                while (self.ast.nodes[at].tag == .binary_op) {
                    spine.append(self.allocator, at) catch break :blk .null;
                    at = self.ast.nodes[at].data.lhs;
                }
                var acc = self.evalConstExpr(at);
                var i = spine.items.len;
                while (i > 0) {
                    i -= 1;
                    const s = self.ast.nodes[spine.items[i]];
                    acc = self.foldBinaryConst(self.ast.tokens[s.main_token].tag, acc, self.evalConstExpr(s.data.rhs));
                }
                break :blk acc;
            },
            .ternary => blk: {
                // constant-expression ternary default: cond ? then : else.
                // node layout: lhs = condition, extra_data[rhs] = then node
                // (0 for short ternary $a ?: $b), extra_data[rhs+1] = else node
                const cond = self.evalConstExpr(n.data.lhs);
                if (n.data.rhs + 1 >= self.ast.extra_data.len) break :blk .null;
                const then_node = self.ast.extra_data[n.data.rhs];
                const else_node = self.ast.extra_data[n.data.rhs + 1];
                const truthy = switch (cond) {
                    .bool => |b| b,
                    .int => |i| i != 0,
                    .float => |f| f != 0,
                    .string => |s| s.len != 0 and !std.mem.eql(u8, s.bytes(), "0"),
                    .null => false,
                    else => break :blk .null,
                };
                if (truthy) {
                    if (then_node == 0) break :blk cond;
                    break :blk self.evalConstExpr(then_node);
                }
                break :blk self.evalConstExpr(else_node);
            },
            .array_literal => blk: {
                const elems = self.ast.extraSlice(n.data.lhs);
                if (elems.len == 0) break :blk Value.empty_array_default;
                const arr = self.allocator.create(PhpArray) catch break :blk Value.empty_array_default;
                arr.* = .{};
                var ok = true;
                // after a key only known at run time, an element without a key
                // takes the next free one then: it is stored under a marker
                // key that resolveDefault appends
                var deferred_key = false;
                for (elems, 0..) |elem_idx, pos| {
                    const elem = self.ast.nodes[elem_idx];
                    if (elem.tag != .array_element) continue;
                    const val = self.evalConstExpr(elem.data.lhs);
                    if (val == .null and elem.data.lhs != 0 and self.ast.nodes[elem.data.lhs].tag != .null_literal) {
                        ok = false;
                        break;
                    }
                    if (elem.data.rhs != 0) {
                        const key = self.evalConstExpr(elem.data.rhs);
                        if (key == .string and bytecode.isDeferredKeySentinel(key.string.bytes())) deferred_key = true;
                        const set_key: PhpArray.Key = if (key == .string) .{ .string = key.string } else if (key == .null) .{ .string = Value.String.borrowed("") } else .{ .int = Value.toInt(key) };
                        arr.set(self.allocator, set_key, val) catch {
                            ok = false;
                            break;
                        };
                    } else if (deferred_key) {
                        const marker = std.fmt.allocPrint(self.allocator, "{s}{d}", .{ bytecode.APPEND_KEY_PREFIX, pos }) catch {
                            ok = false;
                            break;
                        };
                        self.string_allocs.append(self.allocator, marker) catch {
                            self.allocator.free(marker);
                            ok = false;
                            break;
                        };
                        arr.set(self.allocator, .{ .string = Value.String.borrowed(marker) }, val) catch {
                            ok = false;
                            break;
                        };
                    } else {
                        arr.append(self.allocator, val) catch {
                            ok = false;
                            break;
                        };
                    }
                }
                if (!ok) {
                    freeDefaultValue(self.allocator, .{ .array = arr });
                    break :blk Value.empty_array_default;
                }
                break :blk .{ .array = arr };
            },
            .static_prop_access => blk: {
                const class_node = self.ast.nodes[n.data.lhs];
                const class_name = @import("compiler_expr.zig").resolveNodeClassName(self, class_node) catch break :blk Value.null;
                var prop_name = self.ast.tokenSlice(n.main_token);
                if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
                if (std.ascii.eqlIgnoreCase(prop_name, "class")) prop_name = "class";
                // resolve well-known builtin class constants eagerly so attribute
                // arg expressions like `Attribute::TARGET_CLASS | Attribute::IS_REPEATABLE`
                // can fold to a single int at compile time
                if (std.mem.eql(u8, class_name, "Attribute")) {
                    const known = [_]struct { n: []const u8, v: i64 }{
                        .{ .n = "TARGET_CLASS", .v = 1 },
                        .{ .n = "TARGET_FUNCTION", .v = 2 },
                        .{ .n = "TARGET_METHOD", .v = 4 },
                        .{ .n = "TARGET_PROPERTY", .v = 8 },
                        .{ .n = "TARGET_CLASS_CONSTANT", .v = 16 },
                        .{ .n = "TARGET_PARAMETER", .v = 32 },
                        .{ .n = "TARGET_ALL", .v = 127 },
                        .{ .n = "IS_REPEATABLE", .v = 128 },
                    };
                    for (known) |k| if (std.mem.eql(u8, k.n, prop_name)) break :blk Value{ .int = k.v };
                }
                // encode as deferred sentinel: "\x00CC\x00ClassName\x00CONST_NAME"
                const sentinel = std.fmt.allocPrint(self.allocator, "\x00CC\x00{s}\x00{s}", .{ class_name, prop_name }) catch break :blk Value.null;
                self.string_allocs.append(self.allocator, sentinel) catch break :blk Value.null;
                break :blk .{ .string = Value.String.borrowed(sentinel) };
            },
            .identifier => blk: {
                const name = self.ast.tokenSlice(n.main_token);
                // handle built-in constants used as defaults
                if (std.mem.eql(u8, name, "true") or std.mem.eql(u8, name, "TRUE")) break :blk Value{ .bool = true };
                if (std.mem.eql(u8, name, "false") or std.mem.eql(u8, name, "FALSE")) break :blk Value{ .bool = false };
                if (std.mem.eql(u8, name, "null") or std.mem.eql(u8, name, "NULL")) break :blk Value.null;
                // treat as a constant name (sentinel for runtime resolution):
                // a `use const` import, else the namespace's (which falls
                // back to the global constant when it runs)
                const resolved = if (self.use_const_aliases.get(name)) |fqn| fqn else if (self.namespace.len > 0) qualify: {
                    const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, name }) catch break :blk Value.null;
                    self.string_allocs.append(self.allocator, qualified) catch break :blk Value.null;
                    break :qualify qualified;
                } else name;
                const sentinel = std.fmt.allocPrint(self.allocator, "\x00CC\x00\x00{s}", .{resolved}) catch break :blk Value.null;
                self.string_allocs.append(self.allocator, sentinel) catch break :blk Value.null;
                break :blk .{ .string = Value.String.borrowed(sentinel) };
            },
            // a qualified constant name (\PHP_INT_MAX, Foo\BAR, namespace\BAR),
            // resolved as the constant opcode resolves it
            .qualified_name => blk: {
                const fqn = self.buildQualifiedString(self.ast.extraSlice(n.data.lhs)) catch break :blk Value.null;
                const absolute = n.data.rhs == 1 or (fqn.len > 0 and fqn[0] == '\\');
                const stripped = if (fqn.len > 0 and fqn[0] == '\\') fqn[1..] else fqn;
                if (absolute and std.mem.indexOfScalar(u8, stripped, '\\') == null) {
                    if (std.ascii.eqlIgnoreCase(stripped, "true")) break :blk Value{ .bool = true };
                    if (std.ascii.eqlIgnoreCase(stripped, "false")) break :blk Value{ .bool = false };
                    if (std.ascii.eqlIgnoreCase(stripped, "null")) break :blk Value.null;
                }
                const name = if (absolute)
                    stripped
                else if (n.data.rhs == 2 and self.namespace.len > 0)
                    std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, stripped }) catch break :blk Value.null
                else
                    self.resolveClassName(stripped);
                if (!absolute and n.data.rhs == 2 and self.namespace.len > 0) self.string_allocs.append(self.allocator, name) catch break :blk Value.null;
                const sentinel = std.fmt.allocPrint(self.allocator, "\x00CC\x00\x00{s}", .{name}) catch break :blk Value.null;
                self.string_allocs.append(self.allocator, sentinel) catch break :blk Value.null;
                break :blk .{ .string = Value.String.borrowed(sentinel) };
            },
            .new_expr => blk: {
                const resolved = @import("compiler_expr.zig").resolveQualifiedNewName(self, n) catch break :blk Value.null;
                const raw_name = resolved.name;
                const class_name = if (resolved.is_absolute) raw_name else self.resolveClassName(raw_name);
                const arg_indices = self.ast.extraSlice(n.data.lhs);
                // bail on splat/named args - keep the simple positional case
                for (arg_indices) |arg_idx| {
                    const an = self.ast.nodes[arg_idx];
                    if (an.tag == .splat_expr or an.tag == .named_arg) break :blk Value.null;
                }
                const args = self.allocator.alloc(Value, arg_indices.len) catch break :blk Value.null;
                for (arg_indices, 0..) |arg_idx, i| args[i] = self.evalConstExpr(arg_idx);
                const nd = self.allocator.create(bytecode.NewDefault) catch {
                    self.allocator.free(args);
                    break :blk Value.null;
                };
                nd.* = .{ .class_name = class_name, .args = args };
                self.new_defaults.append(self.allocator, nd) catch {
                    self.allocator.free(args);
                    self.allocator.destroy(nd);
                    break :blk Value.null;
                };
                const sentinel = bytecode.encodeNewDefaultSentinel(self.allocator, nd) catch break :blk Value.null;
                self.string_allocs.append(self.allocator, sentinel) catch break :blk Value.null;
                break :blk .{ .string = Value.String.borrowed(sentinel) };
            },
            else => .null,
        };
    }

    // ==================================================================
    // name resolution
    // ==================================================================

    // the full name of a class, function or constant being declared: the
    // current namespace and the name, never an import
    pub fn declaredName(self: *Compiler, name: []const u8) []const u8 {
        if (self.namespace.len == 0) return name;
        const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, name }) catch return name;
        self.string_allocs.append(self.allocator, qualified) catch {
            self.allocator.free(qualified);
            return name;
        };
        return qualified;
    }

    pub fn resolveClassName(self: *Compiler, name: []const u8) []const u8 {
        if (name.len > 0 and name[0] == '\\') return name[1..];
        // self, parent and static are keywords, matched in any case
        if (std.ascii.eqlIgnoreCase(name, "self")) {
            if (self.current_class.len > 0 and !self.in_trait) return self.current_class;
            return "self";
        }
        if (std.ascii.eqlIgnoreCase(name, "parent")) {
            if (self.current_parent.len > 0 and !self.in_trait) return self.current_parent;
            return "parent";
        }
        if (std.ascii.eqlIgnoreCase(name, "static")) return "static";
        if (std.ascii.startsWithIgnoreCase(name, "namespace\\")) {
            const rest = name["namespace\\".len..];
            if (self.namespace.len == 0) return rest;
            const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, rest }) catch return name;
            self.string_allocs.append(self.allocator, qualified) catch return name;
            return qualified;
        }
        if (self.use_aliases.get(name)) |fqn| return fqn;
        // for multi-segment names like `Assert\NotBlank` look up just the first
        // segment in use_aliases. PHP applies the alias to that prefix then
        // appends the remainder verbatim
        if (std.mem.indexOfScalar(u8, name, '\\')) |slash_pos| {
            const head = name[0..slash_pos];
            const tail = name[slash_pos..]; // includes leading `\`
            if (self.use_aliases.get(head)) |fqn| {
                const qualified = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ fqn, tail }) catch return name;
                self.string_allocs.append(self.allocator, qualified) catch return name;
                return qualified;
            }
        }
        if (self.namespace.len == 0) return name;
        const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, name }) catch return name;
        self.string_allocs.append(self.allocator, qualified) catch return name;
        return qualified;
    }

    // zend_compile_namespace's and zend_verify_namespace's rules over the
    // file's statements: bracketed and unbracketed declarations don't mix
    // or nest, the first comes before any code but declare, and no code
    // stands outside bracketed ones
    fn checkNamespaceDecls(self: *Compiler, stmts: []const u32) Error!void {
        var has_bracketed = false;
        var in_namespace = false;
        var current = false;
        var code_before = false;
        for (stmts) |idx| {
            const node = self.ast.nodes[idx];
            if (node.tag != .namespace_decl) {
                // `;` alone is no statement to php
                const nop = node.tag == .block and self.ast.tokens[node.main_token].tag == .semicolon;
                if (nop) continue;
                // neither is __halt_compiler() (zend_compile_top_stmt)
                if (node.tag == .empty_stmt and std.ascii.eqlIgnoreCase(self.ast.tokenSlice(node.main_token), "__halt_compiler")) continue;
                if (node.tag != .declare_stmt) code_before = true;
                if (has_bracketed and !in_namespace) {
                    const at = if (node.main_token == 0 and node.tag == .expression_stmt) self.ast.nodes[node.data.lhs].main_token else node.main_token;
                    return self.fail(at, "No code may exist outside of namespace {}");
                }
                continue;
            }
            if (node.data.rhs == 2) {
                in_namespace = false;
                current = false;
                continue;
            }
            const with_bracket = node.data.rhs != 0;
            if (!has_bracketed) {
                if (current and with_bracket) return self.fail(node.main_token, "Cannot mix bracketed namespace declarations with unbracketed namespace declarations");
            } else if (!with_bracket) {
                return self.fail(node.main_token, "Cannot mix bracketed namespace declarations with unbracketed namespace declarations");
            } else if (current or in_namespace or node.data.rhs == 3) {
                return self.fail(node.main_token, "Namespace declarations cannot be nested");
            }
            const first = (!with_bracket and !current) or (with_bracket and !has_bracketed);
            if (first and code_before) return self.fail(node.main_token, "Namespace declaration statement has to be the very first statement or after any declare call in the script");
            const parts = self.ast.extraSlice(node.data.lhs);
            if (parts.len == 1 and std.ascii.eqlIgnoreCase(self.ast.tokenSlice(parts[0]), "namespace"))
                return self.failFmt(node.main_token, "Cannot use '{s}' as namespace name", .{self.ast.tokenSlice(parts[0])});
            current = parts.len > 0;
            in_namespace = true;
            if (with_bracket) has_bracketed = true;
        }
    }

    // zend_compile_use's checks, and the names zend_register_seen_symbol
    // records for them, over the file's top-level statements in order
    const ImportCheck = struct {
        compiler: *Compiler,
        namespace: []const u8 = "",
        // per kind: the lookup name (lowercase but for constants) to the
        // imported name
        imports: [3]std.StringHashMapUnmanaged([]const u8) = .{ .{}, .{}, .{} },
        // declared names: lowercase, a constant's last segment as written
        seen: std.StringHashMapUnmanaged(u8) = .{},
        owned: std.ArrayListUnmanaged([]u8) = .empty,

        const kind_bits = [3]u8{ 1, 2, 4 };
        const kind_words = [3][]const u8{ "", " function", " const" };

        fn deinit(self: *ImportCheck) void {
            const a = self.compiler.allocator;
            for (&self.imports) |*m| m.deinit(a);
            self.seen.deinit(a);
            for (self.owned.items) |o| a.free(o);
            self.owned.deinit(a);
        }

        fn key(self: *ImportCheck, name: []const u8, kind: usize) Error![]const u8 {
            const a = self.compiler.allocator;
            const out = try a.alloc(u8, name.len);
            try self.owned.append(a, out);
            const last = std.mem.lastIndexOfScalar(u8, name, '\\');
            for (name, 0..) |ch, i| {
                const keep_case = kind == 2 and (last == null or i > last.?);
                out[i] = if (keep_case) ch else std.ascii.toLower(ch);
            }
            return out;
        }

        fn qualified(self: *ImportCheck, name: []const u8, kind: usize) Error![]const u8 {
            if (self.namespace.len == 0) return self.key(name, kind);
            const a = self.compiler.allocator;
            const full = try std.fmt.allocPrint(a, "{s}\\{s}", .{ self.namespace, name });
            defer a.free(full);
            return self.key(full, kind);
        }

        fn declare(self: *ImportCheck, name: []const u8, kind: usize) Error!void {
            const k = try self.qualified(name, kind);
            const gop = try self.seen.getOrPut(self.compiler.allocator, k);
            if (!gop.found_existing) gop.value_ptr.* = 0;
            gop.value_ptr.* |= kind_bits[kind];
        }

        // `lo` is the last node before the statements: the parser makes a
        // statement's nodes after the one before it and the statement's own
        // node last, so (lo, idx) holds what a statement declares inside it
        fn walk(self: *ImportCheck, stmts: []const u32, lo: u32) Error!void {
            if (stack_grow.needed()) return stack_grow.call(walk, .{ self, stmts, lo }) orelse self.compiler.stackExhausted();
            const c = self.compiler;
            var prev = lo;
            for (stmts) |idx| {
                const node = c.ast.nodes[idx];
                defer prev = @max(prev, idx);
                if (node.tag != .namespace_decl and node.tag != .block and idx > prev + 1) try self.declareNested(prev + 1, idx);
                switch (node.tag) {
                    .namespace_decl => {
                        self.namespace = if (node.data.rhs == 2) "" else try c.buildQualifiedString(c.ast.extraSlice(node.data.lhs));
                        // zend_reset_import_tables forgets the names seen too
                        for (&self.imports) |*m| m.clearRetainingCapacity();
                        self.seen.clearRetainingCapacity();
                    },
                    .block => try self.walk(c.ast.extraSlice(node.data.lhs), prev),
                    .use_stmt => try self.use(node, 0),
                    .use_fn_stmt => try self.use(node, 1),
                    .use_const_stmt => try self.use(node, 2),
                    .class_decl, .interface_decl, .trait_decl, .enum_decl => {
                        const name = c.ast.tokenSlice(node.main_token);
                        if (class_names.isAnonymous(name)) continue;
                        const lc = try self.qualified(name, 0);
                        if (self.imports[0].get(try self.key(name, 0))) |imported| {
                            if (!std.ascii.eqlIgnoreCase(imported, lc)) {
                                const shown = if (self.namespace.len == 0) name else try std.fmt.allocPrint(c.allocator, "{s}\\{s}", .{ self.namespace, name });
                                if (self.namespace.len > 0) try c.string_allocs.append(c.allocator, @constCast(shown));
                                return c.failFmt(node.main_token, "Cannot redeclare class {s} (previously declared as local import)", .{shown});
                            }
                        }
                        try self.declare(name, 0);
                    },
                    .function_decl => try self.declare(c.ast.tokenSlice(node.main_token), 1),
                    .const_decl => try self.declare(c.ast.tokenSlice(node.main_token), 2),
                    else => {},
                }
            }
        }

        // functions and classes declared inside a statement (an `if`, a
        // function body) are seen by the time php compiles what follows it
        fn declareNested(self: *ImportCheck, from: u32, to: u32) Error!void {
            const c = self.compiler;
            var i = from;
            while (i < to) : (i += 1) {
                const n = c.ast.nodes[i];
                switch (n.tag) {
                    .function_decl => try self.declare(c.ast.tokenSlice(n.main_token), 1),
                    .class_decl, .interface_decl, .trait_decl, .enum_decl => {
                        const name = c.ast.tokenSlice(n.main_token);
                        if (!class_names.isAnonymous(name)) try self.declare(name, 0);
                    },
                    else => {},
                }
            }
        }

        fn use(self: *ImportCheck, node: Ast.Node, kind: usize) Error!void {
            const c = self.compiler;
            const parts = c.ast.extraSlice(node.data.lhs);
            const old_name = try c.buildQualifiedString(parts);
            const new_name = if (node.data.rhs != 0) c.ast.tokenSlice(node.data.rhs) else c.ast.tokenSlice(parts[parts.len - 1]);
            if (node.data.rhs == 0 and parts.len == 1 and self.namespace.len == 0)
                try c.warn(node.main_token, 2, "The use statement with non-compound name '{s}' has no effect", .{new_name});
            // zend_compile_use: aliases php reserves for future syntax
            if (std.mem.eql(u8, new_name, "_") or std.ascii.eqlIgnoreCase(new_name, "let") or std.ascii.eqlIgnoreCase(new_name, "is")) {
                switch (kind) {
                    0 => if (!@import("compiler_class.zig").isReservedClassName(new_name))
                        try c.warn(node.main_token, 8192, "Using \"{s}\" as a class name is deprecated", .{new_name}),
                    1 => if (!std.mem.eql(u8, new_name, "_"))
                        try c.warn(node.main_token, 8192, "Using \"{s}\" as a function name is deprecated since 8.6", .{new_name}),
                    else => try c.warn(node.main_token, 8192, "Using \"{s}\" as a constant name is deprecated since 8.6", .{new_name}),
                }
            }
            const lookup = try self.key(new_name, kind);
            const check = try self.qualified(new_name, kind);
            if (self.seen.get(check)) |bits| if (bits & kind_bits[kind] != 0 and !std.ascii.eqlIgnoreCase(old_name, check))
                return c.failFmt(node.main_token, "Cannot use{s} {s} as {s} because the name is already in use", .{ kind_words[kind], old_name, new_name });
            const gop = try self.imports[kind].getOrPut(c.allocator, lookup);
            if (gop.found_existing) return c.failFmt(node.main_token, "Cannot use{s} {s} as {s} because the name is already in use", .{ kind_words[kind], old_name, new_name });
            gop.value_ptr.* = old_name;
        }
    };

    // a `use` import's target by its alias, which php matches
    // case-insensitively
    pub fn classImport(self: *Compiler, alias: []const u8) ?[]const u8 {
        if (self.use_aliases.get(alias)) |fqn| return fqn;
        var it = self.use_aliases.iterator();
        while (it.next()) |e| if (std.ascii.eqlIgnoreCase(e.key_ptr.*, alias)) return e.value_ptr.*;
        return null;
    }

    // zend_resolve_non_class_name for a function or constant name written
    // with a backslash: fully qualified as written; `namespace\` names and
    // qualified ones are relative to the namespace, where the first segment
    // of a qualified one may name a class import
    // (`marker` is the parser's: 1 fully qualified, 2 `namespace\`)
    pub fn resolveQualifiedNonClassName(self: *Compiler, written: []const u8, marker: u32) Error![]const u8 {
        if (marker == 1) return written;
        if (written.len > 0 and written[0] == '\\') return written[1..];
        if (marker == 0) if (std.mem.indexOfScalar(u8, written, '\\')) |slash| {
            if (self.classImport(written[0..slash])) |fqn| {
                const q = try std.fmt.allocPrint(self.allocator, "{s}{s}", .{ fqn, written[slash..] });
                try self.string_allocs.append(self.allocator, q);
                return q;
            }
        };
        if (self.namespace.len == 0) return written;
        const q = try std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, written });
        try self.string_allocs.append(self.allocator, q);
        return q;
    }

    // a namespaced constant read that must not fall back to the global
    // constant of its last segment (a qualified or imported name; php's
    // FETCH_CONSTANT without IS_CONSTANT_UNQUALIFIED_IN_NAMESPACE) carries a
    // leading backslash, which the vm strips
    pub fn exactConstantName(self: *Compiler, name: []const u8) Error![]const u8 {
        if (name.len == 0 or name[0] == '\\' or std.mem.indexOfScalar(u8, name, '\\') == null) return name;
        const marked = try std.fmt.allocPrint(self.allocator, "\\{s}", .{name});
        try self.string_allocs.append(self.allocator, marked);
        return marked;
    }

    pub fn resolveFunctionName(self: *Compiler, name: []const u8) []const u8 {
        if (name.len > 0 and name[0] == '\\') return name[1..];
        if (self.use_fn_aliases.get(name)) |fqn| return fqn;
        if (self.namespace.len == 0) return name;
        const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, name }) catch return name;
        self.string_allocs.append(self.allocator, qualified) catch return name;
        return qualified;
    }

    // the name a call op carries: only an unqualified name that no `use
    // function` imports falls back to the global function (php's
    // INIT_NS_FCALL_BY_NAME); any other namespaced name is marked with a
    // leading backslash, which the vm reads as "no fallback" and strips
    pub fn callTargetName(self: *Compiler, unqualified: ?[]const u8, resolved: []const u8) Error![]const u8 {
        if (std.mem.indexOfScalar(u8, resolved, '\\') == null) return resolved;
        if (unqualified) |raw| {
            if (raw.len > 0 and raw[0] != '\\' and self.use_fn_aliases.get(raw) == null) return resolved;
        }
        const marked = try std.fmt.allocPrint(self.allocator, "\\{s}", .{resolved});
        try self.string_allocs.append(self.allocator, marked);
        return marked;
    }

    pub fn buildQualifiedString(self: *Compiler, parts: []const u32) Error![]const u8 {
        if (parts.len == 1) return self.ast.tokenSlice(parts[0]);
        var buf = std.ArrayListUnmanaged(u8).empty;
        defer buf.deinit(self.allocator);
        for (parts, 0..) |tok_idx, i| {
            if (i > 0) try buf.append(self.allocator, '\\');
            try buf.appendSlice(self.allocator, self.ast.tokenSlice(tok_idx));
        }
        const owned = try self.allocator.dupe(u8, buf.items);
        try self.string_allocs.append(self.allocator, owned);
        return owned;
    }

    pub fn propName(self: *Compiler, node: Ast.Node) []const u8 {
        const prop_node = self.ast.nodes[node.data.rhs];
        var name = self.ast.tokenSlice(prop_node.main_token);
        if (name.len > 0 and name[0] == '$') name = name[1..];
        return name;
    }

    pub fn isDynamicProp(self: *Compiler, node: Ast.Node) bool {
        if (node.main_token == 0) return true;
        const prop_node = self.ast.nodes[node.data.rhs];
        return self.ast.tokens[prop_node.main_token].tag == .variable;
    }

    // ==================================================================
    // loop helpers
    // ==================================================================

    pub fn patchBreaks(self: *Compiler, prev_breaks: *std.ArrayListUnmanaged(LoopJump)) Error!void {
        for (self.break_jumps.items) |bj| {
            if (bj.depth < self.loop_depth) {
                try prev_breaks.append(self.allocator, bj);
            } else {
                try self.patchJump(bj.offset);
            }
        }
        self.break_jumps.deinit(self.allocator);
    }

    pub fn patchBreaksTo(self: *Compiler, prev_breaks: *std.ArrayListUnmanaged(LoopJump), target: usize) Error!void {
        for (self.break_jumps.items) |bj| {
            if (bj.depth < self.loop_depth) {
                try prev_breaks.append(self.allocator, bj);
            } else {
                try self.patchJumpTo(bj.offset, target);
            }
        }
        self.break_jumps.deinit(self.allocator);
    }

    pub fn patchContinues(self: *Compiler, prev_continues: *std.ArrayListUnmanaged(LoopJump)) Error!void {
        for (self.continue_jumps.items) |cj| {
            if (cj.depth < self.loop_depth) {
                try prev_continues.append(self.allocator, cj);
            } else {
                try self.patchJump(cj.offset);
            }
        }
        self.continue_jumps.deinit(self.allocator);
    }

    // ==================================================================
    // slot management
    // ==================================================================

    pub fn isSuperglobal(name: []const u8) bool {
        for ([_][]const u8{ "$_SERVER", "$_GET", "$_POST", "$_FILES", "$_COOKIE", "$_SESSION", "$_ENV", "$_REQUEST", "$GLOBALS" }) |candidate| {
            if (std.mem.eql(u8, name, candidate)) return true;
        }
        return false;
    }

    pub fn getOrCreateSlot(self: *Compiler, name: []const u8) u16 {
        if (self.local_slots.get(name)) |slot| return slot;
        const slot = self.next_slot;
        // slot operands are u16 and 0xffff means none (arg_unpack): past
        // that the function fails to compile rather than share a slot
        if (slot >= max_slots) {
            if (self.late_error == null) self.late_error = self.fail(self.tokenAtOffset(self.current_source_offset), "Function body too large to compile: it uses too many distinct variables; split it into smaller functions");
            return 0;
        }
        self.local_slots.put(self.allocator, name, slot) catch |err| {
            if (self.late_error == null) self.late_error = err;
            return 0;
        };
        self.next_slot += 1;
        return slot;
    }

    pub const max_slots: u16 = 0xffff;

    const temp_slot_prefix = "\x00temp";

    // a slot for a value the compiled code keeps between instructions (a
    // switch or match subject). it has no variable name, so nothing that lists
    // variables sees it. keyed by the token it belongs to: a temp is dead once
    // its statement moves on, so only one nested in its own operands could
    // otherwise share it
    pub fn tempSlot(self: *Compiler, token: u32) Error!u16 {
        const key = try std.fmt.allocPrint(self.allocator, temp_slot_prefix ++ "{d}", .{token});
        try self.string_allocs.append(self.allocator, key);
        return self.getOrCreateSlot(key);
    }

    pub fn inFunctionScope(self: *Compiler) bool {
        return self.scope_depth > 0;
    }

    // compile-time bookkeeping this compiler owns. the use_* alias maps are
    // shared by value with sub-compilers, so only the root releases them
    pub fn deinitScratch(self: *Compiler) void {
        const a = self.allocator;
        self.plain_read_links.deinit(a);
        self.type_warned.deinit(a);
        self.break_jumps.deinit(a);
        self.continue_jumps.deinit(a);
        self.foreach_holders.deinit(a);
        for (self.pending_gotos.items) |pg| {
            a.free(pg.scopes);
            a.free(pg.jumps);
        }
        self.pending_gotos.deinit(a);
        var ls_it = self.label_scopes.valueIterator();
        while (ls_it.next()) |v| a.free(v.*);
        self.label_scopes.deinit(a);
        var le_it = self.label_entries.valueIterator();
        while (le_it.next()) |v| a.free(v.*);
        self.label_entries.deinit(a);
        var hp_it = self.handler_patches.valueIterator();
        while (hp_it.next()) |v| v.deinit(a);
        self.handler_patches.deinit(a);
        self.jump_scopes.deinit(a);
        self.warned_once.deinit(a);
        self.finally_compiled.deinit(a);
        self.labels.deinit(a);
        self.label_sites.deinit(a);
        self.local_slots.deinit(a);
        if (self.globals_dim_tokens) |*set| set.deinit(a);
        self.hoisted_nodes.deinit(a);
        self.early_bind_nodes.deinit(a);
        self.hoisted_names.deinit(a);
        self.php_bound_names.deinit(a);
        var it = self.trait_properties.valueIterator();
        while (it.next()) |v| a.free(v.*);
        self.trait_properties.deinit(a);
        self.trait_property_owner.deinit(a);
        // statics of top-level code (a script, an include, eval): only a
        // function's are taken into its ObjFunction
        for (self.static_vars.items) |sv| freeDefaultValue(a, sv.initial);
        self.static_vars.deinit(a);
    }

    // hands everything a CompileResult owns to the caller and leaves this
    // compiler owning nothing of it
    pub fn takeOutput(self: *Compiler) CompileResult {
        const out = CompileResult{
            .chunk = self.chunk,
            .functions = self.functions,
            .string_allocs = self.string_allocs,
            .allocator = self.allocator,
            .type_hints = self.type_hints,
            .function_attrs = self.function_attrs,
            .new_defaults = self.new_defaults,
            .deferred_exprs = self.deferred_exprs,
            .warnings = self.warnings,
        };
        self.chunk = .{};
        self.functions = .empty;
        self.string_allocs = .empty;
        self.type_hints = .empty;
        self.function_attrs = .empty;
        self.new_defaults = .empty;
        self.deferred_exprs = .empty;
        self.warnings = .empty;
        return out;
    }

    // a `static $x = expr;` the function declares: php lists it from the start,
    // with expr's value when it is a constant expression
    pub fn noteStaticVar(self: *Compiler, name: []const u8, init_node: u32, token: u32) Error!void {
        for (self.lexical_uses) |use_node| {
            if (std.mem.eql(u8, self.ast.tokenSlice(self.ast.nodes[use_node].main_token), name))
                return self.failFmt(token, "Duplicate declaration of static variable {s}", .{name});
        }
        for (self.static_vars.items, 0..) |sv, i| if (std.mem.eql(u8, sv.name, name)) {
            if (i < self.static_var_tokens.len and self.static_var_tokens[i] != token)
                return self.failFmt(token, "Duplicate declaration of static variable {s}", .{name});
            return;
        };
        // `new` is no constant php evaluates while compiling: the variable
        // is null until its declaration runs
        const initial: Value = if (init_node != 0 and self.ast.nodes[init_node].tag != .new_expr) self.evalConstExpr(init_node) else .null;
        const index = self.static_vars.items.len;
        self.static_vars.append(self.allocator, .{ .name = name, .initial = initial }) catch return error.CompileError;
        if (index < self.static_var_tokens.len) self.static_var_tokens[index] = token;
    }

    pub fn takeStaticVars(self: *Compiler) Error![]const bytecode.StaticVar {
        return self.static_vars.toOwnedSlice(self.allocator) catch error.CompileError;
    }

    pub fn takeChunk(self: *Compiler) Chunk {
        const chunk = self.chunk;
        self.chunk = .{};
        return chunk;
    }

    pub fn discardOutput(self: *Compiler) void {
        var out = self.takeOutput();
        out.deinit();
    }

    // a sub-compiler that failed: the warnings it raised before the fatal
    // were raised in php by then, so they reach the diagnostic too
    pub fn keepWarningsOf(self: *Compiler, sub: *const Compiler) void {
        for (sub.warnings.items) |w| {
            self.warnings.ensureUnusedCapacity(self.allocator, 1) catch return;
            self.string_allocs.ensureUnusedCapacity(self.allocator, 1) catch return;
            const message = self.allocator.dupe(u8, w.message) catch return;
            self.string_allocs.appendAssumeCapacity(message);
            var kept = w;
            kept.message = message;
            self.warnings.appendAssumeCapacity(kept);
        }
    }

    // moves a finished sub-compiler's output into this one. capacity is
    // reserved up front so the move either happens whole or not at all
    pub fn adopt(self: *Compiler, sub: *Compiler) Error!void {
        const a = self.allocator;
        try self.functions.ensureUnusedCapacity(a, sub.functions.items.len);
        try self.string_allocs.ensureUnusedCapacity(a, sub.string_allocs.items.len);
        try self.type_hints.ensureUnusedCapacity(a, sub.type_hints.items.len);
        try self.function_attrs.ensureUnusedCapacity(a, sub.function_attrs.items.len);
        try self.new_defaults.ensureUnusedCapacity(a, sub.new_defaults.items.len);
        try self.deferred_exprs.ensureUnusedCapacity(a, sub.deferred_exprs.items.len);
        try self.warnings.ensureUnusedCapacity(a, sub.warnings.items.len);
        var out = sub.takeOutput();
        self.functions.appendSliceAssumeCapacity(out.functions.items);
        self.string_allocs.appendSliceAssumeCapacity(out.string_allocs.items);
        self.type_hints.appendSliceAssumeCapacity(out.type_hints.items);
        self.function_attrs.appendSliceAssumeCapacity(out.function_attrs.items);
        self.new_defaults.appendSliceAssumeCapacity(out.new_defaults.items);
        self.deferred_exprs.appendSliceAssumeCapacity(out.deferred_exprs.items);
        self.warnings.appendSliceAssumeCapacity(out.warnings.items);
        out.chunk.deinit(a);
        out.functions.deinit(a);
        out.string_allocs.deinit(a);
        out.type_hints.deinit(a);
        out.function_attrs.deinit(a);
        out.new_defaults.deinit(a);
        out.deferred_exprs.deinit(a);
        out.warnings.deinit(a);
    }

    pub fn patchGotos(self: *Compiler) error{CompileError}!void {
        // a goto is patched when its label compiles, so one still pending
        // names a label that never did
        if (self.pending_gotos.items.len > 0) {
            const pg = self.pending_gotos.items[0];
            // a label inside a finally body is out of reach once that body is compiled
            if (self.label_scopes.get(pg.label)) |to| try self.checkGoto(pg.token, pg.scopes, to);
            return self.failFmt(pg.token, "'goto' to undefined label '{s}'", .{pg.label});
        }
    }

    pub fn buildSlotNames(self: *Compiler) Error![]const []const u8 {
        if (self.late_error) |err| return err;
        // every distance is patched by now
        self.chunk.far_forms.clearAndFree(self.allocator);
        if (self.next_slot == 0) return &.{};
        const names = try self.allocator.alloc([]const u8, self.next_slot);
        @memset(names, "");
        var it = self.local_slots.iterator();
        while (it.next()) |entry| {
            const name = entry.key_ptr.*;
            if (std.mem.startsWith(u8, name, temp_slot_prefix)) continue;
            names[entry.value_ptr.*] = name;
        }
        return names;
    }

    // ==================================================================
    // variable emit helpers
    // ==================================================================

    // for an arrow sub-compiler: is `name` bound in some enclosing scope, so
    // the arrow may capture it? walks the arrow_parent chain and forces every
    // intermediate arrow to register a slot so the capture chains through
    // (handles `fn() => fn() => $x`)
    fn resolveArrowCapture(self: *Compiler, name: []const u8) bool {
        if (stack_grow.needed()) return stack_grow.call(resolveArrowCapture, .{ self, name }) orelse false;
        const parent = self.arrow_parent orelse return false;
        if (parent.local_slots.contains(name)) return true;
        if (parent.arrow_parent != null) {
            if (!resolveArrowCapture(parent, name)) return false;
            _ = parent.getOrCreateSlot(name);
            return true;
        }
        // php binds every variable the body names that the enclosing scope
        // has when the arrow is made (zend_compile_implicit_binds), so one
        // the parent knows only by name (global, static, a reference
        // binding) is captured too; the parent's slot mirrors it
        _ = parent.getOrCreateSlot(name);
        return true;
    }

    // resolve `name` to a local slot, lazily capturing it into an arrow
    // function when it is a variable used from the enclosing scope. returns
    // null when the name is not (and cannot become) a captured local
    pub fn arrowCaptureSlot(self: *Compiler, name: []const u8) ?u16 {
        if (isSuperglobal(name)) return null;
        if (self.arrow_parent == null) return null;
        if (name.len == 0 or name[0] != '$') return null;
        if (!self.resolveArrowCapture(name)) return null;
        return self.getOrCreateSlot(name);
    }

    pub const LiveIterable = union(enum) { node: u32, temp: Holder };
    // the hidden variable a by-reference foreach keeps its iterable in, and
    // the variable it is a reference to when the loop iterates one
    pub const Holder = struct { name: []const u8, variable: ?[]const u8 = null };

    // drops a loop's hidden variable, as php's FE_FREE frees the iterable
    pub fn emitHolderRelease(self: *Compiler, holder: Holder) Error!void {
        const name = try self.addConstant(.{ .string = Value.String.borrowed(holder.name) });
        if (holder.variable) |variable| {
            try self.emitOp(.foreach_release);
            try self.emitU16(name);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(variable) }));
        } else {
            try self.emitOp(.unset_var);
            try self.emitU16(name);
        }
    }

    // reads the variable a live by-reference foreach iterates, quietly
    pub fn emitLiveIterable(self: *Compiler, src: LiveIterable) Error!void {
        const saved = self.quiet_reads;
        self.quiet_reads = true;
        defer self.quiet_reads = saved;
        switch (src) {
            .node => |n| try self.compileNode(n),
            .temp => |t| try self.emitGetVar(t.name),
        }
    }


    // ends the foreach at loop level d early (break, continue N, return)
    pub fn emitForeachEnd(self: *Compiler, d: usize) Error!void {
        if (self.loop_foreach_live[d]) |src| {
            try self.emitLiveIterable(src);
            try self.emitOp(.iter_live_end);
        }
        try self.emitOp(if (self.loop_foreach_close[d]) .iter_end_close else .iter_end);
        // a return or break frees the hidden variable holding a by-reference
        // loop's iterable with the loop, as php's FE_FREE does
        if (self.loop_foreach_live[d]) |src| if (src == .temp) try self.emitHolderRelease(src.temp);
    }

    pub fn emitGetVar(self: *Compiler, name: []const u8) Error!void {
        const get_local: OpCode = if (self.quiet_reads) .get_local_quiet else .get_local;
        const get_var: OpCode = if (self.quiet_reads and name.len > 0 and name[0] == '$') .get_var_quiet else .get_var;
        if (isSuperglobal(name)) {
            try self.emitOp(get_var);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(name) }));
            return;
        }
        if (self.local_slots.get(name)) |slot| {
            try self.emitOp(get_local);
            try self.emitU16(slot);
            return;
        }
        if (self.arrowCaptureSlot(name)) |slot| {
            try self.emitOp(get_local);
            try self.emitU16(slot);
            return;
        }
        if (!self.inFunctionScope() and name.len > 0 and name[0] == '$') {
            const slot = self.getOrCreateSlot(name);
            try self.emitOp(get_local);
            try self.emitU16(slot);
            return;
        }
        // non-$ name: may be a namespaced constant aliased by `use const`
        const resolved = if (!self.const_name_resolved and (name.len == 0 or name[0] != '$')) (self.use_const_aliases.get(name) orelse name) else name;
        const idx = try self.addConstant(.{ .string = Value.String.borrowed(resolved) });
        try self.emitOp(get_var);
        try self.emitU16(idx);
    }

    pub fn emitSetVar(self: *Compiler, name: []const u8) Error!void {
        if (std.mem.eql(u8, name, "$http_response_header")) {
            self.http_response_header_assigned = true;
            self.http_response_header_read = true;
        }
        if (isSuperglobal(name)) {
            try self.emitOp(.set_var);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(name) }));
            return;
        }
        if (self.inFunctionScope() or (name.len > 0 and name[0] == '$')) {
            const slot = self.getOrCreateSlot(name);
            try self.emitOp(.set_local);
            try self.emitU16(slot);
            return;
        }
        const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
        try self.emitOp(.set_var);
        try self.emitU16(idx);
    }

    // ref-return helper: if the return expression is a shape that can yield
    // a reference (array elem, prop access, plain variable), emit a
    // make_var_*_ref into a synthetic `__ret_ref` name, then return_ref.
    // returns true if it handled the return (caller does not need to emit
    // return_val), false to fall back to the regular value-return path
    // a call's result, which is a reference when the callee returned one
    // (php's ZEND_RETURNS_FUNCTION); 0 is no expression
    fn isCallLike(self: *Compiler, expr_idx: u32) bool {
        if (expr_idx == 0) return false;
        var target = expr_idx;
        while (self.ast.nodes[target].tag == .grouped_expr) target = self.ast.nodes[target].data.lhs;
        return switch (self.ast.nodes[target].tag) {
            .call, .method_call, .static_call, .dynamic_static_call, .nullsafe_method_call, .pipe_expr => true,
            else => false,
        };
    }

    // zend_compile_break_continue's checks: the operand is a positive
    // integer literal, and that many loops or switches enclose the
    // statement; continue aimed at a switch warns. the number of levels
    pub fn breakContinueLevel(self: *Compiler, node: Ast.Node, comptime word: []const u8) Error!u32 {
        const tok = node.main_token;
        const depth: i64 = switch (node.data.rhs) {
            0 => 1,
            1 => switch (parsePhpIntLiteral(self.ast.tokenSlice(tok + 1))) {
                .int => |i| i,
                else => -1,
            },
            2 => -1,
            else => return self.fail(tok, "'" ++ word ++ "' operator with non-integer operand is no longer supported"),
        };
        if (depth < 1) return self.fail(tok, "'" ++ word ++ "' operator accepts only positive integers");
        if (self.loop_depth == 0) return self.fail(tok, "'" ++ word ++ "' not in the 'loop' or 'switch' context");
        if (depth > self.loop_depth) return self.failFmt(tok, "Cannot '" ++ word ++ "' {d} level{s}", .{ depth, if (depth == 1) "" else "s" });
        const level: u32 = @intCast(depth);
        const target = self.loop_depth - level;
        // zend_check_finally_breakout: the loop left must be inside the
        // finally block the jump is in, if any
        var si = self.jump_scopes.items.len;
        while (si > 0) {
            si -= 1;
            const scope = self.jump_scopes.items[si];
            if (scope.kind == .loop and scope.loop == target) break;
            if (scope.kind == .finally_body and scope.owner == null) return self.fail(tok, "jump out of a finally block is disallowed");
        }
        if (comptime std.mem.eql(u8, word, "continue")) if (target < 32 and self.loop_is_switch[target]) {
            const outermost = target == 0;
            if (level == 1) {
                if (outermost) {
                    try self.warn(tok, 2, "\"continue\" targeting switch is equivalent to \"break\"", .{});
                } else try self.warn(tok, 2, "\"continue\" targeting switch is equivalent to \"break\". Did you mean to use \"continue {d}\"?", .{level + 1});
            } else if (outermost) {
                try self.warn(tok, 2, "\"continue {d}\" targeting switch is equivalent to \"break {d}\"", .{ level, level });
            } else try self.warn(tok, 2, "\"continue {d}\" targeting switch is equivalent to \"break {d}\". Did you mean to use \"continue {d}\"?", .{ level, level, level + 1 });
        };
        return level;
    }

    pub fn tryCompileRefReturn(self: *Compiler, expr_idx: u32) Error!bool {
        if (!try self.tryBindRefReturn(expr_idx)) return false;
        try self.emitOp(.return_ref);
        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed("$__ret_ref") }));
        return true;
    }

    // binds $__ret_ref to what a by-reference return returns, false when
    // the expression is no reference source
    fn tryBindRefReturn(self: *Compiler, expr_idx: u32) Error!bool {
        // php's tree has no node for parentheses: `return ($a);` returns $a
        var target = expr_idx;
        while (self.ast.nodes[target].tag == .grouped_expr) target = self.ast.nodes[target].data.lhs;
        const name = try self.addConstant(.{ .string = Value.String.borrowed("$__ret_ref") });
        return compiler_expr.compileReferenceBinding(self, target, name);
    }

    // superinstruction: $local_dst op= $local_src as a statement (no stack effect)
    pub fn tryCompileLocalAssignSuper(self: *Compiler, expr_idx: u32) Error!bool {
        const expr = self.ast.nodes[expr_idx];
        if (expr.tag != .assign) return false;
        const op_tag = self.ast.tokens[expr.main_token].tag;
        const super_op: OpCode = switch (op_tag) {
            .plus_equal => .add_local_to_local,
            .minus_equal => .sub_local_to_local,
            .star_equal => .mul_local_to_local,
            else => return false,
        };
        const target = self.ast.nodes[expr.data.lhs];
        if (target.tag != .variable and target.tag != .identifier) return false;
        const rhs = self.ast.nodes[expr.data.rhs];
        if (rhs.tag != .variable and rhs.tag != .identifier) return false;
        const dst_name = self.ast.tokenSlice(target.main_token);
        const src_name = self.ast.tokenSlice(rhs.main_token);
        const dst_slot = self.local_slots.get(dst_name) orelse return false;
        const src_slot = self.local_slots.get(src_name) orelse return false;
        try self.emitOp(super_op);
        try self.emitU16(src_slot);
        try self.emitU16(dst_slot);
        return true;
    }

    // ==================================================================
    // bytecode emit helpers
    // ==================================================================

    pub fn emitOp(self: *Compiler, op: OpCode) Error!void {
        const code: u16 = @backingInt(op);
        try self.chunk.write(self.allocator, @truncate(code), self.current_source_offset);
        try self.chunk.write(self.allocator, @truncate(code >> 8), self.current_source_offset);
    }

    pub fn emitByte(self: *Compiler, byte: u8) Error!void {
        try self.chunk.write(self.allocator, byte, self.current_source_offset);
    }

    pub fn emitU16(self: *Compiler, val: u16) Error!void {
        try self.emitByte(@intCast(val >> 8));
        try self.emitByte(@intCast(val & 0xff));
    }

    // a declaration's count operand: u16, and a compile error past it
    // rather than a count that wraps
    pub fn emitCount(self: *Compiler, n: usize) Error!void {
        if (n > std.math.maxInt(u16)) return self.fail(self.tokenAtOffset(self.current_source_offset), "Declaration too large to compile; split it into smaller declarations");
        try self.emitU16(@intCast(n));
    }

    pub fn emitU32(self: *Compiler, val: u32) Error!void {
        try self.emitByte(@intCast((val >> 24) & 0xff));
        try self.emitByte(@intCast((val >> 16) & 0xff));
        try self.emitByte(@intCast((val >> 8) & 0xff));
        try self.emitByte(@intCast(val & 0xff));
    }

    pub fn emitConstant(self: *Compiler, idx: u16) Error!void {
        try self.emitOp(.constant);
        try self.emitU16(idx);
    }

    // push a literal: constant_w once the pool is past what u16 reaches
    pub fn emitLiteral(self: *Compiler, value: Value) Error!void {
        const idx = self.chunk.addLiteral(self.allocator, value) catch |err| return self.poolFull(err);
        if (idx <= std.math.maxInt(u16)) return self.emitConstant(@intCast(idx));
        try self.emitOp(.constant_w);
        try self.emitU32(idx);
    }

    pub fn emitJump(self: *Compiler, op: OpCode) Error!usize {
        try self.noteFarForm(op);
        try self.emitOp(op);
        try self.emitU16(0xffff);
        return self.chunk.offset() - 2;
    }

    pub fn patchJump(self: *Compiler, offset: usize) Error!void {
        return try self.patchJumpTo(offset, self.chunk.offset());
    }

    // patchJump for a defer, which can't fail
    pub fn patchJumpLate(self: *Compiler, offset: usize) void {
        self.patchJump(offset) catch |err| {
            if (self.late_error == null) self.late_error = err;
        };
    }

    pub fn patchJumpTo(self: *Compiler, offset: usize, target: usize) Error!void {
        return self.setDistance(offset, target -| offset -| 2);
    }

    pub fn emitLoop(self: *Compiler, loop_start_val: usize) Error!void {
        try self.noteFarForm(.jump_back);
        try self.emitOp(.jump_back);
        const field = self.chunk.offset();
        try self.emitU16(0);
        try self.setDistance(field, field + 2 - loop_start_val);
    }

    // the instruction about to be emitted takes its far form should its
    // distance not fit (Chunk.setDistance)
    pub fn noteFarForm(self: *Compiler, op: OpCode) Error!void {
        if (op.farForm() != null) try self.chunk.noteFarForm(self.allocator, self.chunk.offset());
    }

    // a distance operand: past what u16 holds it goes to the chunk's far table
    pub fn setDistance(self: *Compiler, field: usize, dist: usize) Error!void {
        self.chunk.setDistance(self.allocator, field, dist) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooFar => self.fail(self.tokenAtOffset(self.current_source_offset), "Function body too large to compile; split it into smaller functions"),
        };
    }

    pub fn addConstant(self: *Compiler, value: Value) Error!u16 {
        return self.chunk.addConstant(self.allocator, value) catch |err| self.poolFull(err);
    }

    // php has no such limit; zphp refuses to compile rather than wrap an index
    fn poolFull(self: *Compiler, err: error{ OutOfMemory, TooManyConstants }) Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.TooManyConstants => self.fail(self.tokenAtOffset(self.current_source_offset), "Function body too large to compile: it names too many distinct functions, classes, methods, properties and constants; split it into smaller functions"),
        };
    }

    // ==================================================================
    // number parsing
    // ==================================================================

    pub fn parsePhpInt(s: []const u8) i64 {
        return switch (parsePhpIntLiteral(s)) {
            .int => |i| i,
            .float => |f| @intFromFloat(f),
            else => 0,
        };
    }

    // parse an integer literal, promoting to float when it overflows i64 -
    // PHP's behavior for 9223372036854775808, 0xFFFFFFFFFFFFFFFFF, etc.
    pub fn parsePhpIntLiteral(s: []const u8) Value {
        if (s.len == 0) return .{ .int = 0 };
        var buf: [4096]u8 = undefined;
        var len: usize = 0;
        for (s) |c| {
            if (c != '_' and len < buf.len) {
                buf[len] = c;
                len += 1;
            }
        }
        const clean = buf[0..len];
        if (clean.len > 2 and clean[0] == '0') {
            switch (clean[1]) {
                'x', 'X' => return parseRadixLiteral(clean[2..], 16),
                'b', 'B' => return parseRadixLiteral(clean[2..], 2),
                'o', 'O' => return parseRadixLiteral(clean[2..], 8),
                '0'...'7' => return parseRadixLiteral(clean[1..], 8),
                else => {},
            }
        }
        if (std.fmt.parseInt(i64, clean, 10)) |v| {
            return .{ .int = v };
        } else |_| {
            // decimal literal too large for i64 -> float
            return .{ .float = std.fmt.parseFloat(f64, clean) catch 0.0 };
        }
    }

    fn parseRadixLiteral(digits: []const u8, radix: u8) Value {
        if (std.fmt.parseInt(i64, digits, radix)) |v| {
            return .{ .int = v };
        } else |_| {}
        // an overflowing non-decimal literal is a float, built digit by digit
        // in a double as php's zend_hex_strtod, zend_oct_strtod and
        // zend_bin_strtod do (a long one reaches INF). the octal and binary
        // ones add the digit's character and then take '0' away, which rounds
        // differently from adding the digit
        var value: f64 = 0;
        const r: f64 = @floatFromInt(radix);
        for (digits) |d| {
            if (radix == 16) {
                const dv: f64 = switch (d) {
                    '0'...'9' => @floatFromInt(d - '0'),
                    'a'...'f' => @floatFromInt(d - 'a' + 10),
                    'A'...'F' => @floatFromInt(d - 'A' + 10),
                    else => return .{ .int = 0 },
                };
                value = value * r + dv;
            } else {
                if (d < '0' or d >= '0' + radix) return .{ .int = 0 };
                value = (value * r + @as(f64, @floatFromInt(d))) - @as(f64, '0');
            }
        }
        return .{ .float = value };
    }

    pub fn parsePhpFloat(s: []const u8) f64 {
        var buf: [64]u8 = undefined;
        var len: usize = 0;
        for (s) |c| {
            if (c != '_' and len < buf.len) {
                buf[len] = c;
                len += 1;
            }
        }
        return std.fmt.parseFloat(f64, buf[0..len]) catch 0.0;
    }
};
