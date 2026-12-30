# Same fields: structs of two fields or more whose field names are the same, in any order and of any type

const SAME_FIELDS = load_package("SameFieldsCase", """
include("Sub.jl")
struct Page
    title::String
    size::Float64
end
struct Photo
    size::Int
    title::Symbol
end
struct Span{T}
    first::T
    last::T
end
mutable struct Range
    last::Int
    first::Int
end
const PageAlias = Page
struct Apart
    first::Int
    middle::Int
end
struct OneA
    only::Int
end
struct OneB
    only::Int
end
struct NoneA end
struct NoneB end
""", [
    "Sub.jl" => """
    module Sub
    struct Song
        size::Bool
        title::Bool
    end
    end
    """,
])

@testset "structs with the same field names are one finding, whatever their order, types or module" begin
    ctx = case_context(SAME_FIELDS)
    found = ArchCheck.run(SameFields(), ctx)
    @test evidence_rows(found, :fields) == [
        (:same_fields, "Page,Photo,Sub.Song", "size title"),
        (:same_fields, "Range,Span", "first last"),
    ]
end

@testset "a group kept apart on purpose is left alone, and one that matches no group is stale" begin
    ctx = case_context(SAME_FIELDS)
    (; Page, Photo, Span, Range, Sub) = SAME_FIELDS.pkg
    whole = SameFields(allowed = ((Photo, Sub.Song, Page), (Span, Range)))
    @test isempty(ArchCheck.run(whole, ctx))
    partial = SameFields(allowed = ((Page, Photo), (Span, Range)))
    judged = [(finding.kind, finding.symbol) for finding in ArchCheck.run(partial, ctx)]
    @test judged == [(:same_fields, "Page,Photo,Sub.Song"), (:stale_allowance, "Page,Photo")]
    @test_throws ArgumentError SameFields(allowed = ((Page,),))
end
