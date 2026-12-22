# A break that leaves a multi-iterator for loop exits every iterator and is a finding

const CARTESIAN_LOOPS = load_package("CartesianLoops", """
include("loops.jl")
""", [
    "loops.jl" => """
    function breaks_two(n::Int)
        total = 0
        for a in 1:n, b in 1:n
            a + b > n && break
            total += a + b
        end
        total
    end
    function breaks_three(n::Int)
        total = 0
        for a in 1:n, b in 1:n, c in 1:n
            if a == b == c
                break
            end
            total += 1
        end
        total
    end
    function nested_single(n::Int)
        total = 0
        for a in 1:n
            for b in 1:n
                a == b && break
                total += 1
            end
        end
        total
    end
    function breaks_inner_while(n::Int)
        total = 0
        for a in 1:n, b in 1:n
            step = a + b
            while step > 0
                break
            end
            total += step
        end
        total
    end
    function continues_two(n::Int)
        total = 0
        for a in 1:n, b in 1:n
            a == b && continue
            total += a + b
        end
        total
    end
    function breaks_nested_cartesian(n::Int)
        total = 0
        for a in 1:n, b in 1:n
            for c in 1:n, d in 1:n
                c == d && break
                total += a + b + c + d
            end
        end
        total
    end
    quoted_loop() = :(for a in 1:2, b in 1:2; break; end)
    using Base: @label as @section
    function leaves_unnamed_block(n::Int)
        for a in 1:n, b in 1:n
            @section begin
                a == b && break
            end
        end
    end
    function leaves_qualified_block(n::Int)
        for a in 1:n, b in 1:n
            @Base.label begin
                a == b && break
            end
        end
    end
    function leaves_named_block(n::Int)
        for a in 1:n, b in 1:n
            @label var"this pair" begin
                for c in 1:n
                    a == c && break var"this pair"
                end
            end
        end
    end
    function leaves_inner_header(n::Int)
        for a in 1:n, b in 1:n
            for c in (a == b && break; 1:n)
            end
        end
    end
    function breaks_to_outer_loop(n::Int)
        @label rows for a in 1:n
            for b in 1:n, c in 1:n
                b == c && break rows
            end
        end
    end
    function breaks_past_inner_block(n::Int)
        @label search begin
            for a in 1:n, b in 1:n
                @label begin
                    a == b && break search
                end
            end
        end
    end
    """,
], """
[compat]
julia = "1.14"
""")

@testset "CartesianBreaks flags a break that leaves a multi-iterator for loop, by name or not, and no other" begin
    ctx = case_context(CARTESIAN_LOOPS)
    found = ArchCheck.run(CartesianBreaks(), ctx)
    rows = evidence_rows(found, :iterators)
    @test rows == [
        (:cartesian_break, "breaks_nested_cartesian", "2"),
        (:cartesian_break, "breaks_past_inner_block", "2"),
        (:cartesian_break, "breaks_three", "3"),
        (:cartesian_break, "breaks_to_outer_loop", "2"),
        (:cartesian_break, "breaks_two", "2"),
    ]
    nested_hit = only(finding for finding in found if finding.symbol == "breaks_nested_cartesian")
    @test nested_hit.line == 52
    declared = ArchCheck.kinds(CartesianBreaks())
    @test declared == (:cartesian_break => :advisory,)
end
