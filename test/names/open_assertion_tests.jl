# A type assertion in a method body naming a parametric concrete type without its parameters leaves the value
# abstract, so it is a finding; an abstract type, a concrete or parameterized assertion, a declaration and a name that
# resolves to no type are none

const ASSERTIONS = load_package("Assertions", """
include("types.jl")
include("asserts.jl")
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
    "asserts.jl" => """
    opened(task) = fetch(task)::Wrapper
    aliased(task) = fetch(task)::Alias
    qualified(xs) = first(xs)::Base.Vector
    closed(task) = fetch(task)::Wrapper{Int}
    concrete(task) = fetch(task)::Plain
    matched(task, x) = fetch(task)::typeof(x)
    parameter(task, ::Wrapper{M}) where {M} = fetch(task)::Wrapper{M}
    argument(x::Wrapper) = x
    returned(x)::Wrapper = x
    function declared(x)
        local held::Wrapper = x
        typed::Wrapper = x
        (held, typed)
    end
    unknown(task) = fetch(task)::NoSuchType
    function shadowed(task, Wrapper)
        fetch(task)::Wrapper
    end
    closure(xs) = map((x::Wrapper) -> x, xs)
    function nested(task)
        inner() = fetch(task)::Wrapper
        inner()
    end
    loaded = Wrapper(1)::Wrapper
    each(xs) = [x::Vector for x in xs]
    widened(xs) = first(xs)::AbstractVector
    typed(task) = fetch(task)::Type
    outlined(task) = fetch(task)::Outline
    where_concrete(task) = fetch(task)::(Wrapper{M} where {M})
    where_namedtuple(task) = fetch(task)::(@NamedTuple{a::Int, laid::L} where {L})
    where_bounded(task) = fetch(task)::(Wrapper{M} where {Int <: M <: Real})
    where_nested(task) = fetch(task)::(Base.Pair{A,B} where A where B)
    where_shadow_outer(task, ::Type{L}) where {L} = fetch(task)::(Wrapper{L} where {L})
    where_abstract(task) = fetch(task)::(Outline{M} where {M})
    where_unused(task) = fetch(task)::(Wrapper{Int} where {M})
    function where_shadowed_head(task, Wrapper)
        fetch(task)::(Wrapper{M} where {M})
    end
    where_arg(x::(Wrapper{M} where {M})) = x
    where_returned(x)::(Wrapper{M} where {M}) = x
    function where_declared(x)
        local held::(Wrapper{M} where {M}) = x
        held
    end
    """,
])

@testset "an assertion to a parametric type written without its parameters is a finding, a declaration none" begin
    ctx = case_context(ASSERTIONS)
    found = ArchCheck.run(OpenAssertions(), ctx)
    rows = evidence_rows(found, :type)
    @test rows == [(:open_assertion, "aliased", "Alias"),
                   (:open_assertion, "each", "Vector"),
                   (:open_assertion, "inner", "Wrapper"),
                   (:open_assertion, "opened", "Wrapper"),
                   (:open_assertion, "qualified", "Base.Vector"),
                   (:open_assertion, "where_bounded", "Wrapper{M} where {Int <: M <: Real}"),
                   (:open_assertion, "where_concrete", "Wrapper{M} where {M}"),
                   (:open_assertion, "where_namedtuple", "@NamedTuple{a::Int, laid::L} where {L}"),
                   (:open_assertion, "where_nested", "Base.Pair{A,B} where A where B"),
                   (:open_assertion, "where_shadow_outer", "Wrapper{L} where {L}")]
    opened = only(finding for finding in found if finding.symbol == "opened")
    @test (opened.file, opened.line) == (joinpath("src", "asserts.jl"), 1)
    inner = only(finding for finding in found if finding.symbol == "inner")
    @test inner.line == 21
    @test (:open_assertion => :advisory) in ArchCheck.kinds(OpenAssertions())
end
