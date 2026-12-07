# Untyped nospecialize calls: calling an unspecialized parameter with no asserted type returns Any

"""Configured through `gate(...; checks)`. A call or broadcast whose callee is a method's own `@nospecialize` parameter and whose value the code reads with no asserted type. Calling an unspecialized callable parameter infers as Any, so everything built from the value dispatches at run time. The call as the operand of a type assertion (`f(x)::T`) or as the element of a typed comprehension (`T[f(x) for x in xs]`) names its type and is no finding, and a discarded call whose value goes unread is none. `allowed` lists the (repo-relative path, definition name) pairs allowed to read an untyped call on purpose; a pair with no such call is a stale allowance, an error as `CallerAllowlist`'s is"""
struct UntypedNospecializeCalls{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, definition name) pairs allowed to read an untyped call on purpose
end

function UntypedNospecializeCalls(; allowed = ())
    pairs = definition_pairs(allowed)
    UntypedNospecializeCalls(pairs)
end

kinds(::UntypedNospecializeCalls) = (:untyped_nospecialize_call => :advisory, :stale_allowance => :error)

# One compiled run for every allowlist length
function run(@nospecialize(check::UntypedNospecializeCalls), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    check_untyped_nospecialize(ctx.index, ctx.root, ctx.defined, ctx.recorded, allowed)
end

function calls_unspecialized(file::FileNode, node, arguments_by_file::IdDict{FileNode,Base.IdSet{JS.SyntaxNode}},
                             unspecialized::Set{Tuple{String,Int,Symbol}})
    arguments = get(arguments_by_file, file, nothing)
    isnothing(arguments) && return false
    kind = JS.kind(node)
    is_call = kind == K"call" || kind == K"dotcall"
    is_call || return false
    is_operator_call(node) && return false
    head = first(child_nodes(node))
    found = method_argument_site(file, head, arguments)
    isnothing(found) && return false
    is_generated_form(found.form) && return false
    found.site in unspecialized
end

function check_untyped_nospecialize(index::SourceIndex, root::Module, defined, recorded::RecordedPaths,
                                    allowed::Vector{Tuple{String,Symbol}})
    unspecialized = unspecialized_arguments(defined, recorded)
    stale_text(name) = string(name) * " is allowed to call an unspecialized parameter untyped and makes none"
    if isempty(unspecialized)
        return filter_allowed_definitions(index, root, Finding[], allowed, stale_text)
    end
    covered_files = Set{String}(first(site) for site in unspecialized)
    arguments_by_file = IdDict{FileNode,Base.IdSet{JS.SyntaxNode}}()
    for file in index.files
        file.path in covered_files || continue
        arguments_by_file[file] = argument_identifiers(file.scan)
    end
    detail = "calls an unspecialized parameter with no asserted type, so the value stays Any"
    predicate = (file::FileNode, _home::Module, node) -> calls_unspecialized(file, node, arguments_by_file, unspecialized)
    found = check_untyped_calls(index, root, predicate, :untyped_nospecialize_call, detail)
    filter_allowed_definitions(index, root, found, allowed, stale_text)
end
