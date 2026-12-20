# data: data model of the CL dialect and print_str.
#
# There are no custom structures: the reader returns native Julia values.
#
#   symbol     foo, foo-bar, +, ->     Symbol
#   :alpha                             QuoteNode(:alpha) (evaluates to the Symbol)
#   (f a b)                            Expr(:list, :f, :a, :b)
#   [1 2 3]                            Vector{Any}
#   (matrix [[1 2] [3 4]])             Matrix (built by `matrix`)
#   {:k v}                             Dict{Any,Any} (keys read as forms)
#   Plot:plot                          Expr(:., :Plot, QuoteNode(:plot))
#   x::T                               Expr(:list, :(::), :x, :T)
#   'x  `x  ~x  ~@x                    Expr(:quote/:quasiquote/:unquote/:unquote_splice, x)
#   nil / true / false                 nothing / true / false
#
# Vector, Dict and Array hold forms; the compiler evaluates them element by element.

# ---- kebab-case -> snake_case -----------------------------------------------

_isidchar(c::Char) = isletter(c) || isdigit(c) || c == '_'

"""
    kebab_to_snake(sym) -> Symbol

Converts `foo-bar` to `foo_bar` when generating Expr. Only replaces the '-' between two
identifier characters; `-`, `->`, `->>`, `1-` and `foo-` are left as they are.
"""
function kebab_to_snake(s::Symbol)
    str = String(s)
    # Clojure predicates: `even?` is `even_p`
    length(str) > 1 && endswith(str, '?') && _isidchar(str[prevind(str, lastindex(str))]) &&
        (str = str[1:prevind(str, lastindex(str))] * "_p"; s = Symbol(str))
    occursin('-', str) || return s
    cs = collect(str)
    for i in 2:length(cs)-1
        cs[i] == '-' && _isidchar(cs[i-1]) && _isidchar(cs[i+1]) && (cs[i] = '_')
    end
    Symbol(String(cs))
end

# ---- print_str --------------------------------------------------------------

_str_escape(s::AbstractString) =
    replace(s, '\\' => "\\\\", '"' => "\\\"", '\n' => "\\n", '\t' => "\\t", '\r' => "\\r")

const CHAR_NAMES = Dict('\n' => "Newline", ' ' => "Space", '\t' => "Tab", '\r' => "Return",
                        '\b' => "Backspace", '\f' => "Page", '\0' => "Nul", '\x7f' => "Rubout")

function _print_seq(io::IO, open, items, close)
    print(io, open)
    first = true
    for x in items
        first || print(io, ' ')
        first = false
        print_str(io, x)
    end
    print(io, close)
end

print_str(io::IO, x::Nothing) = print(io, "nil")
print_str(io::IO, x::Union{Bool,Number}) = print(io, x)
print_str(io::IO, x::AbstractString) = print(io, '"', _str_escape(x), '"')
print_str(io::IO, x::Char) = print(io, "#\\", get(CHAR_NAMES, x, string(x)))
print_str(io::IO, x::Symbol) = print(io, x)
print_str(io::IO, x::QuoteNode) = (print(io, ':'); print_str(io, x.value))
print_str(io::IO, x::AbstractVector) = _print_seq(io, "[", x, "]")
function print_str(io::IO, x::AbstractDict)
    print(io, '{')
    first = true
    for (k, v) in x
        first || print(io, ' ')
        first = false
        print_str(io, k); print(io, ' '); print_str(io, v)
    end
    print(io, '}')
end
function print_str(io::IO, x::AbstractMatrix)
    print(io, "(matrix ")
    _print_seq(io, "[", (collect(r) for r in eachrow(x)), "]")
    print(io, ')')
end
print_str(io::IO, x::AbstractArray) = show(io, x)
const QUOTE_PREFIX = Dict(:quote => "'", :quasiquote => "`", :unquote => "~", :unquote_splice => "~@")

function print_str(io::IO, x::Expr)
    if x.head === :list
        _print_seq(io, "(", x.args, ")")
    elseif x.head === :. && length(x.args) == 2 && x.args[2] isa QuoteNode
        print_str(io, x.args[1]); print(io, ':'); print(io, x.args[2].value)
    elseif x.head in (:quote, :quasiquote, :unquote, :unquote_splice) && length(x.args) == 1
        print(io, QUOTE_PREFIX[x.head])
        print_str(io, x.args[1])
    else
        show(io, x)   # Julia code: `:(1 + 2)`
    end
end
print_str(io::IO, x) = print(io, x)

print_str(x) = (io = IOBuffer(); print_str(io, x); String(take!(io)))
