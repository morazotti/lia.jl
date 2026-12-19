using Lia
using Lia: read_string, ReaderError, print_str

@testset "brackets: [..] vectors and parameter lists" begin
    ev(src) = Lia.eval_string(src)
    CE = Lia.CompileError

    @testset "reader" begin
        @test read_string("[]") == []
        @test read_string("[1 2 3]") == [1, 2, 3]
        @test read_string("[[1 2] [3 4]]") == [[1, 2], [3, 4]]
        @test read_string("[a [b] (c)]") isa AbstractVector
        @test read_string("['a]") isa AbstractVector
        @test_throws ReaderError read_string("[1 2")
        @test_throws ReaderError Lia.read_all("1 2]")
        @test_throws ReaderError read_string("[1 2)")
        @test_throws ReaderError read_string("(1 2]")
    end

    @testset "removed syntax gives a migration hint" begin
        for (src, hint) in [("#(1 2)", "["), ("#2A((1 2) (3 4))", "matrix"), ("#1A(1 2)", "matrix"),
                            ("#c(1 2)", "complex")]
            e = try read_string(src); nothing catch err err end
            @test e isa ReaderError
            e isa ReaderError && @test occursin(hint, sprint(showerror, e))
        end
    end

    @testset "vectors evaluate their elements" begin
        @test ev("(let ((x 2)) [x (+ x 1) 10])") == [2, 3, 10]
        @test ev("[]") == []
        @test ev("(length [1 2 3])") == 3
        @test ev("(aref [10 20 30] 1)") == 10
        @test ev("[[1 2] [3 4]]") == [[1, 2], [3, 4]]
        @test ev("(let ((v [1 2 3])) (setf (aref v 1) 9) v)") == [9, 2, 3]
    end

    @testset "matrix and complex" begin
        @test ev("(matrix [[1 2] [3 4]])") == [1 2; 3 4]
        @test ev("(size (matrix [[1 2 3] [4 5 6]]))") == (2, 3)
        @test ev("(matrix [])") == Matrix{Any}(undef, 0, 0)
        @test_throws ArgumentError ev("(matrix [[1 2] [3]])")
        @test ev("(complex 1 2)") == Complex(1, 2)
        @test ev("(complexp (complex 1 2))") == true
        @test print_str([1, 2, 3]) == "[1 2 3]"
        @test print_str([1 2; 3 4]) == "(matrix [[1 2] [3 4]])"
    end

    @testset "parameter lists" begin
        @test ev("((lambda [x y] (+ x y)) 1 2)") == 3
        @test ev("((lambda [] 7))") == 7
        @test ev("((lambda [x &rest r] (length r)) 1 2 3)") == 2
        @test ev("((lambda [x &optional (y 5)] (+ x y)) 1)") == 6
        @test ev("(defun f1 [x y] (* x y)) (f1 3 4)") == 12
        @test ev("(defun f2 [] 1) (f2)") == 1
        @test ev("(defmacro tw [x] `(+ ~x ~x)) (tw 4)") == 8
        @test ev("(defmacro tw2 [x &rest r] `(list ~x ~@r)) (length (tw2 1 2 3))") == 3
        @test ev("(defgeneric g1 [x]) (defmethod g1 [x] (+ x 1)) (g1 1)") == 2
        @test ev("(defgeneric g2 (x)) (defmethod g2 ((x Int)) x) (defmethod g2 ((x String)) 0) (g2 4)") == 4
        # mixed old/new syntax (transition)
        @test ev("(defun f3 (x) (let [y x] (+ x y))) (f3 2)") == 4
        @test ev("(defun f4 [x] (let ((y x)) (+ x y))) (f4 2)") == 4
    end

    @testset "binding lists" begin
        @test ev("(let [x 1 y 2] (+ x y))") == 3
        @test ev("(let [] 5)") == 5
        @test ev("(let* [x 1 y (+ x 1)] (+ (* 10 x) y))") == 12
        @test ev("(let [x 1] (let [x 2 y x] y))") == 2       # a flat vector is sequential (Clojure)
        @test ev("(let* [x 1 x (+ x 1)] x)") == 2
        @test ev("(let [(x 1) (y 2)] (+ x y))") == 3          # vector of lists
        @test ev("(let [x [1 2]] (length x))") == 2           # a vector as a value
        @test ev("(let* [x 1 y [x x]] y)") == [1, 1]
        @test_throws CE ev("(let [x] x)")
        @test_throws CE ev("(let [x 1 y] x)")
        @test_throws CE ev("(let* [x 1 y] x)")
        @test_throws CE ev("(let [1 2] 1)")
        @test ev("(let ((s 0)) (dotimes [i 4] (setf s (+ s i))) s)") == 6
        @test ev("(let ((s 0)) (dolist [x '(1 2 3)] (setf s (+ s x))) s)") == 6
        @test ev("(let ((s 0)) (dolist [x [1 2 3]] (setf s (+ s x))) s)") == 6
        @test ev("(do [(i 0 (+ i 1))] ((= i 3) i))") == 3
        @test ev("(do* [(i 0 (+ i 1)) (j i (+ j 2))] ((= i 3) j))") == 6
        @test ev("(multiple-value-bind [a b] (values 1 2) (+ a b))") == 3
    end

    @testset "malformed" begin
        @test_throws CE ev("(lambda [1] 1)")
        @test_throws CE ev("(lambda [x x] x)")
        @test_throws CE ev("(lambda [&rest a &rest b] 1)")
        @test_throws CE ev("(defun [x] 1)")
        @test_throws CE ev("(lambda)")
    end

    @testset "quasiquote and macros" begin
        @test ev("(let ((x 2)) `[1 ~x 3])") == [1, 2, 3]
        @test ev("(let ((xs '(2 3))) `[1 ~@xs 4])") == [1, 2, 3, 4]
        @test ev("(defmacro mk [a b] `[~a ~b]) (mk 1 2)") == [1, 2]
        @test ev("(defmacro bind1 [n v body] `(let [~n ~v] ~body)) (bind1 q 5 (+ q 1))") == 6
        @test ev("(defmacro lam [] `(lambda [x] (+ x 1))) ((lam) 1)") == 2
        @test ev("'[1 2]") == [1, 2]
        @test ev("(quote [a b])") == [:a, :b]
    end
end
