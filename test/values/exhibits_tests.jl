# One real package, every shipped finding kind, nothing else.

gate_file = joinpath(@__DIR__, "..", "self_gate.jl")
if !isdefined(@__MODULE__, :exhibit_gate)
    include(gate_file)
end

const PLANTED = Set{Tuple{String,String,String}}([
    ("abstract_field", "src/shape/plants.jl", "Loose.value"),
    ("abstract_field", "src/shape/plants.jl", "OpenBox.rows"),
    ("abstract_field", "src/shape/plants.jl", "OpenBox.slot"),
    ("back_edge", "src/low/Low.jl", "Low"),
    ("back_edge", "src/low/Low.jl", "Shape"),
    ("blanket_export", "src/shape/Shape.jl", ""),
    ("boxed_capture", "src/shape/plants.jl", "boxed_total"),
    ("cache_key", "src/shape/derived.jl", "make_span"),
    ("closure_argument", "src/shape/plants.jl", "closure_tagged"),
    ("closure_named_tuple", "src/shape/plants.jl", "closure_record"),
    ("constant_key_named_tuple", "src/shape/plants.jl", "constant_key_record"),
    ("cycle", "", ""),
    ("dead_code", "src/shape/plants.jl", "never_called"),
    ("duplicate_owner", "", "twin_name"),
    ("dynamic_named_tuple", "src/shape/plants.jl", "dynamic_record"),
    ("expression_clone", "src/shape/clones.jl", "clone_left"),
    ("extract_candidate", "src/shape/sinks.jl", ""),
    ("file_backedge", "src/shape/rank.jl", "src/shape/later.jl"),
    ("file_sinkable", "src/shape/plants.jl", "sink_home"),
    ("implicit_import", "src/shape/Shape.jl", "shuffle"),
    ("generator_return", "src/shape/plants.jl", "lazy_steps"),
    ("generator_tuple", "src/shape/plants.jl", "counted_steps"),
    ("foreign_argument", "src/contracts/Contracts.jl", "scaled"),
    ("foreign_field", "src/shape/plants.jl", "Low.Block.width"),
    ("foreign_field", "src/shape/plants.jl", "Low.Brick.width"),
    ("inferred_box", "src/shape/plants.jl", "boxed_total(::Int64)"),
    ("missing_include", "src/shape/Shape.jl", "absent_piece.jl"),
    ("module_piracy", "src/shape/plants.jl", "identity"),
    ("named_tuple_crossing", "src/shape/plants.jl", "make_record"),
    ("named_tuple_field", "src/shape/plants.jl", "RecordBox.entry"),
    ("nonliteral_include", "src/shape/Shape.jl", ""),
    ("open_assertion", "src/shape/plants.jl", "open_hold"),
    ("private_extension", "src/shape/plants.jl", "Low.extend_me"),
    ("reaches_internal", "src/low/Low.jl", "Core.eval"),
    ("reaches_own_internal", "src/shape/Shape.jl", "Low._secret"),
    ("reaches_own_internal", "src/shape/plants.jl", "Low.extend_me"),
    ("reaches_own_internal", "src/shape/workload.jl", "Low.extend_me"),
    ("reader_set", "src/shape/plants.jl", "PlainItem.read_item"),
    ("runtime_dispatch", "src/shape/plants.jl", "boxed_total(::Int64)"),
    ("runtime_dispatch", "src/shape/plants.jl", "runtime_plant(::Function, ::Int64)"),
    ("second_producer", "src/shape/derived.jl", "again_span"),
    ("sentinel_return", "src/shape/plants.jl", "sentinel_miss"),
    ("sibling_edge", "src/low/Low.jl", "Shape"),
    ("sibling_edge", "src/shape/Shape.jl", "Low"),
    ("sibling_edge", "src/shape/plants.jl", "Low"),
    ("sibling_edge", "src/shape/sinks.jl", "Low"),
    ("sibling_edge", "src/shape/workload.jl", "Low"),
    ("sinkable", "src/shape/sinks.jl", "sink_a"),
    ("sinkable", "src/shape/sinks.jl", "sink_b"),
    ("sinkable", "src/shape/sinks.jl", "sink_c"),
    ("specialization_budget", "src/shape/plants.jl", "wide_echo"),
    ("stale_export", "src/Exhibits.jl", "not_here"),
    ("stale_import", "src/Exhibits.jl", "Brick"),
    ("stale_import", "src/Exhibits.jl", "exercise"),
    ("stale_import", "src/Exhibits.jl", "run_logic"),
    ("stale_export", "src/shape/Shape.jl", "never_defined"),
    ("storage_overload", "src/shape/plants.jl", "store_copy"),
    ("string_payload", "src/shape/plants.jl", "string_record"),
    ("tuple_iteration", "src/shape/plants.jl", "flat_parts"),
    ("tuple_return", "src/shape/plants.jl", "triple"),
    ("type_branch", "src/shape/plants.jl", "pick_type:value"),
    ("uncached_call", "src/shape/derived.jl", "skip_store"),
    ("undeclared_module", "src/contracts/Contracts.jl", "Low"),
    ("undeclared_module", "src/low/Low.jl", "Shape"),
    ("union_tuple_signature", "src/shape/plants.jl", "mixed_corners"),
    ("unlisted_caller", "src/shape/plants.jl", "stray_call"),
    ("unlisted_holder", "src/shape/derived.jl", "Shelf.held"),
    ("unlisted_import", "src/contracts/Contracts.jl", "Low"),
    ("unlisted_taker", "src/contracts/Contracts.jl", "borrow_low"),
    ("unlisted_reader", "src/shape/derived.jl", "store_span"),
    ("unlisted_reader", "src/shape/workload.jl", "exercise"),
    ("unparsed", "scripts/broken.jl", ""),
    ("unranked_file", "src/low/forgotten.jl", ""),
    ("unranked_module", "src/low/Low.jl", "Hidden"),
    ("ignored_parameter", "src/shape/sinks.jl", "sink_a:1"),
    ("ignored_parameter", "src/shape/sinks.jl", "sink_b:1"),
    ("ignored_parameter", "src/shape/sinks.jl", "sink_c:1"),
    ("untyped_invokelatest", "src/shape/plants.jl", "call_latest"),
    ("untyped_nospecialize_call", "src/shape/plants.jl", "call_unspecialized"),
    ("untyped_parse", "src/shape/plants.jl", "read_report"),
    ("untyped_task_result", "src/shape/joins.jl", "joined"),
    ("untyped_value", "src/shape/plants.jl", "open_list"),
    ("unused_argument", "src/shape/plants.jl", "Base.identity:choice"),
    ("unused_argument", "src/shape/plants.jl", "Base.identity:marker"),
    ("unused_argument", "src/shape/plants.jl", "Base.identity:tail"),
    ("unused_argument", "src/shape/plants.jl", "Base.identity:text"),
    ("unused_argument", "src/shape/sinks.jl", "sink_a:brick"),
    ("unused_argument", "src/shape/sinks.jl", "sink_b:brick"),
    ("unused_argument", "src/shape/sinks.jl", "sink_c:brick"),
    ("unreached_method", "src/shape/plants.jl", "never_called"),
    ("unread_wait", "src/shape/joins.jl", "drops"),
    ("written_any", "src/shape/plants.jl", "open_any"),
])

@testset "exhibits: the gate reports the planted set" begin
    report = joinpath(mktempdir(), "exhibits.jsonl")
    quiet = IOBuffer()
    exhibit_gate(; report_path = report, io = quiet)
    lines = readlines(report)
    got = Set{Tuple{String,String,String}}()
    for line in lines
        record = JSON.parse(line)
        row = (record["kind"], record["file"], record["symbol"])
        push!(got, row)
    end
    @test got == PLANTED
end
