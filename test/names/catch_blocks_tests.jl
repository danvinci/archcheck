# A try ... catch block is a finding reporting binds and rethrows; pure try ... finally stays quiet

const CATCH_CASES = load_package("CatchCases", """
include("handlers.jl")
include("Sub.jl")
""", [
    "handlers.jl" => """
    function bare_swallow(x::Int)
        try
            x + 1
        catch
            0
        end
    end
    function placeholder_swallow(x::Int)
        try
            x + 1
        catch _
            0
        end
    end
    function bound_swallow(x::Int)
        try
            x + 1
        catch err
            err isa DomainError ? 0 : 1
        end
    end
    function typed_rethrow(x::Int)
        try
            x + 1
        catch err
            err isa DomainError || rethrow()
            0
        end
    end
    function qualified_rethrow(x::Int)
        try
            x + 1
        catch err
            err isa DomainError || Base.rethrow(err)
            0
        end
    end
    function nested_catch_rethrow(x::Int)
        try
            x + 1
        catch err
            try
                err isa DomainError ? 0 : 1
            catch
                rethrow()
            end
        end
    end
    function cleanup_only(box::Ref{Int})
        try
            box[] += 1
        finally
            box[] += 1
        end
    end
    quoted_try() = :(try; 1; catch; 0; end)
    """,
    "Sub.jl" => """
    module Sub
    function sub_catch(x::Int)
        try
            x + 1
        catch
            0
        end
    end
    end
    """,
])

@testset "CatchBlocks flags try ... catch with exact binds and rethrows evidence and skips try ... finally" begin
    ctx = case_context(CATCH_CASES)
    found = ArchCheck.run(CatchBlocks(), ctx)
    rows = evidence_rows(found, :binds, :rethrows)
    @test rows == [
        (:catch_block, "bare_swallow", "false", "false"),
        (:catch_block, "bound_swallow", "true", "false"),
        (:catch_block, "nested_catch_rethrow", "false", "true"),
        (:catch_block, "nested_catch_rethrow", "true", "false"),
        (:catch_block, "placeholder_swallow", "false", "false"),
        (:catch_block, "qualified_rethrow", "true", "true"),
        (:catch_block, "sub_catch", "false", "false"),
        (:catch_block, "typed_rethrow", "true", "true"),
    ]
    declared = ArchCheck.kinds(CatchBlocks())
    @test (:catch_block => :advisory) in declared
    @test (:stale_allowance => :error) in declared
end

@testset "CatchBlocks supports module scoping, allowances and stale_allowance reporting" begin
    ctx = case_context(CATCH_CASES)
    pkg = CATCH_CASES.pkg
    sub_only = ArchCheck.run(CatchBlocks(pkg.Sub), ctx)
    @test evidence_rows(sub_only, :binds, :rethrows) == [(:catch_block, "sub_catch", "false", "false")]
    handlers_path = joinpath("src", "handlers.jl")
    sub_path = joinpath("src", "Sub.jl")
    allowed = ((sub_path, :sub_catch), (handlers_path, :cleanup_only))
    scoped = ArchCheck.run(CatchBlocks(pkg.Sub; allowed), ctx)
    @test [(finding.kind, finding.symbol) for finding in scoped] == [(:stale_allowance, "cleanup_only")]
    @test_throws ArgumentError CatchBlocks(pkg.Sub, pkg.Sub)
    @test_throws ArgumentError ArchCheck.run(CatchBlocks(Base), ctx)
end
