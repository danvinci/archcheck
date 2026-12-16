# Mutable structs: a concrete struct declared mutable permits field mutation outside its constructor

"""Configured through `gate(...; checks)` with optional module subtrees to scope the check (empty checks every module of the package). A concrete `mutable struct` defined by the package is a finding, reporting how many of its fields are non-`const` (`mutable_fields`). `allowed` lists the (repo-relative path, struct name) pairs allowed to be mutable on purpose; a pair naming no mutable struct is a stale allowance, an error as `CallerAllowlist`'s is"""
struct MutableStructs{M<:NTuple{K,Module} where K, A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    modules::M   # module subtrees to check; empty checks every package module
    allowed::A   # (repo-relative path, struct name) pairs allowed to be mutable on purpose
end

function MutableStructs(@nospecialize(modules::Module...);
                        @nospecialize(allowed = ()))
    subtrees = checked_subtrees(modules, "MutableStructs")
    pairs = definition_pairs(allowed)
    MutableStructs(subtrees, pairs)
end

kinds(::MutableStructs) = (:mutable_struct => :advisory, :stale_allowance => :error)

# One compiled run for every module-list and allowlist length
function run(@nospecialize(check::MutableStructs), ctx)
    in_scope = scoped_modules(ctx, check.modules, "MutableStructs")
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    findings = Finding[]
    detail = "concrete struct is declared mutable"
    for mod in in_scope
        owner = module_key(mod)
        for (name, body) in own_structs(mod)
            ismutabletype(body) || continue
            file, line = site_of(ctx.sites, owner, name, ("", 0))
            n_fields = fieldcount(body)
            mutable_fields = count(position -> !isconst(body, position), 1:n_fields)
            evidence = Pair{Symbol,String}[:mutable_fields => string(mutable_fields)]
            finding = Finding(owner, :mutable_struct, file, string(name), line, detail, evidence)
            push!(findings, finding)
        end
    end
    stale_text(name) = string(name) * " is allowed to be a mutable struct and is not"
    filter_allowed_definitions(ctx.index, ctx.root, findings, allowed, stale_text)
end
