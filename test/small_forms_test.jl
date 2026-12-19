using Lia

@testset "small forms" begin
    ev(src) = Lia.eval_string(src)
    @testset "case" begin
        @test ev("(case 2 (1 :a) (2 :b) (otherwise :c))") === :b
        @test ev("(case 5 ((1 2) :a) ((4 5) :b) (t :c))") === :b
        @test ev("(case 9 (1 :a) (otherwise :c))") === :c
        @test ev("(case 9 (1 :a))") === nothing
        @test ev("(case 'x (x 1) (y 2))") == 1
        @test ev("(case 1.0 (1 :int) (otherwise :other))") === :other
        @test ev("(case #\\a (#\\a 1) (otherwise 2))") == 1
        @test ev("(let ((n 0)) (case (progn (setf n (+ n 1)) n) (5 0) (6 0) (otherwise n)))") == 1
        @test_throws Lia.CompileError ev("(case 1 (otherwise 1) (2 3))")
    end
    @testset "ecase" begin
        @test ev("(ecase 'b (a 1) (b 2))") == 2
        err = try ev("(ecase 3 (1 :a) ((2 4) :b))"); nothing catch e e end
        @test err isa Lia.CompileError && occursin("no clause matches 3", err.msg)
        @test_throws Lia.CompileError ev("(ecase 1 (t 1))")
    end
    @testset "prog1 / prog2" begin
        @test ev("(let ((x 1)) (list (prog1 x (setf x 5) 9) x))") == ev("(list 1 5)")
        @test ev("(prog2 1 2 3)") == 2
        @test ev("(let ((x 0)) (prog2 (setf x 1) (+ x 10) (setf x 7)))") == 11
    end
    @testset "while / do / do*" begin
        @test ev("(let ((i 0) (s 0)) (while (< i 4) (setf s (+ s i)) (setf i (+ i 1))) s)") == 6
        @test ev("(while nil 1)") === nothing
        @test ev("(do ((i 0 (+ i 1)) (s 0 (+ s i))) ((= i 4) s))") == 6
        @test ev("(do ((i 0 (+ i 1)) (acc 0)) ((= i 3) acc) (setf acc (+ acc 10)))") == 30
        @test ev("(do* ((i 1 (+ i 1)) (j (* i 2) (* i 2))) ((> i 3) j))") == 8
        @test ev("(let ((x 100)) (do ((x 1) (y x)) (t y)))") == 100
        @test ev("(do ((i 0 (+ i 1))) ((= i 2)))") === nothing
    end
end

@testset "small forms: edge cases" begin
    ev(src) = Lia.eval_string(src)
    @test ev("(case 3 (nil 1) (3 2))") == 2
    @test ev("(case 1 (() 1) (otherwise 2))") == 2
    @test ev("(case 'a ((a b) 1 2 3) (otherwise 0))") == 3
    @test ev("(case 2 (otherwise))") === nothing
    @test ev("(case 2 (2))") === nothing
    @test ev("(case 1 (1 :a) (1 :b))") === :a
    @test ev("(case (list 1) ((1) :a) (otherwise :b))") === :b
    @test ev("(ecase 1 (1 :a))") === :a
    @test ev("(ecase 7 ((1 2 3) :low) ((7 8) :high))") === :high
    err = try ev("(ecase 9 (1 :a) ((2 3) :b))"); nothing catch e e end
    @test err isa Lia.CompileError && occursin("1 2 3", err.msg)
    @test_throws Lia.CompileError ev("(ecase 1)")
    @test_throws Lia.CompileError ev("(case)")
    @test_throws Lia.CompileError ev("(case 1 5)")
    @test_throws Lia.CompileError ev("(prog2 1)")
    @test_throws Lia.CompileError ev("(prog1)")
    @test_throws Lia.CompileError ev("(while)")
    @test_throws Lia.CompileError ev("(do ((i 0)))")
    @test ev("(prog1 1)") == 1
    @test ev("(let ((x 0)) (prog1 (setf x 3) (setf x 4)))") == 3
    @test ev("(let ((c 0)) (prog1 nil (setf c 1)) c)") == 1
    @test ev("(let ((i 0)) (while (< i 3) (setf i (+ i 1))) i)") == 3
    @test ev("(let ((n 0)) (while (< n 2) (let ((m n)) (setf n (+ m 1)))) n)") == 2
    @test ev("(let ((out nil)) (dotimes (i 2) (let ((j 0)) (while (< j 2) (setf j (+ j 1)) (setf out (+ (if out out 0) 1))))) out)") == 4
    @test ev("(do ((i 0 (+ i 1))) ((= i 3) i))") == 3
    @test ev("(do ((i 0 (+ i 1))) ((= i 2) 1 2 3))") == 3
    @test ev("(do () (t 5))") == 5
    @test ev("(do (i) (t i))") === nothing
    @test ev("(do ((i 0 (+ i 1)) (j 10 (- j 1))) ((>= i j) (list i j)))") == ev("(list 5 5)")
    # parallel step: both steps see the old values
    @test ev("(do ((a 1 b) (b 2 a) (n 0 (+ n 1))) ((= n 1) (list a b)))") == ev("(list 2 1)")
    # do* steps sequentially: b sees the new a
    @test ev("(do* ((a 1 (+ a 1)) (b a a) (n 0 (+ n 1))) ((= n 2) (list a b)))") == ev("(list 3 3)")
    @test ev("(do* ((a 1) (b (+ a 1))) (t (list a b)))") == ev("(list 1 2)")
    @test ev("(do ((i 0 (+ i 1)) (l nil)) ((= i 3) l) (setf l (+ (if l l 0) i)))") == 3
    # closures capture per-iteration state without crashing
    @test ev("(let ((f (do ((i 0 (+ i 1))) ((= i 2) (lambda () i))))) (f))") == 2
    # end test is evaluated before the body
    @test ev("(let ((n 0)) (do ((i 5)) (t) (setf n 1)) n)") == 0
    @test ev("(let ((n 0)) (do ((i 0 (+ i 1))) ((>= i 3)) (setf n (+ n 1))) n)") == 3
end

@testset "push" begin
    ev(src) = Lia.eval_string(src)
    @test ev("(let ((l nil)) (push 1 l) (push 2 l) l)") == [2, 1]
    @test ev("(let ((l (vector 3))) (vector (push 1 l) l))") == [[1, 3], [1, 3]]
    @test ev("(let ((v (vector (vector 1)))) (push 5 (aref v 1)) (aref v 1))") == [5, 1]
    @test ev("(progn (defvar *pl* nil) (push 'a *pl*) (push 'b *pl*) *pl*)") == [:b, :a]
    @test ev("(let ((n 0) (l nil)) (push (setf n (+ n 1)) l) (vector n l))") == Any[1, [1]]
    @test_throws Lia.CompileError ev("(push 1)")
end

@testset "push: casos de borda" begin
    ev(src) = Lia.eval_string(src)
    # em laço, acumulando e invertendo
    @test ev("(let ((l nil)) (dolist (x '(1 2 3)) (push (* x x) l)) l)") == [9, 4, 1]
    # em função, sobre parâmetro e variável global
    @test ev("(progn (defun pp (l) (push 0 l) l) (pp (vector 1 2)))") == [0, 1, 2]
    @test ev("(progn (defvar *q* nil) (defun addq (x) (push x *q*)) (addq 1) (addq 2) *q*)") == [2, 1]
    # place de slot de struct
    @test ev("(progn (defstruct (bag (:mutable t)) items) (let ((b (make-bag :items nil))) (push 1 (bag-items b)) (push 2 (bag-items b)) (bag-items b)))") == [2, 1]
    @test_throws Lia.CompileError ev("(progn (defstruct ibag items) (let ((b (make-ibag :items nil))) (push 1 (ibag-items b))))")
    # empilhar um elemento vazio/nil e um vetor como elemento
    @test ev("(let ((l (vector 1))) (push (vector 9) l) (length l))") == 2
    # o valor de push é o novo conteúdo; a lista original não é mutada
    @test ev("(let* ((a (vector 1)) (b a)) (push 2 b) (vector a b))") == [[1], [2, 1]]
    # aridade
    @test_throws Lia.CompileError ev("(push 1 2 3)")
    @test_throws Lia.CompileError ev("(push)")
end
