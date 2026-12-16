# Mutable globals: a non-const module binding holds mutable global state and defaults to Any unless typed

"""Configured through `gate(...; checks)` with optional module subtrees to scope the check (empty checks every module of the package). A defined module-level binding owned by the package that is not `const` is a finding, reporting its declared binding type (`type`). `allowed` lists the (repo-relative path, binding name) pairs allowed to be non-`const` on purpose; a pair naming no such binding is a stale allowance, an error as `CallerAllowlist`'s is"""
struct MutableGlobals{M<:NTuple{K,Module} where K, A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    modules::M   # module subtrees to check; empty checks every package module
    allowed::A   # (repo-relative path, binding name) pairs allowed to be non-const on purpose
end

function MutableGlobals(@nospecialize(modules::Module...);
                        @nospecialize(allowed = ()))
    subtrees = checked_subtrees(modules, "MutableGlobals")
    pairs = definition_pairs(allowed)
    MutableGlobals(subtrees, pairs)
end

kinds(::MutableGlobals) = (:mutable_global => :advisory, :stale_allowance => :error)

struct MutableGlobalEntry
    mod::Module       # module owning the non-const binding
    owner::Symbol     # dotted module key
    name::Symbol      # non-const binding name
    declared::String  # declared binding type text
end

# Unwraps type annotations, `global` modifiers and tuple destructuring on a binding target
function collect_target_names!(names::Vector{Symbol}, target::JS.SyntaxNode)
    kind = JS.kind(target)
    if kind == K"::" || kind == K"global"
        parts = child_nodes(target)
        child_count(parts) >= 1 && collect_target_names!(names, first(parts))
        return names
    end
    if kind == K"tuple"
        parts = child_nodes(target)
        isnothing(parts) && return names
        for part in parts
            collect_target_names!(names, part)
        end
        return names
    end
    bound = node_symbol(target)
    isnothing(bound) || push!(names, bound)
    names
end

# Records the first top-level non-const binding or global declaration line for each name in `node`
function note_global_sites!(sites::Dict{Tuple{Symbol,Symbol},Tuple{String,Int}}, file::FileNode, node::JS.SyntaxNode)
    kind = JS.kind(node)
    if kind == K"toplevel" || kind == K"block" || kind == K"if" || kind == K"elseif" || kind == K"else"
        children = child_nodes(node)
        isnothing(children) && return sites
        for child in children
            note_global_sites!(sites, file, child)
        end
        return sites
    end
    if kind == K"=" && !is_method_form(node)
        parts = child_nodes(node)
        child_count(parts) == 2 || return sites
        bound = collect_target_names!(Symbol[], first(parts))
        line = source_line(node)
        for name in bound
            get!(sites, (file.mod, name), (file.path, line))
        end
        return sites
    end
    if kind == K"global"
        children = child_nodes(node)
        isnothing(children) && return sites
        line = source_line(node)
        for child in children
            target = JS.kind(child) == K"=" ? first(child_nodes(child)) : child
            for name in collect_target_names!(Symbol[], target)
                get!(sites, (file.mod, name), (file.path, line))
            end
        end
    end
    sites
end

# One compiled run for every module-list and allowlist length
function run(@nospecialize(check::MutableGlobals), ctx)
    in_scope = scoped_modules(ctx, check.modules, "MutableGlobals")
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    found = MutableGlobalEntry[]
    for mod in in_scope
        owner = module_key(mod)
        for name in names(mod; all = true, imported = false)
            is_generated_name(name) && continue
            name === nameof(mod) && continue
            isdefined(mod, name) || continue
            binding_owner(mod, name) === mod || continue
            isconst(mod, name) && continue
            declared = type_text(mod, name)
            push!(found, MutableGlobalEntry(mod, owner, name, declared))
        end
    end
    findings = Finding[]
    if !isempty(found)
        sites = Dict{Tuple{Symbol,Symbol},Tuple{String,Int}}()
        for file in ctx.index.files
            note_global_sites!(sites, file, file.tree)
        end
        detail = "module binding is not const"
        for entry in found
            fallback = module_site(entry.mod, ctx.index.repo)
            file, line = get(sites, (entry.owner, entry.name), fallback)
            evidence = Pair{Symbol,String}[:type => entry.declared]
            finding = Finding(entry.owner, :mutable_global, file, string(entry.name), line, detail, evidence)
            push!(findings, finding)
        end
    end
    stale_text(name) = string(name) * " is allowed to be a mutable global and is not"
    filter_allowed_definitions(ctx.index, ctx.root, findings, allowed, stale_text)
end
