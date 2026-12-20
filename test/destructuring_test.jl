using Lia

@testset "destructuring" begin
    ev(src) = Lia.eval_string(src)
    # destructuring-bind
    @test ev("(destructuring-bind (a b) [1 2] [a b])") == [1, 2]
    @test ev("(destructuring-bind (a b) (tuple 1 2) [a b])") == [1, 2]
    @test ev("(destructuring-bind (a b) '(1 2) [a b])") == [1, 2]
    @test ev("(destructuring-bind [a [b c]] [1 [2 3]] [a b c])") == [1, 2, 3]
    @test ev("(destructuring-bind (a (b (c d)) e) [1 [2 [3 4]] 5] [a b c d e])") == [1, 2, 3, 4, 5]
    @test ev("(destructuring-bind () [] 7)") == 7
    @test ev("(destructuring-bind (a &rest r) [1 2 3] [a r])") == Any[1, Any[2, 3]]
    @test ev("(destructuring-bind (a &rest r) [1] r)") == Any[]
    @test ev("(destructuring-bind (a &rest (b c)) [1 2 3] [a b c])") == [1, 2, 3]
    @test ev("(destructuring-bind (a &optional b (c 9)) [1] [a b c])") == [1, nothing, 9]
    @test ev("(destructuring-bind (a &optional b (c 9)) [1 2] [a b c])") == [1, 2, 9]
    @test ev("(destructuring-bind (a &optional b (c 9)) [1 2 3] [a b c])") == [1, 2, 3]
    @test ev("(destructuring-bind (a &optional (b (+ a 1)) &rest r) [1] [a b r])") == Any[1, 2, Any[]]
    @test ev("(destructuring-bind (a &optional b &rest r) [1 2 3 4] [a b r])") == Any[1, 2, Any[3, 4]]
    @test ev("(destructuring-bind (a nil c) [1 2 3] [a c])") == [1, 3]
    @test ev("(destructuring-bind (a _ c) [1 2 3] [a c])") == [1, 3]
    @test ev("(destructuring-bind (a b) [1 2] (declare (type Int a)) (+ a b))") == 3
    @test_throws ArgumentError ev("(destructuring-bind (a b) [1] a)")
    @test_throws ArgumentError ev("(destructuring-bind (a b) [1 2 3] a)")
    @test_throws ArgumentError ev("(destructuring-bind (a (b c)) [1 [2]] a)")
    @test_throws ArgumentError ev("(destructuring-bind (a &optional b) [1 2 3] a)")
    @test_throws Lia.CompileError ev("(destructuring-bind a [1] a)")
    @test_throws Lia.CompileError ev("(destructuring-bind (a &rest) [1] a)")
    @test_throws Lia.CompileError ev("(destructuring-bind (a &rest b c) [1] a)")
    @test_throws Lia.CompileError ev("(destructuring-bind (a 1) [1 2] a)")
    # let / let*
    @test ev("(let [[a b] [1 2]] [a b])") == [1, 2]
    @test ev("(let [[a [b c]] [1 [2 3]] d 4] [a b c d])") == [1, 2, 3, 4]
    @test ev("(let* [[a b] [1 2] c (+ a b)] c)") == 3
    @test ev("(let* [[a b] [1 2] [c d] [b a]] [a b c d])") == [1, 2, 2, 1]
    @test ev("(let (((a b) [1 2])) [a b])") == [1, 2]
    @test ev("(let [[a b c] [1 2]] [a b c])") == [1, 2, nothing]
    @test ev("(let [[a] [1 2 3]] a)") == 1
    @test ev("(let [[a b] []] [a b])") == [nothing, nothing]
    @test ev("(let [[a b] nil] [a b])") == [nothing, nothing]
    @test ev("(let [[nil b] [1 2]] b)") == 2
    @test ev("(let [[_ b] [1 2]] b)") == 2
    @test ev("(let [[a &rest r] [1 2 3]] r)") == Any[2, 3]
    @test ev("(let [[a b] (tuple 1 2)] [a b])") == [1, 2]
    # let is parallel: the inits see the outer names
    @test ev("(let [a 10] (let (([a b] [1 2]) (c a)) [a b c]))") == [1, 2, 10]
    @test ev("(let [[a b] [1 2]] (let [[a b] [b a]] [a b]))") == [2, 1]
    # dolist
    @test ev("(let [acc []] (dolist [(k v) [[1 2] [3 4]]] (push! acc (+ k v))) acc)") == [3, 7]
    @test ev("(let [acc []] (dolist [[k [v w]] [[1 [2 3]]]] (push! acc [k v w])) acc)") == [[1, 2, 3]]
    @test ev("(let [acc []] (dolist [(k v) [[1] [2 3 4]]] (push! acc [k v])) acc)") == [[1, nothing], [2, 3]]
    @test ev("(let [acc []] (dolist [(k v) []] (push! acc k)) acc)") == []
    @test ev("(let [acc []] (dolist [(k v) nil] (push! acc k)) acc)") == []
    @test ev("(dolist [(k v) [[1 2] [3 4]]] (when (= k 3) (return v)))") == 4
    @test ev("(let [acc []] (dolist [(a &rest r) [[1 2 3]]] (push! acc r)) acc)") == [Any[2, 3]]
end
