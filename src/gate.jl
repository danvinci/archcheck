const PHASES = (:static, :graph, :workload)

# The checks of one phase, in registry order. An unknown phase is a typo, so it throws. Held as `Vector{Check}`, every
# caller's check list shares one compiled path; each `run` dispatches on its check.
function checks_in(checks::Vector{Check}, wanted::Symbol)
    phased = Check[]
    for check in checks
        stage = phase(check)
        stage in PHASES || throw(ArgumentError("$(typeof(check)) runs in phase $stage"))
        stage === wanted && push!(phased, check)
    end
    phased
end

"""Parses `pkg`'s `src/` once and runs the static `checks` (`CHECKS` by default), then `workload()`, then walks the method graph from `entries` and runs the checks that read the graph or the workload. Prints what is new since the last report, writes each finding as a JSON line to `report_path` (`test/out/architecture.jsonl` by default), writes a SARIF 2.1.0 log to `sarif_path` when that path is set, throws on a finding of an error kind, and returns the findings. `error_kinds` promotes kinds to errors; `entries` are `(function, argument types)` pairs that seed the method graph; `derived` holds the package's `Derived` declarations; `entry_dirs` are script and test directories that `ReachesInternal` holds to the public names. Called at the end of `test/runtests.jl` with `workload = PriorRun()`, it reads what the test suite ran"""
function gate(pkg::Module;
              src = joinpath(pkgdir(pkg), "src"),
              entry_dirs = String[],
              report_path = joinpath(pkgdir(pkg), "test", "out", "architecture.jsonl"),
              sarif_path = nothing,
              @nospecialize(io::IO = stdout),
              @nospecialize(checks = CHECKS),
              @nospecialize(error_kinds = ()),
              @nospecialize(workload = nothing),
              @nospecialize(entries = ()),
              @nospecialize(derived::Tuple{Vararg{Derived}} = ()))
    listed = collect(Check, checks)
    directories = collect(String, entry_dirs)
    promoted = collect(Symbol, error_kinds)
    source = String(src)
    report = String(report_path)
    sarif = isnothing(sarif_path) ? nothing : String(sarif_path)
    run_gate(pkg, source, directories, report, sarif, io, listed, promoted, workload, entries, derived)
end

# The file a report at `path` lands in: `path` itself, or where its symlinks point, existing or not
function report_target(path::String)
    is_live_link = islink(path) && ispath(path)
    is_live_link && return realpath(path)
    target = abspath(path)
    # unbounded: `ispath` above throws on a link cycle, so this dangling chain ends
    while islink(target)
        linked = readlink(target)
        target = joinpath(dirname(target), linked)
    end
    target
end

# Writes the report beside its target and renames it into place, keeping symlinks and mode
function write_report(report_path::String, findings::Vector{Finding}, severity::Dict{Symbol,Symbol}, emit)
    # A device or pipe takes the bytes itself, since a rename would replace it
    if ispath(report_path) && !isfile(report_path)
        open(handle -> emit(handle, findings, severity), report_path, "w")
        return nothing
    end
    target = report_target(report_path)
    mode = isfile(target) ? filemode(target) & 0o777 : 0o644
    folder = dirname(target)
    mkpath(folder)
    mktemp(folder) do staging, handle
        emit(handle, findings, severity)
        close(handle)
        chmod(staging, mode)
        Base.rename(staging, target)
    end
    nothing
end

# Inferred once at these types, whatever keywords a caller passed: the keyword method above only narrows them.
Base.@nospecializeinfer function run_gate(pkg::Module, src::String, entry_dirs::Vector{String}, report_path::String,
                                         sarif_path::Union{Nothing,String},
                                         @nospecialize(io::IO), checks::Vector{Check}, error_kinds::Vector{Symbol},
                                         @nospecialize(workload), @nospecialize(entries),
                                         @nospecialize(derived::Tuple{Vararg{Derived}}))
    severity = severities(checks; error_kinds)   # before the parse, so a bad error_kinds fails fast
    static = checks_in(checks, :static)
    walking = checks_in(checks, :graph)
    observing = checks_in(checks, :workload)
    if isnothing(workload)
        waiting = typeof.(observing)
        isempty(observing) || throw(ArgumentError("workload checks $waiting need a workload"))
    end
    parsed = Context(pkg; src, entry_dirs, derived)   # the one parse, src/ and entry dirs
    findings = run_static_checks(parsed, static)
    # The walk makes a specialization of each method it walks, so it waits until the workload's reach is read.
    # The workload can define methods after this call's world began.
    unwalked = parsed
    if !isnothing(workload)
        observed, census = observe(workload, parsed)
        unwalked = Context(parsed; observed, census)
    end
    ctx = Base.invokelatest(with_method_graph, unwalked, entries)::typeof(unwalked)
    walked_findings = Base.invokelatest(run_checks, ctx, walking)::Vector{Finding}
    append!(findings, walked_findings)
    observed_findings = Base.invokelatest(run_checks, ctx, observing)::Vector{Finding}
    append!(findings, observed_findings)

    previous = previous_fingerprints(report_path)
    current = Set(fingerprint(f) for f in findings)
    new = new_findings(findings, previous)
    fixed = isnothing(previous) ? 0 : length(setdiff(previous, current))
    print_architecture(io, findings, new, fixed, ctx.index.rank, severity)
    write_report(report_path, findings, severity, emit_jsonl)
    isnothing(sarif_path) || write_report(sarif_path, findings, severity, emit_sarif)

    errors = filter(f -> severity[f.kind] === :error, findings)
    if !isempty(errors)
        println(io, "\n  ERRORS")   # in full whether new or standing; the delta cannot hide these
        print_findings(io, errors, severity)
        error("architecture gate RED: $(length(errors)) error finding(s)")
    end
    println(io, "== architecture clean ==")
    findings
end
