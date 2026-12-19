module Lia

# Migration to the Common Lisp dialect (epic oou): for now the reader, the data
# model, the compiler (form -> Expr) and the core (Prelude). The old loader,
# namespace and REPL (Clojure) stay in src/ without being included, until
# they are replaced by the following issues.

import LinearAlgebra

include("data.jl")
include("reader.jl")
include("compiler.jl")
include("loop.jl")
include("types.jl")
include("conditions.jl")
include("clojure.jl")
include("match.jl")
include("core.jl")
include("loader.jl")
include("namespace.jl")
include("aot.jl")
include("new.jl")
include("repl.jl")
include("server.jl")
include("pkgs.jl")

"Imports the core (Prelude) into `mod`: the CL functions with snake_case names."
function import_core!(mod::Module)
    Core.eval(mod, :(const __core__ = $Prelude))
    Core.eval(mod, Expr(:import, Expr(:(:), Expr(:., :., :__core__),
                                      (Expr(:., n) for n in vcat(Prelude.core_names(), Prelude.CONSTANTS))...)))
    mod
end

include("precompile.jl")
"""
    include_lisp(mod::Module, path)

Loads the `.lisp` file `path` into `mod`, compiling it first (AOT, like `lia compile`, but
in memory), evaluating each form in `mod`: compilation and evaluation happen
once, at precompile time, not when the package is loaded. Called at the top level of
a package, the result goes into the precompilation cache; the `.lisp` files (and those they load via
`(load ...)`) become precompilation dependencies (`include_dependency`).
A relative `path` is taken from the working directory; in packages use
`@include_lisp`, which is relative to the source file.
"""
function include_lisp(mod::Module, path::AbstractString)
    src = find_source(path; dirs=["."])
    src === nothing && throw(CompileError("include_lisp: file not found: $path"))
    _, srcs = try
        compile_inline(src, mod)
    catch e
        e isa FileError && throw(CompileError(string(e.where_, ": ", error_message(e.inner))))
        rethrow()
    end
    for s in srcs
        Base.include_dependency(s)
    end
    nothing
end

"""
    @include_lisp "x.lisp"

`include_lisp(@__MODULE__, ...)` with the path relative to the file containing the
call. Use at the top level of a module of a Julia package that depends on Lia.
"""
macro include_lisp(path)
    dir = dirname(String(__source__.file))
    path isa AbstractString || throw(ArgumentError("@include_lisp: expected a literal path"))
    Expr(:call, GlobalRef(@__MODULE__, :include_lisp), __module__, joinpath(dir, path))
end

export UndefinedSymbolError, ModuleLoadError, read_form, read_string, read_all, ReaderError, print_str, kebab_to_snake,
       compile_form, julia_type, parse_declarations, eval_form, load_string, load_file, find_source, eval_string, macroexpand_form,
       new_env, CEnv, compile_lisp, include_lisp, @include_lisp, CompileError, import_core!

end # module
