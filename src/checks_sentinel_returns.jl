# Sentinel returns: a function encodes absence or failure as a literal sentinel value

"""Configured through `gate(...; checks)` with optional module subtrees to scope the check (empty checks every module of the package). A top-level function exported or declared `public` by its module (or re-exported by a package module) is a finding when any method returns a literal sentinel (`nothing`, `Inf`, `-Inf`, `NaN`, `missing`, or their typed float variants), as a `return` value or in tail position. With `include_private = true`, private top-level functions are also checked when they return a non-`nothing` sentinel or mix `nothing` with a non-sentinel return, leaving pure void helpers quiet. `allowed` lists the (repo-relative path, function name) pairs allowed to return a sentinel on purpose; a pair naming no such function is a stale allowance, an error as `CallerAllowlist`'s is"""
struct SentinelReturns{M<:NTuple{K,Module} where K, A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    modules::M            # module subtrees to check; empty checks every package module
    allowed::A            # (repo-relative path, function name) pairs allowed to return a sentinel on purpose
    include_private::Bool # also flag private top-level functions with mixed or non-nothing sentinel returns
end

function SentinelReturns(@nospecialize(modules::Module...);
                         @nospecialize(allowed = ()),
                         include_private::Bool = false)
    subtrees = checked_subtrees(modules, "SentinelReturns")
    pairs = definition_pairs(allowed)
    SentinelReturns(subtrees, pairs, include_private)
end

kinds(::SentinelReturns) = (:sentinel_return => :advisory, :stale_allowance => :error)

struct SentinelSummary
    line::Int                  # first method line for this function in the file
    is_published::Bool         # whether the function is exported or declared public
    labels::Set{String}        # literal sentinel labels returned across its methods
    has_non_sentinel::Bool     # whether any return path yields a non-sentinel value
end

const SENTINEL_LITERALS = (:nothing, :Inf, :Inf64, :Inf32, :Inf16, :NaN, :NaN64, :NaN32, :NaN16, :missing)
const SIGNED_SENTINELS = (:Inf, :Inf64, :Inf32, :Inf16, :NaN, :NaN64, :NaN32, :NaN16)

# The literal sentinel `node` evaluates to, as written; nothing when `node` is not a literal sentinel
function sentinel_label(scan::FileScan, node)
    current = node
    while true   # bounded: strictly descends unary wrappers
        kind = JS.kind(current)
        children = child_nodes(current)
        if kind == K"parens" && child_count(children) == 1
            current = only(children)
        elseif kind == K"::" && child_count(children) == 2
            current = first(children)
        else
            break
        end
    end
    kind = JS.kind(current)
    children = child_nodes(current)
    kind == K"return" && child_count(children) == 0 && return "nothing"
    name = node_symbol(current)
    if !isnothing(name)
        is_literal = name in SENTINEL_LITERALS && isnothing(local_binding(scan, current))
        return is_literal ? string(name) : nothing
    end
    if kind == K"call" && JS.is_prefix_op_call(current) && child_count(children) == 2
        operator = node_symbol(children[1])
        is_sign = operator === :- || operator === :+
        inner = node_symbol(children[2])
        is_signed = is_sign && !isnothing(inner) && inner in SIGNED_SENTINELS &&
                    isnothing(local_binding(scan, children[2]))
        return is_signed ? string(operator, inner) : nothing
    end
    nothing
end

# One compiled run for every module-list and allowlist length
function run(@nospecialize(check::SentinelReturns), ctx)
    modules = package_modules(ctx)
    scoped = scoped_modules(ctx, check.modules, "SentinelReturns")
    in_scope = Set{Module}(scoped)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    package_set = Set{Module}(modules)
    collected = Dict{Tuple{Symbol,String,String},SentinelSummary}()
    order = Tuple{Symbol,String,String}[]
    for file in ctx.index.files
        home = loaded_module(ctx.root, file.mod)
        !isnothing(home) && home in in_scope || continue
        for form in top_level_forms(file.scan)
            is_method_form(form) || continue
            signature = first(child_nodes(form))
            plain = sig_name(signature)
            isnothing(plain) && (plain = callable_receiver(signature))
            owner = nothing
            is_pub = false
            if !isnothing(plain)
                is_pub = is_published_name(ctx.root, modules, file.mod, plain)
                (is_pub || check.include_private) && (owner = string(plain))
            else
                parts = call_parts(signature)
                if !isnothing(parts) && JS.kind(parts.head) == K"."
                    path = dotted_names(parts.head)
                    if !isnothing(path) && length(path) >= 2
                        target_mod = constant_value(home, path[1:(end - 1)])
                        target_name = last(path)
                        if target_mod isa Module && target_mod in package_set && Base.ispublic(target_mod, target_name)
                            owner = owner_name(form, "")
                            is_pub = true
                        end
                    end
                end
            end
            isnothing(owner) && continue
            found_labels = Set{String}()
            has_non_sentinel = false
            for value in returned_values(form)
                label = sentinel_label(file.scan, value)
                if isnothing(label)
                    has_non_sentinel = true
                else
                    push!(found_labels, label)
                end
            end
            key = (file.mod, file.path, owner)
            if haskey(collected, key)
                prior = collected[key]
                union!(prior.labels, found_labels)
                merged_non = prior.has_non_sentinel || has_non_sentinel
                collected[key] = SentinelSummary(prior.line, prior.is_published || is_pub, prior.labels, merged_non)
            else
                collected[key] = SentinelSummary(source_line(form), is_pub, found_labels, has_non_sentinel)
                push!(order, key)
            end
        end
    end
    findings = Finding[]
    for key in order
        summary = collected[key]
        isempty(summary.labels) && continue
        is_flagged = summary.is_published || summary.has_non_sentinel || any(label -> label != "nothing", summary.labels)
        is_flagged || continue
        mod, path, owner = key
        sorted_labels = sort!(collect(summary.labels))
        evidence = Pair{Symbol,String}[:sentinel => join(sorted_labels, ",")]
        detail = summary.is_published ? "published function returns a literal sentinel" :
                                        "private function returns a literal sentinel"
        finding = Finding(mod, :sentinel_return, path, owner, summary.line, detail, evidence)
        push!(findings, finding)
    end
    stale_text(name) = string(name) * " is allowed to return a sentinel and returns none"
    filter_allowed_definitions(ctx.index, ctx.root, findings, allowed, stale_text)
end
