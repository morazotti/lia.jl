# loop collect/append accumulators start as Union{}[] and widen (lead-margaret-qk9.9).
using Test
using Lia

@testset "loop accumulator typing" begin
    env = Lia.new_env()
    ev(src) = Lia.eval_string(src, env)

    @testset "homogeneous collect is a concrete Vector" begin
        r = ev("(loop for i from 1 to 5 collect (* i i))")
        @test r == [1, 4, 9, 16, 25]
        @test typeof(r) == Vector{Int}
        r = ev("(loop for i from 1 to 3 collect (string i))")
        @test typeof(r) == Vector{String}
        r = ev("(loop for i from 1 to 3 collect (* i 0.5))")
        @test typeof(r) == Vector{Float64}
        r = ev("(loop for i from 1 to 1 collect i)")
        @test typeof(r) == Vector{Int}
    end

    @testset "mixed collect is Vector{Any}, order kept" begin
        r = ev("(loop for x across (vector 1 2.5 \"a\") collect x)")
        @test r == Any[1, 2.5, "a"]
        @test typeof(r) == Vector{Any}
        r = ev("(loop for x across (vector 1 2 2.5 3) collect x)")
        @test r == Any[1, 2, 2.5, 3]
        @test typeof(r) == Vector{Any}
        r = ev("(loop for x across (vector 1 nil 2) collect x)")
        @test r == Any[1, nothing, 2]
        @test typeof(r) == Vector{Any}
        r = ev("(loop for x across (vector \"a\" 1) collect x)")
        @test r == Any["a", 1] && typeof(r) == Vector{Any}
    end

    @testset "empty collect/append is Any[]" begin
        r = ev("(loop for i from 5 below 5 collect i)")
        @test r == [] && typeof(r) == Vector{Any}
        r = ev("(loop for x across (vector) append (vector x))")
        @test r == [] && typeof(r) == Vector{Any}
        r = ev("(loop for x across (vector 1 2) append (vector))")
        @test r == [] && typeof(r) == Vector{Any}
        r = ev("(loop for i from 1 to 3 while (> i 5) collect i)")
        @test r == [] && typeof(r) == Vector{Any}
    end

    @testset "conditional collect" begin
        r = ev("(loop for i from 1 to 10 append (if (= (mod i 2) 0) (vector i) (vector)))")
        @test r == [2, 4, 6, 8, 10] && typeof(r) == Vector{Int}
    end

    @testset "append" begin
        r = ev("(loop for i from 1 to 3 append (vector i (* 10 i)))")
        @test r == [1, 10, 2, 20, 3, 30] && typeof(r) == Vector{Int}
        r = ev("(loop for i from 1 to 2 append (vector i \"s\"))")
        @test r == Any[1, "s", 2, "s"] && typeof(r) == Vector{Any}
        r = ev("(loop for i from 1 to 3 append (if (= i 2) (vector) (vector i)))")
        @test r == [1, 3] && typeof(r) == Vector{Int}
        r = ev("(loop for x across (vector (vector 1 2) (vector 3.5)) append x)")
        @test r == Any[1, 2, 3.5] && typeof(r) == Vector{Any}
    end

    @testset "collect into" begin
        r = ev("(loop for i from 1 to 3 collect i into r finally (return r))")
        @test r == [1, 2, 3] && typeof(r) == Vector{Int}
        # no iterations: the finalised accumulator is Any[], not Vector{Union{}}
        r = ev("(loop for i from 1 to 0 collect i into r finally (return r))")
        @test r == [] && typeof(r) == Vector{Any}
        r = ev("(loop for x across (vector 1 2.5) collect x into r finally (return r))")
        @test r == Any[1, 2.5] && typeof(r) == Vector{Any}
        @test ev("(loop for i from 1 to 4 collect i into r finally (return (length r)))") == 4
        # two accumulators widen independently
        r = ev("(loop for i from 1 to 3 collect i into a collect (string i) into b finally (return (vector a b)))")
        @test typeof(r[1]) == Vector{Int} && typeof(r[2]) == Vector{String}
    end

    @testset "accumulator inside nested/early-exit loops" begin
        r = ev("(loop for i from 1 to 3 collect (loop for j from 1 to i collect j))")
        @test r == [[1], [1, 2], [1, 2, 3]]
        @test typeof(r) == Vector{Vector{Int}}
        r = ev("(loop for i from 1 to 5 collect i until (= i 3))")
        @test r == [1, 2, 3]
        r = ev("(loop for i from 1 to 5 while (< i 3) collect i)")
        @test r == [1, 2]
    end

    @testset "collected value usable downstream" begin
        @test ev("(reduce + (loop for i from 1 to 100 collect i))") == 5050
        @test ev("(length (loop for i from 1 to 1000 collect (* 2 i)))") == 1000
    end

    @testset "simple collect loops compile to a comprehension, same results" begin
        @test ev("(loop for i from 0 below 10 by 3 collect i)") == [0, 3, 6, 9]
        @test ev("(loop for i from 1 to 3 collect (* 1.5 i))") isa Vector{Float64}
        @test ev("(loop for i from 0.0 below 1.0 by 0.25 collect i)") == [0.0, 0.25, 0.5, 0.75]
        @test ev("(loop for i from 5 below 2 collect i)") == Any[]
        r = ev("(loop for x in [1 2 3] collect (if (> x 1) x \"a\"))")
        @test r == Any["a", 2, 3] && typeof(r) == Vector{Any}
        @test ev("(loop for x in [] collect x)") == Any[]
        @test ev("(loop for x in [1 2 3] collect (return 7))") == 7
    end
end
