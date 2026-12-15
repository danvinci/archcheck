# A NamedTuple built from a comprehension or generator with a constant key is a finding

const CONST_KEYS = load_package("ConstKeys", """
const FIXED_KEY = :fixed
const_comp(xs) = NamedTuple([:frame => x for x in xs])
const_gen(xs) = NamedTuple(:frame => x for x in xs)
const_typed(xs) = NamedTuple(Pair{Symbol,Int}[:frame => x for x in xs])
const_pair(xs) = NamedTuple([Pair(:frame, x) for x in xs])
const_symbol(xs) = NamedTuple([Symbol("frame") => x for x in xs])
const_global(xs) = NamedTuple([FIXED_KEY => x for x in xs])
const_nested_for(xs, ys) = NamedTuple([:cell => x + y for x in xs for y in ys])
dynamic_key(pairs) = NamedTuple([k => v for (k, v) in pairs])
computed_key(xs) = NamedTuple([Symbol(:item_, i) => x for (i, x) in enumerate(xs)])
function shadowed(xs)
    NamedTuple = identity
    NamedTuple([:frame => x for x in xs])
end
quoted_form() = :(NamedTuple([:frame => x for x in xs]))
""")

@testset "constant-key NamedTuple comprehensions and generators are flagged while dynamic keys stay quiet" begin
    ctx = case_context(CONST_KEYS)
    found = ArchCheck.run(ConstantKeyNamedTuples(), ctx)
    rows = evidence_rows(found, :key)
    @test rows == [(:constant_key_named_tuple, "const_comp", ":frame"),
                   (:constant_key_named_tuple, "const_gen", ":frame"),
                   (:constant_key_named_tuple, "const_global", "FIXED_KEY"),
                   (:constant_key_named_tuple, "const_nested_for", ":cell"),
                   (:constant_key_named_tuple, "const_pair", ":frame"),
                   (:constant_key_named_tuple, "const_symbol", "Symbol(\"frame\")"),
                   (:constant_key_named_tuple, "const_typed", ":frame")]
    @test default_severity()[:constant_key_named_tuple] === :advisory
end
