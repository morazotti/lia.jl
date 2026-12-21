# compiler: read form (reader) -> Julia Expr, directly, with no intermediate AST.
#
# Lisp-1, lexical scope (Julia's). User variables keep their name in the Expr
# (kebab -> snake, no #N suffix); only compiler temporaries use gensym,
# with a readable name. Macros are not hygienic (as in CL).
#
# Formas: quote quasiquote if progn when unless and or not cond let let* lambda
# defun defstruct defmacro defvar defparameter setf setq dotimes dolist apply -> ->>
# make-hash-table gethash (:k map [default]). Out of v1: dynamic scope,
# restarts, values.

struct CompileError <: Exception
    msg::String
end
Base.showerror(io::IO, e::CompileError) = print(io, "CompileError: ", e.msg)

"Symbol with no definition in the evaluation module (or in `Mod:name`)."
struct UndefinedSymbolError <: Exception
    name::Symbol
    scope::Union{Module,Nothing}
end
function Base.showerror(io::IO, e::UndefinedSymbolError)
    print(io, "UndefinedSymbolError: undefined symbol: ", e.name)
    e.scope === nothing || print(io, " (in ", e.scope, ")")
end

# nil and false are false; everything else is true.
truthy(x) = x !== nothing && x !== false
# nil is the empty list in dolist and ,@
_seq(x) = x === nothing ? () : x

"""
Compilation environment: module where definitions are evaluated, defined
macros (`defmacro`), declared globals (`defvar`/`defparameter`) and the
visible lexical names.
"""
# A visible `block`. `kind` is :label (@label/@goto) or :return (native return,
# for the block of a defun/defmethod). `crossed` is set when a lambda sits
# between the block and the code looking at it: return-from is then an error.
struct BlockEntry
    name::Any                  # Symbol, or nothing for the nil block
    kind::Symbol
    label::Symbol
    var::Symbol
    ret::Any                   # return type to assert on :return exits, or nothing
    used::Base.RefValue{Bool}
    crossed::Bool
    extents::Int               # dynamic extents (handler-bind...) open when the block began; see EXTENT_TOKENS
end

struct CEnv
    mod::Module
    macros::Dict{Symbol,Any}
    globals::Set{Symbol}
    locals::Set{Symbol}
    ftypes::Dict{Symbol,Any}   # (declaim (ftype ...)): name -> (param types, return)
    opts::Dict{Symbol,Int}     # (declaim (optimize ...)): quality -> value
    blocks::Vector{BlockEntry} # visible block names, innermost last
    specials::Set{Symbol}      # (declaim (special ...)): dynamically scoped variables
end
# The environment `new_env` made for each module: `(eval form)` compiles in it at run time.
const ENV_OF_MOD = Dict{Module,Any}()

function new_env(mod::Module=Module())
    import_core!(mod)
    ENV_OF_MOD[mod] = CEnv(mod, Dict{Symbol,Any}(), Set{Symbol}(), Set{Symbol}(), Dict{Symbol,Any}(), Dict{Symbol,Int}(), BlockEntry[], Set{Symbol}())
end
_bind(env::CEnv, names) = CEnv(env.mod, env.macros, env.globals, union(env.locals, names), env.ftypes, env.opts, env.blocks, env.specials)
_with_blocks(env::CEnv, blocks) = CEnv(env.mod, env.macros, env.globals, env.locals, env.ftypes, env.opts, blocks, env.specials)

# Function boundary: the blocks outside it stay visible only to report the error.
_cross(env::CEnv) = _with_blocks(env, [BlockEntry(b.name, b.kind, b.label, b.var, b.ret, b.used, true, b.extents) for b in env.blocks])

# ---- utilities ------------------------------------------------------------

const _R = GlobalRef
_truthy_ref = _R(@__MODULE__, :truthy)

_islist(x) = x isa Expr && x.head === :list
_head(x) = _islist(x) && !isempty(x.args) ? x.args[1] : nothing
_gensym(name) = gensym(name)

# CL operators with a different name in Julia.
const OP_ALIASES = Dict{Symbol,Symbol}(:(=) => :(==), Symbol("/=") => :(!=),
    :eq => :(===), :eql => :(===), :equal => :(==), :expt => :^)

# Globals set to `(julia-type spec)`, per module: (module, snake name) -> the type as an Expr.
# A call `(V ...)` of such a name compiles to a call of the type; see `_note_type_alias!`.
const _TYPE_ALIASES = Dict{Tuple{Module,Symbol},Any}()

const BOOL_FNS = Set{Symbol}([:<, :>, :<=, :>=, :(==), :(!=), :(===), :(!==), :isa, :!,
    :isempty, :isnothing, :in, :isequal, :isdefined, :haskey])

_is_bool_expr(x::Bool) = true
_is_bool_expr(x::Expr) =
    (x.head === :call && (x.args[1] in BOOL_FNS || x.args[1] == _truthy_ref)) ||
    (x.head in (:&&, :||) && all(_is_bool_expr, x.args))
_is_bool_expr(x) = false

# expr in test position: Bool directly when it is already Bool, otherwise truthy(expr).
_test(x) = _is_bool_expr(x) ? x : Expr(:call, _truthy_ref, x)

_block(xs::Vector) = Expr(:block, xs...)

function _mentions(form, names)
    form isa Symbol && return form in names
    form isa Expr && return any(a -> _mentions(a, names), form.args)
    form isa AbstractVector && return any(a -> _mentions(a, names), form)
    form isa AbstractDict && return any(p -> _mentions(p.first, names) || _mentions(p.second, names), form)
    false
end

# ---- special (dynamic) variables ---------------------------------------------
# A variable declared with (declaim (special *x*)) is a global constant ScopedValue{Ref{Any}}
# (same name as the variable): reading is x[][], setf is x[][] = v, and a let that rebinds
# it becomes with(x => Ref{Any}(v)) do ... end. The Ref makes setf affect only the
# innermost dynamic binding. Undeclared variables never touch ScopedValue.

_is_special(s::Symbol, env::CEnv) = s in env.specials && !(s in env.locals)
_special_ref(s::Symbol) = Expr(:ref, s)
# `const s = ScopedValue{Ref{Any}}(ref)` unless already defined (a repeated declaim is harmless)
function _special_const(s::Symbol, ref)
    sv = Expr(:curly, _R(Base.ScopedValues, :ScopedValue), Expr(:curly, _R(Base, :Ref), :Any))
    here = Expr(:macrocall, Symbol("@__MODULE__"), nothing)
    Expr(:if, Expr(:call, :!, Expr(:call, _R(Base, :isdefined), here, QuoteNode(s))),
         Expr(:const, Expr(:(=), s, Expr(:call, sv, ref))))
end
_special_with(s::Symbol, v, body) =
    Expr(:call, _R(Base.ScopedValues, :with),
         Expr(:->, Expr(:tuple), Expr(:block, body)),
         Expr(:call, :(=>), s, Expr(:call, Expr(:curly, _R(Base, :Ref), :Any), v)))

# A metadata flag, `^:const` or `^:mutable`: a symbol that starts with `^:`. Only `def` and `defstruct`
# take them (see `_take_meta` in clojure.jl); anywhere else it is an error.
_is_flag(x) = x isa Symbol && length(String(x)) > 2 && startswith(String(x), "^:")
_flag_error(x) = CompileError("$(x): a metadata flag is only valid in def and defstruct")
# ---- symbols ---------------------------------------------------------------

# a.b.c (dot in the middle) becomes qualified access a.b.c; `.+` and `..` stay as they are.
function _sym(s::Symbol)
    s === :t && return true
    str = String(s)
    if length(str) > 1 && !startswith(str, ".") && !endswith(str, ".") &&
       !startswith(str, "@") && occursin('.', str) && !occursin("..", str)
        parts = split(str, '.')
        all(p -> !isempty(p) && !isdigit(first(p)), parts) || return kebab_to_snake(s)
        ex = kebab_to_snake(Symbol(parts[1]))
        for p in parts[2:end]
            ex = Expr(:., ex, QuoteNode(kebab_to_snake(Symbol(p))))
        end
        return ex
    end
    kebab_to_snake(s)
end

# ---- core -----------------------------------------------------------------

"""
    compile_form(form, env) -> Expr

Compiles a read form into a Julia Expr. `defmacro` and the macros
used during compilation run in `env.mod`.
"""
function compile_form(x::Symbol, env::CEnv)
    _is_flag(x) && throw(_flag_error(x))
    if (q = _qualified(x, env)) !== nothing
        return _R(q[1].mod, kebab_to_snake(q[2]))   # u/f: the namespace's own binding
    end
    r = _sym(x)
    r isa Symbol && _is_special(r, env) ? Expr(:ref, _special_ref(r)) : r
end
compile_form(x::QuoteNode, env::CEnv) = x
compile_form(x::Union{Number,AbstractString,AbstractChar,Bool,Nothing}, env::CEnv) = x
compile_form(x::AbstractVector, env::CEnv) = Expr(:vect, (compile_form(e, env) for e in x)...)
function compile_form(x::AbstractMatrix, env::CEnv)
    rows = [Expr(:row, (compile_form(x[i, j], env) for j in axes(x, 2))...) for i in axes(x, 1)]
    Expr(:vcat, rows...)
end
function compile_form(x::AbstractArray, env::CEnv)
    # N-dimensional: builds with reshape of the vector in column order
    Expr(:call, _R(Base, :reshape), Expr(:vect, (compile_form(e, env) for e in vec(x))...), size(x))
end
function compile_form(x::AbstractDict, env::CEnv)
    isempty(x) && return Expr(:call, _R(Base, :Dict))
    Expr(:call, _R(Base, :Dict),
         (Expr(:call, :(=>), compile_form(k, env), compile_form(v, env)) for (k, v) in x)...)
end
compile_form(x, env::CEnv) = x  # already-evaluated values (e.g. coming from macros)

function compile_form(x::Expr, env::CEnv)
    h = x.head
    h === :list && return _compile_list(x, env)
    h === :quote && return QuoteNode(x.args[1])
    h === :quasiquote && return _qq(x.args[1], 1, env)
    h === :unquote && throw(CompileError("unquote outside quasiquote"))
    h === :unquote_splice && throw(CompileError(",@ outside quasiquote"))
    if h === :.
        a = x.args[1]
        b = x.args[2]
        return Expr(:., compile_form(a, env), b isa QuoteNode ? QuoteNode(kebab_to_snake(b.value)) : compile_form(b, env))
    end
    Expr(h, (compile_form(a, env) for a in x.args)...)
end

function _compile_list(x::Expr, env::CEnv)
    isempty(x.args) && return nothing
    f, args = x.args[1], x.args[2:end]
    if f isa Symbol && (q = _qualified(f, env)) !== nothing
        haskey(q[1].macros, q[2]) && return compile_form(_expand(q[2], args, q[1]), env)
    elseif f isa Symbol
        kebab_to_snake(f) in env.locals || begin
            haskey(env.macros, f) && return compile_form(_expand(f, args, env), env)
            sf = get(SPECIAL, f, nothing)
            sf === nothing || return sf(args, env)
            T = get(_TYPE_ALIASES, (env.mod, kebab_to_snake(f)), nothing)
            T === nothing || return _call(T, args, env, f)
            startswith(String(f), "@") && return _macrocall(f, args, env)
        end
    elseif f isa QuoteNode
        throw(CompileError("a keyword is not a function: write (get m :$(f.value))"))
    elseif f === :(::)
        length(args) == 2 && return Expr(:(::), compile_form(args[1], env), julia_type(args[2]))
        return Expr(:(::), (compile_form(a, env) for a in args)...)
    end
    fc = compile_form(f, env)
    fc isa Symbol && (fc = get(OP_ALIASES, fc, fc))
    _call(fc, args, env, f)
end

# Core functions that read their own keywords as positional arguments
# (reduce, make-array...): there `:k` remains a value. `sort` already accepts
# Julia kwargs (`stable-sort` too).
const _CORE_KEYWORD_FNS = (:sort, :stable_sort)

# Generic functions (defgeneric/defmethod) per module: their arguments are
# positional (`(g :a 1)` with an `(eql :a)` specializer), so they do not become kwargs.
const _GENERICS = Set{Tuple{Module,Symbol}}()

# Call `(f a b :k v ...)`: the trailing `:k v` pairs become `f(a, b; k=v)`.
# The suffix starts at the first keyword and only applies if everything after it is
# keyword/value pairs; otherwise the keywords stay as positional values (`(f x :a)`).
# To pass a keyword as the value of a kwarg, put it in the value position
# (`(sort v :by :a)`); as a positional argument, use `'a` or an unpaired keyword.
function _call(fc, args, env::CEnv, f)
    i = findfirst(a -> a isa QuoteNode, args)
    if i !== nothing && iseven(length(args) - i + 1) &&
       all(j -> args[j] isa QuoteNode, i:2:length(args)) && !_core_keyword_fn(f, env)
        kws = [Expr(:kw, kebab_to_snake(args[j].value), compile_form(args[j+1], env))
               for j in i:2:length(args)]
        return Expr(:call, fc, Expr(:parameters, kws...),
                    (compile_form(a, env) for a in args[1:i-1])...)
    end
    Expr(:call, fc, (compile_form(a, env) for a in args)...)
end

_core_keyword_fn(f, env) = f isa Symbol && !(kebab_to_snake(f) in env.locals) &&
    ((env.mod, kebab_to_snake(f)) in _GENERICS ||
     !(kebab_to_snake(f) in _CORE_KEYWORD_FNS) && kebab_to_snake(f) in Prelude.core_names())

function _expand(name::Symbol, args, env::CEnv)
    try
        Base.invokelatest(env.macros[name], args...)
    catch e
        e isa MethodError && e.f === env.macros[name] &&
            throw(CompileError("wrong number of arguments for macro $name"))
        rethrow()
    end
end

"""Expands the top-level macro of `form` until it is no longer a macro call."""
function macroexpand_form(form, env::CEnv)
    while _islist(form) && _head(form) isa Symbol && haskey(env.macros, _head(form)) &&
          !(kebab_to_snake(_head(form)) in env.locals)
        form = _expand(_head(form), form.args[2:end], env)
    end
    form
end

_macrocall(f, args, env) =
    Expr(:macrocall, f, LineNumberNode(0, :lia), (compile_form(a, env) for a in args)...)

# ---- body, parameters ------------------------------------------------------

_body(forms, env) = isempty(forms) ? nothing : Expr(:block, (compile_form(f, env) for f in forms)...)

# Lambda-list parameter -> (parameter Expr, introduced name)
function _param(p, env, decls=Dict{Symbol,Any}())
    p isa Symbol && _is_flag(p) && throw(_flag_error(p))
    if p isa Symbol
        T = get(decls, kebab_to_snake(p), nothing)
        return T === nothing ? _sym(p) : Expr(:(::), kebab_to_snake(p), T), kebab_to_snake(p)
    elseif _islist(p) && _head(p) === :(::)
        n = p.args[2]
        n isa Symbol || throw(CompileError("invalid parameter: $(print_str(p))"))
        return Expr(:(::), kebab_to_snake(n), julia_type(p.args[3])), kebab_to_snake(n)
    end
    throw(CompileError("invalid parameter: $(print_str(p))"))
end

# (a b &optional (c 1) &rest r &key (k 2)) -> (list of Julia params, names)
function _lambda_list(ll, env, decls=Dict{Symbol,Any}())
    _islist(ll) || throw(CompileError("parameter list expected, got $(print_str(ll))"))
    # Clojure's `&` is &rest
    any(p -> p === :(&), ll.args) && (ll = Expr(:list, (p === :(&) ? Symbol("&rest") : p for p in ll.args)...))
    params, kws, names = Any[], Any[], Symbol[]
    mode = :req
    for p in ll.args
        if p === Symbol("&optional"); mode = :opt; continue
        elseif p === Symbol("&rest"); mode = :rest; continue
        elseif p === Symbol("&key"); mode = :key; continue
        end
        if mode === :req
            # (x type): same as x::type (an annotation, not a dispatch specializer as in defmethod)
            if _islist(p) && _head(p) !== :(::) && length(p.args) == 2 && p.args[1] isa Symbol
                p = Expr(:list, :(::), p.args[1], p.args[2])
            end
            e, n = _param(p, env, decls)
            push!(params, e); push!(names, n)
        elseif mode === :rest
            e, n = _param(p, env)
            push!(params, Expr(:..., e)); push!(names, n)
        else
            sym, init = p isa Symbol ? (p, nothing) :
                (_islist(p) && length(p.args) in (1, 2)) ? (p.args[1], length(p.args) == 2 ? p.args[2] : nothing) :
                throw(CompileError("invalid $(mode) parameter: $(print_str(p))"))
            e, n = _param(sym, env, decls)
            push!(names, n)
            default = compile_form(init, env)
            # a typed parameter with no default is `nothing` when omitted, so its type admits Nothing
            default === nothing && e isa Expr && e.head === :(::) &&
                (e = Expr(:(::), e.args[1], Expr(:curly, :Union, e.args[2], :Nothing)))
            kw = Expr(:kw, e, default)
            push!(mode === :opt ? params : kws, kw)
        end
    end
    length(unique(names)) == length(names) ||
        throw(CompileError("repeated parameter in $(print_str(ll))"))
    nrest = count(p -> p === Symbol("&rest"), ll.args)
    nrest <= 1 || throw(CompileError("repeated &rest in $(print_str(ll))"))
    if nrest == 1
        i = findfirst(p -> p === Symbol("&rest"), ll.args)
        i == length(ll.args) - 1 ||
            throw(CompileError("&rest must be followed by exactly one parameter, the last: $(print_str(ll))"))
    end
    isempty(kws) || pushfirst!(params, Expr(:parameters, kws...))
    params, names
end

function _lambda(ll, body, env)
    decls, body = parse_declarations(body)
    params, names = _lambda_list(ll, env, decls)
    Expr(:function, Expr(:tuple, params...), _body_or_nil(body, _bind(_cross(env), names)))
end
# Safepoint at the top of each generated loop iteration: Julia delivers SIGINT (Ctrl-C /
# the server's `interrupt`) only at safepoints, and an allocation-free loop has none.
const LOOP_SAFEPOINTS = Ref(true)
_loop_body(body) = LOOP_SAFEPOINTS[] ? Expr(:block, Expr(:call, GlobalRef(Base.GC, :safepoint)), body) : body

_body_or_nil(forms, env) = isempty(forms) ? Expr(:block, nothing) : _body(forms, env)

# ---- special forms -------------------------------------------------------

const SPECIAL = Dict{Symbol,Function}()
# Square brackets: `[x y]` is a Vector for the reader; in the parameter/binding position of
# these forms (name => argument position) it stands for the list `(x y)`. In let/let* a vector
# of non-lists is flat, `[x 1 y 2]` = `((x 1) (y 2))`.
const BRACKET_POS = Dict("lambda" => 1, "defmacro" => 2, "defgeneric" => 2,
                         "defmethod" => 2, "dotimes" => 1, "dolist" => 1,
                         "dotimes-1" => 1, "doindex" => 1,
                         "multiple-value-bind" => 1, "let*" => 1,
                         "do" => 1, "do*" => 1)

function _bracket_list(x::AbstractVector, flat::Bool, who)
    if flat && !all(_islist, x)
        iseven(length(x)) || throw(CompileError("($who ...): [name value ...] needs an even number of forms"))
        return Expr(:list, (Expr(:list, x[i], x[i+1]) for i in 1:2:length(x))...)
    end
    Expr(:list, x...)
end

# A `^T` hint before a binding name, `[^double-float s 0.0 n 1]`, is the declaration
# `(declare (type double-float s))` put at the start of the body; the vector keeps the names and values.
function _norm_brackets_let(a, who="let")
    a = copy(a)
    bv, hints = _binding_hints(a[1])
    a[1] = _bracket_list(bv, true, who)
    isempty(hints) && return a
    Any[a[1], Expr(:list, :declare, (Expr(:list, :type, T, n) for (n, T) in hints)...), a[2:end]...]
end

function _norm_brackets(name, a)
    pos = BRACKET_POS[name]
    (pos <= length(a) && a[pos] isa AbstractVector) || return a
    name == "let*" && return _norm_brackets_let(a, name)
    a = copy(a)
    a[pos] = _bracket_list(a[pos], false, name)
    a
end

macro special(name, args, env, body)
    norm = haskey(BRACKET_POS, name) ? :($(esc(args)) = _norm_brackets($name, $(esc(args)))) : nothing
    :(SPECIAL[Symbol($name)] = ($(esc(args)), $(esc(env))) -> ($norm; $(esc(body))))
end

# Runtime of with-open-file: the opened stream, or nothing when the options say not to open it.
function _open_file(path, opts::Pair...)
    o = Dict{Symbol,Any}(Symbol(replace(String(k), '-' => '_')) => v for (k, v) in opts)
    for k in keys(o)
        k in (:direction, :if_exists, :if_does_not_exist) ||
            throw(ArgumentError("with-open-file: unknown option :$k"))
    end
    dir = get(o, :direction, :input)
    ifex = get(o, :if_exists, dir === :append ? :append : :supersede)
    ifne = get(o, :if_does_not_exist, dir === :input ? :error : :create)
    path = string(path)
    exists = ispath(path)
    if !exists
        ifne === :error && dir === :input && return open(path, "r")  # Julia's own error, with the path
        ifne === :error && throw(SystemError("opening file \"$path\"", 2))
        ifne === nothing && return nothing
    end
    if dir === :input
        return open(path, "r")
    elseif dir === :output || dir === :append
        if exists
            ifex === :error && throw(ArgumentError("with-open-file: file already exists: $path"))
            ifex === nothing && return nothing
            ifex in (:supersede, :append, :overwrite) ||
                throw(ArgumentError("with-open-file: invalid :if-exists $ifex"))
        end
        mode = dir === :append || ifex === :append ? "a" : "w"
        return open(path, mode)
    end
    throw(ArgumentError("with-open-file: :direction must be :input, :output or :append, got $dir"))
end

_close_file(io) = close(io)

function _arity(name, args, lo, hi=lo)
    lo <= length(args) <= hi ||
        throw(CompileError("($name ...): expected $(lo == hi ? lo : "$lo to $hi") arguments, got $(length(args))"))
end

@special "quote" a e (_arity("quote", a, 1); QuoteNode(a[1]))
# (eval form): compiles and evaluates the value of `form` in the module's global
# environment (globals, defuns, macros; not lexical variables).
# A quoted list arrives at run time as a Vector{Any} (see `_spec` in core.jl): back to a
# form (Expr :list), recursively. So a vector literal inside quoted code reads as a list.
_as_form(x::Vector{Any}) = Expr(:list, map(_as_form, x)...)
_as_form(x) = x
_runtime_eval(form, mod::Module) = eval_form(_as_form(form), ENV_OF_MOD[mod])
@special "eval" a e (_arity("eval", a, 1); Expr(:call, _R(@__MODULE__, :_runtime_eval), compile_form(a[1], e), e.mod))

@special "quasiquote" a e (_arity("quasiquote", a, 1); _qq(a[1], 1, e))

@special "if" a e begin
    _arity("if", a, 2, 3)
    Expr(:if, _test(compile_form(a[1], e)), compile_form(a[2], e),
         length(a) == 3 ? compile_form(a[3], e) : nothing)
end
@special "progn" a e Expr(:block, nothing, (compile_form(x, e) for x in a)...)
@special "when" a e (_arity("when", a, 1, typemax(Int));
    Expr(:if, _test(compile_form(a[1], e)), _body_or_nil(a[2:end], e), nothing))
@special "unless" a e (_arity("unless", a, 1, typemax(Int));
    Expr(:if, _test(compile_form(a[1], e)), nothing, _body_or_nil(a[2:end], e)))
@special "not" a e (_arity("not", a, 1); Expr(:call, :!, _test(compile_form(a[1], e))))

function _and(xs, env)
    isempty(xs) && return true
    c = compile_form(xs[1], env)
    length(xs) == 1 && return c
    rest = _and(xs[2:end], env)
    _is_bool_expr(c) && return Expr(:if, c, rest, c)
    t = _gensym("and_val")
    Expr(:let, Expr(:block, Expr(:(=), t, c)), Expr(:block, Expr(:if, _test(t), rest, t)))
end
function _or(xs, env)
    isempty(xs) && return nothing
    c = compile_form(xs[1], env)
    length(xs) == 1 && return c
    rest = _or(xs[2:end], env)
    _is_bool_expr(c) && return Expr(:if, c, c, rest)
    t = _gensym("or_val")
    Expr(:let, Expr(:block, Expr(:(=), t, c)), Expr(:block, Expr(:if, _test(t), t, rest)))
end
@special "and" a e _and(a, e)
@special "or" a e _or(a, e)

# Clojure's cond: flat test/expression pairs; `:else` (or `true`/`t`) is the default.
function _cond(clauses, env)
    isempty(clauses) && return nothing
    length(clauses) == 1 && throw(CompileError("cond requires an even number of forms"))
    test, res = clauses[1], clauses[2]
    (test isa QuoteNode && test.value === :else || test === :t || test === true) &&
        return compile_form(res, env)
    c = compile_form(test, env)
    Expr(:if, _test(c), compile_form(res, env), _cond(clauses[3:end], env))
end
@special "cond" a e _cond(a, e)

# name with its type declaration, if any: x or x::T
_typed(n, decls) = haskey(decls, n) ? Expr(:(::), n, decls[n]) : n

# ---- destructuring patterns (destructuring-bind, let/let*/dolist) ----
# A pattern is a list or vector: (a (b c) &optional (d 1) &rest r). nil and _ skip an element.
# Lenient (let, dolist): a missing element is nil and extras are dropped, as in the loop.
# Strict (destructuring-bind): a missing required element or an extra one without &rest is an error.

_ds_pattern(x) = _islist(x) || x isa AbstractVector
_ds_items(x) = _islist(x) ? x.args : x
_ds_skip(x) = x === nothing || x === :_

_ds_seq(x) = x isa Union{AbstractVector,Tuple} ? x : x === nothing ? () : collect(x)
_ds_nth(t, i::Int) = i <= length(t) ? t[i] : nothing
_ds_rest(t, i::Int) = Any[t[j] for j in i:length(t)]
function _ds_check(t, nreq::Int, nmax, pat)
    n = length(t)
    (n < nreq || (nmax !== nothing && n > nmax)) &&
        throw(ArgumentError("destructuring-bind: $(pat) does not match a sequence of $n element$(n == 1 ? "" : "s")" *
                            " (expected " * (nmax === nothing ? "at least $nreq" : nmax == nreq ? "$nreq" : "$nreq to $nmax") * ")"))
    nothing
end

# assignments binding the variables of `pat` to the parts of the Julia expression `src`, and the
# environment that sees them
function _destructure(pat, src, env::CEnv, decls, strict::Bool)
    assigns = Any[]
    function walk(pat, src, env)
        items = collect(Any, _ds_items(pat))
        items = Any[x === :(&) ? Symbol("&rest") : x for x in items]
        t = _gensym("ds")
        push!(assigns, Expr(:(=), t, Expr(:call, _R(@__MODULE__, :_ds_seq), src)))
        opt = findfirst(==(Symbol("&optional")), items)
        rst = findfirst(==(Symbol("&rest")), items)
        rst !== nothing && rst != length(items) - 1 &&
            throw(CompileError("destructuring: &rest must be followed by exactly one pattern, the last: $(print_str(pat))"))
        opt !== nothing && rst !== nothing && opt > rst &&
            throw(CompileError("destructuring: &optional after &rest: $(print_str(pat))"))
        nreq = min(something(opt, length(items) + 1), something(rst, length(items) + 1)) - 1
        nopt = opt === nothing ? 0 : something(rst, length(items) + 1) - opt - 1
        strict && push!(assigns, Expr(:(=), _gensym("chk"), Expr(:call, _R(@__MODULE__, :_ds_check), t, nreq,
                                      rst === nothing ? nreq + nopt : nothing, string(print_str(pat)))))
        function bind(x, val, env, default=nothing)
            _ds_skip(x) && return env
            if x isa Symbol
                startswith(String(x), "&") && throw(CompileError("destructuring: unexpected $x in $(print_str(pat))"))
                n = kebab_to_snake(x)
                _is_special(n, env) &&
                    throw(CompileError("destructuring: cannot bind the special variable $x"))
                push!(assigns, Expr(:(=), _typed(n, decls), val))
                return _bind(env, [n])
            elseif _ds_pattern(x)
                u = _gensym("ds")
                push!(assigns, Expr(:(=), u, val))
                return walk(x, u, env)
            end
            throw(CompileError("destructuring: invalid pattern element $(print_str(x)) in $(print_str(pat))"))
        end
        for (i, x) in enumerate(items)
            if i <= nreq
                env = bind(x, strict ? Expr(:ref, t, i) : Expr(:call, _R(@__MODULE__, :_ds_nth), t, i), env)
            elseif opt !== nothing && i > opt && (rst === nothing || i < rst)
                if _islist(x) && length(x.args) in (1, 2) && x.args[1] isa Symbol
                    dflt = length(x.args) == 2 ? compile_form(x.args[2], env) : nothing
                    v = _gensym("opt")
                    push!(assigns, Expr(:(=), v, Expr(:if, Expr(:call, :<=, i - 1, Expr(:call, :length, t)),
                                                        Expr(:ref, t, i - 1), dflt)))
                    env = bind(x.args[1], v, env)
                else
                    env = bind(x, Expr(:call, _R(@__MODULE__, :_ds_nth), t, i - 1), env)
                end
            elseif rst !== nothing && i == rst + 1
                env = bind(x, Expr(:call, _R(@__MODULE__, :_ds_rest), t, rst - (opt === nothing ? 0 : 1)), env)
            end
        end
        env
    end
    env = walk(pat, src, env)
    (assigns, env)
end

# let bindings: x | (x) | (x init) | (pattern init)
function _let_bindings(bs, who)
    _islist(bs) || throw(CompileError("($who ...): binding list expected"))
    map(bs.args) do b
        b isa Symbol && return (b, nothing)
        _islist(b) && length(b.args) == 2 && _ds_pattern(b.args[1]) && return (b.args[1], b.args[2])
        _islist(b) && length(b.args) in (1, 2) && b.args[1] isa Symbol ||
            throw(CompileError("($who ...): invalid binding $(print_str(b))"))
        (b.args[1], length(b.args) == 2 ? b.args[2] : nothing)
    end
end

# let* with special variables: nested, binding by binding (a special becomes a `with`).
function _let_star_dynamic(bs, decls, body, env)
    isempty(bs) && return _body_or_nil(body, env)
    (n, init) = bs[1]
    if !(n isa Symbol)
        t = _gensym("ds")
        assigns, benv = _destructure(n, t, env, decls, false)
        return Expr(:let, Expr(:block, Expr(:(=), t, compile_form(init, env)), assigns...),
                    Expr(:block, _let_star_dynamic(bs[2:end], decls, body, benv)))
    end
    s = kebab_to_snake(n)
    v = compile_form(init, env)
    if _is_special(s, env)
        return _special_with(s, v, _let_star_dynamic(bs[2:end], decls, body, env))
    end
    Expr(:let, Expr(:block, Expr(:(=), _typed(s, decls), v)),
         Expr(:block, _let_star_dynamic(bs[2:end], decls, body, _bind(env, [s]))))
end

@special "let*" a e begin
    _arity("let*", a, 1, typemax(Int))
    bs = _let_bindings(a[1], "let*")
    decls, body = parse_declarations(a[2:end])
    if any(b -> b[1] isa Symbol && _is_special(kebab_to_snake(b[1]), e), bs)
        _let_star_dynamic(bs, decls, body, e)
    else
        env = e
        assigns = Any[]
        for (n, init) in bs
            if !(n isa Symbol)
                t = _gensym("ds")
                push!(assigns, Expr(:(=), t, compile_form(init, env)))
                as, env = _destructure(n, t, env, decls, false)
                append!(assigns, as)
                continue
            end
            push!(assigns, Expr(:(=), _typed(kebab_to_snake(n), decls), compile_form(init, env)))
            env = _bind(env, [kebab_to_snake(n)])
        end
        Expr(:let, Expr(:block, assigns...), _body_or_nil(body, env))
    end
end

# Clojure's let, `(let [a 1 b a] ...)`, is sequential, so a flat vector is a let*. A list of
# bindings, or a vector of lists, is the CL let, which is parallel: if an init mentions a name
# bound earlier in the same let, the values go through temporaries. Special variables are rebound dynamically
# (after every init has been evaluated); the other names stay lexical.
@special "let" a e begin
    _arity("let", a, 1, typemax(Int))
    if a[1] isa AbstractVector
        flat = !all(_islist, a[1])
        a = _norm_brackets_let(a)
        flat && return SPECIAL[Symbol("let*")](a, e)
    end
    bs = _let_bindings(a[1], "let")
    decls, body = parse_declarations(a[2:end])
    if any(b -> !(b[1] isa Symbol), bs)
        # patterns: every init first, in parallel, into temporaries; then the names, in order
        tmps = [_gensym("let") for _ in bs]
        outer = Any[Expr(:(=), t, compile_form(i, e)) for (t, (_, i)) in zip(tmps, bs)]
        assigns = Any[]
        env = e
        for (t, (n, _)) in zip(tmps, bs)
            if n isa Symbol
                s = kebab_to_snake(n)
                _is_special(s, e) &&
                    throw(CompileError("let: special variable $n cannot be bound together with a destructuring pattern; use let*"))
                push!(assigns, Expr(:(=), _typed(s, decls), t))
                env = _bind(env, [s])
            else
                as, env = _destructure(n, t, env, decls, false)
                append!(assigns, as)
            end
        end
        return Expr(:let, Expr(:block, outer...),
                    Expr(:block, Expr(:let, Expr(:block, assigns...), _body_or_nil(body, env))))
    end
    names = [kebab_to_snake(n) for (n, _) in bs]
    inits = [compile_form(i, e) for (_, i) in bs]
    dyn = [_is_special(n, e) for n in names]
    benv = _bind(e, names[.!dyn])
    body = _body_or_nil(body, benv)
    clash = any(i -> _mentions(bs[i][2], Set(first.(bs[1:i-1]))), 2:length(bs))
    if any(dyn)
        tmps = [_gensym(String(n)) for n in names]
        for i in reverse(eachindex(names))
            dyn[i] && (body = _special_with(names[i], tmps[i], body))
        end
        lex = [i for i in eachindex(names) if !dyn[i]]
        inner = isempty(lex) ? body :
            Expr(:let, Expr(:block, (Expr(:(=), _typed(names[i], decls), tmps[i]) for i in lex)...), Expr(:block, body))
        Expr(:let, Expr(:block, (Expr(:(=), t, i) for (t, i) in zip(tmps, inits))...), Expr(:block, inner))
    elseif clash
        tmps = [_gensym(String(n)) for n in names]
        inner = Expr(:let, Expr(:block, (Expr(:(=), _typed(n, decls), t) for (n, t) in zip(names, tmps))...), body)
        Expr(:let, Expr(:block, (Expr(:(=), t, i) for (t, i) in zip(tmps, inits))...), Expr(:block, inner))
    else
        Expr(:let, Expr(:block, (Expr(:(=), _typed(n, decls), i) for (n, i) in zip(names, inits))...), body)
    end
end

# (safety 0) turns off the type assertions (the and ftype return)
_checks(e) = get(e.opts, :safety, 1) > 0

@special "the" a e begin
    _arity("the", a, 2)
    T = julia_type(a[1])
    v = compile_form(a[2], e)
    _checks(e) ? Expr(:(::), v, T) : v
end
@special "declare" a e throw(CompileError("declare is only valid at the start of a defun/lambda/let body"))

@special "lambda" a e (_arity("lambda", a, 1, typemax(Int)); _lambda(a[1], a[2:end], e))

_strip_doc(body) = length(body) > 1 && body[1] isa AbstractString ? body[2:end] : body

# User setf writers per module: accessor (snake) -> (function, new value first?).
# `(defsetf acc upd)` calls `(upd args... new)`; `(defun (setf acc) (new args...))`
# defines a function with the new value first.
const _SETFS = Dict{Tuple{Module,Symbol},Tuple{Symbol,Bool}}()

_setf_fname(acc::Symbol) = Symbol("(setf ", kebab_to_snake(acc), ")")

@special "defsetf" a e begin
    _arity("defsetf", a, 2, 2)
    (a[1] isa Symbol && a[2] isa Symbol) ||
        throw(CompileError("defsetf: only the short form (defsetf accessor updater) is supported; " *
                           "for more, define (defun (setf accessor) (new-value args...) ...)"))
    _SETFS[(e.mod, kebab_to_snake(a[1]))] = (kebab_to_snake(a[2]), false)
    QuoteNode(a[1])
end

@special "define-setf-expander" a e throw(CompileError(
    "define-setf-expander is not supported; use (defsetf accessor updater) or " *
    "(defun (setf accessor) (new-value args...) ...)"))

# The function definition that `defn` (and `defun`, its alias, see clojure.jl) compile to: a Julia
# `function` with the parameter list `a[2]` (already a list) and the body `a[3:end]`. `defn` takes
# care of the Clojure side (vectors, hints, arities, recur) and calls this with a CL form.
function _defun_core(a, e)
    _arity("defun", a, 2, typemax(Int))
    name = a[1]
    if _islist(name) && length(name.args) == 2 && name.args[1] === :setf && name.args[2] isa Symbol
        acc = name.args[2]
        ll = a[2]
        _islist(ll) && !isempty(ll.args) ||
            throw(CompileError("defun (setf $acc): the parameter list needs at least the new value"))
        fname = _setf_fname(acc)
        _SETFS[(e.mod, kebab_to_snake(acc))] = (fname, true)
        decls, body = parse_declarations(_strip_doc(a[3:end]))
        params, names = _lambda_list(ll, e, decls)
        return Expr(:block, Expr(:function, Expr(:call, fname, params...), _body_or_nil(body, _bind(e, names))),
                    QuoteNode(Symbol("(setf ", acc, ")")))
    end
    name isa Symbol || throw(CompileError("defun: invalid name $(print_str(name))"))
    decls, body = parse_declarations(_strip_doc(a[3:end]))
    ll = a[2]
    ret = nothing
    if haskey(e.ftypes, kebab_to_snake(name))
        argts, ret = e.ftypes[kebab_to_snake(name)]
        decls = merge(_ftype_decls(ll, argts), decls)   # declare wins over ftype
    end
    params, names = _lambda_list(ll, e, decls)
    push!(e.globals, kebab_to_snake(name))
    chk = ret !== nothing && _checks(e) ? ret : nothing
    fenv, _ = _push_block(_bind(_cross(e), names), name, :return, chk)
    b = _body_or_nil(body, fenv)
    chk === nothing || (b = Expr(:block, Expr(:(::), b, chk)))
    Expr(:function, Expr(:call, kebab_to_snake(name), params...), b)
end

# defmethod specializer: CL type (fixnum, (vector double-float)), t→Any,
# nil→Nothing; a lowercase user name becomes CamelCase (circle→Circle).
function _specializer(s)
    s === nothing && return :Nothing
    if s isa Symbol && _type_key(s) === nothing && s !== :t && !isuppercase(first(String(s)))
        return Symbol(join(uppercasefirst.(split(String(kebab_to_snake(s)), '_'))))
    end
    julia_type(s)
end

# Dispatch on value, (eql v): Julia only dispatches on type, so each eql
# method registers its body in a table (function, signature) → (values → body) and
# defines a dispatcher f(x::typeof(v), ...) that consults the table and, if
# nothing is found, falls back via `invoke` to the general method (the one with the same
# signature with Any in place of the eql ones). The cost is one Dict.get per call in eql methods.
const _EQL_TABLE = Dict{Any,Dict{Any,Any}}()

_eql_set!(f, sig, vals, impl) = (get!(Dict{Any,Any}, _EQL_TABLE, (f, sig))[vals] = impl; nothing)

@inline function _eql_lookup(f, sig, vals)
    t = get(_EQL_TABLE, (f, sig), nothing)
    t === nothing ? nothing : get(t, vals, nothing)
end

_is_eql_spec(p) = _islist(p) && length(p.args) == 2 && _islist(p.args[2]) && _head(p.args[2]) === :eql

# `Mod:f` / `Base:+` as read: Mod.f (the module path may itself be dotted)
_qualified_name(x) = x isa Expr && x.head === :. && length(x.args) == 2 && x.args[2] isa QuoteNode

# (defgeneric area (shape) [docstring]): declares the generic function; optional
@special "defgeneric" a e begin
    _arity("defgeneric", a, 2, typemax(Int))
    name = a[1]
    _qualified_name(name) || name isa Symbol ||
        throw(CompileError("defgeneric: invalid name $(print_str(name))"))
    _islist(a[2]) || throw(CompileError("defgeneric: parameter list expected"))
    # `Mod:f` names a function that already exists in another module: nothing to declare
    name isa Symbol || return QuoteNode(Symbol(print_str(name)))
    push!(e.globals, kebab_to_snake(name))
    push!(_GENERICS, (e.mod, kebab_to_snake(name)))
    Expr(:block, Expr(:function, kebab_to_snake(name)), QuoteNode(name))
end

# (defmethod [^R] name [^R] [^T x ...] body...): the Clojure type hints. `^R` (before the name or
# the parameter vector) is the result type; `^T x` in the vector is the specializer `(x T)`.
# Returns the arguments in the Common Lisp form, with the hints out, and R (or nothing).
function _method_hints(a)
    ret, a = _split_hint(a)
    _arity("defmethod", a, 2, typemax(Int))
    t, after = _split_hint(a[2:end])
    if t !== nothing
        ret, a = t, Any[a[1]; after]
        _arity("defmethod", a, 2, typemax(Int))
    end
    # the bracket vector is already a list here (BRACKET_POS); a CL list of pairs has no hints
    ll = a[2]
    items = ll isa AbstractVector ? ll :
            (_islist(ll) && any(x -> _is_hint(x) || x === :^, ll.args) ? ll.args : nothing)
    if items !== nothing
        a = Any[a[1], Expr(:list, _hint_params(items; specializers=true)...), a[3:end]...]
    end
    a, ret
end
# (defmethod area ((s circle) (k fixnum) other) ...): specialized required parameters
@special "defmethod" a e begin
    _arity("defmethod", a, 2, typemax(Int))
    a, ret = _method_hints(a)
    name = a[1]
    qual = _qualified_name(name)   # (defmethod Base:+ ((a pt) (b pt)) ...) extends Base.:+
    qual || name isa Symbol || throw(CompileError("defmethod: invalid name $(print_str(name))"))
    a[2] isa Symbol && startswith(String(a[2]), ":") &&
        throw(CompileError("defmethod: qualifiers (:before/:after/:around) not supported"))
    ll = a[2]
    _islist(ll) || throw(CompileError("defmethod: parameter list expected, got $(print_str(ll))"))
    spec = Dict{Symbol,Any}()
    plain = Any[]
    req = true
    eqls = Tuple{Int,Any}[]   # (position, value) of the eql specializers
    for p in ll.args
        p isa Symbol && startswith(String(p), "&") && (req = false)
        if req && _is_eql_spec(p)
            ev = p.args[2]
            length(ev.args) == 2 ||
                throw(CompileError("defmethod: (eql v) expects a value, got $(print_str(ev))"))
            p.args[1] isa Symbol || throw(CompileError("defmethod: invalid specialized parameter $(print_str(p))"))
            push!(eqls, (length(plain) + 1, Core.eval(e.mod, compile_form(ev.args[2], e))))
            push!(plain, p.args[1])
        elseif req && _islist(p) && _head(p) !== :(::)
            length(p.args) == 2 && p.args[1] isa Symbol ||
                throw(CompileError("defmethod: invalid specialized parameter $(print_str(p))"))
            spec[kebab_to_snake(p.args[1])] = _specializer(p.args[2])
            push!(plain, p.args[1])
        else
            push!(plain, p)
        end
    end
    decls, body = parse_declarations(_strip_doc(a[3:end]))
    decls = merge(decls, spec)   # the specializer wins over declare
    params, names = _lambda_list(Expr(:list, plain...), e, decls)
    if qual
        fname = compile_form(name, e)
        name = Symbol(print_str(name))
    else
        push!(e.globals, kebab_to_snake(name))
        fname = kebab_to_snake(name)
        push!(_GENERICS, (e.mod, fname))
    end
    chk = ret === nothing || ret in (Symbol("*"), :t) || !_checks(e) ? nothing : julia_type(ret)
    menv() = _push_block(_bind(_cross(e), names), name, :return, chk)[1]
    mbody() = (b = _body_or_nil(body, menv()); chk === nothing ? b : Expr(:block, Expr(:(::), b, chk)))
    isempty(eqls) &&
        return Expr(:function, Expr(:call, fname, params...), mbody())
    any(p -> p isa Symbol && startswith(String(p), "&"), ll.args) &&
        throw(CompileError("defmethod: (eql v) cannot be combined with &optional/&key/&rest"))
    impl = Expr(:function, Expr(:tuple, params...), mbody())
    # params[i] is `x` or `x::T`; the dispatcher uses fresh names and the same type
    ptype(q) = q isa Expr && q.head === :(::) ? q.args[end] : :Any
    pos = Dict(eqls)
    args = [gensym("a") for _ in params]
    dparams = [haskey(pos, i) ? Expr(:(::), args[i], typeof(pos[i])) : Expr(:(::), args[i], ptype(params[i]))
               for i in eachindex(params)]
    general = Expr(:curly, _R(Base, :Tuple), (haskey(pos, i) ? :Any : ptype(params[i]) for i in eachindex(params))...)
    key = Expr(:tuple, (QuoteNode(v) for (_, v) in eqls)...)
    vals = Expr(:tuple, (args[i] for (i, _) in eqls)...)
    sigkey = Expr(:tuple, (haskey(pos, i) ? typeof(pos[i]) : ptype(params[i]) for i in eachindex(params))...)
    f = gensym("f")
    Expr(:block,
        (qual ? () : (Expr(:function, fname),))...,
        Expr(:call, _R(@__MODULE__, :_eql_set!), fname, sigkey, key, impl),
        Expr(:function, Expr(:call, fname, dparams...),
            Expr(:block,
                Expr(:(=), f, Expr(:call, _R(@__MODULE__, :_eql_lookup), fname, sigkey, vals)),
                Expr(:if, Expr(:call, :(===), f, :nothing),
                    Expr(:call, _R(Base, :invoke), fname, general, args...),
                    Expr(:call, f, args...)))),
        QuoteNode(name))
end

# ftype types for the required parameters, in order (param => type)
function _ftype_decls(ll, argts)
    d = Dict{Symbol,Any}()
    _islist(ll) || return d
    for (p, T) in zip(ll.args, argts)
        p isa Symbol && startswith(String(p), "&") && break
        p isa Symbol && (d[kebab_to_snake(p)] = T)
    end
    d
end

function _declaim_ftype(rest, e)
    for f in rest[2:end]
        f isa Symbol || throw(CompileError("declaim: invalid name in ftype: $(print_str(f))"))
    end
    spec = rest[1]
    _islist(spec) && _head(spec) === :function && length(spec.args) == 3 && _islist(spec.args[2]) ||
        throw(CompileError("declaim: ftype expects (function (types...) return), got $(print_str(spec))"))
    argts = Any[]
    for t in spec.args[2].args
        t isa Symbol && startswith(String(t), "&") && break
        push!(argts, julia_type(t))
    end
    r = spec.args[3]
    ret = (r === Symbol("*") || r === :t || r === true) ? nothing : julia_type(r)
    for f in rest[2:end]
        e.ftypes[kebab_to_snake(f)] = (argts, ret)
    end
end

# (declaim (ftype ...)) (declaim (optimize (safety 0))): apply to the following defuns
@special "declaim" a e begin
    defs = Any[]
    for d in a
        _islist(d) && !isempty(d.args) && d.args[1] isa Symbol ||
            throw(CompileError("declaim: invalid declaration $(print_str(d))"))
        h, rest = d.args[1], d.args[2:end]
        if h === :ftype
            isempty(rest) && throw(CompileError("declaim: (ftype ...) without a type"))
            _declaim_ftype(rest, e)
        elseif h === :optimize
            for q in rest
                name, v = q isa Symbol ? (q, 1) :
                    _islist(q) && length(q.args) == 2 && q.args[1] isa Symbol && q.args[2] isa Integer ?
                    (q.args[1], q.args[2]) :
                    throw(CompileError("declaim: invalid optimize $(print_str(q))"))
                e.opts[name] = v
            end
        elseif h === :special
            for v in rest
                v isa Symbol || throw(CompileError("declaim: invalid name in special: $(print_str(v))"))
                push!(e.specials, kebab_to_snake(v))
                push!(defs, _special_const(kebab_to_snake(v), Expr(:call, Expr(:curly, _R(Base, :Ref), :Any))))
            end
        end   # other declaims (inline, ...) are accepted and ignored
    end
    isempty(defs) ? nothing : Expr(:block, defs..., nothing)
end

# (defstruct name-or-(name options...) [doc] slot...), slot = name | (name [default] :type T :read-only b)
# Options: (:mutable t), (:conc-name prefix|nil). Generates struct, make-NAME (keys
# :slot value, or Julia &key), NAME-p and accessors NAME-SLOT. :include is not supported.
# Julia does not redefine a struct with a different shape in the same session: clear error.
_camel(s::Symbol) = Symbol(join(uppercasefirst.(split(String(kebab_to_snake(s)), "_"))))

function _kwpairs(f, args)
    iseven(length(args)) || throw(ArgumentError("$(f): odd number of key arguments"))
    pairs = Pair{Symbol,Any}[]
    for i in 1:2:length(args)
        k = args[i]
        k isa Symbol || throw(ArgumentError("$(f): key expected, got $(repr(k))"))
        push!(pairs, kebab_to_snake(k) => args[i+1])
    end
    pairs
end

@special "defstruct" a e _defstruct(a, e)

# The slots of a defstruct with the `^:const` flag that precedes each one: (slot, const?) pairs.
function _slot_flags(slots)
    out = Tuple{Any,Bool}[]
    i = 1
    while i <= length(slots)
        const_slot = false
        while _is_flag(slots[i])
            String(slots[i]) == "^:const" ||
                throw(CompileError("defstruct: unsupported slot flag $(print_str(slots[i]))"))
            const_slot = true
            i < length(slots) ||
                throw(CompileError("defstruct: the flag $(print_str(slots[i])) has no slot"))
            i += 1
        end
        push!(out, (slots[i], const_slot))
        i += 1
    end
    out
end
# `super` is the Julia supertype of the struct (define-condition uses Exception).
function _defstruct(a, e; super=nothing)
    _arity("defstruct", a, 1, typemax(Int))
    flags, _, a = _take_meta(a, "defstruct", (:mutable,); types=false)   # (defstruct ^:mutable p ...)
    _arity("defstruct", a, 1, typemax(Int))
    spec = a[1]
    name = _islist(spec) ? _head(spec) : spec
    name isa Symbol || throw(CompileError("defstruct: invalid name $(print_str(name))"))
    mutable, conc = :mutable in flags, string(name, "-")
    for o in (_islist(spec) ? spec.args[2:end] : [])
        oname, oargs = _islist(o) ? (_head(o), o.args[2:end]) : (o, [])
        if oname === QuoteNode(:mutable)
            mutable = isempty(oargs) || truthy(oargs[1] === :t ? true : oargs[1])
        elseif oname === QuoteNode(Symbol("conc-name"))
            conc = isempty(oargs) || oargs[1] === nothing ? "" : String(oargs[1])
        else
            throw(CompileError("defstruct: unsupported option $(print_str(o))"))
        end
    end
    slots = a[2:end]
    !isempty(slots) && slots[1] isa AbstractString && (slots = slots[2:end])
    T = _camel(name)
    fields, types, defaults, ro = Symbol[], Any[], Any[], Bool[]
    for (s, const_slot) in _slot_flags(slots)
        sname, rest = s isa Symbol ? (s, []) : _islist(s) && _head(s) isa Symbol ? (_head(s), s.args[2:end]) :
            throw(CompileError("defstruct: invalid slot $(print_str(s))"))
        init = isodd(length(rest)) ? popfirst!(rest) : nothing
        opts = Dict(rest[i] => rest[i+1] for i in 1:2:length(rest))
        for k in keys(opts)
            k in (QuoteNode(:type), QuoteNode(Symbol("read-only"))) ||
                throw(CompileError("defstruct: unsupported slot option $(k)"))
        end
        push!(fields, kebab_to_snake(sname))
        push!(types, haskey(opts, QuoteNode(:type)) ? julia_type(opts[QuoteNode(:type)]) : :Any)
        push!(defaults, init)
        push!(ro, truthy(get(opts, QuoteNode(Symbol("read-only")), nothing)) || const_slot)
    end
    length(unique(fields)) == length(fields) || throw(CompileError("defstruct: repeated slots"))
    # can the struct refer to itself in field types? No: only already-defined types.
    sig = (mutable, fields, types, ro)
    old = get(STRUCT_SIGS, (e.mod, T), nothing)
    old === nothing || old == sig || throw(CompileError(
        "defstruct: $(name) was already defined with a different shape; Julia does not redefine a struct in the same session (restart the REPL)"))
    STRUCT_SIGS[(e.mod, T)] = sig
    STRUCT_TYPES[kebab_to_snake(name)] = T
    snake = kebab_to_snake(name)
    fdecl = [mutable && r ? Expr(:const, Expr(:(::), f, t)) : Expr(:(::), f, t) for (f, t, r) in zip(fields, types, ro)]
    sdef = Expr(:struct, mutable, super === nothing ? T : Expr(:<:, T, super), Expr(:block, fdecl...))
    kws = [Expr(:kw, f, compile_form(d, e)) for (f, d) in zip(fields, defaults)]
    make = Symbol("make_", snake)
    defs = Any[
        Expr(:(=), Expr(:call, make, Expr(:parameters, kws...)), Expr(:call, T, fields...)),
        Expr(:(=), Expr(:call, make, Expr(:(::), :args, Expr(:curly, :Vararg, :Any))),
             Expr(:call, make, Expr(:parameters, Expr(:..., Expr(:call, _R(@__MODULE__, :_kwpairs), QuoteNode(make), :args))))),
        Expr(:(=), Expr(:call, Symbol(snake, "_p"), :x), Expr(:call, :isa, :x, T)),
    ]
    for f in fields
        acc = kebab_to_snake(Symbol(conc, replace(String(f), "_" => "-")))
        STRUCT_ACCESSORS[acc] = (f, mutable && !ro[findfirst(==(f), fields)])
        push!(defs, Expr(:(=), Expr(:call, acc, :x), Expr(:., :x, QuoteNode(f))))
    end
    Expr(:block, sdef, defs..., QuoteNode(name))
end

@special "defmacro" a e begin
    _arity("defmacro", a, 2, typemax(Int))
    name = a[1]
    name isa Symbol || throw(CompileError("defmacro: invalid name $(print_str(name))"))
    fn = Core.eval(e.mod, _lambda(a[2], _strip_doc(a[3:end]), e))
    e.macros[name] = fn
    QuoteNode(name)
end

# `(setq V (julia-type spec))` leaves V a non-constant global, so a call `(V ...)` has type Any to
# Julia and every element stored in the result allocates. The alias lets `(V ...)` compile to the
# type itself (`Vector{Pf}(Base.undef, n)`). Assigning anything else to V forgets the alias.
function _note_type_alias!(e::CEnv, s::Symbol, val)
    key = (e.mod, s)
    if _islist(val) && _head(val) === Symbol("julia-type") && length(val.args) == 2
        _TYPE_ALIASES[key] = julia_type(val.args[2])
    else
        delete!(_TYPE_ALIASES, key)
    end
end
# `const_`: `(def ^:const x v)` is a Julia `const`; `T`: a type hint, `x::T`.
function _defglobal(a, e, who, always; const_=false, T=nothing)
    _arity(who, a, 1, 3)
    n = a[1]
    n isa Symbol || throw(CompileError("$who: invalid name $(print_str(n))"))
    s = kebab_to_snake(n)
    const_ && length(a) < 2 && throw(CompileError("$who: a ^:const needs a value"))
    push!(e.globals, s)
    init = length(a) >= 2 ? compile_form(a[2], e) : nothing
    always && length(a) >= 2 && !(s in e.locals) && _note_type_alias!(e, s, a[2])
    here = Expr(:macrocall, Symbol("@__MODULE__"), nothing)
    isdef = Expr(:call, _R(Base, :isdefined), here, QuoteNode(s))
    if s in e.specials
        (const_ || T !== nothing) &&
            throw(CompileError("$who: $n is a special variable: ^:const and type hints do not apply"))
        refinit = Expr(:call, Expr(:curly, _R(Base, :Ref), :Any), init)
        make = _special_const(s, refinit)
        cur = Expr(:ref, s)
        # defparameter on an already-defined special sets its current value; defvar only
        # initializes one that (declaim (special ...)) left unbound
        set = always ? Expr(:(=), Expr(:ref, cur), init) :
              Expr(:if, Expr(:call, :!, Expr(:call, _R(Base, :isassigned), cur)), Expr(:(=), Expr(:ref, cur), init))
        return Expr(:block, Expr(:if, isdef, set, make), QuoteNode(n))
    end
    target = T === nothing ? s : Expr(:(::), s, julia_type(T))
    def = const_ ? Expr(:const, Expr(:(=), target, init)) : Expr(:global, Expr(:(=), target, init))
    always && return Expr(:block, def, QuoteNode(n))
    Expr(:block, Expr(:if, Expr(:call, :!, isdef), def), QuoteNode(n))
end
@special "defvar" a e _defglobal(a, e, "defvar", false)
@special "defparameter" a e _defglobal(a, e, "defparameter", true)

# pragmatic setf: variable, aref, gethash, field (Mod:field) or getindex-like.
function _setf1(place, val, e)
    v = compile_form(val, e)
    if place isa Symbol && (q = _qualified(place, e)) !== nothing
        return Expr(:call, _R(Core, :setglobal!), q[1].mod, QuoteNode(kebab_to_snake(q[2])), v)
    elseif place isa Symbol
        s = kebab_to_snake(place)
        _is_special(s, e) && return Expr(:(=), Expr(:ref, _special_ref(s)), v)
        s in e.locals || _note_type_alias!(e, s, val)
        asg = Expr(:(=), s, v)
        return s in e.globals && !(s in e.locals) ? Expr(:block, Expr(:global, s), asg) : asg
    elseif _islist(place) && _head(place) isa Symbol
        h, args = place.args[1], place.args[2:end]
        if haskey(_SETFS, (e.mod, kebab_to_snake(h)))
            fn, first = _SETFS[(e.mod, kebab_to_snake(h))]
            t = _gensym("setf_val")
            cargs = Any[compile_form(x, e) for x in args]
            call = Expr(:call, fn, (first ? [t; cargs] : [cargs; t])...)
            return Expr(:let, Expr(:block, Expr(:(=), t, v)), Expr(:block, call, t))
        elseif h === :aref
            isempty(args) && throw(CompileError("(setf (aref ...)): missing arguments"))
            return Expr(:(=), Expr(:ref, (compile_form(x, e) for x in args)...), v)
        elseif haskey(STRUCT_ACCESSORS, kebab_to_snake(h)) && length(args) == 1
            field, mut = STRUCT_ACCESSORS[kebab_to_snake(h)]
            mut || throw(CompileError("setf: $(h) is of an immutable struct (use (:mutable t) in defstruct)"))
            return Expr(:(=), Expr(:., compile_form(args[1], e), QuoteNode(field)), v)
        elseif h === :get
            _arity("get", args, 2, 2)
            return Expr(:(=), Expr(:ref, compile_form(args[1], e), compile_form(args[2], e)), v)
        elseif h === :gethash
            _arity("gethash", args, 2, 3)
            return Expr(:(=), Expr(:ref, compile_form(args[2], e), compile_form(args[1], e)), v)
        end
    elseif place isa Expr && place.head === :.
        return Expr(:(=), compile_form(place, e), v)
    end
    throw(CompileError("setf: invalid place $(print_str(place))"))
end
function _setf(a, e)
    (isempty(a) || isodd(length(a))) && throw(CompileError("setf: expected place/value pairs"))
    forms = [_setf1(a[i], a[i+1], e) for i in 1:2:length(a)]
    length(forms) == 1 ? forms[1] : Expr(:block, forms...)
end
@special "setf" a e _setf(a, e)

# (incf place [delta]) / (decf place [delta]): `place` subforms are evaluated twice.
function _incf(who, op, a, e)
    _arity(who, a, 1, 2)
    delta = length(a) == 2 ? a[2] : 1
    _setf1(a[1], Expr(:list, op, a[1], delta), e)
end
@special "incf" a e _incf("incf", :+, a, e)
@special "decf" a e _incf("decf", :-, a, e)
@special "setq" a e _setf(a, e)

# (push x place): prepends `x` to the sequence in `place` (sequences are vectors, so this
# builds a new one, like cons; nil is the empty sequence). `place` subforms are evaluated twice.
@special "push" a e begin
    _arity("push", a, 2)
    _setf1(a[2], Expr(:list, :append, Expr(:list, :vector, a[1]), a[2]), e)
end

# (julia-type spec): the Julia type of a CL specifier, as a value.
# (julia-type (vector double-float)) => Vector{Float64}
@special "julia-type" a e begin
    _arity("julia-type", a, 1)
    julia_type(a[1])
end

# ---- loading Julia modules -------------------------------------------------

"Error loading a Julia module (missing, invalid name)."
struct ModuleLoadError <: Exception
    name::Symbol
end
function Base.showerror(io::IO, e::ModuleLoadError)
    print(io, "ModuleLoadError: Julia module not found: ", e.name,
          " (install the package or check the name)")
end

# Mod or A.B -> module path Expr (no kebab->snake: module names are literal).
function _modpath(name, form)
    name isa Symbol || throw(CompileError("$form: module name expected, got $(print_str(name))"))
    parts = split(String(name), '.')
    all(!isempty, parts) || throw(CompileError("$form: invalid module name: $name"))
    Symbol.(parts)
end

# Loads `path` into `mod` via `import`; returns the module.
function _load_julia(mod::Module, path::Vector{Symbol}, name::Symbol)
    try
        Core.eval(mod, Expr(:import, Expr(:., path...)))
    catch e
        (e isa ArgumentError || e isa LoadError || e isa UndefVarError) && throw(ModuleLoadError(name))
        rethrow()
    end
    m = foldl((acc, p) -> Base.invokelatest(getfield, acc, p), path[2:end]; init=Base.invokelatest(getfield, mod, path[1]))
    m isa Module || throw(ModuleLoadError(name))
    m
end

function _using_julia(mod::Module, path::Vector{Symbol}, name::Symbol, names)
    _load_julia(mod, path, name)
    Core.eval(mod, isempty(names) ? Expr(:using, Expr(:., path...)) :
        Expr(:using, Expr(:(:), Expr(:., path...), (Expr(:., n) for n in names)...)))
    nothing
end

function _import_julia(mod::Module, path::Vector{Symbol}, name::Symbol, alias)
    m = _load_julia(mod, path, name)
    alias === nothing || Core.eval(mod, Expr(:(=), alias, m))
    m
end

# ---- jl-require: the Julia side of `require` ------------------------------------------------
#
#   (jl-require [Mod :as m :refer [f g]] Other ...)
#
# A spec is `Mod` or `[Mod option...]`, with `:as alias` (`(m:f x)` is `Mod.f(x)`) and
# `:refer [names]` or `:refer :all` (the names, or every export, come in unqualified). As in
# `require`, nothing is brought in unless `:refer` asks for it. In `ns` it is the clause
# `(:require-jl spec...)`. Returns (module path, name as written, alias, refer).
function _jl_spec(spec, who)
    spec = _ns_unquote(spec)
    lib, opts = spec isa AbstractVector && !isempty(spec) ? (spec[1], spec[2:end]) : (spec, Any[])
    path = _modpath(lib, who)
    iseven(length(opts)) || throw(CompileError("$who: odd options in $(print_str(spec))"))
    alias, refer = nothing, nothing
    for i in 1:2:length(opts)
        k, v = _kw(opts[i]), opts[i+1]
        if k === :as
            v isa Symbol || throw(CompileError("$who: :as expects a symbol, got $(print_str(v))"))
            alias = kebab_to_snake(v)
        elseif k === :refer
            refer = _kw(v) === :all ? :all :
                    v isa AbstractVector && all(x -> x isa Symbol, v) ? Symbol[kebab_to_snake(x) for x in v] :
                    throw(CompileError("$who: :refer expects a vector of names or :all"))
        else
            throw(CompileError("$who: unknown option $(print_str(opts[i]))"))
        end
    end
    path, lib, alias, refer
end

function _jl_require_julia(mod::Module, path::Vector{Symbol}, name::Symbol, alias, refer)
    m = _load_julia(mod, path, name)
    alias === nothing || Core.eval(mod, Expr(:(=), alias, m))
    if refer === :all
        Core.eval(mod, Expr(:using, Expr(:., path...)))
    elseif refer isa AbstractVector && !isempty(refer)
        Core.eval(mod, Expr(:using, Expr(:(:), Expr(:., path...), (Expr(:., n) for n in refer)...)))
    end
    nothing
end

# One spec at run time, for the `:require-jl` clause of `ns`.
_jl_require_spec!(mod::Module, spec; who="ns :require-jl") = _jl_require_julia(mod, _jl_spec(spec, who)...)

@special "jl-require" a e begin
    _arity("jl-require", a, 1, typemax(Int))
    calls = Any[]
    for spec in a
        path, lib, alias, refer = _jl_spec(spec, "jl-require")
        push!(calls, Expr(:call, _R(@__MODULE__, :_jl_require_julia), e.mod, path, QuoteNode(lib),
                          alias === nothing ? nothing : QuoteNode(alias),
                          refer isa Symbol ? QuoteNode(refer) : refer))
    end
    Expr(:block, calls..., nothing)
end

# (using Mod) / (using Mod (a b)): Julia's `using`, the exported names (or only the listed ones) come
# in. `(using [Mod :as m :refer [f]] ...)` is `jl-require`.
@special "using" a e begin
    _arity("using", a, 1, typemax(Int))
    if a[1] isa Symbol
        _arity("using", a, 1, 2)
        path = _modpath(a[1], "using")
        names = Symbol[]
        if length(a) == 2
            _islist(a[2]) || throw(CompileError("using: name list expected, got $(print_str(a[2]))"))
            all(x -> x isa Symbol, a[2].args) || throw(CompileError("using: names must be symbols"))
            names = Symbol[kebab_to_snake(x) for x in a[2].args]
        end
        Expr(:call, _R(@__MODULE__, :_using_julia), e.mod, path, QuoteNode(a[1]), names)
    else
        SPECIAL[Symbol("jl-require")](a, e)
    end
end

# (import-julia Mod) / (import-julia Mod :as la): (la:norm v) resolves to Mod.norm.
@special "import-julia" a e begin
    _arity("import-julia", a, 1, 3)
    path = _modpath(a[1], "import-julia")
    alias = nothing
    if length(a) > 1
        length(a) == 3 && (a[2] === :as || a[2] == QuoteNode(:as)) && a[3] isa Symbol ||
            throw(CompileError("import-julia: expected (import-julia Mod :as alias)"))
        alias = kebab_to_snake(a[3])
    end
    Expr(:call, _R(@__MODULE__, :_import_julia), e.mod, path, QuoteNode(a[1]), QuoteNode(alias))
end

# ---- packages: (lia--add Plots :version "1") (lia--rm ...) (lia--status) ... ----
#
# Names are symbols or strings; :url/:rev/:version/:path (lia--add only) are
# keywords followed by a value. Each form calls a function of src/pkgs.jl.

function _pkg_form(form, fn, a, e; opts=())
    names = Any[]
    kws = Expr[]
    j = 1
    while j <= length(a)
        x = a[j]
        if x isa QuoteNode
            x.value in opts || throw(CompileError("$form: unknown option :$(x.value)"))
            j < length(a) || throw(CompileError("$form: option :$(x.value) needs a value"))
            push!(kws, Expr(:kw, x.value, compile_form(a[j+1], e)))
            j += 2
        elseif x isa Symbol || x isa AbstractString
            push!(names, String(x))
            j += 1
        else
            throw(CompileError("$form: package name expected, got $(print_str(x))"))
        end
    end
    call = Expr(:call, _R(@__MODULE__, fn))
    isempty(kws) || push!(call.args, Expr(:parameters, kws...))
    append!(call.args, names)
    call
end

@special "lia--add" a e _pkg_form("lia--add", :pkg_add, a, e; opts=(:url, :rev, :version, :path))
@special "lia--rm" a e _pkg_form("lia--rm", :pkg_rm, a, e)
@special "lia--update" a e _pkg_form("lia--update", :pkg_update, a, e)
for (nm, fn) in (("lia--status", :pkg_status), ("lia--instantiate", :pkg_instantiate),
                 ("lia--resolve", :pkg_resolve), ("lia--env", :pkg_env))
    SPECIAL[Symbol(nm)] = (a, e) -> (isempty(a) || throw(CompileError("$nm: takes no arguments"));
                                     Expr(:call, _R(@__MODULE__, fn)))
end

# ---- block / return-from ------------------------------------------------
#
# (block name ...) is `local r; r = body; @label L; r`; a return-from stores
# the value in r and jumps to L. The block of a defun/defmethod uses a native
# `return` instead, which keeps inference simple. return-from only sees blocks
# of the same lexical body: a lambda in between is a CompileError.

# Forms that open a dynamic extent (handler-bind, restart-case, handler-case...) hold a runtime
# token in a local variable and leave it on every exit; while their body compiles its token is
# here, so a return-from jumping out of them can leave those extents first (a goto cannot leave
# a try/finally, so the forms use try/catch and the exits are explicit).
const EXTENT_TOKENS = Any[]   # a token Symbol, or the cleanup Expr of an unwind-protect

_leave_extents(from::Int) =
    Any[t isa Symbol ? Expr(:call, _R(@__MODULE__, :_leave!), t) : deepcopy(t) for t in reverse(EXTENT_TOKENS[from+1:end])]

function _push_block(env::CEnv, name, kind, ret=nothing)
    entry = BlockEntry(name, kind, gensym("block"), gensym("block_val"), ret, Ref(false), false, length(EXTENT_TOKENS))
    _with_blocks(env, [env.blocks; entry]), entry
end

# The block is only emitted if some return-from used it.
function _wrap_block(entry::BlockEntry, body)
    entry.used[] || return body
    Expr(:block, Expr(:local, entry.var), Expr(:(=), entry.var, body),
         Expr(:symboliclabel, entry.label), entry.var)
end

# Implicit `block nil` of a loop: the loop returns nil unless a (return x) leaves it.
function _nil_block(mk, env::CEnv)
    benv, entry = _push_block(env, nothing, :label)
    body = mk(benv)
    entry.used[] || return body
    _wrap_block(entry, Expr(:block, body, nothing))
end

function _return_from(name, val, env::CEnv)
    i = findlast(b -> b.name === name, env.blocks)
    i === nothing &&
        throw(CompileError(name === nothing ? "return: no enclosing block nil" :
                           "return-from: no block named $(print_str(name))"))
    b = env.blocks[i]
    b.crossed &&
        throw(CompileError("return-from $(name === nothing ? "nil" : print_str(name)): " *
                           "block is outside the enclosing lambda; return-from only works within the same body"))
    b.used[] = true
    v = compile_form(val, env)
    leaves = _leave_extents(b.extents)
    if b.kind === :return
        b.ret === nothing || (v = Expr(:(::), v, b.ret))
        isempty(leaves) && return Expr(:return, v)
        return Expr(:block, Expr(:(=), b.var, v), leaves..., Expr(:return, b.var))
    end
    Expr(:block, Expr(:(=), b.var, v), leaves..., Expr(:symbolicgoto, b.label))
end

@special "block" a e begin
    _arity("block", a, 1, typemax(Int))
    name = a[1]
    name === nothing || name isa Symbol || throw(CompileError("block: invalid name $(print_str(name))"))
    benv, entry = _push_block(e, name, :label)
    _wrap_block(entry, _body_or_nil(a[2:end], benv))
end
@special "return-from" a e begin
    _arity("return-from", a, 1, 2)
    name = a[1]
    name === nothing || name isa Symbol || throw(CompileError("return-from: invalid name $(print_str(name))"))
    _return_from(name, length(a) == 2 ? a[2] : nothing, e)
end
@special "return" a e (_arity("return", a, 0, 1); _return_from(nothing, isempty(a) ? nothing : a[1], e))

@special "dotimes" a e begin
    _arity("dotimes", a, 1, typemax(Int))
    spec = a[1]
    _islist(spec) && length(spec.args) in (2, 3) && spec.args[1] isa Symbol ||
        throw(CompileError("dotimes: (var n) expected"))
    v = kebab_to_snake(spec.args[1])
    n = compile_form(spec.args[2], e)
    _nil_block(e) do be
        Expr(:for, Expr(:(=), v, Expr(:call, :(:), 0, Expr(:call, :-, n, 1))),
             _loop_body(_body_or_nil(a[2:end], _bind(be, [v]))))
    end
end
# (doindex [i coll] body... ) and (dotimes-1 [i n] body...): index loops with Julia's 1-based
# indices. An optional third element of the spec is a result form, evaluated after the loop.
function _index_loop(who, a, e, range)
    _arity(who, a, 1, typemax(Int))
    spec = a[1]
    _islist(spec) && length(spec.args) in (2, 3) && spec.args[1] isa Symbol ||
        throw(CompileError("$who: (var $(who == "doindex" ? "coll" : "n")) expected"))
    v = kebab_to_snake(spec.args[1])
    src = compile_form(spec.args[2], e)
    # the result form sits inside the nil block, after the for, so `return` skips it
    _nil_block(e) do be
        loop = Expr(:for, Expr(:(=), v, range(src)), _loop_body(_body_or_nil(a[2:end], _bind(be, [v]))))
        length(spec.args) == 3 ? Expr(:block, loop, compile_form(spec.args[3], be)) : loop
    end
end
@special "doindex" a e _index_loop("doindex", a, e, c -> Expr(:call, :eachindex, c))
@special "dotimes-1" a e _index_loop("dotimes-1", a, e, n -> Expr(:call, :(:), 1, n))
@special "dolist" a e begin
    _arity("dolist", a, 1, typemax(Int))
    spec = a[1]
    _islist(spec) && length(spec.args) in (2, 3) && (spec.args[1] isa Symbol || _ds_pattern(spec.args[1])) ||
        throw(CompileError("dolist: (var seq) expected"))
    seq = compile_form(spec.args[2], e)
    if !(spec.args[1] isa Symbol)
        decls, body = parse_declarations(a[2:end])
        v = _gensym("item")
        return _nil_block(e) do be
            assigns, benv = _destructure(spec.args[1], v, be, decls, false)
            Expr(:for, Expr(:(=), v, Expr(:call, _R(@__MODULE__, :_seq), seq)),
                 _loop_body(Expr(:let, Expr(:block, assigns...), _body_or_nil(body, benv))))
        end
    end
    v = kebab_to_snake(spec.args[1])
    _nil_block(e) do be
        Expr(:for, Expr(:(=), v, Expr(:call, _R(@__MODULE__, :_seq), seq)), _loop_body(_body_or_nil(a[2:end], _bind(be, [v]))))
    end
end

# (destructuring-bind (a (b c) &optional d &rest r) seq body...): CL-style, nested; a vector, tuple
# or list. Strict: a missing required element or an extra one (without &rest) is an error.
@special "destructuring-bind" a e begin
    _arity("destructuring-bind", a, 2, typemax(Int))
    _ds_pattern(a[1]) || throw(CompileError("destructuring-bind: pattern (list or vector) expected"))
    decls, body = parse_declarations(a[3:end])
    t = _gensym("ds")
    assigns, benv = _destructure(a[1], t, e, decls, true)
    Expr(:let, Expr(:block, Expr(:(=), t, compile_form(a[2], e)), assigns...), _body_or_nil(body, benv))
end

# ---- multiple values: a Tuple, with one value as itself and none as nil ----

# Tuples and factorizations (Eigen, SVD, LU, QR...) hold several values; anything else is one.
_mv_multi(x) = x isa Tuple || x isa LinearAlgebra.Factorization
# Factorizations define iterate but not length.
_mv_collect(x) = (v = Any[]; for e in x; push!(v, e); end; v)
_mv_list(x) = _mv_multi(x) ? _mv_collect(x) : x === nothing ? Any[] : Any[x]
_mv_nth(x, i::Integer) = _mv_multi(x) ? (v = _mv_collect(x); 1 <= i <= length(v) ? v[i] : nothing) : (i == 1 ? x : nothing)

@special "values" a e begin
    cs = [compile_form(x, e) for x in a]
    isempty(cs) ? nothing : length(cs) == 1 ? cs[1] : Expr(:tuple, cs...)
end

@special "multiple-value-bind" a e begin
    _arity("multiple-value-bind", a, 2, typemax(Int))
    _islist(a[1]) && all(v -> v isa Symbol, a[1].args) ||
        throw(CompileError("multiple-value-bind: variable list expected"))
    decls, body = parse_declarations(a[3:end])
    names = [kebab_to_snake(v) for v in a[1].args]
    t = _gensym("mv")
    init = compile_form(a[2], e)
    binds = Any[Expr(:(=), t, init)]
    for (i, n) in enumerate(names)
        push!(binds, Expr(:(=), _typed(n, decls), Expr(:call, _R(@__MODULE__, :_mv_nth), t, i)))
    end
    Expr(:let, Expr(:block, binds...), _body_or_nil(body, _bind(e, names)))
end

@special "multiple-value-list" a e (_arity("multiple-value-list", a, 1);
    Expr(:call, _R(@__MODULE__, :_mv_list), compile_form(a[1], e)))

@special "nth-value" a e (_arity("nth-value", a, 2);
    Expr(:call, _R(@__MODULE__, :_mv_nth), compile_form(a[2], e),
         Expr(:call, :+, compile_form(a[1], e), 1)))

@special "multiple-value-call" a e begin
    _arity("multiple-value-call", a, 1, typemax(Int))
    fc = compile_form(a[1], e)
    Expr(:call, fc, (Expr(:..., Expr(:call, _R(@__MODULE__, :_mv_list), compile_form(x, e))) for x in a[2:end])...)
end


# (with-open-file (s path :direction :input|:output|:append [:if-exists ..]
# [:if-does-not-exist ..]) body...): closes the file on exit, even on error.
@special "with-open-file" a e begin
    _arity("with-open-file", a, 1, typemax(Int))
    spec = a[1]
    _islist(spec) && length(spec.args) >= 2 && iseven(length(spec.args)) && spec.args[1] isa Symbol ||
        throw(CompileError("with-open-file: (stream path [:key value]...) expected"))
    v = kebab_to_snake(spec.args[1])
    opts = spec.args[3:end]
    all(j -> opts[j] isa QuoteNode, 1:2:length(opts)) ||
        throw(CompileError("with-open-file: options must be keywords"))
    pairs = [Expr(:call, :(=>), opts[j], compile_form(opts[j+1], e)) for j in 1:2:length(opts)]
    # Inline, not a closure, so a return-from can leave it: the stream is closed on normal exit, in a
    # catch that rethrows and, through EXTENT_TOKENS, before a return-from jumping out of the body.
    io, r, ex = _gensym("io"), _gensym("v"), _gensym("ex")
    close_io = Expr(:call, _R(@__MODULE__, :_close_file), io)
    push!(EXTENT_TOKENS, close_io)
    body = try _body_or_nil(a[2:end], _bind(e, [v])) finally pop!(EXTENT_TOKENS) end
    Expr(:let, Expr(:block, Expr(:(=), io, Expr(:call, _R(@__MODULE__, :_open_file), compile_form(spec.args[2], e), pairs...))),
         Expr(:if, Expr(:call, :(===), io, nothing), nothing,
              Expr(:let, Expr(:block, Expr(:(=), v, io)),
                   Expr(:block, Expr(:local, r),
                        Expr(:try, Expr(:(=), r, body), ex, Expr(:block, deepcopy(close_io), Expr(:call, :rethrow))),
                        close_io, r))))
end


# ---- case / ecase / prog1 / prog2 / while / do ----------------------------

_ecase_fail(v, keys) = throw(CompileError("case: no clause matches $(print_str(v)); expected one of $(keys)"))

# eql on a literal key: symbols, characters and booleans by identity, bits numbers by === (so 1 and 1.0 differ, as in eql)
function _key_test(t, k)
    k isa Number && !isbits(k) ? Expr(:&&, Expr(:call, :(===), Expr(:call, :typeof, t), typeof(k)), Expr(:call, :isequal, t, k)) :
        Expr(:call, :(===), t, k isa Symbol ? QuoteNode(k) : k)
end

# Clojure's case: (case x k1 r1 (k2 k3) r2 default); a list groups keys, the last odd
# form is the default, and without one a miss is an error.
function _case(name, a, e)
    _arity(name, a, 1, typemax(Int))
    t = _gensym("case_key")
    keys = String[]
    function build(clauses)
        isempty(clauses) && return Expr(:call, _R(@__MODULE__, :_ecase_fail), t, join(keys, " "))
        length(clauses) == 1 && return compile_form(clauses[1], e)
        k, res = clauses[1], clauses[2]
        ks = _islist(k) ? k.args : Any[k]
        append!(keys, print_str(x) for x in ks)
        rest = build(clauses[3:end])
        isempty(ks) && return rest
        c = foldl((x, y) -> Expr(:||, x, y), [_key_test(t, x) for x in ks])
        Expr(:if, c, compile_form(res, e), rest)
    end
    Expr(:let, Expr(:block, Expr(:(=), t, compile_form(a[1], e))), Expr(:block, build(a[2:end])))
end
@special "case" a e _case("case", a, e)

@special "prog1" a e begin
    _arity("prog1", a, 1, typemax(Int))
    t = _gensym("prog1_val")
    Expr(:let, Expr(:block, Expr(:(=), t, compile_form(a[1], e))),
         Expr(:block, (compile_form(x, e) for x in a[2:end])..., t))
end
@special "prog2" a e begin
    _arity("prog2", a, 2, typemax(Int))
    t = _gensym("prog2_val")
    Expr(:block, compile_form(a[1], e),
         Expr(:let, Expr(:block, Expr(:(=), t, compile_form(a[2], e))),
              Expr(:block, (compile_form(x, e) for x in a[3:end])..., t)))
end

@special "while" a e begin
    _arity("while", a, 1, typemax(Int))
    _nil_block(e) do be
        Expr(:block, Expr(:while, _test(compile_form(a[1], be)), _loop_body(_body_or_nil(a[2:end], be))), nothing)
    end
end

# (do ((var init step)...) (end-test result...) body...); do* binds and steps in sequence
function _do(name, a, e)
    _arity(name, a, 2, typemax(Int))
    star = name == "do*"
    _islist(a[1]) || throw(CompileError("($name ...): binding list expected"))
    _islist(a[2]) && !isempty(a[2].args) || throw(CompileError("($name ...): (end-test result...) expected"))
    specs = map(a[1].args) do b
        b isa Symbol && return (b, nothing, nothing)
        _islist(b) && length(b.args) in 1:3 && b.args[1] isa Symbol ||
            throw(CompileError("($name ...): invalid binding $(print_str(b))"))
        (b.args[1], get(b.args, 2, nothing), length(b.args) == 3 ? b.args[3] : missing)
    end
    names = [kebab_to_snake(n) for (n, _, _) in specs]
    env = e
    assigns = Any[]
    if star
        for ((_, init, _), n) in zip(specs, names)
            push!(assigns, Expr(:(=), n, compile_form(init, env)))
            env = _bind(env, [n])
        end
    else
        inits = [compile_form(i, e) for (_, i, _) in specs]
        tmps = [_gensym(String(n)) for n in names]
        append!(assigns, Expr(:(=), t, i) for (t, i) in zip(tmps, inits))
        env = _bind(e, names)
        # let is sequential in Julia: bind through temporaries, then the names
        append!(assigns, Expr(:(=), n, t) for (n, t) in zip(names, tmps))
    end
    stepped = [(n, s) for (n, (_, _, s)) in zip(names, specs) if s !== missing]
    steps = if star
        Any[Expr(:(=), n, compile_form(s, env)) for (n, s) in stepped]
    else
        ts = [_gensym("step") for _ in stepped]
        Any[[Expr(:(=), t, compile_form(s, env)) for (t, (_, s)) in zip(ts, stepped)]...,
            [Expr(:(=), n, t) for ((n, _), t) in zip(stepped, ts)]...]
    end
    end_test, results = a[2].args[1], a[2].args[2:end]
    loop = Expr(:while, Expr(:call, :!, _test(compile_form(end_test, env))),
                _loop_body(Expr(:block, _body_or_nil(a[3:end], env), steps...)))
    Expr(:let, Expr(:block, assigns...), Expr(:block, loop, _body_or_nil(results, env)))
end
# Clojure's `do` is progn. The CL iteration `(do ((var init step)...) (test result...) body...)`
# is told apart by its shape: a binding list of lists (or a vector) and an end-test list.
_cl_do(a) = length(a) >= 2 && _islist(a[2]) && !isempty(a[2].args) &&
            _islist(a[1]) && all(_islist, a[1].args)
@special "do" a e _cl_do(a) ? _do("do", a, e) : Expr(:block, nothing, (compile_form(x, e) for x in a)...)
@special "do*" a e _do("do*", a, e)

@special "apply" a e begin
    _arity("apply", a, 2, typemax(Int))
    fc = compile_form(a[1], e)
    fc isa Symbol && (fc = get(OP_ALIASES, fc, fc))
    Expr(:call, fc, (compile_form(x, e) for x in a[2:end-1])..., Expr(:..., compile_form(a[end], e)))
end

# broadcasting: (mapv f a b) and (map 'vector f a b) -> f.(a, b) (Expr(:., f, tuple));
# operators become Expr(:., :+, tuple), and nested calls fuse in Julia.
# Julia semantics: incompatible sizes -> DimensionMismatch.
function _broadcast(name, a, e)
    _arity(name, a, 2, typemax(Int))
    fc = compile_form(a[1], e)
    fc isa Symbol && (fc = get(OP_ALIASES, fc, fc))
    Expr(:., fc, Expr(:tuple, (compile_form(x, e) for x in a[2:end])...))
end
@special "mapv" a e _broadcast("mapv", a, e)
@special "map" a e begin
    rt = isempty(a) ? nothing : a[1]
    if rt isa Expr && rt.head === :quote
        rt.args[1] === :vector && length(a) >= 3 || throw(CompileError(
            "map: only (map 'vector f coll...) is supported, got $(print_str(rt))"))
        _broadcast("map", a[2:end], e)
    else  # (map f coll): Julia's map
        Expr(:call, :map, (compile_form(x, e) for x in a)...)
    end
end

@special "make-hash-table" a e Expr(:call, _R(Base, :Dict))
@special "gethash" a e begin
    _arity("gethash", a, 2, 3)
    Expr(:call, _R(Base, :get), compile_form(a[2], e), compile_form(a[1], e),
         length(a) == 3 ? compile_form(a[3], e) : nothing)
end

# threading: (-> x (f a) g) = (g (f x a)); ->> puts x at the end.
function _thread(a, last::Bool)
    isempty(a) && throw(CompileError("$(last ? "->>" : "->"): initial expression missing"))
    acc = a[1]
    for step in a[2:end]
        acc = if _islist(step) && !isempty(step.args)
            last ? Expr(:list, step.args..., acc) : Expr(:list, step.args[1], acc, step.args[2:end]...)
        else
            Expr(:list, step, acc)
        end
    end
    acc
end
@special "->" a e compile_form(_thread(a, false), e)
@special "->>" a e compile_form(_thread(a, true), e)

# ---- quasiquote -------------------------------------------------------------

# Builds the code that, at run time, assembles the form with the unquotes
# evaluated. `depth` counts nested quasiquotes.
function _qq(x, depth, env)
    if x isa Expr
        if x.head === :unquote
            depth == 1 && return compile_form(x.args[1], env)
            return Expr(:call, _R(Core, :Expr), QuoteNode(:unquote), _qq(x.args[1], depth - 1, env))
        elseif x.head === :quasiquote
            return Expr(:call, _R(Core, :Expr), QuoteNode(:quasiquote), _qq(x.args[1], depth + 1, env))
        end
        return Expr(:call, _R(Core, :Expr), QuoteNode(x.head), _qq_items(x.args, depth, env)...)
    elseif x isa Symbol
        return QuoteNode(x)
    elseif x isa AbstractVector
        return Expr(:ref, _R(Core, :Any), _qq_items(x, depth, env)...)
    elseif x isa QuoteNode
        return QuoteNode(x)
    elseif x isa AbstractDict || x isa AbstractArray
        return QuoteNode(x)
    end
    x
end
function _qq_items(items, depth, env)
    map(items) do it
        if it isa Expr && it.head === :unquote_splice && depth == 1
            Expr(:..., Expr(:call, _R(@__MODULE__, :_seq), compile_form(it.args[1], env)))
        else
            _qq(it, depth, env)
        end
    end
end

# ---- API --------------------------------------------------------------------

"""
    eval_form(form, env=new_env()) -> value

Compiles and evaluates a top-level form in `env.mod`. One form at a time: each
`defmacro`/`defun` must be evaluated before the next form is compiled
(World Age).
"""
function eval_form(form, env::CEnv=new_env())
    ex = compile_form(form, env)
    try
        Base.invokelatest(Core.eval, env.mod, ex)
    catch e
        e isa UndefVarError || rethrow()
        throw(UndefinedSymbolError(e.var, e.scope isa Module ? e.scope : nothing))
    end
end

"Evaluates all the forms of `src`, one at a time; returns the value of the last."
function eval_string(src::AbstractString, env::CEnv=new_env())
    r = nothing
    for f in read_all(src)
        r = eval_form(f, env)
        env = next_env(f, env)
    end
    r
end
