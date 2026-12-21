# Reader and data model

The reader reads Lisp text (Common Lisp dialect, Lisp-1) and returns **forms**:
ordinary Julia values and `Expr`s, with no data-structure types of its own.
There are no persistent lists, vectors or maps.

```julia
using Lia

read_string("(+ 1 2)")     # the first form in the text
read_all("1 2 3")          # all the forms, in a vector
print_str(x)               # prints a form in the data model (reads back the same)
```

`read_string` reads one form; `read_all` reads all of them; `read_form` reads
from a reader with a position. Read errors (`ReaderError`) carry line and
column. Readers are case-sensitive and accept Unicode in symbols and strings.

## What each syntax becomes

| Text | Result |
|------|--------|
| `foo`, `a-b!`, `α`, `+`, `.+` | `Symbol` (the name is kept, including `-`) |
| `:alpha` | `QuoteNode(:alpha)`; when evaluated, the `Symbol` `:alpha` |
| `Plot:plot` | `Expr(:., :Plot, QuoteNode(:plot))`; `A:B:c` nests |
| `x::T` | `(:: x T)`; `::T` becomes `(:: T)`; a lone `::` is a symbol |
| `(f a b)` | `Expr(:list, :f, :a, :b)`; `()` is `Expr(:list)` |
| `[1 2 3]` | `Vector{Any}`; elements are forms; also the parameter and binding lists (see below) |
| `{:k 1 "a" 2}` | `Dict{Any,Any}`; keys are read as forms (`:k` becomes `QuoteNode`) |
| `#xFF`, `#b101`, `#o17` | integers in base 16, 2 and 8 |
| `#\a`, `#\Space` | `Char` |
| `#'f` | `f` (Lisp-1: `#'f` is the same as `f`) |
| `nil`, `true`, `false` | `nothing`, `true`, `false` |
| `"text"` | `String` |
| `@time`, `@inbounds` | ordinary symbol; the reader does not interpret Julia macros |

### Brackets

`[a b c]` is a vector. In the parameter or binding position of `lambda`, `defun`,
`defmacro`, `defgeneric`, `defmethod`, `let`, `let*`, `dolist`, `dotimes`,
`multiple-value-bind`, `do` and `do*`, the compiler reads it as a list, so
`(defun f [x y] ...)` and `(lambda [x] ...)` work. In `let` and `let*`, `[x 1 y 2]`
is the same as `((x 1) (y 2))`. The parenthesised forms are still accepted.

Matrices and complex numbers have no `#` syntax: write `(matrix [[1 2] [3 4]])` and
`(complex 1 2)`. `#nA(...)` and `#c(...)` give a `ReaderError` that points to
these. Vectors print as `[1 2 3]` and matrices as `(matrix [[1 2] [3 4]])`.

### Quote and quasiquote

| Text | Form |
|------|------|
| `'x` | `Expr(:quote, x)` |
| `` `x `` | `Expr(:quasiquote, x)` |
| `~x` | `Expr(:unquote, x)` |
| `~@x` | `Expr(:unquote_splice, x)` |

The comma **is** whitespace, as in Clojure: `[1, 2, 3]` and `{:a 1, :b 2}` read as without the commas.
A bare `~` (followed by a space or a closing delimiter) is the Julia operator, not an unquote.

`#_ form` discards the next form: `[1 #_ 2 3]` reads as `[1 3]`.

### Numbers

Integers become `Int` (or `BigInt` if they do not fit); `1.5`, `.5`, `1e3` become
`Float64`; `1.5f0` becomes `Float32`. An out-of-range value (`1e400`) is a
`ReaderError`. A token that looks like a number but is not (`1+`, `1e`) is read
as a symbol.

### Characters

`#\a` reads a character. The names (case-insensitive) are `Space`, `Newline`,
`Tab`, `Return`, `Page`, `Rubout` and `Nul`; `#\uXXXX` reads by code point.

### Strings

Accepted escapes: `\n`, `\t`, `\r`, `\0`, `\"`, `\\` and `\uXXXX`.

### `#(...)` (anonymous functions)

`#(body)` is a short `fn`, as in Clojure. `%` (or `%1`), `%2`, ... are the arguments, and
`%&` is the rest of them. The arity is the highest `%N` that appears.

| Text | Reads as |
|------|----------|
| `#(+ % 1)` | `(fn [%1] (+ %1 1))` |
| `#(* %1 %2)` | `(fn [%1 %2] (* %1 %2))` |
| `#(apply + %&)` | `(fn [&rest %&] (apply + %&))` |
| `#(foo)` | `(fn [] (foo))` |

```lisp
(map #(* % %) [1 2 3])        ; => [1 4 9]
(#(+ %1 (apply + %&)) 1 2 3)  ; => 6
```

The body is one call: `#(+ % 1)` is `(+ % 1)`, so `#(% 1)` calls its first argument. A `#(...)`
inside another `#(...)` and `%0` are a `ReaderError`. Outside `#(...)`, `%` is an ordinary symbol.

### Comments

`;` runs to the end of the line. `#| ... |#` is a block comment and can be
nested.

### `#+` and `#-` (features)

`#+feature form` reads `form` only if the feature is present; `#-feature form`
only if it is absent. A skipped form is read to find where it ends, but never
compiled. The feature can be `(and ...)`, `(or ...)` or `(not ...)`.

```lisp
(println #+linux "linux" #-linux "something else")
(println #+(and julia (not windows)) "unix-like julia")
```

The features are `julia`, `lia`, `julia-N` and `julia-N.M` (the running
version, for example `julia-1.13`), the system (`linux`, `macos`,
`windows`, and `unix`) and the architecture (`x86_64`...). An unknown
feature is false. From Julia, `Lia.FEATURES` is the list; `push!` adds one.
Lia has no `*features*` variable on the Lisp side. A malformed feature
expression is a `ReaderError`.

### What does not exist

`#_ form` discards the next form (it reads as a comment).

Only the `#` dispatches above exist. `#{}`, `#?`, `#nA(...)`, `#c(...)` and the `@` deref do not exist, nor do
`#p` (pathnames), `#S(...)` and user-defined reader macros
(`set-macro-character`, `set-dispatch-macro-character`). All of them give a
`ReaderError`. (`#+`, `#-` and `#.` do exist.)

### `^` type hints

A symbol that starts with `^` and has more characters is one symbol, `^fixnum`: the compiler reads it
as a type hint in `defn`, `fn`, `defmethod`, `let` and `loop` (see [types.md](types.md)). A bare `^` before
a list, `^(or fixnum null) x`, is a compound hint, and a bare `^` anywhere else is the power operator.

`^:const` and `^:mutable` (a `^` followed by `:` and a name) are metadata flags, and each is also one
symbol, not a module path: `(def ^:const tol 1e-12)` and `(defstruct ^:mutable p x)`. They are only
valid in `def` and `defstruct` (see [compiler.md](compiler.md)); anywhere else they are a `CompileError`.

### `#.` (read-eval)

`#.expr` evaluates `expr` while reading and the value is the form read:
`#.(+ 1 2)` reads as `3`.

```
$ lia -e '#.(+ 1 2)'
3
```

**Security.** `#.` runs code *while the text is read*, before anything is
compiled, so reading a file you did not write could run anything on your
machine. That is why it is off by default for files:

| Where | `#.` |
|-------|------|
| the REPL and `lia -e` | on |
| `lia file.lisp`, `(load ...)`, `-i file.lisp`, `lia compile` | off: a `ReaderError` with line and column |
| `lia --read-eval ...` | on everywhere, files included |
| `lia --no-read-eval ...` | off everywhere, the REPL included |

Loading a file never turns it on by itself, even when the `load` is called
from the REPL, and `-i file.lisp` reads the file with it off before the REPL
opens. Use `--read-eval` only for sources you trust. The flag goes before
the file or expression, and after `--env=DIR`. The setting is `Lia.READ_EVAL`
(`*read-eval*` in Common Lisp).

## kebab-case and snake_case

The reader keeps `-` in names (`meu-nome` is the symbol `Symbol("meu-nome")`).
Whoever generates Julia code converts with `kebab_to_snake`, which turns `-` into
`_` only between alphanumeric characters:

```julia
kebab_to_snake(Symbol("meu-nome"))   # :meu_nome
```

Prefer kebab-case in Lisp and avoid `snake_case`.
