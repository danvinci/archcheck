# Direct file writes: raw writes, opens, moves, copies, temps and path pipelines outside declared staging wrappers

"""Configured through `gate(...; checks)` with optional `stagers` (staging wrapper names whose callback's first parameter is an allowed staging path), `allowed` `(repo-relative path, definition name)` pairs, `exempt_dirs` path prefixes, and indexed `dirs` beyond src/. Flags write/append `open`, path-targeted `write`, `mktemp`, `mktempdir`, `mv`, `cp`, and `pipeline` redirecting to a path as `direct_file_write`; an unused `allowed` entry is a `stale_allowance`"""
struct FileWrites{S<:NTuple{K,Symbol} where K, A<:NTuple{N,Tuple{String,Symbol}} where N, E<:NTuple{M,String} where M} <: Check
    stagers::S            # staging wrapper callees whose callback's first parameter may be written directly
    allowed::A            # (repo-relative path, definition name) pairs allowed to write or move directly
    exempt_dirs::E        # path prefixes skipped entirely
    dirs::Vector{String}  # indexed entry directories beyond src/ whose scripts the rule checks
end

function FileWrites(;
                    @nospecialize(stagers = ()),
                    @nospecialize(allowed = ()),
                    @nospecialize(exempt_dirs = ()),
                    dirs::Vector{String} = String[])
    stager_names = ntuple(position -> Symbol(stagers[position]), length(stagers))
    pairs = definition_pairs(allowed)
    prefixes = ntuple(position -> String(exempt_dirs[position]), length(exempt_dirs))
    FileWrites(stager_names, pairs, prefixes, dirs)
end

kinds(::FileWrites) = (:direct_file_write => :advisory, :stale_allowance => :error)

# Walk state for one file or entry script, sharing `ReadShared`'s inference caches
struct FileWriteWalk{R}
    mod::Symbol                               # owning module key or :Entry
    path::String                              # repo-relative path
    state::R                                  # typed scope state for resolving paths and callees
    stagers::Set{Symbol}                      # configured stager callee names
    staged_params::Base.IdSet{JS.SyntaxNode}  # declaring nodes of stager callback path parameters
    reported::Base.IdSet{JS.SyntaxNode}       # calls already reported, which a second walk of a loop body reaches again
    findings::Vector{Finding}                 # collected direct_file_write findings
end

# Positional arguments of a call excluding `parameters`, keyword `=` entries, and trailing `do` blocks
function write_positional_args(call::JS.SyntaxNode)
    args = JS.SyntaxNode[]
    for arg in positional_arguments(call)
        kind = JS.kind(arg)
        (kind == K"=" || kind == K"do") && continue
        push!(args, arg)
    end
    args
end

# All keyword `(name, value_node)` pairs of a call from both `parameters` and positional-area `=` forms
function call_keyword_pairs(call::JS.SyntaxNode)
    pairs = Tuple{Symbol,JS.SyntaxNode}[]
    children = child_nodes(call)
    child_count(children) < 2 && return pairs
    for child in children[2:end]
        kind = JS.kind(child)
        if kind == K"parameters"
            params = child_nodes(child)
            isnothing(params) && continue
            for param in params
                add_keyword_pair!(pairs, param)
            end
        elseif kind == K"="
            add_keyword_pair!(pairs, child)
        end
    end
    pairs
end

function add_keyword_pair!(pairs::Vector{Tuple{Symbol,JS.SyntaxNode}}, node::JS.SyntaxNode)
    if JS.kind(node) == K"="
        parts = child_nodes(node)
        child_count(parts) == 2 || return
        key = node_symbol(parts[1])
        isnothing(key) || push!(pairs, (key, parts[2]))
        return
    end
    key = node_symbol(node)
    isnothing(key) || push!(pairs, (key, node))
end

# Whether `call` passes `wanted = true` as a keyword argument
function has_true_keyword(call::JS.SyntaxNode, wanted::Symbol)
    for (key, value) in call_keyword_pairs(call)
        key === wanted && value.val === true && return true
    end
    false
end

# Callback node passed to `call`: trailing `do` block, or first positional `->` / anonymous `function`
function call_callback(call::JS.SyntaxNode)
    children = child_nodes(call)
    child_count(children) < 2 && return nothing
    for child in children[2:end]
        JS.kind(child) == K"do" && return child
    end
    args = write_positional_args(call)
    isempty(args) && return nothing
    first_arg = first(args)
    first_kind = JS.kind(first_arg)
    (first_kind == K"->" || first_kind == K"function") ? first_arg : nothing
end

# Record declaring node of a stager callback's first parameter so writes to it stay allowed
function register_stager_param!(walk::FileWriteWalk, call::JS.SyntaxNode, callee_sym)
    isnothing(callee_sym) && return
    callee_sym in walk.stagers || return
    callback = call_callback(call)
    isnothing(callback) && return
    children = child_nodes(callback)
    child_count(children) < 2 && return
    params = JS.SyntaxNode[]
    _argname!(params, children[1])
    isempty(params) || push!(walk.staged_params, first(params))
end

# Whether `target` resolves to a stager's own callback staging-path parameter
function is_staged_target(walk::FileWriteWalk, target::JS.SyntaxNode)
    binding = local_binding(walk.state.scan, target)
    !isnothing(binding) && binding in walk.staged_params
end

# Whether `member` is a string type, or a string array when broadcast
function is_path_type(@nospecialize(member), is_broadcast::Bool)
    member <: AbstractString && return true
    is_broadcast && member <: AbstractArray && eltype(member) <: AbstractString
end

# Whether `target` is proven to be a filesystem path (a string literal or a receiver typed `<: AbstractString`)
function is_path_target(walk::FileWriteWalk, scope::ScopeTypes, target::JS.SyntaxNode, is_broadcast::Bool = false)
    JS.kind(target) == K"string" && return true
    inferred = receiver_type(walk.state, scope, target)
    if isnothing(inferred)
        inferred = value_type(walk.state, target)
    end
    inferred isa Type || return false
    members = union_members(inferred)
    held = filter(member -> member !== Nothing, members)
    are_all_paths = all(member -> is_path_type(member, is_broadcast), held)
    !isempty(held) && are_all_paths
end

# `Base.open`'s mode strings that write or append
const WRITE_MODES = ("w", "a", "r+", "w+", "a+")

# Whether `node` is a string literal naming a write or append open mode
is_write_mode_literal(node::JS.SyntaxNode) = static_string(node) in WRITE_MODES

# Whether a `Base.open` call targets a command pipeline rather than a filesystem path
function is_cmd_target(walk::FileWriteWalk, scope::ScopeTypes, target::JS.SyntaxNode)
    kind = JS.kind(target)
    kind == K"cmdstring" && return true
    if kind == K"call"
        callee = called_global(walk.state.scan, walk.state.mod, target)
        is_cmd_call = callee === Base.pipeline || callee === Base.Cmd || callee === Base.setenv || callee === Base.addenv
        is_cmd_call && return true
    end
    inferred = receiver_type(walk.state, scope, target)
    inferred isa Type && inferred <: Base.AbstractCmd
end

# Whether `call` passes a non-false write/append/truncate/create keyword to `open`
function has_open_write_kw(call::JS.SyntaxNode)
    for (key, value) in call_keyword_pairs(call)
        is_write_kw = key === :write || key === :append || key === :truncate || key === :create
        is_write_kw && value.val !== false && return true
    end
    false
end

# Proven write target of a `Base.open` call, or nothing for read-only or unproven calls
function open_write_target(walk::FileWriteWalk, scope::ScopeTypes, call::JS.SyntaxNode)
    args = write_positional_args(call)
    isempty(args) && return nothing
    children = child_nodes(call)
    has_do = any(child -> JS.kind(child) == K"do", children)
    target = nothing
    if !has_do && length(args) >= 3 && is_write_mode_literal(args[3])
        target = args[2]
    elseif length(args) >= 2 && is_write_mode_literal(args[2])
        target = args[1]
    elseif has_open_write_kw(call)
        first_kind = JS.kind(args[1])
        is_fn_first = !has_do && length(args) >= 2 && (first_kind == K"->" || first_kind == K"function")
        target = is_fn_first ? args[2] : args[1]
    end
    isnothing(target) && return nothing
    is_cmd_target(walk, scope, target) ? nothing : target
end

# Proven write target of a `Base.Filesystem.open` call (anything other than resolved `JL_O_RDONLY`)
function fs_open_write_target(walk::FileWriteWalk, call::JS.SyntaxNode)
    args = write_positional_args(call)
    length(args) >= 2 || return nothing
    flags = global_value(walk.state.scan, walk.state.mod, args[2])
    flags === FILESYSTEM_RDONLY && return nothing
    first(args)
end

function record_write_finding!(walk::FileWriteWalk, node::JS.SyntaxNode, op::String, evidence_extra = Pair{Symbol,String}[])
    node in walk.reported && return
    push!(walk.reported, node)
    form = enclosing_form(node)
    owner = owner_name(form, "")
    line = source_line(node)
    evidence = Pair{Symbol,String}[:op => op]
    append!(evidence, evidence_extra)
    detail = "writes or moves a filesystem path directly outside a declared staging wrapper"
    push!(walk.findings, Finding(walk.mod, :direct_file_write, walk.path, owner, line, detail, evidence))
end

# Inspect one call or broadcast for direct file writes, moves, copies, temps, or path pipelines
function check_write_call!(walk::FileWriteWalk, scope::ScopeTypes, call::JS.SyntaxNode)
    is_quoted(call) && return
    naming = called_name(call)
    callee_sym = isnothing(naming) ? nothing : naming.callee
    register_stager_param!(walk, call, callee_sym)
    callee = called_global(walk.state.scan, walk.state.mod, call)
    isnothing(callee) && return
    if callee === Base.mv || callee === Base.cp
        is_forced = has_true_keyword(call, :force)
        op = string(nameof(callee))
        record_write_finding!(walk, call, op, [:force => string(is_forced)])
        return
    end
    if callee === Base.mktemp || callee === Base.mktempdir
        op_name = string(nameof(callee))
        record_write_finding!(walk, call, op_name)
        return
    end
    if callee === Base.open
        target = open_write_target(walk, scope, call)
        isnothing(target) && return
        is_staged_target(walk, target) && return
        record_write_finding!(walk, call, "open")
        return
    end
    if callee === FILESYSTEM_OPEN
        target = fs_open_write_target(walk, call)
        isnothing(target) && return
        is_staged_target(walk, target) && return
        record_write_finding!(walk, call, "open")
        return
    end
    if callee === Base.write
        args = write_positional_args(call)
        isempty(args) && return
        target = first(args)
        is_staged_target(walk, target) && return
        is_broadcast = JS.kind(call) == K"dotcall"
        is_path_target(walk, scope, target, is_broadcast) || return
        record_write_finding!(walk, call, "write")
        return
    end
    if callee === Base.pipeline
        args = write_positional_args(call)
        sinks = args[2:end]
        for (key, value) in call_keyword_pairs(call)
            is_redirect = key === :stdout || key === :stderr
            is_redirect && push!(sinks, value)
        end
        unstaged = filter(sink -> !is_staged_target(walk, sink), sinks)
        has_path_sink = any(sink -> is_path_target(walk, scope, sink), unstaged)
        has_path_sink && record_write_finding!(walk, call, "pipeline")
    end
end

walk_state(walk::FileWriteWalk) = walk.state

function visit_scoped_node!(walk::FileWriteWalk, scope::ScopeTypes, node::JS.SyntaxNode, kind, _children)
    is_call = kind == K"call" || kind == K"dotcall"
    is_call && check_write_call!(walk, scope, node)
    false
end

function scan_file_writes(mod::Symbol, path::String, tree::JS.SyntaxNode, scan::FileScan,
                          ns::Union{Module,ScriptNames}, shared::ReadShared, stagers::Set{Symbol})
    state = ReadState(ns, scan, shared.project, shared.structs, shared.inferred, shared.declared, shared.steps)
    staged_params = Base.IdSet{JS.SyntaxNode}()
    reported = Base.IdSet{JS.SyntaxNode}()
    walk = FileWriteWalk(mod, path, state, stagers, staged_params, reported, Finding[])
    scope = ScopeTypes()
    walk_typed_scope!(walk, scope, tree)
    walk.findings
end

# One compiled run for every stager, allowlist, and exempt-dir length
function run(@nospecialize(check::FileWrites), ctx)
    scripts = indexed_entry_scripts(ctx.index, check.dirs)
    for prefix in check.exempt_dirs
        require_covered(ctx.index, scripts, prefix)
    end
    shared = read_shared(ctx.mods, ctx.recorded, ctx.structs)
    stagers = Set{Symbol}(check.stagers)
    findings = Finding[]
    for file in ctx.index.files
        any(prefix -> is_under(file.path, prefix), check.exempt_dirs) && continue
        home = get(shared.by_key, file.mod, nothing)
        isnothing(home) && continue
        append!(findings, scan_file_writes(file.mod, file.path, file.tree, file.scan, home, shared, stagers))
    end
    for entry in scripts
        path = entry_relpath(ctx.index.repo, entry.path)
        any(prefix -> is_under(path, prefix), check.exempt_dirs) && continue
        append!(findings, scan_file_writes(entry.owner, path, entry.tree, entry.scan, entry.names, shared, stagers))
    end
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    stale_text(name) = string(name) * " is allowed to write files directly and makes no direct file write"
    filter_allowed_definitions(ctx.index, ctx.root, findings, allowed, stale_text)
end
