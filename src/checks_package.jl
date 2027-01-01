# Package-level checks absorbing Aqua's provable rules: unbound type parameters, stale deps, deps compat, ambiguities

# --- Unbound type parameters ---

"""Runs in `CHECKS`. A method leaves a `where` type parameter unbound on some matching call and reads that parameter in its body, risking `UndefVarError`. `allowed` lists `(repo-relative path, symbol)` pairs kept on purpose; an entry matching no finding is a stale allowance"""
struct UnboundTypeParameters{A<:NTuple{N,Tuple{String,Symbol}} where N} <: Check
    allowed::A   # (repo-relative path, symbol) pairs allowed to leave a parameter unbound
end

UnboundTypeParameters(; allowed = ()) = UnboundTypeParameters(definition_pairs(allowed))

kinds(::UnboundTypeParameters) = (:unbound_type_parameter => :advisory, :stale_allowance => :error)

# 1-based `where`-chain positions of parameters that some matching call may leave unbound
function unbound_sparams(@nospecialize(sig), inhabited_params::Bool, nonempty_vararg::Bool)
    indices = Int[]
    body = sig
    position = 0
    while body isa UnionAll
        position += 1
        var = body.var
        body = body.body
        constrains_parameter(var, body, false, nonempty_vararg, inhabited_params) && continue
        push!(indices, position)
    end
    indices
end

# Unbound static parameter positions a method actually reads, empty when none can throw
function read_unbound_parameters(method::Method)
    inhabited_params = true
    indices = unbound_sparams(method.sig, inhabited_params, false)
    isempty(indices) && return Int[]
    tuple_sig = unwrap_unionall(method.sig)::DataType
    if is_vararg_tuple(tuple_sig)
        params = tuple_sig.parameters
        short_params = params[1:(end - 1)]
        short_sig = under_clauses_of(Tuple{short_params...}, method.sig)
        covered = which_method(short_sig)
        if !isnothing(covered) && covered !== method && is_more_specific_method(covered, method)
            indices = unbound_sparams(method.sig, inhabited_params, true)
            isempty(indices) && return Int[]
        end
    end
    read_static_parameters(method, indices)
end

function check_unbound_type_parameters(defined, recorded::RecordedPaths)
    findings = Finding[]
    seen = Set{Tuple{String,Int,String}}()
    for method in defined
        read_indices = read_unbound_parameters(method)
        isempty(read_indices) && continue
        file, line = method_site(method, recorded)
        symbol = written_name(method.name)
        site_key = (file, line, symbol)
        site_key in seen && continue
        push!(seen, site_key)
        sig_vars = struct_typevars(method.sig)
        param_names = [string(sig_vars[idx].name) for idx in read_indices]
        owner = module_key(method.module)
        evidence = Pair{Symbol,String}[
            :parameters => join(param_names, " "),
            :signature => type_text(method.sig),
        ]
        detail = "method leaves a type parameter unbound and reads it"
        push!(findings, Finding(owner, :unbound_type_parameter, file, symbol, line, detail, evidence))
    end
    sort!(findings; by = finding -> (finding.file, finding.line, finding.symbol))
end

function run(@nospecialize(check::UnboundTypeParameters), ctx)
    allowed = collect(Tuple{String,Symbol}, check.allowed)
    found = check_unbound_type_parameters(ctx.defined, ctx.recorded)
    stale_text(name) = string(name) * " is allowed to leave a type parameter unbound and does not"
    filter_allowed_definitions(ctx.index, ctx.root, found, allowed, stale_text)
end

