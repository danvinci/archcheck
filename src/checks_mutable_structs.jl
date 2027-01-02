# Mutable structs: a concrete struct whose instances change after construction, declared mutable or holding a cell

# The types whose one job is to hold a single value that code replaces in place
const REFERENCE_CELLS = (Base.RefValue, Threads.Atomic, Core.Box)

"""Configured through `gate(...; checks)` with optional module subtrees to scope the check (empty checks every module of the package). A concrete struct the package defines is a finding when it is declared `mutable`, or when a field's declared type holds a reference cell (`Base.RefValue`, `Threads.Atomic` or `Core.Box`) as `HolderAllowlist` reads holding: the type, a union member or a type parameter at any depth. Its evidence counts the non-`const` fields (`mutable_fields`) and names the fields that hold a cell (`cell_fields`) when any does. `allowed` lists the (repo-relative path, struct name) pairs allowed to change on purpose; a pair naming no such struct is a stale allowance, an error as `CallerAllowlist`'s is"""
struct MutableStructs{M<:NTuple{K,Module} where K, A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    modules::M   # module subtrees to check; empty checks every package module
    allowed::A   # (repo-relative path, struct name) pairs allowed to change on purpose
end

function MutableStructs(@nospecialize(modules::Module...);
                        @nospecialize(allowed = ()))
    subtrees = checked_subtrees(modules, "MutableStructs")
    pairs = definition_pairs(allowed)
    MutableStructs(subtrees, pairs)
end

kinds(::MutableStructs) = (:mutable_struct => :advisory, :stale_allowance => :error)

# The names of the fields whose declared type holds a reference cell, in declaration order
function fields_holding_cells(body::DataType)
    found = Symbol[]
    # By position: a zip over `fieldnames` and `fieldtypes` compiles once per struct shape
    for position in 1:fieldcount(body)
        stored = fieldtype(body, position)
        for cell in REFERENCE_CELLS
            if holds_type(stored, cell)
                push!(found, fieldname(body, position))
                break
            end
        end
    end
    found
end

# One compiled run for every module-list and allowlist length
function run(@nospecialize(check::MutableStructs), ctx)
    in_scope = scoped_modules(ctx, check.modules, "MutableStructs")
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    findings = Finding[]
    for mod in in_scope
        owner = module_key(mod)
        for body in ctx.structs[mod]
            cells = fields_holding_cells(body)
            is_mutable = ismutabletype(body)
            can_change = is_mutable || !isempty(cells)
            can_change || continue
            name = nameof(body)
            file, line = site_of(ctx.sites, owner, name, ("", 0))
            n_fields = fieldcount(body)
            mutable_fields = count(position -> !isconst(body, position), 1:n_fields)
            evidence = Pair{Symbol,String}[:mutable_fields => string(mutable_fields)]
            isempty(cells) || push!(evidence, :cell_fields => join(cells, " "))
            detail = is_mutable ? "concrete struct is declared mutable" : "concrete struct holds a reference cell"
            finding = Finding(owner, :mutable_struct, file, string(name), line, detail, evidence)
            push!(findings, finding)
        end
    end
    stale_text(name) = string(name) * " is allowed to be mutable or hold a reference cell and does neither"
    filter_allowed_definitions(ctx.index, ctx.root, findings, allowed, stale_text)
end
