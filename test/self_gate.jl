# One configuration for the gate on the exhibit package, and the gate on this package.
# The test and the coordinator both include this file.

fixture_root = joinpath(@__DIR__, "fixtures")
push!(LOAD_PATH, fixture_root)
try
    using Exhibits
finally
    pop!(LOAD_PATH)
end

# A check with nothing in this package to point at, or one whose run throws on a file this configuration leaves unchanged.
const NOT_APPLICABLE = (
    (Independent, "the package is one module, so no pair of modules is independent"),
    (DeclaredExtensions, "the package is one module, so no module extends another's function"),
    (OwnTypeMethods, "the package is one module, whose functions take Base and Core types by design"),
    (ImportAllowlist, "the package is one module, so it reaches no other package module"),
    (TakerAllowlist, "no type of the package is closed to a list of definitions"),
    (HolderAllowlist, "no type of the package is closed to a list of holders"),
    (ClosureArguments, "no tag-sensitive callee is configured for this package"),
    (WrittenAny, "ArchCheck inspects arbitrary loaded Julia types and lowered CodeInfo arrays, which require Any"),
    (StringPayloads, "ArchCheck indexes parsed files and sites by repo-relative path strings"),
    (ZeroAllocs, "requires optional weakdep AllocCheck, which is not loaded in core Pkg.test()"),
    (JETCalls, "requires optional weakdep JET, which is not loaded in core Pkg.test()"),
)

function exhibit_workload()
    Exhibits.exercise()
    narrow = Int32(1)
    wide = Tuple{Any}
    exact = 1
    seam = Exhibits.Contracts.Seam(exact)
    invoke(Exhibits.Contracts.Seam, wide, narrow)
    Exhibits.run_logic(seam)
    wider = 1 + 1
    Exhibits.Shape.fresh_shelf(wider)
    Exhibits.Shape.touch_key(1)
    invoke(Exhibits.Low.Brick, wide, narrow)
    invoke(Exhibits.Shape.Tag, wide, narrow)
    invoke(Exhibits.Shape.PlainItem, wide, narrow)
    invoke(Exhibits.Shape.Loose, wide, narrow)
    invoke(Exhibits.Shape.MutableCounter, wide, narrow)
    pair = Tuple{Any, Any}
    invoke(Exhibits.Shape.Piece, pair, narrow, narrow)
    span = invoke(Exhibits.Shape.Span, pair, narrow, narrow)
    invoke(Exhibits.Shape.Shelf, wide, span)
    nothing
end

function exhibit_entries()
    ((Exhibits.exercise, Tuple{}),)
end

function exhibit_derived()
    declared = Derived(
        Exhibits.Shape.make_span;
        key = Exhibits.Shape.span_key,
        cache = :held,
        readers = (Exhibits.Shape.read_span,),
    )
    plain = Derived(Exhibits.Shape.plain_label)
    (declared, plain)
end

# The exhibits keep their modules apart, so the module rules run strict there.
const STRICT_RULES = (ModuleBackEdges, ModuleCycles, OwnerUniqueness, ModulePiracy, VisibilityWidening)

function exhibit_checks()
    active = Check[]
    for check in ArchCheck.CHECKS
        is_strict_rule = any(rule -> check isa rule, STRICT_RULES)
        is_replaced = is_strict_rule || check isa ForeignFields || check isa DepsCompat
        is_replaced || push!(active, check)
    end
    for rule in STRICT_RULES
        push!(active, rule(strict = true))
    end
    push!(active, DepsCompat(allowed = (:julia, :JSON)))
    push!(active, ForeignFields(dirs = ["scripts"]))
    allowed = (("src/shape/plants.jl", :allowed_call),)
    allowlist = CallerAllowlist((:guarded, Core.getfield), allowed; dirs = ["scripts"])
    push!(active, allowlist)
    push!(active, UnreadWaits())
    push!(active, Independent(:Low, :Shape))
    push!(active, DeclaredExtensions())
    readers = ((Exhibits.Shape.read_item, Tuple{}),)
    push!(active, ReaderSet(Exhibits.Shape.Item, readers))
    runtime = OptEntry(Exhibits.Shape.runtime_plant, Tuple{Function,Int})
    boxed = OptEntry(Exhibits.Shape.boxed_total, Tuple{Int})
    corpus = OptEntry[runtime, boxed]
    push!(active, OptAnalysis(corpus))
    push!(active, UnreachedMethods())
    push!(active, UntypedValues())
    push!(active, WrittenAny())
    push!(active, StringPayloads())
    push!(active, GeneratorTuples())
    push!(active, GeneratorReturns())
    push!(active, NamedTupleCrossings())
    push!(active, NamedTupleFields())
    push!(active, SentinelReturns())
    push!(active, CatchBlocks())
    push!(active, FileWrites(stagers = (:staged_write,), dirs = ["scripts"]))
    push!(active, MutableStructs())
    push!(active, MutableGlobals())
    push!(active, DynamicNamedTuples())
    push!(active, OpenAssertions())
    push!(active, UntypedTaskResults())
    push!(active, UntypedParses())
    push!(active, UntypedInvokelatest())
    push!(active, UntypedNospecializeCalls())
    push!(active, ClosureArguments((Exhibits.Shape.tagged_eval,)))
    push!(active, ClosureNamedTuples())
    push!(active, UnionTupleSignatures())
    push!(active, SpecializationBudget())
    push!(active, OwnTypeMethods(Exhibits.Contracts))
    push!(active, ImportAllowlist(Exhibits.Contracts => ()))
    takers = (("src/contracts/Contracts.jl", :scaled), ("src/contracts/Contracts.jl", :run_logic))
    push!(active, TakerAllowlist(Exhibits.Contracts.Seam => takers))
    push!(active, HolderAllowlist(Exhibits.Shape.Span => ()))
    Tuple(active)
end

function run_exhibit_gate(report_path, io)
    checks = exhibit_checks()
    entries = exhibit_entries()
    derived = exhibit_derived()
    scripts = joinpath(pkgdir(Exhibits), "scripts")
    caught = try
        ArchCheck.gate(Exhibits;
            report_path = report_path,
            io = io,
            checks = checks,
            entries = entries,
            derived = derived,
            workload = exhibit_workload,
            entry_dirs = [scripts],
        )
        nothing
    catch err
        err
    end
    isnothing(caught) && return nothing
    caught isa ErrorException || throw(caught)
    occursin("architecture gate RED", caught.msg) || throw(caught)
    nothing
end

function exhibit_gate(; report_path, io)
    run_exhibit_gate(report_path, io)
end

# The public calls a caller makes, with any keywords.
function self_entries()
    gate_call = (Core.kwcall, Tuple{NamedTuple, typeof(ArchCheck.gate), Module})
    context_call = (Core.kwcall, Tuple{NamedTuple, Type{Context}, Module})
    (gate_call, context_call)
end

# The index build and one check run, entered through the public calls a caller makes.
function self_opt()
    index_entry = OptEntry(Context, Tuple{Module})
    check_types = Tuple{Corpus, Context{Tuple{}}}
    check_entry = OptEntry(ArchCheck.run, check_types)
    entries = OptEntry[index_entry, check_entry]
    OptAnalysis(entries)
end

# Each file parses once, through the one cache.
function parse_sites()
    callees = (:parseall, :parse_file)
    allowed = (("src/syntax.jl", :parse_file), ("src/syntax.jl", :parsed_tree))
    CallerAllowlist(callees, allowed)
end

# The sites that run inference, each asking a question the others do not answer.
function inference_sites()
    callees = (:typeinf, :typeinf_frame, :inference_frame, :code_typed, :code_typed_by_type, :return_types, :report_opt)
    allowed = (
        ("src/julia_internals.jl", :inference_frame),
        ("src/methodgraph.jl", :expand_instance!),
        ("src/methodgraph.jl", :merge_declared_calls!),
        ("src/checks_opt.jl", :opt_counts),
        ("src/julia_internals.jl", :inferred_return_types),
    )
    CallerAllowlist(callees, allowed)
end

# A `ccall` is syntax rather than a qualified name, so no reach names it: only the boundary file writes one
function internal_sites()
    # The image gate names `ccall` to guard it, which counts as a reference
    names_ccall = (("src/precompile.jl", :precompile_checks),)
    CallerAllowlist((:ccall, Symbol("@ccall")), names_ccall, ("src/julia_internals.jl",))
end

# The internals ArchCheck reads on purpose, each opened only to the files that read it
const READ_INTERNALS = (
    "src/julia_internals.jl" => (Base, Core, Base.Compiler, Base.IRShow, Base.Docs, Base.Filesystem => (:open,)),
    # The lowered and typed code, method and type objects the analyses outside the boundary file read by name
    "src" => (
        Core => (:Box, :Builtin, :CodeInfo, :CodeInstance, :Const, :GeneratedFunctionStub, :GotoIfNot,
                 :IntrinsicFunction, :MethodInstance, :MethodMatch, :ReturnNode, :SSAValue, :SimpleVector,
                 :SlotNumber, :TypeName, :Typeof, :TypeofVararg, :_apply_iterate, :kwcall, :svec),
        Base => (:AbstractCmd, :JuliaSyntax, :RefValue, :SizeUnknown, :SyntaxGeneratedFunctionStub),
    ),
    "src/checks_boxed_captures.jl" => (Base => (:uncompressed_ast,),),
    "src/checks_undefined_globals.jl" => (Base => (:uncompressed_ast,),),
    "src/read_types.jl" => (Base => (:uncompressed_ast,),),
    "src/precompile.jl" => (Base => (:Compiler, :IRShow),),
    "test/fixtures/Exhibits/src/low/Low.jl" => (Core => (:eval,),),
    "test/names/interface_tests.jl" => (Base => (:Compiler,),),
    "test/names/piracy_tests.jl" => (Base => (:RefValue,), Core => (:kwcall,)),
    "test/runtests.jl" => (Base => (:JuliaSyntax,), Core => (:eval,)),
    "test/self_gate.jl" => (Base => (:Compiler, :IRShow), Core => (:kwcall,), Exhibits, Exhibits.Shape,
                            Exhibits.Contracts),
    "test/values/reach_tests.jl" => (Base => (:include,),),
    "test/values/self_check_tests.jl" => (Base => (:unwrap_unionall,), Base.Docs => (:Binding, :meta)),
)

# Extension internals loaded into this process are allowed only for the extension file that reads them
function read_internals()
    allowances = Any[READ_INTERNALS...]
    jet_ext = Base.get_extension(ArchCheck, :ArchCheckJETExt)
    if !isnothing(jet_ext)
        jet = getfield(jet_ext, :JET)
        if getfield(jet, :JET_AVAILABLE)
            push!(allowances, "ext/ArchCheckJETExt.jl" => (jet => (:get_reports, :JETInterface),))
        end
    end
    Tuple(allowances)
end

# A type or callable the scan reads off the analysed code can be any value, so the structs holding one stay open
const OPEN_TYPE_FIELDS = (
    ("src/read_types.jl", :IteratedStep, :source),
    ("src/read_types.jl", :TupleStep, :source),
    ("src/read_types.jl", :Deferred, :result),
    ("src/checks_readers.jl", :DerivedItem, :producer),
    ("src/checks_readers.jl", :DerivedItem, :readers),
    ("src/checks_readers.jl", :DerivedItem, :converters),
)

# Deliberate exception handlers and mutable state inside ArchCheck itself
const ARCHCHECK_CATCHES = (
    ("src/finding.jl", :previous_fingerprints),
    ("src/julia_internals.jl", :binding_owner),
    ("src/julia_internals.jl", :script_edition),
    ("src/syntax.jl", :parse_file),
    ("src/syntax.jl", :task_result),
    ("src/read_types.jl", :apply_parameters),
    ("src/checks_unused_bindings.jl", :macro_expansion),
)

const ARCHCHECK_MUTABLES = (
    ("src/read_types.jl", :Deferred),
    ("src/checks_clones.jl", :MixState),
    ("src/layout.jl", :IncludeRecord),
    ("src/graph.jl", :IndexBuild),
    ("src/graph.jl", :LoadUnit),
)

function static_checks()
    active = Check[]
    for check in ArchCheck.CHECKS
        check isa ReachesInternal && continue
        check isa AbstractFields && continue
        push!(active, check)
    end
    internals = read_internals()
    reaches_check = ReachesInternal(allowed = internals)
    push!(active, reaches_check)
    push!(active, AbstractFields(allowed = OPEN_TYPE_FIELDS))
    push!(active, parse_sites())
    push!(active, inference_sites())
    push!(active, internal_sites())
    push!(active, UnreadWaits())
    push!(active, InferredCalls())
    push!(active, UntypedValues())
    push!(active, GeneratorTuples())
    push!(active, GeneratorReturns())
    push!(active, NamedTupleCrossings())
    push!(active, NamedTupleFields())
    push!(active, SentinelReturns(allowed = (("src/workload.jl", :PriorRun),)))
    push!(active, CatchBlocks(allowed = ARCHCHECK_CATCHES))
    push!(active, FileWrites(allowed = (("src/gate.jl", :write_report),), exempt_dirs = ("src/precompile.jl",)))
    push!(active, MutableStructs(allowed = ARCHCHECK_MUTABLES))
    push!(active, MutableGlobals())
    push!(active, DynamicNamedTuples())
    push!(active, OpenAssertions())
    push!(active, UntypedTaskResults())
    push!(active, UntypedParses())
    push!(active, UntypedInvokelatest())
    push!(active, UntypedNospecializeCalls())
    push!(active, ClosureNamedTuples())
    push!(active, UnionTupleSignatures())
    push!(active, PublicDocstrings())
    push!(active, SameFields(allowed = ((CatchBlocks, MutableGlobals, MutableStructs),)))
    push!(active, MethodAmbiguities())
    readers = ((ArchCheck.run, Tuple{Any}), (ArchCheck.kinds, Tuple{}))
    push!(active, ReaderSet(Check, readers))
    push!(active, self_opt())
    Tuple(active)
end

function self_checks()
    static = static_checks()
    (static..., UnreachedMethods(), SpecializationBudget())
end

# The tests are an entry dir, so they too may reach only exported and public names.
function self_gate(; report_path, io)
    checks = self_checks()
    entries = self_entries()
    tests = joinpath(pkgdir(ArchCheck), "test")
    ArchCheck.gate(ArchCheck;
        report_path = report_path,
        io = io,
        checks = checks,
        entries = entries,
        workload = exhibit_gate_quiet,
        entry_dirs = [tests],
    )
end

function exhibit_gate_quiet()
    report = joinpath(mktempdir(), "exhibits.jsonl")
    run_exhibit_gate(report, devnull)
    nothing
end
