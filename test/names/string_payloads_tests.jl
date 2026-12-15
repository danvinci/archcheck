# Dict{String,V} with a non-String value type is a finding, in src/ and any extra dirs

const PAYLOADS = load_package("Payloads", """
untyped_payload() = Dict{String,Any}()
typed_payload() = Dict{String,Int}()
qualified_payload() = Base.Dict{Base.String,Float64}()
config_map() = Dict{String,String}()
qualified_config() = Base.Dict{String,Base.String}()
symbol_map() = Dict{Symbol,Int}()
quoted_payload() = :(Dict{String,Int})
""")

@testset "Dict{String,V} with non-String value is flagged while Dict{String,String} and Symbol keys stay quiet" begin
    script_dir = joinpath(PAYLOADS.root, "scripts")
    mkpath(script_dir)
    write(joinpath(script_dir, "load.jl"), "read_raw() = Dict{String,Vector{Int}}()\nread_cfg() = Dict{String,String}()\n")
    ctx = case_context(PAYLOADS)
    found_src = ArchCheck.run(StringPayloads(), ctx)
    rows_src = evidence_rows(found_src, :type)
    @test rows_src == [(:string_payload, "qualified_payload", "Base.Dict{Base.String,Float64}"),
                       (:string_payload, "typed_payload", "Dict{String,Int}"),
                       (:string_payload, "untyped_payload", "Dict{String,Any}")]
    found_all = ArchCheck.run(StringPayloads(dirs = ["scripts"]), ctx)
    rows_all = sort!([(finding.mod, finding.file, finding.symbol) for finding in found_all])
    src_path = joinpath("src", "Payloads.jl")
    script_path = joinpath("scripts", "load.jl")
    @test rows_all == [(:Entry, script_path, "read_raw"),
                       (:Payloads, src_path, "qualified_payload"),
                       (:Payloads, src_path, "typed_payload"),
                       (:Payloads, src_path, "untyped_payload")]
    declared_kinds = ArchCheck.kinds(StringPayloads())
    @test (:string_payload => :advisory) in declared_kinds
end
