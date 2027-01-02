# Opt analysis: a corpus of concrete calls, each judged on Julia's own inference by the rules of JET's `report_opt`
# (JET src/analyzers/optanalyzer.jl)

# Runtime dispatch and boxed-capture counts for one judged method instance
struct OptCounts
    dispatches::Int                     # runtime dispatches in optimized code
    boxes::Int                          # boxed locals in unoptimized typed code
end

# Cached inference outcome for one method instance across entries in one run
struct CachedOptFrame
    called::Vector{Core.MethodInstance} # instances the frame's edges name
    counts::Union{Nothing,OptCounts}    # counts once judged; nothing while cached only for traversal
    returns_bottom::Bool                # inference proved the frame's return type is Union{}
    thrown::String                      # printed exception type when returns_bottom holds; empty otherwise
end

"""One concrete call in the opt-analysis corpus: a callable and its argument types as a `Tuple` type."""
struct OptEntry{F, A<:Tuple}
    f::F                                # the callable the corpus names: a function or a type
    argtypes::Type{A}                   # concrete argument types, one specialization
    symbol::String                      # Finding.symbol; includes the signature so Dual and Float64 stay distinct
end

function entry_symbol(@nospecialize(f), @nospecialize(argtypes::Type{<:Tuple}))
    args = join(("::" * type_text(p) for p in argtypes.parameters), ", ")
    "$(nameof(f))($args)"
end

function OptEntry(@nospecialize(f), @nospecialize(argtypes::Type{<:Tuple}))
    symbol = entry_symbol(f, argtypes)
    OptEntry{Core.Typeof(f),argtypes}(f, argtypes, symbol)
end

"""Configured through `gate(...; checks)` with a corpus of concrete calls. A call whose inferred code dispatches at runtime, boxes a captured local, or never returns (`:always_throws`) is a finding. An empty corpus reports nothing"""
struct OptAnalysis{E} <: Check
    entries::Vector{E}                  # corpus calls, each one specialization
end
OptAnalysis() = OptAnalysis(OptEntry[])

function entry_location(@nospecialize(entry::OptEntry), recorded::RecordedPaths)
    m = which(entry.f, entry.argtypes)
    mod = module_key(m.module)
    file, line = method_site(m, recorded)
    (mod = mod, file = file, line = line)
end

# Dispatch and box counts for one judged inference frame; a constant result counts neither
function judged_counts(frame, instance::Core.MethodInstance, interp)
    # The optimizer rewrites `frame.src` in place
    frame_boxes = count_boxes(frame.src)
    code = optimized_code(frame, interp)
    isnothing(code) && return OptCounts(0, 0)
    frame_dispatches = count_dispatches(code, instance)
    OptCounts(frame_dispatches, frame_boxes)
end

# Dispatch and box counts across reached frames, plus the root frame's bottom return outcome
function opt_counts(@nospecialize(entry::OptEntry), modules, interp,
                    cache::IdDict{Core.MethodInstance,CachedOptFrame})
    root = method_instance_at(entry.f, entry.argtypes)
    pending = Core.MethodInstance[root]
    seen = Base.IdSet{Core.MethodInstance}()
    dispatches = 0
    boxes = 0
    while !isempty(pending)   # bounded: each instance is judged once, and inference reaches finitely many
        instance = pop!(pending)
        instance in seen && continue
        push!(seen, instance)
        judged = is_judged(instance, root, modules)
        cached = get(cache, instance, nothing)
        if isnothing(cached) || (judged && isnothing(cached.counts))
            frame = inference_frame(instance, interp)
            if isnothing(frame)
                cached = CachedOptFrame(Core.MethodInstance[], OptCounts(0, 0), false, "")
            else
                called = called_instances(frame)
                outcome = frame.result
                return_type = widened_lattice_type(outcome.result)
                returns_bottom = return_type === Union{}
                thrown_type = returns_bottom ? widened_lattice_type(outcome.exc_result) : nothing
                thrown = isnothing(thrown_type) ? "" : type_text(thrown_type)
                counts = judged ? judged_counts(frame, instance, interp) : nothing
                cached = CachedOptFrame(called, counts, returns_bottom, thrown)
            end
            cache[instance] = cached
        end
        append!(pending, cached.called)
        if judged
            counts = cached.counts::OptCounts
            boxes += counts.boxes
            dispatches += counts.dispatches
        end
    end
    root_cached = cache[root]
    (; dispatches, boxes, returns_bottom = root_cached.returns_bottom, thrown = root_cached.thrown)
end

# A frame of a package module whose instance is the one Julia compiles for its signature, or the entry's own
function is_judged(instance::Core.MethodInstance, root::Core.MethodInstance, modules)
    method = instance.def
    method isa Method && method.module in modules || return false
    instance === root || is_compileable_instance(instance)
end

function count_boxes(code::Core.CodeInfo)
    count(eachindex(code.code)) do position
        statement = code.code[position]
        statement isa Expr && statement.head === :(=) || return false
        is_box_type(code.ssavaluetypes[position])
    end
end

# A call left to dispatch on a callee no builtin; one inlining copied in is the inlined frame's to count
function count_dispatches(code::Core.CodeInfo, instance::Core.MethodInstance)
    sptypes = static_parameter_types(instance)
    count(eachindex(code.code)) do position
        statement = code.code[position]
        statement isa Expr && statement.head === :call || return false
        callee = widened_argument_type(code, sptypes, first(statement.args))
        is_builtin_type(callee) && return false
        isnothing(inlined_instance(code.debuginfo, position))
    end
end

function check_opt_entries(entries; recorded, modules)
    findings = Finding[]
    module_set = Set{Module}(modules)
    interp = inference_interpreter()
    cache = IdDict{Core.MethodInstance,CachedOptFrame}()
    for entry in entries
        result = opt_counts(entry, module_set, interp, cache)
        result.dispatches == 0 && result.boxes == 0 && !result.returns_bottom && continue
        mod, file, line = entry_location(entry, recorded)
        if result.dispatches > 0
            push!(findings, Finding(mod, :runtime_dispatch, file, entry.symbol, line,
                  "runtime dispatch in the inferred graph of this entry",
                  [:dispatches => string(result.dispatches)]))
        end
        if result.boxes > 0
            push!(findings, Finding(mod, :inferred_box, file, entry.symbol, line,
                  "a captured local is boxed in the inferred graph of this entry",
                  [:boxes => string(result.boxes)]))
        end
        if result.returns_bottom
            push!(findings, Finding(mod, :always_throws, file, entry.symbol, line,
                  "inference proves this entry never returns",
                  [:returns => "Union{}", :throws => result.thrown]))
        end
    end
    findings
end

run(check::OptAnalysis, ctx) = check_opt_entries(check.entries; recorded = ctx.recorded, modules = package_modules(ctx))

const OPT_KINDS = (:runtime_dispatch => :advisory, :inferred_box => :advisory, :always_throws => :advisory)

kinds(::OptAnalysis) = OPT_KINDS
