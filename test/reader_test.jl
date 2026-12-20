using Test
using Lia
using Lia: read_string, read_all, ReaderError, print_str, kebab_to_snake

const rs = read_string
L(args...) = Expr(:list, args...)

@testset "reader (CL)" begin
    @testset "atoms" begin
        @test rs("foo") === :foo
        @test rs("Foo") === :Foo                      # case-sensitive
        @test rs("foo-bar") === Symbol("foo-bar")     # kebab stays in the reader
        @test rs("set!") === Symbol("set!")
        @test rs("αβγ") === :αβγ                      # Unicode
        @test rs(".+") === Symbol(".+")               # dotted operators
        @test rs("...") === Symbol("...")
        @test rs("1+") === Symbol("1+")
        @test rs("-") === :-
        @test rs("->>") === Symbol("->>")
        @test rs("@time") === Symbol("@time")         # Julia macros, not interpreted
        @test rs("nil") === nothing
        @test rs("true") === true && rs("false") === false
        @test rs("\"a\\nb\\\"c\\u03b1\"") == "a\nb\"cα"
    end

    @testset "numbers" begin
        @test rs("42") === 42
        @test rs("-7") === -7
        @test rs("+7") === 7
        @test rs("1.5") === 1.5
        @test rs("-.5") === -0.5
        @test rs("1e3") === 1000.0
        @test rs("2.5f0") === 2.5f0
        @test rs("123456789012345678901234567890") == big"123456789012345678901234567890"
        @test rs("#xFF") === 255
        @test rs("#x-ff") === -255
        @test rs("#b101") === 5
        @test rs("#o17") === 15
        @test_throws ReaderError rs("#xZZ")
        @test_throws ReaderError rs("#c(1 2)")   # removed: (complex 1 2)
    end

    @testset ": e ::" begin
        @test rs(":alpha") == QuoteNode(:alpha)
        @test eval(rs(":alpha")) === :alpha
        @test rs("Plot:plot") == Expr(:., :Plot, QuoteNode(:plot))
        @test rs("A:B:c") == Expr(:., Expr(:., :A, QuoteNode(:B)), QuoteNode(:c))
        @test rs("x::T") == L(Symbol("::"), :x, :T)
        @test rs("::T") == L(Symbol("::"), :T)
        @test rs("x::Base:Int") == L(Symbol("::"), :x, Expr(:., :Base, QuoteNode(:Int)))
        @test rs("(f x::Float64)") == L(:f, L(Symbol("::"), :x, :Float64))
        @test rs("::") === Symbol("::")
        @test_throws ReaderError rs("x::")
        @test_throws ReaderError rs(":")
        @test_throws ReaderError rs("a:")
    end

    @testset "lists, vectors, dictionaries" begin
        @test rs("()") == L()
        @test rs("(+ 1 (* 2 3))") == L(:+, 1, L(:*, 2, 3))
        v = rs("[1 x 3]")
        @test v isa Vector{Any} && v == Any[1, :x, 3]
        @test rs("[]") == Any[]
        @test rs("[1 [2 (f x)]]") == Any[1, Any[2, L(:f, :x)]]
        f = rs("#(+ % 1)")   # anonymous function; Expr == is false with a Vector argument, so compare the parts
        @test f.head === :list && f.args[1] === :fn && f.args[2] == Any[Symbol("%1")] && f.args[3] == L(:+, Symbol("%1"), 1)
        d = rs("{:a 1 :b (f x)}")
        @test d isa Dict{Any,Any}
        @test d == Dict{Any,Any}(QuoteNode(:a) => 1, QuoteNode(:b) => L(:f, :x))
        @test rs("{}") == Dict{Any,Any}()
        @test_throws ReaderError rs("{:a}")
        @test_throws ReaderError rs("(1 2")
        @test_throws ReaderError rs(")")
        @test_throws ReaderError rs("[1 2")
        @test_throws ReaderError rs("[1 2)")
        @test_throws ReaderError rs("]")
    end

    @testset "quote e quasiquote" begin
        @test rs("'x") == Expr(:quote, :x)
        @test rs("'(a b)") == Expr(:quote, L(:a, :b))
        @test rs("`(a ~b ~@c)") == Expr(:quasiquote, L(:a, Expr(:unquote, :b), Expr(:unquote_splice, :c)))
        @test rs("#'f") === :f
        @test rs("(mapcar #'car xs)") == L(:mapcar, :car, :xs)
        @test_throws ReaderError rs("'")
    end

    @testset "characters" begin
        @test rs("#\\a") === 'a'
        @test rs("#\\A") === 'A'
        @test rs("#\\(") === '('
        @test rs("#\\Space") === ' '
        @test rs("#\\newline") === '\n'
        @test rs("#\\Tab") === '\t'
        @test rs("#\\α") === 'α'
        @test rs("#\\u03b1") === 'α'
        @test rs("(#\\a #\\b)") == L('a', 'b')
        @test_throws ReaderError rs("#\\Foo")
    end

    @testset "removed #nA" begin
        @test_throws ReaderError rs("#1A(1 2 3)")
        @test_throws ReaderError rs("#2A((1 2) (3 4))")
        @test_throws ReaderError rs("#2(1 2)")
    end

    @testset "comments" begin
        @test rs("; c\n x") === :x
        @test rs("#| block |# x") === :x
        @test rs("#| a #| nested |# b |# x") === :x
        @test rs("(a #| in the middle |# b)") == L(:a, :b)
        @test read_all("a ; c\n#| d |# b") == Any[:a, :b]
        @test_throws ReaderError rs("#| open")
    end

    @testset "removed dispatches / outside v1" begin
        for s in ("#{1 2}", "#_x", "#?(:a 1)", "#.x", "#p\"a\"", "#\"re\"", "##Inf")
            @test_throws ReaderError rs(s)
        end
    end

    @testset "API and positions" begin
        @test read_all("") == Any[]
        @test read_all("a (b) 3") == Any[:a, L(:b), 3]
        @test rs("", eof_error=false, eof_value=:eof) === :eof
        @test_throws ReaderError rs("")
        e = try rs("(a\n  (b"); catch e; e end
        @test e isa ReaderError && e.line == 2
        io = IOBuffer("a b")
        @test Lia.read_form(io) === :a
        @test Lia.read_form(io) === :b
    end

    @testset "print_str and kebab" begin
        for s in ("(+ 1 (* 2 3))", "[1 2 3]", "'x", "`(a ~b ~@c)", "Plot:plot", "(:: x T)",
                  ":alpha", "\"a\\nb\"", "#\\a", "#\\Space", "nil", "1.5", "[1 [2]]")
            @test print_str(rs(s)) == s
        end
        @test print_str(rs("{:a 1}")) == "{:a 1}"
        @test kebab_to_snake(Symbol("foo-bar")) === :foo_bar
        @test kebab_to_snake(Symbol("foo-bar-baz!")) === :foo_bar_baz!
        @test kebab_to_snake(Symbol("->")) === Symbol("->")
        @test kebab_to_snake(Symbol("-")) === :-
        @test kebab_to_snake(Symbol("1-")) === Symbol("1-")
        @test kebab_to_snake(:plain) === :plain
    end
end

@testset "reader: #+ and #-" begin
    f = Lia.FEATURES
    @test :julia in f && :lia in f
    @test rs("#+julia 1") === 1
    @test rs("#-julia 1 2") === 2
    @test rs("#+:julia 1") === 1                       # with colon
    @test rs("(a #+nope b c)") == L(:a, :c)
    @test rs("(a #-nope b c)") == L(:a, :b, :c)
    # the platform
    @test (rs("(#+linux 1 #-linux 2)") == L(1)) == Sys.islinux()
    @test (rs("(#+windows 1 #-windows 2)") == L(1)) == Sys.iswindows()
    # and / or / not
    @test (rs("(#+(and julia (not windows)) 1)") == L(1)) == !Sys.iswindows()
    @test rs("(x #+(and julia lia) y)") == L(:x, :y)
    @test rs("(x #+(and julia nope) y)") == L(:x)
    @test rs("(x #+(or nope julia) y)") == L(:x, :y)
    @test rs("(x #+(or nope nada) y)") == L(:x)
    @test rs("(x #+(not nope) y)") == L(:x, :y)
    @test rs("(x #+(and) y)") == L(:x, :y)
    @test rs("(x #+(or) y)") == L(:x)
    # unknown feature = false; the skipped form is read but not compiled
    @test rs("(x #+nope (undefined-fn 1 2) y)") == L(:x, :y)
    @test rs("(x #+nope #+julia z y)") == L(:x, :y)
    @test read_all("#+nope 1 2") == Any[2]
    @test rs("#+nope 1 7") === 7
    # *features* is modifiable
    @test rs("(#+zzz 1)") == L()
    push!(f, :zzz)
    try
        @test rs("(#+zzz 1)") == L(1)
        @test rs("(#-zzz 1)") == L()
    finally
        filter!(!=(:zzz), f)
    end
    @test rs("(#+zzz 1)") == L()
    # errors
    e = try rs("(a\n #+(not a b) c)") catch e e end
    @test e isa ReaderError && e.line == 2 && e.col == 2
    @test_throws ReaderError rs("#+")
    @test_throws ReaderError rs("#+julia")
    @test_throws ReaderError rs("#+nope")
    @test_throws ReaderError rs("#+(and 1) x")
end
