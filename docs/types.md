# Types, dispatch and structs

A guide to typing and dispatch in Lia: Clojure-style type hints (`^T`) on top of
Julia's types, with `declare`/`the`/`declaim`, `defmethod` with `eql`, and `defstruct`.
The reference for each form is in [compiler.md](compiler.md); this page puts them
together. Every example runs as written (`bin/lia file.lisp` or in the REPL).

## Types: Common Lisp to Julia

Type specifiers are written as in Common Lisp and translated to Julia types.

| Common Lisp | Julia |
|-------------|-------|
| `t`, `null` | `Any`, `Nothing` |
| `fixnum`, `integer`, `bignum` | `Int`, `Integer`, `BigInt` |
| `real`, `number`, `rational` | `Real`, `Number`, `Rational` |
| `float`, `double-float`, `single-float` | `AbstractFloat`, `Float64`, `Float32` |
| `string`, `character`, `symbol`, `keyword` | `String`, `Char`, `Symbol`, `Symbol` |
| `boolean`, `function`, `hash-table` | `Bool`, `Function`, `Dict` |
| `(vector double-float)` | `Vector{Float64}` |
| `(simple-array double-float (* *))` | `Matrix{Float64}` |
| `(complex double-float)` | `Complex{Float64}` |
| `(or fixnum null)` | `Union{Int,Nothing}` |

The full table is in [compiler.md](compiler.md#types). Julia type names pass
through (`Int`, `Mod:Type`, `(Vector Float64)`). An unknown specifier prints a
warning and becomes `Any`.

## Type hints: ^T

A type is written with a hint, as in Clojure: `^T` before the thing it types. The same
hint works in `defn`, `fn`, `defmethod`, `let` and `loop`.

```clojure
(defn half ^double-float [^fixnum n] (/ n 2.0))   ; result and parameter
(half 3)    ;=> 1.5

(loop [^double-float s 0 i 0]                     ; a local
  (if (< i 3) (recur (+ s 1) (inc i)) s))         ;=> 3.0

(defstruct circle r)
(defmethod area ^double-float [^circle s] (* 3.0 (circle-r s) (circle-r s)))  ; dispatch on a type
(area (make-circle :r 2.0))                        ;=> 12.0

(defmethod color [^(eql :red) x] "ff0000")          ; dispatch on a value
(defmethod color [x] "unknown")
(color :red)                                       ;=> "ff0000"
```

- `^T` before a parameter or a binding name types it.
- `^R` before the parameter vector (or the name) is the result type: a `TypeError` if the body
  gives another type.
- A compound type is written with a bare `^` before the list: `^(vector double-float) v`,
  `^(or fixnum null)`, `^(eql :red) x`.
- In `defmethod`, `^T x` is also the specializer Julia dispatches on.

The other forms below stay accepted and mean the same:

| What | Hint | Equivalent forms |
|------|------|------------------|
| Parameter | `^T x` | `x::T` (the Julia way), `(x T)`, `(:: x T)` |
| Result | `^R` before the vector | `(declaim (ftype (function (A) R) f))`, `(the R form)` |
| Local (`let`, `loop`) | `^T x` before the name | `(declare (type T x))` |
| `defmethod` specializer | `^T x` | `((x T))` |
| `defmethod` on a value | `^(eql v) x` | `((x (eql v)))` |

`x::T` stays for code that is close to Julia. In `defn`, `defun` and `fn`, `(x T)` is the
same annotation; in `defmethod` the pair `(x T)` is the specializer.

## declare, the and declaim

```lisp
(defun dot (x y)
  (declare (type (vector double-float) x y))   ; x::Vector{Float64}, ...
  (let ((s 0.0))
    (declare (type double-float s))
    (dotimes (i (length x))   ; i starts at 0, aref at 1
      (setf s (+ s (* (aref x (1+ i)) (aref y (1+ i))))))
    s))

(dot [1.0 2.0 3.0] [4.0 5.0 6.0])   ;=> 32.0
(the fixnum (+ 1 2))                  ;=> 3
```

- `(declare (type T x))` (or `(T x)`) types parameters and `let` variables.
  It must be at the start of a `defun`, `lambda`, `let` or `let*` body.
- `(the T form)` asserts the type of one value: a `TypeError` if it is wrong.
- `(declaim (ftype (function (fixnum) double-float) half))` types the next
  `defun half`: the parameter becomes `::Int` and the result is asserted
  `Float64`.

```lisp
(declaim (ftype (function (fixnum) double-float) half))
(defun half (n) (/ n 2.0))
(half 3)    ;=> 1.5
```

- In `defn`, a type hint with `^` does the same, as in Clojure: `^T` before the parameter
  vector types the result and `^T` before a parameter types the parameter.

```clojure
(defn half ^double-float [^fixnum n] (/ n 2.0))
(half 3)    ;=> 1.5
```

- `(declaim (optimize (safety 0)))` switches off `the` and the return check for
  the forms that follow.

Calling with the wrong argument type is Julia's `MethodError`.

## defmethod: dispatch on types

`defmethod` defines a Julia method; Julia dispatches on all the specialized
parameters.

```lisp
(defstruct circle r)
(defstruct square side)

(defmethod area ((s circle)) (* 3 (circle-r s) (circle-r s)))
(defmethod area ((s square)) (* (square-side s) (square-side s)))
(defmethod area ((x null)) 0)
(defmethod area ((x real)) x)

(area (make-circle :r 2))     ;=> 12
(area (make-square :side 3))  ;=> 9
(area nil)                    ;=> 0
(area 2.5)                    ;=> 2.5
```

In the Clojure style, `^T x` in the parameter vector is the specializer and `^R` before the
vector is the result type (a `TypeError` if the body gives another type):

```clojure
(defmethod area ^double-float [^circle s] (* 3.0 (circle-r s) (circle-r s)))
(defmethod area ^double-float [^square s] (* 1.0 (square-side s) (square-side s)))
```

A specializer is any type from the table: a native Julia type (`real`, `string`),
`nil`/`null` for `Nothing`, `t` for `Any`, or the name of a `defstruct`. Calling
with no matching method raises a `MethodError` that names the function and the
argument types. `defgeneric` is optional. `call-next-method`, method qualifiers
(`:before`, `:after`, `:around`) and `defclass` are not supported.

### eql: dispatch on a value

```lisp
(defmethod color ((x (eql :red))) "ff0000")
(defmethod color ((x (eql 1))) "one")
(defmethod color (x) "unknown")

(color :red)   ;=> "ff0000"
(color 1)      ;=> "one"
(color 1.0)    ;=> "unknown"
```

In the Clojure style the specializer is `^(eql v) x`, like any compound hint:

```clojure
(defmethod color [^(eql :red) x] "ff0000")
(defmethod color [^(eql 1) x] "one")
(defmethod color [x] "unknown")
```

Always add a general method (here `(x)`, i.e. `t`) as the fallback; without it a
different value is a `MethodError`. Cost: an `eql` method does one `Dict` lookup
per call. Limits: a general method specialized on exactly the type of the value
(`(x fixnum)` next to `(eql 5)`) is replaced by the `eql` dispatcher, and `eql`
cannot be mixed with `&optional`, `&key` or `&rest`.

## defstruct

```lisp
(defstruct ^:mutable particle
  (mass 1.0 :type double-float)
  (pos  0.0 :type double-float))

(let ((p (make-particle :pos 2.0)))
  (setf (particle-pos p) 5.0)
  (vector (particle-mass p) (particle-pos p) (particle-p p)))
;=> [1.0, 5.0, true]
```

`defstruct` defines a Julia `struct` with typed fields, the constructor
`make-NAME`, the accessors `NAME-SLOT` and the predicate `NAME-p`. `^:mutable` before the name
(or the list form `(particle (:mutable t))`) allows `setf` on the accessors, and `^:const` before
a slot makes that slot constant; `(:conc-name prefix)` changes the accessor
prefix. The name is a type, so it can specialize a `defmethod` or appear in
`(the particle x)`. Assigning a value of the wrong type to a field is a Julia
error. `:include` is not supported, and a struct cannot be redefined with a
different shape in the same session.

## Performance: type stability

In Julia, speed comes from inference, not from annotations on their own: a
function is fast when the compiler can tell the concrete type of every value.
Declarations help by fixing the types of locals, returns and fields.

- Use typed vectors (`[1.0 2.0]` is a `Vector{Float64}`). With a concrete
  element type the core functions (`mapcar`, `reduce`, `sort`, `mean`, `aref`,
  `subseq`...) infer concrete results; on a `Vector{Any}` there is nothing to
  infer. The benchmark in `bench/prelude_bench.jl` shows 2× to ~270× on
  100 000-element `Float64` vectors against `Vector{Any}`.
- `first`, `last`, `find`, `position` and `member` can return `nil`, so they
  infer `Union{Nothing,T}`, which Julia handles at no cost.
- `reduce` infers a concrete type only with a literal `:initial-value` or
  `:from-end` and a single pair; an initial value of another type than the
  element type gives a small `Union`.
- Type parameters with `x::T` or the pair `(x T)`: `(defn dot [(x (vector double-float)) ...] ...)`.
- Declare accumulators (`^double-float s` in the `let` or `loop` vector, or
  `(declare (type double-float s))`) so that `s` does not start as an `Int` and become a
  `Float64`, which makes it a `Union`:
  `(loop [^double-float s 0 i 0] (if (< i 3) (recur (+ s 1) (inc i)) s))`.
- Use `(declaim (optimize (safety 0)))` only after the code is correct: it
  removes the `the` and return checks, not the `::T` on parameters.
- Check a function with Julia's tools: `@code_warntype dot(...)` or
  `Test.@inferred` after `(defun ...)`.
