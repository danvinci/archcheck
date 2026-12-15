# Dynamic named tuples: an unparameterized `NamedTuple(itr)` call builds an abstract `NamedTuple` at run time

"""Configured through `gate(...; checks)`. A one-argument unparameterized call `NamedTuple(itr)` whose callee resolves to `Base.NamedTuple` in the module the code sits in and whose value is read with no asserted type: Julia infers `NamedTuple(itr)` as the abstract `NamedTuple`, so downstream field reads dispatch at run time. `NamedTuple()`, `NamedTuple{names}(values)`, `NamedTuple((; ...))`, a call wrapped in a type assertion (`NamedTuple(itr)::T`), and a discarded call are no finding. `allowed` lists the (repo-relative path, definition name) pairs allowed to build a dynamic `NamedTuple` on purpose; a pair with no such call is a stale allowance, an error as `CallerAllowlist`'s is"""
struct DynamicNamedTuples{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, definition name) pairs allowed to build a dynamic NamedTuple on purpose
end

function DynamicNamedTuples(; allowed = ())
    pairs = definition_pairs(allowed)
    DynamicNamedTuples(pairs)
end

kinds(::DynamicNamedTuples) = (:dynamic_named_tuple => :advisory, :stale_allowance => :error)

function is_dynamic_named_tuple(file::FileNode, home::Module, node)
    called_global(file.scan, home, node) === NamedTuple || return false
    arguments = positional_arguments(node)
    length(arguments) == 1 || return false
    argument = unwrapped_value(only(arguments))
    !is_named_tuple(argument)
end

# One compiled run for every allowlist length
function run(@nospecialize(check::DynamicNamedTuples), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    detail = "builds a NamedTuple without static field names or an asserted type, so the value stays abstract"
    found = check_untyped_calls(ctx.index, ctx.root, is_dynamic_named_tuple, :dynamic_named_tuple, detail)
    stale_text(name) = string(name) * " is allowed to build a dynamic NamedTuple and makes no such call"
    filter_allowed_definitions(ctx.index, ctx.root, found, allowed, stale_text)
end
