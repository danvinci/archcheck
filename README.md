# ArchCheck

ArchCheck is an architecture gate for Julia packages that runs in the test suite. It checks how files and modules depend on each other, which names cross module boundaries, and where values are made and read.

Each finding states a fact the package's source, Julia's own load record or the compiler's inference proves. No finding rests on a score, a threshold or a confidence level, so a finding is either fixed or reported to ArchCheck as a bug.

## Quickstart

```julia
using Pkg; Pkg.add(url = "https://github.com/danvinci/archcheck")
```

Then, in `test/runtests.jl`:

```julia
using ArchCheck, MyPackage
ArchCheck.gate(MyPackage)
```

`gate` parses `src/` once and runs the default checks. It prints the findings new since the last run and writes every finding as a JSON line to `test/out/architecture.jsonl`. A finding of an error kind makes it throw; `error_kinds = (:dead_code,)` makes more kinds blocking. ArchCheck needs Julia 1.14 or later.

The gate parses files and runs its static checks in parallel when Julia has more than one thread, and its findings are byte-identical at any thread count. `Pkg.test` passes the parent's thread count on, so run `julia --threads=auto --project -e 'using Pkg; Pkg.test()'`.

## What it checks

By default (`ArchCheck.CHECKS`), the gate holds that:

- **Every source file is loaded code** (`Corpus`). Every file parses, and an include call in the loaded code names every `src/` file. The files a load includes, and the module each goes into, come from the record Julia keeps in the package's cache file. Without a cache file the gate follows the literal includes in the branches this Julia runs, and an include of a missing file or a computed path is a hole. A loaded module whose source the repository holds but no include reaches is a hole too.
- **Dependencies follow load order** (`ModuleBackEdges`, `ModuleCycles`, `FileBackEdges`). Modules and files depend only on what loads before them, with no cycles. A module may use the modules that enclose it; `strict = true` holds those to the order too. A definition that needs only lower layers is reported as one to move down (`Sinkable`, `FileSinkable`).
- **Modules meet through their published names** (`ReachesInternal`, `DeclaredModules`, `ForeignFields`). Code reaches any other module, Base and Core included, only through its exported or `public` names, in source, entry scripts and unloaded extensions alike. It declares each package module it reaches with a `using` or `import` line, and reads no field of a struct another module owns. A field read through an abstract annotation is reported only when every package struct declaring that field belongs to another module. A reach into one of the package's own modules, extensions included, is a `reaches_own_internal` and a reach into any other module a `reaches_internal`, so a package can make the first blocking alone. `ReachesInternal(allowed = (Base.Compiler, Base => (:RefValue,)))` names the outside modules, whole or by name, a package reads on purpose; an allowed name nothing reads is a `stale_allowance`.
- **Imports are explicit and used** (`ImportedNames`). A name read from outside comes through an import list rather than a bare `using`, and every name an import list binds is read, a method defined through it included.
- **Methods extend only what the package owns** (`ModulePiracy`). A method on an outside function takes a type the package owns; `strict = true` judges each module alone.
- **Exports are owned, defined and used** (`OwnerUniqueness`, `StaleExports`, `BlanketExports`, `DeadCode`). Each exported name has one owner and a definition, and nothing is exported wholesale. A module and the modules it encloses count as one owner, and a name only declared `public` is no export. Every function the package's loaded methods add to is used, with exported and `public` names counting as used unless `public_is_entry = false`.
- **Types and dispatch stay concrete** (`AbstractFields`, `BoxedCaptures`, `TypeBranches`). Struct fields have concrete types, judged by a container's own element types (`Vector{Vector{Any}}` is closed) and by each member of a union. `AbstractFields(allowed = (("src/parts.jl", :Assembly, :parts),))` names the fields a package stores open on purpose; an allowed field that is closed is a `stale_allowance`. Closures box no captured local, and dispatch picks a method's path rather than a runtime type test.
- **Every binding is read** (`UnusedBindings`: `unused_argument`, `unused_local`, `ignored_parameter`). Each argument and local a method names is read, and no position of a function is ignored by every method under one declared type. A name starting with `_` is exempt, and so is a stub, a method whose whole body is one `throw` call. A macro call counts a name as read when its expansion holds it, or when the expansion fails.
- **Shapes stay simple** (`TupleReturns`, `TupleIterations`, `ExpressionClones`, `StorageOverloads`). No function returns a bare tuple of three or more values, no flatten iterates a Tuple or NamedTuple, no expression or contiguous statement sequence is copied across methods, and no function takes the same values in two array storages.

Rules a package configures join through `checks = (ArchCheck.CHECKS..., ...)`:

| Check | A finding |
|---|---|
| `CallerAllowlist` | a reference to a listed function from a definition outside its allowed list, or from load-time code, cited at its first reference |
| `Independent` | a reference between modules declared independent |
| `DeclaredExtensions` | a method on another module's function that its owner leaves unmarked public, or undocumented in every module |
| `ReaderSet` | a concrete subtype no method of a required reader matches |
| `OptAnalysis` | a listed call whose inferred code dispatches at runtime or boxes a local |
| `InferredCalls` | a call no method matches at any argument type inference allows (`failing_call`), or a discarded call that writes nothing, cannot throw and returns a value at every argument its method accepts (`dropped_value`) |
| `NamedTupleCrossings` | a top-level function that hands back a named tuple literal another file keeps: a file of another module, or a file of its own module that does not destructure the result by name where the call lands; `allowed` lists the (file, function) pairs a package hands back as named tuples on purpose, and a pair naming no such function is a `stale_allowance` |
| `OpenAssertions` | a type assertion in a method body to a parametric concrete type written without its parameters, `fetch(task)::Wrapper` for `struct Wrapper{M}` or `::Vector`, which leaves the value abstract; an abstract type such as `::AbstractVector` is no finding |
| `UnreadWaits` | a discarded `fetch`, a `wait` the method graph's inference resolves to the wait on a task (needs `entries`), a `fetch` or `wait` passed to `foreach` or to a call whose value goes unread, or an `@sync` block |
| `UntypedTaskResults` | a read value of Base's `fetch(t)`, `fetch.(ts)`, `map(fetch, ts)` or `asyncmap(...)` that no type assertion on the call or typed comprehension around it gives an element type |
| `UntypedParses` | a call of JSON.jl's `parse` or `parsefile`, bare or qualified, given no target type, so every read of the value by key dispatches at run time |
| `UntypedInvokelatest` | a read value of `Base.invokelatest`, bare, qualified or broadcast, that no type assertion on the call or typed comprehension around it narrows from Any; `allowed` lists the (file, definition) pairs allowed to read an untyped `invokelatest` on purpose, and a pair with no such call is a `stale_allowance` |
| `UntypedValues` | an empty `[]`, `Dict()`, `Set()` or `IdDict()` with no element type, in `src/` and the directories `dirs` names |
| `GeneratorTuples` | a `Tuple(x)` call where `x` is a generator or comprehension, so inference cannot know the tuple's length (`ntuple(f, n)` builds it at a known length) |
| `GeneratorReturns` | a top-level function whose returned value, its body's tail or a `return`, is a generator, which a caller iterating it nests in its own, reported once at the definition |
| `ImportAllowlist` | a reference from a listed module's code, nested modules included, to a package module outside its own tree and the trees of the modules listed for it, or a listed module its tree references nowhere (`stale_allowance`) |
| `TakerAllowlist` | a method whose argument can hold a value of a listed type, a subtype or an instance of it, in a definition outside the type's allowed list, or an allowed definition that takes none (`stale_allowance`) |
| `HolderAllowlist` | a struct field whose stored type holds a listed type, directly or as an element or parameter, in a struct outside the type's allowed holders, or an allowed holder with no such field (`stale_allowance`) |
| `OwnTypeMethods` | a method a listed module defines on its own function that takes no argument, or an argument type the module does not define |

## Declared values

A package names its expensive or meaning-bearing values with `Derived(producer; key, cache, readers, converters)` and passes them as `gate(MyPackage; derived = (...))`. The gate then holds that one function produces each value (`OneProducer`), its key names one evaluation (`CacheKeys`), its callers write the cache (`CachedCalls`), and it reaches only its readers (`DerivedReaders`).

## Methods a run never compiled

`UnreachedMethods` reports each method of the package that a run left uncompiled. The run is a `workload`, a function the gate calls before it reads Julia's method table:

```julia
ArchCheck.gate(MyPackage;
    checks = (ArchCheck.CHECKS..., UnreachedMethods()),
    workload = () -> MyPackage.main())
```

The package's own test suite serves as the workload when the gate runs at the end of `test/runtests.jl`, after the tests:

```julia
ArchCheck.gate(MyPackage;
    checks = (ArchCheck.CHECKS..., UnreachedMethods()),
    workload = PriorRun())
```

`PriorRun()` runs nothing, so `UnreachedMethods` reports the methods the tests never compiled; a test that errors inside a testset still counts every method it ran. An extension whose trigger only the tests load is judged too, since the gate reads the modules loaded when it runs. With `entries`, a method that a call in the method graph can land on counts as reached.

## Writing a check

A check is a `Check` subtype with `ArchCheck.kinds` and `ArchCheck.run` methods, passed through `checks`. `run` reads a `Context`: the one parse of the package (`ctx.index`), its loaded modules, and what the workload did. `ArchCheck.run(check, Context(MyPackage))` runs one check alone. A `Context`'s fields are ArchCheck's internal records and change between versions.
