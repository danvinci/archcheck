# A published function returning a literal sentinel is a finding, optionally scoped to module subtrees

const SENTINELS = load_package("Sentinels", """
export exported_nothing, exported_neg_inf, exported_clean, exported_closure, exported_try, exported_bare_return
public public_nan, public_missing, ReExported
include("body.jl")
include("Sub.jl")
using .Sub: reexported_inf
export reexported_inf
""", [
    "body.jl" => """
    function exported_nothing(x::Int)
        x > 0 && return x
        nothing
    end
    exported_neg_inf(x::Float64) = x > 0 ? x : -Inf
    public_nan(x::Float64) = x > 0 ? x : NaN
    public_missing(x::Int) = x > 0 ? x : missing
    function exported_try(x::Int)
        try
            x + 1
        catch
            nothing
        end
    end
    function exported_bare_return(flag::Bool)
        flag && return
        1
    end
    exported_clean(x::Int) = x + 1
    function exported_closure(xs::Vector{Int})
        helper = function (y)
            y > 0 && return y
            return nothing
        end
        map(helper, xs)
    end
    private_nothing(x::Int) = x > 0 ? x : nothing
    struct ReExported end
    (::ReExported)() = nothing
    """,
    "Sub.jl" => """
    module Sub
    export sub_inf
    sub_inf(x::Float64) = x > 0 ? x : Inf32
    reexported_inf(x::Float64) = x > 0 ? x : Inf
    sub_private(x::Int) = nothing
    end
    """,
])

@testset "published functions returning literal sentinels are flagged, while private functions and closures stay quiet" begin
    ctx = case_context(SENTINELS)
    found = ArchCheck.run(SentinelReturns(), ctx)
    rows = evidence_rows(found, :sentinel)
    @test rows == [(:sentinel_return, "ReExported", "nothing"),
                   (:sentinel_return, "exported_bare_return", "nothing"),
                   (:sentinel_return, "exported_neg_inf", "-Inf"),
                   (:sentinel_return, "exported_nothing", "nothing"),
                   (:sentinel_return, "exported_try", "nothing"),
                   (:sentinel_return, "public_missing", "missing"),
                   (:sentinel_return, "public_nan", "NaN"),
                   (:sentinel_return, "reexported_inf", "Inf"),
                   (:sentinel_return, "sub_inf", "Inf32")]
    declared_kinds = ArchCheck.kinds(SentinelReturns())
    @test (:sentinel_return => :advisory) in declared_kinds
end

@testset "SentinelReturns supports module scoping, allowances and stale_allowance reporting" begin
    ctx = case_context(SENTINELS)
    pkg = SENTINELS.pkg
    sub_only = ArchCheck.run(SentinelReturns(pkg.Sub), ctx)
    @test evidence_rows(sub_only, :sentinel) == [(:sentinel_return, "reexported_inf", "Inf"),
                                                 (:sentinel_return, "sub_inf", "Inf32")]
    body_path = joinpath("src", "body.jl")
    sub_path = joinpath("src", "Sub.jl")
    allowed = ((sub_path, :sub_inf), (body_path, :exported_clean))
    scoped = ArchCheck.run(SentinelReturns(pkg.Sub; allowed), ctx)
    kinds_and_names = sort!([(finding.kind, finding.symbol) for finding in scoped])
    @test kinds_and_names == [(:sentinel_return, "reexported_inf"), (:stale_allowance, "exported_clean")]
    declared_kinds = ArchCheck.kinds(SentinelReturns())
    @test (:stale_allowance => :error) in declared_kinds
    @test_throws ArgumentError SentinelReturns(pkg.Sub, pkg.Sub)
    @test_throws ArgumentError ArchCheck.run(SentinelReturns(Base), ctx)
end
