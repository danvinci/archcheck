# Optional weakdep-backed checks; their implementations live in ext/ and load on demand

const ExtSite = Tuple{Int,Union{Nothing,Module},Symbol,Int,String,Vector{Pair{Symbol,String}}}

function ext_entries(@nospecialize(entries), check_name::Symbol)
    converted = OptEntry[]
    for item in entries
        if item isa OptEntry
            push!(converted, item)
            continue
        end
        is_pair = item isa Tuple && length(item) == 2
        is_pair || throw(ArgumentError(
            "$check_name entries must be OptEntry or (f, argtypes::DataType) pairs, got $item"))
        callee, argtypes = item
        is_tuple_type = argtypes isa DataType && argtypes <: Tuple
        is_tuple_type || throw(ArgumentError(
            "$check_name entry argtypes must be a Tuple DataType, got $argtypes"))
        push!(converted, OptEntry(callee, argtypes))
    end
    converted
end

function ext_plain_entries(@nospecialize(entries))
    plain = Tuple{Any,Any}[]
    for entry in entries
        pair = (entry.f, entry.argtypes)
        push!(plain, pair)
    end
    plain
end

function ext_findings(
    call_port::F,
    ext_name::Symbol,
    missing_msg::String,
    kind::Symbol,
    @nospecialize(entries),
    ctx,
) where {F}
    ext = Base.get_extension(@__MODULE__, ext_name)
    isnothing(ext) && throw(ArgumentError(missing_msg))
    entries_plain = ext_plain_entries(entries)
    sites = call_port(entries_plain)::Vector{ExtSite}
    findings = Finding[]
    for (entry_index, site_mod, file_sym, line, detail, extra_evidence) in sites
        entry = entries[entry_index]
        is_own = !isnothing(site_mod) && encloses(ctx.root, site_mod)
        mod = is_own ? module_key(site_mod) : module_key(ctx.root)
        file = site_path(ctx.recorded, file_sym)
        evidence = Pair{Symbol,String}[:entry => entry.symbol]
        append!(evidence, extra_evidence)
        push!(findings, Finding(mod, kind, file, entry.symbol, line, detail, evidence))
    end
    findings
end

"""Configured through `gate(...; checks)` with a corpus of concrete calls; requires `AllocCheck` to be loaded. Flags each static allocation site, dynamic dispatch, or allocating runtime call reported by `AllocCheck.check_allocs`"""
struct ZeroAllocs{E} <: Check
    entries::Vector{E}   # corpus calls, each one specialization
    ignore_throw::Bool   # whether throw-only and catch-only paths are ignored
end

function ZeroAllocs(
    @nospecialize(entries);
    ignore_throw::Bool = true,
)
    converted = ext_entries(entries, :ZeroAllocs)
    ZeroAllocs(converted, ignore_throw)
end

function ZeroAllocs(;
    ignore_throw::Bool = true,
)
    ZeroAllocs(OptEntry[]; ignore_throw)
end

kinds(::ZeroAllocs) = (:allocating_call => :advisory,)

"""Port function implemented by `ArchCheckAllocCheckExt` to run `AllocCheck.check_allocs` over plain `(f, argtypes)` entries and return raw site tuples"""
function run_zero_allocs end

function run(@nospecialize(check::ZeroAllocs), ctx)
    ext_findings(:ArchCheckAllocCheckExt,
                 "ZeroAllocs requires AllocCheck to be loaded (run `using AllocCheck`)",
                 :allocating_call, check.entries, ctx) do entries_plain
        run_zero_allocs(Val(:ArchCheckAllocCheckExt), entries_plain, check.ignore_throw, ctx.index.repo)
    end
end

const JET_CALL_MODES = (:basic, :sound, :typo)

"""Configured through `gate(...; checks)` with a corpus of concrete calls; requires `JET` to be loaded. Flags each inference error reported by `JET.report_call` under `mode` (`:basic`, `:sound`, or `:typo`) and `target_modules` (defaulting to the checked package module)"""
struct JETCalls{E} <: Check
    entries::Vector{E}                             # corpus calls, each one specialization
    mode::Symbol                                   # JET analyzer mode: :basic, :sound, or :typo
    target_modules::Union{Nothing,Vector{Module}}  # module filter passed to JET; nothing scopes to the package

    function JETCalls{E}(
        entries::Vector{E},
        mode::Symbol,
        target_modules::Union{Nothing,Vector{Module}},
    ) where {E}
        mode in JET_CALL_MODES || throw(ArgumentError(
            "JETCalls mode must be one of :basic, :sound, or :typo, got $mode"))
        copied_modules = isnothing(target_modules) ? nothing : copy(target_modules)
        new{E}(entries, mode, copied_modules)
    end
end

function JETCalls(
    entries::Vector{E},
    mode::Symbol,
    target_modules::Union{Nothing,Vector{Module}},
) where {E}
    JETCalls{E}(entries, mode, target_modules)
end

function JETCalls(
    @nospecialize(entries);
    mode::Symbol = :basic,
    target_modules::Union{Nothing,Vector{Module}} = nothing,
)
    converted = ext_entries(entries, :JETCalls)
    JETCalls(converted, mode, target_modules)
end

function JETCalls(;
    mode::Symbol = :basic,
    target_modules::Union{Nothing,Vector{Module}} = nothing,
)
    JETCalls(OptEntry[]; mode, target_modules)
end

kinds(::JETCalls) = (:jet_call_error => :advisory,)

"""Port function implemented by `ArchCheckJETExt` to run `JET.report_call` over plain `(f, argtypes)` entries and return raw site tuples"""
function run_jet_calls end

function run(@nospecialize(check::JETCalls), ctx)
    ext_findings(:ArchCheckJETExt,
                 "JETCalls requires JET to be loaded (run `using JET`)",
                 :jet_call_error, check.entries, ctx) do entries_plain
        run_jet_calls(Val(:ArchCheckJETExt), entries_plain, check.mode, check.target_modules, ctx.root)
    end
end
