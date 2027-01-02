# The Julia internals ArchCheck reads where 1.14 offers no public form. Each operation states the contract it rests
# on. The self-gate's `ReachesInternal` allowances open whole `Base`, `Core` and compiler modules to this file alone

# The bit of a method's dispatch status Julia sets while the method is the one `which` returns for its own signature
# (julia.h); a method a later definition of the same signature overwrote loses it.
const METHOD_SIG_LATEST_WHICH = 0x01

is_latest(method::Method) = method.dispatch_status & METHOD_SIG_LATEST_WHICH != 0

# `Base.visit` over `Core.methodtable` calls its function once for every method of every function Julia holds.
function each_loaded_method(action)
    Base.visit(action, Core.methodtable)
    nothing
end

"""The method instances Julia has made of a method, compiled or inferred, from `Base.specializations`; a method
nothing called and nothing inferred has none."""
method_instances(method::Method) = Base.specializations(method)

"""Lowering names every binding the source does not write itself (a closure, a keyword body, a gensym, a function's
type) with a leading `#`; a written identifier holds one only through `var"#..."`."""
is_generated_name(name::Symbol) = startswith(string(name), "#")

"""The written name before lowering's `#` and `@` suffixes: `#f#kw_body#N`, `#f@generator##N` and `#f##N` name `f`"""
function written_name(name::Symbol)
    text = string(name)
    is_generated_name(name) || return text
    parts = split(text, "#"; keepempty = false)
    isempty(parts) && return text
    segment = first(parts)
    String(first(split(segment, "@")))
end

"""Whether a function type belongs to a function lowering made: Julia names a function's type `#` and the function's
name, and a keyword body, closure or local function has a generated name, so its type's name holds a second `#`."""
function is_generated_function_type(function_type::DataType)
    label = string(nameof(function_type))
    startswith(label, "#") || return false
    rest = chop(label; head = 1, tail = 0)
    occursin('#', rest)
end

"""The DataType a type names under its where-clauses, its variables free; nothing for a union, `Union{}`, a type
variable or a value that is no type. Each `UnionAll` holds the type its where-clause binds in `body`."""
function declared_datatype end
Base.@nospecializeinfer function declared_datatype(@nospecialize(type))
    type isa Type || return nothing
    body = type
    while body isa UnionAll
        body = body.body
    end
    body isa DataType ? body : nothing
end

"""The types a method signature lists, the function's own slot first, its where-variables free; empty for a
signature that names no tuple."""
function signature_types(@nospecialize(signature))
    body = declared_datatype(signature)
    isnothing(body) && return Core.svec()
    body.parameters
end

"""The module that owns the function a method belongs to. The signature's first parameter is the function's type,
and that type's name records the defining module. Nothing when the first parameter is no datatype."""
function function_type_module(method::Method)
    body = declared_datatype(method.sig)
    isnothing(body) && return nothing
    parameters = body.parameters
    isempty(parameters) && return nothing
    callee = parameters[1]
    callee isa DataType || return nothing
    datatype = callee::DataType
    datatype.name.module
end

"""The kinds a `Type{T}` takes: equality-keyed `Core.TypeEq`, egality-keyed `Core.TypeEgal`; neither is a DataType"""
const TypeObject = Union{Core.TypeEq,Core.TypeEgal}

"""The type a `Type{T}` names under any where-clauses, the `T`; nothing for any other type. `Base.isType` tells a
`TypeObject` from any other type and `Base.type_parameter` reads its `T`"""
function type_object_held(@nospecialize(type))
    type isa Type || return nothing
    body = Base.unwrap_unionall(type)
    Base.isType(body) || return nothing
    Base.type_parameter(body)
end

# Whether a binding's value is a union type under its where-clauses: a union names no single module.
function is_union_type(@nospecialize(value))
    value isa Type || return false
    body = Base.unwrap_unionall(value)
    body isa Union
end

"""Each member type a union holds; a type that is no union is its own one member. `Base.uniontypes` flattens nested
unions."""
function union_members end
Base.@nospecializeinfer function union_members(@nospecialize(type))
    Base.uniontypes(type)
end

"""Whether a type holds a type variable no where-clause inside it binds; such a type names no values of its own.
`Base.has_free_typevars` walks the type's parameters for one."""
has_free_variables(@nospecialize(type)) = Base.has_free_typevars(type)

# A phantom variable is one no field mentions; `fieldcount_noerror` gives nothing for a type that fixes no fields
function is_phantom_variable(declared::DataType, variable::TypeVar)
    field_total = Base.fieldcount_noerror(declared)
    isnothing(field_total) && return false
    for position in 1:field_total
        stored = fieldtype(declared, position)
        Base.has_typevar(stored, variable) && return false
    end
    true
end

"""`type` under the where-clauses of `outer` that bind a variable it holds free, outermost first, so it names values
again. `Base.rewrap_unionall` binds each of `outer`'s variables in turn."""
under_clauses_of(@nospecialize(type), @nospecialize(outer)) = Base.rewrap_unionall(type, outer)

# Inference gives Any for a call more methods than this match (`max_methods` of the default inference parameters).
const INFERENCE_METHODS_MAX = Base.Compiler.InferenceParams().max_methods

"""The type inference gives calling `f` with arguments of these types, joined over every method that matches.
`Base.infer_return_type` infers in the current world."""
inferred_return_type(f, signature) = Base.infer_return_type(f, signature)

"""The type inference gives each method of `f` at its declared signature, one per method. `Base.return_types`
infers in the current world."""
inferred_return_types(f) = Base.return_types(f)

"""A fresh interpreter with the default inference parameters in the current world; frames inferred with one share its
cache."""
inference_interpreter() = Base.Compiler.NativeInterpreter()

# The frame `Core.Compiler.typeinf_frame` infers for an instance, `src` unoptimized; nothing when inference fails
function inference_frame(instance::Core.MethodInstance, interp)
    Core.Compiler.typeinf_frame(interp, instance, false)
end

# The optimized code of a frame, built as `typeinf_frame` builds it (Compiler/src/typeinfer.jl); nothing for a constant
function optimized_code(frame, interp)
    Core.Compiler.result_is_constabi(interp, frame.result) && return nothing
    state = Core.Compiler.OptimizationState(frame, interp)
    Core.Compiler.optimize(interp, state, frame.result)
    inlined = Core.svec(state.inlining.edges...)
    Core.Compiler.ir_to_codeinf!(state, frame, inlined)
end

# What a statement's `ssaflags` prove of its call at the inferred argument types (Compiler/src/optimize.jl)
struct CallEffects
    is_effect_free::Bool   # writes no state
    is_terminating::Bool   # terminates
    is_nothrow::Bool       # cannot throw
    is_consistent::Bool    # equal arguments give an equal result
end

# A statement's call info: none that dispatches, a call or splat left without any, or matched dispatches
@enum DispatchKind DISPATCH_NONE DISPATCH_UNKNOWN DISPATCH_UNKNOWN_APPLY DISPATCH_MATCHED

# What inference recorded for one statement's dispatch, short of the types it matched
struct DispatchSummary
    kind::DispatchKind        # whether there are matched dispatches to read
    is_apply::Bool            # a splatted call
    has_unknown_apply::Bool   # a splat member was left without call info
    is_unmatched::Bool        # matched, and no method matches any of its signatures
    is_generated::Bool        # a method the call matches is `@generated`
    effects::CallEffects      # what the statement's flags prove
end

# The dispatches of a call info, each a `MethodMatchInfo`, through its splats and union splits (stmtinfo.jl)
call_branches!(found, info::Core.Compiler.ApplyCallInfo) = call_branches!(found, info.call)
call_branches!(found, info::Core.Compiler.UnionSplitInfo) = append!(found, info.split)
call_branches!(found, info::Core.Compiler.MethodMatchInfo) = push!(found, info)
call_branches!(found, @nospecialize(_info)) = found

function call_branches!(found, info::Core.Compiler.UnionSplitApplyCallInfo)
    for inner in info.infos
        call_branches!(found, inner)
    end
    found
end

# Whether a splatted call, or any member of a union of splat shapes, was left with `NoCallInfo`
holds_unknown_apply(info::Core.Compiler.ApplyCallInfo) = info.call isa Core.Compiler.NoCallInfo
holds_unknown_apply(info::Core.Compiler.UnionSplitApplyCallInfo) = any(holds_unknown_apply, info.infos)
holds_unknown_apply(@nospecialize(_info)) = false

# Whether a statement's `ssaflags` set an effect flag at its argument types (Compiler/src/optimize.jl)
has_flag(flags::UInt32, flag::UInt32) = flags & flag == flag

# The dispatches of a statement's call info, gathered anew for each question
call_branches(frame, position) = call_branches!(Core.Compiler.MethodMatchInfo[], frame.stmt_info[position])

# What inference recorded at `position`, read before the optimizer rewrites the frame's statements
function dispatch_summary(frame, position)::DispatchSummary
    info = frame.stmt_info[position]
    flags = frame.ssaflags[position]
    is_effect_free = has_flag(flags, Core.Compiler.IR_FLAG_EFFECT_FREE)
    is_terminating = has_flag(flags, Core.Compiler.IR_FLAG_TERMINATES)
    is_nothrow = has_flag(flags, Core.Compiler.IR_FLAG_NOTHROW)
    is_consistent = has_flag(flags, Core.Compiler.IR_FLAG_CONSISTENT)
    effects = CallEffects(is_effect_free, is_terminating, is_nothrow, is_consistent)
    if info isa Core.Compiler.NoCallInfo
        return DispatchSummary(DISPATCH_UNKNOWN, false, false, false, false, effects)
    end
    branches = call_branches(frame, position)
    has_unknown_apply = holds_unknown_apply(info)
    kind = DISPATCH_NONE
    if !isempty(branches)
        kind = DISPATCH_MATCHED
    elseif has_unknown_apply
        kind = DISPATCH_UNKNOWN_APPLY
    end
    is_apply = info isa Union{Core.Compiler.ApplyCallInfo,Core.Compiler.UnionSplitApplyCallInfo}
    is_unmatched = kind == DISPATCH_MATCHED && all(branch -> isempty(branch.results.matches), branches)
    is_generated = false
    for branch in branches, match in branch.results.matches
        is_generated |= is_generated_method(match.method)
    end
    DispatchSummary(kind, is_apply, has_unknown_apply, is_unmatched, is_generated, effects)
end

# The signature a matched statement's first dispatch was matched at, `MethodMatchInfo.atype`
dispatch_first_signature(frame, position) = first(call_branches(frame, position)).atype

# The union of the return types in each dispatch's `edges`; a match with no `CodeInstance` counts as `Any`
function dispatch_returned_type(frame, position)
    returned = Union{}
    for branch in call_branches(frame, position), edge in branch.edges
        inferred = edge isa Core.CodeInstance ? edge.rettype : Any
        returned = Union{returned, inferred}
    end
    returned
end

# The signatures of a statement no method matches, as evidence prints them, `;`-joined
function dispatch_failing_text(frame, position)
    signatures = [type_text(branch.atype) for branch in call_branches(frame, position)]
    join(signatures, "; ")
end

# The method instance a method match names, from `Core.Compiler.specialize_method`
specialize_match(match::Core.MethodMatch) = Core.Compiler.specialize_method(match)

# `argextype` accepts a non-expression and these expression heads in argument position (Compiler/src/optimize.jl).
function can_read_argument(@nospecialize(arg))
    arg isa Expr || return true
    head = arg.head
    head === :static_parameter && return true
    head === :boundscheck && return true
    head === :copyast
end

"""The types inference holds for an instance's static parameters, as `argextype` reads them:
`Core.Compiler.sptypes_from_meth_instance` derives them from the instance (Compiler/src/inferencestate.jl)"""
static_parameter_types(instance::Core.MethodInstance) = Core.Compiler.sptypes_from_meth_instance(instance)

"""The widened type of an argument `Core.Compiler.argextype` reads, with `widenconst` dropping a constant
(Compiler/src/optimize.jl). Nothing for an expression that function rejects, such as a nested call."""
function widened_argument_type(code, sptypes, @nospecialize(arg))
    can_read_argument(arg) || return nothing
    inferred = Core.Compiler.argextype(arg, code, sptypes)
    Core.Compiler.widenconst(inferred)
end

# The signature Julia compiles for calls at an instance's types, widened where `@nospecialize` asks; nothing for none
function compiled_signature(instance::Core.MethodInstance)
    method = instance.def
    method isa Method || return nothing
    Core.Compiler.get_compileable_sig(method, instance.specTypes, instance.sparam_vals)
end

# Whether an instance is the one Julia compiles for its own signature, rather than one only inference reads
is_compileable_instance(instance::Core.MethodInstance) = compiled_signature(instance) === instance.specTypes

# The widened type of a compiler lattice element, dropping `Const`, `PartialStruct` and `LimitedAccuracy`
function widened_lattice_type(@nospecialize(held))
    isnothing(held) && return nothing
    widened = Core.Compiler.widenconst(Core.Compiler.ignorelimited(held))
    widened isa Type ? widened : nothing
end

# Whether a statement's inferred type is a box, past a constant and inference's mark of limited accuracy
is_box_type(@nospecialize(inferred)) = widened_lattice_type(inferred) === Core.Box

"""Every method the current world matches for `signature`, however many there are. `Base._methods_by_ftype` lists
them at `Base.get_world_counter`, and a negative limit asks for every match."""
function matching_methods(@nospecialize(signature))
    world = Base.get_world_counter()
    Base._methods_by_ftype(signature, -1, world)::Vector{Any}
end

"""Whether dispatch prefers a method of signature `a` over one of signature `b` where both match. `Base.morespecific`
asks Julia's own specificity order and creates no method instance"""
is_more_specific(@nospecialize(a), @nospecialize(b)) = Base.morespecific(a, b)

"""The method instance of calling `func` with arguments of type `argtypes` in the current world; nothing when no
method matches. `Base.method_instance` specializes the method the call would pick."""
method_instance_at(func, @nospecialize(argtypes)) = Base.method_instance(func, argtypes)

"""The instance of `method` at the part of `signature` the method admits, type variables it leaves open kept free.
`jl_type_intersection_with_env` computes that intersection and `specialize_method` builds the instance."""
function instance_at(method::Method, @nospecialize(signature))
    intersection = ccall(:jl_type_intersection_with_env, Any, (Any, Any), signature, method.sig)::Core.SimpleVector
    spec_types = intersection[1]
    static_params = intersection[2]
    Core.Compiler.specialize_method(method, spec_types, static_params)
end

"""Whether a method's body is produced by a generator. `Base.hasgenerator` reads that flag."""
is_generated_method(method::Method) = Base.hasgenerator(method)

"""Whether `type` is the vararg tail of a tuple. `Base.isvarargtype` reads that marker."""
is_vararg_type(@nospecialize(type)) = Base.isvarargtype(type)

"""The file and line a statement of `instance`'s code records, innermost scope last as `Base.IRShow.buildLineInfoNode`
expands its debug info; an empty file and line 0 when it records none. A macro's expansion keeps its call's line."""
function statement_location(debuginfo, instance, position)
    stack = Base.IRShow.buildLineInfoNode(debuginfo, instance, position)
    isempty(stack) && return (Symbol(""), 0)
    node = last(stack)
    (node.file, Int(node.line))
end

"""The method instance a statement was inlined from; nothing when the statement is the caller's own.
`Core.Compiler.getdebugidx` gives the statement's edge index into the debug info's `edges`; 0 names none"""
function inlined_instance(debuginfo, position)
    location = Core.Compiler.getdebugidx(debuginfo, position)
    edge_index = Int(location[2])
    edge_index == 0 && return nothing
    inlined = debuginfo.edges[edge_index].def
    inlined isa Core.MethodInstance || return nothing
    inlined
end

# `Base.kwarg_decl` lists the keywords a method declares, read from the keyword sorter lowering made for it.
declares_keywords(method::Method) = !isempty(Base.kwarg_decl(method))

"""The lowered `Core.CodeInfo` of `method`, or nothing when `method` holds no source"""
function lowered_code(method::Method)::Union{Nothing,Core.CodeInfo}
    isdefined(method, :source) || return nothing
    lowered = Base.uncompressed_ir(method)
    lowered isa Core.CodeInfo ? lowered : nothing
end

"The keyword-body function of a method declaring keywords, falling back to its lowered literal body closure"
function body_function(method::Method)
    declares_keywords(method) || return nothing
    found = Base.bodyfunction(method)
    isnothing(found) || return found
    lowered = lowered_code(method)
    isnothing(lowered) && return nothing
    for stmt in lowered.code
        stmt isa Function && is_keyword_body_name(nameof(typeof(stmt))) && return stmt
    end
    nothing
end

# The methods a written one runs as: itself and, when it declares keywords, the body each call to it reaches
function lowered_methods(method::Method)
    lowered = Method[method]
    body = body_function(method)
    isnothing(body) || append!(lowered, methods(body))
    lowered
end

# Basic-block control-flow graph of lowered code, cut wherever control can enter or leave
basic_blocks(code::Vector{Any}) = Core.Compiler.compute_basic_blocks(code)

# Index of the basic block holding a statement position in a control-flow graph
statement_block(cfg, position::Int) = Core.Compiler.block_for_inst(cfg, position)

# Lowering names a keyword body `#name#kw_body#N` or `#name#kw_body#N#M` inside a struct block
const KEYWORD_BODY = r"^#[^#]+#kw_body#[0-9]+(?:#[0-9]+)?$"

"""Whether a function or method name is a keyword body lowering built, `#name#kw_body#N`"""
is_keyword_body_name(name::Symbol) = occursin(KEYWORD_BODY, string(name))

# Lowering tags both top-level and closure keyword bodies with `#kw_body#`
has_keyword_body_tag(name::Symbol) = occursin("#kw_body#", string(name))

is_keyword_body(method::Method) = is_keyword_body_name(method.name)

# Lowering queries captured variable types via `Core._typeof_captured_variable`, which never calls its argument
is_captured_variable_query(method::Method) = method.module === Core && method.name === :_typeof_captured_variable

# `Base.method_argnames` lists the name lowering gave each argument slot, the function's own slot first.
argument_names(method::Method) = Base.method_argnames(method)

# The arguments a method leaves unspecialized: bit `k` of `Method.nospecialize` marks the argument in slot `k + 2`,
# past the function's own slot (julia.h), wherever `@nospecialize` wrote it.
function unspecialized_names(method::Method)
    mask = method.nospecialize
    names = Symbol[]
    mask == 0 && return names
    slots = argument_names(method)
    for position in 2:length(slots)
        bit = position - 2
        bit < 32 || break
        marked = (mask >> bit) & 1 == 1
        marked && push!(names, slots[position])
    end
    names
end

# Types print as seen from a module holding only the standard imports, so what `Main` holds changes no text.
const TYPE_SCOPE = Module(:TypeText)

"""A type as evidence prints it: qualified as a fresh process's `Main` sees it, whatever the running `Main` holds.
Without `:compact`, `show` spells the type out and skips its search for an alias, about ten times the cost."""
function type_text(@nospecialize(type))
    context = (:module => TYPE_SCOPE, :compact => false)
    sprint(show, type; context)
end

"""The declared type of `home`'s binding `name`, `Any` when untyped, from `Core.get_binding_type`"""
binding_type(home::Module, name::Symbol) = Core.get_binding_type(home, name)

"""The declared type of `home`'s binding `name` as evidence prints it, `Any` when untyped, from `Core.get_binding_type`"""
type_text(home::Module, name::Symbol) = type_text(binding_type(home, name))

# Low-level file open and read-only flag (not exported or public in Base.Filesystem), kept at the internals boundary
const FILESYSTEM_OPEN = Base.Filesystem.open
const FILESYSTEM_RDONLY = Base.Filesystem.JL_O_RDONLY

"""A path loaded code recorded, repo-relative like an indexed site. A system image records a stdlib's files at the
build machine's path; `Base.fixup_stdlib_path` maps them to this installation."""
function recorded_path(file, repo)
    local_path = Base.fixup_stdlib_path(string(file))
    # Code evaluated with a line but no file records `none`, which names no file
    isabspath(local_path) || return local_path
    relpath(local_path, repo)
end

"""The repo-relative path of each file the package's loaded methods record, converted once per context: thousands of
methods share a few hundred files. A method recorded elsewhere, as another package's, converts where it is read."""
struct RecordedPaths
    repo::String                 # the root every path is relative to
    paths::Dict{Symbol,String}   # file a method records -> its repo-relative path
end

# Each file the method lists record, converted to its repo-relative path once.
function recorded_paths(repo::String, method_lists)
    paths = Dict{Symbol,String}()
    for methods in method_lists, method in methods
        haskey(paths, method.file) && continue
        paths[method.file] = recorded_path(method.file, repo)
    end
    RecordedPaths(repo, paths)
end

# The repo-relative path of a file a method or a statement records; empty for code that records none.
function site_path(recorded::RecordedPaths, file::Symbol)
    file === Symbol("") && return ""
    held = get(recorded.paths, file, nothing)
    isnothing(held) || return held
    recorded_path(file, recorded.repo)
end

method_site(method::Method, recorded::RecordedPaths) = (site_path(recorded, method.file), Int(method.line))

# Where a module's `module` line sits. `Base.moduleloc` reads the location Julia recorded when it defined the module.
function module_site(mod::Module, repo)
    location = Base.moduleloc(mod)
    (recorded_path(location.file, repo), location.line)
end

"""Every docstring recorded for `home`'s binding `name`, from the docs of each module in `Base.Docs.modules`: Julia
files a docstring under the module that writes it, keyed by the binding it documents."""
function recorded_docs(home::Module, name::Symbol)
    binding = Base.Docs.Binding(home, name)
    found = Base.Docs.DocStr[]
    for writer in Base.Docs.modules
        # `autoinit = false` reads a module's docs without initialising them.
        docs = Base.Docs.meta(writer; autoinit = false)
        isnothing(docs) && continue
        entries = get(docs, binding, nothing)
        isnothing(entries) && continue
        multidoc = entries::Base.Docs.MultiDoc
        append!(found, values(multidoc.docs))
    end
    found
end

# The syntax edition Julia loaded a module under, from `Core.get_edition`
function module_edition(mod::Module)
    major, minor = Core.get_edition(mod)
    VersionNumber(major, minor)
end

# The syntax edition a script runs under with its nearest project active: what that declares, else the latest (client.jl)
function script_edition(path::AbstractString)
    project = Base.current_project(dirname(path))
    declared = nothing
    if !isnothing(project)
        try
            parsed = Base.parsed_toml(project)
            declared = Base.project_get_edition(parsed)
        catch
            # Julia too falls back to the latest on a project it cannot read
            declared = nothing
        end
    end
    major, minor = something(declared, Base.LATEST_EDITION)
    VersionNumber(major, minor)
end

# The uuid a package's root module was loaded under, from `Base.PkgId`; nothing for the language's own modules.
function package_uuid(package::Module)
    id = Base.PkgId(package)
    id.uuid
end

# Every top-level module this Julia has loaded, by name, from `Base.loaded_modules`. A name two loaded packages share
# names neither.
function top_modules()
    by_name = Dict{Symbol,Module}()
    shared = Set{Symbol}()
    for loaded in values(Base.loaded_modules)
        name = nameof(loaded)
        held = get(by_name, name, loaded)
        held === loaded || push!(shared, name)
        by_name[name] = loaded
    end
    for name in shared
        delete!(by_name, name)
    end
    by_name
end

"""The loaded root module of the package `name` names from `home`'s environment; nothing when the environment names
none or the package is not loaded. `Base.maybe_root_module` reads the loaded root without loading it."""
function loaded_dependency(home::Module, name::String)
    id = Base.identify_package(home, name)
    isnothing(id) && return nothing
    Base.maybe_root_module(id)
end

"""The modules `home` brings in whole with a bare `using`, Base and Core included, as the module itself records them
(`jl_module_usings`, julia.h)."""
function used_modules(home::Module)
    ccall(:jl_module_usings, Any, (Any,), home)::Vector{Any}
end

"""The module in which the binding of `name` in `home` was created. `which` returns that module. Nothing when `which`
raises `ErrorException`: the name is undefined, or the same constant was imported from more than one module."""
function binding_owner(home::Module, name::Symbol)::Union{Module,Nothing}
    try
        return which(home, name)::Module
    catch err
        err isa ErrorException || rethrow()
        return nothing
    end
end

"""Each file the load of `package` included, in start order, with its module path below `package`; nothing without a
cache file or once a file changed. `Base.pkgorigins` names the cache, `Base.parse_cache_header` its sources."""
function recorded_includes(package::Module)
    header = cache_header(Base.PkgId(package))
    isnothing(header) && return nothing
    _, (_, sources, _) = header
    found = Tuple{String,Vector{String}}[]
    for source in sources
        # The entry file carries the empty `PkgId`; the load reads it before any include.
        isempty(source.id.name) && continue
        is_unchanged(source) || return nothing
        path = normpath(source.filename)
        push!(found, (path, source.modpath))
    end
    found
end

# The parsed precompile cache header for `id`; nothing when no cache file exists on disk
function cache_header(id::Base.PkgId)
    origin = get(Base.pkgorigins, id, nothing)
    isnothing(origin) && return nothing
    cachefile = origin.cachepath
    isnothing(cachefile) && return nothing
    isfile(cachefile) || return nothing
    Base.parse_cache_header(cachefile)
end

"""Packages directly required by `id`'s precompile cache header; nothing when `id` has no cache file"""
function cached_requires(id::Base.PkgId)
    header = cache_header(id)
    isnothing(header) && return nothing
    modules, (_, _, requires) = header
    own_ids = Set{Base.PkgId}(first(pair) for pair in modules)
    push!(own_ids, id)
    found = Base.PkgId[]
    for pair in requires
        first(pair) in own_ids || continue
        push!(found, last(pair))
    end
    unique!(found)
end

"""UUIDs directly required by `package`'s precompile cache header; empty when uncached"""
function required_uuids(package::Module)
    requires = cached_requires(Base.PkgId(package))
    found = Set{Base.UUID}()
    isnothing(requires) && return found
    for pkgid in requires
        isnothing(pkgid.uuid) || push!(found, pkgid.uuid)
    end
    found
end

"""Transitive dependency UUIDs from cache headers, falling back to `fallback_deps` when `root` is uncached"""
function transitive_dependency_uuids(
    root::Module,
    own_mods::Set{Module},
    fallback_deps::Vector{Tuple{Base.UUID,String}},
)
    root_id = Base.PkgId(root)
    pending = Base.PkgId[root_id]
    for mod in own_mods
        mod_root = Base.moduleroot(mod)
        pkgid = Base.PkgId(mod_root)
        isnothing(pkgid.uuid) && continue
        push!(pending, pkgid)
    end
    allowed_ids = Set{Base.PkgId}()
    seen = Set{Base.PkgId}()
    while !isempty(pending)   # bounded: each package id enters `seen` once
        current = pop!(pending)
        current in seen && continue
        push!(seen, current)
        requires = cached_requires(current)
        if isnothing(requires)
            current == root_id || continue
            for (dep_uuid, dep_name) in fallback_deps
                dep_id = Base.PkgId(dep_uuid, dep_name)
                push!(allowed_ids, dep_id)
                push!(pending, dep_id)
            end
            continue
        end
        for dep_id in requires
            dep_id in allowed_ids && continue
            push!(allowed_ids, dep_id)
            push!(pending, dep_id)
        end
    end
    uuids = Set{Base.UUID}()
    for pkgid in allowed_ids
        isnothing(pkgid.uuid) || push!(uuids, pkgid.uuid)
    end
    uuids
end

# A cached source is the file on disk when its size and CRC-32C match; `Base._crc32c` is the checksum loading uses.
function is_unchanged(source)
    isfile(source.filename) || return false
    filesize(source.filename) == source.fsize || return false
    checksum = open(Base._crc32c, source.filename)
    checksum == source.hash
end

# Whether this process is building a package image, from `Base.generating_output`; code run then is cached.
is_building_image() = Base.generating_output()

# The root module of the loaded package of this name, from `Base.loaded_modules`; nothing when none is loaded.
function loaded_package(name::String)
    for (id, mod) in Base.loaded_modules
        id.name == name && return mod
    end
    nothing
end

"""The path and parsed TOML table of the project file for `repo`; nothing when none exists"""
function project_toml(repo)
    project = Base.env_project_file(repo)
    project isa String || return nothing
    (project, Base.parsed_toml(project))
end

"""Whether the package identified by `uuid` and `name` is a Julia standard library"""
function is_stdlib_package(uuid::Base.UUID, name::AbstractString)
    pkgid = Base.PkgId(uuid, String(name))
    Base.is_stdlib(pkgid)
end

"""The packages the project in `repo` lists under [deps]. `Base.env_project_file` finds the project file Julia would
read for that directory, and `Base.parsed_toml` reads it through the loader's cache."""
function project_dependencies(repo)
    dependencies = Set{Base.UUID}()
    loaded = project_toml(repo)
    isnothing(loaded) && return dependencies
    _, parsed = loaded
    listed = get(parsed, "deps", nothing)
    isnothing(listed) && return dependencies
    for uuid in values(listed)
        text = uuid::String
        push!(dependencies, Base.UUID(text))
    end
    dependencies
end

# `type` with all outer `UnionAll` wrappers stripped, from `Base.unwrap_unionall`
unwrap_unionall(@nospecialize(type)) = Base.unwrap_unionall(type)

# Whether a tuple signature ends in a `Vararg`, from `Base.isvatuple`
is_vararg_tuple(@nospecialize(signature)) = Base.isvatuple(signature)

# Whether dispatch prefers method `left` over method `right`, from `Base.morespecific`
is_more_specific_method(left::Method, right::Method) = Base.morespecific(left, right)

# The method dispatch selects for `signature` in the current world, or nothing when none or ambiguous
function which_method(@nospecialize(signature))
    world = Base.get_world_counter()
    found = Base._which(signature; world, raise = false)
    isnothing(found) ? nothing : found.method::Method
end

# Whether matching `body` constrains static parameter `var`, via `Base.Compiler.constrains_var`
function constrains_parameter(
    var::TypeVar,
    @nospecialize(body),
    match_inhabited::Bool,
    nonempty_vararg::Bool,
    inhabited_params::Bool,
)
    mode = match_inhabited ? Core.Compiler.MATCH_INHABITED : Core.Compiler.MATCH_TYPEOF
    Base.Compiler.constrains_var(var, body, mode, nonempty_vararg, inhabited_params)
end

# Subset of `indices` read via `:static_parameter` in `method`'s lowered IR; all of them when source is absent
function read_static_parameters(method::Method, indices::Vector{Int})
    lowered = lowered_code(method)
    isnothing(lowered) && return copy(indices)
    candidates = BitSet(indices)
    used = BitSet()
    for stmt in lowered.code
        stmt isa Expr && stmt.head === :static_parameter || continue
        slot = stmt.args[1]::Int
        slot in candidates && push!(used, slot)
    end
    [idx for idx in indices if idx in used]
end

# Methods matching `signature` when Julia flags an ambiguity among them; empty otherwise
function ambiguous_matches(@nospecialize(signature))
    world = Base.get_world_counter()
    has_ambig = Ref{Int32}(0)
    min_world = Ref(typemin(UInt))
    max_world = Ref(typemax(UInt))
    matches = Base._methods_by_ftype(signature, nothing, -1, world, true, min_world, max_world, has_ambig)::Vector{Any}
    has_ambig[] == 0 && return Method[]
    found = Method[]
    for match in matches
        item = match::Core.MethodMatch
        push!(found, item.method)
    end
    found
end

# Whether `left` and `right` are ambiguous under `Base.isambiguous`
is_ambiguous_pair(left::Method, right::Method; ambiguous_bottom::Bool = false) =
    Base.isambiguous(left, right; ambiguous_bottom)

"""The native code Julia compiled for `instance`. An instance's `cache` chains its `CodeInstance`s through `next`;
the native one has no `owner`, which an external interpreter's entries set."""
function native_code(instance::Core.MethodInstance)
    isdefined(instance, :cache) || return nothing
    code = instance.cache
    while !isnothing(code.owner)
        isdefined(code, :next) || return nothing
        code = code.next
    end
    code
end

"""The methods `instance`'s native code calls, by its edges; `ForwardToBackedgeIterator` (Compiler/src/typeinfer.jl)
names the method of a resolved call or an invoke, and none for a method-table lookup or a binding."""
function compiled_edge_methods(instance::Core.MethodInstance)
    code = native_code(instance)
    isnothing(code) && return Method[]
    edges = code.edges
    edges isa Core.SimpleVector || return Method[]
    found = Method[]
    backedges = Core.Compiler.ForwardToBackedgeIterator(edges)
    for landed in backedges
        item = landed[2]
        item isa Core.MethodInstance || continue
        method = item.def
        method isa Method || continue
        push!(found, method)
    end
    found
end
