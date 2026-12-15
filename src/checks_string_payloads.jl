# String payloads: a `Dict{String,V}` with a non-String value type carries an untyped record

"""Configured through `gate(...; checks)`, with `dirs` naming directories beyond src/ to read, relative to the package root as entry dirs are. A `Dict{String,V}` type with a value type other than `String` carries a record without a type; `Dict{String,String}` stays allowed as a string-to-string config map"""
struct StringPayloads <: Check
    dirs::Vector{String}   # directories beyond src/ whose files the rule reads, relative to the package root
end
StringPayloads(; dirs::Vector{String} = String[]) = StringPayloads(dirs)

kinds(::StringPayloads) = (:string_payload => :advisory,)

# The bare or final dotted identifier of a type name, `Dict` in `Dict` and in `Base.Dict`
function type_tail_symbol(node::JS.SyntaxNode)
    direct = node_symbol(node)
    isnothing(direct) || return direct
    JS.kind(node) == K"." || return nothing
    parts = child_nodes(node)
    child_count(parts) == 2 || return nothing
    node_symbol(parts[2])
end

function run(check::StringPayloads, ctx)
    findings = Finding[]
    detail = "writes Dict{String,V} with a non-String value type"
    for root in checked_roots(ctx.index, check.dirs)
        for node in walk_nodes(root.tree)
            JS.kind(node) == K"curly" || continue
            parts = child_nodes(node)
            child_count(parts) == 3 || continue
            type_tail_symbol(parts[1]) === :Dict || continue
            type_tail_symbol(parts[2]) === :String || continue
            type_tail_symbol(parts[3]) === :String && continue
            form = enclosing_form(node)
            owner = owner_name(form, "")
            line = source_line(node)
            text = JS.sourcetext(node)
            evidence = Pair{Symbol,String}[:type => collapse_source(text)]
            finding = Finding(root.mod, :string_payload, root.path, owner, line, detail, evidence)
            push!(findings, finding)
        end
    end
    findings
end
