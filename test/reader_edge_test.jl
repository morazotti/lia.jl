using Test
using Lia
using Lia: read_string, read_all, ReaderError

# Reader edge cases (oou.6): EOF in each context, Unicode, irregular #nA,
# error positions and ambiguous tokens.
const rse = read_string
Le(args...) = Expr(:list, args...)

# `==` on an Expr is false when an argument is a Vector, so compare forms structurally.
same(a::Expr, b::Expr) = a.head === b.head && length(a.args) == length(b.args) &&
    all(same(x, y) for (x, y) in zip(a.args, b.args))
same(a::AbstractVector, b::AbstractVector) = length(a) == length(b) && all(same(x, y) for (x, y) in zip(a, b))
same(a::AbstractDict, b::AbstractDict) = length(a) == length(b) && all(haskey(b, k) && same(v, b[k]) for (k, v) in a)
same(a, b) = isequal(a, b)

# (line, column) of the error, or nothing if it is not a ReaderError.
errpos(s) = try rse(s); nothing catch e; e isa ReaderError ? (e.line, e.col) : nothing end

@testset "reader (edge cases)" begin
    @testset "EOF in each context" begin
        for s in ["(", "(a", "{:a", "{:a 1", "[", "[1", "\"abc", "\"a\\", "#|", "#| a",
                  "#| a #| b |#", "#\\", "#'", "'", "`", "~@", "#_"]
            @test_throws ReaderError rse(s)
        end
        @test_throws ReaderError rse("")
        @test_throws ReaderError rse("   ; comment only\n")
        @test_throws ReaderError rse("#| block only |#")
        @test rse("";  eof_error=false, eof_value=:eof) === :eof
        @test rse("#| x |#"; eof_error=false, eof_value=:eof) === :eof
        @test read_all("") == []
        @test read_all("  ; only\n") == []
        @test read_all("a b #|x|# c ; d\n e") == [:a, :b, :c, :e]
    end

    @testset "error positions" begin
        @test errpos("(a") == (1, 1)               # where the list opened
        @test errpos("(a\n\n  b") == (1, 1)
        @test errpos("\n\n  (a") == (3, 3)
        @test errpos("\"abc") == (1, 1)
        @test errpos("  \"abc") == (1, 3)
        @test errpos("#| a") == (1, 1)
        @test errpos("{:a 1") == (1, 1)
        @test errpos("{1 2 3}") == (1, 1)
        @test errpos("a\n )") === nothing           # reads only `a`
        @test errpos(" )") == (1, 2)
        @test errpos("\n}") == (2, 1)
        @test errpos("]") == (1, 1)
        @test errpos("(a [b)") == (1, 6)
        e = try rse("(a\n  (b"); catch e; e end
        @test e isa ReaderError && (e.line, e.col) == (2, 3)   # the inner list
        @test occursin("line 2", sprint(showerror, e))
        # line/column cross line breaks in comments and strings
        @test errpos("; c\n\"abc") == (2, 1)
        @test errpos("\"a\nb\" )") === nothing
    end

    @testset "Unicode e emoji" begin
        @test rse("😀") === :😀
        @test rse("(😀 x)") == Le(:😀, :x)
        @test rse("αβγ:δ") == Expr(:., :αβγ, QuoteNode(:δ))
        @test rse("x₁") === :x₁
        @test rse("日本語") === :日本語
        @test rse("\"😀é\"") == "😀é"
        @test rse("#\\😀") === '😀'
        @test rse("#\\é") === 'é'
        @test rse("#\\u00e9") === 'é'
        @test rse("#\\U1F600") === '😀'
        @test rse("\"\\u00e9\"") == "é"
        @test rse("(α β)\n(γ") == Le(:α, :β)
        @test errpos("(α\n(β\n😀") == (2, 1)   # the inner list
        @test rse("∑") === :∑
        @test rse("Σ") !== rse("σ")                  # case-sensitive in Unicode
    end

    @testset "removed #nA and #c" begin
        for t in ("#2A((1 2)(3 4))", "#1A(1 2 3)", "#2A", "#0A(1)", "#2", "#c(1 2)", "#C(1 2)")
            @test_throws ReaderError rse(t)
        end
        @test errpos("#2A((1 2)(3))") == (1, 1)
    end

    @testset "anonymous functions #(...)" begin
        p(n) = Symbol("%", n)
        @test same(rse("#(foo)"), Le(:fn, Any[], Le(:foo)))
        @test same(rse("#(+ % 1)"), Le(:fn, Any[p(1)], Le(:+, p(1), 1)))
        @test same(rse("#(+ %1 %2)"), Le(:fn, Any[p(1), p(2)], Le(:+, p(1), p(2))))
        @test same(rse("#(f %3)"), Le(:fn, Any[p(1), p(2), p(3)], Le(:f, p(3))))   # the highest %N sets the arity
        @test same(rse("#(apply + %&)"), Le(:fn, Any[Symbol("&rest"), Symbol("%&")], Le(:apply, :+, Symbol("%&"))))
        @test same(rse("#(+ %1 %&)"), Le(:fn, Any[p(1), Symbol("&rest"), Symbol("%&")], Le(:+, p(1), Symbol("%&"))))
        @test same(rse("#(f [% 1] {:k %})"), Le(:fn, Any[p(1)], Le(:f, Any[p(1), 1], Dict{Any,Any}(QuoteNode(:k) => p(1)))))
        @test same(rse("#(g (h %))"), Le(:fn, Any[p(1)], Le(:g, Le(:h, p(1)))))
        @test same(rse("(map #(* % %) xs)"), Le(:map, Le(:fn, Any[p(1)], Le(:*, p(1), p(1))), :xs))
        @test rse("%") === :%                      # outside #(...) it is an ordinary symbol
        @test_throws ReaderError rse("#(+ %0 1)")
        @test_throws ReaderError rse("#(+ % 1")
        @test_throws ReaderError rse("#(a #(b))")   # nested
        @test same(rse("#(+ % 1)"), Le(:fn, Any[p(1)], Le(:+, p(1), 1)))   # the nesting flag was reset by the error
    end

    @testset "ambiguous tokens" begin
        @test rse("1e") === Symbol("1e")
        @test rse("1e5") === 1.0e5
        @test rse(".5") === 0.5
        @test rse("+.5") === 0.5
        @test rse("-.5") === -0.5
        @test rse("1.") === 1.0
        @test rse("1.e3") === 1000.0
        @test rse("1f0") === 1.0f0
        @test rse("1f") === Symbol("1f")
        @test rse("-.") === Symbol("-.")
        @test rse("+") === :+
        @test rse("1/2") === Symbol("1/2")
        @test rse("0x10") === Symbol("0x10")
        @test rse("1_000") === Symbol("1_000")
        @test rse("9223372036854775807") === typemax(Int)
        @test rse("9223372036854775808") == big"9223372036854775808"
        @test rse("-9223372036854775808") === typemin(Int)
        @test rse("#xFFFFFFFFFFFFFFFFFF") == big"4722366482869645213695"
        @test rse("NaN") === :NaN
        @test rse("Inf") === :Inf
        @test_throws ReaderError rse("1e400")                  # overflow must not leak ArgumentError
        @test_throws ReaderError rse("a:b:")
        @test_throws ReaderError rse(":")
        @test_throws ReaderError rse("::T:")
        @test_throws ReaderError rse("x::y::z")
        @test_throws ReaderError rse("x:::T")
        @test_throws ReaderError rse("x::")
        @test rse("::") === Symbol("::")
        @test rse("a:b") == Expr(:., :a, QuoteNode(:b))
        @test rse("(a . b)") == Le(:a, :., :b)
    end

    @testset "delimiters and adjacent atoms" begin
        @test rse("(a)b") == Le(:a)
        @test read_all("(a)b") == [Le(:a), :b]
        @test read_all("a\"b\"") == [:a, "b"]
        @test read_all("'a'b") == [Expr(:quote, :a), Expr(:quote, :b)]
        @test read_all("a;c\nb") == [:a, :b]
        @test read_all("(a;c\nb)") == [Le(:a, :b)]
        @test read_all("{:a 1}{:b 2}") == [Dict{Any,Any}(QuoteNode(:a) => 1), Dict{Any,Any}(QuoteNode(:b) => 2)]
        @test rse("{}") == Dict{Any,Any}()
        @test rse("{:a 1 :a 2}")[QuoteNode(:a)] == 2         # last one wins
        @test rse("{1 {2 3}}")[1] == Dict{Any,Any}(2 => 3)
        @test rse("(#| c |# a #| d |#)") == Le(:a)
        @test rse("#| a #| b |# c |# x") === :x
        @test rse("#|a|##|b|# 5") === 5
        @test rse("#| ; not a line |# 1") === 1
        @test rse("#| \" |# 1") === 1                       # quotes inside a block
        @test rse("(a #| ) |# b)") == Le(:a, :b)
        @test rse("#\\Space)") === ' '
        @test rse("#\\)") === ')'
        @test rse("#\\;") === ';'
        @test rse("#\\ ") === ' '
        @test_throws ReaderError rse("#\\uZZZZ")
        @test_throws ReaderError rse("#\\Foo")
        @test_throws ReaderError rse("\"\\x\"")
        @test_throws ReaderError rse("\"\\u12\"")
        @test_throws ReaderError rse("\"\\uZZZZ\"")
        @test_throws ReaderError rse("#{1}")
        @test_throws ReaderError rse("#_ x")
        @test_throws ReaderError rse("#?(:clj 1)")
        @test_throws ReaderError rse("#+sbcl")
        @test_throws ReaderError rse("#.x")
        @test_throws ReaderError rse("#")
    end
end

@testset "reader edge: #+ and #- corners" begin
    @test rs("(a #+nope b)") == L(:a)
    @test rs("(a #-julia b)") == L(:a)
    @test rs("(a #+nope \"str ) (\" b)") == L(:a, :b)
    @test rs("(a #+nope ; comment\n x b)") == L(:a, :b)
    @test rs("(a #+nope (b (c d)) e)") == L(:a, :e)
    @test rs("(a #+julia #| c |# b)") == L(:a, :b)
    @test rs("(a #+ #| c |# julia b)") == L(:a, :b)
    @test rs("(a #+nope #| c |# x b)") == L(:a, :b)
    @test rs("(a #-nope #-nope b)") == L(:a, :b)
    @test rs("(a #+(not (not julia)) b)") == L(:a, :b)
    @test rs("(a #+(and julia (or nope lia)) b)") == L(:a, :b)
    v = "julia-$(VERSION.major).$(VERSION.minor)"
    @test rs("(a #+$v b)") == L(:a, :b)
    @test rs("(a #+julia-0.1 b)") == L(:a)
    @test rs("(a #+unix b)") == (Sys.isunix() ? L(:a, :b) : L(:a))
end

@testset "reader: #. (read-eval)" begin
    with_re(f, v) = (old = Lia.READ_EVAL[]; Lia.READ_EVAL[] = v; try f() finally Lia.READ_EVAL[] = old end)
    with_re(true) do
        @test read_string("#.(+ 1 2)") == 3
        @test read_string("(a #.(* 2 3) b)") == read_string("(a 6 b)")
        @test read_string("#.#| c |# (+ 1 1)") == 2
        @test_throws ReaderError read_string("#.")
    end
    with_re(false) do
        e = try read_string("(a\n  #.(+ 1 2))"); nothing catch e e end
        @test e isa ReaderError && e.line == 2 && e.col == 3
        @test occursin("read-eval", e.msg)
        @test_throws ReaderError read_all("#.(+ 1 2)")
    end
    with_re(nothing) do   # context: off by default (files), on interactive
        @test_throws ReaderError read_string("#.(+ 1 2)")
        Lia.with_interactive_read_eval() do
            @test read_string("#.(+ 1 2)") == 3
        end
        @test_throws ReaderError read_string("#.(+ 1 2)")
        out = IOBuffer()
        Lia._repl_eval("#.(+ 1 2)", out, out, Lia.new_env())
        @test occursin("3", String(take!(out)))
    end
    @test Lia.main(["--no-read-eval", "-e", "#.(+ 1 2)"]) == 1
    @test Lia.main(["--read-eval", "-e", "#.(+ 1 2)"]) == 0
    Lia.READ_EVAL[] = nothing
    @test Lia.main(["-e", "#.(+ 1 2)"]) == 0
    mktemp() do path, io
        write(io, "#.(+ 1 2)"); close(io)
        @test Lia.load_file(path, Lia.new_env(); err=IOBuffer()) == false
        @test Lia.READ_EVAL[] === nothing
    end
end

@testset "reader: #. (read-eval) corner cases" begin
    with_re(f, v) = (old = Lia.READ_EVAL[]; Lia.READ_EVAL[] = v; try f() finally Lia.READ_EVAL[] = old end)
    with_re(true) do
        @test read_string("#.#.(+ 1 2)") == 3            # nested: inner value is evaluated again
        @test read_string("#.(quote x)") == :x
        @test read_string("#.\"s\"") == "s"
        @test read_string("#.#+nope 1 2") == 2           # skipped form between #. and its expr
        # World age: a definition made by an earlier top-level form is visible to #.
        # (#. always evaluates in Lia.user_env(), whatever env the caller loads into)
        env = Lia.user_env()
        @test Lia.load_string("(defun rd-f (x) (* x 10))\n(+ 1 #.(rd-f 4))", env) == 41
    end
    # off: error mentions the position of the #. even deep inside nested forms
    with_re(false) do
        @test errpos("(a (b\n   (c #.1)))") == (2, 7)
        @test errpos("#+nope #.1 2") == (1, 8) || errpos("#+nope #.1 2") === nothing
    end
    # files never turn read-eval on by themselves, including through (load ...)
    with_re(nothing) do
        mktempdir() do d
            inner = joinpath(d, "inner.lisp"); outer = joinpath(d, "outer.lisp")
            write(inner, "(defvar re-x #.(+ 1 2))")
            write(outer, "(load \"inner.lisp\")")
            err = IOBuffer()
            @test Lia.load_file(outer, Lia.new_env(); err=err) == false
            msg = String(take!(err))
            @test occursin("inner.lisp:1:", msg) && occursin("read-eval", msg)
            @test Lia.READ_EVAL[] === nothing
            @test Lia.READ_EVAL_INTERACTIVE[] == false
            # the explicit flag does enable it for files
            with_re(true) do
                @test Lia.load_file(outer, Lia.new_env(); err=IOBuffer()) == true
            end
            # AOT compile follows the file context: off
            @test_throws Exception Lia.compile_inline(inner)
        end
    end
    # (load "f") typed in the REPL or passed to -e must not read the file with #. enabled
    with_re(nothing) do
        mktempdir() do d
            f = joinpath(d, "f.lisp")
            write(f, "(defvar re-y #.(+ 1 2))")
            q = repr(f)
            err = IOBuffer()
            @test Lia.main(["-e", "(load $q)"]) == 1
            out = IOBuffer(); errb = IOBuffer()
            Lia._repl_eval("(load $q)", out, errb, Lia.new_env())
            @test occursin("read-eval", String(take!(out)) * String(take!(errb)))
            @test Lia.READ_EVAL_INTERACTIVE[] == false
            # explicit --read-eval enables it
            @test Lia.main(["--read-eval", "-e", "(load $q)"]) == 0
            Lia.READ_EVAL[] = nothing
        end
    end
    # the interactive default is restored after an error inside the REPL/-e
    Lia.READ_EVAL[] = nothing
    Lia.main(["-e", "(+ 1"])
    @test Lia.READ_EVAL_INTERACTIVE[] == false
    Lia._repl_eval("#.(error \"boom\")", IOBuffer(), IOBuffer(), Lia.new_env())
    @test Lia.READ_EVAL_INTERACTIVE[] == false
    @test_throws ReaderError read_string("#.1")
end
