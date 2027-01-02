# Inference findings, read off Julia's own inference

const OPT_BODIES = load_package("OptBodies", """
stable_trapz(xs::Vector{Float64}, ys::Vector{Float64}) =
    sum((xs[k + 1] - xs[k]) * (ys[k + 1] + ys[k]) / 2 for k in 1:length(xs) - 1)
any_kernel(xs::Vector{Any}) = xs[1] + 1
function boxed_total(xs::Vector{Float64})
    total = 0.0
    foreach(x -> total += x, xs)
    total
end
""")

@testset "opt analysis reports runtime dispatch and a boxed capture" begin
    ctx = case_context(OPT_BODIES)
    dirty_entry = OptEntry(OPT_BODIES.pkg.any_kernel, Tuple{Vector{Any}})
    dirty_check = OptAnalysis([dirty_entry])
    dirty = ArchCheck.run(dirty_check, ctx)
    dirty_one = only(dirty)
    @test dirty_one.kind === :runtime_dispatch
    @test occursin("any_kernel", dirty_one.symbol)
    dispatch_count = ev(dirty_one, :dispatches)
    @test parse(Int, dispatch_count) >= 1

    clean_entry = OptEntry(OPT_BODIES.pkg.stable_trapz, Tuple{Vector{Float64},Vector{Float64}})
    clean_check = OptAnalysis([clean_entry])
    clean = ArchCheck.run(clean_check, ctx)
    @test isempty(clean)

    boxed_entry = OptEntry(OPT_BODIES.pkg.boxed_total, Tuple{Vector{Float64}})
    boxed_check = OptAnalysis([boxed_entry])
    boxed = ArchCheck.run(boxed_check, ctx)
    boxed_kinds = Set(finding.kind for finding in boxed)
    @test :inferred_box in boxed_kinds
    @test !(:boxed_capture in boxed_kinds)
end

const OPT_SHARED = load_package("OptShared", """
clean_callee(x::Float64) = x + 1.0
dirty_callee(xs::Vector{Any}) = xs[1] + 1
function boxed_callee(xs::Vector{Float64})
    total = 0.0
    foreach(x -> total += x, xs)
    total
end
function ns_root(@nospecialize(x), items::Vector{Any})
    items[1] + x + dirty_callee(items)
end
function entry_a(xs::Vector{Any}, ys::Vector{Float64})
    ns_root(1, xs)
    clean_callee(ys[1]) + dirty_callee(xs)
end
function entry_b(xs::Vector{Any}, ys::Vector{Float64})
    boxed_callee(ys) + dirty_callee(xs) + clean_callee(ys[2])
end
function entry_c(xs::Vector{Any}, ys::Vector{Float64})
    ns_root(1, xs)
    clean_callee(ys[1])
end
""")

function opt_summary(findings)
    counts = Dict{Tuple{Symbol,String},Vector{Int}}()
    for finding in findings
        key = (finding.kind, finding.symbol)
        raw = finding.kind === :runtime_dispatch ? ev(finding, :dispatches) : ev(finding, :boxes)
        parsed = parse(Int, raw)
        bucket = get!(counts, key, Int[])
        push!(bucket, parsed)
    end
    for bucket in values(counts)
        sort!(bucket)
    end
    counts
end

@testset "multi-entry opt analysis matches isolated entries across shared and nospecialize frames" begin
    ctx = case_context(OPT_SHARED)
    pkg = OPT_SHARED.pkg
    dirty_entry = OptEntry(pkg.dirty_callee, Tuple{Vector{Any}})
    ns_entry = OptEntry(pkg.ns_root, Tuple{Int,Vector{Any}})
    entry_a = OptEntry(pkg.entry_a, Tuple{Vector{Any},Vector{Float64}})
    entry_b = OptEntry(pkg.entry_b, Tuple{Vector{Any},Vector{Float64}})
    entry_c = OptEntry(pkg.entry_c, Tuple{Vector{Any},Vector{Float64}})
    entries = OptEntry[entry_a, entry_b, ns_entry, entry_c, ns_entry]

    isolated = Finding[]
    for entry in entries
        single_check = OptAnalysis(OptEntry[entry])
        single_findings = ArchCheck.run(single_check, ctx)
        append!(isolated, single_findings)
    end
    forward = ArchCheck.run(OptAnalysis(entries), ctx)
    reversed_entries = reverse(entries)
    reversed = ArchCheck.run(OptAnalysis(reversed_entries), ctx)

    expected = opt_summary(isolated)
    @test opt_summary(forward) == expected
    @test opt_summary(reversed) == expected

    # Confirm the nospecialize frame contributes its own dispatches beyond the shared dirty callee
    dirty_only = ArchCheck.run(OptAnalysis(OptEntry[dirty_entry]), ctx)
    ns_only = ArchCheck.run(OptAnalysis(OptEntry[ns_entry]), ctx)
    dirty_raw = ev(only(dirty_only), :dispatches)
    ns_raw = ev(only(ns_only), :dispatches)
    dirty_dispatches = parse(Int, dirty_raw)
    ns_dispatches = parse(Int, ns_raw)
    @test ns_dispatches > dirty_dispatches
    # Reusing a cached frame as a non-root callee leaves its own dispatches uncounted
    entry_c_only = ArchCheck.run(OptAnalysis(OptEntry[entry_c]), ctx)
    entry_c_raw = ev(only(entry_c_only), :dispatches)
    entry_c_dispatches = parse(Int, entry_c_raw)
    @test entry_c_dispatches < ns_dispatches
end

const OPT_BOTTOM = load_package("OptBottom", """
always_arg_error(x::Int) = throw(ArgumentError("bad"))
always_error(x::Int) = error("boom")
always_method_error(x::Int) = x + "bad"
always_loop(x::Int) = (while true end)
guarded_step(x::Int) = (x < 0 && always_arg_error(x); x + 1)
guarded_cached(flag::Bool, x::Int) = flag ? always_arg_error(x) : x + 1
""")

@testset "opt analysis reports always-throwing and non-returning root entries" begin
    ctx = case_context(OPT_BOTTOM)
    pkg = OPT_BOTTOM.pkg
    cases = (
        (pkg.always_arg_error, "ArgumentError"),
        (pkg.always_error, "ErrorException"),
        (pkg.always_method_error, "MethodError"),
        (pkg.always_loop, "Union{}"),
    )
    for (fn, expected_throw) in cases
        check = OptAnalysis(OptEntry[OptEntry(fn, Tuple{Int})])
        one = only(ArchCheck.run(check, ctx))
        @test one.kind === :always_throws
        @test ev(one, :returns) == "Union{}"
        @test ev(one, :throws) == expected_throw
    end
    guarded_check = OptAnalysis(OptEntry[OptEntry(pkg.guarded_step, Tuple{Int})])
    guarded_found = ArchCheck.run(guarded_check, ctx)
    @test !any(finding -> finding.kind === :always_throws, guarded_found)
    cached_caller = OptEntry(pkg.guarded_cached, Tuple{Bool,Int})
    arg_error_entry = OptEntry(pkg.always_arg_error, Tuple{Int})
    paired = ArchCheck.run(OptAnalysis(OptEntry[cached_caller, arg_error_entry]), ctx)
    paired_one = only(filter(finding -> finding.kind === :always_throws, paired))
    @test paired_one.symbol == arg_error_entry.symbol
    @test ev(paired_one, :returns) == "Union{}"
    @test ev(paired_one, :throws) == "ArgumentError"
end
