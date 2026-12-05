# A Base.invokelatest call read with no asserted type is a finding: bare, qualified or broadcast whose value the code
# reads. An assertion on the call, a typed comprehension around it, a discarded call, a quoted call and an invokelatest
# that resolves to a local or to the package's own function are none

const INVOKELATEST_CALLS = load_package("InvokelatestCalls", """
include("own.jl")
include("calls.jl")
""", [
    "own.jl" => """
    module Own
    invokelatest(f, x) = f(x)
    end
    """,
    "calls.jl" => """
    bare(x) = invokelatest(identity, x)
    qualified(x) = Base.invokelatest(identity, x)
    broadcasted(xs) = Base.invokelatest.(identity, xs)
    function kept(x)
        value = invokelatest(identity, x)
        value + 1
    end
    asserted(x) = invokelatest(identity, x)::Int
    collected(xs) = Int[Base.invokelatest(identity, x) for x in xs]
    filtered(xs) = Int[invokelatest(identity, x) for x in xs if x > 0]
    function dropped(x)
        Base.invokelatest(identity, x)
        0
    end
    quoted() = :(Base.invokelatest(identity, 1))
    own(x) = Own.invokelatest(identity, x)
    shadowed(invokelatest, x) = invokelatest(identity, x)
    """,
])

@testset "invokelatest read with no asserted type is a finding, a typed or dropped call none" begin
    ctx = case_context(INVOKELATEST_CALLS)
    found = ArchCheck.run(UntypedInvokelatest(), ctx)
    rows = evidence_rows(found, :call)
    @test rows == [(:untyped_invokelatest, "bare", "invokelatest(identity, x)"),
                   (:untyped_invokelatest, "broadcasted", "Base.invokelatest.(identity, xs)"),
                   (:untyped_invokelatest, "kept", "invokelatest(identity, x)"),
                   (:untyped_invokelatest, "qualified", "Base.invokelatest(identity, x)")]
    kept = only(finding for finding in found if finding.symbol == "kept")
    @test (kept.file, kept.line) == (joinpath("src", "calls.jl"), 5)
    declared = ArchCheck.kinds(UntypedInvokelatest())
    @test (:untyped_invokelatest => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "allowed untyped invokelatest sites stay quiet, and an unused allowance is stale" begin
    ctx = case_context(INVOKELATEST_CALLS)
    check = UntypedInvokelatest(allowed = (("src/calls.jl", :bare), ("src/calls.jl", :asserted)))
    found = ArchCheck.run(check, ctx)
    untyped = [finding for finding in found if finding.kind === :untyped_invokelatest]
    @test evidence_rows(untyped, :call) == [(:untyped_invokelatest, "broadcasted", "Base.invokelatest.(identity, xs)"),
                                            (:untyped_invokelatest, "kept", "invokelatest(identity, x)"),
                                            (:untyped_invokelatest, "qualified", "Base.invokelatest(identity, x)")]
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test (stale.file, stale.symbol) == (joinpath("src", "calls.jl"), "asserted")
end
