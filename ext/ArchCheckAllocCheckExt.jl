module ArchCheckAllocCheckExt

import AllocCheck
import ArchCheck

# Kept as one method without extra helpers or structs so the extension exports no module-owned types
function ArchCheck.run_zero_allocs(
    tag::Val{:ArchCheckAllocCheckExt},
    entries_plain::Vector{Tuple{Any,Any}},
    ignore_throw::Bool,
    repo_root::String,
)::Vector{Tuple{Int,Union{Nothing,Module},Symbol,Int,String,Vector{Pair{Symbol,String}}}}
    root_norm = normpath(repo_root)
    sites_out = Tuple{Int,Union{Nothing,Module},Symbol,Int,String,Vector{Pair{Symbol,String}}}[]
    for (entry_index, (f, argtypes)) in enumerate(entries_plain)
        method = which(f, argtypes)
        found_sites = AllocCheck.check_allocs(f, argtypes; ignore_throw)
        for site in found_sites
            site_type_obj = typeof(site)
            site_kind = nameof(site_type_obj)
            site_type = string(site_kind)
            reason = ""
            detail = ""
            if site_kind === :AllocationSite
                alloc_t = site.type
                reason = "allocation of $alloc_t"
                detail = "static allocation site of $alloc_t"
            elseif site_kind === :DynamicDispatch
                target = isnothing(site.fname) ? "unknown" : string(site.fname)
                reason = "dynamic dispatch to $target"
                detail = "dynamic dispatch to $target"
            elseif site_kind === :AllocatingRuntimeCall
                call_name = site.name
                reason = "allocating runtime call to $call_name"
                detail = "allocating runtime call to $call_name"
            else
                throw(ArgumentError("$tag: unexpected AllocCheck result type $site_type_obj"))
            end
            backtrace = site.backtrace
            chosen = nothing
            for frame in backtrace
                frame_raw = string(frame.file)
                isabspath(frame_raw) || continue
                frame_norm = normpath(frame_raw)
                frame_rel = relpath(frame_norm, root_norm)
                if frame_rel != ".." && !startswith(frame_rel, "../")
                    chosen = frame
                    break
                end
            end
            if isnothing(chosen) && !isempty(backtrace)
                chosen = first(backtrace)
            end
            file_sym = isnothing(chosen) ? method.file : chosen.file
            line = isnothing(chosen) ? Int(method.line) : Int(chosen.line)
            site_mod = method.module
            if !isnothing(chosen)
                linfo = chosen.linfo
                if !isnothing(linfo) && hasproperty(linfo, :def)
                    def = getproperty(linfo, :def)
                    if def isa Method
                        site_mod = def.module
                    end
                end
            end
            extra_evidence = Pair{Symbol,String}[
                :reason => reason,
                :site_type => site_type,
            ]
            push!(sites_out, (entry_index, site_mod, file_sym, line, detail, extra_evidence))
        end
    end
    sites_out
end

end # module ArchCheckAllocCheckExt
