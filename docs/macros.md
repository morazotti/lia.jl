# Macros

Macros are functions called at compile time. They receive the **unevaluated**
forms and return the form that will be compiled in place of the call. As in
Common Lisp, they are **non-hygienic**: the compiler renames nothing.

## defmacro

```lisp
(defmacro unless2 (c a b) `(if ~c ~b ~a))

(unless2 false 1 2)   ;=> 1
(unless2 true 1 2)    ;=> 2
```

Form: `(defmacro name (params) [doc] body...)`. The parameter list accepts
`&optional` and `&rest`:

```lisp
(defmacro my-unless (c &rest body) `(if ~c nil (progn ~@body)))
```

- Arguments arrive as data (lists, symbols, numbers...), unevaluated.
- A macro can use another macro, and can be used inside `lambda` and `let`.
- A local with the same name shadows the macro.
- The macro body runs at definition time; errors inside it only show up on
  expansion.
- Calling a macro with the wrong number of arguments is a `CompileError`.
- A macro must be **evaluated before** the form that uses it. The loader and the
  REPL evaluate one top-level form at a time, so within the same file this
  already holds.

## Quasiquote

Quasiquote (`` ` ``) builds forms like a template. Inside it:

| Syntax | Effect |
|--------|--------|
| `~x`   | inserts the value of `x` |
| `~@xs` | inserts the elements of `xs` (splicing); `nil` inserts nothing |

```lisp
(defmacro my-do (&rest body) `(progn ~@body))
(my-do 1 2 3)                   ;=> 3
```

Nested quasiquotes are accepted. The comma is whitespace, so unquote is `~` and `~@`. `&` in the parameter list is `&rest`:
`(defmacro my-when [c & body] `(if ~c (do ~@body)))`.

## gensym: capture-free macros

Since expansion is not hygienic, a macro's temporary variable can capture a user
variable. `(gensym)` and `(gensym "prefix")` generate a unique symbol to avoid
this:

```lisp
(defmacro swap (a b)
  (let ((tmp (gensym "tmp")))
    `(let ((~tmp ~a)) (setf ~a ~b) (setf ~b ~tmp))))

(let ((x 1) (y 2))
  (swap x y)            ; without gensym, a user with a variable `tmp` would break it
  (tuple x y))          ;=> (2, 1)
```

## Expanding a macro

There is no `macroexpand` on the Lisp side. Through the Julia API:

```julia
using Lia
env = new_env()
eval_string("(defmacro unless2 (c a b) `(if ~c ~b ~a))", env)
macroexpand_form(read_string("(unless2 a b c)"), env)   # the form (if a c b)
```

`macroexpand_form(form, env)` expands the form's top-level macro until the head
stops being a macro. `compile_form` shows the final `Expr`.

## Limitations

- `~@` accepts a value that is not a list (`~@5` becomes the element `5`) instead
  of raising an error.
- Macros are per environment (`new_env`); there are no namespaces or qualified
  macro symbols.
