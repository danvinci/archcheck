# Shared node helpers: children, source text, and a preorder walk.
const JS = Base.JuliaSyntax
using Base.JuliaSyntax: @K_str

is_module_block(node) = JS.kind(node) == K"module"

# Every walk takes children here. A module block's code belongs to that module, so a walk stops at one.
function child_nodes(node::JS.SyntaxNode)::Union{Nothing, Vector{JS.SyntaxNode}}
    is_module_block(node) && return nothing
    JS.children(node)
end

# How many children a walk sees: a leaf or a module block has none.
child_count(::Nothing) = 0
child_count(children::Vector) = length(children)

# A module block's name and its body, its last two children after the syntax version it reads: the one way into the
# code a walk stops at
function module_name(block)::Union{Nothing,Symbol}
    parts = JS.children(block)
    node_symbol(parts[end - 1])
end

function module_body(block)
    parts = JS.children(block)
    last(parts)
end

# The module blocks among a code root's own statements, docstring included: an entry file's module is its one.
function module_blocks(root)
    blocks = JS.SyntaxNode[]
    statements = child_nodes(root)
    isnothing(statements) && return blocks
    for statement in statements
        target = statement
        if JS.kind(statement) == K"doc"
            target = last(child_nodes(statement))
        end
        is_module_block(target) && push!(blocks, target)
    end
    blocks
end

# A wrapper holds its module as the one module block at its top level; its code is that block's body.
function entry_code(tree)
    blocks = module_blocks(tree)
    length(blocks) == 1 || return tree
    block = only(blocks)
    module_body(block)
end

# The module block a file holds as its only statement; nothing for a file holding any other code.
function sole_module_block(tree)
    blocks = module_blocks(tree)
    length(blocks) == 1 || return nothing
    statements = child_nodes(tree)
    child_count(statements) == 1 || return nothing
    only(blocks)
end

# An identifier node's value. Anything else names no symbol.
function node_symbol(node)::Union{Nothing,Symbol}
    value = node.val
    value isa Symbol || return nothing
    value
end

# The name an identifier or a macro's name binds, the macro's with its `@` as Julia binds it.
function named_symbol(node)::Union{Nothing,Symbol}
    JS.kind(node) == K"macro_name" || return node_symbol(node)
    parts = child_nodes(node)
    child_count(parts) == 1 || return nothing
    inner = node_symbol(only(parts))
    isnothing(inner) && return nothing
    Symbol("@", inner)
end

# A node whose children are values: a call's arguments, a parameter list, a tuple's members.
function holds_values(kind)
    kind == K"call" || kind == K"parameters" || kind == K"tuple"
end

# A node that runs one of its arms by its test: an if, an elseif, a ternary.
is_branch_kind(kind) = kind == K"if" || kind == K"elseif" || kind == K"?"

# A syntax boundary that opens a fresh callable, macro, quoted or module scope
is_scope_boundary(kind) = kind == K"function" || kind == K"->" || kind == K"do" || kind == K"macro" ||
                          kind == K"quote" || kind == K"module"

function source_line(node::JS.SyntaxNode)
    location = JS.source_location(node)
    Int(location[1])
end

function needs_token_collapse(text)
    for char in text
        if char == '#' || char == '"' || char == '\'' || char == '`'
            return true
        end
    end
    false
end

function already_collapsed(text)
    isempty(text) && return true
    if isspace(first(text)) || isspace(last(text))
        return false
    end
    previous_space = false
    for char in text
        if isspace(char)
            if previous_space || char != ' '
                return false
            end
            previous_space = true
        else
            previous_space = false
        end
    end
    true
end

function collapse_plain(text)
    buffer = IOBuffer()
    pending_space = false
    started = false
    for char in text
        if isspace(char)
            if started
                pending_space = true
            end
        else
            if pending_space
                print(buffer, ' ')
                pending_space = false
            end
            print(buffer, char)
            started = true
        end
    end
    String(take!(buffer))
end

# `String(::AbstractString)` infers as `Any`, so the wide method must not call `tokenize` itself.
function collapsed_tokens(text::AbstractString)
    source = String(text)::String
    collapsed_tokens(source)
end

function collapsed_tokens(text::String)
    buffer = IOBuffer()
    pending_space = false
    started = false
    for token in JS.tokenize(text)
        kind = JS.kind(token)
        if kind == K"Comment"
            continue
        end
        if kind == K"Whitespace" || kind == K"NewlineWs"
            if started
                pending_space = true
            end
            continue
        end
        if pending_space
            print(buffer, ' ')
            pending_space = false
        end
        piece = JS.untokenize(token, text)
        print(buffer, piece)
        started = true
    end
    String(take!(buffer))
end

function collapse_source(text)::String
    if needs_token_collapse(text)
        return collapsed_tokens(text)
    end
    if already_collapsed(text)
        return String(text)
    end
    collapse_plain(text)
end

# The qualifier of a dotted name. False when the node is a dot of some other shape.
function walk_dot_base!(walk, node)
    children = child_nodes(node)
    child_count(children) != 2 && return false
    walk(children[1])
    true
end

# Whether a dotted name's qualifier can name a module: a free name, a value spliced into quoted code, a macro's
# result, or a dotted path rooted at one. Any other qualifier holds a value, so its member is a field read.
function is_module_path(node, bound)
    name = node_symbol(node)
    isnothing(name) || return !(name in bound)
    kind = JS.kind(node)
    kind == K"$" && return true
    kind == K"macrocall" && return true
    kind == K"." || return false
    children = child_nodes(node)
    child_count(children) == 2 || return false
    is_module_path(children[1], bound)
end

# A value child: the right-hand side of an assignment, otherwise the child itself.
function value_child(node)
    children = child_nodes(node)
    kind = JS.kind(node)
    if kind == K"=" && child_count(children) == 2
        return children[2]
    end
    node
end

# Unwraps grouping parentheses and trailing expressions of `let` and `begin` blocks
function unwrapped_value(node)
    current = node
    while true
        kind = JS.kind(current)
        children = child_nodes(current)
        if kind == K"parens" && child_count(children) == 1
            current = children[1]
        elseif (kind == K"let" || kind == K"block") && child_count(children) >= 1
            current = last(children)
        else
            break
        end
    end
    current
end

# The applied head of `T{P}`, or `node` itself when it carries no parameters
function curly_head(node::JS.SyntaxNode)
    JS.kind(node) == K"curly" || return node
    parts = child_nodes(node)
    child_count(parts) >= 1 ? first(parts) : node
end

# The value each child carries: a keyword's right-hand side, otherwise the child.
function value_children(node)
    values = JS.SyntaxNode[]
    children = child_nodes(node)
    isnothing(children) && return values
    for child in children
        push!(values, value_child(child))
    end
    values
end

function walk_value_children!(walk, node)
    for child in value_children(node)
        walk(child)
    end
end

# The body of a `function` form or a short-form definition: its second child.
function method_body(node)
    children = child_nodes(node)
    child_count(children) < 2 && return nothing
    children[2]
end

# A prefix call's own arguments, keyword block excluded.
function call_args(node::JS.SyntaxNode)
    found = JS.SyntaxNode[]
    children = child_nodes(node)
    isnothing(children) && return found
    for child in children[2:end]
        JS.kind(child) == K"parameters" && continue
        push!(found, child)
    end
    found
end

# Preorder over one subtree, leaving quote blocks out.
struct NodeWalk
    root::JS.SyntaxNode   # subtree the walk starts at
end

walk_nodes(root) = NodeWalk(root)

Base.IteratorSize(::Type{NodeWalk}) = Base.SizeUnknown()

Base.iterate(walk::NodeWalk) = iterate(walk, JS.SyntaxNode[walk.root])

# Children go on the stack last first, so the first child comes off next.
function Base.iterate(::NodeWalk, pending)
    while !isempty(pending)
        node = pop!(pending)
        JS.kind(node) == K"quote" && continue
        children = child_nodes(node)
        isnothing(children) || append!(pending, Iterators.reverse(children))
        return (node, pending)
    end
    nothing
end
