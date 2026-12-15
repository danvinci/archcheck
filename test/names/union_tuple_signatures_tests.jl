# A tuple parameter whose slots combine concrete types freely is a finding

const TUPLE_SIGNATURES = load_package("TupleSignatures", """
include("types.jl")
include("open.jl")
include("closed.jl")
""", [
    "types.jl" => """
    abstract type Part end
    struct Plate <: Part end
    struct Rod <: Part end
    struct Holder{T}
        held::T    # whatever the holder wraps
    end
    struct Assembly
        parts::Tuple{Vararg{Part}}   # its constructor repeats this type
    end
    const Number2 = Union{Int,Float64}
    const Parts = Tuple{Vararg{Part}}
    """,
    "open.jl" => """
    abstract_tail(parts::Tuple{Vararg{Part}}) = length(parts)
    union_tail(values::Tuple{Vararg{Number2}}) = length(values)
    aliased(parts::Parts) = length(parts)
    free_length(parts::NTuple{N,Part}) where {N} = N
    inner_length(values::NTuple{N,Number2} where N) = length(values)
    prefixed(parts::Tuple{Int,Vararg{Part}}) = length(parts)
    parametric_tail(held::Tuple{Vararg{Holder}}) = length(held)
    four_unions(values::NTuple{4,Number2}) = length(values)
    three_unions(values::NTuple{3,Number2}) = length(values)
    optional(parts::Union{Nothing,Tuple{Vararg{Part}}}) = isnothing(parts)
    bounded(parts::T) where {T<:Tuple{Vararg{Part}}} = length(parts)
    nested(pairs::Tuple{Tuple{Vararg{Part}},Int}) = length(pairs)
    keyword(x::Int; parts::Tuple{Vararg{Part}} = ()) = x + length(parts)
    keyword_body(parts::Tuple{Vararg{Part}}; scale::Int = 1) = scale * length(parts)
    defaulted(parts::Tuple{Vararg{Part}}, scale::Int = 1) = scale * length(parts)
    two(left::Tuple{Vararg{Part}}, right::Tuple{Vararg{Part}}) = length(left) + length(right)
    Base.length(::Part, parts::Tuple{Vararg{Part}}) = length(parts)
    """,
    "closed.jl" => """
    concrete_tail(values::Tuple{Vararg{Float64}}) = length(values)
    two_unions(values::Tuple{Union{Nothing,Plate},Union{Nothing,Plate}}) = length(values)
    one_type(parts::Tuple{Vararg{T}}) where {T<:Part} = length(parts)
    one_number(values::NTuple{3,T}) where {T<:Real} = length(values)
    hinted(@nospecialize(parts::Tuple{Vararg{Part}})) = length(parts)
    function body_hint(parts::Tuple{Vararg{Part}})
        @nospecialize parts
        length(parts)
    end
    hinted_keyword(x::Int; @nospecialize(parts::Tuple{Vararg{Part}} = ())) = x + length(parts)
    hinted_body(@nospecialize(parts::Tuple{Vararg{Part}}); scale::Int = 1) = scale * length(parts)
    hinted_default(@nospecialize(parts::Tuple{Vararg{Part}}), scale::Int = 1) = scale * length(parts)
    slurped(parts::Part...) = length(parts)
    vector(parts::Vector{Part}) = length(parts)
    concrete_inside(values::Tuple{Vararg{Vector{Part}}}) = length(values)
    untyped(parts) = length(parts)
    empty_tuple(::Tuple{}) = 0
    """,
])

@testset "tuple parameters with an unbounded or wide product of slot types are findings, closed and hinted ones none" begin
    ctx = case_context(TUPLE_SIGNATURES)
    found = ArchCheck.run(UnionTupleSignatures(), ctx)
    rows = evidence_rows(found, :parameter, :combinations)
    @test rows == [
        (:union_tuple_signature, "abstract_tail", "parts", "unbounded"),
        (:union_tuple_signature, "aliased", "parts", "unbounded"),
        (:union_tuple_signature, "bounded", "parts", "unbounded"),
        (:union_tuple_signature, "defaulted", "parts", "unbounded"),
        (:union_tuple_signature, "four_unions", "values", "16"),
        (:union_tuple_signature, "free_length", "parts", "unbounded"),
        (:union_tuple_signature, "inner_length", "values", "unbounded"),
        (:union_tuple_signature, "keyword", "parts", "unbounded"),
        (:union_tuple_signature, "keyword_body", "parts", "unbounded"),
        (:union_tuple_signature, "length", "parts", "unbounded"),
        (:union_tuple_signature, "nested", "pairs", "unbounded"),
        (:union_tuple_signature, "optional", "parts", "unbounded"),
        (:union_tuple_signature, "parametric_tail", "held", "unbounded"),
        (:union_tuple_signature, "prefixed", "parts", "unbounded"),
        (:union_tuple_signature, "three_unions", "values", "8"),
        (:union_tuple_signature, "two", "left", "unbounded"),
        (:union_tuple_signature, "two", "right", "unbounded"),
        (:union_tuple_signature, "union_tail", "values", "unbounded"),
    ]
    @test all(finding -> finding.file == joinpath("src", "open.jl"), found)
    wide = only(finding for finding in found if finding.symbol == "four_unions")
    @test wide.line == 8
    @test ev(wide, :type) == "NTuple{4, Union{Float64, Int64}}"
    declared = ArchCheck.kinds(UnionTupleSignatures())
    @test (:union_tuple_signature => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "max_combinations moves the fixed-length bar and leaves unbounded tuples findings" begin
    ctx = case_context(TUPLE_SIGNATURES)
    flagged(limit) = Set(finding.symbol for finding in ArchCheck.run(UnionTupleSignatures(max_combinations = limit), ctx))
    strict = flagged(4)
    @test "two_unions" in strict
    @test "three_unions" in strict
    loose = flagged(17)
    @test !("four_unions" in loose)
    @test "abstract_tail" in loose
    @test_throws ArgumentError UnionTupleSignatures(max_combinations = 1)
end

@testset "allowed tuple signatures stay quiet, and an unused allowance is stale" begin
    ctx = case_context(TUPLE_SIGNATURES)
    allowed = (("src/open.jl", :two), ("src/closed.jl", :hinted))
    found = ArchCheck.run(UnionTupleSignatures(; allowed), ctx)
    flagged = Set(finding.symbol for finding in found if finding.kind === :union_tuple_signature)
    @test !("two" in flagged)
    @test "keyword" in flagged
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test (stale.file, stale.symbol) == (joinpath("src", "closed.jl"), "hinted")
end
