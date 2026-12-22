# Cartesian breaks: a break that leaves a multi-iterator for loop exits every iterator

"""Runs in `CHECKS`. A `break` that leaves a multi-iterator `for a in A, b in B` loop exits every iterator of the loop rather than only the innermost one. A plain `break` leaves the innermost loop or unnamed `@label` block and `break name` the block of that name, so a `break` that stays inside the loop is quiet, as quoted code is"""
struct CartesianBreaks <: Check end

kinds(::CartesianBreaks) = (:cartesian_break => :advisory,)

const LABEL_MACRO = getfield(Base, Symbol("@label"))

# The name a `@label` or a `break` writes, `my name` in `var"my name"`
function label_name(node::JS.SyntaxNode)
    is_quoted_name = JS.kind(node) == K"var"
    named = is_quoted_name ? first(child_nodes(node)) : node
    node_symbol(named)
end

# The name a `break` leaves this node by: `_` for a loop or an unnamed `@label` block; nothing for any other node
function exit_name(node::JS.SyntaxNode, home::Module)
    kind = JS.kind(node)
    is_loop = kind == K"for" || kind == K"while"
    is_loop && return :_
    kind == K"macrocall" || return nothing
    parts = child_nodes(node)
    path = dotted_names(first(parts))
    isnothing(path) && return nothing
    constant_value(home, path) === LABEL_MACRO || return nothing
    child_count(parts) == 2 ? :_ : label_name(parts[2])
end

# The iterators of the innermost multi-iterator loop a `break` leaves on the way to its target; 0 when it leaves none
function left_iterators(stop::JS.SyntaxNode, home::Module)
    parts = child_nodes(stop)
    target = child_count(parts) == 0 ? :_ : label_name(first(parts))
    left = 0
    node = stop.parent
    while !isnothing(node)
        kind = JS.kind(node)
        is_scope_boundary(kind) && return 0
        if left == 0 && kind == K"for"
            header = first(child_nodes(node))
            iterators = child_count(child_nodes(header))
            left = iterators > 1 ? iterators : 0
        end
        exit_name(node, home) === target && return left
        node = node.parent
    end
    0
end

function run(::CartesianBreaks, ctx)
    findings = Finding[]
    detail = "break exits every iterator of the multi-variable for loop"
    for file in ctx.index.files
        # A module block the load skipped reads `@label` as Base has it
        home = something(loaded_module(ctx.root, file.mod), Base)
        for node in walk_nodes(file.tree)
            JS.kind(node) == K"break" || continue
            left = left_iterators(node, home)
            left == 0 && continue
            form = enclosing_form(node)
            owner = owner_name(form, "")
            line = source_line(node)
            evidence = Pair{Symbol,String}[:iterators => string(left)]
            finding = Finding(file.mod, :cartesian_break, file.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    findings
end
