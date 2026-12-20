# Array arguments a method grows together are a finding; arguments it grows apart are none

const SPLIT_LAYOUT = load_package("SplitLayout", """
include("together.jl")
include("apart.jl")
""", [
    "together.jl" => """
    function add_corner!(points::Vector{Float64}, partners::Vector{Int}, place::Float64)
        push!(points, place)
        push!(partners, 0)
        nothing
    end
    function add_rows!(lower, row_keys, needs::Vector{Float64})
        isempty(needs) && return nothing
        append!(lower, needs)
        append!(row_keys, (:order for _ in needs))
        for need in needs
            need > 0.0 || continue
            push!(lower, need)
            push!(row_keys, :extra)
        end
        nothing
    end
    function add_shells!(upper::Vector{T}, lower::Vector{T}, names::Vector{Symbol}, place::T) where {T}
        push!(upper, place)
        push!(lower, -place)
        place > 0 && push!(names, :raised)
        nothing
    end
    function add_keyed!(starts::Vector{Int}; stops::Vector{Int} = Int[])
        push!(starts, 1)
        push!(stops, 2)
        stops
    end
    """,
    "apart.jl" => """
    by_arm!(a::Vector{Int}, b::Vector{Int}, is_first::Bool) = is_first ? push!(a, 1) : push!(b, 1)
    by_test!(a::Vector{Int}, b::Vector{Int}) = isempty(push!(a, 1)) || push!(b, 1)
    function by_exit!(a::Vector{Int}, b::Vector{Int}, is_done::Bool)
        push!(a, 1)
        is_done && return nothing
        push!(b, 1)
        nothing
    end
    function by_loop!(a::Vector{Int}, b::Vector{Int})
        while length(push!(a, 1)) < 3
        end
        push!(b, 1)
    end
    by_closure!(a::Vector{Int}, b::Vector{Int}, run) = (foreach(value -> push!(a, value), run); push!(b, 0))
    by_element!(a::Vector{Int}, b::Vector{Int}, run) = ([push!(a, value) for value in run]; push!(b, 0))
    by_count!(a::Vector{Int}, b::Vector{Int}) = (push!(a, 1, 2); push!(b, 1))
    by_splat!(a::Vector{Int}, b::Vector{Int}, run) = (push!(a, run...); push!(b, 1))
    by_grower!(a::Vector{Int}, b::Vector{Int}, run) = (append!(a, run); push!(b, 1))
    by_order!(a::Vector{Int}, b::Vector{Int}) = (push!(a, 1); pushfirst!(a, 2); pushfirst!(b, 2); push!(b, 1))
    by_rebinding!(a::Vector{Int}, b::Vector{Int}) = (a = Int[]; push!(a, 1); push!(b, 1))
    by_default!(a::Vector{Int}, b = push!(a, 1)) = push!(b, 1)
    by_set!(a::Vector{T}, seen::Set{T}, value::T) where {T} = (push!(a, value); push!(seen, value))
    adds_nothing!(a::Vector{Int}, b::Vector{Int}) = (push!(a); push!(b))
    quoted() = :(grow!(a, b) = (push!(a, 1); push!(b, 2)))
    function own_arrays(run::Vector{Int})
        lows = Int[]
        highs = Int[]
        for value in run
            push!(lows, value)
            push!(highs, value + 1)
        end
        (; lows, highs)
    end
    """,
])

@testset "SplitRecords flags array arguments grown together and stays quiet on arguments grown apart" begin
    ctx = case_context(SPLIT_LAYOUT)
    found = ArchCheck.run(SplitRecords(), ctx)
    rows = evidence_rows(found, :arguments, :steps)
    @test rows == [
        (:split_record, "add_corner!:points", "points, partners", "1"),
        (:split_record, "add_keyed!:stops", "stops, starts", "1"),
        (:split_record, "add_rows!:lower", "lower, row_keys", "2"),
        (:split_record, "add_shells!:upper", "upper, lower", "1"),
    ]
    rows_hit = only(finding for finding in found if finding.symbol == "add_rows!:lower")
    @test rows_hit.line == 6
    declared = ArchCheck.kinds(SplitRecords())
    @test declared == (:split_record => :advisory,)
end
