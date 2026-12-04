const std = @import("std");
const line_index = @import("line_index.zig");
const Value = @import("../runtime/value.zig").Value;

pub const OpCode = enum(u16) {
    constant, // u16: constant pool index
    op_null,
    op_true,
    op_false,
    pop,
    // a discard with no write chain or call protocol in flight (statement
    // ends, control-flow conditions, short-circuit operands), where runLoop may
    // hand the frame back to the fast loop
    pop_boundary,
    dup,
    swap,

    get_var, // u16: name constant index
    set_var, // u16: name constant index
    get_var_var, // dynamic: pop name string, push value
    set_var_var, // dynamic: peek value, pop name string, set variable

    add,
    subtract,
    // PHP `++`/`--` aren't just `+ 1` / `- 1`: alphabetic strings increment
    // ('a'++ -> 'b', 'z'++ -> 'aa') and non-numeric strings don't decrement
    // ('b'-- stays 'b'). emitted in place of `add 1` / `subtract 1` for ++/--
    inc_value,
    dec_value,
    multiply,
    divide,
    modulo,
    power,
    negate,
    concat,

    bit_and,
    bit_or,
    bit_xor,
    logical_xor,
    bit_not,
    shift_left,
    shift_right,

    equal,
    not_equal,
    identical,
    not_identical,
    less,
    less_equal,
    greater,
    greater_equal,
    spaceship,

    not,

    jump, // u16: forward offset
    jump_back, // u16: backward offset
    jump_if_false, // u16: forward offset (peek, no pop)
    jump_if_true, // u16: forward offset (peek, no pop)
    jump_if_not_null, // u16: forward offset (peek, no pop)

    call, // u16: name constant index, u8: arg count
    call_indirect, // u8: arg count (function name on stack below args)
    call_spread, // u16: name constant index (args array on stack)
    call_indirect_spread, // (function name below args array on stack)
    callable_closure, // pop callable representation, push a Closure object
    closure_bind, // u16: var name constant (peek closure name, get_var, store capture)
    closure_bind_ref, // u16: var name constant (by-reference capture)
    define_const, // u16: name constant index (pop value, store in constants table)
    cast_int,
    cast_float,
    cast_string,
    cast_bool,
    cast_array,
    cast_object,
    return_val,
    return_void,

    echo,
    halt,

    // arrays
    array_new, // push new empty array
    array_push, // pop value, append to array at stack top
    array_set_elem, // pop value, pop key, set on array at stack top
    array_get, // pop key, pop array, push value
    array_get_coalesce, // pop key, pop array, push value or null (OOB string offset and missing assoc keys become null - for `??` semantics)
    array_get_vivify, // pop key, pop array, push value (create intermediate arrays if missing)
    array_set, // pop value, pop key, pop array, set, push value (value-assign: clones array values)
    array_set_ref, // same as array_set but does NOT clone (for `$arr[k] = &$other` ref-assign)
    array_set_if_present, // foreach by-ref writeback: only write if arr has key. silent no-op when body unset()'d the key during iteration. doesn't push back the value
    array_set_local, // u16: slot - pop value, pop key, set on local at slot (string char-write or array set with vivify), push value (value-assign: clones)
    array_set_local_ref, // same as array_set_local but does NOT clone
    ensure_array_local, // u16: slot - read local, vivify null/false to array, error on scalar, push result
    ensure_array_var, // u16: name const, u8: 1 separate only (no vivify or push), 2 an RW fetch (warns for an undefined variable)
    ensure_array_prop, // u16: prop-name const - pop obj, read obj->prop, vivify null/false to array, COW-separate if shared and write back, push result (for $obj->prop[]=/[k] op= writes)
    cow_separate_local, // u16: slot - if the local holds a shared array, separate it in place (write unshared copy back to slot). non-vivifying, non-throwing, pushes NOTHING. emitted before by-ref native args / unset bases
    ensure_array_static_prop, // u16 class-name const, u16 prop-name const - read Class::$prop, vivify, COW-separate if shared + write back, push (for Class::$prop[]=/[k] op= writes)

    // exceptions
    throw,
    push_handler, // u16: catch offset
    pop_handler,
    instance_check, // pop class name string, pop object, push bool

    // classes
    // declarations: every count of members, parents, traits, rules and
    // attributes is a u16 (Compiler.emitCount); a method's arity is a u16
    class_decl, // u8 modifiers, u16: class name, u32 lines, u16 doc, u16: method count, then method_count * (u16 name, u16 arity, flags)
    new_obj, // u16: class name constant, u8: arg count
    new_obj_dynamic, // class name on stack, u8: arg count
    get_prop, // u16: property name constant
    set_prop, // u16: property name constant
    get_prop_dynamic, // property name on stack (from variable)
    set_prop_dynamic, // property name on stack, value on stack (from variable)
    method_call, // u16: method name constant, u8: arg count
    method_call_spread, // u16: method name constant (args array on stack above object)
    method_call_dynamic, // u8: arg count (method name string on stack below args, object below that)
    method_call_dynamic_spread, // no operands (method name string and args array on stack, object below)
    static_call, // u16: class name, u16: method name, u8: arg count
    static_call_spread, // u16: class name, u16: method name (args array on stack)
    static_call_dynamic, // u16: method name, u8: arg count (class name string on stack before args)
    static_call_dyn_method, // u16: class name, u8: arg count (method name string on stack below args)
    interface_decl, // u16: name, u32 start line, u32 end line, u16 doc comment, u16: method count, then method_count * u16 method name, u16: parent_count, then parent_count * u16 parent name, u16: const_count, then const_count * u16 const name
    trait_decl, // u16: name, u32 start line, u32 end line, u16 doc comment, u16: sub_trait_count, then sub_trait_count * u16 sub_trait_name
    enum_decl, // u16: enum name, u32 start line, u32 end line, u16 doc comment, u8: backed_type (0=none, 1=int, 2=string), u16: case_count, then case_count * (u16 name, u8 has_value), then method/implements like class_decl
    get_static_prop, // u16: class name, u16: property name
    set_static_prop, // u16: class name, u16: property name
    get_static_prop_dynamic, // u16: property name (class name on stack)
    get_static_prop_dyn_name, // u16: class name constant (property name string on stack)
    get_static_prop_dyn_both, // no operand: class name then property name on stack
    set_static_prop_dyn, // no operand: class name, property name, value on stack

    // scope
    get_global, // u16: var name constant (copy from frame 0)
    get_static, // u16: var name constant, u16: func name constant (get persistent static)
    set_static, // u16: var name constant, u16: func name constant (save persistent static)

    // variadic
    array_spread, // u8: 1 for a call's arguments (ZEND_SEND_UNPACK), 0 for an array literal. pop array, push each element onto the array below it
    splat_call, // pop array, spread as args to function call

    // file inclusion
    require, // u8: 0=require, 1=require_once, 2=include, 3=include_once (path string on stack)

    // foreach iteration
    iter_begin, // push index 0 (array already on stack)
    iter_check, // u16: exit offset. peek array+index, push key+value or jump
    iter_advance, // pop index, push index+1
    iter_end, // pop index, pop iterable
    iter_end_close, // pop index, pop iterable; if iterable is a suspended generator, close it (runs finally)

    silence_begin, // php's BEGIN_SILENCE: keep the level, report only fatal errors
    silence_end, // php's END_SILENCE: the kept level comes back

    // u16 name_idx: pops [src_array, key]. Allocates a heap Value cell initialized
    // to src_array[key]. Registers ref_slots[name] = cell and a writeback binding
    // so subsequent writes to $name propagate to src_array[key]. Used by list/array
    // destructuring with `&` (e.g. `[, &$b] = $arr`).
    bind_array_ref,

    // u16: source var name const. pops [array, key]. binds `$arr[key] = &$var`:
    // makes $var a reference (get/create its cell) and points the array element
    // at the same cell, so the element and the variable share one storage.
    // pushes the bound value
    array_bind_ref,

    // u16: source var name const. pops [array]. binds `$arr[] = &$var`: appends
    // a new element that shares $var's storage (a reference). pushes the value
    array_push_bind_ref,

    // u16: foreach value-var name. pops [array, key]. like bind_array_ref but for
    // by-ref foreach: before binding $v to array[key], reverts the PREVIOUS
    // element (the one $v still references) to a non-reference IF its cell has
    // only the foreach's own binding (the body did not capture it via `$r = &$v`
    // / `$x[] = &$v`). matches PHP, where an element stays is_ref after the loop
    // only when something else still references it
    foreach_ref_bind,

    // generators
    yield_value, // pop value, suspend generator, push received value on resume
    yield_pair, // pop value, pop key, suspend generator
    generator_return, // pop value, mark generator completed
    yield_from, // pop iterable, delegate yield, push return value

    // object
    clone_obj, // shallow copy object on top of stack

    // unset
    unset_var, // u16: name constant index - remove variable from current scope
    unset_prop, // u16: prop name - pop object, remove property
    unset_prop_dynamic, // pop prop name, pop object, remove property
    unset_array_elem, // pop key, pop array, remove element

    // isset on property - dispatches to __isset magic method
    isset_prop, // u16: prop name - pop object, push bool
    isset_prop_dynamic, // pop prop name, pop object, push bool
    isset_index, // pop key, pop array/object, push bool (offsetExists for objects)

    // optimized concat-assign: $var .= expr without full copy
    concat_assign, // u16: var name constant index - pop value, append to var's string
    concat_assign_local, // u16: slot - pop value, append to the local's string, push the result
    array_append_vivify, // pop the container, append a new empty array, push it for the write chain ($a[][k] = v)
    dup2, // duplicate the top two values, keeping their order
    bury, // u8 n: move the top value beneath the n values under it

    // `$dst = &$src` between two plain variables — installs a shared Value cell
    // in ref_slots for both names. seeds the cell with src's current value
    // (uncopied pointer for arrays so the alias is genuine)
    make_var_ref, // u16: dst name const, u16: src name const

    // `$dst = &$arr[$key]` — pops [array, key], creates a cell holding the
    // (uncopied) array[key] value, registers a writeback so subsequent
    // assignments to $dst propagate to array[key], and installs the cell in
    // ref_slots[dst]. tolerates missing keys (vivifies to null)
    make_var_array_elem_ref, // u16: dst name const

    // `$dst = &$obj->prop` — pops [object], reads prop_name from constants,
    // creates a cell holding the (uncopied) prop value, registers a writeback
    // so subsequent assignments to $dst propagate to obj->prop, installs the
    // cell in ref_slots[dst]
    make_var_prop_ref, // u16: dst name const, u16: prop name const

    // `$dst = &$obj->$name` — pops [object, prop_name_string], creates a cell
    // holding the (uncopied) prop value, registers a writeback so subsequent
    // assignments to $dst propagate to obj->{prop_name_string}, installs the
    // cell in ref_slots[dst]
    make_var_prop_ref_dyn, // u16: dst name const
    prop_bind_ref, // u16: property name, u16: source variable name
    prop_bind_ref_dyn, // u16: source variable name; pop property name and object

    // `return $r;` inside a `&function`-declared function: reads the cell
    // ref_slots[name] (set up by a preceding make_var_*_ref), stashes it in
    // vm.last_return_ref so the caller's `$x = &fn(...)` can bind to the
    // same storage, pushes cell.* as the return value, and falls through to
    // the normal return_val path
    return_ref, // u16: ref name const

    // emitted after a `$x = &fn(...)` call when fn is known to return by
    // reference - takes vm.last_return_ref (set by return_ref) and binds it
    // into ref_slots[dst]. silently degrades to a value copy if the call
    // didn't actually leave a return ref (the callee skipped return_ref)
    bind_ref_from_return, // u16: dst name const

    // `$dst = &Cls::$p` — reads class_name and prop_name from constants,
    // creates a cell seeded from the static prop's current value, registers a
    // writeback so subsequent assignments to $dst propagate to Cls::$p,
    // installs the cell in ref_slots[dst]
    make_var_static_prop_ref, // u16: dst name const, u16: class name const, u16: prop name const

    // remove a name from ref_slots so a subsequent normal assignment doesn't
    // write through an existing ref-binding. emitted before the value-write
    // path for `=&` shapes we don't yet bind explicitly
    break_var_ref, // u16: dst name const

    // local variable slots (indexed access, no hash lookup)
    get_local, // u16: slot index - push locals[slot]
    set_local, // u16: slot index - peek value, store in locals[slot]
    // set_local for a known-fresh array literal source: skips copyValue's
    // clone, transferring the literal directly into the local. avoids the
    // literal-array orphan path where the deep-cloned local-owned array
    // leaves the literal at refcount 0 with phantom element retains. only
    // emitted when the compiler can prove no other holder sees the literal
    // (compileAssign: target is plain variable + op is = + rhs is array_literal)
    set_local_transfer, // u16: slot index

    // superinstructions - fused opcode sequences for hot loops
    inc_local, // u16: slot index - locals[slot] += 1, no stack effect
    dec_local, // u16: slot index - locals[slot] -= 1, no stack effect
    add_local_to_local, // u16: src slot, u16: dst slot - locals[dst] += locals[src], no stack effect
    sub_local_to_local, // u16: src slot, u16: dst slot - locals[dst] -= locals[src], no stack effect
    mul_local_to_local, // u16: src slot, u16: dst slot - locals[dst] *= locals[src], no stack effect
    less_local_local_jif, // u16: slot_a, u16: slot_b, u16: jump offset - if !(locals[a] < locals[b]) jump
    static_call_dyn_both, // u8: arg count (class name string and method name string on stack below args)
    static_call_dyn_both_spread, // no operands (class name, method name, and args array on stack)
    get_obj_class, // pop value, push its class name string (for $var::class)
    array_elem_inc, // pop key, pop array, arr[key]++, push old value
    array_elem_dec, // pop key, pop array, arr[key]--, push old value

    // `$arr[k][i] = v` for depth-2 chains where the inner can be a string
    // (char-write), an array (set element), or absent (vivify). pops
    // [val, i, k, base_arr] and writes back into base_arr at k when the inner
    // is a string. push val. avoids the legacy clobber-string-with-array
    // behaviour of array_get_vivify + array_set
    array_set_chain,
    // `$obj->prop[i] = v` — variant for property-rooted chains. always
    // accesses prop directly (never routes through offsetGet/offsetSet
    // on the base object). pops [val, i, prop_name, base_obj]
    prop_set_chain,

    // Class::CONST read - u16 class name, u16 constant name. throws a fatal
    // Error on a miss (unlike get_static_prop which nulls). appended at the
    // end of the enum so existing opcode numbers are untouched
    get_class_const,

    // set an instance property's default value on a registered class - u16
    // class name, u16 property name. peeks the value (leaves it on the stack).
    // emitted after class_decl so a `self::CONST` default resolves
    set_prop_default,

    // non-throwing property read for `??` / `??=` - u16 property name. reads
    // the value or null (never errors on an uninitialized typed property),
    // matching isset-semantics
    get_prop_coalesce,

    // bind a conditionally-declared function (one nested in an if/loop/try or
    // another function body) into the VM function table when execution reaches
    // the declaration. u16: cond id matching ObjFunction.cond_id within the
    // declaring CompileResult. unconditional top-level declarations are still
    // hoisted at registration time, matching PHP's early binding
    declare_fn,
    array_push_assign,
    // Stack-name variants: pop property name and object, push fetched value.
    ensure_array_prop_dynamic,
    get_prop_coalesce_dynamic,

    // argument guards. each carries the u16 distance from its own delta field
    // to the call opcode it feeds plus the u8 argument position (0xFF for a
    // positional spread entry, 0xFE for a named one). the runtime resolves the
    // callee's by-reference intent for that position; a by-value position is
    // a no-op and the following plain fetch runs unchanged, anything else
    // records lvalue provenance for the call
    arg_variable, // u16 name, u16 delta, u8 pos - after the variable read
    arg_guard_prop, // u16 delta, u8 pos - before get_prop
    arg_guard_prop_dynamic, // u16 delta, u8 pos - before get_prop_dynamic
    arg_guard_dim, // u16 delta, u8 pos - before array_get
    arg_array_set,
    arg_array_push,
    check_prop_dimension, // peek object + property name; guard indirect storage mutation

    // Explicit reference sources use the same owning provenance as arguments.
    reference_source, // u16 temporary binding name; move cell to a pushed value
    array_set_elem_ref, // [array, key, source] -> [array], bind entry to source cell
    array_push_ref, // [array, source] -> [array], append source cell

    // u16 class name. the class's defaults that read other classes or global
    // constants live in its hidden initializer (propDefaultsInitializerName),
    // run when the class is first instantiated or reflected, as php does
    defer_prop_defaults,

    // class constants have a namespace of their own, apart from static props
    set_class_const, // u16 class, u16 name; peeks the value
    get_class_const_dynamic, // u16 name; class name or object on the stack
    get_class_const_dyn_name, // u16 class; constant name on the stack
    get_class_const_dyn_both, // class, then constant name, on the stack

    // the static property reads of isset, ?? and empty: a missing class or
    // property reads null instead of throwing
    get_static_prop_quiet, // u16 class, u16 property
    get_static_prop_dynamic_quiet, // u16 property; class name or object on the stack
    get_static_prop_dyn_name_quiet, // u16 class; property name on the stack
    get_static_prop_dyn_both_quiet, // class, then property name, on the stack

    // installs a static property's declared default (u16 class, u16 property;
    // peeks the value). unlike set_static_prop it isn't a write by the
    // running scope, so visibility doesn't apply
    set_static_prop_default,
    // set_static_prop for a read-modify-write (op=, ++, --), which php
    // reports as an indirect modification
    set_static_prop_rw,

    // unset($c[..][k]) separates every array on the path from its co-holders
    // before removing the element, without creating anything that is missing
    array_get_unset, // pop key, pop array; like array_get_coalesce, but a shared inner array is separated and written back
    separate_prop_array, // peeks [object, name]: separates the property's array in place, pushes nothing
    separate_static_prop, // u16 class, u16 property: checks the write is allowed (indirect), separates the array in place, pushes nothing

    // [clone, properties] -> [clone]: php 8.5's clone-with, applied after
    // __clone with the caller's scope
    clone_with,

    // first instruction of a #[\NoDiscard] function: warns when the caller
    // throws the result away
    check_nodiscard,
    // first instruction of a #[\Deprecated] function: warns on every call
    check_deprecated,
    // u16 name, u16 text: marks a global constant #[\Deprecated]; text is what
    // follows "is deprecated" in the warning its reads raise
    deprecate_const,
    // u16 slot / u16 name: get_local and get_var for isset, ?? and empty(),
    // reading a variable that holds nothing as null without a warning
    get_local_quiet,
    get_var_quiet,
    // get_var_var for isset and ??
    get_var_var_quiet,
    // pop a variable name: ensure_array_var for ${...}[k] = v
    ensure_array_var_var,
    // array_bind_ref and array_push_bind_ref with the source variable's name
    // popped last: $arr[k] = &${...}, $arr[] = &${...}
    array_bind_ref_var_var,
    array_push_bind_ref_var_var,
    // array_get for a destructuring slot: null reads as null quietly, other
    // scalars (strings too) warn "Cannot use T as array" and read null
    array_get_list,
    // u16 delta, u8 pos: an argument written $a[]. passed by reference it
    // appends a null element and passes that; by value it is an Error
    arg_append,
    // the end of a statement that consumed its value (echo): temporaries it
    // dropped are freed here, as php frees them when the op finishes
    statement_end,
    // `new` takes its object's handle before the arguments run, as php's
    // ZEND_NEW does: new_reserve pushes a placeholder holding the handle,
    // new_obj gives it to the object, new_end drops the placeholder from
    // under the result
    new_reserve,
    new_end,
    // the exception on top of the stack is the one the finally block about
    // to run holds until it rethrows it
    hold_exception,
    // iter_begin for a foreach by reference, which php refuses for iterators
    // (php's get_iterator with by_ref)
    iter_begin_ref,
    // the code between these runs in the scope of the class named by the
    // u16 constant, as php evaluates a class's constant expressions
    enter_class_scope,
    leave_class_scope,
    // `global ${expr}`: pops the variable's name
    get_global_dynamic,
    // u16 class, u16 property, then an argument guard (u16 delta, u8 pos):
    // a static property passed where the callee takes a reference
    arg_guard_static_prop,
    // before the read of a read-modify-write on [container, key]: a string
    // container is php's error (u8: 0 an assignment operator, 1 an increment
    // or decrement). 2 and 3 are the same for a property, [object] and the
    // name in the get_prop after it; 4 and 5 for [object, name]: an object
    // that is none is php's "Attempt to assign/increment property" Error
    check_rw_container,
    // u16 class, u16 constant: the constant's expression waits for its first
    // access (its initializer function evaluates it)
    defer_class_const,
    // enter_class_scope for the class named by the function's first
    // argument (no scope for ""), as an attribute's arguments are evaluated
    // in the class reflection reads them from
    enter_class_scope_arg,
    // u16 class, u16 forward offset: jumps when the class is declared, so
    // an anonymous class is declared only the first time its `new` runs
    jump_if_class_declared,
    // u16 constant name, u16 attribute entry: right after a define_const,
    // which skips it when the constant was already defined
    bind_const_attributes,
    // u16 property, u8 0 get / 1 set, u8 argc, u16 skip: parent::$p::get()
    // or ::set() in a property hook. with a parent hook it calls it, pushes
    // the result and skips the get_prop/set_prop that follows; with a plain
    // parent property it leaves $this (and the value) for that instruction
    parent_hook_call,
    // iter_check for a foreach without a key variable: an Iterator's key()
    // is not called, as php skips it
    iter_check_nokey,
    // `$o->p = &<place>`: [object, reference source] -> [value]; u16
    // property name. binds the property to the source's reference cell
    prop_bind_ref_source,
    // the same with the name on the stack: [object, name, reference source]
    prop_bind_ref_source_dyn,
    // `C::$p = &<place>`: [reference source] -> [value]; u16 class, u16
    // property
    static_prop_bind_ref_source,
    // `$a[k] = &<place>`: [array, key, reference source] -> [value]
    array_bind_ref_source,
    // the end of a function body with a return type other than void: php's
    // "none returned" TypeError, or a never function's implicit return
    implicit_return,
    // the closure expression whose compiled name is on top becomes a new
    // Closure object, with the scope it was created in
    closure_new,
    // yield in a generator that yields by reference. u16 the name a
    // make_var_* bound the yielded storage to, u8 flags: 1 a key is under
    // it on the stack, 2 the storage is a call's result (a notice when the
    // callee did not return a reference), 4 the value is on the stack and
    // is no reference (php's notice)
    yield_ref,
    // before a call whose returned reference is bound: no reference counts
    // as returned until that call returns one
    reset_return_ref,
    // u16 delta, u8 pos, after an argument that is no variable and no call:
    // php's SEND_VAL_EX, an Error when the callee takes it by reference
    arg_value,
    // u16 delta, u8 pos, after an argument that is a call's result: php's
    // SEND_VAR_NO_REF_EX, a notice when the callee takes it by reference and
    // the call returned no reference
    arg_call_result,
    // a function returning by reference returns no variable: php's notice
    // "Only variable references should be returned by reference". u8 0 with
    // the returned value on the stack, 1 at the implicit return at the end
    // of the body, 2 for a `return;`
    return_ref_value,
    // declare(ticks=N): u32 N (the long cut to 32 bits, as ZEND_TICKS has
    // it). every Nth runs the tick functions
    tick,
    // u16 property: php's fetch of a property for writing ($a->p->q = v,
    // $a->p[k] = v) on the object on top, left in place: a non-object is
    // "Attempt to modify property", a property nothing has is created null.
    // the get_prop after it reads it
    prepare_prop_w,
    // u16 variable name: array_set on a by-name variable ($x[k] = v in a
    // function, after ensure_array_var); a string there gets the offset
    // written and the variable the new string
    array_set_var,
    // php's ZEND_ASSERT_CHECK, before an assert() call: u16 jump past the
    // call, pushing true, unless zend.assertions is 1
    assert_check,
    // new_reserve for `new C`: u16 class name. ZEND_NEW looks the class up,
    // autoloading it, before it takes the object's handle
    new_reserve_class,
    // php's FETCH_DIM_W for the container of a property write
    // ($a[k]->p = v): [array, key] -> [element]. a missing element is
    // created null, an array element is separated in place. u8 1 for a
    // read-modify-write (FETCH_DIM_RW), which warns for a missing element
    array_get_w,
    // the same for `$a[]->p = v`: [array] -> [the appended null]
    array_append_w,
    // iter_check for a by-reference foreach over a variable, with the
    // variable's current value pushed above the loop's slots: an array the
    // loop iterates live (php's HashTable iterator) is read from it, so
    // elements added or removed while the loop runs count. u16 exit offset
    iter_check_live,
    // before iter_end of such a loop, with the variable's value pushed: the
    // loop stops counting as a live iterator of the array
    iter_live_end,
    // iter_begin_ref for such a loop: an array is iterated live
    iter_begin_live,
    // ensure_array_static_prop for `$c::$p[] = v`: u16 property; the class
    // name or an object on the stack
    ensure_array_static_prop_dyn,
    // `$a[] = &<fetch>`: [array, reference source] -> [value]. appends an
    // element bound to the source's reference
    array_push_bind_ref_source,
    // array_bind_ref_source with the source fetched first, as php's delayed
    // compile of the target does: [source, array, key] -> [value]
    array_bind_ref_source_late,
    // a property read in a constant expression, before get_prop_dynamic:
    // [object, name] -> [object, name as a string]. a non-enum object is
    // php's "Fetching properties on non-enums" Error
    const_expr_prop_check,
    // `&$GLOBALS[name]` (php's global FETCH_W): u16 destination name; pops
    // the variable's name and binds the destination to the global's cell
    make_global_ref,
    // a first-class callable in a constant expression, before
    // callable_closure: u8 1 when the function name was fully qualified (no
    // global fallback). checks what zend_ast_evaluate refuses
    const_expr_fcc_check,
    // php's VERIFY_RETURN_TYPE ahead of the loops and finallys a return
    // leaves: checks (and coerces) the value on top against the declared
    // return type, so the TypeError is thrown inside the try blocks
    verify_return,
    // unset($$name): pops the name and unsets the variable it names
    unset_var_var,
    // unset($GLOBALS[name]): pops the name and unsets that global variable
    unset_global_var,
    // array_get_coalesce for the element empty() tests: an illegal key is
    // "Cannot access offset of type T in isset or empty"
    array_get_empty,
    // u16 name: the hidden variable a by-reference foreach keeps its
    // iterable in separates a shared array, and the copy on the stack top
    // becomes the separated one (php separates a temporary on its first
    // write fetch)
    separate_var_top,
    // u16 written class: `self::class` (parent, static) in a constant
    // expression, which zend_ast_evaluate resolves against the running
    // scope and refuses without one
    class_name_const_expr,
    // u16 delta, u8 pos: an argument's container that is a temporary (a
    // literal, a constant, a builtin's result): a callee taking the
    // argument by reference makes it php's "Cannot use temporary expression
    // in write context" (FETCH_DIM_FUNC_ARG on a TMP)
    arg_temp_container,
    // u16: dst name const. `$r = &$a[]`: binds dst to a new appended
    // element (make_var_array_elem_ref takes a key, null being "")
    make_var_array_append_ref,
    // after a call a by-reference list destructures: a result that isn't a
    // returned reference gives its references to a copy, each with php's
    // notice (ZEND_FETCH_LIST_W on a VAR that isn't a reference)
    list_ref_source,
    // [name] -> [value]: the ${...} variable fetched for a by-reference
    // foreach, its array separated from co-holders, nothing created
    separate_var_var,
    // u16 class, u16 property: unset(C::$p), which php refuses once the
    // class is found
    unset_static_prop,
    // u16 class, u16 property: array_set into C::$p, whose string offset
    // write goes back into the property
    array_set_static,
    // u16 cond id: a declaration that isn't bound at compile time (one in an
    // if, a function) registers its methods, hooks and initializers as it
    // runs, so the declaration that ran owns the names
    declare_methods,
    // pop key, pop container, ++arr[key] / --arr[key], push the new value
    // (an ArrayAccess object's offsetGet value is stepped as a temporary)
    array_elem_pre_inc,
    array_elem_pre_dec,
    // the read-write fetches of a read-modify-write's containers (php's
    // FETCH_DIM_RW and an RW fetch of a CV): array_get_vivify and
    // ensure_array_local that warn for a missing element or an undefined
    // variable before creating it
    array_get_vivify_rw,
    ensure_array_local_rw, // u16: slot
    // `$c[] op= v` (ASSIGN_DIM_OP with no offset): [container, value] ->
    // [container, current, value]. the element the operator starts from:
    // null for an array, offsetGet(null) for an ArrayAccess object, an
    // Error for a string or another object
    append_op_read,
    // `$c[]++` and the like (FETCH_DIM_RW with no offset, then the step):
    // u8 bit 0 decrement, bit 1 postfix. [container] -> [result]: an array
    // gets a stepped null appended, an ArrayAccess object's offsetGet(null)
    // is stepped as a temporary, a string is an Error before the step
    append_incdec,
    // u16 name: prepare_prop_w for a read-write fetch (`$o->p->q += 1`)
    prepare_prop_rw,
    // u16 name, then a get_prop of the same name: the fetch of an unset's
    // container (`unset($o->p->q)`, FETCH_OBJ_UNSET). an uninitialized
    // declared property reads as null without an error, and the get_prop
    // after it is skipped
    fetch_prop_unset,
    // [the $GLOBALS view] -> [php's copy of the global symbol table], a
    // read of $GLOBALS as a value (ZEND_FETCH_GLOBALS)
    globals_copy,
    // [a, b] -> [b op a]: php's vm specializes these commutative operators
    // with the operand of the lower kind (const < tmp < var < cv) second, so
    // errors, warnings and overloaded objects see them swapped
    multiply_swapped,
    bit_and_swapped,
    bit_or_swapped,
    bit_xor_swapped,
    // unset(C::${expr}): u16 class name, the property name on the stack
    unset_static_prop_dyn_name,
    // u16 delta to the call, u16 local slot of the unpacked variable
    // (0xFFFF for any other expression), before a call's `array_spread 1`:
    // ZEND_SEND_UNPACK's by-reference half. [args, src] -> [args, src]; an
    // array in a variable has the elements sent by reference made references
    arg_unpack,
    // u16 holder name, u16 variable name: a by-reference foreach over a
    // variable binds a hidden holder to the variable's reference (php's
    // FE_RESET_RW making the variable a reference the loop keeps). a
    // reference made for the loop is marked as the loop's
    foreach_hold,
    // u16 holder name, u16 variable name: the loop ends and drops its
    // holder; a reference the loop made that nothing else shares goes back
    // to being a plain variable
    foreach_release,
    // [container] -> [container], before the key of a constant expression's
    // array_get: an object is an Error there (zend_ast_evaluate's ZEND_AST_DIM
    // won't run offsetGet)
    const_expr_dim_check,
    // [value] -> [value], before a constant expression's array_spread: only
    // an array may be unpacked there
    const_expr_unpack_check,
    // callable_closure for a function named in the code (`strlen(...)`):
    // php 8.6 shares one Closure per function for the request
    callable_closure_cached,
    // closure_new for a stateless closure (static, nothing captured, no
    // static variables) declared in a function: php 8.6 makes it once per
    // call site for the first called scope and keeps it for the request
    closure_new_cached,
    // u16 name, u16 descriptor: a partial application (php 8.6). pops the
    // bound arguments' array and the callable below it, pushes the Closure.
    // the name is php's `{closure:pfa:...}`; the descriptor says which
    // arguments were placeholders (compilePartialCall)
    partial_closure,
    // u16 variable name, u16 forward offset: jumps when the function's
    // static variable has been bound (ZEND_BIND_INIT_STATIC_OR_JMP), whatever
    // its value
    jump_if_static_bound,
    // u16 variable name: marks the static variable bound (ZEND_BIND_STATIC)
    static_bind,
    // the class expression on top of the stack must be a string or an
    // object, checked as php fetches the class (ZEND_FETCH_CLASS,
    // INIT_STATIC_METHOD_CALL), before the method name and the arguments.
    // u8: 1 replaces an object with its class name, letting the object go
    // as php frees the temporary op1 once it has the class
    class_ref_check,
    // u16 function name, u8 argument number: ZEND_TYPE_ASSERT for an array
    // argument of an internal function whose call was compiled away (the
    // array_map() loop): anything but an array on top is php's TypeError
    type_assert_array,
    // u8 n: pushes a copy of the value n slots below the top, as dup does
    pick,
    // u8 n: pops a value and the key below it and adds them to the array n
    // slots below what is left (ZEND_ADD_ARRAY_ELEMENT for an array another
    // loop's state sits above)
    array_add_below,
    // u16 slot: set_local for a catch's variable (ZEND_CATCH), which
    // assigns strictly, whatever the file's strict_types
    catch_set_local,
    // array_get_vivify for the element a by-reference foreach iterates
    // (FETCH_DIM_W with ZEND_FETCH_DIM_REF): a string container is refused
    // as one whose offsets can't be referenced
    array_get_vivify_ref,
    // the container of a write fetch is a call's result: a reference to
    // null (or false) the callee returned becomes the array the write goes
    // into, as FETCH_DIM_W vivifies the variable the VAR points at
    vivify_returned_ref,
    // u16 class, u16 property: separate_static_prop for an unset's container
    // (FETCH_STATIC_PROP_UNSET): an object or an uninitialized property may
    // be fetched where the scope can't modify the property
    separate_static_prop_unset,
    // u16 hidden variable: before iter_check_live, with the variable's
    // value on top. an array the loop hasn't iterated yet is separated from
    // its other holders (zend_hash_iterator_pos_ex), the top becoming the copy
    separate_live_iterable,
    // array_get_vivify for the container of a nested list binding
    // references (FETCH_DIM_W, MAKE_REF, then FETCH_LIST_W): a false
    // element becomes an array without the deprecation, as a reference does
    array_get_list_w,
    // u8 slot, u32 end, u8 count, count * (u16 member, u16 class): the start
    // of a top-level class declaration php early-binds when its parent, and
    // the classes the checks of what it overrides need, exist as the file
    // compiles. a member (a method, or "$" and a property) needs its class
    // only when the parent has it; 0xffff always does (the parent), 0xfffe
    // names the class itself, which must not be declared yet. run in the file's
    // prelude it declares the class now when they all exist, else jumps to
    // end; run from late_bind it declares the class
    early_bind,
    // u8 slot: the end of an early_bind declaration: returns to the late_bind
    // that ran it
    early_bind_end,
    // u8 slot, u32 start: where an early_bind class stands in the file: runs
    // its declaration there unless the prelude did
    late_bind,
    // [name] -> [value]: the ${...} variable fetched for writing (FETCH_W),
    // created null when it holds nothing, without a warning
    get_var_var_w,
    // u16 dst: make_var_ref with the source variable's name popped
    make_var_var_ref,
    // u32: constant pool index. `constant` for a literal past the part of
    // the pool u16 operands reach (Chunk.addLiteral)
    constant_w,
    // u32 n: the declaration that follows pushes up to n values, more than
    // the headroom a frame keeps: make room for them
    reserve_stack,
    // the far forms of the distance-carrying opcodes the fast loop runs, the
    // same width and operands: Chunk.setDistance rewrites an instruction to
    // one when its distance went to Chunk.far, so the near forms read their
    // u16 unchecked and the fast loop leaves the far ones to runLoop
    jump_far,
    jump_back_far,
    jump_if_false_far,
    jump_if_true_far,
    less_local_local_jif_far,
    arg_variable_far,
    arg_guard_prop_far,
    arg_value_far,
    arg_call_result_far,
    arg_guard_prop_dynamic_far,
    arg_guard_dim_far,
    // u32 n: turns the top n values over (the keys of a delayed read chain,
    // compileDelayedReadChain)
    reverse,
    // u8 1 when the property name is on the stack: before the
    // get_prop_coalesce(_dynamic), cast_bool and not of empty($o->p). an
    // object whose class answers its properties itself (native_object_props)
    // is asked has_property(check_empty) instead, as
    // ZEND_ISSET_ISEMPTY_PROP_OBJ does, and those three are skipped
    empty_prop_probe,

    // the far form of an opcode whose distance may go to Chunk.far
    pub fn farForm(self: OpCode) ?OpCode {
        return switch (self) {
            .jump => .jump_far,
            .jump_back => .jump_back_far,
            .jump_if_false => .jump_if_false_far,
            .jump_if_true => .jump_if_true_far,
            .less_local_local_jif => .less_local_local_jif_far,
            .arg_variable => .arg_variable_far,
            .arg_guard_prop => .arg_guard_prop_far,
            .arg_value => .arg_value_far,
            .arg_call_result => .arg_call_result_far,
            .arg_guard_prop_dynamic => .arg_guard_prop_dynamic_far,
            .arg_guard_dim => .arg_guard_dim_far,
            else => null,
        };
    }

    // the opcode a far form stands for, or the opcode itself
    pub fn nearForm(self: OpCode) OpCode {
        return switch (self) {
            .jump_far => .jump,
            .jump_back_far => .jump_back,
            .jump_if_false_far => .jump_if_false,
            .jump_if_true_far => .jump_if_true,
            .less_local_local_jif_far => .less_local_local_jif,
            .arg_variable_far => .arg_variable,
            .arg_guard_prop_far => .arg_guard_prop,
            .arg_value_far => .arg_value,
            .arg_call_result_far => .arg_call_result,
            .arg_guard_prop_dynamic_far => .arg_guard_prop_dynamic,
            .arg_guard_dim_far => .arg_guard_dim,
            else => self,
        };
    }

    // where the distance operand of a farForm-able instruction starts
    pub fn distanceOperand(self: OpCode) usize {
        return switch (self.nearForm()) {
            .less_local_local_jif => op_bytes + 4,
            .arg_variable => op_bytes + 2,
            else => op_bytes,
        };
    }

    pub fn width(self: OpCode) usize {
        return switch (self) {
            .partial_closure, .jump_if_static_bound => 6,
            .static_bind => 4,
            .arg_variable, .arg_variable_far => 7,
            .arg_unpack => 6,
            .return_ref_value, .array_get_w, .const_expr_fcc_check, .array_spread, .class_ref_check, .pick, .array_add_below => 3,
            .type_assert_array => 5,
            .separate_live_iterable => 4,
            .tick => 6,
            .jump_if_class_declared, .bind_const_attributes => 6,
            .early_bind_end => 3,
            .make_var_var_ref => 4,
            .constant_w, .reserve_stack, .reverse => 6,
            .late_bind => 7,
            // the class names follow
            .early_bind => 8,
            .parent_hook_call => 8,
            .arg_guard_prop, .arg_guard_prop_dynamic, .arg_guard_dim, .arg_append, .arg_value, .arg_call_result, .arg_temp_container => 5,
            .arg_guard_prop_far, .arg_guard_prop_dynamic_far, .arg_guard_dim_far, .arg_value_far, .arg_call_result_far => 5,
            .jump_far, .jump_back_far, .jump_if_false_far, .jump_if_true_far => 4,
            .less_local_local_jif_far => 8,
            .reference_source,
            .enter_class_scope,
            .constant,
            .get_var,
            .get_var_quiet,
            .set_var,
            .jump,
            .jump_back,
            .jump_if_false,
            .jump_if_true,
            .jump_if_not_null,
            .assert_check,
            .new_reserve_class,
            .push_handler,
            .get_prop,
            .get_prop_coalesce,
            .set_prop,
            .get_local,
            .get_local_quiet,
            .set_local,
            .set_local_transfer,
            .catch_set_local,
            .get_global,
            .make_global_ref,
            .concat_assign,
            .concat_assign_local,
            .unset_var,
            .unset_prop,
            .isset_prop,
            .closure_bind,
            .closure_bind_ref,
            .define_const,
            .iter_check,
            .iter_check_live,
            .iter_check_nokey,
            .inc_local,
            .dec_local,
            .get_static_prop_dynamic,
            .get_static_prop_dynamic_quiet,
            .get_static_prop_dyn_name,
            .get_static_prop_dyn_name_quiet,
            .unset_static_prop_dyn_name,
            .ensure_array_local,
            .ensure_array_local_rw,
            .ensure_array_prop,
            .ensure_array_static_prop_dyn,
            .prepare_prop_w,
            .prepare_prop_rw,
            .fetch_prop_unset,
            .array_set_var,
            .cow_separate_local,
            .make_var_array_elem_ref,
            .make_var_array_append_ref,
            .break_var_ref,
            .make_var_prop_ref_dyn,
            .prop_bind_ref,
            .prop_bind_ref_dyn,
            .prop_bind_ref_source,
            .return_ref,
            .bind_ref_from_return,
            .array_set_local,
            .array_set_local_ref,
            .array_bind_ref,
            .array_push_bind_ref,
            .foreach_ref_bind,
            .declare_fn,
            .declare_methods,
            .defer_prop_defaults,
            .get_class_const_dynamic,
            .get_class_const_dyn_name,
            .separate_var_top,
            .class_name_const_expr,
            => 4,
            .ensure_array_var, .call, .call_spread, .new_obj, .method_call, .method_call_spread, .static_call_dyn_method => 5,
            .make_var_ref, .make_var_prop_ref, .foreach_hold, .foreach_release => 6,
            .get_static_prop,
            .get_static_prop_quiet,
            .get_class_const,
            .set_class_const,
            .set_prop_default,
            .set_static_prop,
            .set_static_prop_default,
            .set_static_prop_rw,
            .deprecate_const,
            .separate_static_prop,
            .separate_static_prop_unset,
            .unset_static_prop,
            .array_set_static,
            .get_static,
            .set_static,
            .static_call_spread,
            .add_local_to_local,
            .sub_local_to_local,
            .mul_local_to_local,
            .ensure_array_static_prop,
            => 6,
            .make_var_static_prop_ref => 8,
            .static_prop_bind_ref_source => 6,
            .yield_ref => 5,
            .arg_guard_static_prop => 9,
            .check_rw_container, .append_incdec, .empty_prop_probe => 3,
            .defer_class_const => 6,
            .static_call => 7,
            .less_local_local_jif => 8,
            .require, .call_indirect, .call_indirect_spread, .method_call_dynamic, .static_call_dyn_both, .bury => 3,
            .class_decl, .interface_decl, .enum_decl, .trait_decl => 2,
            else => 2,
        };
    }

    // the width of the instruction at `at`: an unknown opcode or one cut
    // off by the end of the code counts as a bare opcode, so scanners
    // always move forward
    pub fn widthAt(code: []const u8, at: usize) usize {
        const op = opAt(code, at) orelse return op_bytes;
        if (op == .early_bind and at + 8 <= code.len) return 8 + 4 * @as(usize, code[at + 7]);
        return op.width();
    }

    // net stack effect: +1 = pushes a value, 0 = neutral, -1 = consumes one net
    pub fn stackEffect(self: OpCode) i8 {
        return switch (self) {
            // push a value
            .reference_source,
            .constant,
            .constant_w,
            .op_null,
            .append_op_read,
            .op_true,
            .op_false,
            .dup,
            .get_var,
            .get_var_quiet,
            .get_local,
            .get_local_quiet,
            .get_global,
            .get_static,
            .get_static_prop,
            .get_static_prop_quiet,
            .get_class_const,
            .class_name_const_expr,
            .array_new,
            .clone_obj,
            .isset_prop,
            .isset_index,
            .ensure_array_local,
            .ensure_array_local_rw,
            .ensure_array_var,
            .ensure_array_prop,
            .cow_separate_local,
            .ensure_array_static_prop,
            => 1,
            // pop object, push property value (net 0: pop obj, push val)
            .get_prop,
            .get_prop_coalesce,
            => 0,
            // binary ops: pop 2, push 1
            .array_get,
            .array_get_coalesce,
            .array_get_empty,
            .array_get_vivify,
            .array_get_vivify_rw,
            .array_get_vivify_ref,
            .array_get_list_w,
            .get_prop_dynamic,
            .ensure_array_prop_dynamic,
            .get_prop_coalesce_dynamic,
            .isset_prop_dynamic,
            .array_elem_inc,
            .array_elem_dec,
            .array_elem_pre_inc,
            .array_elem_pre_dec,
            .add,
            .subtract,
            .multiply,
            .divide,
            .modulo,
            .power,
            .concat,
            .bit_and,
            .bit_or,
            .bit_xor,
            .multiply_swapped,
            .bit_and_swapped,
            .bit_or_swapped,
            .bit_xor_swapped,
            .logical_xor,
            .shift_left,
            .shift_right,
            .equal,
            .not_equal,
            .identical,
            .not_identical,
            .less,
            .less_equal,
            .greater,
            .greater_equal,
            .spaceship,
            .instance_check,
            // array-literal element builders: the array stays on the stack
            // (peek), only the pushed operands are consumed. array_push and
            // array_spread pop one operand; array_set_elem pops key+value.
            // these were missing and defaulted to else=>0, which broke
            // scanCallerArgSources' backward arg-boundary walk whenever an
            // array literal appeared as a call argument
            .array_push,
            .array_push_ref,
            .array_spread,
            => -1,
            .array_set_elem, .array_set_elem_ref, .prop_bind_ref_source_dyn, .array_bind_ref_source, .array_bind_ref_source_late => -2,
            .prop_bind_ref_source, .array_push_bind_ref_source => -1,
            // unary ops: pop 1, push 1
            .negate,
            .bit_not,
            .not,
            .cast_int,
            .cast_float,
            .cast_string,
            .cast_bool,
            .cast_array,
            .cast_object,
            .get_obj_class,
            .inc_value,
            .dec_value,
            => 0,
            else => 0,
        };
    }
};

// an opcode takes two bytes, little-endian, so the dispatch reads it with
// one 16-bit load; operands that follow keep their big-endian encoding
pub const op_bytes = 2;

// the opcode at `at`, which must be an instruction start the compiler emitted
pub inline fn readOp(code: []const u8, at: usize) OpCode {
    return @fromBackingInt(@intCast(std.mem.readInt(u16, code[at..][0..2], .little)));
}

// the opcode at `at`, or null past the end or for bytes no opcode has
pub fn opAt(code: []const u8, at: usize) ?OpCode {
    if (at + op_bytes > code.len) return null;
    return std.enums.fromInt(OpCode, std.mem.readInt(u16, code[at..][0..2], .little));
}

// whether the instruction at `at` is `op`
pub inline fn opIs(code: []const u8, at: usize, op: OpCode) bool {
    return at + op_bytes <= code.len and std.mem.readInt(u16, code[at..][0..2], .little) == @backingInt(op);
}

pub const SourceLocation = struct {
    line: u32,
    column: u32,
    line_start: usize,
    line_end: usize,
};

// a jump or argument-guard distance that doesn't fit its u16 operand: the
// operand holds far_operand and the distance is in Chunk.far, keyed by the
// operand's offset. read distances only through Chunk.distanceAt
pub const far_operand: u16 = 0xFFFF;

pub const Chunk = struct {
    code: std.ArrayListUnmanaged(u8) = .empty,
    constants: std.ArrayListUnmanaged(Value) = .empty,
    lines: std.ArrayListUnmanaged(u32) = .empty,
    far: std.AutoHashMapUnmanaged(u32, u32) = .empty,
    // compile time only: where each instruction with a farForm starts, in
    // code order (noteFarForm), for setDistance to rewrite one that goes far
    far_forms: std.ArrayListUnmanaged(u32) = .empty,
    // compile time only: once the pool reaches narrow_split entries, the
    // rest of what u16 operands reach is reserved for them, filled from
    // narrow_next, and literals go past it (addLiteral, constant_w)
    narrow_next: u32 = 0,
    narrow_strings: std.StringHashMapUnmanaged(u16) = .empty,

    // the pool indexes u16 operands may hold: 0xffff and 0xfffe are the
    // "none" and "the class itself" markers of declaration operands
    pub const narrow_limit: u32 = 0xfff0;
    pub const narrow_split: u32 = 0x8000;

    pub fn deinit(self: *Chunk, allocator: std.mem.Allocator) void {
        self.code.deinit(allocator);
        self.constants.deinit(allocator);
        self.lines.deinit(allocator);
        self.far.deinit(allocator);
        self.far_forms.deinit(allocator);
        self.narrow_strings.deinit(allocator);
    }

    pub fn write(self: *Chunk, allocator: std.mem.Allocator, byte: u8, source_offset: u32) !void {
        try self.code.append(allocator, byte);
        try self.lines.append(allocator, source_offset);
    }

    // a constant for a u16 operand. error.TooManyConstants once the part of
    // the pool those reach is full: never an index that wraps
    pub fn addConstant(self: *Chunk, allocator: std.mem.Allocator, value: Value) error{ OutOfMemory, TooManyConstants }!u16 {
        if (self.narrow_next == 0) {
            if (self.constants.items.len < narrow_split) {
                try self.constants.append(allocator, value);
                return @intCast(self.constants.items.len - 1);
            }
            try self.splitPool(allocator);
        }
        // a big function names the same things over and over
        if (value == .string) if (self.narrow_strings.get(value.string.bytes())) |idx| return idx;
        if (self.narrow_next >= narrow_limit) return error.TooManyConstants;
        const idx: u16 = @intCast(self.narrow_next);
        self.constants.items[idx] = value;
        self.narrow_next += 1;
        if (value == .string) try self.narrow_strings.put(allocator, value.string.bytes(), idx);
        return idx;
    }

    // a constant only a `constant` push reads: its index, which may be past
    // what u16 reaches once the pool is split
    pub fn addLiteral(self: *Chunk, allocator: std.mem.Allocator, value: Value) error{ OutOfMemory, TooManyConstants }!u32 {
        if (self.narrow_next == 0 and self.constants.items.len < narrow_split) return try self.addConstant(allocator, value);
        if (self.narrow_next == 0) try self.splitPool(allocator);
        if (self.constants.items.len >= std.math.maxInt(u32)) return error.TooManyConstants;
        try self.constants.append(allocator, value);
        return @intCast(self.constants.items.len - 1);
    }

    // reserve [narrow_split, narrow_limit) for u16 operands; the strings
    // already pooled are found again rather than added twice
    fn splitPool(self: *Chunk, allocator: std.mem.Allocator) !void {
        try self.constants.appendNTimes(allocator, .null, narrow_limit - narrow_split);
        self.narrow_next = narrow_split;
        for (self.constants.items[0..narrow_split], 0..) |c, i| {
            if (c != .string) continue;
            const gop = try self.narrow_strings.getOrPut(allocator, c.string.bytes());
            if (!gop.found_existing) gop.value_ptr.* = @intCast(i);
        }
    }

    // the distance a jump or argument guard's u16 operand at `field` holds
    pub inline fn distanceAt(self: *const Chunk, field: usize) u32 {
        const raw = std.mem.readInt(u16, self.code.items[field..][0..2], .big);
        if (raw != far_operand) return raw;
        return self.farDistance(field);
    }

    pub fn farDistance(self: *const Chunk, field: usize) u32 {
        @branchHint(.cold);
        // a placeholder the compiler never patched reads as it always did
        return self.far.get(@intCast(field)) orelse far_operand;
    }

    // an instruction starting at `at` (the end of the code) has a farForm
    pub fn noteFarForm(self: *Chunk, allocator: std.mem.Allocator, at: usize) !void {
        try self.far_forms.append(allocator, @intCast(at));
    }

    // the start of the farForm-able instruction whose distance operand is
    // at `field`
    fn farFormAt(self: *const Chunk, field: usize) ?usize {
        const starts = self.far_forms.items;
        // the last start before the field
        var lo: usize = 0;
        var hi: usize = starts.len;
        while (lo < hi) {
            const mid = lo + (hi - lo) / 2;
            if (starts[mid] < field) lo = mid + 1 else hi = mid;
        }
        if (lo == 0) return null;
        const at: usize = starts[lo - 1];
        const op = opAt(self.code.items, at) orelse return null;
        return if (at + op.distanceOperand() == field) at else null;
    }

    // store a distance in the u16 operand at `field`, or in `far` when it
    // doesn't fit (an instruction with a far form takes it)
    pub fn setDistance(self: *Chunk, allocator: std.mem.Allocator, field: usize, dist: usize) error{ OutOfMemory, TooFar }!void {
        if (dist > std.math.maxInt(u32)) return error.TooFar;
        const far = dist >= far_operand;
        if (far) {
            try self.far.put(allocator, @intCast(field), @intCast(dist));
            std.mem.writeInt(u16, self.code.items[field..][0..2], far_operand, .big);
        } else {
            // a field patched twice may have been far the first time
            if (self.far.count() != 0) _ = self.far.remove(@intCast(field));
            std.mem.writeInt(u16, self.code.items[field..][0..2], @intCast(dist), .big);
        }
        if (!far and self.far.count() == 0) return;
        const at = self.farFormAt(field) orelse return;
        const op = readOp(self.code.items, at).nearForm();
        const form = if (far) op.farForm().? else op;
        std.mem.writeInt(u16, self.code.items[at..][0..2], @backingInt(form), .little);
    }

    pub fn offset(self: *const Chunk) usize {
        return self.code.items.len;
    }

    // line_starts is the source's line index (line_index.build), or empty
    // to count newlines
    pub fn getSourceLocation(self: *const Chunk, ip: usize, source: []const u8, line_starts: []const u32) ?SourceLocation {
        if (ip >= self.lines.items.len) return null;
        const byte_offset = self.lines.items[ip];
        if (source.len == 0) {
            // bytecode mode: lines store pre-converted line numbers
            return .{ .line = byte_offset, .column = 0, .line_start = 0, .line_end = 0 };
        }
        if (line_starts.len > 0) {
            const clamped = @min(byte_offset, source.len);
            const line = line_index.lineAt(line_starts, @intCast(clamped));
            const line_start: usize = line_starts[line - 1];
            var line_end: usize = clamped;
            while (line_end < source.len and source[line_end] != '\n') line_end += 1;
            return .{ .line = line, .column = @intCast(clamped - line_start + 1), .line_start = line_start, .line_end = line_end };
        }
        return locationFromOffset(source, byte_offset);
    }

    pub fn locationFromOffset(source: []const u8, byte_offset: u32) SourceLocation {
        var line: u32 = 1;
        var line_start: usize = 0;
        const clamped = @min(byte_offset, source.len);

        for (source[0..clamped], 0..) |c, i| {
            if (c == '\n') {
                line += 1;
                line_start = i + 1;
            }
        }

        var line_end: usize = clamped;
        while (line_end < source.len and source[line_end] != '\n') line_end += 1;

        return .{
            .line = line,
            .column = @intCast(clamped - line_start + 1),
            .line_start = line_start,
            .line_end = line_end,
        };
    }
};

pub const NewDefault = struct {
    class_name: []const u8,
    args: []Value,
};

// a compound constant-expression default that can't be folded at compile time
// (e.g. `self::A | self::B`) - the operands are stored as Values (possibly
// themselves deferred sentinels) and the op is applied at call time
pub const DeferredExpr = struct {
    op: Op,
    lhs: Value,
    rhs: Value,
    pub const Op = enum(u8) {
        bor,
        band,
        bxor,
        add,
        sub,
        mul,
        div,
        mod,
        shl,
        shr,
        pow,
        concat,
        neg,
        bnot,
        not,

        pub fn isUnary(op: Op) bool {
            return op == .neg or op == .bnot or op == .not;
        }
    };
};

pub const DEFERRED_EXPR_PREFIX = "\x00DX\x00";

// the hidden function holding a class's deferred property defaults
// the hidden function that evaluates a class constant's expression on first
// access
pub fn constInitializerName(allocator: std.mem.Allocator, class_name: []const u8, const_name: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "\x00const\x00{s}::{s}", .{ class_name, const_name });
}

// the function attribute entry holding a function's parameter's attributes
pub fn paramAttributesName(allocator: std.mem.Allocator, func_name: []const u8, param: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}\x00{s}", .{ func_name, param });
}

// the function attribute entry holding a global constant's attributes
pub fn constantAttributesName(allocator: std.mem.Allocator, file_path: []const u8, token: u32) ![]u8 {
    return std.fmt.allocPrint(allocator, "\x00constant\x00{s}\x00{d}", .{ file_path, token });
}

// the deprecation text of a #[\Deprecated] whose arguments aren't plain
// strings: php builds the attribute when the deprecation fires, so the vm
// evaluates it then (vm.deprecationText)
pub const deferred_deprecation = "\x00deferred deprecation";
// the same for a #[\NoDiscard] message
pub const deferred_no_discard = "\x00deferred nodiscard";

// an attribute argument php evaluates when reflection asks for it: the
// value stored for the argument names the initializer that computes it
const attr_argument_prefix = "\x00AI\x00";

// "\x00AI\x00<file>\x00<token>\x00<text>": the initializer's name, then the
// text reflection prints for the argument (zend_ast_export of it compiled)
pub fn attrArgumentInitializer(allocator: std.mem.Allocator, file_path: []const u8, token: u32, text: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, attr_argument_prefix ++ "{s}\x00{d}\x00{s}", .{ file_path, token, text });
}

pub fn attrArgumentInitializerName(value: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, value, attr_argument_prefix)) return null;
    const file_end = std.mem.indexOfScalarPos(u8, value, attr_argument_prefix.len, 0) orelse return value;
    const token_end = std.mem.indexOfScalarPos(u8, value, file_end + 1, 0) orelse return value;
    return value[0..token_end];
}

pub fn attrArgumentText(value: []const u8) []const u8 {
    const name = attrArgumentInitializerName(value) orelse return "";
    return if (name.len < value.len) value[name.len + 1 ..] else "";
}

// a parameter default the sentinel defaults can't express (a property
// read, a closure, a dim fetch...): the value stored for it names the
// initializer that computes it, run in the function's scope class, followed
// by the text reflection prints for it (php's zend_ast_export of the
// compiled expression): "\x00PD\x00<token>\x00<file>\x00<text>"
const param_default_prefix = "\x00PD\x00";

pub fn paramDefaultInitializer(allocator: std.mem.Allocator, file_path: []const u8, token: u32, text: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, param_default_prefix ++ "{d}\x00{s}\x00{s}", .{ token, file_path, text });
}

// whether a function is a parameter default's initializer
pub fn isParamDefaultInitializerName(name: []const u8) bool {
    return std.mem.startsWith(u8, name, param_default_prefix);
}

pub const ParamDefaultInitializer = struct { name: []const u8, text: []const u8 };

pub fn paramDefaultInitializerParts(value: []const u8) ?ParamDefaultInitializer {
    if (!std.mem.startsWith(u8, value, param_default_prefix)) return null;
    const token_end = std.mem.indexOfScalarPos(u8, value, param_default_prefix.len, 0) orelse return null;
    const file_end = std.mem.indexOfScalarPos(u8, value, token_end + 1, 0) orelse return null;
    return .{ .name = value[0..file_end], .text = value[file_end + 1 ..] };
}

// a trait property's default that names the using class: the property
// holds this name until the class's defaults are resolved, when the
// initializer it names runs with the class
const trait_default_prefix = "\x00traitdefault\x00";

pub fn traitDefaultInitializerName(allocator: std.mem.Allocator, trait_name: []const u8, prop: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, trait_default_prefix ++ "{s}::{s}", .{ trait_name, prop });
}

pub fn isTraitDefaultInitializer(s: []const u8) bool {
    return std.mem.startsWith(u8, s, trait_default_prefix);
}

// a trait constant whose expression names the using class: each class
// using the trait evaluates it in its own scope on first access, as php
// copies the expression into the class
const trait_const_prefix = "\x00traitconst\x00";

pub fn traitConstInitializerName(allocator: std.mem.Allocator, trait_name: []const u8, name: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, trait_const_prefix ++ "{s}::{s}", .{ trait_name, name });
}

pub fn isTraitConstInitializer(s: []const u8) bool {
    return std.mem.startsWith(u8, s, trait_const_prefix);
}

// an enum case's value that reads the enum's constants, held by the case
// until the enum's cases are first used
const enum_case_prefix = "\x00enumcase\x00";

pub fn enumCaseInitializerName(allocator: std.mem.Allocator, enum_name: []const u8, case_name: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, enum_case_prefix ++ "{s}::{s}", .{ enum_name, case_name });
}

pub fn isEnumCaseInitializer(s: []const u8) bool {
    return std.mem.startsWith(u8, s, enum_case_prefix);
}

pub fn propDefaultsInitializerName(allocator: std.mem.Allocator, class_name: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "\x00propdefaults\x00{s}", .{class_name});
}

pub fn isDeferredExprSentinel(s: []const u8) bool {
    return s.len == DEFERRED_EXPR_PREFIX.len + 8 and std.mem.startsWith(u8, s, DEFERRED_EXPR_PREFIX);
}

pub fn deferredExprPtr(s: []const u8) ?*DeferredExpr {
    if (!isDeferredExprSentinel(s)) return null;
    const bytes = s[DEFERRED_EXPR_PREFIX.len..][0..8];
    const ptr_int = std.mem.readInt(u64, bytes, .little);
    return @ptrFromInt(ptr_int);
}

pub fn encodeDeferredExprSentinel(allocator: std.mem.Allocator, de: *const DeferredExpr) ![]u8 {
    var buf = try allocator.alloc(u8, DEFERRED_EXPR_PREFIX.len + 8);
    @memcpy(buf[0..DEFERRED_EXPR_PREFIX.len], DEFERRED_EXPR_PREFIX);
    std.mem.writeInt(u64, buf[DEFERRED_EXPR_PREFIX.len..][0..8], @intFromPtr(de), .little);
    return buf;
}

// a key of a compile-time array default that a constant decides at run time
pub fn isDeferredKeySentinel(s: []const u8) bool {
    return std.mem.startsWith(u8, s, "\x00CC\x00") or std.mem.startsWith(u8, s, DEFERRED_EXPR_PREFIX);
}

// an element without a key after such a key: appended when the default is
// resolved
pub const APPEND_KEY_PREFIX = "\x00AP\x00";

pub const NEW_DEFAULT_PREFIX = "\x00NW\x00";

pub fn isNewDefaultSentinel(s: []const u8) bool {
    return s.len == NEW_DEFAULT_PREFIX.len + 8 and std.mem.startsWith(u8, s, NEW_DEFAULT_PREFIX);
}

pub fn newDefaultPtr(s: []const u8) ?*NewDefault {
    if (!isNewDefaultSentinel(s)) return null;
    const bytes = s[NEW_DEFAULT_PREFIX.len..][0..8];
    const ptr_int = std.mem.readInt(u64, bytes, .little);
    return @ptrFromInt(ptr_int);
}

pub fn encodeNewDefaultSentinel(allocator: std.mem.Allocator, nd: *const NewDefault) ![]u8 {
    var buf = try allocator.alloc(u8, NEW_DEFAULT_PREFIX.len + 8);
    @memcpy(buf[0..NEW_DEFAULT_PREFIX.len], NEW_DEFAULT_PREFIX);
    std.mem.writeInt(u64, buf[NEW_DEFAULT_PREFIX.len..][0..8], @intFromPtr(nd), .little);
    return buf;
}

pub const ReturnTypeKind = enum { none, int, float, bool, string, other };

// a static variable a function declares, with the initial value php shows
// before the declaration runs (null for one that isn't a constant expression)
pub const StaticVar = struct { name: []const u8, initial: Value };

pub const ObjFunction = struct {
    name: []const u8,
    arity: u16,
    required_params: u16 = 0,
    is_variadic: bool = false,
    is_generator: bool = false,
    is_arrow: bool = false,
    is_static: bool = false,
    // Class/trait method declaration metadata. Keeping this on the compiled
    // function lets trait imports preserve modifiers instead of defaulting
    // every imported method to public and non-final.
    method_visibility: u8 = 0, // 0=public, 1=protected, 2=private
    is_final: bool = false,
    // an abstract method's signature stub (no body to run)
    is_abstract: bool = false,
    // a class's copy of a trait method: the trait method's own name, under
    // which its attributes are filed (set at run time, never serialized)
    trait_origin: []const u8 = "",
    // `&function foo() { ... }` - return is a reference, not a copy. when
    // such a function is called via `$r = &foo(...)`, the caller's $r binds
    // to the storage the function returned a ref to. the return-expression
    // compile path emits the cell-setup so the call site can capture it
    returns_ref: bool = false,
    locals_only: bool = false,
    params: []const []const u8,
    defaults: []const Value = &.{},
    ref_params: []const bool = &.{},
    chunk: Chunk = .{},
    local_count: u16 = 0,
    slot_names: []const []const u8 = &.{},
    static_vars: []const StaticVar = &.{},
    strict_types: bool = false,
    // declared return type kind. fastLoop's return_val uses this to decide
    // whether to bail to runLoop for type-check + non-strict coercion: for a
    // plain scalar kind it bails only when the return value's tag doesn't
    // already match (so a `: int` function returning an int stays fast);
    // `other` (nullable/union/class) always bails; `none` never bails
    return_type_kind: ReturnTypeKind = .none,
    has_param_types: bool = false,
    file_path: []const u8 = "",
    start_line: u32 = 0,
    end_line: u32 = 0,
    doc_comment: []const u8 = "",
    // each parameter's doc comment ("" for none), or empty when none has one
    param_docs: []const []const u8 = &.{},
    // php's name for a closure, `{closure:<scope>:<line>}`, empty otherwise
    display_name: []const u8 = "",
    // #[\NoDiscard]: the attribute's message ("" without one), null when the
    // function doesn't carry it. the body starts with check_nodiscard, except
    // a generator's, which is checked when the generator is created
    no_discard: ?[]const u8 = null,
    // #[\Deprecated]: what follows "is deprecated" in the warning (" since
    // 2.0, use x()", or ""), null without the attribute. the body starts with
    // check_deprecated
    deprecated: ?[]const u8 = null,
    // a partial application's closure (php 8.6): 1, or 2 when it calls a
    // Closure, which rebinding it rebinds too. set at run time, never serialized
    partial: u8 = 0,
    // the class default initializers run in when the function's name doesn't
    // say it (a partial application's defaults, copied from its callee)
    default_scope: ?[]const u8 = null,
    // 0 = unconditional (hoisted at registration). > 0 = conditionally
    // declared; registration is deferred until the declare_fn opcode with the
    // matching id executes (PHP runtime function binding)
    cond_id: u16 = 0,
};

test "the constant pool keeps u16 operands addressable once literals pass them" {
    const alloc = std.testing.allocator;
    var chunk: Chunk = .{};
    defer chunk.deinit(alloc);
    for (0..Chunk.narrow_split) |i| _ = try chunk.addLiteral(alloc, .{ .int = @intCast(i) });
    // the next literal goes past the part kept for u16 operands
    const wide = try chunk.addLiteral(alloc, .{ .int = -1 });
    try std.testing.expect(wide >= Chunk.narrow_limit);
    try std.testing.expectEqual(@as(i64, -1), chunk.constants.items[wide].int);
    const a = try chunk.addConstant(alloc, .{ .string = Value.String.borrowed("name") });
    try std.testing.expectEqual(@as(u16, Chunk.narrow_split), a);
    // a name already pooled is found again
    try std.testing.expectEqual(a, try chunk.addConstant(alloc, .{ .string = Value.String.borrowed("name") }));
    var added: usize = 1;
    while (chunk.addConstant(alloc, .{ .int = @intCast(added) })) |_| {
        added += 1;
    } else |err| try std.testing.expectEqual(error.TooManyConstants, err);
    try std.testing.expectEqual(@as(usize, Chunk.narrow_limit - Chunk.narrow_split), added);
}

test "a distance too long for its operand goes to the far table" {
    const alloc = std.testing.allocator;
    var chunk: Chunk = .{};
    defer chunk.deinit(alloc);
    try chunk.code.appendNTimes(alloc, 0, 8);
    try chunk.setDistance(alloc, 2, 70000);
    try std.testing.expectEqual(far_operand, std.mem.readInt(u16, chunk.code.items[2..4], .big));
    try std.testing.expectEqual(@as(u32, 70000), chunk.distanceAt(2));
    try chunk.setDistance(alloc, 4, 0xfffe);
    try std.testing.expectEqual(@as(u32, 0xfffe), chunk.distanceAt(4));
    // the marker's own value is far too
    try chunk.setDistance(alloc, 6, 0xffff);
    try std.testing.expectEqual(@as(u32, 0xffff), chunk.distanceAt(6));
    // patched again, near
    try chunk.setDistance(alloc, 2, 12);
    try std.testing.expectEqual(@as(u32, 12), chunk.distanceAt(2));
    try std.testing.expect(!chunk.far.contains(2));
}

test "an instruction the fast loop runs takes its far form while its distance is far" {
    const alloc = std.testing.allocator;
    var chunk: Chunk = .{};
    defer chunk.deinit(alloc);
    // jump_if_false, then less_local_local_jif (its distance after two slots)
    try chunk.noteFarForm(alloc, 0);
    try chunk.code.appendSlice(alloc, &.{ 0, 0, 0, 0 });
    std.mem.writeInt(u16, chunk.code.items[0..2], @backingInt(OpCode.jump_if_false), .little);
    try chunk.noteFarForm(alloc, 4);
    try chunk.code.appendSlice(alloc, &.{ 0, 0, 0, 1, 0, 2, 0, 0 });
    std.mem.writeInt(u16, chunk.code.items[4..6], @backingInt(OpCode.less_local_local_jif), .little);
    try chunk.setDistance(alloc, 2, 100000);
    try std.testing.expectEqual(OpCode.jump_if_false_far, readOp(chunk.code.items, 0));
    try std.testing.expectEqual(@as(u32, 100000), chunk.distanceAt(2));
    try chunk.setDistance(alloc, 10, 0x10000);
    try std.testing.expectEqual(OpCode.less_local_local_jif_far, readOp(chunk.code.items, 4));
    // the slots are left alone
    try std.testing.expectEqual(@as(u16, 1), std.mem.readInt(u16, chunk.code.items[6..8], .big));
    try std.testing.expectEqual(@as(u16, 2), std.mem.readInt(u16, chunk.code.items[8..10], .big));
    try std.testing.expectEqual(OpCode.jump_if_false_far.width(), OpCode.jump_if_false.width());
    try std.testing.expectEqual(OpCode.less_local_local_jif_far.width(), OpCode.less_local_local_jif.width());
    // patched near again, the near form comes back
    try chunk.setDistance(alloc, 2, 8);
    try std.testing.expectEqual(OpCode.jump_if_false, readOp(chunk.code.items, 0));
    try std.testing.expectEqual(@as(u32, 8), chunk.distanceAt(2));
    // every far form is the same shape as its near form
    for (std.enums.values(OpCode)) |op| {
        if (op.farForm()) |far| {
            try std.testing.expectEqual(op.width(), far.width());
            try std.testing.expectEqual(op, far.nearForm());
            try std.testing.expectEqual(op.stackEffect(), far.stackEffect());
        }
    }
}
