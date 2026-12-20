using Lia

@testset "index loops, edge cases" begin
    ev(src) = Lia.eval_string(src)
    @testset "coll and n are evaluated once" begin
        @test ev("(let [c 0 v [1 2 3]] (doindex [i (do (setq c (+ c 1)) v)] i) c)") == 1
        @test ev("(let [c 0] (dotimes-1 [i (do (setq c (+ c 1)) 4)] i) c)") == 1
    end
    @testset "nesting" begin
        @test ev("(let [out []] (dotimes-1 [i 2] (dotimes-1 [j 2] (push! out (+ (* 10 i) j)))) out)") == [11, 12, 21, 22]
        @test ev("(let [m [[1 2] [3 4]] s 0] (doindex [i m] (doindex [j (aref m i)] (setq s (+ s (aref (aref m i) j))))) s)") == 10
        @test ev("(dotimes-1 [i 3] (dotimes-1 [j 3] (when (= (* i j) 4) (return (list i j)))))") === nothing   # return leaves the inner loop only
    end
    @testset "result form" begin
        @test ev("(let [s 0] (dotimes-1 [i 3 s] (setq s (+ s i))))") == 6
        @test ev("(let [s 0] (doindex [i [4 5] s] (setq s (+ s i))))") == 3
        @test ev("(dotimes-1 [i 3 :res] (when (= i 2) (return :early)))") === :early      # return wins over the result form
        @test ev("(doindex [i [1 2 3] :res] (when (= i 2) (return :early)))") === :early
        @test ev("(let [c 0] (dotimes-1 [i 3 (setq c 99)] (when (= i 2) (return :early))) c)") == 0   # return skips the result form
        @test ev("(let [c 0] (dotimes-1 [i 0 (setq c 99)] i) c)") == 99
        @test ev("(let [c 0] (doindex [i [] (setq c 99)] i) c)") == 99
    end
    @testset "other collections" begin
        @test ev("(let [out []] (doindex [i \"abc\"] (push! out i)) out)") == [1, 2, 3]
        @test ev("(let [out []] (doindex [i (range 1 4)] (push! out i)) out)") == [1, 2, 3, 4]
        @test ev("(let [c 0] (doindex [i (zeros 0 3)] (setq c 1)) c)") == 0
    end
    @testset "inside functions" begin
        @test ev("(do (defn sum-v [v] (let [s 0] (doindex [i v] (setq s (+ s (aref v i)))) s)) (sum-v [1 2 3 4]))") == 10
        @test ev("(do (defn sum-n [n] (let [s 0] (dotimes-1 [i n] (setq s (+ s i))) s)) (sum-n 100))") == 5050
        @test ev("(do (defn first-neg [v] (doindex [i v] (when (< (aref v i) 0) (return i)))) (first-neg [3 -1 -2]))") == 2
    end
    @testset "loop variable is scoped to the loop" begin
        @test ev("(let [i :outer] (dotimes-1 [i 3] i) i)") === :outer
        @test ev("(let [i :outer] (doindex [i [1 2]] i) i)") === :outer
    end
    @testset "dotimes is unchanged" begin
        @test ev("(let [out []] (dotimes [i 3] (push! out i)) out)") == [0, 1, 2]
    end
    @testset "kebab-case variable" begin
        @test ev("(let [s 0] (dotimes-1 [my-i 3] (setq s (+ s my-i))) s)") == 6
    end
    @testset "malformed specs" begin
        @test_throws Lia.CompileError ev("(doindex [1 [1 2]] 1)")
        @test_throws Lia.CompileError ev("(dotimes-1 [i 1 2 3] i)")
        @test_throws Lia.CompileError ev("(doindex [i [1] 2 3] i)")
    end
end
