# namespaces: `(ns my.app (:require [my.util :as u :refer [f]]))`, `(in-ns 'x)`, `(require ...)`
# and qualified symbols `u/f`.
#
# A namespace is a Julia module of its own (with the core imported) and its `CEnv`. Names
# defined in it (`def`, `defn`, `defmacro`...) live in the module; another namespace sees them
# as `ns/name`, through an alias (`:as`) or the full name, or unqualified after `:refer`.
# `(require 'a.b)` runs the file `a/b.lia` (or `.lisp`) the first time: it is searched in
# `LIA_PATH` (a list separated by `:`), and from the folder of the file that is loading up to the
# root, also in each `src/`, then the working directory and its `src/`, and last the `lib/` of the
# Lia installation. Dashes in the name become underscores in the file name (`my-app.core` is
# `my_app/core.lia`).
#
# The top-level loops (REPL, files, server, eval_string) call `next_env` after a form, so that
# an `ns` or `in-ns` form changes the namespace the next forms are compiled in. An `ns` inside
# another form (`do`, `let`) creates the namespace but does not switch to it.
#
# Not supported yet: `:import`, prefix lists in `:require`, private names (`defn-` is public),
# syntax-quote qualification (macros are non-hygienic: write `my.util/helper` in a macro that
# is used from another namespace), `lia compile` of files with `ns`.

"The namespaces: name -> environment (a module of its own)."
const NAMESPACES = Dict{Symbol,CEnv}()
"Aliases (`:as`) of each namespace's module: alias -> namespace name."
const NS_ALIASES = Dict{Module,Dict{Symbol,Symbol}}()

"The environment of the namespace `name`, created (with the core) if it does not exist."
ns_env(name::Symbol) = get!(() -> new_env(Module(name)), NAMESPACES, name)

"Name of the namespace whose environment is `env`."
function ns_name(env::CEnv)
    for (n, e) in NAMESPACES
        e.mod === env.mod && return n
    end
    nameof(env.mod)
end

# ---- qualified symbols --------------------------------------------------------------

# `a.b/f` -> (environment of a.b, :f), or nothing if `sym` is not qualified.
function _qualified(sym::Symbol, env::CEnv)
    s = String(sym)
    i = findlast('/', s)
    (i === nothing || i == 1 || i == lastindex(s)) && return nothing
    alias, name = Symbol(s[1:prevind(s, i)]), Symbol(s[nextind(s, i):end])
    full = get(get(NS_ALIASES, env.mod, Dict{Symbol,Symbol}()), alias, alias)
    target = get(NAMESPACES, full, nothing)
    target === nothing && throw(CompileError("no such namespace: $alias (in $(s))" *
        (full === alias ? "; use (require '$alias) or (ns ... (:require [$alias])) first" : "")))
    target, name
end

# ---- finding and loading files ------------------------------------------------------------

"The `lib/` folder of the Lia installation: its libraries (`symbolic`...) are found by `require` from any project."
const LIA_LIB_DIR = normpath(joinpath(@__DIR__, "..", "lib"))

function _ns_roots()
    roots = String[split(get(ENV, "LIA_PATH", ""), ':'; keepempty=false)...]
    if !isempty(LOADING)
        d = dirname(LOADING[end])
        while true
            push!(roots, d, joinpath(d, "src"))
            nd = dirname(d)
            nd == d && break
            d = nd
        end
    end
    push!(roots, pwd(), joinpath(pwd(), "src"), LIA_LIB_DIR)
    unique(roots)
end

function _ns_file(lib::Symbol)
    rel = replace(String(lib), '.' => '/')
    for r in unique([replace(rel, '-' => '_'), rel])
        p = find_source(r; dirs=_ns_roots())
        p === nothing || return p
    end
    nothing
end

# The file of the namespace `lib`, or a CompileError that lists where it was looked for.
function _ns_file_or_throw(lib::Symbol)
    path = _ns_file(lib)
    path === nothing && throw(CompileError(
        "require: cannot find namespace $lib (looked for $(replace(String(lib), '.' => '/')).lia in $(join(_ns_roots(), ", ")))"))
    path
end

# Loads the namespace `lib` (once, unless `reload`) and returns its environment.
function _require_lib(lib::Symbol; reload::Bool=false)
    haskey(NAMESPACES, lib) && !reload && return NAMESPACES[lib]
    path = _ns_file_or_throw(lib)
    real = realpath(path)
    if real in LOADING
        throw(CompileError("require: cycle: $(basename(real)) is being loaded"))
    end
    try
        _run_file(path, new_env(Module(:user_file)))
    catch e
        e isa FileError && throw(CompileError(string(e.where_, ": ", error_message(e.inner))))
        rethrow()
    end
    haskey(NAMESPACES, lib) ||
        throw(CompileError("require: $(basename(path)) did not define the namespace $lib (it starts with `(ns $lib)`?)"))
    NAMESPACES[lib]
end

"""
Runs `f()` with an empty namespace registry (and no aliases) and puts the previous one back
afterwards: what `f` defines does not leak out, and what was loaded before does not hide a file.
"""
function _isolated_namespaces(f)
    nss, aliases = copy(NAMESPACES), copy(NS_ALIASES)
    empty!(NAMESPACES); empty!(NS_ALIASES)
    try
        f()
    finally
        empty!(NAMESPACES); merge!(NAMESPACES, nss)
        empty!(NS_ALIASES); merge!(NS_ALIASES, aliases)
    end
end

# ---- refer ------------------------------------------------------------------------------

# `names` are brought into `into` unqualified: macros are copied, the rest is imported.
function _refer!(into::CEnv, from::CEnv, libname::Symbol, names)
    mname = Symbol("__ns_", replace(String(libname), r"[^\w]" => "_"))
    isdefined(into.mod, mname) || Core.eval(into.mod, :(const $mname = $(from.mod)))
    for n in names
        s = kebab_to_snake(n)
        if haskey(from.macros, n)
            into.macros[n] = from.macros[n]
        elseif Base.invokelatest(isdefined, from.mod, s)
            Core.eval(into.mod, Expr(:import, Expr(:(:), Expr(:., :., mname), Expr(:., s))))
            push!(into.globals, s)
        else
            throw(CompileError("refer: $n is not defined in $libname"))
        end
    end
end

_ns_unquote(x) = x isa Expr && x.head === :quote ? x.args[1] : x
_kw(x) = x isa QuoteNode ? x.value : nothing

# [lib :as alias :refer [a b]] | lib | [lib :refer :all]
function _require_spec!(into::CEnv, spec; use::Bool=false, reload::Bool=false)
    spec = _ns_unquote(spec)
    lib, opts = spec isa AbstractVector && !isempty(spec) ? (spec[1], spec[2:end]) : (spec, Any[])
    lib isa Symbol || throw(CompileError("require: namespace name expected, got $(print_str(lib))"))
    iseven(length(opts)) || throw(CompileError("require: odd options in $(print_str(spec))"))
    from = _require_lib(lib; reload)
    refer = use ? :all : nothing
    for i in 1:2:length(opts)
        k, v = _kw(opts[i]), opts[i+1]
        if k === :as
            v isa Symbol || throw(CompileError("require: :as expects a symbol"))
            get!(Dict{Symbol,Symbol}, NS_ALIASES, into.mod)[v] = lib
        elseif k === :refer
            refer = _kw(v) === :all ? :all :
                    v isa AbstractVector && all(x -> x isa Symbol, v) ? v :
                    throw(CompileError("require: :refer expects a vector of names or :all"))
        else
            throw(CompileError("require: unknown option $(print_str(opts[i]))"))
        end
    end
    if refer === :all   # globals are kept in snake_case, macros as they were written
        refer = filter(n -> !startswith(String(n), "__"), sort!(collect(union(from.globals, keys(from.macros)))))
    end
    refer === nothing || _refer!(into, from, lib, refer)
    lib
end

# The environment the next top-level form is compiled in, after `form` was evaluated in `env`.
function next_env(form, env::CEnv)
    _islist(form) && length(form.args) >= 2 || return env
    h = form.args[1]
    (h === :ns || h === Symbol("in-ns")) || return env
    n = _ns_unquote(form.args[2])
    n isa Symbol ? ns_env(n) : env
end

# ---- ns, in-ns, require, alias -----------------------------------------------------------------

function _ns_runtime(name::Symbol, clauses::Base.RefValue)
    env = ns_env(name)
    for c in clauses[]
        c isa AbstractString && continue
        c isa Vector && (c = Expr(:list, c...))   # `lia compile` delivers a quoted list as a Vector{Any}
        _islist(c) && !isempty(c.args) && c.args[1] isa QuoteNode ||
            throw(CompileError("ns: invalid clause $(print_str(c))"))
        kw = c.args[1].value
        if kw === :require || kw === :use
            foreach(s -> _require_spec!(env, s; use=kw === :use), c.args[2:end])
        elseif kw === Symbol("require-jl")
            foreach(s -> _jl_require_spec!(env.mod, s), c.args[2:end])
        elseif kw === Symbol("refer-clojure")
            nothing
        else
            throw(CompileError("ns: unsupported clause (:$kw ...); use :require, :require-jl or :use"))
        end
    end
    name
end

@special "ns" a e begin
    _arity("ns", a, 1, typemax(Int))
    a[1] isa Symbol || throw(CompileError("ns: the namespace name must be a symbol, got $(print_str(a[1]))"))
    Expr(:call, _R(@__MODULE__, :_ns_runtime), QuoteNode(a[1]), Expr(:call, _R(Base, :Ref), QuoteNode(a[2:end])))
end

function _in_ns_runtime(name)
    name isa Symbol || throw(CompileError("in-ns: a quoted symbol expected, got $(print_str(name))"))
    ns_env(name)
    name
end
@special "in-ns" a e (_arity("in-ns", a, 1); Expr(:call, _R(@__MODULE__, :_in_ns_runtime), compile_form(a[1], e)))

function _require_runtime(env::CEnv, specs, reload::Bool)
    for s in specs[]
        _require_spec!(env, s; reload)
    end
    nothing
end

@special "require" a e begin
    reload = any(x -> _kw(x) === :reload, a)
    specs = filter(x -> _kw(x) !== :reload, a)
    Expr(:call, _R(@__MODULE__, :_require_runtime), e, Expr(:call, _R(Base, :Ref), QuoteNode(specs)), reload)
end
