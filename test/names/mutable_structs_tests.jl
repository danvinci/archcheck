# A concrete mutable struct is a finding reporting its non-const field count

const MUTABLE_TYPES = load_package("MutableTypes", """
include("types.jl")
include("Sub.jl")
""", [
    "types.jl" => """
    struct PlainValue
        x::Int
    end
    mutable struct FullMutable
        x::Int
        y::Float64
    end
    mutable struct PartialMutable
        const id::Int
        value::Float64
    end
    mutable struct FrozenMutable
        const id::Int
    end
    const AliasMutable = FullMutable
    """,
    "Sub.jl" => """
    module Sub
    mutable struct SubMutable
        state::Int
    end
    end
    """,
])

@testset "MutableStructs flags concrete mutable structs with their mutable field counts" begin
    ctx = case_context(MUTABLE_TYPES)
    found = ArchCheck.run(MutableStructs(), ctx)
    rows = evidence_rows(found, :mutable_fields)
    @test rows == [
        (:mutable_struct, "FrozenMutable", "0"),
        (:mutable_struct, "FullMutable", "2"),
        (:mutable_struct, "PartialMutable", "1"),
        (:mutable_struct, "SubMutable", "1"),
    ]
    declared = ArchCheck.kinds(MutableStructs())
    @test (:mutable_struct => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "MutableStructs supports module scoping, allowances and stale_allowance reporting" begin
    ctx = case_context(MUTABLE_TYPES)
    pkg = MUTABLE_TYPES.pkg
    sub_only = ArchCheck.run(MutableStructs(pkg.Sub), ctx)
    @test evidence_rows(sub_only, :mutable_fields) == [(:mutable_struct, "SubMutable", "1")]
    types_path = joinpath("src", "types.jl")
    sub_path = joinpath("src", "Sub.jl")
    allowed = ((sub_path, :SubMutable), (types_path, :PlainValue))
    scoped = ArchCheck.run(MutableStructs(pkg.Sub; allowed), ctx)
    @test [(finding.kind, finding.symbol) for finding in scoped] == [(:stale_allowance, "PlainValue")]
    @test_throws ArgumentError MutableStructs(pkg.Sub, pkg.Sub)
    @test_throws ArgumentError ArchCheck.run(MutableStructs(Base), ctx)
end
