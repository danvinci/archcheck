# Calling a method's own `@nospecialize` parameter with no asserted type returns Any

const NOSPECIALIZE_CALLS = load_package("NospecializeCalls", """
include("calls.jl")
""", [
    "calls.jl" => """
    bare(@nospecialize(cb::Function), x) = cb(x)
    broadcasted(@nospecialize(cb::Function), xs) = cb.(xs)
    function body_hint(cb::Function, x)
        @nospecialize cb
        value = cb(x)
        value + 1
    end
    function nested_call(@nospecialize(cb::Function), xs)
        map(x -> cb(x), xs)
    end
    asserted(@nospecialize(cb::Function), x) = cb(x)::Int
    collected(@nospecialize(cb::Function), xs) = Int[cb(x) for x in xs]
    function dropped(@nospecialize(cb::Function), x)
        cb(x)
        0
    end
    quoted(@nospecialize(cb::Function)) = :(cb(1))
    specialized(cb::Function, x) = cb(x)
    @generated function generated_call(kind)
        value = kind()
        :(\$value)
    end
    """,
])

@testset "calling an unspecialized parameter with no asserted type is a finding" begin
    ctx = case_context(NOSPECIALIZE_CALLS)
    found = ArchCheck.run(UntypedNospecializeCalls(), ctx)
    rows = evidence_rows(found, :call)
    @test rows == [(:untyped_nospecialize_call, "bare", "cb(x)"),
                   (:untyped_nospecialize_call, "body_hint", "cb(x)"),
                   (:untyped_nospecialize_call, "broadcasted", "cb.(xs)"),
                   (:untyped_nospecialize_call, "nested_call", "cb(x)")]
    hinted = only(finding for finding in found if finding.symbol == "body_hint")
    @test (hinted.file, hinted.line) == (joinpath("src", "calls.jl"), 5)
    declared = ArchCheck.kinds(UntypedNospecializeCalls())
    @test (:untyped_nospecialize_call => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "allowed untyped nospecialize sites stay quiet, and an unused allowance is stale" begin
    ctx = case_context(NOSPECIALIZE_CALLS)
    check = UntypedNospecializeCalls(allowed = (("src/calls.jl", :bare), ("src/calls.jl", :asserted)))
    found = ArchCheck.run(check, ctx)
    untyped = [finding for finding in found if finding.kind === :untyped_nospecialize_call]
    @test evidence_rows(untyped, :call) == [(:untyped_nospecialize_call, "body_hint", "cb(x)"),
                                            (:untyped_nospecialize_call, "broadcasted", "cb.(xs)"),
                                            (:untyped_nospecialize_call, "nested_call", "cb(x)")]
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test (stale.file, stale.symbol) == (joinpath("src", "calls.jl"), "asserted")
end
