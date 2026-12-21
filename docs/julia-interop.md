# Julia interop

Lia runs on Julia, so Julia's functions, values, types and modules are used by
name, with no wrapper and no FFI. This guide collects what you need to call into
Julia from Lia code. The reference for each form is in the [compiler](compiler.md)
and [core](core.md) docs.

## Qualified names: `Mod:name`

`Mod:name` is `name` inside the module `Mod`; a dotted path works too. Types and
values are used the same way as functions:

```lisp
(Base.Math:sin 1.0)      ;=> 0.8414709848078965
Base.Math:pi             ;=> π
(Base:+ 1 2)             ;=> 3
(parse Float64 "1.5")    ;=> 1.5     Float64 is a value
(map Base:abs [-1 2])   ;=> [1, 2]  a function as a value
```

`a.b` reads a field: after `(defstruct pt x y)` and `(setq p (make-pt :x 1 :y 2))`,
`p.x` is `1`. Julia macros keep their `@`: `(@time (+ 1 2))`.

`defmethod` accepts a qualified name to extend a Julia function with your own types:
`(defmethod Base:+ ((a ponto) (b ponto)) ...)` makes `(+ p1 p2)` dispatch on `Ponto`
(see [defgeneric and defmethod](compiler.md#defgeneric-and-defmethod)).

A name that does not exist raises `UndefinedSymbolError`, naming the symbol and the
module (`nope (em LinearAlgebra)`).

## Loading modules: `jl-require`

Modules outside `Base` are loaded with `jl-require`, which takes the same specs as
`require` ([namespaces.md](namespaces.md)). It applies to the current environment or file, and the
module must be installed in your Julia project:

```lisp
(jl-require [LinearAlgebra :as la])
(la:norm [3.0 4.0])                          ;=> 5.0
(la:dot [1.0 2.0] [3.0 4.0])                ;=> 11.0

(jl-require Statistics)                      ; no alias: use the module name
(Statistics:mean [1.0 2.0 3.0])              ;=> 2.0

(jl-require [LinearAlgebra :refer [normalize]]   ; only the listed names come in
            [Statistics :as st :refer :all])     ; every export comes in
(normalize [3.0 4.0])
```

A spec is `Mod` or `[Mod option...]`, with `:as alias` (`(la:norm v)` is `LinearAlgebra.norm(v)`) and
`:refer [names]` or `:refer :all`. As in `require`, nothing comes in unqualified unless `:refer`
asks for it. In a namespace the same specs go in the `:require-jl` clause:

```lisp
(ns my.app
  (:require [my.util :as u])                      ; a Lia namespace
  (:require-jl [LinearAlgebra :as la :refer [normalize]] Statistics))   ; a Julia module
```

`using` is an alias of `jl-require` (it is not a clause of `ns`). `(using Mod)` keeps Julia's meaning,
the exported names come in, and `(using Mod (a b))` brings only `a` and `b`; `(using [Mod ...])` with a
vector is a `jl-require` spec. `(import-julia Mod :as m)` still works and is `(jl-require [Mod :as m])`.

A missing module raises `ModuleLoadError` with its name. Module names are literal
(not evaluated); `A.B` is allowed.

## Keyword arguments

A call that ends in `:k value` pairs passes them as Julia keyword arguments:
`(f a b :k v)` is `f(a, b; k=v)`.

```lisp
(sort [3 1 2] :rev t)                 ;=> [3, 2, 1]
```

The keyword section starts at the **first literal keyword** among the arguments, so
a keyword you mean as a value must be quoted:

```lisp
(isa :a Symbol)     ; MethodError: :a started the keyword section, as isa(; a=Symbol)
(isa 'a Symbol)     ;=> true
```

See [Keyword arguments in calls](compiler.md#keyword-arguments-in-calls) for the
exact rules.

## Types

Julia types are values (`Int`, `Float64`, `Mod:Type`). Parametric types are written
with `julia-type` and a Common Lisp type specifier, because `{}` is a `Dict`:

```lisp
(julia-type (vector double-float))             ;=> Vector{Float64}
(julia-type (simple-array double-float (* *))) ;=> Matrix{Float64}
(isa 1 (julia-type fixnum))                    ;=> true
```

## Values crossing the boundary

The reader gives you `Vector{Any}` and `Dict{Any,Any}` in some places (for example
the result of `mapcar`, or data from Julia), which are slow and rejected by many
APIs. Nothing is converted implicitly; convert where you need to:

| Lia | Julia |
|---|---|
| `nil` | `nothing` (`(isnothing nil)` is `true`) |
| `:a` | `Symbol` `:a` (`'a` is the same symbol) |
| `[1 2 3]` | `Vector` |
| `{:a 1}` | `Dict` |

```lisp
(la:norm (narrow (widen [3.0 4.0])))       ;=> 5.0
(coerce [1 2] '(vector double-float))      ;=> [1.0, 2.0]
```

`narrow` types a `Vector{Any}` or `Dict{Any,Any}` with the smallest common type,
`widen` goes back, and `coerce` takes a type specifier. Details and limits (for
example `(coerce 1.5 'single-float)` is still `Float64`) are in
[core](core.md#conversion-at-the-boundaries).

## Errors

- `UndefinedSymbolError`: unknown name, plain or `Mod:name`.
- `ModuleLoadError`: `jl-require`, `using`, `import-julia` or `:require-jl` of a module that is not installed.
- Julia's own errors (`MethodError`, `BoundsError`, `DomainError`,
  `DimensionMismatch`...) come through unchanged.

## Limits

- No method-call syntax on objects (`(.foo obj)`); call the function: `(foo obj)`.
- `(using Mod (missing-name))` only warns; it does not fail.
- Parametric types cannot be written inline (`Vector{Float64}`): use `julia-type`.
