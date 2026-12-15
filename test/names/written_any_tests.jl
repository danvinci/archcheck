# Bare Any written outside type bounds and quoted code is a finding, in src/ and any extra dirs

const OPEN_ANY = load_package("OpenAny", """
open_arg(x::Any) = x
open_vec() = Vector{Any}()
open_core() = Core.Any
bounded_sub(x::T) where {T<:Any} = x
bounded_super(x::T) where {T>:Any} = x
bounded_both(x::T) where {Int<:T<:Any} = x
bounded_vec(xs::Vector{<:Any}) = xs
quoted_any() = :(x::Any)
symbol_any() = :Any
""")

@testset "bare Any outside type bounds and quotes is flagged, including in extra dirs" begin
    script_dir = joinpath(OPEN_ANY.root, "scripts")
    mkpath(script_dir)
    write(joinpath(script_dir, "run.jl"), "run_open(x::Any) = x\nrun_bounded(x::T) where {T<:Any} = x\n")
    ctx = case_context(OPEN_ANY)
    found_src = ArchCheck.run(WrittenAny(), ctx)
    rows_src = evidence_rows(found_src, :form)
    @test rows_src == [(:written_any, "open_arg", "x::Any"),
                       (:written_any, "open_core", "Any"),
                       (:written_any, "open_vec", "Vector{Any}")]
    found_all = ArchCheck.run(WrittenAny(dirs = ["scripts"]), ctx)
    rows_all = sort!([(finding.mod, finding.file, finding.symbol) for finding in found_all])
    src_path = joinpath("src", "OpenAny.jl")
    script_path = joinpath("scripts", "run.jl")
    @test rows_all == [(:Entry, script_path, "run_open"),
                       (:OpenAny, src_path, "open_arg"),
                       (:OpenAny, src_path, "open_core"),
                       (:OpenAny, src_path, "open_vec")]
    declared_kinds = ArchCheck.kinds(WrittenAny())
    @test (:written_any => :advisory) in declared_kinds
end
