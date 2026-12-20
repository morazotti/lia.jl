# loop, phase 1 (issue 61z.4): for/as in|across|from|upfrom|downfrom|to|upto|below|downto|above|by|=/then,
# with, repeat, while, until, collect, sum (+ into), do, initially, finally, return.
# Phase 2 (issue 61z.5): with ... and, destructuring (for (a b) in ...), being the hash-keys/hash-values of,
# count, maximize, minimize, append/nconc, always/never/thereis, named. `for x on` is a CompileError:
# there are no linked lists.
#
# A loop is parsed into a list of LoopClause structs by per-keyword parsers (LOOP_CLAUSES), then each
# clause emits code into a LoopGen through a `_loop_emit!` method. A new clause (when, ...)
# adds an entry to LOOP_CLAUSES, a struct and an emit method; nothing else changes.
#
# Expansion: let (bindings) initially; while true (tests/steps/body) end; finally; result.
# Everything is a plain Julia while loop with local accumulators; `return` goes through a block nil.

abstract type LoopClause end
struct LWith <: LoopClause;     var; init; end   # var: a symbol or a destructuring pattern
struct LInitially <: LoopClause; forms::Vector{Any}; end
struct LFinally <: LoopClause;  forms::Vector{Any}; end
struct LForIn <: LoopClause;    var; seq; end
struct LForHash <: LoopClause;  var; kind::Symbol; dict; using_var::Union{Symbol,Nothing}; end
struct LForRange <: LoopClause
    var::Symbol; from; limit; limkind::Symbol; down::Bool; by
end
struct LForEq <: LoopClause;    var::Symbol; init; then; has_then::Bool; end
struct LRepeat <: LoopClause;   n; end
struct LTest <: LoopClause;     until::Bool; form; end
struct LCollect <: LoopClause;  form; into::Union{Symbol,Nothing}; end
struct LSum <: LoopClause;      form; into::Union{Symbol,Nothing}; end
struct LCount <: LoopClause;    form; into::Union{Symbol,Nothing}; end
struct LExtreme <: LoopClause;  form; into::Union{Symbol,Nothing}; max::Bool; end
struct LAppend <: LoopClause;   form; into::Union{Symbol,Nothing}; end
struct LAlways <: LoopClause;   form; negate::Bool; end
struct LThereis <: LoopClause;  form; end
struct LDo <: LoopClause;       forms::Vector{Any}; end
struct LReturn <: LoopClause;   form; end

mutable struct LoopParser
    toks::Vector{Any}
    i::Int
    clauses::Vector{LoopClause}
    start::Int   # index of the keyword of the clause being parsed, for messages
end

const LOOP_CLAUSES = Dict{Symbol,Function}()

_lkw(x) = x isa Symbol ? Symbol(lowercase(lstrip(c -> c == ':', String(x)))) : nothing

function _loop_fail(p::LoopParser, msg)
    stop = min(length(p.toks), max(p.i - 1, p.start) + 1)
    clause = join((print_str(t) for t in p.toks[p.start:stop]), " ")
    throw(CompileError("loop: $msg in clause `$clause`"))
end

function _lnext!(p::LoopParser, what)
    p.i > length(p.toks) && _loop_fail(p, "missing $what")
    x = p.toks[p.i]
    p.i += 1
    x
end
_lpeek(p::LoopParser) = p.i <= length(p.toks) ? _lkw(p.toks[p.i]) : nothing

function _lvar!(p::LoopParser, what="variable")
    v = _lnext!(p, what)
    v isa Symbol && !startswith(String(v), ":") || _loop_fail(p, "expected a variable, got $(print_str(v))")
    kebab_to_snake(v)
end

# a variable or a destructuring pattern: a, (a b), (a (b c)), nil to skip an element
function _lpat!(p::LoopParser)
    x = _lnext!(p, "variable")
    _pat(x) = x === nothing ? nothing :
              _islist(x) ? Any[_pat(y) for y in x.args] :
              x isa Symbol && !startswith(String(x), ":") ? kebab_to_snake(x) :
              _loop_fail(p, "expected a variable or a destructuring pattern, got $(print_str(x))")
    _pat(x)
end
_lpatvars(pat) = pat isa Symbol ? Symbol[pat] : pat isa Vector ? reduce(vcat, (_lpatvars(q) for q in pat); init=Symbol[]) : Symbol[]
_lsimple(p::LoopParser, pat, what) =
    pat isa Symbol || _loop_fail(p, "destructuring is only supported with in/across/being, not $what")

# compound forms up to the next loop keyword (do, initially, finally)
function _lforms!(p::LoopParser)
    forms = Any[]
    while p.i <= length(p.toks) && _islist(p.toks[p.i])
        push!(forms, p.toks[p.i]); p.i += 1
    end
    isempty(forms) && _loop_fail(p, "expected at least one compound form")
    forms
end

function _loop_parse(toks::Vector{Any})
    p = LoopParser(toks, 1, LoopClause[], 1)
    while p.i <= length(toks)
        p.start = p.i
        t = toks[p.i]
        kw = _lkw(t)
        parser = kw === nothing ? nothing : get(LOOP_CLAUSES, kw, nothing)
        if parser === nothing
            p.i = p.start + 1
            _loop_fail(p, kw === nothing ? "expected a loop keyword, got $(print_str(t))" :
                                           "unknown loop keyword $(print_str(t))")
        end
        p.i += 1
        parser(p)
    end
    p.clauses
end

function _lparse_being(p::LoopParser, var)
    _lkw(_lpeek(p)) in (:the, :each) && (p.i += 1)
    what = _lkw(_lnext!(p, "hash-keys or hash-values"))
    kind = what in (:hash_keys, :hash_key, Symbol("hash-keys"), Symbol("hash-key")) ? :keys :
           what in (:hash_values, :hash_value, Symbol("hash-values"), Symbol("hash-value")) ? :values :
           _loop_fail(p, "unsupported `being` iteration $(print_str(what)); only hash-keys and hash-values exist")
    _lpeek(p) in (:of, :in) || _loop_fail(p, "expected `of` after $(print_str(what))")
    p.i += 1
    dict = _lnext!(p, "hash table")
    using_var = nothing
    if _lpeek(p) === :using
        p.i += 1
        u = _lnext!(p, "(hash-value var)")
        _islist(u) && length(u.args) == 2 && u.args[2] isa Symbol &&
            _lkw(u.args[1]) in (kind === :keys ? (:hash_value, Symbol("hash-value")) : (:hash_key, Symbol("hash-key"))) ||
            _loop_fail(p, "expected `using ($(kind === :keys ? "hash-value" : "hash-key") var)`")
        using_var = kebab_to_snake(u.args[2])
    end
    push!(p.clauses, LForHash(var, kind, dict, using_var))
end

const _RANGE_KW = (:from, :upfrom, :downfrom, :to, :upto, :below, :downto, :above, :by)

function _parse_for(p::LoopParser)
    var = _lpat!(p)
    kw = _lkw(_lnext!(p, "for-clause keyword"))
    if kw === :in || kw === :across
        push!(p.clauses, LForIn(var, _lnext!(p, "sequence")))
    elseif kw === :being
        _lparse_being(p, var)
    elseif kw === :on
        _loop_fail(p, "`on` is not supported: there are no linked lists; iterate a vector with `in`")
    elseif kw === :(=) || kw === Symbol("=")
        _lsimple(p, var, "`=`")
        init = _lnext!(p, "initial value")
        if _lpeek(p) === :then
            p.i += 1
            push!(p.clauses, LForEq(var, init, _lnext!(p, "then form"), true))
        else
            push!(p.clauses, LForEq(var, init, nothing, false))
        end
    elseif kw in _RANGE_KW
        _lsimple(p, var, "`$(print_str(kw))`")
        p.i -= 1
        from = limit = by = missing
        limkind = :none
        down = false
        while (k = _lpeek(p)) in _RANGE_KW
            p.i += 1
            val = _lnext!(p, "value after $k")
            if k in (:from, :upfrom, :downfrom)
                from === missing || _loop_fail(p, "duplicate $k")
                from = val; down |= k === :downfrom
            elseif k === :by
                by === missing || _loop_fail(p, "duplicate by")
                by = val
            else
                limit === missing || _loop_fail(p, "duplicate limit $k")
                limit = val; limkind = k === :upto ? :to : k
                down |= k in (:downto, :above)
            end
        end
        if from === missing
            down && _loop_fail(p, "downward iteration needs a from/downfrom value")
            from = 0
        end
        push!(p.clauses, LForRange(var, from, limit === missing ? nothing : limit, limkind, down,
                                   by === missing ? 1 : by))
    else
        _loop_fail(p, "unknown for-clause keyword $(print_str(kw))")
    end
end
LOOP_CLAUSES[:for] = _parse_for
LOOP_CLAUSES[:as] = _parse_for

LOOP_CLAUSES[:with] = p -> begin
    while true
        var = _lpat!(p)
        init = nothing
        if _lpeek(p) === Symbol("=")
            p.i += 1
            init = _lnext!(p, "initial value")
        end
        push!(p.clauses, LWith(var, init))
        _lpeek(p) === :and || break
        p.i += 1
    end
end
LOOP_CLAUSES[:named] = p -> _loop_fail(p, "`named` must be the first clause")
LOOP_CLAUSES[:always] = p -> push!(p.clauses, LAlways(_lnext!(p, "form"), false))
LOOP_CLAUSES[:never] = p -> push!(p.clauses, LAlways(_lnext!(p, "form"), true))
LOOP_CLAUSES[:thereis] = p -> push!(p.clauses, LThereis(_lnext!(p, "form")))
LOOP_CLAUSES[:repeat] = p -> push!(p.clauses, LRepeat(_lnext!(p, "count")))
LOOP_CLAUSES[:while] = p -> push!(p.clauses, LTest(false, _lnext!(p, "test form")))
LOOP_CLAUSES[:until] = p -> push!(p.clauses, LTest(true, _lnext!(p, "test form")))
LOOP_CLAUSES[:do] = p -> push!(p.clauses, LDo(_lforms!(p)))
LOOP_CLAUSES[:doing] = LOOP_CLAUSES[:do]
LOOP_CLAUSES[:initially] = p -> push!(p.clauses, LInitially(_lforms!(p)))
LOOP_CLAUSES[:finally] = p -> push!(p.clauses, LFinally(_lforms!(p)))
LOOP_CLAUSES[:return] = p -> push!(p.clauses, LReturn(_lnext!(p, "value")))

function _parse_accum(ctor)
    p -> begin
        form = _lnext!(p, "form")
        into = nothing
        if _lpeek(p) === :into
            p.i += 1
            into = _lvar!(p)
        end
        push!(p.clauses, ctor(form, into))
    end
end
LOOP_CLAUSES[:collect] = _parse_accum(LCollect)
LOOP_CLAUSES[:collecting] = LOOP_CLAUSES[:collect]
LOOP_CLAUSES[:sum] = _parse_accum(LSum)
LOOP_CLAUSES[:summing] = LOOP_CLAUSES[:sum]
LOOP_CLAUSES[:count] = _parse_accum(LCount)
LOOP_CLAUSES[:counting] = LOOP_CLAUSES[:count]
LOOP_CLAUSES[:maximize] = _parse_accum((f, i) -> LExtreme(f, i, true))
LOOP_CLAUSES[:maximizing] = LOOP_CLAUSES[:maximize]
LOOP_CLAUSES[:minimize] = _parse_accum((f, i) -> LExtreme(f, i, false))
LOOP_CLAUSES[:minimizing] = LOOP_CLAUSES[:minimize]
LOOP_CLAUSES[:append] = _parse_accum(LAppend)
LOOP_CLAUSES[:appending] = LOOP_CLAUSES[:append]
LOOP_CLAUSES[:nconc] = LOOP_CLAUSES[:append]
LOOP_CLAUSES[:nconcing] = LOOP_CLAUSES[:append]

# ---- code generation ----

mutable struct LoopGen
    env::CEnv
    binds::Vector{Any}      # assignments of the let
    initially::Vector{Any}
    body::Vector{Any}       # per-iteration code, in clause order
    steps::Vector{Any}      # end-of-iteration code
    finally_::Vector{Any}
    acc::Union{Nothing,Tuple{Symbol,Symbol}}   # default accumulator: (kind, var)
    into::Set{Symbol}
    hints::Vector{Any}      # (seq var) usable to sizehint the default collect
    entry::BlockEntry       # the loop's block (nil, or the `named` one)
    truth::Bool             # always/never present: the loop's value is t unless one of them fails
    collects::Vector{Symbol}   # collect/append accumulators, finalized after the loop
end

_lbind!(g::LoopGen, v::Symbol) = (g.env = _bind(g.env, [v]); v)

# binds a temporary to an already compiled expression (numeric literals stay inline)
function _ltmp!(g::LoopGen, name, expr)
    expr isa Number && return expr
    t = _gensym(name)
    push!(g.binds, Expr(:(=), t, expr))
    t
end
_lbreak_if(c) = Expr(:if, c, Expr(:break))

# runtime element of a destructured item: nil when missing
_loop_nth(x, i::Int) = x === nothing ? nothing : i <= length(x) ? x[i] : nothing
# collect/append accumulators start as Union{}[] and widen to the first element's type (Any on a
# mix), so a homogeneous loop yields a concrete Vector; the loop rebinds the accumulator.
function _loop_push(acc::Vector{T}, x) where {T}
    x isa T && return push!(acc, x)
    T === Union{} && return push!(Vector{typeof(x)}(), x)
    push!(convert(Vector{Any}, acc), x)
end
function _loop_append(acc::Vector{T}, x) where {T}
    s = _seq(x)
    isempty(s) && return acc
    for y in s
        acc = _loop_push(acc, y)
    end
    acc
end
_loop_final(acc::Vector{Union{}}) = Any[]
_loop_final(acc) = acc

# result of a comprehension-compiled collect: same typing rules as the accumulator (empty => Any[],
# a non-concrete element type is re-narrowed to the elements' common type, else Any)
_loop_comp(v::Vector{T}) where {T} =
    isempty(v) ? Any[] : isconcretetype(T) ? v : foldl(_loop_push, v; init=Union{}[])
# the iterable of `for v from A to|below B by S` with a positive step
function _loop_range(from, lim, by, inclusive::Bool)
    if from isa Integer && by isa Integer && lim isa Real && isfinite(lim)
        inclusive && return from:by:(lim isa Integer ? lim : floor(Int, lim))
    end
    inclusive && return Iterators.takewhile(x -> x <= lim, Iterators.countfrom(from, by))
    from isa Integer && lim isa Integer && by isa Integer && return from:by:(lim - 1)
    Iterators.takewhile(x -> x < lim, Iterators.countfrom(from, by))
end

# does compiled code leave through return/goto (a return-from to any enclosing block or function)?
# Lambdas and nested functions keep their own returns.
_loop_exits(x) = false
function _loop_exits(e::Expr)
    e.head in (:return, :symbolicgoto) && return true
    e.head in (:->, :function) && return false
    any(_loop_exits, e.args)
end

# `(loop for v in S|from A to|below B [by N] collect F)`: a comprehension infers the element type
# and avoids the per-element accumulator rebinding. nothing when the loop is not that shape or F
# leaves the loop (return), which needs the while form.
function _loop_comprehension(cs, g::LoopGen)
    length(cs) == 2 || return nothing
    f, c = cs
    c isa LCollect && c.into === nothing || return nothing
    if f isa LForIn && f.var isa Symbol
        src = Expr(:call, _R(@__MODULE__, :_seq), compile_form(f.seq, g.env))
    elseif f isa LForRange && f.limit !== nothing && !f.down && f.limkind in (:to, :below) &&
           f.by isa Real && f.by > 0
        src = Expr(:call, _R(@__MODULE__, :_loop_range), compile_form(f.from, g.env),
                   compile_form(f.limit, g.env), f.by, f.limkind === :to)
    else
        return nothing
    end
    body = compile_form(c.form, _bind(g.env, [f.var]))
    (g.entry.used[] || _loop_exits(body)) && return nothing
    Expr(:call, _R(@__MODULE__, :_loop_comp),
         Expr(:comprehension, Expr(:generator, body, Expr(:(=), f.var, src))))
end

# assignments binding the variables of `pat` (declared in g.env) to parts of `src`
function _ldestruct!(out::Vector{Any}, g::LoopGen, pat, src)
    if pat isa Symbol
        push!(out, Expr(:(=), pat, src))
    elseif pat isa Vector
        t = _gensym("item")
        push!(out, Expr(:(=), t, src))
        for (i, q) in enumerate(pat)
            q === nothing || _ldestruct!(out, g, q, Expr(:call, _R(@__MODULE__, :_loop_nth), t, i))
        end
    end
    out
end
function _lbindpat!(g::LoopGen, pat)
    for v in _lpatvars(pat)
        _lbind!(g, v)
    end
end

# leaves the loop with a value, skipping `finally`
function _lexit(g::LoopGen, val)
    g.entry.used[] = true
    Expr(:block, Expr(:(=), g.entry.var, val), Expr(:symbolicgoto, g.entry.label))
end

function _loop_emit!(c::LWith, g::LoopGen)
    init = compile_form(c.init, g.env)
    _lbindpat!(g, c.var)
    if c.var isa Symbol
        push!(g.binds, Expr(:(=), c.var, init))
    else
        for v in _lpatvars(c.var)
            push!(g.binds, Expr(:(=), v, nothing))
        end
        append!(g.binds, _ldestruct!(Any[], g, c.var, init))
    end
end
_loop_emit!(c::LInitially, g::LoopGen) = append!(g.initially, compile_form(f, g.env) for f in c.forms)
_loop_emit!(c::LFinally, g::LoopGen) = append!(g.finally_, compile_form(f, g.env) for f in c.forms)
_loop_emit!(c::LDo, g::LoopGen) = append!(g.body, compile_form(f, g.env) for f in c.forms)
_loop_emit!(c::LReturn, g::LoopGen) = push!(g.body, _return_from(g.entry.name, c.form, g.env))
function _loop_emit!(c::LTest, g::LoopGen)
    t = _test(compile_form(c.form, g.env))
    push!(g.body, _lbreak_if(c.until ? t : Expr(:call, :!, t)))
end
function _loop_emit!(c::LRepeat, g::LoopGen)
    n = _gensym("repeat")
    push!(g.binds, Expr(:(=), n, compile_form(c.n, g.env)))
    push!(g.body, _lbreak_if(Expr(:call, :<=, n, 0)), Expr(:(=), n, Expr(:call, :-, n, 1)))
    push!(g.hints, n)
end
function _loop_emit!(c::LForIn, g::LoopGen)
    seq, it = _gensym("seq"), _gensym("iter")
    push!(g.binds, Expr(:(=), seq, Expr(:call, _R(@__MODULE__, :_seq), compile_form(c.seq, g.env))),
                   Expr(:(=), it, Expr(:call, _R(Base, :iterate), seq)))
    _lbindpat!(g, c.var)
    push!(g.body, _lbreak_if(Expr(:call, :(===), it, nothing)))
    _ldestruct!(g.body, g, c.var, Expr(:ref, it, 1))
    push!(g.steps, Expr(:(=), it, Expr(:call, _R(Base, :iterate), seq, Expr(:ref, it, 2))))
    push!(g.hints, Expr(:call, _R(Base, :length), seq))
end
function _loop_emit!(c::LForHash, g::LoopGen)
    d, it = _gensym("dict"), _gensym("iter")
    push!(g.binds, Expr(:(=), d, Expr(:call, _R(@__MODULE__, :_seq), compile_form(c.dict, g.env))),
                   Expr(:(=), it, Expr(:call, _R(Base, :iterate), d)))
    _lbindpat!(g, c.var)
    c.using_var === nothing || _lbind!(g, c.using_var)
    pair = _gensym("pair")
    key, val = Expr(:., pair, QuoteNode(:first)), Expr(:., pair, QuoteNode(:second))
    push!(g.body, _lbreak_if(Expr(:call, :(===), it, nothing)), Expr(:(=), pair, Expr(:ref, it, 1)))
    # a (k v) pattern gets both, whichever of hash-keys/hash-values was written
    main = c.var isa Vector ? Expr(:tuple, key, val) : c.kind === :keys ? key : val
    _ldestruct!(g.body, g, c.var, main)
    c.using_var === nothing || push!(g.body, Expr(:(=), c.using_var, c.kind === :keys ? val : key))
    push!(g.steps, Expr(:(=), it, Expr(:call, _R(Base, :iterate), d, Expr(:ref, it, 2))))
    push!(g.hints, Expr(:call, _R(Base, :length), d))
end
function _loop_emit!(c::LForRange, g::LoopGen)
    from = compile_form(c.from, g.env)
    lim = c.limit === nothing ? nothing : _ltmp!(g, "limit", compile_form(c.limit, g.env))
    by = _ltmp!(g, "by", compile_form(c.by, g.env))
    _lbind!(g, c.var)
    push!(g.binds, Expr(:(=), c.var, from))
    if lim !== nothing
        cmp = c.limkind === :to ? :> : c.limkind === :below ? :(>=) : c.limkind === :downto ? :< : :(<=)
        push!(g.body, _lbreak_if(Expr(:call, cmp, c.var, lim)))
    end
    push!(g.steps, Expr(:(=), c.var, Expr(:call, c.down ? :- : :+, c.var, by)))
end
function _loop_emit!(c::LForEq, g::LoopGen)
    init = compile_form(c.init, g.env)
    _lbind!(g, c.var)
    if c.has_then
        push!(g.binds, Expr(:(=), c.var, init))
        push!(g.steps, Expr(:(=), c.var, compile_form(c.then, g.env)))
    else
        push!(g.body, Expr(:(=), c.var, init))
    end
end

# accumulators: the default one is anonymous (and the loop's value); `into v` binds a user variable
function _accumulator!(g::LoopGen, kind::Symbol, into)
    r = _accumulator_var!(g, kind, into)
    kind === :collect && !(r in g.collects) && push!(g.collects, r)
    r
end
function _accumulator_var!(g::LoopGen, kind::Symbol, into)
    init = kind === :collect ? Expr(:ref, Union{}) : kind === :sum || kind === :count ? 0 : nothing
    if into !== nothing
        into in g.into && return into
        push!(g.into, into)
        _lbind!(g, into)
        push!(g.binds, Expr(:(=), into, init))
        return into
    end
    if g.acc === nothing
        v = _gensym(String(kind))
        g.acc = (kind, v)
        # default sum: no Int 0 (it would make the accumulator Union{Int,Float64}); the 1st term seeds it
        push!(g.binds, Expr(:(=), v, kind === :sum ? Expr(:call, _R(@__MODULE__, :_LoopZero)) : init))
        return v
    end
    (g.acc[1] === kind || (g.acc[1] in (:sum, :count) && kind in (:sum, :count))) || throw(CompileError("loop: cannot mix $(g.acc[1]) and $kind accumulation into the default result; use `into`"))
    g.acc[2]
end
function _loop_emit!(c::LCount, g::LoopGen)
    v = _accumulator!(g, :count, c.into)
    add = c.into === nothing && g.acc[1] === :sum ? _R(@__MODULE__, :_loop_add) : :+
    push!(g.body, Expr(:if, _test(compile_form(c.form, g.env)), Expr(:(=), v, Expr(:call, add, v, 1))))
end
function _loop_emit!(c::LExtreme, g::LoopGen)
    v = _accumulator!(g, c.max ? :maximize : :minimize, c.into)
    x = _gensym("x")
    push!(g.body, Expr(:(=), x, compile_form(c.form, g.env)),
                  Expr(:if, Expr(:||, Expr(:call, :(===), v, nothing), Expr(:call, c.max ? :> : :<, x, v)),
                       Expr(:(=), v, x)))
end
function _loop_emit!(c::LAppend, g::LoopGen)
    v = _accumulator!(g, :collect, c.into)
    push!(g.body, Expr(:(=), v, Expr(:call, _R(@__MODULE__, :_loop_append), v, compile_form(c.form, g.env))))
end
function _loop_emit!(c::LAlways, g::LoopGen)
    g.truth = true
    t = _test(compile_form(c.form, g.env))
    push!(g.body, Expr(:if, c.negate ? t : Expr(:call, :!, t), _lexit(g, nothing)))
end
function _loop_emit!(c::LThereis, g::LoopGen)
    x = _gensym("x")
    push!(g.body, Expr(:(=), x, compile_form(c.form, g.env)),
                  Expr(:if, _test(x), _lexit(g, x)))
end
function _loop_emit!(c::LCollect, g::LoopGen)
    v = _accumulator!(g, :collect, c.into)
    push!(g.body, Expr(:(=), v, Expr(:call, _R(@__MODULE__, :_loop_push), v, compile_form(c.form, g.env))))
end
function _loop_emit!(c::LSum, g::LoopGen)
    v = _accumulator!(g, :sum, c.into)
    add = c.into === nothing && g.acc[1] === :sum ? _R(@__MODULE__, :_loop_add) : :+
    push!(g.body, Expr(:(=), v, Expr(:call, add, v, compile_form(c.form, g.env))))
end

# seed of the default `sum` accumulator: the first term becomes the accumulator (no Int 0)
struct _LoopZero end
_loop_add(::_LoopZero, x) = x
_loop_add(a, x) = a + x
_loop_result(::_LoopZero) = 0
_loop_result(a) = a

function _loop_expand(a, e::CEnv)
    name = nothing
    if length(a) >= 2 && _lkw(a[1]) === :named
        name = a[2]
        name isa Symbol || throw(CompileError("loop: `named` expects a name, got $(print_str(name))"))
        a = a[3:end]
    end
    benv, entry = _push_block(e, name, :label)
    g = LoopGen(benv, Any[], Any[], Any[], Any[], Any[], nothing, Set{Symbol}(), Any[], entry, false, Symbol[])
    if isempty(a) || !(a[1] isa Symbol)   # simple loop: (loop form...)
        all(_islist, a) || throw(CompileError("loop: expected a compound form or a loop keyword, got " *
                                              print_str(first(x for x in a if !_islist(x)))))
        push!(g.body, (compile_form(f, g.env) for f in a)...)
    else
        cs = _loop_parse(Vector{Any}(a))
        fast = _loop_comprehension(cs, g)
        fast === nothing || return fast
        for c in cs
            _loop_emit!(c, g)
        end
    end
    loop = Expr(:while, true, _loop_body(Expr(:block, g.body..., g.steps...)))
    g.truth && g.acc !== nothing &&
        throw(CompileError("loop: always/never cannot be combined with accumulation into the default result"))
    result = g.truth ? true : g.acc === nothing ? nothing :
                                       g.acc[1] === :sum ? Expr(:call, _R(@__MODULE__, :_loop_result), g.acc[2]) : g.acc[2]
    whole = Expr(:let, Expr(:block, g.binds...),
                 Expr(:block, g.initially..., loop, (Expr(:(=), v, Expr(:call, _R(@__MODULE__, :_loop_final), v)) for v in g.collects)...,
                            g.finally_..., result))
    _wrap_block(entry, whole)
end

@special "loop" a e _loop_expand(a, e)
