
# Type inference: idiomatic Lia (L-id) vs optimized (L-opt)

Investigation lead-margaret-qk9.7. Measured with 2M `Pf` points (x/y Float64),
idiomatic Lia without `declare`.

## Root cause

Lia has no inference of its own: the compiled code is Julia, and Julia infers
well inside each function. The loss is only at **container boundaries**:
accumulators and containers created as `Vector{Any}`, and an `Int` initial value
in `sum`. There is no loss in the real `:type` of a struct, nor in
`dotimes`/`aref`.

| Measurement | Time |
|---|---|
| build with `loop ... collect` (Vector{Any}, 2M allocations, 60% GC) | 105 ms |
| equivalent Julia comprehension | 8 ms |
| `(narrow v)` over the Vector{Any} (gives Vector{Pf}) | 33 ms |
| sum over Vector{Any} (`dolist`/`loop across`/`dotimes`+`aref`) | 47–106 ms |
| sum over Vector{Pf}, without `declare` | 1.8–3 ms |

The kwargs of `make-pf` (default `nothing`) cost nothing: the problem is not the
constructor.

## Where the loss happens

1. `src/loop.jl` (`_accumulator!`): `collect`/`append` start at `Any[]`.
2. `make-array` (`src/core.jl`): without `:initial-element` it gives Float64
   zeros (`setf aref` of a struct blows up in `convert`); with `:initial-element`
   it ignores `:element-type` and uses `typeof(init)` (`nil` becomes
   `Vector{Nothing}`).
3. `loop sum`/`count` start at `0` (Int): the accumulator becomes
   `Union{Int,Float64}`.
4. A `defstruct` slot without `:type` is `::Any` (floats are boxed). **Do not
   infer** from the default: `setf` and the constructor accept other types.
5. `(push x place)` is now a special form and assigns to the place (qk9.12); it
   creates a new vector on each call (`append`), so it does not replace `push!`
   in a hot loop.

## Prioritized proposal

- **P1** `loop collect/append` without `Any[]`. **Only (b) is done** (accumulator
  `Union{}[]`, no sizehint); (a), the comprehension, was not done. Original text:
  (a) simple loops (`for x in/across/from-below` + `collect`, without
  `while/until/return`): emit a comprehension, Julia infers the eltype (8 ms vs
  105 ms). (b) general case: accumulator `Union{}[]` with a `_loop_push!` helper
  that widens the type (33 ms, keeps `Vector{Pf}` when homogeneous); at the end,
  an empty result becomes `Any[]` to keep the semantics. Review the tests that
  expect `Vector{Any}`.
- **P2** `loop sum/count`: initialize with `zero(.)` of the type of the 1st term
  (or a `Union{}` accumulator + helper). Small gain (~1 ms in 2M), removes the
  instability.
- **P3** `make-array`: respect `:element-type` with or without
  `:initial-element` (`Vector{T}(undef)`/`fill`). With neither, keep Float64 and
  document it.
- **P4** (optional) `(narrow v)` already exists: document it as the idiom for
  L-id → L-opt and use it in the harness as "L-id+narrow".
- **P5** do not do: infer a slot's `:type` from its default.

## Goal

With P1, the L-id build drops from ~105 ms to ~10–35 ms (1–3x Julia) and the sum
from 70–170 ms to ~2 ms (a tie), as long as the consumer receives `Vector{Pf}`.
