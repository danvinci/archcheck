# Untyped invokelatest: a Base.invokelatest call read with no asserted type returns Any

"""Configured through `gate(...; checks)`. A call or broadcast to `Base.invokelatest` whose value the code reads with no asserted type, where `invokelatest` resolves to `Base.invokelatest` in the module the code sits in. `invokelatest` crosses a world-age boundary and infers as Any, so everything built from the value dispatches at run time. The call as the operand of a type assertion (`invokelatest(f, x)::T`) or as the element of a typed comprehension (`T[invokelatest(f, x) for x in xs]`) names its type and is no finding, and a discarded call whose value goes unread is none. `allowed` lists the (repo-relative path, definition name) pairs allowed to read an untyped `invokelatest` on purpose; a pair with no such call is a stale allowance, an error as `CallerAllowlist`'s is"""
struct UntypedInvokelatest{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, definition name) pairs allowed to read an untyped call on purpose
end

function UntypedInvokelatest(; allowed = ())
    pairs = definition_pairs(allowed)
    UntypedInvokelatest(pairs)
end

# Matches the other allowlist checks so every stale allowance carries one severity
kinds(::UntypedInvokelatest) = (:untyped_invokelatest => :advisory, :stale_allowance => :error)

# One compiled run for every allowlist length
function run(@nospecialize(check::UntypedInvokelatest), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    check_untyped_invokelatest(ctx.index, ctx.root, allowed)
end

reads_invokelatest(scan::FileScan, home::Module, node) = called_global(scan, home, node) === Base.invokelatest

function check_untyped_invokelatest(index::SourceIndex, root::Module, allowed::Vector{Tuple{String,Symbol}})
    detail = "reads invokelatest with no asserted type, so the value stays Any"
    found = check_untyped_calls(index, root, reads_invokelatest, :untyped_invokelatest, detail)
    listed = Set(allowed)
    seen = Set{Tuple{String,Symbol}}((finding.file, Symbol(finding.symbol)) for finding in found)
    kept = filter(finding -> !((finding.file, Symbol(finding.symbol)) in listed), found)
    for pair in allowed
        pair in seen && continue
        stale_detail = string(pair[2]) * " is allowed to read an untyped invokelatest and reads none"
        stale = stale_finding(index, root, pair, stale_detail, Pair{Symbol,String}[])
        push!(kept, stale)
    end
    kept
end
