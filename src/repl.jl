# REPL and command line.
#
# - repl(in, out)    read-eval-print loop; incomplete input keeps reading
# - repl_tty()       REPL with line editing and Tab (\alpha<TAB> -> α)
# - main(args)       entry point of `lia` (bin/lia)
#
# The REPL keeps *1, *2, *3 (last results) and *e (last error) as globals
# of the environment module. Errors never end the loop.

using REPL

"Global environment of the REPL and the command line (a `user` module)."
const USER_ENV = Ref{CEnv}()
user_env() = isassigned(USER_ENV) ? USER_ENV[] : (USER_ENV[] = NAMESPACES[:user] = new_env(Module(:user)))

"Discards the global environment; the next use creates a new one."
reset_env!() = (USER_ENV[] = NAMESPACES[:user] = new_env(Module(:user)))

"""
    input_complete(text) -> Bool

`false` if `text` ends in the middle of a form (open parentheses, string or block
comment), i.e. the REPL should keep reading; real read errors count as
complete (they will be reported on evaluation).
"""
function input_complete(text::AbstractString)
    try
        read_all(text)
        true
    catch e
        e isa ReaderError && (startswith(e.msg, "EOF inside") || startswith(e.msg, "EOF after")) ? false : true
    end
end

_set_var!(env::CEnv, name::Symbol, v) = Core.eval(env.mod, Expr(:global, Expr(:(=), name, QuoteNode(v))))

const _REPL_VARS = (Symbol("*1"), Symbol("*2"), Symbol("*3"), Symbol("*e"))

function _init_repl_vars!(env::CEnv)
    for n in _REPL_VARS
        Base.invokelatest(isdefined, env.mod, n) || _set_var!(env, n, nothing)
    end
end

function _push_result!(env::CEnv, v)
    _init_repl_vars!(env)
    old1 = Base.invokelatest(getglobal, env.mod, _REPL_VARS[1])
    old2 = Base.invokelatest(getglobal, env.mod, _REPL_VARS[2])
    _set_var!(env, _REPL_VARS[3], old2); _set_var!(env, _REPL_VARS[2], old1); _set_var!(env, _REPL_VARS[1], v)
end

function _record_error!(env::CEnv, e)
    _init_repl_vars!(env)
    _set_var!(env, _REPL_VARS[4], e)
end

# "λia> " in `user`, "λia my.app> " in another namespace
function _prompt(env::CEnv)
    n = ns_name(env)
    haskey(NAMESPACES, n) && n !== :user ? string("λia ", n, "> ") : "λia> "
end

"Evaluates the text (one or more forms) in the REPL: prints each result, stores *1/*e. Returns the environment (an `ns` form changes it)."
_repl_eval(text::AbstractString, out::IO, err::IO, env::CEnv) =
    with_interactive_read_eval(() -> _repl_eval_(text, out, err, env))

function _repl_eval_(text::AbstractString, out::IO, err::IO, env::CEnv)
    r = PosReader(IOBuffer(text))
    while true
        try
            f = read_form(r; eof_error=false, eof_value=EOF_MARK)
            f === EOF_MARK && return env
            v = eval_form(f, env)
            _push_result!(env, v)
            println(out, Base.invokelatest(print_str, v))
            env = next_env(f, env)
        catch e
            e isa InterruptException && rethrow()
            println(err, error_message(e))
            _record_error!(env, e)
            e isa ReaderError && return env   # the reader does not recover in the middle of a form
        end
    end
end

# function, not const: homedir() at precompile time would be baked into the package
history_file() = joinpath(homedir(), ".lia_history")
const HISTORY_SEP = "\n\x01\n"

_load_history() = isfile(history_file()) ? filter(!isempty, split(read(history_file(), String), HISTORY_SEP)) : String[]

function _save_history(hist)
    try
        write(history_file(), join(Base.last(hist, 500), HISTORY_SEP))
    catch e
        e isa InterruptException && rethrow()
        @warn "could not write the history" HISTORY_FILE=history_file() exception=e
    end
end

const QUIT_INPUTS = (":quit", ":q", "(exit)", "(quit)")

"""
    repl(input=stdin, out=stdout; err=out, prompt=true, history=false, env=user_env())

REPL loop. Reads lines; if the form is incomplete, keeps reading (continuation
prompt). `:quit`, `(exit)` or EOF end it. Errors are printed to `err` and
the loop continues. With `history`, entries go to ~/.lia_history.
"""
function repl(input::IO=stdin, out::IO=stdout; err::IO=out, prompt::Bool=true,
              history::Bool=false, env::CEnv=user_env())
    hist = history ? _load_history() : String[]
    _init_repl_vars!(env)
    buf = ""
    while true
        if prompt
            print(out, isempty(buf) ? _prompt(env) : "   ...> ")
            flush(out)
        end
        if eof(input)
            isempty(buf) || (env = _repl_eval(buf, out, err, env))   # ends in the middle of a form
            prompt && println(out)
            break
        end
        line = readline(input)
        buf = isempty(buf) ? line : string(buf, "\n", line)
        if isempty(strip(buf))
            buf = ""
            continue
        end
        strip(buf) in QUIT_INPUTS && break
        input_complete(buf) || continue
        push!(hist, buf)
        env = _repl_eval(buf, out, err, env)
        buf = ""
    end
    history && _save_history(hist)
    nothing
end

# ---- Tab: \alpha<TAB> -> α --------------------------------------------------

"""
    latex_completions(before) -> (candidates, partial)

Completes the `\\...` token ending at `before` (the text before the cursor) with
`REPL.REPLCompletions.latex_symbols` (`\\alpha` -> `α`) and `emoji_symbols`
(`\\:smile:`). With no backslash token, returns `([], "")`. With an exact
name, one candidate (the symbol); with a prefix, the names that complete it.
"""
function latex_completions(before::AbstractString)
    m = match(r"\\[^\s()\[\]{}\"'`,;\\]*$", before)
    m === nothing && return String[], ""
    tok = String(m.match)
    haskey(REPL.REPLCompletions.latex_symbols, tok) && return [REPL.REPLCompletions.latex_symbols[tok]], tok
    haskey(REPL.REPLCompletions.emoji_symbols, tok) && return [REPL.REPLCompletions.emoji_symbols[tok]], tok
    cands = String[]
    for tbl in (REPL.REPLCompletions.latex_symbols, REPL.REPLCompletions.emoji_symbols)
        for k in keys(tbl)
            startswith(k, tok) && push!(cands, k)
        end
    end
    sort!(cands), tok
end

"REPL completion provider: only LaTeX/emoji symbols (`\\alpha<TAB>`)."
struct LiaCompletions <: REPL.LineEdit.CompletionProvider end

function REPL.LineEdit.complete_line(::LiaCompletions, s::REPL.LineEdit.PromptState; hint::Bool=false)
    full = REPL.LineEdit.input_string(s)
    before = String(codeunits(full)[1:position(s)])
    cands, tok = latex_completions(before)
    cands, tok, !isempty(cands)
end
REPL.LineEdit.complete_line(c::LiaCompletions, s::REPL.LineEdit.PromptState, ::Module; hint::Bool=false) =
    REPL.LineEdit.complete_line(c, s; hint)

"""
    repl_tty(; history=true, env=user_env())

Interactive REPL with line editing (stdlib REPL.LineEdit): arrows, Home/End,
Ctrl-A/E/K/U/W, history with up/down and Ctrl-R, and Tab completing `\\alpha`
to `α`. Enter on an incomplete form inserts a new line. Ctrl-D (empty line)
exits; Ctrl-C discards the line. Should only be used when stdin and stdout are terminals.
"""
function repl_tty(; history::Bool=true, env::CEnv=user_env())
    term = REPL.Terminals.TTYTerminal(get(ENV, "TERM", "dumb"), stdin, stdout, stderr)
    hp = REPL.REPLHistoryProvider(Dict{Symbol,Any}())
    entries = history ? _load_history() : String[]
    prompt = REPL.LineEdit.Prompt("λia> ";
        prompt_prefix="\e[32m", prompt_suffix="\e[0m",
        complete=LiaCompletions(),
        on_enter=s -> input_complete(REPL.LineEdit.input_string(s)))
    prompt.hist = hp
    hp.mode_mapping[:lia] = prompt
    prompt.keymap_dict = REPL.LineEdit.keymap(Dict{Any,Any}[
        REPL.LineEdit.history_keymap, REPL.LineEdit.default_keymap, REPL.LineEdit.escape_defaults])
    _remember!(e) = push!(hp.history, REPL.HistEntry(:lia, REPL.now(REPL.UTC), e, 0))
    foreach(_remember!, entries)
    REPL.history_reset_state(hp)
    interface = REPL.LineEdit.ModalInterface([prompt])
    s = REPL.LineEdit.init_state(term, interface)
    _init_repl_vars!(env)
    while true
        local buf, ok
        try
            buf, ok, _ = REPL.LineEdit.prompt!(term, interface, s)
        catch e
            e isa InterruptException || rethrow()
            println(stdout, "^C")
            continue
        end
        ok || (println(stdout); break)
        text = String(take!(buf))
        isempty(strip(text)) && continue
        strip(text) in QUIT_INPUTS && break
        push!(entries, text)
        _remember!(text)
        REPL.history_reset_state(hp)
        try
            env = _repl_eval(text, stdout, stdout, env)
        catch e
            e isa InterruptException || rethrow()
            println(stdout, "^C")   # Ctrl-C during the eval: back to the prompt
        end
    end
    history && _save_history(entries)
    nothing
end

"REPL of `lia` with no arguments: with line editing on a terminal, plain on a pipe."
function _interactive_repl()
    if stdin isa Base.TTY && stdout isa Base.TTY
        try
            return repl_tty()
        catch e
            e isa InterruptException && rethrow()
            println(stderr, "lia: line editing unavailable (", sprint(showerror, e), "); using plain REPL")
        end
    end
    repl(stdin, stdout; history=true)
end

"Directory of the user's environment (set by `setup_user_env!`)."
const USER_ENV_DIR = Ref{String}("")

"""
    user_env_dir() -> String

Directory of the user's package environment (where `lia--add` installs): the one
`bin/lia` found (LIA_USER_ENV), or else Julia's global environment (`@v#.#`).
"""
function user_env_dir()
    isempty(USER_ENV_DIR[]) && setup_user_env!()
    USER_ENV_DIR[]
end

"""
    setup_user_env!() -> String

Stacks the user's environment (LIA_USER_ENV) on LOAD_PATH right after Lia's own
(`"@"`), idempotently, so `using`/`import-julia` see its packages. Lia's environment
wins on version conflicts. Without LIA_USER_ENV the user's environment is the global
one, already on LOAD_PATH. Never touches Lia's Project.toml or Manifest.toml.
"""
function setup_user_env!()
    dir = get(ENV, "LIA_USER_ENV", "")
    if isempty(dir)
        dir = dirname(Base.load_path_expand("@v#.#"))
    else
        dir = abspath(dir)
        if !(dir in LOAD_PATH)
            i = findfirst(==("@"), LOAD_PATH)
            insert!(LOAD_PATH, i === nothing ? 1 : i + 1, dir)
        end
    end
    USER_ENV_DIR[] = dir
end

const USAGE = """
usage: lia [--env=DIR] [options] [file.lia [args...]]
  (no arguments)     starts the REPL (Tab completes \\alpha to α)
  file.lia           runs the file
  -e EXPR            evaluates EXPR and prints the result
  --read-eval        enables #. (read-eval) everywhere, files included
  --no-read-eval     disables #. everywhere (default: on in the REPL and -e, off in files)
  -i file.lia        runs the file and enters the REPL
  compile file.lia [-o out.jl]
                     generates .jl modules (one per .lia/.lisp; (load ...) becomes include)
  new NAME           creates the project skeleton NAME/ (Project.toml, src/main.lia, README.md)
  --server [PORT] [--port-file FILE]
                     nREPL-like server on 127.0.0.1 (random port by default; the port
                     goes to stdout and to FILE, default .lia-port); see docs/server.md
  --env=DIR          user package environment (else JULIA_PROJECT, else Project.toml
                     in the current directory, else Julia's global @v#.#)
  -h, --help         this help
"""

"Entry point of `lia`; returns the exit code."
function main(args::AbstractVector{<:AbstractString}=ARGS)
    setup_user_env!()
    args = collect(args)
    while !isempty(args) && args[1] in ("--read-eval", "--no-read-eval")
        READ_EVAL[] = popfirst!(args) == "--read-eval"
    end
    isempty(args) && (_interactive_repl(); return 0)
    a = args[1]
    a == "--server" && return server_main(args[2:end])
    a == "compile" && return compile_main(args[2:end])
    a == "new" && return new_main(args[2:end])
    env = user_env()
    if a in ("-h", "--help")
        print(USAGE)
        return 0
    elseif a == "-e"
        length(args) >= 2 || (println(stderr, "lia: -e needs an expression"); return 2)
        try
            r = PosReader(IOBuffer(args[2]))
            with_interactive_read_eval() do
                while (f = read_form(r; eof_error=false, eof_value=EOF_MARK)) !== EOF_MARK
                    println(Base.invokelatest(print_str, eval_form(f, env)))
                    env = next_env(f, env)
                end
            end
        catch e
            e isa InterruptException && rethrow()
            println(stderr, error_message(e))
            return 1
        end
        return 0
    elseif a == "-i"
        length(args) >= 2 || (println(stderr, "lia: -i needs a file"); return 2)
        ok = load_file(args[2], env)
        _interactive_repl()
        return ok ? 0 : 1
    elseif startswith(a, "-")
        println(stderr, "lia: unknown option: ", a); print(stderr, USAGE)
        return 2
    end
    _set_var!(env, Symbol("*command-line-args*"), String.(args[2:end]))
    return load_file(a, env) ? 0 : 1
end
