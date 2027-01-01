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

