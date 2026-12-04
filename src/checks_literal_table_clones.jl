# Literal table clones: a top-level const literal table defined in src/ and copied verbatim in an entry script

"""Runs in `CHECKS`. A top-level `const` literal table of four or more scalars with at least two distinct values defined in `src/` and copied verbatim in an entry script under `entry_dirs`"""
struct LiteralTableClones <: Check end

kinds(::LiteralTableClones) = (:literal_table_clone => :advisory,)

run(::LiteralTableClones, ctx) = check_literal_table_clones(ctx.index)

const LITERAL_TABLE_MIN_ELEMENTS = 4
const LITERAL_TABLE_MIN_DISTINCT = 2

struct LiteralTableSite
    in_src::Bool   # true when defined under src/, false in an entry script
    mod::Symbol    # owning module or :Entry
    file::String   # repo-relative path
    line::Int      # source line of the const binding
    name::String   # bound constant name
end

function is_scalar_kind(kind)
    kind == K"Integer" || kind == K"Float" || kind == K"String" || kind == K"Char" || kind == K"Bool"
end

function scalar_literal_token(node::JS.SyntaxNode)::Union{Nothing,String}
    kind = JS.kind(node)
    if is_scalar_kind(kind)
        return string(kind, ":", node.val)
    end
    if kind == K"string"
        text = static_string(node)
        isnothing(text) && return nothing
        return string("String:", text)
    end
    if kind == K"call"
        children = child_nodes(node)
        child_count(children) == 2 || return nothing
        node_symbol(first(children)) === :- || return nothing
        inner = scalar_literal_token(last(children))
        isnothing(inner) && return nothing
        return string("-", inner)
    end
    nothing
end

function is_table_root_kind(kind)
    kind == K"tuple" || kind == K"vect" || kind == K"vcat" || kind == K"hcat" ||
        kind == K"typed_vcat" || kind == K"typed_hcat"
end

function extract_table_tokens!(tokens::Vector{String}, node::JS.SyntaxNode)
    kind = JS.kind(node)
    if kind == K"typed_vcat" || kind == K"typed_hcat"
        children = child_nodes(node)
        child_count(children) >= 2 || return false
        for index in 2:length(children)
            extract_table_tokens!(tokens, children[index]) || return false
        end
        return true
    end
    is_collection = kind == K"tuple" || kind == K"vect" || kind == K"vcat" || kind == K"hcat" || kind == K"row"
    if is_collection
        children = child_nodes(node)
        isnothing(children) && return false
        for child in children
            extract_table_tokens!(tokens, child) || return false
        end
        return true
    end
    token = scalar_literal_token(node)
    isnothing(token) && return false
    push!(tokens, token)
    true
end

function literal_table_tokens(node::JS.SyntaxNode)
    is_table_root_kind(JS.kind(node)) || return nothing
    tokens = String[]
    extract_table_tokens!(tokens, node) || return nothing
    length(tokens) >= LITERAL_TABLE_MIN_ELEMENTS || return nothing
    length(Set(tokens)) >= LITERAL_TABLE_MIN_DISTINCT || return nothing
    tokens
end

function const_binding_name(lhs::JS.SyntaxNode)
    direct = node_symbol(lhs)
    isnothing(direct) || return string(direct)
    JS.kind(lhs) == K"::" || return ""
    children = child_nodes(lhs)
    child_count(children) >= 1 || return ""
    inner = node_symbol(first(children))
    isnothing(inner) ? "" : string(inner)
end

function const_assignment(node::JS.SyntaxNode)
    children = child_nodes(node)
    child_count(children) == 1 || return nothing
    target = only(children)
    if JS.kind(target) == K"global"
        inner = child_nodes(target)
        child_count(inner) == 1 || return nothing
        target = only(inner)
    end
    JS.kind(target) == K"=" ? target : nothing
end

function collect_const_tables!(grouped::Dict{Vector{String},Vector{LiteralTableSite}}, tree::JS.SyntaxNode,
                               in_src::Bool, mod::Symbol, path::String)
    for node in walk_nodes(tree)
        JS.kind(node) == K"const" || continue
        isnothing(enclosing_form(node)) || continue
        assign = const_assignment(node)
        isnothing(assign) && continue
        sides = child_nodes(assign)
        child_count(sides) == 2 || continue
        name = const_binding_name(first(sides))
        isempty(name) && continue
        tokens = literal_table_tokens(last(sides))
        isnothing(tokens) && continue
        line = source_line(node)
        site = LiteralTableSite(in_src, mod, path, line, name)
        sites = get!(Vector{LiteralTableSite}, grouped, tokens)
        push!(sites, site)
    end
    grouped
end

# Entry-dir scripts outside src/, with repo-relative paths, sorted for deterministic reports
function outside_entry_scripts(index::SourceIndex)
    repo = normpath(index.repo)
    src_dir = normpath(joinpath(repo, "src"))
    scripts = Tuple{EntryCode,String}[]
    for script in index.scripts
        script.owner === :Entry || continue
        joined = isabspath(script.path) ? script.path : joinpath(repo, script.path)
        absolute = normpath(joined)
        is_within(absolute, src_dir) && continue
        relative = relpath(absolute, repo)
        push!(scripts, (script, relative))
    end
    sort!(scripts; by = last)
end

function literal_table_finding(tokens::Vector{String}, sites::Vector{LiteralTableSite})
    ordered = sort(sites; by = site -> (!site.in_src, site.file, site.line, site.name))
    first_script = first(site for site in ordered if !site.in_src)
    labels = [string(site.file, ":", site.name) for site in ordered]
    joined = join(labels, " ")
    detail = "entry script duplicates a top-level const literal table defined in src"
    evidence = Pair{Symbol,String}[:elements => string(length(tokens)), :sites => joined]
    Finding(first_script.mod, :literal_table_clone, first_script.file, first_script.name,
            first_script.line, detail, evidence)
end

function check_literal_table_clones(index::SourceIndex)
    scripts = outside_entry_scripts(index)
    isempty(scripts) && return Finding[]
    grouped = Dict{Vector{String},Vector{LiteralTableSite}}()
    for file in index.files
        collect_const_tables!(grouped, file.tree, true, file.mod, file.path)
    end
    for (script, relative) in scripts
        collect_const_tables!(grouped, script.tree, false, script.owner, relative)
    end
    findings = Finding[]
    for (tokens, sites) in grouped
        has_src = any(site -> site.in_src, sites)
        has_script = any(site -> !site.in_src, sites)
        (has_src && has_script) || continue
        finding = literal_table_finding(tokens, sites)
        push!(findings, finding)
    end
    sort!(findings; by = finding -> (finding.file, finding.line, finding.symbol))
end
