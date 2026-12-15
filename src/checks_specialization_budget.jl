# Specialization budget: a definition the workload left compiled at more signatures than the package allows one

"""Configured through `gate(...; checks)` beside a workload; with `PriorRun()` the test run itself is the workload. A definition Julia compiles at more than `limit` distinct signatures across the specializations the workload left: each signature is inferred and compiled on its own. `@nospecialize`, or a function argument the method only passes on, merges its calls into one signature, so the count falls where the hint is added. A keyword definition counts its body, which every call reaches, and the methods one definition lowers to, as default arguments add, count as their widest. A closure or a local function repeats its enclosing definition's count and stays unjudged, and so does a method the source writes no definition of, as a struct's default constructor. `allowed` lists the (repo-relative path, definition name) pairs allowed more than `limit` on purpose; a pair within it is a stale allowance, an error as `CallerAllowlist`'s is"""
struct SpecializationBudget{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    limit::Int   # signatures one definition may be compiled at
    allowed::A   # (repo-relative path, definition name) pairs allowed more on purpose
end

function SpecializationBudget(limit::Int = 6;
                              allowed = ())
    limit >= 1 || throw(ArgumentError("SpecializationBudget needs a limit of one or more, got $limit"))
    pairs = definition_pairs(allowed)
    SpecializationBudget(limit, pairs)
end

kinds(::SpecializationBudget) = (:specialization_budget => :advisory, :stale_allowance => :error)

phase(::SpecializationBudget) = :workload

# One compiled run for every allowlist length
function run(@nospecialize(check::SpecializationBudget), ctx)
    observed = ctx.observed
    isnothing(observed) && return Finding[]
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    counts = signature_counts(observed.specializations)
    found = check_specialization_budget(ctx.index, ctx.defined, ctx.recorded, counts, check.limit)
    stale_text(name) = string(name) * " is allowed past the specialization budget and stays within it"
    filter_allowed_definitions(ctx.index, ctx.root, found, allowed, stale_text)
end

# How many distinct signatures Julia compiles each method at; inference alone also leaves narrower instances
function signature_counts(specializations)
    signatures = IdDict{Method,Set{Type}}()
    for instance in specializations
        compiled = compiled_signature(instance)
        isnothing(compiled) && continue
        held = get!(Set{Type}, signatures, instance.def)
        push!(held, compiled)
    end
    IdDict{Method,Int}(method => length(held) for (method, held) in signatures)
end

function check_specialization_budget(index::SourceIndex, defined, recorded::RecordedPaths, counts::IdDict{Method,Int},
                                     limit::Int)
    widest = Dict{Tuple{Symbol,String,Int,Symbol},Int}()
    for method in defined
        is_generated(method) && continue
        count = maximum(lowered -> get(counts, lowered, 0), lowered_methods(method))
        count > limit || continue
        placed = method_form(index, recorded, method)
        isnothing(placed) && continue
        file, line = method_site(method, recorded)
        owner = module_key(method.module)
        site = (owner, file, line, method.name)
        widest[site] = max(count, get(widest, site, 0))
    end
    findings = Finding[]
    detail = "the workload left the definition compiled at more signatures than its budget"
    for (site, count) in widest
        owner, file, line, name = site
        evidence = [:signatures => string(count), :limit => string(limit)]
        finding = Finding(owner, :specialization_budget, file, string(name), line, detail, evidence)
        push!(findings, finding)
    end
    sort!(findings, by = finding -> (finding.file, finding.line, finding.symbol))
end
