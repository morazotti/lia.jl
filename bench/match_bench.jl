# match vs the same conditional written by hand: the macro expands into let + if/elseif, so
# the two must cost the same. Run: julia --project bench/match_bench.jl
using Lia

# best of 7 runs, in ms (no external dependency)
const SINK = Ref(0)   # the result is used, so the compiler cannot drop the loop
best(f) = minimum([(t0 = time_ns(); SINK[] += f(); (time_ns() - t0) / 1e6) for _ in 1:7])
const XS = rand(0:9, 1_000_000)   # random inputs, so the compiler cannot fold the loop
const YS = rand(0:6, 1_000_000)
sum1(f) = (s = 0; for x in XS; s += f(x); end; s)
sum2(f) = (s = 0; for i in eachindex(XS); s += f(XS[i], YS[i]); end; s)

env = new_env()
ev(s) = eval_string(s, env)

ev("""
(defn kind-match [n]
  (match n
    0 1
    (or 1 2 3) 2
    7 3
    x (if (< x 0) 4 5)))
(defn kind-cond [n]
  (let [g n]
    (cond (= g 0) 1
          (or (= g 1) (= g 2) (= g 3)) 2
          (= g 7) 3
          :else (let [x g] (if (< x 0) 4 5)))))
(defn pair-match [a b]
  (match [a b]
    [0 _] 1
    [_ 0] 2
    [x y] (+ x y)))
(defn pair-cond [a b]
  (let [g1 a g2 b]
    (cond (= g1 0) 1
          (= g2 0) 2
          :else (let [x g1 y g2] (+ x y)))))
""")

kind_match, kind_cond = ev("kind_match"), ev("kind_cond")
pair_match, pair_cond = ev("pair_match"), ev("pair_cond")
@assert all(kind_match(i) == kind_cond(i) for i in -3:12)
@assert all(pair_match(a, b) == pair_cond(a, b) for a in 0:3, b in 0:3)

function report(name, sumf, f)
    sumf(f)   # compile
    println(rpad(name, 14), round(best(() -> sumf(f)); digits=2), " ms / 1M calls")
end
report("match 1 arg", sum1, kind_match)
report("cond  1 arg", sum1, kind_cond)
report("match 2 args", sum2, pair_match)
report("cond  2 args", sum2, pair_cond)
