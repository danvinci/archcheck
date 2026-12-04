# Untyped invokelatest: a Base.invokelatest call read with no asserted type returns Any

"""Configured through `gate(...; checks)`. A call or broadcast to `Base.invokelatest` whose value the code reads with no asserted type, where `invokelatest` resolves to `Base.invokelatest` in the module the code sits in. `invokelatest` crosses a world-age boundary and infers as Any, so everything built from the value dispatches at run time. The call as the operand of a type assertion (`invokelatest(f, x)::T`) or as the element of a typed comprehension (`T[invokelatest(f, x) for x in xs]`) names its type and is no finding, and a discarded call whose value goes unread is none"""
struct UntypedInvokelatest <: Check end

kinds(::UntypedInvokelatest) = (:untyped_invokelatest => :advisory,)

run(::UntypedInvokelatest, ctx) = check_untyped_invokelatest(ctx.index, ctx.root)

reads_invokelatest(scan::FileScan, home::Module, node) = called_global(scan, home, node) === Base.invokelatest

function check_untyped_invokelatest(index::SourceIndex, root::Module)
    detail = "reads invokelatest with no asserted type, so the value stays Any"
    check_untyped_calls(index, root, reads_invokelatest, :untyped_invokelatest, detail)
end
