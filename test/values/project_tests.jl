# The caller allowlist, over written sources.

const CALLER_ROOT = load_package("CallerRoot", """
include("calls/readers.jl")
include("calls/outside.jl")
include("calls/owner/root.jl")
include("calls/loaded.jl")
include("calls/bound.jl")
""", [
    "calls/loaded.jl" => "const FOUND = root_find(1)\n",
    # Clauses, a definition and its docstring name a guarded function without reading it; a bound handle reads it.
    "calls/bound.jl" => """
    using Base: isodd
    import Base: iseven
    function other_find end
    \"\"\"Finds the other.\"\"\"
    other_find(x) = x
    const handle = root_find
    """,
    "calls/readers.jl" => """
    function allowed_reader(x)
        root_find(x)
    end
    function both(x)
        other_find(x)
        root_find(x)
    end
    """,
    "calls/outside.jl" => """
    function outsider(x)
        root_find(x)
    end
    function qualified(x)
        M.root_find(x)
    end
    function shadowed(root_find)
        root_find(1)
    end
    function clean(x)
        helper(x)
    end
    function helper(x)
        x
    end
    """,
    "calls/owner/root.jl" => """
    function root_find(x)
        x
    end
    function uses_own(x)
        root_find(x)
    end
    """,
])

const ABSENT_ROOT = load_package("AbsentRoot", "x() = 1\n")

@testset "an unlisted definition or load-time code that reads a guarded name is an error" begin
    ctx = case_context(CALLER_ROOT)
    allowed = (("src/calls/readers.jl", :allowed_reader),)
    callees = (:root_find, :other_find, :isodd, :iseven)
    exempt = ("src/calls/owner",)
    check = CallerAllowlist(callees, allowed, exempt)
    @test ArchCheck.kinds(check) == (:unlisted_caller => :error, :stale_allowance => :error)
    found = ArchCheck.run(check, ctx)
    load_time = [(finding.file, finding.line) for finding in found if isempty(finding.symbol)]
    @test sort!(load_time) == [("src/calls/bound.jl", 6), ("src/calls/loaded.jl", 1)]
    rows = evidence_rows(found, :references)
    expected = [
        (:unlisted_caller, "", "root_find"),
        (:unlisted_caller, "", "root_find"),
        (:unlisted_caller, "both", "other_find root_find"),
        (:unlisted_caller, "outsider", "root_find"),
        (:unlisted_caller, "qualified", "root_find"),
    ]
    @test rows == expected
end

# A docstring on a bare name, a signature or a member documents a binding and runs nothing that reads it.
const DOC_SUBJECT = load_package("DocSubject", """
module Inner
function guarded end
end
guarded(x) = 2x
\"\"\"
    guarded(x)

Doubles x.
\"\"\"
guarded
\"\"\"Doubles an integer.\"\"\"
guarded(x::Int)
\"\"\"Doubles a string, or does Inner's own work.\"\"\"
guarded(x::String), Inner.guarded
caller(x) = guarded(x)
""")

# An allowlist that lets no definition reference the fixtures' one protected function.
const NO_GUARDED_CALLER = CallerAllowlist((:guarded,), ())

@testset "a docstring's subject is no load-time reference" begin
    ctx = case_context(DOC_SUBJECT)
    found = ArchCheck.run(NO_GUARDED_CALLER, ctx)
    symbols = sort!([f.symbol for f in found])
    @test symbols == ["caller"]
end

const MACRO_BODY = load_package("MacroBody", """
guarded(x) = 2x
macro twice(ex)
    quote
        guarded(\$(esc(ex)))
    end
end
""")

@testset "a macro body's reference belongs to the macro" begin
    ctx = case_context(MACRO_BODY)
    found = ArchCheck.run(NO_GUARDED_CALLER, ctx)
    @test [f.symbol for f in found] == ["@twice"]
end

const QUALIFIED_DEF = load_package("QualifiedDef", """
module Inner
function grow end
end
guarded(x) = 2x
Inner.grow(x::Int) = guarded(x)
caller(x::Int) = guarded(x)
caller(x::String) = x
""")

@testset "an unlisted caller is cited at a line that references the name" begin
    ctx = case_context(QUALIFIED_DEF)
    found = ArchCheck.run(NO_GUARDED_CALLER, ctx)
    spine = joinpath(QUALIFIED_DEF.src, "QualifiedDef.jl")
    lines = readlines(spine)
    cited = [checkbounds(Bool, lines, f.line) && occursin("guarded", lines[f.line]) for f in found]
    @test length(found) == 2
    @test all(cited)
end

@testset "an allowed definition that references no guarded name is a stale allowance" begin
    ctx = case_context(CALLER_ROOT)
    allowed = (("src/calls/readers.jl", :allowed_reader), ("src/calls/outside.jl", :clean),
               ("src/calls/gone.jl", :anything))
    check = CallerAllowlist((:root_find,), allowed, ("src/calls/owner",))
    found = ArchCheck.run(check, ctx)
    stale = sort!([(f.file, f.symbol) for f in found if f.kind === :stale_allowance])
    @test stale == [("src/calls/gone.jl", "anything"), ("src/calls/outside.jl", "clean")]
end

@testset "a configured directory with no indexed file is refused" begin
    ctx = case_context(ABSENT_ROOT)
    check = CallerAllowlist((:f,), (), ("src/absent",))
    @test_throws ArgumentError ArchCheck.run(check, ctx)
end

@testset "CallerAllowlist checks indexed dirs and resolves object callees by identity including aliases" begin
    obj_pkg = load_package("CallerObjPkg", """
    import Base: getfield as grab
    module Other
    export getfield
    getfield(x, k) = k
    end
    uses_core(x) = getfield(x, :a)
    uses_alias(x) = grab(x, :a)
    uses_other(x) = Other.getfield(x, :a)
    uses_buf() = IOBuffer()
    uses_parent(x) = parentmodule(x)
    """)
    scripts = joinpath(obj_pkg.root, "scripts")
    mkpath(scripts)
    write(joinpath(scripts, "tool.jl"), """
    using CallerObjPkg: Other
    script_core(x) = getfield(x, :a)
    script_other(x) = Other.getfield(x, :a)
    const M = parentmodule(Int)
    """)
    write(joinpath(scripts, "local_shadow.jl"), """
    getfield(x, k) = k
    uses_own(x) = getfield(x, :a)
    """)
    write(joinpath(scripts, "exempt.jl"), "const E = parentmodule(Int)\n")
    ctx = case_context(obj_pkg; entry_dirs = [scripts])
    allowed = (("src/CallerObjPkg.jl", :uses_core), ("src/CallerObjPkg.jl", :uses_buf), ("scripts/tool.jl", :script_core))
    check = CallerAllowlist((Core.getfield, IOBuffer, :parentmodule), allowed, ("scripts/exempt.jl",); dirs = ["scripts"])
    found = ArchCheck.run(check, ctx)
    rows = sort!([(f.mod, f.file, f.symbol, ev(f, :references)) for f in found if f.kind === :unlisted_caller])
    @test rows == [
        (:CallerObjPkg, joinpath("src", "CallerObjPkg.jl"), "uses_alias", "grab"),
        (:CallerObjPkg, joinpath("src", "CallerObjPkg.jl"), "uses_parent", "parentmodule"),
        (:Entry, joinpath("scripts", "tool.jl"), "", "parentmodule"),
    ]
    @test isempty(filter(f -> f.kind === :stale_allowance, found))
    @test_throws ArgumentError ArchCheck.run(CallerAllowlist((:parentmodule,), (); dirs = ["missing"]), ctx)
end
