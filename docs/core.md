# Scientific core

The core is the `Prelude` module (`src/core.jl`): Julia functions over native
`Vector`, `Matrix` and `Dict`, with Common Lisp names. There is no `cons` or lazy
sequences: every sequence function takes a vector (or `nil`, the empty sequence)
and returns a new vector, contiguous and computed eagerly. It replaces
`core.cljl`, `core.jl` and `fastpaths.jl` from the Clojure base.

`new_env` imports the core into each environment's module (`import_core!`), so
`(mapcar ...)`, `(reduce ...)` etc. already exist in `eval_string`. kebab-case
names become snake_case: `remove-if` is `remove_if`.

Conventions:

- Indices start at 1, as in `aref` and `(setf (aref v i) x)`.
  `(subseq v start [end])` includes the end.
- User predicates follow the dialect's rule: only `nil` and `false` are falsy.
- `sort` and `reverse` return a copy; the argument does not change.
- Julia's functions remain available: `+ - * /`, `sum`, `maximum`, `cumsum`,
  `reshape`, `zeros`, `rand`... (Julia operators, with no overflow checking and
  no rationals).

## Functions

| Group | Names |
|-------|-------|
| Sequences | `vector length null first second third last rest butlast elt aref subseq copy-seq reverse append concatenate coerce` |
| Boundary conversion | `narrow widen coerce` |
| Higher-order | `mapcar mapc mapcan filter remove remove-if remove-if-not remove-duplicates position position-if find find-if count-if member some every notany notevery reduce sort stable-sort` |
| Functions | `identity constantly complement compose` |
| Predicates | `atom listp vectorp arrayp numberp integerp rationalp floatp realp complexp stringp characterp symbolp functionp hash-table-p zerop plusp minusp evenp oddp` |
| Numbers | `1+ 1- ceiling truncate signum random` |
| Arrays | `make-array array-dimensions array-dimension array-rank array-total-size vector-push-extend iota linspace eye` |
| Hash tables | `hash-table-count hash-table-keys hash-table-values remhash clrhash maphash` |
| Output | `format princ prin1 terpri write-line pr-str` |
| Files | `read-file write-file read-lines read-line write-line` (and the form `with-open-file`) |
| Linear algebra | `dot cross norm det inv tr diag diagm kron eigvals eigen svd qr lu` |
| Statistics | `mean median std var cor cov` |
| Forms (macros) | `list` and the sequence ones (`first rest append length`) also accept lists of forms |

```lisp
(reduce + (mapcar (lambda (x) (* x x)) (iota 5)) :initial-value 10)   ;=> 40
(sort [3 1 2] >)                          ;=> [3, 2, 1]
(make-array [2 3] :initial-element 1.0)   ;=> 2×3 matrix
(make-array 3 :element-type Float32 :initial-element 1)   ;=> Float32[1.0, 1.0, 1.0]
(dot [1 2 3] [4 5 6])                    ;=> 32
(format nil "~a = ~s~%" "x" "y")           ;=> "x = \"y\"\n"
```

- `reduce` accepts `:initial-value` and `:from-end`; with no initial value and an
  empty sequence it calls `(f)` (with `+`, that is an error: Julia has no `+()`).
- `make-array` honors `:element-type` with and without `:initial-element`.
  - Without `:initial-element`: zeros of the type (`Float64` by default); for a
    non-numeric type (a struct, `Any`, `String`) an uninitialized array, so fill it
    with `setf aref` before reading.
  - With `:initial-element` and `:element-type`: the element is converted to the
    type (`Float32`, `Int32`...); a value that cannot be converted is an error.
  - With `:initial-element` only: the element type is that of the initial element
    (`nil` gives a `Vector{Nothing}`).
- `format` understands `~a ~s ~d ~f ~% ~~`; destination `t` prints, `nil` returns the string.
- `list` builds a form (for macros). For data, use `vector` or `[...]`.

## Files

| Call | Result |
|------|--------|
| `(read-file path)` | the contents as a `String` |
| `(write-file path text)` | replaces the file with `text`; returns `text` |
| `(read-lines path)` | the lines, as a `Vector{String}` |
| `(read-line [stream])` | the next line without its newline; `nil` at the end |
| `(write-line text [stream])` | `text` and a newline, on stdout or `stream`; returns `text` |

`stream` comes from `with-open-file` (see [compiler.md](compiler.md#files)).
Paths are relative to the working directory; a missing file is Julia's
`SystemError`.

## Conversion at the boundaries

Results of `mapcar`, data coming from Julia and the like are often `Vector{Any}`
or `Dict{Any,Any}`: slow, and rejected by BLAS and many APIs. Nothing converts
implicitly; you narrow when you want to.

- `(narrow x [:deep t])` types a `Vector`/`Matrix{Any}` or a `Dict{Any,Any}` with
  the smallest common type of its elements. Numbers promote (`Int` and `Float64`
  give `Float64`); other mixes use the common supertype. `nil`, scalars and
  arrays that are already concrete pass through unchanged. With `:deep t` it
  descends into nested vectors and dict values.
- `(widen x)` is the inverse: `Vector{Any}` / `Dict{Any,Any}` (top level only).
- `(coerce x type)` takes a symbol (`'vector`, `'list`, `'float`...) or a type
  specifier such as `'(vector double-float)` or `'(array single-float (*))`.

```lisp
(narrow (mapcar #'1+ [1 2 3]))        ;=> Vector{Int64}
(narrow (widen [1 2.5]))              ;=> Vector{Float64}
(norm (narrow (widen [3.0 4.0])))     ;=> 5.0
(narrow (widen {:a 1 :b 2}))           ;=> Dict{Symbol,Int64}
(coerce [1 2] '(vector double-float)) ;=> [1.0, 2.0]
```

- `Bool` is not a number: `(narrow (widen [true 1]))` stays `Vector{Any}`.
- `coerce` raises `ArgumentError` for an unknown specifier, and for turning a
  vector into an array of 2 or more dimensions (`'(array single-float (* *))`).
  A matrix to a matrix type converts directly.
- The reader already returns literals such as `[1.0 2.0]` and `{...}` typed;
  `narrow` matters for computed results and Julia data.

## Surprising cases

- `(reduce + nil)` is an error (`MethodError`): with no initial value, the empty
  sequence calls `(+)`. Pass `:initial-value`.
- `(linspace 0 1 1)` raises Julia's `ArgumentError` (the endpoints differ): with
  a single point, use `n >= 2`.
- `remove-duplicates` compares with Julia's `isequal`, not `eql`. A literal
  `[1 1.0]` is already a `Float64` vector, and the result is `[1.0]`.
- Out-of-bounds indices (`elt`, `aref`, `subseq`) raise Julia's error.
- `mapcar`, `some` and `every` with sequences of different lengths stop at the shortest.

## Limitation

The core is a single shared module. `(defun first (x) ...)` with the same
signature as a core function replaces the method for all environments; defining
another arity only adds a method.

## Broadcasting

`mapv` and `map` with `'vector` (issue `oou.3`) are outside the core.

## Type stability

Com vetores de eltype concreto, as funções de sequência e aritmética do Prelude
têm retorno inferido concreto (`mapcar`, `mapcan`, `filter`, `reduce`, `aref`,
`elt`, `subseq`, `rest`, `reverse`, `append`, `sort`, `mean`...), verificado com
`@inferred` em `test/core_inference_test.jl`. Funções que podem devolver nil
(`first`, `last`, `find`, `position`, `member`) inferem `Union{Nothing,T}`, que o
Julia especializa sem custo. `(reduce f seq :initial-value v)` e
`:from-end` com um só par palavra-chave também são estáveis. Benchmark:
`julia --project=. bench/prelude_bench.jl` (Vector{Float64} vs Vector{Any}, 100 mil
elementos: de 2× a ~270× mais rápido).

Limites:

- A inferência de `reduce` só vale com a palavra-chave escrita literalmente
  (`:initial-value` ou `:from-end`), e com um único par.
- Se o `:initial-value` tem tipo diferente do eltype (`Vector{Int}` com `0.5`), o
  resultado infere uma `Union` pequena (`Union{Float64,Int64}`), não `Any`.
  `:from-end` também infere uma `Union` pequena.
- Em vetor `Vector{Any}` não há o que inferir: o ganho vem de usar vetores
  tipados.
