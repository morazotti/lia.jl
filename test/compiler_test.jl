using Lia

@testset "compiler" begin
    ev(src) = Lia.eval_string(src)
    cmp(src) = Lia.compile_form(read_string(src), Lia.new_env())
    # several forms, in a single environment
    function evs(src)
        env = Lia.new_env()
        Lia.eval_string(src, env)
    end

    @testset "square brackets" begin
        @test ev("[1 (+ 1 1) 3]") == [1, 2, 3]
        @test ev("((lambda [x y] (+ x y)) 1 2)") == 3
        @test ev("((lambda [x &optional (y 10)] (+ x y)) 1)") == 11
        @test evs("(defun f [x y] (* x y)) (f 3 4)") == 12
        @test evs("(defmacro twice [x] `(+ ~x ~x)) (twice 4)") == 8
        @test evs("(defgeneric g [x]) (defmethod g [(x Int)] (+ x 1)) (g 1)") == 2
        @test ev("(let [x 1 y 2] (+ x y))") == 3
        @test ev("(let* [x 1 y (+ x 1)] (* x y))") == 2
        @test ev("(let [(x 1) (y 2)] (+ x y))") == 3        # list bindings inside brackets
        @test ev("(let ((x 1) (y 2)) (+ x y))") == 3        # parentheses still accepted
        @test ev("(let [] 5)") == 5
        @test_throws Lia.CompileError ev("(let [x 1 y] x)")
        @test ev("(let [s 0] (dolist [i [1 2 3]] (setq s (+ s i))) s)") == 6
        @test ev("(let [s 0] (dotimes [i 4] (setq s (+ s i))) s)") == 6
        @test ev("(do [(i 0 (+ i 1))] ((= i 3) i))") == 3
        @test ev("(matrix [[1 2 3] [4 5 6]])") == [1 2 3; 4 5 6]
        @test_throws ArgumentError ev("(matrix [[1 2] [3]])")
        @test ev("(complex 1 2)") === Complex(1, 2)
    end

    @testset "atoms and collections" begin
        @test ev("42") == 42 && ev("\"s\"") == "s" && ev("nil") === nothing
        @test ev(":k") === :k && ev("'x") === :x && ev("t") === true
        @test ev("'(a b)") == read_string("(a b)")
        @test ev("[1 (+ 1 1) 3]") == [1, 2, 3]
        @test ev("{:a 1 :b (+ 1 1)}") == Dict(:a => 1, :b => 2)
        @test ev("(matrix [[1 2] [3 4]])") == [1 2; 3 4]
        @test ev("()") === nothing
    end

    @testset "if / progn / truthiness" begin
        @test ev("(if true 1 2)") == 1 && ev("(if false 1 2)") == 2
        @test ev("(if nil 1 2)") == 2 && ev("(if 0 1 2)") == 1 && ev("(if \"\" 1 2)") == 1
        @test ev("(if false 1)") === nothing
        @test ev("(progn 1 2 3)") == 3 && ev("(progn)") === nothing
        @test ev("(when (< 1 2) 1 2)") == 2 && ev("(unless (< 1 2) 1)") === nothing
        @test ev("(and 1 2 3)") == 3 && ev("(and 1 nil 3)") === nothing && ev("(and)") === true
        @test ev("(or nil false 7)") == 7 && ev("(or)") === nothing
        @test ev("(not nil)") === true && ev("(not 0)") === false
        @test ev("(= 1 1.0)") === true && ev("(/= 1 2)") === true
    end

    @testset "cond" begin
        @test ev("(cond (< 2 1) :a (> 2 1) :b :else :c)") === :b
        @test ev("(cond nil 1 t 2)") == 2
        @test ev("(cond nil 1)") === nothing
        @test ev("(cond 5 :five :else 2)") === :five
        @test ev("(cond (< 1 0) 1 true 2)") == 2
    end

    @testset "let / let*" begin
        @test ev("(let ((a 1) (b 2)) (+ a b))") == 3
        @test ev("(let () 5)") == 5 && ev("(let (a) a)") === nothing
        # let is parallel, let* sequential
        @test ev("(let ((x 1)) (let ((x 2) (y x)) (+ (* 10 x) y)))") == 21
        @test ev("(let ((x 1)) (let* ((x 2) (y x)) (+ (* 10 x) y)))") == 22
        @test ev("(let ((a 1) (b 2)) (let ((a b) (b a)) [a b]))") == [2, 1]
        @test_throws Lia.CompileError ev("(let (1) 2)")
    end

    @testset "names in the Expr: no suffix, kebab->snake" begin
        ex = cmp("(let ((my-var 1)) (lambda (a-b) (+ my-var a-b)))")
        s = string(ex)
        @test occursin("my_var", s) && occursin("a_b", s) && !occursin('#', s)
        @test ev("(let ((my-var 1)) ((lambda (a-b) (+ my-var a-b)) 2))") == 3
        # compiler temporary has a readable name
        @test occursin("and_val", string(cmp("(and (f) (g))")))
    end

    @testset "lambda / defun" begin
        @test ev("((lambda (x y) (* x y)) 3 4)") == 12
        @test ev("((lambda (x &rest r) (+ x (length r))) 1 2 3 4)") == 4
        @test ev("((lambda (x &optional (y 10)) (+ x y)) 1)") == 11
        @test ev("((lambda (x &optional (y 10)) (+ x y)) 1 2)") == 3
        @test ev("((lambda ()))") === nothing
        @test ev("((lambda (x::Int) x) 3)") == 3
        @test_throws MethodError ev("((lambda (x::Int) x) \"s\")")
        env = Lia.new_env()
        Lia.eval_string("(defun fat (n) \"doc\" (if (< n 2) 1 (* n (fat (- n 1)))))", env)
        @test Lia.eval_string("(fat 10)", env) == 3628800
        Lia.eval_string("(defun soma-tudo (&rest xs) (apply + xs))", env)
        @test Lia.eval_string("(soma-tudo 1 2 3)", env) == 6
        # Lisp-1: functions are values
        Lia.eval_string("(defun twice (f x) (f (f x)))", env)
        @test Lia.eval_string("(twice #'fat 3)", env) == 720
        @test Lia.eval_string("(twice (lambda (x) (+ x 1)) 0)", env) == 2
    end

    @testset "defvar / defparameter / setf" begin
        env = Lia.new_env()
        e(s) = Lia.eval_string(s, env)
        @test e("(defvar *n* 1)") === Symbol("*n*")
        @test e("(defvar *n* 99)") === Symbol("*n*")  # defvar does not overwrite
        @test e("*n*") == 1
        e("(defparameter *n* 5)")
        @test e("*n*") == 5
        e("(defun bump () (setf *n* (+ *n* 1)))")
        @test e("(bump)") == 6 && e("*n*") == 6
        # local shadowing of global
        @test e("(let ((*n* 0)) (setf *n* 3) *n*)") == 3
        @test e("*n*") == 6
        @test e("(let ((x 1)) (setf x 2) x)") == 2
        @test e("(let ((a 1) (b 2)) (setf a 10 b 20) (+ a b))") == 30
        @test e("(let ((v [1 2 3])) (setf (aref v 2) 9) v)") == [1, 9, 3]
        @test e("(let ((m (matrix [[1 2] [3 4]]))) (setf (aref m 2 1) 0) m)") == [1 2; 0 4]
        @test e("(let ((h (make-hash-table))) (setf (gethash :a h) 1) (gethash :a h))") == 1
        @test e("(setf (gethash 1 (make-hash-table)) 5)") == 5
        @test_throws Lia.CompileError e("(setf (foo 1) 2)")
        @test_throws Lia.CompileError e("(setf x)")
    end

    @testset "hash / dict / keyword" begin
        @test ev("(gethash :x (make-hash-table))") === nothing
        @test ev("(gethash :x (make-hash-table) 7)") == 7
        @test ev("(get {:a 1} :a)") == 1
        @test ev("(get {:a 1} :z)") === nothing
        @test ev("(get {:a 1} :z 0)") == 0
        @test ev("(let ((m {:k 3})) (get m :k))") == 3
        @test_throws Lia.CompileError ev("(:a)")
    end

    @testset "-> and ->>" begin
        @test ev("(-> 5 (- 2) (* 10))") == 30
        @test ev("(->> 5 (- 2) (* 10))") == -30
        @test ev("(-> 4 sqrt)") == 2.0
        @test ev("(->> [1 2 3] (map (lambda (x) (* x x))) (apply +))") == 14
        @test_throws Lia.CompileError ev("(->)")
    end

    @testset "macros" begin
        env = Lia.new_env()
        e(s) = Lia.eval_string(s, env)
        e("(defmacro my-unless (c &rest body) `(if ~c nil (progn ~@body)))")
        @test e("(my-unless false 1 2)") == 2
        @test e("(my-unless true 1 2)") === nothing
        e("(defmacro swap (a b) (let ((tmp (gensym \"tmp\"))) `(let ((~tmp ~a)) (setf ~a ~b) (setf ~b ~tmp))))")
        @test e("(let ((x 1) (y 2)) (swap x y) [x y])") == [2, 1]
        # macros use functions defined earlier
        e("(defun dobra (x) (* 2 x))")
        e("(defmacro dobrado (x) (dobra x))")
        @test e("(dobrado 21)") == 42
        # macro of macro
        e("(defmacro meu-when (c &rest b) `(my-unless (not ~c) ~@b))")
        @test e("(meu-when true 7)") == 7
        # unhygienic: the macro captures the name
        e("(defmacro capt (x) `(let ((v 100)) (+ v ~x)))")
        @test e("(let ((v 1)) (capt v))") == 200
        # local name shadows the macro
        @test e("(let ((my-unless (lambda (a b c) :local))) (my-unless 1 2 3))") === :local
        @test Lia.macroexpand_form(read_string("(my-unless a b)"), env) isa Expr
        @test_throws Lia.CompileError e("(swap 1)")
        # nested quasiquote and vector
        @test e("`[1 ~(+ 1 1)]") == [1, 2]
        @test e("`(a ~(+ 1 2))") == read_string("(a 3)")
        @test e("`(a ~@[1 2] b)") == read_string("(a 1 2 b)")
        @test e("`(a `(b ~(c ~(+ 1 2))))") == read_string("(a `(b ~(c 3)))")
        @test_throws Lia.CompileError e("~x")
    end

    @testset "loops, capture and shadowing" begin
        env = Lia.new_env()
        e(s) = Lia.eval_string(s, env)
        # each iteration captures its own value
        e("(defun fecha () (let ((fs (make-hash-table))) (dotimes (i 3) (setf (gethash i fs) (lambda () i))) fs))")
        @test [f() for (_, f) in sort!(collect(e("(fecha)")); by=first)] == [0, 1, 2]
        @test e("(let ((acc (make-hash-table))) (dolist (x [10 20]) (setf (gethash x acc) (lambda () x))) (+ ((gethash 10 acc)) ((gethash 20 acc))))") == 30
        @test e("(let ((s 0)) (dotimes (i 5) (setf s (+ s i))) s)") == 10
        # shadowing
        @test e("(let ((x 1)) (let ((x (+ x 1))) (let ((x (* x 10))) x)))") == 20
        @test e("(let ((x 1)) ((lambda (x) (+ x 1)) 10))") == 11
        @test e("(let ((x 1)) (let ((f (lambda () x))) (let ((x 2)) (f))))") == 1
    end

    @testset "Julia: macros, qualified names, broadcast" begin
        @test ev("(@inline (+ 1 2))") == 3
        @test ev("(Base.sqrt 16)") == 4.0
        @test ev("(Base:sqrt 16)") == 4.0
        @test ev("(.+ [1 2] [3 4])") == [4, 6]
        @test ev("(expt 2 10)") == 1024
        @test ev("(apply max [1 5 3])") == 5
        @test ev("(apply + 1 2 [3 4])") == 10
    end
end

@testset "call kwargs: (f a :k v)" begin
    ev(s, env=new_env()) = eval_string(s, env)
    @test ev("(sort [3 1 2] :rev t)") == [3, 2, 1]
    @test ev("(sort [3 1 2] > :rev t)") == [1, 2, 3]
    @test ev("(sort [-3 1 2] :by abs)") == [1, 2, -3]
    @test ev("(Base.sum [1 2 3] :init 10)") == 16
    env = new_env()
    ev("(defun g (&key (a 1) (b 2)) (list a b))", env)
    @test ev("(g :b 5)", env) == Expr(:list, 1, 5)
    @test ev("(g :a 0 :b 5)", env) == Expr(:list, 0, 5)
    @test ev("(g)", env) == Expr(:list, 1, 2)
    # keyword as value: in the kwarg's value, or positional without a pair
    ev("(defun h (x &key (k 0)) (list x k))", env)
    @test ev("(h :a)", env) == Expr(:list, :a, 0)
    @test ev("(h 1 :k :v)", env) == Expr(:list, 1, :v)
    # core functions read the keywords themselves
    @test ev("(reduce + nil :initial-value 7)") == 7
end
