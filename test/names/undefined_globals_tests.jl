# A GlobalRef read in a loaded method's lowered code that its own package module does not define is a finding;
# defined names, locals, quotes, global assignment targets and `@isdefined`-guarded reads are none

const UNDEF_GLOBALS = load_package("UndefGlobals", """
    include("sub/Sub.jl")
    using .Sub

    const DEFINED_VALUE = 10
    defined_helper(x) = x + DEFINED_VALUE

    struct Marker end

    reads_missing(x) = x + MISSING_VALUE
    calls_missing(x) = _missing_helper(x)
    branch_missing(flag) = flag ? BRANCH_MISSING : 1
    kw_missing(x; scale = 1) = x * scale + KW_MISSING

    function assigns_global()
        global ASSIGNED_LATER
        ASSIGNED_LATER = 1
    end

    function assigns_from_missing()
        global ASSIGNED_TARGET
        ASSIGNED_TARGET = RHS_MISSING
    end

    function guarded_missing()
        @isdefined(GUARDED_NAME) ? GUARDED_NAME : 0
    end

    function local_shadow(MISSING_VALUE)
        MISSING_VALUE + 1
    end

    quoted_symbol() = :MISSING_VALUE

    function Base.show(io::IO, ::Marker)
        print(io, SHOW_MISSING)
    end
    """, [
    "sub/Sub.jl" => """
    module Sub
    sub_missing(x) = x + SUB_MISSING
    sub_defined(x) = x + 1
    end
    """,
])

@testset "an undefined GlobalRef read in lowered code is a finding, defined names and guards are none" begin
    ctx = case_context(UNDEF_GLOBALS)
    found = ArchCheck.run(UndefinedGlobals(), ctx)
    rows = evidence_rows(found, :name)
    @test rows == [
        (:undefined_global, "assigns_from_missing", "RHS_MISSING"),
        (:undefined_global, "branch_missing", "BRANCH_MISSING"),
        (:undefined_global, "calls_missing", "_missing_helper"),
        (:undefined_global, "kw_missing", "KW_MISSING"),
        (:undefined_global, "reads_missing", "MISSING_VALUE"),
        (:undefined_global, "show", "SHOW_MISSING"),
        (:undefined_global, "sub_missing", "SUB_MISSING"),
    ]
    sub = only(finding for finding in found if finding.symbol == "sub_missing")
    @test sub.mod === :Sub
    expected_site = (joinpath("src", "sub", "Sub.jl"), 2)
    @test (sub.file, sub.line) == expected_site
    declared = ArchCheck.kinds(UndefinedGlobals())
    @test (:undefined_global => :advisory) in declared
end
