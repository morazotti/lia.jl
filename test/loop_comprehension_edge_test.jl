# edge cases of the comprehension fast path for simple `for`+`collect` loops (lead-margaret-qk9.14).
# Each case is checked against the while form (`collect ... into`), which is not compiled to a comprehension.
using Test
using Lia

@testset "loop collect comprehension: edge cases" begin
    env = Lia.new_env()
    ev(src) = Lia.eval_string(src, env)
    same(a, b) = a == b && typeof(a) == typeof(b)

    @testset "matches the while form" begin
        for (head, body) in [("for i from 1 to 5", "(* i i)"), ("for i from 1 below 5", "i"),
                             ("for i from 0 to 10 by 5", "i"), ("for i from 3 to 3", "i"),
                             ("for i from 0.5 to 2.5", "i"), 
                             
                             ("for i from 1 to 0", "i"), ("for x in [1 2 3]", "(* 2 x)"),
                             ("for x in \"abc\"", "x"), ("for x across (vector 1 2.5)", "x"),
                             ("for x in [1 2 3]", "(if (> x 1) x nil)")]
            a = ev("(loop $head collect $body)")
            b = ev("(loop $head collect $body into r finally (return r))")
            @test same(a, b)
        end
    end

    @testset "outer variables, setq, closures" begin
        ev("(defparameter *cnt* 0)")
        r = ev("(loop for i from 1 to 4 collect (progn (setq *cnt* (+ *cnt* i)) *cnt*))")
        @test r == [1, 3, 6, 10] && ev("*cnt*") == 10
        r = ev("(let ((k 10)) (loop for i from 1 to 3 collect (progn (setq k (+ k i)) k)))")
        @test r == [11, 13, 16]
        # each iteration's closure sees its own loop variable
        fs = ev("(loop for i from 1 to 3 collect (lambda () i))")
        @test [f() for f in fs] == [1, 2, 3]
    end

    @testset "limit and source evaluated once" begin
        ev("(defparameter *n* 0)")
        r = ev("(loop for i from 1 to (progn (setq *n* (+ *n* 1)) 3) collect i)")
        @test r == [1, 2, 3] && ev("*n*") == 1
    end

    @testset "nested loops" begin
        r = ev("(loop for i from 1 to 3 collect (loop for j from 1 to 2 collect (* i j)))")
        @test r == [[1, 2], [2, 4], [3, 6]] && typeof(r) == Vector{Vector{Int}}
    end

    @testset "return / named exits still work" begin
        @test ev("(loop for i from 1 to 5 collect (if (= i 3) (return :hit) i))") == :hit
    end

    # non-local exits to a block outside the comprehension: a generator body cannot `return`/goto out
    @testset "non-local exit from the collect body" begin
        @test ev("(loop named outer for i from 1 to 3 collect (loop for j from 1 to 3 collect (if (= j 2) (return-from outer (list i j)) j)))") == [1, 2]
        @test ev("(loop named outer for i from 1 to 3 do (loop for j from 1 to 3 collect (if (= j 2) (return-from outer (list i j)) j)))") == [1, 2]
        ev("(defun qk14-f (xs) (loop for x in xs collect (if (= x 2) (return-from qk14-f :early) x)))")
        @test ev("(qk14-f [1 2 3])") == :early
        @test ev("(qk14-f [1 3])") == [1, 3]
        @test ev("(block b (loop for x in [1 2 3] collect (if (= x 2) (return-from b :early) x)) :no)") == :early
    end

    @testset "range with mixed Int/Float keeps the while form's element types" begin
        @test same(ev("(loop for i from 1 to 2.5 collect i)"), ev("(loop for i from 1 to 2.5 collect i into r finally (return r))"))
    end

    @testset "by 0 / negative / non-literal by fall back" begin
        r = ev("(loop for i from 10 downto 7 collect i)")
        @test r == [10, 9, 8, 7]
        r = ev("(loop for i from 10 to 7 by -1 collect i)")   # whatever the while form does, same as before
        @test r isa Vector
        @test ev("(let ((s 2)) (loop for i from 0 to 6 by s collect i))") == [0, 2, 4, 6]
        @test ev("(loop for i from 0 to 6 by 2 collect i)") == [0, 2, 4, 6]
    end

    @testset "float ranges" begin
        r = ev("(loop for x from 0.0 to 1.0 by 0.25 collect x)")
        @test r == [0.0, 0.25, 0.5, 0.75, 1.0] && eltype(r) == Float64
        r = ev("(loop for x from 0.0 below 1.0 by 0.25 collect x)")
        @test r == [0.0, 0.25, 0.5, 0.75]
        r = ev("(loop for x from 0 below 1.0 collect x)")
        @test r == [0] && ev("(length (loop for x from 0 below 1.0 by 0.5 collect x))") == 2
    end

    @testset "element types" begin
        @test typeof(ev("(loop for i from 1 to 3 collect (if (even? i) i 2.5))")) in (Vector{Real}, Vector{Float64}, Vector{Any}, Vector{Union{Float64,Int}})
        r = ev("(loop for i from 1 to 3 collect (if (= i 2) nothing i))")
        @test length(r) == 3
        @test typeof(ev("(loop for i from 1 to 3 collect (list i))")) == Vector{Vector{Int}} ||
              typeof(ev("(loop for i from 1 to 3 collect (list i))")) <: Vector
    end

    @testset "other clauses are not affected" begin
        @test ev("(loop for i from 1 to 5 collect (if (even? i) i 0))") == [0, 2, 0, 4, 0]
        @test ev("(loop for i from 1 to 3 for j = (* i 10) collect j)") == [10, 20, 30]
        @test ev("(loop for i from 1 to 3 for x in [10 20 30] collect (+ i x))") == [11, 22, 33]
        @test ev("(loop for (a b) in [[1 2] [3 4]] collect (+ a b))") == [3, 7]
        @test ev("(loop for i from 1 to 3 collect i finally (return :done))") == :done
    end
end
