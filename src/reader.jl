# reader: reads Common Lisp text (Lisp-1, case-sensitive, Unicode) and returns
# forms made of native Julia values (see data.jl).
#
# - read_form(io)       reads one form from a stream (EOF -> error, or eof_value)
# - read_string(s)      reads the first form of a string
# - read_all(s)         reads all forms, into a Vector{Any}
#
# Sugar: 'x -> (quote x); `x -> (quasiquote x); ~x -> (unquote x);
# ~@x -> (unquote_splice x), all as Expr. The comma is whitespace, as in Clojure.
# Comments: ; and #| |# (nestable); #_ form discards the next form.
# [a b c] reads as a Vector. # dispatch: #'f (read as f), #x #b #o, #\c.
# (#(...), #nA(...) and #c(...) were removed: a clear error points to [...], (matrix ...), (complex re im).)
# Conditional reading: #+ expr form / #- expr form (see FEATURES). #.expr (read-eval, see READ_EVAL). Out of scope: #p.

struct ReaderError <: Exception
    msg::String
    line::Int
    col::Int
end

Base.showerror(io::IO, e::ReaderError) =
    print(io, "ReaderError: ", e.msg, " (line ", e.line, ", column ", e.col, ")")

# Stream with position (line/column, 1-based).
mutable struct PosReader{T<:IO}
    io::T
    line::Int
    col::Int
end

PosReader(io::IO) = PosReader(io, 1, 1)

_peek(r::PosReader) = eof(r.io) ? nothing : peek(r.io, Char)

function _next!(r::PosReader)
    eof(r.io) && return nothing
    c = read(r.io, Char)
    if c == '\n'
        r.line += 1
        r.col = 1
    else
        r.col += 1
    end
    c
end

_err(r::PosReader, msg) = throw(ReaderError(msg, r.line, r.col))

struct EofMark end   # end of text
const EOF_MARK = EofMark()
struct Discard end   # result of #| |# (nothing read)
const DISCARD = Discard()
struct Closer end    # the closing delimiter expected by the context
const CLOSE = Closer()

_iswhite(c) = isspace(c) || c == ','
_isterminating(c) = c === nothing || _iswhite(c) || c in "()[]\"';`{}"

function _skip_ws!(r::PosReader)
    while true
        c = _peek(r)
        if c !== nothing && _iswhite(c)
            _next!(r)
        elseif c == ';'
            while (c = _peek(r)) !== nothing && c != '\n'
                _next!(r)
            end
        else
            return
        end
    end
end

function _read_token!(r::PosReader)
    buf = IOBuffer()
    while !_isterminating(_peek(r))
        write(buf, _next!(r))
    end
    String(take!(buf))
end

# Reads a form; returns DISCARD for #| |# and CLOSE on seeing the expected closer.
function _read_one!(r::PosReader, closer)
    _skip_ws!(r)
    c = _peek(r)
    c === nothing && return EOF_MARK
    if c in ")]}"
        c == closer && return CLOSE
        line, col = r.line, r.col
        _next!(r)
        throw(ReaderError("unexpected delimiter '$c'", line, col))
    end
    _dispatch!(r, c)
end

# Reads the next actual form (skipping block comments).
function _read_form!(r::PosReader, closer, what, line, col)
    while true
        x = _read_one!(r, closer)
        x === EOF_MARK && throw(ReaderError("EOF inside $what", line, col))
        x === DISCARD && continue
        return x
    end
end

function _read_seq!(r::PosReader, closer, what)
    line, col = r.line, r.col - 1
    items = Any[]
    while true
        x = _read_one!(r, closer)
        x === EOF_MARK && throw(ReaderError("EOF inside $what (opened here); missing '$closer'", line, col))
        x === CLOSE && (_next!(r); return items, line, col)
        x === DISCARD && continue
        push!(items, x)
    end
end

function _dispatch!(r::PosReader, c::Char)
    if c == '('
        _next!(r); items, = _read_seq!(r, ')', "list"); Expr(:list, items...)
    elseif c == '['
        _next!(r); items, = _read_seq!(r, ']', "vector"); convert(Vector{Any}, items)
    elseif c == '{'
        _next!(r); items, line, col = _read_seq!(r, '}', "dictionary")
        isodd(length(items)) && throw(ReaderError("dictionary needs an even number of forms", line, col))
        d = Dict{Any,Any}()
        for i in 1:2:length(items)
            d[items[i]] = items[i+1]
        end
        d
    elseif c == '"'
        _read_string!(r)
    elseif c == '\''
        _wrap!(r, :quote)
    elseif c == '`'
        _wrap!(r, :quasiquote)
    elseif c == '~'
        _next!(r)
        n = _peek(r)
        if n == '@'
            _next!(r); _wrap_next!(r, :unquote_splice)
        elseif n === nothing || _iswhite(n) || n in ")]}"
            Symbol("~")   # the bare operator
        else
            _wrap_next!(r, :unquote)
        end
    elseif c == '#'
        _read_hash!(r)
    else
        _read_atom!(r)
    end
end

function _wrap!(r::PosReader, head)
    _next!(r)
    _wrap_next!(r, head)
end

function _wrap_next!(r::PosReader, head)
    line, col = r.line, r.col
    x = _read_form!(r, nothing, "form after '$head'", line, col)
    Expr(head, x)
end

# ---- features (#+ and #-) -----------------------------------------------------

function _default_features()
    fs = [:julia, :lia, Symbol("julia-$(VERSION.major)"), Symbol("julia-$(VERSION.major).$(VERSION.minor)")]
    Sys.islinux() && push!(fs, :linux)
    Sys.isapple() && push!(fs, :macos)
    Sys.iswindows() && push!(fs, :windows)
    Sys.isunix() && push!(fs, :unix)
    push!(fs, Symbol(Sys.ARCH))
    fs
end

"The features seen by `#+` and `#-` (symbols, without the colon); `push!` to add one."
const FEATURES = _default_features()

_feature_name(x) = x isa QuoteNode ? x.value : x

# Evaluates a feature expression: a feature, or (and ...), (or ...), (not x).
# An unknown feature is false.
function _feature_true(x, line, col)
    x = _feature_name(x)
    if x isa Symbol
        return x in FEATURES
    elseif x isa Expr && x.head === :list && !isempty(x.args) && x.args[1] in (:and, :or, :not)
        h, args = x.args[1], x.args[2:end]
        if h === :not
            length(args) == 1 || throw(ReaderError("(not ...) in a feature expression takes one argument", line, col))
            return !_feature_true(args[1], line, col)
        end
        h === :and && return all(a -> _feature_true(a, line, col), args)
        return any(a -> _feature_true(a, line, col), args)
    end
    throw(ReaderError("invalid feature expression: $(print_str(x))", line, col))
end

# After "#+" or "#-": reads the feature expression and the next form; returns the
# form if the condition holds, else DISCARD. The skipped form is still read (to find
# where it ends), but never turned into code.
function _read_conditional!(r::PosReader, positive::Bool, line, col)
    sign = positive ? '+' : '-'
    function next_form(what)
        x = _read_form!(r, nothing, what, line, col)
        while x === DISCARD   # block comments between the parts
            x = _read_form!(r, nothing, what, line, col)
        end
        x
    end
    expr = next_form("feature expression after #$sign")
    ok = _feature_true(expr, line, col) == positive
    form = next_form("form after #$sign")
    ok ? form : DISCARD
end

# ---- read-eval (#.) ----------------------------------------------------------

"""
`*read-eval*`: `nothing` (the default) follows the context, `true`/`false` is an
explicit choice (`--read-eval`, `--no-read-eval`). The context is on for the REPL and
`-e` (`READ_EVAL_INTERACTIVE`) and off for files and AOT: `#.` in third-party code
runs code while reading.
"""
const READ_EVAL = Ref{Union{Bool,Nothing}}(nothing)
const READ_EVAL_INTERACTIVE = Ref(false)

read_eval_enabled() = something(READ_EVAL[], READ_EVAL_INTERACTIVE[])

"Runs `f()` with the interactive read-eval default set to `on`."
function with_interactive_read_eval(f, on::Bool=true)
    old = READ_EVAL_INTERACTIVE[]
    READ_EVAL_INTERACTIVE[] = on
    try
        f()
    finally
        READ_EVAL_INTERACTIVE[] = old
    end
end

# Reads the next form of a file or string being loaded: `#.` there only runs if the user
# turned read-eval on explicitly (READ_EVAL), never because we were called from the REPL or -e.
read_file_form(r::PosReader) =
    with_interactive_read_eval(() -> read_form(r; eof_error=false, eof_value=EOF_MARK), false)

# After "#.": reads one form and evaluates it, through the compiler's own eval path
# (`eval_form`, in the user environment); the value is the form read.
function _read_eval!(r::PosReader, line, col)
    read_eval_enabled() ||
        throw(ReaderError("#. (read-eval) is disabled: *read-eval* is off (--read-eval enables it)", line, col))
    x = _read_form!(r, nothing, "form after #.", line, col)
    while x === DISCARD
        x = _read_form!(r, nothing, "form after #.", line, col)
    end
    eval_form(x, user_env())
end

# ---- # dispatch -------------------------------------------------------------

function _read_radix!(r::PosReader, base::Int, line, col, name)
    tok = _read_token!(r)
    v = tryparse(BigInt, tok; base=base)
    v === nothing && throw(ReaderError("invalid number after #$name: $tok", line, col))
    typemin(Int) <= v <= typemax(Int) ? Int(v) : v
end

# ---- anonymous functions: #(... % ...) ---------------------------------------

# While the body of a #(...) is read, `true`: a nested #(...) is an error, as in Clojure.
const ANON_FN_ACTIVE = Ref(false)

# The parameters a #(...) body uses: the highest %N, and whether %& appears.
mutable struct AnonArgs
    max::Int
    rest::Bool
end

_anon_param(n::Int) = Symbol("%", n)

# Replaces %, %N and %& by parameter symbols, recording which were seen.
function _anon_subst(x, a::AnonArgs, line, col)
    if x isa Symbol
        s = String(x)
        s == "%" && (a.max = max(a.max, 1); return _anon_param(1))
        s == "%&" && (a.rest = true; return Symbol("%&"))
        m = match(r"^%(\d+)$", s)
        if m !== nothing
            n = parse(Int, m[1])
            n >= 1 || throw(ReaderError("invalid parameter %0 in #(...): parameters start at %1", line, col))
            a.max = max(a.max, n)
            return x
        end
        x
    elseif x isa Expr
        Expr(x.head, [_anon_subst(y, a, line, col) for y in x.args]...)
    elseif x isa Vector
        Any[_anon_subst(y, a, line, col) for y in x]
    elseif x isa Dict
        Dict{Any,Any}(_anon_subst(k, a, line, col) => _anon_subst(v, a, line, col) for (k, v) in x)
    else
        x
    end
end

# After "#(": reads the body up to ")" and returns (fn [%1 ... &rest %&] (body...)).
function _read_anon_fn!(r::PosReader, line, col)
    ANON_FN_ACTIVE[] && throw(ReaderError("nested #(...) is not allowed", line, col))
    ANON_FN_ACTIVE[] = true
    items = try
        first(_read_seq!(r, ')', "anonymous function #(...)"))
    finally
        ANON_FN_ACTIVE[] = false
    end
    a = AnonArgs(0, false)
    body = Expr(:list, [_anon_subst(x, a, line, col) for x in items]...)
    params = Any[_anon_param(i) for i in 1:a.max]
    a.rest && push!(params, Symbol("&rest"), Symbol("%&"))
    Expr(:list, :fn, params, body)
end

function _read_hash!(r::PosReader)
    line, col = r.line, r.col
    _next!(r)
    c = _peek(r)
    if c == '('
        _next!(r); _read_anon_fn!(r, line, col)
    elseif c == '\''
        _next!(r)
        _read_form!(r, nothing, "form after #'", line, col)
    elseif c == '_'
        _next!(r)
        _read_form!(r, nothing, "form after #_", line, col)
        DISCARD
    elseif c == '+' || c == '-'
        _next!(r)
        _read_conditional!(r, c == '+', line, col)
    elseif c == '.'
        _next!(r)
        _read_eval!(r, line, col)
    elseif c == '|'
        _next!(r)
        _skip_block_comment!(r, line, col)
        DISCARD
    elseif c == '\\'
        _next!(r)
        _read_char!(r, line, col)
    elseif c !== nothing && isdigit(c)
        throw(ReaderError("#nA(...) was removed: write (matrix [[1 2] [3 4]]) for a matrix", line, col))
    elseif c in ('c', 'C')
        throw(ReaderError("#c(re im) was removed: write (complex re im)", line, col))
    elseif c in ('x', 'X')
        _next!(r); _read_radix!(r, 16, line, col, "x")
    elseif c in ('b', 'B')
        _next!(r); _read_radix!(r, 2, line, col, "b")
    elseif c in ('o', 'O')
        _next!(r); _read_radix!(r, 8, line, col, "o")
    else
        throw(ReaderError("dispatch '#$(c === nothing ? "" : c)' not supported", line, col))
    end
end

# #| ... |# with nesting; the initial "#|" has already been consumed.
function _skip_block_comment!(r::PosReader, line, col)
    depth = 1
    prev = nothing
    while depth > 0
        c = _next!(r)
        c === nothing && throw(ReaderError("EOF inside block comment (opened here)", line, col))
        if prev == '|' && c == '#'
            depth -= 1
            prev = nothing
        elseif prev == '#' && c == '|'
            depth += 1
            prev = nothing
        else
            prev = c
        end
    end
end

# ---- strings and characters ---------------------------------------------------

function _read_string!(r::PosReader)
    line, col = r.line, r.col
    _next!(r)
    buf = IOBuffer()
    while true
        c = _next!(r)
        c === nothing && throw(ReaderError("EOF inside string (opened here)", line, col))
        c == '"' && return String(take!(buf))
        if c == '\\'
            e = _next!(r)
            e === nothing && throw(ReaderError("EOF inside string (opened here)", line, col))
            if e == 'u'
                hex = String([something(_next!(r), ' ') for _ in 1:4])
                hex = replace(hex, '"' => '?')
                n = tryparse(UInt32, hex; base=16)
                n === nothing && _err(r, "invalid \\u escape: \\u$hex")
                write(buf, Char(n))
            else
                esc = e == 'n' ? '\n' : e == 't' ? '\t' : e == 'r' ? '\r' :
                      e == '0' ? '\0' : e in "\"\\" ? e : nothing
                esc === nothing && _err(r, "invalid escape in string: \\$e")
                write(buf, esc)
            end
        else
            write(buf, c)
        end
    end
end

const NAMED_CHARS = Dict("newline" => '\n', "linefeed" => '\n', "space" => ' ', "tab" => '\t',
                         "return" => '\r', "backspace" => '\b', "page" => '\f',
                         "rubout" => '\x7f', "delete" => '\x7f', "nul" => '\0', "null" => '\0')

# #\c: the "#\" has already been consumed. The first character counts even if it is a delimiter.
function _read_char!(r::PosReader, line, col)
    first = _next!(r)
    first === nothing && throw(ReaderError("EOF after '#\\'", line, col))
    buf = IOBuffer()
    write(buf, first)
    while !_isterminating(_peek(r))
        write(buf, _next!(r))
    end
    tok = String(take!(buf))
    length(tok) == 1 && return first
    haskey(NAMED_CHARS, lowercase(tok)) && return NAMED_CHARS[lowercase(tok)]
    if (tok[1] == 'u' || tok[1] == 'U') && length(tok) in 5:9
        n = tryparse(UInt32, tok[2:end]; base=16)
        n !== nothing && isvalid(Char, n) && return Char(n)
    end
    throw(ReaderError("unknown character: #\\$tok", line, col))
end

# ---- atoms -----------------------------------------------------------------

_isdig(c) = '0' <= c <= '9'

const INT_RE = r"^[+-]?\d+$"
const FLOAT_RE = r"^[+-]?(\d+\.\d*|\.\d+|\d+)([eE][+-]?\d+)?$"
const FLOAT32_RE = r"^[+-]?(\d+\.?\d*|\.\d+)f[+-]?\d+$"

# A number or nothing (then the token is a symbol, such as `1+` or `-`).
function _parse_number(tok::String, line=0, col=0)
    if occursin(INT_RE, tok)
        return something(tryparse(Int, tok), parse(BigInt, tok))
    elseif occursin(FLOAT32_RE, tok)
        return _finite(tryparse(Float32, replace(tok, 'f' => 'e')), tok, line, col)
    elseif occursin(FLOAT_RE, tok) && any(c -> c in ".eE", tok)
        return _finite(tryparse(Float64, tok), tok, line, col)
    end
    nothing
end

function _finite(x, tok, line, col)
    (x === nothing || isinf(x)) && throw(ReaderError("number out of range: $tok", line, col))
    x
end

_list(args...) = Expr(:list, args...)

# Path Plot:plot -> Expr(:., :Plot, QuoteNode(:plot)); A:B:c nests to the left.
function _path(tok::AbstractString, r::PosReader, line, col)
    parts = split(tok, ':'; keepempty=true)
    any(isempty, parts) && throw(ReaderError("invalid symbol: $tok", line, col))
    ex = Symbol(parts[1])
    for p in parts[2:end]
        ex = Expr(:., ex, QuoteNode(Symbol(p)))
    end
    ex
end

function _read_atom!(r::PosReader)
    line, col = r.line, r.col
    tok = _read_token!(r)
    isempty(tok) && throw(ReaderError("unexpected character '$(_next!(r))'", line, col))
    c = tok[1]
    if _isdig(c) || (length(tok) > 1 && c in "+-." && (_isdig(tok[2]) || (tok[2] == '.' && length(tok) > 2 && _isdig(tok[3]))))
        n = _parse_number(tok, line, col)
        n === nothing || return n
    end
    tok == "nil" && return nothing
    tok == "true" && return true
    tok == "false" && return false
    tok == "::" && return Symbol("::")
    # x::T e ::T -> (:: x T) / (:: T)
    if (i = findfirst("::", tok)) !== nothing
        left = tok[1:prevind(tok, first(i))]
        right = tok[nextind(tok, last(i)):end]
        (isempty(right) || startswith(right, ":")) && throw(ReaderError("invalid type annotation: $tok", line, col))
        T = _path(right, r, line, col)
        isempty(left) && return _list(Symbol("::"), T)
        return _list(Symbol("::"), _path(left, r, line, col), T)
    end
    if c == ':'
        length(tok) == 1 && throw(ReaderError("invalid keyword: $tok", line, col))
        return QuoteNode(Symbol(tok[2:end]))
    end
    # `^:const`, `^:mutable`: a metadata flag is one symbol, not a module path
    startswith(tok, "^:") && length(tok) > 2 && return Symbol(tok)
    occursin(':', tok) && return _path(tok, r, line, col)
    Symbol(tok)
end

# ---- API --------------------------------------------------------------------

"""
    read_form(io; eof_error=true, eof_value=nothing)

Reads a form from `io` (an `IO` or a `PosReader`). At EOF before any
form, throws `ReaderError` if `eof_error`, otherwise returns `eof_value`.
"""
function read_form(r::PosReader; eof_error::Bool=true, eof_value=nothing)
    while true
        x = _read_one!(r, nothing)
        if x === EOF_MARK
            eof_error && throw(ReaderError("EOF: no form to read", r.line, r.col))
            return eof_value
        end
        x === DISCARD && continue
        return x
    end
end

read_form(io::IO; kw...) = read_form(PosReader(io); kw...)

read_string(s::AbstractString; kw...) = read_form(IOBuffer(s); kw...)

function read_all(s::AbstractString)
    r = PosReader(IOBuffer(s))
    forms = Any[]
    while true
        x = read_form(r; eof_error=false, eof_value=EOF_MARK)
        x === EOF_MARK && return forms
        push!(forms, x)
    end
end
