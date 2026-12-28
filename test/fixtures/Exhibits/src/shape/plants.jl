# Plants that sit in one file: each comment names the kind it exists to raise.

struct Tag
    n::Int   # marker the extension carries
end

# private_extension: a method on a function its owner leaves undeclared
function Low.extend_me(tag::Tag)
    tag.n
end

# foreign_field: a field read on a struct another module owns
function read_brick(brick::Low.Brick)
    brick.width
end

# foreign_field: a loop's element read, the element another module's abstract type
function read_blocks(blocks::Vector{Low.Block})
    total = 0
    for block in blocks
        total += block.width
    end
    total
end

# module_piracy: a method on a foreign function whose arguments this module does not own
function Base.identity(text::String, count::Int)
    count
end

# A value parameter, a Union, a Vararg and a Symbol, on a foreign function.
function Base.identity(cells::Vector{Int}, choice::Union{Int,String}, tail::Tuple{Vararg{Int}}, marker::Val{:arm})
    length(cells)
end

# storage_overload: one element type, two array storages
function store_copy(values::Vector{Int})
    length(values)
end

function store_copy(values::SubArray{Int,1})
    length(values)
end

# boxed_capture: a closure assigns a local it captured
function boxed_total(start::Int)
    total = start
    step = function ()
        total = total + 1
        total
    end
    step()
end

# runtime_dispatch: the callee is a value
function runtime_plant(callback, value::Int)
    callback(value)
end

# abstract_field: the field type leaves dispatch open
struct Loose
    value::Real   # magnitude stored without a concrete type
end

# A wrapper whose parameter keeps a free type variable for a later field read.
struct Hold{P}
    value::Int   # payload the read names
end

# abstract_field: a Union parameter, and a union-all over a free length
struct OpenBox{T}
    cells::Vector{T}              # element type is this struct's parameter
    slot::Ref{Union{T,Int}}       # Union parameter of a datatype
    rows::(Array{T,N} where N)    # union-all over a free length
    fixed::Tuple{Vararg{T,3}}     # vararg of fixed length
    held::Hold{Union{Tuple{Vararg{T,3}}, Array{T,N} where N}}  # free union, vararg and union-all
end

# open_assertion: the assertion names a parametric type without its parameters
function open_hold(value)
    value::Hold
end

function read_open(box::OpenBox)
    box.cells
    box.slot
    box.rows
    box.fixed
    box.held.value
    0
end

# type_branch: a runtime type test on the method's own parameter
function pick_type(value)
    if value isa Int
        value + 1
    else
        0
    end
end

# tuple_return: the body ends in a bare tuple
function triple(x::Int)
    (x, x + 1, x + 2)
end

# tuple_iteration: a flatten over a NamedTuple argument
function flat_parts(group::NamedTuple)
    Iterators.flatten(values(group))
end

# untyped_value: an empty literal builds its vector on Any
function open_list()
    []
end

# written_any: bare Any written outside a type bound
function open_any(x::Any)
    x
end

# string_payload: a Dict{String,V} with a non-String value type
function string_record()
    Dict{String,Int}()
end

# untyped_parse: a parse with no target type builds its value on Any
function read_report(text::String)
    JSON.parse(text)
end

# untyped_invokelatest: an invokelatest call read with no asserted type returns Any
function call_latest(value::Int)
    Base.invokelatest(identity, value)
end

# untyped_nospecialize_call: calling an unspecialized parameter with no asserted type returns Any
function call_unspecialized(@nospecialize(callback::Function), value::Int)
    callback(value)
end

# closure_argument: a closure passed to a tag-sensitive callee compiles fresh per site
tagged_eval(fn, value::Int) = fn(value)

function closure_tagged(value::Int)
    tagged_eval(x -> x + 1, value)
end

# closure_named_tuple: the record's type holds the closure's, so its reader compiles per closure
read_ops(ops) = ops.lay(1)

function closure_record(value::Int)
    read_ops((; lay = x -> x + value))
end

# union_tuple_signature: four slots of two types each admit sixteen combinations
function mixed_corners(corners::NTuple{4,Union{Int,Float64}})
    length(corners)
end

# specialization_budget: the workload calls this with seven argument types
function wide_echo(value)
    value
end

# generator_tuple: a Tuple whose length only the run knows
function counted_steps(n::Int)
    Tuple(step for step in 1:n)
end

# generator_return: the caller gets a generator to nest in its own
function lazy_steps(n::Int)
    (step for step in 1:n)
end

# named_tuple_crossing: the workload's file keeps this record
function make_record(x::Int)
    (; count = x)
end

# named_tuple_field: a concrete struct storing a NamedTuple field
struct RecordBox
    entry::@NamedTuple{count::Int}   # unnamed record stored in a struct field
end

# sentinel_return: a published function returning a literal sentinel
function sentinel_miss(x::Int)
    x > 0 && return x
    nothing
end

# constant_key_named_tuple: a comprehension with a constant literal key into NamedTuple
function constant_key_record(xs::Vector{Int})
    record = NamedTuple([:item => x for x in xs])::@NamedTuple{item::Int}
    record.item
end

# dynamic_named_tuple: an unparameterized NamedTuple(itr) call builds an abstract NamedTuple
function dynamic_record(pairs::Vector{Pair{Symbol,Int}})
    record = NamedTuple(pairs)
    length(record)
end

# reader_set: a concrete subtype with no method for the reader
abstract type Item end

struct PlainItem <: Item
    n::Int   # payload a reader would return
end

function read_item end
public read_item

# unlisted_caller: a def outside the allowed list calls the closed name
function guarded(x::Int)
    x + 1
end

function allowed_call(x::Int)
    guarded(x)
end

function stray_call(x::Int)
    guarded(x)
end

# file_sinkable: the only callee lives in one earlier file
function sink_home(x::Int)
    leaf_value(x)
end

# dead_code, unreached_method: nothing in src names this function
function never_called()
    1
end

# cartesian_break: break exits every iterator of the multi-variable for loop
function cartesian_stop(limit::Int)
    hit = 0
    for outer in 1:limit, inner in 1:limit
        if outer + inner > limit
            hit = outer
            break
        end
    end
    hit
end

# catch_block: try ... catch intercepts exceptions
function swallow_error(value::Int)
    try
        value + 1
    catch
        0
    end
end

# mutable_struct: concrete struct declared mutable
mutable struct MutableCounter
    count::Int   # mutable tally incremented outside the constructor
end

# mutable_global: non-const module binding
mutable_tally = 0

# direct_file_write: writes a filesystem path directly outside a staging wrapper
function direct_dump(path::String)
    isempty(path) && return 0
    write(path, "x")
end
