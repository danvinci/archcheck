# Source index: one parse of each module-owned file, with its rank, scan and cross-module references.

# One module's code in one source file: a whole file, or a module block inside one, which shares its path.
# (modrank, filerank) is the layer coordinate the rank checks compare.
struct FileNode
    mod::Symbol       # owning module
    path::String      # repo-relative path
    name::String      # basename
    modrank::Vector{Int}   # module rank: the package 1, its extensions after, then the place in each enclosing module
    filerank::Int     # load position inside its module; 0 for a module's own code, or for a file nothing loads
    iswrapper::Bool   # this module's entry: its directory's entry file, or its module block
    scan::FileScan    # this code's defs and the names each references
    tree::JS.SyntaxNode   # this code from the file's one parse, kept so no check reads the file again
    bodies::Vector{MethodBody}   # every method this code writes, nested ones included, with the names each binds
end

# One piece of code outside the loaded modules: an entry script, or an extension Julia has not loaded
struct EntryCode
    path::String          # an entry script's walked path, or an extension file's repo-relative path
    owner::Symbol         # :Entry for an entry script; the extension's name for an unloaded extension
    tree::JS.SyntaxNode   # the code
    scan::FileScan        # what the one walk recorded over it, each qualifier resolved as the code binds it
    names::ScriptNames    # modules and imported constants bound by the code's own clauses
end

# One parsed method form, with the indexed code and the site the scan recorded for it.
struct PlacedForm
    file::FileNode       # indexed code the form sits in
    site::MethodSite     # name and line the scan recorded
    form::JS.SyntaxNode  # the definition form
end

const NO_PLACED_FORMS = PlacedForm[]

# An include whose argument is no string literal, and the directory its literal `joinpath` pieces name.
struct NonliteralInclude
    owner::Symbol        # module the including code belongs to
    file::String         # repo-relative path of the including file
    line::Int            # source line of the include
    directory::String    # repo-relative directory the literal pieces name; empty when they name none
end

# src/ and the entry dirs. Every check reads a slice; nothing re-walks the tree.
struct SourceIndex
    repo::String                            # the root every path below is relative to
    rank::Dict{Symbol,Vector{Int}}          # module, nested ones by dotted key -> its load position in each enclosing module
    files::Vector{FileNode}                 # every module-owned source file
    loads::Vector{CodeLoad}                 # each placed code as the load ran it, by place in `files`
    unincluded::Vector{String}              # repo-relative src/ files no include call in loaded code names, parsed
    refs::Vector{ModRef}                    # cross-module references, from the same parse
    external::Set{Symbol}                   # names referenced from entry dirs other than test/ and unloaded extensions
    scripts::Vector{EntryCode}              # each code root of the entry-dir files outside src/ and of unloaded extensions
    unparsed::Vector{Tuple{Symbol,String}}  # (owner, path) of files no check could read; :Entry = an entry dir
    missing::Vector{Tuple{Symbol,String,String,Int}}  # include of a file that is not on disk: owner, includer, spec, line
    nonliteral::Vector{NonliteralInclude}             # includes whose argument is not a string literal
    forms::Dict{Tuple{String,Int},Vector{PlacedForm}} # (path, line) -> method forms defined there, in file order
end

# The wrapper is the one file its module leaves out of the include order, so it stays unranked.
is_wrapper(file::FileNode) = file.iswrapper

# One piece of loaded code: a whole file, a directory module's entry, or an inline module's block.
struct Placement
    owner::Symbol                 # module the code belongs to
    path::String                  # absolute path of the file holding it
    position::Int                 # load position inside its module; 0 for the module's own entry code
    code::JS.SyntaxNode           # the code itself: a file's parse, an entry's module body, or a block's body
end

# The collections an index build fills. Steps below take this value and write the slice they own.
struct IndexBuild
    repo::String                                              # root every path below is relative to
    src_root::String                                          # absolute src/ being indexed
    root::Symbol                                              # package name, the root module's key
    package::Module                                           # the loaded package, whose modules qualifiers resolve to
    loaded::Dict{Symbol,Module}                               # each ranked module this Julia loaded, by key
    extensions::Vector{Pair{Symbol,String}}                   # loaded extension -> its absolute entry file
    ranks::Dict{Symbol,Vector{Int}}                           # module -> its load position in each enclosing module
    parses::Parses                                            # every file's one parse, shared with the layout
    placements::Vector{Placement}                             # loaded code in load order
    loads::Vector{CodeLoad}                                   # each placement as the load ran it
    started::Base.RefValue{Int}                               # includes the load has started so far
    ticks::Base.RefValue{Int}                                 # steps the load has finished so far
    unmatched::Vector{Placement}                              # recorded includes no include call the walk reads ran
    resolved::Base.IdSet{JS.SyntaxNode}                       # computed include calls a record resolved
    unincluded::Vector{String}                                # repo-relative src/ files no include in loaded code names
    nodes::Vector{FileNode}                                   # code accepted into the index
    refs::Vector{ModRef}                                      # cross-module references from the same parse
    unparsed::Vector{Tuple{Symbol,String}}                    # owner and path of a file the parse rejected
    missing::Vector{Tuple{Symbol,String,String,Int}}          # include of a file absent on disk: owner, includer, spec, line
    nonliteral::Vector{NonliteralInclude}                     # includes whose argument is an expression
    placed::Set{Tuple{Symbol,String}}                         # module and absolute path placed there: the revisit guard
    visited::Set{String}                                      # absolute paths any walk placed or the index took
    external::Set{Symbol}                                     # names referenced from entry dirs other than test/ and unloaded extensions
    scripts::Vector{EntryCode}                                # code roots outside src/: entry dirs and unloaded extensions
end

# One module's load walk: the module, its rank, the record of the load it belongs to, and how many of its load events
# are placed so far.
struct LoadUnit
    owner::Symbol                 # module the walked code belongs to
    rank::Vector{Int}             # rank its children extend
    record::LoadRecord            # the includes Julia recorded for this load, or none
    count::Base.RefValue{Int}     # load events placed so far
end

# Git-tracked members of `dir`, as absolute normalized paths: the shipped corpus. `nothing` when
# `dir` sits outside any git work tree, so a synthetic test corpus skips filtering and keeps every file.
function tracked_files(dir::AbstractString)
    cmd = Cmd(`git ls-files`; dir = dir)
    buf = IOBuffer()
    piped = pipeline(cmd; stdout = buf, stderr = devnull)
    ok = success(piped)
    ok || return nothing
    text = String(take!(buf))
    lines = split(text, '\n')
    found = Set{String}()
    for line in lines
        isempty(line) && continue
        joined = joinpath(dir, line)
        push!(found, normpath(joined))
    end
    found
end

# The `.jl` files under `dir`, as normalized absolute paths, in walk order.
function julia_files(dir::AbstractString)
    found = String[]
    isdir(dir) || return found
    for (folder, _, names) in walkdir(dir), name in names
        endswith(name, ".jl") || continue
        joined = joinpath(folder, name)
        push!(found, normpath(joined))
    end
    found
end

# Every file the index build parses, parsed across threads before the build asks for any: src/'s tracked files,
# `ext/`, and the entry dirs, keyed as the build keys them. One thread leaves each parse to the build's first request.
function parse_package!(parses::Parses, src_root::String, entry_dirs, package::Module)
    Threads.nthreads() == 1 && return parses
    tracked = tracked_files(src_root)
    loaded_edition = module_edition(package)
    wanted = EditionedFile[]
    for path in julia_files(src_root)
        isnothing(tracked) || path in tracked || continue
        push!(wanted, path => loaded_edition)
    end
    extension_dir = joinpath(parses.repo, EXTENSION_DIR)
    for path in julia_files(extension_dir)
        push!(wanted, path => loaded_edition)
    end
    for dir in entry_dirs
        isdir(dir) || continue
        for (folder, _, names) in walkdir(dir), name in names
            endswith(name, ".jl") || continue
            path = joinpath(folder, name)
            joined = isabspath(path) ? path : joinpath(parses.repo, path)
            absolute = normpath(joined)
            push!(wanted, absolute => script_edition(absolute))
        end
    end
    unique!(wanted)
    filter!(file -> isfile(first(file)), wanted)
    trees = ordered_results(fresh_parse, Union{Nothing,JS.SyntaxNode}, wanted, parses.repo)
    for (file, tree) in zip(wanted, trees)
        record_parse!(parses, file, tree)
    end
    parses
end

function start_index(parses::Parses, src_root::AbstractString, package::Module, extensions)
    rooted = source_root(src_root)
    root = nameof(package)
    IndexBuild(
        parses.repo,
        rooted,
        root,
        package,
        Dict{Symbol,Module}(),
        extensions,
        Dict{Symbol,Vector{Int}}(),
        parses,
        Placement[],
        CodeLoad[],
        Ref(0),
        Ref(0),
        Placement[],
        Base.IdSet{JS.SyntaxNode}(),
        String[],
        FileNode[],
        ModRef[],
        Tuple{Symbol,String}[],
        Tuple{Symbol,String,String,Int}[],
        NonliteralInclude[],
        Set{Tuple{Symbol,String}}(),
        Set{String}(),
        Set{Symbol}(),
        EntryCode[],
    )
end

function next_position!(unit::LoadUnit)
    unit.count[] += 1
    unit.count[]
end

# A child's rank is its parent's rank with its own load position after it. `vcat` would promote, and a package's
# later `promote_rule` drops that cached call.
function child_rank(parent::Vector{Int}, position::Int)
    extended = copy(parent)
    push!(extended, position)
end

# A module block's module is keyed by its dotted path below the package: its name alone below the root.
function inline_key(build::IndexBuild, owner::Symbol, name::Symbol)
    owner === build.root && return name
    Symbol(owner, ".", name)
end

# The record of the load that made `loaded`, each module path keyed as the walk keys the module blocks it opens.
function include_record(build::IndexBuild, loaded::Module, top::Symbol)
    recorded = recorded_includes(loaded)
    isnothing(recorded) && return NoRecord()
    includes = RecordedInclude[]
    for (path, modpath) in recorded
        key = top
        for name in modpath
            key = inline_key(build, key, Symbol(name))
        end
        push!(includes, RecordedInclude(path, key))
    end
    IncludeRecord(includes, Ref(0))
end

# A file of src/ or `ext/`, parsed under the edition Julia loaded the package with, which its extensions share
function package_tree(build::IndexBuild, path::String)
    edition = module_edition(build.package)
    parsed_tree(build.parses, path, edition)
end

# A load's entry opens its module: the entry's module body is its code at position 0, and what that code loads takes
# the positions after
function open_module!(build::IndexBuild, key::Symbol, rank::Vector{Int}, entry::String, record::LoadRecord)
    push!(build.visited, entry)
    tree = package_tree(build, entry)
    if isnothing(tree)
        rel = relpath(entry, build.repo)
        push!(build.unparsed, (key, rel))
        return
    end
    code = entry_code(tree)
    unit = LoadUnit(key, rank, record, Ref(0))
    placement = Placement(key, entry, 0, code)
    walk_code!(build, unit, placement, BindingSite[])
    place_unmatched!(build, record)
end

# The load finishes a step of one piece of code at `byte`.
function end_step!(build::IndexBuild, load::CodeLoad, byte::Int)
    build.ticks[] += 1
    step = LoadStep(byte, build.started[], build.ticks[])
    push!(load.steps, step)
end

# Load order: the code takes the next placement, then each include that runs and each module block in it the next
# position in the walking module, entered as Julia loads it. `sites` holds what the code binds as it opens.
function walk_code!(build::IndexBuild, unit::LoadUnit, placement::Placement, sites::Vector{BindingSite})
    push!(build.placements, placement)
    file = placement.path
    events = collect_parts!(JS.SyntaxNode[], sites, unit.owner, placement.code, true, true)
    load = CodeLoad(LoadStep[], sites)
    push!(build.loads, load)
    end_step!(build, load, 0)
    for (position, event) in enumerate(events)
        if is_module_block(event)
            place_block!(build, unit, event, file)
        else
            place_include!(build, unit, events, position, file)
        end
        byte = JS.first_byte(event)
        end_step!(build, load, byte)
    end
end

# The directory a `joinpath` names by the literals before its first piece computed at load. Nothing for any other
# argument; a `joinpath` of literals only is a literal include.
function named_include_directory(argument)
    is_joinpath_call(argument) || return nothing
    literals = joinpath_literals(argument)
    isempty(literals) && return nothing
    joinpath(literals...)
end

function nonliteral_include(owner::Symbol, rel::String, line::Int, argument)
    named = named_include_directory(argument)
    directory = ""
    if !isnothing(named)
        beside = joinpath(dirname(rel), named)
        directory = normpath(beside)
    end
    NonliteralInclude(owner, rel, line, directory)
end

# The code an include call opens: the files it runs, each where the load places it. A computed include opens no file
# without a record.
function place_include!(build::IndexBuild, unit::LoadUnit, events, position, file)
    call = events[position]
    target = literal_target(call, file)
    isnothing(target) && return place_computed!(build, unit, unit.record, events, position, file)
    runs_include(build, unit, unit.record, target) || return
    place_file!(build, unit, target)
end

# The absolute file a literal include call in `file` names; nothing for a computed one.
function literal_target(call, file)
    argument = first(call_args(call))
    spec = include_spec(argument)
    isnothing(spec) && return nothing
    joined = joinpath(dirname(file), spec)
    normpath(joined)
end

runs_include(_build, unit::LoadUnit, record::IncludeRecord, target) = take_include!(record, unit.owner, target)

# Without a record an include runs when its file is on disk. A loaded extension's entry is its extension's to place,
# where a fallback include for older Julia names it too.
function runs_include(build::IndexBuild, _unit, ::NoRecord, target)
    isfile(target) || return false
    !any(extension -> last(extension) == target, build.extensions)
end

# A computed include runs the recorded includes into its module that follow, under the directory its literal pieces
# name, up to a file a later literal include of the same code names.
function place_computed!(build::IndexBuild, unit::LoadUnit, record::IncludeRecord, events, position, file)
    call = events[position]
    push!(build.resolved, call)
    directory = computed_directory(call, file)
    later = literal_targets(events, position, file)
    while true   # bounded: each pass matches one recorded include
        upcoming = next_include(record)
        isnothing(upcoming) && break
        upcoming.key === unit.owner || break
        is_within(upcoming.path, directory) || break
        upcoming.path in later && break
        record.matched[] += 1
        place_file!(build, unit, upcoming.path)
    end
end

place_computed!(_build, _unit, ::NoRecord, _events, _position, _file) = nothing

# The absolute directory a computed include's literal pieces name; the including file's own without any.
function computed_directory(call, file)
    argument = first(call_args(call))
    named = named_include_directory(argument)
    isnothing(named) && return dirname(file)
    joined = joinpath(dirname(file), named)
    normpath(joined)
end

# The files the literal includes after `position` name.
function literal_targets(events, position, file)
    targets = Set{String}()
    for event in events[(position + 1):end]
        is_include_call(event) || continue
        target = literal_target(event, file)
        isnothing(target) || push!(targets, target)
    end
    targets
end

# A file holding only a module block opens that module where it is included; any other file joins the including
# module. A file the load runs starts one include; one a module already holds, or that will not parse, runs none.
function place_file!(build::IndexBuild, unit::LoadUnit, target)
    key = (unit.owner, target)
    key in build.placed && return
    push!(build.placed, key)
    push!(build.visited, target)
    position = next_position!(unit)
    tree = package_tree(build, target)
    if isnothing(tree)
        rel = relpath(target, build.repo)
        push!(build.unparsed, (unit.owner, rel))
        return
    end
    block = sole_module_block(tree)
    isnothing(block) || return open_block!(build, unit, block, target, position, 1)
    build.started[] += 1
    placement = Placement(unit.owner, target, position, tree)
    walk_code!(build, unit, placement, BindingSite[])
end

function place_block!(build::IndexBuild, unit::LoadUnit, block, file)
    position = next_position!(unit)
    open_block!(build, unit, block, file, position, 0)
end

# A module block opens its module at `position` in the walking module and binds its name there; its body is the
# module's code at position 0. `includes` is the one include a file holding only the block starts, or none.
function open_block!(build::IndexBuild, unit::LoadUnit, block, file, position, includes::Int)
    name = module_name(block)
    isnothing(name) && return
    build.started[] += includes
    key = inline_key(build, unit.owner, name)
    rank = child_rank(unit.rank, position)
    build.ranks[key] = rank
    body = module_body(block)
    inner = LoadUnit(key, rank, unit.record, Ref(0))
    placement = Placement(key, file, 0, body)
    named = BindingSite(unit.owner, name, 0)
    walk_code!(build, inner, placement, [named])
end

# A recorded include no call the walk reads ran joins the index unranked, in the module the record names.
function place_unmatched!(build::IndexBuild, record::IncludeRecord)
    while true   # bounded: each pass takes one recorded include
        upcoming = next_include(record)
        isnothing(upcoming) && break
        record.matched[] += 1
        key = (upcoming.key, upcoming.path)
        key in build.placed && continue
        push!(build.placed, key)
        push!(build.visited, upcoming.path)
        tree = package_tree(build, upcoming.path)
        if isnothing(tree)
            rel = relpath(upcoming.path, build.repo)
            push!(build.unparsed, (upcoming.key, rel))
            continue
        end
        push!(build.unmatched, Placement(upcoming.key, upcoming.path, 0, tree))
    end
end

place_unmatched!(_build, ::NoRecord) = nothing

# The root opens at the spine, first in load order; every module the spine opens ranks inside it.
function walk_package!(build::IndexBuild)
    spine_name = string(build.root) * ".jl"
    joined = joinpath(build.src_root, spine_name)
    spine = normpath(joined)
    isfile(spine) || return
    rank = [1]
    build.ranks[build.root] = rank
    record = include_record(build, build.package, build.root)
    open_module!(build, build.root, rank, spine, record)
end

# Julia loads an extension once the package and its triggers have loaded, so each ranks after the whole package.
function walk_extensions!(build::IndexBuild)
    for (position, (key, entry)) in enumerate(build.extensions)
        rank = [1 + position]
        build.ranks[key] = rank
        extension = Base.get_extension(build.package, key)::Module
        record = include_record(build, extension, key)
        open_module!(build, key, rank, entry, record)
    end
end

# A module's rank; empty for a module no load walk reaches.
module_rank(build::IndexBuild, owner::Symbol) = get(build.ranks, owner, Int[])

# The ranked modules this Julia loaded, once every load walk has ranked them.
function load_modules!(build::IndexBuild)
    for key in keys(build.ranks)
        loaded = loaded_module(build.package, key)
        if !isnothing(loaded)
            build.loaded[key] = loaded
        end
    end
end

# A member read through a qualifier naming one of the package's modules, from where the code sits. Code this Julia
# did not load, a splice, a macro's result or a head name its module does not bind may name one, so it counts.
function reads_package_name(build::IndexBuild, home, read::NameRead)
    isnothing(read.through) || return read.through in values(build.loaded)
    isnothing(home) && return true
    path = dotted_names(read.qualifier)
    isnothing(path) && return true
    head = first(path)
    !isdefined(home, head)
end

# Each name written joins its definition's refs, or modrefs outside any; signatures and names only named stay out. An
# imported name and a type's own name root in modrefs: a method on either extends what dispatch reaches.
function file_refs!(build::IndexBuild, home, scan::FileScan)
    for read in scan.reads
        read.in_signature && continue
        read.is_naming && continue
        is_local_read(read) && continue
        if is_member(read)
            reads_package_name(build, home, read) || continue
        end
        names = scan.modrefs
        if !isnothing(read.def)
            names = get!(Set{Symbol}, scan.refs, read.def)
        end
        push!(names, read.name)
    end
    union!(scan.modrefs, scan.imports)
    union!(scan.modrefs, scan.types)
    scan
end

# One piece of code scanned into its node. It reads the build's ranks and loaded modules and writes none of the build,
# so pieces scan on separate threads.
function file_node(build::IndexBuild, owner::Symbol, path, filerank, iswrapper, code)
    rel = relpath(path, build.repo)
    name = basename(rel)
    modrank = module_rank(build, owner)
    home = get(build.loaded, owner, nothing)
    walked = scan_tree(code, home)
    scan = file_refs!(build, home, walked)
    bodies = method_bodies(code, rel, owner)
    FileNode(owner, rel, name, modrank, filerank, iswrapper, scan, code, bodies)
end

# Position 0 is a module's own code: a directory module's entry, or an inline block.
function placed_node(placement::Placement, build::IndexBuild)
    is_entry = placement.position == 0
    file_node(build, placement.owner, placement.path, placement.position, is_entry, placement.code)
end

# A recorded include the walk could not place, unranked under the module the record names.
unmatched_node(placement::Placement, build::IndexBuild) =
    file_node(build, placement.owner, placement.path, 0, false, placement.code)

# Loaded code in load order, so a placement's position is its place in `nodes`; unmatched includes after.
function index_placements!(build::IndexBuild)
    placed = ordered_results(placed_node, FileNode, build.placements, build)
    append!(build.nodes, placed)
    unmatched = ordered_results(unmatched_node, FileNode, build.unmatched, build)
    append!(build.nodes, unmatched)
end

# Module references come from each piece of code's scan, whose clauses and qualifiers the walk resolved against the
# loaded modules; a reference names a module by its index key.
function add_refs!(build::IndexBuild)
    module_keys = IdDict{Module,Symbol}()
    for (key, loaded) in build.loaded
        module_keys[loaded] = key
    end
    for node in build.nodes
        code_refs!(build.refs, node.mod, node.path, node.scan, module_keys)
    end
end

# A file's top level and the body of every module block it holds, at any depth outside quoted code.
function code_roots(tree)
    roots = JS.SyntaxNode[tree]
    for event in load_events(tree)
        is_module_block(event) || continue
        body = module_body(event)
        inner = code_roots(body)
        append!(roots, inner)
    end
    roots
end

# Every include call in loaded code, in branches the load skips and in method bodies too: a literal one names a file,
# or a hole when the file is not on disk; a computed one no record resolved is a hole. The files named, returned.
function note_includes!(build::IndexBuild)
    named = Set{String}()
    for placement in build.placements
        for event in load_events(placement.code)
            is_include_call(event) || continue
            note_include!(build, named, placement, event)
        end
    end
    named
end

function note_include!(build::IndexBuild, named, placement::Placement, call)
    target = literal_target(call, placement.path)
    if !isnothing(target) && isfile(target)
        push!(named, target)
        return
    end
    rel = relpath(placement.path, build.repo)
    line = source_line(call)
    argument = first(call_args(call))
    if isnothing(target)
        call in build.resolved && return
        noted = nonliteral_include(placement.owner, rel, line, argument)
        push!(build.nonliteral, noted)
        return
    end
    spec = include_spec(argument)
    push!(build.missing, (placement.owner, rel, spec, line))
end

# The tracked src/ files the load did not include.
function unloaded_sources(build::IndexBuild)
    tracked = tracked_files(build.src_root)
    unloaded = String[]
    for path in julia_files(build.src_root)
        path in build.visited && continue
        isnothing(tracked) || path in tracked || continue
        push!(unloaded, path)
    end
    unloaded
end

# An unloaded src/ file is read as an entry script outside test/ is, so a definition only it reads stays live. One no
# include in loaded code names is a hole; one an include names runs on another Julia, or when that call runs.
function read_unloaded_sources!(build::IndexBuild, modules::ReachModules, named)
    for path in unloaded_sources(build)
        push!(build.visited, path)
        rel = relpath(path, build.repo)
        tree = package_tree(build, path)
        if isnothing(tree)
            push!(build.unparsed, (build.root, rel))
            continue
        end
        path in named || push!(build.unincluded, rel)
        codes = outside_codes(modules, rel, :Entry, tree)
        for code in codes
            add_external!(build, code)
        end
        append!(build.scripts, codes)
    end
end

# An entry-dir file joins `scripts` unless the index holds it as source. Outside test/ its names join `external`, and
# a parse failure is reported: it shrinks `external`, so a def used only from a script looks like dead code.
function read_entry_file!(build::IndexBuild, modules::ReachModules, path, is_test, scripted)
    joined = isabspath(path) ? path : joinpath(build.repo, path)
    absolute = normpath(joined)
    # A file the load included is the package's own, wherever it sits
    is_source = absolute in build.visited
    edition = is_source ? module_edition(build.package) : script_edition(absolute)
    tree = parsed_tree(build.parses, absolute, edition)
    if isnothing(tree)
        rel = relpath(absolute, build.repo)
        is_test || push!(build.unparsed, (:Entry, rel))
        return
    end
    codes = outside_codes(modules, path, :Entry, tree)
    if !is_test
        for code in codes
            add_external!(build, code)
        end
    end
    is_source && return
    absolute in scripted && return
    push!(scripted, absolute)
    append!(build.scripts, codes)
end

# Top-level bindings the script declares itself, shadowing names from `using`, `Base` or `Core`
function note_script_defined!(defined::Set{Symbol}, root::JS.SyntaxNode, scan::FileScan)
    union!(defined, scan.funcs)
    union!(defined, scan.types)
    statements = child_nodes(root)
    isnothing(statements) && return defined
    for raw in statements
        stmt = JS.kind(raw) == K"doc" ? last(child_nodes(raw)) : raw
        kind = JS.kind(stmt)
        if kind == K"const" || kind == K"global"
            for decl in child_nodes(stmt)
                JS.kind(decl) == K"=" || continue
                lhs = first(child_nodes(decl))
                _argname!(defined, lhs)
            end
        elseif kind == K"=" && !is_sig(first(child_nodes(stmt)))
            _argname!(defined, first(child_nodes(stmt)))
        end
    end
    defined
end

# Each code root of a file outside the loaded modules, walked once with the names the code itself binds
function outside_codes(modules::ReachModules, path, owner::Symbol, tree)
    codes = EntryCode[]
    for root in code_roots(tree)
        home = script_home(modules, root)
        names = ScriptNames(modules, home)
        scan = scan_tree(root, names)
        note_script_defined!(names.defined, root, scan)
        push!(codes, EntryCode(path, owner, root, scan, names))
    end
    codes
end

# Every name outside code reads, a member's included, keeps a definition it names alive.
function add_external!(build::IndexBuild, code::EntryCode)
    for read in code.scan.reads
        is_local_read(read) && continue
        push!(build.external, read.name)
    end
end

# The loaded modules outside code resolves against: the package's, and every top-level module this Julia loaded.
function outside_modules(build::IndexBuild)
    loaded = collect(values(build.loaded))
    tracked = Set{Module}(loaded)
    by_key = copy(build.loaded)
    top = top_modules()
    ReachModules(by_key, tracked, build.package, Set{Module}(), top)
end

# Entry dirs stay unloaded and each file parses once; a file two listed dirs hold is one script.
function read_entry_dirs!(build::IndexBuild, modules::ReachModules, entry_dirs)
    scripted = Set{String}()
    for dir in entry_dirs
        isdir(dir) || continue
        base = basename(normpath(dir))
        is_test = base == "test"
        for (folder, _, names) in walkdir(dir), name in names
            endswith(name, ".jl") || continue
            path = joinpath(folder, name)
            read_entry_file!(build, modules, path, is_test, scripted)
        end
    end
end

# The extension a file under `ext/` belongs to, as Julia names it: `ext/Name.jl`, or any file in `ext/Name/`.
function extension_of(path, directory)
    relative = relpath(path, directory)
    parts = splitpath(relative)
    head = first(parts)
    stem = first(splitext(head))
    Symbol(stem)
end

# An extension Julia has not loaded is code outside the loaded modules, read as an entry script outside test/ is,
# under the extension's own name: its names join `external`, so a definition only it reads stays live.
function read_unloaded_extensions!(build::IndexBuild, modules::ReachModules)
    joined = joinpath(build.repo, EXTENSION_DIR)
    directory = normpath(joined)
    isdir(directory) || return
    for (folder, _, names) in walkdir(directory), name in names
        endswith(name, ".jl") || continue
        found = joinpath(folder, name)
        path = normpath(found)
        path in build.visited && continue
        owner = extension_of(path, directory)
        rel = relpath(path, build.repo)
        tree = package_tree(build, path)
        if isnothing(tree)
            push!(build.unparsed, (owner, rel))
            continue
        end
        codes = outside_codes(modules, rel, owner, tree)
        for code in codes
            add_external!(build, code)
        end
        append!(build.scripts, codes)
    end
end

# Each method form by the file and line it is defined on, in file order, so a loaded method finds its form in one lookup.
function form_table(files)
    forms = Dict{Tuple{String,Int},Vector{PlacedForm}}()
    for file in files
        for (site, form) in file.scan.forms
            key = (file.path, site.line)
            held = get!(Vector{PlacedForm}, forms, key)
            placed = PlacedForm(file, site, form)
            push!(held, placed)
        end
    end
    forms
end

function source_index(build::IndexBuild)
    forms = form_table(build.nodes)
    SourceIndex(
        build.repo,
        build.ranks,
        build.nodes,
        build.loads,
        build.unincluded,
        build.refs,
        build.external,
        build.scripts,
        build.unparsed,
        build.missing,
        build.nonliteral,
        forms,
    )
end

function build_source_index(parses::Parses, src_root::AbstractString; entry_dirs = String[], package::Module,
                            extensions = Pair{Symbol,String}[])
    build = start_index(parses, src_root, package, extensions)
    walk_package!(build)
    walk_extensions!(build)
    load_modules!(build)
    index_placements!(build)
    add_refs!(build)
    named = note_includes!(build)
    modules = outside_modules(build)
    read_unloaded_sources!(build, modules, named)
    read_entry_dirs!(build, modules, entry_dirs)
    read_unloaded_extensions!(build, modules)
    source_index(build)
end

# The node naming what a call calls: its operator token, the member of a dotted name, a type application's type,
# or the bare name. Every other identifier in the call is a value it passes.
function callee_node(call)
    children = child_nodes(call)
    child_count(children) == 0 && return nothing
    if is_operator_call(call)
        JS.is_prefix_op_call(call) && return first(children)
        index = findfirst(operator_token, children)
        return isnothing(index) ? nothing : children[index]
    end
    head = first(children)
    kind = JS.kind(head)
    (kind == K"curly" || kind == K".") || return head
    parts = child_nodes(head)
    isnothing(parts) && return head
    kind == K"curly" ? first(parts) : last(parts)
end

# The nodes `node` writes without holding a value: a call's callee, the type an annotation declares, a struct's header.
function unheld_nodes!(unheld, node)
    kind = JS.kind(node)
    if kind == K"call" || kind == K"dotcall"
        callee = callee_node(node)
        isnothing(callee) || push!(unheld, callee)
        return unheld
    end
    (kind == K"::" || kind == K"struct") || return unheld
    children = child_nodes(node)
    child_count(children) == 0 && return unheld
    declared = kind == K"::" ? last(children) : first(children)
    for inner in walk_nodes(declared)
        push!(unheld, inner)
    end
    unheld
end

# Names written anywhere but as a callee or a declared type: stored, passed, returned, exported, or read by an entry
# script. A function or type called through a value unknown at its call site was written as one of these.
function value_names(index::SourceIndex)
    names = Set{Symbol}()
    for file in index.files
        unheld = Base.IdSet{JS.SyntaxNode}()
        for node in walk_nodes(file.tree)
            unheld_nodes!(unheld, node)
        end
        for node in walk_nodes(file.tree)
            node in unheld && continue
            name = node_symbol(node)
            isnothing(name) || push!(names, name)
        end
    end
    union!(names, index.external)
end

files_of(index::SourceIndex, mod::Symbol) = [file for file in index.files if file.mod === mod]

# A node's place in load order: its module's rank, then its position there. Compared as vectors, the order is
# the one Julia loads the code in.
load_place(file::FileNode) = child_rank(file.modrank, file.filerank)

# Each node's load place by module and path; a module block shares its file's path, so the path alone is ambiguous.
function load_places(index::SourceIndex)
    places = Dict{Tuple{Symbol,String},Vector{Int}}()
    for file in index.files
        places[(file.mod, file.path)] = load_place(file)
    end
    places
end

function line_span(node)
    first_line = source_line(node)
    source = JS.sourcefile(node)
    end_byte = JS.last_byte(node)
    location = JS.source_location(source, end_byte)
    first_line:Int(location[1])
end

# The indexed node holding a line of a repo-relative path: the innermost module block around it, else the file.
# Nothing for a line the index does not hold.
function indexed_file(index::SourceIndex, path::AbstractString, line::Integer)
    found = nothing
    narrowest = typemax(Int)
    for file in index.files
        file.path == path || continue
        span = line_span(file.tree)
        line in span || continue
        length(span) < narrowest || continue
        found = file
        narrowest = length(span)
    end
    found
end

# Where each def lives. One owner of a finding's location, so every check reports the same form. A type lives where
# its struct or abstract type is written, though a later file adds methods to it
function def_sites(index::SourceIndex)
    sites = Dict{Tuple{Symbol,Symbol},Tuple{String,Int}}()
    typed = Set{Tuple{Symbol,Symbol}}()
    for file in index.files
        for (name, line) in file.scan.line
            key = (file.mod, name)
            key in typed && continue
            sites[key] = (file.path, line)
            name in file.scan.types && push!(typed, key)
        end
    end
    sites
end

site_of(sites, mod, name, fallback) = get(sites, (mod, Symbol(name)), fallback)
