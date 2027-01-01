# A parameterized check a package configures: who may reference a name.

"""Configured through `gate(...; checks)` with guarded names or resolved objects, the definitions allowed to reference them, directories to skip, and optional indexed `dirs` beyond src/. A reference from any other definition is a finding, cited at its first such reference, and so is one in load-time code outside every definition; type annotations in method signatures and type definitions stay uncounted, and an allowed definition that references none of the guarded callees is a stale allowance"""
struct CallerAllowlist{C<:Tuple, A<:NTuple{M,Tuple{String,Symbol}} where M, E<:NTuple{K,String} where K} <: Check
    callees::C            # symbol names or resolved objects a body may reference only from an allowed def
    allowed::A            # (repo-relative path, def name) pairs that may reference them
    exempt_dirs::E        # path prefixes skipped entirely
    dirs::Vector{String}  # indexed entry directories beyond src/ whose scripts the rule checks
end

# The (path, definition name) pairs a check stores, compiled once for every allowlist length
function definition_pairs(@nospecialize(written))
    ntuple(length(written)) do position
        pair = written[position]
        (String(pair[1]), Symbol(pair[2]))
    end
end

# Validates optional module subtrees for duplicates before storing them on a check
function checked_subtrees(@nospecialize(modules::Tuple), label::String)
    allunique(modules) || throw(ArgumentError("$label names a module twice: $modules"))
    modules
end

# Package modules covered by optional module subtrees; empty selects every package module
function scoped_modules(ctx, @nospecialize(checked::Tuple), label::String)
    modules = package_modules(ctx)
    roots = collect(Module, checked)
    for mod in roots
        mod in modules || throw(ArgumentError("$label names $mod, which is not one of the package's modules"))
    end
    isempty(roots) && return modules
    in_subtree(mod) = any(root_mod -> encloses(root_mod, mod), roots)
    filter(in_subtree, modules)
end

function normalize_callee(@nospecialize(item))
    item isa Symbol && return item
    item isa AbstractString && return Symbol(item)
    item
end

function CallerAllowlist(
    @nospecialize(callees),
    @nospecialize(allowed),
    @nospecialize(exempt_dirs = ());
    dirs::Vector{String} = String[],
)
    targets = ntuple(position -> normalize_callee(callees[position]), length(callees))
    pairs = definition_pairs(allowed)
    prefixes = ntuple(position -> String(exempt_dirs[position]), length(exempt_dirs))
    CallerAllowlist(targets, pairs, prefixes, dirs)
end

kinds(@nospecialize(::CallerAllowlist)) = (:unlisted_caller => :error, :stale_allowance => :error)

# Every exempt directory must cover at least one indexed source or configured script
function require_covered(index::SourceIndex, scripts::Vector{EntryCode}, directory::String)
    for file in index.files
        is_under(file.path, directory) && return
    end
    for entry in scripts
        rel = entry_relpath(index.repo, entry.path)
        is_under(rel, directory) && return
    end
    message = "no indexed file under " * directory
    throw(ArgumentError(message))
end

# Symbol name under which a callee target appears in findings and evidence
callee_display_name(item::Symbol) = item
callee_display_name(@nospecialize(item)) = callee_symbol(item)

# Split guarded callees into bare-name matches and an identity set of resolved objects
function split_callee_targets(@nospecialize(callees::Tuple))
    symbol_names = Set{Symbol}()
    object_targets = Base.IdSet{Any}()
    for item in callees
        if item isa Symbol
            push!(symbol_names, item)
        else
            push!(object_targets, item)
        end
    end
    (symbols = symbol_names, objects = object_targets)
end

# Constant value a NameRead refers to when resolved in `home`; nothing when unresolved
function resolved_read_value(read::NameRead, home)
    if is_member(read)
        through = read.through
        isnothing(through) && return nothing
        is_bound = isdefined(through, read.name) && isconst(through, read.name)
        return is_bound ? getfield(through, read.name) : nothing
    end
    isnothing(home) && return nothing
    constant_value(home, (read.name,))
end

# Whether `read` matches one of the configured symbol or resolved-object callees by identity
function matches_guarded_read(read::NameRead, home, symbol_names::Set{Symbol}, object_targets::Base.IdSet{Any})
    read.name in symbol_names && return true
    isempty(object_targets) && return false
    resolved = resolved_read_value(read, home)
    !isnothing(resolved) && (resolved in object_targets)
end

# Each guarded name each definition's code reads, with the line of its first read there
function definition_reads(scan::FileScan, home, symbol_names::Set{Symbol}, object_targets::Base.IdSet{Any})
    found = Dict{Symbol,Dict{Symbol,Int}}()
    for read in scan.reads
        (read.in_signature || read.in_type_annotation) && continue
        is_local_read(read) && continue
        isnothing(read.def) && continue
        matches_guarded_read(read, home, symbol_names, object_targets) || continue
        lines = get!(Dict{Symbol,Int}, found, read.def)
        get!(lines, read.name, read.line)
    end
    found
end

# Each guarded name a file's load-time code reads outside every definition, with the line of its first read there
function load_time_reads(scan::FileScan, home, symbol_names::Set{Symbol}, object_targets::Base.IdSet{Any})
    found = Dict{Symbol,Int}()
    for read in scan.reads
        isnothing(read.def) || continue
        read.is_quoted && continue
        read.is_naming && continue
        matches_guarded_read(read, home, symbol_names, object_targets) || continue
        get!(found, read.name, read.line)
    end
    found
end

# The check judges a reference, a call or a bound value alike; load-time code uses the empty symbol
function unlisted_finding(mod::Symbol, path::String, symbol::String, line::Int, referenced)
    ordered = sort!(collect(referenced); by = string)
    listed = join(ordered, " ")
    prose = join(ordered, ", ")
    place = isempty(symbol) ? "load-time code" : symbol
    detail = place * " references " * prose
    evidence = [:references => listed]
    Finding(mod, :unlisted_caller, path, symbol, line, detail, evidence)
end

# An allowed (path, definition) pair the code does not use; cites its file's module or :Entry for scripts
function stale_finding(index::SourceIndex, root::Module, pair, detail, evidence)
    path, def = pair
    held = findfirst(file -> file.path == path, index.files)
    mod = if !isnothing(held)
        index.files[held].mod
    else
        script_idx = findfirst(entry -> entry_relpath(index.repo, entry.path) == path, index.scripts)
        isnothing(script_idx) ? nameof(root) : index.scripts[script_idx].owner
    end
    symbol = string(def)
    Finding(mod, :stale_allowance, path, symbol, 0, detail, evidence)
end

# Whether `name` owned by `owner` is exported or declared public by its owning module or re-exported by a package module
function is_published_name(root::Module, modules::Vector{Module}, owner::Symbol, name::Symbol)
    producing = loaded_module(root, owner)
    isnothing(producing) && return false
    Base.ispublic(producing, name) && return true
    for mod in modules
        Base.ispublic(mod, name) || continue
        binding_owner(mod, name) === producing && return true
    end
    false
end

# Filters allowed `(file, name)` sites and appends a `:stale_allowance` finding for each unused pair
function filter_allowed_definitions(index::SourceIndex, root::Module, found::Vector{Finding},
                                    allowed::Vector{Tuple{String,Symbol}}, @nospecialize(detail_of))
    listed = Set(allowed)
    seen = Set{Tuple{String,Symbol}}((finding.file, Symbol(finding.symbol)) for finding in found)
    kept = filter(finding -> !((finding.file, Symbol(finding.symbol)) in listed), found)
    for pair in allowed
        pair in seen && continue
        stale_detail = detail_of(pair[2])::String
        stale = stale_finding(index, root, pair, stale_detail, Pair{Symbol,String}[])
        push!(kept, stale)
    end
    kept
end

function stale_caller_finding(index, root, pair, @nospecialize(callees))
    displayed = [string(callee_display_name(item)) for item in callees]
    names = sort!(displayed)
    symbol = string(pair[2])
    detail = symbol * " is allowed to reference " * join(names, ", ") * " and references none"
    evidence = [:callees => join(names, " ")]
    stale_finding(index, root, pair, detail, evidence)
end

# Scan one file or entry script for guarded references and record allowed hits
function collect_caller_findings!(findings::Vector{Finding}, referencing::Set{Tuple{String,Symbol}},
                                  mod::Symbol, path::String, scan::FileScan, home,
                                  symbol_names::Set{Symbol}, object_targets::Base.IdSet{Any},
                                  allowed::Set{Tuple{String,Symbol}})
    for (def, lines) in definition_reads(scan, home, symbol_names, object_targets)
        pair = (path, def)
        if pair in allowed
            push!(referencing, pair)
            continue
        end
        first_line = minimum(values(lines))
        finding = unlisted_finding(mod, path, string(def), first_line, keys(lines))
        push!(findings, finding)
    end
    loaded = load_time_reads(scan, home, symbol_names, object_targets)
    isempty(loaded) && return findings
    first_line = minimum(values(loaded))
    finding = unlisted_finding(mod, path, "", first_line, keys(loaded))
    push!(findings, finding)
end

function run(@nospecialize(check::CallerAllowlist), @nospecialize(ctx))
    findings = Finding[]
    scripts = indexed_entry_scripts(ctx.index, check.dirs)
    for prefix in check.exempt_dirs
        require_covered(ctx.index, scripts, prefix)
    end
    targets = split_callee_targets(check.callees)
    allowed = Set{Tuple{String,Symbol}}(check.allowed)
    referencing = Set{Tuple{String,Symbol}}()
    for file in ctx.index.files
        any(prefix -> is_under(file.path, prefix), check.exempt_dirs) && continue
        home = loaded_module(ctx.root, file.mod)
        collect_caller_findings!(findings, referencing, file.mod, file.path, file.scan, home,
                                 targets.symbols, targets.objects, allowed)
    end
    for entry in scripts
        path = entry_relpath(ctx.index.repo, entry.path)
        any(prefix -> is_under(path, prefix), check.exempt_dirs) && continue
        collect_caller_findings!(findings, referencing, entry.owner, path, entry.scan, entry.names,
                                 targets.symbols, targets.objects, allowed)
    end
    for pair in check.allowed
        pair in referencing && continue
        push!(findings, stale_caller_finding(ctx.index, ctx.root, pair, check.callees))
    end
    findings
end
