# Server (nREPL-like)

`lia --server [PORT] [--port-file FILE]` starts a server for editors and tools: a
structured alternative to the REPL on a terminal (`comint`), with the value, stdout
and error of each evaluation in separate messages. It is a socket protocol of our
own, in the style of nREPL (it is not Slynk/Swank: Lia has no restarts or packages
of Common Lisp to emulate).

```
bin/lia --server            # random free port
bin/lia --server 7888       # fixed port
```

It listens only on `127.0.0.1` and prints `lia server listening on 127.0.0.1:PORT`
on stdout. The port is also written to `FILE` (default `.lia-port` in the current
directory), removed on exit. Ctrl-C stops the server. The code is in `src/server.jl`.

## Format

**JSON, one object per line** (UTF-8, no raw newline inside: it is escaped as
`\n`). Reason: every editor reads it without a library or with one that is already
there (Emacs has `json-parse-string`), `nc` can be used by hand, and the server
needs no new dependency (bencode would need a parser on the Emacs side and is
unreadable when debugging). The server has its own small JSON reader/writer.

A request has `id` (any string, chosen by the client) and `op`. Every response
carries the `id` of the request (and `session` when there is one). A request can
have **several** responses; the last one has `status` containing `"done"`.

## Sessions

A session has its own environment (own definitions and `*1 *2 *3 *e`, as in the
REPL). Without `session`, `eval` uses the connection's default session, created
at the first `eval`. `clone` creates others. Sessions die with their connection.

Evals of different sessions (and connections) are accepted at the same time, but run one
at a time, server-wide, because the capture of `stdout` is global: an `eval` waits for a
slow one in another session. The `id` keeps the messages of each request apart.

## Ops

### `eval`

Request: `code` (string, one or more forms); optional `session`, `file`, `line`,
`column` (where `code` starts in the file, 1-based, so that errors report the
position in the file; default 1:1).

Responses, in the order they happen:

| key | meaning |
|---|---|
| `value` | printed value of a form (one message per form) |
| `out` | text written to stdout (chunks) |
| `err` | text written to stderr (chunks) |
| `ex`, `line`, `column`, `file` | error: message, position of the start of the form (of the point, for a read error), `file` as given. The evaluation stops. |
| `status` | `["done"]`; `["done","error"]` after an error; `["done","interrupted"]` after an `interrupt` |

Evaluations of a server run one at a time (stdout is redirected during one);
others wait.

```
→ {"id":"1","op":"eval","code":"(println \"oi\") (+ 1 2)"}
← {"id":"1","session":"…","out":"oi\n"}
← {"id":"1","session":"…","value":"nil"}
← {"id":"1","session":"…","value":"3"}
← {"id":"1","session":"…","status":["done"]}
```

### `interrupt`

`interrupt-id` is the `id` of an `eval` in progress (optional `session`).
Cancels it; the `eval` ends with `["done","interrupted"]`. If nothing is running
with that id, the status is `["done","session-idle"]`. An `interrupt` only reaches the
session it names (the default one without `session`): for an `eval` of another session
it answers `session-idle` and the `eval` goes on.

Limit: the interruption is delivered at a yield point of the Julia task (`sleep`,
I/O, waiting for a `Channel`/`Task`...). A loop that computes without ever
yielding cannot be interrupted this way.

### `describe`

Returns `protocol` (version, now 1), `versions` (`lia`, `julia`) and `ops` (name →
description).

### `clone`

Returns `new-session`.

### `close`

With `session`: closes that session (the others of the connection live on; closing it
again, or using it afterwards, is an error). Without: closes the connection.

### `load-file`

`path` (a file). Evaluates it form by form in the session (like `(load ...)`; a relative
`(load ...)` inside it is relative to the file), with `out`/`err` as in `eval`. No `value`
messages. On error: `ex`, `line`, `column`, `file` (the real path) and status
`["done","error"]`. A path that does not exist gets `err` and `["done","error"]`.

### `complete`

`prefix` (string; optional `limit`, default 1000). Names are in Lia spelling (`zzq_foo` is `zzq-foo`; `_` and `-` in `prefix` match alike). Response `completions`: a list of
`{"candidate", "type", "symbol"}`, sorted. Sources: special forms, macros, names defined
in the session, Lia core functions and the Julia names of `Base` and of the session's
module (`sqr` → `sqrt`). `type` is `function`, `macro`, `special-form`, `variable`,
`type` or `module`. If `prefix` has a `\` token (`\alp`), the candidates are the LaTeX/emoji
names of the REPL (`type` `"latex"`, `candidate` `\alpha`, `symbol` `α`); an exact name
gives just that one.

### `doc`

`symbol`. Response `found`, `kind`, `arglist` (list of strings) and `doc`. For names
defined in the session (`defun`, `defmacro`, `defgeneric`, `defmethod`, `defstruct`,
`defvar`, `defparameter`): the lambda list and the docstring (one `arglist` per
`defmethod`). For Julia names: the docstring and the signatures of up to 10 methods.

### `macroexpand`, `macroexpand-1`

`code` (exactly one form). Response `expansion` (printed form): `macroexpand` expands the
macro at the head until it is not a macro call, `macroexpand-1` expands one step. A
read or macro error gets `ex` and `["done","error"]`.

### `find-definition`

`symbol`. Response `definitions`: a list of `{"kind", "file", "line", "column"}` (1-based)
of the `def*` forms evaluated at the top level (also inside `progn`) through `eval`
with `file`/`line`/`column`, `load-file` or `(load ...)`. Forms evaluated without `file`
are not recorded. For a Julia function, the methods (up to 20) with `kind`
`"julia-method"` and the file in Julia's sources.

## Errors

A bad request (not JSON, a truncated line, unknown `op`, unknown session, a missing or
wrongly typed argument) gets a message with `err` and `status` `["done","error"]`.
Blank lines are ignored. Errors in the evaluated code, or in the server, never
end it or the connection.

## From Julia

```julia
using Lia
srv = Lia.start_server(0)     # background; srv.port
Lia.close_server(srv)
```
