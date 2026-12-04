# Open assertions: a type assertion that names a parametric concrete type without its parameters leaves the asserted
# value abstract, so every read of it dispatches at run time

"""Configured through `gate(...; checks)`. A type assertion `x::T` in a method body where `T` names, in the module the code sits in, a parametric concrete type written without its parameters (a `UnionAll` over a type that is not abstract), as `fetch(task)::Wrapper` does for `struct Wrapper{M}`, or `::Vector`, or an existential `where` assertion over a concrete parametric type or `@NamedTuple`: the asserted value stays abstract though a concrete type was meant. An abstract type, `::AbstractVector` or `::Type`, is a deliberate choice and no finding. An argument, a field, a `local` or `global` line and an assignment's typed target declare a type rather than assert one, and a name that resolves to no type, or to a local, is no finding"""
struct OpenAssertions <: Check end

kinds(::OpenAssertions) = (:open_assertion => :advisory,)

run(::OpenAssertions, ctx) = check_open_assertions(ctx.index, ctx.root)

# Whether a `::` node declares the type of a binding (local, global, const, target or argument)
function is_type_declaration(scan::FileScan, node)
    holder = node.parent
    holder_kind = JS.kind(holder)
    is_declared = holder_kind == K"local" || holder_kind == K"global" || holder_kind == K"const"
    is_declared && return true
    is_target = (holder_kind == K"=" || holder_kind == K"in") && first(child_nodes(holder)) === node
    is_target && return true
    named = first(child_nodes(node))
    local_binding(scan, named) === named
end

# Whether a type expression names a local: a `where` parameter, an argument or an assigned local of that name
function names_local(scan::FileScan, written)
    for inner in walk_nodes(written)
        isnothing(local_binding(scan, inner)) || return true
    end
    false
end

# The type an assertion in a method body writes; nothing for a declaration or a signature's annotation
function asserted_type(scan::FileScan, node)
    JS.kind(node) == K"::" || return nothing
    parts = child_nodes(node)
    child_count(parts) == 2 || return nothing
    form = enclosing_form(node)
    isnothing(form) && return nothing
    signature = first(child_nodes(form))
    node_inside(node, signature) && return nothing
    is_type_declaration(scan, node) && return nothing
    last(parts)
end

# A parametric concrete type with its parameters left open: a `UnionAll` whose datatype is no abstract type
function is_open_concrete(@nospecialize(resolved))
    resolved isa UnionAll || return false
    body = declared_datatype(resolved)
    isnothing(body) && return false
    !isabstracttype(body)
end

# Type variable names introduced by one `where` clause entry, including bounded and two-sided bounds
function collect_where_vars!(vars::Set{Symbol}, clause::JS.SyntaxNode)
    kind = JS.kind(clause)
    if kind == K"braces"
        children = child_nodes(clause)
        isnothing(children) && return vars
        for child in children
            collect_where_vars!(vars, child)
        end
        return vars
    end
    if kind == K"<:" || kind == K">:"
        children = child_nodes(clause)
        child_count(children) >= 1 || return vars
        name = node_symbol(first(children))
        isnothing(name) || push!(vars, name)
        return vars
    end
    if kind == K"comparison"
        children = child_nodes(clause)
        child_count(children) == 5 || return vars
        name = node_symbol(children[3])
        isnothing(name) || push!(vars, name)
        return vars
    end
    name = node_symbol(clause)
    isnothing(name) || push!(vars, name)
    vars
end

# Unwraps nested `where` clauses to the body type and the set of variable names they bind
function strip_where_clauses(written::JS.SyntaxNode)
    vars = Set{Symbol}()
    current = written
    while JS.kind(current) == K"where"
        children = child_nodes(current)
        child_count(children) >= 2 || break
        for index in 2:length(children)
            collect_where_vars!(vars, children[index])
        end
        current = first(children)
    end
    (current, vars)
end

function is_namedtuple_macro(node::JS.SyntaxNode)
    JS.kind(node) == K"macrocall" || return false
    macro_call_name(node) === Symbol("@NamedTuple")
end

function subtree_mentions_var(node::JS.SyntaxNode, vars::Set{Symbol})
    for inner in walk_nodes(node)
        name = node_symbol(inner)
        !isnothing(name) && name in vars && return true
    end
    false
end

# Whether a `@NamedTuple{...}` body uses any `where`-bound variable in a field's type annotation
function namedtuple_mentions_var(body::JS.SyntaxNode, vars::Set{Symbol})
    children = child_nodes(body)
    child_count(children) >= 2 || return false
    entries = child_nodes(children[2])
    isnothing(entries) && return false
    for entry in entries
        JS.kind(entry) == K"::" || continue
        parts = child_nodes(entry)
        child_count(parts) == 2 || continue
        subtree_mentions_var(last(parts), vars) && return true
    end
    false
end

function body_mentions_var(body::JS.SyntaxNode, vars::Set{Symbol})
    is_namedtuple_macro(body) && return namedtuple_mentions_var(body, vars)
    subtree_mentions_var(body, vars)
end

# Whether a `where` body heads a concrete parametric type or `@NamedTuple` unshadowed by a local
function is_concrete_where_body(scan::FileScan, home::Module, body::JS.SyntaxNode, vars::Set{Symbol})
    is_namedtuple_macro(body) && return true
    head = body
    if JS.kind(body) == K"curly"
        children = child_nodes(body)
        child_count(children) >= 1 || return false
        head = first(children)
    end
    root_ident = path_root(head)
    root_name = node_symbol(root_ident)
    !isnothing(root_name) && root_name in vars && return false
    isnothing(local_binding(scan, root_ident)) || return false
    resolved = written_type(home, head)
    datatype = declared_datatype(resolved)
    isnothing(datatype) && return false
    !isabstracttype(datatype)
end

function is_open_where_assertion(scan::FileScan, home::Module, written::JS.SyntaxNode)
    body, vars = strip_where_clauses(written)
    isempty(vars) && return false
    body_mentions_var(body, vars) || return false
    is_concrete_where_body(scan, home, body, vars)
end

function is_open_assertion(scan::FileScan, home::Module, written::JS.SyntaxNode)
    if JS.kind(written) == K"where"
        return is_open_where_assertion(scan, home, written)
    end
    names_local(scan, written) && return false
    resolved = written_type(home, written)
    is_open_concrete(resolved)
end

function open_assertion_detail(written::JS.SyntaxNode)
    if JS.kind(written) == K"where"
        return "asserts an existential where type over a concrete type, so the value stays abstract"
    end
    "asserts a parametric type without its parameters, so the value stays abstract"
end

function check_open_assertions(index::SourceIndex, root::Module)
    findings = Finding[]
    for file in index.files
        home = loaded_module(root, file.mod)
        isnothing(home) && continue
        for node in walk_nodes(file.tree)
            written = asserted_type(file.scan, node)
            isnothing(written) && continue
            is_open_assertion(file.scan, home, written) || continue
            form = enclosing_form(node)
            owner = owner_name(form, "")
            line = source_line(node)
            text = JS.sourcetext(written)
            evidence = [:type => collapse_source(text)]
            detail = open_assertion_detail(written)
            finding = Finding(file.mod, :open_assertion, file.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    findings
end
