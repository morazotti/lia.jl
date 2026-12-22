# AOT: `lia compile SRC [-o OUT.jl]` generates one .jl module per .lisp file.
#
# Each top-level form is compiled in order and also evaluated in a working env
# (later forms depend on defmacro/defun; World Age). The output contains only
# the already-emitted Expr: no reader or compiler at run time, and the core
# comes in via `import_core!`. A top-level `(load "file")` becomes an `include` of the .jl of `file`,
# compiled beforehand (dependency order); a `(load ...)` outside the top level is still
# resolved at run time (`include_lisp`).
#
# Namespaces: the compiler follows `ns`/`in-ns` as the loaders do. The libraries of `:require`,
# `:use` and a top-level `(require ...)` are compiled to a .jl of their own and included before
# the form that needs them. The forms after an `ns` are evaluated by the .jl in the module that
# `Lia.ns_env` holds for the namespace (`_aot_eval`), and a reference to another namespace's module
# becomes a lookup by name (`_portable`), so the .jl needs neither the registry of the compiler
# nor the .lia files. `compile_lisp` runs on an empty registry; `compile_inline` (include_lisp)
# has no registry at load time and keeps defining in its module.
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

# Name of the namespace whose module is `m`, or nothing.
function _ns_of(m::Module)
    for (n, e) in NAMESPACES
        e.mod === m && return n
    end
    nothing
end

# The module of the namespace `ns` at run time: `Lia.ns_env(:ns).mod`.
_ns_mod_expr(ns::Symbol) = Expr(:., Expr(:call, _R(@__MODULE__, :ns_env), QuoteNode(ns)), QuoteNode(:mod))

# Replaces, in the emitted Expr, what `show` does not reproduce: quoted literals containing a
# form, the CEnv and the Module of the working env (they become those of the loaded module), and
# the modules of other namespaces (`u/f`: they are looked up by name when the .jl loads).
function _portable(x, mod::Module)
    x === mod && return :(@__MODULE__)
    if x isa Module
        ns = _ns_of(x)
        ns === nothing || return _ns_mod_expr(ns)
    end
    if x isa GlobalRef && x.mod !== mod && _ns_of(x.mod) !== nothing
        return Expr(:., _ns_mod_expr(_ns_of(x.mod)), QuoteNode(x.name))
    end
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

# What a compiled .jl does with a form that follows `(ns x)`: evaluates its text in the module of
# `x` (the one the namespace registry holds, which `ns` created when the .jl loaded). The form
# refers to `Lia.…`, so the module gets the binding.
function _aot_eval(ns::Symbol, text::AbstractString)
    mod = ns_env(ns).mod
    isdefined(mod, :Lia) || Core.eval(mod, :(const Lia = $(@__MODULE__)))
    v = nothing
    for e in Meta.parseall(text).args
        e isa LineNumberNode || (v = Core.eval(mod, e))
    end
    v
end

_is_load(f) =_islist(f) && length(f.args) == 2 && f.args[1] === :load && f.args[2] isa AbstractString

# Where the .jl of `real` (a .lisp) goes: mirrors the path relative to the entry file.
function _out_path(ctx::AotCtx, real::String)
    rel = relpath(real, ctx.root)
    startswith(rel, "..") && throw(CompileError("compile: $real is outside $(ctx.root); only what lies under the entry file's directory can be compiled"))
    joinpath(ctx.outdir, splitext(rel)[1] * ".jl")
end

# Where the .jl of the library `lib` (file `real`) goes: as `_out_path` for one under the entry
# file's directory; one found elsewhere (`LIA_PATH`, the `lib/` of the installation) goes to
# `_lib/` under the output, by namespace name.
function _lib_out_path(ctx::AotCtx, real::String, lib::Symbol)
    startswith(relpath(real, ctx.root), "..") || return _out_path(ctx, real)
    joinpath(ctx.outdir, "_lib", replace(String(lib), '.' => '/') * ".jl")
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

# What the .jl runs instead of the `ns` or `require` form `f`. A macro that a `:refer` brings in
# is already expanded when the .jl is written and does not exist when it loads; `:refer :all` and
# `:use` take the names from the registry of the compiler, which the .jl does not have. Both
# become an explicit list of the names that are not macros. `f` itself if there is nothing to change.
function _pin_refers(f)
    _islist(f) && !isempty(f.args) || return f
    h = f.args[1]
    if h === :require
        rest = map(s -> _pin_spec(s, false), f.args[2:end])
        return all(rest .=== f.args[2:end]) ? f : Expr(:list, h, rest...)
    elseif h === :ns && length(f.args) >= 2
        rest = map(_pin_clause, f.args[3:end])
        return all(rest .=== f.args[3:end]) ? f : Expr(:list, h, f.args[2], rest...)
    end
    f
end

function _pin_clause(c)
    _islist(c) && !isempty(c.args) && _kw(c.args[1]) in (:require, :use) || return c
    use = _kw(c.args[1]) === :use
    specs = map(s -> _pin_spec(s, use), c.args[2:end])
    !use && all(specs .=== c.args[2:end]) ? c : Expr(:list, use ? QuoteNode(:require) : c.args[1], specs...)
end

# The names `from` brings in unqualified with `:refer :all`, as `_require_spec!` takes them, but the
# macros.
_plain_names(from::CEnv) =
    sort!(Symbol[n for n in from.globals if !startswith(String(n), "__") && !haskey(from.macros, n)])

# `lib`, `[lib :as a :refer [x y]]` or `[lib :refer :all]` (quoted or not) with the `:refer` pinned.
function _pin_spec(s, use::Bool)
    v = _ns_unquote(s)
    lib, opts = v isa AbstractVector && !isempty(v) ? (v[1], v[2:end]) : (v, Any[])
    lib isa Symbol && iseven(length(opts)) || return s
    from = get(NAMESPACES, lib, nothing)
    from === nothing && return s
    out = Any[lib]
    changed = use
    referred = false
    for i in 1:2:length(opts)
        k, val = opts[i], opts[i+1]
        if _kw(k) === :refer
            referred = true
            if _kw(val) === :all
                val = _plain_names(from)
                changed = true
            elseif val isa AbstractVector
                kept = filter(n -> !(n isa Symbol && haskey(from.macros, n)), val)
                changed |= length(kept) != length(val)
                val = kept
            end
        end
        push!(out, k, val)
    end
    use && !referred && push!(out, QuoteNode(:refer), _plain_names(from))
    changed || return s
    s isa Expr && s.head === :quote ? Expr(:quote, out) : out
end

# The `include` of `depout` (the .jl of a file) from `out` into the module `into`, relative to where `out` is.
_include_expr(depout::String, out::String, into) =
    Expr(:call, _R(Base, :include), into, Expr(:call, :joinpath, :(@__DIR__), relpath(depout, dirname(out))))

# Compiles the libraries `f` requires, each to its own .jl, and adds their `include` to `body`
# (before `f` itself, which finds the namespaces registered). As `require`, a namespace that is
# already loaded is not loaded again, and a library starts in an environment of its own. As `ns`,
# the namespace `f` names is registered before its libraries load, so that two namespaces can
# require each other.
function _compile_requires!(ctx::AotCtx, real::String, f, out::String, srcs::Vector{String}, body::Vector{String})
    nsname = _islist(f) && length(f.args) >= 2 && f.args[1] === :ns && f.args[2] isa Symbol ? f.args[2] : nothing
    registered = false
    for lib in _required_libs(f)
        haskey(NAMESPACES, lib) && continue
        if nsname !== nothing && !registered
            ns_env(nsname)
            push!(body, string(Expr(:call, _R(@__MODULE__, :ns_env), QuoteNode(nsname))))
            registered = true
            haskey(NAMESPACES, lib) && continue
        end
        push!(LOADING, real)   # a library is searched from the folder of the file that requires it
        path = try _ns_file_or_throw(lib) finally pop!(LOADING) end
        dep = realpath(path)
        dep in ctx.stack && throw(CompileError("require: cycle: $(basename(dep)) is being loaded"))
        env0 = ctx.env
        ctx.env = new_env()
        depout = try _compile_file!(ctx, path, _lib_out_path(ctx, dep, lib)) finally ctx.env = env0 end
        haskey(NAMESPACES, lib) ||
            throw(CompileError("require: $(basename(path)) did not define the namespace $lib (it starts with `(ns $lib)`?)"))
        append!(srcs, ctx.deps[dep])
        # a library runs in a module of its own until its `ns`, as in `require`
        push!(body, string(_include_expr(depout, out, Expr(:call, :Module, QuoteNode(:user_file)))))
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
    ns = nothing     # the namespace the file switched to with ns/in-ns: its forms go to that module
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
                    if ctx.inline
                        append!(body, ctx.bodies[realpath(dep)])
                    else
                        push!(body, string(_include_expr(depout, out, ns === nothing ? :(@__MODULE__) : _ns_mod_expr(ns))))
                    end
                else
                    ctx.inline ? _check_no_require(f) : _compile_requires!(ctx, real, f, out, srcs, body)
                    ex = compile_form(f, ctx.env)
                    Base.invokelatest(Core.eval, ctx.env.mod, ex)
                    f2 = ctx.inline ? f : _pin_refers(f)
                    text = string(Base.remove_linenums!(_portable(f2 === f ? ex : compile_form(f2, ctx.env), ctx.env.mod)))
                    push!(body, ns === nothing ? text :
                                string(Expr(:call, _R(@__MODULE__, :_aot_eval), QuoteNode(ns), text)))
                    if !ctx.inline   # after (ns x) the forms are compiled in x; include_lisp keeps defining in its module
                        nxt = next_env(f, ctx.env)
                        if nxt !== ctx.env
                            ns = _ns_of(nxt.mod)
                            ctx.env = nxt
                        end
                    end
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
