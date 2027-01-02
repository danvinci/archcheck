# Receiver typing reads concrete structs and declared return types on package functions without calling inference
# A field read whose receiver traces to an undeclared package function is an undeclared_return

const DECLARED_RETURNS_PKG = load_package("DeclaredReturnsPkg", """
include("low/Low.jl")
using .Low
include("hi/Hi.jl")
using .Hi
""", [
    "low/Low.jl" => """
    module Low
    export Span, Box, Face, Tick, Notch,
           declared_span, undeclared_span, kw_span, def_span, def_kw_span,
           param_box, open_face, non_struct, named_span, pair_spans, list_spans,
           mixed_span, body_assert_only, wrapper_undeclared, Wrapper

    abstract type Face end

    struct Span
        lo::Float64   # lower bound
        hi::Float64   # upper bound
    end

    struct Box{T}
        value::T      # wrapped value
        tag::Int      # metadata tag
    end

    struct Tick <: Face
        at::Float64   # mark position
    end

    struct Notch <: Face
        at::Float64   # mark position
    end

    struct Wrapper
        span::Span    # held span
    end

    declared_span(x)::Span = Span(0.0, Float64(x))
    undeclared_span(x) = Span(0.0, Float64(x))
    kw_span(x; scale = 1.0)::Span = Span(0.0, Float64(x) * scale)
    def_span(x, hi = 1.0)::Span = Span(Float64(x), Float64(hi))
    def_kw_span(x, hi = 1.0; scale = 1.0)::Span = Span(Float64(x), Float64(hi) * scale)
    function param_box(x::T)::Box{T} where {T}
        Box{T}(x, 1)
    end
    open_face(x)::Face = x > 0 ? Tick(Float64(x)) : Notch(Float64(x))
    non_struct(x)::Int = Int(x)
    named_span(x)::@NamedTuple{span::Span, count::Int} = (; span = Span(0.0, Float64(x)), count = 1)
    pair_spans(x) = (Span(0.0, Float64(x)), Span(1.0, Float64(x)))
    list_spans(x) = Span[Span(0.0, Float64(x))]
    mixed_span(x::Int)::Span = Span(0.0, Float64(x))
    mixed_span(x::Float64) = Span(0.0, x)
    body_assert_only(x) = Span(0.0, Float64(x))::Span
    wrapper_undeclared(x) = Wrapper(Span(0.0, Float64(x)))
    maybe_span(x)::Union{Nothing,Span} = x > 0 ? Span(0.0, Float64(x)) : nothing
    span_list(x)::Vector{Span} = [Span(0.0, Float64(x))]
    span_box(x)::Box{Span} = Box(Span(0.0, Float64(x)), 1)
    sized_box(x::Int)::Box{Int} = Box(x, 1)
    sized_box(x::Float64)::Box{Float64} = Box(x, 1)
    end
    """,
    "hi/Hi.jl" => """
    module Hi
    import ..Low

    # Concrete and parametric package struct constructors
    from_ctor(x) = Low.Span(0.0, Float64(x)).hi
    from_param_ctor(x) = Low.Box(x, 1).tag

    # Declared package functions: direct, binding, kwarg, default arg, default+kwarg, parametric, NamedTuple chain
    from_declared(x) = Low.declared_span(x).hi
    function from_bound_declared(x)
        made = Low.declared_span(x)
        made.lo
    end
    from_kw(x) = Low.kw_span(x; scale = 2.0).hi
    from_kw_default(x) = Low.kw_span(x).hi
    from_def(x) = Low.def_span(x).hi
    from_def_kw(x) = Low.def_kw_span(x; scale = 2.0).hi
    from_param(x::Int) = Low.param_box(x).value
    from_named(x) = Low.named_span(x).span.hi

    # Declared non-concrete or non-package-struct: no foreign_field and no undeclared_return
    from_open_face(x) = Low.open_face(x).at
    from_non_struct(x) = Low.non_struct(x).value

    # Narrowed dispatch selects only the declared method; open dispatch hits the undeclared method
    from_mixed_int(x::Int) = Low.mixed_span(x).hi
    from_mixed_any(x) = Low.mixed_span(x).hi

    # Undeclared package functions: direct, binding, body-only typeassert, field chain, loop, tuple, index
    from_undeclared(x) = Low.undeclared_span(x).hi
    function from_bound_undeclared(x)
        made = Low.undeclared_span(x)
        made.lo
    end
    from_body_assert(x) = Low.body_assert_only(x).hi
    function from_chain(x)
        holder = Low.wrapper_undeclared(x)
        inner = holder.span
        inner.hi
    end
    function from_loop(x)
        total = 0.0
        for item in Low.list_spans(x)
            total += item.hi
        end
        total
    end
    function from_tuple(x)
        left, _right = Low.pair_spans(x)
        left.hi
    end
    function from_index(x)
        items = Low.list_spans(x)
        items[1].hi
    end

    # Outside function: still typed by inference
    function from_outside(spans::Vector{Low.Span})
        first(spans).hi
    end

    # Applied declared returns: an element, a field held at the parameter, and one struct at two applications
    from_list(x) = Low.span_list(x)[1].hi
    from_applied(x) = Low.span_box(x).value.hi
    from_two_applications(x) = Low.sized_box(x).tag

    # A call that declares its return stands for itself, whatever its operand's call leaves undeclared
    from_open_operand(x) = Low.open_face(Low.undeclared_span(x)).at
    from_union_operand(x) = Low.maybe_span(Low.undeclared_span(x)).hi

    # Disagreeing declared returns or a widened local parametric return still report an undeclared operand
    struct LocalItem
        hi::Float64   # local mark
    end
    struct LocalBox{T}
        value::T      # wrapped value
    end
    pick_item(xs::Vector{LocalItem})::LocalItem = first(xs)
    pick_item(xs::Vector{Low.Span})::Low.Span = first(xs)
    wrap_local(x::Int)::LocalBox{Int} = LocalBox(x)
    wrap_local(x::Low.Span)::LocalBox{Low.Span} = LocalBox(x)
    from_disagree_direct(x) = pick_item(Low.list_spans(x)).hi
    function from_disagree_mixed(flag, ys::Vector{LocalItem})
        if flag
            ys = Low.list_spans(1)
        end
        pick_item(ys).hi
    end
    function from_widened_param(flag, item::Int)
        if flag
            item = Low.undeclared_span(1)
        end
        wrap_local(item).value.hi
    end
    end
    """,
])

const SINGLE_MODULE_UNDECLARED = load_package("SingleModuleUndeclared", """
struct Item
    value::Int   # stored count
end
make_item(x) = Item(x)
read_item(x) = make_item(x).value
""")

function sole_method_line(fn)
    method = only(methods(fn))
    Int(method.line)
end

function undeclared_row(finding)
    callee = ev(finding, :callee)
    method_file = ev(finding, :method_file)
    method_line = parse(Int, ev(finding, :method_line))
    (finding.file, finding.line, callee, method_file, method_line)
end

@testset "ForeignFields calls no compiler inference on package functions or constructors" begin
    pkg = DECLARED_RETURNS_PKG.pkg
    checks = (ForeignFields(),)
    workload = PriorRun()
    result = observed_gate(pkg; checks, workload)
    @test isempty(result.observed.reached)
    @test isempty(result.observed.specializations)
end

@testset "ForeignFields types receivers from package structs, declared returns, and outside inference" begin
    ctx = case_context(DECLARED_RETURNS_PKG)
    found = ArchCheck.run(ForeignFields(), ctx)
    lines = sort!([(finding.symbol, finding.line) for finding in found if finding.kind === :foreign_field])
    expected = sort!([
        ("Low.Span.hi", 5),
        ("Low.Box.tag", 6),
        ("Low.Span.hi", 9),
        ("Low.Span.lo", 12),
        ("Low.Span.hi", 14),
        ("Low.Span.hi", 15),
        ("Low.Span.hi", 16),
        ("Low.Span.hi", 17),
        ("Low.Box.value", 18),
        ("Low.Span.hi", 19),
        ("Low.Span.hi", 26),
        ("Low.Span.hi", 59),
        ("Low.Span.hi", 63),
        ("Low.Box.value", 64),
        ("Low.Span.hi", 64),
        ("Low.Box.tag", 65),
    ])
    @test lines == expected
end

@testset "a field read tracing to an undeclared package method is an undeclared_return" begin
    ctx = case_context(DECLARED_RETURNS_PKG)
    reported = ArchCheck.run(ForeignFields(), ctx)
    found = filter(finding -> finding.kind === :undeclared_return, reported)
    rows = sort!([undeclared_row(finding) for finding in found])
    low_mod = DECLARED_RETURNS_PKG.pkg.Low
    undecl_line = sole_method_line(low_mod.undeclared_span)
    mixed_float = only(methods(low_mod.mixed_span, Tuple{Float64}))
    mixed_line = Int(mixed_float.line)
    body_assert_line = sole_method_line(low_mod.body_assert_only)
    wrapper_line = sole_method_line(low_mod.wrapper_undeclared)
    list_line = sole_method_line(low_mod.list_spans)
    pair_line = sole_method_line(low_mod.pair_spans)
    expected = sort!([
        ("src/hi/Hi.jl", 27, "Low.mixed_span", "src/low/Low.jl", mixed_line),
        ("src/hi/Hi.jl", 30, "Low.undeclared_span", "src/low/Low.jl", undecl_line),
        ("src/hi/Hi.jl", 33, "Low.undeclared_span", "src/low/Low.jl", undecl_line),
        ("src/hi/Hi.jl", 35, "Low.body_assert_only", "src/low/Low.jl", body_assert_line),
        ("src/hi/Hi.jl", 38, "Low.wrapper_undeclared", "src/low/Low.jl", wrapper_line),
        ("src/hi/Hi.jl", 39, "Low.wrapper_undeclared", "src/low/Low.jl", wrapper_line),
        ("src/hi/Hi.jl", 44, "Low.list_spans", "src/low/Low.jl", list_line),
        ("src/hi/Hi.jl", 50, "Low.pair_spans", "src/low/Low.jl", pair_line),
        ("src/hi/Hi.jl", 54, "Low.list_spans", "src/low/Low.jl", list_line),
        ("src/hi/Hi.jl", 82, "Low.list_spans", "src/low/Low.jl", list_line),
        ("src/hi/Hi.jl", 87, "Low.list_spans", "src/low/Low.jl", list_line),
        ("src/hi/Hi.jl", 93, "Low.undeclared_span", "src/low/Low.jl", undecl_line),
        ("src/hi/Hi.jl", 93, "Low.undeclared_span", "src/low/Low.jl", undecl_line),
    ])
    @test rows == expected
    @test all(finding -> finding.kind === :undeclared_return, found)
    @test default_severity()[:undeclared_return] === :advisory
end

@testset "undeclared_return stays quiet on a single-module package" begin
    ctx = case_context(SINGLE_MODULE_UNDECLARED)
    found = ArchCheck.run(ForeignFields(), ctx)
    @test isempty(found)
end

const FN_ONLY_MODULE = load_package("FnOnlyModule", """
module Helpers
plain(x) = x + 1
make_cb(k) = x -> x + k
end
""")

@testset "a module holding only functions and closures owns no foreign structs" begin
    ctx = case_context(FN_ONLY_MODULE)
    @test isempty(ctx.structs[FN_ONLY_MODULE.pkg.Helpers])
    read_shared = getfield(ArchCheck, :read_shared)
    has_foreign = getfield(ArchCheck, :has_foreign_structs)
    is_fixed = getfield(ArchCheck, :is_fixed_bound)
    shared = read_shared(ctx.mods, ctx.recorded, ctx.structs)
    @test isempty(shared.structs)
    @test !has_foreign(shared.structs, :FnOnlyModule, shared.key_of)
    @test is_fixed(Function, shared.structs)
end

@testset "declared_type_ref handles non-adjacent SSA offsets, clobbered slots, and missing operands" begin
    declared_type_ref = getfield(ArchCheck, :declared_type_ref)
    slot_number = getfield(Core, :SlotNumber)
    ssa_value = getfield(Core, :SSAValue)
    return_node = getfield(Core, :ReturnNode)
    goto_if_not = getfield(Core, :GotoIfNot)
    span_ref = GlobalRef(DECLARED_RETURNS_PKG.pkg.Low, :Span)
    convert_ref = GlobalRef(Base, :convert)
    typeassert_ref = GlobalRef(Core, :typeassert)
    isa_ref = GlobalRef(Core, :isa)
    slot = slot_number(2)
    clobber = Expr(:(=), slot, slot_number(3))
    convert_expr = Expr(:call, convert_ref, span_ref, slot)
    assert_call = Expr(:call, typeassert_ref, ssa_value(1), span_ref)
    assert_assign = Expr(:(=), slot, assert_call)
    ret_five = return_node(ssa_value(5))
    non_adjacent = Any[convert_expr, nothing, assert_assign, nothing, slot, ret_five]
    @test declared_type_ref(non_adjacent) == span_ref
    clobbered_assert = Any[convert_expr, nothing, assert_assign, clobber, slot, ret_five]
    @test isnothing(declared_type_ref(clobbered_assert))
    branch_assert_call = Expr(:call, typeassert_ref, ssa_value(6), span_ref)
    branch_assert = Expr(:(=), slot, branch_assert_call)
    isa_check = Expr(:call, isa_ref, slot, span_ref)
    guarded_isa = Any[
        isa_check,
        nothing,
        goto_if_not(ssa_value(1), 6),
        slot,
        return_node(ssa_value(4)),
        convert_expr,
        branch_assert,
        slot,
        return_node(ssa_value(8)),
    ]
    @test declared_type_ref(guarded_isa) == span_ref
    clobbered_isa = copy(guarded_isa)
    clobbered_isa[2] = clobber
    @test isnothing(declared_type_ref(clobbered_isa))
    missing_isa = copy(guarded_isa)
    missing_isa[1] = Expr(:call, isa_ref, missing, Int)
    @test isnothing(declared_type_ref(missing_isa))
end

@testset "mixed-branch string(x) stays fixed-bound and caches widened queries" begin
    pkg = load_package("WidenedStringPkg", """
    struct Box
        value::Int   # stored count
    end
    make_box(x) = Box(x)
    function label_field(flag, x::Int)
        if flag
            x = make_box(1)
        end
        string(x).foo
    end
    """)
    ctx = case_context(pkg)
    shared = getfield(ArchCheck, :read_shared)(ctx.mods, ctx.recorded, ctx.structs)
    file = only(ctx.index.files)
    walked = getfield(ArchCheck, :field_reads)(file.tree, file.scan, pkg.pkg, shared.project, shared.structs,
        shared.inferred, shared.declared, shared.steps)
    @test isempty(walked.undeclared)
    @test any(read -> read.type === String && read.field === :foo, walked.reads)
    cached = @lock shared.inferred get(shared.inferred[], (string, Tuple{Any}, false), nothing)
    @test cached === AbstractString
    cached_fn = getfield(ArchCheck, :cached_return_type)
    known_fn = getfield(ArchCheck, :known_inferred_type)
    @test cached_fn(shared.inferred, Int, Tuple{Any}) === Int
    @test isnothing(known_fn(shared, Int, Tuple{Any}))
end
