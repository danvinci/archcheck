# The gate on this package's own source while Julia builds its image, so a consumer's first gate runs cached code.
# A red gate here fails the build.
function precompile_checks()
    readers = ((run, Tuple{Any}), (kinds, Tuple{}))
    named_here = ("src/precompile.jl",)
    boundary = ("src/julia_internals.jl",)
    # Naming `ccall` to guard it counts as a reference
    names_ccall = (("src/precompile.jl", :precompile_checks),)
    compiler_modules = (Base.Compiler, Base.IRShow, Base.Docs, Base.Filesystem => (:open,))
    # The image holds the compiler to the boundary file; the self-gate holds each Base and Core name to its readers
    internals = (
        Base,
        Core,
        "src/julia_internals.jl" => compiler_modules,
    )
    configured = (
        UnreadWaits(),
        ReaderSet(Check, readers),
        CallerAllowlist((:precompile_checks,), (), named_here),
        CallerAllowlist((:ccall, Symbol("@ccall")), names_ccall, boundary),
        DeclaredExtensions(),
        UnreachedMethods(),
        ReachesInternal(allowed = internals),
    )
    defaults = filter(check -> !(check isa ReachesInternal), CHECKS)
    (defaults..., configured...)
end

if is_building_image()
    let report = joinpath(mktempdir(), "architecture.jsonl")
        gate_call = (Core.kwcall, Tuple{NamedTuple, typeof(gate), Module})
        checks = precompile_checks()
        workload = () -> nothing
        error_kinds = (:reaches_internal, :reaches_own_internal)
        gate(@__MODULE__; src = @__DIR__, report_path = report, io = devnull, entries = (gate_call,), checks, workload,
             error_kinds)
    end
end
