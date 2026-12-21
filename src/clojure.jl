# clojure: the Clojure surface of the dialect, over the forms of compiler.jl.
#
# defn defn- fn def (loop [..] .. recur) doseq for if-not when-not if-let when-let get.
# No new data structures: vectors, matrices and dictionaries stay Julia's, `setf` mutates them
# in place and `(get m :k)` is the only lookup (a keyword is not a function).
#
# `[x y]` is a Vector for the reader, and a parameter/binding list where the form takes one.

_plist(x) = x isa AbstractVector ? Expr(:list, x...) : x

# ---- defn / fn / def ----------------------------------------------------------------

# Names of the required parameters of a lambda list (for the recur loop).
function _recur_names(ll)
    ns = Symbol[]
    for p in ll.args
        p isa Symbol && startswith(String(p), "&") && throw(CompileError(
            "recur in a function with &rest/&optional/&key parameters is not supported; use loop/recur"))
        push!(ns, p isa Symbol ? p : p.args[2])
    end
    ns
end

# A body that uses recur becomes (loop [x x ...] body...) over the parameters.
function _recur_body(ll, body)
    _mentions(body, [:recur]) || return body
    ns = _recur_names(ll)
    bs = Any[]
    for n in ns
        push!(bs, n, n)
    end
    Any[Expr(:list, :loop, bs, body...)]
end

# ---- type hints: ^double-float -----------------------------------------------------------
#
# As in Clojure, `^T` before a name, a parameter vector or a parameter is a type hint:
#   (defn half ^double-float [^fixnum n] (/ n 2.0))
# A hint on the name or on the vector types the result (a TypeError if the body gives another
# type, as with `declaim ftype`); on a parameter it is `(n fixnum)`. The hint is read as one
# symbol, `^double-float`; a bare `^` is still the power operator. A compound type is written
# with a bare `^` before it: `^(vector double-float)`, `^(or fixnum null)`, `^(eql :red)`.

_is_hint(x) = x isa Symbol && length(String(x)) > 1 && startswith(String(x), "^") && !_is_flag(x)
_hint_type(x) = Symbol(String(x)[2:end])

# The metadata in front of a name, as in Clojure's `(def ^:const ^double-float tol 1e-12)`: the flags
# (`^:const` is `:const`, only those in `allowed`) and, if `types`, one type hint. Returns
# (flags, type or nothing, the rest). `defstruct` takes `^:mutable` the same way.
function _take_meta(a, who, allowed; types=true)
    flags, T = Symbol[], nothing
    while !isempty(a)
        x = a[1]
        if _is_flag(x)
            f = Symbol(String(x)[3:end])
            f in allowed || throw(CompileError("$who: unsupported flag $(print_str(x))"))
            push!(flags, f)
            a = a[2:end]
        elseif types && (h = _hint_at(a, 1)) !== nothing
            T === nothing || throw(CompileError("$who: two type hints"))
            T, a = h[1], a[h[2]+1:end]
        else
            break
        end
    end
    flags, T, a
end

# The hint at position `i` of the vector `v`: `^T`, or a bare `^` before a compound type.
# Returns (type, number of forms it takes), or nothing.
function _hint_at(v, i)
    i <= length(v) || return nothing
    _is_hint(v[i]) && return (_hint_type(v[i]), 1)
    v[i] === :^ && i < length(v) && _islist(v[i+1]) && return (v[i+1], 2)
    nothing
end

# (type, rest) when the vector `v` starts with a hint, else (nothing, v).
function _split_hint(v)
    h = _hint_at(v, 1)
    h === nothing ? (nothing, v) : (h[1], v[h[2]+1:end])
end

# [^double-float x y] -> [(:: x double-float) y]: an annotation `x::T`.
# With `specializers`, the required parameters become the pair `(x T)` instead, which is how
# defmethod writes a dispatch specializer (`^(eql :red) x` is `(x (eql :red))`).
# After `&optional` or `&key` the hint goes before the name or before the `(name default)` pair:
# `^fixnum y` is `((:: y fixnum))` and `^fixnum (y 10)` is `((:: y fixnum) 10)`.
function _hint_params(ll; specializers=false)
    _islist(ll) && (ll = ll.args)
    ll isa AbstractVector || return ll
    out = Any[]
    mode = :req
    i = 1
    while i <= length(ll)
        p = ll[i]
        if p isa Symbol && startswith(String(p), "&")
            mode = p === Symbol("&optional") ? :opt : p === Symbol("&key") ? :key :
                   p === Symbol("&rest") || p === Symbol("&") ? :rest : mode
        end
        h = _hint_at(ll, i)
        if h !== nothing
            T, j = h[1], i + h[2]
            bad() = CompileError("type hint $(print_str(p)) must be followed by a parameter name")
            j <= length(ll) && _hint_at(ll, j) === nothing || throw(bad())
            target = ll[j]
            if mode in (:opt, :key)
                name, init = target isa Symbol ? (target, ()) :
                    (_islist(target) && length(target.args) in (1, 2) && target.args[1] isa Symbol) ?
                        (target.args[1], target.args[2:end]) : throw(bad())
                push!(out, Expr(:list, Expr(:list, :(::), name, T), init...))
            else
                target isa Symbol || throw(bad())
                push!(out, specializers && mode === :req ? Expr(:list, target, T) :
                                                           Expr(:list, :(::), target, T))
            end
            i = j + 1
        else
            push!(out, p)
            i += 1
        end
    end
    out
end

# [^double-float s 0.0 n 1] -> ([s 0.0 n 1], [(s, double-float)]): the hints of a binding vector.
# A hint is only valid before a name (an even position); the values keep their place.
function _binding_hints(bv::AbstractVector)
    any(_is_flag, bv) && throw(_flag_error(first(filter(_is_flag, bv))))
    any(x -> _is_hint(x) || x === :^, bv) || return bv, Tuple{Symbol,Any}[]
    out, hints = Any[], Tuple{Symbol,Any}[]
    i = 1
    while i <= length(bv)
        h = _hint_at(bv, i)
        if h !== nothing
            iseven(length(out)) && i + h[2] <= length(bv) &&
                bv[i+h[2]] isa Symbol && _hint_at(bv, i + h[2]) === nothing ||
                throw(CompileError("type hint $(print_str(bv[i])) must be followed by a binding name"))
            j = i + h[2]
            push!(hints, (bv[j], h[1]))
            push!(out, bv[j])
            i = j + 1
        else
            push!(out, bv[i])
            i += 1
        end
    end
    out, hints
end
# `(defun name ll body...)` compiled by `_defun_core`, with its result checked against the hint `ret`
# (nothing: no check). The check goes through `ftypes`, where a `declaim ftype` of the same name
# keeps its parameter types.
function _defun_returning(args, e, name, ret)
    ret === nothing && return _defun_core(args, e)
    name isa Symbol ||
        throw(CompileError("a result hint is not supported on $(print_str(name))"))
    key = kebab_to_snake(name)
    old = get(e.ftypes, key, nothing)
    e.ftypes[key] = (old === nothing ? Any[] : old[1], ret in (Symbol("*"), :t) ? nothing : julia_type(ret))
    try
        _defun_core(args, e)
    finally
        old === nothing ? delete!(e.ftypes, key) : (e.ftypes[key] = old)
    end
end

function _is_arity_clause(x)
    _islist(x) && !isempty(x.args) || return false
    _, rest = _split_hint(x.args)
    !isempty(rest) && rest[1] isa AbstractVector
end

# (defn [^T] name ["doc"] [^T] [params] body...) or (defn name ["doc"] ([params] body...)...)
function _defn(who, a, e)
    _arity(who, a, 2, typemax(Int))
    ret, a = _split_hint(a)
    _arity(who, a, 2, typemax(Int))
    name, rest = a[1], a[2:end]
    doc = nothing
    if rest[1] isa AbstractString && length(rest) > 1
        doc, rest = rest[1], rest[2:end]
    end
    t, after = _split_hint(rest)
    if t !== nothing && !isempty(after)
        ret, rest = t, after
    end
    one(r, ll, body) = begin
        ll = _plist(_hint_params(ll))
        _islist(ll) || throw(CompileError("$who: parameter vector expected, got $(print_str(ll))"))
        body = _recur_body(ll, body)
        args = Any[name, ll]
        doc === nothing || isempty(body) || push!(args, doc)
        _defun_returning([args; body], e, name, r)
    end
    clause(c) = begin
        r, cargs = _split_hint(c.args)
        one(r === nothing ? ret : r, cargs[1], cargs[2:end])
    end
    if _is_arity_clause(rest[1])
        all(_is_arity_clause, rest) || throw(CompileError("$who: every arity needs a parameter vector"))
        return Expr(:block, (clause(c) for c in rest)...)
    end
    one(ret, rest[1], rest[2:end])
end
@special "defn" a e _defn("defn", a, e)
@special "defn-" a e _defn("defn-", a, e)
# `defun` is an alias of `defn`: the same hints, arities and `recur`, with a CL parameter list
# `(x &optional y)` or a vector. `(defun (setf acc) ...)` is the same too.
@special "defun" a e _defn("defun", a, e)

# The result of the `function` Expr `f` asserted to be of the hinted type `ret` (as in `defun`).
function _check_result(f::Expr, ret, e)
    (ret === nothing || ret in (Symbol("*"), :t) || !_checks(e)) && return f
    Expr(:function, f.args[1], Expr(:block, Expr(:(::), f.args[2], julia_type(ret))))
end

# (fn [^R] [name] [^R] [params] body...): the name is bound inside the body; `^R` is the result type.
@special "fn" a e begin
    _arity("fn", a, 1, typemax(Int))
    ret, a = _split_hint(a)
    _arity("fn", a, 1, typemax(Int))
    name = a[1] isa Symbol ? a[1] : nothing
    name === nothing || (a = a[2:end])
    _arity("fn", a, 1, typemax(Int))
    t, after = _split_hint(a)
    t === nothing || ((ret, a) = (t, after))
    _arity("fn", a, 1, typemax(Int))
    ll = _plist(_hint_params(a[1]))
    _islist(ll) || throw(CompileError("fn: parameter vector expected, got $(print_str(ll))"))
    body = _recur_body(ll, a[2:end])
    if name === nothing
        _check_result(_lambda(ll, body, e), ret, e)
    else
        n = kebab_to_snake(name)
        decls, body = parse_declarations(body)
        params, names = _lambda_list(ll, e, decls)
        f = Expr(:function, Expr(:call, n, params...), _body_or_nil(body, _bind(_cross(e), [names; n])))
        Expr(:let, Expr(:block), Expr(:block, _check_result(f, ret, e), n))
    end
end

# (def [^:const] [^T] name ["doc"] [value]): a global, re-evaluated every time. `^:const` makes it a
# Julia `const` (it can be defined again, with a new value), `^T` types it.
@special "def" a e begin
    flags, T, a = _take_meta(a, "def", (:const,))
    length(a) == 3 && a[2] isa AbstractString && (a = Any[a[1], a[3], a[2]])
    _defglobal(a, e, "def", true; const_=:const in flags, T=T)
end

# ---- conditionals ---------------------------------------------------------------------

@special "when-not" a e SPECIAL[:unless](a, e)
@special "if-not" a e begin
    _arity("if-not", a, 2, 3)
    compile_form(Expr(:list, :if, a[1], length(a) == 3 ? a[3] : nothing, a[2]), e)
end

function _let_test(who, a, e)
    _arity(who, a, 2, typemax(Int))
    b = a[1]
    b isa AbstractVector && length(b) == 2 && b[1] isa Symbol ||
        throw(CompileError("$who: [name test] expected, got $(print_str(b))"))
    t = _gensym("let_val")
    t, b[1], b[2]
end
@special "if-let" a e begin
    t, n, test = _let_test("if-let", a, e)
    _arity("if-let", a, 2, 3)
    compile_form(Expr(:list, :let, Any[t, test],
                      Expr(:list, :if, t, Expr(:list, :let, Any[n, t], a[2]), length(a) == 3 ? a[3] : nothing)), e)
end
@special "when-let" a e begin
    t, n, test = _let_test("when-let", a, e)
    compile_form(Expr(:list, :let, Any[t, test],
                      Expr(:list, :when, t, Expr(:list, :let, Any[n, t], a[2:end]...))), e)
end

# ---- get: the lookup ------------------------------------------------------------------

# (get coll key [default]) over Dict, Vector (Julia index), NamedTuple...; nil has no keys.
_get(::Nothing, k, d=nothing) = d
_get(m, k, d=nothing) = _isrecord(m, k, d) ? _record_get(m, k, d) : Base.get(m, k, d)

# A struct (a defstruct, or any Julia struct without its own `get`) is read by field name:
# `(get a :p)` is `a.p`, and `(get a :p d)` is `d` when `a` has no field `p`.
_isrecord(m, k, d) = Base.isstructtype(typeof(m)) && !Base.hasmethod(Base.get, Tuple{typeof(m),typeof(k),typeof(d)})

# The field of struct type T that the key K (a keyword or string, kebab-case) names, or nothing.
function _record_field(T::Type, k)
    k isa Union{Symbol,AbstractString} || return nothing
    s = kebab_to_snake(Symbol(k))
    Base.hasfield(T, s) ? s : nothing
end
function _record_get(m, k, d)
    f = _record_field(typeof(m), k)
    f === nothing ? d : Base.getfield(m, f)
end

@special "get" a e begin
    _arity("get", a, 2, 3)
    Expr(:call, _R(@__MODULE__, :_get), (compile_form(x, e) for x in a)...)
end

# ---- loop / recur ---------------------------------------------------------------------
#
#   (loop [i 0 acc 1] body)  ==>
#   let i = 0, acc = 1                      # sequential, like let
#       local s1 = i, s2 = acc, res         # the state, outside the iteration
#       while true
#           let i = s1, acc = s2            # fresh bindings per iteration (closures capture them)
#               res = body                  # (recur a b): t1 = a; t2 = b; s1 = t1; s2 = t2; continue
#           end
#           break
#       end
#       res
#
# recur is a jump, so it must be in tail position, in the same function as its loop.

const _RECUR = Symbol("%recur")

function _clj_loop(a, e)
    bv, hints = _binding_hints(a[1])
    types = Dict{Symbol,Any}(kebab_to_snake(n) => julia_type(T) for (n, T) in hints)   # `^T` on a name
    iseven(length(bv)) || throw(CompileError("loop: [name value ...] needs an even number of forms"))
    names = Symbol[]
    inits = Any[]
    env = e
    for i in 1:2:length(bv)
        bv[i] isa Symbol || throw(CompileError("loop: invalid binding name $(print_str(bv[i]))"))
        n = kebab_to_snake(bv[i])
        push!(inits, Expr(:(=), _typed(n, types), compile_form(bv[i+1], env)))
        push!(names, n)
        env = _bind(env, [n])
    end
    states = [_gensym("loop_" * String(n)) for n in names]
    res = _gensym("loop_val")
    benv, entry = _push_block(env, _RECUR, :recur, states)
    body = _body_or_nil(a[2:end], benv)
    inner = Expr(:let, Expr(:block, (Expr(:(=), _typed(n, types), s) for (n, s) in zip(names, states))...),
                 Expr(:block, Expr(:(=), res, body)))
    Expr(:let, Expr(:block, inits...),
         Expr(:block,
              Expr(:local, res),
              (Expr(:local, Expr(:(=), s, n)) for (s, n) in zip(states, names))...,
              Expr(:while, true, _loop_body(Expr(:block, inner, Expr(:break)))),
              res))
end

@special "recur" a e begin
    i = findlast(b -> b.name === _RECUR, e.blocks)
    i === nothing && throw(CompileError("recur outside of loop (or fn/defn)"))
    b = e.blocks[i]
    b.crossed && throw(CompileError("recur must be in tail position of its loop, not inside a nested fn"))
    length(a) == length(b.ret) ||
        throw(CompileError("recur: expected $(length(b.ret)) arguments, got $(length(a))"))
    tmps = [_gensym("recur") for _ in a]
    Expr(:block,
         (Expr(:(=), t, compile_form(x, e)) for (t, x) in zip(tmps, a))...,
         (Expr(:(=), s, t) for (s, t) in zip(b.ret, tmps))...,
         _leave_extents(b.extents)...,
         Expr(:continue))
end

let cl_loop = SPECIAL[:loop]
    SPECIAL[:loop] = (a, e) -> !isempty(a) && a[1] isa AbstractVector ? _clj_loop(a, e) : cl_loop(a, e)
end

# ---- doseq / for ----------------------------------------------------------------------

# (doseq [x xs y ys] body...): nested iteration, the last binding the innermost
@special "doseq" a e begin
    _arity("doseq", a, 1, typemax(Int))
    bv = a[1]
    bv isa AbstractVector && iseven(length(bv)) && !isempty(bv) ||
        throw(CompileError("doseq: [name coll ...] expected"))
    form = Expr(:list, :dolist, Any[bv[end-1], bv[end]], a[2:end]...)
    for i in length(bv)-3:-2:1
        form = Expr(:list, :dolist, Any[bv[i], bv[i+1]], form)
    end
    compile_form(form, e)
end

# (for [x xs :when (p x) y ys] expr): an eager comprehension; later bindings are the innermost.
@special "for" a e begin
    _arity("for", a, 2, 2)
    bv = a[1]
    bv isa AbstractVector && !isempty(bv) || throw(CompileError("for: [name coll ...] expected"))
    specs = Tuple{Symbol,Any,Vector{Any}}[]
    i = 1
    while i <= length(bv)
        bv[i] isa Symbol && i < length(bv) || throw(CompileError("for: [name coll ...] expected"))
        s = (kebab_to_snake(bv[i]), bv[i+1], Any[])
        i += 2
        while i < length(bv) && bv[i] isa QuoteNode && bv[i].value === :when
            push!(s[3], bv[i+1])
            i += 2
        end
        push!(specs, s)
    end
    env = e
    its = Any[]
    for (n, coll, whens) in specs
        it = Expr(:(=), n, Expr(:call, _R(@__MODULE__, :_seq), compile_form(coll, env)))
        env = _bind(env, [n])
        for w in whens
            it = Expr(:filter, _test(compile_form(w, env)), it)
        end
        push!(its, it)
    end
    body = compile_form(a[2], env)
    build(i) = i == length(its) ? Expr(:generator, body, its[i]) :
               Expr(:flatten, Expr(:generator, build(i + 1), its[i]))
    length(its) == 1 ? Expr(:comprehension, build(1)) : Expr(:call, _R(Base, :collect), build(1))
end
