# Benchmark: Julia x Lia performance parity. Each case in 3 versions:
#   J    plain typed Julia
#   L-id idiomatic Common Lisp style Lia (no declare, Vector{Any}, struct :type real)
#   L-opt optimized Lia (declare, typed vector, struct :type T, T accumulator)
#   L-id+narrow  L-id with (narrow v) applied to the Vector{Any}: informational, not gated
# Usage: julia --project=. bench/perf_bench.jl [N=5000000] [REPS=5] [--gate]
#   (or the env vars PERF_N, PERF_REPS, PERF_GATE=1; targets: PERF_TARGET_OPT, PERF_TARGET_ID)
#   --gate exits with status 1 if any case is over its target.
#
# Measurement policy: minimum over REPS repetitions after a warm-up call; every result is
# stored in a global sink (Julia deletes loops whose result is unused) and the sum result
# is checked against the Julia one. Time and allocation count come from @timed, so each
# repetition includes GC. Lia functions are called via invokelatest from the Lia module.
using Lia

# Positional arguments are N and REPS; `--gate` is a flag.
const POS  = filter(a -> !startswith(a, "--"), ARGS)
const GATE = "--gate" in ARGS || get(ENV, "PERF_GATE", "") == "1"
const N    = parse(Int, get(ENV, "PERF_N",    length(POS) >= 1 ? POS[1] : "5000000"))
const REPS = parse(Int, get(ENV, "PERF_REPS", length(POS) >= 2 ? POS[2] : "5"))
const FIB  = parse(Int, get(ENV, "PERF_FIB",  "30"))    # fib argument
const MM   = parse(Int, get(ENV, "PERF_MM",   "200"))   # matmul dimension
const TARGET_OPT = parse(Float64, get(ENV, "PERF_TARGET_OPT", "1.2"))   # max L-opt/J
const TARGET_ID  = parse(Float64, get(ENV, "PERF_TARGET_ID",  "3.0"))   # max L-id/J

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

laco_j(n::Int) = (s = 0; for i in 0:n-1; s += (i % 7) * 2; end; s)
fib_j(n::Int) = n < 2 ? n : fib_j(n - 1) + fib_j(n - 2)
coleta_j(n::Int) = [(i % 7) * 2 for i in 0:n-1]
function soma_aref_j(v::Vector{Float64})
    s = 0.0
    for i in 1:length(v); s += v[i]; end
    s
end
function matmul_j(a::Matrix{Float64}, b::Matrix{Float64}, n::Int)
    c = zeros(n, n)
    for i in 1:n, j in 1:n
        s = 0.0
        for k in 1:n; s += a[i, k] * b[k, j]; end
        c[i, j] = s
    end
    c
end

# ---- Lia versions -----------------------------------------------------------
env = Lia.new_env()
for f in ("ponto", "despacho", "hash", "strings", "numerico")
    Lia.eval_string(read(joinpath(@__DIR__, "perf", f * ".lisp"), String), env)
end
lia(name) = (args...) -> Base.invokelatest(getfield(env.mod, Symbol(name)), args...)

# case name => (Julia build, Julia sum, Lia name stem)
cases = ["ponto-Int" => (n -> build_j(Int, n), soma_j, "ponto_int"),
         "ponto-Float64" => (n -> build_j(Float64, n), soma_j, "ponto_float64"),
         "despacho-2args" => (build_despacho_j, soma_despacho_j, "despacho"),
         "hash-table" => (build_hash_j, soma_hash_j, "hash"),
         "strings" => (build_strings_j, soma_strings_j, "strings")]

rows = []  # (case, op, J, L-id, L-opt, L-id+narrow) as (time, allocs); the last is `nothing` when not measured
narrow = getfield(env.mod, :narrow)   # Lia's (narrow x): types a Vector{Any} or Dict{Any,Any}
for (name, (bj, sj, stem)) in cases
    # construir of L-id+narrow includes the narrow call; somar runs on the already narrowed vector
    build = Dict("J" => () -> bj(N),
                 "L-id" => () -> lia("build_$(stem)_id")(N),
                 "L-opt" => () -> lia("build_$(stem)_opt")(N),
                 "L-id+narrow" => () -> narrow(lia("build_$(stem)_id")(N)))
    vecs = Dict(k => f() for (k, f) in build)
    sums = Dict("J" => () -> sj(vecs["J"]),
                "L-id" => () -> lia("soma_$(stem)_id")(vecs["L-id"]),
                "L-opt" => () -> lia("soma_$(stem)_opt")(vecs["L-opt"]),
                "L-id+narrow" => () -> lia("soma_$(stem)_id")(vecs["L-id+narrow"]))
    ref = sums["J"]()
    for (k, f) in sums
        f() == ref || error("$name soma $k: result $(f()) differs from Julia's $ref")
    end
    for (op, fs) in (("construir", build), ("somar", sums))
        push!(rows, (name, op, measure(fs["J"]), measure(fs["L-id"]), measure(fs["L-opt"]), measure(fs["L-id+narrow"])))
    end
    vecs = nothing; GC.gc()
end

# ---- numeric cases: (name, op, J thunk, L-id thunk, L-opt thunk[, L-id+narrow thunk]); results checked against J
same(a, b) = a == b || (a isa AbstractArray && b isa AbstractArray && a ≈ b)
function numeric_case!(name, op, j, lid, lopt, lnar=nothing)
    ref = j()
    for (k, f) in ("L-id" => lid, "L-opt" => lopt, "L-id+narrow" => lnar)
        f === nothing && continue
        r = f()
        same(r, ref) || error("$name $k: result differs from Julia's")
    end
    push!(rows, (name, op, measure(j), measure(lid), measure(lopt), lnar === nothing ? nothing : measure(lnar)))
end

for k in ("dotimes", "loop")
    numeric_case!("laco-$k", "N=$N", () -> laco_j(N),
                  () -> lia("laco_$(k)_id")(N), () -> lia("laco_$(k)_opt")(N))
end
numeric_case!("coleta-loop", "N=$N", () -> coleta_j(N),
              () -> lia("coleta_loop_id")(N), () -> lia("coleta_loop_opt")(N))
numeric_case!("fib", "n=$FIB", () -> fib_j(FIB), () -> lia("fib_id")(FIB), () -> lia("fib_opt")(FIB))

let v = rand(N)
    vany = Vector{Any}(v)
    vnar = narrow(vany)
    numeric_case!("soma-aref", "N=$N", () -> soma_aref_j(v),
                  () -> lia("soma_aref_id")(vany), () -> lia("soma_aref_opt")(v),
                  () -> lia("soma_aref_id")(vnar))
end
let a = rand(MM, MM), b = rand(MM, MM)
    numeric_case!("matmul", "n=$MM", () -> matmul_j(a, b, MM),
                  () -> lia("matmul_id")(a, b, MM), () -> lia("matmul_opt")(a, b, MM))
end

# ---- table ------------------------------------------------------------------
fmt_t(t) = t >= 1 ? string(round(t; digits=2), " s") : string(round(t * 1e3; digits=1), " ms")
fmt_a(a) = a >= 1e6 ? string(round(a / 1e6; digits=1), "M") : a >= 1e3 ? string(round(a / 1e3; digits=1), "k") : string(a)
cell(m) = m === nothing ? "-" : string(fmt_t(m.time), " / ", fmt_a(m.allocs))
ratio(a, j) = a === nothing ? "-" : string(round(a.time / j.time; digits=2), "x")

println("N = $N (ponto/despacho/hash/strings/laco/soma-aref), fib $FIB, matmul $MM; min of $REPS reps; cells: time / allocations; ratio = Lia time / Julia time")
println("targets: L-opt/J <= $TARGET_OPT, L-id/J <= $TARGET_ID")

# A Lia version is over target when its time exceeds the target times Julia's time.
over_opt(lo, j) = lo.time / j.time > TARGET_OPT
over_id(li, j) = li.time / j.time > TARGET_ID
function status(li, lo, j)
    bad = String[]
    over_id(li, j) && push!(bad, "L-id")
    over_opt(lo, j) && push!(bad, "L-opt")
    isempty(bad) ? "ok" : "over: " * join(bad, ", ")
end

header = ["case", "op", "J", "L-id", "L-opt", "L-id+narrow", "L-id/J", "L-opt/J", "L-id+narrow/J", "target"]
table = [[c, op, cell(j), cell(li), cell(lo), cell(ln), ratio(li, j), ratio(lo, j), ratio(ln, j), status(li, lo, j)]
         for (c, op, j, li, lo, ln) in rows]
widths = [maximum(length, getindex.(vcat([header], table), i)) for i in 1:length(header)]
for r in vcat([header], table)
    println(join((rpad(s, w) for (s, w) in zip(r, widths)), "  "))
end

# L-id+narrow is informational: only L-id and L-opt count for the gate.
failing = [(c, op) for (c, op, j, li, lo, ln) in rows if over_id(li, j) || over_opt(lo, j)]
println()
if isempty(failing)
    println("all $(length(rows)) cases are within the targets")
else
    println("$(length(failing)) of $(length(rows)) cases are over the targets: ", join((string(c, " ", op) for (c, op) in failing), "; "))
end
GATE && !isempty(failing) && exit(1)
