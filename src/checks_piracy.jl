# A method whose function and every argument type sit outside its owner: the package, or the defining module, with
# an extension owning what the root owns. An owner's subtree is every module it encloses.

# How a union counts. A value may hold any member, so one foreign member claims it: Union{Owned,Int} claims Int as
# well. A type object names one type, foreign only when every member is.
struct ValueUnion end
struct TypeObjectUnion end

# A value parameter stands for its type. A Symbol parameter belongs to nobody, so it counts as owned.
is_foreign(@nospecialize(x), owns, rule) = is_foreign(typeof(x), owns, rule)
is_foreign(::Symbol, _owns, _rule) = false
is_foreign(@nospecialize(vararg::Core.TypeofVararg), owns, rule) = is_foreign(vararg.T, owns, rule)

# A variable bounded by a union may stand for any member, so that bound is judged as a value; any other bound keeps
# the rule it sits under.
function is_foreign(@nospecialize(typevar::TypeVar), owns, rule)
    bound = typevar.ub
    bound isa Union && return is_foreign(bound, owns, ValueUnion())
    is_foreign(bound, owns, rule)
end

# A UnionAll is foreign when its body and its bound variable are both foreign.
function is_foreign(@nospecialize(unionall::UnionAll), owns, rule)
    body_foreign = is_foreign(unionall.body, owns, rule)
    body_foreign && is_foreign(unionall.var, owns, rule)
end

function is_foreign(@nospecialize(union_type::Union), owns, rule)
    members = union_members(union_type)
    union_foreign(members, owns, rule)
end

union_foreign(members, owns, rule::ValueUnion) = any_foreign(members, owns, rule)
union_foreign(members, owns, rule::TypeObjectUnion) = all_foreign(members, owns, rule)

# Type{T} belongs where T does, and names one type. Any other type is foreign when its module and its parameters are.
function is_foreign(@nospecialize(type_object::TypeObject), owns, _rule)
    held = type_object_held(type_object)
    is_foreign(held, owns, TypeObjectUnion())
end

function is_foreign(@nospecialize(datatype::DataType), owns, rule)
    owns(parentmodule(datatype)) && return false
    all_foreign(datatype.parameters, owns, rule)
end

function any_foreign(types, owns, rule)
    for type in types
        is_foreign(type, owns, rule) && return true
    end
    false
end

function all_foreign(types, owns, rule = ValueUnion())
    for type in types
        is_foreign(type, owns, rule) || return false
    end
    true
end

# Whether `mod` is one of `scopes`, or without `exact` a module one of them encloses.
function is_in_any_scope(mod::Module, scopes::Vector{Module}, exact::Bool)
    for scope in scopes
        scope === mod && return true
        exact && continue
        encloses(scope, mod) && return true
    end
    false
end

# Whether a module's `module` line sits in the package's extension directory.
function is_extension(mod::Module, repo)
    file, _ = module_site(mod, repo)
    parts = splitpath(file)
    first(parts) == EXTENSION_DIR
end

# The modules whose functions and subtree types a method's module owns: the package, or with `strict` its own. An
# extension adds the root's methods to its own and other packages' types, so it owns both in either mode.
function owner_scopes(home::Module, root::Module, strict::Bool, repo)
    is_extension(home, repo) && return Module[home, root]
    strict && return Module[home]
    Module[root]
end

# Split mixed piracy allowances into companion modules and `(file, symbol)` site pairs
function split_piracy_allowances(allowed)
    own_modules = Module[]
    allowed_sites = Tuple{String,Symbol}[]
    for entry in allowed
        if entry isa Module
            push!(own_modules, entry)
        else
            push!(allowed_sites, entry)
        end
    end
    (; own_modules, allowed_sites)
end

function is_method_piracy(members, arguments, scopes::Vector{Module}, own_modules::Vector{Module}, strict::Bool)
    owns_function = mod -> is_in_any_scope(mod, scopes, strict) || is_in_any_scope(mod, own_modules, false)
    owns_argument = mod -> is_in_any_scope(mod, scopes, false) || is_in_any_scope(mod, own_modules, false)
    all_foreign(members, owns_function) && all_foreign(arguments, owns_argument)
end

function record_rescuing_modules!(used_modules::Set{Module}, members, arguments, scopes::Vector{Module},
                                  own_modules::Vector{Module}, strict::Bool)
    for companion in own_modules
        others = Module[mod for mod in own_modules if mod !== companion]
        is_needed = is_method_piracy(members, arguments, scopes, others, strict)
        is_sufficient = !is_method_piracy(members, arguments, scopes, Module[companion], strict)
        (is_needed || is_sufficient) && push!(used_modules, companion)
    end
    used_modules
end

function piracy_finding(home::Module, method::Method, function_type, recorded::RecordedPaths)
    file, line = method_site(method, recorded)
    owner = type_module(function_type)
    if isnothing(owner)
        owner_path = type_text(function_type)
    else
        full_owner = fullname(owner)
        owner_path = join(full_owner, ".")
    end
    signature = type_text(method.sig)
    evidence = [:owner => owner_path, :signature => signature]
    key = module_key(home)
    name = string(method.name)
    detail = "extends a function from outside its owner on no type its owner holds"
    Finding(key, :module_piracy, file, name, line, detail, evidence)
end

function stale_piracy_findings(index::SourceIndex, root::Module, own_modules::Vector{Module},
                               allowed_sites::Vector{Tuple{String,Symbol}}, used_modules::Set{Module},
                               used_sites::Set{Tuple{String,Symbol}})
    findings = Finding[]
    root_mod = nameof(root)
    for companion in own_modules
        companion in used_modules && continue
        label = join(fullname(companion), ".")
        detail = label * " is allowed as own and excuses no type piracy"
        push!(findings, Finding(root_mod, :stale_allowance, "", label, 0, detail))
    end
    for pair in allowed_sites
        pair in used_sites && continue
        detail = string(pair[2]) * " is allowed as type piracy and commits none"
        push!(findings, stale_finding(index, root, pair, detail, Pair{Symbol,String}[]))
    end
    findings
end

# module-piracy: the function is foreign to every owner scope, and every argument type to their subtrees. A keyword
# method is judged by the function it wraps.
function check_module_piracy(defined, root::Module; recorded::RecordedPaths, strict::Bool,
                             index::Union{Nothing,SourceIndex} = nothing, allowed = ())
    findings = Finding[]
    repo = recorded.repo
    homes = unique(method.module for method in defined)
    scopes_by_home = Dict(home => owner_scopes(home, root, strict, repo) for home in homes)
    split = split_piracy_allowances(allowed)
    site_set = Set{Tuple{String,Symbol}}(split.allowed_sites)
    used_modules = Set{Module}()
    used_sites = Set{Tuple{String,Symbol}}()
    empty_modules = Module[]
    for method in defined
        home = method.module
        scopes = scopes_by_home[home]
        function_type, arguments = split_signature(method.sig)
        members = union_members(function_type)
        is_method_piracy(members, arguments, scopes, empty_modules, strict) || continue
        if !isempty(split.own_modules) && !is_method_piracy(members, arguments, scopes, split.own_modules, strict)
            record_rescuing_modules!(used_modules, members, arguments, scopes, split.own_modules, strict)
            continue
        end
        file, _ = method_site(method, recorded)
        site_key = (file, method.name)
        if site_key in site_set
            push!(used_sites, site_key)
            continue
        end
        push!(findings, piracy_finding(home, method, function_type, recorded))
    end
    isnothing(index) && return findings
    append!(findings, stale_piracy_findings(index, root, split.own_modules, split.allowed_sites,
                                            used_modules, used_sites))
    findings
end

function run(@nospecialize(check::ModulePiracy), ctx)
    check_module_piracy(ctx.defined, ctx.root; recorded = ctx.recorded, strict = check.strict,
                        index = ctx.index, allowed = check.allowed)
end
