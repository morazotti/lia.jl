# Lia and LispSyntax.jl

[LispSyntax.jl](https://github.com/swadey/LispSyntax.jl) is a Julia package that translates a
Clojure-like S-expression syntax into Julia expressions. Lia does the same job at its core: both
read S-expressions, build Julia `Expr` values and let Julia's compiler run them. They differ in
how much language sits on top of that translation.

The LispSyntax.jl side of this page comes from its README (master branch, read on 2026-12-20).
The Lia side was checked against this repository.

## Scope

LispSyntax.jl describes itself as "an alternative S-expression-like syntax for julia, not an
implementation of clojure or lisp": the semantics are Julia's. Lia is a dialect with its own
rules (Lisp-1, Clojure's `[ ]` binding lists and `cond`, Common Lisp's `setf`, `loop`, conditions
and `defmethod`) that compiles to Julia, and a toolchain around it.

| | LispSyntax.jl | Lia |
|---|---|---|
| Form | a Julia package | a language: `bin/lia`, `.lia` files, REPL, server, Emacs mode |
| Entry point | `lisp"(...)"` string macro, `LispSyntax.init_repl()` | `bin/lia file.lia`, `bin/lia -e`, `eval_string(src, env)`, `@include_lisp` |
| Ahead of time | not mentioned | `lia compile` writes `.jl` modules ([aot.md](aot.md)) |
| Namespaces | listed as TODO (modules) | `ns`, `require`, `u/f` ([namespaces.md](namespaces.md)) |

## Same code, both sides

The README example of LispSyntax.jl:

```julia
lisp"(defn fib [a] (if (< a 2) a (+ (fib (- a 1)) (fib (- a 2)))))"
lisp"(fib 30)"   # 832040
```

The same definition is valid Lia and runs from a file or the REPL:

```lisp
(defn fib [a] (if (< a 2) a (+ (fib (- a 1)) (fib (- a 2)))))
(fib 30)   ; 832040
```

## Differences

The differences below are the ones LispSyntax.jl lists under "Notable Differences" and "TODO".

| Topic | LispSyntax.jl | Lia |
|---|---|---|
| Symbol names | Julia's rules: no `-`, `*`, `/`, `?` | `meu-nome` is the Julia variable `meu_nome` (kebab-case becomes snake_case) |
| Globals inside functions | declared with `(global symbol*)` | a `def`ed global is used and assigned with `setf` directly |
| Destructuring | not implemented | `(let [[a b] [1 2]] ...)`, `destructuring-bind`, in `loop` and `dolist` |
| `loop`/`recur` | not implemented | `(loop [i 0] ... (recur ...))` and Common Lisp's `loop` ([loop.md](loop.md)) |
| Types | not implemented | `declare`, `the`, `(x type)` parameters ([types.md](types.md)) |
| Methods and structs | not implemented | `defmethod` (with `eql`), `defstruct` |
| Exceptions | TODO | `handler-case`, `handler-bind`, restarts ([conditions.md](conditions.md)) |
| Varargs and keywords | TODO | `&rest`, `&`, `&optional`, `&key` |
| Dynamic scope | not mentioned | special variables over `ScopedValue` |
| Macros | translated to Julia macros, called as `(@macro expr)`; hygienic by default, `esc` to opt out | `defmacro` with quasiquote and `gensym`, called as an ordinary form; not hygienic, as in Common Lisp ([macros.md](macros.md)) |
| Julia macros and string macros | `(@r_str "a+")` | the same: `(@r_str "a+")`, `(@time (f x))` |
| `import` | `(import package*)` maps to `using` | `(using X)`, `(import-julia X)`, `Mod:name` for qualified access; packages come from the user's environment ([packages.md](packages.md)) |
| Named functions | `defn` becomes a Julia `function` | `defn` becomes a Julia `function`; `defn` with several arities defines one method per arity |

## Data

Both use Julia's own values: a vector `[1 2 3]` is a Julia `Vector`, and calling a Julia function
needs no conversion. In Lia a list `(f a b)` is an `Expr(:list, ...)`, so a quoted list is that `Expr` and
not a vector, and `{:k 1}` is a `Dict` ([reader.md](reader.md)).

## Performance

Both hand the generated `Expr` to Julia's JIT, so typed, type-stable code runs at Julia's speed.
Lia has a benchmark of its own ([perf-bench.md](perf-bench.md)): optimized code (`declare`d types,
typed vectors) is at or near parity with Julia in most cases, while idiomatic code over
`Vector{Any}` is slower. LispSyntax.jl was not measured.
