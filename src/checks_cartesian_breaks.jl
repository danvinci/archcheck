# Cartesian breaks: a break inside a multi-iterator for loop exits every iterator

"""Runs in `CHECKS`. A `break` directly inside a multi-iterator `for a in A, b in B` loop exits every iterator of the loop rather than only the innermost one. A `break` inside a nested `for` or `while` loop, a closure, or quoted code stays quiet"""
struct CartesianBreaks <: Check end

kinds(::CartesianBreaks) = (:cartesian_break => :advisory,)

# Collects `break` statements governed by the enclosing loop, stopping at nested loops, callables, quotes and modules
function collect_direct_breaks!(found::Vector{JS.SyntaxNode}, node::JS.SyntaxNode)
    kind = JS.kind(node)
    if kind == K"break"
        push!(found, node)
        return found
    end
    stops = kind == K"for" || kind == K"while" || is_scope_boundary(kind)
    stops && return found
    children = child_nodes(node)
    isnothing(children) && return found
    for child in children
        collect_direct_breaks!(found, child)
    end
    found
end

function run(::CartesianBreaks, ctx)
    findings = Finding[]
    detail = "break exits every iterator of the multi-variable for loop"
    for file in ctx.index.files
        for node in walk_nodes(file.tree)
            JS.kind(node) == K"for" || continue
            parts = child_nodes(node)
            child_count(parts) == 2 || continue
            header = parts[1]
            JS.kind(header) == K"iteration" || continue
            iterators = child_nodes(header)
            iter_count = child_count(iterators)
            iter_count >= 2 || continue
            breaks = collect_direct_breaks!(JS.SyntaxNode[], parts[2])
            for stop in breaks
                owner = owner_name(enclosing_form(stop), "")
                line = source_line(stop)
                evidence = Pair{Symbol,String}[:iterators => string(iter_count)]
                finding = Finding(file.mod, :cartesian_break, file.path, owner, line, detail, evidence)
                push!(findings, finding)
            end
        end
    end
    findings
end
