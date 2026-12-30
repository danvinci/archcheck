# Same fields: two or more structs of the package with the same field names, at least two, in any order and of any type

"""Configured through `gate(...; checks)`. Structs of the package with the same two or more field names are one finding, whatever their order and types. `allowed` lists the groups kept apart on purpose, each a collection of struct types; one that matches no such group is a stale allowance, an error as `CallerAllowlist`'s is"""
struct SameFields <: Check
    allowed::Vector{Set{Core.TypeName}}   # groups of structs kept apart on purpose
end

function SameFields(; @nospecialize(allowed = ()))
    groups = Set{Core.TypeName}[]
    for listed in allowed
        group = Set{Core.TypeName}()
        for item in listed
            body = declared_datatype(item)
            is_struct = !isnothing(body) && isstructtype(body) && !isabstracttype(body)
            is_struct || throw(ArgumentError("SameFields allows $item, which names no concrete struct"))
            push!(group, body.name)
        end
        length(group) >= 2 || throw(ArgumentError("SameFields needs two or more structs in a group, got $listed"))
        push!(groups, group)
    end
    SameFields(groups)
end

kinds(::SameFields) = (:same_fields => :advisory, :stale_allowance => :error)

# The structs under each set of field names two or more of them share
function same_field_groups(ctx)
    groups = Dict{Vector{Symbol},Set{Core.TypeName}}()
    for mod in package_modules(ctx), (_, body) in own_structs(mod)
        fieldcount(body) >= 2 || continue
        fields = collect(fieldnames(body))
        members = get!(Set{Core.TypeName}, groups, sort!(fields))
        push!(members, body.name)
    end
    filter!(entry -> length(last(entry)) >= 2, groups)
end

# A finding on a group, placed at the struct whose label sorts first
function group_finding(ctx, group::Set{Core.TypeName}, kind::Symbol, detail::String, fields::Vector{Symbol})
    placed = Pair{String,Core.TypeName}[]
    for item in group
        owner = module_key(item.module)
        label = item.module === ctx.root ? string(item.name) : "$owner.$(item.name)"
        push!(placed, label => item)
    end
    sort!(placed; by = first)
    labels = first.(placed)
    head = last(first(placed))
    owner = module_key(head.module)
    file, line = site_of(ctx.sites, owner, head.name, ("", 0))
    evidence = Pair{Symbol,String}[:types => join(labels, " ")]
    isempty(fields) || push!(evidence, :fields => join(fields, " "))
    Finding(owner, kind, file, join(labels, ","), line, detail, evidence)
end

function run(check::SameFields, ctx)
    groups = same_field_groups(ctx)
    findings = Finding[]
    for (fields, group) in groups
        group in check.allowed && continue
        push!(findings, group_finding(ctx, group, :same_fields, "structs share the same field names", fields))
    end
    shared = Set(values(groups))
    for group in check.allowed
        group in shared && continue
        push!(findings, group_finding(ctx, group, :stale_allowance, "no such group shares its field names", Symbol[]))
    end
    sort!(findings; by = finding -> (finding.kind, finding.symbol))
end
