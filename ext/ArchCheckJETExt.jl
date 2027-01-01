module ArchCheckJETExt

import ArchCheck
import JET

# Kept as one method without extra helpers or structs so the extension exports no module-owned types
function ArchCheck.run_jet_calls(
    tag::Val{:ArchCheckJETExt},
    entries_plain::Vector{Tuple{Any,Any}},
    mode::Symbol,
    target_modules::Union{Nothing,Vector{Module}},
    pkg_mod::Module,
)::Vector{Tuple{Int,Union{Nothing,Module},Symbol,Int,String,Vector{Pair{Symbol,String}}}}
    JET.JET_AVAILABLE || throw(ArgumentError(
        "$tag: JET full functionality is not available on Julia $VERSION " *
        "(enable `allow_unsupported_julia` in Preferences.jl or use a supported Julia version)"))
    modules = isnothing(target_modules) ? (pkg_mod,) : target_modules
    sites_out = Tuple{Int,Union{Nothing,Module},Symbol,Int,String,Vector{Pair{Symbol,String}}}[]
    for (entry_index, (f, argtypes)) in enumerate(entries_plain)
        method = which(f, argtypes)
        result = JET.report_call(f, argtypes; target_modules = modules, mode)
        for report in JET.get_reports(result)
            trace = report.vst
            frame = nothing
            for candidate in Iterators.reverse(trace)
                if candidate.file !== Symbol("") && candidate.line > 0
                    frame = candidate
                    break
                end
            end
            file_sym = isnothing(frame) ? method.file : frame.file
            line = isnothing(frame) ? Int(method.line) : Int(frame.line)
            site_mod = method.module
            if !isnothing(frame)
                def = frame.linfo.def
                if def isa Method
                    site_mod = def.module
                end
            end
            detail = sprint(JET.JETInterface.print_report_message, report)
            report_type_obj = typeof(report)
            report_name = nameof(report_type_obj)
            report_type = string(report_name)
            extra_evidence = Pair{Symbol,String}[
                :report_type => report_type,
            ]
            push!(sites_out, (entry_index, site_mod, file_sym, line, detail, extra_evidence))
        end
    end
    sites_out
end

end # module ArchCheckJETExt
