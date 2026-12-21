# Packages

Lia uses Julia's packages. `(jl-require X)` (`using` is an alias, and `(import-julia X)` still works) loads a package
that is installed in the **user's environment**: the one Lia was started in,
chosen like a Python venv. Lia's own `Project.toml` and `Manifest.toml` are
never changed.

## Where the packages live

`bin/lia` picks the user's environment the first time one of these exists:

1. `--env=DIR`, which must be the first argument (`--env DIR` is not accepted,
   and a `DIR` that does not exist exits with code 2);
2. the `JULIA_PROJECT` variable, a directory or a `Project.toml` file;
3. a `Project.toml` (or `JuliaProject.toml`) in the **current directory** (Lia
   does not look in parent directories);
4. Julia's global environment, `@v#.#` (for example
   `~/.julia/environments/v1.13`).

There is no error when none of the first three exists: Lia uses the global
environment, and its packages are shared with plain Julia. To keep a project's
packages apart, make a folder with a `Project.toml` and run `lia` from it, or
pass `--env=DIR`. `lia new NAME` makes such a folder for you (see
[repl.md](repl.md)): `lia new foo && cd foo && lia src/main.lia`.

```
cd analysis && lia -e '(lia--env)'          # prints /path/to/analysis, if it has a Project.toml
lia --env=/path/to/other file.lisp          # packages of another folder
JULIA_PROJECT=. lia                         # the same, through the variable
```

The chosen directory goes on Julia's `LOAD_PATH`, right after Lia's own
environment. So a package that both need, at different versions, is loaded at
**Lia's version**: Lia wins version conflicts. `lia--add` warns when you add a
package that Lia itself depends on. `Lia.user_env_dir()` returns the chosen
directory from Julia.

Running `lia` from inside a Lia checkout (the folder of Lia's own
`Project.toml`) makes that folder the user's environment, and `lia--add` would
change Lia's `Project.toml`. Run it from another folder, or pass `--env`.

## Managing packages from Lisp

These forms act on the user's environment, never on Lia's. Package names are
symbols or strings.

| Form | What it does |
|------|--------------|
| `(lia--add Plots Colors)` | adds packages |
| `(lia--add Foo :version "1.2")` | a version (also `:url`, `:rev`, `:path`; one package only) |
| `(lia--add :url "https://host/Foo.jl" :rev "main")` | from a git repository |
| `(lia--rm Plots)` | removes packages |
| `(lia--status)` | lists the packages of the user's environment |
| `(lia--update)`, `(lia--update Plots)` | updates all, or the named ones |
| `(lia--instantiate)` | installs what the `Manifest.toml` asks for |
| `(lia--resolve)` | resolves the environment |
| `(lia--env)` | prints and returns the environment's directory |

```lisp
(lia--add JSON)             ; installed in the user's environment
(using JSON)
(JSON:json {:a 1})          ; a package's functions, as in Julia
```

They are ordinary Julia `Pkg` operations, so they need network access when
they download, and print Pkg's usual messages.

## Example: symbolic simplifier

`lib/symbolic.lia` converts a quoted expression to Symbolics.jl, simplifies it and
converts it back. Symbolics is not a dependency of Lia: the first `(require 'symbolic)` in an
environment runs `(lia--add Symbolics :version "7.53.4")` there, which downloads and precompiles
it (network needed, takes a few minutes). Later requires find it already installed.
The `lib/` of the Lia installation is on the `require` search path, so it loads from any project.

```lisp
(require '[symbolic :as s])
(s/simplify '(+ x x))             ; => [* 2 x]
(s/simplify '(* x (^ x 2)))       ; => [^ x 3]
(s/simplify '(- (^ x 2) (^ x 2))) ; => 0
```

Quoted lists are vectors, so the result is a vector whose first element is the operator;
symbols become Symbolics variables.
