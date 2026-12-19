# Benchmark: Julia x Lia performance parity. Each case in 3 versions:
#   J    plain typed Julia
#   L-id idiomatic Common Lisp style Lia (no declare, Vector{Any}, struct :type real)
#   L-opt optimized Lia (declare, typed vector, struct :type T, T accumulator)
# Usage: julia --project=. bench/perf_bench.jl [N=5000000] [REPS=5]
#   (or the env vars PERF_N, PERF_REPS)
#
# Measurement policy: minimum over REPS repetitions after a warm-up call; every result is
# stored in a global sink (Julia deletes loops whose result is unused) and the sum result
# is checked against the Julia one. Time and allocation count come from @timed, so each
# repetition includes GC. Lia functions are called via invokelatest from the Lia module.
using Lia

const N    = parse(Int, get(ENV, "PERF_N",    length(ARGS) >= 1 ? ARGS[1] : "5000000"))
const REPS = parse(Int, get(ENV, "PERF_REPS", length(ARGS) >= 2 ? ARGS[2] : "5"))

SINK = nothing

"Minimum time (s) and allocations over REPS runs of f(); the result goes to SINK."
function measure(f)
    global SINK = f()                 # warm-up (compiles, caches)
    best = (time=Inf, allocs=0)
    for _ in 1:REPS
        t = @timed(f())
        global SINK = t.value
        t.time < best.time && (best = (time=t.time, allocs=Base.gc_alloc_count(t.gcstats)))
    end
    best
end

# ---- J versions -------------------------------------------------------------
struct Pt{T}; x::T; y::T; end
function build_j(::Type{T}, n::Int) where T
    v = Vector{Pt{T}}(undef, n)
    for i in 1:n; v[i] = Pt{T}(T(i - 1), T(2)); end
    v
end
function soma_j(v::Vector{Pt{T}}) where T
    a = zero(T)
    for p in v; a += p.x + p.y; end
    a
end

struct DA; v::Int; end
struct DB; v::Int; end
comb(a::DA, b::DA) = a.v + b.v
comb(a::DA, b::DB) = a.v - b.v
comb(a::DB, b::DA) = 2 * a.v
comb(a::DB, b::DB) = 1
function build_despacho_j(n::Int)
    v = Vector{Union{DA,DB}}(undef, n)
    for i in 1:n; v[i] = iseven(i - 1) ? DA(i - 1) : DB(i - 1); end
    v
end
function soma_despacho_j(v)
    a = 0
    for i in 1:length(v)-1; a += comb(v[i], v[i+1]); end
    a
end

function build_hash_j(n::Int)
    h = Dict{Int,Int}()
    for i in 1:n; h[i] = 2i; end
    h
end
function soma_hash_j(h)
    a = 0
    for i in 1:length(h); a += get(h, i, 0); end
    a
end

function build_strings_j(n::Int)
    v = Vector{String}(undef, n)
    for i in 1:n; v[i] = string("item-", i - 1, "-x"); end
    v
end
function soma_strings_j(v)
    a = 0
    for s in v; a += length(s); end
    a
end

# ---- Lia versions -----------------------------------------------------------
env = Lia.new_env()
for f in ("ponto", "despacho", "hash", "strings")
    Lia.eval_string(read(joinpath(@__DIR__, "perf", f * ".lisp"), String), env)
end
lia(name) = (args...) -> Base.invokelatest(getfield(env.mod, Symbol(name)), args...)

# case name => (Julia build, Julia sum, Lia name stem)
cases = ["ponto-Int" => (n -> build_j(Int, n), soma_j, "ponto_int"),
         "ponto-Float64" => (n -> build_j(Float64, n), soma_j, "ponto_float64"),
         "despacho-2args" => (build_despacho_j, soma_despacho_j, "despacho"),
         "hash-table" => (build_hash_j, soma_hash_j, "hash"),
         "strings" => (build_strings_j, soma_strings_j, "strings")]

rows = []  # (case, op, J, L-id, L-opt) as (time, allocs)
for (name, (bj, sj, stem)) in cases
    build = Dict("J" => () -> bj(N),
                 "L-id" => () -> lia("build_$(stem)_id")(N),
                 "L-opt" => () -> lia("build_$(stem)_opt")(N))
    vecs = Dict(k => f() for (k, f) in build)
    sums = Dict("J" => () -> sj(vecs["J"]),
                "L-id" => () -> lia("soma_$(stem)_id")(vecs["L-id"]),
                "L-opt" => () -> lia("soma_$(stem)_opt")(vecs["L-opt"]))
    ref = sums["J"]()
    for (k, f) in sums
        f() == ref || error("$name soma $k: result $(f()) differs from Julia's $ref")
    end
    for (op, fs) in (("construir", build), ("somar", sums))
        push!(rows, (name, op, measure(fs["J"]), measure(fs["L-id"]), measure(fs["L-opt"])))
    end
    vecs = nothing; GC.gc()
end

# ---- table ------------------------------------------------------------------
fmt_t(t) = t >= 1 ? string(round(t; digits=2), " s") : string(round(t * 1e3; digits=1), " ms")
fmt_a(a) = a >= 1e6 ? string(round(a / 1e6; digits=1), "M") : a >= 1e3 ? string(round(a / 1e3; digits=1), "k") : string(a)
cell(m) = string(fmt_t(m.time), " / ", fmt_a(m.allocs))
ratio(a, j) = string(round(a.time / j.time; digits=2), "x")

println("N = $N elements, min of $REPS reps; cells: time / allocations; ratio = Lia time / Julia time")
header = ["case", "op", "J", "L-id", "L-opt", "L-id/J", "L-opt/J"]
table = [[c, op, cell(j), cell(li), cell(lo), ratio(li, j), ratio(lo, j)] for (c, op, j, li, lo) in rows]
widths = [maximum(length, getindex.(vcat([header], table), i)) for i in 1:length(header)]
for r in vcat([header], table)
    println(join((rpad(s, w) for (s, w) in zip(r, widths)), "  "))
end
