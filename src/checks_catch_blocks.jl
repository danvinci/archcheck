# Catch blocks: a try ... catch intercepts exceptions; pure try ... finally cleanup stays quiet

"""Configured through `gate(...; checks)` with optional module subtrees to scope the check (empty checks every module of the package). A `try ... catch` block is a finding (pure `try ... finally` without `catch` is no finding), reporting whether the `catch` clause binds the exception (`binds`) and calls `rethrow` (`rethrows`). `allowed` lists the (repo-relative path, definition name) pairs allowed to catch exceptions on purpose; a pair catching none is a stale allowance, an error as `CallerAllowlist`'s is"""
struct CatchBlocks{M<:NTuple{K,Module} where K, A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    modules::M   # module subtrees to check; empty checks every package module
    allowed::A   # (repo-relative path, definition name) pairs allowed to catch exceptions on purpose
end

function CatchBlocks(@nospecialize(modules::Module...);
                     @nospecialize(allowed = ()))
    subtrees = checked_subtrees(modules, "CatchBlocks")
    pairs = definition_pairs(allowed)
    CatchBlocks(subtrees, pairs)
end

kinds(::CatchBlocks) = (:catch_block => :advisory, :stale_allowance => :error)

# Whether the `catch` body calls `rethrow` for this handler, stopping at nested `catch` clauses and callables
function catch_calls_rethrow(node::JS.SyntaxNode)
    kind = JS.kind(node)
    if kind == K"call"
        parts = child_nodes(node)
        if child_count(parts) >= 1
            naming = name_of_head(first(parts))
            if !isnothing(naming) && naming.callee === :rethrow
                qualifier = naming.qualifier
                (isempty(qualifier) || qualifier == "Base" || qualifier == "Core") && return true
            end
        end
    end
    stops = kind == K"catch" || is_scope_boundary(kind)
    stops && return false
    children = child_nodes(node)
    isnothing(children) && return false
    for child in children
        catch_calls_rethrow(child) && return true
    end
    false
end

# One compiled run for every module-list and allowlist length
function run(@nospecialize(check::CatchBlocks), ctx)
    scoped = scoped_modules(ctx, check.modules, "CatchBlocks")
    in_scope = Set{Module}(scoped)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    findings = Finding[]
    detail = "try block catches exceptions"
    for file in ctx.index.files
        home = loaded_module(ctx.root, file.mod)
        !isnothing(home) && home in in_scope || continue
        for node in walk_nodes(file.tree)
            JS.kind(node) == K"try" || continue
            children = child_nodes(node)
            isnothing(children) && continue
            clause_idx = findfirst(child -> JS.kind(child) == K"catch", children)
            isnothing(clause_idx) && continue
            parts = child_nodes(children[clause_idx])
            has_body = child_count(parts) >= 2
            var = has_body ? parts[1] : nothing
            is_ident = !isnothing(var) && JS.kind(var) == K"Identifier"
            binds = is_ident && node_symbol(var) !== :_
            rethrows = has_body && catch_calls_rethrow(last(parts))
            owner = owner_name(enclosing_form(node), "")
            line = source_line(node)
            evidence = Pair{Symbol,String}[:binds => string(binds), :rethrows => string(rethrows)]
            finding = Finding(file.mod, :catch_block, file.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    stale_text(name) = string(name) * " is allowed to catch exceptions and catches none"
    filter_allowed_definitions(ctx.index, ctx.root, findings, allowed, stale_text)
end
