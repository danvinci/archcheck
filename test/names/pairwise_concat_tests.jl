# `reduce(vcat/hcat, xs; init = ...)` and `foldl`/`foldr` over `vcat`/`hcat` concatenate pairwise;
# `reduce(vcat/hcat, xs)` without `init`, other operators, shadowed names and quotes are none

const PAIRWISE_CONCAT = load_package("PairwiseConcatCase", """
include("concats.jl")
""", [
    "concats.jl" => """
    semi_vcat(xs) = reduce(vcat, xs; init = Int[])
    semi_hcat(xs) = reduce(hcat, xs; init = zeros(0, 0))
    comma_vcat(xs) = reduce(vcat, xs, init = Int[])
    function shorthand_vcat(xs)
        init = Int[]
        reduce(Base.vcat, xs; init)
    end
    qualified_reduce(xs) = Base.reduce(hcat, xs; init = Int[])
    left_fold(xs) = foldl(vcat, xs)
    right_fold(xs) = foldr(hcat, xs)
    fast_vcat(xs) = reduce(vcat, xs)
    fast_hcat(xs) = reduce(hcat, xs)
    sum_init(xs) = reduce(+, xs; init = 0)
    sum_fold(xs) = foldl(+, xs)
    function shadow_reduce(reduce, xs)
        reduce(vcat, xs; init = Int[])
    end
    function shadow_vcat(vcat, xs)
        reduce(vcat, xs; init = Int[])
    end
    quoted_call() = :(reduce(vcat, xs; init = Int[]))
    """,
])

@testset "pairwise vcat and hcat folds are findings, single-allocation reduce and shadows are none" begin
    ctx = case_context(PAIRWISE_CONCAT)
    found = ArchCheck.run(PairwiseConcat(), ctx)
    rows = evidence_rows(found, :call)
    @test rows == [
        (:pairwise_concat, "comma_vcat", "reduce(vcat, xs, init = Int[])"),
        (:pairwise_concat, "left_fold", "foldl(vcat, xs)"),
        (:pairwise_concat, "qualified_reduce", "Base.reduce(hcat, xs; init = Int[])"),
        (:pairwise_concat, "right_fold", "foldr(hcat, xs)"),
        (:pairwise_concat, "semi_hcat", "reduce(hcat, xs; init = zeros(0, 0))"),
        (:pairwise_concat, "semi_vcat", "reduce(vcat, xs; init = Int[])"),
        (:pairwise_concat, "shorthand_vcat", "reduce(Base.vcat, xs; init)"),
    ]
    first_hit = only(finding for finding in found if finding.symbol == "semi_vcat")
    expected_site = (joinpath("src", "concats.jl"), 1)
    @test (first_hit.file, first_hit.line) == expected_site
    declared = ArchCheck.kinds(PairwiseConcat())
    @test (:pairwise_concat => :advisory) in declared
end
