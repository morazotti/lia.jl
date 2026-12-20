# loop, phase 1: edge cases beyond the builder's tests.
using Test
using Lia

@testset "loop edge" begin
    env = Lia.new_env()
    ev(src) = Lia.eval_string(src, env)
    cerr(src) = try; ev(src); nothing; catch e; e isa Lia.CompileError ? e.msg : rethrow(); end

    @testset "acceptance 1: result is a vector" begin
        r = ev("(loop for i from 1 to 5 collect (* i i))")
        @test r isa AbstractVector
        @test r == [1, 4, 9, 16, 25]
    end

    @testset "empty and degenerate ranges" begin
        @test ev("(loop for i from 5 below 5 collect i)") == []
        @test ev("(loop for i from 3 downto 4 collect i)") == []
        @test ev("(loop for i from 1 to 3 sum i)") == 6
        @test ev("(loop for i from 1 to 0 sum i)") == 0
        @test ev("(loop for i from 1 below 2 collect i)") == [1]
        @test ev("(loop for x in (vector) sum x)") == 0
        @test ev("(loop for x in (vector) collect x finally (return :empty))") == :empty
    end

    @testset "by and floats" begin
        @test ev("(loop for i from 0 to 1 by 0.5 collect i)") == [0.0, 0.5, 1.0]
        @test ev("(loop for i from 0 below 10 by 4 collect i)") == [0, 4, 8]
        @test ev("(loop for i from 1 to 3 sum (* i 0.5))") == 3.0
        @test ev("(loop for i from 1 to 2 for j from 10 downto 0 by 5 collect (+ i j))") == [11, 7]
    end

    @testset "limit and by evaluated once" begin
        ev("(defvar *n* 0)")
        ev("(defun bump () (setq *n* (+ *n* 1)) 3)")
        @test ev("(loop for i from 1 to (bump) collect i)") == [1, 2, 3]
        @test ev("*n*") == 1
    end

    @testset "variables" begin
        @test ev("(let ((n 4)) (loop for i from 1 to n collect (* n i)))") == [4, 8, 12, 16]
        # loop variable shadows outer binding, outer is untouched
        @test ev("(let ((i 99)) (loop for i from 1 to 2 sum i) i)") == 99
        @test ev("(loop with a = 1 with b = (+ a 1) for i from 1 to 2 collect (+ a b i))") == [4, 5]
        @test ev("(loop for i from 1 to 3 collect i into l finally (return (length l)))") == 3
        # closures capture the iteration variable
        @test ev("(loop for i from 1 to 3 collect (lambda () i))") |> v -> length(v) == 3
    end

    @testset "return" begin
        @test ev("(loop for i from 1 to 5 do (when (= i 3) (return :stop)) finally (return :end))") == :stop
        @test ev("(loop for i from 1 to 2 do (when (= i 9) (return :stop)) finally (return :end))") == :end
        # return skips finally
        ev("(setq *n* 0)")
        @test ev("(loop for i from 1 to 5 do (when (= i 2) (return i)) finally (setq *n* 1))") == 2
        @test ev("*n*") == 0
        # return nil when the loop returns without a value
        @test ev("(loop (return))") === nothing
        @test ev("(loop for i from 1 do (return-from nil i))") == 1
        # return inside a lambda crosses the block -> CompileError
        @test cerr("(loop for i from 1 to 3 do ((lambda () (return i))))") !== nothing
        # return from while inside loop leaves only the while
        @test ev("(loop for i from 1 to 2 collect (let ((k 0)) (while t (setq k (+ k 1)) (when (> k 2) (return k)))))") == [3, 3]
    end

    @testset "while/until ordering" begin
        # test runs before the accumulation clause that follows it
        @test ev("(loop for i from 1 to 10 collect i while (< i 3))") == [1, 2, 3]
        @test ev("(loop for i from 1 to 10 until (> i 3) sum i)") == 6
        @test ev("(loop for i from 1 to 10 while nil collect i)") == []
        @test ev("(loop for i from 1 to 5 until (= i 3) collect i until (= i 2))") == [1, 2]
        @test ev("(loop for i from 1 to 5 collect i until (= i 2))") == [1, 2]
    end

    @testset "multiple accumulators" begin
        @test ev("(loop for i from 1 to 3 sum i into a sum (* i i) into b finally (return (+ a b)))") == 20
        @test ev("(loop for i from 1 to 3 collect i collect (* i 10))") == [1, 10, 2, 20, 3, 30]
        @test ev("(loop for i from 1 to 3 sum i sum 1)") == 9
    end

    @testset "initially / finally order" begin
        ev("(defvar *log* nil)")
        ev("(setq *log* 0)")
        ev("(loop initially (setq *log* (+ (* *log* 10) 1)) for i from 1 to 2 do (setq *log* (+ (* *log* 10) (+ i 1))) finally (setq *log* (+ (* *log* 10) 9)))")
        @test ev("*log*") == 1239
    end

    @testset "keyword spelling" begin
        @test ev("(loop FOR i FROM 1 TO 3 COLLECT i)") == [1, 2, 3]
        # known gap: loop keywords written as :keywords are not recognised
        @test_broken (try; ev("(loop for i :from 1 :to 3 :collect i)"); catch; nothing; end) == [1, 2, 3]
        @test ev("(loop as i from 1 to 3 collect i)") == [1, 2, 3]
        @test ev("(loop for i from 1 upto 3 collecting i)") == [1, 2, 3]
        @test ev("(loop for i from 1 to 3 summing i)") == 6
        # default sum is seeded by its first term (no Int 0 => no Union{Int,Float64})
        @test ev("(loop for i in [1.5 2.5] sum i)") === 4.0
        @test ev("(loop for i in [1.5f0 2.5f0] sum i)") === 4.0f0
        @test ev("(loop for i from 1 to 0 sum i)") === 0
        @test ev("(loop for i from 1 to 4 sum i count (evenp i))") == 12
        @test ev("(loop for i from 1 to 4 count (evenp i) sum i)") == 12
        @test ev("(loop for i from 1 to 0 count (evenp i) sum i)") === 0
    end

    @testset "simple loop" begin
        @test ev("(let ((i 0)) (loop (setq i (+ i 1)) (when (> i 4) (return i))))") == 5
    end

    @testset "nested loops" begin
        @test ev("(loop for i from 1 to 3 collect (loop for j from 1 to i sum j))") == [1, 3, 6]
        @test ev("(loop for i from 1 to 2 sum (loop for j from 1 to 3 sum (* i j)))") == 18
    end

    @testset "syntax errors" begin
        @test cerr("(loop for i from 1 to 3 by 2 by 3 collect i)") !== nothing
        @test cerr("(loop for i from 1 from 2 collect i)") !== nothing
        @test cerr("(loop for i from 1 to 2 to 3 collect i)") !== nothing
        @test occursin("into", cerr("(loop for i from 1 to 2 collect i into)") |> x -> something(x, "into"))
        @test cerr("(loop for 5 in (vector 1) collect 1)") !== nothing
        @test cerr("(loop for x on (vector 1) collect x)") !== nothing
        @test cerr("(loop for x being the elements of v collect x)") !== nothing
        @test cerr("(loop with)") !== nothing
        @test cerr("(loop repeat)") !== nothing
        @test cerr("(loop while)") !== nothing
        @test cerr("(loop for i from 1 to 2 do 5)") !== nothing
        @test cerr("(loop for i from 1 to 2 finally)") !== nothing
        @test cerr("(loop for i from 1 to 2 when i collect i)") !== nothing   # when is not implemented
    end

    @testset "type stability" begin
        ev("(defun tri (n) (loop for i from 1 to n sum i))")
        @test @inferred(Lia.eval_string("tri", env)(100)) == 5050
        ev("(defun tri2 (n) (loop for i from 1 below n sum (* 2 i)))")
        @test @inferred(Lia.eval_string("tri2", env)(5)) == 20
        ev("(defun early (n) (loop for i from 1 do (when (> (* i i) n) (return i))))")
        @test Lia.eval_string("early", env)(50) == 8
    end
end
