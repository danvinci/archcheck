# A non-const module binding is a finding reporting its declared binding type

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

@testset "MutableGlobals flags non-const module bindings with their declared types and exact lines" begin
    ctx = case_context(GLOBAL_BINDINGS)
    found = ArchCheck.run(MutableGlobals(), ctx)
    rows = evidence_rows(found, :type)
    @test rows == [
        (:mutable_global, "first_pair", "Any"),
        (:mutable_global, "second_pair", "Any"),
        (:mutable_global, "sub_flag", "Any"),
        (:mutable_global, "typed_state", "Int64"),
        (:mutable_global, "untyped_state", "Any"),
    ]
    by_name = Dict(finding.symbol => (finding.file, finding.line) for finding in found)
    state_path = joinpath("src", "state.jl")
    @test by_name["untyped_state"] == (state_path, 3)
    @test by_name["typed_state"] == (state_path, 4)
    @test by_name["first_pair"] == (state_path, 5)
    @test by_name["second_pair"] == (state_path, 5)
    @test by_name["sub_flag"] == (joinpath("src", "Sub.jl"), 2)
    declared = ArchCheck.kinds(MutableGlobals())
    @test (:mutable_global => :advisory) in declared
    @test (:stale_allowance => :error) in declared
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
    @test_throws ArgumentError MutableGlobals(pkg.Sub, pkg.Sub)
    @test_throws ArgumentError ArchCheck.run(MutableGlobals(Base), ctx)
end
