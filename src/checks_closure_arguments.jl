# Closure arguments: a closure passed to a tag-sensitive callee compiles fresh per site

"""Configured through `gate(...; checks)` with a tuple of callees whose callable arguments should be named top-level functions, callable structs or forwarded parameters instead of inline or local closures, as with ForwardDiff entry points where each closure introduces a distinct tag type. A call or broadcast that resolves to one of `callees` in the module the code sits in is a finding when a positional argument is a `do` block, an anonymous function (`->` or `function (...)`, including inside `let` or `begin` blocks), a local function definition, or a local variable assigned a closure. `allowed` lists the (repo-relative path, definition name) pairs allowed to pass a closure on purpose; a pair with no such call is a stale allowance, an error as `CallerAllowlist`'s is"""
struct ClosureArguments{C<:Tuple,A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    callees::C   # target callees whose positional arguments should not be inline or local closures
    allowed::A   # (repo-relative path, definition name) pairs allowed to pass a closure on purpose
end

function ClosureArguments(@nospecialize(callees::Tuple);
                          allowed = ())
    isempty(callees) && throw(ArgumentError("ClosureArguments needs one or more callees"))
    any(isnothing, callees) && throw(ArgumentError("ClosureArguments callees must not include nothing"))
    pairs = definition_pairs(allowed)
    ClosureArguments(callees, pairs)
end

kinds(::ClosureArguments) = (:closure_argument => :advisory, :stale_allowance => :error)

# One compiled run for every callee tuple and allowlist length
function run(@nospecialize(check::ClosureArguments), ctx)
    targets = collect(Any, check.callees)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    check_closure_arguments(ctx.index, ctx.root, targets, allowed)
end

const CLOSURE_KINDS = (K"do", K"->", K"function")

# Local bindings proven to hold a closure: nested functions and locals assigned an anonymous function
function closure_bindings(file::FileNode)
    found = Base.IdSet{JS.SyntaxNode}()
    for binding in file.scan.bindings
        binding.kind === :function && push!(found, binding.node)
    end
    for node in walk_nodes(file.tree)
        if is_method_form(node)
            parts = call_parts(first(child_nodes(node)))
            isnothing(parts) && continue
            binding = local_binding(file.scan, parts.head)
            isnothing(binding) || push!(found, binding)
            continue
        end
        JS.kind(node) == K"=" || continue
        children = child_nodes(node)
        child_count(children) >= 2 || continue
        rhs_kind = JS.kind(unwrapped_value(children[2]))
        rhs_kind in CLOSURE_KINDS || continue
        lhs = children[1]
        if JS.kind(lhs) == K"::"
            lhs_parts = child_nodes(lhs)
            if child_count(lhs_parts) >= 1
                lhs = lhs_parts[1]
            end
        end
        binding = local_binding(file.scan, lhs)
        isnothing(binding) || push!(found, binding)
    end
    found
end

function check_closure_arguments(index::SourceIndex, root::Module, targets::Vector{Any},
                                 allowed::Vector{Tuple{String,Symbol}})
    findings = Finding[]
    detail = "passes a closure to a tag-sensitive callee, so each site compiles its own specialization"
    for file in index.files
        home = loaded_module(root, file.mod)
        isnothing(home) && continue
        closures = nothing
        for node in walk_nodes(file.tree)
            callee = called_global(file.scan, home, node)
            isnothing(callee) && continue
            any(target -> target === callee, targets) || continue
            is_quoted(node) && continue
            arguments = positional_arguments(node)
            isempty(arguments) && continue
            is_flagged = false
            for argument in arguments
                arg_kind = JS.kind(unwrapped_value(argument))
                if arg_kind in CLOSURE_KINDS
                    is_flagged = true
                    break
                end
            end
            if !is_flagged
                if isnothing(closures)
                    closures = closure_bindings(file)
                end
                for argument in arguments
                    binding = local_binding(file.scan, unwrapped_value(argument))
                    if !isnothing(binding) && binding in closures
                        is_flagged = true
                        break
                    end
                end
            end
            is_flagged || continue
            form = enclosing_form(node)
            owner = owner_name(form, "")
            line = source_line(node)
            text = JS.sourcetext(node)
            evidence = [:call => collapse_source(text)]
            finding = Finding(file.mod, :closure_argument, file.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    stale_text(name) = string(name) * " is allowed to pass a closure and makes no such call"
    filter_allowed_definitions(index, root, findings, allowed, stale_text)
end
