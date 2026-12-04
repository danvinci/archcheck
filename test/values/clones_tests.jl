# Expression clones. The node count is read from the syntax tree itself.

expression_nodes(expr) = body_nodes("f(v1, v2, v3, v4) = " * expr)

function apply_locals(expr, pairs)
    renamed = expr
    for (from, to) in pairs
        pattern = Regex("\\b" * from * "\\b")
        renamed = replace(renamed, pattern => to)
    end
    renamed
end

function local_pairs(rng)
    pool = ["aa", "bb", "cc", "dd", "ee", "ff", "gg", "hh", "ii", "jj", "kk", "ll",
            "mm", "nn", "oo", "pp", "qq", "rr", "ss", "tt"]
    picked = shuffle(rng, pool)
    names = picked[1:4]
    pairs = ["v$slot" => name for (slot, name) in enumerate(names)]
    (names, pairs)
end

function method_line(name, params, expr)
    header = name * "(" * join(params, ", ") * ")"
    header * " = " * expr
end

function push_method!(lines, name, rng, expr)
    params, pairs = local_pairs(rng)
    renamed = apply_locals(expr, pairs)
    line = method_line(name, params, renamed)
    push!(lines, line)
end

function random_core(rng, depth)
    roll_leaf = rand(rng, 1:20)
    leaf = depth == 0 || roll_leaf <= 7
    if leaf
        roll = rand(rng, 1:4)
        roll == 1 && return "MOD"
        roll == 2 && return string(rand(rng, 1:8))
        slot = rand(rng, 1:4)
        return "v" * string(slot)
    end
    op = rand(rng, ("+", "-", "*"))
    left = random_core(rng, depth - 1)
    right = random_core(rng, depth - 1)
    "(" * left * " " * op * " " * right * ")"
end

function clone_case(name, filename, source)
    spine = "include(\"$filename\")\n"
    files = [filename => source]
    load_package(name, spine, files)
end

function clone_found(case, min_nodes)
    ctx = case_context(case)
    check = ExpressionClones(; min_nodes = min_nodes)
    ArchCheck.run(check, ctx)
end

function expr_lines()
    rng = Xoshiro(11)
    core = random_core(rng, 4)
    full = "(" * core * " + v1 + KEEPER + 41)"
    nodes = expression_nodes(full)
    near = "(" * core * " + v1 + KEEPER + 43)"
    other = "(" * core * " + v1 + OTHER + 41)"
    flipped = "(" * core * " - v1 + KEEPER + 41)"
    lines = String[]
    labels = String[]
    for name in ("alpha", "beta", "gamma")
        push_method!(lines, name, rng, full)
        label = "src/expr.jl:" * name
        push!(labels, label)
    end
    push_method!(lines, "near", rng, near)
    push_method!(lines, "other", rng, other)
    push_method!(lines, "flipped", rng, flipped)
    source = join(lines, "\n") * "\n"
    (; source, nodes, labels)
end

const CLONE_EXPR_BUILT = expr_lines()
const CLONE_EXPR = clone_case("CloneExpr", "expr.jl", CLONE_EXPR_BUILT.source)

const CLONE_FIELD_NODES = expression_nodes("axis.axis + axis.axis")
const CLONE_FIELD = clone_case("CloneField", "field.jl",
    "east(axis) = axis.axis + axis.axis\n" *
    "west(width) = width.axis + width.axis\n" *
    "south(width) = width.other + width.other\n")

function nest_built()
    rng = Xoshiro(12)
    inner_core = random_core(rng, 3)
    inner = "(" * inner_core * " + v1 + 5)"
    outer = "hold(" * inner * ", KEEPER)"
    inner_nodes = expression_nodes(inner)
    outer_nodes = expression_nodes(outer)
    lines = String[]
    push_method!(lines, "outer_a", rng, outer)
    push_method!(lines, "outer_b", rng, outer)
    source = join(lines, "\n") * "\n"
    (; source, inner_nodes, outer_nodes)
end

const CLONE_NEST_BUILT = nest_built()
const CLONE_NEST = clone_case("CloneNest", "nest.jl", CLONE_NEST_BUILT.source)

# Two expressions one node apart, so a threshold between them separates the pairs.
function bound_source()
    small = "v1 + KEEPER + 1 + 1"
    large = "v1 + KEEPER + 1 + 1 + 1"
    small_nodes = expression_nodes(small)
    large_nodes = expression_nodes(large)
    @assert large_nodes == small_nodes + 1
    large_p = apply_locals(large, ["v1" => "p"])
    large_q = apply_locals(large, ["v1" => "q"])
    small_p = apply_locals(small, ["v1" => "p"])
    small_q = apply_locals(small, ["v1" => "q"])
    source = "big_a(p) = " * large_p * "\n" *
             "big_b(q) = " * large_q * "\n" *
             "small_a(p) = " * small_p * "\n" *
             "small_b(q) = " * small_q * "\n"
    (; source, small_nodes, large_nodes)
end

const CLONE_BOUND_BUILT = bound_source()
const CLONE_BOUND = clone_case("CloneBound", "bound.jl", CLONE_BOUND_BUILT.source)

const CLONE_KEYWORD_NODES = expression_nodes("solve(v1 + KEEPER + 41; atol = v1)")
const CLONE_KEYWORD = clone_case("CloneKeyword", "keyword.jl",
    "kw_a(p) = solve(p + KEEPER + 41; atol = p)\n" *
    "kw_b(q) = solve(q + KEEPER + 41; rtol = q)\n" *
    "kw_c(r) = solve(r + KEEPER + 41; atol = r)\n")

const CLONE_ONCE_NODES = expression_nodes("v1 + KEEPER + 41")
const CLONE_ONCE = clone_case("CloneOnce", "once.jl",
    "only(v1) = (v1 + KEEPER + 41) + (v1 + KEEPER + 41)\n")

@testset "renamed locals are one clone, and a changed literal, operator, free name, or field is not" begin
    nodes = CLONE_EXPR_BUILT.nodes
    found = clone_found(CLONE_EXPR, nodes)
    group = only(found)
    @test group.kind === :expression_clone
    @test group.mod === :CloneExpr
    @test ev(group, :nodes) == string(nodes)
    @test ev(group, :methods) == join(CLONE_EXPR_BUILT.labels, " ")
    field_found = clone_found(CLONE_FIELD, CLONE_FIELD_NODES)
    field_group = only(field_found)
    @test ev(field_group, :methods) == "src/field.jl:east src/field.jl:west"
end

@testset "a clone nested in a larger one reports the larger" begin
    found = clone_found(CLONE_NEST, CLONE_NEST_BUILT.inner_nodes)
    group = only(found)
    @test ev(group, :nodes) == string(CLONE_NEST_BUILT.outer_nodes)
    @test ev(group, :methods) == "src/nest.jl:outer_a src/nest.jl:outer_b"
end

@testset "min_nodes holds at n - 1 and at n" begin
    small_nodes = CLONE_BOUND_BUILT.small_nodes
    large_nodes = CLONE_BOUND_BUILT.large_nodes
    at_n = clone_found(CLONE_BOUND, large_nodes)
    reported = only(at_n)
    @test ev(reported, :nodes) == string(large_nodes)
    methods = ev(reported, :methods)
    @test !occursin("small_", methods)
    at_prev = clone_found(CLONE_BOUND, small_nodes)
    sizes = Set(ev(group, :nodes) for group in at_prev)
    small_label = string(small_nodes)
    large_label = string(large_nodes)
    expected_sizes = Set([small_label, large_label])
    @test sizes == expected_sizes
end

@testset "a keyword's name is no local, so a changed keyword is not a clone" begin
    found = clone_found(CLONE_KEYWORD, CLONE_KEYWORD_NODES)
    group = only(found)
    @test ev(group, :methods) == "src/keyword.jl:kw_a src/keyword.jl:kw_c"
end

# Six clone groups of one size, each a pair of methods, written in load order.
const CLONE_TIED_NODES = expression_nodes("v1 + TIED1 + 1 + 1")
const CLONE_TIED_OWNERS = ["tied_$(group)_a" for group in 1:6]
const CLONE_TIED = clone_case("CloneTied", "tied.jl",
    join(["tied_$(group)_a(p) = p + TIED$(group) + 1 + 1\ntied_$(group)_b(q) = q + TIED$(group) + 1 + 1\n"
          for group in 1:6]))

@testset "clones of one size are reported in load order" begin
    found = clone_found(CLONE_TIED, CLONE_TIED_NODES)
    @test [finding.symbol for finding in found] == CLONE_TIED_OWNERS
end

@testset "two copies in one method are not a clone group" begin
    found = clone_found(CLONE_ONCE, CLONE_ONCE_NODES)
    @test isempty(found)
end

function block_slice_found(case, min_nodes, min_block_nodes)
    ctx = case_context(case)
    check = ExpressionClones(; min_nodes = min_nodes, min_block_nodes = min_block_nodes)
    ArchCheck.run(check, ctx)
end

const CLONE_SEQ_BODY = """
    step1 = a + 1
    step2 = step1 * b
    step3 = step2 - a
    step4 = step3 + KEEPER
    step5 = step4 * 3
    step6 = step5 + b
"""
# `body_nodes` includes the enclosing K"block" node itself, so the statement sum is one less
const CLONE_SEQ_NODES = body_nodes("function f(a, b)\n" * CLONE_SEQ_BODY * "end\n") - 1

const CLONE_SEQ = clone_case("CloneSeq", "seq.jl", """
function seq_left(x, y)
    lead = x - 10
    s1 = x + 1
    s2 = s1 * y
    s3 = s2 - x
    s4 = s3 + KEEPER
    s5 = s4 * 3
    s6 = s5 + y
    s6 + lead
end

function seq_right(p, q)
    t1 = p + 1
    t2 = t1 * q
    t3 = t2 - p
    t4 = t3 + KEEPER
    t5 = t4 * 3
    t6 = t5 + q
    t6 * 7
end

function seq_whole(u, v)
    w1 = u + 1
    w2 = w1 * v
    w3 = w2 - u
    w4 = w3 + KEEPER
    w5 = w4 * 3
    w6 = w5 + v
end

function seq_altered(m, n)
    r1 = m + 1
    r2 = r1 * n
    r3 = r2 - m
    r4 = r3 + OTHER
    r5 = r4 * 3
    r6 = r5 + n
    r6
end
""")

@testset "contiguous statement slices match across methods and respect min_block_nodes" begin
    found = block_slice_found(CLONE_SEQ, 20, CLONE_SEQ_NODES)
    group = only(found)
    @test group.kind === :expression_clone
    @test ev(group, :nodes) == string(CLONE_SEQ_NODES)
    @test ev(group, :methods) == "src/seq.jl:seq_left src/seq.jl:seq_right src/seq.jl:seq_whole"
    @test occursin("statement sequence", group.detail)
    above = block_slice_found(CLONE_SEQ, 20, CLONE_SEQ_NODES + 1)
    @test isempty(above)
end
