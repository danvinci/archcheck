# A closure passed as the first argument to a configured callee is a finding

const CLOSURE_CALLS = load_package("ClosureCalls", """
include("targets.jl")
include("calls.jl")
""", [
    "targets.jl" => """
    differentiate(f, x) = f(x)
    differentiate!(out, f, x) = (out[1] = f(x); out)
    struct Affine
        shift::Int
    end
    (affine::Affine)(x) = x + affine.shift
    top_level(x) = x + 1
    """,
    "calls.jl" => """
    arrow(x, a) = differentiate(t -> t + a, x)
    mutating(out, x, a) = differentiate!(out, t -> t + a, x)
    parenthesized(x, a) = differentiate((t -> t + a), x)
    let_wrapped(x, a) = differentiate(let shift = a; t -> t + shift; end, x)
    anon(x, a) = differentiate(function (t); t + a; end, x)
    function do_form(x, a)
        differentiate(x) do t
            t + a
        end
    end
    function local_def(x, a)
        step(t) = t + a
        differentiate(step, x)
    end
    function local_var(x, a)
        step = t -> t + a
        differentiate(step, x)
    end
    function local_let(x, a)
        step = let shift = a
            t -> t + shift
        end
        differentiate(step, x)
    end
    function local_declared(x, a)
        local step
        step(t) = t + a
        differentiate(step, x)
    end
    function infix_local(x, a)
        step = Affine(a)
        step ∘ y = y + a
        differentiate(step, x)
    end
    broadcasted(xs, a) = differentiate.(t -> t + a, xs)
    named(x) = differentiate(top_level, x)
    forwarded(f, x) = differentiate(f, x)
    function functor_local(x, a)
        step = Affine(a)
        differentiate(step, x)
    end
    functor_inline(x, a) = differentiate(Affine(a), x)
    quoted() = :(differentiate(t -> t + 1, 1))
    """,
])

@testset "closures passed to a configured callee are findings, named functions and functors are none" begin
    ctx = case_context(CLOSURE_CALLS)
    check = ClosureArguments((CLOSURE_CALLS.pkg.differentiate, CLOSURE_CALLS.pkg.differentiate!))
    found = ArchCheck.run(check, ctx)
    rows = evidence_rows(found, :call)
    @test rows == [
        (:closure_argument, "anon", "differentiate(function (t); t + a; end, x)"),
        (:closure_argument, "arrow", "differentiate(t -> t + a, x)"),
        (:closure_argument, "broadcasted", "differentiate.(t -> t + a, xs)"),
        (:closure_argument, "do_form", "differentiate(x) do t t + a end"),
        (:closure_argument, "let_wrapped", "differentiate(let shift = a; t -> t + shift; end, x)"),
        (:closure_argument, "local_declared", "differentiate(step, x)"),
        (:closure_argument, "local_def", "differentiate(step, x)"),
        (:closure_argument, "local_let", "differentiate(step, x)"),
        (:closure_argument, "local_var", "differentiate(step, x)"),
        (:closure_argument, "mutating", "differentiate!(out, t -> t + a, x)"),
        (:closure_argument, "parenthesized", "differentiate((t -> t + a), x)"),
    ]
    declared = ArchCheck.kinds(check)
    @test (:closure_argument => :advisory) in declared
    @test (:stale_allowance => :error) in declared
    @test_throws ArgumentError ClosureArguments(())
    @test_throws ArgumentError ClosureArguments((nothing,))
end

@testset "allowed closure sites stay quiet, and an unused allowance is stale" begin
    ctx = case_context(CLOSURE_CALLS)
    allowed = (("src/calls.jl", :arrow), ("src/calls.jl", :named))
    check = ClosureArguments((CLOSURE_CALLS.pkg.differentiate, CLOSURE_CALLS.pkg.differentiate!); allowed = allowed)
    found = ArchCheck.run(check, ctx)
    closures = [finding for finding in found if finding.kind === :closure_argument]
    @test sort!([finding.symbol for finding in closures]) ==
        ["anon", "broadcasted", "do_form", "let_wrapped", "local_declared", "local_def", "local_let", "local_var",
         "mutating", "parenthesized"]
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test (stale.file, stale.symbol) == (joinpath("src", "calls.jl"), "named")
end
