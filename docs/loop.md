# loop

`loop` is Common Lisp's iteration macro, compiled to a plain Julia `while`
loop with local accumulators. It works over vectors and hash tables (there are
no lists). A loop with no keywords, `(loop body...)`, repeats until a `return`.

```lisp
(loop for i from 1 to 5 collect (* i i))          ;=> [1, 4, 9, 16, 25]
(loop for x in [1 2 3] sum x)                    ;=> 6
(loop for i from 10 downto 1 by 3 collect i)      ;=> [10, 7, 4, 1]
(loop for (a b) in [[1 2] [3 4]] collect (+ a b))   ;=> [3, 7]
(loop for x = 1 then (* 2 x) repeat 5 collect x)  ;=> [1, 2, 4, 8, 16]
(loop with s = 0 for i below 5
      do (setf s (+ s i))
      finally (return s))                         ;=> 10
```

Loop keywords are case-insensitive and written without a colon (`for`, not
`:for`).

## Supported clauses

| Clause | What it does |
|--------|--------------|
| `for VAR in SEQ` | elements of a vector (or `nil`) |
| `for VAR across SEQ` | the same, for vectors |
| `for VAR from A to B` | counts up; `upfrom`, `upto` (inclusive), `below` (exclusive) |
| `for VAR from A downto B` | counts down; `downfrom`, `above` (exclusive) |
| `... by STEP` | step of a `from`/`to` clause |
| `for VAR = INIT [then STEP]` | `INIT` on the first pass, then `STEP` |
| `for K being the hash-keys of D [using (hash-value V)]` | iterates a `Dict` |
| `for V being the hash-values of D [using (hash-key K)]` | iterates a `Dict` |
| `as` | a synonym of `for` |
| `with VAR = INIT [and VAR2 = INIT2]` | local variables, set once |
| `repeat N` | runs `N` times |
| `while TEST`, `until TEST` | end the loop when the test fails / holds |
| `do FORM...`, `doing` | evaluates forms |
| `initially FORM...`, `finally FORM...` | before the first pass / after the last |
| `collect X`, `append X` (or `nconc`) | gathers into a vector; `append` concatenates vectors |
| `sum X`, `count X`, `maximize X`, `minimize X` | numeric accumulators |
| `... into VAR` | the accumulator goes into `VAR` instead of the result |
| `always X`, `never X`, `thereis X` | the loop returns `true`/`false`, or the first truthy `X` |
| `return X` | leaves the loop with `X` |
| `named NAME` | names the loop, so `(return-from NAME v)` leaves it |

`for`, `in`, `across` and `being` accept a destructuring pattern
`(a (b c))`, with `nil` to skip an element. Destructuring works only with
`in`, `across` and `being`, not with `from` or `=`.

Accumulators give the result of the loop. Without an `into`, one loop may use
a single kind of accumulation: `collect` and `sum` together are a
`CompileError` (name one of them with `into`). `always`, `never` and
`thereis` cannot be mixed with default accumulation either.

```lisp
(loop for x across [3 1 2] maximize x)              ;=> 3
(loop for x in [1 2 3] always (> x 0))              ;=> true
(loop for k being the hash-keys of {:a 1} using (hash-value v)
      collect (tuple k v))                           ;=> [(:a, 1)]
(loop named outer for i below 3 do
  (loop for j below 3 do
    (when (= (* i j) 2) (return-from outer (tuple i j)))))   ;=> (1, 2)
```

`collect` and `append` return a concretely typed vector when every element has
the same type: `(loop for i below 3 collect i)` is a `Vector{Int64}`, and a loop
over strings gives a `Vector{String}`. If the types differ the result is a
`Vector{Any}` (in order), and a loop that collects nothing returns an empty
`Any[]`. A loop with a single `for` (`in`, `across`, or `from`/`to`/`below` counting up) and a
single default `collect` compiles to a Julia comprehension, with the same result types. The same holds for `collect ... into v` and for several accumulators in
one loop. Use `narrow` (see [core](core.md)) to get a typed vector out of a
mixed one.

## Rejected clauses

These raise a `CompileError` that quotes the clause:

- `for x on ...`: there are no linked lists. Iterate a vector with `in`.
- Conditional clauses: `when`, `if`, `unless`, `else`, and `and` joining two
  accumulation clauses. Put the test inside `do` or use `while`/`until`
  (`(loop for i below 10 do (when (evenp i) ...))`).
- `being the elements/symbols/present-symbols/...`: only `hash-keys` and
  `hash-values` exist.
- `named` anywhere but first, a duplicated `by` or limit, and a downward
  iteration without a `from`/`downfrom` value.
- Everything else not in the table above, such as `of-type` after a variable
  and `loop-finish` (use `return` or `while`).

Every loop has a `nil` block, so `(return x)` and `(return-from nil x)` leave
the innermost loop; see [block and return-from](compiler.md#block-return-from-and-return).
