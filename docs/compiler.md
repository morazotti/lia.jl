# Compiler

The compiler converts a form read by the [reader](reader.md) into a Julia `Expr`,
directly, with no intermediate tree. The language is Lisp-1 (functions and
variables in the same namespace, no `funcall`) with lexical scope, Julia's.

> Functions such as `list`, `mapcar` and `reduce` come from the [core](core.md).
> `loop` is in [loop.md](loop.md), conditions and restarts in
> [conditions.md](conditions.md), and the `lia--add` family in
> [packages.md](packages.md).

```julia
using Lia

env = new_env()                          # new module, with the core imported
eval_string("(defun dobro (x) (* 2 x)) (dobro 21)", env)   # => 42
eval_form(read_string("(+ 1 2)"), env)   # evaluates a form
compile_form(read_string("(+ 1 2)"), env)  # only the Expr: :(1 + 2)
macroexpand_form(form, env)              # expands the form's top-level macro
```

`eval_string` evaluates the forms **one at a time**, in order: a `defmacro` or
`defun` must be evaluated before the next form is compiled. Use the same `env`
across calls to keep definitions. Invalid-form errors are `CompileError`.

## Names

- kebab-case becomes snake_case in Julia: `meu-nome` is `meu_nome`.
- The user's name is kept in the generated code (no `#N` suffix); Julia's `let`
  provides lexical scope, so shadowing works:
  `(let ((x 1)) (let ((x 2)) x))` gives `2`.
- `a.b.c` is qualified access (`a.b.c` in Julia); so is `Mod:name`.
- `=`, `/=`, `eq`, `eql`, `equal` and `expt` become `==`, `!=`, `===`, `===`, `==` and `^`.
- `t` is `true` and `nil` is `nothing`.
- Only `nil` and `false` are falsy; any other value (including `0`) is truthy.
- Symbols starting with `@` are Julia macros: `(@time (f x))` calls `@time`.
- `(get coll key)` and `(get coll key default)` look up a key in a `Dict` (or an index in a
  vector, Julia's, from 1): `(get {:a 1} :b 0)` gives `0`; a missing key is `nil`. A keyword is
  **not** a function: `(:a m)` is a compile error that points to `(get m :a)`.
  `get` also reads a **struct** by field name: `(get a :p)` is `a.p` (kebab-case names, `:my-x` is
  `my_x`; a string works too), and `(get a :p default)` gives the default if there is no such
  field. `(assoc a :p v ...)` returns a **copy** of the struct with the fields set; an unknown
  field is an `ArgumentError`.
  `assoc!` does the same **in place** on a `Dict`, a vector or a mutable struct (it returns the
  collection; an immutable struct is an error: use `(setf a (assoc a ...))`). `(update coll key f args...)`
    is `(assoc coll key (f old args...))`, and `update!` is its in-place twin.
    The nested versions take a vector of keys and work through Dicts, vectors and structs, mixed:
    `(get-in a [:pos :x])`, `(assoc-in a [:pos :x] 1)` and `(update-in a [:pos :x] + 1)` return a
    copy (every level of the path is copied; a missing level is a `Dict`), and `assoc-in!` and
    `update-in!` change `a` in place. In place, an immutable struct or `nil` on the path is rebuilt
    and stored back in its parent, so the root must be mutable (a `Dict`, a vector or a mutable struct).
- `[...]` and `#nA(...)` become a vector and a matrix; `{...}` becomes a `Dict`.

## Clojure syntax

The surface is Clojure's, over the same compiler. There are no new data
structures: `[...]` is still a Julia `Vector`, `{...}` a `Dict`, and `setf`
mutates in place. The older Common Lisp forms (`defun`, `lambda`, `(let ((x 1)) ...)`,
`dolist`, `dotimes`) still work.

```clojure
(defn add "Sums two numbers." [a b] (+ a b))
(defn area
  ([r] (area r 1))                  ; one clause per arity
  ([r k] (* k r r)))
(defn- helper [x] (inc x))          ; same as defn
(def answer 42)                     ; global, re-evaluated every time
(def answer "the answer" 42)        ; with a docstring

(map (fn [x] (* x x)) [1 2 3])      ;=> [1, 4, 9]
(fn fact [n] (if (< n 2) 1 (* n (fact (dec n)))))   ; the name is bound in the body
(defn f [a & more] more)            ; & is &rest
```

| Form | What it does |
|------|--------------|
| `(defn name ["doc"] [params] f...)` | defines a function; several `([params] f...)` clauses define one method per arity |
| `(defn- name ...)` | the same as `defn` (there is no privacy) |
| `(fn [params] f...)`, `(fn name [params] f...)` | anonymous function; with a name it can call itself |
| `(def name ["doc"] [value])` | global variable, assigned every time it is evaluated |
| `(if-not test then [else])`, `(when-not test f...)` | negated `if` and `when` |
| `(if-let [x test] then [else])`, `(when-let [x test] f...)` | bind `x` to `test`; run the branch only if it is truthy |
| `(loop [i 0 acc 1] f...)` and `(recur a b)` | iteration; the bindings are sequential |
| `(doseq [x xs y ys] f...)` | nested iteration, the last binding innermost |
| `(for [x xs :when (p x) y ys] expr)` | eager comprehension: returns a vector |
| `(get coll key [default])` | lookup, see [Names](#names) |
| `(setf (get m :k) v)` | `m[:k] = v` |

```clojure
(loop [i 0 acc 1]
  (if (< i 5) (recur (inc i) (* acc 2)) acc))    ;=> 32

(defn sum-to [n]                                  ; recur in a defn goes back to its start
  (loop [i 0 s 0] (if (> i n) s (recur (inc i) (+ s i)))))
(defn count-down [n] (if (pos? n) (recur (dec n)) :done))

(doseq [x [1 2] y [10 20]] (println x y))
(for [x [1 2 3 4] :when (odd? x)] (* x x))        ;=> [1, 9]
(let [m {:a 1}] (setf (get m :b) 2) m)
```

- `recur` is a jump: it must be in tail position of its `loop`, `fn` or `defn`,
  with as many arguments as bindings. Outside any of them, or inside a nested
  `fn`, it is a `CompileError`. A `defn` with `&rest`, `&optional` or `&key`
  parameters cannot use `recur` (use `loop`). `(loop ...)` with a vector first
  is this form; any other `loop` is the [Common Lisp one](loop.md).
- The core has the Clojure names `inc`, `dec`, `count`, `conj`, `assoc`,
  `dissoc` and the predicates `nil?`, `some?`, `zero?`, `pos?`, `neg?`, `even?`,
  `odd?`, `empty?`, `number?`, `string?`, `keyword?`, `vector?`, `map?`, `fn?`,
  `contains?`. `conj`, `assoc` and `dissoc` return a **copy**; `push!`, `setf` and
  `delete!` mutate.
- The reader: `~x` and `~@x` replace `,x` and `,@x`; the comma is whitespace
  (`[1, 2, 3]` is `[1 2 3]`); `#_ form` discards the next form. See
  [reader.md](reader.md).

Known gaps: two `:when` in the same `for` binding fail with a Julia syntax
error; `:when` in `doseq` is a `CompileError`; `(empty? {})` raises
`ArgumentError`; `recur` outside tail position is not rejected.

## Forms

| Form | What it does |
|-------|-----------|
| `(quote x)` / `'x` | returns `x` unevaluated |
| `(if test then [else])` | conditional |
| `(progn f...)` | evaluates in order, returns the last |
| `(when test f...)`, `(unless test f...)` | `if` without else, with a body |
| `(and ...)`, `(or ...)`, `(not x)` | logical; `and`/`or` return the value, not just `t`/`nil` |
| `(cond test expr ... :else expr)` | Clojure's `cond`: flat test/expression pairs; `:else` (or `true`) is the default; no match gives `nil`; an odd number of forms is an error |
| `(let [x 1 y (+ x 1)] f...)` | Clojure's `let`: **sequential** bindings in a vector (a `let*`) |
| `(let ((x 1) (y 2)) f...)` | the CL `let` (a list, or a vector of lists): **parallel**, an init does not see the names of the same `let` |
| `(let* ((x 1) (y (+ x 1))) f...)` | sequential bindings |
| `(do f...)` | evaluates in order, returns the last (`progn`); a `do` with a binding list of lists and an end-test list is the CL iteration, below |
| `(fn [params] f...)`, `(fn name [params] f...)` | anonymous function; the optional `name` is bound inside the body, for recursion. `(lambda (params) f...)` is the same |
| `(defn name [params] [doc] f...)` | defines a global function; `[x & rest]` for varargs; a docstring may come right after the name. `(defn name ([x] ...) ([x y] ...))` defines one method per arity. `(defun name (params) f...)` is the same; `defn-` is `defn` (there are no private names) |
| `(def name [doc] [value])` | a global, re-evaluated each time (like `defparameter`). `(def ^:const name value)` is a Julia `const`: it can be defined again with a new value, and `^T` types it: `(def ^:const ^double-float tol 1e-12)` |
| `(loop [i 0 acc 1] f...)` and `(recur a b)` | an explicit loop: `recur` jumps back with new values, in tail position of its `loop`, or of a `fn`/`defn` (then it restarts the function). Bindings are sequential; each iteration gets fresh variables, so closures capture them. No stack growth. A `loop` that starts with a `[` is this one; any other is [CL's loop](loop.md) |
| `(doseq [x xs y ys] f...)` | nested iteration; `dolist`/`dotimes` do the same for one variable (`(dotimes [i n] ...)` counts from `0` to `n-1`; for 1-based indices use `dotimes-1` or `doindex`) |
| `(for [x xs :when (p x) y ys] expr)` | an eager comprehension: returns a `Vector` |
| `(if-not c a [b])`, `(when-not c f...)`, `(if-let [x e] a [b])`, `(when-let [x e] f...)` | as in Clojure: `x` is bound only if `e` is truthy |
| `(match x pattern expr ... :else expr)` | pattern matching, see [match](#match) |
| `(lambda (params) f...)` | anonymous function |
| `(defun name (params) [doc] f...)` | an alias of `defn`: the same type hints, arities and `recur`, with a CL parameter list `(x &optional y)` or a vector. `(defun (setf acc) (v ...) ...)` defines a setf place |
| `(defmacro name (params) [doc] f...)` | defines a macro (see below) |
| `(defvar name [value])` | global; only defines if it does not exist yet |
| `(defparameter name [value])` | global; always redefines |
| `(setf place value ...)`, `(setq ...)` | assigns, accepts several pairs |
| `(dotimes (i n) f...)` | repeats with `i` from `0` to `n-1` |
| `(dotimes-1 [i n [result]] f...)` | like `dotimes`, but `i` runs from `1` to `n` (inclusive), Julia's indices; the optional result form is evaluated after the loop |
| `(doindex [i coll [result]] f...)` | `i` runs over the valid indices of `coll` (`eachindex`: `1..n` in a vector, every linear index in a matrix), so `(aref coll i)` never goes out of bounds |
| `(dolist (x seq) f...)` | iterates over `seq`; `nil` is the empty list |
| `(while test f...)` | repeats while `test` is truthy |
| `(do ((var init [step])...) (test result...) f...)` | iterates with parallel steps; `do*` steps in sequence |
| `(case key k1 expr (k2 k3) expr ... [default])` | Clojure's `case`: a key or a list of keys (`k2 k3`) per expression, compared with `eql` (`1` and `1.0` differ); the last odd form is the default; without one, no match is an error |
| `(prog1 a f...)`, `(prog2 a b f...)` | evaluate in order, return the first / second value |
| `(block name f...)`, `(return-from name v)`, `(return v)` | see [block](#block-return-from-and-return) |
| `(values a b...)`, `(multiple-value-bind ...)` | see [multiple values](#multiple-values) |
| `(destructuring-bind pattern seq ...)` | see [destructuring](#destructuring) |
| `(incf place [n])`, `(decf place [n])` | adds or subtracts (default 1) in place; works on any `setf` place |
| `(push x place)` | prepends `x` to the sequence in `place`: `(setf place (append (vector x) place))`. Builds a new vector (it is not O(1) like a cons); `nil` is the empty sequence. `place` subforms are evaluated twice. Works on any `setf` place (variable, `aref`, `gethash`, mutable struct slot); an immutable struct slot is a `CompileError` |
| `(loop ...)` | see [loop.md](loop.md) |
| `(handler-case ...)`, `(restart-case ...)`... | see [conditions.md](conditions.md) |
| `(with-open-file (s path ...) f...)` | see [files](#files) |
| `(apply f a b seq)` | calls `f` with the arguments and the contents of `seq` |
| `(get coll key [default])` | `get(coll, key, default)`; without a default, `nil` (and `(get nil k)` is `nil`) |
| `(make-hash-table)`, `(gethash key table [default])` | `Dict()` and `get`, kept from CL |
| `(-> x (f a) g)` | `(g (f x a))`: `x` goes in as the first argument |
| `(->> x (f a) g)` | `(g (f a x))`: `x` goes in as the last argument |

`let`, `lambda`, `dotimes` and `dolist` create a new variable on each iteration
or call: a `lambda` created inside a loop captures that iteration's value, not a
shared variable.

### Parameter list

```lisp
(defun f (a &optional (b 10) &rest r) (tuple a b r))
(f 1)           ;=> (1, 10, ())
(f 1 2 3 4)     ;=> (1, 2, (3, 4))

(defun g (&key (b 2)) b)
(g)             ;=> 2
```

- `&optional (name default)`; without a default, the value is `nil`.
- `&rest name` must be the last parameter, and there can be only one.
- `&key` becomes a Julia keyword argument; see "Keyword arguments in calls" below.
- `x::T` declares a parameter's type: `(defun f (x::Int) x)`. `T` can be any
  [type specifier](#types).
- `(x T)` is the same as `x::T`, for required parameters of `defn`, `defun`,
  `defn-` and `fn`: `(defn dot [(x (vector double-float)) (y (vector double-float))] ...)`.
  `T` can be any type specifier, including `defstruct` names. As in `defmethod`
  the pair is `(name type)`, but here it is a type annotation (a Julia `::T`
    in the signature), not a user-chosen dispatch specializer. After `&optional`
    and `&key`, `(name default)` keeps its meaning; to type those, write
    `(x::T default)`, or use the hint: `^T x` or `^T (x default)`, see
    [Type hints](#type-hints-t).
- A repeated parameter name or a misplaced `&rest` is a `CompileError`.

### Keyword arguments in calls

`(f a b :k v ...)` compiles to `f(a, b; k=v)`, so `&key` functions and Julia
functions such as `sort` take keywords from Lisp:

```lisp
(g :b 5)                 ; g(b=5)
(sort [3 1 2] :rev t)   ; => [3, 2, 1]
```

- The keyword section starts at the first literal keyword among the arguments and
  must run to the end of the call as `:k value` pairs. Otherwise (odd count, or a
  non-keyword in key position) the keywords stay ordinary `Symbol` values:
  `(h :a)` passes the symbol `:a`.
- To pass a keyword as a positional value, use `'a` (or put it after another
  positional argument with no pair); as the value of a kwarg it just works:
  `(h 1 :k :v)` is `h(1; k=:v)`.
- Core functions that read their own keywords (`reduce`, `make-array`...) keep
  receiving them as positional values; `sort` and `stable-sort` (core) accept `:rev` and `:by`.
- A `&rest` function is called like any other: `(rr 1 :a 2)` is `rr(1; a=2)` and fails
  with a `MethodError`; pass keywords as data with `'a` (`(rr 1 'a 2)`).
- Generic functions (`defgeneric`/`defmethod`) take their arguments positionally, so
  `(g :a 1)` with an `(eql :a)` specializer still dispatches on the symbol.

### Types

Types are written as in Common Lisp and translated to Julia types. They go in a hint
(`^T x`, see [Type hints](#type-hints-t)), in `x::T`, in `(the T form)` and in `(declare ...)`.

```lisp
(the fixnum x)                       ; x::Int
(defun f (x::double-float) (* 2 x))  ; x::Float64
(defun g (x y)
  (declare (type double-float x y))  ; same as x::Float64, y::Float64
  (+ x y))
(let ((n 0) (v [1.0 2.0]))
  (declare (type fixnum n) (type (vector double-float) v))
  ...)
```

`declare` goes at the start of the body of `defun`, `lambda`, `let` and `let*`,
and types the parameters or the variables it names. `(type T x y)` and the short
form `(T x y)` are both accepted. `ignore`, `ignorable`, `optimize`, `special`
(a `declare`d `special` does nothing: use `declaim`, see
[special variables](#special-variables)), `inline`, `notinline`, `ftype`, `dynamic-extent` and `declaration` are accepted
and ignored. A `declare` anywhere else is a `CompileError`, as is a malformed one.
`(the T form)` takes exactly two arguments.

### declaim: ftype and optimize

`(declaim (ftype (function (fixnum) double-float) f))` types the next `(defun f ...)`:
required parameters get `::Int` (a `declare` in the body wins) and the body's value is
asserted to be `Float64` (`TypeError` otherwise). A return type of `*` or `t` adds no
assertion; `&optional`/`&key` types are ignored. The `ftype` only applies to
`defun`s that come after it, and extra or missing types relative to the
parameters are ignored silently. `(declaim (optimize (safety 0)))` turns the
return assertions and `the` checks off for later forms in the same env
(`(safety 1)` turns them back on); it does not remove the `::T` on parameters,
and `(declare (optimize ...))` inside a body has no effect. Other `declaim`
entries are accepted and ignored. Without declarations the emitted code is
unchanged.

### Type hints: ^T

In `defn`, `defn-`, `defun` and `defmethod` a symbol that starts with `^` is a type hint, as in Clojure. It is
read as one symbol (`^double-float`); a bare `^` is still the power operator.

```clojure
(defn half ^double-float [n] (/ n 2.0))             ; the result is asserted Float64
(defn add ^fixnum [^fixnum a ^fixnum b] (+ a b))    ; ::Int parameters and an Int result
(defn ^double-float half2 [n] (/ n 2.0))           ; the hint may also precede the name
(defn ar ([x] (ar x 10)) (^fixnum [x y] (+ x y)))   ; with several arities: one hint per clause
```

- A hint before the parameter vector (or the name) is the return type: the same check as
  `declaim ftype`, a `TypeError` if the body gives another type. With a docstring it goes
  after the string: `(defn f "doc" ^fixnum [x] ...)`.
- A hint before a parameter is `(n fixnum)`, that is `n::Int`: a wrong argument is a `MethodError`.
  `fn` takes the same hints, and `^R` before the vector (or the name) is its result type:
  `((fn ^fixnum [x] (* x 2)) 4)`, `(fn ^fixnum fact [n] ...)`.
- A hint before a binding name in `let`, `let*` and `loop` types the local, in place of
  `(declare (type T x))`. The init is converted on assignment, so an accumulator that starts
  as an `Int` stays a `Float64` (no `Union`):
  ```clojure
  (let [^double-float s 0 n 1] ...)
  (loop [^double-float s 0 i 0] (if (< i 3) (recur (+ s 1) (inc i)) s))   ; => 3.0
  ```
- A hint is any specifier of the [type table](#declaim-ftype-and-optimize), including `defstruct`
  names. `^*` and `^t` add no assertion.
- A compound type is written with a bare `^` before the list: `^(vector double-float) v`,
  `^(or fixnum null)`. A bare `^` followed by anything else is still the power operator.
- A `declaim ftype` for the same name keeps its parameter types; the hint sets the result.
- After `&optional` and `&key` the hint goes before the name or before the `(name default)` pair:
  `(defn f [x &optional ^fixnum (y 10) &key ^double-float (k 1.5)] ...)`. An optional typed
  parameter with no default is `nil` when omitted, so its type admits `Nothing`. After `&rest`
  the hint types each extra argument (`& ^fixnum xs`).
- `(declaim (optimize (safety 0)))` turns the result check off, as for `ftype`.

The hint is the canonical way to write a type, and the other forms stay accepted:

| What | Hint | Equivalent forms |
|------|------|------------------|
| Parameter | `^T x` | `x::T`, `(x T)`, `(:: x T)` |
| Result | `^R` before the vector | `(declaim (ftype (function (A) R) f))`, `(the R form)` |
| Local (`let`, `let*`, `loop`) | `^T x` before the name | `(declare (type T x))` |
| `defmethod` specializer | `^T x` | `((x T))` |
| `defmethod` on a value | `^(eql v) x` | `((x (eql v)))` |

`x::T` is kept for code that is close to Julia. `declare`, `the` and `declaim` are still the
forms for a type that is not at the definition (`the` on one value, `declaim ftype` ahead of a
`defun`).

| CL | Julia |
|----|-------|
| `t` | `Any` |
| `null` | `Nothing` |
| `fixnum` | `Int` |
| `integer`, `bignum` | `Integer`, `BigInt` |
| `real`, `number`, `rational`, `ratio` | `Real`, `Number`, `Rational`, `Rational` |
| `float` | `AbstractFloat` |
| `double-float`, `long-float` | `Float64` |
| `single-float`, `short-float` | `Float32` |
| `string`, `character`, `symbol`, `keyword` | `String`, `Char`, `Symbol`, `Symbol` |
| `boolean`, `function`, `hash-table` | `Bool`, `Function`, `Dict` |
| `complex`, `unsigned-byte` | `Complex`, `UInt` |
| `vector`, `array`, `simple-vector` | `Vector`, `Array`, `Vector{Any}` |
| `(vector double-float)` | `Vector{Float64}` |
| `(simple-array double-float (*))` | `Vector{Float64}` |
| `(simple-array double-float (* *))` | `Matrix{Float64}` |
| `(array T)` or `(array T 3)` | `Array{T}`, `Array{T,3}` |
| `(complex double-float)` | `Complex{Float64}` |
| `(or fixnum null)` | `Union{Int,Nothing}` |

In `(array T dims)` and `(simple-array T dims)`, `dims` is a rank or a list of
sizes (`(* *)` is rank 2); the size values are not checked.

Julia types pass through: `Int`, `Vector`, `Mod:Type`, and `(Vector Float64)` for
`Vector{Float64}`. An unknown specifier is not an error: Lia prints a warning
and uses `Any`.

`declare` types are Julia annotations: `x::T` on a parameter dispatches and
checks, on a local it converts on assignment. A wrong type at call time is
Julia's `MethodError`; a wrong return type under `declaim` `ftype` is a `TypeError`.

### defgeneric and defmethod

`(defmethod area ((s circle)) ...)` becomes the Julia method `area(s::Circle)`;
dispatch is Julia's multiple dispatch, so several parameters can be specialized:
`(defmethod f ((x fixnum) (y string) z) ...)` is `f(x::Int, y::String, z)`.

```lisp
(defmethod area ((s circle)) (* pi (* (:r s) (:r s))))
(defmethod area ((s square)) (* (:side s) (:side s)))
(area 3)   ; MethodError: no method matching area(::Int64)
```

- A specializer is a CL type (`fixnum`, `(vector double-float)`, see Types),
  `t` for `Any`, `nil` for `Nothing`. A lowercase user name becomes CamelCase
  (`circle` → `Circle`, `my-shape` → `MyShape`); `Foo` and `Mod:Foo` pass through.
- Only required parameters are specialized; `&optional`, `&key` and `&rest`
  follow as usual.
- A specializer wins over a `declare` on the same parameter. A `declare` on
  an unspecialized parameter works as in `defun`.
- Type hints, as in `defn` (see [Type hints](#type-hints-t)): `^T x` in the parameter vector is the
  specializer `(x T)`, and `^R` before the vector (or the name) is the result type, checked
  as in `declaim ftype` (a `TypeError`). It also works with `eql` methods and with a qualified
  name (`Base:+`).
  ```clojure
  (defmethod area ^double-float [^circle s] (* 3.14 (circle-r s) (circle-r s)))
  (defmethod Base:+ ^pt [^pt a ^pt b] (make-pt :x (+ (pt-x a) (pt-x b)) :y (+ (pt-y a) (pt-y b))))
  ```
- A docstring and an empty body are accepted (an empty body returns `nil`).
- `(defgeneric name (params) [doc])` is optional: it only declares the
  function (`function name end`). Repeating it, or writing it after the
  methods, keeps the methods already defined.
- Calling with no matching method raises Julia's `MethodError`, which names
  the function and the argument types.
- `(eql v)` specializes on a value: `(defmethod f ((x (eql :a))) ...)`,
  `(eql 1)`, any number of parameters. Julia dispatches on types only, so an
  `eql` method registers its body in a table and defines a dispatcher
  `f(x::Symbol)` (the type of `v`) that looks the value up (one `Dict` lookup
  per call; `1` and `1.0` are different values) and, on a miss, falls back to
  the general method (the same signature with `t` in place of the `eql`s), or
  `MethodError` if there is none. Limits: a general method specialized on
  exactly the dispatcher's type is replaced by the dispatcher: `(x symbol)`
  next to `(eql :a)`, or `(x fixnum)` next to `(eql 5)` (then `(g 6)` is a
  `MethodError`, not the `fixnum` method). Put the fallback on `t`.
  `eql` cannot be combined with `&optional`/`&key`/`&rest` (`CompileError`).
  Strings in `eql` compare by value.
  In the Clojure style the specializer is `^(eql v) x`: `(defmethod color [^(eql :red) x] ...)`.
  The list form `((x (eql :red)))` is the same.

  ```lisp
  (defmethod color ((x (eql :red))) "ff0000")
  (defmethod color ((x (eql 1))) "one")
  (defmethod color (x) "unknown")
  (color :red)   ; "ff0000"
  (color 1)      ; "one"
  (color 1.0)    ; "unknown"
  ```
- A qualified name extends a function of another module: `(defmethod Base:+
  ((a ponto) (b ponto)) ...)` defines `Base.:+(a::Ponto, b::Ponto)`, so
  `(+ p1 p2)` dispatches on `Ponto` and `(+ 1 2)` is untouched; `Mod:f` and
  dotted paths (`Base.Math:sin`) work the same, and `eql` methods too. The
  function must already exist in that module. `(defgeneric Base:+ (a b))`
  is accepted and does nothing (there is nothing to declare). A qualified
  generic keeps the usual call rules: a trailing `:k v` is still read as a
  Julia keyword argument.
- Not supported: the `:before`/`:after`/`:around` qualifiers raise
  `CompileError`. `call-next-method` is not implemented:
  it compiles, then fails with `UndefVarError` when called. `defclass` does
  not exist.
- Calling a method by keyword (`(f x :y 5)`) waits on Julia keyword-argument
  calls from Lisp.

### defstruct

```lisp
(defstruct ponto (x 0.0 :type double-float) y)
(make-ponto :x 1.5 :y 2)   ; keywords; omitted slots take their default (nil)
(ponto-x p)  (ponto-p p)
```

It defines a Julia `struct Ponto` (CamelCase of the name) with typed fields
(slot `:type` goes through the type table), the constructor `make-NAME`, the
accessors `NAME-SLOT` and the predicate `NAME-p`. The name works as a type:
`(p::ponto ...)`, `(the ponto x)`. Options: `^:mutable` before the name, `(defstruct ^:mutable ponto x)`,
makes `setf` of the accessors legal (the list form `(ponto (:mutable t))` is the same);
`^:const` before a slot makes it constant, `(defstruct ^:mutable p ^:const id name)`, in place of
`:read-only t`; `(:conc-name prefix)` changes the accessor prefix. A flag in any other form is a
`CompileError`.
`:include` is not supported. A wrong field type is Julia's `MethodError`.
Julia cannot redefine a struct with a different shape in the same session:
Lia raises a `CompileError` (restart the REPL); an identical redefinition is fine.

### setf

Accepted places:

```lisp
(setf x 10)                          ; variable
(setf (aref v 2) 9)                  ; v[2] = 9
(setf (gethash :a table) 1)         ; table[:a] = 1
(setf Mod:campo 3)                   ; qualified field
(setf (ponto-x p) 1.0)               ; struct accessor (mutable only)
```

`aref` indices are Julia's, starting at 1. A `setf` inside a `defun`, `let` or
`lambda` on a global declared by `defvar`/`defparameter` assigns to the global:

```lisp
(defvar n 1)
(defun bump () (setf n (+ n 1)))
(bump) n         ;=> 2
```

## Special variables

By default Lia's variables are lexical, like Julia's. A variable declared
**special** has dynamic scope: a `let` rebinds it for everything called inside
the `let`, including other functions, and the old value comes back when the
`let` ends, even through an error.

```lisp
(declaim (special *depth*))
(defvar *depth* 0)
(defun show () *depth*)

(let ((*depth* 5)) (show))    ;=> 5
(show)                        ;=> 0
```

- The declaration is `(declaim (special *x*))`, and it must come **before**
  the `defvar` or `defparameter`. A `defvar` alone makes an ordinary global,
  and rebinding it with `let` is lexical: functions defined outside do not
  see the new value. A `(declare (special ...))` inside a body is ignored.
- `let` binds in parallel and `let*` in sequence, as always; both rebind a
  special dynamically. A parameter with the same name as a special is a
  lexical variable.
- `(setf *x* v)` inside a `let` changes only that binding; outside any `let`
  it changes the global value. `defvar` does not redefine a special that has a
  value, `defparameter` does.
- Tasks started inside the `let` (`Threads.@spawn`) see its value.
- Cost: a special is a Julia `ScopedValue`. Each read goes through the
  `ScopedValue` and a box of type `Any`, so Julia cannot infer its type, and
  each rebinding allocates. Use specials for configuration, not inside hot
  loops; ordinary variables are unchanged.
- In ahead-of-time compilation ([aot.md](aot.md)) each `.lisp` file needs its
  own `declaim` before it uses the variable.

## block, return-from and return

`(block name f...)` names a body, and `(return-from name value)` leaves it
at once with `value`. `(return v)` is `(return-from nil v)`; `dotimes`,
`dolist`, `while` and `loop` each have a `nil` block (`do` and `do*` do not:
wrap them in `(block nil ...)`), and a `defun` has a block with its own name.

```lisp
(defun find-first (pred v)
  (dolist (x v) (when (pred x) (return-from find-first x)))
  nil)

(block outer
  (dotimes (i 3)
    (dotimes (j 3)
      (when (= (* i j) 2) (return-from outer (tuple i j))))))   ;=> (1, 2)
```

The limit: `return-from` only works in the **same body** as its `block`. Inside
a `lambda` (or a nested `defun`) it cannot leave a block outside it, because
the jump is compiled to a Julia `@goto`/`return`, not to an exception. That
is a `CompileError` ("block is outside the enclosing lambda"), as is a name
with no block. To leave from inside a callback, use `handler-case` or
`restart-case` instead. `return-from` does run `unwind-protect` cleanups on its way out.

Known bug: a `return-from` or `return` that leaves a `let` rebinding a
[special variable](#special-variables) does not work. Inside a `defun` the
`let` is left but the function goes on (the value is lost); elsewhere Julia
reports `label ... referenced but not defined`. Do the `return-from` outside
that `let`.

## Multiple values

`(values a b ...)` returns several values, as a Julia `Tuple`; one value is
the value itself, and `(values)` is `nil`. Julia functions that return tuples
(`divrem`, `fldmod`) and factorizations (`eigen`, `svd`, `lu`, `qr`) count as
multiple values too.

```lisp
(multiple-value-bind (q r) (divrem 17 5) (tuple q r))   ;=> (3, 2)
(multiple-value-list (values 1 2 3))                    ;=> [1, 2, 3]
(nth-value 1 (values 10 20))                            ;=> 20
(multiple-value-call + (values 1 2) (values 3))         ;=> 6
(multiple-value-bind (vals vecs) (eigen m) ...)
```

`multiple-value-bind` binds missing values to `nil` and drops the extra ones.
`nth-value` counts from 0 and gives `nil` out of range. A function that
returns several values can be called as an ordinary one: the caller gets the
tuple.

## Destructuring

`destructuring-bind` takes a list or vector apart by a pattern, as in Common Lisp. The
sequence can be a vector, a tuple or a list; patterns nest, and `&optional`, `&rest` (or
Clojure's `&`) work as in a parameter list. `nil` and `_` skip an element.

```lisp
(destructuring-bind (a (b c) &optional (d 0) &rest r) [1 [2 3] 4 5 6]
  [a b c d r])                                  ;=> [1, 2, 3, 4, [5, 6]]
(destructuring-bind [x _ z] [1 2 3] (+ x z))    ;=> 4
```

`destructuring-bind` is strict: a missing required element, or an extra one when the
pattern has no `&rest`, raises an `ArgumentError` that names the pattern. An `&optional`
element is `nil` when missing, or its default `(var default)`; the default can use the
earlier variables. `&rest` is a `Vector` of what is left (empty when nothing is); it can itself be
a pattern, `(a &rest (b c))`.

The binding forms take the same patterns, in the place of a name. There the match is
lenient, as in `loop`: a missing element is `nil` and the extra ones are dropped.

```lisp
(let [[a b] [1 2]] (+ a b))                     ; a pattern in a [name value ...] vector
(let* [[a b] [1 2] c (+ a b)] c)                ;=> 3
(let (((a b) [1 2]) (c 3)) [a b c])             ; the list form: ((pattern init) ...)
(dolist [(k v) pairs] (print k v))              ; the pattern in place of the variable
(dolist [[k [x y]] items] ...)
```

`let` evaluates every init before binding anything, patterns included. In the flat
`[name value ...]` form a `(a b)` list is a name with an init, so write a pattern there as a
vector, `[a b]`. A pattern cannot bind a special variable. For `loop`'s own patterns see [loop.md](loop.md).

## Files

```lisp
(with-open-file (s "out.txt" :direction :output)
  (write-line "first" s)
  (format s "~a~%" 2))

(read-file "out.txt")      ;=> "first\n2\n"
(read-lines "out.txt")     ;=> ["first", "2"]
(with-open-file (s "out.txt") (read-line s))   ;=> "first"
(write-file "out.txt" "x") ; replaces the contents
```

`(with-open-file (s path [:direction d] [:if-exists e] [:if-does-not-exist x])
body...)` opens `path`, binds the stream to `s` and always closes it, even on
an error. `:direction` is `:input` (the default), `:output` or `:append`.
`:if-exists` is `:supersede` (the default), `:append`, `:overwrite`,
`:error` or `nil`; `nil` makes the form return `nil` without writing.
`:if-does-not-exist nil` does the same for a missing input file; otherwise a
missing file is a Julia `SystemError` naming it. Relative paths are relative
to the process's working directory. The functions are in [core.md](core.md#files).

## Extending setf

`setf` is open for new places in two ways:

```lisp
;; 1. defsetf: (defsetf accessor updater); (setf (acc args...) v) calls
;;    (updater args... v)
(defsetf box-val set-box-val)
(setf (box-val b) 5)

;; 2. a function named (setf accessor), with the new value first
(defun (setf reg) (v k) (setf (gethash k table) v))
(setf (reg :a) 3)
```

`defsetf` takes only this short form. `define-setf-expander` and the long
`defsetf` form are not supported (a `CompileError` that names the
alternatives). `incf` and `decf` work on any place; the subforms of the place
are evaluated twice.

## Julia interop

Julia values, functions, types and modules are used by name, with no wrapper:

```lisp
pi                          ;=> π
(parse Int "42")            ;=> 42     Int is the type, as a value
(Base.Math:sin 1.0)         ; Mod:name, with a dotted module path
Base.Math:pi                ; a value in a module
(map Base:abs [-1 2])      ; a function as a value
```

- `Mod:name` and `A.B:name` refer to `name` inside the module. The name is kept
  as written (it does not go through the kebab-case rule for variables of the
  environment).
- Types are values: `Int`, `Float64`, `Mod:Type`. A call such as `(Float64 3)` or
  `(parse Float64 "1.5")` works as in Julia.
- `(julia-type spec)` returns the Julia type of a CL [type specifier](#types), as
  a value. Parametric types go through it, since `{}` is a `Dict`:

```lisp
(julia-type (vector double-float))             ;=> Vector{Float64}
(julia-type (simple-array double-float (* *))) ;=> Matrix{Float64}
(julia-type fixnum)                            ;=> Int
(isa v (julia-type (vector double-float)))
```

  It takes exactly one argument; otherwise it is a `CompileError`.
- A symbol with no definition, plain or `Mod:name`, raises `UndefinedSymbolError`
  with the name and, when known, the module:

  ```
  UndefinedSymbolError: undefined symbol: undefined_name (in Main)
  ```

  The name is shown in snake_case, as Julia sees it. Julia's own errors
  (`BoundsError`, `DomainError`, `MethodError`...) are not changed.

### Loading Julia modules

```lisp
(import-julia LinearAlgebra :as la)   ; alias: (la:norm v) is LinearAlgebra.norm(v)
(import-julia LinearAlgebra)          ; (LinearAlgebra:norm v)
(using LinearAlgebra)                 ; brings the exported names in
(using LinearAlgebra (normalize))     ; only the listed names
```

They apply to the current environment/file (there is no `ns`). A missing module
raises `ModuleLoadError` naming it. Module names are literal (`A.B` allowed).

## Broadcasting

`mapv` and `(map 'vector ...)` apply a function element by element, using
Julia's dot syntax:

```lisp
(mapv + [1 2 3] [10 20 30])        ;=> [11, 22, 33]    (+).(a, b)
(mapv sin x)                         ; sin.(x)
(map 'vector f a b)                  ; f.(a, b), same as (mapv f a b)
(mapv + [1 2 3] 1)                  ;=> [2, 3, 4]       scalar is broadcast
(mapv + [1 2] (mapv * [3 4] [5 6]))   ;=> [16, 26]
```

- The function can be an operator, a Julia function, a local or a `lambda`:
  `(mapv (lambda (x) (* x x)) [1 2 3])`. `=` and `/=` stand for `==` and `!=`.
- Nested calls fuse into a single loop, as in Julia.
- Works with matrices: `(mapv + (matrix [[1 2] [3 4]]) 1)` gives `[2 3; 4 5]`.
- Incompatible sizes give Julia's `DimensionMismatch`.
- Scalars only do not error: `(mapv + 1 2)` is `3`.
- `(map f coll)`, without `'vector`, is still Julia's `map`. Another result
  type, such as `(map 'list ...)`, is a `CompileError`; so is `(mapv f)` without
  a collection.

## Macros

`defmacro` defines a function called at compile time with the **unevaluated**
forms; what it returns is compiled in place of the call.

```lisp
(defmacro unless2 (c a b) `(if ~c ~b ~a))
(unless2 false 1 2)    ;=> 1
```

- Quasiquote: `` ` `` with `~` (inserts the value) and `~@` (inserts the elements
  of a list; `nil` inserts nothing). Nested quasiquotes are accepted.
- **Macros are not hygienic**, as in Common Lisp: the compiler renames nothing.
  For a temporary variable inside the macro, use `gensym`.
- A local with the same name shadows the macro.
- The macro body runs at definition time. Errors inside it only show up on
  expansion.
- From the Lia REPL (or any Lisp code), `(compile-form '(+ 1 2))` returns the
  `Expr` that `compile_form` produces for the form in the current environment,
  without evaluating it; the REPL prints it as `:(1 + 2)` (see `repl.md`).
- `macroexpand_form(form, env)` expands the top-level macro until it is no longer
  a macro call.
- Calling a macro with the wrong number of arguments is a `CompileError`.

## Known limitations

- `(let ((t 1)) t)` ignores the binding of `t`: `t` is always `true`.
- `(+)` with no arguments fails: Julia has no `+()`.
- `~@` accepts a value that is not a list (`~@5` becomes the element `5`).
- `(map)` with no arguments leaks Julia's `MethodError` instead of `CompileError`.


## match

`(match scrutinee pattern expr ... [:else expr])` is a macro of the core. It expands into a `let`
that evaluates the scrutinee once, and a `cond`, that is, a chain of `if`/`elseif`: no runtime
machinery, so it costs what the hand-written conditional costs (`bench/match_bench.jl` measures the
two side by side). A pattern is:

| Pattern | Matches |
|---------|---------|
| `_` or `t` | anything, binds nothing |
| a symbol | anything, and binds the symbol to the value in the expression |
| `(or p1 p2 ...)` | any of the alternatives (a symbol inside an `or` matches anything and binds nothing) |
| a literal: number, string, character, `:keyword`, `nil`, `true`/`false` | a value `==` to it |

```lisp
(match n
  0          :zero
  (or 1 2 3) :few
  x          (* x 2))          ; the symbol binds

(match [a b]                    ; several scrutinees: a vector of patterns per clause
  [0 _]  :first-zero
  [x 0]  x
  :else  nil)
```

Without a matching clause and without `:else` the value is `nil`. There is no destructuring of
vectors or dictionaries in patterns (a `[...]` or `{...}` pattern is a compile error).
