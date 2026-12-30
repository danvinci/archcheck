# Public docstrings: every public or exported binding the package owns carries a docstring obeying any wording limits

"""Configured through `gate(...; checks)`. Every public or exported type, function and constant a package's modules own carries a non-empty docstring. Enum values are covered by their enum type's docstring, and a module's own name and submodules need none. Optional limits check the wording of each docstring and each field docstring on those bindings: `max_length` caps character count, `single_line = true` refuses newlines, `allow_trailing_period = false` refuses a final period, and `forbidden_chars` lists refused characters"""
struct PublicDocstrings <: Check
    max_length::Union{Nothing,Int}   # maximum character count per docstring, or nothing for no limit
    single_line::Bool                # whether each docstring must fit on one line
    allow_trailing_period::Bool      # whether a docstring may end with a period
    forbidden_chars::String          # characters refused in any docstring
end

function PublicDocstrings(;
    max_length::Union{Nothing,Int} = nothing,
    single_line::Bool = false,
    allow_trailing_period::Bool = true,
    forbidden_chars::AbstractString = "",
)
    if !isnothing(max_length) && max_length < 1
        throw(ArgumentError("PublicDocstrings needs max_length of 1 or more, got $max_length"))
    end
    PublicDocstrings(max_length, single_line, allow_trailing_period, String(forbidden_chars))
end

kinds(::PublicDocstrings) = (:missing_docstring => :advisory, :docstring_format => :advisory)

function binding_site(ctx, owner::Module, name::Symbol)
    owner_key = module_key(owner)
    site = site_of(ctx.sites, owner_key, name, ("", 0))
    isempty(first(site)) && (site = const_site(ctx.index, owner_key, name))
    isempty(first(site)) ? module_site(owner, ctx.index.repo) : site
end

function format_evidence(check::PublicDocstrings, text::String)
    rules = String[]
    evidence = Pair{Symbol,String}[]
    max_length = check.max_length
    if !isnothing(max_length) && length(text) > max_length
        push!(rules, "max_length")
        push!(evidence, :length => string(length(text)))
    end
    has_newline = occursin('\n', text) || occursin('\r', text)
    check.single_line && has_newline && push!(rules, "single_line")
    !check.allow_trailing_period && endswith(text, '.') && push!(rules, "trailing_period")
    if !isempty(check.forbidden_chars)
        found = Char[]
        for char in text
            occursin(char, check.forbidden_chars) || continue
            char in found || push!(found, char)
        end
        if !isempty(found)
            push!(rules, "forbidden_char")
            sort!(found)
            push!(evidence, :chars => join(found, " "))
        end
    end
    isempty(rules) && return evidence
    sort!(rules)
    pushfirst!(evidence, :rules => join(rules, " "))
end

function check_binding_docs!(
    findings::Vector{Finding},
    check::PublicDocstrings,
    ctx,
    owner::Module,
    name::Symbol,
)
    owner_key = module_key(owner)
    fallback = binding_site(ctx, owner, name)
    entries = recorded_docs(owner, name)
    format_detail = "docstring breaks configured wording rules"
    has_doc = false
    for entry in entries
        is_object_doc = isempty(entry.text) && !isnothing(entry.object)
        joined = join(entry.text)
        text = String(strip(joined))
        (is_object_doc || !isempty(text)) || continue
        has_doc = true
        raw_path = get(entry.data, :path, "")
        path_text = string(raw_path)
        has_site = !isempty(path_text) && path_text != "none"
        file, line = fallback
        if has_site
            raw_line = get(entry.data, :linenumber, 0)
            file = recorded_path(path_text, ctx.index.repo)
            line = Int(raw_line)
        end
        if !isempty(text)
            evidence = format_evidence(check, text)
            if !isempty(evidence)
                label = string(name)
                finding = Finding(owner_key, :docstring_format, file, label, line, format_detail, evidence)
                push!(findings, finding)
            end
        end
        fields = get(entry.data, :fields, nothing)
        isnothing(fields) && continue
        field_names = collect(keys(fields))
        sort!(field_names; by = string)
        for field in field_names
            raw_field = string(fields[field])
            field_text = String(strip(raw_field))
            isempty(field_text) && continue
            evidence = format_evidence(check, field_text)
            if !isempty(evidence)
                symbol = "$name.$field"
                finding = Finding(owner_key, :docstring_format, file, symbol, line, format_detail, evidence)
                push!(findings, finding)
            end
        end
    end
    has_doc && return findings
    detail = "public owned binding has no docstring"
    missing = Finding(owner_key, :missing_docstring, fallback[1], string(name), fallback[2], detail)
    push!(findings, missing)
end

function run(check::PublicDocstrings, ctx)
    modules = package_modules(ctx)
    project = Set{Module}(modules)
    mod_keys = String[string(module_key(mod)) for mod in modules]
    ordered_mods = modules[sortperm(mod_keys)]
    seen = Set{Tuple{Module,Symbol}}()
    findings = Finding[]
    for mod in ordered_mods, name in sort(names(mod); by = string)
        name === nameof(mod) && continue
        is_generated_name(name) && continue
        isdefined(mod, name) || continue
        value = getfield(mod, name)
        value isa Module && continue
        owner = binding_owner(mod, name)
        isnothing(owner) && continue
        owner in project || continue
        is_enum_value = value isa Enum && parentmodule(typeof(value)) === owner && Symbol(value) === name
        target_name = is_enum_value ? nameof(typeof(value)) : name
        key = (owner, target_name)
        key in seen && continue
        push!(seen, key)
        isdefined(owner, target_name) || continue
        check_binding_docs!(findings, check, ctx, owner, target_name)
    end
    sort!(findings; by = finding -> (finding.mod, finding.kind, finding.file, finding.line, finding.symbol))
end
