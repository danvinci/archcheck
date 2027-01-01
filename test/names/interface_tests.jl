# The names a module declares, and the names a caller is allowed to reach.

const BLANKET_NAMES = load_package("BlanketNames", """
include("body.jl")
for n in names(@__MODULE__; all = true)
    @eval export \$n
end
""", ["body.jl" => "kept() = 1\n"])

const COMMENT_EXPORT = load_package("CommentExport", """
include("body.jl")
# names(@__MODULE__; all = true)
""", ["body.jl" => "kept() = 1\n"])

const NAMES_HELPER = load_package("NamesHelper", """
exported_names(m::Module) = names(m; all = true)
helper() = 1
export helper
""", [])

const NAMES_EXPORT = load_package("NamesExport", """
for name in names(@__MODULE__; all = true)
    Core.eval(@__MODULE__, Expr(:export, name))
end
""", [])

const OWN_NAME_EXPORT = load_package("OwnNameExport", """
for name in names(OwnNameExport; all = true)
    Core.eval(OwnNameExport, Expr(:export, name))
end
""", [])

const NESTED_OWN_NAME = load_package("NestedOwnName", """
module Outer
module Inner
for name in names(Inner; all = true)
    Core.eval(Inner, Expr(:export, name))
end
end
end
""", [])

const MISSING_EXPORT = load_package("MissingExport", """
export present, vanished
public planned
present() = 1
hidden() = 2
""")

const DEFINED_EXPORT = load_package("DefinedExport", """
export present
public documented
present() = 1
documented() = 2
""")

const REACHED = load_package("InternalNames", """
export shown
public named
shown() = 1
named() = 2
hidden() = 3
other() = 4
value = 4
struct Secret end
""")

const PACKAGE_PATH = load_package("PackagePath", """
include("aa/Aa.jl")
using .Aa
include("bb/Bb.jl")
using .Bb
include("cc/Cc.jl")
using .Cc
""", [
    "aa/Aa.jl" => """
    module Aa
    export @shown_macro
    f() = 1
    g() = 2
    macro shown_macro() end
    macro hidden_macro() end
    module Util
    aa_only() = 1
    end
    reads_own() = Util.aa_only()
    end
    """,
    "bb/Bb.jl" => """
    module Bb
    import ..PackagePath
    x() = PackagePath.Aa.f()
    module Util
    bb_only() = 2
    end
    reads_own() = Util.bb_only()
    include("foreign.jl")
    end
    """,
    "bb/foreign.jl" => """
    using Base: unwrap_unionall, tail
    import Base.isType
    import Core.Compiler
    import Base.Docs as D
    using Random: CloseOpen01
    hidden(t) = Base.unwrap_unionall(t)
    docs(m) = D.meta(m)
    widened(x) = Core.Compiler.widenconst(x)
    inlined() = Base.@_inline_meta
    if VERSION < v"1.0"
        using Base: uniontypes
        skipped(t) = Base.has_free_typevars(t)
    end
    """,
    "cc/Cc.jl" => """
    module Cc
    import ..PackagePath as P
    import ..Aa as A
    using ..Aa: @shown_macro, @hidden_macro
    include("use.jl")
    end
    """,
    "cc/use.jl" => """
    through_root() = P.Aa.g()
    through_module() = A.g()
    binds_no_util() = Util.bb_only()
    """,
], """
[deps]
Random = "9a3f8284-a2c9-5f02-9a11-845980a1fd5c"
""")

# Two source files write the same reaches in every form, and two scripts read one internal
const TWIN_READS = load_package("TwinReads", """
include("held/boundary.jl")
include("open/reader.jl")
""", [
    "held/boundary.jl" => """
    held_matched(x::Core.Compiler.MethodMatchInfo) = x
    held_bounded(x::T) where {T<:Core.Compiler.MethodMatchInfo} = x
    import Core.Compiler as HeldCompiler
    using Base.Docs: meta as held_meta
    """,
    "open/reader.jl" => """
    open_matched(x::Core.Compiler.MethodMatchInfo) = x
    open_bounded(x::T) where {T<:Core.Compiler.MethodMatchInfo} = x
    import Core.Compiler as OpenCompiler
    using Base.Docs: meta as open_meta
    """,
    "../scripts/use.jl" => "Base.unwrap_unionall(Int)\n",
    "../scripts/other.jl" => "Base.unwrap_unionall(Int)\n",
])

# The root documents and extends a function its inner module owns and exports; Julia files that docstring in the
# root's docs.
const DOC_ELSEWHERE = load_package("DocElsewhere", """
module Inner
export grow
function grow end
end
\"\"\"
    grow(x)

Grows x.
\"\"\"
Inner.grow
Inner.grow(x::Int) = x + 1
""")

# A using clause outside the wrapper, in a file the module includes.
const SPLIT_USING = load_package("SplitUsing", """
include("parts.jl")
""", [
    "parts.jl" => """
    module Inner
    f() = 1
    end
    using .Inner: f
    g() = f()
    """,
])

function reached_from(script; repeat_dir = false)
    scripts = mktempdir()
    write(joinpath(scripts, "use.jl"), script)
    absent = joinpath(scripts, "absent")
    entry_dirs = repeat_dir ? [scripts, scripts] : [absent, scripts]
    ctx = case_context(REACHED; entry_dirs)
    found = ArchCheck.run(ReachesInternal(), ctx)
    rows = Tuple{String,Int}[]
    for finding in found
        push!(rows, (finding.symbol, finding.line))
    end
    sort!(rows)
end

@testset "a wrapper that exports every name declares no interface" begin
    ctx = case_context(BLANKET_NAMES)
    found = ArchCheck.run(BlanketExports(), ctx)
    @test only(found).kind === :blanket_export
    export_ctx = case_context(NAMES_EXPORT)
    export_found = ArchCheck.run(BlanketExports(), export_ctx)
    @test only(export_found).kind === :blanket_export
    own_ctx = case_context(OWN_NAME_EXPORT)
    own_found = ArchCheck.run(BlanketExports(), own_ctx)
    @test only(own_found).kind === :blanket_export
    nested_ctx = case_context(NESTED_OWN_NAME)
    nested_found = ArchCheck.run(BlanketExports(), nested_ctx)
    @test only(nested_found).kind === :blanket_export
end

@testset "names on an argument is not this module exporting itself" begin
    ctx = case_context(NAMES_HELPER)
    found = ArchCheck.run(BlanketExports(), ctx)
    @test isempty(found)
end

@testset "a comment that quotes a blanket export is not one" begin
    ctx = case_context(COMMENT_EXPORT)
    found = ArchCheck.run(BlanketExports(), ctx)
    @test isempty(found)
end

@testset "an exported or public name with no definition is stale" begin
    stale_ctx = case_context(MISSING_EXPORT)
    stale = ArchCheck.run(StaleExports(), stale_ctx)
    @test sort!([(f.kind, f.symbol) for f in stale]) == [
        (:stale_export, "planned"),
        (:stale_export, "vanished"),
    ]
    fresh_ctx = case_context(DEFINED_EXPORT)
    fresh = ArchCheck.run(StaleExports(), fresh_ctx)
    @test isempty(fresh)
end

@testset "an entry script's qualified reference to an internal name reaches it, in quoted code too" begin
    script = """
        const G = InternalNames
        G.hidden()
        G.named()
        InternalNames.hidden()
        InternalNames.named()
        InternalNames.shown()
        InternalNames.hidden(InternalNames.shown())
        function wrap()
            G = 1
            G.hidden()
        end
        q = :(InternalNames.hidden())
        obj = (InternalNames = (hidden = 1,),)
        obj.InternalNames.hidden
        # InternalNames.hidden()
        s = "InternalNames.hidden()"
        import InternalNames as Renamed
        Renamed.hidden()
        Renamed.named()
        Base.unwrap_unionall(Int)
        using Base: isType
        module InternalNames
        InternalNames.hidden()
        end
        """
    expected = [
        ("Base.isType", 21), ("Base.unwrap_unionall", 20),
        ("InternalNames.hidden", 2), ("InternalNames.hidden", 4), ("InternalNames.hidden", 7),
        ("InternalNames.hidden", 12), ("InternalNames.hidden", 18),
    ]
    @test reached_from(script) == expected
end

@testset "a type position, a macro-wrapped argument, an alias bound, an assignment, or an extension reaches an internal name once per line" begin
    script = """
        const G = InternalNames
        typed(x::G.Secret)::G.Secret = x
        bounded(x::T) where {T<:G.Secret} = x
        G.value = 4
        G.hidden(x) = x
        lambda = (x::G.Secret) -> x
        wrapped(@nospecialize(x::G.Secret)) = x
        const Held{T<:G.Secret} = Vector{T}
        """
    expected = [
        ("InternalNames.Secret", 2), ("InternalNames.Secret", 3), ("InternalNames.Secret", 6),
        ("InternalNames.Secret", 7), ("InternalNames.Secret", 8), ("InternalNames.hidden", 5),
        ("InternalNames.value", 4),
    ]
    @test reached_from(script; repeat_dir = true) == expected
end

@testset "an entry script importing a name its module keeps internal reaches it" begin
    script = """
        using InternalNames: shown, hidden
        import InternalNames: named, other
        import InternalNames.hidden
        using InternalNames
        """
    @test reached_from(script) == [("InternalNames.hidden", 1), ("InternalNames.hidden", 3), ("InternalNames.other", 2)]
end

@testset "a source reference reaches only what the module it is written through declares, its own module's kind" begin
    ctx = Context(Nested)
    found = ArchCheck.run(ReachesInternal(), ctx)
    reached = Tuple{String,String,String,String}[]
    for finding in found
        via = ev(finding, :via)
        owner = ev(finding, :owner)
        push!(reached, (string(finding.mod), finding.symbol, via, owner))
    end
    @test Set(reached) == Set([
        ("Geo", "Geo.Curves.calls_later", "import", "Geo.Curves"),
        ("Geo.Curves", "Low._lowpriv", "import", "Low"),
        ("Geo.Curves", "Geo.Cuts", "qualified", "Geo"),
        ("Geo.Curves", "Geo.Cuts.cut_only", "qualified", "Geo.Cuts"),
        ("Geo.Cuts", "Geo.Curves._secret", "using", "Geo.Curves"),
        ("Hi", "Geo.Curves", "qualified", "Geo"),
        ("Hi", "Geo.Curves._secret", "qualified", "Geo.Curves"),
        ("Hi", "Geo.Cuts", "qualified", "Geo"),
        ("Hi", "Geo.Cuts.Ring", "qualified", "Geo.Cuts"),
        ("Hi", "Low._lowpriv", "qualified", "Low"),
        ("Hi", "Geo.gauge", "qualified", "Low"),
        ("Hi", "Nested.root_measure", "import", "Nested"),
    ])
    @test all(finding -> finding.kind === :reaches_own_internal, found)
    declared = ArchCheck.kinds(ReachesInternal())
    @test (:reaches_own_internal => :advisory) in declared
    @test (:reaches_internal => :advisory) in declared
end

@testset "a module extends only another module's documented public verb" begin
    ctx = Context(Nested)
    found = ArchCheck.run(DeclaredExtensions(), ctx)
    extended = Tuple{String,String,String,String}[]
    for finding in found
        is_public = ev(finding, :public)
        documented = ev(finding, :documented)
        push!(extended, (string(finding.mod), finding.symbol, is_public, documented))
    end
    @test Set(extended) == Set([
        ("Hi", "Low._lowpriv", "false", "false"),
        ("Hi", "Geo.Curves.perimeter", "true", "false"),
        ("Hi", "Nested.root_measure", "false", "false"),
        ("Nested", "Low.lowf", "true", "false"),
    ])
    private = only(finding for finding in found if finding.symbol == "Low._lowpriv")
    @test ev(private, :owner) == "Low"
    @test ev(private, :function) == "_lowpriv"
    @test private.file == joinpath("src", "hi", "Hi.jl")
    declared = ArchCheck.kinds(DeclaredExtensions())
    @test (:private_extension => :error) in declared

    report = joinpath(mktempdir(), "architecture.jsonl")
    checks = (DeclaredExtensions(),)
    @test_throws ErrorException ArchCheck.gate(Nested; report_path = report, io = IOBuffer(), checks)
    records = [JSON.parse(line) for line in eachline(report)]
    severities = [record["severity"] for record in records if record["kind"] == "private_extension"]
    @test all(severity -> severity == "error", severities)
end

@testset "the report is written to a device and through a symlink whose target does not exist yet" begin
    checks = (StaleExports(),)
    pkg = MISSING_EXPORT.pkg
    folder = mktempdir()
    link = joinpath(folder, "latest.jsonl")
    symlink(joinpath("reports", "first.jsonl"), link)
    ArchCheck.gate(pkg; report_path = link, io = devnull, checks)
    @test islink(link)
    linked_report = joinpath(folder, "reports", "first.jsonl")
    records = [JSON.parse(line) for line in eachline(linked_report)]
    symbols = sort!([record["symbol"] for record in records])
    @test symbols == ["planned", "vanished"]

    ArchCheck.gate(pkg; report_path = "/dev/null", io = devnull, checks)
    @test !isfile("/dev/null")
end

@testset "a docstring written in another module documents the owner's function" begin
    ctx = case_context(DOC_ELSEWHERE)
    found = ArchCheck.run(DeclaredExtensions(), ctx)
    @test isempty(found)
end

@testset "a module reaches only the modules its using and import lines name, in any of its files" begin
    ctx = Context(Nested)
    found = ArchCheck.run(DeclaredModules(), ctx)
    reached = Tuple{String,String,String}[]
    for finding in found
        via = ev(finding, :via)
        push!(reached, (string(finding.mod), finding.symbol, via))
    end
    @test Set(reached) == Set([
        ("Geo.Curves", "Geo.Cuts", "qualified"),
        ("Hi", "Geo.Curves", "qualified"),
        ("Hi", "Geo.Curves", "extends"),
        ("Hi", "Geo.Cuts", "qualified"),
    ])

    path_ctx = case_context(PACKAGE_PATH)
    path_found = ArchCheck.run(DeclaredModules(), path_ctx)
    symbols = Set(finding.symbol for finding in path_found)
    @test "Aa" in symbols
    @test !("PackagePath" in symbols)

    split_ctx = case_context(SPLIT_USING)
    @test isempty(ArchCheck.run(DeclaredModules(), split_ctx))
end

@testset "a path through an import alias reaches the module the alias names, and an import list keeps its macros" begin
    ctx = case_context(PACKAGE_PATH)
    use_path = joinpath("src", "cc", "use.jl")
    wrapper_path = joinpath("src", "cc", "Cc.jl")
    reached = ArchCheck.run(ReachesInternal(), ctx)
    reached_rows = Set((finding.symbol, ev(finding, :via), finding.file, finding.line)
                       for finding in reached if finding.mod === :Cc)
    @test reached_rows == Set([
        ("PackagePath.Aa", "qualified", use_path, 1),
        ("Aa.g", "qualified", use_path, 1),
        ("Aa.g", "qualified", use_path, 2),
        ("Aa.@hidden_macro", "using", wrapper_path, 4),
    ])
end

@testset "a reference reaches an outside module's internal name, unless the check allows that module" begin
    ctx = case_context(PACKAGE_PATH)
    foreign_path = joinpath("src", "bb", "foreign.jl")
    found = ArchCheck.run(ReachesInternal(), ctx)
    foreign = [finding for finding in found if finding.file == foreign_path]
    rows = Set((finding.symbol, ev(finding, :via), ev(finding, :owner), finding.line) for finding in foreign)
    @test rows == Set([
        ("Base.unwrap_unionall", "using", "Base", 1),
        ("Base.isType", "import", "Base", 2),
        ("Core.Compiler", "import", "Core", 3),
        ("Random.CloseOpen01", "using", "Random", 5),
        ("Base.unwrap_unionall", "qualified", "Base", 6),
        ("Base.Docs.meta", "qualified", "Base.Docs", 7),
        ("Core.Compiler", "qualified", "Core", 8),
        ("Base.Compiler.widenconst", "qualified", "Base.Compiler", 8),
        ("Base.@_inline_meta", "qualified", "Base", 9),
    ])
    @test all(finding -> finding.kind === :reaches_internal, foreign)
    allowed = ArchCheck.run(ReachesInternal(allowed = (Base, Random)), ctx)
    kept = Set(finding.symbol for finding in allowed if finding.file == foreign_path)
    @test kept == Set(["Base.Docs.meta", "Core.Compiler", "Base.Compiler.widenconst"])
end

@testset "an allowed name of an outside module is no finding, and an allowed name nothing reads is a stale allowance" begin
    ctx = case_context(PACKAGE_PATH)
    foreign_path = joinpath("src", "bb", "foreign.jl")
    check = ReachesInternal(allowed = (Random, Base => (:unwrap_unionall, :never_read)))
    found = ArchCheck.run(check, ctx)
    kept = Set(finding.symbol for finding in found if finding.file == foreign_path && finding.kind === :reaches_internal)
    @test kept == Set(["Base.isType", "Core.Compiler", "Base.Docs.meta", "Base.Compiler.widenconst", "Base.@_inline_meta"])
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test stale.symbol == "Base.never_read"
end

@testset "a path-scoped allowance opens its modules and names under that path alone" begin
    ctx = case_context(TWIN_READS)
    held_path = joinpath("src", "held", "boundary.jl")
    open_path = joinpath("src", "open", "reader.jl")
    reaches_in(found, path) = sort!([(finding.line, finding.symbol) for finding in found if finding.file == path])
    written = [
        (1, "Base.Compiler.MethodMatchInfo"), (1, "Core.Compiler"), (2, "Base.Compiler.MethodMatchInfo"),
        (2, "Core.Compiler"), (3, "Core.Compiler"), (4, "Base.Docs.meta"),
    ]
    unscoped = ArchCheck.run(ReachesInternal(), ctx)
    @test reaches_in(unscoped, held_path) == written
    opened = (Core => (:Compiler,), Base.Compiler, Base.Docs => (:meta,))
    scoped = ArchCheck.run(ReachesInternal(allowed = (held_path => opened,)), ctx)
    @test reaches_in(scoped, open_path) == written
    @test length(scoped) == length(written)
end

@testset "a path-scoped module or name that opens no reach is a stale allowance" begin
    ctx = case_context(PACKAGE_PATH)
    wrapper_path = joinpath("src", "aa", "Aa.jl")
    foreign_path = joinpath("src", "bb", "foreign.jl")
    allowed = (wrapper_path => Base.Compiler, foreign_path => (Base.Docs => (:never_read,)))
    found = ArchCheck.run(ReachesInternal(; allowed), ctx)
    stale = [(finding.file, finding.symbol) for finding in found if finding.kind === :stale_allowance]
    @test stale == [(wrapper_path, "Base.Compiler"), (foreign_path, "Base.Docs.never_read")]
    @test_throws ArgumentError ReachesInternal(allowed = (foreign_path => :Base,))
end

@testset "a directory prefix covers its own files, and an entry script is scoped by its repo-relative path" begin
    scripts = joinpath(TWIN_READS.root, "scripts")
    ctx = case_context(TWIN_READS; entry_dirs = [scripts])
    use_path = joinpath("scripts", "use.jl")
    other_path = joinpath("scripts", "other.jl")
    open_path = joinpath("src", "open", "reader.jl")
    held = "src/held" => (Core, Base.Compiler, Base.Docs)
    look_alike = "src/hel" => Base.Docs
    script = use_path => (Base => (:unwrap_unionall,))
    found = ArchCheck.run(ReachesInternal(allowed = (held, look_alike, script)), ctx)
    reported = Set((finding.kind, finding.file) for finding in found)
    @test reported == Set([(:reaches_internal, open_path), (:reaches_internal, other_path),
                           (:stale_allowance, "src/hel")])
end

@testset "no allowance opens a reach into the package's own internals" begin
    ctx = case_context(PACKAGE_PATH)
    submodule = PACKAGE_PATH.pkg.Aa
    use_path = joinpath("src", "cc", "use.jl")
    own_reaches(found) = [(finding.file, finding.line, finding.symbol)
                          for finding in found if finding.kind === :reaches_own_internal]
    plain = ArchCheck.run(ReachesInternal(), ctx)
    unallowed = own_reaches(plain)
    @test (use_path, 1, "Aa.g") in unallowed
    check = ReachesInternal(allowed = (submodule, use_path => submodule))
    found = ArchCheck.run(check, ctx)
    @test own_reaches(found) == unallowed
    @test [finding.file for finding in found if finding.kind === :stale_allowance] == [use_path]
end

@testset "a checked allowance is stale when narrower paths already open every reach it would" begin
    foreign_path = joinpath("src", "bb", "foreign.jl")
    held_path = joinpath("src", "held", "boundary.jl")
    function stale_rows(case, allowed)
        found = ArchCheck.run(ReachesInternal(; allowed), case_context(case))
        [(finding.file, finding.symbol) for finding in found if finding.kind === :stale_allowance]
    end
    @test stale_rows(PACKAGE_PATH, (Base, foreign_path => Base)) == []
    typed = Base => (:isType,)
    @test stale_rows(PACKAGE_PATH, ("src" => typed, foreign_path => typed)) == [("src", "Base.isType")]
    meta = Base.Docs => (:meta,)
    @test stale_rows(TWIN_READS, ("src" => meta, held_path => meta)) == []
end

@testset "a path is canonical, and a path outside the repository or an empty allowance is refused" begin
    ctx = case_context(TWIN_READS)
    check = ReachesInternal(allowed = ("src/held/" => Random, "src/held" => Random))
    found = ArchCheck.run(check, ctx)
    stale = [(finding.file, finding.symbol) for finding in found if finding.kind === :stale_allowance]
    @test stale == [("src/held", "Random")]
    refused = ("" => Base, "." => Base, "../x" => Base, "/abs" => Base, Base => (), "src/held" => (),
               "src/held" => (Base => (),))
    for entry in refused
        @test_throws ArgumentError ReachesInternal(allowed = (entry,))
    end
end

@testset "a qualifier resolves from the module its code sits in, so two modules of one name stay apart" begin
    scripts = mktempdir()
    script = """
        using PackagePath.Aa: Util
        Util.aa_only()
        Bb.x()
        """
    write(joinpath(scripts, "use.jl"), script)
    ctx = case_context(PACKAGE_PATH; entry_dirs = [scripts])
    found = ArchCheck.run(ReachesInternal(), ctx)
    rows = Set((finding.mod, finding.symbol, finding.line)
               for finding in found if finding.mod === :Entry || occursin("Util", finding.symbol))
    @test rows == Set([
        (:Aa, "Aa.Util.aa_only", 10),
        (:Bb, "Bb.Util.bb_only", 7),
        (:Entry, "PackagePath.Aa", 1),
        (:Entry, "Aa.Util", 1),
        (:Entry, "Aa.Util.aa_only", 2),
    ])
end

@testset "VisibilityWidening flags re-exports and const aliases that widen an owner's visibility" begin
    widened_pkg = load_package("WidenedVis", """
    include("owner/Owner.jl")
    using .Owner: pub_fn, exp_fn
    export pub_fn, exp_fn
    include("sibling/Sibling.jl")
    """, [
        "owner/Owner.jl" => """
        module Owner
        export exp_fn, BoxInt, MAX
        public pub_fn, Box, @pub_macro
        struct Box{T}
            x::T
        end
        const BoxInt = Box{Int}
        const MAX = 8
        const SECRET = 8
        exp_fn() = 1
        pub_fn() = 2
        priv_fn() = 3
        macro pub_macro() end
        end
        """,
        "sibling/Sibling.jl" => """
        module Sibling
        using ..Owner: pub_fn, priv_fn, exp_fn, BoxInt, SECRET, @pub_macro
        export pub_fn, SECRET, @pub_macro
        public priv_fn
        const aliased_pub = pub_fn
        const aliased_exp = exp_fn
        const aliased_box = BoxInt
        const SelfAlias = Sibling
        export aliased_pub, aliased_exp, aliased_box, SelfAlias
        end
        """,
    ])
    ctx = case_context(widened_pkg)
    widening_row(finding) = (finding.mod, finding.symbol, ev(finding, :owner),
                             ev(finding, :owner_visibility), ev(finding, :visibility))
    non_strict = ArchCheck.run(VisibilityWidening(), ctx)
    ns_rows = sort!([widening_row(finding) for finding in non_strict])
    @test ns_rows == [
        (:Sibling, "@pub_macro", "Owner", "public", "exported"),
        (:Sibling, "SECRET", "Owner", "internal", "exported"),
        (:Sibling, "aliased_pub", "Owner", "public", "exported"),
        (:Sibling, "priv_fn", "Owner", "internal", "public"),
        (:Sibling, "pub_fn", "Owner", "public", "exported"),
    ]
    macro_hit = only(finding for finding in non_strict if finding.symbol == "@pub_macro")
    @test macro_hit.line == 3
    strict_found = ArchCheck.run(VisibilityWidening(strict = true), ctx)
    s_rows = sort!([widening_row(finding) for finding in strict_found])
    @test s_rows == [
        (:Sibling, "@pub_macro", "Owner", "public", "exported"),
        (:Sibling, "SECRET", "Owner", "internal", "exported"),
        (:Sibling, "aliased_pub", "Owner", "public", "exported"),
        (:Sibling, "priv_fn", "Owner", "internal", "public"),
        (:Sibling, "pub_fn", "Owner", "public", "exported"),
        (:WidenedVis, "pub_fn", "Owner", "public", "exported"),
    ]
end
