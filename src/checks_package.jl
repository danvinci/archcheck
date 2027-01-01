# Package-level checks absorbing Aqua's provable rules: unbound type parameters, stale deps, deps compat, ambiguities

# --- Unbound type parameters ---

"""Runs in `CHECKS`. A method leaves a `where` type parameter unbound on some matching call and reads that parameter in its body, risking `UndefVarError`. `allowed` lists `(repo-relative path, symbol)` pairs kept on purpose; an entry matching no finding is a stale allowance"""
struct UnboundTypeParameters{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, symbol) pairs allowed to leave a parameter unbound
end

UnboundTypeParameters(; allowed = ()) = UnboundTypeParameters(definition_pairs(allowed))

kinds(::UnboundTypeParameters) = (:unbound_type_parameter => :advisory, :stale_allowance => :error)

# 1-based `where`-chain positions of parameters that some matching call may leave unbound
function unbound_sparams(@nospecialize(sig), inhabited_params::Bool, nonempty_vararg::Bool)
    indices = Int[]
    body = sig
    position = 0
    while body isa UnionAll
        position += 1
        var = body.var
        body = body.body
        constrains_parameter(var, body, false, nonempty_vararg, inhabited_params) && continue
        push!(indices, position)
    end
    indices
end

# Unbound static parameter positions a method actually reads, empty when none can throw
function read_unbound_parameters(method::Method)
    inhabited_params = true
    indices = unbound_sparams(method.sig, inhabited_params, false)
    isempty(indices) && return Int[]
    tuple_sig = unwrap_unionall(method.sig)::DataType
    if is_vararg_tuple(tuple_sig)
        params = tuple_sig.parameters
        short_params = params[1:(end - 1)]
        short_sig = under_clauses_of(Tuple{short_params...}, method.sig)
        covered = which_method(short_sig)
        if !isnothing(covered) && covered !== method && is_more_specific_method(covered, method)
            indices = unbound_sparams(method.sig, inhabited_params, true)
            isempty(indices) && return Int[]
        end
    end
    read_static_parameters(method, indices)
end

function check_unbound_type_parameters(defined, recorded::RecordedPaths)
    findings = Finding[]
    seen = Set{Tuple{String,Int,String}}()
    for method in defined
        read_indices = read_unbound_parameters(method)
        isempty(read_indices) && continue
        file, line = method_site(method, recorded)
        symbol = written_name(method.name)
        site_key = (file, line, symbol)
        site_key in seen && continue
        push!(seen, site_key)
        sig_vars = struct_typevars(method.sig)
        param_names = [string(sig_vars[idx].name) for idx in read_indices]
        owner = module_key(method.module)
        evidence = Pair{Symbol,String}[
            :parameters => join(param_names, " "),
            :signature => type_text(method.sig),
        ]
        detail = "method leaves a type parameter unbound and reads it"
        push!(findings, Finding(owner, :unbound_type_parameter, file, symbol, line, detail, evidence))
    end
    sort!(findings; by = finding -> (finding.file, finding.line, finding.symbol))
end

function run(@nospecialize(check::UnboundTypeParameters), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    found = check_unbound_type_parameters(ctx.defined, ctx.recorded)
    stale_text(name) = string(name) * " is allowed to leave a type parameter unbound and does not"
    filter_allowed_definitions(ctx.index, ctx.root, found, allowed, stale_text)
end

# --- Stale dependencies ---

"""Runs in `CHECKS`. A dependency listed in `[deps]` but not `[weakdeps]` is neither imported by any top-level clause in `src/` nor recorded in the package cache header's direct `requires`. `allowed` lists `Symbol` dependency names kept on purpose; an unused entry is a stale allowance"""
struct StaleDeps{A<:NTuple{N,Symbol} where N} <: Check
    allowed::A   # dependency names exempt from stale-dep reporting
end

function StaleDeps(; @nospecialize(allowed = ()))
    names = ntuple(position -> Symbol(allowed[position]), length(allowed))
    StaleDeps(names)
end

kinds(::StaleDeps) = (:stale_dep => :advisory, :stale_allowance => :error)

# Leading-dot count of an import clause; -1 for unrecognized syntax
function clause_dots(clause::ImportClause)
    node = clause.node
    kind = JS.kind(node)
    if kind == K":" || kind == K"as"
        parts = child_nodes(node)
        dots, _ = importpath_parts(first(parts))
        return dots
    elseif kind == K"importpath"
        dots, _ = importpath_parts(node)
        return dots
    end
    -1
end

function add_clause_packages!(used_names::Set{Symbol}, clauses::Vector{ImportClause})
    for clause in clauses
        isempty(clause.path) && continue
        clause_dots(clause) == 0 || continue
        push!(used_names, first(clause.path))
    end
    used_names
end

function imported_package_names(index::SourceIndex)
    used_names = Set{Symbol}()
    for file in index.files
        is_under(file.path, "src") || continue
        add_clause_packages!(used_names, file.scan.clauses)
    end
    for script in index.scripts
        script.owner === :Entry || continue
        rel = entry_relpath(index.repo, script.path)
        is_under(rel, "src") || continue
        add_clause_packages!(used_names, script.scan.clauses)
    end
    used_names
end

function stale_dep_allowances(root_mod::Symbol, project_file::String, allowed, matched::Set{Symbol})
    findings = Finding[]
    for dep_name in allowed
        dep_name in matched && continue
        label = string(dep_name)
        detail = label * " is allowed to be stale and is used or absent"
        finding = Finding(root_mod, :stale_allowance, project_file, label, 0, detail)
        push!(findings, finding)
    end
    findings
end

function run(@nospecialize(check::StaleDeps), ctx)
    root_mod = nameof(ctx.root)
    loaded = project_toml(ctx.index.repo)
    isnothing(loaded) && return stale_dep_allowances(root_mod, "Project.toml", check.allowed, Set{Symbol}())
    project_path, parsed = loaded
    project_file = relpath(project_path, ctx.index.repo)
    deps = get(parsed, "deps", nothing)
    deps isa AbstractDict || return stale_dep_allowances(root_mod, project_file, check.allowed, Set{Symbol}())
    weakdeps = get(parsed, "weakdeps", nothing)
    used_names = imported_package_names(ctx.index)
    used_uuids = required_uuids(ctx.root)
    allowed_set = Set{Symbol}(check.allowed)
    matched = Set{Symbol}()
    findings = Finding[]
    for (dep_name, raw_uuid) in deps
        weakdeps isa AbstractDict && haskey(weakdeps, dep_name) && continue
        uuid_text = raw_uuid::String
        dep_uuid = Base.UUID(uuid_text)
        dep_sym = Symbol(dep_name)
        (dep_sym in used_names || dep_uuid in used_uuids) && continue
        if dep_sym in allowed_set
            push!(matched, dep_sym)
            continue
        end
        evidence = Pair{Symbol,String}[:uuid => uuid_text]
        detail = "dependency is neither imported in src/ nor recorded in package requires"
        finding = Finding(root_mod, :stale_dep, project_file, dep_name, 0, detail, evidence)
        push!(findings, finding)
    end
    unused = stale_dep_allowances(root_mod, project_file, check.allowed, matched)
    append!(findings, unused)
    sort!(findings; by = finding -> (finding.kind, finding.symbol))
end

# --- Dependency compat bounds ---

"""Runs in `CHECKS`. `julia`, `[deps]`, `[weakdeps]`, or (when `check_extras`) `[extras]` in `Project.toml` lacks a `[compat]` entry. Entries in `[sources]` and (unless `check_stdlibs`) standard libraries are skipped. `allowed` lists exempt `Symbol` or `String` names; an unused entry is a stale allowance"""
struct DepsCompat{A<:NTuple{N,String} where N} <: Check
    check_extras::Bool    # whether [extras] entries require a [compat] entry
    check_stdlibs::Bool   # whether standard libraries require a [compat] entry
    allowed::A            # package names (or "julia") exempt from [compat]
end

function compat_name(@nospecialize(item))
    item isa Symbol && return string(item)
    item isa AbstractString && return String(item)
    throw(ArgumentError("DepsCompat expects Symbol or String names in allowed, got $item"))
end

function DepsCompat(; check_extras::Bool = true, check_stdlibs::Bool = false, @nospecialize(allowed = ()))
    names = ntuple(position -> compat_name(allowed[position]), length(allowed))
    DepsCompat(check_extras, check_stdlibs, names)
end

kinds(::DepsCompat) = (:missing_compat => :advisory, :stale_allowance => :error)

has_toml_key(table, key::String) = table isa AbstractDict && haskey(table, key)

function missing_compat_entries(parsed, check_extras::Bool, check_stdlibs::Bool)
    compat = get(parsed, "compat", nothing)
    sources = get(parsed, "sources", nothing)
    missing = Tuple{String,String}[]
    seen = Set{String}()
    if !has_toml_key(compat, "julia")
        push!(missing, ("julia", "julia"))
        push!(seen, "julia")
    end
    sections = check_extras ? ("deps", "weakdeps", "extras") : ("deps", "weakdeps")
    for section in sections
        table = get(parsed, section, nothing)
        table isa AbstractDict || continue
        for (name, raw_uuid) in table
            name in seen && continue
            has_toml_key(compat, name) && continue
            has_toml_key(sources, name) && continue
            dep_uuid = Base.UUID(raw_uuid::String)
            !check_stdlibs && is_stdlib_package(dep_uuid, name) && continue
            push!(seen, name)
            push!(missing, (name, section))
        end
    end
    missing
end

function compat_allowances(root_mod::Symbol, project_file::String, allowed, matched::Set{String})
    findings = Finding[]
    for name in allowed
        name in matched && continue
        detail = name * " is allowed to omit [compat] and has one or is skipped"
        finding = Finding(root_mod, :stale_allowance, project_file, name, 0, detail)
        push!(findings, finding)
    end
    findings
end

function run(@nospecialize(check::DepsCompat), ctx)
    root_mod = nameof(ctx.root)
    loaded = project_toml(ctx.index.repo)
    isnothing(loaded) && return compat_allowances(root_mod, "Project.toml", check.allowed, Set{String}())
    project_path, parsed = loaded
    project_file = relpath(project_path, ctx.index.repo)
    missing = missing_compat_entries(parsed, check.check_extras, check.check_stdlibs)
    allowed_set = Set{String}(check.allowed)
    matched = Set{String}()
    findings = Finding[]
    for (name, section) in missing
        if name in allowed_set
            push!(matched, name)
            continue
        end
        evidence = Pair{Symbol,String}[:section => section]
        detail = "entry lacks a [compat] bound"
        finding = Finding(root_mod, :missing_compat, project_file, name, 0, detail, evidence)
        push!(findings, finding)
    end
    unused = compat_allowances(root_mod, project_file, check.allowed, matched)
    append!(findings, unused)
    sort!(findings; by = finding -> (finding.kind, finding.symbol))
end

