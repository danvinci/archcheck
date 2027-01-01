# SARIF 2.1.0: schema, mapped levels, line-free fingerprints, and gate writes on clean and red runs

const SARIF_SCHEMA = "https://json.schemastore.org/sarif-2.1.0.json"

struct ScriptedSarif <: Check end

const SARIF_FOUND = Ref{Vector{Finding}}(Finding[])

function ArchCheck.run(::ScriptedSarif, ctx)
    SARIF_FOUND[]
end

function ArchCheck.kinds(::ScriptedSarif)
    (:dead_code => :advisory, :tuple_return => :advisory, :file_backedge => :advisory, :cycle => :advisory)
end

const SARIF_HOST = load_package("SarifHost", "ready() = 1\n")

function parse_sarif(text)
    JSON.parse(text)
end

function emit_parsed(findings, severity)
    io = IOBuffer()
    ArchCheck.emit_sarif(io, findings, severity)
    emitted = String(take!(io))
    parse_sarif(emitted)
end

function sarif_run(log)
    only(log["runs"])
end

function gate_sarif(found, report, sarif, io; error_kinds = ())
    SARIF_FOUND[] = found
    ArchCheck.gate(SARIF_HOST.pkg; report_path = report, sarif_path = sarif, io, checks = (ScriptedSarif(),),
                   error_kinds)
end

function project_toml_version()
    project_path = joinpath(pkgdir(ArchCheck), "Project.toml")
    for line in eachline(project_path)
        matched = match(r"^version = \"([^\"]+)\"$", line)
        isnothing(matched) && continue
        captured = matched.captures[1]
        return String(captured)
    end
    throw(ErrorException("Project.toml has no version line"))
end

function finding_uri(finding, severity)
    log = emit_parsed(Finding[finding], severity)
    results = sarif_run(log)["results"]
    result = only(results)
    location = only(result["locations"])
    physical = location["physicalLocation"]
    physical["artifactLocation"]["uri"]
end

@testset "SARIF log carries schema, version, driver, sorted rules and mapped levels" begin
    gone = Finding(:Geo, :dead_code, "a.jl", "gone", 20, "unused", [:count => "1"])
    wide = Finding(:Geo, :tuple_return, "a.jl", "wide", 10, "3 slots")
    findings = Finding[wide, gone]
    severity = Dict{Symbol,Symbol}(:dead_code => :error, :tuple_return => :advisory)
    log = emit_parsed(findings, severity)
    @test log["\$schema"] == SARIF_SCHEMA
    @test log["version"] == "2.1.0"
    run = sarif_run(log)
    driver = run["tool"]["driver"]
    @test driver["name"] == "ArchCheck"
    expected_version = project_toml_version()
    @test driver["version"] == expected_version
    rules = driver["rules"]
    rule_ids = [rule["id"] for rule in rules]
    @test rule_ids == ["dead_code", "tuple_return"]
    @test rules[1]["defaultConfiguration"]["level"] == "error"
    @test rules[2]["defaultConfiguration"]["level"] == "warning"
    results = run["results"]
    @test length(results) == 2
    @test results[1]["ruleId"] == "tuple_return"
    @test results[1]["level"] == "warning"
    @test results[1]["message"]["text"] == "3 slots"
    @test results[2]["ruleId"] == "dead_code"
    @test results[2]["level"] == "error"
    @test results[2]["message"]["text"] == "unused"
    @test results[2]["properties"]["module"] == "Geo"
    @test results[2]["properties"]["symbol"] == "gone"
    @test results[2]["properties"]["evidence"]["count"] == "1"
    location = only(results[2]["locations"])
    physical = location["physicalLocation"]
    @test physical["artifactLocation"]["uri"] == "a.jl"
    @test physical["region"]["startLine"] == 20
end

@testset "a line of 0 omits region and an empty file omits locations" begin
    lined = Finding(:Aero, :file_backedge, "solve.jl", "model.jl", 0, "up-rank")
    bare = Finding(:Geo, :cycle, "", "", 0, "the module graph is not a DAG")
    findings = Finding[lined, bare]
    severity = Dict{Symbol,Symbol}(:file_backedge => :advisory, :cycle => :error)
    log = emit_parsed(findings, severity)
    results = sarif_run(log)["results"]
    lined_location = only(results[1]["locations"])
    lined_physical = lined_location["physicalLocation"]
    @test lined_physical["artifactLocation"]["uri"] == "solve.jl"
    @test !haskey(lined_physical, "region")
    @test !haskey(results[2], "locations")
end

@testset "partialFingerprints stay the same when only the line number changes" begin
    first = Finding(:Geo, :dead_code, "a.jl", "gone", 10, "unused")
    moved = Finding(:Geo, :dead_code, "a.jl", "gone", 99, "unused")
    severity = Dict{Symbol,Symbol}(:dead_code => :advisory)
    first_log = emit_parsed(Finding[first], severity)
    moved_log = emit_parsed(Finding[moved], severity)
    first_results = sarif_run(first_log)["results"]
    moved_results = sarif_run(moved_log)["results"]
    first_print = only(first_results)["partialFingerprints"]["archcheck/v1"]
    moved_print = only(moved_results)["partialFingerprints"]["archcheck/v1"]
    @test first_print == "Geo|dead_code|a.jl|gone"
    @test moved_print == first_print
end

@testset "shared kinds collapse to one rule and empty findings emit empty arrays" begin
    first = Finding(:Geo, :dead_code, "a.jl", "gone", 20, "unused")
    second = Finding(:Geo, :dead_code, "b.jl", "lost", 3, "unused too")
    severity = Dict{Symbol,Symbol}(:dead_code => :advisory)
    shared_log = emit_parsed(Finding[first, second], severity)
    shared_driver = sarif_run(shared_log)["tool"]["driver"]
    @test length(shared_driver["rules"]) == 1
    @test shared_driver["rules"][1]["id"] == "dead_code"
    @test length(sarif_run(shared_log)["results"]) == 2

    empty_log = emit_parsed(Finding[], Dict{Symbol,Symbol}())
    empty_driver = sarif_run(empty_log)["tool"]["driver"]
    @test empty_driver["rules"] == []
    @test sarif_run(empty_log)["results"] == []
end

@testset "a missing severity key throws KeyError and an unknown severity throws ArgumentError" begin
    gone = Finding(:Geo, :dead_code, "a.jl", "gone", 20, "unused")
    @test_throws KeyError emit_parsed(Finding[gone], Dict{Symbol,Symbol}())
    unknown = Dict{Symbol,Symbol}(:dead_code => :info)
    @test_throws ArgumentError emit_parsed(Finding[gone], unknown)
end

@testset "artifact URIs percent-encode reserved bytes and write separators as slash" begin
    severity = Dict{Symbol,Symbol}(:dead_code => :advisory)
    spaced = Finding(:Geo, :dead_code, "src/my file#1?.jl", "gone", 1, "unused")
    windows = Finding(:Geo, :dead_code, "a\\b.jl", "gone", 1, "unused")
    @test finding_uri(spaced, severity) == "src/my%20file%231%3F.jl"
    @test finding_uri(windows, severity) == "a/b.jl"
end

@testset "gate writes SARIF on a clean run and on a red run, and writes none when sarif_path is nothing" begin
    folder = mktempdir()
    report = joinpath(folder, "architecture.jsonl")
    clean_sarif = joinpath(folder, "clean.sarif")
    gone = Finding(:Geo, :dead_code, "a.jl", "gone", 20, "unused")
    gate_sarif(Finding[], report, clean_sarif, devnull)
    @test isfile(clean_sarif)
    clean_text = read(clean_sarif, String)
    clean_log = parse_sarif(clean_text)
    @test clean_log["version"] == "2.1.0"
    clean_results = sarif_run(clean_log)["results"]
    @test isempty(clean_results)

    red_sarif = joinpath(folder, "red.sarif")
    @test_throws ErrorException gate_sarif(Finding[gone], report, red_sarif, devnull;
                                          error_kinds = (:dead_code,))
    @test isfile(red_sarif)
    red_text = read(red_sarif, String)
    red_log = parse_sarif(red_text)
    red_results = sarif_run(red_log)["results"]
    red_result = only(red_results)
    @test red_result["ruleId"] == "dead_code"
    @test red_result["level"] == "error"

    quiet_folder = mktempdir()
    quiet_report = joinpath(quiet_folder, "architecture.jsonl")
    SARIF_FOUND[] = Finding[]
    ArchCheck.gate(SARIF_HOST.pkg; report_path = quiet_report, sarif_path = nothing, io = devnull,
                   checks = (ScriptedSarif(),))
    @test readdir(quiet_folder) == ["architecture.jsonl"]
end
