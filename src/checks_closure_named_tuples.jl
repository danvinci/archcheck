# Closure named tuples: a named tuple carries a closure's own type into every function it reaches

"""Configured through `gate(...; checks)`. A field of a named tuple literal (`(; lay = x -> x + a)`, or `(; lay)` for a local bound to a closure) holds a closure, and the named tuple leaves the code that builds it: a function returns it, a call or a keyword default takes it, or an assignment stores it in an index, a field or a global. The closure's type is part of the named tuple's, so each function it reaches compiles again per closure. A literal bound to a local is followed through that local's reads; one read field by field or destructured where it lands stays and is no finding, and so is a field holding a named top-level function or a parameter. `allowed` lists the (repo-relative path, definition name) pairs allowed to hand one on; a pair handing on none is a stale allowance, an error as `CallerAllowlist`'s is"""
struct ClosureNamedTuples{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, definition name) pairs allowed to hand on a closure in a named tuple
end

function ClosureNamedTuples(; allowed = ())
    pairs = definition_pairs(allowed)
    ClosureNamedTuples(pairs)
end

kinds(::ClosureNamedTuples) = (:closure_named_tuple => :advisory, :stale_allowance => :error)

# One compiled run for every allowlist length
function run(@nospecialize(check::ClosureNamedTuples), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    check_closure_named_tuples(ctx.index, ctx.root, allowed)
end

# The names of a literal's fields that hold a closure on some path, inline or through a local bound to one
function closure_fields(scan::FileScan, literal, closures)
    fields = Symbol[]
    for entry in named_entries(literal)
        field = keyword_name(entry)
        isnothing(field) && continue
        tails = value_tails!(JS.SyntaxNode[], value_child(entry))
        for tail in tails
            binding = local_binding(scan, tail)
            # A destructuring target or an argument pattern declares its names, so it reads no closure
            is_bound = !isnothing(binding) && binding !== tail && binding in closures
            is_bound || JS.kind(tail) in CLOSURE_KINDS || continue
            push!(fields, field)
            break
        end
    end
    fields
end

# Every identifier that names each local again after its declaration, by the declaring identifier
function local_mentions(scan::FileScan)
    mentions = IdDict{JS.SyntaxNode,Vector{JS.SyntaxNode}}()
    for (identifier, binding) in scan.resolved
        identifier === binding && continue
        held = get!(Vector{JS.SyntaxNode}, mentions, binding)
        push!(held, identifier)
    end
    mentions
end

# Whether `holder` evaluates to the value of its child `part`, or to a container holding it
function hands_up(holder, part)
    kind = JS.kind(holder)
    parts = child_nodes(holder)
    is_branch_kind(kind) && return part !== first(parts)
    kind == K"try" && return JS.kind(part) != K"finally"
    kind == K"..." && return JS.kind(holder.parent) == K"parameters"
    kind in (K"::", K"generator") && return part === first(parts)
    kind in (K"block", K"let", K"&&", K"||", K"catch", K"typed_comprehension") && return part === last(parts)
    kind in (K"parens", K"tuple", K"parameters", K"vect", K"comprehension", K"else")
end

# Whether `node` is a named entry, `a = x` in a named tuple or a call, rather than an assignment
is_named_entry(node) = is_call_keyword(node) || JS.kind(node) == K"=" && holds_values(JS.kind(node.parent))

# How a value assigned to `target` leaves: stored outside the locals, or as some mention of the local it binds does
function assigned_crossing(scan::FileScan, target, mentions, followed)
    kind = JS.kind(target)
    kind == K"::" && return assigned_crossing(scan, first(child_nodes(target)), mentions, followed)
    (kind == K"." || kind == K"ref") && return "stored"
    isnothing(node_symbol(target)) && return nothing
    binding = local_binding(scan, target)
    # A module's own top-level binding sits in no function to leave
    isnothing(binding) && return isnothing(enclosing_form(target)) ? nothing : "stored"
    binding in followed && return nothing
    push!(followed, binding)
    for mention in get(mentions, binding, ())
        crossing = value_crossing(scan, mention, mentions, followed)
        isnothing(crossing) || return crossing
    end
    nothing
end

# How the value of `node` leaves the code that builds it: "returned", "passed" or "stored"; nothing when it stays
function value_crossing(scan::FileScan, node, mentions, followed)
    part = node
    holder = node.parent
    while !isnothing(holder) && !is_module_block(holder)
        kind = JS.kind(holder)
        is_last = part === last(child_nodes(holder))
        is_argument_form(holder) && return is_last ? "returned" : nothing
        kind == K"return" && return "returned"
        (kind == K"call" || kind == K"dotcall" || kind == K"ref") && return "passed"
        if kind == K"="
            is_last || return nothing
            if !is_named_entry(holder)
                target = first(child_nodes(holder))
                JS.kind(target) == K"tuple" && return nothing
                crossing = assigned_crossing(scan, target, mentions, followed)
                isnothing(crossing) || return crossing
            end
        elseif !hands_up(holder, part)
            return nothing
        end
        part = holder
        holder = holder.parent
    end
    nothing
end

function add_closure_findings!(findings, file::FileNode)
    scan = file.scan
    detail = "the field holds a closure, and the named tuple leaves the code that builds it"
    literals = Iterators.filter(is_named_tuple, walk_nodes(file.tree))
    isempty(literals) && return findings
    closures = closure_bindings(file)
    mentions = local_mentions(scan)
    for literal in literals
        fields = closure_fields(scan, literal, closures)
        isempty(fields) && continue
        crossing = value_crossing(scan, literal, mentions, Base.IdSet{JS.SyntaxNode}())
        isnothing(crossing) && continue
        owner = owner_name(enclosing_form(literal), "")
        line = source_line(literal)
        for field in fields
            evidence = [:field => string(field), :crossing => crossing]
            finding = Finding(file.mod, :closure_named_tuple, file.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    findings
end

function check_closure_named_tuples(index::SourceIndex, root::Module, allowed::Vector{Tuple{String,Symbol}})
    findings = Finding[]
    for file in index.files
        add_closure_findings!(findings, file)
    end
    stale_text(name) = string(name) * " is allowed to hand on a closure in a named tuple and hands on none"
    filter_allowed_definitions(index, root, findings, allowed, stale_text)
end
