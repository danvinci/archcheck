# A concrete struct field whose stored type holds a NamedTuple is a finding, unless listed in allowed

const NAMED_FIELDS = load_package("NamedFields", """
include("types.jl")
include("Child.jl")
""", [
    "types.jl" => """
    struct Direct
        raw::NamedTuple                        # bare NamedTuple field
        concrete::@NamedTuple{a::Int, b::Int}  # typed NamedTuple field
        plain::Int                             # non-NamedTuple field
    end
    struct Parametric{S<:NamedTuple, T}
        spec::S                                # bounded NamedTuple parameter
        free::T                                # unconstrained parameter
        items::Vector{S}                       # container of NamedTuple parameter
    end
    struct Wrapper{P<:Parametric}
        inner::P                               # holds Parametric, not a NamedTuple of its own
    end
    struct Containers
        maybe::Union{Nothing, @NamedTuple{x::Int}}   # nullable NamedTuple
        list::Vector{@NamedTuple{k::Symbol}}         # vector of NamedTuples
        tail::Tuple{Vararg{@NamedTuple{v::Int}}}     # vararg of NamedTuples
    end
    struct Clean
        count::Int                             # scalar count
        values::Vector{Float64}                # concrete vector
    end
    const RecordAlias = @NamedTuple{a::Int, b::Int}
    """,
    "Child.jl" => """
    module Child
    struct Nested
        bag::Dict{Symbol, @NamedTuple{z::Float64}}   # nested module struct holding NamedTuple
    end
    end
    """,
])

@testset "a concrete struct field holding a NamedTuple is a finding across modules, without flagging outer wrappers" begin
    ctx = case_context(NAMED_FIELDS)
    found = ArchCheck.run(NamedTupleFields(), ctx)
    rows = sort!([(finding.kind, string(finding.mod), finding.file, finding.symbol) for finding in found])
    types_path = joinpath("src", "types.jl")
    child_path = joinpath("src", "Child.jl")
    @test rows == [(:named_tuple_field, "Child", child_path, "Nested.bag"),
                   (:named_tuple_field, "NamedFields", types_path, "Containers.list"),
                   (:named_tuple_field, "NamedFields", types_path, "Containers.maybe"),
                   (:named_tuple_field, "NamedFields", types_path, "Containers.tail"),
                   (:named_tuple_field, "NamedFields", types_path, "Direct.concrete"),
                   (:named_tuple_field, "NamedFields", types_path, "Direct.raw"),
                   (:named_tuple_field, "NamedFields", types_path, "Parametric.items"),
                   (:named_tuple_field, "NamedFields", types_path, "Parametric.spec")]
    direct = only(finding for finding in found if finding.symbol == "Direct.raw")
    @test direct.line == 1
    @test ev(direct, :declared) == "NamedTuple"
    declared_kinds = ArchCheck.kinds(NamedTupleFields())
    @test (:named_tuple_field => :advisory) in declared_kinds
end

@testset "allowed NamedTuple fields are skipped and unused allowances report stale_allowance" begin
    ctx = case_context(NAMED_FIELDS)
    types_path = joinpath("src", "types.jl")
    allowed = ((types_path, :Direct, :raw), (types_path, :Clean, :count))
    found = ArchCheck.run(NamedTupleFields(; allowed), ctx)
    kept = sort!([finding.symbol for finding in found if finding.kind === :named_tuple_field])
    @test !("Direct.raw" in kept)
    @test "Direct.concrete" in kept
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test (stale.file, stale.symbol) == (types_path, "Clean.count")
    declared_kinds = ArchCheck.kinds(NamedTupleFields())
    @test (:stale_allowance => :error) in declared_kinds
end
