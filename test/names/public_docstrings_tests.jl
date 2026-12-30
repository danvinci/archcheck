# Public docstrings: each public name a package owns has a docstring within the limits the project sets

const DOC_LIMITS = PublicDocstrings(max_length = 40, single_line = true, allow_trailing_period = false,
                                    forbidden_chars = ";\u2014")

# One name for each way to miss a docstring and each limit; a public enum value answers through its type
const DOC_BREAKING = load_package("DocBreaking", """
export Bare, BLANK, BareRed, Record, long, lines, marked, methods_differ
public bare
struct Bare end
bare() = 1
"   "
const BLANK = 1
@enum BareColor BareRed BareBlue
"A record whose field breaks a limit"
struct Record
    "Ends in a period."
    dotted::Float64
end
"This docstring runs past the forty characters allowed"
long() = 1
"One line\\nand another"
lines() = 1
"Two facts; one line"
marked() = 1
"Within the limits"
methods_differ(x::Int) = x
"Past them."
methods_differ(x::Float64) = x
""")

# A name of Base's and a name of a submodule, each written where it is owned
const DOC_KEEPING = load_package("DocKeeping", """
include("Sub.jl")
using .Sub: inner
export Kept, KeptColor, KeptRed, inner, splitpath
public Sub
"A record within the limits"
struct Kept
    "Its one value"
    value::Int
end
"The colours it takes"
@enum KeptColor KeptRed KeptBlue
_private() = 1
""", ["Sub.jl" => "module Sub\n\"Documented here\"\ninner() = 1\nend\n"])

@testset "a public name without a docstring is found, and each limit a docstring breaks is named" begin
    found = ArchCheck.run(DOC_LIMITS, case_context(DOC_BREAKING))
    missing_docs = [finding.symbol for finding in found if finding.kind === :missing_docstring]
    @test sort!(missing_docs) == ["BLANK", "Bare", "BareColor", "bare"]
    broken = [finding for finding in found if finding.kind === :docstring_format]
    @test evidence_rows(broken, :rules) == [
        (:docstring_format, "Record.dotted", "trailing_period"),
        (:docstring_format, "lines", "single_line"),
        (:docstring_format, "long", "max_length"),
        (:docstring_format, "marked", "forbidden_char"),
        (:docstring_format, "methods_differ", "trailing_period"),
    ]
end

@testset "documented names, private names and names other modules own are left alone" begin
    @test isempty(ArchCheck.run(DOC_LIMITS, case_context(DOC_KEEPING)))
end
