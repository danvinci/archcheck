# The method zoom of the call graph: the methods each call can land on. The name graph merges every method of a
# function into one node; this one keeps them apart.

"""What the walk's inference proved about one call a walked method writes, merged over its instances and its method's
declared signature, so a bit holds for every argument the method accepts."""
struct CallFact
    file::Symbol            # file the call's line sits in, as the code records it; empty when it records none
    line::Int               # source line of the call; 0 when the code records none
    callee::Symbol          # name of the function or type called; empty when the callee's type names neither
    via::Symbol             # :call, :apply for a splatted call, :kwcall for a call with keywords
    is_used::Bool           # some instance reads the call's value
    is_failing::Bool        # at every instance no method matches any argument type inference allows there
    failing::String         # the call signatures no method matches, `;`-joined; empty when a method matches
    is_stub::Bool           # the called function has no method at all
    is_forward::Bool        # keywords passed through a splat whose names inference does not know
    is_effect_free::Bool    # writes no state
    is_terminating::Bool    # terminates
    is_nothrow::Bool        # cannot throw
    is_consistent::Bool     # equal arguments give an equal result
    is_generated::Bool      # a method the call matches is `@generated`
    is_value::Bool          # returns, and returns a value other than `nothing`
    returns::String         # the least printed return type across walked instances; empty unless it drops a pure value
end

"""Calls between methods. An edge joins a caller to a method a call can land on: the one inference resolved, or, for
a call left to runtime dispatch, each package method the call's inferred types match."""
struct MethodGraph
    edges::Dict{Method,Set{Method}}         # caller -> methods its calls can land on; every walked method is a key
    calls::Dict{Method,Vector{CallFact}}    # caller -> what the walk's inference proved about each call it writes
    typed::Dict{Method,Vector{Core.CodeInfo}}   # caller -> the code inference typed at each instance walked, unoptimized
end

# Runtime-dispatched landings depend on signature alone, so one graph caches each signature and closure pair once
struct CallLandings{M<:AbstractSet,P<:AbstractVector,C<:AbstractDict,K<:AbstractDict,N<:AbstractDict}
    module_set::Set{Module}   # modules whose methods expand and whose methods a dispatched call can land on
    held::M                   # static package methods an unknown callee can land on
    prefixes::P               # signatures of held methods' functions, each open after its function slot
    by_call::C                # call signature -> written method and specialization of each static landing
    by_closure::K             # (call signature, closure type) -> matched (written method, specialization) pairs
    no_method::N              # callee type -> whether that function has no methods at all
    global_closures::P        # package-owned closure types held in live module globals
end

function CallLandings(modules, values, defined)
    module_set = Set{Module}(modules)
    held_values = Set{Symbol}(values)
    for mod in modules, name in names(mod)
        name === nameof(mod) || push!(held_values, name)
    end
    held = Base.IdSet{Method}()
    for method in defined
        method.module in module_set || continue
        is_held(method, held_values) && push!(held, method)
    end
    prefixes = held_signatures(held)
    by_call = IdDict{Any,Vector{Tuple{Method,Core.MethodInstance}}}()
    by_closure = Dict{Tuple{DataType,Type},Vector{Tuple{Method,Core.MethodInstance}}}()
    no_method = IdDict{Any,Bool}()
    global_closures = collect_global_closures(modules, module_set)
    CallLandings(module_set, held, prefixes, by_call, by_closure, no_method, global_closures)
end

# Per-walk Rapid Type Analysis state: discovered closure types joined incrementally with unknown-callee sites
struct RtaState{S<:AbstractSet}
    instantiated::S                             # package-owned closure types discovered in this walk
    unknown_sites::Set{Tuple{Method,DataType}}  # (caller, call) unknown-callee sites recorded so far
end

"""The calls between methods reached from `entries`, each a `Core.MethodInstance` or a `(function, argument types)`
pair. Only methods `modules` define expand; `defined` lists them, and `values` names an unknown callee's functions."""
function method_graph(@nospecialize(entries), modules, values, defined)
    landings = CallLandings(modules, values, defined)
    instances = entry_instances(entries)
    previous = walk_methods(instances, landings)
    # unbounded: each walk fills inference's cache until edges and call facts repeat
    while true
        current = walk_methods(instances, landings)
        current.edges == previous.edges && current.calls == previous.calls && return current
        previous = current
    end
end

# The first instance a walk meets decides what later ones add, so entries walk in the order of their printed signatures
function entry_instances(@nospecialize(entries))
    instances = Core.MethodInstance[entry_instance(entry) for entry in entries]
    signatures = String[type_text(instance.specTypes) for instance in instances]
    instances[sortperm(signatures)]
end

function walk_methods(instances::Vector{Core.MethodInstance}, landings::CallLandings)
    edges = Dict{Method,Set{Method}}()
    typed = Dict{Method,Vector{Core.CodeInfo}}()
    pending = copy(instances)
    walked = Dict{Method,Any}()   # method -> the signature its walks cover
    # A walk only widens what it covers, so a specialization met once stays covered
    met = Base.IdSet{Core.MethodInstance}()
    recorded = Tuple{Core.MethodInstance,Vector{CallFact}}[]
    callees = IdDict{Core.MethodInstance,Vector{Core.MethodInstance}}()
    caused = IdDict{Core.MethodInstance,Core.MethodInstance}()
    rta = RtaState(Set{Type}(landings.global_closures), Set{Tuple{Method,DataType}}())
    # A resolved call is an edge on the inference frame, including one the optimized code drops
    interp = inference_interpreter()
    while !isempty(pending)
        reached = pop!(pending)
        reached in met && continue
        push!(met, reached)
        instance = covering_instance(walked, reached)
        isnothing(instance) && continue
        expansion = expand_instance!(edges, typed, pending, instance, landings, rta, interp)
        expansion.has_frame || continue
        walked[instance.def] = instance.specTypes
        caused[reached] = instance
        push!(recorded, (instance, expansion.facts))
        callees[instance] = expansion.targets
    end
    calls = merge_reached_calls(instances, recorded, caused, callees)
    merge_declared_calls!(calls, walked, landings.no_method, interp)
    MethodGraph(edges, calls, typed)
end

# Infers declared signatures for facts alone so narrow-walk bits hold across every argument the method accepts
function merge_declared_calls!(calls, walked, no_method_cache, interp)
    for (method, covered) in walked
        is_kwcall_method(method) && continue
        declared = declared_instance(method)
        declared.specTypes <: covered && continue
        caller = written_method(method)
        known = get(calls, caller, nothing)
        isnothing(known) && continue
        frame = inference_frame(declared, interp)
        if isnothing(frame)
            for index in eachindex(known)
                known[index] = merged_fact(known[index], veto_fact(known[index]))
            end
            continue
        end
        widest = CallFact[]
        record_calls!(widest, frame, no_method_cache)
        for fact in widest
            index = site_index(known, fact)
            isnothing(index) && continue
            known[index] = merged_fact(known[index], fact)
        end
    end
    calls
end

# Each held method's function as the signature up to its function slot, open after it
function held_signatures(held)
    # Types with free variables share hash buckets, so compare prefixes by identity
    found = Base.IdSet{Type}()
    for method in held
        prefix = callee_prefix(method)
        push!(found, prefix)
    end
    collect(Type, found)
end

# Static unknown-callee landings keep value-referenced functions, constructors and callable structs; closures use RTA
function is_held(method::Method, values)
    is_keyword_body(method) && return false
    written = written_method(method)
    slot = first(split_signature(written.sig))
    slot isa Type || return true
    held = type_object_held(slot)
    body = declared_datatype(isnothing(held) ? slot : held)
    if !isnothing(held)
        name = isnothing(body) ? written.name : nameof(body)
        return name in values
    end
    isnothing(body) && return true
    is_generated_function_type(body) && return false
    body <: Function || return true
    is_generated_name(nameof(body)) || return true
    written.name in values
end

# Whether `type` is a package-owned generated closure or local function type (excluding internal keyword bodies)
function is_owned_closure_type(@nospecialize(type), module_set)
    is_owned_function_type(type, module_set) || return false
    body = declared_datatype(type)::DataType
    is_generated_function_type(body) || return false
    !has_keyword_body_tag(nameof(body))
end

const GLOBAL_SKIP_TYPES = Union{Number,AbstractChar,AbstractString,Module,Type,Symbol,Task,Ptr,Nothing,Missing,Enum,
                                Method,Core.CodeInfo,Core.MethodInstance,Core.CodeInstance}

function push_global_children!(pending, @nospecialize(value::Union{Array,GenericMemory}))
    element = eltype(value)
    element <: GLOBAL_SKIP_TYPES && return
    is_bits = isbitstype(element)
    for index in eachindex(value)
        isassigned(value, index) || continue
        push!(pending, value[index])
        is_bits && break
    end
end

function push_global_children!(pending, @nospecialize(value))
    isstructtype(typeof(value)) || return
    for index in 1:nfields(value)
        isdefined(value, index) || continue
        push!(pending, getfield(value, index))
    end
end

function collect_global_closures(modules, module_set::Set{Module})
    found = Base.IdSet{Type}()
    visited = Base.IdSet{Any}()
    pending = Any[]
    for mod in modules, name in names(mod; all = true, imported = false)
        (is_generated_name(name) || name === nameof(mod)) && continue
        isdefined(mod, name) || continue
        binding_owner(mod, name) === mod || continue
        push!(pending, getglobal(mod, name))
    end
    while !isempty(pending)   # bounded: visited deduplicates every non-isbits object and isbits types are finite DAGs
        value = pop!(pending)
        value isa GLOBAL_SKIP_TYPES && continue
        kind = typeof(value)
        value isa Function && is_owned_closure_type(kind, module_set) && push!(found, kind)
        if !isbitstype(kind)
            value in visited && continue
            push!(visited, value)
        end
        push_global_children!(pending, value)
    end
    collect(Type, found)
end

# Extracts owned closure types appearing as instantiated values in `type` (skipping `Type{...}` objects)
function collect_type_closures!(found, @nospecialize(type), module_set::Set{Module})
    (type isa Type && type !== Union{} && isnothing(type_object_held(type))) || return
    if type isa Union
        for member in union_members(type)
            collect_type_closures!(found, member, module_set)
        end
        return
    end
    is_owned_closure_type(type, module_set) && push!(found, type)
    body = declared_datatype(type)
    isnothing(body) && return
    for raw in body.parameters
        param = raw isa Core.TypeofVararg && isdefined(raw, :T) ? raw.T : raw
        param isa Type || continue
        closed = has_free_variables(param) ? under_clauses_of(param, type) : param
        collect_type_closures!(found, closed, module_set)
    end
end

# Fallback when `:new` / `:splatnew` inferred as `Any`: read the constructed type off its first operand
function constructed_closure_type(code, @nospecialize(stmt))
    expr = stmt isa Expr && stmt.head === :(=) ? stmt.args[2] : stmt
    expr isa Expr && (expr.head === :new || expr.head === :splatnew) && !isempty(expr.args) || return nothing
    held = held_type(code, first(expr.args))
    raw = type_object_held(held)
    isnothing(raw) && return nothing
    has_free_variables(raw) ? under_clauses_of(raw, held) : raw
end

function collect_literal_closures!(found, @nospecialize(stmt::Function), module_set::Set{Module})
    closure = typeof(stmt)
    is_owned_closure_type(closure, module_set) && push!(found, closure)
end
collect_literal_closures!(found, stmt::QuoteNode, module_set::Set{Module}) =
    collect_literal_closures!(found, stmt.value, module_set)
collect_literal_closures!(found, stmt::Core.ReturnNode, module_set::Set{Module}) =
    isdefined(stmt, :val) && collect_literal_closures!(found, stmt.val, module_set)
collect_literal_closures!(_found, @nospecialize(_stmt), _module_set::Set{Module}) = nothing
function collect_literal_closures!(found, stmt::Expr, module_set::Set{Module})
    for arg in stmt.args
        collect_literal_closures!(found, arg, module_set)
    end
end

function record_frame_closures!(edges, pending, frame, instance::Core.MethodInstance, landings::CallLandings,
                                rta::RtaState)
    module_set = landings.module_set
    found = Type[]
    collect_type_closures!(found, instance.specTypes, module_set)
    code = frame.src
    types = code.ssavaluetypes
    if types isa Vector
        for (position, held) in pairs(types)
            widened = widened_lattice_type(held)
            (isnothing(widened) || widened === Union{}) && continue
            stmt = code.code[position]
            target = widened === Any ? constructed_closure_type(code, stmt) : widened
            isnothing(target) || collect_type_closures!(found, target, module_set)
            collect_literal_closures!(found, stmt, module_set)
        end
    end
    for closure in found
        record_instantiated_closure!(edges, pending, closure, landings, rta)
    end
end

function add_targets!(edges, pending, caller::Method, targets, module_set)
    for (callee, target) in targets
        add_edge!(edges, caller, callee)
        enqueue_target!(pending, target, module_set)
    end
end

function record_instantiated_closure!(edges, pending, @nospecialize(closure), landings::CallLandings, rta::RtaState)
    closure in rta.instantiated && return
    push!(rta.instantiated, closure)
    for (caller, call) in rta.unknown_sites
        targets = closure_targets!(landings, call, closure)
        add_targets!(edges, pending, caller, targets, landings.module_set)
    end
end

function record_unknown_site!(edges, pending, caller::Method, call::DataType, landings::CallLandings, rta::RtaState)
    site = (caller, call)
    site in rta.unknown_sites && return
    push!(rta.unknown_sites, site)
    for closure in rta.instantiated
        targets = closure_targets!(landings, call, closure)
        add_targets!(edges, pending, caller, targets, landings.module_set)
    end
end

callee_tuple(@nospecialize(func), is_kw::Bool) =
    is_kw ? Tuple{typeof(Core.kwcall),Any,func,Vararg{Any}} : Tuple{func,Vararg{Any}}

function match_targets(matches)
    Tuple{Method,Core.MethodInstance}[(written_method(match.method), specialize_match(match)) for match in matches]
end

function closure_targets!(landings::CallLandings, call::DataType, @nospecialize(closure))
    key = (call, closure)
    cached = get(landings.by_closure, key, nothing)
    isnothing(cached) || return cached
    prefix = callee_tuple(closure, is_kwcall_signature(call))
    narrowed = typeintersect(call, prefix)
    matches = narrowed === Union{} ? Core.MethodMatch[] : known_matches(narrowed, landings.module_set)
    landings.by_closure[key] = match_targets(matches)
end

function callee_prefix(method::Method)
    parameters = signature_types(method.sig)
    is_kw = is_kwcall_method(method)
    func = is_kw ? parameters[3] : parameters[1]
    prefix = callee_tuple(func, is_kw)
    has_free_variables(func) || return prefix
    under_clauses_of(prefix, method.sig)
end

# A method reached outside the signature its walks cover is walked again at the join of both. Each join climbs the
# type lattice, so argument types inference nests across walks stop at a signature covering every nesting.
function covering_instance(walked, reached::Core.MethodInstance)
    method = reached.def
    haskey(walked, method) || return reached
    covered = walked[method]
    reached.specTypes <: covered && return nothing
    joined = typejoin(covered, reached.specTypes)
    instance_at(method, joined)
end

function entry_instance(@nospecialize(entry))
    entry isa Core.MethodInstance && return entry
    if !(entry isa Tuple) || length(entry) != 2
        throw(ArgumentError("an entry is a method instance or a function and its argument types"))
    end
    func = entry[1]
    argtypes = entry[2]
    instance = method_instance_at(func, argtypes)
    isnothing(instance) && throw(ArgumentError("no method instance matches the entry"))
    instance
end

# One expansion of an instance. A keyword wrapper carries its body's edges and no facts of its own.
struct InstanceExpansion
    has_frame::Bool                           # inference produced a frame
    facts::Vector{CallFact}                   # call facts read from that frame
    targets::Vector{Core.MethodInstance}      # instances the frame's edges name
end

function without_frame()
    InstanceExpansion(false, CallFact[], Core.MethodInstance[])
end

function expand_instance!(edges, typed, pending, instance, landings::CallLandings, rta::RtaState, interp)
    module_set = landings.module_set
    frame = inference_frame(instance, interp)
    isnothing(frame) && return without_frame()
    record_frame_closures!(edges, pending, frame, instance, landings, rta)
    targets = called_instances(frame)
    if is_kwcall_method(instance.def)
        body = keyword_body_from(frame)
        isnothing(body) && return without_frame()
        push!(pending, body)
        return InstanceExpansion(true, CallFact[], targets)
    end
    caller = written_method(instance.def)
    get!(edges, caller, Set{Method}())
    facts = CallFact[]
    record_calls!(facts, frame, landings.no_method)
    # The optimizer rewrites `frame.src` in place (`ir_to_codeinf!`, Compiler/src/optimize.jl)
    unoptimized = copy(frame.src)
    kept = get!(Vector{Core.CodeInfo}, typed, caller)
    push!(kept, unoptimized)
    code = optimized_code(frame, interp)
    record_resolved!(edges, pending, frame, caller, module_set)
    isnothing(code) || record_dispatched!(edges, pending, code, instance, caller, landings, rta)
    InstanceExpansion(true, facts, targets)
end

function called_instances(frame)
    found = Core.MethodInstance[]
    for edge in frame.edges
        target = called_instance(edge)
        isnothing(target) || push!(found, target)
    end
    found
end

# Merges call facts across instances reachable through resolved calls, sorted canonically per method
function merge_reached_calls(entries, recorded, caused, callees)
    counted = reached_expansions(entries, caused, callees)
    calls = Dict{Method,Vector{CallFact}}()
    for (instance, facts) in recorded
        instance in counted || continue
        is_kwcall_method(instance.def) && continue
        caller = written_method(instance.def)
        dest = get!(Vector{CallFact}, calls, caller)
        for fact in facts
            merge_fact!(dest, fact)
        end
    end
    for facts in values(calls)
        sort!(facts; by = fact -> (fact.file, fact.line, fact.callee, fact.via))
    end
    calls
end

function reached_expansions(entries, caused, callees)
    counted = Base.IdSet{Core.MethodInstance}()
    seen = Base.IdSet{Core.MethodInstance}()
    pending = Core.MethodInstance[]
    for entry in entries
        push!(pending, entry)
    end
    while !isempty(pending)
        reached = pop!(pending)
        reached in seen && continue
        push!(seen, reached)
        expansion = get(caused, reached, nothing)
        isnothing(expansion) && continue
        expansion in counted && continue
        push!(counted, expansion)
        targets = callees[expansion]
        for target in targets
            push!(pending, target)
        end
    end
    counted
end

# Every call the frame's code writes, read before the optimizer rewrites the statements it describes
function record_calls!(facts, frame, no_method_cache)
    for position in eachindex(frame.src.code)
        summary = dispatch_summary(frame, position)
        summary.kind == DISPATCH_NONE && continue
        is_matched = summary.kind == DISPATCH_MATCHED
        fact = is_matched ? call_fact(frame, position, summary, no_method_cache) :
                            unknown_fact(frame, position, summary.kind)
        isnothing(fact) && continue
        merge_fact!(facts, fact)
        # A splat with a member left unknown adds a veto beside what its other members proved
        is_matched && summary.has_unknown_apply || continue
        merge_fact!(facts, veto_fact(fact))
    end
end

# A call inference left unknown gets a fact that vetoes a failure and a dropped value instead of agreeing by absence
function unknown_fact(frame, position, kind::DispatchKind)
    code = frame.src
    statement = code.code[position]
    named = kind == DISPATCH_UNKNOWN_APPLY ? applied_callee(code, statement) : named_callee(code, statement)
    isnothing(named) && return nothing
    callee = named[1]
    via = named[2]
    file, line = statement_location(code.debuginfo, frame.linfo, position)
    is_used = is_read(frame, position)
    veto_fact(file, line, callee, via, is_used)
end

# A call stored to a local is one statement, and the call sits on the right of `=`.
function call_expression(statement::Expr)
    statement.head === :call && return statement
    statement.head === :(=) || return nothing
    stored = statement.args[2]
    stored isa Expr || return nothing
    stored.head === :call || return nothing
    stored
end

call_expression(@nospecialize(::Any)) = nothing

# A stored value sits in a slot, which `ssavalue_uses` does not track, so only a bare call can go unread.
function is_read(frame, position)
    statement = frame.src.code[position]
    is_bare_call = statement isa Expr && statement.head === :call
    !is_bare_call || !isempty(frame.ssavalue_uses[position])
end

# The splatted call is `_apply_iterate(iterate, f, spreads...)`, so the callee is the third argument
function applied_callee(code, statement::Expr)
    call = call_expression(statement)
    isnothing(call) && return nothing
    args = call.args
    length(args) < 3 && return nothing
    head = held_type(code, first(args))
    head === typeof(Core._apply_iterate) || return nothing
    func = held_type(code, args[3])
    isnothing(func) && return nothing
    name = callee_slot_name(func)
    name === Symbol("") && return nothing
    (name, :apply)
end

applied_callee(_code, @nospecialize(::Any)) = nothing

function named_callee(code, @nospecialize(statement))
    call = call_expression(statement)
    isnothing(call) && return nothing
    args = call.args
    isempty(args) && return nothing
    head = first(args)
    held = held_type(code, head)
    isnothing(held) && return nothing
    is_builtin_type(held) && return nothing
    if held === typeof(Core.kwcall)
        length(args) < 3 && return nothing
        func = held_type(code, args[3])
        isnothing(func) && return nothing
        name = callee_slot_name(func)
        name === Symbol("") && return nothing
        return (name, :kwcall)
    end
    name = callee_slot_name(held)
    name === Symbol("") && return nothing
    (name, :call)
end

# The type inference holds for an operand; a constant type gives its `Type{T}`, which names the type a call constructs
function held_type(code, arg::Core.SSAValue)
    types = code.ssavaluetypes
    types isa Vector || return nothing
    widened_lattice_type(types[arg.id])
end

function held_type(code, arg::Core.SlotNumber)
    widened_lattice_type(code.slottypes[arg.id])
end

function held_type(_code, arg::GlobalRef)
    isdefined(arg.mod, arg.name) && isconst(arg.mod, arg.name) || return nothing
    value = getfield(arg.mod, arg.name)
    Core.Typeof(value)
end

held_type(_code, @nospecialize(::Any)) = nothing

function is_builtin_type(@nospecialize(held))
    held isa DataType || return false
    held <: Core.Builtin
end

function veto_fact(file, line, callee, via, is_used)
    CallFact(file, line, callee, via, is_used, false, "", false, false, false, false, false, false, false, false, "")
end

veto_fact(fact::CallFact) = veto_fact(fact.file, fact.line, fact.callee, fact.via, fact.is_used)

# Inference types a call it proved unreachable `Union{}`, which lists no argument types, so it yields no fact
function call_fact(frame, position, summary::DispatchSummary, no_method_cache)
    signature = dispatch_first_signature(frame, position)
    parameters = signature_types(signature)
    isempty(parameters) && return nothing
    is_keyword = length(parameters) >= 3 && parameters[1] === typeof(Core.kwcall)
    called = is_keyword ? parameters[3] : parameters[1]
    route = summary.is_apply ? :apply : :call
    via = is_keyword ? :kwcall : route
    file, line = statement_location(frame.src.debuginfo, frame.linfo, position)
    is_used = is_read(frame, position)
    failing = summary.is_unmatched ? dispatch_failing_text(frame, position) : ""
    is_stub = summary.is_unmatched && has_no_method(no_method_cache, called)
    is_forward = is_keyword && !has_known_names(parameters[2])
    effects = summary.effects
    returned = dispatch_returned_type(frame, position)
    is_value = returned !== Nothing && returned !== Union{}
    is_dropped = !is_used && effects.is_effect_free
    returns = is_dropped ? type_text(returned) : ""
    callee = callee_slot_name(called)
    CallFact(file, line, callee, via, is_used, summary.is_unmatched, failing, is_stub, is_forward,
             effects.is_effect_free, effects.is_terminating, effects.is_nothrow, effects.is_consistent,
             summary.is_generated, is_value, returns)
end

function has_no_method(cache, @nospecialize(called))
    cached = get(cache, called, nothing)
    isnothing(cached) || return cached
    func = function_instance(called)
    cache[called] = !isnothing(func) && isempty(methods(func))
end

function has_known_names(@nospecialize(keywords))
    keywords isa DataType || return false
    keywords <: NamedTuple || return false
    first(keywords.parameters) isa Tuple
end

# The name a callee slot's type gives the call: a function's, a callable object type's, or a constructed type's
function callee_slot_name(@nospecialize(called))
    func = function_instance(called)
    isnothing(func) || return nameof(func)
    held = type_object_held(called)
    if isnothing(held)
        called isa DataType || return Symbol("")
        return nameof(called)
    end
    body = declared_datatype(held)
    isnothing(body) && return Symbol("")
    nameof(body)
end

# One fact per site, callee and route: two calls of one callee on one line, or one call at two instances, merge.
function merge_fact!(facts, fact::CallFact)
    index = site_index(facts, fact)
    isnothing(index) && return push!(facts, fact)
    facts[index] = merged_fact(facts[index], fact)
    facts
end

function site_index(facts, fact::CallFact)
    site = (fact.file, fact.line, fact.callee, fact.via)
    findfirst(known -> (known.file, known.line, known.callee, known.via) == site, facts)
end

function merged_fact(known::CallFact, fact::CallFact)
    is_failing = known.is_failing && fact.is_failing
    failing = is_failing ? min(known.failing, fact.failing) : ""
    is_value = known.is_value && fact.is_value
    returns = is_value ? min(known.returns, fact.returns) : ""
    CallFact(known.file, known.line, known.callee, known.via,
             known.is_used || fact.is_used,
             is_failing, failing,
             known.is_stub && fact.is_stub,
             known.is_forward && fact.is_forward,
             known.is_effect_free && fact.is_effect_free,
             known.is_terminating && fact.is_terminating,
             known.is_nothrow && fact.is_nothrow,
             known.is_consistent && fact.is_consistent,
             known.is_generated || fact.is_generated,
             is_value, returns)
end

"""A call fact's effect bits as inference prints them: `+` holds, `!` fails, for consistent, effect-free, nothrow and
terminates."""
function effects_text(fact::CallFact)
    marks = ((fact.is_consistent, "c"), (fact.is_effect_free, "e"), (fact.is_nothrow, "n"), (fact.is_terminating, "t"))
    parts = String[]
    for (holds, letter) in marks
        sign = holds ? "+" : "!"
        push!(parts, sign * letter)
    end
    join(parts, ",")
end

function keyword_body_from(frame)
    for edge in frame.edges
        target = called_instance(edge)
        isnothing(target) && continue
        is_keyword_body(target.def) && return target
    end
    nothing
end

function record_resolved!(edges, pending, frame, caller, module_set)
    for edge in frame.edges
        target = called_instance(edge)
        isnothing(target) && continue
        callee = written_method(target.def)
        if callee === caller && is_keyword_body(target.def)
            enqueue_target!(pending, target, module_set)
            continue
        end
        add_edge!(edges, caller, callee)
        enqueue_target!(pending, target, module_set)
        record_passed!(edges, pending, caller, target, module_set)
    end
end

# A runtime-dispatched call adds edges to matching static landings and records unknown-callee sites for RTA
function record_dispatched!(edges, pending, code, instance, caller, landings::CallLandings, rta::RtaState)
    module_set = landings.module_set
    sptypes = static_parameter_types(instance)
    for (position, stmt) in pairs(code.code)
        stmt isa Expr || continue
        stmt.head === :call || continue
        is_inlined_package_call(code, position, module_set) && continue
        call = dispatch_signature(code, sptypes, stmt.args)
        isnothing(call) && continue
        targets = landing_targets!(landings, call)
        add_targets!(edges, pending, caller, targets, module_set)
        callee = called_function(call)
        is_unknown_fn = !is_known_callee(callee) && !(callee <: Type)
        is_unknown_fn && record_unknown_site!(edges, pending, caller, call, landings, rta)
    end
end

# The written method and the specialization of each package method `call` lands on.
function landing_targets!(landings::CallLandings, call)
    cached = get(landings.by_call, call, nothing)
    isnothing(cached) || return cached
    matches = package_matches(call, landings)
    landings.by_call[call] = match_targets(matches)
end

# The optimizer copies an inlined method's calls into its caller. A package method keeps its own: the walk reaches it
# through the caller's resolved edge, at the types the copy holds.
function is_inlined_package_call(code, position, module_set)
    inlined = inlined_instance(code.debuginfo, position)
    isnothing(inlined) && return false
    method = inlined.def
    method isa Method || return false
    method.module in module_set
end

# The callee and argument types inference holds at a call. Nothing for a builtin, an unreachable call, or an argument
# outside the position `widened_argument_type` reads.
function dispatch_signature(code, sptypes, args)
    types = Any[]
    for arg in args
        widened = widened_argument_type(code, sptypes, arg)
        isnothing(widened) && return nothing
        widened === Union{} && return nothing
        push!(types, widened)
    end
    callee = first(types)
    callee === typeof(Core._apply_iterate) && return spread_signature(code, sptypes, args, types)
    callee <: Core.Builtin && return nothing
    Tuple{types...}
end

# A splatted call runs through `_apply_iterate(iterate, f, spreads...)`, which calls `f` on the spreads' members in
# order. A spread of known length adds its member types; the first of unknown length leaves the rest open.
function spread_signature(code, sptypes, args, types)
    flattened = Any[types[3]]
    for index in 4:length(args)
        members = spread_members(code, sptypes, args[index], types[index])
        if isnothing(members)
            push!(flattened, Vararg{Any})
            break
        end
        append!(flattened, members)
    end
    Tuple{flattened...}
end

# The member types of a spread of known length: a tuple, or a `Core.svec` the code builds, as a keyword call's
# arguments are. Nothing for any other spread.
function spread_members(code, sptypes, arg, @nospecialize(spread))
    if spread isa DataType && spread <: Tuple
        parameters = spread.parameters
        is_open = !isempty(parameters) && is_vararg_type(last(parameters))
        is_open && return nothing
        return collect(Any, parameters)
    end
    spread === Core.SimpleVector || return nothing
    built_members(code, sptypes, arg)
end

# The argument types of the `Core.svec` call whose result `arg` names.
function built_members(code, sptypes, arg::Core.SSAValue)
    built = code.code[arg.id]
    built isa Expr || return nothing
    built.head === :call || return nothing
    builder = widened_argument_type(code, sptypes, first(built.args))
    isnothing(builder) && return nothing
    builder === typeof(Core.svec) || return nothing
    members = Any[]
    for member in built.args[2:end]
        member_type = widened_argument_type(code, sptypes, member)
        isnothing(member_type) && return nothing
        push!(members, member_type)
    end
    members
end

built_members(_code, _sptypes, @nospecialize(::Any)) = nothing

# The function a call calls: a keyword call holds it in its third slot.
function called_function(call)
    head = fieldtype(call, 1)
    head === typeof(Core.kwcall) || return head
    fieldtype(call, 3)
end

function is_known_callee(@nospecialize(callee))
    isnothing(type_object_held(callee)) || return true
    isconcretetype(callee) && !(callee <: Type)
end

# Package methods matching `call`: direct lookup for known callees, static held prefixes for unknown callees
function package_matches(call, landings::CallLandings)
    callee = called_function(call)
    is_known_callee(callee) && return known_matches(call, landings.module_set)
    held_matches(call, landings)
end

function known_matches(call, module_set)
    matches = matching_methods(call)
    kept = Core.MethodMatch[]
    for match in matches
        written = written_method(match.method)
        written.module in module_set || continue
        push!(kept, match)
    end
    kept
end

# Each held signature the call's types admit, matched against that function's own methods, kept to held methods
function held_matches(call, landings::CallLandings)
    kept = Core.MethodMatch[]
    for prefix in landings.prefixes
        narrowed = typeintersect(call, prefix)
        narrowed === Union{} && continue
        matches = matching_methods(narrowed)
        for match in matches
            match.method in landings.held || continue
            push!(kept, match)
        end
    end
    kept
end

called_instance(target::Core.CodeInstance) = target.def
called_instance(target::Core.MethodInstance) = target
called_instance(@nospecialize(::Any)) = nothing

function add_edge!(edges, caller, callee)
    callees = get!(edges, caller, Set{Method}())
    push!(callees, callee)
end

# A keyword sorter's edge to its own body is the fold onto the method the source wrote.
function add_folded_edge!(edges, caller_method::Method, callee_method::Method, module_set)
    caller = written_method(caller_method)
    callee = written_method(callee_method)
    caller.module in module_set || return
    callee.module in module_set || return
    is_body = callee === caller && is_keyword_body(callee_method)
    is_body && return
    add_edge!(edges, caller, callee)
end

"""Package calls recorded on `instances`' native code, joined onto `graph`'s edges. An added edge carries no call fact."""
function add_compiled_edges!(graph::MethodGraph, instances, modules)
    module_set = Set{Module}(modules)
    for instance in instances
        caller_method = instance.def
        caller_method isa Method || continue
        # A replaced method stays in the table, and the code on it is the definition a later one overwrote.
        is_latest(caller_method) || continue
        for callee_method in compiled_edge_methods(instance)
            is_latest(callee_method) || continue
            add_folded_edge!(graph.edges, caller_method, callee_method, module_set)
        end
    end
    graph
end

# Outside higher-order calls connect only specializations matching the passed callable's type
function record_passed!(edges, pending, caller, target, module_set)
    is_kwcall_method(target.def) && return
    target.def.module in module_set && return
    is_captured_variable_query(target.def) && return
    parameters = signature_types(target.specTypes)
    isempty(parameters) && return
    for index in eachindex(parameters)
        index == 1 && continue
        raw = parameters[index]
        argument = has_free_variables(raw) ? under_clauses_of(raw, target.specTypes) : raw
        connect_function_type!(edges, pending, caller, argument, module_set)
    end
end

# A closure family over its captures, as a specialization may hold it, names one function as each member does
function is_owned_function_type(@nospecialize(argument), module_set)
    body = declared_datatype(argument)
    isnothing(body) && return false
    isabstracttype(body) && return false
    body <: Function || return false
    parentmodule(body) in module_set
end

function connect_compiled!(edges, pending, caller, owned, @nospecialize(scope), module_set)
    connected = false
    for method in owned
        specs = Core.MethodInstance[spec for spec in method_instances(method) if spec.specTypes <: scope]
        isempty(specs) && continue
        connected = true
        connect_method!(edges, pending, caller, method, specs, module_set)
    end
    connected
end

function connect_declared!(edges, pending, caller, owned, @nospecialize(scope), module_set)
    for method in owned
        instance = instance_at(method, scope)
        instances = Core.MethodInstance[instance]
        connect_method!(edges, pending, caller, method, instances, module_set)
    end
end

function connect_function_type!(edges, pending, caller, @nospecialize(argument), module_set)
    is_owned_function_type(argument, module_set) || return
    scope = Tuple{argument, Vararg{Any}}
    owned = passed_methods(scope, module_set)
    connected = connect_compiled!(edges, pending, caller, owned, scope, module_set)
    connected && return
    connect_declared!(edges, pending, caller, owned, scope, module_set)
end

function passed_methods(@nospecialize(signature), module_set)
    matches = matching_methods(signature)
    found = Method[]
    for match in matches
        method = match.method
        method.module in module_set || continue
        push!(found, method)
    end
    found
end

function connect_method!(edges, pending, caller, method, instances, module_set)
    written = written_method(method)
    add_edge!(edges, caller, written)
    for instance in instances
        enqueue_target!(pending, instance, module_set)
    end
end

# A method at its declared signature: the widest specialization, so its calls cover every narrower one's.
declared_instance(method::Method) = instance_at(method, method.sig)

function enqueue_target!(pending, target, module_set)
    method = target.def
    if is_kwcall_method(method)
        home = written_method(method).module
        home in module_set || return
        push!(pending, target)
        return
    end
    method.module in module_set || return
    push!(pending, target)
end

is_kwcall_method(method::Method) = is_kwcall_signature(method.sig)

function written_method(method::Method)
    is_kwcall_method(method) && return written_from_kwcall(method)
    is_keyword_body(method) && return written_from_body(method)
    method
end

function written_from_kwcall(method::Method)
    parts = split_signature(method.sig)
    func = function_instance(parts[1])
    isnothing(func) && return method
    found = method_for(func, parts[2], method)
    isnothing(found) && return method
    found
end

function named_function_param(params, wanted)
    for index in eachindex(params)
        value = function_instance(params[index])
        isnothing(value) && continue
        nameof(value) === wanted || continue
        return (value, index)
    end
    nothing
end

function written_from_body(method::Method)
    wanted = Symbol(written_name(method.name))
    params = signature_types(method.sig)
    located = named_function_param(params, wanted)
    isnothing(located) && return method
    func, func_index = located
    positional = params[func_index + 1:end]
    found = method_for(func, positional, method)
    isnothing(found) && return method
    found
end

function function_instance(@nospecialize(type))
    type isa DataType || return nothing
    isdefined(type, :instance) || return nothing
    value = getfield(type, :instance)
    value isa Function || return nothing
    value
end

# Positional types read from a keyword method can hold the written method's type variables; wrap them again.
function method_for(func, positional, keyword_method::Method)
    open_types = Tuple{positional...}
    argtype = under_clauses_of(open_types, keyword_method.sig)
    hasmethod(func, argtype) || return nothing
    which(func, argtype)
end
