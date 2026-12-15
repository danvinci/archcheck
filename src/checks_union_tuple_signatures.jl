# Union tuple signatures: a tuple parameter compiles once per combination of the concrete types its slots admit

"""Configured through `gate(...; checks)`. A method's tuple parameter, keywords included, admits `max_combinations` or more combinations of concrete slot types, and no `@nospecialize` covers it: Julia specializes a tuple argument on every element's type, so each combination compiles the method again. A fixed-length tuple admits the product of its slots' concrete types, a `Union` slot one per member. A slot of an abstract type or of a parametric type without its parameters admits any number, and so does a `Vararg` of anything but one concrete type; both report `unbounded`. A `where` variable in a slot names one type per call and counts as one. A method the source writes no definition of, as a struct's default constructor, stays unjudged. `allowed` lists the (repo-relative path, definition name) pairs that take such a tuple on purpose; a pair taking none is a stale allowance, an error as `CallerAllowlist`'s is"""
struct UnionTupleSignatures{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    max_combinations::Int   # combinations of concrete slot types at which a tuple parameter is a finding
    allowed::A              # (repo-relative path, definition name) pairs allowed to take such a tuple on purpose
end

function UnionTupleSignatures(; max_combinations::Int = 8, allowed = ())
    if max_combinations < 2
        throw(ArgumentError("UnionTupleSignatures needs max_combinations of two or more, got $max_combinations"))
    end
    pairs = definition_pairs(allowed)
    UnionTupleSignatures(max_combinations, pairs)
end

kinds(::UnionTupleSignatures) = (:union_tuple_signature => :advisory, :stale_allowance => :error)

# How many concrete types a slot's declared type admits, `Inf` for an open one
slot_types(@nospecialize(slot::Union)) = sum(slot_types, union_members(slot))

# Every slot a `where` variable types holds that one type, so a longer tuple adds no combination
slot_types(@nospecialize(::TypeVar)) = 1.0

slot_types(@nospecialize(slot::Core.TypeofVararg)) = slot_types(slot.T) == 1 ? 1.0 : Inf

function slot_types(@nospecialize(slot::UnionAll))
    slot <: Tuple ? slot_types(declared_datatype(slot)) : Inf
end

function slot_types(@nospecialize(slot::DataType))
    isabstracttype(slot) && return Inf
    slot <: Tuple || return 1.0
    prod(slot_types, slot.parameters; init = 1.0)
end

slot_types(@nospecialize(_slot)) = 1.0

is_tuple_type(@nospecialize(member)) = member isa Type && member !== Union{} && member <: Tuple

# The combinations of concrete element types a parameter's tuple types admit; 0 for a parameter that takes no tuple
function tuple_combinations(@nospecialize(declared))
    bound = declared isa TypeVar ? declared.ub : declared
    tuples = filter(is_tuple_type, union_members(bound))
    sum(slot_types, tuples; init = 0.0)
end

# One tuple parameter at or past the bar
struct WideTuple
    parameter::Symbol       # the parameter's name
    declared::String        # its declared type, as evidence prints it
    combinations::Float64   # combinations of concrete slot types it admits; `Inf` when unbounded
end

# The wide tuple parameters of a written method, its keywords read off the body it runs as, each name once
function wide_tuples(method::Method, max_combinations::Int)
    found = WideTuple[]
    for lowered in lowered_methods(method)
        names = argument_names(lowered)
        hinted = unspecialized_names(lowered)
        parameters = signature_types(lowered.sig)
        for position in 2:length(parameters)
            combinations = tuple_combinations(parameters[position])
            combinations >= max_combinations || continue
            name = names[position]
            name in hinted && continue
            any(wide -> wide.parameter === name, found) && continue
            declared = position_type(lowered, position - 1)
            text = type_text(declared)
            wide = WideTuple(name, text, combinations)
            push!(found, wide)
        end
    end
    found
end

function wide_tuple_finding(method::Method, wide::WideTuple, recorded::RecordedPaths)
    file, line = method_site(method, recorded)
    owner = module_key(method.module)
    symbol = string(method.name)
    counted = isinf(wide.combinations) ? "unbounded" : string(BigInt(wide.combinations))
    evidence = [:parameter => string(wide.parameter), :type => wide.declared, :combinations => counted]
    detail = "the tuple parameter compiles the method once per combination of its slots' concrete types"
    Finding(owner, :union_tuple_signature, file, symbol, line, detail, evidence)
end

# One compiled run for every allowlist length
function run(@nospecialize(check::UnionTupleSignatures), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    check_union_tuple_signatures(ctx.index, ctx.root, ctx.defined, ctx.recorded, check.max_combinations, allowed)
end

function check_union_tuple_signatures(index::SourceIndex, root::Module, defined, recorded::RecordedPaths,
                                      max_combinations::Int, allowed::Vector{Tuple{String,Symbol}})
    findings = Finding[]
    seen = Set{Tuple{String,Int,Symbol,Symbol}}()
    for method in defined
        is_written_method(method) || continue
        for wide in wide_tuples(method, max_combinations)
            file, line = method_site(method, recorded)
            # A default argument adds a method at the same site with the same parameter
            site = (file, line, method.name, wide.parameter)
            site in seen && continue
            push!(seen, site)
            placed = method_form(index, recorded, method)
            isnothing(placed) && continue
            finding = wide_tuple_finding(method, wide, recorded)
            push!(findings, finding)
        end
    end
    stale_text(name) = string(name) * " is allowed to take a wide tuple parameter and takes none"
    filter_allowed_definitions(index, root, findings, allowed, stale_text)
end
