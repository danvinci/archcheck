# Written Any: bare `Any` written outside `<:` and `>:` type bounds leaves a type open on purpose

"""Configured through `gate(...; checks)`, with `dirs` naming directories beyond src/ to read, relative to the package root as entry dirs are. A bare `Any` written outside `<:` or `>:` type bounds and quoted code leaves a type open on purpose"""
struct WrittenAny <: Check
    dirs::Vector{String}   # directories beyond src/ whose files the rule reads, relative to the package root
end
WrittenAny(; dirs::Vector{String} = String[]) = WrittenAny(dirs)

kinds(::WrittenAny) = (:written_any => :advisory,)

function collect_written_any!(findings::Vector{Finding}, root::CheckedRoot, node::JS.SyntaxNode, is_bound::Bool)
    kind = JS.kind(node)
    kind == K"quote" && return findings
    if node_symbol(node) === :Any
        is_bound && return findings
        form = enclosing_form(node)
        owner = owner_name(form, "")
        line = source_line(node)
        parent = node.parent
        parent_kind = isnothing(parent) ? K"None" : JS.kind(parent)
        context = (parent_kind == K"::" || parent_kind == K"curly") ? parent : node
        text = JS.sourcetext(context)
        evidence = Pair{Symbol,String}[:form => collapse_source(text)]
        detail = "writes Any outside a type bound"
        finding = Finding(root.mod, :written_any, root.path, owner, line, detail, evidence)
        push!(findings, finding)
        return findings
    end
    children = child_nodes(node)
    isnothing(children) && return findings
    is_bounding = kind == K"<:" || kind == K">:"
    if kind == K"comparison"
        for child in children
            op = node_symbol(child)
            if op === :(<:) || op === :(>:)
                is_bounding = true
                break
            end
        end
    end
    for child in children
        collect_written_any!(findings, root, child, is_bounding)
    end
    findings
end

function run(check::WrittenAny, ctx)
    findings = Finding[]
    for root in checked_roots(ctx.index, check.dirs)
        collect_written_any!(findings, root, root.tree, false)
    end
    findings
end
