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
| `despacho-2args` | `defmethod` on two struct arguments (2×2 methods); build a mixed vector, then sum `comb` over adjacent pairs |
| `hash-table` | fill a table with `N` integer keys, then look every key up |
| `strings` | build `N` strings `item-i-x`, then sum their lengths |
| `laco-dotimes`, `laco-loop` | counting loop over `N` summing `2*(i mod 7)`, with `dotimes` and with `loop` |
| `coleta-loop` | `loop ... collect` of `2*(i mod 7)` over `N` |
| `fib` | doubly recursive Fibonacci of `PERF_FIB` |
| `soma-aref` | sum of a `Vector{Float64}` of `N` elements with `aref` |
| `matmul` | product of two `PERF_MM`×`PERF_MM` matrices |

## Reading the table

The program prints one row per case and operation, with time / allocations for J, L-id and L-opt, and the ratios `L-id/J` and `L-opt/J` (Lia time over Julia time; 1.0 is parity).

Each time is the minimum over `REPS` runs after a warm-up call, including GC. Every result is kept, so Julia cannot delete an unused loop. The `sum`, loop, `fib`, `soma-aref` and `matmul` results of the Lia versions are compared with Julia's, and the run fails with an error if any differ.

## Baseline

First full round (`N = 5000000`, `fib 30`, `matmul 200`, minimum of 5 repetitions). Cells are time / allocations.

| case | op | J | L-id | L-opt | L-id/J | L-opt/J |
|---|---|---|---|---|---|---|
| ponto-Int | construir | 17.7 ms / 3 | 414.6 ms / 15.0M | 122.7 ms / 10.0M | 23.39x | 6.92x |
| ponto-Int | somar | 3.0 ms / 1 | 131.6 ms / 5.0M | 5.1 ms / 4 | 43.73x | 1.69x |
| ponto-Float64 | construir | 17.7 ms / 3 | 342.1 ms / 15.0M | 110.8 ms / 10.0M | 19.28x | 6.24x |
| ponto-Float64 | somar | 4.0 ms / 1 | 119.9 ms / 5.0M | 5.6 ms / 4 | 30.07x | 1.39x |
| despacho-2args | construir | 14.9 ms / 3 | 306.6 ms / 10.0M | 104.0 ms / 10.0M | 20.53x | 6.97x |
| despacho-2args | somar | 3.1 ms / 1 | 128.5 ms / 7.5M | 5.8 ms / 4 | 40.83x | 1.84x |
| hash-table | construir | 243.2 ms / 71 | 698.4 ms / 21.0M | 418.3 ms / 10.0M | 2.87x | 1.72x |
| hash-table | somar | 135.2 ms / 1 | 411.0 ms / 5.0M | 160.7 ms / 4 | 3.04x | 1.19x |
| strings | construir | 1.08 s / 30.0M | 2.82 s / 60.0M | 2.55 s / 60.0M | 2.61x | 2.35x |
| strings | somar | 42.0 ms / 1 | 320.4 ms / 15.0M | 202.0 ms / 10.0M | 7.62x | 4.81x |
| laco-dotimes | N=5000000 | 2.5 ms / 0 | 4.3 ms / 4 | 4.2 ms / 4 | 1.68x | 1.66x |
| laco-loop | N=5000000 | 2.5 ms / 0 | 3.6 ms / 4 | 4.3 ms / 4 | 1.42x | 1.68x |
| coleta-loop | N=5000000 | 10.9 ms / 3 | 11.9 ms / 5 | 11.2 ms / 5 | 1.09x | 1.03x |
| fib | n=30 | 4.0 ms / 0 | 3.5 ms / 2 | 3.2 ms / 2 | 0.88x | 0.79x |
| soma-aref | N=5000000 | 2.6 ms / 0 | 54.7 ms / 5.0M | 3.1 ms / 2 | 21.45x | 1.2x |
| matmul | n=200 | 3.9 ms / 3 | 9.2 ms / 40.0k | 9.0 ms / 7 | 2.37x | 2.34x |

Against the targets (L-opt ≤ 1.2, L-id ≤ 3):

- **Building structs** (`ponto`, `despacho`) is 6x to 7x in L-opt, with 10M allocations against 3 in Julia.
- **Summing over a `Vector{Any}`** (`somar` and `soma-aref` in L-id) is 20x to 44x: every element is boxed and every field access is dynamic.
- **`strings`** is 2.4x to 4.8x in L-opt, and Julia itself allocates 30M times building them.
- **`hash-table`** building is 1.7x (L-opt) and 2.9x (L-id).
- **`laco-*`** and **`matmul`** sit at 1.4x to 2.3x in both versions.
- `coleta-loop`, `fib` and the L-opt sums are at or near parity.
