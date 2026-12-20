using Lia

@testset "index loops (doindex, dotimes-1)" begin
    ev(src) = Lia.eval_string(src)
    @testset "doindex" begin
        @test ev("(let [v [10 20 30] s 0] (doindex [i v] (setq s (+ s (aref v i)))) s)") == 60
        @test ev("(let [v [5 6 7] out []] (doindex [i v] (push! out i)) out)") == [1, 2, 3]
        @test ev("(let [s 0] (doindex [i []] (setq s 1)) s)") == 0            # empty vector
        @test ev("(let [m (zeros 2 3) c 0] (doindex [i m] (setq c (+ c 1))) c)") == 6
        @test ev("(doindex [i [1 2] :ok] i)") === :ok                        # result form
        @test ev("(doindex [i [1 2]] i)") === nothing
        @test ev("(doindex [i [7 8 9]] (when (= i 2) (return i)))") == 2
        @test ev("(doindex (i [1 2]) i)") === nothing                        # list spec
        @test_throws Lia.CompileError ev("(doindex [i] 1)")
        @test_throws Lia.CompileError ev("(doindex)")
    end
    @testset "dotimes-1" begin
        @test ev("(let [s 0] (dotimes-1 [i 3] (setq s (+ s i))) s)") == 6
        @test ev("(let [out []] (dotimes-1 [i 3] (push! out i)) out)") == [1, 2, 3]
        @test ev("(let [s 0] (dotimes-1 [i 0] (setq s 1)) s)") == 0          # n = 0
        @test ev("(let [s 0] (dotimes-1 [i -2] (setq s 1)) s)") == 0
        @test ev("(dotimes-1 (i 2 :done) i)") === :done
        @test ev("(dotimes-1 [i 5] (when (= i 3) (return i)))") == 3
        @test ev("(let [v [10 20 30] s 0] (dotimes-1 [i 3] (setq s (+ s (aref v i)))) s)") == 60
        @test ev("(let [v (zeros 3) fs []] (dotimes-1 [i 3] (push! fs (fn [] i))) (map (fn [f] (f)) fs))") == [1, 2, 3]
        @test_throws Lia.CompileError ev("(dotimes-1 [i])")
    end
end
