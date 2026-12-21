# core: scientific library over Julia's Vector/Matrix/Dict.
#
# No cons cells or lazy seqs: every sequence function takes a vector (or
# nil, the empty sequence) and returns a new, contiguous, eager vector. The
# functions named after Common Lisp (mapcar, reduce, find-if, make-array,
# hash-table-count...) live in the Prelude module already in snake_case;
# `new_env` imports them into the environment module, where the user can extend them.
#
# Indices are Julia's (1-based), as in the compiler's `aref`/`setf aref`.
# `subseq` follows the same rule and includes the end. User predicates
# use the dialect's truthiness (only nil and false are false).
#
# `list`, `first`, `rest`, `append`... also accept forms (Expr :list), to
# write macros; on vectors they return vectors.

module Prelude

using LinearAlgebra, Statistics

const _parent = Base.parentmodule(@__MODULE__)
const _truthy = _parent.truthy
const _print_str = _parent.print_str

# ---- sequences -------------------------------------------------------------

_islist(x) = x isa Expr && x.head === :list

# Elements of a sequence as a vector; nil is empty.
_items(::Nothing) = Any[]
_items(x::AbstractVector) = x
_items(x::Tuple) = collect(x)
_items(x::Expr) = _islist(x) ? x.args : throw(ArgumentError("not a sequence: " * _print_str(x)))
_items(x::AbstractString) = collect(x)
_items(x::AbstractArray) = vec(x)
_items(x) = throw(ArgumentError("not a sequence: " * _print_str(x)))

# returns `v` as the same kind of sequence as `like` (form -> form, otherwise -> vector)
_like(like, v::AbstractVector) = _islist(like) ? Expr(:list, v...) : v

"(list a b ...): form (Expr :list). Meant for writing macros; for data use `vector`."
list(xs...) = Expr(:list, xs...)
"(matrix [[a b] [c d]]): Matrix from a vector of rows (all of the same length)."
function matrix(rows)
    rs = collect(_items(rows))
    isempty(rs) && return Matrix{Any}(undef, 0, 0)
    n = Base.length(_items(rs[1]))
    all(r -> Base.length(_items(r)) == n, rs) || throw(ArgumentError("matrix: rows of different lengths"))
    Base.stack([collect(_items(r)) for r in rs]; dims=1)
end
"(vector a b ...): Vector with the eltype inferred from the arguments."
vector(xs...) = collect(xs)

length(x) = Base.length(_items(x))
null(x) = x === nothing || Base.isempty(_items(x))
endp(x) = null(x)

first(x) = (it = _items(x); Base.isempty(it) ? nothing : it[1])
second(x) = (it = _items(x); Base.length(it) < 2 ? nothing : it[2])
third(x) = (it = _items(x); Base.length(it) < 3 ? nothing : it[3])
last(x) = (it = _items(x); Base.isempty(it) ? nothing : it[end])
rest(x) = (it = _items(x); _like(x, Base.isempty(it) ? it[1:0] : it[2:end]))
butlast(x) = (it = _items(x); _like(x, Base.isempty(it) ? it[1:0] : it[1:end-1]))
elt(x, i::Integer) = _items(x)[i]
aref(a, idx...) = getindex(a, idx...)

"(subseq seq start [end]): from `start` to `end`, inclusive, 1-based indices."
function subseq(x, start::Integer, stop::Union{Integer,Nothing}=nothing)
    it = _items(x)
    _like(x, it[start:(stop === nothing ? Base.length(it) : stop)])
end

copy_seq(x) = _like(x, Base.copy(_items(x)))
reverse(x) = _like(x, Base.reverse(_items(x)))

function append(xs...)
    like = nothing
    for x in xs
        x === nothing || (like = x; break)
    end
    _like(like, vcat((collect(_items(x)) for x in xs)...))
end

"(concatenate 'vector a b), 'list or 'string."
function concatenate(type::Symbol, xs...)
    type === :string && return join((string(x) for x in xs), "")
    items = vcat((collect(_items(x)) for x in xs)...)
    type === :list ? Expr(:list, items...) :
    type === :vector ? items :
    throw(ArgumentError("concatenate: unknown type '$type"))
end

# Common element type: promotion if all are numbers, otherwise the typejoin.
function _common_type(xs)
    T = Union{}
    for e in xs
        T = T === Union{} ? typeof(e) :
            (T <: Number && T !== Bool && e isa Number && !(e isa Bool)) ? promote_type(T, typeof(e)) : typejoin(T, typeof(e))
    end
    T === Union{} ? Any : T
end

"""
(narrow x [:deep t]): types a Vector/Matrix{Any} or Dict{Any,Any} with the smallest common
element type (numbers promote: Int and Float64 give Float64). nil, scalars and
already-concrete arrays pass through as they are. With `:deep t`, descends into nested vectors.
"""
function narrow(x, kw...)
    isodd(Base.length(kw)) && throw(ArgumentError("narrow: keyword without value"))
    deep = false
    for i in 1:2:Base.length(kw)
        kw[i] === Symbol("deep") ? (deep = _truthy(kw[i+1])) :
            throw(ArgumentError("narrow: unknown keyword $(kw[i])"))
    end
    _narrow(x, deep)
end

function _narrow(x::AbstractArray, deep)
    deep && (x = map(e -> _narrow(e, true), x))
    isconcretetype(eltype(x)) && return x
    T = _common_type(x)
    T === eltype(x) ? x : convert(Array{T,ndims(x)}, x)
end
function _narrow(x::AbstractDict, deep)
    ks, vs = collect(keys(x)), collect(values(x))
    deep && (vs = map(e -> _narrow(e, true), vs))
    K, V = _common_type(ks), _common_type(vs)
    d = Dict{K,V}()
    for (k, v) in zip(ks, vs); d[k] = v; end
    d
end
_narrow(x, deep) = x

"(widen x): the inverse of `narrow`: Vector{Any}/Dict{Any,Any} (top level only)."
widen(x::AbstractArray) = convert(Array{Any,ndims(x)}, x)
widen(x::AbstractDict) = Dict{Any,Any}(x)
widen(x) = x

"""
(coerce x type): `type` is a symbol ('float, 'vector, 'list...) or a type
specifier, such as '(vector double-float) or '(array single-float (* *)).
"""
# '(vector double-float) arrives as a vector: back to a form (Expr :list), recursively
_spec(x::AbstractVector) = Expr(:list, map(_spec, x)...)
_spec(x) = x

function coerce(x, type)
    type isa Symbol && return _coerce_symbol(x, type)
    type = _spec(type)
    ex = Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do
        _parent.julia_type(type)
    end
    ex === :Any && throw(ArgumentError("coerce: unknown type specifier " * _print_str(type)))
    T = Core.eval(Main, ex)
    T isa Type || throw(ArgumentError("coerce: invalid type " * _print_str(type)))
    T <: AbstractArray || return convert(T, x)
    x isa AbstractArray && ndims(x) == ndims(T) && return convert(T, x)
    ndims(T) == 1 || throw(ArgumentError("coerce: cannot convert " * _print_str(x) * " to " * string(T)))
    convert(T, collect(_items(x)))
end

function _coerce_symbol(x, type::Symbol)
    type in (:vector, :array) && return collect(_items(x))
    type === :list && return Expr(:list, _items(x)...)
    type in (:float, Symbol("double-float"), Symbol("single-float")) &&
        return x isa AbstractArray ? Float64.(x) : Float64(x)
    type === :integer && return x isa AbstractArray ? Int.(x) : Int(x)
    type === :complex && return x isa AbstractArray ? ComplexF64.(x) : ComplexF64(x)
    throw(ArgumentError("coerce: unknown type '$type"))
end

# ---- higher-order functions, always eager --------------------------------

# Base.map already returns the empty vector of the inferred eltype; an `Any[]` branch here
# would make the return type Union{Vector{Any},Vector{T}}.
mapcar(f, x) = Base.map(f, _items(x))
mapcar(f, x, ys...) = [f(t...) for t in zip(_items(x), (_items(y) for y in ys)...)]
mapc(f, x, ys...) = (mapcar(f, x, ys...); x)
mapcan(f, x, ys...) = _mapcan(mapcar(f, x, ys...))
_mapcan(r::AbstractVector{<:AbstractVector{T}}) where T = Base.reduce(vcat, r; init=T[])
_mapcan(r) = Base.isempty(r) ? Any[] : append(r...)

filter(pred, x) = (it = _items(x); _like(x, [e for e in it if _truthy(pred(e))]))
remove_if_not(pred, x) = filter(pred, x)
remove_if(pred, x) = filter(e -> !_truthy(pred(e)), x)
remove(item, x) = filter(e -> !(e == item), x)
remove_duplicates(x) = _like(x, unique(_items(x)))

position_if(pred, x) = findfirst(e -> _truthy(pred(e)), _items(x))
position(item, x) = findfirst(e -> e == item, _items(x))
find_if(pred, x) = (i = position_if(pred, x); i === nothing ? nothing : _items(x)[i])
find(item, x) = (i = position(item, x); i === nothing ? nothing : _items(x)[i])
count_if(pred, x) = Base.count(e -> _truthy(pred(e)), _items(x))
"(member item seq): the suffix of `seq` starting at `item`, or nil."
member(item, x) = (i = position(item, x); i === nothing ? nothing : _like(x, _items(x)[i:end]))

function some(pred, x, ys...)
    for t in zip(_items(x), (_items(y) for y in ys)...)
        r = pred(t...)
        _truthy(r) && return r
    end
    nothing
end
every(pred, x, ys...) = all(t -> _truthy(pred(t...)), zip(_items(x), (_items(y) for y in ys)...))
notany(pred, x, ys...) = !_truthy(some(pred, x, ys...))
notevery(pred, x, ys...) = !every(pred, x, ys...)

"""
(reduce f seq [:initial-value v] [:from-end t]). Without an initial value, an empty
sequence calls `(f)`.
"""
# A single keyword/value pair (the common case): branches that return the same type
# as foldl/foldr, without going through `init::Any`.
function reduce(f, x, k::Symbol, v)
    it = _items(x)
    if k === Symbol("initial-value")
        Base.isempty(it) ? v : foldl(f, it; init=v)
    elseif k === Symbol("from-end")
        Base.isempty(it) ? f() : _truthy(v) ? foldr(f, it) : foldl(f, it)
    else
        throw(ArgumentError("reduce: unknown keyword $k"))
    end
end

function reduce(f, x, kw...)
    isodd(Base.length(kw)) && throw(ArgumentError("reduce: keyword without value"))
    it = _items(x)
    init, has_init, from_end = nothing, false, false
    for i in 1:2:Base.length(kw)
        k, v = kw[i], kw[i+1]
        if k === Symbol("initial-value"); init, has_init = v, true
        elseif k === Symbol("from-end"); from_end = _truthy(v)
        else throw(ArgumentError("reduce: unknown keyword $k"))
        end
    end
    Base.isempty(it) && return has_init ? init : f()
    from_end && return has_init ? foldr(f, it; init) : foldr(f, it)
    has_init ? foldl(f, it; init) : foldl(f, it)
end

"""
(sort seq [pred] [:rev t] [:by f]): sorted copy (stable); without `pred`, uses `<`.
`:rev` reverses the order and `:by` sorts by the key `(f x)`.
"""
sort(x; rev=false, by=identity) =
    _like(x, Base.sort(_items(x); by, rev=_truthy(rev), alg=Base.Sort.MergeSort))
sort(x, pred; rev=false, by=identity) =
    _like(x, Base.sort(_items(x); by, rev=_truthy(rev), lt=(a, b) -> _truthy(pred(a, b)), alg=Base.Sort.MergeSort))
stable_sort(x, pred...; kw...) = sort(x, pred...; kw...)

identity(x) = x
constantly(x) = (args...) -> x
complement(f) = (args...) -> !_truthy(f(args...))
compose(fs...) = foldr((f, g) -> (args...) -> f(g(args...)), fs; init=identity)

# ---- predicates -------------------------------------------------------------

atom(x) = !(x isa AbstractArray || _islist(x))
listp(x) = _islist(x)
vectorp(x) = x isa AbstractVector
arrayp(x) = x isa AbstractArray
numberp(x) = x isa Number
integerp(x) = x isa Integer
rationalp(x) = x isa Union{Integer,Rational}
floatp(x) = x isa AbstractFloat
realp(x) = x isa Real
complexp(x) = x isa Complex
stringp(x) = x isa AbstractString
characterp(x) = x isa AbstractChar
symbolp(x) = x isa Symbol
functionp(x) = x isa Function
hash_table_p(x) = x isa AbstractDict
zerop(x) = x == 0
plusp(x) = x > 0
minusp(x) = x < 0
evenp(x) = iseven(x)
oddp(x) = isodd(x)

# ---- Clojure names ------------------------------------------------------------
# `x?` is read as the Julia name `x_p` (see kebab_to_snake).

inc(x) = x + one(x)
dec(x) = x - one(x)
nil_p(x) = x === nothing
some_p(x) = x !== nothing
zero_p(x) = x == 0
pos_p(x) = x > 0
neg_p(x) = x < 0
even_p(x) = iseven(x)
odd_p(x) = isodd(x)
empty_p(x) = null(x)
number_p(x) = x isa Number
string_p(x) = x isa AbstractString
keyword_p(x) = x isa Symbol
vector_p(x) = x isa AbstractVector
map_p(x) = x isa AbstractDict
fn_p(x) = x isa Function
contains_p(m, k) = m isa AbstractDict ? Base.haskey(m, k) : (m isa AbstractVector && k isa Integer && 1 <= k <= Base.length(m))
count(x) = length(x)

# Non-mutating (they return a copy); `push!`, `setf` and `delete!` mutate in place.
"(conj coll x ...): a copy of a vector with the elements at the end; of a Dict with the pairs/Pairs added; nil is empty."
conj(::Nothing, xs...) = Any[xs...]
conj(v::AbstractVector, xs...) = (w = Base.copy(v); Base.append!(w, xs); w)
conj(d::AbstractDict, ps...) = (e = Base.copy(d); for p in ps; e[p[1]] = p[2]; end; e)
"(assoc coll key val ...): a copy of a Dict (or a vector, at a Julia index) with the keys set."
assoc(::Nothing, k, v, kvs...) = assoc(Dict{Any,Any}(), k, v, kvs...)
function assoc(m::Union{AbstractDict,AbstractVector}, k, v, kvs...)
    Base.iseven(Base.length(kvs)) || throw(ArgumentError("assoc: key/value pairs expected"))
    c = Base.copy(m)
    c[k] = v
    for i in 1:2:Base.length(kvs)
        c[kvs[i]] = kvs[i+1]
    end
    c
end
"(assoc struct :field val ...): a copy of the struct with the fields set (the original is not changed)."
function assoc(x, k, v, kvs...)
    Base.iseven(Base.length(kvs)) || throw(ArgumentError("assoc: key/value pairs expected"))
    T = typeof(x)
    Base.isstructtype(T) && !Base.isabstracttype(T) ||
        throw(ArgumentError("assoc: not a Dict, vector or struct: $(_print_str(x))"))
    vals = Any[Base.getfield(x, i) for i in 1:Base.fieldcount(T)]
    names = Base.fieldnames(T)
    kv = (k, v, kvs...)
    for i in 1:2:Base.length(kv)
        f = _parent._record_field(T, kv[i])
        f === nothing && throw(ArgumentError("assoc: $(T) has no field $(_print_str(kv[i]))"))
        vals[Base.findfirst(==(f), names)] = kv[i+1]
    end
    T(vals...)
end
"(assoc! coll key val ...): sets the keys in place (Dict, vector or mutable struct) and returns coll."
assoc!(::Nothing, k, v, kvs...) = throw(ArgumentError("assoc!: nil cannot be changed in place (use assoc)"))
function assoc!(m::Union{AbstractDict,AbstractVector}, k, v, kvs...)
    Base.iseven(Base.length(kvs)) || throw(ArgumentError("assoc!: key/value pairs expected"))
    m[k] = v
    for i in 1:2:Base.length(kvs)
        m[kvs[i]] = kvs[i+1]
    end
    m
end
function assoc!(x, k, v, kvs...)
    Base.iseven(Base.length(kvs)) || throw(ArgumentError("assoc!: key/value pairs expected"))
    T = typeof(x)
    Base.ismutabletype(T) ||
        throw(ArgumentError("assoc!: $(T) is not a Dict, vector or mutable struct (use (setf a (assoc a ...)))"))
    kv = (k, v, kvs...)
    for i in 1:2:Base.length(kv)
        f = _parent._record_field(T, kv[i])
        f === nothing && throw(ArgumentError("assoc!: $(T) has no field $(_print_str(kv[i]))"))
        Base.setfield!(x, f, kv[i+1])
    end
    x
end
"(update coll key f args...): a copy of coll with the value at key replaced by (f old args...); old is nil if missing."
update(m, k, f, args...) = assoc(m, k, f(_parent._get(m, k), args...))
"(update! coll key f args...): like update, but changes coll in place and returns it."
update!(m, k, f, args...) = assoc!(m, k, f(_parent._get(m, k), args...))

# ---- nested paths: Dicts, vectors and structs, mixed -------------------------------------

_path(ks) = (p = collect(_items(ks)); Base.isempty(p) && throw(ArgumentError("empty key path")); p)

"(get-in coll [k ...] [default]): the value at the path of keys; default (nil) if any step is missing."
function get_in(m, ks, d=nothing)
    missing_step = Base.gensym(:missing)
    cur = m
    for k in _items(ks)
        cur = _parent._get(cur, k, missing_step)
        cur === missing_step && return d
    end
    cur
end

"(assoc-in coll [k ...] val): a copy with the value at the path replaced; every level on the path is copied and missing levels are Dicts."
function assoc_in(m, ks, v)
    p = _path(ks)
    Base.length(p) == 1 && return assoc(m, p[1], v)
    assoc(m, p[1], assoc_in(_parent._get(m, p[1]), p[2:end], v))
end

"(update-in coll [k ...] f args...): a copy with the value at the path replaced by (f old args...); old is nil if missing."
update_in(m, ks, f, args...) = assoc_in(m, ks, f(get_in(m, ks), args...))

"(assoc-in! coll [k ...] val): sets the value at the path in place. Dicts, vectors and mutable structs on the path are changed; nil and immutable structs are rebuilt and stored back in their parent."
function assoc_in!(m, ks, v)
    p = _path(ks)
    Base.length(p) == 1 && return assoc!(m, p[1], v)
    child = _parent._get(m, p[1])
    if Base.ismutabletype(typeof(child))
        assoc_in!(child, p[2:end], v)
    else
        assoc!(m, p[1], assoc_in(child, p[2:end], v))
    end
    m
end

"(update-in! coll [k ...] f args...): like update-in, but changes coll in place and returns it."
update_in!(m, ks, f, args...) = assoc_in!(m, ks, f(get_in(m, ks), args...))
"(dissoc dict key ...): a copy of the Dict without the keys."
dissoc(d::AbstractDict, ks...) = (e = Base.copy(d); for k in ks; Base.delete!(e, k); end; e)
dissoc(::Nothing, ks...) = nothing

# ---- numbers ----------------------------------------------------------------

@eval $(Symbol("1+"))(x) = x + one(x)
@eval $(Symbol("1-"))(x) = x - one(x)
ceiling(x, args...) = Base.ceil(x, args...)
truncate(x, args...) = Base.trunc(x, args...)
signum(x) = sign(x)
"(random n): integer in [0, n) if `n` is an integer, real in [0, n) if it is a float."
random(n::Integer) = rand(0:n-1)
random(x::AbstractFloat) = x * rand(typeof(x))

# ---- arrays -----------------------------------------------------------------

"""
(make-array dims [:initial-element x] [:element-type T]): `:element-type` is honored
with and without `:initial-element` (the initial element is converted to T).
Without `:initial-element`: zeros of T for numeric T (Float64 by default), an
uninitialized array for any other T. With `:initial-element` and no `:element-type`,
the element type is `typeof(x)`.
"""
function make_array(dims, kw...)
    isodd(Base.length(kw)) && throw(ArgumentError("make-array: keyword without value"))
    init, has_init, T, has_T = nothing, false, Float64, false
    for i in 1:2:Base.length(kw)
        k, v = kw[i], kw[i+1]
        if k === Symbol("initial-element"); init, has_init = v, true
        elseif k === Symbol("element-type"); T, has_T = v, true
        else throw(ArgumentError("make-array: unknown keyword $k"))
        end
    end
    d = dims isa Integer ? (dims,) : Tuple(dims)
    if has_init
        has_T ? fill!(Array{T}(undef, d...), convert(T, init)) : fill(init, d...)
    else
        T <: Number ? zeros(T, d...) : Array{T}(undef, d...)
    end
end

array_dimensions(a) = collect(size(a))
array_dimension(a, i::Integer) = size(a, i)
array_rank(a) = ndims(a)
array_total_size(a) = Base.length(a)
vector_push_extend(x, v) = (push!(v, x); v)

"(iota n [start step]): n numbers starting at `start` (0) with step `step` (1)."
iota(n::Integer, start=0, step=1) = collect(start .+ step .* (0:n-1))
"(linspace a b n): n equally spaced points from a to b, inclusive."
linspace(a, b, n::Integer) = collect(range(float(a), float(b), length=n))
"(eye n): n×n identity matrix (Float64)."
eye(n::Integer) = Matrix{Float64}(I, n, n)

# ---- hash tables ------------------------------------------------------------

hash_table_count(h) = Base.length(h)
remhash(k, h) = (r = haskey(h, k); delete!(h, k); r)
clrhash(h) = (empty!(h); h)
maphash(f, h) = (for (k, v) in h; f(k, v); end; nothing)
hash_table_keys(h) = collect(keys(h))
hash_table_values(h) = collect(values(h))

# ---- output ------------------------------------------------------------------

# ~a of a condition is its message (showerror), not its constructor form
_princ_str(x) = x isa Union{AbstractString,Char} ? x : x isa Exception ? sprint(showerror, x) : _print_str(x)

"(princ x): human-readable form (strings and chars without quotes). Returns x."
princ(x) = (print(_princ_str(x)); x)
"(prin1 x): reader-readable form. Returns x."
prin1(x) = (print(_print_str(x)); x)
terpri() = (println(); nothing)
"(write-line s [stream]): s followed by a newline, on stdout or `stream`. Returns s."
write_line(s, io::IO=stdout) = (println(io, s); s)
"(read-line [stream]): next line without the newline; nil at the end of the stream."
read_line(io::IO=stdin) = eof(io) ? nothing : readline(io)
"(read-file path): the contents of the file as a String."
read_file(path) = read(string(path), String)
"(write-file path text): writes text to the file (replacing it). Returns text."
write_file(path, text) = (write(string(path), text); text)
"(read-lines path): the lines of the file, as a Vector{String}."
read_lines(path) = readlines(string(path))
pr_str(x) = _print_str(x)

"""
(format dest control args...): ~a (princ), ~s (prin1), ~d, ~f, ~% e ~~.
`dest` t writes to standard output and returns nil; nil returns the string.
"""
function format(dest, ctl::AbstractString, args...)
    io = IOBuffer()
    cs = collect(ctl)
    i, k = 1, 1
    while i <= Base.length(cs)
        c = cs[i]
        if c != '~'
            print(io, c); i += 1; continue
        end
        i < Base.length(cs) || throw(ArgumentError("format: ~ at the end of the control string"))
        d = lowercase(cs[i+1]); i += 2
        if d == '%'; println(io)
        elseif d == '~'; print(io, '~')
        elseif d in ('a', 's', 'd', 'f')
            k <= Base.length(args) || throw(ArgumentError("format: too few arguments"))
            a = args[k]; k += 1
            if d == 'a'; print(io, _princ_str(a))
            elseif d == 's'; print(io, _print_str(a))
            elseif d == 'd'; print(io, a)
            else print(io, a isa AbstractFloat ? a : float(a))
            end
        else
            throw(ArgumentError("format: unknown directive ~$(cs[i-1])"))
        end
    end
    k <= Base.length(args) && throw(ArgumentError("format: too many arguments"))
    s = String(take!(io))
    dest === nothing && return s
    print(dest === true ? stdout : dest, s)
    nothing
end

# ---- restarts (the condition system is in conditions.jl) -------------------------

"(invoke-restart name-or-restart args...): unwinds to the restart-case that established it."
invoke_restart(r, args...) = _parent._invoke_restart(r, args...)
"(compute-restarts [condition]): the active restarts, innermost first."
compute_restarts(c=nothing) = _parent._compute_restarts(c)
"(find-restart name [condition]): the innermost active restart with that name, or nil."
find_restart(name, c=nothing) = _parent._find_restart(name, c)
"(restart-name restart): its name as a symbol."
restart_name(r) = Symbol(replace(String(r.name), "_" => "-"))

# ---- names visible in the environments -------------------------------------------

# From LinearAlgebra/Statistics, used as they are in the Lisp.
const REEXPORTS = Symbol[:dot, :cross, :norm, :det, :inv, :tr, :diag, :diagm, :kron,
    :eigvals, :eigen, :svd, :qr, :lu, :mean, :median, :std, :var, :cor, :cov]

# Constants of the core, as Lia names: `im` and `-im` are the imaginary unit and its
# negative, as ComplexF64 (Julia's own `im` is a Complex{Bool}).
const im = ComplexF64(0, 1)
const var"-im" = ComplexF64(0, -1)
const CONSTANTS = Symbol[:im, Symbol("-im")]

# Functions of this module (names without `_`) plus the re-exported ones.
function core_names()
    own = [n for n in names(@__MODULE__; all=true)
           if !startswith(String(n), r"[_#]") && isdefined(@__MODULE__, n) &&
              getfield(@__MODULE__, n) isa Function &&
              n !== :eval && n !== :include && n !== :core_names]
    unique!(vcat(own, REEXPORTS))
end

end # module Prelude
