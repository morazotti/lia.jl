# AOT: `lia compile SRC [-o OUT.jl]` generates one .jl module per .lisp file.
#
# Each top-level form is compiled in order and also evaluated in a working env
# (later forms depend on defmacro/defun; World Age). The output contains only
# the already-emitted Expr: no reader or compiler at run time, and the core
# comes in via `import_core!`. A top-level `(load "file")` becomes an `include` of the .jl of `file`,
# compiled beforehand (dependency order); a `(load ...)` outside the top level is still
# resolved at run time (`include_lisp`).
#
# Invalidation: the header of each .jl stores the hash of the .lisp files it depends on; if
# nothing changed, nothing is read or compiled. Otherwise the graph is recompiled (the working
# env needs the macros) and only the .jl whose text changed is rewritten.

"Result of `compile_lisp`: the entry .jl and which .jl files were written or kept."
struct AotResult
    out::String
    written::Vector{String}
    unchanged::Vector{String}
end

mutable struct AotCtx
    env::CEnv
    root::String                 # directory of the entry .lisp
    outdir::String               # directory of the entry .jl
    stack::Vector{String}        # .lisp files being compiled (cycle)
    done::Dict{String,String}    # .lisp -> .jl, already compiled
    deps::Dict{String,Vector{String}}  # .lisp -> .lisp files it depends on (transitive, including itself)
    res::AotResult
    inline::Bool                 # no .jl: the dependencies' body is copied instead of included
    bodies::Dict{String,Vector{String}}  # .lisp -> emitted forms (inline mode only)
end

_fingerprint(path) = (s = read(path); string(hash(s), ":", length(s)))

# Code that rebuilds, at run time, the datum `v` of a quoted literal
# (`Expr(:list, ...)` forms do not survive show/include). As in the
# interpreter, where Julia delivers a quoted literal `Expr(:list, ...)` as a
# `Vector{Any}`, the list becomes `Any[...]`.
function _reify(v)
    _islist(v) && return Expr(:ref, :Any, map(_reify, v.args)...)
    v isa Expr && return Expr(:call, _R(Core, :Expr), QuoteNode(v.head), map(_reify, v.args)...)
    v isa QuoteNode && return Expr(:call, _R(Core, :QuoteNode), _reify(v.value))
    v isa Symbol && return QuoteNode(v)
    v isa AbstractVector && return Expr(:vect, map(_reify, v)...)
    v
end

# Replaces, in the emitted Expr, what `show` does not reproduce: quoted literals containing a
# form, the CEnv and the Module of the working env (they become those of the loaded module).
function _portable(x, mod::Module)
    x === mod && return :(@__MODULE__)
    x isa CEnv && return Expr(:call, _R(@__MODULE__, :CEnv), :(@__MODULE__), Expr(:call, :(Dict{Symbol,Any})),
                              Expr(:call, :(Set{Symbol})), Expr(:call, :(Set{Symbol})),
                              Expr(:call, :(Dict{Symbol,Any})), Expr(:call, :(Dict{Symbol,Int})),
                              Expr(:call, :(Vector{$(_R(@__MODULE__, :BlockEntry))})),
                              Expr(:call, :(Set{Symbol})))
    if x isa QuoteNode
        v = x.value
        return v isa Union{Expr,QuoteNode,AbstractVector} ? _reify(v) : x
    end
    x isa Expr || return x
    Expr(x.head, map(a -> _portable(a, mod), x.args)...)
end

_is_load(f) =_islist(f) && length(f.args) == 2 && f.args[1] === :load && f.args[2] isa AbstractString

# Where the .jl of `real` (a .lisp) goes: mirrors the path relative to the entry file.
function _out_path(ctx::AotCtx, real::String)
    rel = relpath(real, ctx.root)
    startswith(rel, "..") && throw(CompileError("compile: $real is outside $(ctx.root); only what lies under the entry file's directory can be compiled"))
    joinpath(ctx.outdir, splitext(rel)[1] * ".jl")
end

# `include_lisp` evaluates in its module, which has no namespace registry at load time: a
# namespace that needs a library is not supported there.
function _check_no_require(f)
    _islist(f) && !isempty(f.args) || return
    h = f.args[1]
    h === :require && throw(CompileError("compile: (require ...) is not supported by include_lisp"))
    h === :ns || return
    for c in f.args[3:end]
        _islist(c) && !isempty(c.args) && c.args[1] isa QuoteNode &&
            c.args[1].value in (:require, :use, Symbol("require-jl")) &&
            throw(CompileError("compile: (ns ... (:$(c.args[1].value) ...)) is not supported by include_lisp"))
    end
end

# The libraries `f` loads: `(ns x (:require [lib :as a] lib) (:use lib))` and a top-level
# `(require 'lib '[lib2 :refer [f]])`, in the order they are loaded.
function _required_libs(f)
    _islist(f) && !isempty(f.args) || return Symbol[]
    specs = Any[]
    if f.args[1] === :require
        for s in f.args[2:end]
            _kw(s) === :reload && throw(CompileError("compile: (require ... :reload) is not supported by lia compile"))
            push!(specs, s)
        end
    elseif f.args[1] === :ns
        for c in f.args[3:end]
            _islist(c) && !isempty(c.args) && _kw(c.args[1]) in (:require, :use) && append!(specs, c.args[2:end])
        end
    end
    libs = Symbol[]
    for s in specs   # a malformed spec is reported when the form is compiled
        s = _ns_unquote(s)
        lib = s isa AbstractVector && !isempty(s) ? s[1] : s
        lib isa Symbol && push!(libs, lib)
    end
    libs
end

# The `include` of `depout` (the .jl of a file) from `out`, relative to where `out` is.
_include_expr(depout::String, out::String) =
    Expr(:call, _R(Base, :include), :(@__MODULE__), Expr(:call, :joinpath, :(@__DIR__), relpath(depout, dirname(out))))

# Compiles the libraries `f` requires, each to its own .jl, and adds their `include` to `body`
# (before `f` itself, which finds the namespaces registered). As `require`, a namespace that is
# already loaded is not loaded again, and a library starts in an environment of its own.
function _compile_requires!(ctx::AotCtx, real::String, f, out::String, srcs::Vector{String}, body::Vector{String})
    for lib in _required_libs(f)
        haskey(NAMESPACES, lib) && continue
        push!(LOADING, real)   # a library is searched from the folder of the file that requires it
        path = try _ns_file_or_throw(lib) finally pop!(LOADING) end
        dep = realpath(path)
        dep in ctx.stack && throw(CompileError("require: cycle: $(basename(dep)) is being loaded"))
        env0 = ctx.env
        ctx.env = new_env()
        depout = try _compile_file!(ctx, path, _out_path(ctx, dep)) finally ctx.env = env0 end
        haskey(NAMESPACES, lib) ||
            throw(CompileError("require: $(basename(path)) did not define the namespace $lib (it starts with `(ns $lib)`?)"))
        append!(srcs, ctx.deps[dep])
        push!(body, string(_include_expr(depout, out)))
    end
end

function _compile_file!(ctx::AotCtx, path::String, out::String)
    real = realpath(path)
    haskey(ctx.done, real) && return ctx.done[real]
    if real in ctx.stack
        chain = join([basename(p) for p in ctx.stack[findfirst(==(real), ctx.stack):end]], " -> ")
        throw(CompileError("load: include cycle: $chain -> $(basename(real))"))
    end
    push!(ctx.stack, real)
    srcs = String[real]
    body = String[]
    env0 = ctx.env   # the namespace this file starts in; it is back in place when the file ends
    try
        r = PosReader(IOBuffer(read(path, String)))
        while true
            line = r.line
            try
                _skip_ws!(r)
                line = r.line
                f = read_file_form(r)
                f === EOF_MARK && break
                if _is_load(f)
                    dir = dirname(real)
                    dep = find_source(f.args[2]; dirs=[dir])
                    dep === nothing && throw(CompileError("load: file not found: $(f.args[2]) (searched in $dir)"))
                    depout = _compile_file!(ctx, dep, _out_path(ctx, realpath(dep)))
                    append!(srcs, ctx.deps[realpath(dep)])
                    ctx.inline ? append!(body, ctx.bodies[realpath(dep)]) : push!(body, string(_include_expr(depout, out)))
                else
                    ctx.inline ? _check_no_require(f) : _compile_requires!(ctx, real, f, out, srcs, body)
                    ex = compile_form(f, ctx.env)
                    Base.invokelatest(Core.eval, ctx.env.mod, ex)
                    push!(body, string(Base.remove_linenums!(_portable(ex, ctx.env.mod))))
                    ctx.inline || (ctx.env = next_env(f, ctx.env))   # after (ns x) the forms are compiled in x; include_lisp keeps defining in its module
                end
            catch e
                e isa InterruptException && rethrow()
                e isa FileError && rethrow()
                throw(FileError(e isa ReaderError ? string(path, ":", e.line, ":", e.col) : string(path, ":", line), e))
            end
        end
    finally
        pop!(ctx.stack)
        ctx.env = env0
    end
    srcs = unique(srcs)
    ctx.deps[real] = srcs
    if ctx.inline
        ctx.bodies[real] = body
        ctx.done[real] = out
        return out
    end
    outs = unique([ctx.done[s] for s in srcs if haskey(ctx.done, s) && s != real])
    io = IOBuffer()
    println(io, "# Generated by `lia compile`; do not edit.")
    for s in srcs
        println(io, "# lia-src ", _fingerprint(s), " ", s)
    end
    for o in outs
        println(io, "# lia-out ", o)
    end
    println(io, "import Lia")
    println(io, "Lia.import_core!(@__MODULE__)")
    for b in body
        println(io, b)
    end
    text = String(take!(io))
    mkpath(dirname(out))
    if isfile(out) && read(out, String) == text
        push!(ctx.res.unchanged, out)
    else
        write(out, text)
        push!(ctx.res.written, out)
    end
    ctx.done[real] = out
    out
end

# Is the entry .jl up to date? (header: hash of the .lisp files and existence of the .jl files it depends on)
function _up_to_date(out::AbstractString)
    isfile(out) || return false
    nsrc = 0
    for l in eachline(out)
        startswith(l, "# ") || break
        if startswith(l, "# lia-src ")
            m = match(r"^# lia-src (\S+) (.*)$", l)
            (m === nothing || !isfile(m[2]) || _fingerprint(m[2]) != m[1]) && return false
            nsrc += 1
        elseif startswith(l, "# lia-out ")
            isfile(l[11:end]) || return false
        end
    end
    nsrc > 0
end

"""
    compile_lisp(src; out=<src with .jl>) -> AotResult

Compiles `src` and the files it loads via `(load ...)` into .jl modules
(one per .lisp; `out` for the entry one, the others mirror the path relative
to `src` under the directory of `out`). If up to date, does nothing.
"""
function compile_lisp(src::AbstractString; out::AbstractString=splitext(src)[1] * ".jl")
    isfile(src) || throw(CompileError("compile: file not found: $src"))
    out = abspath(out)
    res = AotResult(out, String[], String[])
    if _up_to_date(out)
        push!(res.unchanged, out)
        return res
    end
    real = realpath(src)
    ctx = AotCtx(new_env(), dirname(real), dirname(out), String[], Dict{String,String}(),
                 Dict{String,Vector{String}}(), res, false, Dict{String,Vector{String}}())
    _isolated_namespaces(() -> _compile_file!(ctx, String(src), out))   # the registry the program builds is not the host's
    res
end

"""
    compile_inline(src) -> (exprs, srcs)

Like `compile_lisp`, but without writing .jl files (with `mod`, the working environment is
that module, which keeps the already-evaluated definitions): returns the emitted forms of `src`
(with those of the files it loads via `(load ...)` copied in place) and the
.lisp files they depend on, in execution order.
"""
function compile_inline(src::AbstractString, mod::Union{Module,Nothing}=nothing)
    isfile(src) || throw(CompileError("compile: file not found: $src"))
    real = realpath(src)
    res = AotResult("", String[], String[])
    ctx = AotCtx(mod === nothing ? new_env() : new_env(mod), dirname(real), dirname(real), String[], Dict{String,String}(),
                 Dict{String,Vector{String}}(), res, true, Dict{String,Vector{String}}())
    _compile_file!(ctx, String(src), real)
    exprs = Any[]
    for b in ctx.bodies[real]
        p = Meta.parseall(b)
        append!(exprs, a for a in p.args if !(a isa LineNumberNode))
    end
    exprs, ctx.deps[real]
end

"`lia compile SRC [-o OUT.jl]`; returns the exit code."
function compile_main(args::AbstractVector{<:AbstractString})
    src = nothing
    out = nothing
    i = 1
    while i <= length(args)
        a = args[i]
        if a == "-o"
            i == length(args) && (println(stderr, "lia: -o needs a file"); return 2)
            out = args[i += 1]
        elseif startswith(a, "-") || src !== nothing
            println(stderr, "lia compile: unexpected argument: ", a); return 2
        else
            src = a
        end
        i += 1
    end
    src === nothing && (println(stderr, "usage: lia compile FILE.lia [-o OUT.jl]"); return 2)
    try
        res = out === nothing ? compile_lisp(src) : compile_lisp(src; out)
        for f in res.written
            println("compiled ", f)
        end
        isempty(res.written) && println("up to date ", res.out)
        return 0
    catch e
        e isa InterruptException && rethrow()
        if e isa FileError
            println(stderr, e.where_, ": ", error_message(e.inner))
        else
            println(stderr, error_message(e))
        end
        return 1
    end
end
