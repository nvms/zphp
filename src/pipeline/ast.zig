const std = @import("std");
const line_index = @import("line_index.zig");
const memory = @import("../runtime/memory.zig");
const Token = @import("token.zig").Token;

pub const AttrRange = struct {
    target_tok: u32,
    start: u32,
    end: u32,
    // extra list of triples, one per attribute: the first and one past the
    // last token of its name, then the extra list of its argument nodes
    // (no_args without parentheses)
    items: u32 = 0,

    pub const no_args = std.math.maxInt(u32);
};

// a class_property_hooks node's extra data: default, get body, set body,
// set parameter token, get flags, set flags, set type start and end, then
// the hooks as written (four u32 each: name token, the flags below, the
// parameter list or no_params, the first modifier besides final and
// abstract, 0 for none)
pub const PropertyHooks = struct {
    pub const hook_final: u32 = 1;
    pub const hook_abstract: u32 = 2;
    pub const hook_ref: u32 = 4;
    pub const hook_bodyless: u32 = 8;
    pub const no_hook_params: u32 = std.math.maxInt(u32);
    // property bits beside the vm's flag byte: declared abstract, and static
    // with hooks
    pub const prop_abstract: u32 = 1 << 8;
    pub const prop_static_hooked: u32 = 1 << 9;
    // the hooked property a promoted constructor parameter declares
    pub const prop_promoted: u32 = 1 << 10;
};

pub const Ast = struct {
    // a string_literal node's rhs when its lhs lists its interpolation parts
    pub const interpolated: u32 = 1;
    // an interp_dollar_brace node's rhs bit for "${expr}"
    pub const dollar_brace_expr: u32 = 1 << 31;

    source: []const u8,
    tokens: []const Token,
    nodes: []const Node,
    extra_data: []const u32,
    errors: []const Error,
    attr_ranges: []const AttrRange = &.{},
    // the `;` tokens that end a case or default label, which php's grammar
    // deprecates
    case_semicolons: []const u32 = &.{},
    // the constant arrays that name a property (`$o->{[]}`), sorted: php
    // turns them into the string "Array" while compiling (zend_compile_prop)
    const_array_prop_names: []const u32 = &.{},
    // where the source's lines start (line_index.build, allocated outside
    // memory_get_usage, as php has no such table); empty means count
    line_starts: []const u32 = &.{},
    allocator: std.mem.Allocator,
    halt_offset: ?u32 = null,
    // the first error php's compiler raises for code the grammar accepts
    // but the parser already sees is wrong (modifiers, interface members):
    // a compile-time fatal, raised before anything compiles
    compile_error: ?CompileErrorNote = null,

    pub const CompileErrorNote = struct {
        token: u32,
        text: [256]u8 = undefined,
        len: usize = 0,
        // raised by php's parser itself (a modifier list): no stack trace
        trace: bool = true,
        // the `new` token of the anonymous class the message names as
        // "class@anonymous", whose full name only the compiler knows; 0 when none
        anon_tok: u32 = 0,

        pub fn message(self: *const CompileErrorNote) []const u8 {
            return self.text[0..self.len];
        }
    };

    pub fn isConstArrayPropName(self: *const Ast, idx: u32) bool {
        if (self.const_array_prop_names.len == 0) return false;
        return std.sort.binarySearch(u32, self.const_array_prop_names, idx, orderU32) != null;
    }

    fn orderU32(key: u32, item: u32) std.math.Order {
        return std.math.order(key, item);
    }

    pub fn deinit(self: *Ast) void {
        self.allocator.free(self.tokens);
        self.allocator.free(self.nodes);
        self.allocator.free(self.extra_data);
        self.allocator.free(self.errors);
        if (self.attr_ranges.len > 0) self.allocator.free(self.attr_ranges);
        if (self.case_semicolons.len > 0) self.allocator.free(self.case_semicolons);
        if (self.const_array_prop_names.len > 0) self.allocator.free(self.const_array_prop_names);
        if (self.line_starts.len > 0) memory.root(self.allocator).free(self.line_starts);
    }

    // the 1-based line a source offset falls on
    pub fn lineOf(self: *const Ast, offset: u32) u32 {
        return line_index.lineIn(self.line_starts, self.source, offset);
    }

    pub fn tokenSlice(self: *const Ast, index: u32) []const u8 {
        return self.tokens[index].lexeme(self.source);
    }

    pub fn extraSlice(self: *const Ast, index: u32) []const u32 {
        const count = self.extra_data[index];
        return self.extra_data[index + 1 .. index + 1 + count];
    }

    pub const Node = struct {
        tag: Tag,
        main_token: u32,
        data: Data,

        pub const Data = struct {
            lhs: u32 = 0,
            rhs: u32 = 0,
        };

        pub const Tag = enum(u8) {
            // root node: lhs = extra index -> {count, stmt...}
            root,

            // statements
            expression_stmt, // lhs = expression
            echo_stmt, // main_token = echo, lhs = extra index -> {count, expr...}
            return_stmt, // lhs = expression (0 = bare return)
            break_stmt,
            continue_stmt,
            block, // main_token = {, lhs = extra index -> {count, stmt...}
            if_simple, // lhs = condition, rhs = then body
            if_else, // lhs = condition, rhs = extra index -> {then, else}
            while_stmt, // lhs = condition, rhs = body
            do_while, // lhs = body, rhs = condition
            for_stmt, // lhs = extra index -> {init, cond, update}, rhs = body
            foreach_stmt, // lhs = extra index -> {iter, value, key_or_0}, rhs = body
            function_decl, // main_token = name, lhs = extra index -> {count, param...}, rhs = body
            const_decl, // main_token = identifier, lhs = value expression
            switch_stmt, // main_token = switch, lhs = condition, rhs = extra index -> {count, case/default nodes...}
            switch_case, // main_token = case, lhs = extra index -> {count, value_expr...}, rhs = extra index -> {count, stmt...}
            switch_default, // main_token = default, lhs = extra index -> {count, stmt...}
            match_expr, // main_token = match, lhs = condition, rhs = extra index -> {count, arm_nodes...}
            match_arm, // lhs = extra index -> {count, value_expr...}, rhs = result expr. count=0 means default
            inline_html, // main_token = inline_html token
            empty_stmt, // no-op (e.g. __HALT_COMPILER terminator)

            // literals
            integer_literal,
            float_literal,
            string_literal,
            true_literal,
            false_literal,
            null_literal,
            variable,
            variable_variable, // lhs = inner expression ($$var, ${expr})
            identifier,

            // binary (non-short-circuit, main_token = operator)
            binary_op, // lhs = left, rhs = right
            pipe_expr, // lhs = value, rhs = callable

            // assignment (main_token = assignment operator)
            assign, // lhs = target, rhs = value

            // unary
            prefix_op, // main_token = operator, lhs = operand
            postfix_op, // main_token = operator, lhs = operand

            // short-circuit (main_token = operator)
            logical_and, // lhs, rhs
            logical_or, // lhs, rhs
            null_coalesce, // lhs, rhs
            ternary, // lhs = condition, rhs = extra index -> {then, else}. then=0 means short ternary

            // postfix expressions
            call, // lhs = callee, rhs = extra index -> {count, arg...}
            array_access, // lhs = array, rhs = index expr
            array_push_target, // lhs = array ($arr[] push target)
            list_destructure, // lhs = extra index -> {count, variable_nodes...} (0 = skip)
            ref_target, // lhs = inner target (used in destructuring with `&`)
            named_arg, // main_token = name identifier, lhs = value expression
            property_access, // main_token = ->, lhs = object, rhs = property node
            nullsafe_property_access, // main_token = ?->, lhs = object, rhs = property node
            nullsafe_method_call, // main_token = method name, lhs = object, rhs = extra index -> {count, arg...}

            // casts
            cast_expr, // main_token = type identifier (int/string/etc), lhs = operand

            // closures
            closure_expr, // main_token = function, lhs = extra index -> {count, param...}, rhs = extra index -> {body, use_count, use_vars...}

            // exceptions
            throw_expr, // lhs = expression to throw
            print_expr, // lhs = expression to print; pushes int 1

            try_catch, // lhs = try body, rhs = extra index -> {catch_count, catch_nodes..., finally_node_or_0}
            catch_clause, // main_token = variable, lhs = type name node (0 = catch all), rhs = body block

            // classes
            class_decl, // main_token = class name, lhs = extra index -> {count, member_nodes...}, rhs = extra index -> {parent_node, implements_count, implements_nodes...}
            class_method, // main_token = method name, lhs = extra index -> {count, param...}, rhs = body block
            class_property, // main_token = property variable, lhs = default value (0 = none)
            class_property_hooks, // main_token = property variable, lhs = extra index -> {default, get_body, set_body, set_param_tok, get_flags, set_flags, set_type_start, set_type_end} (hook flags: bit 0 short, bit 1 generator, bit 2 reference, bit 3 abstract, bit 4 final, bit 5 backed), rhs = visibility flags

            static_class_method, // same as class_method but static
            static_class_property, // same as class_property but static
            interface_decl, // main_token = interface name, lhs = extra index -> {count, method_nodes...}, rhs = extra index -> {parent_count, parent_nodes...} (0 = no parents)
            interface_method, // main_token = method name, lhs = extra index -> {count, param...}
            trait_decl, // main_token = trait name, lhs = extra index -> {count, member_nodes...}
            trait_use, // main_token = use keyword, lhs = extra index -> {count, trait_name_nodes...}, rhs = extra index -> {count, conflict_nodes...} (0 = none)
            trait_insteadof, // main_token = method name, lhs = trait name node, rhs = extra index -> {count, excluded_trait_nodes...}
            trait_as, // main_token = method name, lhs = trait name node, rhs = extra index -> {modifier token or 0, alias token or 0}
            new_expr, // main_token = class name, lhs = extra index -> {count, arg...}
            new_expr_dynamic, // lhs = class name expression, rhs = extra index -> {count, arg...}
            anonymous_class, // main_token = new, lhs = extra (members), rhs = extra {ctor_arg_count, ctor_args..., parent, impl_count, impls...}
            method_call, // main_token = method name, lhs = object, rhs = extra index -> {count, arg...}
            static_call, // main_token = method name, lhs = class name node, rhs = extra index -> {count, arg...}
            dynamic_static_call, // main_token = the `$` of A::${expr}() (0 for A::{expr}()), lhs = class name node, rhs = extra index -> {method_expr, count, arg...}
            static_prop_access, // main_token = $variable, lhs = class name node

            // compound
            array_literal, // main_token = [, lhs = extra index -> {count, element...}
            array_element, // lhs = value, rhs = key (0 = no key)
            array_spread, // lhs = expression to spread
            grouped_expr, // lhs = inner expression

            // multi-expression (for loop init/update)
            expr_list, // lhs = extra index -> {count, expr...}

            // scope
            global_stmt, // lhs = extra index -> {count, variable_nodes...}
            static_var, // main_token = variable, lhs = default expression (0 = none)

            // generators
            yield_expr, // lhs = value expression (0 = yield null)
            yield_pair_expr, // lhs = key expression, rhs = value expression
            yield_from_expr, // lhs = iterable expression

            // variadic
            splat_expr, // lhs = expression to spread (used in function call args)

            // first-class callable
            callable_ref, // lhs = callee expression (function name identifier node)

            // file inclusion
            // main_token = require/require_once/include/include_once keyword
            // lhs = path expression
            require_expr,

            // enums
            enum_decl, // main_token = enum name, lhs = extra index -> {count, member_nodes...}, rhs = extra index -> {backed_type_token_or_0, implements_count, impl_nodes...}
            enum_case, // main_token = case name, lhs = backing value expression (0 = none)

            // namespaces
            namespace_decl, // main_token = namespace keyword, lhs = extra index -> {count, name_token_indices...}
            use_stmt, // main_token = use keyword, lhs = extra index -> {count, name_token_indices...}, rhs = alias token (0 = no alias)
            use_fn_stmt, // same layout as use_stmt but for 'use function'
            use_const_stmt, // same layout as use_stmt but for 'use const'
            goto_stmt, // main_token = label identifier
            label_stmt, // main_token = label identifier
            qualified_name, // main_token = first identifier, lhs = extra index -> {count, token_indices...} for multi-part names
            declare_stmt, // main_token = declare keyword, lhs = token index of the closing `)`, rhs = body (0 = `declare(...);`)
            dynamic_class_const, // Class::{expr}: lhs = class node, rhs = constant name expression
            clone_with, // clone($object, $withProperties) (php 8.5): main_token = clone keyword, lhs = object, rhs = properties
            // the parts of an interpolating string_literal (lhs = extra index -> {count, part...}, rhs = interpolated)
            interp_literal, // main_token = the string token, lhs/rhs = the text's source range, escapes unprocessed
            interp_varname, // main_token = the name of "${name}": a read of $name
            interp_offset, // main_token = the offset name or number of "$a[k]", lhs = 1 after a `-`
            interp_dollar_brace, // main_token = the string token, lhs = the read, rhs = offset of `${` | dollar_brace_expr for "${expr}"
            // a partial application's placeholder argument (php 8.6):
            // main_token = the `?` or `...`, lhs = 1 for `...`
            placeholder_arg,
        };
    };

    pub const Error = struct {
        token: u32,
        tag: Tag,
        // the indentation level a heredoc body line fell short of
        detail: u32 = 0,
        // lines past the token's first where the error is (heredoc bodies)
        line_delta: u32 = 0,

        pub const Tag = enum {
            expected_expression,
            expected_semicolon,
            expected_r_paren,
            expected_r_brace,
            expected_r_bracket,
            expected_identifier,
            expected_variable,
            expected_colon,
            unexpected_token,
            real_cast_removed,
            // an octal literal with an 8 or 9 in it
            invalid_numeric_literal,
            void_cast_misplaced,
            heredoc_mixed_indentation,
            heredoc_body_indentation,
            // php's scanner refuses a \u{...} escape it can't read
            unicode_escape_invalid,
            unicode_escape_too_large,
        };
    };
};
