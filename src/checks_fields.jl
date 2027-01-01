# foreign-field: a field read on another module's struct, unless a public type documents the field. Receivers are
# typed by annotations, aliases, field chains, loops over a typed collection, and inference when it gives one concrete
# type.

# Annotations from the signature, on a fresh type dict. The signature's default values stay unread.
function method_types(state, node, outer)
    types = copy(outer)
    children = child_nodes(node)
    child_count(children) == 0 && return types
    sig = first(children)
    typevars = Symbol[]
    where_vars!(typevars, sig)
    parts = call_parts(sig)
    isnothing(parts) && return types
    if JS.kind(parts.head) == K"::"
        bind_annotated!(state, types, parts.head, typevars)
    end
    for arg in parts.arguments
        if JS.kind(arg) == K"parameters"
            parameters = child_nodes(arg)
            isnothing(parameters) && continue
            for item in parameters
                bind_annotated!(state, types, item, typevars)
            end
        else
            bind_annotated!(state, types, arg, typevars)
        end
    end
    types
end

# Default visitor accessor: `ReadState` is its own state; other typed-scope walkers return their held `ReadState`
walk_state(state::ReadState) = state

# Bind any type-annotated parameters of a closure (`->` or `do`) into its inner scope
function bind_closure_params!(state, inner::ScopeTypes, head::JS.SyntaxNode)
    if JS.kind(head) == K"tuple"
        parts = child_nodes(head)
        isnothing(parts) && return
        for part in parts
            bind_annotated!(state, inner, part, Symbol[])
        end
        return
    end
    bind_annotated!(state, inner, head, Symbol[])
end

# The first child is a signature or an iterator clause. Field reads start at the next child.
function walk_tail!(visitor, scope, node)
    children = child_nodes(node)
    isnothing(children) && return
    last_index = length(children)::Int
    for index in 2:last_index
        walk_typed_scope!(visitor, scope, children[index])
    end
end

# A method's writes happen when it is called, so no `try` open around its definition sees them
function walk_method!(visitor, scope, node)
    state = walk_state(visitor)
    outer_writes = copy(state.try_writes)
    empty!(state.try_writes)
    typed = method_types(state, node, scope)
    walk_tail!(visitor, typed, node)
    append!(state.try_writes, outer_writes)
    nothing
end

# A closure's assignments stay inside it, and out of any `try` open around it
function walk_closure!(visitor, scope, node)
    state = walk_state(visitor)
    outer_writes = copy(state.try_writes)
    empty!(state.try_writes)
    children = child_nodes(node)
    inner = copy(scope)
    bind_closure_params!(state, inner, children[1])
    walk_typed_scope!(visitor, inner, children[2])
    append!(state.try_writes, outer_writes)
    nothing
end

# Iterator specs bind before the body.
function walk_iterated!(visitor, scope, node, spec_range, body_index)
    children = child_nodes(node)
    for index in spec_range
        bind_iteration!(visitor, scope, children[index])
    end
    walk_typed_scope!(visitor, scope, children[body_index])
end

function walk_for!(visitor, scope, node)
    children = child_nodes(node)
    last_index = length(children)::Int
    spec_end = last_index - 1
    spec_range = 1:spec_end
    walk_iterated!(visitor, scope, node, spec_range, last_index)
end

function walk_generator!(visitor, scope, node)
    children = child_nodes(node)
    last_index = length(children)::Int
    spec_range = 2:last_index
    walk_iterated!(visitor, scope, node, spec_range, 1)
end

function walk_assignment!(visitor, scope, node)
    children = child_nodes(node)
    walk_typed_scope!(visitor, scope, children[2])
    state = walk_state(visitor)
    source = value_source(state, scope, children[2])
    bind_target!(visitor, scope, children[1], source)
end

# One iterator's collection is read in the names already bound. The target is typed after that read.
function bind_iteration!(visitor, scope, node)
    children = child_nodes(node)
    isnothing(children) && return
    kind = JS.kind(node)
    if (kind == K"in" || kind == K"=") && length(children) == 2
        collection = children[2]
        walk_typed_scope!(visitor, scope, collection)
        source = value_source(walk_state(visitor), scope, collection)
        element = nothing
        if !isnothing(source)
            element = Deferred(IteratedStep{Deferred}(source))
        end
        bind_target!(visitor, scope, children[1], element)
        return
    end
    if kind == K"iteration"
        for child in children
            bind_iteration!(visitor, scope, child)
        end
        return
    end
    if kind == K"filter"
        bind_iteration!(visitor, scope, first(children))
        walk_tail!(visitor, scope, node)
        return
    end
    walk_typed_scope!(visitor, scope, node)
end

# Unspecialized: the source is a type, a deferred value, or nothing, and each would compile its own walk.
function bind_target!(visitor, scope, target, @nospecialize(source))
    state = walk_state(visitor)
    kind = JS.kind(target)
    if target.val isa Symbol
        key = type_key(state, target)
        if isnothing(source)
            delete!(scope, key)
        else
            bind!(state, scope, key, source)
        end
        return
    end
    if kind == K"::"
        bind_annotated!(state, scope, target, Symbol[])
        return
    end
    if kind == K"tuple"
        parts = child_nodes(target)
        isnothing(parts) && return
        kinds = [JS.kind(part) for part in parts]
        has_spread = K"..." in kinds || K"parameters" in kinds
        is_positional = !isnothing(source) && !has_spread
        for index in eachindex(parts)
            element = nothing
            if is_positional
                element = Deferred(TupleStep{Deferred}(source, index))
            end
            bind_target!(visitor, scope, parts[index], element)
        end
        return
    end
    identifiers = JS.SyntaxNode[]
    _argname!(identifiers, target)
    for identifier in identifiers
        key = type_key(state, identifier)
        delete!(scope, key)
    end
    walk_typed_scope!(visitor, scope, target)
end

function record_read!(state, scope, node)
    children = child_nodes(node)
    receiver = first(children)
    member = last(children)
    outcome = receiver_type(state, scope, receiver)
    isnothing(outcome) && return
    line = source_line(node)
    written = JS.sourcetext(receiver)
    typed = typed_part(outcome)
    isnothing(typed) || push!(state.reads, FieldRead(typed, member.val, line, written))
    text = String(written)
    for call in undeclared_calls(outcome)
        read = UndeclaredRead(call.callee, call.methods, member.val, line, text)
        push!(state.undeclared, read)
    end
end

function walk_field!(state, scope, node)
    record_read!(state, scope, node)
    base = child -> walk_typed_scope!(state, scope, child)
    walk_dot_base!(base, node)
end

function walk_children!(visitor, scope, node)
    children = child_nodes(node)
    isnothing(children) && return
    for child in children
        walk_typed_scope!(visitor, scope, child)
    end
end

# Visit each statement of a block that some path reaches; returns whether a path falls through the block's end
function visit_reached!(visit::F, block) where {F}
    statements = child_nodes(block)
    isnothing(statements) && return true
    is_open = true
    for statement in statements
        if !is_open && JS.kind(statement) == K"macrocall" && is_label_call(statement)
            # A `@goto` reaches a bare `@label name` even where the statement before it never falls through
            parts = child_nodes(statement)
            is_open = length(parts) == 2 && !isnothing(node_symbol(last(parts)))
        end
        is_open || continue
        visit(statement)
        is_open = !always_exits(statement)
    end
    is_open
end

# The block a `try` runs in its `catch`, `else` or `finally` clause; nothing when it writes no such clause
function clause_block(node, kind)
    for part in child_nodes(node)
        JS.kind(part) == kind && return last(child_nodes(part))
    end
    nothing
end

# Whether `node` leaves no way to fall through: a return, a throw, a loop jump or a closed `try`
function always_exits(node::JS.SyntaxNode)
    kind = JS.kind(node)
    (kind == K"return" || kind == K"break" || kind == K"continue") && return true
    if kind == K"call"
        naming = called_name(node)
        isnothing(naming) && return false
        callee = naming.callee
        return callee === :throw || callee === :error || callee === :rethrow
    end
    kind == K"block" && return !visit_reached!(Returns(nothing), node)
    if kind == K"try"
        # A `try` falls through by its body and `else`, or by its `catch`, and only where its `finally` does
        cleanup = clause_block(node, K"finally")
        !isnothing(cleanup) && always_exits(cleanup) && return true
        handler = clause_block(node, K"catch")
        !isnothing(handler) && !always_exits(handler) && return false
        always_exits(first(child_nodes(node))) && return true
        otherwise = clause_block(node, K"else")
        return !isnothing(otherwise) && always_exits(otherwise)
    end
    if is_branch_kind(kind)
        children = child_nodes(node)
        child_count(children) >= 3 || return false
        return always_exits(children[2]) && always_exits(children[3])
    end
    false
end

# Merge live branch arms into `scope`, preserving every arm's binding lazily via `Union` or `BranchStep`
function join_branch_scopes!(scope::ScopeTypes, arms::Vector{ScopeTypes})
    isempty(arms) && return scope
    keys_seen = Base.IdSet{TypeKey}()
    for key in keys(scope)
        push!(keys_seen, key)
    end
    for arm in arms, key in keys(arm)
        push!(keys_seen, key)
    end
    distinct = Union{Type,Deferred}[]
    for key in keys_seen
        empty!(distinct)
        for arm in arms
            haskey(arm, key) || continue
            val = arm[key]
            any(seen -> seen === val, distinct) && continue
            push!(distinct, val)
        end
        if isempty(distinct)
            delete!(scope, key)
        else
            scope[key] = joined_binding(distinct)
        end
    end
    scope
end

# Collect each non-exiting arm's scope for an `if` / `elseif` chain, plus fallthrough when no `else` exists
function walk_if_arms!(arms::Vector{ScopeTypes}, visitor, incoming::ScopeTypes, node::JS.SyntaxNode)
    children = child_nodes(node)
    child_count(children) >= 2 || return
    walk_typed_scope!(visitor, incoming, children[1])
    then_scope = copy(incoming)
    walk_typed_scope!(visitor, then_scope, children[2])
    always_exits(children[2]) || push!(arms, then_scope)
    if length(children) >= 3
        other = children[3]
        if JS.kind(other) == K"elseif"
            walk_if_arms!(arms, visitor, copy(incoming), other)
        else
            else_scope = copy(incoming)
            walk_typed_scope!(visitor, else_scope, other)
            always_exits(other) || push!(arms, else_scope)
        end
    else
        push!(arms, copy(incoming))
    end
end

function walk_if!(visitor, scope, node)
    arms = ScopeTypes[]
    walk_if_arms!(arms, visitor, scope, node)
    join_branch_scopes!(scope, arms)
end

function walk_short_circuit!(visitor, scope, node)
    children = child_nodes(node)
    walk_typed_scope!(visitor, scope, children[1])
    right_scope = copy(scope)
    walk_typed_scope!(visitor, right_scope, children[2])
    arms = ScopeTypes[copy(scope)]
    always_exits(children[2]) || push!(arms, right_scope)
    join_branch_scopes!(scope, arms)
end

# Take the jumps written since `walked_from` that `is_target` accepts; the others stay for an enclosing form
function take_jumps!(is_target, jumps::Vector{PendingJump{ScopeTypes}}, walked_from::Int)
    first_written = walked_from + 1
    written = jumps[first_written:end]
    resize!(jumps, walked_from)
    taken = PendingJump{ScopeTypes}[]
    for jump in written
        destination = is_target(jump) ? taken : jumps
        push!(destination, jump)
    end
    taken
end

# A `while true` runs at least once, so entry does not exit it; body-end still feeds a later turn unless the body exits
function walk_loop!(visitor, scope, node, label::Symbol)
    children = child_nodes(node)
    body = last(children)
    jumps = walk_state(visitor).jumps
    walked_from = length(jumps)
    is_while = JS.kind(node) == K"while"
    is_endless = is_while && first(children).val === true
    if is_while
        walk_typed_scope!(visitor, scope, first(children))
        entry_scope = copy(scope)
        walk_typed_scope!(visitor, scope, body)
    else
        entry_scope = copy(scope)
        walk_for!(visitor, scope, node)
    end
    taken = take_jumps!(jump -> jump.label === NO_LABEL || jump.label === label, jumps, walked_from)
    arms = ScopeTypes[jump.scope for jump in taken]
    is_endless || push!(arms, entry_scope)
    end_scope = copy(scope)
    always_exits(body) || push!(arms, end_scope)
    join_branch_scopes!(scope, arms)
end

# A `@label` block ends at its body's end or at a `break` that targets it; Julia rejects a `continue` that would
function walk_labelled_block!(visitor, scope, block, label::Symbol)
    jumps = walk_state(visitor).jumps
    walked_from = length(jumps)
    walk_typed_scope!(visitor, scope, block)
    taken = take_jumps!(jump -> jump.label === label, jumps, walked_from)
    isempty(taken) && return
    arms = ScopeTypes[jump.scope for jump in taken]
    end_scope = copy(scope)
    always_exits(block) || push!(arms, end_scope)
    join_branch_scopes!(scope, arms)
end

# Whether a macro call is `@label`, bare or qualified
function is_label_call(node)
    head = first(child_nodes(node))
    name_node = JS.kind(head) == K"." ? last(child_nodes(head)) : head
    named_symbol(name_node) === Symbol("@label")
end

# `@label` wraps a loop or a block, under a name when it has two arguments
function walk_label!(visitor, scope, node)
    children = child_nodes(node)
    form = last(children)
    written = length(children) == 3 ? node_symbol(children[2]) : nothing
    label = isnothing(written) ? NO_LABEL : written
    kind = JS.kind(form)
    (kind == K"for" || kind == K"while") && return walk_loop!(visitor, scope, form, label)
    walk_labelled_block!(visitor, scope, form, label)
end

# A `break` or `continue` keeps its scope for the loop or block it targets; `_` names the innermost one
function walk_jump!(visitor, scope, node)
    walk_children!(visitor, scope, node)
    children = child_nodes(node)
    written = child_count(children) == 0 ? nothing : node_symbol(first(children))
    label = (isnothing(written) || written === :_) ? NO_LABEL : written
    jump = PendingJump(label, copy(scope))
    push!(walk_state(visitor).jumps, jump)
    nothing
end

# Per-node hook for `walk_typed_scope!`: returns true when it already walked `node`'s children
function visit_scoped_node!(state::ReadState, scope::ScopeTypes, node::JS.SyntaxNode, kind, children)
    if kind == K"." && length(children) == 2 && children[2].val isa Symbol
        walk_field!(state, scope, node)
        return true
    end
    false
end

# A `catch` may see any binding the body held, and a `finally` any the whole `try` held
function walk_try!(visitor, scope, node)
    state = walk_state(visitor)
    body = first(child_nodes(node))
    handler = clause_block(node, K"catch")
    otherwise = clause_block(node, K"else")
    cleanup = clause_block(node, K"finally")
    push!(state.try_writes, copy(scope))
    walk_typed_scope!(visitor, scope, body)
    caught = copy(last(state.try_writes))
    arms = ScopeTypes[]
    if !always_exits(body)
        isnothing(otherwise) || walk_typed_scope!(visitor, scope, otherwise)
        is_open = isnothing(otherwise) || !always_exits(otherwise)
        is_open && push!(arms, copy(scope))
    end
    if !isnothing(handler)
        walk_typed_scope!(visitor, caught, handler)
        always_exits(handler) || push!(arms, caught)
    end
    join_branch_scopes!(scope, arms)
    # An enclosing `try` sees everything this one held, and `finally` writes straight into it
    held = pop!(state.try_writes)
    if !isempty(state.try_writes)
        enclosing = last(state.try_writes)
        join_branch_scopes!(enclosing, ScopeTypes[enclosing, held])
    end
    isnothing(cleanup) && return
    # A `return` or `break` also runs `finally` on the body's bindings, yet what it writes then does not fall through
    completed = isempty(arms) ? copy(scope) : scope
    # A first walk reads what an exception may leave, where that differs from the body's bindings
    is_same = length(held) == length(completed) &&
              all(pair -> get(completed, pair.first, nothing) === pair.second, held)
    is_same || walk_typed_scope!(visitor, held, cleanup)
    walk_typed_scope!(visitor, completed, cleanup)
    nothing
end

function walk_typed_scope!(visitor, scope, node)
    kind = JS.kind(node)
    (kind == K"break" || kind == K"continue") && return walk_jump!(visitor, scope, node)
    children = child_nodes(node)
    isnothing(children) && return
    kind == K"quote" && return
    # A statement no path reaches holds no read and no write
    kind == K"block" && return visit_reached!(statement -> walk_typed_scope!(visitor, scope, statement), node)
    kind == K"try" && return walk_try!(visitor, scope, node)
    is_method_form(node) && return walk_method!(visitor, scope, node)
    if (kind == K"->" || kind == K"do") && length(children) >= 2
        return walk_closure!(visitor, scope, node)
    end
    if is_branch_kind(kind) && length(children) >= 2
        return walk_if!(visitor, scope, node)
    end
    if (kind == K"&&" || kind == K"||") && length(children) == 2
        return walk_short_circuit!(visitor, scope, node)
    end
    if (kind == K"for" || kind == K"while") && length(children) >= 2
        return walk_loop!(visitor, scope, node, NO_LABEL)
    end
    kind == K"macrocall" && is_label_call(node) && return walk_label!(visitor, scope, node)
    if kind == K"generator" && length(children) >= 2
        return walk_generator!(visitor, scope, node)
    end
    if kind == K"=" && length(children) == 2 && !is_sig(children[1])
        return walk_assignment!(visitor, scope, node)
    end
    visit_scoped_node!(visitor, scope, node, kind, children) && return
    if holds_values(kind)
        for child in value_children(node)
            walk_typed_scope!(visitor, scope, child)
        end
        return
    end
    walk_children!(visitor, scope, node)
end

# Every field read in a parsed tree on a typed receiver or an undeclared package call, in its module or script namespace
function field_reads(
    tree::JS.SyntaxNode,
    scan::FileScan,
    mod::Union{Module,ScriptNames},
    project::Set{Module},
    structs::Base.IdSet{DataType},
    inferred::Lockable{InferredTypes},
    declared::Lockable{DeclaredTypes},
    steps::Lockable{IterateSteps},
)
    state = ReadState(mod, scan, project, structs, FieldRead[], UndeclaredRead[], inferred, declared, steps)
    scope = ScopeTypes()
    walk_typed_scope!(state, scope, tree)
    state
end

# A field S's docstring documents. Julia records field docstrings under `:fields` only when S has its own docstring.
function is_documented_field(S::DataType, field)
    home = parentmodule(S)
    entries = recorded_docs(home, nameof(S))
    for entry in entries
        recorded = get(entry.data, :fields, nothing)
        !isnothing(recorded) && haskey(recorded, field) && return true
    end
    false
end

# The read a caller may make of another module's struct: a field a public type documents.
function is_open_read(S::DataType, field)
    home = parentmodule(S)
    is_public = Base.ispublic(home, nameof(S))
    is_public && is_documented_field(S, field)
end

# The read's standing: a declared field of a concrete struct, a property the struct does not declare, or a read
# through an abstract annotation, which no declaration settles.
function read_kind(S::DataType, field)
    isabstracttype(S) && return "abstract"
    hasfield(S, field) ? "field" : "property"
end

# The concrete structs the package's modules define, each once. A hashed set compiles its insert once per type.
function package_structs(mods)
    found = Base.IdSet{DataType}()
    for mod in mods, name in names(mod; all = true)
        isdefined(mod, name) || continue
        value = getfield(mod, name)
        body = declared_datatype(value)
        isnothing(body) && continue
        isabstracttype(body) && continue
        parentmodule(body) === mod && push!(found, body)
    end
    found
end

# Foreign when every concrete declarer is foreign and at least one foreign declarer leaves the field closed
function is_foreign_abstract_read(structs, @nospecialize(annotation), field, reader::Symbol, key_of)
    declarers = 0
    has_closed = false
    for body in structs
        body <: annotation || continue
        hasfield(body, field) || continue
        key_of[parentmodule(body)] == reader && return false
        declarers += 1
        is_open_read(body, field) || (has_closed = true)
    end
    declarers > 0 && has_closed
end

# Whether another module in the package owns at least one concrete struct
function has_foreign_structs(structs, reader::Symbol, key_of)
    for body in structs
        owner = get(key_of, parentmodule(body), nothing)
        !isnothing(owner) && owner != reader && return true
    end
    false
end

# Shared tables for one run over the package's modules
struct ReadShared{I,D,S}
    by_key::Dict{Symbol,Module}      # module key to loaded module
    key_of::Dict{Module,Symbol}      # loaded module to module key
    project::Set{Module}             # loaded modules of the package
    structs::Base.IdSet{DataType}    # concrete structs the package defines
    recorded::RecordedPaths          # repo-relative file paths for loaded methods
    inferred::I                      # outside-function inference cache behind its lock
    declared::D                      # package-function declared-return cache behind its lock
    steps::S                         # iterate-step inference cache behind its lock
end

function read_shared(mods, recorded::RecordedPaths)
    by_key = Dict(module_key(M) => M for M in mods)
    key_of = Dict(M => module_key(M) for M in mods)
    project = Set{Module}(mods)
    structs = package_structs(mods)
    inferred = Lockable(InferredTypes())
    declared = Lockable(DeclaredTypes())
    steps = Lockable(IterateSteps())
    ReadShared(by_key, key_of, project, structs, recorded, inferred, declared, steps)
end

# Earliest defining site among a call's undeclared matching methods, ordered by repo-relative path and line
function first_undeclared_site(matching::Vector{Method}, recorded::RecordedPaths)
    sites = [method_site(method, recorded) for method in matching]
    path, line = minimum(sites)
    (file = path, line = line)
end

# A field read on a value an undeclared package method may return
function undeclared_finding(mod::Symbol, path::String, access::UndeclaredRead, recorded::RecordedPaths)
    site = first_undeclared_site(access.methods, recorded)
    symbol = "$(access.callee).$(access.field)"
    detail = "reads a field on a receiver from a package function with an undeclared return type"
    evidence = Pair{Symbol,String}[
        :callee => access.callee,
        :method_file => site.file,
        :method_line => string(site.line),
        :receiver => access.receiver,
    ]
    Finding(mod, :undeclared_return, path, symbol, access.line, detail, evidence)
end

# Repo-relative normalized path of an indexed entry script
function entry_relpath(repo::String, path::String)
    isabspath(path) ? relpath(path, repo) : normpath(path)
end

# Indexed entry scripts under `dirs`; throws when a configured directory holds no indexed script
function indexed_entry_scripts(index::SourceIndex, dirs::Vector{String})
    selected = EntryCode[]
    isempty(dirs) && return selected
    prefixes = String[]
    for dir in dirs
        prefix = isabspath(dir) ? relpath(dir, index.repo) : normpath(dir)
        push!(prefixes, prefix)
    end
    matched = falses(length(prefixes))
    for entry in index.scripts
        rel = entry_relpath(index.repo, entry.path)
        is_hit = false
        for (idx, prefix) in enumerate(prefixes)
            if is_under(rel, prefix)
                matched[idx] = true
                is_hit = true
            end
        end
        is_hit && push!(selected, entry)
    end
    for (idx, is_ok) in enumerate(matched)
        is_ok || throw(ArgumentError("no indexed script under $(dirs[idx]); pass it in entry_dirs"))
    end
    selected
end

# Whether `member` is a concrete struct declaring `field`
function declares_member_field(@nospecialize(member), field::Symbol)
    struct_type = declared_datatype(member)
    isnothing(struct_type) && return false
    !isabstracttype(struct_type) && hasfield(struct_type, field)
end

# Collect foreign-field and undeclared-return findings from one walked `ReadState`
function collect_foreign_findings!(found::Vector{Finding}, mod::Symbol, path::String, state, shared::ReadShared)
    for access in state.undeclared
        push!(found, undeclared_finding(mod, path, access, shared.recorded))
    end
    for access in state.reads
        members = union_members(access.type)
        has_declaring = length(members) > 1 && any(member -> declares_member_field(member, access.field), members)
        for member in members
            S = declared_datatype(member)
            isnothing(S) && continue
            is_missing_variant = has_declaring && !isabstracttype(S) && !hasfield(S, access.field)
            is_missing_variant && continue
            is_abstract_read = isabstracttype(S)
            if is_abstract_read
                is_foreign_abstract_read(shared.structs, member, access.field, mod, shared.key_of) || continue
            end
            owner = get(shared.key_of, parentmodule(S), nothing)
            is_allowed_read = isnothing(owner) || owner == mod || is_open_read(S, access.field)
            is_allowed_read && continue
            symbol = "$owner.$(nameof(S)).$(access.field)"
            detail = "reads a field of a struct another module owns"
            evidence = [:receiver => access.receiver, :declared => read_kind(S, access.field)]
            push!(found, Finding(mod, :foreign_field, path, symbol, access.line, detail, evidence))
        end
    end
    found
end

# One file's foreign reads, and its reads on values undeclared package methods return, from one walk
function foreign_fields_unit(file::FileNode, shared::ReadShared)
    found = Finding[]
    M = get(shared.by_key, file.mod, nothing)
    isnothing(M) && return found
    has_foreign_structs(shared.structs, file.mod, shared.key_of) || return found
    state = field_reads(file.tree, file.scan, M, shared.project, shared.structs, shared.inferred, shared.declared,
                        shared.steps)
    collect_foreign_findings!(found, file.mod, file.path, state, shared)
end

# One entry script's foreign reads and undeclared-return reads, in its script namespace
function foreign_fields_unit(entry::EntryCode, shared::ReadShared)
    found = Finding[]
    isempty(shared.structs) && return found
    path = entry_relpath(shared.recorded.repo, entry.path)
    state = field_reads(entry.tree, entry.scan, entry.names, shared.project, shared.structs, shared.inferred,
                        shared.declared, shared.steps)
    collect_foreign_findings!(found, entry.owner, path, state, shared)
end

# Each file and configured script read on its own task, sharing caches behind locks and one specialization
function check_foreign_fields(index::SourceIndex, mods, recorded::RecordedPaths; dirs::Vector{String} = String[])
    shared = read_shared(mods, recorded)
    scripts = indexed_entry_scripts(index, dirs)
    units = Union{FileNode,EntryCode}[index.files; scripts]
    per_unit = ordered_results(foreign_fields_unit, Vector{Finding}, units, shared)
    foldl(append!, per_unit; init = Finding[])
end
