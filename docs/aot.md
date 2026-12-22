# AOT compilation: `lia compile`

    lia compile src/main.lisp -o build/main.jl

Generates one `.jl` module per `.lisp` file. Namespaces (`ns`, `require`) compile
too: see [`ns` and `require`](#ns-and-require).
Without `-o`, the output goes next to the source (`main.jl`).

For each `.jl` written, it prints `compiled PATH`; if nothing needed to change,
`up to date PATH`. The exit code is 0 on success, 1 on a compile error and
2 on invalid arguments (`-o` without a file, an extra or unknown argument).

## Using the result

```julia
module App
    include("build/main.jl")   # does the same as `lia src/main.lisp`
end
```

The `.jl` produces the same result as `lia src/main.lisp`, but without
re-reading or recompiling the `.lisp`.

- Each top-level form is compiled in order and also evaluated in a working
  environment, because the following forms depend on `defmacro`/`defun`.
- The output only has already-emitted Expr: no reader or compiler at run time.
  `include("build/main.jl")` in a module is enough; it does `import Lia` and
  `Lia.import_core!`.
- A top-level `(load "file")` becomes an `include` of the `.jl` of `file`,
  compiled beforehand. The dependencies' `.jl` files mirror the path relative to
  the entry file, under the `-o` directory. Dependencies outside the entry
  file's directory are an error.
- A `(load ...)` that is not at the top level (inside `defun`, `let`...) is still
  resolved at run time, reading the `.lisp`.
- Invalidation: the header of each `.jl` stores the hash of the `.lisp` files it
  depends on. If nothing changed, `lia compile` does nothing (`up to date`). If
  something changed, the graph is recompiled (the macros need the working
  environment), but only the `.jl` whose text changed is rewritten.
- Errors come out as `file:line: message`; `load` cycles are detected.

## `ns` and `require`

    (ns main (:require [my.util :as u :refer [double]]))
    (println (u/double 4) (double 5))

A file with `ns` compiles as it runs: the forms that come after `(ns x ...)` (or
`(in-ns 'x)`) go to the module of the namespace `x`, and `u/f`, `:as`, `:refer`
and `:use` work.
The `.jl` keeps what the `ns` does, and the namespace registry finds it by name.

- The libraries of `(:require ...)`, `(:use ...)` and of a top-level
  `(require ...)` are compiled too, each to its own `.jl`, which mirrors the path
  of the `.lia` under the `-o` directory (`my/util.lia` becomes `my/util.jl`),
  and included before the form that asks for them. As with `require`, a library
  runs only once and starts in an environment of its own, and two namespaces can
  require each other (a `(require ...)` with no `ns` around it cannot: it is a
  cycle error).
- The `.jl` loads from another directory and without the `.lia` files: no file
  is searched for at run time.
- Invalidation is that of `load`: the header of the `.jl` also stores the hash of
  the libraries, and changing one of them recompiles the graph.
- A library's macro exists only at compile time: the one that `:refer` brings in
  has already been expanded, and its name is removed from the `:refer` of the
  `.jl`.
- `lia compile` works with an empty namespace registry and gives the process's
  registry back when it finishes: what the program defines during compilation
  does not leak, and a namespace already loaded in the process does not hide the
  library's file.
- A library found outside the entry directory (`LIA_PATH`, or the `lib/` of the
  installation, such as `symbolic`) compiles too: its `.jl` goes to `_lib/` under
  the `-o` directory, by namespace name (`symbolic` becomes `_lib/symbolic.jl`).
  What the library does when it loads (`symbolic` installs Symbolics if it is
  missing) happens when the `.jl` loads, as in the interpreter.

## Limitations

- A `(load ...)` outside the entry file's directory is a compile error: its
  `.jl` would have nowhere to go. (A `require` library does not have this limit,
  see above.)
- `(require ... :reload)` is a compile error. A `(require ...)` that is not at the
  top level (inside `defun`, `let`...) is still resolved at run time, searching
  for the `.lia`.
- A `(load ...)` outside the top level runs at run time with a fresh
  environment: it does not see the macros defined in the compiled files (they
  only exist at compile time) and resolves the path from the working directory.
- A macro that embeds in the code a value with no literal form (an anonymous
  function, for example) does not survive: the `.jl` stores text, and that value
  cannot be rebuilt. Use `lia file.lisp` in those cases.

## In Julia packages: `@include_lisp`

A Julia package that depends on Lia can have code in `.lisp`:

```julia
module LiaDemo
using Lia
@include_lisp "lisp/main.lisp"   # relative to this file
end
```

`Lia.include_lisp(mod, path)` is the function form (path relative to the working
directory). At the top level of the module, the `.lisp` and the files it loads
with `(load ...)` are read, compiled and evaluated in `mod` during precompilation;
the result stays in the cache and the loaded package pays for neither the reader
nor the compiler. The `.lisp` files become precompilation dependencies
(`include_dependency`): editing one of them rebuilds the cache. The macros
defined in the `.lisp` files work among them, but not for the package's Julia
code. Example: `examples/lia-demo`. Here `ns` does not change where definitions
go, which stay in the package's module, and `:require`, `:use`, `:require-jl` and
`(require ...)` are a compile error: the loaded module has no namespace registry.

## Extensions `.lia` and `.lisp`

`lia compile` accepts `.lia` and `.lisp`. A name without an extension in
`(load "x")` resolves to `x.lia` before `x.lisp`. If `x.lia` and `x.lisp` are
both loaded explicitly in the same program, both would generate `x.jl`: avoid
having both.
