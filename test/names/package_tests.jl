# Native Aqua-absorption checks: unbound constructors, unbound type parameters, stale deps, deps compat, ambiguities

@testset "step outer constructors have no unbound type parameter" begin
    iterated_step = getfield(ArchCheck, :IteratedStep)
    tuple_step = getfield(ArchCheck, :TupleStep)
    branch_step = getfield(ArchCheck, :BranchStep)
    receiver_step = getfield(ArchCheck, :ReceiverStep)
    deferred_type = getfield(ArchCheck, :Deferred)
    @test_throws MethodError iterated_step(Int)
    @test_throws MethodError tuple_step(Int, 1)
    @test_throws MethodError branch_step(Type[Int])
    @test_throws MethodError receiver_step(IdDict(), nothing)
    @test iterated_step{deferred_type}(Int) isa iterated_step{deferred_type}
    @test tuple_step{deferred_type}(Int, 1) isa tuple_step{deferred_type}
    branch_items = Union{Type,deferred_type}[Int]
    @test branch_step{deferred_type}(branch_items) isa branch_step{deferred_type}
end

const UNBOUND_CASE = load_package("UnboundCase", """
unbound_read(x::Union{Int,T}) where {T} = T
unbound_kw(x::Int; a::Union{Int,T} = 1) where {T} = T
unbound_vararg(x::T...) where {T} = T
unbound_vec(x::Vector{Union{Nothing,T}}) where {T<:Real} = T
unbound_bottom(::Type{<:T}) where {T} = T
shadowed_vararg() = 0
shadowed_vararg(x::T...) where {T} = T
shadowed_type(::Type{Union{}}) = 0
shadowed_type(::Type{<:T}) where {T} = T
lower_bounded(::Type{Union{}}) = 0
lower_bounded(::Type{S}) where {T, Int<:S<:T} = T
unread_param(x::Union{Int,T}) where {T} = 1
isdef_only(x::Union{Int,T}) where {T} = (@isdefined(T); 1)
bound_ok(x::T) where {T} = T
""")

@testset "UnboundTypeParameters flags read unbound parameters and checks stale allowances" begin
    @test any(check -> check isa UnboundTypeParameters, ArchCheck.CHECKS)
    self_ctx = Context(ArchCheck)
    @test isempty(ArchCheck.run(UnboundTypeParameters(), self_ctx))
    ctx = case_context(UNBOUND_CASE)
    found = ArchCheck.run(UnboundTypeParameters(), ctx)
    rows = evidence_rows(found, :parameters)
    @test rows == [
        (:unbound_type_parameter, "lower_bounded", "T"),
        (:unbound_type_parameter, "unbound_kw", "T"),
        (:unbound_type_parameter, "unbound_read", "T"),
        (:unbound_type_parameter, "unbound_vararg", "T"),
        (:unbound_type_parameter, "unbound_vec", "T"),
    ]
    for finding in found
        @test !isempty(ev(finding, :signature))
        @test finding.file == joinpath("src", "UnboundCase.jl")
    end
    kw_hit = only(finding for finding in found if finding.symbol == "unbound_kw")
    @test kw_hit.line == 3

    allowed = (
        ("src/UnboundCase.jl", :unbound_read),
        ("src/UnboundCase.jl", :bound_ok),
    )
    filtered = ArchCheck.run(UnboundTypeParameters(; allowed), ctx)
    @test sort!([(finding.kind, finding.symbol) for finding in filtered]) == [
        (:stale_allowance, "bound_ok"),
        (:unbound_type_parameter, "lower_bounded"),
        (:unbound_type_parameter, "unbound_kw"),
        (:unbound_type_parameter, "unbound_vararg"),
        (:unbound_type_parameter, "unbound_vec"),
    ]
end

const STALE_DEPS_CASE = load_package("StaleDepsCase", """
using Random
import Unicode as U
@static if VERSION < v"1.0"
    using Dates
end
include("kept.jl")
@static if false
    include("skipped.jl")
end
helper() = U.normalize("a")
""", [
    "kept.jl" => "rand_one() = rand()\n",
    "skipped.jl" => "using TOML\n",
], """
[deps]
Dates = "ade2ca70-3891-5945-98fb-dc099432e06a"
Logging = "56ddb016-857b-54e1-b83d-db4d58db5568"
Random = "9a3f8284-a2c9-5f02-9a11-845980a1fd5c"
TOML = "fa267f1f-6049-4f14-aa54-33bafae1ed76"
Unicode = "4ec0a83e-493e-50e2-b9ac-8f72acf5a8f5"
UUIDs = "cf7118a7-6976-5b1a-9a39-7adc72f591a4"

[weakdeps]
UUIDs = "cf7118a7-6976-5b1a-9a39-7adc72f591a4"
""")

const EXT_DEP_CASE = load_package("ExtDepCase", "", [
    "../ext/ExtDepCaseRandomExt.jl" => """
    module ExtDepCaseRandomExt; __precompile__(false)
    using Random, Dates
    end
    """,
], """
[deps]
Dates = "ade2ca70-3891-5945-98fb-dc099432e06a"

[weakdeps]
Random = "9a3f8284-a2c9-5f02-9a11-845980a1fd5c"

[extensions]
ExtDepCaseRandomExt = "Random"
""")

const MACRO_DEP_CASE = load_package("MacroDepCase", """
macro load_unicode()
    :(import Unicode)
end
@load_unicode()
norm_text(s) = Unicode.normalize(s)
""", Pair{String,String}[], """
[deps]
Unicode = "4ec0a83e-493e-50e2-b9ac-8f72acf5a8f5"
"""; cached = true)

@testset "StaleDeps checks Project.toml deps against imports and cache requires" begin
    @test any(check -> check isa StaleDeps, ArchCheck.CHECKS)
    ctx = case_context(STALE_DEPS_CASE)
    found = ArchCheck.run(StaleDeps(), ctx)
    @test length(found) == 1
    stale = only(found)
    @test stale.kind === :stale_dep
    @test stale.file == "Project.toml"
    @test stale.line == 0
    @test stale.symbol == "Logging"
    @test stale.mod === :StaleDepsCase
    @test ev(stale, :uuid) == "56ddb016-857b-54e1-b83d-db4d58db5568"

    filtered = ArchCheck.run(StaleDeps(allowed = (:Logging, :Random, :AbsentDep)), ctx)
    @test sort!([(finding.kind, finding.symbol) for finding in filtered]) == [
        (:stale_allowance, "AbsentDep"),
        (:stale_allowance, "Random"),
    ]

    macro_ctx = case_context(MACRO_DEP_CASE)
    @test isempty(ArchCheck.run(StaleDeps(), macro_ctx))
    ext_ctx = case_context(EXT_DEP_CASE)
    @test any(mod -> nameof(mod) === :ExtDepCaseRandomExt, ext_ctx.mods)
    ext_found = ArchCheck.run(StaleDeps(), ext_ctx)
    @test [(finding.kind, finding.symbol) for finding in ext_found] == [(:stale_dep, "Dates")]
    @test isempty(ArchCheck.run(StaleDeps(), Context(ArchCheck)))
end

const COMPAT_MISSING_CASE = load_package("CompatMissingCase", "", Pair{String,String}[], """
[deps]
JSON = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"
Random = "9a3f8284-a2c9-5f02-9a11-845980a1fd5c"
LocalDep = "11111111-1111-1111-1111-111111111111"

[weakdeps]
StructUtils = "ec057cc2-7a8d-4b58-b3b3-92acb9f63b42"

[extras]
ExtraDep = "22222222-2222-2222-2222-222222222222"
TOML = "fa267f1f-6049-4f14-aa54-33bafae1ed76"
Test = "8dfed614-e22c-5e08-85e1-65c5234f0b40"

[sources]
LocalDep = {path = "../LocalDep"}

[compat]
StructUtils = "2"
""")

const COMPAT_OK_CASE = load_package("CompatOkCase", "", Pair{String,String}[], """
[deps]
JSON = "682c06a0-de6a-54ab-a142-c8b1cf79cde6"

[extras]
Test = "8dfed614-e22c-5e08-85e1-65c5234f0b40"

[compat]
JSON = "1"
julia = "1.14"
""")

@testset "DepsCompat checks julia, deps, weakdeps, and extras while skipping sources and stdlibs" begin
    @test any(check -> check isa DepsCompat, ArchCheck.CHECKS)
    ctx = case_context(COMPAT_MISSING_CASE)
    found = ArchCheck.run(DepsCompat(), ctx)
    @test evidence_rows(found, :section) == [
        (:missing_compat, "ExtraDep", "extras"),
        (:missing_compat, "JSON", "deps"),
        (:missing_compat, "julia", "julia"),
    ]
    for finding in found
        @test finding.file == "Project.toml"
        @test finding.line == 0
        @test finding.mod === :CompatMissingCase
    end

    with_stdlibs = ArchCheck.run(DepsCompat(check_stdlibs = true), ctx)
    @test evidence_rows(with_stdlibs, :section) == [
        (:missing_compat, "ExtraDep", "extras"),
        (:missing_compat, "JSON", "deps"),
        (:missing_compat, "Random", "deps"),
        (:missing_compat, "TOML", "extras"),
        (:missing_compat, "Test", "extras"),
        (:missing_compat, "julia", "julia"),
    ]

    without_extras = ArchCheck.run(DepsCompat(check_stdlibs = true, check_extras = false), ctx)
    @test evidence_rows(without_extras, :section) == [
        (:missing_compat, "JSON", "deps"),
        (:missing_compat, "Random", "deps"),
        (:missing_compat, "julia", "julia"),
    ]

    allowed = ArchCheck.run(DepsCompat(allowed = (:julia, "JSON", :StructUtils)), ctx)
    @test sort!([(finding.kind, finding.symbol) for finding in allowed]) == [
        (:missing_compat, "ExtraDep"),
        (:stale_allowance, "StructUtils"),
    ]

    @test isempty(ArchCheck.run(DepsCompat(), case_context(COMPAT_OK_CASE)))
end

