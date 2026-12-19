# match: pattern matching as a macro of the core. It expands into let + cond, that is, a
# plain chain of `if`/`elseif`: no runtime machinery, so it costs what the hand-written
# conditional costs (see bench/match_bench.jl).
#
#   (match x
#     0      :zero              ; a literal: compared with ==
#     (or 1 2) :small           ; (or p ...): any of the alternatives
#     n      (* n 2)            ; a symbol binds the value
#     :else  :never)            ; the default (`_` as the pattern also matches anything)
#
#   (match [a b]               ; several scrutinees: a vector of patterns per clause
#     [0 _]  :first-zero
#     [x 0]  x
#     :else  nil)
#
# Without a matching clause (and no :else) the value is nil. A bound symbol is a plain
# `let` variable; `_` binds nothing. A symbol inside `or` matches anything and binds nothing.

_match_any(p) = p isa Symbol                  # `_`, `t` and every symbol match anything
_match_binds(p) = p isa Symbol && p !== :_ && p !== :t
_match_else(p) = p isa QuoteNode && p.value === :else

# The test of pattern `p` against the variable `g`; `true` when it always matches.
function _match_test(g, p)
    if _islist(p) && _head(p) === :or
        length(p.args) > 1 || throw(CompileError("match: (or ...) needs at least one pattern"))
        tests = [_match_test(g, q) for q in p.args[2:end]]
        any(==(true), tests) && return true
        return Expr(:list, :or, tests...)
    elseif _match_any(p)
        return true
    elseif p isa AbstractVector || p isa AbstractDict || _islist(p)
        throw(CompileError("match: unsupported pattern $(print_str(p))"))
    end
    Expr(:list, :(=), g, p)   # a literal: number, string, char, :keyword, nil, true/false
end

function _match_expand(a)
    isempty(a) && throw(CompileError("match: scrutinee expected"))
    scr = a[1]
    multi = scr isa AbstractVector
    ss = multi ? scr : Any[scr]
    gs = [_gensym("match") for _ in ss]
    clauses = a[2:end]
    iseven(length(clauses)) || throw(CompileError("match: pattern/expression pairs expected"))
    out = Any[]
    for i in 1:2:length(clauses)
        pat, res = clauses[i], clauses[i+1]
        if _match_else(pat) || pat === :t
            i + 1 == length(clauses) || throw(CompileError("match: :else must be the last clause"))
            push!(out, QuoteNode(:else), res)
            break
        end
        ps = multi ? pat : Any[pat]
        multi && !(pat isa AbstractVector) && throw(CompileError(
            "match: with $(length(ss)) scrutinees the pattern must be a vector, got $(print_str(pat))"))
        length(ps) == length(gs) ||
            throw(CompileError("match: pattern $(print_str(pat)) has $(length(ps)) parts for $(length(gs)) scrutinees"))
        tests = filter(!=(true), Any[_match_test(g, p) for (g, p) in zip(gs, ps)])
        binds = Any[]
        for (g, p) in zip(gs, ps)
            _match_binds(p) && push!(binds, p, g)
        end
        test = isempty(tests) ? true : length(tests) == 1 ? tests[1] : Expr(:list, :and, tests...)
        push!(out, test, isempty(binds) ? res : Expr(:list, :let, binds, res))
    end
    Expr(:list, :let, Any[(x for pair in zip(gs, ss) for x in pair)...], Expr(:list, :cond, out...))
end

@special "match" a e compile_form(_match_expand(a), e)
