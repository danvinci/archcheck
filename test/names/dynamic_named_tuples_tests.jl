# An unparameterized NamedTuple(itr) call read with no asserted type stays abstract

const DYNAMIC_NT = load_package("DynamicNT", """
from_pairs(pairs) = NamedTuple(pairs)
from_qualified(pairs) = Base.NamedTuple(pairs)
typed_pairs(pairs) = NamedTuple(pairs)::@NamedTuple{a::Int}
empty_nt() = NamedTuple()
static_keys(values) = NamedTuple{(:a, :b)}(values)
from_literal(x) = NamedTuple((; a = x))
function discarded(pairs)
    NamedTuple(pairs)
    1
end
function shadowed(pairs)
    NamedTuple = identity
    NamedTuple(pairs)
end
""")

@testset "untyped NamedTuple(itr) calls are flagged, while typed, empty, parameterized and discarded calls stay quiet" begin
    ctx = case_context(DYNAMIC_NT)
    found = ArchCheck.run(DynamicNamedTuples(), ctx)
    rows = evidence_rows(found, :call)
    @test rows == [(:dynamic_named_tuple, "from_pairs", "NamedTuple(pairs)"),
                   (:dynamic_named_tuple, "from_qualified", "Base.NamedTuple(pairs)")]
    path = joinpath("src", "DynamicNT.jl")
    allowed = ((path, :from_pairs), (path, :empty_nt))
    filtered = ArchCheck.run(DynamicNamedTuples(; allowed), ctx)
    pairs = sort!([(finding.kind, finding.symbol) for finding in filtered])
    @test pairs == [(:dynamic_named_tuple, "from_qualified"), (:stale_allowance, "empty_nt")]
    declared_kinds = ArchCheck.kinds(DynamicNamedTuples())
    @test (:dynamic_named_tuple => :advisory) in declared_kinds
    @test (:stale_allowance => :error) in declared_kinds
end
