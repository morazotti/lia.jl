# Namespaces

A namespace is a Julia module of its own (with the core imported) plus its compilation
environment. Names defined in it (`def`, `defn`, `defmacro`, `defstruct`...) live in that module and
do not collide with another namespace's. The REPL and `lia file.lia` start in `user`.

```lisp
(ns my.app
  "optional docstring"
  (:require [my.util :as u :refer [triple]]
            [other.lib]))

(defn run [x] [(u/double x) (triple x) u/answer])
```

## Forms

| Form | What it does |
|------|--------------|
| `(ns name [doc] clause...)` | creates (or enters) the namespace `name` and runs its clauses; the following top-level forms are compiled in it |
| `(in-ns 'name)` | enters the namespace, creating it empty; nothing is loaded |
| `(require 'lib)`, `(require '[lib :as a :refer [x y]])` | loads `lib` (once; `:reload` runs it again) and sets up the alias and the refers in the **current** namespace |
| `(:require spec...)` | in `ns`: the same as `require`; a `spec` is `lib` or `[lib option...]` |
| `(:require-jl spec...)` | in `ns`: the same specs for **Julia modules**, as `(jl-require spec...)`: `(:require-jl [LinearAlgebra :as la :refer [normalize]])` |
| `(:use lib)` | `[lib :refer :all]` |
| `(:refer-clojure ...)` | accepted and ignored |

`spec` options: `:as alias` (a short name for `alias/name`), `:refer [names]` (use `names` unqualified)
and `:refer :all`. A Julia module takes the same options, see [julia-interop.md](julia-interop.md).

`ns` and `in-ns` switch the namespace of the **top-level** loops: the REPL (whose prompt becomes
`λia my.app> `), a file being loaded, `-e`, `eval_string`/`load_string` and each server session. Inside
another form (`(do (ns x))`) they create the namespace but do not switch.

## Qualified names

`ns/name` is the name `name` of the namespace `ns`, where `ns` is an alias or a full name
(`my.util/double`). It works as a value, as a function (`(u/double 4)`), as a macro (`(u/twice ...)`) and
as a place: `(setf u/answer 7)` assigns the variable in its own namespace. The division `/` and names that
start or end with a `/` are not qualified names. A namespace that was not required is a compile error
that says so.

## Finding the file

`(require 'my.util)` runs `my/util.lia` (or `.lisp`; `.lia` wins), once. It is looked for in:

1. the folders of the `LIA_PATH` environment variable (separated by `:`);
2. the folder of the file that is loading, each of its parents, and the `src/` of each: so a
   project with `src/my/app.lia` and `src/my/util.lia` finds the second from the first, from any
   working directory;
3. the working directory and its `src/`;
4. the `lib/` of the Lia installation, so its libraries load from any project:
   `(require '[symbolic :as s])`.

Dashes in the name become underscores in the path: `my-app.core` is `my_app/core.lia`. A required
file normally begins with its `(ns name)`; if it defines another namespace, `require` fails. A
namespace that is already loading counts as loaded, so `a` and `b` can require each other.

## Things to know

- Everything is public: `defn-` is `defn`.
- `:refer` imports the binding of the other namespace. Redefining the name afterwards
  (`(defn triple ...)` after `:refer [triple]`) extends the function of the other namespace; to have your
  own, do not refer it.
- Macros are not hygienic and quasiquote does not qualify symbols (unlike Clojure's syntax-quote): a macro
  used from another namespace that expands into a call to one of its own helpers must write the helper
  qualified, `` `(my.util/helper ~x) ``.
- `lia compile` compiles files with `ns` and `require`, each library to its own `.jl`; a library outside the
  directory of the entry file is an error (see [aot.md](aot.md#ns-e-require)).
- A file loaded with `(load "x")` shares the namespace of the file that loads it.
