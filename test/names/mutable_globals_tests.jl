# A non-const module binding, or a constant whose value holds a reference cell, is a finding reporting its type

const GLOBAL_BINDINGS = load_package("GlobalBindings", """
include("state.jl")
include("Sub.jl")
""", [
    "state.jl" => """
    const FIXED = 1
    const HELD = Ref(0)
    untyped_state = 1
    typed_state::Int = 2
    first_pair, second_pair = (3, 4)
    helper(x) = x + FIXED + HELD[]
    """,
    "Sub.jl" => """
    module Sub
    sub_flag = false
    const SUB_CONST = true
    end
    """,
])

const CELL_CONSTANTS = load_package("CellConstants", """
include("constants.jl")
""", [
    "constants.jl" => """
    const COUNTER = Threads.Atomic{Int}(0)
    const SCOPED = Base.ScopedValues.ScopedValue((built = Ref(0), count = Ref(1)))
    const ADDRESS = C_NULL
    const TABLE = Dict{Symbol,Int}()
    const LIST = Int[]
    const CellType = Base.RefValue{Int}
    bump() = Threads.atomic_add!(COUNTER, 1)
    """,
])

@testset "MutableGlobals flags non-const bindings and cell constants with their types and exact lines" begin
    ctx = case_context(GLOBAL_BINDINGS)
    found = ArchCheck.run(MutableGlobals(), ctx)
    rows = evidence_rows(found, :type)
    @test rows == [
        (:mutable_global, "HELD", "Base.RefValue{Int64}"),
        (:mutable_global, "first_pair", "Any"),
        (:mutable_global, "second_pair", "Any"),
        (:mutable_global, "sub_flag", "Any"),
        (:mutable_global, "typed_state", "Int64"),
        (:mutable_global, "untyped_state", "Any"),
    ]
    by_name = Dict(finding.symbol => (finding.file, finding.line) for finding in found)
    state_path = joinpath("src", "state.jl")
    @test by_name["HELD"] == (state_path, 2)
    @test by_name["untyped_state"] == (state_path, 3)
    @test by_name["typed_state"] == (state_path, 4)
    @test by_name["first_pair"] == (state_path, 5)
    @test by_name["second_pair"] == (state_path, 5)
    @test by_name["sub_flag"] == (joinpath("src", "Sub.jl"), 2)
    declared = ArchCheck.kinds(MutableGlobals())
    @test (:mutable_global => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "MutableGlobals flags a constant holding a reference cell at any parameter depth, naming the cells" begin
    ctx = case_context(CELL_CONSTANTS)
    found = ArchCheck.run(MutableGlobals(), ctx)
    @test evidence_rows(found, :holds) == [
        (:mutable_global, "COUNTER", "Base.Threads.Atomic"),
        (:mutable_global, "SCOPED", "Base.RefValue"),
    ]
    sites = Dict(finding.symbol => (finding.file, finding.line) for finding in found)
    @test sites["SCOPED"] == (joinpath("src", "constants.jl"), 2)
end

@testset "MutableGlobals supports module scoping, allowances and stale_allowance reporting" begin
    ctx = case_context(GLOBAL_BINDINGS)
    pkg = GLOBAL_BINDINGS.pkg
    sub_only = ArchCheck.run(MutableGlobals(pkg.Sub), ctx)
    @test evidence_rows(sub_only, :type) == [(:mutable_global, "sub_flag", "Any")]
    state_path = joinpath("src", "state.jl")
    sub_path = joinpath("src", "Sub.jl")
    allowed = ((sub_path, :sub_flag), (state_path, :FIXED))
    scoped = ArchCheck.run(MutableGlobals(pkg.Sub; allowed), ctx)
    @test [(finding.kind, finding.symbol) for finding in scoped] == [(:stale_allowance, "FIXED")]
    constants_ctx = case_context(CELL_CONSTANTS)
    constants_path = joinpath("src", "constants.jl")
    allowed_constants = ((constants_path, :COUNTER), (constants_path, :TABLE))
    judged = ArchCheck.run(MutableGlobals(; allowed = allowed_constants), constants_ctx)
    rows = sort!([(finding.kind, finding.symbol) for finding in judged])
    @test rows == [(:mutable_global, "SCOPED"), (:stale_allowance, "TABLE")]
    @test_throws ArgumentError MutableGlobals(pkg.Sub, pkg.Sub)
    @test_throws ArgumentError ArchCheck.run(MutableGlobals(Base), ctx)
end

const MANY_GLOBAL_TYPES = load_package("ManyGlobalTypes", join([
    "struct Val$index; value::Int; end\nconst CONST_$index = Val$index($index)"
    for index in 1:20
], "\n") * "\nconst PAIR_CELLS = (Ref(1), Threads.Atomic{Int}(0))\n")

@testset "MutableGlobals keeps holds_type specializations bounded across distinct constant types" begin
    ctx = case_context(MANY_GLOBAL_TYPES)
    found = ArchCheck.run(MutableGlobals(), ctx)
    @test evidence_rows(found, :holds) == [(:mutable_global, "PAIR_CELLS", "Base.RefValue Base.Threads.Atomic")]
    holds_type = getfield(ArchCheck, :holds_type)
    method_instances = getfield(ArchCheck, :method_instances)
    holds_methods = methods(holds_type)
    counts = [length(method_instances(method)) for method in holds_methods]
    spec_count = sum(counts)
    @test spec_count <= 12
end
