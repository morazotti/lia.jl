# Loader: loads source files one top-level form at a time.
#
# Each form is read, macroexpanded/compiled and evaluated before the next one is
# compiled: a `defmacro`/`defun` only exists for the next form after it has been
# evaluated (World Age; see `eval_form`).
#
# Source code extensions: `.lia` (preferred) and `.lisp`. For a name without extension,
# the order here is the precedence: `util.lia` wins over `util.lisp`.

const SOURCE_EXTS = (".lia", ".lisp")

"""
    find_source(base; dirs=["."]) -> Union{String,Nothing}

Looks for `base` (a relative path, with or without the `.lia`/`.lisp` extension) in `dirs`.
A name with an explicit extension matches only that file; without one, `base.lia` is tried
before `base.lisp`.
"""
function find_source(base::AbstractString; dirs=["."])
    for d in dirs
        p = joinpath(d, base)
        isfile(p) && splitext(p)[2] in SOURCE_EXTS && return p
        for ext in SOURCE_EXTS
            isfile(p * ext) && return p * ext
        end
    end
    nothing
end

"Describes a read, compile or run-time error for the user."
function error_message(e)
    e isa ReaderError ? string("Read error: ", e.msg, " (line ", e.line, ", column ", e.col, ")") :
    e isa CompileError ? string("Compile error: ", e.msg) :
    string("Error: ", sprint(showerror, e), restart_note(e))
end

"""
    load_string(src, env=new_env()) -> value

Reads and evaluates `src` form by form in `env`; returns the value of the last form. Reading
is incremental: a read error after a good form does not undo
its evaluation.
"""
function load_string(src::AbstractString, env::CEnv=new_env())
    r = PosReader(IOBuffer(src))
    v = nothing
    while true
        f = read_file_form(r)
        f === EOF_MARK && return v
        v = eval_form(f, env)
        env = next_env(f, env)
    end
end

# ---- definitions registry (find-definition, doc/arglist in the server) ------------

"Where and how a top-level `def*` form was evaluated: name, kind (`defun`...), file, position, arglist, docstring."
struct DefInfo
    kind::Symbol
    name::String
    file::String
    line::Int
    col::Int
    arglist::String
    doc::String
end

const DEF_KINDS = (:defun, :defmacro, :defgeneric, :defmethod, :defstruct, :defvar, :defparameter)

# (module, name as written) -> definitions; a function can have several (defmethod)
const DEFINITIONS = Dict{Tuple{Module,String},Vector{DefInfo}}()

_doc_at(a, i) = length(a) > i && a[i] isa AbstractString ? String(a[i]) : ""

"""
    record_definition!(env, form, file, line, col)

If `form` is a top-level `defun`/`defmacro`/`defgeneric`/`defmethod`/`defstruct`/`defvar`/
`defparameter` (also inside a `progn`), registers it with the position where it starts.
"""
function record_definition!(env::CEnv, form, file::AbstractString, line::Int, col::Int)
    _islist(form) || return
    k = _head(form)
    a = form.args[2:end]
    if k === :progn
        foreach(f -> record_definition!(env, f, file, line, col), a)
        return
    end
    k in DEF_KINDS && !isempty(a) || return
    if k === :defstruct   # (defstruct ^:mutable name ...): the flags come before the name
        i = findfirst(x -> !_is_flag(x), a)
        i === nothing && return
        a = a[i:end]
    end
    nm = a[1]
    nm = _islist(nm) && k === :defstruct && !isempty(nm.args) ? nm.args[1] : nm
    name = print_str(nm)
    arglist = k in (:defun, :defmacro, :defgeneric, :defmethod) && length(a) >= 2 ? print_str(a[2]) : ""
    doc = k === :defstruct ? _doc_at(a, 2) :
          k in (:defvar, :defparameter, :defgeneric) ? _doc_at(a, 3) :
          length(a) > 3 ? _doc_at(a, 3) : ""   # defun/defmacro/defmethod: a lone string is the value
    infos = get!(Vector{DefInfo}, DEFINITIONS, (env.mod, name))
    filter!(d -> !(d.kind === k && (k !== :defmethod || d.arglist == arglist)), infos)
    push!(infos, DefInfo(k, name, String(file), line, col, arglist, doc))
    nothing
end

# Files being loaded (innermost last), as real paths: base for a relative
# `(load ...)` and cycle detection.
const LOADING = String[]

"Error in a file: where (`file:line[:column]`) and the original exception."
struct FileError <: Exception
    where_::String
    inner::Any
end

# Runs `path` form by form in `env`; errors come out as `FileError`.
function _run_file(path::AbstractString, env::CEnv)
    real = realpath(path)
    push!(LOADING, real)
    try
        r = PosReader(IOBuffer(read(path, String)))
        while true
            line = r.line
            try
                _skip_ws!(r)   # the form's line is that of its first token, not of a comment
                line, col = r.line, r.col
                f = read_file_form(r)
                f === EOF_MARK && return nothing
                eval_form(f, env)
                record_definition!(env, f, real, line, col)
                env = next_env(f, env)
            catch e
                e isa InterruptException && rethrow()
                throw(FileError(e isa ReaderError ? string(path, ":", e.line, ":", e.col) : string(path, ":", line), e))
            end
        end
    finally
        pop!(LOADING)
    end
end

"""
    load_file(path, env=new_env(); err=stderr) -> Bool

Runs the file form by form in `env`. On error, prints `file:line:column`
(read) or `file:line` (start of the form) to `err`, stops and returns `false`.
"""
function load_file(path::AbstractString, env::CEnv=new_env(); err::IO=stderr)
    isfile(path) || (println(err, "lia: file not found: ", path); return false)
    try
        _run_file(path, env)
        true
    catch e
        e isa FileError || rethrow()
        println(err, e.where_, ": ", error_message(e.inner))
        false
    end
end

# `(load "file")`: evaluates another .lia/.lisp in `env`; the path is relative to the file
# being loaded (or to the working directory, if there is no current file).
function include_lisp(env::CEnv, name)
    name isa AbstractString || throw(CompileError("load: expected a path (string), got $(print_str(name))"))
    dir = isempty(LOADING) ? pwd() : dirname(LOADING[end])
    path = find_source(name; dirs=[dir])
    path === nothing && throw(CompileError("load: file not found: $name (searched in $dir)"))
    real = realpath(path)
    if real in LOADING
        chain = join([basename(p) for p in LOADING[findfirst(==(real), LOADING):end]], " -> ")
        throw(CompileError("load: include cycle: $chain -> $(basename(real))"))
    end
    try
        _run_file(path, env)
    catch e
        e isa FileError && throw(CompileError(string(e.where_, ": ", error_message(e.inner))))
        rethrow()
    end
    true
end

@special "load" a e (_arity("load", a, 1); Expr(:call, _R(@__MODULE__, :include_lisp), e, compile_form(a[1], e)))

# `(compile-form 'f)`: returns the Julia Expr that `f` would generate in `env`, without evaluating it.
# A literal `'f` is wrapped in `Ref`: Julia's lowering would turn the
# Expr(:list) of a QuoteNode into a vector when passing it as a call argument.
_compile_form_value(env::CEnv, form) = compile_form(form isa Ref ? form[] : form, env)

@special "compile-form" a e begin
    _arity("compile-form", a, 1)
    arg = a[1]
    q = arg isa Expr && arg.head === :quote ? arg.args[1] :
        _islist(arg) && _head(arg) === :quote && length(arg.args) == 2 ? arg.args[2] : missing
    if q !== missing
        Expr(:call, _R(@__MODULE__, :_compile_form_value), e, Ref{Any}(q))
    else
        Expr(:call, _R(@__MODULE__, :_compile_form_value), e, compile_form(arg, e))
    end
end
