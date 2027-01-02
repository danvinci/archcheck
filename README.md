# ArchCheck

ArchCheck is an opinionated gate that finds layering, boundary, ownership, and inference faults in Julia packages using the language's own loader and compiler.

Every finding states a fact proved by the package's source, Julia's load record, or compiler inference. Nothing rests on a score, threshold, or confidence tier: fix a finding or report it to ArchCheck as a bug.

## Quickstart

```julia
using Pkg; Pkg.add(url = "https://github.com/danvinci/archcheck")
```

In `test/runtests.jl`:

```julia
using ArchCheck, MyPackage
ArchCheck.gate(MyPackage)
```

`gate` parses `src/` once and runs the default checks. It prints findings new since the last run and writes every finding as a JSON line to `test/out/architecture.jsonl`; pass `sarif_path` to also write a SARIF 2.1.0 log (or call `emit_sarif` directly). Any finding of an error kind throws; pass `error_kinds = (:dead_code,)` to promote advisory kinds. ArchCheck requires Julia 1.14 or later.

File parsing and static checks run in parallel when Julia starts with multiple threads, producing byte-identical findings at any thread count. `Pkg.test` inherits the parent's thread count, so run `julia --threads=auto --project -e 'using Pkg; Pkg.test()'`.

## What it checks

By default (`ArchCheck.CHECKS`), the gate enforces ten invariants:

- **Every source file is loaded code** (`Corpus`). Every file parses, and loaded code includes every file under `src/`. Include paths and target modules come from Julia's package cache; without a cache, the gate follows literal includes in active branches and flags missing files, computed paths, and unincluded modules.
- **Dependencies follow load order** (`ModuleBackEdges`, `ModuleCycles`, `FileBackEdges`, `Sinkable`, `FileSinkable`). Modules and files depend only on code loaded earlier, with no cycles. Passing `strict = true` holds nested modules to the same order toward enclosing modules. Definitions that depend only on lower layers report as `Sinkable` or `FileSinkable`.
- **Modules meet through published names** (`ReachesInternal`, `DeclaredModules`, `ForeignFields`). Source files, entry scripts, and unloaded extensions reach outside modules (Base and Core included) only through exported or `public` names. Each package module declares every sibling it reaches with `using` or `import`, and reads no field of another module's struct (`ForeignFields(dirs = ["scripts"])` extends field checks to indexed entry scripts). Own-package internal reads report as `reaches_own_internal`, external ones as `reaches_internal`; `ReachesInternal(allowed = (Base.Compiler, Base => (:RefValue,), "src/boundary.jl" => Base.Docs))` permits deliberate reads (whole-package or scoped to a file or directory prefix) and flags unused named or path-scoped entries as `stale_allowance`.
- **Imports are explicit and used** (`ImportedNames`). External names arrive through explicit import lists, and every imported binding is read, including methods defined on it.
- **Methods extend owned types or functions** (`ModulePiracy`). Methods on outside functions take at least one package-owned argument type; `strict = true` enforces ownership per module, and `allowed` accepts companion modules treated as own or `(file, symbol)` sites (unused entries report `stale_allowance`).
- **Exports and globals are owned, defined, and used** (`OwnerUniqueness`, `StaleExports`, `BlanketExports`, `VisibilityWidening`, `DeadCode`, `UndefinedGlobals`). Each exported or `public` name has a live definition, each exported name has one owner with no wholesale exports, and modules do not re-export or publish another module's binding at a wider visibility than its owner (`strict = true` includes enclosing parent modules); names marked only `public` are distinct from exports. Every package function is reached from an entry point (exports and `public` names count unless `public_is_entry = false`), and lowered methods read no undefined `GlobalRef` in their own module.
- **Types and dispatch stay concrete** (`AbstractFields`, `OpenReturns`, `BoxedCaptures`, `TypeBranches`, `UnboundTypeParameters`). Struct fields hold concrete types, judged per container element type and union member (`AbstractFields(allowed = (("src/parts.jl", :Assembly, :parts),))` permits deliberate open fields). Declared return types on Base and Core containers or records name their element types (`OpenReturns`). Closures box no captured local (`BoxedCaptures`), methods avoid runtime type tests on specialized parameters or multi-branch `if`/`elseif` type-test chains on locals (`TypeBranches`), and methods leave no read `where` type parameter unbound (`UnboundTypeParameters`).
- **Package dependencies are used and bounded** (`StaleDeps`, `DepsCompat`). Every `[deps]` entry outside `[weakdeps]` is imported in `src/` or recorded in package `requires`, and `julia`, `[deps]`, `[weakdeps]`, and `[extras]` declare `[compat]` bounds outside `[sources]` and stdlibs (`allowed` entries are checked for `stale_allowance`).
- **Every binding is read** (`UnusedBindings`: `unused_argument`, `unused_local`, `ignored_parameter`). Named arguments and locals are read, and no positional slot is ignored across every method of a function under one declared type. Leading `_` names, single-`throw` stubs, and names referenced by macro expansions are exempt.
- **Shapes and idioms stay simple** (`TupleReturns`, `TupleIterations`, `PairwiseConcat`, `ConstantKeyNamedTuples`, `ExpressionClones`, `LiteralTableClones`, `StorageOverloads`, `CartesianBreaks`, `SplitRecords`). Functions avoid bare tuples of three or more slots, `Iterators.flatten` over `Tuple` or `NamedTuple`, pairwise concatenation via `reduce(vcat/hcat, ...; init = ...)` or `foldl`/`foldr`, `NamedTuple(...)` over a comprehension or generator with a constant key, duplicated expressions or statement sequences across methods, `const` literal tables copied from `src/` into entry scripts, identical methods specialized on multiple array storage types, `break` statements inside multi-iterator `for a in A, b in B` loops, and one record split across several array arguments that a method grows together.

Configured rules join through `checks = (ArchCheck.CHECKS..., ...)`:

| Check | What it flags |
|---|---|
| `CallerAllowlist` | Reference to a listed symbol or resolved object (such as `Core.getfield`) outside its allowed definitions (or in load-time code), cited at first use; `dirs` extends checking to indexed entry scripts. |
| `Independent` | Reference between modules declared independent. |
| `DeclaredExtensions` | Method on another module's function left non-`public` by its owner or undocumented everywhere. |
| `ReaderSet` | Concrete subtype missing a method for a required reader. |
| `OptAnalysis` | Listed entry call whose inferred code performs runtime dispatch or boxes a local. |
| `InferredCalls` | Call matching no method at inferred argument types (`failing_call`), or a discarded pure non-throwing call (`dropped_value`). |
| `NamedTupleCrossings` | Top-level function returning a named tuple literal or `NamedTuple(...)` call that is exported or `public`, nests another named tuple across files, or is kept by another file without immediate destructuring (`allowed` permits exceptions). |
| `NamedTupleFields` | Concrete struct field whose declared type stores a `NamedTuple` (`allowed` permits exceptions). |
| `SentinelReturns` | Exported or `public` function returning a literal sentinel (`nothing`, `Inf`, `-Inf`, `NaN`, `missing`), optionally scoped to module subtrees; `include_private = true` also checks private functions with mixed or non-`nothing` sentinels (`allowed` permits exceptions). |
| `CatchBlocks` | `try ... catch` block intercepting exceptions (pure `try ... finally` stays quiet), reporting `binds` and `rethrows`, optionally scoped to module subtrees (`allowed` permits exceptions). |
| `FileWrites` | Write/append `open`, path-targeted `write`, `mktemp`, `mktempdir`, `mv`, `cp`, and path `pipeline` outside configured `stagers`, `allowed`, and `exempt_dirs`, with optional indexed `dirs`. |
| `MutableStructs` | Concrete `mutable struct` defined by the package, reporting its non-`const` field count, optionally scoped to module subtrees (`allowed` permits exceptions). |
| `MutableGlobals` | Defined non-`const` module binding owned by the package, reporting its declared binding type, optionally scoped to module subtrees (`allowed` permits exceptions). |
| `DynamicNamedTuples` | Read value of an unparameterized one-argument `NamedTuple(itr)` call without a type assertion (`allowed` permits exceptions). |
| `OpenAssertions` | Type assertion in a method body naming a parametric concrete type without its parameters (such as `::Vector` or `::Wrapper`). |
| `UnreadWaits` | Discarded `fetch`, task `wait` resolved through `entries`, `fetch`/`wait` passed to an unread call or `foreach`, or an `@sync` block. |
| `UntypedTaskResults` | Read value of `fetch(t)`, `fetch.(ts)`, `map(fetch, ts)`, or `asyncmap(...)` without a type assertion or typed comprehension. |
| `UntypedParses` | `JSON.parse` or `JSON.parsefile` call with no target type. |
| `UntypedInvokelatest` | Read value of `Base.invokelatest` (call or broadcast) without a type assertion or typed comprehension (`allowed` permits exceptions). |
| `UntypedNospecializeCalls` | Read value of a call or broadcast to a method's own `@nospecialize` parameter without a type assertion or typed comprehension (`allowed` permits exceptions). |
| `ClosureArguments` | Inline closure (`do`, `->`, `function (...)`, including `let`/`begin` wrappers) or local closure binding passed as a positional argument to a configured callee such as `ForwardDiff.derivative` (`allowed` permits exceptions). |
| `ClosureNamedTuples` | Named tuple literal holding a closure in a field (written inline or through a local) that a function returns, passes to a call, or stores outside its locals (`allowed` permits exceptions). |
| `UnionTupleSignatures` | Tuple parameter, keywords included, whose `Union`, abstract or unparameterized slots admit `max_combinations` (default 8) or more combinations of concrete types, with no `@nospecialize` (`allowed` permits exceptions). |
| `SpecializationBudget` | Definition a `workload` left compiled at more than `limit` (default 6) distinct signatures (`allowed` permits exceptions). |
| `UntypedValues` | Empty `[]`, `Dict()`, `Set()`, or `IdDict()` literal with no element type, in `src/` and any directory listed in `dirs`. |
| `WrittenAny` | Explicit `Any` written outside quoted code, including `<:Any` and `>:Any` type bounds, in `src/` and any directory listed in `dirs`. |
| `StringPayloads` | `Dict{String,V}` type with a non-`String` value type, in `src/` and any directory listed in `dirs`. |
| `GeneratorTuples` | `Tuple(x)` over a generator or comprehension where inference cannot determine tuple length. |
| `GeneratorReturns` | Top-level function returning a generator directly. |
| `ImportAllowlist` | Reference from a listed module's subtree to a package module outside its allowed subtrees (unused entries report `stale_allowance`). |
| `TakerAllowlist` | Method taking a closed type (or subtype/instance of it) outside the type's allowed definitions (`stale_allowance` on unused entries). |
| `HolderAllowlist` | Struct field storing a closed type (directly, as element, or as parameter) outside allowed holders (`stale_allowance` on unused entries). |
| `OwnTypeMethods` | Method defined by a listed module on its own function taking no argument or a foreign argument type. |
| `PublicDocstrings` | Public or exported type, function, or constant owned by the package without a non-empty docstring (enum values are covered by their type), plus optional wording checks (`max_length`, `single_line`, `allow_trailing_period`, `forbidden_chars`). |
| `SameFields` | Group of two or more concrete package structs declaring at least two fields with the same set of field names (`allowed` lists deliberate groups; unused or mismatched groups report `stale_allowance`). |
| `MethodAmbiguities` | Pair of methods matching a common call where neither is more specific, scoped to the package, `Base`, `Core`, and transitive dependencies (`ambiguous_bottom` and `allowed` with `stale_allowance`). |
| `ZeroAllocs` | Listed entry call whose LLVM IR allocates, dynamically dispatches, or calls an allocating runtime helper (`ignore_throw = true` by default; optional `AllocCheck` package extension loaded via `using AllocCheck`). |
| `JETCalls` | Listed entry call with an inference error reported by `JET.report_call` under `mode` (`:basic`, `:sound`, or `:typo`) and `target_modules` (optional `JET` package extension loaded via `using JET`). |

## Declared values

Register expensive or meaning-bearing values with `Derived(producer; key, cache, readers, converters)` and pass `gate(MyPackage; derived = (...))`. The gate checks that one function produces each value (`OneProducer`), its key identifies one evaluation (`CacheKeys`), callers go through the cache (`CachedCalls`), and only declared readers consume it (`DerivedReaders`).

## Methods a run never compiled

`UnreachedMethods` lists every package method left uncompiled after a `workload` runs:

```julia
ArchCheck.gate(MyPackage;
    checks = (ArchCheck.CHECKS..., UnreachedMethods()),
    workload = () -> MyPackage.main())
```

To reuse the test suite itself as the workload, run the gate at the end of `test/runtests.jl` with `PriorRun()`:

```julia
ArchCheck.gate(MyPackage;
    checks = (ArchCheck.CHECKS..., UnreachedMethods()),
    workload = PriorRun())
```

`PriorRun()` runs nothing extra and inspects the methods already compiled during the test run, including extensions loaded only by tests. Passing `entries` also counts methods reachable in the static method graph.

## Writing a check

Subtype `Check`, implement `ArchCheck.kinds` and `ArchCheck.run`, and pass the instance through `checks`. `run` receives a `Context` holding the shared `SourceIndex` (`ctx.index`), loaded modules, and workload observations. Call `ArchCheck.run(check, Context(MyPackage))` to run a single check directly; treat `Context` fields as internal to ArchCheck.
