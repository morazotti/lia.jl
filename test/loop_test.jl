# loop, phase 1: for/in/from/to/below/by, collect, sum, while, until, do, finally, return.
using Test
using Lia

@testset "loop" begin
    env = Lia.new_env()
    ev(src) = Lia.eval_string(src, env)
    cerr(src) = try; ev(src); nothing; catch e; e isa Lia.CompileError ? e.msg : rethrow(); end

    @testset "numeric" begin
        @test ev("(loop for i from 1 to 5 collect (* i i))") == [1, 4, 9, 16, 25]
        @test ev("(loop for i from 0 below 5 collect i)") == [0, 1, 2, 3, 4]
        @test ev("(loop for i to 3 collect i)") == [0, 1, 2, 3]
        @test ev("(loop for i from 1 to 10 by 3 collect i)") == [1, 4, 7, 10]
        @test ev("(loop for i from 10 downto 7 collect i)") == [10, 9, 8, 7]
        @test ev("(loop for i downfrom 5 above 2 collect i)") == [5, 4, 3]
        @test ev("(loop for i from 10 downto 0 by 5 collect i)") == [10, 5, 0]
        @test ev("(loop for i from 1 to 0 collect i)") == []
        @test ev("(loop for i from 1 to 4 sum i)") == 10
        @test ev("(loop for i upfrom 3 repeat 3 collect i)") == [3, 4, 5]
    end

    @testset "sequences" begin
        @test ev("(loop for x in (vector 1 2 3) sum x)") == 6
        @test ev("(loop for x in (vector 1 2 3) collect (* 2 x))") == [2, 4, 6]
        @test ev("(loop for x across (vector 1 2) collect x)") == [1, 2]
        @test ev("(loop for x in nil collect x)") == []
        @test ev("(loop for x in (vector 1 2 3 4) for i from 0 collect (+ x i))") == [1, 3, 5, 7]
        @test ev("(loop for x in (vector 1 2 3) for y in (vector 10 20) collect (+ x y))") == [11, 22]
    end

    @testset "while until repeat" begin
        @test ev("(loop for x in (vector 1 2 3 4 5) while (< x 4) collect x)") == [1, 2, 3]
        @test ev("(loop for x in (vector 1 2 3 4 5) until (> x 2) collect x)") == [1, 2]
        @test ev("(loop repeat 3 collect 7)") == [7, 7, 7]
        @test ev("(loop repeat 0 collect 7)") == []
        @test ev("(loop for i from 1 to 10 while (< i 4) sum i)") == 6
    end

    @testset "for =, with, into" begin
        @test ev("(loop for x = 1 then (* x 2) repeat 5 collect x)") == [1, 2, 4, 8, 16]
        @test ev("(loop with n = 3 for i from 1 to n collect (* n i))") == [3, 6, 9]
        @test ev("(loop for i from 1 to 3 sum i into s finally (return s))") == 6
        @test ev("(loop for i from 1 to 3 collect i into l sum i into s finally (return (vector s l)))") == [6, [1, 2, 3]]
        @test ev("(loop for i from 1 to 3 for y = (* i 10) collect y)") == [10, 20, 30]
    end

    @testset "do, initially, finally" begin
        ev("(defvar *acc* nil)")
        ev("(setq *acc* 0)")
        ev("(loop for i from 1 to 4 do (setq *acc* (+ *acc* i)))")
        @test ev("*acc*") == 10
        @test ev("(loop initially (setq *acc* 100) for i from 1 to 2 do (setq *acc* (+ *acc* i)) finally (setq *acc* (* *acc* 2)))") === nothing
        @test ev("*acc*") == 206
        @test ev("(loop for i from 1 to 3 collect i finally (setq *acc* 0))") == [1, 2, 3]
        @test ev("*acc*") == 0
    end

    @testset "return" begin
        @test ev("(loop for x in (vector 1 2 3 4) do (when (> x 2) (return x)))") == 3
        @test ev("(loop for x in (vector 1 2) do (when (> x 2) (return x)))") === nothing
        @test ev("(loop for i from 1 to 5 collect i finally (return :done))") == :done
        @test ev("(loop (return 5))") == 5
        @test ev("(loop for i from 1 return (* i 9))") == 9
        ev("(defun find-big (v) (loop for x in v do (when (> x 10) (return-from find-big x))) 0)")
        @test ev("(find-big (vector 1 20))") == 20
        @test ev("(find-big (vector 1))") == 0
        @test ev("(loop for i from 1 to 3 do (loop for j from 1 to 3 do (when (= j 2) (return))) (when (= i 2) (return i)))") == 2
    end

    @testset "implicit nil block of while and do" begin
        @test ev("(let ((i 0)) (while t (setq i (+ i 1)) (when (> i 3) (return i))))") == 4
    end

    @testset "syntax errors" begin
        @test occursin("unknown loop keyword", cerr("(loop foo 1)"))
        @test occursin("foo", cerr("(loop foo 1)"))
        @test occursin("for x in", cerr("(loop for x in)"))
        @test occursin("missing", cerr("(loop for x in)"))
        @test occursin("for x blah", cerr("(loop for x blah 3 collect x)"))
        @test occursin("collect", cerr("(loop for i from 1 to 2 collect)"))
        @test occursin("downward", cerr("(loop for i downto 1 collect i)"))
        @test occursin("mix", cerr("(loop for i from 1 to 2 collect i sum i)"))
        @test occursin("do", cerr("(loop for i from 1 to 2 do)"))
        @test occursin("loop", cerr("(loop 5)"))
    end

    @testset "type stability" begin
        ev("(defun sq-sum (n) (loop for i from 1 to n sum (* i i)))")
        f = Lia.eval_string("sq-sum", env)
        @test @inferred(f(10)) == 385
        ev("(defun count-up (n) (loop for i from 0 below n sum i))")
        g = Lia.eval_string("count-up", env)
        @test @inferred(g(5)) == 10
        # default sum seeded by its first term: Float64 terms must not widen to Union{Int,Float64}
        # (the empty-loop 0 keeps the final result a Union, so only the value is checked)
        ev("(defun fsum (v) (loop for x across v sum x))")
        h = Lia.eval_string("fsum", env)
        @test h([1.5, 2.5]) === 4.0
        ev("(defun fsum2 (n) (loop for i from 1 to n sum (* 0.5 i)))")
        h2 = Lia.eval_string("fsum2", env)
        @test h2(4) === 5.0
        ev("(defun csum (n) (loop for i from 1 to n sum i count (evenp i)))")
        h3 = Lia.eval_string("csum", env)
        @test @inferred(h3(4)) == 12
    end
end
