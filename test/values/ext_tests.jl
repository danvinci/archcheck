# Optional weakdep-backed checks: constructors, kinds, fail-fast unloaded errors, and loaded end-to-end behavior

const EXT_ALLOC_DEMO = load_package("ExtAllocDemo", """
    module Sub
        alloc_sub(n::Int) = zeros(n)
    end
    allocates(n::Int) = zeros(n)
    throws_only(x::Int) = x < 0 ? throw(ArgumentError("neg")) : x
    dyn_dispatch(box::Vector{Any}) = box[1] + 1
    runtime_call(x::Float64) = string(x)
    clean(x::Int, y::Int) = x + y
    """)

@testset "ZeroAllocs: constructor, kinds, and unloaded/loaded behavior" begin
    pkg = EXT_ALLOC_DEMO.pkg
    entry_pair = (pkg.clean, Tuple{Int,Int})
    entry_obj = OptEntry(pkg.clean, Tuple{Int,Int})

    empty_check = ZeroAllocs()
    @test isempty(empty_check.entries)
    @test empty_check.ignore_throw === true

    pair_check = ZeroAllocs((entry_pair,); ignore_throw = false)
    @test length(pair_check.entries) == 1
    @test pair_check.ignore_throw === false

    obj_check = ZeroAllocs(OptEntry[entry_obj])
    @test length(obj_check.entries) == 1
    @test obj_check.entries[1] === entry_obj

    @test_throws ArgumentError ZeroAllocs((:not_an_entry,))
    @test_throws ArgumentError ZeroAllocs(((pkg.clean, Int),))
    @test_throws ArgumentError ZeroAllocs(((pkg.clean, Tuple{T} where T),))
    @test ArchCheck.kinds(empty_check) == (:allocating_call => :advisory,)
    @test ArchCheck.phase(empty_check) === :static

    if isnothing(Base.get_extension(ArchCheck, :ArchCheckAllocCheckExt))
        @test_throws ArgumentError gate_findings(pkg; checks = (pair_check,))
    else
        bad_check = ZeroAllocs(((pkg.allocates, Tuple{Int}),))
        bad_found = gate_findings(pkg; checks = (bad_check,))
        @test !isempty(bad_found)
        for finding in bad_found
            @test finding.kind === :allocating_call
            @test finding.file == "src/ExtAllocDemo.jl"
            @test finding.line > 0
            @test occursin("allocates", ev(finding, :entry))
            @test !isempty(ev(finding, :reason))
            @test ev(finding, :site_type) in ("AllocationSite", "DynamicDispatch", "AllocatingRuntimeCall")
        end

        throw_ignored = ZeroAllocs(((pkg.throws_only, Tuple{Int}),))
        @test isempty(gate_findings(pkg; checks = (throw_ignored,)))
        throw_checked = ZeroAllocs(((pkg.throws_only, Tuple{Int}),); ignore_throw = false)
        @test !isempty(gate_findings(pkg; checks = (throw_checked,)))

        dyn_check = ZeroAllocs(((pkg.dyn_dispatch, Tuple{Vector{Any}}),))
        dyn_found = gate_findings(pkg; checks = (dyn_check,))
        @test any(f -> ev(f, :site_type) == "DynamicDispatch", dyn_found)

        rt_check = ZeroAllocs(((pkg.runtime_call, Tuple{Float64}),))
        rt_found = gate_findings(pkg; checks = (rt_check,))
        @test any(f -> ev(f, :site_type) == "AllocatingRuntimeCall", rt_found)

        sub_check = ZeroAllocs(((pkg.Sub.alloc_sub, Tuple{Int}),))
        sub_found = gate_findings(pkg; checks = (sub_check,))
        @test !isempty(sub_found)
        @test all(f -> f.mod === :Sub, sub_found)

        good_check = ZeroAllocs(((pkg.clean, Tuple{Int,Int}),))
        @test isempty(gate_findings(pkg; checks = (good_check,)))
    end
end
