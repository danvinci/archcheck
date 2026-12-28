# Explicit Any anywhere outside quoted code, including `<:Any` and `>:Any` bounds, is a finding

const OPEN_ANY = load_package("OpenAny", """
struct Box{A,B}
    a::A
    b::B
end
open_arg(x::Any) = x
open_vec() = Vector{Any}()
open_core() = Core.Any
bounded_sub(x::T) where {T<:Any} = x
bounded_super(x::T) where {T>:Any} = x
bounded_both(x::T) where {Int<:T<:Any} = x
bounded_vec(xs::Vector{<:Any}) = xs
bounded_box(box::Box{<:Any,Int}) = box
quoted_any() = :(x::Any)
symbol_any() = :Any
""")

@testset "explicit Any outside quotes, including type bounds, is flagged in src and extra dirs" begin
    script_dir = joinpath(OPEN_ANY.root, "scripts")
    mkpath(script_dir)
    write(joinpath(script_dir, "run.jl"), "run_open(x::Any) = x\nrun_bounded(x::T) where {T<:Any} = x\n")
    ctx = case_context(OPEN_ANY)
    found_src = ArchCheck.run(WrittenAny(), ctx)
    rows_src = evidence_rows(found_src, :form)
    @test rows_src == [
        (:written_any, "bounded_both", "Any"),
        (:written_any, "bounded_box", "Box{<:Any,Int}"),
        (:written_any, "bounded_sub", "T<:Any"),
        (:written_any, "bounded_super", "T>:Any"),
        (:written_any, "bounded_vec", "Vector{<:Any}"),
        (:written_any, "open_arg", "x::Any"),
        (:written_any, "open_core", "Any"),
        (:written_any, "open_vec", "Vector{Any}"),
    ]
    found_all = ArchCheck.run(WrittenAny(dirs = ["scripts"]), ctx)
    rows_all = sort!([(finding.mod, finding.file, finding.symbol) for finding in found_all])
    src_path = joinpath("src", "OpenAny.jl")
    script_path = joinpath("scripts", "run.jl")
    @test rows_all == [
        (:Entry, script_path, "run_bounded"),
        (:Entry, script_path, "run_open"),
        (:OpenAny, src_path, "bounded_both"),
        (:OpenAny, src_path, "bounded_box"),
        (:OpenAny, src_path, "bounded_sub"),
        (:OpenAny, src_path, "bounded_super"),
        (:OpenAny, src_path, "bounded_vec"),
        (:OpenAny, src_path, "open_arg"),
        (:OpenAny, src_path, "open_core"),
        (:OpenAny, src_path, "open_vec"),
    ]
    declared_kinds = ArchCheck.kinds(WrittenAny())
    @test (:written_any => :advisory) in declared_kinds
end
