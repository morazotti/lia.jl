# Emacs: lia-mode

`lia-mode` is a major mode for `.lia` files, derived from `lisp-mode`, with an
interactive REPL in the style of CIDER. It talks to `lia --server` (see
[server.md](server.md)) through a socket, so the value, the output and the
errors of each evaluation arrive apart. The code is in `emacs/`.

## Installation

Requirements: Emacs with `json-parse-string` (27 or later) and `lia` on the
`PATH` (see the README), or a full path in `lia-program`.

```elisp
(add-to-list 'load-path "/path/to/lia.jl/emacs")
(require 'lia-mode)
;; if `lia' is not on the PATH:
;; (setq lia-program "/path/to/lia.jl/bin/lia")
```

`.lia` files open in `lia-mode`. `.lisp` files stay out of it unless you set
`lia-mode-handle-lisp-files` to `t`.

`julia-mode` is optional: when it is loaded, `lia-mode` uses its LaTeX table
(`julia-mode-latexsubs`) for `\alpha<TAB>`. Without it Tab only indents; set
`lia-latexsub-fallback-function` to plug in another way.

## Jack-in and connecting

| command | what it does |
|---|---|
| `M-x lia-jack-in` | starts `lia --server` at the project root (the nearest `Project.toml`, else `.git`, else the current directory) and opens `*lia-repl*` on it. The server's output is in `*lia-server*`. |
| `M-x lia-connect` | connects to a server that is already running; asks for host and port (default: the port in the nearest `.lia-port` file, which `lia --server` writes). |
| `C-c C-z` | shows `*lia-repl*`; if there is no connection, does a jack-in. |
| `C-c C-q` (in the REPL), `M-x lia-quit` | closes the connection (and the server, if it was started by jack-in). |
| `C-c M-r` (in the REPL and in `lia-mode`), `M-x lia-restart-repl` | restarts the server that jack-in started and reconnects `*lia-repl*` to the new one: the session starts empty, the buffer keeps its scrollback and history. Without a connection it is a jack-in. A server started by hand (`lia-connect`) is not restarted: Emacs refuses, so restart it yourself and connect again. |

The first start takes a few seconds, while Lia compiles. `lia-jack-in-timeout`
(default 120) is how long Emacs waits before saying the server did not start.
Evaluating from a source buffer without a connection also starts one.

## Highlighting

`lia-mode` colors the definition forms (`def`, `defn`, `defun`, `defmethod`, `defstruct`, ...) and the
name they define, also when type hints or flags come before the name:
`(def ^:const ^double-float tol 1e-12)` names `tol`.

| what | face | inherits from |
|---|---|---|
| type hint: `^fixnum`, `^(or fixnum null)`, `^(eql :red)` | `lia-type-hint-face` | `font-lock-type-face`, italic |
| metadata flag: `^:const`, `^:mutable` | `lia-flag-face` | `font-lock-preprocessor-face`, bold |

A compound hint is colored as one piece, from the `^` to the closing paren. A bare `^` that is not
followed by a list is the power operator and keeps its normal color. Hints and flags inside strings
and comments are left alone. Both faces are customizable (`M-x customize-group RET lia`), for
example to color only the hint and not the flag.

## Evaluating

In a `lia-mode` buffer:

| key | command | evaluates |
|---|---|---|
| `C-x C-e` | `lia-eval-last-sexp` | the form before point |
| `C-M-x` | `lia-eval-defun` | the top-level form at point |
| `C-c C-r` | `lia-eval-region` | the region |
| `C-c C-b` | `lia-eval-buffer` | the whole buffer |
| `C-c C-l` | `lia-load-file` | saves the buffer and loads its file on the server (`load-file`) |
| `C-c C-c` | `lia-interrupt` | interrupts the evaluation in progress |
| `M-.` | `lia-find-definition` | (not an evaluation) jumps to the definition of the symbol at point; see "Navigation" |
| `C-c C-m` | `lia-macroexpand-1` | (not an evaluation) expands the macro call one step |
| `C-c M-m` | `lia-macroexpand` | (not an evaluation) expands the macro call fully |
| `C-c C-j` | `lia-compile-to-julia` | runs `lia compile` on the file, in a `compilation` buffer |

The result appears as an overlay after the evaluated code (`=> 42`), in the echo
area and in the REPL buffer. The overlay goes away on the next edit; turn it
off with `lia-eval-inline-results` (faces `lia-eval-inline-face` and
`lia-eval-inline-error-face`).

Errors are also written to `*lia-error*`, a `compilation-mode` buffer with
`file:line:column: message`: `RET` or `next-error` (`M-g n`) jumps to the line in
the source. The positions are right even for a region in the middle of a file.
For a buffer without a file the error is shown inline, with no location.

As in the terminal, interruption is delivered at a yield point of Julia
(`sleep`, I/O...): a loop that computes without yielding cannot be interrupted.

## The REPL buffer

`*lia-repl*` evaluates on the server, with the value, the output (`out`),
stderr and the error in different faces. `*1 *2 *3 *e` work as in the terminal.

| key | |
|---|---|
| `RET` | evaluates the input if it is a complete form; otherwise inserts a new line |
| `C-j` | new line with indentation |
| `TAB` | `\alpha` → `α`; otherwise indents |
| `M-p`, `M-n` (also `C-<up>`, `C-<down>`) | previous and next input in the history |
| `C-c C-c` | interrupts the evaluation |
| `C-c C-l`, `C-c M-o` | clears the buffer |
| `C-c C-d` | documentation of the symbol (see below) |
| `C-c C-q` | closes the connection |

History is kept in `lia-repl-history-file` (default
`lia-history.eld` in your Emacs directory; `nil` to not keep it), up to
`lia-repl-history-size` inputs (1000). `lia-repl-prompt` changes the prompt.

## LaTeX to Unicode

`\alpha` followed by `TAB` becomes `α`, in `lia-mode` and in `*lia-repl*`, as in
the terminal REPL (see [repl.md](repl.md)). It also works through
`completion-at-point` (`\alp` offers `\alpha`). If the line is already indented
and there is nothing to replace, `TAB` indents, or completes when
`tab-always-indent` is `complete`.

## Completion and documentation

`completion-at-point` (`C-M-i`, or `TAB` as above), in `lia-mode` and in the REPL,
offers in this order: LaTeX names, Lia symbols and Julia functions (asked to the
server, op `complete`), and the words of the buffer. Names come in Lia spelling
(`zzq-foo`, not `zzq_foo`). Each candidate is annotated with its kind
(function, macro, special-form, variable, type, module); `company` shows it as an icon.

Answers are cached by prefix, and the cache is dropped when an evaluation or
`load-file` ends, so a new `defn` is offered at once. Completion never starts
the server nor waits for it: without a connection only LaTeX and buffer words
appear.

| setting | default | |
|---|---|---|
| `lia-complete-timeout` | 0.3 | seconds waited for the server |
| `lia-complete-limit` | 200 | candidates asked |
| `lia-complete-backoff` | 5 | seconds without asking again after a timeout (a busy server) |

Eldoc shows `name (arglist...)` for the head of the form at point, with the
current argument highlighted; for Julia names, the first method signature. It
asks the server asynchronously (op `doc`), so typing never blocks, and shows
nothing without a connection. `C-c C-d` (`lia-describe-symbol`) shows the full
documentation in `*lia-doc*`.

## Navigation and macroexpand

`lia-nav.el` adds, in `lia-mode`:

- `M-.` (`lia-find-definition`, an xref backend) jumps to the definition of the
  symbol at point, asking the server (op `find-definition`). With several
  definitions (`defmethod`s, Julia methods) xref lists them; locations whose file
  does not exist are left out. `M-,` goes back. `xref-find-apropos` (`C-M-.`) works
  on the names the server completes. Needs a connection.
- `C-c C-d` (`lia-doc`, the same command as `lia-describe-symbol`) shows the
  documentation of the symbol.
- `C-c C-m` (`lia-macroexpand-1`) expands the macro call one step; `C-c M-m`
  (`lia-macroexpand`) expands it fully. The form is the one starting at point,
  otherwise the one before point. The result opens in `*lia-macroexpansion*`
  (`lia-mode`, read-only; `q` closes it). An incomplete form is an error.

## The protocol

The client in `lia-client.el` speaks the server's protocol: JSON, one object per
line, with an `id` per request and several responses ending in
`status: ["done"]`. It is described in [server.md](server.md), with all its ops
(`eval`, `interrupt`, `load-file`, `complete`, `doc`, ...). To see the traffic,
set `lia-client-log-messages` to `t`: every message sent and received goes to
`*lia-messages*`. You can also talk to a server by hand:

```
bin/lia --server 7888 &
echo '{"id":"1","op":"eval","code":"(+ 1 2)"}' | nc 127.0.0.1 7888
```

## Tests

```
emacs -Q --batch -L emacs -L <julia-mode dir> -l emacs/lia-mode-test.el \
  -l emacs/lia-repl-test.el -l emacs/lia-complete-test.el -f ert-run-tests-batch-and-exit
```

Navigation tests are in `lia-mode-test.el`. The tests against a real server (they
need Julia) are in `emacs/lia-complete-real-test.el` and `emacs/lia-repl-use-test.el`;
see `emacs/README.md` for the command that runs everything.
