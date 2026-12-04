# Pairwise concatenation: `reduce(vcat/hcat, xs; init = ...)` and `foldl`/`foldr` over `vcat`/`hcat` copy pairwise

"""Runs in `CHECKS`. A `reduce(vcat, xs; init = ...)` or `reduce(hcat, xs; init = ...)` call, or `foldl`/`foldr` over `vcat` or `hcat`, as resolved in the module the code sits in: adding `init` to `reduce` or calling `foldl`/`foldr` leaves Base's single-allocation concatenation for a pairwise fold"""
struct PairwiseConcat <: Check end

kinds(::PairwiseConcat) = (:pairwise_concat => :advisory,)

run(::PairwiseConcat, ctx) = check_pairwise_concat(ctx.index, ctx.root)

const CONCAT_OPS = (vcat, hcat)
const FOLD_FUNCS = (foldl, foldr)

function has_init_keyword(call::JS.SyntaxNode)
    children = child_nodes(call)
    isnothing(children) && return false
    for index in 2:length(children)
        child = children[index]
        kind = JS.kind(child)
        if kind == K"parameters"
            params = child_nodes(child)
            isnothing(params) && continue
            for param in params
                keyword_name(param) === :init && return true
            end
        elseif kind == K"="
            keyword_name(child) === :init && return true
        end
    end
    false
end

function is_pairwise_concat(scan::FileScan, home::Module, node::JS.SyntaxNode)
    JS.kind(node) == K"call" || return false
    is_operator_call(node) && return false
    children = child_nodes(node)
    child_count(children) >= 3 || return false
    callee = global_value(scan, home, first(children))
    is_fold = any(fn -> fn === callee, FOLD_FUNCS)
    is_reduce = callee === reduce
    (is_fold || is_reduce) || return false
    arguments = positional_arguments(node)
    isempty(arguments) && return false
    op = global_value(scan, home, first(arguments))
    any(fn -> fn === op, CONCAT_OPS) || return false
    is_fold && return true
    has_init_keyword(node)
end

function check_pairwise_concat(index::SourceIndex, root::Module)
    findings = Finding[]
    for file in index.files
        home = loaded_module(root, file.mod)
        isnothing(home) && continue
        for node in walk_nodes(file.tree)
            is_pairwise_concat(file.scan, home, node) || continue
            is_quoted(node) && continue
            form = enclosing_form(node)
            owner = owner_name(form, "")
            line = source_line(node)
            text = JS.sourcetext(node)
            evidence = [:call => collapse_source(text)]
            detail = "concatenates pairwise instead of single-allocation reduce(vcat/hcat, ...)"
            finding = Finding(file.mod, :pairwise_concat, file.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    findings
end
