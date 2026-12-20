using Lia

@testset "destructuring edge cases" begin
    ev(src) = Lia.eval_string(src)
    # kebab-case names, and use in closures
    @test ev("(destructuring-bind (my-a my-b) [1 2] (+ my-a my-b))") == 3
    @test ev("(destructuring-bind (a b) [1 2] ((fn [] (+ a b))))") == 3
    # body value and multiple body forms
    @test ev("(destructuring-bind (a) [1] (+ a 1) (+ a 2))") == 3
    @test ev("(destructuring-bind (a) [1])") === nothing
    # the sequence expression is evaluated once
    @test ev("(let [n 0] (destructuring-bind (a b) (do (setq n (+ n 1)) [1 2]) n))") == 1
    # nil as the sequence: empty
    @test ev("(destructuring-bind () nil 1)") == 1
    @test ev("(destructuring-bind (&optional a) nil a)") === nothing
    @test ev("(destructuring-bind (&rest r) nil r)") == Any[]
    @test_throws ArgumentError ev("(destructuring-bind (a) nil a)")
    @test_throws ArgumentError ev("(destructuring-bind () [1] 1)")
    # &rest alone, &optional alone, & as &rest
    @test ev("(destructuring-bind (&rest r) [1 2] r)") == Any[1, 2]
    @test ev("(destructuring-bind (& r) [1 2] r)") == Any[1, 2]
    @test ev("(destructuring-bind (&optional a b) [] [a b])") == [nothing, nothing]
    @test ev("(destructuring-bind (&optional (a 1) (b 2)) [] [a b])") == [1, 2]
    @test ev("(destructuring-bind (&optional (a 1) (b 2)) [10] [a b])") == [10, 2]
    @test ev("(destructuring-bind (&optional (a)) [] a)") === nothing
    # an explicit nil element is not "missing": the default is not used
    @test ev("(destructuring-bind (&optional (a 5)) [nil] a)") === nothing
    # defaults see earlier names; only evaluated when needed
    @test ev("(destructuring-bind (a &optional (b (* a 2)) (c (+ a b))) [3] [a b c])") == [3, 6, 9]
    @test ev("(let [n 0] (destructuring-bind (&optional (a (do (setq n 1) 0))) [7] n))") == 0
    # nested patterns with &optional/&rest inside, and a nested pattern as an element of &rest
    @test ev("(destructuring-bind (a (b &optional c) d) [1 [2] 4] [a b c d])") == [1, 2, nothing, 4]
    @test ev("(destructuring-bind (a (b &rest r)) [1 [2 3 4]] [a b r])") == Any[1, 2, Any[3, 4]]
    @test ev("(destructuring-bind ((a b) (c d)) [[1 2] [3 4]] [a b c d])") == [1, 2, 3, 4]
    @test ev("(destructuring-bind (&rest ((a b) c)) [[1 2] 3] [a b c])") == [1, 2, 3]
    # nested element missing / wrong size is an error in the strict form
    @test_throws ArgumentError ev("(destructuring-bind (a (b c)) [1 [2 3 4]] a)")
    # nested element that is nil, nested skip
    @test ev("(destructuring-bind (a (_ c)) [1 [2 3]] [a c])") == [1, 3]
    @test ev("(destructuring-bind (a nil) [1 [2 3]] a)") == 1
    # tuples, lists, and ranges
    @test ev("(destructuring-bind (a b c) (tuple 1 2 3) [a b c])") == [1, 2, 3]
    @test ev("(destructuring-bind (a &rest r) (tuple 1 2 3) r)") == Any[2, 3]
    @test ev("(destructuring-bind (a b c) (values 1 2 3) [a b c])") == [1, 2, 3]
    @test ev("(destructuring-bind (a b c) (range 1 3) [a b c])") == [1, 2, 3]
    # error message names the pattern and the sizes
    e = try ev("(destructuring-bind (a b) [1] a)"); nothing catch err err end
    @test e isa ArgumentError
    @test occursin("destructuring-bind", e.msg) && occursin("1 element", e.msg) && occursin("2", e.msg)
    e = try ev("(destructuring-bind (a &optional b) [1 2 3] a)"); nothing catch err err end
    @test e isa ArgumentError && occursin("1 to 2", e.msg)
    e = try ev("(destructuring-bind (a &rest r) [] a)"); nothing catch err err end
    @test e isa ArgumentError && occursin("at least 1", e.msg)
    # malformed patterns
    @test ev("(destructuring-bind (&optional &rest r) [1] r)") == Any[1]
    @test_throws Lia.CompileError ev("(destructuring-bind (&rest r &optional a) [1] r)")
    @test_throws Lia.CompileError ev("(destructuring-bind (&rest) [1] 1)")
    @test_throws Lia.CompileError ev("(destructuring-bind (a) )")
    @test_throws Lia.CompileError ev("(destructuring-bind 5 [1] 1)")
    @test_throws Lia.CompileError ev("(destructuring-bind (\"a\") [1] 1)")
    # the pattern's names are not visible outside
    @test_throws Exception ev("(do (destructuring-bind (zzq) [1] zzq) zzq)")
    # shadowing an outer name
    @test ev("(let [a 10] (destructuring-bind (a) [1] a))") == 1
    @test ev("(let [a 10] (destructuring-bind (a) [1] nil) a)") == 10
    # a type declaration is honoured
    @test ev("(destructuring-bind (a b) [1 2] (declare (type Int a b)) (+ a b))") == 3

    # let / let*
    @test ev("(let [[a b] [1 2] [c d] [3 4]] [a b c d])") == [1, 2, 3, 4]
    @test ev("(let ((a 1) ((b c) [2 3])) [a b c])") == [1, 2, 3]
    @test ev("(let* ((a 1) ((b c) [a 3])) [a b c])") == [1, 1, 3]
    @test ev("(let [[a [b [c]]] [1 [2 [3]]]] [a b c])") == [1, 2, 3]
    @test ev("(let [[a [b c]] [1 []]] [a b c])") == [1, nothing, nothing]
    @test ev("(let [[a b &optional c] [1 2]] c)") === nothing
    @test ev("(let [[a &optional (b 7)] [1]] b)") == 7
    @test ev("(let [[] [1 2]] 5)") == 5
    @test ev("(let [[a b] [1 2 3 4]] [a b])") == [1, 2]
    @test ev("(let [[my-x my-y] [1 2]] (+ my-x my-y))") == 3
    @test ev("(let* [[a b] [1 2] [c d] [(+ a b) (* a b)]] [c d])") == [3, 2]
    @test ev("(let [[a b] [1 2]])") === nothing
    # init evaluated exactly once
    @test ev("(let [n 0] (let [[a b] (do (setq n (+ n 1)) [1 2])] n))") == 1
    # a pattern init that is not a sequence
    # parallel let with patterns does not leak pattern names into later inits
    @test ev("(let [a 1] (let (((a b) [5 6]) (c a)) c))") == 1
    # closures capture per-iteration bindings
    @test ev("(let [fs []] (dolist [(k v) [[1 2] [3 4]]] (push! fs (fn [] (+ k v)))) (map (fn [f] (f)) fs))") == [3, 7]
    # special variables: patterns in let*, and rejected inside a pattern
    env = Lia.new_env()
    Lia.eval_string("(declaim (special *dsx*)) (defvar *dsx* 1) (defun dsf () *dsx*)", env)
    @test Lia.eval_string("(let* [[a b] [1 2] *dsx* (+ a b)] (dsf))", env) == 3
    @test Lia.eval_string("(let* [*dsx* 5 [a b] [*dsx* 2]] [a b (dsf)])", env) == [5, 2, 5]
    @test Lia.eval_string("(let [[a b] [1 2]] (dsf))", env) == 1
    @test_throws Lia.CompileError Lia.eval_string("(let* [[*dsx* b] [1 2]] b)", env)
    @test_throws Lia.CompileError Lia.eval_string("(destructuring-bind (*dsx*) [1] 1)", env)
    @test_throws Lia.CompileError Lia.eval_string("(dolist [(*dsx* b) [[1 2]]] b)", env)
    @test_throws Lia.CompileError Lia.eval_string("(let [[*dsx* b] [1 2] c 3] b)", env)

    # dolist
    @test ev("(let [acc []] (dolist [(a b) [[1 2] [3 4]]] (push! acc a)) acc)") == [1, 3]
    @test ev("(let [acc []] (dolist [(k v) (quote ([1 2] [3 4]))] (push! acc v)) acc)") == [2, 4]
    @test ev("(let [acc []] (dolist [(k v) (tuple [1 2] [3 4])] (push! acc v)) acc)") == [2, 4]
    @test ev("(let [acc []] (dolist [[_ v] [[1 2] [3 4]]] (push! acc v)) acc)") == [2, 4]
    @test ev("(let [acc []] (dolist [(k (v w)) [[1 [2 3]] [4 [5 6]]]] (push! acc (+ k v w))) acc)") == [6, 15]
    @test ev("(let [acc []] (dolist [(k v) [[1 2] [3 4]]] (push! acc (dolist [(x) [[9]]] (return x)))) acc)") == [9, 9]
    # dolist with a pattern returns nil
    @test ev("(dolist [(k v) [[1 2]]] k)") === nothing
    # dolist over a Dict yields pairs
    # malformed dolist patterns
    @test_throws Lia.CompileError ev("(dolist [(a &rest) [[1]]] a)")
    @test_throws Lia.CompileError ev("(dolist [(a 1) [[1 2]]] a)")
end
