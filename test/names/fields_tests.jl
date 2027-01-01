# Field types stay closed, and a field read stays on a struct the caller's module may read.

const OPEN_FIELDS = load_package("OpenFields", """
abstract type Abs end
struct Closed
    xs::Vector{Float64}
    t::Type{Float64}
    u::Union{Float64,Nothing}
    rows::Vector{Vector{Any}}
    groups::Dict{Symbol,Vector{Any}}
end
struct Open
    xs::Vector
    any::Vector{Any}
    absv::AbstractVector
    absf::AbstractVector{Float64}
    d::Dict
    da::Dict{Int,Any}
    s::Set
    map::Type{<:Integer}
    r::Real
    spec::Abs
    maybe::Union{Abs,Nothing}
end
struct Param{T}
    x::T
    ys::Vector
    zs::Vector{T}
    r::Real
    ws::Vector{Pair{K,T} where K}
    maybe::Union{T,Nothing}
end
const Renamed = Open
const IntParam = Param{Int}
const VectorParam{T} = Param{Vector{T}}
const AnyParam = Param{Any}
""")

const OPEN_FIELD_NAMES = Set([
    "Open.xs", "Open.any", "Open.absv", "Open.absf", "Open.d", "Open.s", "Open.da",
    "Open.map", "Open.r", "Open.spec", "Open.maybe", "Param.ys", "Param.r", "Param.ws",
    "AnyParam.x", "AnyParam.zs", "AnyParam.maybe",
])

# An alias repeats its struct's open fields; only an instance opening a field the struct keeps closed adds one. A
# container's own element types decide, so a concrete element closes it whatever that element holds.
@testset "a field whose stored type leaves dispatch open is a finding, once, where it is written" begin
    ctx = case_context(OPEN_FIELDS)
    found = ArchCheck.run(AbstractFields(), ctx)
    symbols = Set(finding.symbol for finding in found)
    @test symbols == OPEN_FIELD_NAMES
    @test length(found) == length(OPEN_FIELD_NAMES)
    rows = evidence_rows(found, :declared)
    @test (:abstract_field, "Open.xs", "Array{T, 1} where T") in rows
    @test (:abstract_field, "AnyParam.zs", "Array{Any, 1}") in rows
    alias_lines = Set(finding.line for finding in found if startswith(finding.symbol, "AnyParam."))
    @test alias_lines == Set([34])
    @test all(finding -> finding.line > 0, found)
end

@testset "an allowed field is no finding, and an allowed field that is closed is a stale allowance" begin
    ctx = case_context(OPEN_FIELDS)
    path = "src/OpenFields.jl"
    check = AbstractFields(allowed = ((path, :Open, :spec), (path, :Closed, :xs)))
    found = ArchCheck.run(check, ctx)
    symbols = Set(finding.symbol for finding in found if finding.kind === :abstract_field)
    @test symbols == setdiff(OPEN_FIELD_NAMES, ["Open.spec"])
    stale = only(finding for finding in found if finding.kind === :stale_allowance)
    @test stale.symbol == "Closed.xs"
end

@testset "a struct's open field is found where the struct is written, though a later file adds a constructor" begin
    later_constructor = load_package("LaterConstructor", """
    include("held.jl")
    include("build.jl")
    """, [
        "held.jl" => """
        struct Held
            parts::Vector{Any}
        end
        """,
        "build.jl" => """
        Held(count::Int) = Held(Any[nothing for _ in 1:count])
        """,
    ])
    ctx = case_context(later_constructor)
    found = ArchCheck.run(AbstractFields(), ctx)
    finding = only(found)
    @test finding.file == "src/held.jl"
    @test finding.line == 1
end

@testset "a field read on another module's struct is a finding" begin
    ctx = Context(Nested)
    found = ArchCheck.run(ForeignFields(), ctx)
    reads = Set((string(finding.mod), finding.symbol) for finding in found if finding.kind === :foreign_field)
    @test reads == Set([
        ("Hi", "Low.Span.hi"),
        ("Hi", "Low.Mark.at"),
        ("Hi", "Geo.Cuts.Ring.radius"),
        ("Geo.Cuts", "Geo.Curves.OpenBox.held"),
        ("Hi", "Low.Tick.at"),
        ("Hi", "Low.Notch.at"),
        ("Hi", "Geo.Cuts.Arc.at"),
        ("Hi", "Low.Pin.depth"),
        ("Hi", "Geo.Cuts.Kerf.depth"),
        ("Hi", "Contracts.Record.values"),
    ])

    # The abstract type lives in the root. Low's structs declare the field, and Low reads it. Side reads it and
    # declares none. A name no struct declares has no declarer to judge.
    abstract_read = load_package("AbstractRead", """
    abstract type Plate end
    public Plate
    include("low/Low.jl")
    using .Low
    include("side/Side.jl")
    using .Side
    """, [
        "low/Low.jl" => """
        module Low
        import ..Plate
        struct Sheet <: Plate
            gauge::Float64
        end
        struct Strip{T} <: Plate
            gauge::T
        end
        sheet_gauge(plate::Plate) = plate.gauge
        end
        """,
        "side/Side.jl" => """
        module Side
        import ..Plate
        plate_gauge(plate::Plate) = plate.gauge
        blank_plate(plate::Plate) = plate.absent
        end
        """,
    ])
    abstract_ctx = case_context(abstract_read)
    abstract_found = ArchCheck.run(ForeignFields(), abstract_ctx)
    abstract_reads = filter(finding -> finding.kind === :foreign_field, abstract_found)
    abstract_rows = [(string(finding.mod), finding.symbol, ev(finding, :declared)) for finding in abstract_reads]
    @test abstract_rows == [("Side", "AbstractRead.Plate.gauge", "abstract")]
end

@testset "a binding from a loop-jump arm or beside an undeclared arm reaches the read after the join" begin
    joined_pkg = load_package("JoinedArms", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export Box, make_box, open_box, load_box
        struct Box
            secret::Int
        end
        make_box()::Box = Box(1)
        open_box() = Box(2)
        load_box() = Box(3)
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: make_box, open_box, load_box
        function break_arm(items, env)
            for item in items
                if item > 1
                    env = make_box()
                    break
                end
            end
            env.secret
        end
        function continue_arm(items, env)
            for item in items
                if item > 1
                    env = make_box()
                    continue
                end
            end
            env.secret
        end
        function mixed_arms(choice::Int)
            if choice == 1
                box = make_box()
            elseif choice == 2
                box = open_box()
            else
                box = load_box()
            end
            box.secret
        end
        end
        """,
    ])
    ctx = case_context(joined_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    rows = sort!([(f.kind, f.symbol, f.line) for f in found])
    @test rows == [
        (:foreign_field, "Owner.Box.secret", 10),
        (:foreign_field, "Owner.Box.secret", 19),
        (:foreign_field, "Owner.Box.secret", 29),
        (:undeclared_return, "Owner.load_box.secret", 29),
        (:undeclared_return, "Owner.open_box.secret", 29),
    ]
end

@testset "a call on a typed and undeclared operand reports the undeclared call once, unless its result fixes the type" begin
    mixed_pkg = load_package("MixedOperands", """
    abstract type Shape end
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        import ..Shape
        export Box, load_boxes, load_box
        struct Box <: Shape
            secret::Int
        end
        load_boxes() = [Box(1)]
        load_boxes(count::Int) = [Box(count)]
        load_box() = Box(2)
        end
        """,
        "user/User.jl" => """
        module User
        import ..Shape
        using ..Owner: load_boxes, load_box
        struct Mine <: Shape
            secret::Int
        end
        pick(rows::Vector{Mine})::Mine = first(rows)
        pick(rows) = first(rows)
        function through_call(rows::Vector{Mine})
            if isempty(rows)
                rows = load_boxes()
            end
            last(rows).secret
        end
        function through_index(rows::Vector{Mine})
            if isempty(rows)
                rows = load_boxes()
            end
            rows[1].secret
        end
        function through_keyword(rows::Vector{Mine}, scores::Vector{Int})
            if isempty(rows)
                rows = load_boxes()
            end
            maximum(scores; init = rows).secret
        end
        function through_dispatch(rows::Vector{Mine})
            if isempty(rows)
                rows = load_boxes()
            end
            pick(rows).secret
        end
        function fixed_result(count::Int)
            if count > 1
                count = load_box()
            end
            string(count).ncodeunits
        end
        function two_methods(flag::Bool)
            if flag
                rows = load_boxes()
            else
                rows = load_boxes(1)
            end
            rows.size
        end
        function through_convert(shape::Mine, flag::Bool)
            if flag
                shape = load_box()
            end
            convert(Shape, shape).secret
        end
        function through_typeassert(shape::Mine, flag::Bool)
            if flag
                shape = load_box()
            end
            typeassert(shape, Shape).secret
        end
        function through_string(shape::Mine, flag::Bool)
            if flag
                shape = load_box()
            end
            string(shape).secret
        end
        function through_container(rows::Vector{Mine})
            if isempty(rows)
                rows = load_boxes()
            end
            pair = tuple(last(rows), 1)
            pair[1].secret
        end
        end
        """,
    ])
    ctx = case_context(mixed_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    rows = sort!([(f.kind, f.symbol, f.line) for f in found])
    @test rows == [
        (:undeclared_return, "Owner.load_box.secret", 51),
        (:undeclared_return, "Owner.load_box.secret", 57),
        (:undeclared_return, "Owner.load_boxes.secret", 13),
        (:undeclared_return, "Owner.load_boxes.secret", 19),
        (:undeclared_return, "Owner.load_boxes.secret", 25),
        (:undeclared_return, "Owner.load_boxes.secret", 31),
        (:undeclared_return, "Owner.load_boxes.secret", 70),
        (:undeclared_return, "Owner.load_boxes.size", 45),
    ]
end

@testset "a labelled jump's binding reaches the reads after the loop or block it names, and none before" begin
    label_pkg = load_package("LabelledJumps", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export make_box
        struct Box
            secret::Int
        end
        make_box()::Box = Box(1)
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: make_box
        struct Mine
            secret::Int
        end
        function break_outer(items, own::Mine)
            env = own
            @label outer for limit in items
                for item in items
                    if item > limit
                        env = make_box()
                        break outer
                    end
                    env = own
                end
                env.secret
                env = own
            end
            env.secret
        end
        function continue_outer(items, own::Mine)
            env = own
            @label outer for limit in items
                for item in items
                    item > limit && (env = make_box(); continue outer)
                    env = own
                end
                env.secret
                env = own
            end
            env.secret
        end
        function break_block(flag::Bool, own::Mine)
            env = own
            @label search begin
                while true
                    flag && (env = make_box(); break search)
                    break
                end
                env.secret
                env = own
            end
            env.secret
        end
        function break_unnamed(flag::Bool, own::Mine)
            env = own
            @label begin
                if flag
                    env = make_box()
                    break
                end
                env = own
            end
            env.secret
        end
        end
        """,
    ], "[compat]\njulia = \"1.14\"\n")
    ctx = case_context(label_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    rows = sort!([(f.symbol, f.line) for f in found])
    @test rows == [("Owner.Box.secret", line) for line in (19, 31, 43, 54)]
end

@testset "a loop's exit takes no binding from a path that cannot leave it" begin
    exit_pkg = load_package("LoopExits", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export make_box
        struct Box
            secret::Int
        end
        make_box()::Box = Box(1)
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: make_box
        struct Mine
            secret::Int
        end
        function endless_carried(done::Bool, own::Mine)
            env = own
            while true
                if done
                    break
                end
                env = make_box()
            end
            env.secret
        end
        function endless_continue_to_break(steps::Vector{Symbol}, own::Mine)
            env = own
            while true
                step = popfirst!(steps)
                if step === :retry
                    env = make_box()
                    continue
                else
                    break
                end
            end
            env.secret
        end
        function endless_replaces_entry(own::Mine)
            env = make_box()
            while true
                env = own
                break
            end
            env.secret
        end
        function both_arms_jump(items, own::Mine)
            env = own
            for item in items
                env = make_box()
                if item > 1
                    env = own
                    break
                else
                    env = own
                    continue
                end
            end
            env.secret
        end
        function no_turns(items, own::Mine)
            env = make_box()
            for item in items
                env = own
                break
            end
            env.secret
        end
        end
        """,
    ])
    ctx = case_context(exit_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    rows = sort!([(f.symbol, f.line) for f in found])
    @test rows == [("Owner.Box.secret", 14), ("Owner.Box.secret", 27), ("Owner.Box.secret", 57)]
end

@testset "a loop jump's binding reaches the reads after its loop, and none later in the same body" begin
    jump_pkg = load_package("LoopJumps", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export make_box
        struct Box
            secret::Int
        end
        make_box()::Box = Box(1)
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: make_box
        struct Mine
            secret::Int
        end
        function same_body(items, own::Mine)
            for item in items
                env = own
                if item > 1
                    env = make_box()
                    continue
                end
                env.secret
            end
        end
        function after_break(items, own::Mine)
            env = own
            for item in items
                if item > 1
                    env = make_box()
                    break
                end
                env = own
            end
            env.secret
        end
        function after_while(items, own::Mine)
            env = own
            while !isempty(items)
                pop!(items) > 1 && (env = make_box(); break)
                env = own
            end
            env.secret
        end
        function after_inner(items, own::Mine)
            env = own
            for limit in items
                for item in items
                    if item > limit
                        env = make_box()
                        break
                    end
                    env = own
                end
                env.secret
                env = own
            end
            env.secret
        end
        function inside_arm(items)
            for item in items
                if item > 1
                    box = make_box()
                    box.secret
                    continue
                end
            end
        end
        end
        """,
    ])
    ctx = case_context(jump_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    lines = sort!([f.line for f in found if f.symbol == "Owner.Box.secret"])
    @test lines == [25, 33, 45, 54]
    @test length(found) == length(lines)
end

@testset "a while-true body is read with what a turn carries back, and its exit takes its breaks' bindings" begin
    head_pkg = load_package("LoopHead", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export make_box, load_box
        struct Box
            secret::Int
        end
        make_box()::Box = Box(1)
        load_box() = Box(2)
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: make_box, load_box
        struct Mine
            secret::Int
        end
        function rebound_before_break(done::Bool, own::Mine)
            env = own
            while true
                env = own
                done && break
                env = make_box()
            end
            env.secret
        end
        function rebound_beside_continue(step::Int, own::Mine)
            env = own
            while true
                env = own
                if step > 1
                    env = make_box()
                    continue
                end
                break
            end
            env.secret
        end
        function read_on_first_turn(done::Bool, own::Mine)
            row = make_box()
            while true
                env = identity(row)
                env.secret
                row = own
                done && break
            end
        end
        function read_on_both_turns(done::Bool, own::Mine)
            env = make_box()
            while true
                env.secret
                env = own
                done && break
            end
        end
        function read_on_second_turn(done::Bool, own::Mine)
            env = own
            while true
                env.secret
                env = make_box()
                done && break
            end
        end
        function undeclared_on_both_turns(done::Bool)
            row = load_box()
            while true
                row.secret
                row = load_box()
                done && break
            end
        end
        function fresh_each_turn(done::Bool, own::Mine)
            while true
                done && (kept = own)
                kept.secret
                kept = make_box()
                done && break
            end
        end
        function breaks_outer_after_rebind(done::Bool, own::Mine)
            env = make_box()
            @label outer begin
                while true
                    env = own
                    done && break outer
                end
            end
            env.secret
        end
        function returns_in_if_branch(flag::Bool, done::Bool, own::Mine)
            env = make_box()
            if flag
                while true
                    env = own
                    done && return own
                end
            else
                env = own
            end
            env.secret
        end
        function rebinds_before_throw(items, own::Mine)
            env = own
            try
                while true
                    env = make_box()
                    pop!(items)
                end
            catch
            end
            env.secret
        end
        function always_throws_after_rebind(own::Mine)
            env = own
            try
                while true
                    env = make_box()
                    error("stop")
                end
            catch
            end
            env.secret
        end
        function breaks_outer_before_rebind(done::Bool, own::Mine)
            env = own
            @label outer begin
                while true
                    env = own
                    done && break outer
                    env = make_box()
                end
            end
            env.secret
        end
        function returns_in_if_branch_then_rebinds(flag::Bool, done::Bool, own::Mine)
            env = own
            if flag
                while true
                    env = own
                    done && return own
                    env = make_box()
                end
            else
                env = own
            end
            env.secret
        end
        function inner_returns(done::Bool, own::Mine)
            env = own
            while true
                env.secret
                done && break
                while true
                    env = make_box()
                    return own
                end
            end
        end
        function read_after_throw_no_try(own::Mine)
            env = own
            while true
                env = make_box()
                error("stop")
            end
            env.secret
        end
        function read_after_throw_in_try(items)
            env = make_box()
            try
                while true
                    pop!(items)
                end
            catch
            end
            env.secret
        end
        function leaves_by_goto(done::Bool, own::Mine)
            env = own
            while true
                env = make_box()
                done && @goto after
            end
            @label after
            env.secret
        end
        function goto_before_rebind(done::Bool, own::Mine)
            env = make_box()
            while true
                done && @goto after
                env = own
            end
            @label after
            env.secret
        end
        function goto_on_second_turn(done::Bool, own::Mine)
            env = own
            row = own
            while true
                env = row
                done && @goto after
                row = make_box()
            end
            @label after
            env.secret
        end
        function trailing_in_label(done::Bool, own::Mine)
            env = make_box()
            @label outer begin
                while true
                    env = own
                    done && break outer
                    env = make_box()
                end
                nothing
            end
            env.secret
        end
        function trailing_in_if(flag::Bool, own::Mine)
            env = own
            if flag
                while true
                    env = make_box()
                end
                nothing
            end
            env.secret
        end
        function wrapped_in_begin(own::Mine)
            env = own
            begin
                while true
                    env = make_box()
                end
            end
            env.secret
        end
        function looping_arms(flag::Bool)
            env = make_box()
            if flag
                while true
                end
            else
                while true
                end
            end
            env.secret
        end
        function rebound_before_goto(done::Bool, own::Mine)
            env = make_box()
            while true
                env = own
                done && @goto after
            end
            @label after
            env.secret
        end
        function goto_carries_the_box(done::Bool, far::Bool, own::Mine)
            env = own
            while true
                env = make_box()
                far && @goto after
                env = own
                done && break
            end
            env.secret
            return
            @label after
            env.secret
        end
        function break_carries_the_box(done::Bool, far::Bool, own::Mine)
            env = own
            while true
                env = own
                far && @goto after
                env = make_box()
                done && break
            end
            env.secret
            return
            @label after
            env.secret
        end
        function label_fallen_into(done::Bool, own::Mine)
            env = own
            while true
                env = own
                done && @goto after
                env = make_box()
                break
            end
            @label after
            env.secret
        end
        function goto_back_past_return(done::Bool, own::Mine)
            env = make_box()
            done || @goto forward
            return
            @label back
            env.secret
            return
            @label forward
            env = own
            @goto back
        end
        function goto_back_never_leaves(again::Bool)
            env = make_box()
            while true
                @label retry
                again && @goto retry
            end
            env.secret
        end
        function break_after_retry_label(done::Bool, again::Bool, own::Mine)
            env = own
            row = own
            while true
                @label retry
                env = row
                done && break
                row = make_box()
                again && @goto retry
            end
            env.secret
        end
        function jumps_to_shared(done::Bool)
            global carried = make_box()
            done && @goto shared
            @label shared
        end
        function has_the_same_labels(own::Mine)
            global carried = own
            jump = done -> begin
                global carried = make_box()
                done && @goto inner
                @label inner
            end
            @label shared
            carried.secret
            @label inner
            carried.secret
        end
        function goto_closes_the_turn(done::Bool, own::Mine)
            env = own
            while true
                @label top
                env.secret
                done && break
                env = make_box()
                @goto top
            end
        end
        end
        """,
    ], "[compat]\njulia = \"1.14\"\n")
    ctx = case_context(head_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    rows = sort!([(f.kind, f.symbol, f.line) for f in found])
    @test rows == [
        (:foreign_field, "Owner.Box.secret", 31),
        (:foreign_field, "Owner.Box.secret", 39),
        (:foreign_field, "Owner.Box.secret", 47),
        (:foreign_field, "Owner.Box.secret", 99),
        (:foreign_field, "Owner.Box.secret", 110),
        (:foreign_field, "Owner.Box.secret", 163),
        (:foreign_field, "Owner.Box.secret", 172),
        (:foreign_field, "Owner.Box.secret", 181),
        (:foreign_field, "Owner.Box.secret", 192),
        (:foreign_field, "Owner.Box.secret", 256),
        (:foreign_field, "Owner.Box.secret", 266),
        (:foreign_field, "Owner.Box.secret", 280),
        (:foreign_field, "Owner.Box.secret", 311),
        (:foreign_field, "Owner.Box.secret", 334),
        (:undeclared_return, "Owner.load_box.secret", 55),
    ]
end

@testset "a catch or finally reads what the try had bound, not an inner method's write, and no unreached read" begin
    reach_pkg = load_package("Reached", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export make_box
        struct Box
            secret::Int
        end
        make_box()::Box = Box(1)
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: make_box
        struct Mine
            secret::Int
        end
        function caught_after_unbroken_loop(items, own::Mine)
            env = make_box()
            try
                while true
                    pop!(items)
                    env = own
                end
            catch
            end
            env.secret
        end
        function caught_between_writes(items, own::Mine)
            env = own
            try
                env = make_box()
                pop!(items)
                env = own
            catch
                env.secret
            end
        end
        function caught_by_outer_try(items, own::Mine)
            env = own
            try
                try
                    env = make_box()
                    pop!(items)
                    env = own
                finally
                    close(items)
                end
            catch
                env.secret
            end
        end
        function read_in_finally(items, own::Mine)
            env = own
            try
                env = make_box()
                pop!(items)
                env = own
            finally
                env.secret
            end
        end
        function rebound_in_finally(items, own::Mine)
            env = own
            try
                pop!(items)
            finally
                env = make_box()
            end
            env.secret
        end
        function read_after_finally(items, own::Mine)
            env = make_box()
            try
                env = own
                pop!(items)
            finally
                close(items)
            end
            env.secret
        end
        function every_try_path_returns(own::Mine)
            env = make_box()
            try
                return own
            catch
                return own
            end
            env.secret
        end
        function reached_by_goto(flag::Bool, own::Mine)
            env = make_box()
            flag && @goto late
            return own
            @label late
            env.secret
        end
        function uncalled_closure_in_try(own::Mine)
            env = own
            try
                rebind = () -> (env = make_box())
                error("boom")
            catch
                env.secret
            end
        end
        function nested_method_in_try(own::Mine)
            env = own
            try
                function rebind()
                    env = make_box()
                end
                error("boom")
            catch
                env.secret
            end
        end
        function exiting_finally_reads_body(items, own::Mine)
            env = own
            try
                env = make_box()
                env = own
                return pop!(items)
            finally
                env.secret
            end
        end
        function label_after_exiting_try(flag::Bool, own::Mine)
            env = own
            flag && @goto after
            try
                return own
            finally
                env = make_box()
            end
            @label after
            env.secret
        end
        function unchanged_nested_finally(items, own::Mine)
            env = own
            try
                try
                    pop!(items)
                finally
                    env = make_box()
                end
                env = own
            catch
                env.secret
            end
        end
        end
        """,
    ], "[compat]\njulia = \"1.14\"\n")
    ctx = case_context(reach_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    lines = sort!([f.line for f in found if f.symbol == "Owner.Box.secret"])
    @test lines == [15, 24, 38, 48, 58, 84, 113, 137]
    @test length(found) == length(lines)
end

@testset "branch isolation, branch joins, inner keyword returns, union-member skipping, open abstract subtypes, and script dirs" begin
    branch_pkg = load_package("BranchFields", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export Box, Empty, Item, OpenA, OpenB, InnerBuilt, make_box, build_inner
        abstract type Item end
        \"\"\"Public box with one closed and one open field\"\"\"
        struct Box
            secret::Int
            \"\"\"documented label\"\"\"
            label::String
        end
        struct Empty end
        \"\"\"Open subtype A\"\"\"
        struct OpenA <: Item
            \"\"\"documented code\"\"\"
            code::Int
        end
        \"\"\"Open subtype B\"\"\"
        struct OpenB <: Item
            \"\"\"documented code\"\"\"
            code::Int
        end
        \"\"\"Struct with a global keyword constructor inside the struct block\"\"\"
        struct InnerBuilt
            secret::Int
            global function build_inner(v::Int; flag::Bool = false)::InnerBuilt
                new(flag ? v : 0)
            end
        end
        make_box()::Box = Box(1, "a")
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: Box, Empty, Item, make_box, build_inner
        function sibling_branch(flag::Bool, x)
            if flag
                x = make_box()
                return x.label
            else
                return x.secret
            end
        end
        function after_both_rebind(flag::Bool, other)
            y = make_box()
            if flag
                y = other
            else
                y = other
            end
            y.secret
        end
        function after_one_rebind(flag::Bool, other)
            y = make_box()
            if flag
                y = other
            end
            y.secret
        end
        function assign_in_guard(env)
            if isnothing(env)
                env = make_box()
            end
            env.secret
        end
        function assign_both_calls(flag::Bool)
            if flag
                z = make_box()
            else
                z = build_inner(1)
            end
            z.secret
        end
        function union_read(value::Union{Empty,Box})
            value.label
        end
        function open_abstract_read(item::Item)
            item.code
        end
        end
        """,
    ])
    scripts = joinpath(branch_pkg.root, "scripts")
    mkpath(scripts)
    write(joinpath(scripts, "tool.jl"), """
    using BranchFields.Owner: Box, build_inner
    struct LocalBox
        secret::Int
    end
    read_secret(box::Box) = box.secret
    read_label(box::Box) = box.label
    read_local(box::LocalBox) = box.secret
    function read_inner()
        built = build_inner(1; flag = true)
        built.secret
    end
    """)
    write(joinpath(scripts, "shadow.jl"), """
    using BranchFields.Owner
    struct Box
        secret::Int
    end
    read_own(box::Box) = box.secret
    """)
    ctx = case_context(branch_pkg; entry_dirs = [scripts])
    src_found = ArchCheck.run(ForeignFields(), ctx)
    src_rows = sort!([(f.mod, f.symbol, f.line) for f in src_found if f.kind === :foreign_field])
    @test src_rows == [
        (:User, "Owner.Box.secret", 25),
        (:User, "Owner.Box.secret", 31),
        (:User, "Owner.Box.secret", 39),
        (:User, "Owner.InnerBuilt.secret", 39),
    ]
    all_found = ArchCheck.run(ForeignFields(dirs = ["scripts"]), ctx)
    script_rows = sort!([(f.mod, f.file, f.symbol, ev(f, :declared)) for f in all_found
                         if f.kind === :foreign_field && f.mod === :Entry])
    @test script_rows == [
        (:Entry, joinpath("scripts", "tool.jl"), "Owner.Box.secret", "field"),
        (:Entry, joinpath("scripts", "tool.jl"), "Owner.InnerBuilt.secret", "field"),
    ]
    @test isempty(filter(f -> f.kind === :undeclared_return, all_found))
    @test_throws ArgumentError ArchCheck.run(ForeignFields(dirs = ["missing"]), ctx)
end

@testset "an annotation with an unresolved parameter types its receiver by the head it writes" begin
    where_pkg = load_package("WhereHeads", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export Box, Tagged, Holder, Shelf, AbsBox, OpenSub
        struct Box{T}
            secret::T
        end
        struct Tagged{K,V}
            secret::V
        end
        struct Bound{T} end
        struct Holder{T,S<:Bound{T}}
            held::Tagged{S,Int}
        end
        struct Shelf{T}
            held::Box{T}
            items::Vector{Box{T}}
        end
        abstract type AbsBox{K,V} end
        struct ClosedSub <: AbsBox{Float64,Int}
            secret::Int
        end
        \"\"\"Open subtype\"\"\"
        struct OpenSub <: AbsBox{Symbol,Int}
            \"\"\"documented\"\"\"
            secret::Int
        end
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: Box, Tagged, Holder, Shelf, AbsBox
        struct Mine
            secret::Int
        end
        struct Mark{T} end
        through_where(box::Box{T}) where {T} = box.secret
        through_partial(box::Tagged{T,Int}) where {T} = box.secret
        through_bound(box::Tagged{Symbol,<:Real}) = box.secret
        through_vector(rows::Vector{T}) where {T} = rows.secret
        pick(::Mark)::Mine = Mine(1)
        pick(::Any)::Box{Int} = Box(1)
        through_union(mark::Union{Mark{T},Nothing}) where {T} = pick(mark).secret
        through_bounded_field(holder::Holder) = holder.held.secret
        pick(::Nothing)::Mine = Mine(2)
        through_abstract(box::AbsBox{Symbol,V}) where {V} = box.secret
        function through_field_branch(flag::Bool, shelf::Shelf, own::Mine)
            env = own
            if flag
                env = shelf.held
            end
            env.secret
        end
        function through_field_items(shelf::Shelf)
            for box in shelf.items
                box.secret
            end
        end
        end
        """,
    ])
    ctx = case_context(where_pkg)
    found = ArchCheck.run(ForeignFields(), ctx)
    rows = sort!([(f.symbol, f.line) for f in found])
    @test rows == [
        ("Owner.Box.secret", 7),
        ("Owner.Box.secret", 22),
        ("Owner.Box.secret", 26),
        ("Owner.Holder.held", 14),
        ("Owner.Shelf.held", 20),
        ("Owner.Shelf.items", 25),
        ("Owner.Tagged.secret", 8),
        ("Owner.Tagged.secret", 9),
        ("Owner.Tagged.secret", 14),
    ]
end

@testset "a constant naming a type with a free variable types no receiver, however the value reaches it" begin
    free_pkg = load_package("FreeVariable", """
    include("owner/Owner.jl")
    using .Owner
    include("user/User.jl")
    using .User
    """, [
        "owner/Owner.jl" => """
        module Owner
        export Box, Raw, forge
        struct Box{T}
            secret::T
        end
        const Raw = Box.body
        forge()::Raw = Box(1)
        end
        """,
        "user/User.jl" => """
        module User
        using ..Owner: Box, Raw, forge
        function annotated_local(value)
            row::Raw = value
            row.secret
        end
        constructed() = Raw(1).secret
        declared_return() = forge().secret
        closed(box::Box) = box.secret
        end
        """,
    ])
    scripts = joinpath(free_pkg.root, "scripts")
    mkpath(scripts)
    write(joinpath(scripts, "tool.jl"), "using FreeVariable.Owner: Raw\nannotated(box::Raw) = box.secret\n")
    ctx = case_context(free_pkg; entry_dirs = [scripts])
    found = ArchCheck.run(ForeignFields(dirs = ["scripts"]), ctx)
    rows = [(f.symbol, f.line) for f in found]
    @test rows == [("Owner.Box.secret", 9)]
end
