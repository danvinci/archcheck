# A runtime type test on a method's own parameter picks the path.

const BRANCH_BODY = """
struct Shape end
function flagged_if(shape, scale)
    if shape isa Shape
        scale
    else
        -scale
    end
end
flagged_ternary(shape; label = "") = label isa String ? label : shape
function flagged_typeof(shape)
    if isempty(shape)
        0
    elseif typeof(shape) == Shape
        1
    end
end
guarded(shape) = shape isa Shape || throw(ArgumentError("not a shape"))
function local_test(shapes)
    part = first(shapes)
    part isa Shape ? 1 : 2
end
filtered(shape, shapes) = filter(shape -> shape isa Shape && isvalid(shape), shapes)
function validated(shape)
    (shape isa Shape && isvalid(shape)) || throw(ArgumentError("not a valid shape"))
    shape
end
is_plain(value) = value isa Real && !(value isa Bool)
function logged(shape)
    shape isa Shape && println(shape)
    nothing
end
function hinted(shape, scale)
    @nospecialize shape
    shape isa Shape ? scale : -scale
end
signed_hint(@nospecialize(shape)) = shape isa Shape ? 1 : 2
function rebound(shape)
    let shape = first(shape)
        shape isa Shape ? 1 : 2
    end
end
function local_chain(shapes)
    part = first(shapes)
    if part isa Shape
        1
    elseif part isa Int
        2
    else
        3
    end
end
function local_single(shapes)
    part = first(shapes)
    if part isa Shape
        1
    else
        2
    end
end
function local_self_typeof(shapes)
    part = first(shapes)
    if typeof(part) == typeof(part)
        1
    else
        2
    end
end
function closure_chain(shapes)
    map(shapes) do item
        if item isa Shape
            1
        elseif item isa Int
            2
        else
            3
        end
    end
end
function quoted_chain()
    quote
        part = 1
        if part isa Shape
            1
        elseif part isa Int
            2
        end
    end
end
function local_guarded_chain(shapes)
    part = first(shapes)
    if part isa Shape
        throw(ArgumentError("shape"))
    elseif part isa Int
        1
    else
        2
    end
end
function unspecialized_chain(@nospecialize(shape))
    if shape isa Shape
        1
    elseif shape isa Int
        2
    else
        3
    end
end
"""

const BRANCH_BODIES = load_package("BranchBodies", """
include("body.jl")
""", ["body.jl" => BRANCH_BODY])

function source_line(source, fragment)
    lines = split(source, "\n"; keepempty = true)
    findfirst(line -> occursin(fragment, line), lines)
end

# A parameter the loaded method leaves unspecialized, and a local rebinding its name, stay unjudged.
@testset "a runtime type test on a method's own parameter picks the path" begin
    ctx = case_context(BRANCH_BODIES)
    found = ArchCheck.run(TypeBranches(), ctx)
    @test all(finding -> finding.kind === :type_branch && finding.mod === :BranchBodies, found)
    flagged = Set([
        ("flagged_if:shape", source_line(BRANCH_BODY, "shape isa Shape")),
        ("flagged_ternary:label", source_line(BRANCH_BODY, "label isa String")),
        ("flagged_typeof:shape", source_line(BRANCH_BODY, "typeof(shape) == Shape")),
        ("logged:shape", source_line(BRANCH_BODY, "shape isa Shape && println")),
        ("local_chain:part", source_line(BRANCH_BODY, "if part isa Shape")),
        ("closure_chain:item", source_line(BRANCH_BODY, "if item isa Shape")),
    ])
    got = Set((finding.symbol, finding.line) for finding in found)
    @test got == flagged
    @test (:type_branch => :advisory) in ArchCheck.kinds(TypeBranches())
end
