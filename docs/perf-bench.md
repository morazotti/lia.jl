# Performance benchmark: Julia × Lia

`bench/perf_bench.jl` measures where Lia stands against plain Julia. Each case runs in three versions, and the cases with a `Vector{Any}` in a fourth:

- **J**: plain, typed Julia.
- **L-id**: idiomatic Common Lisp style Lia (no `declare`, untyped arguments, `Vector{Any}`).
- **L-opt**: optimized Lia (`declare`d types, typed vectors, typed accumulator).
- **L-id+narrow**: the L-id code with `(narrow v)` applied to its `Vector{Any}`, the idiom that takes L-id towards L-opt without writing declarations. It is measured for the cases that have such a vector.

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

The program prints one row per case and operation, with time / allocations for J, L-id, L-opt and L-id+narrow, and the ratios `L-id/J`, `L-opt/J` and `L-id+narrow/J` (Lia time over Julia time; 1.0 is parity). A `-` means the version does not exist for that case.

`L-id+narrow` is the L-id code run on a vector that `(narrow v)` has typed (see [core.md](core.md)). In `construir` the time includes the `narrow` call; in `somar` the vector is already narrowed. The column is informational: the `target` column and `--gate` look only at L-id and L-opt. It exists for the cases whose L-id builds a `Vector{Any}` (`ponto`, `despacho`, `hash-table`, `strings`, `soma-aref`).

Each time is the minimum over `REPS` runs after a warm-up call, including GC. Every result is kept, so Julia cannot delete an unused loop. The `sum`, loop, `fib`, `soma-aref` and `matmul` results of the Lia versions are compared with Julia's, and the run fails with an error if any differ.

## Baseline

Full round (`N = 5000000`, `fib 30`, `matmul 200`, minimum of 5 repetitions). Cells are time / allocations. `-` means the case has no `Vector{Any}` to narrow.

| case | op | J | L-id | L-opt | L-id+narrow | L-id/J | L-opt/J | L-id+narrow/J |
|---|---|---|---|---|---|---|---|---|
| ponto-Int | construir | 16.1 ms / 3 | 398.7 ms / 15.0M | 18.2 ms / 7 | 425.6 ms / 15.0M | 24.69x | 1.12x | 26.35x |
| ponto-Int | somar | 2.8 ms / 1 | 118.0 ms / 5.0M | 4.5 ms / 4 | 141.8 ms / 10.0M | 41.71x | 1.59x | 50.12x |
| ponto-Float64 | construir | 17.9 ms / 3 | 329.1 ms / 15.0M | 17.9 ms / 7 | 427.1 ms / 15.0M | 18.42x | 1.0x | 23.9x |
| ponto-Float64 | somar | 3.4 ms / 1 | 122.7 ms / 5.0M | 5.4 ms / 4 | 108.6 ms / 10.0M | 36.3x | 1.59x | 32.11x |
| despacho-2args | construir | 15.0 ms / 3 | 308.8 ms / 10.0M | 16.4 ms / 7 | 417.7 ms / 10.0M | 20.6x | 1.09x | 27.86x |
| despacho-2args | somar | 3.2 ms / 1 | 127.4 ms / 7.5M | 5.9 ms / 4 | 125.8 ms / 7.5M | 40.44x | 1.87x | 39.92x |
| hash-table | construir | 231.9 ms / 71 | 1.85 s / 21.0M | 354.0 ms / 10.0M | 5.33 s / 31.0M | 7.99x | 1.53x | 22.97x |
| hash-table | somar | 127.0 ms / 1 | 367.3 ms / 5.0M | 139.3 ms / 4 | 138.0 ms / 4 | 2.89x | 1.1x | 1.09x |
| strings | construir | 1.17 s / 30.0M | 2.64 s / 60.0M | 2.27 s / 60.0M | 2.82 s / 60.0M | 2.26x | 1.94x | 2.41x |
| strings | somar | 41.5 ms / 1 | 281.5 ms / 15.0M | 196.9 ms / 10.0M | 197.6 ms / 10.0M | 6.79x | 4.75x | 4.77x |
| laco-dotimes | N=5000000 | 2.6 ms / 0 | 4.3 ms / 4 | 4.1 ms / 4 | - | 1.68x | 1.61x | - |
| laco-loop | N=5000000 | 2.5 ms / 0 | 3.5 ms / 4 | 4.1 ms / 4 | - | 1.38x | 1.62x | - |
| coleta-loop | N=5000000 | 11.5 ms / 3 | 11.1 ms / 5 | 3.7 ms / 5 | - | 0.96x | 0.33x | - |
| fib | n=30 | 3.2 ms / 0 | 3.3 ms / 2 | 4.0 ms / 2 | - | 1.03x | 1.26x | - |
| soma-aref | N=5000000 | 2.6 ms / 0 | 54.7 ms / 5.0M | 3.1 ms / 2 | 3.1 ms / 2 | 20.95x | 1.21x | 1.17x |
| matmul | n=200 | 4.0 ms / 3 | 9.2 ms / 40.0k | 8.3 ms / 7 | - | 2.32x | 2.09x | - |

Against the targets (L-opt ≤ 1.2, L-id ≤ 3), 14 of 16 rows are over. Ratios move by about 0.1 to 0.2 between runs, so a row near its target (`ponto-Int construir` L-opt, `fib`, `soma-aref`) can flip.

- **Summing over a `Vector{Any}`** (`somar` and `soma-aref` in L-id) is 20x to 42x: every element is boxed and every field access is dynamic.
- **`somar` in L-opt** (`ponto`, `despacho`) is 1.6x to 1.9x, with 4 allocations.
- **`strings`** is 1.9x to 4.8x, and Julia itself allocates 30M times building them.
- **`hash-table` construir** is 1.5x (L-opt) and 8x (L-id).
- **`laco-*`** and **`matmul`** sit at 1.4x to 2.3x in both versions.
- Building structs in L-opt (`ponto`, `despacho`) and `coleta-loop` are within the target.

### `narrow` as the step from L-id to L-opt

`(narrow v)` is the idiom that takes a `Vector{Any}` towards L-opt without writing declarations (see [core.md](core.md)). In this table:

- It works for `soma-aref` (21x to 1.17x) and for `hash-table somar` (2.9x to 1.09x).
- It does not help `ponto` and `despacho`. For `ponto`, `narrow` returns a typed vector of the L-id struct, whose fields are declared `real`, and the sum still allocates. For `despacho` the vector stays `Vector{Any}`, because the two structs have no common type other than `Any`.
- It does not help `strings`, and `hash-table construir` gets slower (1.85 s to 5.33 s), because `narrow` copies the table.

The reasons given for `ponto` are read from the observed types and allocation counts. They were not profiled.

### Typed vectors from `julia-type`

`(setq VPf (julia-type (vector pf)))` (or `defparameter`) makes `VPf` a non-constant global, but the compiler remembers that `VPf` is a type: `(VPf Base:undef n)` compiles to `Vector{Pf}(Base.undef, n)`, so the vector is typed and storing into it does not allocate. No `declare` is needed. With 2M elements the build takes 23 ms and 3 allocations.

The alias belongs to the module and is forgotten when `VPf` is assigned anything else. A local variable with the same name takes precedence. Before this, `(VPf Base:undef n)` had type `Any` and the build took 68 ms with 4.0M allocations, unless the vector was declared right after creating it:

```lisp
(let ((v (VPf Base:undef n)))
  (declare (type (vector pf) v))
  ...)
```

`(the (vector pf) ...)` did not give the same result.
