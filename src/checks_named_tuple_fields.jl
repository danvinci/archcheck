# Named tuple fields: a concrete struct field whose declared type stores a NamedTuple leaves its record unnamed

"""Configured through `gate(...; checks)`. A field of a concrete struct the package defines is a finding when its declared type holds a `NamedTuple`, directly, as a `TypeVar` bounded by `NamedTuple`, as a member of a `Union`, inside a `Vararg`, or as an explicit type parameter of a container or struct (an unapplied parameter of another struct's own wrapper stays on that struct alone). `allowed` lists the (repo-relative path, struct name, field name) triples that store a `NamedTuple` on purpose; a triple naming no such field is a stale allowance, an error as `CallerAllowlist`'s is"""
struct NamedTupleFields{A<:NTuple{N,Tuple{String,Symbol,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, struct name, field name) triples that store a NamedTuple on purpose
end

NamedTupleFields(; allowed = ()) = NamedTupleFields(field_triples(allowed))

kinds(::NamedTupleFields) = (:named_tuple_field => :advisory, :stale_allowance => :error)

function contains_named_tuple(@nospecialize(stored::TypeVar), seen::Base.IdSet{Any})
    stored in seen && return false
    push!(seen, stored)
    contains_named_tuple(stored.ub, seen)
end

function contains_named_tuple(@nospecialize(stored::Core.TypeofVararg), seen::Base.IdSet{Any})
    stored in seen && return false
    push!(seen, stored)
    contains_named_tuple(stored.T, seen)
end

function contains_named_tuple(@nospecialize(stored::Union), seen::Base.IdSet{Any})
    stored in seen && return false
    push!(seen, stored)
    members = union_members(stored)
    any(member -> contains_named_tuple(member, seen), members)
end

function contains_named_tuple(@nospecialize(stored), seen::Base.IdSet{Any})
    stored === Union{} && return false
    stored in seen && return false
    push!(seen, stored)
    body = declared_datatype(stored)
    isnothing(body) && return false
    body <: NamedTuple && return true
    wrapper_vars = struct_typevars(body.name.wrapper)
    for parameter in body.parameters
        is_default = parameter isa TypeVar && any(var -> var === parameter, wrapper_vars)
        is_default && continue
        contains_named_tuple(parameter, seen) && return true
    end
    false
end

# One compiled run for every length of `allowed`
function run(@nospecialize(check::NamedTupleFields), ctx)
    allowed = collect(Tuple{String,Symbol,Symbol}, check.allowed)
    found = Finding[]
    detail = "the field stores a NamedTuple"
    for mod in package_modules(ctx)
        owner = module_key(mod)
        for (name, body) in own_structs(mod)
            file, line = site_of(ctx.sites, owner, name, ("", 0))
            # By position: a zip over `fieldnames` and `fieldtypes` compiles once per struct shape
            for position in 1:fieldcount(body)
                stored = fieldtype(body, position)
                contains_named_tuple(stored, Base.IdSet{Any}()) || continue
                field = fieldname(body, position)
                symbol = string(name, ".", field)
                evidence = [:declared => type_text(stored)]
                finding = Finding(owner, :named_tuple_field, file, symbol, line, detail, evidence)
                push!(found, finding)
            end
        end
    end
    stale_text(symbol) = symbol * " is allowed to store a NamedTuple and stores none"
    allowed_fields(found, allowed, ctx.index, ctx.root, stale_text)
end
