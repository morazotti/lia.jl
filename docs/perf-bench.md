# Performance benchmark: Julia × Lia

`bench/perf_bench.jl` measures where Lia stands against plain Julia. Each case runs in three versions:

- **J**: plain, typed Julia.
- **L-id**: idiomatic Common Lisp style Lia (no `declare`, untyped arguments, `Vector{Any}`).
- **L-opt**: optimized Lia (`declare`d types, typed vectors, typed accumulator).

The Lia sources are in `bench/perf/` (`ponto.lisp`, `numerico.lisp`).

## Running

```
julia --project=. bench/perf_bench.jl [N] [REPS]
```

| Setting | Default | Meaning |
|---|---|---|
| `N` (or `PERF_N`) | 5000000 | size of the point and loop cases |
| `REPS` (or `PERF_REPS`) | 5 | repetitions; the minimum is reported |
| `PERF_FIB` | 30 | argument of `fib` |
| `PERF_MM` | 200 | matrix dimension of `matmul` |

For a quick check: `PERF_FIB=22 PERF_MM=40 julia --project=. bench/perf_bench.jl 200000 2`.

## Cases

| Case | What it does |
|---|---|
| `ponto-Int`, `ponto-Float64` | build `N` structs with `x`/`y` fields, then sum them |
| `laco-dotimes`, `laco-loop` | counting loop over `N` summing `2*(i mod 7)`, with `dotimes` and with `loop` |
| `fib` | doubly recursive Fibonacci of `PERF_FIB` |
| `soma-aref` | sum of a `Vector{Float64}` of `N` elements with `aref` |
| `matmul` | product of two `PERF_MM`×`PERF_MM` matrices |

## Reading the table

The program prints one row per case and operation, with time / allocations for J, L-id and L-opt, and the ratios `L-id/J` and `L-opt/J` (Lia time over Julia time; 1.0 is parity).

Each time is the minimum over `REPS` runs after a warm-up call, including GC. Every result is kept, so Julia cannot delete an unused loop. The `sum`, loop, `fib`, `soma-aref` and `matmul` results of the Lia versions are compared with Julia's, and the run fails with an error if any differ.
