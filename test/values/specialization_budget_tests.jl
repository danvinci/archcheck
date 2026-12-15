# A definition compiled for more argument types than its budget is a finding, once a workload ran

const BUDGETED = load_package("Budgeted", """
include("calls.jl")
""", [
    "calls.jl" => """
    wide(x) = string(x)
    narrow(x) = string(x)
    uncalled(x) = string(x)
    hinted(@nospecialize(x)) = string(x)
    passed_on(f::Function) = string(f)
    keyed(x::Int; scale = 1) = string(x, scale)
    defaulted(x, y = 1) = string(x, y)
    struct Scaler end
    (scaler::Scaler)(x::Int; by = 1) = string(x, by)
    struct Holder{T}
        held::T    # whatever the holder wraps
    end
    function mapped(xs)
        shown(x) = string(x)
        map(x -> shown(x), xs)
    end
    function exercise()
        wide(1), wide(1.0), wide("a"), wide('a')
        narrow(1), narrow(1.0), narrow("a")
        hinted(1), hinted(1.0), hinted("a"), hinted('a')
        passed_on(sin), passed_on(cos), passed_on(tan), passed_on(exp)
        keyed(1), keyed(1; scale = 1.0), keyed(1; scale = "a"), keyed(1; scale = 'a')
        defaulted(1), defaulted(1.0), defaulted("a"), defaulted('a')
        scaler = Scaler()
        scaler(1), scaler(1; by = 1.0), scaler(1; by = "a"), scaler(1; by = 'a')
        Holder(1), Holder(1.0), Holder("a"), Holder('a')
        mapped((1, 1.0, "a", 'a'))
        nothing
    end
    """,
])

@testset "a definition compiled past its budget is one finding, through keywords, defaults and callables alike" begin
    workload = BUDGETED.pkg.exercise
    found = gate_findings(BUDGETED.pkg; checks = (SpecializationBudget(3),), workload)
    rows = evidence_rows(found, :signatures, :limit)
    @test rows == [
        (:specialization_budget, "Scaler", "4", "3"),
        (:specialization_budget, "defaulted", "4", "3"),
        (:specialization_budget, "keyed", "4", "3"),
        (:specialization_budget, "wide", "4", "3"),
    ]
    keyed = only(finding for finding in found if finding.symbol == "keyed")
    @test (keyed.file, keyed.line) == (joinpath("src", "calls.jl"), 6)
    @test isempty(gate_findings(BUDGETED.pkg; checks = (SpecializationBudget(4),), workload))
    declared = ArchCheck.kinds(SpecializationBudget())
    @test (:specialization_budget => :advisory) in declared
    @test (:stale_allowance => :error) in declared
    @test_throws ArgumentError SpecializationBudget(0)
end

@testset "PriorRun reads the specializations an earlier run left, and a gate with no workload refuses the check" begin
    BUDGETED.pkg.exercise()
    found = gate_findings(BUDGETED.pkg; checks = (SpecializationBudget(3),), workload = PriorRun())
    @test "wide" in [finding.symbol for finding in found]
    @test_throws ArgumentError gate_findings(BUDGETED.pkg; checks = (SpecializationBudget(3),))
    unobserved = case_context(BUDGETED)
    @test isempty(ArchCheck.run(SpecializationBudget(3), unobserved))
end

@testset "an allowed definition may exceed the budget, and one within it is a stale allowance" begin
    BUDGETED.pkg.exercise()
    path = joinpath("src", "calls.jl")
    allowed = ((path, :wide), (path, :narrow))
    # A stale allowance is an error, so the gate throws; its report holds every finding
    report = joinpath(mktempdir(), "architecture.jsonl")
    check = SpecializationBudget(3; allowed)
    @test_throws ErrorException ArchCheck.gate(BUDGETED.pkg; report_path = report, io = devnull, checks = (check,),
                                               workload = PriorRun())
    records = [JSON.parse(line) for line in eachline(report)]
    over = Set(record["symbol"] for record in records if record["kind"] == "specialization_budget")
    @test !("wide" in over)
    @test "keyed" in over
    stale = only(record for record in records if record["kind"] == "stale_allowance")
    @test (stale["file"], stale["symbol"]) == (path, "narrow")
end
