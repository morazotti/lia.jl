using Lia

@testset "match edge cases" begin
    ev(src) = Lia.eval_string(src)
    @testset "invalid patterns" begin
        @test_throws Lia.CompileError ev("(match 1 (or) 1)")
        @test_throws Lia.CompileError ev("(match 1 (foo) 1)")
        @test_throws Lia.CompileError ev("(match 1 () 1)")
        @test_throws Lia.CompileError ev("(match 1 5)")
        @test_throws Lia.CompileError ev("(match)")
    end
    @testset "irrefutable clause" begin
        @test ev("(match 1 2 :a _ :b)") === :b
        @test ev("(match 1 x :a _ :b)") === :a
    end
    @testset "or" begin
        @test ev("(match 3 1 :one (or 2 _) :any)") === :any
        @test ev("(match :b (or :a :b) 1 _ 2)") == 1
        @test ev("(match \"x\" (or \"x\" \"y\") 1 _ 2)") == 1
    end
    @testset "binding scope" begin
        @test ev("(let [x 100] (match 5 x (+ x 1)))") == 6
        @test ev("(let [x 100] (match 5 x x) x)") == 100
        @test ev("(let [x 100] (match 5 1 :a _ x))") == 100
        @test ev("(match 5 x (let [y x] (* y 2)))") == 10
        @test ev("(match 5 my-var (+ my-var 1))") == 6
    end
    @testset "keys" begin
        @test ev("(match 1)") === nothing
        @test ev("(match (list 1 2) _ :ok)") === :ok
        @test ev("(match 2 1 :a 2 :b 2 :c)") === :b
        @test ev("(match nil _ :x)") === :x
        @test ev("(match nil 1 :a)") === nothing
    end
    @testset "key evaluated once, lazily in clauses" begin
        @test ev("(let [n 0] (match (do (setf n (+ n 1)) n) 7 0 8 0 _ n))") == 1
        @test ev("(let [n 0] (match 1 1 (setf n 1) _ (setf n 2)) n)") == 1
    end
end
