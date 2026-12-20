# Performance benchmark: Julia × Lia

`bench/perf_bench.jl` measures where Lia stands against plain Julia. Each case runs in three versions:

- **J**: plain, typed Julia.
- **L-id**: idiomatic Common Lisp style Lia (no `declare`, untyped arguments, `Vector{Any}`).
- **L-opt**: optimized Lia (`declare`d types, typed vectors, typed accumulator).

The Lia sources are in `bench/perf/` (`ponto.lisp`, `numerico.lisp`).

## Running

```
julia --project=. bench/perf_bench.jl [N] [REPS] [--gate]
```

| Setting | Default | Meaning |
|---|---|---|
| `N` (or `PERF_N`) | 5000000 | size of the point and loop cases |
| `REPS` (or `PERF_REPS`) | 5 | repetitions; the minimum is reported |
| `PERF_FIB` | 30 | argument of `fib` |
| `PERF_MM` | 200 | matrix dimension of `matmul` |
| `--gate` (or `PERF_GATE=1`) | off | exit with status 1 if any case is over its target |
| `PERF_TARGET_OPT` | 1.2 | largest accepted `L-opt/J` |
| `PERF_TARGET_ID` | 3.0 | largest accepted `L-id/J` |

For a quick check: `PERF_FIB=22 PERF_MM=40 julia --project=. bench/perf_bench.jl 200000 2`.

## Parity gate

The last column of the table, `target`, is `ok` when `L-opt/J` is at most `PERF_TARGET_OPT` and `L-id/J` is at most `PERF_TARGET_ID`. Otherwise it names the versions that are over (`over: L-id, L-opt`). After the table the program prints how many cases are over target and which.

Without `--gate` the exit status is 0 whatever the table says. With `--gate` it is 1 when any case is over target, so the same command works as a check in a script:

```
julia --project=. bench/perf_bench.jl --gate || echo "over target"
```

The ratios of a short run (small `N`, few repetitions) are noisy. Use the defaults for a gate that decides anything.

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
| ponto-Int | construir | 16.2 ms / 3 | 351.0 ms / 15.0M | 17.1 ms / 7 | 21.63x | 1.05x |
| ponto-Int | somar | 2.8 ms / 1 | 129.3 ms / 5.0M | 4.8 ms / 4 | 46.25x | 1.7x |
| ponto-Float64 | construir | 17.1 ms / 3 | 341.5 ms / 15.0M | 18.2 ms / 7 | 19.93x | 1.06x |
| ponto-Float64 | somar | 3.5 ms / 1 | 128.2 ms / 5.0M | 5.5 ms / 4 | 37.1x | 1.59x |
| despacho-2args | construir | 15.0 ms / 3 | 307.8 ms / 10.0M | 17.1 ms / 7 | 20.52x | 1.14x |
| despacho-2args | somar | 3.2 ms / 1 | 128.5 ms / 7.5M | 5.8 ms / 4 | 40.36x | 1.83x |
| hash-table | construir | 269.7 ms / 71 | 695.6 ms / 21.0M | 342.5 ms / 10.0M | 2.58x | 1.27x |
| hash-table | somar | 136.3 ms / 1 | 381.9 ms / 5.0M | 140.9 ms / 4 | 2.8x | 1.03x |
| strings | construir | 985.4 ms / 30.0M | 2.8 s / 60.0M | 2.45 s / 60.0M | 2.84x | 2.49x |
| strings | somar | 41.2 ms / 1 | 287.6 ms / 15.0M | 193.8 ms / 10.0M | 6.99x | 4.71x |
| laco-dotimes | N=5000000 | 2.5 ms / 0 | 4.2 ms / 4 | 4.2 ms / 4 | 1.65x | 1.65x |
| laco-loop | N=5000000 | 2.6 ms / 0 | 3.5 ms / 4 | 4.3 ms / 4 | 1.37x | 1.67x |
| coleta-loop | N=5000000 | 11.5 ms / 3 | 13.4 ms / 5 | 3.6 ms / 5 | 1.17x | 0.31x |
| fib | n=30 | 3.6 ms / 0 | 3.2 ms / 2 | 3.3 ms / 2 | 0.9x | 0.92x |
| soma-aref | N=5000000 | 2.6 ms / 0 | 56.3 ms / 5.0M | 3.2 ms / 2 | 21.53x | 1.21x |
| matmul | n=200 | 3.8 ms / 3 | 9.3 ms / 40.0k | 8.3 ms / 7 | 2.42x | 2.17x |

Against the targets (L-opt ≤ 1.2, L-id ≤ 3):

- **Summing over a `Vector{Any}`** (`somar` and `soma-aref` in L-id) is 20x to 46x: every element is boxed and every field access is dynamic.
- **`somar` in L-opt** (`ponto`, `despacho`) is 1.6x to 1.8x, with 4 allocations.
- **`strings`** is 2.5x to 4.7x in L-opt, and Julia itself allocates 30M times building them.
- **`hash-table`** building is 1.27x (L-opt) and 2.6x (L-id).
- **`laco-*`** and **`matmul`** sit at 1.4x to 2.4x in both versions.
- Building structs in L-opt (`ponto`, `despacho`), `coleta-loop`, `fib` and `soma-aref` are within the target.

### Typed vectors from `julia-type`

`(setq VPf (julia-type (vector pf)))` makes `VPf` a non-constant global, so `(VPf Base:undef n)` has type `Any` to the compiler and every `(setf (aref v i) ...)` allocates. Declare the vector right after creating it:

```lisp
(let ((v (VPf Base:undef n)))
  (declare (type (vector pf) v))
  ...)
```

With 2M elements this takes the build from 68 ms and 4.0M allocations to 8 ms and 4 allocations. `(the (vector pf) ...)` does not give the same result.
