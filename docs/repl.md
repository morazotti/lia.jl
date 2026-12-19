# Loader, REPL and command line

The `bin/lia` executable opens the REPL or runs Lisp code. Source code uses the
**`.lia`** (or `.lisp`) extension.

```
bin/lia                    # REPL
bin/lia file.lia [args...]    # runs the file (.lisp works the same)
bin/lia -e '(+ 1 2)'       # evaluates the forms and prints each result
bin/lia -i file.lia      # runs the file and enters the REPL
bin/lia compile file.lia [-o out.jl]   # compiles to .jl modules (see aot.md)
bin/lia new NAME                       # project skeleton: NAME/{Project.toml,src/main.lia,README.md,.gitignore}
bin/lia --server [PORT] [--port-file FILE]  # nREPL-like server for editors (docs/server.md)
bin/lia --env=DIR ...      # user package environment (first argument; see packages.md)
bin/lia --read-eval ...    # enables #. everywhere; --no-read-eval disables it everywhere
bin/lia -h                 # help
```

Options go in this order: `--env=DIR`, then `--read-eval`/`--no-read-eval`, then
the file, `-e`, `-i` or `compile`. `#.` is on in the REPL and `-e` and off
for files; see [reader.md](reader.md#-read-eval). Where `(using X)` finds its
packages, and `lia--add`, are in [packages.md](packages.md).

## Loader: one top-level form at a time

The loader reads, compiles and evaluates **one top-level form at a time**, in
that order. This is necessary because of Julia's *World Age*: a `defmacro` or
`defun` only exists for code compiled after it has been evaluated. So, within a
single file, a macro defined in one form can already be used in the next.

```julia
using Lia

env = new_env()
load_string("(defmacro twice (x) `(progn ~x ~x)) (twice (println 1))", env)
load_file("programa.lisp", env)    # true if it ran to the end
find_source("lib/util")            # "lib/util.lisp" or nothing
```

- `load_string(src, env)` evaluates the forms in `src` and returns the value of
  the last one. Reading is also incremental: a good form before a read error has
  already been evaluated.
- `load_file(path, env; err)` runs a file; it stops at the first failure, prints
  the position to `err` and returns `false`.
- `find_source(base; dirs)` looks for `base` (with or without `.lia`/`.lisp`) in `dirs`.
  With both `base.lia` and `base.lisp` present, a bare `base` finds `.lia`; an
  explicit `base.lisp` finds that file.

Read errors show `file:line:column`; compile and runtime errors show
`file:line`, the line where the form starts (not counting comments before it).

### `(load "file")`: including another `.lia`/`.lisp`

`(load "util")` evaluates another `.lia` or `.lisp` file in the same environment, one
top-level form at a time, so its functions and macros are available to the forms
that follow. The extension is optional (`"util"` and `"util.lia"` are the same),
and subdirectories work: `(load "lib/util")`. If both `util.lia` and `util.lisp`
exist, the bare name `"util"` loads `util.lia`; write `"util.lisp"` to get the other.
It returns `true`.

```lisp
;; main.lisp
(load "util")          ; reads util.lisp from the same directory as main.lisp
(println (double 21))  ; `double` is defined in util.lisp
```

- The path is relative to the **file being loaded**, not to the working
  directory. Without a current file (REPL, `-e`, `load_string`) it is relative
  to the working directory.
- The argument must be a string; a missing file is a compile error that names
  the file and the directory searched.
- A file that loads itself, directly or through others, is an error showing the
  chain (`a.lisp -> b.lisp -> a.lisp`). Loading the same file twice without a
  cycle (for example a shared `util` used by two files) is fine; it runs again.
- An error inside a loaded file is reported as `file:line: message`, with the
  position in the loaded file.
- Inside a `defun`, `(load ...)` runs when the function is **called**, and the
  path is then relative to the working directory, not to the file that defined
  the function. Prefer `load` at the top level.

## REPL

```
λia> (defun dobro (x) (* 2 x))
dobro
λia> (dobro 21)
42
λia> (+ 1
   ...>    2)
3
```

- **Multi-line input**: if the form is incomplete (open parenthesis, string or
  `#|`), the REPL keeps reading with the `   ...> ` prompt.
- **Errors do not end the REPL**: the message is printed and the prompt returns.
- **Exit**: `:quit`, `:q`, `(exit)`, `(quit)` or Ctrl-D.
- **History**: `~/.lia_history` (last 500 entries).
- **Line editing** (in a terminal, built in, no `rlwrap`): arrows, Home/End,
  Ctrl-A/E/K/U/W, up/down and Ctrl-R. Ctrl-C discards the line.
- **Without a terminal** (pipe, tests): a simple line-by-line loop, no editing.

### Seeing the compiled Julia code: `compile-form`

`(compile-form form)` returns the Julia `Expr` that `form` compiles to, **without
evaluating it**. It uses the session's environment, so functions and macros
already defined are visible (a macro call shows up expanded).

```
λia> (compile-form '(+ 1 2))
:(1 + 2)
λia> (defmacro dobra (x) `(* 2 ~x))
dobra
λia> (compile-form '(dobra 4))
:(2 * 4)
```

The argument is evaluated, so a variable holding a form works too:
`(defvar f '(* 2 3))` then `(compile-form f)`. An invalid form is a
`CompileError`, like any other. See `compiler.md` for the Julia API
(`compile_form`).

### Unicode symbols with Tab

`\alpha` followed by Tab becomes `α`, as in Julia's REPL; the same goes for any
name in `REPL.REPLCompletions.latex_symbols` (`\beta`, `\sum`, `\pi`, `\le`,
subscripts such as `\_1`...) and for emoji (`\:smile:`). With an ambiguous
prefix (`\alph`), Tab lists the possible names. The reader accepts Unicode in
symbols, so you can write `(let ((α 2)) (* α 3))`.

The pure function is `Lia.latex_completions(text_before_cursor)`, which returns
`(candidates, token)`; the REPL uses it through a `LineEdit` `CompletionProvider`.
Tab only completes `\names`; it does not complete Lisp symbols.

In Emacs the same substitution is done by `lia-mode` (see [emacs.md](emacs.md)),
which also completes Lisp symbols and Julia functions.

### Previous results

| Var  | Value                                  |
|------|----------------------------------------|
| `*1` | result of the last evaluation         |
| `*2` | the one before `*1`                    |
| `*3` | the one before `*2`                    |
| `*e` | the last error (the Julia exception)   |

An evaluation that errors does not change `*1`; it only updates `*e`. These
variables, like everything the REPL defines, live in the global environment's
module (`user_env()`).

## Running files

`bin/lia file.lisp` evaluates the forms in order and stops at the first error,
with exit code 1. The arguments after the file are in `*command-line-args*`
(a vector of strings). `-i` runs the file and leaves the definitions available in
the REPL that opens next.

## Exit codes

| Code   | When                                           |
|--------|------------------------------------------------|
| 0      | success                                        |
| 1      | error running a file or evaluating `-e`        |
| 2      | incorrect usage (unknown option, `-e` without an expression, `--env` with a missing directory) |

## Limitations

- Compile and runtime errors have no column, only the form's starting line.
- REPL errors go to stdout.

## `lia new NAME`

Creates the directory `NAME/` (like `lein new`) with a `Project.toml` (fresh UUID),
`src/main.lia` (a `main` function that prints a greeting), `README.md` and `.gitignore`.
Then `cd NAME && lia src/main.lia`. The name must match `[A-Za-z][A-Za-z0-9_-]*`
(exit code 2 otherwise). It refuses an existing directory that is not empty (exit code
1); an empty one is accepted. Being in the folder with `Project.toml`, `lia` uses it as
the user environment (see packages.md).
