# Undefined globals: a GlobalRef read in a loaded method's lowered code that its own package module does not define

"""Runs in `CHECKS`. A `GlobalRef` read in a loaded method's lowered code whose module is one of the package's modules and where `isdefined` rejects the name; assignment targets, `@isdefined`-guarded reads and lowering's generated names are skipped"""
struct UndefinedGlobals <: Check end

kinds(::UndefinedGlobals) = (:undefined_global => :advisory,)

function run(::UndefinedGlobals, ctx)
    modules = Set{Module}(package_modules(ctx))
    check_undefined_globals(ctx.defined, modules; recorded = ctx.recorded)
end

const SKIPPED_GLOBAL_HEADS = (:isdefined, :globaldecl, :const, :meta, :boundscheck)

# Records any `@isdefined` global check in a lowered statement so a guarded read in the same method stays quiet
function note_defined_guard!(guarded::Set{Tuple{Module,Symbol}}, expr::Expr)
    head = expr.head
    args = expr.args
    if head === :(=) && length(args) == 2
        note_defined_guard!(guarded, args[2])
        return nothing
    end
    head === :call || return nothing
    length(args) == 3 || return nothing
    callee = args[1]
    is_guard = callee isa GlobalRef && callee.mod === Core && callee.name === :isdefinedglobal
    is_guard || return nothing
    target = args[2]
    target isa Module || return nothing
    quoted = args[3]
    quoted isa QuoteNode || return nothing
    name = quoted.value
    name isa Symbol || return nothing
    push!(guarded, (target, name))
    nothing
end

note_defined_guard!(_guarded::Set{Tuple{Module,Symbol}}, @nospecialize(::Any)) = nothing

function collect_global_refs!(out::Vector{GlobalRef}, ref::GlobalRef)
    push!(out, ref)
    nothing
end

function collect_global_refs!(out::Vector{GlobalRef}, node::Core.ReturnNode)
    isdefined(node, :val) && collect_global_refs!(out, node.val)
    nothing
end

function collect_global_refs!(out::Vector{GlobalRef}, node::Core.GotoIfNot)
    collect_global_refs!(out, node.cond)
    nothing
end

function collect_global_refs!(out::Vector{GlobalRef}, expr::Expr)
    head = expr.head
    head in SKIPPED_GLOBAL_HEADS && return nothing
    args = expr.args
    isempty(args) && return nothing
    target = first(args)
    is_global_assign = head === :(=) && target isa GlobalRef
    start = is_global_assign ? 2 : 1
    for index in start:length(args)
        collect_global_refs!(out, args[index])
    end
    nothing
end

collect_global_refs!(_out::Vector{GlobalRef}, @nospecialize(::Any)) = nothing

function method_lowered(method::Method)
    isdefined(method, :source) || return nothing
    lowered = Base.uncompressed_ast(method)
    lowered isa Core.CodeInfo ? lowered : nothing
end

function collect_method_refs!(refs::Vector{GlobalRef}, guarded::Set{Tuple{Module,Symbol}}, code::Vector{Any})
    empty!(refs)
    empty!(guarded)
    for stmt in code
        note_defined_guard!(guarded, stmt)
        collect_global_refs!(refs, stmt)
    end
    refs
end

function check_undefined_globals(defined::Vector{Method}, modules::Set{Module}; recorded::RecordedPaths)
    findings = Finding[]
    seen = Set{Tuple{String,Int,String,Symbol}}()
    written_for = generated_methods(defined)
    refs = GlobalRef[]
    guarded = Set{Tuple{Module,Symbol}}()
    for method in defined
        lowered = method_lowered(method)
        isnothing(lowered) && continue
        collect_method_refs!(refs, guarded, lowered.code)
        for ref in refs
            ref.mod in modules || continue
            is_generated_name(ref.name) && continue
            (ref.mod, ref.name) in guarded && continue
            isdefined(ref.mod, ref.name) && continue
            written, _ = written_body(method, written_for)
            file, line = method_site(written, recorded)
            symbol = written_name(written.name)
            key = (file, line, symbol, ref.name)
            key in seen && continue
            push!(seen, key)
            owner = module_key(ref.mod)
            detail = "lowered method reads a GlobalRef undefined in its owning module"
            evidence = Pair{Symbol,String}[:name => string(ref.name)]
            finding = Finding(owner, :undefined_global, file, symbol, line, detail, evidence)
            push!(findings, finding)
        end
    end
    findings
end
