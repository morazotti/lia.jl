# lia-mode (Emacs)

Full documentation: [docs/emacs.md](../docs/emacs.md).

`lia-mode.el`: major mode derived from `lisp-mode` for `.lia` files.

```elisp
(add-to-list 'load-path "/path/to/lia.jl/emacs")
(require 'lia-mode)
```

- Font-lock, indentation (`defn`, `defmethod`, `defgeneric`, `defstruct`, `declaim`, ...)
  and `[..]` as balanced brackets. Type hints (`^fixnum`) and flags (`^:const`, `^:mutable`) have
  their own faces, `lia-type-hint-face` and `lia-flag-face`, and the name of a definition is
  colored after them: `(def ^:const ^double-float tol 1e-12)` names `tol`.
- Evaluation through the client of `lia --server` (`lia-repl.el`, `lia-client.el`):
  `C-c C-z` shows `*lia-repl*` (starting the server if needed), `C-x C-e`, `C-M-x`,
  `C-c C-r`, `C-c C-b`, `C-c C-l` (`load-file`) send code to it; `C-c C-j` runs `lia compile`;
  `C-c M-r` (`lia-restart-repl`) restarts the server and reconnects the REPL with a new session.
- LaTeX to Unicode (`lia-common.el`): `\alpha<TAB>` becomes `α` in `lia-mode` and in
  `*lia-repl*`, and as `completion-at-point`. It uses the table of `julia-mode`
  (`julia-mode-latexsubs`), which is optional; without it TAB only indents
  (see `lia-latexsub-fallback-function`).
- Completion (`lia-complete.el`), in `lia-mode` and in `*lia-repl*`: `completion-at-point`
  (`C-M-i`, or TAB when it has nothing to indent) offers, in this order, LaTeX names
  (`\alp` → `\alpha`), Lia symbols and Julia functions, then `dabbrev-capf` (words of the buffer).
  Lia symbols come from the op `complete` of the server (`sqr` → `sqrt`, plus what you defined in
  the session). In the name, `-`, `!`, `?` and `.` are part of the symbol, and names come in Lia
  spelling (`zzq-foo`, not `zzq_foo`). Each candidate is annotated with its kind (function,
  macro, special-form, variable, type, module), which `company` also shows as an icon.
  Answers are cached by prefix, and the cache is dropped when an eval or `load-file` ends, so a
  new `defn` is offered right away. Without a connection only LaTeX and buffer words are offered:
  completion never starts the server nor waits for it.
  Settings: `lia-complete-timeout` (seconds waited for the server, default 0.3) and
  `lia-complete-limit` (candidates asked, default 200).
  TAB in `lia-mode` first tries `\name` → Unicode, then `indent-for-tab-command`, so
  `tab-always-indent` (`complete`) makes it complete when the line is already indented.
- Eldoc and `lia-describe-symbol` (`lia-complete.el`): `lia-eldoc-function` shows
  `name (arglist...)` for the head of the form at point (or the symbol under point), with
  the current argument highlighted; Julia names show their first method signature. It asks
  the server (op `doc`) asynchronously, so typing never blocks; answers are cached by
  symbol and dropped with the completion cache after an eval/load-file. Without a live
  connection it shows nothing. `C-c C-d` (`lia-doc`, alias of `lia-describe-symbol`; also in `*lia-repl*`)
  shows the full doc in `*lia-doc*`.
- Navigation and macroexpand (`lia-nav.el`): `M-.` (`lia-find-definition`) is an xref
  backend over the server's op `find-definition` (`M-,` goes back; Julia methods whose
  source file does not exist are skipped; only forms evaluated with a file, `load-file`
  or `(load ..)` are known). `C-c C-m` / `C-c M-m` (`lia-macroexpand-1` /
  `lia-macroexpand`) expand the form at point (starting at point, else the one before
  it) into `*lia-macroexpansion*` (`q` closes it).
- `.lisp` files stay out of `lia-mode` unless `lia-mode-handle-lisp-files` is set.

## Tests

All the suites, in one command (ERT, batch):

```sh
emacs -Q --batch -L emacs -L <julia-mode dir> \
  -l emacs/lia-mode-test.el -l emacs/lia-repl-test.el -l emacs/lia-complete-test.el \
  -l emacs/lia-repl-use-test.el -l emacs/lia-complete-real-test.el \
  -f ert-run-tests-batch-and-exit
```

- Covers indentation, font-lock, LaTeX to Unicode, parsing of server messages, and the
  integration with a real server (eval, several forms, errors with line, interrupt,
  complete and doc).
- `-L <julia-mode dir>` is the directory of `julia-mode`, for its LaTeX table. Without it the
  LaTeX tests are skipped, the rest runs.
- `lia-repl-use-test.el` and `lia-complete-real-test.el` start a real `lia --server`, so they
  need `julia`; the whole run takes about 80 s. For a quick run without julia, leave those two
  files out.
- Navigation (`find-definition`) tests live with `lia-nav.el`, in `lia-mode-test.el`.
