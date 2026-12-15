# Named tuple crossings: a function hands back a named tuple across a boundary, as a published contract, or nested

"""Configured through `gate(...; checks)`. A top-level function hands back a named tuple literal or `NamedTuple(...)` call, as a `return` value or as its body's last expression, when the function is exported or declared `public`, when another module reads the function, when another file of its own module keeps the result without destructuring it by name where it lands (`(; a, b) = f(x)` or `for (; a, b) in f(x)`), or when the returned named tuple nests another named tuple and crosses to another file even if destructured. `allowed` lists the (repo-relative path, function name) pairs the package hands back as named tuples on purpose; a pair naming no such function is a stale allowance, an error as `CallerAllowlist`'s is"""
struct NamedTupleCrossings{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, function name) pairs that hand back named tuples on purpose
end

function NamedTupleCrossings(; allowed = ())
    pairs = definition_pairs(allowed)
    NamedTupleCrossings(pairs)
end

# `CallerAllowlist` declares `stale_allowance` an error too, so either check running leaves it one severity
kinds(::NamedTupleCrossings) = (:named_tuple_crossing => :advisory, :stale_allowance => :error)

# One compiled run for every length of `allowed`
function run(@nospecialize(check::NamedTupleCrossings), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    modules = package_modules(ctx)
    check_named_tuple_crossings(ctx.index, ctx.root, modules, allowed)
end

# One method of a top-level function that hands back a named tuple literal or `NamedTuple(...)` call
struct NamedTupleProducer
    owner::Symbol    # key of the module the function's file belongs to
    name::Symbol     # the function's name
    path::String     # repo-relative path of the method
    line::Int        # source line of the method
    fields::String   # the first named tuple's static fields as written, comma-joined
    is_nested::Bool  # whether any returned named tuple nests another named tuple
end

# A named tuple literal, `(; a, b)`, `(a = x, b = y)`, or `(;)`
function is_named_tuple(node)
    JS.kind(node) == K"tuple" || return false
    slots = child_nodes(node)
    child_count(slots) > 0 || return false
    opening = first(slots)
    JS.kind(opening) == K"parameters" && return true
    all(slot -> JS.kind(slot) == K"=", slots)
end

# Whether `node` constructs a named tuple through `NamedTuple(...)` or `NamedTuple{...}(...)`
function is_named_tuple_call(scan::FileScan, home, node)
    isnothing(home) && return false
    JS.kind(node) == K"call" || return false
    is_operator_call(node) && return false
    children = child_nodes(node)
    child_count(children) >= 1 || return false
    head = curly_head(first(children))
    global_value(scan, home, head) === NamedTuple
end

is_named_tuple_expr(scan::FileScan, home, node) = is_named_tuple(node) || is_named_tuple_call(scan, home, node)

# Each `return` value, past nested methods, closures and quoted code
function returned_values!(handed, scan::FileScan, home, node)
    kind = JS.kind(node)
    is_nested = is_method_form(node) || kind == K"->" || kind == K"do" || kind == K"quote"
    is_nested && return handed
    children = child_nodes(node)
    isnothing(children) && return handed
    if kind == K"return" && child_count(children) == 1
        tail_values!(handed, scan, home, only(children))
    end
    for child in children
        returned_values!(handed, scan, home, child)
    end
    handed
end

# The last expression, through blocks, `let`, parens, assertions, branches, comprehensions and call closures
function tail_values!(handed, scan::FileScan, home, node)
    kind = JS.kind(node)
    children = child_nodes(node)
    if kind == K"parens" && child_count(children) == 1
        tail_values!(handed, scan, home, only(children))
    elseif kind == K"::" && child_count(children) == 2
        tail_values!(handed, scan, home, first(children))
    elseif kind == K"block" || kind == K"let"
        child_count(children) > 0 && tail_values!(handed, scan, home, last(children))
    elseif is_branch_kind(kind)
        for arm in children[2:end]
            tail_values!(handed, scan, home, arm)
        end
    elseif kind == K"comprehension" || kind == K"generator"
        child_count(children) > 0 && tail_values!(handed, scan, home, first(children))
    elseif kind == K"typed_comprehension"
        child_count(children) >= 2 && tail_values!(handed, scan, home, last(children))
    elseif kind == K"call"
        if is_named_tuple_call(scan, home, node)
            push!(handed, node)
        else
            for argument in children
                argument_kind = JS.kind(argument)
                argument_kind == K"do" || argument_kind == K"->" || continue
                closure_parts = child_nodes(argument)
                tail_values!(handed, scan, home, last(closure_parts))
            end
        end
    elseif kind != K"return"
        push!(handed, node)
    end
    handed
end

# What a method body hands back: its `return` values and its last expression, followed through local assignments
function handed_back(scan::FileScan, home, form, body)
    handed = JS.SyntaxNode[]
    returned_values!(handed, scan, home, body)
    tail_values!(handed, scan, home, body)
    held = Set{Symbol}()
    seen = Base.IdSet{JS.SyntaxNode}()
    changed = true
    while changed   # bounded: each local name enters `held` at most once
        changed = false
        for node in handed
            name = node_symbol(node)
            isnothing(name) && continue
            name in held && continue
            push!(held, name)
            changed = true
        end
        for node in walk_nodes(body)
            JS.kind(node) == K"=" || continue
            enclosing_form(node) === form || continue
            node in seen && continue
            sides = child_nodes(node)
            child_count(sides) == 2 || continue
            target = node_symbol(first(sides))
            target in held || continue
            push!(seen, node)
            tail_values!(handed, scan, home, last(sides))
            changed = true
        end
    end
    handed
end

# Whether `expr` evaluates to a named tuple directly or through a local in `nt_locals`
function carries_named_tuple(scan::FileScan, home, expr, nt_locals::Set{Symbol})
    target = JS.kind(expr) == K"..." ? first(child_nodes(expr)) : expr
    values = tail_values!(JS.SyntaxNode[], scan, home, target)
    for value in values
        is_named_tuple_expr(scan, home, value) && return true
        node_symbol(value) in nt_locals && return true
    end
    false
end

# Whether a named tuple literal or constructor call nests another named tuple in any field
function has_nested_named_tuple(scan::FileScan, home, node, nt_locals::Set{Symbol})
    if is_named_tuple(node)
        slots = child_nodes(node)
        opening = first(slots)
        entries = JS.kind(opening) == K"parameters" ? child_nodes(opening) : slots
        isnothing(entries) && return false
        for entry in entries
            value = JS.kind(entry) == K"=" ? last(child_nodes(entry)) : entry
            carries_named_tuple(scan, home, value, nt_locals) && return true
        end
        return false
    end
    arguments = positional_arguments(node)
    length(arguments) == 1 || return false
    argument = unwrapped_value(only(arguments))
    items = child_nodes(argument)
    isnothing(items) && return false
    any(item -> carries_named_tuple(scan, home, item, nt_locals), items)
end

# Written field names of a named tuple literal or a parameterized `NamedTuple{(:a, :b)}(...)` call
function field_names(node)
    if is_named_tuple(node)
        slots = child_nodes(node)
        opening = first(slots)
        entries = JS.kind(opening) == K"parameters" ? child_nodes(opening) : slots
        isnothing(entries) && return String[]
        fields = String[]
        for entry in entries
            is_assigned = JS.kind(entry) == K"="
            named = is_assigned ? first(child_nodes(entry)) : entry
            text = JS.sourcetext(named)
            push!(fields, String(text))
        end
        return fields
    end
    head = first(child_nodes(node))
    JS.kind(head) == K"curly" || return String[]
    parts = child_nodes(head)
    child_count(parts) >= 2 || return String[]
    names = written_names(parts[2])
    isnothing(names) && return String[]
    String[string(name) for name in names]
end

# Each method of a top-level function that hands back a named tuple, in file order
function named_tuple_producers(index::SourceIndex, root::Module)
    producers = NamedTupleProducer[]
    for file in index.files
        home = loaded_module(root, file.mod)
        sites = sort!(collect(keys(file.scan.forms)); by = site -> site.line)
        for site in sites
            site.name in file.scan.funcs || continue
            form = file.scan.forms[site]
            isnothing(enclosing_form(form)) || continue
            body = method_body(form)
            isnothing(body) && continue
            handed = handed_back(file.scan, home, form, body)
            returned = filter(node -> is_named_tuple_expr(file.scan, home, node), handed)
            isempty(returned) && continue
            nt_locals = Set{Symbol}()
            changed = true
            while changed   # bounded: each assigned local enters `nt_locals` at most once
                changed = false
                for node in walk_nodes(body)
                    JS.kind(node) == K"=" || continue
                    enclosing_form(node) === form || continue
                    sides = child_nodes(node)
                    child_count(sides) == 2 || continue
                    target = node_symbol(first(sides))
                    isnothing(target) && continue
                    target in nt_locals && continue
                    carries_named_tuple(file.scan, home, last(sides), nt_locals) || continue
                    push!(nt_locals, target)
                    changed = true
                end
            end
            is_nested = any(node -> has_nested_named_tuple(file.scan, home, node, nt_locals), returned)
            fields = field_names(first(returned))
            joined = join(fields, ",")
            producer = NamedTupleProducer(file.mod, site.name, file.path, site.line, joined, is_nested)
            push!(producers, producer)
        end
    end
    producers
end

# Whether a call's result is destructured by name where it lands, `(; a, b) = f(x)` or `for (; a, b) in f(x)`
function is_destructured(call)
    holder = call.parent
    isnothing(holder) && return false
    holder_kind = JS.kind(holder)
    holder_kind == K"=" || holder_kind == K"in" || return false
    parts = child_nodes(holder)
    child_count(parts) == 2 && last(parts) === call || return false
    target = first(parts)
    JS.kind(target) == K"tuple" || return false
    slots = child_nodes(target)
    child_count(slots) > 0 && JS.kind(first(slots)) == K"parameters"
end

# Whether an identifier is `name` as the module binds it, rather than a local of that name
is_global_name(scan::FileScan, node, name::Symbol) = node_symbol(node) === name && isnothing(local_binding(scan, node))

# Where a file reads `name` past its imports, method signatures and quoted code
function call_sites(file::FileNode, name::Symbol)
    signatures = Base.IdSet{JS.SyntaxNode}()
    for node in walk_nodes(file.tree)
        is_method_form(node) || continue
        signature = first(child_nodes(node))
        call = signature_call(signature)
        isnothing(call) || push!(signatures, call)
    end
    sites = JS.SyntaxNode[]
    call_sites!(sites, file.scan, file.tree, name, signatures)
end

function call_sites!(sites, scan::FileScan, node, name, signatures)
    kind = JS.kind(node)
    (kind == K"import" || kind == K"using" || kind == K"quote") && return sites
    is_global_name(scan, node, name) && push!(sites, node)
    children = child_nodes(node)
    isnothing(children) && return sites
    if kind == K"call" || kind == K"dotcall"
        callee = callee_node(node)
        is_called = !isnothing(callee) && is_global_name(scan, callee, name)
        is_called && !(node in signatures) && push!(sites, node)
        for child in children
            is_called && child === callee && continue
            call_sites!(sites, scan, child, name, signatures)
        end
    elseif kind == K"."
        # `x.name` reads a field: only the object is a read
        call_sites!(sites, scan, first(children), name, signatures)
    else
        for child in children
            call_sites!(sites, scan, child, name, signatures)
        end
    end
    sites
end

# Whether a file of another module reaches the producer via a qualified path, import clause, or shared binding owner
function reaches_producer(file::FileNode, root::Module, producer::NamedTupleProducer, qualified)
    is_qualified = (file.mod, producer.owner, file.path, producer.name) in qualified
    is_qualified && return true
    producing = loaded_module(root, producer.owner)
    isnothing(producing) && return false
    reading = loaded_module(root, file.mod)
    isnothing(reading) && return false
    binding_owner(reading, producer.name) === producing
end

# The files that keep what the producer hands back, sorted; outer destructuring leaves a nested named tuple open
function keeping_files(index::SourceIndex, root::Module, producer::NamedTupleProducer, producer_paths::Set{String},
                       is_nested::Bool, qualified)
    kept = Set{String}()
    for file in index.files
        file.path in producer_paths && continue
        reads = producer.name in file.scan.modrefs ||
                any(read_names -> producer.name in read_names, values(file.scan.refs))
        reads || continue
        is_same = file.mod === producer.owner
        is_same || reaches_producer(file, root, producer, qualified) || continue
        sites = call_sites(file, producer.name)
        is_ended = site -> is_same && !is_nested && JS.kind(site) == K"call" && is_destructured(site)
        all(is_ended, sites) && continue
        push!(kept, file.path)
    end
    sort!(collect(kept))
end

# Each (from, to, file, name) a qualified path or an import clause of the index reads
function qualified_reads(index::SourceIndex)
    reads = Set{Tuple{Symbol,Symbol,String,Symbol}}()
    for ref in index.refs, name in ref.names
        push!(reads, (ref.from, ref.to, ref.file, name))
    end
    reads
end

function check_named_tuple_crossings(index::SourceIndex, root::Module, modules::Vector{Module},
                                     allowed::Vector{Tuple{String,Symbol}})
    producers = named_tuple_producers(index, root)
    handing = Set((producer.path, producer.name) for producer in producers)
    findings = Finding[]
    for pair in allowed
        pair in handing && continue
        detail = string(pair[2]) * " is allowed to hand back a named tuple and hands back none"
        stale = stale_finding(index, root, pair, detail, Pair{Symbol,String}[])
        push!(findings, stale)
    end
    grouped = Dict{Tuple{Symbol,Symbol},Vector{NamedTupleProducer}}()
    order = Tuple{Symbol,Symbol}[]
    for producer in producers
        key = (producer.owner, producer.name)
        if !haskey(grouped, key)
            grouped[key] = NamedTupleProducer[]
            push!(order, key)
        end
        push!(grouped[key], producer)
    end
    qualified = qualified_reads(index)
    for key in order
        group = grouped[key]
        any(member -> (member.path, member.name) in allowed, group) && continue
        first_producer = first(group)
        producer_paths = Set{String}(member.path for member in group)
        is_nested = any(member -> member.is_nested, group)
        kept = keeping_files(index, root, first_producer, producer_paths, is_nested, qualified)
        is_published = is_published_name(root, modules, first_producer.owner, first_producer.name)
        isempty(kept) && !is_published && continue
        evidence = Pair{Symbol,String}[
            :fields => first_producer.fields,
            :called_in => join(kept, ","),
            :published => string(is_published),
            :nested => string(is_nested),
        ]
        symbol = string(first_producer.name)
        detail = if !isempty(kept)
            is_nested ? "hands back a nested named tuple another file keeps" :
            "hands back a named tuple another file keeps"
        else
            is_nested ? "published function hands back a nested named tuple" :
            "published function hands back a named tuple"
        end
        finding = Finding(first_producer.owner, :named_tuple_crossing, first_producer.path, symbol,
                          first_producer.line, detail, evidence)
        push!(findings, finding)
    end
    findings
end
