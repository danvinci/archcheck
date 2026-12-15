# A named tuple carrying a closure out of the function that builds it is a finding

const CLOSURE_RECORDS = load_package("ClosureRecords", """
include("crossing.jl")
include("staying.jl")
""", [
    "crossing.jl" => """
    draw(ops) = ops.lay(1)
    top_level(x) = x + 1
    returned(a) = (; lay = x -> x + a)
    parenthesized(a) = (lay = (x -> x + a), size = a)
    function shorthand(a)
        lay = x -> x + a
        (; a, lay)
    end
    function local_method(a)
        lay(x) = x + a
        return (; lay)
    end
    passed(a) = draw((; lay = x -> x + a))
    keyword(a) = draw(; ops = (; lay = x -> x + a))
    broadcasted(a) = draw.(((; lay = x -> x + a),))
    function through_local(a)
        ops = (; lay = x -> x + a)
        draw(ops)
    end
    function through_two_locals(a)
        ops = (; lay = x -> x + a)
        kept = ops
        kept
    end
    function branched(a, flag)
        flag ? (; lay = x -> x + a) : (; lay = top_level)
    end
    function chosen(a, flag)
        (; lay = flag ? (x -> x + a) : top_level)
    end
    nested(a) = (; inner = (; lay = x -> x + a), size = a)
    listed(a) = [(; lay = x -> x + a + shift) for shift in 1:2]
    splatted(a) = draw(; (; ops = x -> x + a)...)
    two_fields(a) = (; lay = x -> x + a, lift = function (x) x - a end)
    function stored!(held, a)
        held[1] = (; lay = x -> x + a)
        nothing
    end
    function from_closure(xs, a)
        map(xs) do shift
            (; lay = x -> x + a + shift)
        end
    end
    defaulted(a; ops = (; lay = x -> x + 1)) = ops.lay(a)
    """,
    "staying.jl" => """
    function destructured(a)
        (; lay, size) = (; lay = x -> x + a, size = a)
        lay(size)
    end
    function field_read(a)
        ops = (; lay = x -> x + a)
        ops.lay(a)
    end
    function unpacked_local(a)
        ops = (; lay = x -> x + a, size = a)
        (; lay, size) = ops
        lay(size)
    end
    function target_names(given, a)
        lay = x -> x + a
        (; lay) = given
        lay(a)
    end
    function looped(a)
        total = 0
        for (; lay) in ((; lay = x -> x + a),)
            total += lay(1)
        end
        total
    end
    unpacked_argument((; lay), a) = lay(a)
    named_function() = (; lay = top_level)
    forwarded(lay) = (; lay)
    called_value(a) = (; size = (x -> x + a)(1))
    plain(a) = (; a, size = 2)
    quoted() = :(draw((; lay = x -> x + 1)))
    anonymous_keywords() = map((; lay = x -> x) -> lay(1), ())
    const OPS = (; lay = x -> x + 1)
    module Inner
        loose = (; lay = x -> x + 1)
    end
    """,
])

@testset "a named tuple whose field holds a closure is a finding where it leaves its function, quiet where it stays" begin
    ctx = case_context(CLOSURE_RECORDS)
    found = ArchCheck.run(ClosureNamedTuples(), ctx)
    rows = evidence_rows(found, :field, :crossing)
    @test rows == [
        (:closure_named_tuple, "branched", "lay", "returned"),
        (:closure_named_tuple, "broadcasted", "lay", "passed"),
        (:closure_named_tuple, "chosen", "lay", "returned"),
        (:closure_named_tuple, "defaulted", "lay", "passed"),
        (:closure_named_tuple, "from_closure", "lay", "returned"),
        (:closure_named_tuple, "keyword", "lay", "passed"),
        (:closure_named_tuple, "listed", "lay", "returned"),
        (:closure_named_tuple, "local_method", "lay", "returned"),
        (:closure_named_tuple, "nested", "lay", "returned"),
        (:closure_named_tuple, "parenthesized", "lay", "returned"),
        (:closure_named_tuple, "passed", "lay", "passed"),
        (:closure_named_tuple, "returned", "lay", "returned"),
        (:closure_named_tuple, "shorthand", "lay", "returned"),
        (:closure_named_tuple, "splatted", "ops", "passed"),
        (:closure_named_tuple, "stored!", "lay", "stored"),
        (:closure_named_tuple, "through_local", "lay", "passed"),
        (:closure_named_tuple, "through_two_locals", "lay", "returned"),
        (:closure_named_tuple, "two_fields", "lay", "returned"),
        (:closure_named_tuple, "two_fields", "lift", "returned"),
    ]
    @test all(finding -> finding.file == joinpath("src", "crossing.jl"), found)
    traced = only(finding for finding in found if finding.symbol == "through_local")
    @test traced.line == 17
    declared = ArchCheck.kinds(ClosureNamedTuples())
    @test (:closure_named_tuple => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "allowed closure-carrying named tuples stay quiet, and an unused allowance is stale" begin
    ctx = case_context(CLOSURE_RECORDS)
    allowed = (("src/crossing.jl", :two_fields), ("src/staying.jl", :field_read))
    found = ArchCheck.run(ClosureNamedTuples(; allowed), ctx)
    carried = Set(finding.symbol for finding in found if finding.kind === :closure_named_tuple)
    @test !("two_fields" in carried)
    @test "returned" in carried
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test (stale.file, stale.symbol) == (joinpath("src", "staying.jl"), "field_read")
end
