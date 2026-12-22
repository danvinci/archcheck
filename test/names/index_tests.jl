# The index accounts for every file it walks, and ranks each file by include order.

function corpus_of(case; entry_dirs = String[])
    ctx = case_context(case; entry_dirs)
    ArchCheck.run(Corpus(), ctx)
end

function index_of(case; entry_dirs = String[])
    ctx = case_context(case; entry_dirs)
    ctx.index
end

const FORGOTTEN_FILE = load_package("ForgottenFile", """
include("known.jl")
""", [
    "known.jl" => "a() = 1\n",
    "forgotten.jl" => "b() = 2\n",
])

# Without a record the parse cannot tell whether the load takes a branch only the load decides, so it reads both.
const MISSING_CHILD = load_package("MissingChild", """
include("mm/Mm.jl")
using .Mm
""", ["mm/Mm.jl" => "module Mm\nif isdefined(@__MODULE__, :UNSET)\ninclude(\"missing.jl\")\nend\nend\n"])

const MISSING_SPINE = load_package("MissingSpine", """
if isdefined(@__MODULE__, :UNSET)
include("missing.jl")
end
include("present.jl")
""", ["present.jl" => "a() = 1\n"])

const DYNAMIC_INCLUDE = load_package("DynamicInclude", """
if isdefined(@__MODULE__, :UNSET)
include(joinpath(@__DIR__, "known.jl"))
end
""", ["known.jl" => "a() = 1\n"])

# A joinpath of literals names one file; a joinpath with a computed piece names only the directory its literals start.
const JOIN_INCLUDE = load_package("JoinInclude", """
include(joinpath("parts", "a.jl"))
include(joinpath("pieces", string("b", ".jl")))
""", [
    "parts/a.jl" => """
    orphan() = 1
    module Piece
    inner() = 2
    end
    """,
    "parts/blank.jl" => "const PLACEHOLDER = 1\n",
    "pieces/b.jl" => "module Tile\ninner() = 2\nend\n",
    "pieces/spare.jl" => "const SPARE = 1\n",
])

const COMMENT_INCLUDE = load_package("CommentInclude", """
include("known.jl")
# include(joinpath(@__DIR__, "x.jl"))
s = "include(joinpath(x))"
""", ["known.jl" => "a() = 1\n"])

const NESTED_INCLUDE = load_package("NestedInclude", """
include("known.jl")
""", [
    "known.jl" => "include(\"deeper.jl\")\na() = 1\n",
    "deeper.jl" => "b() = 2\n",
])

const CROSS_DIRECTORY = load_package("CrossDirectory", """
include("geometry/Geometry.jl")
using .Geometry
""", [
    "geometry/Geometry.jl" => "module Geometry\ninclude(\"early.jl\")\ninclude(\"../shared.jl\")\nend\n",
    "geometry/early.jl" => "climb() = shared_helper()\n",
    "shared.jl" => "shared_helper() = 1\n",
])

const OUTSIDE_DIR = load_package("OutsideDir", """
include("geometry/Geometry.jl")
using .Geometry
""", [
    "geometry/Geometry.jl" => "module Geometry\nif isdefined(@__MODULE__, :UNSET)\ninclude(\"../missing.jl\")\ninclude(joinpath(@__DIR__, \"../dyn.jl\"))\ninclude(\"../bad.jl\")\nend\nend\n",
    "bad.jl" => "function wrecked(x\n",
])

const SINGLE_OWNER = load_package("SingleOwner", """
include("aa/Aa.jl")
using .Aa
include("bb/Bb.jl")
using .Bb
""", [
    "aa/Aa.jl" => "module Aa\ninclude(\"../bb/shared.jl\")\nend\n",
    "bb/Bb.jl" => "module Bb\ninclude(\"local.jl\")\nend\n",
    "bb/shared.jl" => "shared_helper() = 1\n",
    "bb/local.jl" => "local_helper() = 1\n",
])

const SHARED_INCLUDE = load_package("SharedInclude", """
include("aa/Aa.jl")
using .Aa
include("bb/Bb.jl")
using .Bb
""", [
    "aa/Aa.jl" => "module Aa\ninclude(\"../bb/shared.jl\")\nend\n",
    "bb/Bb.jl" => "module Bb\ninclude(\"shared.jl\")\nend\n",
    "bb/shared.jl" => "shared_helper() = 1\n",
])

const SPLIT_INCLUDE = load_package("SplitInclude", """
include("early.jl"); include("same.jl")
begin
include("inside.jl")
end
include(
"split.jl"
)
""", [
    "early.jl" => "climb() = split_helper()\n",
    "same.jl" => "same_helper() = 1\n",
    "inside.jl" => "inside_helper() = 1\n",
    "split.jl" => "split_helper() = 1\n",
])

const UNPARSED_FILE = load_package("UnparsedFile", """
include("good.jl")
if false
include("bad.jl")
end
""", [
    "good.jl" => "a() = 1\n",
    "bad.jl" => "function wrecked(x\n  return x\n",
])

const BROKEN_ENTRY = load_package("BrokenEntry", """
include("body.jl")
""", ["body.jl" => "shipped() = 1\n", "../ext/BrokenEntryExt/broken.jl" => "shipped(\n"])
const BROKEN_ENTRY_DIR = mktempdir()
write(joinpath(BROKEN_ENTRY_DIR, "run.jl"), "shipped(\n")

const OLD_SYNTAX = load_package("OldSyntaxEdition", """
function doubled(typegroup)
    typegroup * 2
end
""", [
    "../ext/OldSyntaxEditionAbsentExt.jl" => "module OldSyntaxEditionAbsentExt\nusing OldSyntaxEdition\nkeep(typegroup) = typegroup\nend\n",
    "../scripts/run.jl" => "doubled(typegroup) = typegroup\n",
], """
[compat]
julia = "1.10"

[weakdeps]
Absent = "4d5c8b1e-0f3a-4e6b-9c2d-7a1b3c5d7e9e"

[extensions]
OldSyntaxEditionAbsentExt = "Absent"
""")
# Julia loads a package that declares no edition under its oldest, and runs a script beside it under its latest
const UNDECLARED_EDITION = load_package("UndeclaredEdition", """
function doubled(typegroup)
    typegroup * 2
end
""", [
    "../scripts/run.jl" => "@label search begin\n    break search []\nend\n",
    "../bench/run.jl" => "@label search begin\n    break search []\nend\n",
    "../bench/Project.toml" => "[compat\n",
])
# A file the package includes from an entry dir whose own project declares an older edition
const SHARED_EDITION = load_package("SharedEdition", """
include("../scripts/shared.jl")
""", [
    "../scripts/shared.jl" => "found() = @label search begin\n    break search 1\nend\n",
    "../scripts/Project.toml" => "[compat]\njulia = \"1.10\"\n",
], """
[compat]
julia = "1.14"
""")

const UNTRACKED_LOOSE = load_package("UntrackedLoose", """
include("known.jl")
""", [
    "known.jl" => "a() = 1\n",
    "scratch.jl" => "b() = 2\n",
])
run(Cmd(`git init -q`; dir = UNTRACKED_LOOSE.src))
run(Cmd(`git add UntrackedLoose.jl known.jl`; dir = UNTRACKED_LOOSE.src))

const TRACKED_INCLUDE = load_package("TrackedInclude", """
include("known.jl")
include("shared.jl")
""", [
    "known.jl" => "a() = 1\n",
    "shared.jl" => "b() = 2\n",
])
run(Cmd(`git init -q`; dir = TRACKED_INCLUDE.src))
run(Cmd(`git add TrackedInclude.jl known.jl`; dir = TRACKED_INCLUDE.src))

const SCORE_PAIR = load_package("ScorePair", """
include("eval/score.jl")
include("viz/score.jl")
""", [
    "eval/score.jl" => "a() = 1\n",
    "viz/score.jl" => "b() = 2\n",
])

const SPINE_ORDER = load_package("SpineOrder", """
include("aa/Entry.jl")
using .Aa
include("bb/inner/Inner.jl")
using .Inner
""", [
    "aa/Entry.jl" => "module Aa\nf() = 1\nend\n",
    "bb/inner/Inner.jl" => "module Inner\ng() = 1\nend\n",
])

# A cached load: a module file, an inline module, a computed include loop, a branch the load skips, an include a call
# at load runs, and a file no include names.
const RECORDED_LOAD = load_package("RecordedLoad", """
include("wrap/Wrap.jl")
include("helpers.jl")
module Inline
include("inline/a.jl")
end
for part in ("one", "two")
    include(joinpath("parts", part * ".jl"))
end
if isdefined(@__MODULE__, :UNSET)
    include("never.jl")
end
function load_late()
    include("late.jl")
end
load_late()
""", [
    "wrap/Wrap.jl" => "module Wrap\ninclude(\"inner.jl\")\nend\n",
    "wrap/inner.jl" => "wrapped() = 1\n",
    "helpers.jl" => "helper() = 1\n",
    "inline/a.jl" => "inlined() = 1\n",
    "parts/one.jl" => "first_part() = second_part()\n",
    "parts/two.jl" => "include(\"deep.jl\")\nsecond_part() = 2\n",
    "parts/deep.jl" => "deep_part() = 3\n",
    "never.jl" => "never_loaded() = 0\n",
    "orphan.jl" => "orphaned() = 0\n",
    "late.jl" => "late_part() = 4\n",
]; cached = true)

# Each seed plants one generated file that will not parse: loading skips its include and the parse sees it.
@testset "the index accounts for every generated file" begin
    wrecked = "function wrecked(x\n"
    for seed in 1:20
        rng = Xoshiro(seed)
        spec = random_module(rng)
        broken = rand(rng, spec.files)
        broken_include = "include(\"$broken\")"
        planted_spine = replace(spec.spine, broken_include => "if false\n$broken_include\nend")
        planted_sources = [name => (name == broken ? wrecked : source) for (name, source) in spec.sources]
        case_name = "IndexOrder$seed"
        case = load_package(case_name, planted_spine, planted_sources)
        index = index_of(case)
        on_disk = length(spec.files) + 1
        accounted = length(index.files) + length(index.unparsed)
        @test accounted == on_disk
        @test any(pair -> endswith(pair[2], broken), index.unparsed)
        corpus = corpus_of(case)
        @test any(finding -> finding.kind === :unparsed && endswith(finding.file, broken), corpus)
    end
end

@testset "a file the wrapper does not include is an unranked hole" begin
    corpus = corpus_of(FORGOTTEN_FILE)
    hole = only(corpus)
    @test hole.kind === :unranked_file
    @test endswith(hole.file, "forgotten.jl")
end

@testset "an include of a missing file is a hole on the includer" begin
    corpus = corpus_of(MISSING_CHILD)
    hole = only(finding for finding in corpus if finding.kind === :missing_include)
    @test hole.symbol == "missing.jl"
    @test hole.line == 3
    @test endswith(hole.file, "Mm.jl")
    @test hole.mod === :Mm
end

@testset "a missing include on the package spine is a hole" begin
    corpus = corpus_of(MISSING_SPINE)
    hole = only(finding for finding in corpus if finding.kind === :missing_include)
    @test hole.mod === :MissingSpine
    @test hole.symbol == "missing.jl"
end

@testset "an include whose argument is not a string is a hole and a comment is not" begin
    dynamic = corpus_of(DYNAMIC_INCLUDE)
    hole = only(finding for finding in dynamic if finding.kind === :nonliteral_include)
    @test hole.line == 3
    @test endswith(hole.file, "DynamicInclude.jl")
    comment = corpus_of(COMMENT_INCLUDE)
    @test !any(finding -> finding.kind === :nonliteral_include, comment)
end

@testset "a joinpath of literals includes its one file, and a computed joinpath excuses the directory it names" begin
    found = corpus_of(JOIN_INCLUDE)
    rows = sort([(finding.kind, finding.file, finding.line) for finding in found])
    spine = joinpath("src", "JoinInclude.jl")
    blank = joinpath("src", "parts", "blank.jl")
    @test rows == [(:nonliteral_include, spine, 3), (:unranked_file, blank, 0)]
end

@testset "a nested include takes its place in the depth-first load order" begin
    index = index_of(NESTED_INCLUDE)
    known = only(file for file in index.files if file.name == "known.jl")
    deeper = only(file for file in index.files if file.name == "deeper.jl")
    @test known.filerank == 1
    @test deeper.filerank == 2
    @test isempty(corpus_of(NESTED_INCLUDE))
end

@testset "a call to a later file outside the module directory is a file back edge" begin
    ctx = case_context(CROSS_DIRECTORY)
    found = ArchCheck.run(FileBackEdges(), ctx)
    back = only(found)
    @test back.kind === :file_backedge
    @test endswith(back.file, "early.jl")
    @test endswith(back.symbol, "shared.jl")
    @test ev(back, :via) == "climb"
    @test ev(back, :include_order) == "1->2"
end

@testset "missing, dynamic, and unparsed includes outside the module directory still report" begin
    corpus = corpus_of(OUTSIDE_DIR)
    @test any(finding -> finding.kind === :missing_include && finding.symbol == "../missing.jl", corpus)
    @test any(finding -> finding.kind === :nonliteral_include && endswith(finding.file, "Geometry.jl"), corpus)
    @test any(finding -> finding.kind === :unparsed && endswith(finding.file, "bad.jl"), corpus)
end

@testset "a cross-directory include belongs to the module that executes it" begin
    index = index_of(SINGLE_OWNER)
    shared = [file for file in index.files if file.name == "shared.jl"]
    owners = Set(file.mod for file in shared)
    @test owners == Set([:Aa])
    @test any(file -> file.name == "local.jl" && file.mod === :Bb, index.files)
end

@testset "one source included by two modules keeps both modules" begin
    index = index_of(SHARED_INCLUDE)
    shared = [file for file in index.files if file.name == "shared.jl"]
    owners = Set(file.mod for file in shared)
    @test owners == Set([:Aa, :Bb])
end

@testset "same-line, begin, and split includes still place the named source" begin
    @test isempty(corpus_of(SPLIT_INCLUDE))
    ctx = case_context(SPLIT_INCLUDE)
    found = ArchCheck.run(FileBackEdges(), ctx)
    back = only(found)
    @test endswith(back.file, "early.jl")
    @test endswith(back.symbol, "split.jl")
end

@testset "a source file that will not parse is recorded and its definitions are absent" begin
    corpus = corpus_of(UNPARSED_FILE)
    hole = only(corpus)
    @test hole.kind === :unparsed
    @test endswith(hole.file, "bad.jl")
end

@testset "a broken entry script or unloaded extension is unparsed and the name it alone used is dead" begin
    corpus = corpus_of(BROKEN_ENTRY; entry_dirs = [BROKEN_ENTRY_DIR])
    holes = Set((finding.kind, finding.mod, basename(finding.file)) for finding in corpus)
    @test holes == Set([(:unparsed, :Entry, "run.jl"), (:unparsed, :BrokenEntryExt, "broken.jl")])
    ctx = case_context(BROKEN_ENTRY; entry_dirs = [BROKEN_ENTRY_DIR])
    dead = ArchCheck.run(DeadCode(), ctx)
    dead_names = Set(finding.symbol for finding in dead)
    @test "shipped" in dead_names
end

@testset "git keeps an included untracked file and drops an untracked loose file" begin
    @test isempty(corpus_of(UNTRACKED_LOOSE))
    loose = index_of(UNTRACKED_LOOSE)
    @test !any(file -> file.name == "scratch.jl", loose.files)
    included = index_of(TRACKED_INCLUDE)
    @test any(file -> file.name == "shared.jl" && file.mod === :TrackedInclude && file.filerank == 2, included.files)
    @test isempty(corpus_of(TRACKED_INCLUDE))
end

@testset "two files with one basename keep distinct ranks" begin
    index = index_of(SCORE_PAIR)
    scored = [file for file in index.files if file.name == "score.jl"]
    ranks = Set(file.filerank for file in scored)
    @test length(scored) == 2
    @test ranks == Set([1, 2])
    @test isempty(corpus_of(SCORE_PAIR))
end

@testset "a file holding one module block opens that module where it is included" begin
    index = index_of(SPINE_ORDER)
    @test index.rank[:Aa] == [1, 1]
    @test index.rank[:Inner] == [1, 2]
end

@testset "a cached load places each file in the module and order Julia's record names" begin
    index = index_of(RECORDED_LOAD)
    placed = Set((file.mod, file.path, file.filerank) for file in index.files)
    spine = joinpath("src", "RecordedLoad.jl")
    @test placed == Set([
        (:RecordedLoad, spine, 0),
        (:Wrap, joinpath("src", "wrap", "Wrap.jl"), 0),
        (:Wrap, joinpath("src", "wrap", "inner.jl"), 1),
        (:RecordedLoad, joinpath("src", "helpers.jl"), 2),
        (:Inline, spine, 0),
        (:Inline, joinpath("src", "inline", "a.jl"), 1),
        (:RecordedLoad, joinpath("src", "parts", "one.jl"), 4),
        (:RecordedLoad, joinpath("src", "parts", "two.jl"), 5),
        (:RecordedLoad, joinpath("src", "parts", "deep.jl"), 6),
        (:RecordedLoad, joinpath("src", "late.jl"), 0),
    ])
    holes = Set((finding.kind, finding.file) for finding in corpus_of(RECORDED_LOAD))
    orphan = joinpath("src", "orphan.jl")
    late = joinpath("src", "late.jl")
    @test holes == Set([(:unranked_file, orphan), (:unranked_file, late)])
    ctx = case_context(RECORDED_LOAD)
    found = ArchCheck.run(FileBackEdges(), ctx)
    back = only(found)
    @test endswith(back.file, "one.jl")
    @test endswith(back.symbol, "two.jl")
    @test ev(back, :include_order) == "4->5"
end

@testset "a package and its extensions parse under the edition Julia loads them with, a script under the one it runs with" begin
    for case in (OLD_SYNTAX, UNDECLARED_EDITION, SHARED_EDITION)
        scripts = joinpath(case.root, "scripts")
        @test isempty(corpus_of(case; entry_dirs = [scripts]))
    end
    ctx = case_context(UNDECLARED_EDITION)
    # The project beside bench/ does not parse
    found = ArchCheck.run(UntypedValues(dirs = ["bench", "scripts"]), ctx)
    files = [finding.file for finding in found]
    @test files == [joinpath("bench", "run.jl"), joinpath("scripts", "run.jl")]
end
