# The type a receiver expression has: an annotation, a field chain, a package struct or declared return, or an inferred outside call

# One field read on a typed receiver
struct FieldRead{T}
    type::Type{T}               # the receiver's declared type, or the concrete type inferred for it
    field::Symbol               # the name read
    line::Int                   # source line
    receiver::String            # the receiver expression as written
    function FieldRead(receiver_type::Type, field::Symbol, line::Int, receiver::AbstractString)
        text = String(receiver)
        new{receiver_type}(receiver_type, field, line, text)
    end
end

# One package call with a matching method that declares no return type
struct UndeclaredCall
    callee::String              # module-qualified callee name
    methods::Vector{Method}     # matching methods without a declared return type
end

# What a value traces to when typed branch arms join undeclared calls, or several undeclared calls join
struct BranchOutcome{T}
    type::T                              # union of the typed arms' types; nothing when no arm is typed
    undeclared::Vector{UndeclaredCall}   # each distinct undeclared call among the arms
end

# The type an outcome names; nothing when it traces only to undeclared calls or to nothing
typed_part(outcome::Type) = outcome
typed_part(outcome::BranchOutcome) = outcome.type
typed_part(::Union{Nothing,UndeclaredCall}) = nothing

# Every undeclared package call an outcome traces to
undeclared_calls(outcome::BranchOutcome) = outcome.undeclared
undeclared_calls(outcome::UndeclaredCall) = UndeclaredCall[outcome]
undeclared_calls(::Union{Nothing,Type}) = UndeclaredCall[]

# One entry per callee: a second call to it adds its methods, so one read reports the callee once
function add_undeclared_call!(calls::Vector{UndeclaredCall}, call::UndeclaredCall)
    position = findfirst(seen -> seen.callee == call.callee, calls)
    if isnothing(position)
        push!(calls, call)
        return calls
    end
    matching = union(calls[position].methods, call.methods)
    calls[position] = UndeclaredCall(call.callee, matching)
    calls
end

# The outcome holding a typed part and these calls: the bare type or call when that is all there is
function merged_outcome(@nospecialize(typed), calls::Vector{UndeclaredCall})
    isempty(calls) && return typed
    isnothing(typed) && length(calls) == 1 && return only(calls)
    BranchOutcome(typed, calls)
end

# What a traced value is: a type, one undeclared call, or both joined
const ReceiverOutcome = Union{Type,UndeclaredCall,BranchOutcome}

# What a value traces to when it may be either: the union of the typed parts beside each undeclared call once
function joined_outcome(@nospecialize(held), @nospecialize(added))
    (isnothing(added) || held === added) && return held
    isnothing(held) && return added
    held isa Type && added isa Type && return Union{held,added}
    calls = UndeclaredCall[]
    for outcome in (held, added), call in undeclared_calls(outcome)
        add_undeclared_call!(calls, call)
    end
    held_typed = something(typed_part(held), Union{})
    added_typed = something(typed_part(added), Union{})
    typed = Union{held_typed,added_typed}
    merged_outcome(typed === Union{} ? nothing : typed, calls)
end

# One field read whose receiver traces to an undeclared package call
struct UndeclaredRead
    callee::String              # module-qualified callee name
    methods::Vector{Method}     # matching methods without a declared return type
    field::Symbol               # the name read
    line::Int                   # source line
    receiver::String            # the receiver expression as written
end

# Every matching method declared a return type that names no package struct, concrete or open
struct NoStructReturn end

# A type a binding's computation returned
struct ComputedType{T}
    type::T                     # the computed type
end

# The computation ran and named no type
struct NoComputedType end

# What a scope types a name by: a local's declaring identifier, or a global's name
const TypeKey = Union{Symbol,JS.SyntaxNode}

# One step of a deferred binding; the parameter is the deferred value a step may hold
struct ReceiverStep{D}
    names::IdDict{TypeKey,Union{Type,D}}   # frozen scope types
    node::JS.SyntaxNode                    # expression this step types
    function ReceiverStep{D}(names::IdDict{TypeKey,Union{Type,D}}, node::JS.SyntaxNode) where {D}
        new{D}(names, node)
    end
end

struct IteratedStep{D}
    source::Union{Type,D}              # collection this step takes an element from
    IteratedStep{D}(source::Union{Type,D}) where {D} = new{D}(source)
end

struct TupleStep{D}
    source::Union{Type,D}              # tuple this step takes an element from
    position::Int                      # element index, 1-based
    TupleStep{D}(source::Union{Type,D}, position::Int) where {D} = new{D}(source, position)
end

struct BranchStep{D}
    options::Vector{Union{Type,D}}     # distinct bindings merged across live branch arms
    BranchStep{D}(options::Vector{Union{Type,D}}) where {D} = new{D}(options)
end

# A bound value's type, computed on the first read; the four steps are the whole set
mutable struct Deferred
    const step::Union{ReceiverStep{Deferred},IteratedStep{Deferred},TupleStep{Deferred},BranchStep{Deferred}}  # the step this value holds
    result::Union{Nothing,NoComputedType,ComputedType,UndeclaredCall,BranchOutcome}  # absent until the step has run
end

function Deferred(step::Union{ReceiverStep{Deferred},IteratedStep{Deferred},TupleStep{Deferred},BranchStep{Deferred}})
    Deferred(step, nothing)
end

# A binding's type: a declared type as it is, a deferred one computed on first use
resolved(_state, ::Nothing) = nothing
resolved(_state, T::Type) = T
function resolved(state, deferred::Deferred)
    held = computed_result(state, deferred)
    held isa ComputedType && return held.type
    held isa NoComputedType && return nothing
    held
end

# The step's value, stored once the first read asks for it
function computed_result(state, deferred::Deferred)
    held = deferred.result
    isnothing(held) || return held
    value = step_value(state, deferred.step)
    if isnothing(value)
        deferred.result = NoComputedType()
    elseif value isa Type
        deferred.result = ComputedType(value)
    else
        deferred.result = value
    end
    deferred.result
end

# Names typed within one scope: each binding's declared type, or its value's type deferred to a read
const ScopeTypes = IdDict{TypeKey,Union{Type,Deferred}}

# Cached outside inference results keyed by (callee, signature, is_capped) so capped and widened queries stay distinct
const InferredTypes = IdDict{Tuple{Any,Any,Bool},Any}

# What declared-return lookup found for each package (callee, signature) a run asked about; keyed by identity
const DeclaredResult = Union{Nothing,Type,NoStructReturn,UndeclaredCall}
const DeclaredTypes = IdDict{Tuple{Any,Any},DeclaredResult}

# One run's iterate steps, keyed by signature; identity on Any keeps each signature as itself
const IterateSteps = IdDict{Any,Union{Nothing,DataType}}

# Sentinel label for an unlabelled `break`, `continue`, loop or block
const NO_LABEL = Symbol("")

# A `break` leaves its loop or block, a `continue` starts its next turn, and a `@goto` lands on its `@label`
@enum JumpKind JUMP_BREAK JUMP_CONTINUE JUMP_GOTO

# One jump written in the method or closure being walked
struct PendingJump{S}
    label::Symbol                    # the loop, block or `@label` it names; NO_LABEL for the innermost loop or block
    kind::JumpKind                   # which jump it is
    scope::S                         # the bindings where the jump is written
end

# One file's reads, walked in the namespace of the module or script that owns the file
struct ReadState{N,O,C,D,S}
    mod::N                           # the file's module or script namespace, where annotations and callees resolve
    scan::FileScan                   # the index record naming the local each identifier names
    project::Set{Module}             # loaded modules of the package being checked
    structs::Base.IdSet{DataType}    # concrete structs the package defines
    outcomes::O                      # each field read's receiver outcome, joined over every walk of it
    sites::Vector{JS.SyntaxNode}     # those field reads, in the order first walked
    inferred::C                      # the run's outside inference cache behind its lock
    declared::D                      # the run's package declared-return cache behind its lock
    steps::S                         # the run's iterate-step cache behind its lock
    jumps::Vector{PendingJump{ScopeTypes}}   # this method's jumps, less those its loops and blocks have taken
    try_writes::Vector{ScopeTypes}           # per open `try`, what each name held at its entry or since
end

# A walk starts with no read, no pending jump and no open `try`
function ReadState(mod, scan, project, structs, inferred, declared, steps)
    outcomes = IdDict{JS.SyntaxNode,ReceiverOutcome}()
    sites = JS.SyntaxNode[]
    jumps = PendingJump{ScopeTypes}[]
    try_writes = ScopeTypes[]
    ReadState(mod, scan, project, structs, outcomes, sites, inferred, declared, steps, jumps, try_writes)
end

# What a name holds when it may hold any of these distinct values: the value, a union of types, or a step over them
function joined_binding(values::Vector{Union{Type,Deferred}})
    length(values) == 1 && return first(values)
    all(value -> value isa Type, values) && return Union{values...}
    Deferred(BranchStep{Deferred}(copy(values)))
end

# Bind a name in `scope`, and join the write into an open `try`, whose `catch` may see it
function bind!(state, scope, key, @nospecialize(bound))
    scope[key] = bound
    isempty(state.try_writes) && return
    held = last(state.try_writes)
    prior = get!(held, key, bound)
    prior === bound || (held[key] = joined_binding(Union{Type,Deferred}[prior, bound]))
    nothing
end

# Whether `table` holds an answer for `key`, and that answer; unspecialized so one lookup serves every key
function held_answer(table::Lockable, @nospecialize(key))
    @lock table begin
        entries = table[]
        haskey(entries, key) ? (true, entries[key]) : (false, nothing)
    end
end

# The answer `table` keeps for `key`: `found`, or the one another task stored first
kept_answer!(table::Lockable, @nospecialize(key), @nospecialize(found)) = @lock table get!(table[], key, found)

# The key an identifier's binding is typed under: its local's declaring identifier, or its name when it is free
function type_key(state, node)::TypeKey
    binding = local_binding(state.scan, node)
    isnothing(binding) || return binding
    node.val::Symbol
end

is_local(state, node) = !isnothing(local_binding(state.scan, node))

# A type with a free variable, such as `Box.body`, names no values; any other constant is itself
function closed_constant(@nospecialize(value))
    value isa Type && has_free_variables(value) ? nothing : value
end

# Walk constant module bindings from `value` along `path[start:end]`
function descend_constant(@nospecialize(value), path, start::Int)
    current = value
    last_index = lastindex(path)
    for index in start:last_index
        name = path[index]
        current isa Module && isdefined(current, name) && isconst(current, name) || return nothing
        current = getfield(current, name)
    end
    closed_constant(current)
end

# The value a dotted path binds in `mod` when every binding along it is constant; nothing otherwise
function constant_value(mod::Module, path)
    descend_constant(mod, path, firstindex(path))
end

# The constant a bare name resolves to in an entry script: its own imports, `using` exports, Base, Core
function script_constant(names::ScriptNames, head::Symbol)
    bound_mod = get(names.bound, head, nothing)
    isnothing(bound_mod) || return bound_mod
    imported = get(names.imported, head, nothing)
    if !isnothing(imported)
        owner, target = imported
        is_bound = isdefined(owner, target) && isconst(owner, target)
        return is_bound ? getfield(owner, target) : nothing
    end
    head in names.defined && return nothing
    for used in names.used
        Base.isexported(used, head) || continue
        is_bound = isdefined(used, head) && isconst(used, head)
        is_bound && return getfield(used, head)
    end
    for implicit in (Base, Core)
        Base.isexported(implicit, head) || continue
        is_bound = isdefined(implicit, head) && isconst(implicit, head)
        is_bound && return getfield(implicit, head)
    end
    nothing
end

function constant_value(names::ScriptNames, path)
    isempty(path) && return nothing
    first_idx = firstindex(path)
    value = script_constant(names, path[first_idx])
    isnothing(value) && return nothing
    descend_constant(value, path, first_idx + 1)
end

# Julia reports a rejected type application as one of these two errors
const FailedApplication = Union{TypeError,ErrorException}

function apply_parameters(head, parameters)
    try
        return head{parameters...}
    catch err
        rejected = err isa FailedApplication
        rejected && return nothing
        rethrow()
    end
end

# The names a tuple of quoted names writes, `(:a, :b)` in `NamedTuple{(:a, :b)}`; nothing for any other node
function written_names(node)
    JS.kind(node) == K"tuple" || return nothing
    items = child_nodes(node)
    isnothing(items) && return ()
    names = Symbol[]
    for item in items
        JS.kind(item) == K"quote" || return nothing
        quoted = child_nodes(item)
        child_count(quoted) == 1 || return nothing
        name = node_symbol(only(quoted))
        isnothing(name) && return nothing
        push!(names, name)
    end
    Tuple(names)
end

# An integer parameter stays the integer it writes and a name tuple its names; a type parameter resolves in `mod`
function written_parameter(mod, node)
    literal = node.val
    literal isa Integer && return literal
    names = written_names(node)
    isnothing(names) || return names
    written_type(mod, node)
end

# The type `node` writes in `mod`, parameters applied; nothing when any part stays unresolved
function written_type(mod::Union{Module,ScriptNames}, node)
    if JS.kind(node) == K"curly"
        parts = child_nodes(node)
        child_count(parts) == 0 && return nothing
        head_node = first(parts)
        head = written_type(mod, head_node)
        head isa Type || return nothing
        parameters = Any[]
        last_index = lastindex(parts)::Int
        for index in 2:last_index
            part = parts[index]
            parameter = written_parameter(mod, part)
            isnothing(parameter) && return nothing
            push!(parameters, parameter)
        end
        return apply_parameters(head, parameters)
    end
    path = dotted_names(node)
    isnothing(path) && return nothing
    value = constant_value(mod, path)
    value isa Type || return nothing
    value
end

# A where-variable at the head of an annotation names no type in `mod`
function opens_on_typevar(node, typevars)
    isempty(typevars) && return false
    path = dotted_names(node)
    if !isnothing(path)
        return first(path) in typevars
    end
    JS.kind(node) == K"curly" || return false
    parts = child_nodes(node)
    child_count(parts) == 0 && return false
    opens_on_typevar(first(parts), typevars)
end

# The datatype an applied type is built on; a union has no single datatype
function type_head(@nospecialize(applied))
    unwrapped = declared_datatype(applied)
    isnothing(unwrapped) && return nothing
    unwrapped.name.wrapper
end

function bind_annotated!(state, types, arg, typevars)
    kind = JS.kind(arg)
    if kind == K"="
        children = child_nodes(arg)
        target = first(children)
        return bind_annotated!(state, types, target, typevars)
    end
    kind == K"::" || return
    children = child_nodes(arg)
    length(children) == 2 || return
    named = children[1]
    named.val isa Symbol || return
    node = children[2]
    opens_on_typevar(node, typevars) && return
    declared = written_type(state.mod, node)
    if isnothing(declared) && JS.kind(node) == K"curly"
        # A parameter such as a `where` variable names no type here, and a parametric struct still bounds the value
        head = written_type(state.mod, curly_head(node))
        body = declared_datatype(head)
        is_struct_head = head isa UnionAll && !isnothing(body) && !isabstracttype(body)
        declared = is_struct_head ? head : nothing
    end
    isnothing(declared) && return
    key = type_key(state, named)
    bind!(state, types, key, declared)
end

# The type a field read on T yields: the field's declared type, or for a Union the Union of each member's
function declared_field_type(T, field)
    declared = Type[]
    for member in union_members(T)
        struct_type = declared_datatype(member)
        isnothing(struct_type) && return nothing
        isstructtype(struct_type) && hasfield(struct_type, field) || return nothing
        member_declared = fieldtype(struct_type, field)
        # Each part takes its own where-clauses, so a parametric member of a union stays a member
        for part in union_members(member_declared)
            part isa Type || return nothing
            push!(declared, under_clauses_of(part, member))
        end
    end
    Union{declared...}
end

# The type a receiver has, beside the undeclared package calls that leave some or all of it untyped
function receiver_type(state, scope, node)
    if node.val isa Symbol
        key = type_key(state, node)
        bound = get(scope, key, nothing)
        return resolved(state, bound)
    end
    kind = JS.kind(node)
    kind == K"call" && return call_type(state, scope, node)
    if kind == K"ref"
        operands = child_nodes(node)
        return inferred_result(state, scope, Base.getindex, operands)
    end
    kind == K"." || return nothing
    children = child_nodes(node)
    child_count(children) != 2 && return nothing
    base = receiver_type(state, scope, children[1])
    field = children[2].val
    field isa Symbol || return nothing
    typed = typed_part(base)
    member = isnothing(typed) ? nothing : declared_field_type(typed, field)
    merged_outcome(member, undeclared_calls(base))
end

# The type of a literal, or of the constant a global name binds; nothing for anything else
function value_type(state, node)
    JS.kind(node) == K"string" && return String
    JS.kind(node) == K"cmdstring" && return Cmd
    value = node.val
    isnothing(value) && return nothing
    value isa Symbol || return typeof(value)
    is_local(state, node) && return nothing
    bound = constant_value(state.mod, (value,))
    isnothing(bound) && return nothing
    Core.Typeof(bound)
end

# Push an argument's type, with Any in `widened` for a mixed one and its calls in `mixed`; return its call origin
function push_argument!(types, widened, mixed, state, scope, node)
    outcome = receiver_type(state, scope, node)
    calls = undeclared_calls(outcome)
    known = typed_part(outcome)
    if isnothing(known) && isempty(calls)
        known = value_type(state, node)
    end
    is_unknown = isnothing(known) || has_free_variables(known)
    argument = is_unknown ? Any : known
    push!(types, argument)
    is_mixed = !is_unknown && !isempty(calls)
    push!(widened, is_mixed ? Any : argument)
    if is_mixed
        for call in calls
            add_undeclared_call!(mixed, call)
        end
    end
    merged_outcome(nothing, calls)
end

# T when it is one concrete type; nothing for a Union, an abstract type or Any
concrete_type(@nospecialize(T)) = T isa DataType && isconcretetype(T) ? T : nothing

# Whether a module belongs to the checked package, including nested submodules
function is_package_module(mod::Module, project::Set{Module})
    mod in project && return true
    Base.moduleroot(mod) in project
end

# The module owning a callee: the type's defining module, the function's parent module, or the callable's type module
function callee_module(@nospecialize(fn::Type))
    body = declared_datatype(fn)
    isnothing(body) ? nothing : parentmodule(body)
end
callee_module(@nospecialize(fn::Function)) = parentmodule(fn)
callee_module(@nospecialize(fn)) = parentmodule(typeof(fn))

function callee_symbol(@nospecialize(fn::Type))
    body = declared_datatype(fn)
    isnothing(body) ? Symbol("") : nameof(body)
end
callee_symbol(@nospecialize(fn::Function)) = nameof(fn)
callee_symbol(@nospecialize(fn)) = nameof(typeof(fn))

function callee_label(@nospecialize(fn), owner::Module)
    key = module_key(owner)
    prefix = string(key)
    name = callee_symbol(fn)
    "$prefix.$name"
end

# A struct type defined by the package; nothing for functions, abstract types, unions, or outside types
function package_struct_type(@nospecialize(fn), project::Set{Module})
    fn isa Type || return nothing
    body = declared_datatype(fn)
    isnothing(body) && return nothing
    isstructtype(body) || return nothing
    owner = parentmodule(body)
    is_package_module(owner, project) ? fn : nothing
end

# Whether `expr` is `GlobalRef(mod, name)`
function is_global_ref(@nospecialize(expr), mod::Module, name::Symbol)
    expr isa GlobalRef && expr.mod === mod && expr.name === name
end

# Whether `stmt` assigns directly to `slot`
function assigns_slot(@nospecialize(stmt), slot::Core.SlotNumber)
    stmt isa Expr && stmt.head === :(=) || return false
    assign_args = stmt.args
    length(assign_args) == 2 && assign_args[1] === slot
end

# Latest assignment to `slot` scanning backward across `stop_pos:start_pos`, or nothing
function last_slot_assignment_pos(code::Vector{Any}, start_pos::Int, stop_pos::Int, slot::Core.SlotNumber)
    for pos in start_pos:-1:stop_pos
        assigns_slot(code[pos], slot) && return pos
    end
    nothing
end

# The type reference of `slot = Core.typeassert(Base.convert(T, ...), T)` at `assign_pos`
function asserted_convert_type_ref(code::Vector{Any}, assign_pos::Int)
    assign_expr = code[assign_pos]::Expr
    assert_call = assign_expr.args[2]
    assert_call isa Expr && assert_call.head === :call || return nothing
    assert_args = assert_call.args
    length(assert_args) == 3 || return nothing
    is_global_ref(assert_args[1], Core, :typeassert) || return nothing
    convert_ref = assert_args[2]
    convert_ref isa Core.SSAValue || return nothing
    convert_idx = convert_ref.id
    1 <= convert_idx < assign_pos || return nothing
    type_ref = assert_args[3]
    (isnothing(type_ref) || type_ref isa Core.SlotNumber) && return nothing
    convert_call = code[convert_idx]
    convert_call isa Expr && convert_call.head === :call || return nothing
    convert_args = convert_call.args
    length(convert_args) == 3 || return nothing
    is_global_ref(convert_args[1], Base, :convert) || return nothing
    isequal(convert_args[2], type_ref) || return nothing
    type_ref
end

# Type reference proven on the fallthrough branch of `Core.isa(slot, T)` with `slot` unwritten until `term_pos`
function cond_isa_type_ref(code::Vector{Any}, start_pos::Int, cond_pos::Int, slot::Core.SlotNumber, term_pos::Int)
    start_pos <= cond_pos < term_pos || return nothing
    isa_call = code[cond_pos]
    isa_call isa Expr && isa_call.head === :call || return nothing
    isa_args = isa_call.args
    length(isa_args) == 3 || return nothing
    is_global_ref(isa_args[1], Core, :isa) || return nothing
    subject = isa_args[2]
    read_pos = if subject === slot
        cond_pos
    elseif subject isa Core.SSAValue
        subject_idx = subject.id
        start_pos <= subject_idx < cond_pos || return nothing
        code[subject_idx] === slot || return nothing
        subject_idx
    else
        return nothing
    end
    type_ref = isa_args[3]
    (isnothing(type_ref) || type_ref isa Core.SlotNumber) && return nothing
    isnothing(last_slot_assignment_pos(code, term_pos, read_pos + 1, slot)) || return nothing
    type_ref
end

# Type reference proven on fallthrough `pred_id -> target_id` when `pred_id` ends in `GotoIfNot` over `Core.isa`
function isa_edge_type_ref(code::Vector{Any}, cfg, pred_id::Int, target_id::Int, slot::Core.SlotNumber)
    pred_id + 1 == target_id || return nothing
    block = cfg.blocks[pred_id]
    isempty(block.stmts) && return nothing
    length(block.succs) == 2 || return nothing
    term_pos = last(block.stmts)
    term = code[term_pos]
    term isa Core.GotoIfNot && term.cond isa Core.SSAValue || return nothing
    cond_isa_type_ref(code, first(block.stmts), term.cond.id, slot, term_pos)
end

# Type reference guaranteed for `slot` arriving at `target_id` from predecessor `pred_id` (0 or 1 pass-through hop)
function pred_type_ref(code::Vector{Any}, cfg, pred_id::Int, target_id::Int, slot::Core.SlotNumber)
    isa_ref = isa_edge_type_ref(code, cfg, pred_id, target_id, slot)
    isnothing(isa_ref) || return isa_ref
    block = cfg.blocks[pred_id]
    isempty(block.stmts) && return nothing
    assign_pos = last_slot_assignment_pos(code, last(block.stmts), first(block.stmts), slot)
    isnothing(assign_pos) || return asserted_convert_type_ref(code, assign_pos)
    length(block.preds) == 1 || return nothing
    guard_id = first(block.preds)
    guard_id == 0 && return nothing
    isa_edge_type_ref(code, cfg, guard_id, pred_id, slot)
end

# Return-type reference proven for `slot` read at `idx` from its block or agreeing predecessors
function return_type_ref(code::Vector{Any}, idx::Int, slot::Core.SlotNumber, cfg)
    block_id = statement_block(cfg, idx)
    block = cfg.blocks[block_id]
    assign_pos = last_slot_assignment_pos(code, idx - 1, first(block.stmts), slot)
    isnothing(assign_pos) || return asserted_convert_type_ref(code, assign_pos)
    isempty(block.preds) && return nothing
    found = nothing
    for pred_id in block.preds
        pred_id == 0 && return nothing
        ref = pred_type_ref(code, cfg, pred_id, block_id, slot)
        isnothing(ref) && return nothing
        if isnothing(found)
            found = ref
        elseif !isequal(found, ref)
            return nothing
        end
    end
    found
end

# The declared return type reference shared by every return in lowered `code`; nothing when any return lacks one
function declared_type_ref(code::Vector{Any})
    found = nothing
    has_return = false
    cfg = nothing
    for stmt in code
        stmt isa Core.ReturnNode || continue
        isdefined(stmt, :val) || continue
        has_return = true
        returned = stmt.val
        returned isa Core.SSAValue || return nothing
        idx = returned.id
        1 <= idx <= length(code) || return nothing
        slot = code[idx]
        slot isa Core.SlotNumber || return nothing
        isnothing(cfg) && (cfg = basic_blocks(code))
        ref = return_type_ref(code, idx, slot, cfg)
        isnothing(ref) && return nothing
        if isnothing(found)
            found = ref
        elseif !isequal(found, ref)
            return nothing
        end
    end
    has_return ? found : nothing
end

# A value lowering writes into a call as itself: a type, an integer, or the names of a named tuple
const LoweredLiteral = Union{Type,Integer,Tuple{Vararg{Symbol}}}

# Whether lowered code applies a type to parameters: `Core.apply_type(head, parameters...)`
function is_type_application(@nospecialize(expr))
    expr isa Expr && expr.head === :call || return false
    length(expr.args) >= 2 && is_global_ref(expr.args[1], Core, :apply_type)
end

# The type an application names; nothing when its head or a parameter is no constant, or Julia rejects the application
function applied_constant(code::Vector{Any}, application::Expr, depth::Int)
    head = lowered_constant(code, application.args[2], depth)
    head isa Type || return nothing
    parameters = Any[]
    for argument in application.args[3:end]
        parameter = lowered_constant(code, argument, depth)
        isnothing(parameter) && return nothing
        push!(parameters, parameter)
    end
    apply_parameters(head, parameters)
end

# The constant an operand of lowered `code` names: a constant binding, a literal, a module's member or an applied type
function lowered_constant(code::Vector{Any}, @nospecialize(expr), depth::Int)
    depth > 16 && return nothing
    if expr isa Core.SSAValue
        idx = expr.id
        (idx >= 1 && idx <= length(code)) || return nothing
        return lowered_constant(code, code[idx], depth + 1)
    end
    if expr isa GlobalRef
        is_bound = isdefined(expr.mod, expr.name) && isconst(expr.mod, expr.name)
        return is_bound ? getfield(expr.mod, expr.name) : nothing
    end
    expr isa QuoteNode && return expr.value
    expr isa LoweredLiteral && return expr
    is_type_application(expr) && return applied_constant(code, expr, depth + 1)
    expr isa Expr && expr.head === :call || return nothing
    args = expr.args
    length(args) == 3 || return nothing
    op = args[1]
    is_prop = is_global_ref(op, Base, :getproperty) || is_global_ref(op, Core, :getfield)
    is_prop || return nothing
    obj = lowered_constant(code, args[2], depth + 1)
    name = lowered_constant(code, args[3], depth + 1)
    is_const_field = obj isa Module && name isa Symbol && isdefined(obj, name) && isconst(obj, name)
    is_const_field ? getfield(obj, name) : nothing
end

# The declared type `type_ref` names, or its head alone where a parameter is the method's own type variable
function declared_return_type(code::Vector{Any}, @nospecialize(type_ref))
    written = type_ref
    if type_ref isa Core.SSAValue
        idx = type_ref.id
        (idx >= 1 && idx <= length(code)) || return nothing
        written = code[idx]
    end
    declared = closed_constant(lowered_constant(code, written, 0))
    if isnothing(declared) && is_type_application(written)
        declared = closed_constant(lowered_constant(code, written.args[2], 0))
    end
    declared isa Type ? declared : nothing
end

# Lowered code of `method`, reading its keyword body function directly when the method declares keywords
function method_body_code(method::Method)
    body_fn = body_function(method)
    target = method
    if !isnothing(body_fn)
        body_methods = methods(body_fn)
        if length(body_methods) == 1
            target = first(body_methods)
        end
    end
    lowered = lowered_code(target)
    isnothing(lowered) ? nothing : lowered.code
end

# Sole return call expression of a default-argument forwarder (`_1(_2, ..., defaults...)`) to a same-site sibling
function forwarded_sibling_method(method::Method, code::Vector{Any}, @nospecialize(fn))
    returned = nothing
    count = 0
    for stmt in code
        stmt isa Core.ReturnNode || continue
        isdefined(stmt, :val) || continue
        count += 1
        returned = stmt.val
    end
    count == 1 && returned isa Core.SSAValue || return nothing
    call = code[returned.id]
    call isa Expr && call.head === :call || return nothing
    args = call.args
    isempty(args) && return nothing
    args[1] === Core.SlotNumber(1) || return nothing
    call_arity = length(args)
    call_arity > Int(method.nargs) || return nothing
    for index in 2:Int(method.nargs)
        slot = Core.SlotNumber(index)
        args[index] === slot || return nothing
    end
    for target in methods(fn)
        target === method && continue
        target.file === method.file && target.line == method.line || continue
        Int(target.nargs) == call_arity && return target
    end
    nothing
end

# One method's declared return: a usable type, an open-return marker when declared non-struct/abstract, or nothing
function resolve_method_return(method::Method, @nospecialize(fn), project::Set{Module}, follow::Bool)
    code = method_body_code(method)
    isnothing(code) && return nothing
    type_ref = declared_type_ref(code)
    if !isnothing(type_ref)
        declared = declared_return_type(code, type_ref)
        is_concrete = declared isa Type && isconcretetype(declared)
        is_struct = !isnothing(package_struct_type(declared, project))
        return (is_concrete || is_struct) ? declared : NoStructReturn()
    end
    follow || return nothing
    sibling = forwarded_sibling_method(method, code, fn)
    isnothing(sibling) && return nothing
    resolve_method_return(sibling, fn, project, false)
end

# Matching methods of a package callable without creating specializations in Julia's dispatch cache
Base.@nospecializeinfer function package_matching_methods(
    @nospecialize(fn),
    @nospecialize(positional_sig),
    require_kw::Bool,
)
    sig_params = signature_types(positional_sig)
    fn_type = Core.Typeof(fn)
    full_sig = Tuple{fn_type, sig_params...}
    candidates = Method[]
    for method in methods(fn)
        require_kw && !declares_keywords(method) && continue
        typeintersect(full_sig, method.sig) === Union{} && continue
        push!(candidates, method)
    end
    length(candidates) <= 1 && return candidates
    # Plain loops: a closure over `full_sig` would compile once for each signature type
    covering = Method[]
    for method in candidates
        full_sig <: method.sig && push!(covering, method)
    end
    isempty(covering) && return candidates
    kept = Method[]
    for method in candidates
        is_shadowed = false
        for more in covering
            if more !== method && is_more_specific(more.sig, method.sig)
                is_shadowed = true
                break
            end
        end
        is_shadowed || push!(kept, method)
    end
    kept
end

# The type two declared returns share: the same type, or the package struct they apply to different parameters
function agreed_return(@nospecialize(first_declared), @nospecialize(next_declared), project::Set{Module})
    first_declared === next_declared && return first_declared
    head = type_head(first_declared)
    head === type_head(next_declared) || return nothing
    package_struct_type(head, project)
end

# Declared return over every method matching `(fn, positional_sig, require_kw)` for a package callable
Base.@nospecializeinfer function compute_declared_result(
    @nospecialize(fn),
    owner::Module,
    project::Set{Module},
    @nospecialize(positional_sig),
    require_kw::Bool,
)
    matches = package_matching_methods(fn, positional_sig, require_kw)
    isempty(matches) && return nothing
    undeclared = Method[]
    agreed = nothing
    all_agreed = true
    all_no_struct = true
    for method in matches
        outcome = resolve_method_return(method, fn, project, true)
        if isnothing(outcome)
            push!(undeclared, method)
            all_agreed = false
            all_no_struct = false
        elseif outcome isa NoStructReturn
            all_agreed = false
        else
            all_no_struct = false
            if all_agreed
                agreed = isnothing(agreed) ? outcome : agreed_return(agreed, outcome, project)
                all_agreed = !isnothing(agreed)
            end
        end
    end
    if !isempty(undeclared)
        label = callee_label(fn, owner)
        return UndeclaredCall(label, undeclared)
    end
    all_no_struct && return NoStructReturn()
    all_agreed ? agreed : nothing
end

# Cached declared-return lookup for a package callable
Base.@nospecializeinfer function known_declared_result(
    state,
    @nospecialize(fn),
    owner::Module,
    @nospecialize(positional_sig),
    require_kw::Bool,
)
    sig_key = require_kw ? Tuple{NamedTuple, positional_sig} : positional_sig
    key = (fn, sig_key)
    asked, held = held_answer(state.declared, key)
    asked && return held
    found = compute_declared_result(fn, owner, state.project, positional_sig, require_kw)
    kept_answer!(state.declared, key, found)
end

# Raw type inference gives for (f, signature), cached once per run
Base.@nospecializeinfer function cached_return_type(
    inferred::Lockable,
    @nospecialize(f),
    @nospecialize(signature),
)
    key = (f, signature, false)
    asked, held = held_answer(inferred, key)
    asked && return held
    raw = inferred_return_type(f, signature)
    kept_answer!(inferred, key, raw)
end

# The inferred concrete type within `INFERENCE_METHODS_MAX`, cached once per outside callee and signature in a run
Base.@nospecializeinfer function known_inferred_type(
    state,
    @nospecialize(f),
    @nospecialize(signature),
)
    key = (f, signature, true)
    asked, held = held_answer(state.inferred, key)
    asked && return held
    matches = methods(f, signature)
    found = if isempty(matches) || length(matches) > INFERENCE_METHODS_MAX
        nothing
    else
        raw = cached_return_type(state.inferred, f, signature)
        concrete_type(raw)
    end
    kept_answer!(state.inferred, key, found)
end

# A call's positional and keyword argument types, each beside its widened form; nothing for a splat or a `do` block
function collect_call_operands(state, scope, operands)
    positional = Any[]
    widened = Any[]
    mixed = UndeclaredCall[]
    keywords = JS.SyntaxNode[]
    origin = nothing
    for operand in operands
        kind = JS.kind(operand)
        if kind == K"parameters"
            append!(keywords, child_nodes(operand))
        elseif kind == K"="
            push!(keywords, operand)
        elseif kind == K"..." || kind == K"do"
            return nothing
        else
            carried = push_argument!(positional, widened, mixed, state, scope, operand)
            if isnothing(origin)
                origin = carried
            end
        end
    end
    names = Symbol[]
    types = Any[]
    widened_types = Any[]
    for keyword in keywords
        key = keyword
        value = keyword
        if JS.kind(keyword) == K"="
            pair = child_nodes(keyword)
            key = first(pair)
            value = last(pair)
        end
        key.val isa Symbol || return nothing
        push!(names, key.val)
        carried = push_argument!(types, widened_types, mixed, state, scope, value)
        if isnothing(origin)
            origin = carried
        end
    end
    named = nothing
    widened_named = nothing
    if !isempty(names)
        keys_tuple = Tuple(names)
        named = NamedTuple{keys_tuple, Tuple{types...}}
        widened_named = NamedTuple{keys_tuple, Tuple{widened_types...}}
    end
    (; positional, widened, named, widened_named, undeclared = origin, mixed)
end

# What inference is asked for a call: `f` at its positional types, or `kwcall` when it passes keywords
Base.@nospecializeinfer function call_query(@nospecialize(f), positional, @nospecialize(named))
    isnothing(named) && return (callee = f, signature = Tuple{positional...})
    signature = Tuple{named, Core.Typeof(f), positional...}
    (callee = Core.kwcall, signature = signature)
end

# Concrete, or abstract with no parameters to carry an operand in and no package struct under it
function is_fixed_bound(@nospecialize(bound), structs::Base.IdSet{DataType})
    bound isa DataType && bound !== Any || return false
    isconcretetype(bound) && return true
    isempty(bound.parameters) || return false
    !any(body -> body <: bound, structs)
end

# The concrete type Julia infers for applying outside function f to these operands, or an operand's undeclared origin
function inferred_result(state, scope, @nospecialize(f), operands)
    collected = collect_call_operands(state, scope, operands)
    isnothing(collected) && return nothing
    asked = call_query(f, collected.positional, collected.named)
    typed = known_inferred_type(state, asked.callee, asked.signature)
    isnothing(typed) && return collected.undeclared
    isempty(collected.mixed) && return typed
    widened = call_query(f, collected.widened, collected.widened_named)
    bound = cached_return_type(state.inferred, widened.callee, widened.signature)
    is_fixed_bound(bound, state.structs) ? typed : merged_outcome(typed, collected.mixed)
end

# Type a package function call from declared return types without calling inference
function declared_result(state, scope, @nospecialize(fn), owner::Module, operands)
    collected = collect_call_operands(state, scope, operands)
    isnothing(collected) && return nothing
    has_kw = !isnothing(collected.named)
    positional_sig = Tuple{collected.positional...}
    found = known_declared_result(state, fn, owner, positional_sig, has_kw)
    isnothing(found) && return collected.undeclared
    # A declared non-struct return on every matching method drops an operand's undeclared call
    found isa NoStructReturn && return nothing
    (found isa Type && !isempty(collected.mixed)) || return found
    widened_sig = Tuple{collected.widened...}
    widened = known_declared_result(state, fn, owner, widened_sig, has_kw)
    widened === found ? found : merged_outcome(found, collected.mixed)
end

# The identifier a dotted path starts at: `a` in `a.b.c`
function path_root(node)
    current = node
    while JS.kind(current) == K"."
        current = first(child_nodes(current))
    end
    current
end

# The constant a name or dotted path binds in `mod`; nothing when shadowed by a local or non-constant
function global_value(scan::FileScan, mod::Union{Module,ScriptNames}, node)
    path = dotted_names(node)
    isnothing(path) && return nothing
    root = path_root(node)
    isnothing(local_binding(scan, root)) || return nothing
    constant_value(mod, path)
end

# A call through a global callable: package struct, package declared return, or inferred outside call
function call_type(state, scope, node)
    children = child_nodes(node)
    head = first(children)
    last_index = lastindex(children)::Int
    operands = children[2:last_index]
    if JS.is_infix_op_call(node)
        head = children[2]
        operands = children[3:last_index]
        pushfirst!(operands, children[1])
    elseif JS.is_postfix_op_call(node)
        head = children[last_index]
        front = last_index - 1
        operands = children[1:front]
    end
    fn = global_value(state.scan, state.mod, head)
    isnothing(fn) && return nothing
    struct_type = package_struct_type(fn, state.project)
    isnothing(struct_type) || return struct_type
    owner = callee_module(fn)
    if !isnothing(owner) && is_package_module(owner, state.project)
        return declared_result(state, scope, fn, owner, operands)
    end
    inferred_result(state, scope, fn, operands)
end

# The element a loop over a collection binds, beside the collection's undeclared calls
function iterated_element(state, @nospecialize(collection))
    outcome = resolved(state, collection)
    element = element_type(state.steps, state.inferred, typed_part(outcome))
    merged_outcome(element, undeclared_calls(outcome))
end

# The one element type iteration infers for a collection type; nothing when it is unknown or changes between steps
function element_type(steps, inferred, @nospecialize(collection_type))
    (isnothing(collection_type) || has_free_variables(collection_type)) && return nothing
    first_signature = Tuple{collection_type}
    first_step = iterate_step(steps, inferred, first_signature)
    isnothing(first_step) && return nothing
    step_state = fieldtype(first_step, 2)
    next_signature = Tuple{collection_type, step_state}
    next_step = iterate_step(steps, inferred, next_signature)
    next_step == first_step || return nothing
    element = fieldtype(first_step, 1)
    element === Any ? nothing : element
end

# The (element, state) tuple type an `iterate` call infers when the call does not end the loop
function computed_iterate_step(inferred, signature)
    stepped = cached_return_type(inferred, iterate, signature)
    narrowed = typeintersect(stepped, Tuple{Any,Any})
    is_pair = narrowed isa DataType && fieldcount(narrowed) == 2
    is_pair && return narrowed
    nothing
end

# One signature's step, kept for the rest of the run that owns `steps`
function iterate_step(steps, inferred, signature)
    asked, held = held_answer(steps, signature)
    asked && return held
    step = computed_iterate_step(inferred, signature)
    kept_answer!(steps, signature, step)
end

# The type of the value at a position of a destructured tuple, beside the tuple's undeclared calls
function tuple_element(state, @nospecialize(destructured), position)
    outcome = resolved(state, destructured)
    typed = typed_part(outcome)
    is_tuple = typed isa DataType && typed <: Tuple && isconcretetype(typed)
    element = is_tuple && position <= fieldcount(typed) ? fieldtype(typed, position) : nothing
    merged_outcome(element, undeclared_calls(outcome))
end

# Run the one step this deferred value holds; the receiver step rebuilds the scope frozen at the binding
step_value(state, step::ReceiverStep) = receiver_type(state, step.names, step.node)

function step_value(state, step::IteratedStep)
    iterated_element(state, step.source)
end

function step_value(state, step::TupleStep)
    tuple_element(state, step.source, step.position)
end

# Each join or `try` write nests a step, so nested steps unwind on a stack and a long chain cannot overflow
function step_value(state, step::BranchStep)
    joined = nothing
    seen = Base.IdSet{Deferred}()
    pending = reverse(step.options)
    while !isempty(pending)
        option = pop!(pending)
        if option isa Deferred && option.step isa BranchStep && isnothing(option.result)
            option in seen && continue
            push!(seen, option)
            append!(pending, reverse(option.step.options))
            continue
        end
        joined = joined_outcome(joined, resolved(state, option))
    end
    joined
end

# The type an assignment or loop binds from an expression: an alias shares its entry; a call, index or chain defers
function value_source(state, scope, node)
    if node.val isa Symbol
        key = type_key(state, node)
        return get(scope, key, nothing)
    end
    kind = JS.kind(node)
    kind == K"cmdstring" && return Cmd
    (kind == K"call" || kind == K"ref" || kind == K".") || return nothing
    frozen = copy(scope)
    Deferred(ReceiverStep{Deferred}(frozen, node))
end
