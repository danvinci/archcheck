# A method's declared return naming a parametric concrete type without its parameters tells callers nothing concrete,
# so it is a finding; a closed, concrete, abstract or where-bound declaration and an undeclared return are none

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
    opened(x)::Wrapper = x
    aliased(x)::Alias = x
    listed(xs)::Vector = xs
    named(x)::NamedTuple{(:a, :b)} = x
    bare_named(x)::NamedTuple = x
    maybe(x)::Union{Nothing,Wrapper} = x
    existential(x)::(Wrapper{M} where {M}) = x
    function long_form(x)::Wrapper
        x
    end
    function where_unused(x::T)::Wrapper where {T}
        x
    end
    closed(x)::Wrapper{Int} = x
    concrete(x)::Plain = x
    typed_names(x)::@NamedTuple{a::Int, b::Int} = x
    function bound(x::M)::Wrapper{M} where {M}
        Wrapper(x)
    end
    outlined(x)::Outline = x
    widened(xs)::AbstractVector = xs
    undeclared(x) = x
    function shadowed(x, Wrapper)::Wrapper
        x
    end
    """,
])

@testset "a declared return naming a parametric type without its parameters is a finding" begin
    ctx = case_context(RETURNS)
    found = ArchCheck.run(OpenReturns(), ctx)
    rows = evidence_rows(found, :type)
    @test rows == [(:open_return, "aliased", "Alias"),
                   (:open_return, "bare_named", "NamedTuple"),
                   (:open_return, "existential", "Wrapper{M} where {M}"),
                   (:open_return, "listed", "Vector"),
                   (:open_return, "long_form", "Wrapper"),
                   (:open_return, "maybe", "Union{Nothing,Wrapper}"),
                   (:open_return, "named", "NamedTuple{(:a, :b)}"),
                   (:open_return, "opened", "Wrapper"),
                   (:open_return, "where_unused", "Wrapper")]
    opened = only(finding for finding in found if finding.symbol == "opened")
    @test (opened.file, opened.line) == (joinpath("src", "returns.jl"), 1)
    @test default_severity()[:open_return] === :advisory
end
