# Run inside the packages' environment: the default gate on each named package, one JSON line per package
# usage: julia --project=<env> gate_packages.jl <results.jsonl> followed by each package name
using ArchCheck
using JSON

# The gate's error kinds and its advisory count, from the report it wrote; a red verdict is a result
function gated(pkg)
    report = joinpath(mktempdir(), "architecture.jsonl")
    try
        ArchCheck.gate(pkg; report_path = report, io = devnull)
    catch err
        is_red = err isa ErrorException && startswith(err.msg, "architecture gate RED")
        is_red || rethrow()
    end
    errors = String[]
    advisories = 0
    for line in eachline(report)
        record = JSON.parse(line)
        if record["severity"] == "error"
            push!(errors, record["kind"])
        else
            advisories += 1
        end
    end
    (errors = sort!(unique!(errors)), advisories = advisories)
end

# Every listed package loads before the first check runs, so loaded extensions do not depend on list order
function import_listed(names)
    failures = Dict{String,String}()
    for name in names
        binding = Symbol(name)
        try
            Core.eval(Main, :(import $binding))
        catch err
            failures[name] = sprint(showerror, err)
        end
    end
    failures
end

function gate_package(name, failures)
    started = time()
    row = Dict{String,Any}("package" => name)
    if haskey(failures, name)
        row["error_text"] = failures[name]
        row["seconds"] = time() - started
        return row
    end
    try
        binding = Symbol(name)
        pkg = Base.invokelatest(getfield, Main, binding)
        result = Base.invokelatest(gated, pkg)
        row["errors"] = result.errors
        row["advisories"] = result.advisories
    catch err
        row["error_text"] = sprint(showerror, err)
    end
    row["seconds"] = time() - started
    row
end

function gate_listed(args)
    results = args[1]
    names = args[2:end]
    failures = import_listed(names)
    open(results, "w") do io
        for name in names
            row = gate_package(name, failures)
            println(io, JSON.json(row))
            flush(io)
        end
    end
end

gate_listed(ARGS)
