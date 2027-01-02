# ArchCheck

Layering, boundary, ownership, and inference faults in Julia packages.

ArchCheck runs inside your test suite (and in `precompile.jl` if you want a red gate to fail `using`). Every finding is a fact proved by Julia's loader, reflection, lowered IR, or compiler inference. There are no scores, thresholds, or confidence tiers: fix a finding, allowlist it explicitly (unused allowances fail), or report it as a bug. Requires Julia 1.14+.

## Quickstart

```julia
using Pkg; Pkg.add(url = "https://github.com/danvinci/archcheck")
```

In `test/runtests.jl` (run with `julia --threads=auto --project -e 'using Pkg; Pkg.test()'`):

```julia
using ArchCheck, MyPackage

ArchCheck.gate(MyPackage)
```

Configured call (adding opt-in checks, promoting advisories to errors, and checking compiled reach over the test run):

```julia
ArchCheck.gate(MyPackage;
    checks = (ArchCheck.CHECKS..., MethodAmbiguities(), UnreachedMethods()),
    error_kinds = (:dead_code, :stale_dep),
    workload = PriorRun(),
)
```

`gate` parses `src/` once in parallel (byte-identical at any thread count), writes JSONL to `test/out/architecture.jsonl` (pass `sarif_path` to also write SARIF for GitHub Code Scanning), prints the delta against the last run, and throws on any error finding:

```text
architecture   2 findings   new 2   fixed 1   standing 0

  NEW
    [x] Solver      stale_export    src/Solver.jl:1:old_api  -  exported name is never defined
    [ ] Solver      foreign_field   src/solver.jl:42:State.Box.secret  -  reads a field of a struct another module owns
                        receiver box  declared field

  standing error      stale_export 1
  standing advisory   foreign_field 1
```

## Alongside other Julia tools

ArchCheck depends only on `JSON` and covers the provable checks of `Aqua` (`StaleExports`, `ModulePiracy`, `UnboundTypeParameters`, `StaleDeps`, `DepsCompat`, `MethodAmbiguities`) and `ExplicitImports` (`ImportedNames`, `ReachesInternal`, `DeclaredModules`) natively on its single parse, while adding layering, field privacy, ownership, and value-flow checks. Optional `[weakdeps]` extensions integrate `AllocCheck` (`ZeroAllocs`) and `JET` (`JETCalls`) when those packages are loaded.

## Checks

Default checks run in `ArchCheck.CHECKS`; add opt-in checks through `gate(...; checks = (ArchCheck.CHECKS..., ...))`. Checks that take `allowed` fail with `stale_allowance` when an allowance goes unused.

### Layering and load order

| Check | Mode | Flags |
|---|---|---|
| `Corpus` | default | Missing, unparseable, or unincluded files under `src/`. |
| `ModuleBackEdges` | default | References to modules loaded later (`strict = true` includes parent modules). |
| `ModuleCycles` | default | Dependency cycles between modules (`strict = true` includes parent modules). |
| `FileBackEdges` | default | References to definitions in files included later. |
| `Sinkable` | default | Definitions that only use lower-ranked modules and can move down. |
| `FileSinkable` | default | Definitions that only use earlier-included files and can move earlier. |
| `Independent` | opt-in | References between modules declared independent. |

### Boundaries and interfaces

| Check | Mode | Flags |
|---|---|---|
| `ReachesInternal` | default | Uses of non-public names in outside or sibling modules (`allowed` accepts file/dir prefixes). |
| `DeclaredModules` | default | Cross-module references without an explicit `using` or `import`. |
| `ImportedNames` | default | Implicit or unused imports from outside modules. |
| `ForeignFields` | default | Reads of struct fields owned by another module (`dirs` adds entry scripts). |
| `ModulePiracy` | default | Methods on outside functions with no package-owned argument (`strict`, `allowed`). |
| `VisibilityWidening` | default | Re-exporting or publishing another module's binding at wider visibility (`strict`). |
| `BlanketExports` | default | Wholesale exports built with `names(...; all = true)`. |
| `DeclaredExtensions` | opt-in | Methods on another module's function left non-public or undocumented. |
| `PublicDocstrings` | opt-in | Exported or `public` bindings without docstrings (plus optional wording rules). |
| `CallerAllowlist` | opt-in | Calls to a guarded symbol outside allowed definitions or directories. |
| `ImportAllowlist` | opt-in | References from a module subtree to modules outside its allowed list. |
| `TakerAllowlist` | opt-in | Methods accepting a closed type outside allowed definitions. |
| `HolderAllowlist` | opt-in | Struct fields storing a closed type outside allowed structs. |
| `OwnTypeMethods` | opt-in | Methods on a module's own function that take no type owned by that module. |
| `FileWrites` | opt-in | Raw file writes, opens, moves, copies, temps, and path pipelines outside configured stagers. |
| `NamedTupleCrossings` | opt-in | Public or cross-file functions returning named tuples that callers keep without destructuring. |
| `SentinelReturns` | opt-in | Exported or `public` functions returning `nothing`, `Inf`, `NaN`, or `missing` (`include_private`). |
| `CatchBlocks` | opt-in | `try ... catch` blocks (`try ... finally` is ignored). |
| `ReaderSet` | opt-in | Concrete subtypes missing a required method. |

### Ownership, dependencies, and dead code

| Check | Mode | Flags |
|---|---|---|
| `OwnerUniqueness` | default | Two modules exporting the same name with different bindings (`strict`). |
| `StaleExports` | default | Exported or `public` names with no definition. |
| `DeadCode` | default | Package functions unreachable from exports or `public` entries. |
| `UnusedBindings` | default | Unread arguments, locals, and positional slots ignored across every method. |
| `UndefinedGlobals` | default | Lowered methods reading an undefined global in their own module. |
| `StaleDeps` | default | `[deps]` outside `[weakdeps]` neither imported in `src/` nor recorded in cache `requires`. |
| `DepsCompat` | default | Missing `[compat]` bounds for `julia`, `[deps]`, `[weakdeps]`, or `[extras]` (skips `[sources]` and stdlibs). |
| `OneProducer` | default | Multiple functions producing the same `Derived` value. |
| `CacheKeys` | default | `Derived` cache keys that do not identify a single evaluation. |
| `CachedCalls` | default | Callers bypassing the declared cache for a `Derived` value. |
| `DerivedReaders` | default | Undeclared readers consuming a `Derived` value. |
| `UnreachedMethods` | opt-in | Package methods never compiled during `workload` or `PriorRun()`. |
| `UnreadWaits` | opt-in | Discarded `fetch` or task `wait` calls, or unawaited tasks. |

### Types and inference

| Check | Mode | Flags |
|---|---|---|
| `AbstractFields` | default | Struct fields with abstract types, element types, or union members (`allowed`). |
| `OpenReturns` | default | Declared container return types missing type parameters (such as `::Vector`). |
| `BoxedCaptures` | default | Closures boxing a captured local variable. |
| `TypeBranches` | default | Runtime `isa` checks on specialized parameters or multi-branch type-test chains. |
| `UnboundTypeParameters` | default | Methods that leave a `where` parameter unbound on some calls and read it. |
| `MethodAmbiguities` | opt-in | Ambiguous method pairs scoped to the package, `Base`, `Core`, and transitive dependencies. |
| `OptAnalysis` | opt-in | Listed entry calls whose inferred code hits runtime dispatch or a boxed local. |
| `InferredCalls` | opt-in | Calls matching no method at inferred types, or discarded pure non-throwing calls. |
| `SpecializationBudget` | opt-in | Definitions compiled at more than `limit` (default 6) distinct signatures under a workload. |
| `UnionTupleSignatures` | opt-in | Tuple parameters admitting `max_combinations` (default 8) or more concrete specializations. |
| `OpenAssertions` | opt-in | Type assertions missing parameters on parametric concrete types (such as `::Vector`). |
| `UntypedValues` | opt-in | Untyped empty literals (`[]`, `Dict()`, `Set()`, `IdDict()`). |
| `WrittenAny` | opt-in | Explicit `Any` written outside quoted code. |
| `StringPayloads` | opt-in | `Dict{String,V}` types with non-`String` values. |
| `UntypedTaskResults` | opt-in | `fetch` or `asyncmap` results read without a type assertion. |
| `UntypedParses` | opt-in | `JSON.parse` or `JSON.parsefile` calls with no target type. |
| `UntypedInvokelatest` | opt-in | `Base.invokelatest` results read without a type assertion. |
| `UntypedNospecializeCalls` | opt-in | Calls to `@nospecialize` parameters read without a type assertion. |
| `DynamicNamedTuples` | opt-in | One-argument `NamedTuple(itr)` results read without a type assertion. |
| `NamedTupleFields` | opt-in | Concrete struct fields storing a `NamedTuple`. |
| `ClosureArguments` | opt-in | Closures passed to configured tag-sensitive callees (such as `ForwardDiff.derivative`). |
| `ClosureNamedTuples` | opt-in | Named tuples holding closures that escape their local scope. |
| `GeneratorTuples` | opt-in | `Tuple(gen)` calls whose length inference cannot determine. |
| `ZeroAllocs` | ext (`AllocCheck`) | Listed entry calls whose LLVM IR allocates or dynamically dispatches. |
| `JETCalls` | ext (`JET`) | Listed entry calls with inference errors from `JET.report_call`. |

### Code shapes and mutation

| Check | Mode | Flags |
|---|---|---|
| `TupleReturns` | default | Functions returning bare tuples of three or more elements. |
| `TupleIterations` | default | `Iterators.flatten` over a `Tuple` or `NamedTuple`. |
| `PairwiseConcat` | default | Quadratic `reduce(vcat/hcat, ...; init)` or `foldl`/`foldr` concatenation. |
| `ConstantKeyNamedTuples` | default | `NamedTuple(...)` built from a comprehension with a constant key. |
| `CartesianBreaks` | default | `break` inside multi-iterator `for a in A, b in B` loops. |
| `StorageOverloads` | default | Identical methods duplicated across multiple array storage types. |
| `SplitRecords` | default | Parallel array arguments grown together instead of one struct. |
| `ExpressionClones` | default | Duplicated expressions or statement blocks across methods. |
| `LiteralTableClones` | default | Constant literal tables copied from `src/` into entry scripts. |
| `GeneratorReturns` | opt-in | Top-level functions returning a generator directly. |
| `MutableStructs` | opt-in | Concrete `mutable struct` definitions. |
| `MutableGlobals` | opt-in | Non-`const` module bindings. |
| `SameFields` | opt-in | Multiple concrete structs declaring the same set of two or more fields. |

## Workloads, derived values, and extensions

**Workloads (`PriorRun`, `UnreachedMethods`, `SpecializationBudget`).** Pass `workload = () -> MyPackage.main()` to run code before method-table checks, or `workload = PriorRun()` at the end of `test/runtests.jl` to inspect what the test suite already compiled (including test-loaded extensions). Passing `entries = ((MyPackage.solve, Tuple{Model}),)` also counts methods reachable in the static call graph.

**Derived values (`Derived`).** Pass `derived = (Derived(build_mesh; key = mesh_key, cache = :meshes, readers = (solve,)),)` to enforce a single producer (`OneProducer`), unique cache keys (`CacheKeys`), cached callers (`CachedCalls`), and declared readers (`DerivedReaders`).

**Optional extensions (`AllocCheck`, `JET`).** Load the package first so its extension activates, then add the check to `checks`:

```julia
using AllocCheck, JET
ArchCheck.gate(MyPackage; checks = (
    ArchCheck.CHECKS...,
    ZeroAllocs(((MyPackage.step, Tuple{Vector{Float64}}),)),
    JETCalls(((MyPackage.solve, Tuple{MyPackage.Model}),)),
))
```

## Writing a check

Subtype `Check`, implement `ArchCheck.kinds` and `ArchCheck.run(check, ctx)`, and pass it in `checks`. Call `ArchCheck.run(check, Context(MyPackage))` to run one check on its own.
