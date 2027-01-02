# Split records: array arguments a method grows together hold one record's parts, matched by position alone

"""Runs in `CHECKS`. A method grows two or more of its array arguments together: its lowered code calls the same Base functions on each, in the same order and the same basic blocks, passing as many values every time. Their entries match by position and no type holds them together. Growth through an alias, a splat or another function stays unseen, and an argument whose declared type is no array, such as a `Set`, is left out"""
struct SplitRecords <: Check end

kinds(::SplitRecords) = (:split_record => :advisory,)

run(::SplitRecords, ctx) = check_split_records(ctx.defined, ctx.recorded)

const GROWTH_FUNCS = (push!, pushfirst!, append!, prepend!, insert!)

struct GrowthStep
    block::Int       # the basic block of lowered code holding the call
    grower::Symbol   # the Base function called
    values::Int      # how many values the call passes after the array
end

# The argument slot an operand reads, by itself or through the statement that loaded it; nothing for any other operand
function argument_slot(method::Method, code::Vector{Any}, @nospecialize(operand))
    source = operand isa Core.SSAValue ? code[operand.id] : operand
    source isa Core.SlotNumber || return nothing
    2 <= source.id <= Int(method.nargs) ? source.id : nothing
end

# The steps that grow each argument slot, in the order the code holds them
function growth_steps(method::Method, code::Vector{Any})
    steps = [GrowthStep[] for _ in 1:Int(method.nargs)]
    cfg = basic_blocks(code)
    for (position, statement) in enumerate(code)
        call = call_expression(statement)
        isnothing(call) && continue
        length(call.args) >= 3 || continue
        grower = lowered_constant(code, first(call.args), 0)
        any(growth -> growth === grower, GROWTH_FUNCS) || continue
        slot = argument_slot(method, code, call.args[2])
        isnothing(slot) && continue
        block = statement_block(cfg, position)
        step = GrowthStep(block, nameof(grower), length(call.args) - 2)
        push!(steps[slot], step)
    end
    steps
end

function is_array_slot(method::Method, slot::Int)
    declared = position_type(method, slot - 1)
    is_vararg_type(declared) && return false
    typeintersect(declared, AbstractVector) !== Union{}
end

function check_split_records(defined::Vector{Method}, recorded::RecordedPaths)
    findings = Finding[]
    detail = "the method grows these arguments together"
    for method in defined
        lowered = lowered_code(method)
        isnothing(lowered) && continue
        steps = growth_steps(method, lowered.code)
        grown = findall(!isempty, steps)
        filter!(slot -> is_array_slot(method, slot), grown)
        for slot in grown
            together = filter(other -> steps[other] == steps[slot], grown)
            length(together) >= 2 && first(together) == slot || continue
            names = argument_names(method)[together]
            file, line = method_site(method, recorded)
            symbol = string(written_name(method.name), ":", first(names))
            step_count = length(steps[slot])
            evidence = [:arguments => join(names, ", "), :steps => string(step_count)]
            owner = module_key(method.module)
            finding = Finding(owner, :split_record, file, symbol, line, detail, evidence)
            push!(findings, finding)
        end
    end
    # One definition run in a loop of `@eval` makes many methods at one site
    unique!(fingerprint, findings)
end
