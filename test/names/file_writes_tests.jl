# Direct file writes: raw writes, opens, moves, copies, temps and path pipelines outside stagers

const FILE_WRITES_PKG = load_package("FileWritesPkg", """
include("files/Files.jl")
using .Files: write_staged
include("writers.jl")
""", [
    "files/Files.jl" => """
    module Files
    public write_staged
    function write_staged(write_and_check, path::AbstractString)
        mktemp(dirname(abspath(path))) do staging, io
            close(io)
            write_and_check(staging)
            Base.rename(staging, path)
        end
        path
    end
    end
    """,
    "writers.jl" => """
    function good_staged(path::String, text::String)
        write_staged(path) do staging
            open(staging, "w") do io
                write(io, text)
            end
        end
    end
    function good_staged_arrow(path::String, text::String)
        write_staged(staging -> write(staging, text), path)
    end
    function good_staged_anon_fn(path::String, text::String)
        write_staged(function (staging)
            write(staging, text)
        end, path)
    end
    function good_io_buffer(text::String)
        buf = IOBuffer()
        write(buf, text)
        take!(buf)
    end
    function good_typed_io(io::IO, text::String)
        write(io, text)
    end
    function good_untyped_io(io, text::String)
        write(io, text)
    end
    function good_read_only(path::String)
        open(path) do io
            read(io, String)
        end
    end
    function good_read_callable(path::String)
        open(Base.read, path)
    end
    function good_read_untyped_cb(cb, path::String)
        open(cb, path)
    end
    function good_fs_readonly(path::String)
        Base.Filesystem.open(path, Base.Filesystem.JL_O_RDONLY)
    end
    function good_pipeline_io()
        buf = IOBuffer()
        write(stderr, "status")
        pipeline(`echo hi`; stdout = buf, stderr = stderr)
    end
    function bad_open(path::String, text::String)
        open(path, "w") do io
            write(io, text)
        end
    end
    function bad_write_path(path::String, text::String)
        write(path, text)
    end
    function bad_parametric_write(path::SubString{T}, text::String) where {T}
        write(path, text)
    end
    function bad_broadcast_write(paths::Vector{String}, text::String)
        write.(paths, Ref(text))
    end
    function bad_wrong_target_in_stager(path::String, text::String)
        write_staged(path) do staging
            write(path, text)
        end
    end
    function bad_mv_force(src::String, dst::String)
        mv(src, dst; force = true)
    end
    function bad_cp_plain(src::String, dst::String)
        cp(src, dst)
    end
    function bad_mktemp(folder::String)
        mktempdir(folder)
    end
    function bad_pipeline_path(log_path::String)
        pipeline(`echo hi`; stdout = log_path)
    end
    function bad_pipeline_positional(log_path::String)
        pipeline(`echo hi`, log_path)
    end
    function good_open_literal_path()
        open(read, "data.txt")
    end
    function good_open_read_mode()
        open(read, "raw.bin", "r")
    end
    function good_command_local()
        cmd = `cat`
        open(cmd, "w")
    end
    function good_path_or_io(out::Union{String,IO}, text::String)
        write(out, text)
    end
    function bad_optional_path(path::Union{String,Nothing}, text::String)
        write(path, text)
    end
    function bad_pipeline_chain(log_path::String)
        pipeline(`echo hi`, `cat`, log_path)
    end
    function allowed_append(path::String, line::String)
        open(path, "a") do io
            println(io, line)
        end
    end
    function bad_loop_write(path::String, rows::Vector{String})
        target = path
        while true
            write(target, "row")
            target = path * ".part"
            isempty(rows) && break
        end
    end
    function bad_loop_head_write(path::String, rows::Vector{String})
        target = nothing
        while true
            isnothing(target) || write(target, "row")
            target = path
            isempty(rows) && break
        end
    end
    function bad_returning_try_write(count::Int, path::String)
        target = count
        try
            target = path
            return nothing
        finally
            write(target, "row")
        end
    end
    function good_unreached_write(path::String)
        while true
        end
        write("dead.txt", "x")
        write(path, "x")
    end
    """,
])

@testset "FileWrites flags direct writes, moves, copies, temps and path pipelines while allowing stagers and IO" begin
    scripts = joinpath(FILE_WRITES_PKG.root, "scripts")
    mkpath(scripts)
    write(joinpath(scripts, "job.jl"), "script_move(a, b) = mv(a, b; force = true)\n")
    write(joinpath(scripts, "own_mv.jl"), "mv(a, b) = (a, b)\nlocal_move(a, b) = mv(a, b)\n")
    ctx = case_context(FILE_WRITES_PKG; entry_dirs = [scripts])
    allowed = (("src/writers.jl", :allowed_append), ("src/writers.jl", :good_read_only))
    check = FileWrites(stagers = (:write_staged,), allowed = allowed, exempt_dirs = ("src/files",), dirs = ["scripts"])
    found = ArchCheck.run(check, ctx)
    writes = sort!([(f.mod, f.symbol, ev(f, :op)) for f in found if f.kind === :direct_file_write])
    @test writes == [
        (:Entry, "script_move", "mv"),
        (:FileWritesPkg, "bad_broadcast_write", "write"),
        (:FileWritesPkg, "bad_cp_plain", "cp"),
        (:FileWritesPkg, "bad_loop_head_write", "write"),
        (:FileWritesPkg, "bad_loop_write", "write"),
        (:FileWritesPkg, "bad_mktemp", "mktempdir"),
        (:FileWritesPkg, "bad_mv_force", "mv"),
        (:FileWritesPkg, "bad_open", "open"),
        (:FileWritesPkg, "bad_optional_path", "write"),
        (:FileWritesPkg, "bad_parametric_write", "write"),
        (:FileWritesPkg, "bad_pipeline_chain", "pipeline"),
        (:FileWritesPkg, "bad_pipeline_path", "pipeline"),
        (:FileWritesPkg, "bad_pipeline_positional", "pipeline"),
        (:FileWritesPkg, "bad_returning_try_write", "write"),
        (:FileWritesPkg, "bad_write_path", "write"),
        (:FileWritesPkg, "bad_wrong_target_in_stager", "write"),
    ]
    mv_hit = only(f for f in found if f.symbol == "bad_mv_force")
    @test ev(mv_hit, :force) == "true"
    cp_hit = only(f for f in found if f.symbol == "bad_cp_plain")
    @test ev(cp_hit, :force) == "false"
    stale = only(f for f in found if f.kind === :stale_allowance)
    @test stale.symbol == "good_read_only"
    @test (:direct_file_write => :advisory) in ArchCheck.kinds(check)
    @test (:stale_allowance => :error) in ArchCheck.kinds(check)
end
