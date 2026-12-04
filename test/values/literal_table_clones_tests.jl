# A top-level const literal table of four or more scalars with at least two distinct values copied from src/ into
# test/ or scripts/ is a finding; non-const bindings, short or uniform tables and src-only or script-only copies are none

const LITERAL_TABLES = load_package("LiteralTablesCase", """
include("tables.jl")
include("other.jl")
""", [
    "tables.jl" => """
    const BIAS_DB = (1.0, -2.5, 3.0, 4.5)
    const LABELS::Vector{String} = ["a", "b", "c", "d"]
    const MATRIX = [1 2; 3 4]
    const SRC_ONLY = (10, 20, 30, 40)
    const SHORT = (1, 2, 3)
    const ZEROS = (0, 0, 0, 0)
    const SRC_SHARED = (5, 6, 7, 8)
    const BASE_VAL = 1
    const EXPR_TABLE = (1, 2, 3, BASE_VAL)
    """,
    "other.jl" => """
    const SRC_SHARED_COPY = (5, 6, 7, 8)
    """,
    "../test/table_tests.jl" => """
    const TEST_BIAS_DB = (1.0, -2.5, 3.0, 4.5)
    const COPY_MATRIX = [1 2; 3 4]
    TEST_VAR = (10, 20, 30, 40)
    const TEST_SHORT = (1, 2, 3)
    const TEST_ZEROS = (0, 0, 0, 0)
    const SCRIPT_ONLY = (9, 10, 11, 12)
    const TEST_BASE = 1
    const TEST_EXPR = (1, 2, 3, TEST_BASE)
    function local_fixture()
        local_copy = (10, 20, 30, 40)
        local_copy
    end
    """,
    "../scripts/run.jl" => """
    const SCRIPT_LABELS = ["a", "b", "c", "d"]
    const SCRIPT_ONLY_COPY = (9, 10, 11, 12)
    """,
])

@testset "a top-level const literal table copied from src into test or scripts is a finding, non-const and short tables are none" begin
    entry_dirs = [joinpath(LITERAL_TABLES.root, "test"), joinpath(LITERAL_TABLES.root, "scripts")]
    ctx = case_context(LITERAL_TABLES; entry_dirs = entry_dirs)
    found = ArchCheck.run(LiteralTableClones(), ctx)
    rows = evidence_rows(found, :elements, :sites)
    @test rows == [
        (:literal_table_clone, "COPY_MATRIX", "4", "src/tables.jl:MATRIX test/table_tests.jl:COPY_MATRIX"),
        (:literal_table_clone, "SCRIPT_LABELS", "4", "src/tables.jl:LABELS scripts/run.jl:SCRIPT_LABELS"),
        (:literal_table_clone, "TEST_BIAS_DB", "4", "src/tables.jl:BIAS_DB test/table_tests.jl:TEST_BIAS_DB"),
    ]
    bias = only(finding for finding in found if finding.symbol == "TEST_BIAS_DB")
    @test bias.mod === :Entry
    expected_site = (joinpath("test", "table_tests.jl"), 1)
    @test (bias.file, bias.line) == expected_site
    declared = ArchCheck.kinds(LiteralTableClones())
    @test (:literal_table_clone => :advisory) in declared
end
