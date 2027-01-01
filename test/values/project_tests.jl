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

const TYPE_ANNOTATIONS = load_package("TypeAnnotations", """
module Inner
struct Held
    v::Int
end
end
abstract type Super{T} end
struct Guarded
    v::Int
end
struct ParamGuarded{T}
    v::T
end
struct Holder
    x::Guarded
end
struct ParamHolder
    xs::Vector{Guarded}
    opt::Union{Nothing,Guarded}
    qual::Inner.Held
end
mutable struct MutHolder
    const x::Guarded
    "documented field"
    y::Vector{Guarded}
    @atomic z::Guarded
    "documented atomic field"
    @atomic w::Vector{Guarded}
end
struct BoundedHolder{T<:Guarded} <: Super{Guarded}
    x::T
end
abstract type SubAbstract <: Super{Guarded} end
struct CtorTaker
    x::Guarded
    CtorTaker(x::Guarded) = new(x)
end
struct CtorCaller
    x::Guarded
    CtorCaller(n::Int) = new(Guarded(n))
end
Base.@kwdef struct KwSafe
    x::Union{Nothing,Guarded} = nothing
end
Base.@kwdef struct KwDefault
    x::Guarded = Guarded(1)
end
make_type() = Int
make_pair() = (; a = 1, b = 2)
struct CallFieldType
    x::make_type()
end
struct TypeofFieldType
    f::typeof(make_pair)
end
make_guarded(n) = Guarded(n)
make_param(n) = ParamGuarded{Int}(n)
pass_type() = nameof(Guarded)
""")

@testset "CallerAllowlist ignores type annotations on type definitions while flagging real calls and values" begin
    ctx = case_context(TYPE_ANNOTATIONS)
    pkg = TYPE_ANNOTATIONS.pkg
    check = CallerAllowlist((:Guarded, :ParamGuarded, pkg.Inner.Held, :make_type, :make_pair), ())
    found = ArchCheck.run(check, ctx)
    rows = evidence_rows(found, :references)
    @test rows == [
        (:unlisted_caller, "CallFieldType", "make_type"),
        (:unlisted_caller, "CtorCaller", "Guarded"),
        (:unlisted_caller, "KwDefault", "Guarded"),
        (:unlisted_caller, "TypeofFieldType", "make_pair"),
        (:unlisted_caller, "make_guarded", "Guarded"),
        (:unlisted_caller, "make_param", "ParamGuarded"),
        (:unlisted_caller, "pass_type", "Guarded"),
    ]
    spine = joinpath(TYPE_ANNOTATIONS.src, "TypeAnnotations.jl")
    lines = readlines(spine)
    ctor = only(f for f in found if f.symbol == "CtorCaller")
    @test occursin("new(Guarded(n))", lines[ctor.line])
    kw = only(f for f in found if f.symbol == "KwDefault")
    @test occursin("= Guarded(1)", lines[kw.line])
    stale_check = CallerAllowlist((:Guarded,), (("src/TypeAnnotations.jl", :Holder),))
    stale = only(f for f in ArchCheck.run(stale_check, ctx) if f.kind === :stale_allowance)
    @test stale.symbol == "Holder"
    dead = [f.symbol for f in ArchCheck.run(DeadCode(), ctx)]
    @test !("make_type" in dead) && !("make_pair" in dead)
end
