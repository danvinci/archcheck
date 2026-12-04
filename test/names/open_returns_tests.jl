# A declared return naming a Base or Core container or record without its parameters states the container but not what
# it holds, so it is a finding; a package's own parametric struct named bare declares its identity and is none
const RETURNS = load_package("Returns", """
include("types.jl")
include("returns.jl")
""", [
    "types.jl" => """
    struct Wrapper{M}
        value::M
    end
    struct Plain
        value::Int
    end
    const Alias = Wrapper
    abstract type Outline{M} end
    """,
    "returns.jl" => """
    listed(xs)::Vector = xs
    named(x)::NamedTuple{(:a, :b)} = x
    bare_named(x)::NamedTuple = x
    maybe(x)::Union{Nothing,Vector} = x
    keyed(x)::Dict = x
    existential(xs)::(Vector{T} where {T}) = xs
    function where_unused(x::T)::Vector where {T}
        x
    end
    opened(x)::Wrapper = x
    aliased(x)::Alias = x
    maybe_wrapped(x)::Union{Nothing,Wrapper} = x
    wrapped_existential(x)::(Wrapper{M} where {M}) = x
    closed_list(xs)::Vector{Int} = xs
    concrete(x)::Plain = x
    typed_names(x)::@NamedTuple{a::Int, b::Int} = x
    function bound(xs::Vector{T})::Vector{T} where {T}
        xs
    end
    outlined(x)::Outline = x
    widened(xs)::AbstractVector = xs
    undeclared(x) = x
    function shadowed(x, Vector)::Vector
        x
    end
    """,
])

@testset "a declared return naming a Base container without its parameters is a finding, a package's own struct none" begin
    ctx = case_context(RETURNS)
    found = ArchCheck.run(OpenReturns(), ctx)
    rows = evidence_rows(found, :type)
    @test rows == [(:open_return, "bare_named", "NamedTuple"),
                   (:open_return, "existential", "Vector{T} where {T}"),
                   (:open_return, "keyed", "Dict"),
                   (:open_return, "listed", "Vector"),
                   (:open_return, "maybe", "Union{Nothing,Vector}"),
                   (:open_return, "named", "NamedTuple{(:a, :b)}"),
                   (:open_return, "where_unused", "Vector")]
    listed = only(finding for finding in found if finding.symbol == "listed")
    @test (listed.file, listed.line) == (joinpath("src", "returns.jl"), 1)
    @test default_severity()[:open_return] === :advisory
end
