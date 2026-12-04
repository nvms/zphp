const std = @import("std");
const Compiler = @import("compiler.zig").Compiler;
const Ast = @import("ast.zig").Ast;
const Token = @import("token.zig").Token;
const Value = @import("../runtime/value.zig").Value;
const OpCode = @import("bytecode.zig").OpCode;
const Allocator = std.mem.Allocator;
const Error = Allocator.Error || error{CompileError};
const stack_grow = @import("../runtime/stack_grow.zig");

pub fn compileAssign(self: *Compiler, node: Ast.Node) Error!void {
    const target = self.ast.nodes[node.data.lhs];
    const op_tag = self.ast.tokens[node.main_token].tag;
    if (target.tag != .list_destructure and target.tag != .array_literal) try ensureWritable(self, node.data.lhs, node.main_token);
    if (target.tag == .list_destructure or target.tag == .array_literal) try ensureListWritable(self, node.data.lhs, node.main_token);
    if (self.ast.nodes[node.data.rhs].tag == .ref_target) {
        const source = self.ast.nodes[self.ast.nodes[node.data.rhs].data.lhs];
        if (source.tag == .call and builtinInstructionCall(self, source, true)) return self.fail(node.main_token, "Cannot use result of built-in function in write context");
        try assertNotShortCircuited(self, self.ast.nodes[node.data.rhs].data.lhs, node.main_token);
        if (isGlobalsFetch(self, self.ast.nodes[node.data.rhs].data.lhs)) return self.fail(node.main_token, "Cannot acquire reference to $GLOBALS");
    }
    // a list binding references takes them from its source
    if ((target.tag == .list_destructure or target.tag == .array_literal) and listHasRef(self, node.data.lhs)) {
        // zend_compile_list_assign: references need a place to take them from
        if (!isVariableOrCall(self, node.data.rhs)) return self.fail(node.main_token, "Cannot assign reference to non referenceable value");
        try assertNotShortCircuited(self, node.data.rhs, node.main_token);
    }
    // zend_try_compile_cv: $this is never written
    if (target.tag == .variable and std.mem.eql(u8, self.ast.tokenSlice(target.main_token), "$this"))
        return self.fail(target.main_token, "Cannot re-assign $this");

    if (op_tag == .equal and (target.tag == .variable or target.tag == .identifier)) {
        const rhs = self.ast.nodes[node.data.rhs];
        if (rhs.tag == .ref_target) {
            const dst = try self.addConstant(.{ .string = Value.String.borrowed(self.ast.tokenSlice(target.main_token)) });
            switch (self.ast.nodes[rhs.data.lhs].tag) {
                .call, .method_call, .static_call => {
                    // the call's result stays as the assignment's: a call
                    // that returns no reference is php's plain ASSIGN, whose
                    // result is the value, whatever the old value's
                    // destructor does to the variable
                    try self.emitOp(.reset_return_ref);
                    try self.compileNode(rhs.data.lhs);
                    try self.emitOp(.bind_ref_from_return);
                    try self.emitU16(dst);
                    return;
                },
                else => {},
            }
            if (try compileReferenceBinding(self, rhs.data.lhs, dst)) {
                try self.emitGetVar(self.ast.tokenSlice(target.main_token));
                return;
            }
            try self.emitOp(.break_var_ref);
            try self.emitU16(dst);
        }
    }

    if (target.tag == .list_destructure or (target.tag == .array_literal and op_tag == .equal)) {
        const rhs_call = switch (self.ast.nodes[node.data.rhs].tag) {
            .call, .method_call, .nullsafe_method_call, .static_call, .dynamic_static_call => true,
            else => false,
        };
        if (rhs_call and listHasRef(self, node.data.lhs)) try self.emitOp(.reset_return_ref);
        // zend_compile_list_assign fetches a variable source for writing
        // when the list binds references: its array is separated from
        // other holders, and an undefined one becomes an array
        const rhs_node = self.ast.nodes[node.data.rhs];
        const write_source = listHasRef(self, node.data.lhs) and switch (rhs_node.tag) {
            .variable => !std.mem.eql(u8, self.ast.tokenSlice(rhs_node.main_token), "$this"),
            .array_access, .property_access => true,
            else => false,
        };
        if (write_source) try compileVivifyChain(self, node.data.rhs) else try self.compileNode(node.data.rhs);
        if (rhs_call and listHasRef(self, node.data.lhs)) try self.emitOp(.list_ref_source);
        try self.compileDestructure(target);
        return;
    }

    if (target.tag == .array_push_target) {
        // ??= must read the element being appended; the other compound
        // operators apply to null and append the result
        if (op_tag == .question_question_equal) return self.fail(target.main_token, "Cannot use [] for reading");
        if (op_tag != .equal) {
            try compileVivifyChainRw(self, target.data.lhs);
            try self.compileNode(node.data.rhs);
            try self.emitOp(.append_op_read);
            try emitCompoundOp(self, op_tag);
            try self.emitOp(.array_push_assign);
            return;
        }
        // `$arr[] = &$var` (plain-variable ref source): append a true reference
        if (op_tag == .equal and self.ast.nodes[node.data.rhs].tag == .ref_target) {
            const ref_inner = self.ast.nodes[self.ast.nodes[node.data.rhs].data.lhs];
            if (ref_inner.tag == .variable) {
                const vname = self.ast.tokenSlice(ref_inner.main_token);
                const vidx = try self.addConstant(.{ .string = Value.String.borrowed(vname) });
                try compileVivifyChain(self, target.data.lhs);
                try self.emitOp(.array_push_bind_ref);
                try self.emitU16(vidx);
                return;
            }
            if (ref_inner.tag == .variable_variable) {
                try compileVivifyChain(self, target.data.lhs);
                try self.compileNode(ref_inner.data.lhs);
                try self.emitOp(.array_push_bind_ref_var_var);
                return;
            }
            // a call's result keeps the value path: php's append fails
            // before the "Only variables should be assigned by reference"
            // notice a reference binding of it raises
            switch (ref_inner.tag) {
                .property_access, .array_access, .static_prop_access => {
                    try compileVivifyChain(self, target.data.lhs);
                    try compileReferenceSource(self, self.ast.nodes[node.data.rhs].data.lhs);
                    try self.emitOp(.array_push_bind_ref_source);
                    return;
                },
                else => {},
            }
        }
        if (isAssignToSelf(self, node.data.lhs, node.data.rhs) or rhsAssignsRoot(self, node.data.lhs, node.data.rhs)) {
            // the right side is copied before the containers are fetched
            try self.compileNode(node.data.rhs);
            try compileVivifyChain(self, target.data.lhs);
            try self.emitOp(.bury);
            try self.emitByte(1);
            try self.emitOp(.array_push_assign);
            return;
        }
        try compileVivifyChain(self, target.data.lhs);
        try self.compileNode(node.data.rhs);
        try self.emitOp(.array_push_assign);
        return;
    }

    if (op_tag != .equal and op_tag != .question_question_equal and isPlaceTarget(self, node.data.lhs)) {
        // php fetches the target after the right side (zend_delayed_compile_var):
        // only calls in the target run before it
        if (!chainHasCall(self, node.data.lhs)) {
            try self.compileNode(node.data.rhs);
            const place = (try emitPlaceOperands(self, node.data.lhs, true)).?;
            try emitPlaceCombine(self, place, op_tag);
            return;
        }
        const place = (try emitPlaceOperands(self, node.data.lhs, true)).?;
        try self.compileNode(node.data.rhs);
        // [operands, value] -> [value, operands]
        if (place.operandCount() > 0) {
            try self.emitOp(.bury);
            try self.emitByte(place.operandCount());
        }
        try emitPlaceCombine(self, place, op_tag);
        return;
    }

    if (target.tag == .array_access) {
        if (op_tag == .question_question_equal and target.data.rhs != 0 and (chainHasCall(self, target.data.lhs) or chainHasCall(self, target.data.rhs))) {
            // a call on the path runs once: its result is both read and
            // written, as php memoizes it
            try compileVivifyChain(self, target.data.lhs);
            try self.compileNode(target.data.rhs);
            try self.emitOp(.dup2);
            try self.emitOp(.array_get_coalesce);
            return emitCoalesceAssignTail(self, node.data.rhs, .array_set);
        }
        if (op_tag == .question_question_equal) {
            // read with coalesce-safe fetch so undefined keys don't warn -
            // recurse on the base too, else a nested `$a[k1][k2] ??= v` warns on
            // the intermediate `$a[k1]` read when k1 is also absent (php's `??=`
            // suppresses the whole read chain)
            try compileCoalesceFetch(self, target.data.lhs);
            try self.compileNode(target.data.rhs);
            try self.emitOp(.array_get_coalesce);
            const skip_jump = try self.emitJump(.jump_if_not_null);
            try self.emitOp(.pop);
            // zend_compile_assign_coalesce: the default runs before the
            // write fetch of the containers
            try self.compileNode(node.data.rhs);
            try compileVivifyChain(self, target.data.lhs);
            try self.compileNode(target.data.rhs);
            // [value, container, key] -> [container, key, value]
            try self.emitOp(.bury);
            try self.emitByte(2);
            try self.emitOp(.bury);
            try self.emitByte(2);
            try self.emitOp(.array_set);
            try self.patchJump(skip_jump);
            return;
        }
        {
            const rhs_is_ref = self.ast.nodes[node.data.rhs].tag == .ref_target;
            // `$arr[$key] = &$var` where the ref source is a plain variable:
            // bind the element to $var's storage (a true reference) instead of
            // storing a copy. complex ref sources (&$obj->prop etc) fall through
            if (rhs_is_ref) {
                const ref_inner = self.ast.nodes[self.ast.nodes[node.data.rhs].data.lhs];
                if (ref_inner.tag == .variable) {
                    const vname = self.ast.tokenSlice(ref_inner.main_token);
                    const vidx = try self.addConstant(.{ .string = Value.String.borrowed(vname) });
                    try compileVivifyChain(self, target.data.lhs);
                    try self.compileNode(target.data.rhs);
                    try self.emitOp(.array_bind_ref);
                    try self.emitU16(vidx);
                    return;
                }
                if (ref_inner.tag == .variable_variable) {
                    try compileVivifyChain(self, target.data.lhs);
                    try self.compileNode(target.data.rhs);
                    try self.compileNode(ref_inner.data.lhs);
                    try self.emitOp(.array_bind_ref_var_var);
                    return;
                }
            }
            if (rhs_is_ref and target.data.rhs != 0) {
                const ref_inner = self.ast.nodes[node.data.rhs].data.lhs;
                // php fetches the source before the target's containers
                // (zend_delayed_compile_var); only calls in the target run
                // before it
                if (self.ast.nodes[ref_inner].tag == .array_access and !chainHasCall(self, target.data.lhs) and !chainHasCall(self, target.data.rhs)) {
                    try compileReferenceSource(self, ref_inner);
                    try compileVivifyChain(self, target.data.lhs);
                    try self.compileNode(target.data.rhs);
                    try self.emitOp(.array_bind_ref_source_late);
                    return;
                }
                switch (self.ast.nodes[ref_inner].tag) {
                    .property_access, .array_access, .static_prop_access, .call, .method_call, .static_call => {
                        try compileVivifyChain(self, target.data.lhs);
                        try self.compileNode(target.data.rhs);
                        try compileReferenceSource(self, ref_inner);
                        try self.emitOp(.array_bind_ref_source);
                        return;
                    },
                    else => {},
                }
            }
            const target_lhs = self.ast.nodes[target.data.lhs];
            if (target_lhs.tag == .variable) {
                const var_name = self.ast.tokenSlice(target_lhs.main_token);
                var slot_opt: ?u16 = null;
                if (self.local_slots.get(var_name)) |s| {
                    slot_opt = s;
                } else if (self.arrowCaptureSlot(var_name)) |s| {
                    slot_opt = s;
                } else if (!Compiler.isSuperglobal(var_name) and !self.inFunctionScope() and var_name.len > 0 and var_name[0] == '$') {
                    slot_opt = self.getOrCreateSlot(var_name);
                }
                if (slot_opt) |slot| {
                    try self.compileNode(target.data.rhs);
                    try self.compileNode(node.data.rhs);
                    // ref-assign skips clone so the destination shares the
                    // underlying array pointer (needed for cycle detection
                    // in print_r/var_dump/var_export)
                    try self.emitOp(if (rhs_is_ref) .array_set_local_ref else .array_set_local);
                    try self.emitU16(slot);
                    return;
                }
            }
            // depth-2 chain `$base[k][i] = v` or `$obj->prop[i] = v` —
            // route through array_set_chain so a string at the parent
            // position gets a char-write written back into the parent
            // instead of being clobbered with a new array
            if (target_lhs.tag == .array_access and !rhs_is_ref and isAssignToSelf(self, node.data.lhs, node.data.rhs)) {
                // zend_compile_expr_with_potential_assign_to_self: `$a[i][j]
                // = $a` copies the right side before the write fetches, so
                // the containers separate from the value
                try self.compileNode(node.data.rhs);
                try compileVivifyChain(self, target_lhs.data.lhs);
                try self.compileNode(target_lhs.data.rhs);
                try self.compileNode(target.data.rhs);
                // [value, base, outer key, inner key] -> [base, outer key, inner key, value]
                for (0..3) |_| {
                    try self.emitOp(.bury);
                    try self.emitByte(3);
                }
                try self.emitOp(.array_set_chain);
                return;
            }
            if (target_lhs.tag == .array_access) {
                // zend_delayed_compile_dim: the keys and the value run
                // before the variable is fetched for the write, so a key or
                // value that reassigns it writes into its new array
                const base_node = self.ast.nodes[target_lhs.data.lhs];
                if (base_node.tag == .variable and target_lhs.data.rhs != 0 and target.data.rhs != 0 and
                    (!pureOperand(self, target_lhs.data.rhs) or !pureOperand(self, target.data.rhs) or !pureOperand(self, node.data.rhs)))
                {
                    // a key that is a plain variable is read as its fetch
                    // runs, after the value
                    const outer_late = self.ast.nodes[target_lhs.data.rhs].tag == .variable;
                    const inner_late = self.ast.nodes[target.data.rhs].tag == .variable;
                    if (!outer_late) try self.compileNode(target_lhs.data.rhs);
                    if (!inner_late) try self.compileNode(target.data.rhs);
                    try self.compileNode(node.data.rhs);
                    try compileVivifyChain(self, target_lhs.data.lhs);
                    if (outer_late) try self.compileNode(target_lhs.data.rhs);
                    if (inner_late) try self.compileNode(target.data.rhs);
                    // to [base, outer key, inner key, value]
                    const burys: []const u8 = if (outer_late and inner_late)
                        &.{ 3, 3, 3 } // [v, base, k1, k2]
                    else if (outer_late)
                        &.{ 3, 3 } // [k2, v, base, k1]
                    else if (inner_late)
                        &.{ 2, 3 } // [k1, v, base, k2]
                    else
                        &.{3}; // [k1, k2, v, base]
                    for (burys) |depth| {
                        try self.emitOp(.bury);
                        try self.emitByte(depth);
                    }
                    try self.emitOp(.array_set_chain);
                    return;
                }
                try compileVivifyChain(self, target_lhs.data.lhs); // push base
                try self.compileNode(target_lhs.data.rhs); // push outer key
                try self.compileNode(target.data.rhs); // push inner key
                try self.compileNode(node.data.rhs); // push value
                try self.emitOp(.array_set_chain);
                return;
            }
            if (target_lhs.tag == .property_access) {
                try compilePropWriteBase(self, target_lhs.data.lhs); // push $obj
                if (self.isDynamicProp(target_lhs)) {
                    try self.compileNode(target_lhs.data.rhs);
                } else {
                    const prop_name = self.propName(target_lhs);
                    const cidx = try self.addConstant(.{ .string = Value.String.borrowed(prop_name) });
                    try self.emitOp(.constant);
                    try self.emitU16(cidx); // push prop name
                }
                try self.compileNode(target.data.rhs); // push inner key
                try self.compileNode(node.data.rhs); // push value
                try self.emitOp(.prop_set_chain);
                return;
            }
            // a static property may hold a string, which takes the offset
            // write back
            if (!rhs_is_ref and target_lhs.tag == .static_prop_access and target_lhs.main_token != 0 and self.ast.nodes[target_lhs.data.lhs].tag != .variable) {
                try compileVivifyChain(self, target.data.lhs);
                try self.compileNode(target.data.rhs);
                try self.compileNode(node.data.rhs);
                const class_name = try staticClassOperand(self, self.ast.nodes[target_lhs.data.lhs]);
                var prop_name = self.ast.tokenSlice(target_lhs.main_token);
                if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
                try self.emitOp(.array_set_static);
                try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
                try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
                return;
            }
            // ${...}[k] = v: the variable is fetched after the key and the
            // value ran (zend_delayed_compile_var), so a key or value that
            // changes its name writes where the name then points. a plain
            // variable key is read after the fetch
            if (!rhs_is_ref and target_lhs.tag == .variable_variable and target.data.rhs != 0 and
                (!pureOperand(self, target.data.rhs) or !pureOperand(self, node.data.rhs)))
            {
                const key_late = self.ast.nodes[target.data.rhs].tag == .variable;
                if (!key_late) try self.compileNode(target.data.rhs);
                try self.compileNode(node.data.rhs);
                try compileVivifyChain(self, target.data.lhs);
                if (key_late) try self.compileNode(target.data.rhs);
                // to [base, key, value]
                for (0..@as(usize, if (key_late) 2 else 1)) |_| {
                    try self.emitOp(.bury);
                    try self.emitByte(2);
                }
                try self.emitOp(.array_set);
                return;
            }
            try compileVivifyChain(self, target.data.lhs);
            try self.compileNode(target.data.rhs);
            try self.compileNode(node.data.rhs);
            // a by-name variable may hold a string, whose offset write makes
            // a new string the variable must get
            if (!rhs_is_ref and target_lhs.tag == .variable) {
                const var_name = self.ast.tokenSlice(target_lhs.main_token);
                if (!Compiler.isSuperglobal(var_name) and !std.mem.eql(u8, var_name, "$GLOBALS") and !std.mem.eql(u8, var_name, "$this")) {
                    try self.emitOp(.array_set_var);
                    try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(var_name) }));
                    return;
                }
            }
            try self.emitOp(if (rhs_is_ref) .array_set_ref else .array_set);
        }
        return;
    }

    if (target.tag == .property_access) {
        if (op_tag == .equal and self.ast.nodes[node.data.rhs].tag == .ref_target) {
            const ref_inner = self.ast.nodes[self.ast.nodes[node.data.rhs].data.lhs];
            if (ref_inner.tag == .variable or ref_inner.tag == .identifier) {
                const source_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.ast.tokenSlice(ref_inner.main_token)) });
                try compilePropWriteBase(self, target.data.lhs);
                if (self.isDynamicProp(target)) {
                    try self.compileNode(target.data.rhs);
                    try self.emitOp(.prop_bind_ref_dyn);
                } else {
                    const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(target)) });
                    try self.emitOp(.prop_bind_ref);
                    try self.emitU16(prop_idx);
                }
                try self.emitU16(source_idx);
                // what the property held is freed before the result is read
                try self.emitOp(.statement_end);
                try self.compileNode(self.ast.nodes[node.data.rhs].data.lhs);
                return;
            }
            switch (ref_inner.tag) {
                .property_access, .array_access, .static_prop_access, .call, .method_call, .static_call, .variable_variable => {
                    // the object is fetched for writing (ASSIGN_OBJ_REF)
                    try compilePropWriteBase(self, target.data.lhs);
                    const dynamic = self.isDynamicProp(target);
                    if (dynamic) try self.compileNode(target.data.rhs);
                    try compileReferenceSourceAs(self, self.ast.nodes[node.data.rhs].data.lhs, @import("../runtime/vm.zig").VM.property_reference_source);
                    if (dynamic) {
                        try self.emitOp(.prop_bind_ref_source_dyn);
                    } else {
                        try self.emitOp(.prop_bind_ref_source);
                        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(self.propName(target)) }));
                    }
                    return;
                },
                else => {},
            }
        }
        if (self.isDynamicProp(target)) {
            try self.compileNode(target.data.lhs);
            if (op_tag == .question_question_equal) {
                if (target.main_token == 0) {
                    try self.compileNode(target.data.rhs);
                } else {
                    const prop_node = self.ast.nodes[target.data.rhs];
                    try self.emitGetVar(self.ast.tokenSlice(prop_node.main_token));
                }
                try self.emitOp(.dup2);
                try self.emitOp(.get_prop_coalesce_dynamic);
                return emitCoalesceAssignTail(self, node.data.rhs, .set_prop_dynamic);
            }
            // a name in a variable (`->$name = v`) is read as the assignment
            // runs, after the value, as php reads its operand; any other
            // name is evaluated once, before the value
            // compound operators went through emitPlaceCombine
            if (target.main_token != 0) {
                const prop_node = self.ast.nodes[target.data.rhs];
                try self.compileNode(node.data.rhs);
                try self.emitGetVar(self.ast.tokenSlice(prop_node.main_token));
                try self.emitOp(.set_prop_dynamic);
                return;
            }
            try self.compileNode(target.data.rhs);
            try self.compileNode(node.data.rhs);
            // set_prop_dynamic takes the name above the value
            try self.emitOp(.swap);
            try self.emitOp(.set_prop_dynamic);
            return;
        }
        const prop_node = self.ast.nodes[target.data.rhs];
        var prop_name = self.ast.tokenSlice(prop_node.main_token);
        if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
        const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(prop_name) });
        if (op_tag == .question_question_equal) {
            try self.compileNode(target.data.lhs);
            try self.emitOp(.dup);
            // isset-semantics: an uninitialized typed property must not throw
            try self.emitOp(.get_prop_coalesce);
            try self.emitU16(name_idx);
            const skip_jump = try self.emitJump(.jump_if_not_null);
            try self.emitOp(.pop);
            try self.compileNode(node.data.rhs);
            try self.emitOp(.set_prop);
            try self.emitU16(name_idx);
            const end_jump = try self.emitJump(.jump);
            try self.patchJump(skip_jump);
            // not-null path: stack has [obj, prop_value], need to remove obj
            try self.emitOp(.swap);
            try self.emitOp(.pop);
            try self.patchJump(end_jump);
            return;
        }
        try compilePropWriteBase(self, target.data.lhs);
        if (op_tag != .equal) {
            try self.emitOp(.dup);
            try self.emitOp(.get_prop);
            try self.emitU16(name_idx);
        }
        try self.compileNode(node.data.rhs);
        if (op_tag != .equal) {
            try emitCompoundOp(self, op_tag);
        }
        try self.emitOp(.set_prop);
        try self.emitU16(name_idx);
        return;
    }

    if (target.tag == .static_prop_access) {
        const class_node = self.ast.nodes[target.data.lhs];
        // dynamic property name: Class::${expr} = v, Class::$$var = v
        if (target.main_token == 0 and target.data.rhs != 0 and (op_tag == .equal or op_tag == .question_question_equal)) {
            if (class_node.tag == .identifier or class_node.tag == .qualified_name) {
                const cn = try resolveNodeClassName(self, class_node);
                const ci = try self.addConstant(.{ .string = Value.String.borrowed(cn) });
                try self.emitOp(.constant);
                try self.emitU16(ci);
            } else {
                try self.compileNode(target.data.lhs);
            }
            try self.compileNode(target.data.rhs);
            if (op_tag == .question_question_equal) {
                // [class, name] -> [class, name, current], read as isset reads
                try self.emitOp(.dup2);
                try self.emitOp(.get_static_prop_dyn_both_quiet);
                const skip_jump = try self.emitJump(.jump_if_not_null);
                try self.emitOp(.pop);
                try self.compileNode(node.data.rhs);
                try self.emitOp(.set_static_prop_dyn);
                const end_jump = try self.emitJump(.jump);
                try self.patchJump(skip_jump);
                // the value it already held, without the class and name
                try self.emitOp(.bury);
                try self.emitByte(2);
                try self.emitOp(.pop);
                try self.emitOp(.pop);
                try self.patchJump(end_jump);
                return;
            }
            try self.compileNode(node.data.rhs);
            try self.emitOp(.set_static_prop_dyn);
            return;
        }
        const class_name = try staticClassOperand(self, class_node);
        var prop_name = self.ast.tokenSlice(target.main_token);
        if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
        const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
        const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(prop_name) });
        if (op_tag == .equal and self.ast.nodes[node.data.rhs].tag == .ref_target and isReferenceSource(self, self.ast.nodes[node.data.rhs].data.lhs)) {
            try compileReferenceSource(self, self.ast.nodes[node.data.rhs].data.lhs);
            try self.emitOp(.static_prop_bind_ref_source);
            try self.emitU16(class_idx);
            try self.emitU16(prop_idx);
            return;
        }
        if (op_tag == .question_question_equal) {
            // read as isset() reads: an uninitialized typed property is null
            try self.emitOp(.get_static_prop_quiet);
            try self.emitU16(class_idx);
            try self.emitU16(prop_idx);
            const skip_jump = try self.emitJump(.jump_if_not_null);
            try self.emitOp(.pop);
            try self.compileNode(node.data.rhs);
            try self.emitOp(.set_static_prop);
            try self.emitU16(class_idx);
            try self.emitU16(prop_idx);
            try self.patchJump(skip_jump);
            return;
        }
        if (op_tag != .equal) {
            try self.emitOp(.get_static_prop);
            try self.emitU16(class_idx);
            try self.emitU16(prop_idx);
        }
        try self.compileNode(node.data.rhs);
        if (op_tag != .equal) {
            try emitCompoundOp(self, op_tag);
        }
        try self.emitOp(.set_static_prop);
        try self.emitU16(class_idx);
        try self.emitU16(prop_idx);
        return;
    }

    if (op_tag == .question_question_equal) {
        {
            // the read is the left side of ??: no warning when it holds nothing
            const saved = self.quiet_reads;
            self.quiet_reads = true;
            try self.compileGetVar(target);
            self.quiet_reads = saved;
            const skip_jump = try self.emitJump(.jump_if_not_null);
            try self.emitOp(.pop);
            try self.compileNode(node.data.rhs);
            if (target.tag == .variable or target.tag == .identifier) {
                const name = self.ast.tokenSlice(target.main_token);
                try self.emitSetVar(name);
            }
            try self.patchJump(skip_jump);
        }
        return;
    }

    // fast path: $var .= expr uses concat_assign to avoid full string copy
    if (op_tag == .dot_equal and (target.tag == .variable or target.tag == .identifier) and !Compiler.isSuperglobal(self.ast.tokenSlice(target.main_token))) {
        try self.compileNode(node.data.rhs);
        const name = self.ast.tokenSlice(target.main_token);
        if (self.inFunctionScope() or (name.len > 0 and name[0] == '$')) {
            try self.emitOp(.concat_assign_local);
            try self.emitU16(self.getOrCreateSlot(name));
            return;
        }
        const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
        try self.emitOp(.concat_assign);
        try self.emitU16(idx);
        return;
    }

    if (target.tag == .variable_variable) {
        // zend_compile_simple_var_no_cv: a name that is an expression is
        // evaluated before the value, a variable holding the name is read
        // when the assignment runs
        if (op_tag == .equal and self.ast.nodes[target.data.lhs].tag != .variable) {
            try self.compileNode(target.data.lhs);
            try self.compileNode(node.data.rhs);
            try self.emitOp(.swap);
            try self.emitOp(.set_var_var);
            return;
        }
        if (op_tag != .equal) {
            try self.compileVariableVariable(target);
        }
        try self.compileNode(node.data.rhs);
        if (op_tag != .equal) {
            try emitCompoundOp(self, op_tag);
        }
        try self.compileNode(target.data.lhs);
        try self.emitOp(.set_var_var);
        return;
    }

    try self.compileNode(node.data.rhs);
    if (op_tag != .equal) {
        // php reads the variable after evaluating the right side
        try self.compileGetVar(target);
        try self.emitOp(.bury);
        try self.emitByte(1);
        try emitCompoundOp(self, op_tag);
    }

    if (target.tag == .variable or target.tag == .identifier) {
        const name = self.ast.tokenSlice(target.main_token);
        // Stage 2 literal-array orphan fix: `$var = [literal]` knows the rhs
        // is a fresh array with no other holder - emit set_local_transfer to
        // skip the runtime copyValue clone. only safe for plain assignment
        // (no compound ops) and only when rhs is array_literal (not a native
        // return or property access where nested arrays might be shared)
        if (!Compiler.isSuperglobal(name) and op_tag == .equal and self.ast.nodes[node.data.rhs].tag == .array_literal and self.inFunctionScope()) {
            const slot = self.getOrCreateSlot(name);
            try self.emitOp(.set_local_transfer);
            try self.emitU16(slot);
            return;
        }
        try self.emitSetVar(name);
    }
}

fn emitCompoundOp(self: *Compiler, tag: Token.Tag) Error!void {
    try self.emitOp(switch (tag) {
        .plus_equal => .add,
        .minus_equal => .subtract,
        .star_equal => .multiply,
        .slash_equal => .divide,
        .percent_equal => .modulo,
        .star_star_equal => .power,
        .dot_equal => .concat,
        .amp_equal => .bit_and,
        .pipe_equal => .bit_or,
        .caret_equal => .bit_xor,
        .lt_lt_equal => .shift_left,
        .gt_gt_equal => .shift_right,
        else => unreachable,
    });
}

// zend_compile_pipe: the operand is evaluated first, as a value. a
// first-class callable of a named function on the right becomes a direct
// call of it with the operand; anything else is called with it
pub fn compilePipeExpr(self: *Compiler, node: Ast.Node) Error!void {
    const callable = self.ast.nodes[node.data.rhs];
    if (callable.tag == .closure_expr and self.ast.tokens[callable.main_token].tag == .kw_fn)
        return self.fail(callable.main_token, "Arrow functions on the right hand side of |> must be parenthesized");
    if (callable.tag == .callable_ref) {
        const callee = self.ast.nodes[callable.data.lhs];
        if (callee.tag == .identifier or callee.tag == .qualified_name) {
            const name = if (callee.tag == .identifier)
                self.resolveFunctionName(self.ast.tokenSlice(callee.main_token))
            else
                try self.resolveQualifiedNonClassName(try self.buildQualifiedString(self.ast.extraSlice(callee.data.lhs)), callee.data.rhs);
            var guards: ArgGuards = .empty;
            errdefer guards.deinit(self.allocator);
            try self.compileNode(node.data.lhs);
            try emitValueGuard(self, .{ .pos = 0, .guards = &guards }, .arg_value);
            const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
            return emitCallOp(self, &guards, .call, .{ .a = idx, .argc = 1 });
        }
    }
    try self.compileNode(node.data.lhs);
    try self.compileNode(node.data.rhs);
    // call_indirect takes the callable under its argument
    try self.emitOp(.swap);
    try self.emitOp(.call_indirect);
    try self.emitByte(1);
}

pub fn compileBinaryOp(self: *Compiler, node: Ast.Node) Error!void {
    const lhs = self.ast.nodes[node.data.lhs];
    if (lhs.tag == .binary_op and plainBinaryOrder(self, node) and plainBinaryOrder(self, lhs)) return compileBinaryChain(self, node);
    return compileBinaryOne(self, node);
}

// a left-nested chain (`1 + 1 + ...`, `$a . $b . ...`) whose operators each
// compile left, right, then the opcode: the left spine is walked in a loop
// instead of recursed into, one level per operator. php compiles such chains
// about 57000 operators deep. what it emits is what the recursion would
// (nothing comes before a spine node's left operand)
fn compileBinaryChain(self: *Compiler, top: Ast.Node) Error!void {
    var spine: std.ArrayListUnmanaged(Ast.Node) = .empty;
    defer spine.deinit(self.allocator);
    var n = top;
    while (true) {
        try spine.append(self.allocator, n);
        const lhs = self.ast.nodes[n.data.lhs];
        if (lhs.tag != .binary_op or !plainBinaryOrder(self, lhs)) break;
        n = lhs;
    }
    try self.compileNode(n.data.lhs);
    var i = spine.items.len;
    while (i > 0) {
        i -= 1;
        const s = spine.items[i];
        try self.compileNode(s.data.rhs);
        try self.emitOp(binaryOpcode(self.ast.tokens[s.main_token].tag));
    }
}

// whether compileBinaryOne compiles the node's left operand, its right one,
// then the operator's opcode
fn plainBinaryOrder(self: *Compiler, node: Ast.Node) bool {
    const op_tag = self.ast.tokens[node.main_token].tag;
    if (op_tag == .kw_instanceof) return false;
    const swap = switch (op_tag) {
        .equal_equal, .bang_equal, .equal_equal_equal, .bang_equal_equal, .lt_gt => isCompileConst(self, node.data.lhs) and !isCompileConst(self, node.data.rhs),
        else => false,
    };
    if (swap) return false;
    const commutative = op_tag == .star or op_tag == .amp or op_tag == .pipe or op_tag == .caret;
    if (commutative and phpOperandKind(self, node.data.lhs) < phpOperandKind(self, node.data.rhs)) return false;
    return !lateVariableOperand(self, node.data.lhs, node.data.rhs);
}

fn binaryOpcode(op_tag: Token.Tag) OpCode {
    return switch (op_tag) {
        .plus => .add,
        .minus => .subtract,
        .star => .multiply,
        .slash => .divide,
        .percent => .modulo,
        .star_star => .power,
        .dot => .concat,
        .equal_equal => .equal,
        .bang_equal => .not_equal,
        .equal_equal_equal => .identical,
        .bang_equal_equal => .not_identical,
        .lt => .less,
        .lt_equal => .less_equal,
        .gt => .greater,
        .gt_equal => .greater_equal,
        .spaceship => .spaceship,
        .amp => .bit_and,
        .pipe => .bit_or,
        .caret => .bit_xor,
        .lt_lt => .shift_left,
        .gt_gt => .shift_right,
        .lt_gt => .not_equal,
        .kw_xor => .logical_xor,
        else => unreachable,
    };
}

fn compileBinaryOne(self: *Compiler, node: Ast.Node) Error!void {
    const op_tag = self.ast.tokens[node.main_token].tag;

    if (op_tag == .kw_instanceof) {
        try self.compileNode(node.data.lhs);
        const rhs = self.ast.nodes[node.data.rhs];
        // class_name_reference: a name, or a variable or `(expr)` whose value
        // names the class
        if (rhs.tag != .identifier and rhs.tag != .qualified_name) {
            try self.compileNode(node.data.rhs);
        } else {
            const class_name = try resolveNodeClassName(self, rhs);
            const idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
            try self.emitOp(.constant);
            try self.emitU16(idx);
        }
        try self.emitOp(.instance_check);
        return;
    }

    // php's vm specializes the equality comparisons as commutative and puts
    // a constant operand second, which decides which array the recursion
    // check protects
    const swap = switch (op_tag) {
        .equal_equal, .bang_equal, .equal_equal_equal, .bang_equal_equal, .lt_gt => isCompileConst(self, node.data.lhs) and !isCompileConst(self, node.data.rhs),
        else => false,
    };
    // the other commutative operators run with the operands swapped the same
    // way, by operand kind; a constant on the left is just compiled second
    const commutative = op_tag == .star or op_tag == .amp or op_tag == .pipe or op_tag == .caret;
    const lhs_kind = if (commutative) phpOperandKind(self, node.data.lhs) else 0;
    const rhs_kind = if (commutative) phpOperandKind(self, node.data.rhs) else 0;
    if (commutative and lhs_kind < rhs_kind) {
        if (lhs_kind == operand_const) {
            try self.compileNode(node.data.rhs);
            try self.compileNode(node.data.lhs);
            try self.emitOp(switch (op_tag) {
                .star => .multiply,
                .amp => .bit_and,
                .pipe => .bit_or,
                else => .bit_xor,
            });
        } else {
            try self.compileNode(node.data.lhs);
            try self.compileNode(node.data.rhs);
            try self.emitOp(switch (op_tag) {
                .star => .multiply_swapped,
                .amp => .bit_and_swapped,
                .pipe => .bit_or_swapped,
                else => .bit_xor_swapped,
            });
        }
        return;
    }
    // php's binary opcodes read a variable operand when they run, after the
    // right side: one the right side writes is read with the new value
    const late_lhs = !swap and lateVariableOperand(self, node.data.lhs, node.data.rhs);
    if (late_lhs) {
        try self.compileNode(node.data.rhs);
        try self.compileNode(node.data.lhs);
        try self.emitOp(.swap);
    } else {
        try self.compileNode(if (swap) node.data.rhs else node.data.lhs);
        try self.compileNode(if (swap) node.data.lhs else node.data.rhs);
    }
    try self.emitOp(binaryOpcode(op_tag));
}

// whether a binary operation's left operand is a variable its right side
// may write: an assignment or increment of it, or (in code outside functions,
// where any function can reach the variable through global) a call
fn lateVariableOperand(self: *Compiler, lhs: u32, rhs: u32) bool {
    const left = self.ast.nodes[lhs];
    if (left.tag != .variable) return false;
    const name = self.ast.tokenSlice(left.main_token);
    if (std.mem.eql(u8, name, "$this")) return false;
    return writesVariable(self, rhs, name, !self.inFunctionScope(), 0);
}

fn writesVariable(self: *Compiler, idx: u32, name: []const u8, calls: bool, depth: u8) bool {
    if (idx == 0 or depth > 32) return false;
    const node = self.ast.nodes[idx];
    return switch (node.tag) {
        .grouped_expr, .cast_expr, .print_expr => writesVariable(self, node.data.lhs, name, calls, depth + 1),
        .assign => isNamedVariable(self, node.data.lhs, name) or writesVariable(self, node.data.rhs, name, calls, depth + 1),
        .prefix_op, .postfix_op => blk: {
            const t = self.ast.tokens[node.main_token].tag;
            if ((t == .plus_plus or t == .minus_minus) and isNamedVariable(self, node.data.lhs, name)) break :blk true;
            break :blk writesVariable(self, node.data.lhs, name, calls, depth + 1);
        },
        .binary_op, .logical_and, .logical_or, .null_coalesce => writesVariable(self, node.data.lhs, name, calls, depth + 1) or writesVariable(self, node.data.rhs, name, calls, depth + 1),
        .call, .method_call, .static_call, .nullsafe_method_call, .dynamic_static_call => calls,
        else => false,
    };
}

fn isNamedVariable(self: *Compiler, idx: u32, name: []const u8) bool {
    const node = self.ast.nodes[idx];
    return node.tag == .variable and std.mem.eql(u8, self.ast.tokenSlice(node.main_token), name);
}

// a literal php's compiler makes an IS_CONST operand of
// the kind of operand php's compiler makes of an expression (IS_CONST,
// IS_TMP_VAR, IS_VAR, IS_CV), which orders a commutative opcode's operands
const operand_const: u8 = 1;
const operand_tmp: u8 = 2;
const operand_cv: u8 = 8;

fn phpOperandKind(self: *Compiler, idx: u32) u8 {
    if (isCompileConst(self, idx)) return operand_const;
    const node = self.ast.nodes[idx];
    switch (node.tag) {
        .prefix_op => {
            // a negated number folds to a constant
            const tag = self.ast.tokens[node.main_token].tag;
            const inner = self.ast.nodes[node.data.lhs].tag;
            if ((tag == .minus or tag == .plus) and (inner == .integer_literal or inner == .float_literal)) return operand_const;
            return operand_tmp;
        },
        .variable => {
            const name = self.ast.tokenSlice(node.main_token);
            // $this and the superglobals are fetched, not compiled variables
            if (std.mem.eql(u8, name, "$this") or isSuperglobalName(name)) return operand_tmp;
            return operand_cv;
        },
        // php 8.6 gives a call read as a value, and new, a temporary
        // (zend_compile_call_common, zend_compile_new)
        else => return operand_tmp,
    }
}

fn isSuperglobalName(name: []const u8) bool {
    for ([_][]const u8{ "$GLOBALS", "$_SERVER", "$_GET", "$_POST", "$_FILES", "$_COOKIE", "$_SESSION", "$_REQUEST", "$_ENV" }) |g| {
        if (std.mem.eql(u8, name, g)) return true;
    }
    return false;
}

fn isCompileConst(self: *Compiler, idx: u32) bool {
    if (stack_grow.needed()) return stack_grow.call(isCompileConst, .{ self, idx }) orelse false;
    const node = self.ast.nodes[idx];
    return switch (node.tag) {
        .integer_literal, .float_literal, .string_literal, .true_literal, .false_literal, .null_literal => true,
        .array_literal => {
            for (self.ast.extraSlice(node.data.lhs)) |elem_idx| {
                if (elem_idx == 0) return false;
                const elem = self.ast.nodes[elem_idx];
                if (elem.tag == .array_spread) return false;
                if (elem.data.rhs != 0 and !isCompileConst(self, elem.data.rhs)) return false;
                if (!isCompileConst(self, elem.data.lhs)) return false;
            }
            return true;
        },
        else => false,
    };
}

// a writable location whose operands (object, name, class) are evaluated once
// and kept on the stack, so a read-modify-write touches each side effect once
const Place = union(enum) {
    var_var, // [name]
    array_elem, // [container, key], the container vivified and separated
    prop: u16, // [object]
    prop_dyn, // [object, name]
    static_prop: struct { class: u16, prop: u16 }, // []
    static_prop_dyn_name: u16, // [name], class constant
    static_prop_dyn_both, // [class, name]

    fn operandCount(self: Place) u8 {
        return switch (self) {
            .static_prop => 0,
            .var_var, .prop, .static_prop_dyn_name => 1,
            .array_elem, .prop_dyn, .static_prop_dyn_both => 2,
        };
    }
};

// pushes the place's operands; null when the target is not a place
fn emitPlaceOperands(self: *Compiler, target_idx: u32, rw: bool) Error!?Place {
    const target = self.ast.nodes[target_idx];
    switch (target.tag) {
        .variable_variable => {
            try self.compileNode(target.data.lhs);
            return .var_var;
        },
        .array_access => {
            if (target.data.rhs == 0) return null;
            if (rw) try compileVivifyChainRw(self, target.data.lhs) else try compileVivifyChain(self, target.data.lhs);
            try self.compileNode(target.data.rhs);
            return .array_elem;
        },
        .property_access => {
            try compilePropFetchBase(self, target.data.lhs, true);
            if (!self.isDynamicProp(target)) return .{ .prop = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(target)) }) };
            if (target.main_token == 0) {
                try self.compileNode(target.data.rhs);
            } else {
                try self.emitGetVar(self.ast.tokenSlice(self.ast.nodes[target.data.rhs].main_token));
            }
            return .prop_dyn;
        },
        .static_prop_access => {
            const class_node = self.ast.nodes[target.data.lhs];
            const static_class = class_node.tag == .identifier or class_node.tag == .qualified_name;
            const class_idx: u16 = if (static_class) try self.addConstant(.{ .string = Value.String.borrowed(try resolveNodeClassName(self, class_node)) }) else 0;
            if (target.main_token == 0) {
                if (static_class) {
                    try self.compileNode(target.data.rhs);
                    return .{ .static_prop_dyn_name = class_idx };
                }
                try self.compileNode(target.data.lhs);
                try self.compileNode(target.data.rhs);
                return .static_prop_dyn_both;
            }
            var prop_name = self.ast.tokenSlice(target.main_token);
            if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
            const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(prop_name) });
            if (static_class) return .{ .static_prop = .{ .class = class_idx, .prop = prop_idx } };
            try self.compileNode(target.data.lhs);
            try self.emitOp(.constant);
            try self.emitU16(prop_idx);
            return .static_prop_dyn_both;
        },
        else => return null,
    }
}

// whether evaluating a write target's container runs a call, so it must be
// evaluated only once
fn chainHasCall(self: *Compiler, node_idx: u32) bool {
    if (stack_grow.needed()) return stack_grow.call(chainHasCall, .{ self, node_idx }) orelse false;
    const node = self.ast.nodes[node_idx];
    return switch (node.tag) {
        .variable, .identifier => false,
        .array_access => chainHasCall(self, node.data.lhs) or (node.data.rhs != 0 and chainHasCall(self, node.data.rhs)),
        .property_access => chainHasCall(self, node.data.lhs) or (self.isDynamicProp(node) and node.main_token == 0 and chainHasCall(self, node.data.rhs)),
        .variable_variable => chainHasCall(self, node.data.lhs),
        .integer_literal, .float_literal, .string_literal => false,
        else => true,
    };
}

// the rest of a `??=` on two operands [a, b] with the current value above
// them: when it is null, the right side is stored with `store` (which takes
// [a, b, value] and leaves the value, set_prop_dynamic after a swap);
// otherwise the current value is the result
fn emitCoalesceAssignTail(self: *Compiler, rhs: u32, store: OpCode) Error!void {
    const skip_jump = try self.emitJump(.jump_if_not_null);
    try self.emitOp(.pop);
    try self.compileNode(rhs);
    if (store == .set_prop_dynamic) try self.emitOp(.swap);
    try self.emitOp(store);
    const end_jump = try self.emitJump(.jump);
    try self.patchJump(skip_jump);
    try self.emitOp(.bury);
    try self.emitByte(2);
    try self.emitOp(.pop);
    try self.emitOp(.pop);
    try self.patchJump(end_jump);
}

// whether emitPlaceOperands takes the target
fn isPlaceTarget(self: *Compiler, target_idx: u32) bool {
    const target = self.ast.nodes[target_idx];
    return switch (target.tag) {
        .variable_variable, .property_access, .static_prop_access => true,
        .array_access => target.data.rhs != 0,
        else => false,
    };
}

// [value, operands] -> [result] for `place op= value`: the target is read
// as the operator runs, after the right side, as php does
fn emitPlaceCombine(self: *Compiler, place: Place, op_tag: Token.Tag) Error!void {
    const k = place.operandCount();
    // -> [value, operands, current]
    try emitPlaceRead(self, place, .assign_op);
    // -> [current, value, operands] -> [operands, current, value]
    try self.emitOp(.bury);
    try self.emitByte(k + 1);
    for (0..k) |_| {
        try self.emitOp(.bury);
        try self.emitByte(k + 1);
    }
    try emitCompoundOp(self, op_tag);
    try emitPlaceWrite(self, place, true);
}

const PlaceAccess = enum(u8) { assign_op = 0, inc_dec = 1 };

// [operands] -> [operands, value], the read of a read-modify-write
fn emitPlaceRead(self: *Compiler, place: Place, access: PlaceAccess) Error!void {
    switch (place.operandCount()) {
        1 => try self.emitOp(.dup),
        2 => try self.emitOp(.dup2),
        else => {},
    }
    switch (place) {
        .var_var => try self.emitOp(.get_var_var),
        .array_elem => {
            try self.emitOp(.check_rw_container);
            try self.emitByte(@intFromEnum(access));
            try self.emitOp(.array_get);
        },
        .prop => |name| {
            // a container that is no object is an Error, not a read
            try self.emitOp(.check_rw_container);
            try self.emitByte(2 + @intFromEnum(access));
            try self.emitOp(.get_prop);
            try self.emitU16(name);
        },
        .prop_dyn => {
            try self.emitOp(.check_rw_container);
            try self.emitByte(4 + @intFromEnum(access));
            try self.emitOp(.get_prop_dynamic);
        },
        .static_prop => |sp| {
            // ASSIGN_STATIC_PROP_OP fetches the property for writing
            // (BP_VAR_RW) before the operator runs: a property the scope
            // may not modify is refused there
            if (access == .assign_op) {
                try self.emitOp(.separate_static_prop);
                try self.emitU16(sp.class);
                try self.emitU16(sp.prop);
            }
            try self.emitOp(.get_static_prop);
            try self.emitU16(sp.class);
            try self.emitU16(sp.prop);
        },
        .static_prop_dyn_name => |class| {
            try self.emitOp(.get_static_prop_dyn_name);
            try self.emitU16(class);
        },
        .static_prop_dyn_both => try self.emitOp(.get_static_prop_dyn_both),
    }
}

// stores the value on top of the stack into a place target and pops it:
// [value] -> []. the place's operands are evaluated after the value, as in
// a foreach or destructuring target
pub fn storeTopInPlace(self: *Compiler, target_idx: u32) Error!void {
    const place = (try emitPlaceOperands(self, target_idx, false)) orelse unreachable;
    // [value, operands] -> [operands, value]
    for (0..place.operandCount()) |_| {
        try self.emitOp(.bury);
        try self.emitByte(place.operandCount());
    }
    try emitPlaceWrite(self, place, false);
    try self.emitOp(.pop);
}

// [operands, value] -> [value]. rw marks the write of a read-modify-write
fn emitPlaceWrite(self: *Compiler, place: Place, rw: bool) Error!void {
    switch (place) {
        .var_var => {
            try self.emitOp(.swap);
            try self.emitOp(.set_var_var);
        },
        .array_elem => try self.emitOp(.array_set),
        .prop => |name| {
            try self.emitOp(.set_prop);
            try self.emitU16(name);
        },
        .prop_dyn => {
            try self.emitOp(.swap);
            try self.emitOp(.set_prop_dynamic);
        },
        .static_prop => |sp| {
            try self.emitOp(if (rw) .set_static_prop_rw else .set_static_prop);
            try self.emitU16(sp.class);
            try self.emitU16(sp.prop);
        },
        .static_prop_dyn_name => |class| {
            // set_static_prop_dyn takes [class, name, value]
            try self.emitOp(.constant);
            try self.emitU16(class);
            try self.emitOp(.bury);
            try self.emitByte(2);
            try self.emitOp(.set_static_prop_dyn);
        },
        .static_prop_dyn_both => try self.emitOp(.set_static_prop_dyn),
    }
}

// ++/-- on a place: leaves the new value, or the old one for postfix
fn compilePlaceIncDec(self: *Compiler, place: Place, op_tag: Token.Tag, postfix: bool) Error!void {
    try emitPlaceRead(self, place, .inc_dec);
    if (postfix) {
        try self.emitOp(.dup);
        try self.emitOp(.bury);
        try self.emitByte(place.operandCount() + 1);
    }
    try self.emitOp(if (op_tag == .plus_plus) .inc_value else .dec_value);
    try emitPlaceWrite(self, place, true);
    if (postfix) try self.emitOp(.pop);
}

// the write-context fatals php raises at compile time for an increment or
// decrement whose operand is not a variable
fn checkIncDecTarget(self: *Compiler, target_idx: u32, op_token: u32) Error!void {
    return ensureWritable(self, target_idx, op_token);
}

// zend_ensure_writable_variable
pub fn ensureWritable(self: *Compiler, target_idx: u32, op_token: u32) Error!void {
    switch (self.ast.nodes[target_idx].tag) {
        .call, .pipe_expr => return self.fail(op_token, "Can't use function return value in write context"),
        .method_call, .static_call, .dynamic_static_call, .nullsafe_method_call => return self.fail(op_token, "Can't use method return value in write context"),
        else => {},
    }
    if (isShortCircuited(self, target_idx)) return self.fail(op_token, "Can't use nullsafe operator in write context");
    if (isGlobalsFetch(self, target_idx)) return self.fail(op_token, "$GLOBALS can only be modified using the $GLOBALS[$name] = $value syntax");
    const target = self.ast.nodes[target_idx];
    if (target.tag == .array_push_target and isGlobalsFetch(self, target.data.lhs)) return self.fail(op_token, "Cannot append to $GLOBALS");
    try checkTemporaryBase(self, target_idx, op_token);
}

// is_globals_fetch: the variable $GLOBALS itself
pub fn isGlobalsFetch(self: *Compiler, idx: u32) bool {
    const n = self.ast.nodes[idx];
    return n.tag == .variable and std.mem.eql(u8, self.ast.tokenSlice(n.main_token), "$GLOBALS");
}

// the variables a list assignment writes, as ensureWritable checks them
fn ensureListWritable(self: *Compiler, idx: u32, op_token: u32) Error!void {
    if (stack_grow.needed()) return stack_grow.call(ensureListWritable, .{ self, idx, op_token }) orelse self.stackExhausted();
    if (idx == 0) return;
    const n = self.ast.nodes[idx];
    switch (n.tag) {
        .list_destructure, .array_literal => for (self.ast.extraSlice(n.data.lhs)) |slot| try ensureListWritable(self, slot, op_token),
        .array_element => try ensureListWritable(self, n.data.lhs, op_token),
        .ref_target => {
            if (isGlobalsFetch(self, n.data.lhs)) return self.fail(op_token, "Cannot assign reference to non referenceable value");
            try ensureListWritable(self, n.data.lhs, op_token);
        },
        else => if (isGlobalsFetch(self, idx)) return self.fail(op_token, "$GLOBALS can only be modified using the $GLOBALS[$name] = $value syntax"),
    }
}

// zend_compile_var_inner in a write context: the innermost container of a
// dimension or property chain must be a variable or a call's result
pub fn checkTemporaryBase(self: *Compiler, target_idx: u32, op_token: u32) Error!void {
    var idx = target_idx;
    var chained = false;
    var via_prop = false;
    while (true) {
        const n = self.ast.nodes[idx];
        // php 8.6 (ZEND_CONST_OBJECT_FETCH): a constant under a property
        // fetch, through any dimensions, is fetched as the object it holds
        if (via_prop and isConstantFetch(self, idx)) return;
        switch (n.tag) {
            .array_access, .array_push_target => {
                idx = n.data.lhs;
                chained = true;
            },
            .property_access, .nullsafe_property_access => {
                idx = n.data.lhs;
                chained = true;
                via_prop = true;
            },
            .grouped_expr => idx = n.data.lhs,
            // zend_separate_if_call_and_write: a builtin compiled to an
            // instruction gives a temporary, which can't be written into
            .call => if (chained and builtinInstructionCall(self, n, true)) return self.fail(op_token, "Cannot use result of built-in function in write context") else return,
            .variable, .variable_variable, .method_call, .nullsafe_method_call, .static_call, .dynamic_static_call, .pipe_expr => return,
            // Class::$p is a variable, Class::C (the same node) a constant
            .static_prop_access => {
                const member = if (n.main_token != 0) self.ast.tokenSlice(n.main_token) else "$";
                if (member.len > 0 and member[0] == '$') return;
                if (chained) return self.fail(op_token, "Cannot use temporary expression in write context");
                return;
            },
            else => {
                if (chained) return self.fail(op_token, "Cannot use temporary expression in write context");
                return;
            },
        }
    }
}

// zend_ast_is_short_circuited: a nullsafe link anywhere down the chain
pub fn isShortCircuited(self: *Compiler, target_idx: u32) bool {
    var idx = target_idx;
    while (idx != 0) {
        const n = self.ast.nodes[idx];
        switch (n.tag) {
            .nullsafe_property_access, .nullsafe_method_call => return true,
            .property_access, .array_access, .method_call, .static_prop_access, .static_call, .array_push_target => idx = n.data.lhs,
            else => return false,
        }
    }
    return false;
}

// zend_is_variable_or_call
pub fn isVariableOrCall(self: *Compiler, idx: u32) bool {
    var n = self.ast.nodes[idx];
    while (n.tag == .grouped_expr) n = self.ast.nodes[n.data.lhs];
    return switch (n.tag) {
        .variable, .variable_variable, .array_access, .array_push_target, .property_access, .nullsafe_property_access, .call, .method_call, .nullsafe_method_call, .static_call, .dynamic_static_call, .pipe_expr => true,
        .static_prop_access => n.main_token == 0 or self.ast.tokens[n.main_token].tag == .variable,
        else => false,
    };
}

// zend_can_write_to_variable: what a list() element may write to
pub fn canWriteToVariable(self: *Compiler, idx: u32) bool {
    var base = idx;
    var via_prop = false;
    while (true) {
        const n = self.ast.nodes[base];
        if (n.tag != .array_access and n.tag != .array_push_target and n.tag != .property_access) break;
        via_prop = via_prop or n.tag == .property_access;
        base = n.data.lhs;
    }
    // php 8.6: a property of the object a constant holds
    if (via_prop and isConstantFetch(self, base)) return true;
    return isVariableOrCall(self, base) and !isShortCircuited(self, base);
}

// ZEND_AST_CONST or ZEND_AST_CLASS_CONST: a global constant (true, false and
// null among them) or a class constant, not ::class or a magic constant
fn isConstantFetch(self: *Compiler, idx: u32) bool {
    var n = self.ast.nodes[idx];
    while (n.tag == .grouped_expr) n = self.ast.nodes[n.data.lhs];
    return switch (n.tag) {
        .identifier, .qualified_name, .true_literal, .false_literal, .null_literal, .dynamic_class_const => true,
        .static_prop_access => blk: {
            if (n.main_token == 0) break :blk false;
            const member = self.ast.tokenSlice(n.main_token);
            break :blk member.len > 0 and member[0] != '$' and !std.ascii.eqlIgnoreCase(member, "class");
        },
        else => false,
    };
}

pub fn listHasRef(self: *Compiler, idx: u32) bool {
    if (stack_grow.needed()) return stack_grow.call(listHasRef, .{ self, idx }) orelse false;
    if (idx == 0) return false;
    const n = self.ast.nodes[idx];
    return switch (n.tag) {
        .ref_target => true,
        .list_destructure, .array_literal => for (self.ast.extraSlice(n.data.lhs)) |slot| {
            if (listHasRef(self, slot)) break true;
        } else false,
        .array_element => listHasRef(self, n.data.lhs),
        else => false,
    };
}

// zend_assert_not_short_circuited, for the source of a reference
pub fn assertNotShortCircuited(self: *Compiler, idx: u32, op_token: u32) Error!void {
    if (isShortCircuited(self, idx)) return self.fail(op_token, "Cannot take reference of a nullsafe chain");
}

pub fn compilePrefixOp(self: *Compiler, node: Ast.Node) Error!void {
    const op_tag = self.ast.tokens[node.main_token].tag;

    if (op_tag == .plus_plus or op_tag == .minus_minus) {
        try checkIncDecTarget(self, node.data.lhs, node.main_token);
        const target = self.ast.nodes[node.data.lhs];
        if (target.tag == .array_access and target.data.rhs != 0) {
            // FETCH_DIM_RW then PRE_INC: the container is fetched for
            // writing once and its element stepped in place (an ArrayAccess
            // object's offsetGet value as a temporary, never offsetSet)
            try compileVivifyChainRw(self, target.data.lhs);
            try self.compileNode(target.data.rhs);
            try self.emitOp(if (op_tag == .plus_plus) .array_elem_pre_inc else .array_elem_pre_dec);
            return;
        }
        if (try emitPlaceOperands(self, node.data.lhs, true)) |place| return compilePlaceIncDec(self, place, op_tag, false);
        if (target.tag == .array_push_target) return compileAppendIncDec(self, target, op_tag, false);
        try self.compileNode(node.data.lhs);
        try self.emitOp(if (op_tag == .plus_plus) .inc_value else .dec_value);
        if (target.tag == .variable) {
            const name = self.ast.tokenSlice(target.main_token);
            try self.emitSetVar(name);
        }
        return;
    }

    if (op_tag == .at) {
        try self.emitOp(.silence_begin);
        try self.compileNode(node.data.lhs);
        try self.emitOp(.silence_end);
        return;
    }
    if (op_tag == .kw_clone) {
        try self.compileNode(node.data.lhs);
        try self.emitOp(.clone_obj);
        return;
    }
    try self.compileNode(node.data.lhs);
    switch (op_tag) {
        // php compiles unary `+` as a multiplication by 1, which keeps -0.0
        // and names the operand first in a TypeError
        .plus => {
            try self.emitLiteral(.{ .int = 1 });
            try self.emitOp(.multiply);
        },
        .minus => try self.emitOp(.negate),
        .bang => try self.emitOp(.not),
        .tilde => try self.emitOp(.bit_not),
        else => unreachable,
    }
}

// `++$a[]` / `$a[]++`: the element appended is null, stepped in place; the
// postfix form's value is that null
fn compileAppendIncDec(self: *Compiler, target: Ast.Node, op_tag: Token.Tag, postfix: bool) Error!void {
    try compileVivifyChainRw(self, target.data.lhs);
    try self.emitOp(.append_incdec);
    try self.emitByte(@as(u8, if (op_tag == .plus_plus) 0 else 1) | @as(u8, if (postfix) 2 else 0));
}

pub fn compilePostfixOp(self: *Compiler, node: Ast.Node) Error!void {
    try checkIncDecTarget(self, node.data.lhs, node.main_token);
    const target = self.ast.nodes[node.data.lhs];
    const op_tag = self.ast.tokens[node.main_token].tag;

    if (target.tag == .array_push_target) return compileAppendIncDec(self, target, op_tag, true);
    if (target.tag == .array_access) {
        // COW: vivify-load the base so a shared array is separated (and written
        // back to its slot) before the in-place element inc/dec; the
        // containers are fetched for RW
        try compileVivifyChainRw(self, target.data.lhs);
        try self.compileNode(target.data.rhs);
        try self.emitOp(if (op_tag == .plus_plus) .array_elem_inc else .array_elem_dec);
        return;
    }
    if (try emitPlaceOperands(self, node.data.lhs, true)) |place| return compilePlaceIncDec(self, place, op_tag, true);

    // the variable is read once: the read is the expression's value and the
    // stepped copy goes back into the variable
    try self.compileNode(node.data.lhs);
    if (target.tag != .variable) {
        try self.compileNode(node.data.lhs);
        try self.emitOp(if (op_tag == .plus_plus) .inc_value else .dec_value);
        return;
    }
    try self.emitOp(.dup);
    try self.emitOp(if (op_tag == .plus_plus) .inc_value else .dec_value);
    try self.emitSetVar(self.ast.tokenSlice(target.main_token));
    try self.emitOp(.pop);
}

// the truth of a literal operand, which php's zend_compile_short_circuiting
// decides at compile time: `0 && x` is false without compiling x at all
fn literalTruth(self: *Compiler, idx: u32) ?bool {
    if (stack_grow.needed()) return stack_grow.call(literalTruth, .{ self, idx }) orelse null;
    const n = self.ast.nodes[idx];
    switch (n.tag) {
        .grouped_expr => return literalTruth(self, n.data.lhs),
        .true_literal => return true,
        .false_literal, .null_literal => return false,
        .integer_literal, .float_literal => return self.evalConstExpr(idx).isTruthy(),
        .string_literal => {
            const raw = self.ast.tokenSlice(n.main_token);
            if (raw.len < 2 or raw[0] != '\'') return null;
            return self.evalConstExpr(idx).isTruthy();
        },
        else => return null,
    }
}

// a left-nested `&&` or `||` chain: the spine is walked in a loop, as
// compileBinaryChain does, the innermost operation compiled as the recursion
// would (from its own node's start) and each one above it adding its
// short-circuit jump and right operand
fn compileShortCircuitChain(self: *Compiler, top: Ast.Node, comptime is_and: bool) Error!void {
    var spine: std.ArrayListUnmanaged(Ast.Node) = .empty;
    defer spine.deinit(self.allocator);
    var n = top;
    while (self.ast.nodes[n.data.lhs].tag == top.tag) {
        try spine.append(self.allocator, n);
        n = self.ast.nodes[n.data.lhs];
    }
    self.current_source_offset = self.ast.tokens[n.main_token].start;
    if (is_and) try compileLogicalAndOne(self, n) else try compileLogicalOrOne(self, n);
    var i = spine.items.len;
    while (i > 0) {
        i -= 1;
        const s = spine.items[i];
        const end_jump = try self.emitJump(if (is_and) .jump_if_false else .jump_if_true);
        try self.emitOp(.pop_boundary);
        try self.compileNode(s.data.rhs);
        try self.patchJump(end_jump);
        try self.emitOp(.cast_bool);
    }
}

pub fn compileLogicalAnd(self: *Compiler, node: Ast.Node) Error!void {
    if (self.ast.nodes[node.data.lhs].tag == .logical_and) return compileShortCircuitChain(self, node, true);
    return compileLogicalAndOne(self, node);
}

pub fn compileLogicalOr(self: *Compiler, node: Ast.Node) Error!void {
    if (self.ast.nodes[node.data.lhs].tag == .logical_or) return compileShortCircuitChain(self, node, false);
    return compileLogicalOrOne(self, node);
}

fn compileLogicalAndOne(self: *Compiler, node: Ast.Node) Error!void {
    if (literalTruth(self, node.data.lhs) == false) {
        try self.emitOp(.op_false);
        return;
    }
    try self.compileNode(node.data.lhs);
    const end_jump = try self.emitJump(.jump_if_false);
    try self.emitOp(.pop_boundary);
    try self.compileNode(node.data.rhs);
    try self.patchJump(end_jump);
    try self.emitOp(.cast_bool);
}

fn compileLogicalOrOne(self: *Compiler, node: Ast.Node) Error!void {
    if (literalTruth(self, node.data.lhs) == true) {
        try self.emitOp(.op_true);
        return;
    }
    try self.compileNode(node.data.lhs);
    const end_jump = try self.emitJump(.jump_if_true);
    try self.emitOp(.pop_boundary);
    try self.compileNode(node.data.rhs);
    try self.patchJump(end_jump);
    try self.emitOp(.cast_bool);
}

pub fn compileNullCoalesce(self: *Compiler, node: Ast.Node) Error!void {
    // PHP's `??` uses isset() semantics on the LHS rather than a plain null
    // compare: an undefined array key or out-of-bounds string offset should
    // route through to the RHS even though `array_get` would normally
    // synthesize "" or push a warning. For nested array_access chains we
    // emit array_get_coalesce all the way down so intermediate misses don't
    // warn either
    try compileCoalesceFetch(self, node.data.lhs);
    const end_jump = try self.emitJump(.jump_if_not_null);
    try self.emitOp(.pop);
    try self.compileNode(node.data.rhs);
    try self.patchJump(end_jump);
}

// the container of an isset/empty/?? fetch: `$this` there is php's FETCH_THIS
// (or an UNUSED op1), which throws outside an object even under isset
fn compileCoalesceContainer(self: *Compiler, node_idx: u32) Error!void {
    const n = self.ast.nodes[node_idx];
    if (n.tag == .variable and std.mem.eql(u8, self.ast.tokenSlice(n.main_token), "$this")) {
        const saved = self.quiet_reads;
        self.quiet_reads = false;
        defer self.quiet_reads = saved;
        return self.compileNode(node_idx);
    }
    return compileCoalesceFetch(self, node_idx);
}

fn compileCoalesceFetch(self: *Compiler, node_idx: u32) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compileCoalesceFetch, .{ self, node_idx }) orelse self.stackExhausted();
    const n = self.ast.nodes[node_idx];
    if (n.tag == .array_access) {
        try compileCoalesceContainer(self, n.data.lhs);
        try self.compileNode(n.data.rhs);
        try self.emitOp(.array_get_coalesce);
        return;
    }
    // A property read under `??` uses isset-semantics: an
    // uninitialized typed property must read as null, not throw. recurse so a
    // chain `$a->b->c ?? x` is non-throwing all the way down
    if (n.tag == .property_access) {
        try compileCoalesceContainer(self, n.data.lhs);
        if (self.isDynamicProp(n)) {
            try self.compileNode(n.data.rhs);
            try self.emitOp(.get_prop_coalesce_dynamic);
        } else {
            const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(n)) });
            try self.emitOp(.get_prop_coalesce);
            try self.emitU16(name_idx);
        }
        return;
    }
    if (n.tag == .variable_variable) {
        try self.compileNode(n.data.lhs);
        return self.emitOp(.get_var_var_quiet);
    }
    if (n.tag == .variable) {
        const saved = self.quiet_reads;
        self.quiet_reads = true;
        defer self.quiet_reads = saved;
        return self.compileNode(node_idx);
    }
    if (n.tag == .nullsafe_property_access) return compileNullsafePropertyFetch(self, n, true);
    if (n.tag == .static_prop_access) return compileStaticPropRead(self, n, true);
    try self.compileNode(node_idx);
}

// a property, static property or ${...} variable fetched so that its array
// is no longer shared with other holders (FE_RESET_RW's separation), without
// creating anything. false for other expressions
pub fn compileSeparatedFetch(self: *Compiler, node_idx: u32) Error!bool {
    const node = self.ast.nodes[node_idx];
    switch (node.tag) {
        .property_access => {
            try self.compileNode(node.data.lhs);
            if (self.isDynamicProp(node)) {
                try self.compileNode(node.data.rhs);
            } else {
                try self.emitLiteral(.{ .string = Value.String.borrowed(self.propName(node)) });
            }
            try self.emitOp(.separate_prop_array);
            try self.emitOp(.get_prop_coalesce_dynamic);
        },
        .static_prop_access => {
            if (node.main_token == 0 or self.ast.nodes[node.data.lhs].tag == .variable) return false;
            const class_name = try staticClassOperand(self, self.ast.nodes[node.data.lhs]);
            var prop_name = self.ast.tokenSlice(node.main_token);
            if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
            try self.emitOp(.separate_static_prop);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
            try self.compileNode(node_idx);
        },
        .variable_variable => {
            try self.compileNode(node.data.lhs);
            try self.emitOp(.separate_var_var);
        },
        else => return false,
    }
    return true;
}

// Descend through dimensions, but stop at object interiors: mutating
// $o->restricted->field[k] does not mutate $o->restricted itself.
// the container of an unset($c[..][k]): every array on the path is
// separated from its co-holders (the root by the caller for a variable),
// and nothing missing is created
// the object an unset reaches a property through: a property on the way is
// fetched for unset (FETCH_OBJ_UNSET), anything else read
fn compileUnsetPropBase(self: *Compiler, node_idx: u32) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compileUnsetPropBase, .{ self, node_idx }) orelse self.stackExhausted();
    const node = self.ast.nodes[node_idx];
    // an element on an unset's path is fetched for unsetting
    // (FETCH_DIM_UNSET): a missing one is null without a warning, and a
    // string offset can't hold the property
    if (node.tag == .array_access and node.data.rhs != 0 and !isGlobalsFetch(self, node.data.lhs)) {
        try compileUnsetDimensionBase(self, node.data.lhs);
        try self.compileNode(node.data.rhs);
        try self.emitOp(.array_get_unset);
        return;
    }
    // FETCH_STATIC_PROP_UNSET: an uninitialized typed property is no
    // object to unset from, not an error
    if (node.tag == .static_prop_access and node.main_token != 0 and std.mem.startsWith(u8, self.ast.tokenSlice(node.main_token), "$"))
        return compileUnsetDimensionBase(self, node_idx);
    if (node.tag != .property_access or self.isDynamicProp(node)) return self.compileNode(node_idx);
    try compileUnsetPropBase(self, node.data.lhs);
    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(node)) });
    try self.emitOp(.fetch_prop_unset);
    try self.emitU16(name_idx);
    try self.emitOp(.get_prop);
    try self.emitU16(name_idx);
}

fn compileUnsetDimensionBase(self: *Compiler, node_idx: u32) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compileUnsetDimensionBase, .{ self, node_idx }) orelse self.stackExhausted();
    const node = self.ast.nodes[node_idx];
    if (node.tag == .array_access) {
        try compileUnsetDimensionBase(self, node.data.lhs);
        try self.compileNode(node.data.rhs);
        try self.emitOp(.array_get_unset);
    } else if (node.tag == .property_access) {
        try compileUnsetPropBase(self, node.data.lhs);
        if (self.isDynamicProp(node)) {
            try self.compileNode(node.data.rhs);
        } else {
            try self.emitLiteral(.{ .string = Value.String.borrowed(self.propName(node)) });
        }
        try self.emitOp(.check_prop_dimension);
        try self.emitOp(.separate_prop_array);
        try self.emitOp(.get_prop_coalesce_dynamic);
    } else if (node.tag == .static_prop_access and node.main_token != 0 and self.ast.nodes[node.data.lhs].tag != .variable) {
        const class_name = try staticClassOperand(self, self.ast.nodes[node.data.lhs]);
        var prop_name = self.ast.tokenSlice(node.main_token);
        if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
        try self.emitOp(.separate_static_prop_unset);
        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
        try compileCoalesceFetch(self, node_idx);
    } else if (node.tag == .variable and !std.mem.eql(u8, self.ast.tokenSlice(node.main_token), "$this")) {
        // the root variable is fetched for unset, which warns when it is
        // undefined
        try self.compileNode(node_idx);
    } else {
        try compileCoalesceFetch(self, node_idx);
    }
}

pub fn compileTernary(self: *Compiler, node: Ast.Node) Error!void {
    const then_node = self.ast.extra_data[node.data.rhs];
    const else_node = self.ast.extra_data[node.data.rhs + 1];

    // zend_compile_conditional: a ternary in an unparenthesized ternary's
    // condition is refused, except two short ones
    const cond = self.ast.nodes[node.data.lhs];
    if (cond.tag == .ternary) {
        const inner_full = self.ast.extra_data[cond.data.rhs] != 0;
        if (inner_full and then_node != 0) return self.fail(node.main_token, "Unparenthesized `a ? b : c ? d : e` is not supported. Use either `(a ? b : c) ? d : e` or `a ? b : (c ? d : e)`");
        if (inner_full) return self.fail(node.main_token, "Unparenthesized `a ? b : c ?: d` is not supported. Use either `(a ? b : c) ?: d` or `a ? b : (c ?: d)`");
        if (then_node != 0) return self.fail(node.main_token, "Unparenthesized `a ?: b ? c : d` is not supported. Use either `(a ?: b) ? c : d` or `a ?: (b ? c : d)`");
    }

    try self.compileNode(node.data.lhs);

    if (then_node != 0) {
        const else_jump = try self.emitJump(.jump_if_false);
        try self.emitOp(.pop_boundary);
        try self.compileNode(then_node);
        const end_jump = try self.emitJump(.jump);
        try self.patchJump(else_jump);
        try self.emitOp(.pop_boundary);
        try self.compileNode(else_node);
        try self.patchJump(end_jump);
    } else {
        // short ternary: $a ?: $b - reuse the condition value if truthy
        const end_jump = try self.emitJump(.jump_if_true);
        try self.emitOp(.pop_boundary);
        try self.compileNode(else_node);
        try self.patchJump(end_jump);
    }
}

// natives that mutate their array argument in place (arg 0). under COW the
// caller's variable may share that array, so the arg must be separated first.
// the compiler emits a separating vivify-load (ensure_array_local) for arg 0
// when the arg is a simple variable / array element, which writes the unshared
// array back to the slot and pushes it - the native then mutates an unshared
// array and the caller's variable reflects the result
fn cowByRefArg0(name: []const u8) bool {
    return @import("../stdlib/byref_args.zig").arg0IsByRef(name);
}

// an lvalue argument (variable, property or dimension chain) is lowered as
// its ordinary read preceded by a guard that names the call it feeds. the
// runtime resolves the callee's by-reference intent for that position before
// the read runs: by value leaves the read untouched, otherwise the read
// records provenance the call binds from. the call opcode is not placed until
// every argument is emitted, so the guards' delta fields are patched afterwards
pub const ArgGuards = std.ArrayListUnmanaged(u32);

pub const ArgPos = struct {
    pub const spread: u8 = 0xFF;
    pub const named: u8 = 0xFE;
    pub const max: u8 = 0xFD;
};

// by_value: the compiler knows the callee takes this argument by value
const ArgGuard = struct { pos: u8, guards: *ArgGuards, by_value: bool = false };

fn emitArgGuard(self: *Compiler, guard: ArgGuard, op: OpCode) Error!void {
    try self.noteFarForm(op);
    try self.emitOp(op);
    try guard.guards.append(self.allocator, @intCast(self.chunk.offset()));
    try self.emitU16(0);
    try self.emitByte(guard.pos);
}

fn patchArgGuards(self: *Compiler, guards: *ArgGuards, call_ip: usize) Error!void {
    defer guards.deinit(self.allocator);
    for (guards.items) |field| try self.setDistance(field, call_ip - field);
}

const CallOperands = struct { a: ?u16 = null, b: ?u16 = null, argc: ?u8 = null };

fn emitCallOp(self: *Compiler, guards: *ArgGuards, op: OpCode, operands: CallOperands) Error!void {
    const call_ip = self.chunk.offset();
    try self.emitOp(op);
    if (operands.a) |a| try self.emitU16(a);
    if (operands.b) |b| try self.emitU16(b);
    if (operands.argc) |argc| try self.emitByte(argc);
    try patchArgGuards(self, guards, call_ip);
}

// one argument of a call. $GLOBALS itself is no variable since php 8.1 (a
// read-only copy), so sent where the callee takes a reference it is a value
fn compileArg(self: *Compiler, arg_idx: u32, guard: ArgGuard) Error!void {
    const arg = self.ast.nodes[arg_idx];
    if (arg.tag == .variable and std.mem.eql(u8, self.ast.tokenSlice(arg.main_token), "$GLOBALS")) {
        try self.compileNode(arg_idx);
        return emitValueGuard(self, guard, .arg_value);
    }
    // zend_compile_args: a chain a nullsafe operator may cut short is a
    // value, which a by-reference parameter refuses
    const is_call = switch (arg.tag) {
        .method_call, .nullsafe_method_call, .static_call => true,
        else => false,
    };
    if (!is_call and isShortCircuited(self, arg_idx)) {
        try self.compileNode(arg_idx);
        return emitValueGuard(self, guard, .arg_value);
    }
    return compileArgLvalue(self, arg_idx, guard);
}

fn compileArgLvalue(self: *Compiler, arg_idx: u32, guard: ArgGuard) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compileArgLvalue, .{ self, arg_idx, guard }) orelse self.stackExhausted();
    const arg = self.ast.nodes[arg_idx];
    // an argument the callee takes by value is php's plain read (SEND_VAR)
    if (guard.by_value and (arg.tag == .array_access or arg.tag == .property_access) and try compileDelayedReadChain(self, arg)) return;
    switch (arg.tag) {
        .property_access => try compilePropertyFetch(self, arg, guard),
        .array_access => {
            if (isTemporaryContainer(self, arg.data.lhs)) {
                try self.compileNode(arg.data.lhs);
                if (!guard.by_value) try emitArgGuard(self, guard, .arg_temp_container);
            } else if (isCallContainer(self, arg.data.lhs)) {
                // a call's result is the container (FETCH_DIM_FUNC_ARG on
                // the VAR), not the argument: nothing is sent for it
                try self.compileNode(arg.data.lhs);
            } else try compileArgLvalue(self, arg.data.lhs, guard);
            try self.compileNode(arg.data.rhs);
            try emitArgGuard(self, guard, .arg_guard_dim);
            try self.emitOp(.array_get);
        },
        .array_push_target => {
            try compileArgLvalue(self, arg.data.lhs, guard);
            try emitArgGuard(self, guard, .arg_append);
        },
        .static_prop_access => {
            const class_node = self.ast.nodes[arg.data.lhs];
            // Class::CONST is a static_prop_access too; a property is `$name`
            const member = if (arg.main_token != 0) self.ast.tokenSlice(arg.main_token) else "";
            const named = member.len > 1 and member[0] == '$' and (class_node.tag == .identifier or class_node.tag == .qualified_name);
            try self.compileNode(arg_idx);
            // a class constant is a value; `$o::$p` a property all the same
            if (!named) {
                if (member.len > 0 and member[0] == '$') return;
                return emitValueGuard(self, guard, .arg_value);
            }
            const prop_name = member[1..];
            try self.emitOp(.arg_guard_static_prop);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(try resolveNodeClassName(self, class_node)) }));
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
            try guard.guards.append(self.allocator, @intCast(self.chunk.offset()));
            try self.emitU16(0);
            try self.emitByte(guard.pos);
        },
        .variable => {
            try self.compileNode(arg_idx);
            try self.noteFarForm(.arg_variable);
            try self.emitOp(.arg_variable);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(self.ast.tokenSlice(arg.main_token)) }));
            try guard.guards.append(self.allocator, @intCast(self.chunk.offset()));
            try self.emitU16(0);
            try self.emitByte(guard.pos);
        },
        else => {
            try self.compileNode(arg_idx);
            // what php sends where the callee takes a reference: a call's
            // result, with a notice unless it returned one, or a value, which
            // is an Error
            switch (argSendKind(self, arg_idx)) {
                .call => try emitValueGuard(self, guard, .arg_call_result),
                .value => try emitValueGuard(self, guard, .arg_value),
                .reference => {
                    // `$b =& $a` sends the reference it made: the variable
                    // it assigned
                    const node = self.ast.nodes[arg_idx];
                    if (node.tag == .assign and self.ast.nodes[node.data.lhs].tag == .variable) {
                        try self.noteFarForm(.arg_variable);
                        try self.emitOp(.arg_variable);
                        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(self.ast.tokenSlice(self.ast.nodes[node.data.lhs].main_token)) }));
                        try guard.guards.append(self.allocator, @intCast(self.chunk.offset()));
                        try self.emitU16(0);
                        try self.emitByte(guard.pos);
                    }
                },
            }
        },
    }
}

// a dimension or property fetch's container that php compiles to a
// temporary: a fetch from it can't be passed by reference
// a container that is a call's result (php's IS_VAR), which a by-reference
// argument's dimension fetch writes into as it is
fn isCallContainer(self: *Compiler, idx: u32) bool {
    var n = self.ast.nodes[idx];
    while (n.tag == .grouped_expr) n = self.ast.nodes[n.data.lhs];
    return switch (n.tag) {
        .call, .method_call, .nullsafe_method_call, .static_call, .dynamic_static_call => true,
        else => false,
    };
}

fn isTemporaryContainer(self: *Compiler, idx: u32) bool {
    var n = self.ast.nodes[idx];
    while (n.tag == .grouped_expr) n = self.ast.nodes[n.data.lhs];
    return switch (n.tag) {
        .variable, .variable_variable, .array_access, .array_push_target, .property_access, .nullsafe_property_access, .method_call, .nullsafe_method_call, .static_call, .dynamic_static_call, .pipe_expr, .new_expr, .new_expr_dynamic, .anonymous_class => false,
        .call => builtinInstructionCall(self, n, true),
        // Class::$p is a variable, Class::C a constant
        .static_prop_access => blk: {
            const member = if (n.main_token != 0) self.ast.tokenSlice(n.main_token) else "$";
            break :blk !(member.len > 0 and member[0] == '$');
        },
        else => true,
    };
}

// a guard for an argument that can't be a reference, unless the compiler
// knows the callee takes it by value (php's SEND_VAL). one carried in a
// call's array (named, or after a spread) finds its position when it runs
fn emitValueGuard(self: *Compiler, guard: ArgGuard, op: OpCode) Error!void {
    if (guard.by_value) return;
    try emitArgGuard(self, guard, op);
}

const SendKind = enum { reference, call, value };

// how zend_compile_args sends an argument that is no plain variable: a call
// (or `new`, include, eval: an IS_VAR) by SEND_VAR_NO_REF, a reference
// assignment as the reference it makes, anything else as a value
fn argSendKind(self: *Compiler, idx: u32) SendKind {
    if (stack_grow.needed()) return stack_grow.call(argSendKind, .{ self, idx }) orelse .value;
    const node = self.ast.nodes[idx];
    return switch (node.tag) {
        .grouped_expr => switch (self.ast.nodes[node.data.lhs].tag) {
            .variable, .variable_variable, .array_access, .property_access, .static_prop_access, .nullsafe_property_access => .reference,
            else => argSendKind(self, node.data.lhs),
        },
        .variable, .variable_variable, .array_access, .array_push_target, .property_access, .static_prop_access, .nullsafe_property_access, .ref_target => .reference,
        .assign => if (self.ast.nodes[node.data.rhs].tag == .ref_target) .reference else .value,
        .call => if (compilesToInstruction(self, node)) .value else .call,
        .method_call, .static_call, .dynamic_static_call, .nullsafe_method_call, .new_expr, .new_expr_dynamic, .anonymous_class, .require_expr => .call,
        else => .value,
    };
}

// zend_try_compile_special_func: a call to one of these builtins compiles
// to an instruction whose result is a temporary, so it is sent as a value
fn compilesToInstruction(self: *Compiler, node: Ast.Node) bool {
    return builtinInstructionCall(self, node, false);
}

// the same for a call in a write context, where chr() and ord() stay calls
pub fn builtinInstructionCall(self: *Compiler, node: Ast.Node, write: bool) bool {
    const callee = self.ast.nodes[node.data.lhs];
    if (callee.tag != .identifier) return false;
    const raw = self.ast.tokenSlice(callee.main_token);
    const qualified = raw.len > 0 and raw[0] == '\\';
    const name = if (qualified) raw[1..] else raw;
    if (std.mem.indexOfScalar(u8, name, '\\') != null) return false;
    if (!qualified and self.namespace.len > 0) return false;
    const args = self.ast.extraSlice(node.data.rhs);
    for (args) |a| if (self.ast.nodes[a].tag == .splat_expr) return false;
    const Special = struct { name: []const u8, args: usize };
    const specials = [_]Special{
        .{ .name = "strlen", .args = 1 },        .{ .name = "is_null", .args = 1 },      .{ .name = "is_bool", .args = 1 },
        .{ .name = "is_long", .args = 1 },       .{ .name = "is_int", .args = 1 },       .{ .name = "is_integer", .args = 1 },
        .{ .name = "is_float", .args = 1 },      .{ .name = "is_double", .args = 1 },    .{ .name = "is_string", .args = 1 },
        .{ .name = "is_array", .args = 1 },      .{ .name = "is_object", .args = 1 },    .{ .name = "is_resource", .args = 1 },
        .{ .name = "is_scalar", .args = 1 },     .{ .name = "boolval", .args = 1 },      .{ .name = "intval", .args = 1 },
        .{ .name = "floatval", .args = 1 },      .{ .name = "doubleval", .args = 1 },    .{ .name = "strval", .args = 1 },
        .{ .name = "defined", .args = 1 },       .{ .name = "chr", .args = 1 },          .{ .name = "ord", .args = 1 },
        .{ .name = "count", .args = 1 },         .{ .name = "sizeof", .args = 1 },       .{ .name = "gettype", .args = 1 },
        .{ .name = "get_called_class", .args = 0 }, .{ .name = "func_num_args", .args = 0 }, .{ .name = "func_get_args", .args = 0 },
        .{ .name = "array_key_exists", .args = 2 },
    };
    if (write and (std.ascii.eqlIgnoreCase(name, "chr") or std.ascii.eqlIgnoreCase(name, "ord"))) return false;
    for (specials) |sp| if (args.len == sp.args and std.ascii.eqlIgnoreCase(name, sp.name)) return true;
    return std.ascii.eqlIgnoreCase(name, "get_class") and args.len <= 1;
}

// whether php already knows, while compiling a call, that the callee takes
// the argument at pos by value: an internal function, or one declared at the
// top of this file before the call. an unqualified name inside a namespace
// is resolved only when the call runs
fn argKnownByValue(self: *Compiler, raw_name: []const u8, pos: usize, call_token: u32) bool {
    const qualified = raw_name.len > 0 and raw_name[0] == '\\';
    const name = if (qualified) raw_name[1..] else raw_name;
    if (std.mem.indexOfScalar(u8, name, '\\') != null) return false;
    if (!qualified and self.namespace.len > 0) return false;
    for (self.ast.extraSlice(self.ast.nodes[0].data.lhs)) |stmt| {
        const decl = self.ast.nodes[stmt];
        if (decl.tag != .function_decl or decl.main_token > call_token) continue;
        if (!std.ascii.eqlIgnoreCase(self.ast.tokenSlice(decl.main_token), name)) continue;
        const params = self.ast.extraSlice(decl.data.lhs);
        if (pos < params.len) return self.ast.nodes[params[pos]].data.rhs & 2 == 0;
        if (params.len == 0) return true;
        const last = self.ast.nodes[params[params.len - 1]].data.rhs;
        return last & 1 == 0 or last & 2 == 0;
    }
    var lower_buf: [128]u8 = undefined;
    if (name.len > lower_buf.len) return false;
    const sig = native_signatures.map.get(std.ascii.lowerString(&lower_buf, name)) orelse return false;
    if (pos < sig.params.len) return !sig.params[pos].by_ref;
    if (sig.params.len == 0) return true;
    const last = sig.params[sig.params.len - 1];
    return !last.variadic or !last.by_ref;
}

const native_signatures = @import("../stdlib/native_params_generated.zig");

fn compileArgs(self: *Compiler, args: []const u32) Error!ArgGuards {
    return compileArgsFor(self, args, null);
}

const KnownCallee = struct { raw_name: []const u8, token: u32 };

fn compileArgsFor(self: *Compiler, args: []const u32, callee: ?KnownCallee) Error!ArgGuards {
    // a nullsafe chain in an argument ends there, not at the call's chain
    const chain = self.nullsafe_chain_jumps;
    self.nullsafe_chain_jumps = null;
    defer self.nullsafe_chain_jumps = chain;
    var guards: ArgGuards = .empty;
    errdefer guards.deinit(self.allocator);
    for (args, 0..) |arg, i| {
        const pos: u8 = if (i <= ArgPos.max) @intCast(i) else ArgPos.spread;
        const by_value = if (callee) |c| argKnownByValue(self, c.raw_name, i, c.token) else false;
        try compileArg(self, arg, .{ .pos = pos, .guards = &guards, .by_value = by_value });
    }
    return guards;
}

pub fn compileCall(self: *Compiler, node: Ast.Node) Error!void {
    const callee = self.ast.nodes[node.data.lhs];
    if (isAssertCall(self, callee)) return compileAssert(self, node);
    return compileCallPlain(self, node);
}

// a call php compiles with zend_compile_assert: `assert` unqualified (which
// may still find a namespaced assert() at run time) or `\assert`
fn isAssertCall(self: *Compiler, callee: Ast.Node) bool {
    if (callee.tag == .identifier) {
        const raw = self.ast.tokenSlice(callee.main_token);
        return std.ascii.eqlIgnoreCase(raw, "assert") and self.use_fn_aliases.get(raw) == null;
    }
    if (callee.tag != .qualified_name or callee.data.rhs != 1) return false;
    const parts = self.ast.extraSlice(callee.data.lhs);
    return parts.len == 1 and std.ascii.eqlIgnoreCase(self.ast.tokenSlice(parts[0]), "assert");
}

// zend_compile_assert: the call runs only while zend.assertions is 1
// (assert_check skips it, leaving true), and a call with only the assertion
// gets "assert(<the assertion as source>)" as its description
fn compileAssert(self: *Compiler, node: Ast.Node) Error!void {
    const callee = self.ast.nodes[node.data.lhs];
    const args = self.ast.extraSlice(node.data.rhs);
    const check = try self.emitJump(.assert_check);
    const arg_tag = if (args.len == 1) self.ast.nodes[args[0]].tag else Ast.Node.Tag.splat_expr;
    if (arg_tag == .splat_expr) {
        try compileCallPlain(self, node);
        try self.patchJump(check);
        return;
    }
    const message = try @import("ast_export.zig").assertMessage(self.allocator, self.ast, args[0]);
    try self.string_allocs.append(self.allocator, message);
    const call_offset = self.current_source_offset;
    const name = if (callee.tag == .identifier) self.resolveFunctionName(self.ast.tokenSlice(callee.main_token)) else "assert";
    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
    const message_idx = try self.addConstant(.{ .string = Value.String.borrowed(message) });
    if (arg_tag == .named_arg) {
        // a named assertion gets a named description, as positional after
        // named isn't allowed
        var guards = try emitSpreadArgs(self, args);
        try self.emitLiteral(.{ .string = Value.String.borrowed("description") });
        try self.emitConstant(message_idx);
        try self.emitOp(.arg_array_set);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .call_spread, .{ .a = name_idx });
    } else {
        var guards = try compileArgsFor(self, args, null);
        try self.emitConstant(message_idx);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .call, .{ .a = name_idx, .argc = 2 });
    }
    try self.patchJump(check);
}

fn compileCallPlain(self: *Compiler, node: Ast.Node) Error!void {
    const callee = self.ast.nodes[node.data.lhs];
    const args = self.ast.extraSlice(node.data.rhs);

    if (callee.tag == .identifier and std.mem.eql(u8, self.ast.tokenSlice(callee.main_token), "unset")) {
        try compileUnset(self, args);
        return;
    }

    if (callee.tag == .identifier and std.mem.eql(u8, self.ast.tokenSlice(callee.main_token), "empty")) {
        // empty() uses isset semantics for the read so undefined keys/props
        // don't warn; the result is "not truthy" rather than "isset"
        if (args.len == 1) {
            const arg = self.ast.nodes[args[0]];
            // an array element or static-name property read uses isset-
            // semantics here: an undefined key or an uninitialized typed
            // property must not warn/throw, just count as empty
            if (arg.tag == .array_access) {
                try compileCoalesceContainer(self, arg.data.lhs);
                try self.compileNode(arg.data.rhs);
                try self.emitOp(.array_get_empty);
                try self.emitOp(.cast_bool);
                try self.emitOp(.not);
                return;
            }
            if (arg.tag == .property_access) {
                try compileCoalesceContainer(self, arg.data.lhs);
                if (self.isDynamicProp(arg)) {
                    try self.compileNode(arg.data.rhs);
                    try self.emitOp(.empty_prop_probe);
                    try self.emitByte(1);
                    try self.emitOp(.get_prop_coalesce_dynamic);
                } else {
                    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(arg)) });
                    try self.emitOp(.empty_prop_probe);
                    try self.emitByte(0);
                    try self.emitOp(.get_prop_coalesce);
                    try self.emitU16(name_idx);
                }
                try self.emitOp(.cast_bool);
                try self.emitOp(.not);
                return;
            }
            if (arg.tag == .variable or arg.tag == .static_prop_access or arg.tag == .nullsafe_property_access) {
                try compileCoalesceFetch(self, args[0]);
                try self.emitOp(.cast_bool);
                try self.emitOp(.not);
                return;
            }
        }
    }

    if (callee.tag == .identifier and std.mem.eql(u8, self.ast.tokenSlice(callee.main_token), "isset")) {
        // zend_compile_isset_or_empty: only a variable has a value to test
        for (args) |arg_idx| {
            var arg = self.ast.nodes[arg_idx];
            while (arg.tag == .grouped_expr) arg = self.ast.nodes[arg.data.lhs];
            const variable = switch (arg.tag) {
                .variable, .variable_variable, .array_access, .array_push_target, .property_access, .nullsafe_property_access => true,
                .static_prop_access => arg.main_token == 0 or self.ast.tokens[arg.main_token].tag == .variable,
                else => false,
            };
            if (!variable) return self.fail(callee.main_token, "Cannot use isset() on the result of an expression (you can use \"null !== expression\" instead)");
        }
        if (args.len > 0) {
            var end_jumps: [16]usize = undefined;
            var jump_count: usize = 0;
            for (args, 0..) |arg_idx, i| {
                const arg = self.ast.nodes[arg_idx];
                if (arg.tag == .property_access) {
                    if (self.isDynamicProp(arg)) {
                        try compileCoalesceContainer(self, arg.data.lhs);
                        try self.compileNode(arg.data.rhs);
                        try self.emitOp(.isset_prop_dynamic);
                    } else {
                        try compileCoalesceContainer(self, arg.data.lhs);
                        const prop_name = self.propName(arg);
                        const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(prop_name) });
                        try self.emitOp(.isset_prop);
                        try self.emitU16(prop_idx);
                    }
                } else if (arg.tag == .array_access) {
                    // Fetch each chain link once: hooks are reads, not a separate
                    // existence probe followed by another getter invocation.
                    try compileCoalesceContainer(self, arg.data.lhs);
                    try self.compileNode(arg.data.rhs);
                    try self.emitOp(.isset_index);
                } else {
                    try compileCoalesceFetch(self, arg_idx);
                    try self.emitOp(.op_null);
                    try self.emitOp(.not_identical);
                }
                if (i < args.len - 1 and jump_count < end_jumps.len) {
                    end_jumps[jump_count] = try self.emitJump(.jump_if_false);
                    jump_count += 1;
                    try self.emitOp(.pop);
                }
            }
            for (end_jumps[0..jump_count]) |j| try self.patchJump(j);
            return;
        }
    }

    if (!hasSplatOrNamed(self.ast, args) and isGlobalFunction(self, callee, "sprintf") and try compileSprintfRope(self, args)) return;
    if (!hasSplatOrNamed(self.ast, args) and isGlobalFunction(self, callee, "printf") and try compilePrintfRope(self, args)) return;
    if (!hasSplatOrNamed(self.ast, args) and isGlobalFunction(self, callee, "array_map") and try compileArrayMapLoop(self, node, args)) return;

    if (callee.tag == .property_access and callee.main_token == 0) try checkMethodName(self, callee.data.rhs);
    if (hasSplatOrNamed(self.ast, args)) {
        // the call is on the line it starts on, as without spread or names
        var call_offset = self.current_source_offset;
        if (callee.tag == .identifier) call_offset = self.ast.tokens[callee.main_token].start;
        if (callee.tag == .qualified_name) {
            const parts = self.ast.extraSlice(callee.data.lhs);
            if (parts.len > 0) call_offset = self.ast.tokens[parts[0]].start;
        }
        if (callee.tag == .property_access and self.isDynamicProp(callee)) {
            try self.compileNode(callee.data.lhs);
            if (callee.main_token == 0) {
                try self.compileNode(callee.data.rhs);
            } else {
                const prop_node = self.ast.nodes[callee.data.rhs];
                const var_name = self.ast.tokenSlice(prop_node.main_token);
                try self.emitGetVar(var_name);
            }
            var guards = try emitSpreadArgs(self, args);
            self.current_source_offset = call_offset;
            try emitCallOp(self, &guards, .method_call_dynamic_spread, .{});
        } else if (callee.tag == .identifier) {
            const raw_name = self.ast.tokenSlice(callee.main_token);
            const name = try self.callTargetName(raw_name, self.resolveFunctionName(raw_name));
            const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
            var guards = try emitSpreadArgs(self, args);
            self.current_source_offset = call_offset;
            try emitCallOp(self, &guards, .call_spread, .{ .a = idx });
        } else if (callee.tag == .qualified_name) {
            const parts = self.ast.extraSlice(callee.data.lhs);
            const fqn = try self.buildQualifiedString(parts);
            const name = try self.callTargetName(null, try self.resolveQualifiedNonClassName(fqn, callee.data.rhs));
            const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
            var guards = try emitSpreadArgs(self, args);
            self.current_source_offset = call_offset;
            try emitCallOp(self, &guards, .call_spread, .{ .a = idx });
        } else if (callee.tag == .static_prop_access and callee.main_token != 0 and self.ast.tokens[callee.main_token].tag == .variable) {
            const class_node = self.ast.nodes[callee.data.lhs];
            const var_name = self.ast.tokenSlice(callee.main_token);
            if (class_node.tag == .variable) {
                try compileClassRef(self, callee.data.lhs);
            } else {
                const class_name = try resolveNodeClassName(self, class_node);
                const cn_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
                try self.emitOp(.constant);
                try self.emitU16(cn_idx);
            }
            try self.emitGetVar(var_name);
            var guards = try emitSpreadArgs(self, args);
            self.current_source_offset = call_offset;
            try emitCallOp(self, &guards, .static_call_dyn_both_spread, .{});
        } else {
            // the callable is evaluated before its arguments (php's
            // INIT_DYNAMIC_CALL), so their guards find it below the array,
            // and goes on top for call_indirect_spread's pop order
            try self.compileNode(node.data.lhs);
            var guards = try emitSpreadArgs(self, args);
            try self.emitOp(.swap);
            self.current_source_offset = call_offset;
            try emitCallOp(self, &guards, .call_indirect_spread, .{});
        }
    } else if (callee.tag == .identifier) {
        // a call is on the line of its name, wherever its arguments start
        const raw_name = self.ast.tokenSlice(callee.main_token);
        const call_offset = if (std.ascii.eqlIgnoreCase(raw_name, "eval") and args.len == 1) argumentOffset(self, args[0]) else self.ast.tokens[callee.main_token].start;
        const name = try self.callTargetName(raw_name, self.resolveFunctionName(raw_name));
        for (args, 0..) |arg, i| {
            const arg_node = self.ast.nodes[arg];
            if (arg_node.tag == .array_push_target and argKnownByValue(self, raw_name, i, callee.main_token))
                return self.fail(arg_node.main_token, "Cannot use [] for reading");
        }
        var guards = try compileArgsFor(self, args, .{ .raw_name = raw_name, .token = callee.main_token });
        self.current_source_offset = call_offset;
        const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
        try emitCallOp(self, &guards, .call, .{ .a = idx, .argc = @intCast(args.len) });
    } else if (callee.tag == .qualified_name) {
        const parts = self.ast.extraSlice(callee.data.lhs);
        const call_offset = if (parts.len > 0) self.ast.tokens[parts[0]].start else self.current_source_offset;
        const fqn = try self.buildQualifiedString(parts);
        const name = try self.callTargetName(null, try self.resolveQualifiedNonClassName(fqn, callee.data.rhs));
        var guards = try compileArgs(self, args);
        self.current_source_offset = call_offset;
        const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
        try emitCallOp(self, &guards, .call, .{ .a = idx, .argc = @intCast(args.len) });
    } else if (callee.tag == .property_access and self.isDynamicProp(callee)) {
        const call_offset = self.current_source_offset;
        try self.compileNode(callee.data.lhs);
        if (callee.main_token == 0) {
            try self.compileNode(callee.data.rhs);
        } else {
            const prop_node = self.ast.nodes[callee.data.rhs];
            const var_name = self.ast.tokenSlice(prop_node.main_token);
            try self.emitGetVar(var_name);
        }
        var guards = try compileArgs(self, args);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .method_call_dynamic, .{ .argc = @intCast(args.len) });
    } else if (callee.tag == .static_prop_access and callee.main_token != 0 and self.ast.tokens[callee.main_token].tag == .variable) {
        const call_offset = self.current_source_offset;
        const class_node = self.ast.nodes[callee.data.lhs];
        const var_name = self.ast.tokenSlice(callee.main_token);
        if (class_node.tag == .variable) {
            try compileClassRef(self, callee.data.lhs);
            try self.emitGetVar(var_name);
            var guards = try compileArgs(self, args);
            self.current_source_offset = call_offset;
            try emitCallOp(self, &guards, .static_call_dyn_both, .{ .argc = @intCast(args.len) });
        } else {
            const class_name = try resolveNodeClassName(self, class_node);
            const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
            try self.emitGetVar(var_name);
            var guards = try compileArgs(self, args);
            self.current_source_offset = call_offset;
            try emitCallOp(self, &guards, .static_call_dyn_method, .{ .a = class_idx, .argc = @intCast(args.len) });
        }
    } else {
        const call_offset = self.current_source_offset;
        try self.compileNode(node.data.lhs);
        var guards = try compileArgs(self, args);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .call_indirect, .{ .argc = @intCast(args.len) });
    }
}

// a call that names one of php's own functions at compile time: unqualified
// outside a namespace, imported, or fully qualified
fn isGlobalFunction(self: *Compiler, callee: Ast.Node, name: []const u8) bool {
    if (callee.tag == .identifier) {
        return std.ascii.eqlIgnoreCase(self.resolveFunctionName(self.ast.tokenSlice(callee.main_token)), name);
    }
    // rhs 1 marks a leading backslash
    if (callee.tag != .qualified_name or callee.data.rhs != 1) return false;
    const parts = self.ast.extraSlice(callee.data.lhs);
    return parts.len == 1 and std.ascii.eqlIgnoreCase(self.ast.tokenSlice(parts[0]), name);
}

// the persistent internal constants php substitutes while compiling
// (zend_try_ct_eval_const), the numeric ones a value can fold from
const ct_numeric_constants = std.StaticStringMap(f64).initComptime(.{
    .{ "M_E", 2.718281828459045235360 },        .{ "M_LOG2E", 1.4426950408889634074 },
    .{ "M_LOG10E", 0.43429448190325182765 },    .{ "M_LN2", 0.69314718055994530942 },
    .{ "M_LN10", 2.30258509299404568402 },      .{ "M_PI", 3.14159265358979323846 },
    .{ "M_PI_2", 1.57079632679489661923 },      .{ "M_PI_4", 0.78539816339744830962 },
    .{ "M_1_PI", 0.31830988618379067154 },      .{ "M_2_PI", 0.63661977236758134308 },
    .{ "M_SQRTPI", 1.77245385090551602729 },    .{ "M_2_SQRTPI", 1.12837916709551257390 },
    .{ "M_LNPI", 1.14472988584940017414 },      .{ "M_EULER", 0.57721566490153286061 },
    .{ "M_SQRT2", 1.41421356237309504880 },     .{ "M_SQRT1_2", 0.70710678118654752440 },
    .{ "M_SQRT3", 1.73205080756887729352 },
});

// a scalar php's compiler folds (zend_eval_const_expr): literals, those
// constants, signs and + - * of numbers. null when it isn't one
fn compileTimeScalar(self: *Compiler, idx: u32) ?Value {
    if (stack_grow.needed()) return stack_grow.call(compileTimeScalar, .{ self, idx }) orelse null;
    const n = self.ast.nodes[idx];
    switch (n.tag) {
        .integer_literal, .float_literal, .true_literal, .false_literal, .null_literal => return self.evalConstExpr(idx),
        .string_literal => {
            const tok_tag = self.ast.tokens[n.main_token].tag;
            if (tok_tag == .heredoc or tok_tag == .nowdoc or n.data.rhs == Ast.interpolated) return null;
            const v = self.evalConstExpr(idx);
            return if (v == .string) v else null;
        },
        .grouped_expr => return compileTimeScalar(self, n.data.lhs),
        .identifier => {
            if (self.namespace.len > 0) return null;
            const f = ct_numeric_constants.get(self.ast.tokenSlice(n.main_token)) orelse return null;
            return .{ .float = f };
        },
        .prefix_op => {
            const tag = self.ast.tokens[n.main_token].tag;
            if (tag != .minus and tag != .plus) return null;
            const inner = compileTimeScalar(self, n.data.lhs) orelse return null;
            return switch (inner) {
                .int => |v| if (tag == .plus) inner else if (v == std.math.minInt(i64)) Value{ .float = -@as(f64, @floatFromInt(v)) } else Value{ .int = -v },
                .float => |v| if (tag == .plus) inner else Value{ .float = -v },
                else => null,
            };
        },
        .binary_op => {
            const tag = self.ast.tokens[n.main_token].tag;
            if (tag != .plus and tag != .minus and tag != .star and tag != .slash) return null;
            const l = compileTimeScalar(self, n.data.lhs) orelse return null;
            const r = compileTimeScalar(self, n.data.rhs) orelse return null;
            if ((l != .int and l != .float) or (r != .int and r != .float)) return null;
            if (tag == .slash) {
                // a division by zero throws, so it isn't folded
                const lf: f64 = if (l == .int) @floatFromInt(l.int) else l.float;
                const rf: f64 = if (r == .int) @floatFromInt(r.int) else r.float;
                if (rf == 0) return null;
                if (l == .int and r == .int and !(l.int == std.math.minInt(i64) and r.int == -1) and @rem(l.int, r.int) == 0) return .{ .int = @divTrunc(l.int, r.int) };
                return .{ .float = lf / rf };
            }
            if (l == .int and r == .int) {
                const res = switch (tag) {
                    .plus => @addWithOverflow(l.int, r.int),
                    .minus => @subWithOverflow(l.int, r.int),
                    else => @mulWithOverflow(l.int, r.int),
                };
                if (res[1] == 0) return .{ .int = res[0] };
            }
            const lf: f64 = if (l == .int) @floatFromInt(l.int) else l.float;
            const rf: f64 = if (r == .int) @floatFromInt(r.int) else r.float;
            return .{ .float = switch (tag) {
                .plus => lf + rf,
                .minus => lf - rf,
                else => lf * rf,
            } };
        },
        else => return null,
    }
}

// zend_compile_func_printf (php 8.6): a format without placeholders is an
// echo, one sprintf's rope takes is echoed, and either way the call's value
// is the length written. false when nothing was emitted
fn compilePrintfRope(self: *Compiler, args: []const u32) Error!bool {
    if (args.len == 1) {
        const fmt = compileTimeScalar(self, args[0]) orelse return false;
        if (fmt == .string and std.mem.indexOfScalar(u8, fmt.string.bytes(), '%') == null) {
            try self.compileNode(args[0]);
            try self.emitOp(.echo);
            try self.emitLiteral(.{ .int = @intCast(fmt.string.bytes().len) });
            return true;
        }
    }
    if (!try compileSprintfRope(self, args)) return false;
    try self.emitOp(.dup);
    try self.emitOp(.echo);
    var guards: ArgGuards = .empty;
    errdefer guards.deinit(self.allocator);
    try emitValueGuard(self, .{ .pos = 0, .guards = &guards }, .arg_value);
    const idx = try self.addConstant(.{ .string = Value.String.borrowed("\\strlen") });
    try emitCallOp(self, &guards, .call, .{ .a = idx, .argc = 1 });
    return true;
}

// zend_compile_func_sprintf: a literal format of plain %s, %d and %% with one
// value per placeholder compiles to string casts and concatenation, so the
// call leaves no sprintf frame in traces and stops at the first exception.
// false when the call doesn't qualify and nothing was emitted
// zend_compile_func_array_map: array_map(f(...), $array), or a partial
// application whose other arguments are literals, compiles to a loop that
// calls f for each element and keys the results as array_map does. the
// callback is never made: the call runs in this frame, with no array_map()
// frame in traces. php leaves strict_types files alone, where array_map's
// own weak-mode call of the callback would differ
fn compileArrayMapLoop(self: *Compiler, call_node: Ast.Node, args: []const u32) Error!bool {
    if (args.len != 2) return false;
    if (@import("compiler.zig").strictTypesDeclared(self.ast, self.ast.extraSlice(self.ast.nodes[0].data.lhs))) return false;
    // an array argument that compiles to a constant other than an array
    // leaves the call as it is (it fails as array_map's own call does)
    if (foldsToScalar(self, args[1])) return false;
    const cb = self.ast.nodes[args[0]];
    // the call the callback names, with its arguments; a first-class
    // callable has only the variadic placeholder
    const Kind = enum { function, dynamic, static_literal, static_dynamic };
    var kind: Kind = undefined;
    var target: Ast.Node = undefined;
    var cb_args: []const u32 = &.{};
    switch (cb.tag) {
        .callable_ref => {
            target = self.ast.nodes[cb.data.lhs];
            switch (target.tag) {
                .static_call => {},
                .method_call, .nullsafe_method_call, .dynamic_static_call => return false,
                // a function is named by an identifier or a qualified name;
                // anything else is an expression giving the callable
                else => {},
            }
        },
        .call, .static_call => {
            target = cb;
            cb_args = self.ast.extraSlice(cb.data.rhs);
            // zend_partial_apply: one placeholder, the rest literals
            if (cb_args.len == 0) return false;
            var placeholders: usize = 0;
            for (cb_args) |a| {
                const arg = self.ast.nodes[a];
                switch (arg.tag) {
                    .placeholder_arg => placeholders += 1,
                    .integer_literal, .float_literal => {},
                    .string_literal => if (arg.data.rhs == Ast.interpolated) return false,
                    // named arguments would need the spread form
                    else => return false,
                }
            }
            if (placeholders != 1) return false;
        },
        else => return false,
    }
    var callee_node: u32 = undefined;
    var method_name: []const u8 = "";
    if (target.tag == .static_call) {
        method_name = self.ast.tokenSlice(target.main_token);
        callee_node = target.data.lhs;
        kind = switch (self.ast.nodes[callee_node].tag) {
            .identifier, .qualified_name => .static_literal,
            .variable => .static_dynamic,
            else => return false,
        };
    } else {
        callee_node = if (cb.tag == .callable_ref) cb.data.lhs else target.data.lhs;
        const callee = self.ast.nodes[callee_node];
        kind = switch (callee.tag) {
            // php's compile_assert can't take a temporary as its assertion
            .identifier => if (std.ascii.eqlIgnoreCase(self.ast.tokenSlice(callee.main_token), "assert")) return false else .function,
            .qualified_name => .function,
            .property_access, .nullsafe_property_access, .static_prop_access => return false,
            else => .dynamic,
        };
    }
    const array_map_offset = self.ast.tokens[self.ast.nodes[call_node.data.lhs].main_token].start;

    // what the loop keeps below its own state: a callable or class
    // evaluated once, before the array
    var memo = false;
    switch (kind) {
        .dynamic => {
            try self.compileNode(callee_node);
            memo = true;
        },
        .static_dynamic => {
            try compileClassRef(self, callee_node);
            memo = true;
        },
        else => {},
    }
    try self.compileNode(args[1]);
    self.current_source_offset = array_map_offset;
    try self.emitOp(.type_assert_array);
    try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed("array_map") }));
    try self.emitByte(2);
    // [memo?, array] -> [memo?, result, array, position]
    try self.emitOp(.array_new);
    try self.emitOp(.swap);
    try self.emitOp(.iter_begin);
    const loop_top = self.chunk.offset();
    const exit_jump = try self.emitJump(.iter_check);
    // [.., result, array, position, key, value]: the call's arguments
    // follow, the value copied to the placeholder's place
    var guards: ArgGuards = .empty;
    errdefer guards.deinit(self.allocator);
    // values above the element: the callable or class, then the arguments
    var above: u8 = 0;
    if (memo) {
        // memo, result, array, position, key, value
        try self.emitOp(.pick);
        try self.emitByte(5);
        above += 1;
    }
    var class_idx: u16 = 0;
    if (kind == .static_literal) {
        const class_node = self.ast.nodes[callee_node];
        const forwarding = class_node.tag == .identifier and blk: {
            const written = self.ast.tokenSlice(class_node.main_token);
            break :blk std.mem.eql(u8, written, "self") or std.mem.eql(u8, written, "parent");
        };
        const class_name = if (forwarding) blk: {
            _ = try resolveNodeClassName(self, class_node);
            break :blk self.ast.tokenSlice(class_node.main_token);
        } else try resolveNodeClassName(self, class_node);
        class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
    }
    const argc: usize = if (cb_args.len == 0) 1 else cb_args.len;
    if (argc > ArgPos.max) return self.fail(call_node.main_token, "Too many arguments");
    var pos: usize = 0;
    while (pos < argc) : (pos += 1) {
        const is_value = cb_args.len == 0 or self.ast.nodes[cb_args[pos]].tag == .placeholder_arg;
        if (is_value) {
            try self.emitOp(.pick);
            try self.emitByte(above);
            try emitValueGuard(self, .{ .pos = @intCast(pos), .guards = &guards }, .arg_value);
        } else {
            try compileArg(self, cb_args[pos], .{ .pos = @intCast(pos), .guards = &guards });
        }
        above += 1;
    }
    switch (kind) {
        .function => {
            const callee = self.ast.nodes[callee_node];
            if (callee.tag == .identifier) {
                const raw_name = self.ast.tokenSlice(callee.main_token);
                const name = try self.callTargetName(raw_name, self.resolveFunctionName(raw_name));
                self.current_source_offset = self.ast.tokens[callee.main_token].start;
                try emitCallOp(self, &guards, .call, .{ .a = try self.addConstant(.{ .string = Value.String.borrowed(name) }), .argc = @intCast(argc) });
            } else {
                const parts = self.ast.extraSlice(callee.data.lhs);
                const fqn = try self.buildQualifiedString(parts);
                const name = try self.callTargetName(null, try self.resolveQualifiedNonClassName(fqn, callee.data.rhs));
                if (parts.len > 0) self.current_source_offset = self.ast.tokens[parts[0]].start;
                try emitCallOp(self, &guards, .call, .{ .a = try self.addConstant(.{ .string = Value.String.borrowed(name) }), .argc = @intCast(argc) });
            }
        },
        .dynamic => {
            self.current_source_offset = array_map_offset;
            try emitCallOp(self, &guards, .call_indirect, .{ .argc = @intCast(argc) });
        },
        .static_literal => {
            self.current_source_offset = self.ast.tokens[target.main_token].start;
            try emitCallOp(self, &guards, .static_call, .{ .a = class_idx, .b = try self.addConstant(.{ .string = Value.String.borrowed(method_name) }), .argc = @intCast(argc) });
        },
        .static_dynamic => {
            self.current_source_offset = self.ast.tokens[target.main_token].start;
            try emitCallOp(self, &guards, .static_call_dynamic, .{ .a = try self.addConstant(.{ .string = Value.String.borrowed(method_name) }), .argc = @intCast(argc) });
        },
    }
    // [.., result, array, position, key, value, return] -> the return
    // keyed in the result
    try self.emitOp(.swap);
    try self.emitOp(.pop);
    try self.emitOp(.array_add_below);
    try self.emitByte(2);
    try self.emitOp(.iter_advance);
    try self.emitLoop(loop_top);
    try self.patchJump(exit_jump);
    try self.emitOp(.iter_end);
    if (memo) {
        try self.emitOp(.swap);
        try self.emitOp(.pop);
    }
    return true;
}

// an expression php's compiler folds to a constant scalar: literals and
// operators over them
fn foldsToScalar(self: *Compiler, idx: u32) bool {
    if (stack_grow.needed()) return stack_grow.call(foldsToScalar, .{ self, idx }) orelse false;
    const node = self.ast.nodes[idx];
    return switch (node.tag) {
        .integer_literal, .float_literal, .true_literal, .false_literal, .null_literal => true,
        .string_literal => node.data.rhs != Ast.interpolated,
        .grouped_expr, .prefix_op => foldsToScalar(self, node.data.lhs),
        .binary_op => foldsToScalar(self, node.data.lhs) and foldsToScalar(self, node.data.rhs),
        else => false,
    };
}

fn compileSprintfRope(self: *Compiler, args: []const u32) Error!bool {
    if (args.len < 1) return false;
    const fmt_node = self.ast.nodes[args[0]];
    if (fmt_node.tag != .string_literal) return false;
    const tok_tag = self.ast.tokens[fmt_node.main_token].tag;
    if (tok_tag == .heredoc or tok_tag == .nowdoc) return false;
    const lexeme = self.ast.tokenSlice(fmt_node.main_token);
    if (lexeme.len < 2 or (lexeme[0] != '\'' and lexeme[0] != '"')) return false;
    if (lexeme[0] == '"' and std.mem.indexOfScalar(u8, lexeme, '$') != null) return false;
    const fmt_value = self.evalConstExpr(args[0]);
    if (fmt_value != .string) return false;
    const fmt = fmt_value.string.bytes();
    if (fmt.len >= 256) return false;

    var placeholders: usize = 0;
    var specs: [256]u8 = undefined;
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, fmt, i, '%')) |p| {
        if (p + 1 == fmt.len) return false;
        switch (fmt[p + 1]) {
            's', 'd' => {
                specs[placeholders] = fmt[p + 1];
                placeholders += 1;
            },
            '%' => {},
            else => return false,
        }
        i = p + 2;
    }
    if (placeholders != args.len - 1) return false;

    const call_offset = self.current_source_offset;
    // the values are evaluated before any of them is converted; a %s of a
    // value the compiler folds is converted now, with the precision of the
    // compile (php's convert_to_string on the constant operand)
    for (args[1..], 0..) |arg, k| {
        if (specs[k] == 's') if (compileTimeScalar(self, arg)) |v| {
            var buf: [1100]u8 = undefined;
            const text: []const u8 = switch (v) {
                .string => |s| s.bytes(),
                .int => |n| std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable,
                .float => |f| Value.doubleText(&buf, f),
                .bool => |b| if (b) "1" else "",
                else => "",
            };
            try emitRopeLiteral(self, text);
            continue;
        };
        try self.compileNode(arg);
    }
    self.current_source_offset = call_offset;
    // reverse them so the first one is on top
    var depth = placeholders;
    while (depth > 1) {
        depth -= 1;
        try self.emitOp(.bury);
        try self.emitByte(@intCast(depth));
    }

    var literal = std.ArrayListUnmanaged(u8).empty;
    defer literal.deinit(self.allocator);
    var have_acc = false;
    i = 0;
    while (i < fmt.len) {
        const p = std.mem.indexOfScalarPos(u8, fmt, i, '%') orelse {
            try literal.appendSlice(self.allocator, fmt[i..]);
            break;
        };
        try literal.appendSlice(self.allocator, fmt[i..p]);
        const spec = fmt[p + 1];
        i = p + 2;
        if (spec == '%') {
            try literal.append(self.allocator, '%');
            continue;
        }
        // the stack holds the next value on top, with the result so far above it
        if (have_acc) {
            if (literal.items.len > 0) {
                try emitRopeLiteral(self, literal.items);
                try self.emitOp(.concat);
            }
            try self.emitOp(.swap);
            try self.emitOp(if (spec == 'd') .cast_int else .cast_string);
            try self.emitOp(.concat);
        } else {
            try self.emitOp(if (spec == 'd') .cast_int else .cast_string);
            if (spec == 'd' or literal.items.len > 0) {
                try emitRopeLiteral(self, literal.items);
                try self.emitOp(.swap);
                try self.emitOp(.concat);
            }
            have_acc = true;
        }
        literal.clearRetainingCapacity();
    }
    if (!have_acc) {
        try emitRopeLiteral(self, literal.items);
    } else if (literal.items.len > 0) {
        try emitRopeLiteral(self, literal.items);
        try self.emitOp(.concat);
    }
    return true;
}

fn emitRopeLiteral(self: *Compiler, text: []const u8) Error!void {
    const owned = try self.allocator.dupe(u8, text);
    try self.string_allocs.append(self.allocator, owned);
    try self.emitLiteral(.{ .string = Value.String.borrowed(owned) });
}

// whether a call compiles to its spread form, which carries its arguments in
// an array: unpacking, named arguments, or more arguments than a call
// opcode's count byte holds (0xFF marks new_obj's spread form)
pub fn hasSplatOrNamed(ast: *const Ast, args: []const u32) bool {
    if (args.len >= 0xFF) return true;
    for (args) |arg_idx| {
        const tag = ast.nodes[arg_idx].tag;
        if (tag == .splat_expr or tag == .named_arg) return true;
    }
    return false;
}

// zend_compile_args: nothing positional after a named or unpacked
// argument, and no unpacking after a named one
fn checkArgOrder(self: *Compiler, args: []const u32) Error!void {
    var named: ?u32 = null;
    var unpacked = false;
    for (args) |arg_idx| {
        const arg = self.ast.nodes[arg_idx];
        switch (arg.tag) {
            .splat_expr => {
                if (named) |tok| return self.fail(tok, "Cannot use argument unpacking after named arguments");
                unpacked = true;
            },
            .named_arg => named = arg.main_token,
            else => {
                if (unpacked) return self.fail(if (arg.main_token != 0) arg.main_token else named orelse 0, "Cannot use positional argument after argument unpacking");
                if (named) |tok| return self.fail(tok, "Cannot use positional argument after named argument");
            },
        }
    }
}

pub fn emitSpreadArgs(self: *Compiler, args: []const u32) Error!ArgGuards {
    try checkArgOrder(self, args);
    const chain = self.nullsafe_chain_jumps;
    self.nullsafe_chain_jumps = null;
    defer self.nullsafe_chain_jumps = chain;
    var guards: ArgGuards = .empty;
    errdefer guards.deinit(self.allocator);
    try self.emitOp(.array_new);
    for (args) |arg_idx| {
        const arg_node = self.ast.nodes[arg_idx];
        if (arg_node.tag == .splat_expr) {
            try self.compileNode(arg_node.data.lhs);
            // the callee decides at run time whether elements go by
            // reference; only a variable's own array is written
            var slot: u16 = 0xFFFF;
            const src = self.ast.nodes[arg_node.data.lhs];
            if (src.tag == .variable) {
                const vname = self.ast.tokenSlice(src.main_token);
                if (self.local_slots.get(vname)) |s| {
                    slot = s;
                } else if (self.arrowCaptureSlot(vname)) |s| {
                    slot = s;
                }
            }
            try self.emitOp(.arg_unpack);
            try guards.append(self.allocator, @intCast(self.chunk.offset()));
            try self.emitU16(0);
            try self.emitU16(slot);
            try self.emitOp(.array_spread);
            try self.emitByte(1);
        } else if (arg_node.tag == .named_arg) {
            const name = self.ast.tokenSlice(arg_node.main_token);
            const name_const = try self.addConstant(.{ .string = Value.String.borrowed(name) });
            try self.emitOp(.constant);
            try self.emitU16(name_const);
            try compileArg(self, arg_node.data.lhs, .{ .pos = ArgPos.named, .guards = &guards });
            try self.emitOp(.arg_array_set);
        } else {
            try compileArg(self, arg_idx, .{ .pos = ArgPos.spread, .guards = &guards });
            try self.emitOp(.arg_array_push);
        }
    }
    return guards;
}

pub fn emitSpreadCallOp(self: *Compiler, guards: *ArgGuards, op: OpCode, a: ?u16, argc: ?u8) Error!void {
    try emitCallOp(self, guards, op, .{ .a = a, .argc = argc });
}

fn compileUnset(self: *Compiler, args: []const u32) Error!void {
    for (args) |arg_idx| {
        const arg = self.ast.nodes[arg_idx];
        // zend_ensure_writable_variable
        switch (arg.tag) {
            .call, .pipe_expr => return self.fail(arg.main_token, "Can't use function return value in write context"),
            .method_call, .static_call, .dynamic_static_call, .nullsafe_method_call => return self.fail(arg.main_token, "Can't use method return value in write context"),
            else => {},
        }
        if (isShortCircuited(self, arg_idx)) return self.fail(arg.main_token, "Can't use nullsafe operator in write context");
        if (arg.tag == .array_push_target) return self.fail(arg.main_token, "Cannot use [] for unsetting");
        if (isGlobalsFetch(self, arg_idx)) return self.fail(arg.main_token, "$GLOBALS can only be modified using the $GLOBALS[$name] = $value syntax");
        try checkTemporaryBase(self, arg_idx, arg.main_token);
        if (arg.tag == .variable and std.mem.eql(u8, self.ast.tokenSlice(arg.main_token), "$this")) return self.fail(arg.main_token, "Cannot unset $this");
        if (arg.tag == .static_prop_access and arg.main_token != 0 and self.ast.nodes[arg.data.lhs].tag != .variable) {
            const class_name = try staticClassOperand(self, self.ast.nodes[arg.data.lhs]);
            var prop_name = self.ast.tokenSlice(arg.main_token);
            if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
            try self.emitOp(.unset_static_prop);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
            continue;
        }
        // a static property named at run time: the name is computed, then
        // the class fetched, which is where unset fails
        if (arg.tag == .static_prop_access and arg.main_token == 0 and arg.data.rhs != 0 and
            (self.ast.nodes[arg.data.lhs].tag == .identifier or self.ast.nodes[arg.data.lhs].tag == .qualified_name))
        {
            const class_name = try resolveNodeClassName(self, self.ast.nodes[arg.data.lhs]);
            try self.compileNode(arg.data.rhs);
            try self.emitOp(.unset_static_prop_dyn_name);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
            continue;
        }
        if (arg.tag == .variable) {
            const name = self.ast.tokenSlice(arg.main_token);
            const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
            try self.emitOp(.unset_var);
            try self.emitU16(idx);
        } else if (arg.tag == .variable_variable) {
            try self.compileNode(arg.data.lhs);
            try self.emitOp(.unset_var_var);
        } else if (arg.tag == .property_access) {
            try compileUnsetPropBase(self, arg.data.lhs);
            if (self.isDynamicProp(arg)) {
                if (arg.main_token == 0) {
                    try self.compileNode(arg.data.rhs);
                } else {
                    const prop_node = self.ast.nodes[arg.data.rhs];
                    const var_name = self.ast.tokenSlice(prop_node.main_token);
                    try self.emitGetVar(var_name);
                }
                try self.emitOp(.unset_prop_dynamic);
            } else {
                const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(arg)) });
                try self.emitOp(.unset_prop);
                try self.emitU16(prop_idx);
            }
        } else if (arg.tag == .array_access and arg.data.rhs != 0 and isGlobalsFetch(self, arg.data.lhs)) {
            // $GLOBALS[name] is the global variable itself
            try self.compileNode(arg.data.rhs);
            try self.emitOp(.unset_global_var);
        } else if (arg.tag == .array_access) {
            // COW: removing an element mutates the array in place, so the root
            // variable of the dimension chain must be separated first if it
            // shares its array (non-vivifying - unset of a missing var must not
            // create it). the levels below are separated as the chain descends
            var base = self.ast.nodes[arg.data.lhs];
            while (base.tag == .array_access) base = self.ast.nodes[base.data.lhs];
            if (base.tag == .variable) {
                const bname = self.ast.tokenSlice(base.main_token);
                if (Compiler.isSuperglobal(bname)) {
                    try self.emitOp(.ensure_array_var);
                    try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(bname) }));
                    try self.emitByte(1);
                }
                var slot_opt: ?u16 = null;
                if (self.local_slots.get(bname)) |s| {
                    slot_opt = s;
                } else if (self.arrowCaptureSlot(bname)) |s| {
                    slot_opt = s;
                } else if (!Compiler.isSuperglobal(bname) and !self.inFunctionScope() and bname.len > 0 and bname[0] == '$') {
                    slot_opt = self.getOrCreateSlot(bname);
                }
                if (slot_opt) |slot| {
                    try self.emitOp(.cow_separate_local);
                    try self.emitU16(slot);
                } else if (!Compiler.isSuperglobal(bname) and !std.mem.eql(u8, bname, "$GLOBALS") and !std.mem.eql(u8, bname, "$this")) {
                    // a variable known by name (global, a closure's by-reference
                    // use) is separated the same way
                    try self.emitOp(.ensure_array_var);
                    try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(bname) }));
                    try self.emitByte(1);
                }
            }
            // for `unset($a[k1][k2]...[kn])`, the intermediate reads should
            // use coalesce-safe semantics so missing keys don't warn
            try compileUnsetDimensionBase(self, arg.data.lhs);
            try self.compileNode(arg.data.rhs);
            try self.emitOp(.unset_array_elem);
        }
    }
    try self.emitOp(.op_null);
}

pub fn compileCallableRef(self: *Compiler, node: Ast.Node) Error!void {
    const callee = self.ast.nodes[node.data.lhs];
    try emitCallableTarget(self, node.data.lhs, node.main_token);
    if (self.const_expr) {
        // a name written with a backslash doesn't fall back to the global one
        try self.emitOp(.const_expr_fcc_check);
        try self.emitByte(@intFromBool(callee.tag == .qualified_name));
    }
    // a function named in the code is php 8.6's cached ZEND_CALLABLE_CONVERT
    // ('strlen'(...) is one too; 'A::m'(...) is a method, which the vm leaves)
    const named_function = !self.const_expr and (callee.tag == .identifier or callee.tag == .qualified_name or
        (callee.tag == .string_literal and callee.data.rhs != Ast.interpolated));
    try self.emitOp(if (named_function) .callable_closure_cached else .callable_closure);
}

// the arguments of a call with a placeholder among them (php 8.6's partial
// application), or null for any other node
pub fn partialCallArgs(self: *Compiler, node: Ast.Node) ?[]const u32 {
    const args: []const u32 = switch (node.tag) {
        .call, .method_call, .nullsafe_method_call, .static_call, .new_expr_dynamic => self.ast.extraSlice(node.data.rhs),
        .new_expr => self.ast.extraSlice(node.data.lhs),
        .anonymous_class => blk: {
            const extra = self.ast.extra_data[node.data.rhs..];
            break :blk extra[1 .. 1 + extra[0]];
        },
        else => return null,
    };
    for (args) |arg_idx| if (isPlaceholder(self.ast, arg_idx)) return args;
    return null;
}

fn isPlaceholder(ast: *const Ast, arg_idx: u32) bool {
    const arg = ast.nodes[arg_idx];
    if (arg.tag == .placeholder_arg) return true;
    return arg.tag == .named_arg and ast.nodes[arg.data.lhs].tag == .placeholder_arg;
}

// php's name for a partial application, `{closure:pfa:<scope>:<line>}`
// (zend_compile_partial_name): the enclosing closure's name, `Class::method()`,
// `func()`, or the file at the top level
fn partialDisplayName(self: *Compiler, line: u32) Error![]const u8 {
    const f = self.current_function;
    const name = if (std.mem.startsWith(u8, f, "{closure"))
        try std.fmt.allocPrint(self.allocator, "{{closure:pfa:{s}:{d}}}", .{ f, line })
    else if (f.len > 0 and f[0] != 0 and self.current_class.len > 0)
        try std.fmt.allocPrint(self.allocator, "{{closure:pfa:{s}::{s}():{d}}}", .{ self.current_class, f, line })
    else if (f.len > 0 and f[0] != 0)
        try std.fmt.allocPrint(self.allocator, "{{closure:pfa:{s}():{d}}}", .{ f, line })
    else
        try std.fmt.allocPrint(self.allocator, "{{closure:pfa:{s}:{d}}}", .{ self.file_path, line });
    try self.string_allocs.append(self.allocator, name);
    return name;
}

// a partial application, f(1, ?, x: 2, ...): the callable is pushed as a
// first-class callable's is, then the bound arguments in an array (positional
// ones appended, named ones by name), and partial_closure makes the Closure.
// its descriptor says what each argument was: byte 0 holds 1 when `...` was
// given, then per argument 'v' (a positional value), 'p' (a positional
// placeholder), 'n' (a named value) or 'q' (a named placeholder), the named
// two followed by the name's length byte and the name
pub fn compilePartialCall(self: *Compiler, idx: u32, node: Ast.Node, args: []const u32) Error!void {
    switch (node.tag) {
        .new_expr, .new_expr_dynamic, .anonymous_class => return self.fail(node.main_token, "Cannot create Closure for new expression"),
        else => {},
    }
    // zend_compile_args_ex's checks, in its order
    var uses_named = false;
    var uses_variadic = false;
    for (args) |arg_idx| {
        const arg = self.ast.nodes[arg_idx];
        if (arg.tag == .splat_expr) {
            if (uses_named) return self.fail(node.main_token, "Cannot use argument unpacking after named arguments");
            return self.fail(node.main_token, "Cannot combine partial application and unpacking");
        }
        if (arg.tag == .named_arg) {
            uses_named = true;
            if (uses_variadic) return self.fail(node.main_token, "Variadic placeholder must be last");
            continue;
        }
        const variadic = arg.tag == .placeholder_arg and arg.data.lhs == 1;
        if (uses_named and !variadic) return self.fail(node.main_token, "Cannot use positional argument after named argument");
        if (uses_variadic) return self.fail(node.main_token, if (variadic) "Variadic placeholder may only appear once" else "Variadic placeholder must be last");
        if (variadic) uses_variadic = true;
    }
    // f(...,) is a first-class callable
    if (args.len == 1 and uses_variadic) {
        const callee_idx: u32 = if (node.tag == .call) node.data.lhs else idx;
        return compileCallableRef(self, .{ .tag = .callable_ref, .main_token = node.main_token, .data = .{ .lhs = callee_idx } });
    }
    switch (node.tag) {
        .nullsafe_method_call => return self.fail(node.main_token, "Cannot combine nullsafe operator with Closure creation"),
        .static_call => try checkClassRef(self, node.data.lhs),
        else => {},
    }
    const callee_idx: u32 = if (node.tag == .call) node.data.lhs else idx;
    const callee = self.ast.nodes[callee_idx];
    // a call's callee that is itself a call is the value it returns
    const callee_is_call = node.tag == .call and switch (callee.tag) {
        .call, .method_call, .nullsafe_method_call, .static_call, .dynamic_static_call => true,
        else => false,
    };
    if (callee_is_call) try self.compileNode(callee_idx) else try emitCallableTarget(self, callee_idx, node.main_token);
    if (self.const_expr) {
        try self.emitOp(.const_expr_fcc_check);
        try self.emitByte(@intFromBool(callee.tag == .qualified_name));
    }

    var desc: std.ArrayListUnmanaged(u8) = .empty;
    errdefer desc.deinit(self.allocator);
    try desc.append(self.allocator, @intFromBool(uses_variadic));
    const chain = self.nullsafe_chain_jumps;
    self.nullsafe_chain_jumps = null;
    defer self.nullsafe_chain_jumps = chain;
    var guards: ArgGuards = .empty;
    errdefer guards.deinit(self.allocator);
    // the positional arguments go on the stack as a call's do (a placeholder
    // as a null), so by-reference intent finds their position; the named
    // ones follow in an array
    var positional: usize = 0;
    var named_array = false;
    for (args) |arg_idx| {
        const arg = self.ast.nodes[arg_idx];
        if (arg.tag == .placeholder_arg) {
            if (arg.data.lhs == 0) {
                try desc.append(self.allocator, 'p');
                try self.emitOp(.op_null);
                positional += 1;
            }
            continue;
        }
        if (arg.tag == .named_arg) {
            if (!named_array) try self.emitOp(.array_new);
            named_array = true;
            const name = self.ast.tokenSlice(arg.main_token);
            if (name.len > 0xFF) return self.fail(arg.main_token, "Named argument name too long");
            const placeholder = self.ast.nodes[arg.data.lhs].tag == .placeholder_arg;
            try desc.append(self.allocator, if (placeholder) 'q' else 'n');
            try desc.append(self.allocator, @intCast(name.len));
            try desc.appendSlice(self.allocator, name);
            if (placeholder) continue;
            try self.emitLiteral(.{ .string = Value.String.borrowed(name) });
            // a constant expression's arguments are values, which a
            // by-reference parameter refuses when the closure is made
            if (self.const_expr) try self.compileNode(arg.data.lhs) else try compileArg(self, arg.data.lhs, .{ .pos = ArgPos.named, .guards = &guards });
            try self.emitOp(.arg_array_set);
            continue;
        }
        try desc.append(self.allocator, 'v');
        if (positional <= ArgPos.max and !self.const_expr) {
            try compileArg(self, arg_idx, .{ .pos = @intCast(positional), .guards = &guards });
        } else try self.compileNode(arg_idx);
        positional += 1;
    }
    if (!named_array) try self.emitOp(.array_new);
    const desc_bytes = try desc.toOwnedSlice(self.allocator);
    try self.string_allocs.append(self.allocator, desc_bytes);
    const name = try partialDisplayName(self, @import("compiler_class.zig").lineForToken(self, node.main_token));
    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
    const desc_idx = try self.addConstant(.{ .string = Value.String.borrowed(desc_bytes) });
    self.current_source_offset = self.ast.tokens[node.main_token].start;
    try emitCallOp(self, &guards, .partial_closure, .{ .a = name_idx, .b = desc_idx });
}

// the callable a first-class callable or a partial application names, as a
// value: a function name, [object, method], [class, method] or the
// expression's own value. ref_tok is where a nullsafe refusal is reported
fn emitCallableTarget(self: *Compiler, callee_idx: u32, ref_tok: u32) Error!void {
    const callee = self.ast.nodes[callee_idx];
    if (callee.tag == .identifier) {
        // named as a call names it: in the namespace, falling back to the
        // global function when the closure is made. die is exit's alias,
        // and neither is namespaced
        const tok = self.ast.tokens[callee.main_token].tag;
        const name = if (tok == .kw_exit or tok == .kw_die) "exit" else if (tok == .kw_clone) "clone" else self.resolveFunctionName(self.ast.tokenSlice(callee.main_token));
        const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
        try self.emitOp(.constant);
        try self.emitU16(idx);
    } else if (callee.tag == .qualified_name) {
        const parts = self.ast.extraSlice(callee.data.lhs);
        const fqn = try self.buildQualifiedString(parts);
        const name = try self.resolveQualifiedNonClassName(fqn, callee.data.rhs);
        const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
        try self.emitOp(.constant);
        try self.emitU16(idx);
    } else if (callee.tag == .method_call or callee.tag == .nullsafe_method_call) {
        // $obj->method(...) => [$obj, 'method']
        if (callee.tag == .nullsafe_method_call or isShortCircuited(self, callee.data.lhs))
            return self.fail(callee.main_token, "Cannot combine nullsafe operator with Closure creation");
        try self.emitOp(.array_new);
        try self.compileNode(callee.data.lhs);
        try self.emitOp(.array_push);
        const method_name = self.ast.tokenSlice(callee.main_token);
        if (self.ast.tokens[callee.main_token].tag == .variable) {
            // $obj->$name(...)
            try self.emitGetVar(method_name);
        } else {
            const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });
            try self.emitOp(.constant);
            try self.emitU16(method_idx);
        }
        try self.emitOp(.array_push);
    } else if (callee.tag == .property_access and self.isDynamicProp(callee)) {
        // $obj->{expr}(...) and $obj->$name(...) as the parser leaves them
        if (isShortCircuited(self, callee.data.lhs))
            return self.fail(ref_tok, "Cannot combine nullsafe operator with Closure creation");
        try self.emitOp(.array_new);
        try self.compileNode(callee.data.lhs);
        try self.emitOp(.array_push);
        if (callee.main_token == 0) {
            try self.compileNode(callee.data.rhs);
        } else {
            try self.emitGetVar(self.ast.tokenSlice(self.ast.nodes[callee.data.rhs].main_token));
        }
        try self.emitOp(.array_push);
    } else if (callee.tag == .static_prop_access and callee.main_token != 0 and self.ast.tokens[callee.main_token].tag == .variable) {
        // A::$name(...) and $class::$name(...)
        const class_node = self.ast.nodes[callee.data.lhs];
        try self.emitOp(.array_new);
        if (class_node.tag == .variable) {
            try self.compileNode(callee.data.lhs);
        } else {
            const class_name = try resolveNodeClassName(self, class_node);
            try self.emitLiteral(.{ .string = Value.String.borrowed(class_name) });
        }
        try self.emitOp(.array_push);
        try self.emitGetVar(self.ast.tokenSlice(callee.main_token));
        try self.emitOp(.array_push);
    } else if (callee.tag == .static_call) {
        if (parentHookProperty(self, callee) != null) {
            if (self.current_class.len == 0) return self.fail(callee.main_token, "Cannot use \"parent\" when no class scope is active");
            return self.fail(callee.main_token, "Cannot create Closure for parent property hook call");
        }
        // ClassName::method(...) => ['ClassName', 'method']. in code that
        // runs, self, parent and static stay as written: the closure resolves
        // them where it is made, forwarding the called class. a constant
        // expression (its initializer is named with a leading nul) names
        // its own class
        const class_node = self.ast.nodes[callee.data.lhs];
        if (class_node.tag == .variable) {
            // `$class::m(...)`: the variable's value names the class (an
            // object, its class)
            try self.emitOp(.array_new);
            try compileClassRefValue(self, callee.data.lhs);
            try self.emitOp(.array_push);
            const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.ast.tokenSlice(callee.main_token)) });
            try self.emitOp(.constant);
            try self.emitU16(method_idx);
            try self.emitOp(.array_push);
            return;
        }
        const written = self.ast.tokenSlice(class_node.main_token);
        const in_initializer = self.current_function.len > 0 and self.current_function[0] == 0;
        const relative = class_node.tag != .qualified_name and !(in_initializer and !self.in_trait) and (std.ascii.eqlIgnoreCase(written, "self") or std.ascii.eqlIgnoreCase(written, "parent") or std.ascii.eqlIgnoreCase(written, "static"));
        const class_name = if (relative) written else try resolveNodeClassName(self, class_node);
        const method_name = self.ast.tokenSlice(callee.main_token);
        try self.emitOp(.array_new);
        const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
        try self.emitOp(.constant);
        try self.emitU16(class_idx);
        try self.emitOp(.array_push);
        const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });
        try self.emitOp(.constant);
        try self.emitU16(method_idx);
        try self.emitOp(.array_push);
    } else {
        try self.compileNode(callee_idx);
    }
}

pub fn compileArrayAccess(self: *Compiler, node: Ast.Node) Error!void {
    // an element is a link of a nullsafe chain: `$a?->b['c']` skips the
    // fetch of the element when $a is null
    var local_jumps: std.ArrayListUnmanaged(usize) = .empty;
    const owns_chain = self.nullsafe_chain_jumps == null and lhsIsChainLink(self.ast, node);
    if (owns_chain) self.nullsafe_chain_jumps = &local_jumps;
    defer if (owns_chain) {
        for (local_jumps.items) |j| self.patchJumpLate(j);
        self.nullsafe_chain_jumps = null;
        local_jumps.deinit(self.allocator);
    };
    if (try compileDelayedReadChain(self, node)) return;
    try self.compileNode(node.data.lhs);
    if (self.const_expr) try self.emitOp(.const_expr_dim_check);
    try compileOutsideChain(self, node.data.rhs);
    try self.emitOp(.array_get);
}

// an index, argument or name inside a nullsafe chain: a nullsafe chain of
// its own ends within it
pub fn compileOutsideChain(self: *Compiler, idx: u32) Error!void {
    const chain = self.nullsafe_chain_jumps;
    self.nullsafe_chain_jumps = null;
    defer self.nullsafe_chain_jumps = chain;
    try self.compileNode(idx);
}

// the object a property write goes to, fetched for writing as php's
// zend_fetch_property_address does: a variable without the undefined
// warning, a property of a property through prepare_prop_w
pub fn compilePropWriteBase(self: *Compiler, node_idx: u32) Error!void {
    return compilePropFetchBase(self, node_idx, false);
}

// for a read-modify-write (`+=`, `++`) the variable is fetched as php's
// BP_VAR_RW, which warns when it is undefined
fn compilePropFetchBase(self: *Compiler, node_idx: u32, rw: bool) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compilePropFetchBase, .{ self, node_idx, rw }) orelse self.stackExhausted();
    const node = self.ast.nodes[node_idx];
    // FETCH_W of a ${...} variable creates it
    if (!rw and node.tag == .variable_variable) {
        try self.compileNode(node.data.lhs);
        try self.emitOp(.get_var_var_w);
        return;
    }
    if (!rw and node.tag == .variable and !std.mem.eql(u8, self.ast.tokenSlice(node.main_token), "$this")) {
        const saved = self.quiet_reads;
        self.quiet_reads = true;
        defer self.quiet_reads = saved;
        return self.compileNode(node_idx);
    }
    if (node.tag == .property_access and !self.isDynamicProp(node)) {
        try compilePropFetchBase(self, node.data.lhs, rw);
        const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(node)) });
        try self.emitOp(if (rw) .prepare_prop_rw else .prepare_prop_w);
        try self.emitU16(name_idx);
        try self.emitOp(.get_prop);
        try self.emitU16(name_idx);
        return;
    }
    // an element is fetched for writing too (FETCH_DIM_W): the chain is
    // vivified and a missing element created null
    if ((node.tag == .array_access or (node.tag == .array_push_target and !rw)) and dimWriteChainRoot(self, node_idx)) {
        try compileVivifyChain(self, node.data.lhs);
        if (node.tag == .array_push_target) {
            try self.emitOp(.array_append_w);
        } else {
            try self.compileNode(node.data.rhs);
            try self.emitOp(.array_get_w);
            try self.emitByte(@intFromBool(rw));
        }
        return;
    }
    // php 8.6: `C[k]->p = v` fetches the element for writing from a copy of
    // the constant (FETCH_DIM_W on the QM_ASSIGN'd temporary)
    if ((node.tag == .array_access or (node.tag == .array_push_target and !rw)) and constDimChainRoot(self, node_idx)) {
        try compileConstDimChain(self, node.data.lhs);
        if (node.tag == .array_push_target) {
            try self.emitOp(.array_append_w);
        } else {
            try self.compileNode(node.data.rhs);
            try self.emitOp(.array_get_w);
            try self.emitByte(@intFromBool(rw));
        }
        return;
    }
    return self.compileNode(node_idx);
}

// whether a dimension chain ends in a constant
fn constDimChainRoot(self: *Compiler, node_idx: u32) bool {
    var idx = node_idx;
    while (true) {
        const node = self.ast.nodes[idx];
        switch (node.tag) {
            .array_access, .array_push_target => idx = node.data.lhs,
            else => return isConstantFetch(self, idx),
        }
    }
}

// the containers above the last dimension of a constant's chain: the
// constant's value goes into a hidden variable, the temporary php writes
// into, and the chain is vivified from there
fn compileConstDimChain(self: *Compiler, node_idx: u32) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compileConstDimChain, .{ self, node_idx }) orelse self.stackExhausted();
    const node = self.ast.nodes[node_idx];
    switch (node.tag) {
        .array_access => {
            try compileConstDimChain(self, node.data.lhs);
            try self.compileNode(node.data.rhs);
            try self.emitOp(.array_get_vivify);
        },
        .array_push_target => {
            try compileConstDimChain(self, node.data.lhs);
            try self.emitOp(.array_append_vivify);
        },
        else => {
            const tmp = "__const_dim_container";
            try self.compileNode(node_idx);
            try self.emitSetVar(tmp);
            try self.emitOp(.pop);
            try emitEnsureArray(self, tmp);
        },
    }
}

// whether a dimension chain ends in a variable or a property, the roots
// the vivify chain fetches for writing
fn dimWriteChainRoot(self: *Compiler, node_idx: u32) bool {
    var idx = node_idx;
    while (true) {
        const node = self.ast.nodes[idx];
        switch (node.tag) {
            .array_access, .array_push_target => idx = node.data.lhs,
            .variable => return !std.mem.eql(u8, self.ast.tokenSlice(node.main_token), "$this"),
            .property_access => return true,
            else => return false,
        }
    }
}

// the containers of a read-modify-write (`$a[k][j] op= v`, `++$a[k][j]`):
// php fetches them for RW, so an undefined root variable and a missing
// intermediate element warn before they are created
fn compileVivifyChainRw(self: *Compiler, node_idx: u32) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compileVivifyChainRw, .{ self, node_idx }) orelse self.stackExhausted();
    const node = self.ast.nodes[node_idx];
    if (node.tag == .array_access and node.data.rhs != 0) {
        try compileVivifyChainRw(self, node.data.lhs);
        try self.compileNode(node.data.rhs);
        try self.emitOp(.array_get_vivify_rw);
        return;
    }
    if (node.tag == .variable) {
        const name = self.ast.tokenSlice(node.main_token);
        if (!Compiler.isSuperglobal(name) and !std.mem.eql(u8, name, "$GLOBALS") and !std.mem.eql(u8, name, "$this")) {
            const slot: ?u16 = if (self.local_slots.get(name)) |s| s else if (self.arrowCaptureSlot(name)) |s| s else if (!self.inFunctionScope() and name.len > 0 and name[0] == '$') self.getOrCreateSlot(name) else null;
            if (slot) |s| {
                try self.emitOp(.ensure_array_local_rw);
                try self.emitU16(s);
                return;
            }
            try self.emitOp(.ensure_array_var);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(name) }));
            try self.emitByte(2);
            return;
        }
    }
    return compileVivifyChain(self, node_idx);
}

pub fn compileVivifyChain(self: *Compiler, node_idx: u32) Error!void {
    if (stack_grow.needed()) return stack_grow.call(compileVivifyChain, .{ self, node_idx }) orelse self.stackExhausted();
    const node = self.ast.nodes[node_idx];
    if (node.tag == .array_access) {
        try compileVivifyChain(self, node.data.lhs);
        try self.compileNode(node.data.rhs);
        try self.emitOp(.array_get_vivify);
    } else if (node.tag == .array_push_target) {
        try compileVivifyChain(self, node.data.lhs);
        try self.emitOp(.array_append_vivify);
    } else if (node.tag == .variable or node.tag == .identifier) {
        const name = self.ast.tokenSlice(node.main_token);
        try emitEnsureArray(self, name);
    } else if (node.tag == .property_access) {
        // $obj->prop[]=x / $obj->prop[k] op= v: load the property array for
        // in-place write with COW separation + write-back (ensure_array_prop)
        try compilePropWriteBase(self, node.data.lhs);
        if (self.isDynamicProp(node)) {
            try self.compileNode(node.data.rhs);
            try self.emitOp(.ensure_array_prop_dynamic);
        } else {
            const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(node)) });
            try self.emitOp(.ensure_array_prop);
            try self.emitU16(prop_idx);
        }
    } else if (node.tag == .static_prop_access and self.ast.nodes[node.data.lhs].tag != .variable) {
        // Class::$prop[]=x: load the static-prop array for in-place write with
        // COW separation + write-back (ensure_array_static_prop). dynamic
        // ($var::) class falls through to the plain load below
        const class_node = self.ast.nodes[node.data.lhs];
        const class_name = try staticClassOperand(self, class_node);
        var prop_name = self.ast.tokenSlice(node.main_token);
        if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
        const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
        const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(prop_name) });
        try self.emitOp(.ensure_array_static_prop);
        try self.emitU16(class_idx);
        try self.emitU16(prop_idx);
    } else if (node.tag == .static_prop_access and node.main_token != 0) {
        // $c::$prop[] = x: the class comes from the variable
        var prop_name = self.ast.tokenSlice(node.main_token);
        if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
        try self.compileNode(node.data.lhs);
        try self.emitOp(.ensure_array_static_prop_dyn);
        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
    } else if (node.tag == .variable_variable) {
        try self.compileNode(node.data.lhs);
        try self.emitOp(.ensure_array_var_var);
    } else if (node.tag == .call or node.tag == .method_call or node.tag == .nullsafe_method_call or node.tag == .static_call or node.tag == .dynamic_static_call) {
        // a reference the call returns is the variable the write goes into
        try self.emitOp(.reset_return_ref);
        try self.compileNode(node_idx);
        try self.emitOp(.vivify_returned_ref);
    } else {
        try self.compileNode(node_idx);
    }
}

fn emitEnsureArray(self: *Compiler, name: []const u8) Error!void {
    if (Compiler.isSuperglobal(name)) {
        try self.emitOp(.ensure_array_var);
        try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(name) }));
        try self.emitByte(0);
        return;
    }
    if (self.local_slots.get(name)) |slot| {
        try self.emitOp(.ensure_array_local);
        try self.emitU16(slot);
        return;
    }
    if (self.arrowCaptureSlot(name)) |slot| {
        try self.emitOp(.ensure_array_local);
        try self.emitU16(slot);
        return;
    }
    if (!Compiler.isSuperglobal(name) and !self.inFunctionScope() and name.len > 0 and name[0] == '$') {
        const slot = self.getOrCreateSlot(name);
        try self.emitOp(.ensure_array_local);
        try self.emitU16(slot);
        return;
    }
    const idx = try self.addConstant(.{ .string = Value.String.borrowed(name) });
    try self.emitOp(.ensure_array_var);
    try self.emitU16(idx);
    try self.emitByte(0);
}

// Bind a source lvalue without leaving an evaluated value on the stack.
// Assignments, reference returns, and literal entries use the same machinery.
pub fn compileReferenceBinding(self: *Compiler, source: u32, dst: u16) Error!bool {
    const node = self.ast.nodes[source];
    switch (node.tag) {
        .variable, .identifier => {
            try self.emitOp(.make_var_ref);
            try self.emitU16(dst);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(self.ast.tokenSlice(node.main_token)) }));
        },
        .variable_variable => {
            try self.compileNode(node.data.lhs);
            try self.emitOp(.make_var_var_ref);
            try self.emitU16(dst);
        },
        .array_access, .array_push_target => {
            // $GLOBALS['x'] is the global variable x itself
            if (node.tag == .array_access and node.data.rhs != 0 and isGlobalsFetch(self, node.data.lhs)) {
                try self.compileNode(node.data.rhs);
                try self.emitOp(.make_global_ref);
                try self.emitU16(dst);
                return true;
            }
            try compileVivifyChain(self, node.data.lhs);
            if (node.tag == .array_push_target) {
                try self.emitOp(.make_var_array_append_ref);
            } else {
                try self.compileNode(node.data.rhs);
                try self.emitOp(.make_var_array_elem_ref);
            }
            try self.emitU16(dst);
        },
        .property_access => {
            // FETCH_OBJ_W: the base is fetched for writing
            try compilePropWriteBase(self, node.data.lhs);
            if (self.isDynamicProp(node)) {
                try self.compileNode(node.data.rhs);
                try self.emitOp(.make_var_prop_ref_dyn);
                try self.emitU16(dst);
            } else {
                try self.emitOp(.make_var_prop_ref);
                try self.emitU16(dst);
                try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(self.propName(node)) }));
            }
        },
        .static_prop_access => {
            const class_name = resolveNodeClassName(self, self.ast.nodes[node.data.lhs]) catch return false;
            var prop_name = self.ast.tokenSlice(node.main_token);
            if (prop_name.len > 0 and prop_name[0] == '$') prop_name = prop_name[1..];
            try self.emitOp(.make_var_static_prop_ref);
            try self.emitU16(dst);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(prop_name) }));
        },
        .call, .method_call, .static_call => {
            try self.emitOp(.reset_return_ref);
            try self.compileNode(source);
            try self.emitOp(.bind_ref_from_return);
            try self.emitU16(dst);
            try self.emitOp(.pop);
        },
        else => return false,
    }
    return true;
}

// zend_is_assign_to_self: the right side is the plain variable at the root
// of the target's chain
// a right side that is an assignment (or a chain of them) writing the
// variable the target's containers start from, or binding a reference to it:
// php fetches the containers only after the right side ran
// (zend_delayed_compile_var), so they see what it did to the variable
fn rhsAssignsRoot(self: *Compiler, target_idx: u32, rhs_idx: u32) bool {
    const root = assignRoot(self, target_idx) orelse return false;
    var idx = rhs_idx;
    while (true) {
        const node = self.ast.nodes[idx];
        if (node.tag != .assign) return false;
        if (assignRoot(self, node.data.lhs)) |written| if (std.mem.eql(u8, written, root)) return true;
        const value = self.ast.nodes[node.data.rhs];
        if (value.tag == .ref_target) {
            const bound = assignRoot(self, value.data.lhs) orelse return false;
            return std.mem.eql(u8, bound, root);
        }
        idx = node.data.rhs;
    }
}

// the variable a write target's containers start from
fn assignRoot(self: *Compiler, target_idx: u32) ?[]const u8 {
    var node = self.ast.nodes[target_idx];
    while (node.tag == .array_access or node.tag == .array_push_target) node = self.ast.nodes[node.data.lhs];
    if (node.tag != .variable) return null;
    return self.ast.tokenSlice(node.main_token);
}

fn isAssignToSelf(self: *Compiler, target_idx: u32, rhs_idx: u32) bool {
    const rhs = self.ast.nodes[rhs_idx];
    if (rhs.tag != .variable) return false;
    var node = self.ast.nodes[target_idx];
    while (node.tag == .array_access or node.tag == .array_push_target or node.tag == .property_access) node = self.ast.nodes[node.data.lhs];
    if (node.tag != .variable) return false;
    return std.mem.eql(u8, self.ast.tokenSlice(node.main_token), self.ast.tokenSlice(rhs.main_token));
}

// what compileReferenceBinding can make a reference of
fn isReferenceSource(self: *Compiler, source: u32) bool {
    return switch (self.ast.nodes[source].tag) {
        .variable, .identifier, .array_access, .array_push_target, .property_access, .call, .method_call, .static_call => true,
        .static_prop_access => blk: {
            _ = resolveNodeClassName(self, self.ast.nodes[self.ast.nodes[source].data.lhs]) catch break :blk false;
            break :blk true;
        },
        else => false,
    };
}

// Move the temporary binding into the owning operand-stack provenance. No
// synthetic variable survives the expression or holds a returned local alive.
fn compileReferenceSource(self: *Compiler, source: u32) Error!void {
    return compileReferenceSourceAs(self, source, "\x00reference-source");
}

fn compileReferenceSourceAs(self: *Compiler, source: u32, name: []const u8) Error!void {
    const dst = try self.addConstant(.{ .string = Value.String.borrowed(name) });
    if (!try compileReferenceBinding(self, source, dst)) return error.CompileError;
    try self.emitOp(.reference_source);
    try self.emitU16(dst);
}

// php's type name for a value the compiler knows (zend_eval_const_expr
// folds it to a zval), or null when it is known only at run time
fn compileTimeTypeName(self: *Compiler, idx: u32) ?[]const u8 {
    if (stack_grow.needed()) return stack_grow.call(compileTimeTypeName, .{ self, idx }) orelse null;
    if (idx == 0) return null;
    const n = self.ast.nodes[idx];
    return switch (n.tag) {
        .integer_literal => "int",
        .float_literal => "float",
        .string_literal => if (@import("compiler_class.zig").isEncapsString(self.ast, n)) null else "string",
        .true_literal => "true",
        .false_literal => "false",
        .null_literal => "null",
        .array_literal => for (self.ast.extraSlice(n.data.lhs)) |elem_idx| {
            if (elem_idx == 0) break null;
            const elem = self.ast.nodes[elem_idx];
            if (elem.tag != .array_element or self.ast.nodes[elem.data.lhs].tag == .ref_target) break null;
            if (compileTimeTypeName(self, elem.data.lhs) == null) break null;
            if (elem.data.rhs != 0 and compileTimeTypeName(self, elem.data.rhs) == null) break null;
        } else "array",
        else => null,
    };
}

pub fn compileArrayLiteral(self: *Compiler, node: Ast.Node) Error!void {
    // zend_try_ct_eval_array: an array whose elements are all known when it
    // compiles is built then, and unpacking a known non-array in it is a
    // compile error
    const elems = self.ast.extraSlice(node.data.lhs);
    const known = for (elems) |elem_idx| {
        if (elem_idx == 0) break false;
        const elem = self.ast.nodes[elem_idx];
        if (elem.tag == .array_spread) {
            if (compileTimeTypeName(self, elem.data.lhs) == null) break false;
        } else if (elem.tag != .array_element or self.ast.nodes[elem.data.lhs].tag == .ref_target or
            compileTimeTypeName(self, elem.data.lhs) == null or (elem.data.rhs != 0 and compileTimeTypeName(self, elem.data.rhs) == null)) break false;
    } else elems.len > 0;
    if (known) for (elems) |elem_idx| {
        const elem = self.ast.nodes[elem_idx];
        if (elem.tag != .array_spread) continue;
        const type_name = compileTimeTypeName(self, elem.data.lhs).?;
        if (!std.mem.eql(u8, type_name, "array")) return self.failFmt(node.main_token, "Only arrays and Traversables can be unpacked, {s} given", .{type_name});
    };
    try self.emitOp(.array_new);
    var last_token = node.main_token;
    for (self.ast.extraSlice(node.data.lhs)) |elem_idx| {
        // an omitted element only means something in a destructuring
        // target; php reports it at the line it last compiled
        if (elem_idx == 0) return self.fail(last_token, "Cannot use empty array elements in arrays");
        const first = self.ast.nodes[self.ast.nodes[elem_idx].data.lhs];
        if (first.main_token != 0) last_token = first.main_token;
        const elem = self.ast.nodes[elem_idx];
        if (elem.tag == .array_spread) {
            try self.compileNode(elem.data.lhs);
            if (self.const_expr) try self.emitOp(.const_expr_unpack_check);
            try self.emitOp(.array_spread);
            try self.emitByte(0);
            continue;
        }
        const value = self.ast.nodes[elem.data.lhs];
        if (elem.data.rhs != 0) try self.compileNode(elem.data.rhs);
        // `&$this` can't bind $this: php wraps a copy in a reference only the
        // array holds, which behaves as the plain value
        const this_ref = value.tag == .ref_target and self.ast.nodes[value.data.lhs].tag == .variable and
            std.mem.eql(u8, self.ast.tokenSlice(self.ast.nodes[value.data.lhs].main_token), "$this");
        if (this_ref) {
            try self.compileNode(value.data.lhs);
            try self.emitOp(if (elem.data.rhs != 0) .array_set_elem else .array_push);
        } else if (value.tag == .ref_target) {
            try compileReferenceSource(self, value.data.lhs);
            try self.emitOp(if (elem.data.rhs != 0) .array_set_elem_ref else .array_push_ref);
        } else {
            try self.compileNode(elem.data.lhs);
            try self.emitOp(if (elem.data.rhs != 0) .array_set_elem else .array_push);
        }
    }
}

pub fn compilePropertyAccess(self: *Compiler, node: Ast.Node) Error!void {
    if (try compileDelayedReadChain(self, node)) return;
    try compilePropertyFetch(self, node, null);
}

// the key of a read chain's link that needs code of its own (php's TMP),
// null for a static property name, a literal or a plain variable, which the
// fetch reads as it runs
fn delayedLinkKey(self: *Compiler, link: Ast.Node) ?u32 {
    if (link.tag == .array_access) return if (pureOperand(self, link.data.rhs)) null else link.data.rhs;
    if (link.main_token == 0 and !pureOperand(self, link.data.rhs)) return link.data.rhs;
    return null;
}

// zend_delayed_compile_dim and zend_delayed_compile_prop for a read
// (`$a[f()][g()]`, `$o->{f()}->p`): the keys that need code run first, in
// order, and the fetches after them, from the base; a plain variable as the
// base is read by the first fetch, so its undefined warning comes after the
// keys and a key that reassigns it is seen. the keys wait under the base,
// the first nearest it: [kn .. k1, base], and each fetch swaps its key up
fn compileDelayedReadChain(self: *Compiler, top: Ast.Node) Error!bool {
    if (self.const_expr) return false;
    if (!isReadLink(top)) return false;
    // a link of a long chain already found to keep the plain order
    if (self.plain_read_links.contains(top.data.lhs)) return false;
    var count: usize = 0;
    var delayed = false;
    var last = top;
    var cur = top;
    while (isReadLink(cur)) : (cur = self.ast.nodes[cur.data.lhs]) {
        count += 1;
        last = cur;
        if (delayedLinkKey(self, cur) != null) delayed = true;
    }
    const base_idx = last.data.lhs;
    const base = self.ast.nodes[base_idx];
    // a base on a method or nullsafe chain keeps the chain's own order
    const keeps_order = switch (base.tag) {
        .method_call, .nullsafe_method_call, .nullsafe_property_access => true,
        else => false,
    };
    if (!delayed or keeps_order) {
        // every inner link would scan the rest of the chain again and give
        // the same answer: remember them, so a long chain stays linear
        if (count > plain_chain_scan) {
            var link = top;
            while (isReadLink(link)) : (link = self.ast.nodes[link.data.lhs]) try self.plain_read_links.put(self.allocator, link.data.lhs, {});
        }
        return false;
    }
    var buf: [32]Ast.Node = undefined;
    const links = if (count <= buf.len) buf[0..count] else try self.allocator.alloc(Ast.Node, count);
    defer if (links.ptr != &buf) self.allocator.free(links);
    cur = top;
    for (links) |*link| {
        link.* = cur;
        cur = self.ast.nodes[cur.data.lhs];
    }
    const late_base = base.tag == .variable;
    var waiting: usize = 0;
    var i = count;
    while (i > 0) {
        i -= 1;
        if (delayedLinkKey(self, links[i]) != null) waiting += 1;
    }
    // the keys and the base wait on the operand stack together
    if (waiting + 1 >= 1024) {
        try self.emitOp(.reserve_stack);
        try self.emitU32(@intCast(waiting + 1));
    }
    if (!late_base) try self.compileNode(base_idx);
    i = count;
    while (i > 0) {
        i -= 1;
        const key = delayedLinkKey(self, links[i]) orelse continue;
        try compileOutsideChain(self, key);
    }
    // the keys ran first to last, so the first sits deepest: turned over
    // (with the base below them) they wait as [kn .. k1, base]
    const turned = if (late_base) waiting else waiting + 1;
    if (turned > 1) {
        try self.emitOp(.reverse);
        try self.emitU32(@intCast(turned));
    }
    if (late_base) try self.compileNode(base_idx);
    i = count;
    while (i > 0) {
        i -= 1;
        const link = links[i];
        const waited = delayedLinkKey(self, link) != null;
        if (link.tag == .array_access) {
            if (waited) try self.emitOp(.swap) else try compileOutsideChain(self, link.data.rhs);
            try self.emitOp(.array_get);
            continue;
        }
        if (!self.isDynamicProp(link)) {
            const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(link)) });
            try self.emitOp(.get_prop);
            try self.emitU16(name_idx);
            continue;
        }
        if (waited) {
            try self.emitOp(.swap);
        } else if (link.main_token == 0) {
            try compileOutsideChain(self, link.data.rhs);
        } else {
            try self.emitGetVar(self.ast.tokenSlice(self.ast.nodes[link.data.rhs].main_token));
        }
        try self.emitOp(.get_prop_dynamic);
    }
    return true;
}

// chains up to this long are scanned again for each inner link
const plain_chain_scan = 32;

fn isReadLink(node: Ast.Node) bool {
    return (node.tag == .array_access and node.data.rhs != 0) or node.tag == .property_access;
}

fn compilePropertyFetch(self: *Compiler, node: Ast.Node, guard: ?ArgGuard) Error!void {
    // outermost chain link sets up the nullsafe-jump collection. inner nullsafe
    // links append their short-circuit jumps to this list so a `$x?->y()->z`
    // chain skips both `y()` and `z` when $x is null
    var local_jumps: std.ArrayListUnmanaged(usize) = .empty;
    const owns_chain = self.nullsafe_chain_jumps == null and lhsIsChainLink(self.ast, node);
    if (owns_chain) self.nullsafe_chain_jumps = &local_jumps;
    defer if (owns_chain) {
        for (local_jumps.items) |j| self.patchJumpLate(j);
        self.nullsafe_chain_jumps = null;
        local_jumps.deinit(self.allocator);
    };

    try self.compileNode(node.data.lhs);
    if (self.const_expr) return constExprPropFetch(self, node);
    // php 8.6 fetches an object held in a constant for writing
    if (guard) |g| if (!g.by_value and isTemporaryContainer(self, node.data.lhs) and !isConstantFetch(self, node.data.lhs)) try emitArgGuard(self, g, .arg_temp_container);
    if (self.isDynamicProp(node)) {
        if (node.main_token == 0) {
            // $obj->{expr}: compile the expression as property name
            try compileOutsideChain(self, node.data.rhs);
        } else {
            // $obj->$field: load variable value as property name
            const prop_node = self.ast.nodes[node.data.rhs];
            const var_name = self.ast.tokenSlice(prop_node.main_token);
            try self.emitGetVar(var_name);
        }
        if (guard) |g| try emitArgGuard(self, g, .arg_guard_prop_dynamic);
        try self.emitOp(.get_prop_dynamic);
    } else {
        const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(node)) });
        if (guard) |g| try emitArgGuard(self, g, .arg_guard_prop);
        try self.emitOp(.get_prop);
        try self.emitU16(name_idx);
    }
}

// zend_ast_evaluate's ZEND_AST_PROP, with the object already pushed: the
// name is evaluated and made a string, then only an enum's properties may
// be read
fn constExprPropFetch(self: *Compiler, node: Ast.Node) Error!void {
    if (!self.isDynamicProp(node)) {
        try self.emitLiteral(.{ .string = Value.String.borrowed(self.propName(node)) });
    } else if (node.main_token != 0) {
        try self.emitGetVar(self.ast.tokenSlice(self.ast.nodes[node.data.rhs].main_token));
    } else {
        try self.compileNode(node.data.rhs);
    }
    try self.emitOp(.const_expr_prop_check);
    try self.emitOp(.get_prop_dynamic);
}

// a static property or method on a nullsafe chain (`$a?->b()::$c`,
// `::c()`) is part of what the chain skips
pub fn compileStaticMemberOnChain(self: *Compiler, node: Ast.Node, comptime compile: fn (*Compiler, Ast.Node) Error!void) Error!void {
    var local_jumps: std.ArrayListUnmanaged(usize) = .empty;
    const owns_chain = self.nullsafe_chain_jumps == null and lhsIsChainLink(self.ast, node);
    if (owns_chain) self.nullsafe_chain_jumps = &local_jumps;
    defer if (owns_chain) {
        for (local_jumps.items) |j| self.patchJumpLate(j);
        self.nullsafe_chain_jumps = null;
        local_jumps.deinit(self.allocator);
    };
    try compile(self, node);
}

fn lhsIsChainLink(ast: anytype, node: Ast.Node) bool {
    const lhs = ast.nodes[node.data.lhs];
    return switch (lhs.tag) {
        .property_access, .method_call, .nullsafe_property_access, .nullsafe_method_call, .array_access => true,
        else => false,
    };
}

// php puts a method call on the line of the method name (the line traces and
// the call's errors report), not the line the object expression starts on
pub fn compileMethodCall(self: *Compiler, node: Ast.Node) Error!void {
    var local_jumps: std.ArrayListUnmanaged(usize) = .empty;
    const owns_chain = self.nullsafe_chain_jumps == null and lhsIsChainLink(self.ast, node);
    if (owns_chain) self.nullsafe_chain_jumps = &local_jumps;
    defer if (owns_chain) {
        for (local_jumps.items) |j| self.patchJumpLate(j);
        self.nullsafe_chain_jumps = null;
        local_jumps.deinit(self.allocator);
    };

    try self.compileNode(node.data.lhs);
    const args = self.ast.extraSlice(node.data.rhs);

    if (self.ast.tokens[node.main_token].tag == .variable) {
        const var_name = self.ast.tokenSlice(node.main_token);
        try self.emitGetVar(var_name);
        if (hasSplatOrNamed(self.ast, args)) {
            var guards = try emitSpreadArgs(self, args);
            self.current_source_offset = self.ast.tokens[node.main_token].start;
            try emitCallOp(self, &guards, .method_call_dynamic_spread, .{});
        } else {
            var guards = try compileArgs(self, args);
            self.current_source_offset = self.ast.tokens[node.main_token].start;
            try emitCallOp(self, &guards, .method_call_dynamic, .{ .argc = @intCast(args.len) });
        }
        return;
    }

    const method_name = self.ast.tokenSlice(node.main_token);
    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });

    if (hasSplatOrNamed(self.ast, args)) {
        var guards = try emitSpreadArgs(self, args);
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        try emitCallOp(self, &guards, .method_call_spread, .{ .a = name_idx });
    } else {
        var guards = try compileArgs(self, args);
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        try emitCallOp(self, &guards, .method_call, .{ .a = name_idx, .argc = @intCast(args.len) });
    }
}

pub fn compileNullsafePropertyAccess(self: *Compiler, node: Ast.Node) Error!void {
    return compileNullsafePropertyFetch(self, node, false);
}

// quiet under `??`: the property reads as isset would, without a warning
fn compileNullsafePropertyFetch(self: *Compiler, node: Ast.Node, quiet: bool) Error!void {
    // create or reuse the chain jump-list. when an outer chain link is
    // collecting, append our short-circuit jump there; otherwise patch locally
    var local_jumps: std.ArrayListUnmanaged(usize) = .empty;
    const owns_chain = self.nullsafe_chain_jumps == null;
    if (owns_chain) self.nullsafe_chain_jumps = &local_jumps;
    defer if (owns_chain) {
        for (local_jumps.items) |j| self.patchJumpLate(j);
        self.nullsafe_chain_jumps = null;
        local_jumps.deinit(self.allocator);
    };

    if (quiet) try compileCoalesceFetch(self, node.data.lhs) else try self.compileNode(node.data.lhs);
    const skip_jump = try self.emitJump(.jump_if_not_null);
    const end_jump = try self.emitJump(.jump);
    try self.patchJump(skip_jump);
    if (self.const_expr and !quiet) {
        try constExprPropFetch(self, node);
        return self.nullsafe_chain_jumps.?.append(self.allocator, end_jump);
    }
    if (self.isDynamicProp(node)) {
        // the name is only evaluated when the object isn't null
        if (node.main_token == 0) {
            try compileOutsideChain(self, node.data.rhs);
        } else {
            try self.emitGetVar(self.ast.tokenSlice(self.ast.nodes[node.data.rhs].main_token));
        }
        try self.emitOp(if (quiet) .get_prop_coalesce_dynamic else .get_prop_dynamic);
        return self.nullsafe_chain_jumps.?.append(self.allocator, end_jump);
    }
    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(self.propName(node)) });
    try self.emitOp(if (quiet) .get_prop_coalesce else .get_prop);
    try self.emitU16(name_idx);
    try self.nullsafe_chain_jumps.?.append(self.allocator, end_jump);
}

pub fn compileNullsafeMethodCall(self: *Compiler, node: Ast.Node) Error!void {
    var local_jumps: std.ArrayListUnmanaged(usize) = .empty;
    const owns_chain = self.nullsafe_chain_jumps == null;
    if (owns_chain) self.nullsafe_chain_jumps = &local_jumps;
    defer if (owns_chain) {
        for (local_jumps.items) |j| self.patchJumpLate(j);
        self.nullsafe_chain_jumps = null;
        local_jumps.deinit(self.allocator);
    };

    try self.compileNode(node.data.lhs);
    const skip_jump = try self.emitJump(.jump_if_not_null);
    const end_jump = try self.emitJump(.jump);
    try self.patchJump(skip_jump);
    const args = self.ast.extraSlice(node.data.rhs);
    const method_name = self.ast.tokenSlice(node.main_token);
    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });

    if (hasSplatOrNamed(self.ast, args)) {
        var guards = try emitSpreadArgs(self, args);
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        try emitCallOp(self, &guards, .method_call_spread, .{ .a = name_idx });
    } else {
        var guards = try compileArgs(self, args);
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        try emitCallOp(self, &guards, .method_call, .{ .a = name_idx, .argc = @intCast(args.len) });
    }
    try self.nullsafe_chain_jumps.?.append(self.allocator, end_jump);
}

// parent::$prop::get() / parent::$prop::set($v) inside that property's own
// hook (zend_compile_parent_property_hook_call); written in parentheses it
// is an ordinary static call on the static property's value
// the property named in parent::$prop::get() when the static call has that
// shape: `parent`, a literal property name (`$x`, `${0}`, `${'x'}`) and a
// get or set method
fn parentHookProperty(self: *Compiler, node: Ast.Node) ?[]const u8 {
    const class_node = self.ast.nodes[node.data.lhs];
    if (class_node.tag != .static_prop_access) return null;
    const prop = if (class_node.main_token != 0) blk: {
        const written = self.ast.tokenSlice(class_node.main_token);
        if (written.len < 2 or written[0] != '$') return null;
        break :blk written[1..];
    } else blk: {
        // ${literal}: php's ZEND_AST_ZVAL, converted to a string
        const name_node = self.ast.nodes[class_node.data.rhs];
        const text = self.ast.tokenSlice(name_node.main_token);
        switch (name_node.tag) {
            .integer_literal => {
                for (text) |c| if (!std.ascii.isDigit(c)) return null;
                if (text.len > 1 and text[0] == '0') return null;
                break :blk text;
            },
            .string_literal => {
                if (text.len < 2 or text[0] != '\'' or text[text.len - 1] != '\'') return null;
                const inner = text[1 .. text.len - 1];
                if (std.mem.indexOfScalar(u8, inner, '\\') != null) return null;
                break :blk inner;
            },
            else => return null,
        }
    };
    const parent_node = self.ast.nodes[class_node.data.lhs];
    if (parent_node.tag != .identifier or !std.ascii.eqlIgnoreCase(self.ast.tokenSlice(parent_node.main_token), "parent")) return null;
    const method = self.ast.tokenSlice(node.main_token);
    if (!std.ascii.eqlIgnoreCase(method, "set") and !std.ascii.eqlIgnoreCase(method, "get")) return null;
    return prop;
}

fn compileParentHookCall(self: *Compiler, node: Ast.Node) Error!bool {
    const prop = parentHookProperty(self, node) orelse return false;
    const method = self.ast.tokenSlice(node.main_token);
    const is_set = std.ascii.eqlIgnoreCase(method, "set");
    const kind: []const u8 = if (is_set) "set" else "get";
    if (self.current_class.len == 0) return self.fail(node.main_token, "Cannot use \"parent\" when no class scope is active");
    if (self.hook_property.len == 0) return self.failFmt(node.main_token, "Must not use parent::${s}::{s}() outside a property hook", .{ prop, kind });
    if (!std.mem.eql(u8, prop, self.hook_property)) return self.failFmt(node.main_token, "Must not use parent::${s}::{s}() in a different property (${s})", .{ prop, kind, self.hook_property });
    if (is_set != self.hook_is_set) return self.failFmt(node.main_token, "Must not use parent::${s}::{s}() in a different property hook ({s})", .{ prop, kind, if (self.hook_is_set) "set" else "get" });

    const args = self.ast.extraSlice(node.data.rhs);
    // named or unpacked arguments travel as one array (argc 0xFF), bound
    // against the hook's parameter at run time
    const packed_args = hasSplatOrNamed(self.ast, args);
    var guards: ArgGuards = .empty;
    if (packed_args) {
        guards = try emitSpreadArgs(self, args);
    } else {
        for (args) |a| try self.compileNode(a);
    }
    const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(prop) });
    // hook parameters are never by reference (callSiteByValue)
    try patchArgGuards(self, &guards, self.chunk.offset());
    try self.emitOp(.parent_hook_call);
    try self.emitU16(prop_idx);
    try self.emitByte(@intFromBool(is_set));
    try self.emitByte(if (packed_args) 0xFF else @intCast(args.len));
    // the skip over the plain property access that follows
    try self.emitU16(@intCast(OpCode.get_prop.width()));
    try self.emitOp(if (is_set) .set_prop else .get_prop);
    try self.emitU16(prop_idx);
    return true;
}

pub fn compileStaticCall(self: *Compiler, node: Ast.Node) Error!void {
    if (try compileParentHookCall(self, node)) return;
    // unwrap (grouped_expr) wrapping so (new X())::foo() is dispatched as a
    // dynamic static call against the inner new-expression
    var class_lhs_idx = node.data.lhs;
    var class_node = self.ast.nodes[class_lhs_idx];
    while (class_node.tag == .grouped_expr) {
        class_lhs_idx = class_node.data.lhs;
        class_node = self.ast.nodes[class_lhs_idx];
    }
    const method_name = self.ast.tokenSlice(node.main_token);
    const args = self.ast.extraSlice(node.data.rhs);

    // `$var::m()` and `A::$prop::m()`: the class is the value
    const static_prop = class_node.tag == .static_prop_access and class_node.main_token != 0 and
        std.mem.startsWith(u8, self.ast.tokenSlice(class_node.main_token), "$");
    if (class_node.tag == .variable or static_prop) {
        try compileClassRef(self, class_lhs_idx);
        const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });
        if (hasSplatOrNamed(self.ast, args)) return emitDynStaticSpread(self, method_idx, args);
        var guards = try compileArgs(self, args);
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        try emitCallOp(self, &guards, .static_call_dynamic, .{ .a = method_idx, .argc = @intCast(args.len) });
        return;
    }

    // Class::method when the class side is an expression that produces an
    // object (e.g. (new X())::foo()): evaluate the object, derive its class,
    // then emit static_call_dynamic
    switch (class_node.tag) {
        .new_expr, .new_expr_dynamic, .anonymous_class, .method_call, .nullsafe_method_call, .call, .property_access, .nullsafe_property_access, .array_access => {
            // a nullsafe chain in the class short-circuits the call too
            var local_jumps: std.ArrayListUnmanaged(usize) = .empty;
            const owns_chain = self.nullsafe_chain_jumps == null and switch (class_node.tag) {
                .method_call, .nullsafe_method_call, .property_access, .nullsafe_property_access => true,
                else => false,
            };
            if (owns_chain) self.nullsafe_chain_jumps = &local_jumps;
            defer if (owns_chain) {
                for (local_jumps.items) |j| self.patchJumpLate(j);
                self.nullsafe_chain_jumps = null;
                local_jumps.deinit(self.allocator);
            };
            try self.compileNode(class_lhs_idx);
            try self.emitOp(.class_ref_check);
            try self.emitByte(1);
            const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });
            if (hasSplatOrNamed(self.ast, args)) return emitDynStaticSpread(self, method_idx, args);
            var guards = try compileArgs(self, args);
            self.current_source_offset = self.ast.tokens[node.main_token].start;
            try emitCallOp(self, &guards, .static_call_dynamic, .{ .a = method_idx, .argc = @intCast(args.len) });
            return;
        },
        // any other expression in the class position, `(self::class)::m()`,
        // `A::NAME::m()`, `('A')::m()`: its value names the class. a name in
        // parentheses, `(NAME)::m()`, is a constant
        .identifier, .qualified_name => if (class_lhs_idx != node.data.lhs) {
            try compileClassRef(self, class_lhs_idx);
            const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });
            if (hasSplatOrNamed(self.ast, args)) return emitDynStaticSpread(self, method_idx, args);
            var guards = try compileArgs(self, args);
            self.current_source_offset = self.ast.tokens[node.main_token].start;
            try emitCallOp(self, &guards, .static_call_dynamic, .{ .a = method_idx, .argc = @intCast(args.len) });
            return;
        },
        else => {
            try compileClassRef(self, class_lhs_idx);
            const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });
            if (hasSplatOrNamed(self.ast, args)) return emitDynStaticSpread(self, method_idx, args);
            var guards = try compileArgs(self, args);
            self.current_source_offset = self.ast.tokens[node.main_token].start;
            try emitCallOp(self, &guards, .static_call_dynamic, .{ .a = method_idx, .argc = @intCast(args.len) });
            return;
        },
    }

    // self:: and parent:: forward the caller's late static binding, so they
    // are resolved as the call runs
    const forwarding = class_node.tag == .identifier and blk: {
        const written = self.ast.tokenSlice(class_node.main_token);
        break :blk std.mem.eql(u8, written, "self") or std.mem.eql(u8, written, "parent");
    };
    const class_name = if (forwarding) blk: {
        _ = try resolveNodeClassName(self, class_node);
        break :blk self.ast.tokenSlice(class_node.main_token);
    } else try resolveNodeClassName(self, class_node);
    const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
    const method_idx = try self.addConstant(.{ .string = Value.String.borrowed(method_name) });

    if (hasSplatOrNamed(self.ast, args)) {
        var guards = try emitSpreadArgs(self, args);
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        try emitCallOp(self, &guards, .static_call_spread, .{ .a = class_idx, .b = method_idx });
    } else {
        var guards = try compileArgs(self, args);
        self.current_source_offset = self.ast.tokens[node.main_token].start;
        try emitCallOp(self, &guards, .static_call, .{ .a = class_idx, .b = method_idx, .argc = @intCast(args.len) });
    }
}

// an operand whose evaluation can't change a variable: a literal, a
// variable read, a constant
fn pureOperand(self: *Compiler, idx: u32) bool {
    return switch (self.ast.nodes[idx].tag) {
        .integer_literal, .float_literal, .string_literal, .true_literal, .false_literal, .null_literal, .variable, .identifier => true,
        else => false,
    };
}

// a class expression's value, refused right away unless it can name a class
// (php fetches the class before the method name and the arguments)
fn compileClassRef(self: *Compiler, node_idx: u32) Error!void {
    try self.compileNode(node_idx);
    try self.emitOp(.class_ref_check);
    try self.emitByte(0);
}

// the same, kept as a class name: an object gives its class
fn compileClassRefValue(self: *Compiler, node_idx: u32) Error!void {
    try self.compileNode(node_idx);
    try self.emitOp(.class_ref_check);
    try self.emitByte(1);
}

// a static call on a class only known at run time, its arguments in an array:
// the class value is on the stack, the method name a constant
fn emitDynStaticSpread(self: *Compiler, method_idx: u16, args: []const u32) Error!void {
    try self.emitOp(.constant);
    try self.emitU16(method_idx);
    var guards = try emitSpreadArgs(self, args);
    try emitCallOp(self, &guards, .static_call_dyn_both_spread, .{});
}

pub fn compileDynamicStaticCall(self: *Compiler, node: Ast.Node) Error!void {
    const class_node = self.ast.nodes[node.data.lhs];
    const extra = self.ast.extraSlice(node.data.rhs);
    const method_expr = extra[0];
    const args = extra[1..];

    if (hasSplatOrNamed(self.ast, args)) {
        if (class_node.tag == .variable) {
            try compileClassRef(self, node.data.lhs);
        } else {
            const class_name = try resolveNodeClassName(self, class_node);
            try self.emitOp(.constant);
            try self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(class_name) }));
        }
        try self.compileNode(method_expr);
        var guards = try emitSpreadArgs(self, args);
        try emitCallOp(self, &guards, .static_call_dyn_both_spread, .{});
        return;
    }

    if (class_node.tag == .variable) {
        try compileClassRef(self, node.data.lhs);
        try self.compileNode(method_expr);
        var guards = try compileArgs(self, args);
        try emitCallOp(self, &guards, .static_call_dyn_both, .{ .argc = @intCast(args.len) });
    } else {
        const class_name = try resolveNodeClassName(self, class_node);
        const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
        try self.compileNode(method_expr);
        var guards = try compileArgs(self, args);
        try emitCallOp(self, &guards, .static_call_dyn_method, .{ .a = class_idx, .argc = @intCast(args.len) });
    }
}

// Class::{expr} and $class::{expr}
pub fn compileDynamicClassConst(self: *Compiler, node: Ast.Node) Error!void {
    const class_node = self.ast.nodes[node.data.lhs];
    if (class_node.tag == .identifier or class_node.tag == .qualified_name) {
        const class_name = try resolveNodeClassName(self, class_node);
        const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
        try self.compileNode(node.data.rhs);
        try self.emitOp(.get_class_const_dyn_name);
        try self.emitU16(class_idx);
        return;
    }
    try self.compileNode(node.data.lhs);
    try self.compileNode(node.data.rhs);
    try self.emitOp(.get_class_const_dyn_both);
}

pub fn compileStaticPropAccess(self: *Compiler, node: Ast.Node) Error!void {
    return compileStaticPropRead(self, node, false);
}

// a quiet read (isset, ??, empty) finds nothing instead of throwing when the
// class or the static property does not exist
fn compileStaticPropRead(self: *Compiler, node: Ast.Node, quiet: bool) Error!void {
    const class_node = self.ast.nodes[node.data.lhs];

    // Class::{expr} / Class::$$var / Class::${expr} - dynamic property name.
    // parser sets main_token=0 and stores the name expression in node.data.rhs
    if (node.main_token == 0 and node.data.rhs != 0) {
        // dynamic class expression too ($cls::${expr}) - both names runtime
        if (class_node.tag != .identifier and class_node.tag != .qualified_name) {
            try self.compileNode(node.data.lhs);
            try self.compileNode(node.data.rhs);
            try self.emitOp(if (quiet) .get_static_prop_dyn_both_quiet else .get_static_prop_dyn_both);
            return;
        }
        const class_name = try resolveNodeClassName(self, class_node);
        const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
        try self.compileNode(node.data.rhs);
        try self.emitOp(if (quiet) .get_static_prop_dyn_name_quiet else .get_static_prop_dyn_name);
        try self.emitU16(class_idx);
        return;
    }

    if (node.main_token != 0 and self.ast.tokens[node.main_token].tag == .kw_class and
        class_node.tag != .identifier and class_node.tag != .qualified_name)
    {
        // zend_compile_class_name: a literal number is no class name, and
        // another expression folded to a constant can't have one, except a
        // string, which names its class
        var inner = node.data.lhs;
        while (self.ast.nodes[inner].tag == .grouped_expr) inner = self.ast.nodes[inner].data.lhs;
        switch (self.ast.nodes[inner].tag) {
            .integer_literal, .float_literal => return self.fail(firstToken(self, inner), "Illegal class name"),
            else => {},
        }
        if (foldsToConstant(self, node.data.lhs)) {
            const v = self.evalConstExpr(node.data.lhs);
            const what: []const u8 = switch (v) {
                .null => "null",
                .bool => |b| if (b) "true" else "false",
                .int => "int",
                .float => "float",
                .array => "array",
                else => "",
            };
            if (what.len > 0) return self.failFmt(firstToken(self, node.data.lhs), "Cannot use \"::class\" on {s}", .{what});
            if (v == .string) {
                const name = v.string.bytes();
                try self.emitLiteral(.{ .string = Value.String.borrowed(if (name.len > 0 and name[0] == '\\') name[1..] else name) });
                return;
            }
        }
        try self.compileNode(node.data.lhs);
        try self.emitOp(.get_obj_class);
        return;
    }

    // dynamic class expression (function call, method call, etc.)
    if (class_node.tag != .identifier and class_node.tag != .qualified_name) {
        try self.compileNode(node.data.lhs);
        const raw_name = self.ast.tokenSlice(node.main_token);
        const is_prop = raw_name.len > 0 and raw_name[0] == '$';
        const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(if (is_prop) raw_name[1..] else raw_name) });
        try self.emitOp(if (!is_prop) .get_class_const_dynamic else if (quiet) .get_static_prop_dynamic_quiet else .get_static_prop_dynamic);
        try self.emitU16(prop_idx);
        return;
    }

    const raw = self.ast.tokenSlice(node.main_token);
    const is_static_prop = raw.len > 0 and raw[0] == '$';
    const written_class = if (class_node.tag == .identifier) self.ast.tokenSlice(class_node.main_token) else "";
    // a closure's scope is known only when it runs (zend_is_scope_known):
    // a rebound closure reads the constants of the class it is bound to
    const in_closure = std.mem.startsWith(u8, self.current_function, "{closure:") and !std.ascii.eqlIgnoreCase(raw, "class");
    const keep_written = (self.relative_const_classes or in_closure) and !is_static_prop and (std.ascii.eqlIgnoreCase(written_class, "self") or std.ascii.eqlIgnoreCase(written_class, "parent"));
    const class_name = if (!keep_written)
        try resolveNodeClassName(self, class_node)
    else if (std.ascii.eqlIgnoreCase(written_class, "self")) "self" else "parent";
    // ::class is matched in any case
    const prop_name = if (is_static_prop) raw[1..] else if (std.ascii.eqlIgnoreCase(raw, "class")) "class" else raw;
    if (self.trait_const_values and std.mem.eql(u8, prop_name, "class") and
        (std.ascii.eqlIgnoreCase(written_class, "self") or std.ascii.eqlIgnoreCase(written_class, "parent") or std.ascii.eqlIgnoreCase(written_class, "static")))
    {
        return self.emitLiteral(.{ .string = Value.String.borrowed(written_class) });
    }
    // a global constant's expression has no class of its own
    if (self.const_expr and self.current_class.len == 0 and std.mem.eql(u8, prop_name, "class") and
        (std.ascii.eqlIgnoreCase(written_class, "self") or std.ascii.eqlIgnoreCase(written_class, "parent") or std.ascii.eqlIgnoreCase(written_class, "static")))
    {
        try self.emitOp(.class_name_const_expr);
        return self.emitU16(try self.addConstant(.{ .string = Value.String.borrowed(written_class) }));
    }
    const class_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
    const prop_idx = try self.addConstant(.{ .string = Value.String.borrowed(prop_name) });
    // get_static_prop reads "class" as ::class: a static property of that
    // name goes by its name on the stack
    if (is_static_prop and std.mem.eql(u8, prop_name, "class")) {
        try self.emitConstant(prop_idx);
        try self.emitOp(if (quiet) .get_static_prop_dyn_name_quiet else .get_static_prop_dyn_name);
        return self.emitU16(class_idx);
    }
    // a bare-identifier member (not $prop, not ::class) is a class constant or
    // enum case - get_class_const throws Error on a miss instead of nulling
    if (!is_static_prop and !std.mem.eql(u8, prop_name, "class")) {
        try self.emitOp(.get_class_const);
    } else {
        try self.emitOp(if (quiet and is_static_prop) .get_static_prop_quiet else .get_static_prop);
    }
    try self.emitU16(class_idx);
    try self.emitU16(prop_idx);
}

// the class operand of a static property write: a written class name resolved
// against the namespace and imports, or a `$var` the vm reads at run time
fn staticClassOperand(self: *Compiler, class_node: Ast.Node) ![]const u8 {
    if (class_node.tag == .identifier or class_node.tag == .qualified_name) return resolveNodeClassName(self, class_node);
    return self.ast.tokenSlice(class_node.main_token);
}

// an operator expression over literals, which php folds while compiling
pub fn foldsToConstant(self: *Compiler, idx: u32) bool {
    if (stack_grow.needed()) return stack_grow.call(foldsToConstant, .{ self, idx }) orelse false;
    const n = self.ast.nodes[idx];
    return switch (n.tag) {
        .integer_literal, .float_literal, .true_literal, .false_literal, .null_literal, .string_literal => n.tag != .string_literal or self.ast.tokens[n.main_token].tag != .heredoc,
        .grouped_expr => foldsToConstant(self, n.data.lhs),
        .array_literal => blk: {
            for (self.ast.extraSlice(n.data.lhs)) |el_idx| {
                const el = self.ast.nodes[el_idx];
                if (el.tag != .array_element or !foldsToConstant(self, el.data.lhs)) break :blk false;
                if (el.data.rhs != 0 and !foldsToConstant(self, el.data.rhs)) break :blk false;
            }
            break :blk true;
        },
        .prefix_op => switch (self.ast.tokens[n.main_token].tag) {
            .minus, .plus, .tilde => foldsToConstant(self, n.data.lhs),
            else => false,
        },
        .binary_op => switch (self.ast.tokens[n.main_token].tag) {
            .plus, .minus, .star, .pipe, .amp, .caret, .dot => foldsToConstant(self, n.data.lhs) and foldsToConstant(self, n.data.rhs),
            else => false,
        },
        else => false,
    };
}

// an expression php folds to a constant other than a string
fn foldsToNonString(self: *Compiler, idx: u32) bool {
    if (stack_grow.needed()) return stack_grow.call(foldsToNonString, .{ self, idx }) orelse false;
    const n = self.ast.nodes[idx];
    return switch (n.tag) {
        .integer_literal, .float_literal, .true_literal, .false_literal, .null_literal => true,
        .grouped_expr => foldsToNonString(self, n.data.lhs),
        .prefix_op => switch (self.ast.tokens[n.main_token].tag) {
            .minus, .plus => switch (self.ast.nodes[n.data.lhs].tag) {
                .integer_literal, .float_literal => true,
                .grouped_expr, .prefix_op => foldsToNonString(self, n.data.lhs),
                else => false,
            },
            else => false,
        },
        .array_literal => blk: {
            for (self.ast.extraSlice(n.data.lhs)) |el_idx| {
                const el = self.ast.nodes[el_idx];
                if (el.tag != .array_element) break :blk false;
                if (!foldsToNonString(self, el.data.lhs) and self.ast.nodes[el.data.lhs].tag != .string_literal) break :blk false;
            }
            break :blk true;
        },
        else => false,
    };
}

// zend_compile_class_ref: a class given as a constant that isn't a string
pub fn checkClassRef(self: *Compiler, idx: u32) Error!void {
    if (idx == 0 or idx >= self.ast.nodes.len) return;
    const n = self.ast.nodes[idx];
    // a bare name token is a class name, whatever it spells
    if (n.tag != .grouped_expr and n.tag != .array_literal and n.tag != .prefix_op and n.tag != .integer_literal and n.tag != .float_literal) return;
    if (foldsToNonString(self, idx)) return self.fail(firstToken(self, idx), "Illegal class name");
}

// a token of the expression to report it at: a grouped expression's node
// keeps none of its own
fn firstToken(self: *Compiler, idx: u32) u32 {
    var i = idx;
    while (self.ast.nodes[i].main_token == 0 and self.ast.nodes[i].data.lhs != 0) i = self.ast.nodes[i].data.lhs;
    return self.ast.nodes[i].main_token;
}

// where php's ast puts an expression that is a node's first child (the
// line ZEND_AST_INCLUDE_OR_EVAL takes): a heredoc or nowdoc literal is its
// body, which starts on the line after its opener
fn argumentOffset(self: *Compiler, idx: u32) u32 {
    const tok = self.ast.tokens[firstToken(self, idx)];
    if (tok.tag == .heredoc or tok.tag == .nowdoc) {
        const text = self.ast.source[tok.start..tok.end];
        if (std.mem.indexOfScalar(u8, text, '\n')) |nl| return tok.start + @as(u32, @intCast(nl)) + 1;
    }
    return tok.start;
}

// zend_compile_method_call / zend_compile_static_call: a method named by a
// constant that isn't a string
pub fn checkMethodName(self: *Compiler, idx: u32) Error!void {
    if (idx == 0 or idx >= self.ast.nodes.len) return;
    if (foldsToNonString(self, idx)) return self.fail(firstToken(self, idx), "Method name must be a string");
}

pub fn resolveNodeClassName(self: *Compiler, class_node: Ast.Node) ![]const u8 {
    if (class_node.tag == .qualified_name) {
        const parts = self.ast.extraSlice(class_node.data.lhs);
        const name = try self.buildQualifiedString(parts);
        if (class_node.data.rhs == 1) return name;
        if (class_node.data.rhs == 2) {
            // `namespace\X` - relative to the current namespace, no alias lookup
            if (self.namespace.len == 0) return name;
            const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, name }) catch return name;
            self.string_allocs.append(self.allocator, qualified) catch return name;
            return qualified;
        }
        // check if the first segment is a use alias
        if (std.mem.indexOf(u8, name, "\\")) |sep| {
            const first_segment = name[0..sep];
            if (self.use_aliases.get(first_segment)) |alias_fqn| {
                const qualified = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ alias_fqn, name[sep..] }) catch return name;
                self.string_allocs.append(self.allocator, qualified) catch return name;
                return qualified;
            }
        }
        if (self.namespace.len == 0) return name;
        const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, name }) catch return name;
        self.string_allocs.append(self.allocator, qualified) catch return name;
        return qualified;
    }
    try ensureValidClassFetch(self, class_node.main_token);
    return self.resolveClassName(self.ast.tokenSlice(class_node.main_token));
}

// zend_ensure_valid_class_fetch_type: self, parent and static need a class,
// which the compiler can tell inside a named function or a class (not in a
// closure, a trait, or a file's own code, which runs where it is included)
fn ensureValidClassFetch(self: *Compiler, token: u32) Error!void {
    const written = self.ast.tokenSlice(token);
    const which: []const u8 = if (std.ascii.eqlIgnoreCase(written, "self")) "self" else if (std.ascii.eqlIgnoreCase(written, "parent")) "parent" else if (std.ascii.eqlIgnoreCase(written, "static")) "static" else return;
    if (self.closure_signature or std.mem.startsWith(u8, self.current_function, "{closure:")) return;
    const known = if (self.current_class.len == 0) self.current_function.len > 0 else !self.in_trait;
    if (!known) return;
    if (self.current_class.len == 0) return self.failFmt(token, "Cannot use \"{s}\" when no class scope is active", .{which});
}

pub fn resolveQualifiedNewName(self: *Compiler, node: Ast.Node) !struct { name: []const u8, is_absolute: bool, ns_relative: bool } {
    const first = self.ast.tokenSlice(node.main_token);
    // rhs: bit 31 = absolute, bit 30 = `namespace\` relative, rest = extra index
    const rhs_raw = node.data.rhs & ~((@as(u32, 1) << 31) | (@as(u32, 1) << 30));
    const is_absolute = (node.data.rhs & (1 << 31)) != 0;
    const ns_relative = (node.data.rhs & (1 << 30)) != 0;
    if (rhs_raw == 0) return .{ .name = first, .is_absolute = is_absolute, .ns_relative = ns_relative };
    const parts = self.ast.extraSlice(rhs_raw);
    var buf = std.ArrayListUnmanaged(u8).empty;
    try buf.appendSlice(self.allocator, first);
    for (parts[1..]) |part_tok| {
        try buf.append(self.allocator, '\\');
        try buf.appendSlice(self.allocator, self.ast.tokenSlice(part_tok));
    }
    const owned = try buf.toOwnedSlice(self.allocator);
    try self.string_allocs.append(self.allocator, owned);
    return .{ .name = owned, .is_absolute = is_absolute, .ns_relative = ns_relative };
}

pub fn compileNewExpr(self: *Compiler, node: Ast.Node) Error!void {
    const resolved = try resolveQualifiedNewName(self, node);
    const raw_name = resolved.name;
    const class_name = if (resolved.is_absolute)
        raw_name
    else if (resolved.ns_relative) blk: {
        // `new namespace\Cls` - prepend the current namespace, no alias lookup
        if (self.namespace.len == 0) break :blk raw_name;
        const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, raw_name }) catch return error.CompileError;
        self.string_allocs.append(self.allocator, qualified) catch return error.CompileError;
        break :blk qualified;
    } else if (std.mem.indexOf(u8, raw_name, "\\")) |sep| blk: {
        // check if the first segment is a use alias
        const first_segment = raw_name[0..sep];
        if (self.use_aliases.get(first_segment)) |alias_fqn| {
            const qualified = std.fmt.allocPrint(self.allocator, "{s}{s}", .{ alias_fqn, raw_name[sep..] }) catch return error.CompileError;
            self.string_allocs.append(self.allocator, qualified) catch return error.CompileError;
            break :blk qualified;
        }
        if (self.namespace.len > 0) {
            const qualified = std.fmt.allocPrint(self.allocator, "{s}\\{s}", .{ self.namespace, raw_name }) catch return error.CompileError;
            self.string_allocs.append(self.allocator, qualified) catch return error.CompileError;
            break :blk qualified;
        }
        break :blk raw_name;
    } else self.resolveClassName(raw_name);
    const args = self.ast.extraSlice(node.data.lhs);
    // the constructor call is on the line `new` is on (zend_compile_new)
    const call_offset = self.current_source_offset;
    const name_idx = try self.addConstant(.{ .string = Value.String.borrowed(class_name) });
    try self.emitOp(.new_reserve_class);
    try self.emitU16(name_idx);
    if (hasSplatOrNamed(self.ast, args)) {
        var guards = try emitSpreadArgs(self, args);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .new_obj, .{ .a = name_idx, .argc = 0xFF });
    } else {
        var guards = try compileArgs(self, args);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .new_obj, .{ .a = name_idx, .argc = @intCast(args.len) });
    }
    try self.emitOp(.new_end);
}

pub fn compileNewExprDynamic(self: *Compiler, node: Ast.Node) Error!void {
    const call_offset = self.current_source_offset;
    try compileClassRef(self, node.data.lhs);
    const args = self.ast.extraSlice(node.data.rhs);
    if (hasSplatOrNamed(self.ast, args)) {
        var guards = try emitSpreadArgs(self, args);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .new_obj_dynamic, .{ .argc = 0xFF });
    } else {
        var guards = try compileArgs(self, args);
        self.current_source_offset = call_offset;
        try emitCallOp(self, &guards, .new_obj_dynamic, .{ .argc = @intCast(args.len) });
    }
}

// a function containing yield compiles as a generator; anywhere else php
// refuses it when compiling
fn checkYieldPlace(self: *Compiler, node: Ast.Node) Error!void {
    if (!self.is_generator) return self.fail(node.main_token, "The \"yield\" expression can only be used inside a function");
    // php's zend_mark_function_as_generator: a declared return type must
    // admit a Generator
    const declared = std.mem.trim(u8, self.declared_return, " \t\r\n");
    if (declared.len > 0 and !generatorCompatibleType(declared)) {
        return self.failFmt(if (self.function_token != 0) self.function_token else node.main_token, "Generator return type must be a supertype of Generator, {s} given", .{declared});
    }
}

fn generatorCompatibleType(declared: []const u8) bool {
    var members = std.mem.tokenizeAny(u8, declared, "|()&");
    while (members.next()) |raw| {
        var t = std.mem.trim(u8, raw, " \t\r\n?");
        if (t.len > 0 and t[0] == '\\') t = t[1..];
        for ([_][]const u8{ "object", "mixed", "iterable", "Traversable", "Iterator", "Generator" }) |ok| {
            if (std.ascii.eqlIgnoreCase(t, ok)) return true;
        }
    }
    return false;
}

// php's ZEND_YIELD in a function returning by reference: the yielded
// variable, element, property or reference-returning call becomes a
// reference the generator hands out; anything else is yielded by value
// with php's notice
fn compileYieldRef(self: *Compiler, value_node: u32, has_key: bool) Error!void {
    const name = try self.addConstant(.{ .string = Value.String.borrowed("\x00yield-reference") });
    var flags: u8 = if (has_key) 1 else 0;
    var target = value_node;
    while (target != 0 and self.ast.nodes[target].tag == .grouped_expr) target = self.ast.nodes[target].data.lhs;
    const tag = if (target != 0) self.ast.nodes[target].tag else .grouped_expr;
    if (target != 0 and (tag == .call or tag == .method_call or tag == .static_call)) flags |= 2;
    // a by-reference generator yields its value fetched for writing
    if (target != 0 and isVariableOrCall(self, target) and isShortCircuited(self, target)) return self.fail(self.ast.nodes[target].main_token, "Cannot take reference of a nullsafe chain");
    if (target == 0 or !try compileReferenceBinding(self, target, name)) {
        if (value_node != 0) try self.compileNode(value_node) else try self.emitOp(.op_null);
        // a bare yield gives null without the notice
        flags |= if (value_node != 0) 4 else 8;
    }
    try self.emitOp(.yield_ref);
    try self.emitU16(name);
    try self.emitByte(flags);
}

pub fn compileYield(self: *Compiler, node: Ast.Node) Error!void {
    try checkYieldPlace(self, node);
    if (self.returns_ref) return compileYieldRef(self, node.data.lhs, false);
    if (node.data.lhs != 0) {
        try self.compileNode(node.data.lhs);
    } else {
        try self.emitOp(.op_null);
    }
    try self.emitOp(.yield_value);
}

pub fn compileYieldPair(self: *Compiler, node: Ast.Node) Error!void {
    try checkYieldPlace(self, node);
    if (self.returns_ref) {
        try self.compileNode(node.data.lhs);
        return compileYieldRef(self, node.data.rhs, true);
    }
    try self.compileNode(node.data.lhs);
    try self.compileNode(node.data.rhs);
    try self.emitOp(.yield_pair);
}

pub fn compileYieldFrom(self: *Compiler, node: Ast.Node) Error!void {
    try checkYieldPlace(self, node);
    if (self.returns_ref) return self.fail(node.main_token, "Cannot use \"yield from\" inside a by-reference generator");
    try self.compileNode(node.data.lhs);
    try self.emitOp(.yield_from);
}

// both arguments are evaluated before the clone is made, as for a call:
// [object, properties] -> [properties, object] -> [properties, clone] -> [clone]
pub fn compileCloneWith(self: *Compiler, node: Ast.Node) Error!void {
    try self.compileNode(node.data.lhs);
    try self.compileNode(node.data.rhs);
    try self.emitOp(.swap);
    try self.emitOp(.clone_obj);
    try self.emitOp(.swap);
    try self.emitOp(.clone_with);
}

pub fn compileCast(self: *Compiler, node: Ast.Node) Error!void {
    const type_name = self.ast.tokenSlice(node.main_token);
    const eql = std.ascii.eqlIgnoreCase;
    if (eql(type_name, "unset")) return self.fail(node.main_token, "The (unset) cast is no longer supported");
    // the long spellings' deprecation is raised for the whole file at the
    // end of compileWithOrigin, as php's scanner reads them even in code
    // the compiler skips
    try self.compileNode(node.data.lhs);
    if (eql(type_name, "int") or eql(type_name, "integer")) {
        try self.emitOp(.cast_int);
    } else if (eql(type_name, "float") or eql(type_name, "double")) {
        try self.emitOp(.cast_float);
    } else if (eql(type_name, "string") or eql(type_name, "binary")) {
        try self.emitOp(.cast_string);
    } else if (eql(type_name, "bool") or eql(type_name, "boolean")) {
        try self.emitOp(.cast_bool);
    } else if (eql(type_name, "array")) {
        try self.emitOp(.cast_array);
    } else if (eql(type_name, "object")) {
        try self.emitOp(.cast_object);
    } else if (eql(type_name, "void")) {
        // the parser only allows (void) where the value is discarded; the
        // statement pops whatever is left, so leave null in its place
        try self.emitOp(.pop);
        try self.emitOp(.op_null);
    }
}
