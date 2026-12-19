using Lia

@testset "match" begin
    CE = Lia.CompileError
    ev(src, env=Lia.new_env()) = Lia.eval_string(src, env)

    @testset "one scrutinee" begin
        @test ev("(match 1 1 :one 2 :two :else :other)") === :one
        @test ev("(match 2 1 :one 2 :two :else :other)") === :two
        @test ev("(match 3 1 :one 2 :two :else :other)") === :other
        @test ev("(match 3 1 :one 2 :two)") === nothing           # no clause, no :else
        @test ev("(match :b :a 1 :b 2)") == 2                      # keywords
        @test ev("(match \"s\" \"t\" 1 \"s\" 2)") == 2             # strings are compared with ==
        @test ev("(match nil nil :nil 1 :one)") === :nil
        @test ev("(match true false 0 true 1)") == 1
        @test ev("(match 5 n (* n 2))") == 10                      # a symbol binds
        @test ev("(match 5 _ :any)") === :any                      # _ matches, binds nothing
        @test ev("(match 5 t :any)") === :any
        @test ev("(match 2 (or 1 2 3) :small :else :big)") === :small
        @test ev("(match 9 (or 1 2 3) :small :else :big)") === :big
        @test ev("(match :x (or :x :y) 1)") == 1
    end

    @testset "several scrutinees" begin
        src(a, b) = "(match [$a $b] [0 _] :a-zero [_ 0] :b-zero [x y] (+ x y))"
        @test ev(src(0, 5)) === :a_zero || ev(src(0, 5)) === Symbol("a-zero")
        @test ev(src(5, 0)) === Symbol("b-zero")
        @test ev(src(2, 3)) == 5
        @test ev("(match [1 :k] [1 :j] 1 [1 :k] 2 :else 3)") == 2
        @test ev("(match [3 4] [(or 1 3) (or 2 4)] :hit :else :miss)") === :hit
        @test ev("(match [3 5] [(or 1 3) (or 2 4)] :hit :else :miss)") === :miss
    end

    @testset "scoping and evaluation" begin
        # scrutinees are evaluated once, in order
        @test ev("(let [n 0] (match (do (setf n (inc n)) n) 5 :five x (+ x n)))") == 2
        # a bound name shadows an outer one only inside its clause
        @test ev("(let [x 100] [(match 1 x (+ x 1)) x])") == [2, 100]
        # the clause body may be any expression, and sees the other bindings
        @test ev("(match [1 2] [a b] (do (setf a 10) (+ a b)))") == 12
        # in a function
        env = Lia.new_env()
        ev("(defn kind [n] (match n 0 :zero (or 1 2 3) :few :else :many))", env)
        @test ev("(map kind [0 2 9])", env) == [:zero, :few, :many]
    end

    @testset "errors" begin
        @test_throws CE ev("(match)")
        @test_throws CE ev("(match 1 1)")                          # a pattern without an expression
        @test_throws CE ev("(match [1 2] [a] 1)")                  # pattern with the wrong arity
        @test_throws CE ev("(match [1 2] a 1)")                    # a vector scrutinee needs a vector pattern
        @test_throws CE ev("(match 1 :else 1 2 3)")                # :else must be last
        @test_throws CE ev("(match 1 [a] 1)")                      # no destructuring
        @test_throws CE ev("(match 1 (or) 1)")
    end

    @testset "expands into plain conditionals" begin
        ex = Lia.compile_form(Lia.read_string("(match x 1 :a 2 :b :else :c)"), Lia.new_env())
        s = string(ex)
        @test occursin("if", s) && !occursin("match(", s)
    end
end
