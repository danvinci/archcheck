import JSON

# Severities, worst first. An error blocks the gate; an advisory reports.
const SEVERITIES = (:error, :advisory)

"""One problem a check found: the module whose code carries it, its `kind`, where it is, what was seen (`detail`), and measurements as `evidence` pairs. Its check declares the kind's severity, and `gate`'s `error_kinds` may promote it."""
struct Finding
    mod::Symbol      # module the offending code lives in
    kind::Symbol     # the check that produced it
    file::String     # repo-relative path
    symbol::String   # offending name; "" when the finding is file-level
    line::Int        # source line; 0 when file/module-level
    detail::String   # what was observed
    evidence::Vector{Pair{Symbol,String}}   # measurements the reader weighs; data, never a verdict
end
Finding(mod, kind, file, symbol, line::Integer, detail) =
    Finding(mod, kind, file, symbol, line, detail, Pair{Symbol,String}[])
Finding(mod, kind, file, symbol, detail) = Finding(mod, kind, file, symbol, 0, detail)

# A finding's identity across runs. Line is excluded: it drifts with any edit above it.
struct FindingKey
    mod::String       # module the offending code lives in
    kind::String      # check that produced it
    file::String      # repo-relative path
    symbol::String    # offending name; "" when the finding is file-level
end
Base.:(==)(a::FindingKey, b::FindingKey) =
    a.mod == b.mod && a.kind == b.kind && a.file == b.file && a.symbol == b.symbol
function Base.hash(k::FindingKey, h::UInt)
    seed = hash(k.mod, h)
    seed = hash(k.kind, seed)
    seed = hash(k.file, seed)
    hash(k.symbol, seed)
end

fingerprint(f::Finding) = FindingKey(string(f.mod), string(f.kind), f.file, f.symbol)

const REPORT_FIELDS = (:module, :kind, :severity, :file, :line, :symbol, :detail, :evidence)

# The fields of a report line that identify its finding across runs; parsing a line into it skips the others
const ReportKey = NamedTuple{(:module, :kind, :file, :symbol), NTuple{4,String}}

# Evidence pairs as string-keyed fields for a JSON object
function json_evidence(f::Finding)
    Dict{String,String}(string(key) => value for (key, value) in f.evidence)
end

"Writes each finding as one JSON line to `io`, applying the severities in `severity`"
function emit_jsonl(io::IO, findings::Vector{Finding}, severity::Dict{Symbol,Symbol})
    for f in findings
        evidence = json_evidence(f)
        level = string(severity[f.kind])
        values = (string(f.mod), string(f.kind), level, f.file, f.line, f.symbol, f.detail, evidence)
        record = NamedTuple{REPORT_FIELDS}(values)
        JSON.print(io, record)
        println(io)
    end
end

# SARIF 2.1.0 §3.27.10: error stays "error"; an advisory finding reports as "warning"
function sarif_level(level::Symbol)
    level === :error && return "error"
    level === :advisory && return "warning"
    throw(ArgumentError("SARIF level needs :error or :advisory, got $level"))
end

# RFC 3986 unreserved bytes, `/`, and sub-delims stay unencoded in a path
const SARIF_URI_SAFE = Set{UInt8}(codeunits(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/" *
    "!\$&'()*+,;="
))

# SARIF 2.1.0 §3.4.3: uri holds a URI, so separators are `/` and reserved bytes are percent-encoded
function sarif_uri(path::String)
    posix_path = replace(path, '\\' => '/')
    encoded_uri = IOBuffer()
    for uri_byte in codeunits(posix_path)
        if uri_byte in SARIF_URI_SAFE
            write(encoded_uri, uri_byte)
        else
            hex_pair = string(uri_byte; base = 16, pad = 2)
            upper_hex = uppercase(hex_pair)
            print(encoded_uri, '%', upper_hex)
        end
    end
    encoded_bytes = take!(encoded_uri)
    String(encoded_bytes)
end

function sarif_rules(findings::Vector{Finding}, severity::Dict{Symbol,Symbol})
    kinds = Symbol[f.kind for f in findings]
    unique_kinds = unique(kinds)
    sort!(unique_kinds; by = string)
    sample_rule = (; id = "", defaultConfiguration = (; level = ""))
    rules = typeof(sample_rule)[]
    for kind in unique_kinds
        level = sarif_level(severity[kind])
        configuration = (; level)
        rule = (; id = string(kind), defaultConfiguration = configuration)
        push!(rules, rule)
    end
    rules
end

function sarif_result(f::Finding, severity::Dict{Symbol,Symbol})
    level = sarif_level(severity[f.kind])
    message = (; text = f.detail)
    key_text = "$(f.mod)|$(f.kind)|$(f.file)|$(f.symbol)"
    prints = Dict("archcheck/v1" => key_text)
    evidence = json_evidence(f)
    properties = (; var"module" = string(f.mod), symbol = f.symbol, evidence)
    result = (;
        ruleId = string(f.kind),
        level,
        message,
        partialFingerprints = prints,
        properties,
    )
    isempty(f.file) && return result
    artifact = (; uri = sarif_uri(f.file))
    # SARIF 2.1.0 §3.30.5: startLine is a positive integer, so a file-level finding carries no region
    if f.line > 0
        region = (; startLine = f.line)
        physical = (; artifactLocation = artifact, region)
        location = (; physicalLocation = physical)
        locations = typeof(location)[location]
        return (; result..., locations)
    end
    physical = (; artifactLocation = artifact)
    location = (; physicalLocation = physical)
    locations = typeof(location)[location]
    (; result..., locations)
end

"Writes findings as one SARIF 2.1.0 log to `io`, applying the severities in `severity`"
function emit_sarif(io::IO, findings::Vector{Finding}, severity::Dict{Symbol,Symbol})
    rules = sarif_rules(findings, severity)
    results = JSON.JSONText[]
    for f in findings
        result = sarif_result(f, severity)
        printed = JSON.json(result)
        raw_result = JSON.JSONText(printed)
        push!(results, raw_result)
    end
    package_version = pkgversion(@__MODULE__)
    version_text = "0.0.0"
    if !isnothing(package_version)
        version_text = string(package_version)
    end
    driver = (; name = "ArchCheck", version = version_text, rules)
    tool = (; driver)
    run_record = (; tool, results)
    runs = typeof(run_record)[run_record]
    log = (;
        var"$schema" = "https://json.schemastore.org/sarif-2.1.0.json",
        version = "2.1.0",
        runs,
    )
    JSON.print(io, log)
end

"Formats a finding's evidence pairs as space-separated key and value text"
render_evidence(f::Finding) = join(("$k $v" for (k, v) in f.evidence), "  ")

# Fingerprints from the previous run's report. `nothing` when there is no usable previous run: a partly
# readable report would silently under-report `previous` and show old findings as new.
function previous_fingerprints(path)
    isfile(path) || return nothing
    seen = Set{FindingKey}()
    for line in eachline(path)
        rec = try
            JSON.parse(line, ReportKey)
        catch
            return nothing
        end
        push!(seen, FindingKey(rec[:module], rec.kind, rec.file, rec.symbol))
    end
    seen
end

# Findings the previous run did not have. A kind absent from that run is a check that did not exist yet,
# so its findings enter as standing rather than as a wall of new ones.
function new_findings(findings, previous)
    isnothing(previous) && return Finding[]
    known = Set(k.kind for k in previous)
    [f for f in findings if string(f.kind) in known && !(fingerprint(f) in previous)]
end

location(f::Finding) = isempty(f.symbol) ? f.file :
                       f.line > 0 ? "$(f.file):$(f.line):$(f.symbol)" : "$(f.file):$(f.symbol)"

"Prints findings grouped by module with their severity marks, locations and evidence"
function print_findings(io::IO, findings, severity)
    isempty(findings) && return println(io, "  no findings")
    by_mod = Dict{Symbol,Vector{Finding}}()
    for f in findings
        push!(get!(() -> Finding[], by_mod, f.mod), f)
    end
    for m in sort!(collect(keys(by_mod)))
        fs = by_mod[m]
        errors = count(f -> severity[f.kind] === :error, fs)
        println(io, "  $m: $(length(fs)) findings, $errors errors")
        for f in fs
            mark = severity[f.kind] === :error ? 'x' : ' '
            println(io, "    [$mark] $(f.kind)  $(location(f))  -  $(f.detail)")
            isempty(f.evidence) || println(io, "        ", render_evidence(f))
        end
    end
end

# Inset under a finding line: 24 spaces, the width of the mark, owner and kind columns.
const EVIDENCE_PAD = "                        "

"Prints the run summary, new findings against the previous report, and standing counts per severity"
function print_architecture(io::IO, findings, new, fixed, rank, severity)
    standing = length(findings) - length(new)
    println(io, "\narchitecture   $(length(findings)) findings   ",
            "new $(length(new))   fixed $fixed   standing $standing")

    if !isempty(new)
        println(io, "\n  NEW")
        order(f) = (findfirst(==(severity[f.kind]), SEVERITIES), get(rank, f.mod, Int[]), string(f.kind), f.file,
                    f.symbol)
        for f in sort(new, by = order)
            mark = severity[f.kind] === :error ? "x" : " "
            owner = rpad(string(f.mod), 12)
            kind = rpad(string(f.kind), 16)
            println(io, "    [$mark] ", owner, kind, location(f), "  -  ", f.detail)
            isempty(f.evidence) || println(io, EVIDENCE_PAD, render_evidence(f))
        end
    end

    for name in SEVERITIES
        held = Dict{Symbol,Int}()
        for f in findings
            severity[f.kind] === name || continue
            held[f.kind] = get(held, f.kind, 0) + 1
        end
        isempty(held) && continue
        counted = join(("$k $(held[k])" for k in sort!(collect(keys(held)), by = string)), "  ")
        println(io, "\n  standing $(rpad(name, 10)) ", counted)
    end
end
