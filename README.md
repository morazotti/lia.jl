# Lia
![a](assets/logo.webp)
A **Clojure-like** Lisp on top of the Julia engine, designed for
scientific programming. Lia is a **Lisp-to-Julia compiler**: it reads Lisp
text, turns it into Julia expressions and lets Julia compile and run them.
There are no data structures of its own: vectors, matrices and dictionaries are
Julia's (mutable, with Julia's indices), so the code runs at Julia speed and uses Julia's libraries.

> Status: v2. What is left out is listed in [What does not exist in
> v2](#what-does-not-exist-in-v2).

## Installation

Requirements: [Julia](https://julialang.org/downloads/) (tested with 1.13).
There are no other dependencies.

### Installer (outside a checkout)

Until Lia is in the Julia registry, `install.sh` installs it under a prefix
(default `~/.local`): it clones the repository into `PREFIX/share/lia`, runs
`Pkg.instantiate`/`precompile` and links `PREFIX/bin/lia`.

```
git clone https://github.com/morazotti/lia.jl.git && ./lia.jl/install.sh
export PATH="$HOME/.local/bin:$PATH"     # if it is not there yet
lia -e '(+ 1 2)'
```

Options: `--prefix DIR` (or `LIA_PREFIX`), `--repo URL_OR_PATH` (or `LIA_REPO`),
`--ref REF` (branch/tag/commit; or `LIA_REF`). It needs `julia` (>= 1.10, set
with `LIA_MIN_JULIA`) and `git`, runs from any directory, and running it again
updates the installation. To remove it: `./install.sh --uninstall` (with the
same `--prefix`).

### From a checkout

```
git clone https://github.com/morazotti/lia.jl.git lia
cd lia
julia --project -e 'using Pkg; Pkg.test()'    # optional: runs the test suite
```

To use `lia` from any folder, put `bin/` on your `PATH` (or symlink
`bin/lia`):

```
export PATH="$PWD/bin:$PATH"
```

The first run compiles the package and takes a few seconds.

## Usage

```
bin/lia                 # REPL (multi-line input, history in ~/.lia_history, *1 *2 *3 *e)
bin/lia file.lia        # runs the file (.lisp also accepted; .lia wins for a bare `(load "x")`) (errors: file:line[:column])
bin/lia -e '(+ 1 2)'    # evaluates an expression
bin/lia -i file.lia       # runs it and enters the REPL
bin/lia new NAME        # project skeleton: NAME/{Project.toml,src/main.lia,...} (see docs/repl.md)
bin/lia --env=DIR ...   # user package environment (see below)
bin/lia --read-eval file.lisp   # allows #. in files (off by default; see docs/reader.md)
bin/lia --server [PORT] # nREPL-like server for editors (see docs/server.md)
```

Emacs: `emacs/lia-mode.el` is a major mode with an interactive REPL, completion
and documentation (see [docs/emacs.md](docs/emacs.md)).

Exit with `:quit`, `(exit)` or Ctrl-D. In a terminal the REPL already has line
editing (arrows, history, Ctrl-A/E/R), without `rlwrap`, and `\alpha<TAB>`
becomes `α`. Details in [docs/repl.md](docs/repl.md).

An example. Save it as `ciencia.lia`:

```clojure
(def x [1.0 2.0 3.0 4.0])
(def y (mapv * 2 x))                     ; broadcasting: 2 .* x
(println (dot x y))                      ; 60.0
(println (mean y))                       ; 5.0

(defn normaliza [v] (mapv / v (norm v)))
(println (normaliza [3.0 4.0]))          ; [0.6 0.8]

(let [m (matrix [[1.0 2.0] [3.0 4.0]])]
  (setf (aref m 1 1) 10.0)               ; mutates m; Julia indices, starting at 1
  (println (det m)))
```

There are more programs in `test/programs/`, each with its expected output.

In the REPL:

```
lia> (defn dobro [x] (* 2 x))
dobro
lia> (dobro 21)
42
lia> (mapv dobro [1 2 3])
[2 4 6]
```

### User packages (like a venv)

`(jl-require X)` (or `(using X)`, its alias) loads packages from the **user's
environment**: the one Lia was called in, like a Python venv. The first that
exists wins:

1. `--env=DIR` (it must be the first argument);
2. the `JULIA_PROJECT` directory (or `Project.toml` file);
3. a `Project.toml` (or `JuliaProject.toml`) in the current directory (parent
   directories are not searched);
4. Julia's global environment (`@v#.#`), shared with plain Julia. Having no
   environment is not an error.

Lia's own `Project.toml` and `Manifest.toml` are never touched. Lia's
environment comes first, so on a version conflict for the same package, Lia's
version wins. Manage packages from Lisp with `(lia--add Plots)`, `(lia--rm
Plots)`, `(lia--status)`, `(lia--update)`, `(lia--instantiate)`,
`(lia--resolve)` and `(lia--env)`. Details in [docs/packages.md](docs/packages.md).

### Using it as a Julia library

```julia
using Lia
env = new_env()
eval_string("(+ 1 2)", env)         # => 3
read_string("(+ 1 2)")              # => the form (+ 1 2), as data
compile_form(read_string("(+ 1 2)"), env)   # => the generated Expr: :(1 + 2)
load_file("programa.lisp", env)     # runs a file, one top-level form at a time
```

## The dialect

### Lisp-1, with Julia's variables

Lia is **Lisp-1**: functions and variables live in the same namespace, as in
Scheme and in Julia. There is no `funcall` or `(function f)`: a function is an
ordinary value, passed around and called by name.

```lisp
(defn aplica [f x] (f x))
(aplica sin 0.0)          ; no funcall, no #'
```

The reason: Julia is Lisp-1, and each Lisp name becomes a Julia variable
directly, with the lexical scope of Julia's `let`. A Lisp-2 would require a
second name table with no counterpart in the generated code. For compatibility
with Common Lisp sources, `#'f` is accepted and read as `f`.

### kebab-case becomes snake_case

Lisp writes names in **kebab-case**; when generating Julia code, a `-` between
alphanumeric characters becomes `_`. So `meu-nome` is the Julia variable
`meu_nome`, and `remove-if` is the function `remove_if`.

**Write in kebab-case and avoid `snake_case` in Lisp.** `meu_nome` and
`meu-nome` give the same Julia variable and collide; only kebab-case is the
dialect's style.

### Reader

The reader is case-sensitive and accepts Unicode (`α`, `x₁`), `!` and dotted
operators (`.+`) in symbols.

| Text | Result |
|-------|-----------|
| `:alpha` | the `Symbol` `:alpha` |
| `Plot:plot` | `Plot.plot` (qualified module access) |
| `x::T` | type annotation |
| `^fixnum x`, `^(or fixnum null) x` | type hint, see [docs/types.md](docs/types.md) |
| `@time`, `@inbounds` | Julia macros, passed through |
| `[1 2 3]` | `Vector` |
| `(matrix [[1 2] [3 4]])` | `Matrix` |
| `{:k 1}` | `Dict` |
| `(complex 1 2)` | `Complex` |
| `#xFF` `#b101` `#o17` | integers in base 16, 2 and 8 |
| `#\a` | `Char` |
| `#'f` | `f` |
| `#\| ... \|#` | block comment |
| `#+linux x`, `#-linux x` | reads `x` only if the feature is (not) present |
| `#.(+ 1 2)` | evaluates while reading: `3` (REPL and `-e` only, see [security](docs/reader.md#-read-eval)) |
| `#(+ % 1)` | anonymous function, `(fn [%1] (+ %1 1))`; `%`, `%1`, `%2`... and `%&` are the arguments |

`[ ]` is the parameter and binding list: `(defn f [x y] ...)`, `(let [a 1 b 2] ...)`
(the old `(defun f (x y) ...)` and `(let ((a 1)) ...)` are still accepted). The comma is
whitespace, `~x` and `~@x` unquote inside a quasiquote, and `#_ form` discards a form.
`#nA(...)` and `#c(...)` no longer exist. Other `#` dispatches and reader macros
(`#{}`, `#?`, `@`) do not exist either. A symbol that starts with `^` is a type hint (`^fixnum`),
and a bare `^` is still the power operator. Details in [docs/reader.md](docs/reader.md).

### Forms

`def`, `defn`, `fn`, `defmacro`, `let`, `if`, `if-not`, `if-let`, `when`, `when-not`,
`when-let`, `cond`, `case`, `match`, `and`, `or`, `not`, `do`, `loop`/`recur`, `doseq`, `for`,
`dotimes`, `while`, `get`, `ns`, `require`, `->` and `->>`. The CL names are still accepted
(`defun`, `lambda`, `progn`, `defvar`, `defparameter`, `let*`, `dolist`, `do`...), plus `block`,
`return-from`, `values`, `incf`, `decf`, `prog1`, `with-open-file`. Only `nil` and `false` are falsy
(`0` is truthy). `cond` and `case` are Clojure's (flat pairs; `:else`), and `let` with a
vector binds in sequence. The parameter list accepts `&optional`, `&key` and `&rest` (or `&`).

```clojure
(defn fact [n]
  (loop [i n acc 1]
    (if (> i 1) (recur (dec i) (* acc i)) acc)))

(cond (< x 0) :neg
      (= x 0) :zero
      :else   :pos)

(match [a b]                 ; patterns: literal, symbol (binds), _, (or ...)
  [0 _]     :first-zero
  [x (or 1 2)] x
  :else     :other)
```

**`setf`** works as in Common Lisp: structures are mutable, and it assigns to variables,
array indices and dictionary entries in place (Julia's `=` or `setindex!`). `defsetf` and
`(defn (setf name) ...)` add new places.

```clojure
(setf x 10)
(setf (aref v 2) 9)        ; Julia's index: 1 is the first entry
(setf (get m :a) 1)
```

`(get m :k [default])` looks up a key in a `Dict` (or an index in a vector); a keyword is not a function,
so `(:k m)` is not accepted. `(aref v i)` reads the `i`-th entry. Indices are Julia's (from 1) for now.
See [docs/compiler.md](docs/compiler.md).

### Namespaces

`(ns my.app (:require [my.util :as u :refer [f]]))`, `(in-ns 'x)` and `(require ...)`; `u/f` is the name
`f` of the namespace `my.util`. A namespace is a Julia module and `require` loads `my/util.lia`.
`lia compile` compiles them too, one `.jl` per file. Details in [docs/namespaces.md](docs/namespaces.md)
and [docs/aot.md](docs/aot.md).

### Broadcasting

`mapv` (or `map` with `'vector`) applies a function element by element using
Julia's dot syntax, with loop fusion and Julia's semantics (including
`DimensionMismatch` for incompatible sizes):

```lisp
(mapv + [1 2 3] [10 20 30])     ; (+).(a, b)  => [11 22 33]
(mapv sin x)                      ; sin.(x)
(mapv * m 2)                      ; works with matrices; the scalar is broadcast
```

### Scientific core

Common Lisp functions over native `Vector`, `Matrix` and `Dict`: `mapcar`,
`reduce`, `remove-if`, `sort`, `subseq`, `iota`, `linspace`, `make-array`,
`format`, plus linear algebra and statistics (`dot`, `det`, `inv`, `eigen`,
`mean`, `std`...). There is no `cons` or lazy sequences: a sequence function
returns a new vector, computed eagerly. Julia's functions (`sum`, `zeros`,
`rand`...) remain available. See [docs/core.md](docs/core.md).

### Macros

`defmacro` with quasiquote (`` ` ``, `~`, `~@`) and `gensym`, **non-hygienic**,
as in Common Lisp. See [docs/macros.md](docs/macros.md).

### Control flow, values and dynamic scope

```lisp
(loop for i from 1 to 5 collect (* i i))            ; [1, 4, 9, 16, 25]
(multiple-value-bind (q r) (divrem 17 5) (tuple q r))   ; (3, 2)

(declaim (special *depth*))                         ; dynamic scope, over ScopedValue
(defvar *depth* 0)
(defun show () *depth*)
(let ((*depth* 5)) (show))                          ; 5

(handler-case (error "bad value: ~a" 42)            ; condition system
  (error (e) (format nil "caught: ~a" e)))
```

`loop` ([docs/loop.md](docs/loop.md)); `block`, `return-from`, `values`,
special variables and files ([docs/compiler.md](docs/compiler.md)); conditions
and restarts (`handler-case`, `handler-bind`, `restart-case`, `define-condition`:
[docs/conditions.md](docs/conditions.md)). `#+`, `#-` and `#.` in the reader
([docs/reader.md](docs/reader.md)).

## What does not exist in v2

- user reader macros (`set-macro-character`) and the `#p` and `#S` dispatches;
- `define-setf-expander` and the long form of `defsetf` (use the short
  `(defsetf accessor updater)` or `(defun (setf accessor) ...)`);
- `cons`, linked lists and lazy sequences (use vectors); `loop` has no `for x on`;
- `loop` conditional clauses (`when`, `if`, `unless`, `else`), `loop-finish` and
  `of-type`;
- `return-from` out of a `lambda`: it only leaves a block of the same body (and
  `do`/`do*` have no `nil` block);
- `call-next-method` and the `:before`/`:after`/`:around` qualifiers, `defclass`;
- a debugger: restarts are not offered at a prompt, they are only listed when
  an error is unhandled;
- handlers and restarts across tasks (a task does not inherit the parent's);
- Persistent data structures (collections are Julia's and mutable);
- private names (`defn-` is `defn`) and `:import` in `ns`.

What v1 listed and v2 adds: special variables, the condition system and
restarts, `values`, `defsetf`, `#+`, `#-`, `#.`, files, `loop`, `case`, `block`
and the user's package environment.

## Documentation

- [docs/arquitetura.md](docs/arquitetura.md): the reader → compiler → eval path.
- [docs/reader.md](docs/reader.md): reader and data model.
- [docs/compiler.md](docs/compiler.md): forms, Clojure syntax, `defun`, `let`, `setf`, broadcasting, macros.
- [docs/core.md](docs/core.md): scientific core functions (Vector/Matrix).
- [docs/macros.md](docs/macros.md): `defmacro`, quasiquote and `gensym`.
- [docs/loop.md](docs/loop.md): `loop`, supported and rejected clauses.
- [docs/conditions.md](docs/conditions.md): conditions, `handler-case`, `handler-bind`, restarts.
- [docs/namespaces.md](docs/namespaces.md): `ns`, `require`, `u/f` names and where the files are found.
- [docs/packages.md](docs/packages.md): the user's package environment and `lia--add`.
- [docs/julia-interop.md](docs/julia-interop.md): calling Julia: `Mod:name`, `import-julia`, keywords, conversions.
- [docs/types.md](docs/types.md): types, `declare`/`the`/`declaim`, `defmethod`, `eql`, `defstruct`, type stability.
- [docs/repl.md](docs/repl.md): loader, REPL and command line.
- [docs/aot.md](docs/aot.md): `lia compile`, ahead-of-time `.jl` modules from `.lia`/`.lisp`.
- [docs/startup.md](docs/startup.md): startup time, the precompile workload and `bench/startup_bench.sh`.
- [docs/perf-bench.md](docs/perf-bench.md): `bench/perf_bench.jl`, the Julia × Lia performance table (J, L-id, L-opt).
- [docs/lispsyntax.md](docs/lispsyntax.md): Lia compared with LispSyntax.jl.

## Repository layout

| Path | Contents |
|---------|----------|
| `src/` | the reader, the compiler, the core, the loader and the REPL |
| `bin/lia` | the executable |
| `test/` | tests (`Pkg.test()`) |
| `test/programs/` | example programs (`.lisp`), each with its expected output (`.out`); they run with `load_file` |
| `docs/` | documentation |
