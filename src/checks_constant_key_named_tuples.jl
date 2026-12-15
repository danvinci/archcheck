# Constant-key named tuple comprehensions: a comprehension producing a constant key into `NamedTuple(...)`

"""Runs in `CHECKS`. A `NamedTuple(...)` call over a comprehension or generator whose pair key is a constant literal (`:sym => ...`, `Pair(:sym, ...)`, `Symbol("...") => ...`, or a constant `Symbol` global): an iteration of length greater than one collides on the key, so the comprehension encodes a hidden conditional over a 0-or-1-element collection or a duplicate-key bug"""
struct ConstantKeyNamedTuples <: Check end

kinds(::ConstantKeyNamedTuples) = (:constant_key_named_tuple => :advisory,)

# Source label of a constant key in a `NamedTuple(comp_or_gen)` call; nothing when the key may vary across iterations
function constant_key_in_named_tuple(scan::FileScan, home::Module, node)
    called_global(scan, home, node) === NamedTuple || return nothing
    arguments = positional_arguments(node)
    length(arguments) == 1 || return nothing
    current = unwrapped_value(only(arguments))
    is_generated_sequence(current) || return nothing
    seq_kind = JS.kind(current)
    seq_parts = child_nodes(current)
    if seq_kind == K"typed_comprehension"
        child_count(seq_parts) >= 2 || return nothing
        current = last(seq_parts)
    elseif seq_kind == K"comprehension"
        child_count(seq_parts) >= 1 || return nothing
        current = first(seq_parts)
    end
    while JS.kind(current) == K"generator"   # bounded: strictly descends the finite AST
        gen_parts = child_nodes(current)
        child_count(gen_parts) >= 1 || break
        current = first(gen_parts)
    end
    for tail in value_tails!(JS.SyntaxNode[], current)
        JS.kind(tail) == K"call" || continue
        tail_parts = child_nodes(tail)
        key_node = nothing
        is_pair_op = JS.is_infix_op_call(tail) && child_count(tail_parts) == 3
        if is_pair_op && node_symbol(tail_parts[2]) === :(=>)
            key_node = tail_parts[1]
        elseif !is_operator_call(tail) && child_count(tail_parts) >= 3
            head = curly_head(first(tail_parts))
            if global_value(scan, home, head) === Pair
                pair_args = positional_arguments(tail)
                length(pair_args) == 2 && (key_node = first(pair_args))
            end
        end
        isnothing(key_node) && continue
        unwrapped = unwrapped_value(key_node)
        key_kind = JS.kind(unwrapped)
        if key_kind == K"quote"
            quoted_parts = child_nodes(unwrapped)
            if child_count(quoted_parts) == 1
                sym = node_symbol(only(quoted_parts))
                isnothing(sym) || return string(":", sym)
            end
        elseif key_kind == K"call" && called_global(scan, home, unwrapped) === Symbol
            sym_args = positional_arguments(unwrapped)
            is_static = !isempty(sym_args)
            for arg in sym_args
                arg_kind = JS.kind(arg)
                if arg_kind == K"string"
                    is_static = !isnothing(static_string(arg))
                elseif arg_kind == K"quote"
                    arg_parts = child_nodes(arg)
                    quoted_sym = child_count(arg_parts) == 1 ? node_symbol(first(arg_parts)) : nothing
                    is_static = !isnothing(quoted_sym)
                else
                    is_static = arg_kind == K"String" || arg_kind == K"Char" || arg_kind == K"Integer"
                end
                is_static || break
            end
            is_static && return collapse_source(JS.sourcetext(unwrapped))
        else
            path = dotted_names(unwrapped)
            if !isnothing(path)
                root_ident = path_root(unwrapped)
                if isnothing(local_binding(scan, root_ident))
                    value = constant_value(home, path)
                    value isa Symbol && return collapse_source(JS.sourcetext(unwrapped))
                end
            end
        end
    end
    nothing
end

function run(::ConstantKeyNamedTuples, ctx)
    findings = Finding[]
    detail = "builds a NamedTuple from a comprehension with a constant key"
    for file in ctx.index.files
        home = loaded_module(ctx.root, file.mod)
        isnothing(home) && continue
        for node in walk_nodes(file.tree)
            key = constant_key_in_named_tuple(file.scan, home, node)
            isnothing(key) && continue
            is_quoted(node) && continue
            form = enclosing_form(node)
            owner = owner_name(form, "")
            line = source_line(node)
            text = JS.sourcetext(node)
            evidence = Pair{Symbol,String}[:key => key, :call => collapse_source(text)]
            finding = Finding(file.mod, :constant_key_named_tuple, file.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    findings
end
