# A break directly inside a multi-iterator for loop exits every iterator and is a finding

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
    """,
])

@testset "CartesianBreaks flags direct breaks in multi-iterator for loops and stays quiet on nested loops and continue" begin
    ctx = case_context(CARTESIAN_LOOPS)
    found = ArchCheck.run(CartesianBreaks(), ctx)
    rows = evidence_rows(found, :iterators)
    @test rows == [
        (:cartesian_break, "breaks_nested_cartesian", "2"),
        (:cartesian_break, "breaks_three", "3"),
        (:cartesian_break, "breaks_two", "2"),
    ]
    nested_hit = only(finding for finding in found if finding.symbol == "breaks_nested_cartesian")
    @test nested_hit.line == 52
    declared = ArchCheck.kinds(CartesianBreaks())
    @test declared == (:cartesian_break => :advisory,)
end
