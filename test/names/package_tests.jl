# Native Aqua-absorption checks: unbound constructors, unbound type parameters, stale deps, deps compat, ambiguities

@testset "step outer constructors have no unbound type parameter" begin
    iterated_step = getfield(ArchCheck, :IteratedStep)
    tuple_step = getfield(ArchCheck, :TupleStep)
    branch_step = getfield(ArchCheck, :BranchStep)
    receiver_step = getfield(ArchCheck, :ReceiverStep)
    deferred_type = getfield(ArchCheck, :Deferred)
    @test_throws MethodError iterated_step(Int)
    @test_throws MethodError tuple_step(Int, 1)
    @test_throws MethodError branch_step(Type[Int])
    @test_throws MethodError receiver_step(IdDict(), nothing)
    @test iterated_step{deferred_type}(Int) isa iterated_step{deferred_type}
    @test tuple_step{deferred_type}(Int, 1) isa tuple_step{deferred_type}
    branch_items = Union{Type,deferred_type}[Int]
    @test branch_step{deferred_type}(branch_items) isa branch_step{deferred_type}
end

const UNBOUND_CASE = load_package("UnboundCase", """
unbound_read(x::Union{Int,T}) where {T} = T
unbound_kw(x::Int; a::Union{Int,T} = 1) where {T} = T
unbound_vararg(x::T...) where {T} = T
unbound_vec(x::Vector{Union{Nothing,T}}) where {T<:Real} = T
unbound_bottom(::Type{<:T}) where {T} = T
shadowed_vararg() = 0
shadowed_vararg(x::T...) where {T} = T
shadowed_type(::Type{Union{}}) = 0
shadowed_type(::Type{<:T}) where {T} = T
lower_bounded(::Type{Union{}}) = 0
lower_bounded(::Type{S}) where {T, Int<:S<:T} = T
unread_param(x::Union{Int,T}) where {T} = 1
isdef_only(x::Union{Int,T}) where {T} = (@isdefined(T); 1)
bound_ok(x::T) where {T} = T
""")

@testset "UnboundTypeParameters flags read unbound parameters and checks stale allowances" begin
    @test any(check -> check isa UnboundTypeParameters, ArchCheck.CHECKS)
    self_ctx = Context(ArchCheck)
    @test isempty(ArchCheck.run(UnboundTypeParameters(), self_ctx))
    ctx = case_context(UNBOUND_CASE)
    found = ArchCheck.run(UnboundTypeParameters(), ctx)
    rows = evidence_rows(found, :parameters)
    @test rows == [
        (:unbound_type_parameter, "lower_bounded", "T"),
        (:unbound_type_parameter, "unbound_kw", "T"),
        (:unbound_type_parameter, "unbound_read", "T"),
        (:unbound_type_parameter, "unbound_vararg", "T"),
        (:unbound_type_parameter, "unbound_vec", "T"),
    ]
    for finding in found
        @test !isempty(ev(finding, :signature))
        @test finding.file == joinpath("src", "UnboundCase.jl")
    end
    kw_hit = only(finding for finding in found if finding.symbol == "unbound_kw")
    @test kw_hit.line == 3

    allowed = (
        ("src/UnboundCase.jl", :unbound_read),
        ("src/UnboundCase.jl", :bound_ok),
    )
    filtered = ArchCheck.run(UnboundTypeParameters(; allowed), ctx)
    @test sort!([(finding.kind, finding.symbol) for finding in filtered]) == [
        (:stale_allowance, "bound_ok"),
        (:unbound_type_parameter, "lower_bounded"),
        (:unbound_type_parameter, "unbound_kw"),
        (:unbound_type_parameter, "unbound_vararg"),
        (:unbound_type_parameter, "unbound_vec"),
    ]
end

