# Architecture self-check: one reference graph over a package's src/, read at module and file zoom.
module ArchCheck

include("finding.jl")
include("julia_internals.jl")
include("syntax_nodes.jl")
include("syntax_sig.jl")
include("syntax.jl")
include("syntax_scope.jl")
include("syntax_calls.jl")
include("syntax_walk.jl")
include("layout.jl")
include("modrefs.jl")
include("load_branches.jl")
include("syntax_reads.jl")
include("load_order.jl")
include("graph.jl")
include("checks_ast.jl")
include("checks_reflect.jl")
include("checks_abstract_fields.jl")
include("checks_boxed_captures.jl")
include("callgraph.jl")
include("methodgraph.jl")
include("workload.jl")
include("derived.jl")
include("checks_load_order.jl")
include("checks_file.jl")
include("read_types.jl")
include("checks_fields.jl")
include("checks_interface.jl")
include("checks_unused_bindings.jl")
include("checks_branches.jl")
include("registry.jl")
include("checks_imports.jl")
include("checks_project.jl")
include("checks_piracy.jl")
include("checks_inferred.jl")
include("checks_overloads.jl")
include("checks_clones.jl")
include("checks_tuple_iterations.jl")
include("checked_roots.jl")
include("checks_untyped_values.jl")
include("checks_written_any.jl")
include("checks_string_payloads.jl")
include("checks_generator_tuples.jl")
include("checks_generator_returns.jl")
include("checks_named_tuples.jl")
include("checks_open_assertions.jl")
include("checks_undefined_globals.jl")
include("checks_pairwise_concat.jl")
include("checks_literal_table_clones.jl")
include("checks_reach.jl")
include("checks_opt.jl")
include("checks_ext.jl")
include("checks_derived.jl")
include("checks_waits.jl")
include("checks_untyped_task_results.jl")
include("checks_untyped_parses.jl")
include("checks_untyped_invokelatest.jl")
include("checks_untyped_nospecialize.jl")
include("checks_constant_key_named_tuples.jl")
include("checks_dynamic_named_tuples.jl")
include("checks_closure_arguments.jl")
include("checks_closure_named_tuples.jl")
include("checks_readers.jl")
include("checks_own_types.jl")
include("checks_import_allowlist.jl")
include("checks_taker_allowlist.jl")
include("checks_union_tuple_signatures.jl")
include("checks_specialization_budget.jl")
include("checks_holder_allowlist.jl")
include("checks_named_tuple_fields.jl")
include("checks_sentinel_returns.jl")
include("checks_cartesian_breaks.jl")
include("checks_catch_blocks.jl")
include("checks_file_writes.jl")
include("checks_mutable_structs.jl")
include("checks_mutable_globals.jl")
include("checks_split_records.jl")
include("checks_public_docstrings.jl")
include("checks_same_fields.jl")
include("checks_package.jl")
include("catalog.jl")
include("gate.jl")

# A name a caller writes is exported. A verb the caller qualifies stays public.
export Finding, emit_jsonl, emit_sarif, print_findings, print_architecture, render_evidence
export Check, Context
export Corpus, ModuleBackEdges, ModuleCycles, OwnerUniqueness, ModulePiracy
export FileBackEdges, FileSinkable, Sinkable, TupleReturns, TupleIterations, DeadCode, BlanketExports, StaleExports, VisibilityWidening
export ReachesInternal, DeclaredModules, DeclaredExtensions, ImportedNames
export ForeignFields, BoxedCaptures, UnusedBindings, AbstractFields, TypeBranches, StorageOverloads, ExpressionClones
export OneProducer, CacheKeys, CachedCalls, DerivedReaders
export CallerAllowlist, Independent, ReaderSet, InferredCalls, OptAnalysis, OptEntry
export ZeroAllocs, JETCalls
export UnreachedMethods, UnreadWaits, UntypedTaskResults, UntypedParses, UntypedInvokelatest
export UntypedNospecializeCalls, ClosureArguments
export SpecializationBudget, ClosureNamedTuples, UnionTupleSignatures
export UntypedValues, GeneratorTuples, GeneratorReturns, NamedTupleCrossings, OpenAssertions, OpenReturns
export NamedTupleFields, SentinelReturns, ConstantKeyNamedTuples, DynamicNamedTuples
export WrittenAny, StringPayloads
export OwnTypeMethods, ImportAllowlist, TakerAllowlist, HolderAllowlist
export UndefinedGlobals, PairwiseConcat, LiteralTableClones, CartesianBreaks, SplitRecords
export CatchBlocks, FileWrites, MutableStructs, MutableGlobals
export PublicDocstrings, SameFields
export UnboundTypeParameters, StaleDeps, DepsCompat, MethodAmbiguities
export Derived, PriorRun
export SourceIndex, FileNode, FileScan, MethodSite, CallSite, MethodGraph
export Observation
public gate, run, kinds, phase, CHECKS
public run_zero_allocs, run_jet_calls

include("precompile.jl")   # last: it gates the finished module

end # module ArchCheck
