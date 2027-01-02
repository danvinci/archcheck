# A concrete struct declared mutable or holding a reference cell is a finding with its non-const count and cell fields

const MUTABLE_TYPES = load_package("MutableTypes", """
include("types.jl")
include("cells.jl")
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
    "cells.jl" => """
    struct DirectCell
        id::Int
        built::Base.RefValue{Float64}
    end
    struct HeldCells
        slots::Vector{Base.RefValue{Int}}
        maybe::Union{Nothing,Base.RefValue{Int}}
    end
    struct AtomicCount
        count::Threads.Atomic{Int}
        boxed::Core.Box
    end
    struct PointerRecord
        handle::Ptr{Cvoid}
        target::Ref{Int}
    end
    mutable struct MutableCell
        value::Int
        const cell::Base.RefValue{Int}
    end
    """,
    "Sub.jl" => """
    module Sub
    mutable struct SubMutable
        state::Int
    end
    end
    """,
])

@testset "MutableStructs flags each struct declared mutable or holding a reference cell once, with its mutable field count" begin
    ctx = case_context(MUTABLE_TYPES)
    found = ArchCheck.run(MutableStructs(), ctx)
    rows = evidence_rows(found, :mutable_fields)
    @test rows == [
        (:mutable_struct, "AtomicCount", "0"),
        (:mutable_struct, "DirectCell", "0"),
        (:mutable_struct, "FrozenMutable", "0"),
        (:mutable_struct, "FullMutable", "2"),
        (:mutable_struct, "HeldCells", "0"),
        (:mutable_struct, "MutableCell", "1"),
        (:mutable_struct, "PartialMutable", "1"),
        (:mutable_struct, "SubMutable", "1"),
    ]
    declared = ArchCheck.kinds(MutableStructs())
    @test (:mutable_struct => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "MutableStructs names the fields whose declared type holds a reference cell" begin
    ctx = case_context(MUTABLE_TYPES)
    found = ArchCheck.run(MutableStructs(), ctx)
    by_struct = Dict(finding.symbol => finding for finding in found)
    @test ev(by_struct["DirectCell"], :cell_fields) == "built"
    @test ev(by_struct["HeldCells"], :cell_fields) == "slots maybe"
    @test ev(by_struct["AtomicCount"], :cell_fields) == "count boxed"
    @test ev(by_struct["MutableCell"], :cell_fields) == "cell"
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
    cells_path = joinpath("src", "cells.jl")
    allowed_cells = ((cells_path, :DirectCell), (cells_path, :PointerRecord))
    judged = ArchCheck.run(MutableStructs(; allowed = allowed_cells), ctx)
    rows = [(finding.kind, finding.symbol) for finding in judged if finding.file == cells_path]
    @test sort!(rows) == [
        (:mutable_struct, "AtomicCount"),
        (:mutable_struct, "HeldCells"),
        (:mutable_struct, "MutableCell"),
        (:stale_allowance, "PointerRecord"),
    ]
    @test_throws ArgumentError MutableStructs(pkg.Sub, pkg.Sub)
    @test_throws ArgumentError ArchCheck.run(MutableStructs(Base), ctx)
end

const MANY_MUTABLE_STRUCTS = load_package("ManyMutableStructs", join([
    "struct Field$index; value::Int; end\nstruct Holder$index; item::Field$index; maybe::Union{Nothing,Field$index}; end"
    for index in 1:20
], "\n"))

@testset "MutableStructs keeps holds_type specializations bounded across distinct struct types" begin
    ctx = case_context(MANY_MUTABLE_STRUCTS)
    found = ArchCheck.run(MutableStructs(), ctx)
    @test isempty(found)
    holds_type = getfield(ArchCheck, :holds_type)
    method_instances = getfield(ArchCheck, :method_instances)
    holds_methods = methods(holds_type)
    counts = [length(method_instances(method)) for method in holds_methods]
    spec_count = sum(counts)
    @test spec_count <= 12
end
