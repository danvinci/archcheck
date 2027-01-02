# Holder allowlist: the struct types whose fields may hold a listed type

"""Configured through `gate(...; checks)` with pairs of a type and the struct types allowed to hold it. A field of a concrete struct the package defines is a finding when its stored type holds the type and the struct is not listed. A stored type holds it when it is the type, a subtype or an instance of it, a type variable bounded by one, a union with such a member, a Vararg of one, or a datatype with such a parameter at any depth, so `Vector{T}` and `Dict{Symbol,Vector{T}}` hold `T`. A struct's own type variable that no field of it mentions holds nothing. A listed holder stands for every instance of its struct, and a struct is judged once, under its own name. A listed holder with no field holding the type is a stale allowance"""
struct HolderAllowlist <: Check
    allowed::Vector{Pair{Type,Vector{Core.TypeName}}}   # each held type -> the structs whose fields may hold it
    function HolderAllowlist(@nospecialize(pairs::Pair...))
        isempty(pairs) && throw(ArgumentError("HolderAllowlist needs one or more type => allowed holder pairs"))
        listed = Pair{Type,Vector{Core.TypeName}}[]
        for (held, holders) in pairs
            held isa Type || throw(ArgumentError("HolderAllowlist holds $held, which is no type"))
            names = Core.TypeName[holder_name(holder) for holder in holders]
            push!(listed, held => names)
        end
        new(listed)
    end
end

function holder_name(@nospecialize(holder))
    body = declared_datatype(holder)
    isnothing(body) && throw(ArgumentError("HolderAllowlist allows $holder, which names no struct"))
    body.name
end

kinds(::HolderAllowlist) = (:unlisted_holder => :advisory, :stale_allowance => :error)

# Whether `vars` holds this type variable by identity
function contains_typevar(vars, var)
    for seen in vars
        seen === var && return true
    end
    false
end

Base.@nospecializeinfer function holds_type(@nospecialize(stored), @nospecialize(held))
    stored isa TypeVar && return holds_type(stored.ub, held)
    stored isa Core.TypeofVararg && return holds_type(stored.T, held)
    if stored isa Union
        for member in union_members(stored)
            holds_type(member, held) && return true
        end
        return false
    end
    stored === Union{} && return false
    body = declared_datatype(stored)
    isnothing(body) && return false
    body <: held && return true
    declared = declared_datatype(body.name.wrapper)::DataType
    for parameter in body.parameters
        # A phantom variable the type itself declares types no value the field holds
        if parameter isa TypeVar && contains_typevar(declared.parameters, parameter)
            is_phantom_variable(declared, parameter) && continue
        end
        holds_type(parameter, held) && return true
    end
    false
end

function unlisted_holder_finding(owner::Symbol, name::Symbol, field::Symbol, @nospecialize(stored), @nospecialize(held),
                                 sites)
    file, line = site_of(sites, owner, name, ("", 0))
    symbol = string(name, ".", field)
    held_text = type_text(held)
    stored_text = type_text(stored)
    evidence = [:holds => held_text, :declared => stored_text]
    detail = "the field holds $held_text outside the structs allowed to"
    Finding(owner, :unlisted_holder, file, symbol, line, detail, evidence)
end

# An allowed holder cited at its struct's definition; a struct outside the package has no site there
function stale_holder_finding(holder::Core.TypeName, @nospecialize(held), sites)
    owner = module_key(holder.module)
    file, line = site_of(sites, owner, holder.name, ("", 0))
    symbol = string(holder.name)
    held_text = type_text(held)
    evidence = [:holds => held_text]
    detail = "$symbol is allowed to hold $held_text and no field of it does"
    Finding(owner, :stale_allowance, file, symbol, line, detail, evidence)
end

function check_holders(mods, @nospecialize(held), allowed::Vector{Core.TypeName}, sites,
                       structs::Dict{Module,Vector{DataType}})
    holding = Set{Core.TypeName}()
    findings = Finding[]
    for mod in mods
        owner = module_key(mod)
        for body in structs[mod]
            is_allowed = body.name in allowed
            name = nameof(body)
            # By position: a zip over `fieldnames` and `fieldtypes` compiles once per struct shape
            for position in 1:fieldcount(body)
                stored = fieldtype(body, position)
                holds_type(stored, held) || continue
                push!(holding, body.name)
                is_allowed && continue
                field = fieldname(body, position)
                finding = unlisted_holder_finding(owner, name, field, stored, held, sites)
                push!(findings, finding)
            end
        end
    end
    for holder in allowed
        holder in holding && continue
        stale = stale_holder_finding(holder, held, sites)
        push!(findings, stale)
    end
    findings
end

function run(check::HolderAllowlist, ctx)
    modules = package_modules(ctx)
    findings = Finding[]
    for (held, allowed) in check.allowed
        found = check_holders(modules, held, allowed, ctx.sites, ctx.structs)
        append!(findings, found)
    end
    findings
end
