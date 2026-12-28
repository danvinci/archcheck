# Written Any: any explicit `Any` outside quoted code leaves a type open on purpose

"""Configured through `gate(...; checks)`, with `dirs` naming directories beyond src/ to read, relative to the package root as entry dirs are. Any explicit `Any` outside quoted code, including `<:Any` and `>:Any` bounds, leaves a type open on purpose"""
struct WrittenAny <: Check
    dirs::Vector{String}   # directories beyond src/ whose files the rule reads, relative to the package root
end
WrittenAny(; dirs::Vector{String} = String[]) = WrittenAny(dirs)

kinds(::WrittenAny) = (:written_any => :advisory,)

# Enclosing type syntax node around an `Any` token for evidence text
function written_any_context(node::JS.SyntaxNode)
    parent = node.parent
    isnothing(parent) && return node
    parent_kind = JS.kind(parent)
    if parent_kind == K"<:" || parent_kind == K">:"
        outer = parent.parent
        !isnothing(outer) && JS.kind(outer) == K"curly" && return outer
        return parent
    end
    (parent_kind == K"::" || parent_kind == K"curly") ? parent : node
end

function collect_written_any!(findings::Vector{Finding}, root::CheckedRoot, node::JS.SyntaxNode)
    kind = JS.kind(node)
    kind == K"quote" && return findings
    if node_symbol(node) === :Any
        form = enclosing_form(node)
        owner = owner_name(form, "")
        line = source_line(node)
        context = written_any_context(node)
        text = JS.sourcetext(context)
        evidence = Pair{Symbol,String}[:form => collapse_source(text)]
        detail = "writes explicit Any outside quoted code"
        finding = Finding(root.mod, :written_any, root.path, owner, line, detail, evidence)
        push!(findings, finding)
        return findings
    end
    children = child_nodes(node)
    isnothing(children) && return findings
    for child in children
        collect_written_any!(findings, root, child)
    end
    findings
end

function run(check::WrittenAny, ctx)
    findings = Finding[]
    for root in checked_roots(ctx.index, check.dirs)
        collect_written_any!(findings, root, root.tree)
    end
    findings
end
