# Scientific core (Prelude): sequences on Vector, arrays, hash tables, format.
using Test
using Lia

@testset "core" begin
    ev(s, env=new_env()) = eval_string(s, env)

    @testset "sequences on Vector" begin
        @test ev("(mapcar (lambda (x) (* x x)) [1 2 3])") == [1, 4, 9]
        @test ev("(mapcar + [1 2 3] [10 20])") == [11, 22]          # stops at the shortest
        @test ev("(mapcar 1+ nil)") == []
        @test ev("(mapcar (lambda (x) (* x x)) (iota 4))") isa Vector{Int}
        @test ev("(filter (lambda (x) (> x 1)) [1 2 3])") == [2, 3]
        @test ev("(remove-if (lambda (x) (> x 1)) [1 2 3])") == [1]
        @test ev("(remove 2 [1 2 3 2])") == [1, 3]
        @test ev("(remove-duplicates [1 2 1 3 2])") == [1, 2, 3]
        @test ev("(reverse [1 2 3])") == [3, 2, 1]
        @test ev("(append [1] nil [2 3])") == [1, 2, 3]
        @test ev("(subseq [10 20 30 40] 2 3)") == [20, 30]
        @test ev("(subseq [10 20 30 40] 3)") == [30, 40]
        @test ev("(concatenate 'vector [1] [2])") == [1, 2]
        @test ev("(concatenate 'string \"a\" \"b\")") == "ab"
        @test ev("(vector 1 2.5)") == [1.0, 2.5]
        @test ev("(coerce [1 2] 'float)") == [1.0, 2.0]
    end

    @testset "access and predicates" begin
        @test ev("(first [7 8 9])") == 7
        @test ev("(second [7 8 9])") == 8
        @test ev("(third [7 8 9])") == 9
        @test ev("(last [7 8 9])") == 9
        @test ev("(rest [7 8 9])") == [8, 9]
        @test ev("(butlast [7 8 9])") == [7, 8]
        @test ev("(first nil)") === nothing
        @test ev("(rest nil)") == []
        @test ev("(length nil)") == 0
        @test ev("(length [1 2])") == 2
        @test ev("(null nil)") && ev("(null [])") && !ev("(null [1])")
        @test ev("(aref [5 6 7] 2)") == 6
        @test ev("(position 3 [1 2 3])") == 3
        @test ev("(find-if evenp [1 3 4 5])") == 4
        @test ev("(find-if evenp [1 3])") === nothing
        @test ev("(count-if oddp [1 2 3])") == 2
        @test ev("(member 2 [1 2 3])") == [2, 3]
        @test ev("(member 9 [1 2 3])") === nothing
        @test ev("(some evenp [1 2 3])") == true
        @test ev("(some (lambda (x) (and (> x 1) (* x 10))) [1 2 3])") == 20
        @test ev("(every plusp [1 2])") && !ev("(every plusp [1 -2])")
        @test ev("(notany minusp [1 2])") && ev("(notevery plusp [1 -1])")
        @test ev("(every plusp nil)") == true
        @test ev("(zerop 0)") && ev("(oddp 3)") && ev("(floatp 1.0)") && ev("(vectorp [1])")
        @test ev("(1+ 1)") == 2 && ev("(1- 1.5)") == 0.5
    end

    @testset "user predicates use truthy (nil/false)" begin
        # a predicate that returns non-Bool: value is true, nil is false
        @test ev("(filter (lambda (x) (and (> x 1) x)) [1 2 3])") == [2, 3]
        @test ev("(filter (lambda (x) nil) [1 2])") == []
        @test ev("(filter (lambda (x) 0) [1 2])") == [1, 2]   # 0 is true
        @test ev("(count-if (lambda (x) 0) [1 2])") == 2
    end

    @testset "reduce and sort" begin
        @test ev("(reduce + [1 2 3 4])") == 10
        @test ev("(reduce + [1 2 3] :initial-value 10)") == 16
        @test ev("(reduce - [10 2 3])") == 5
        @test ev("(reduce - [10 2 3] :from-end t)") == 11    # 10 - (2 - 3)
        @test_throws MethodError ev("(reduce + nil)")         # without initial calls (f): Julia has no +()
        @test ev("(reduce + nil :initial-value 7)") == 7
        @test ev("(sort [3 1 2])") == [1, 2, 3]
        @test ev("(sort [3 1 2] >)") == [3, 2, 1]
        @test ev("(sort [3 1 2] (lambda (a b) (< a b)))") == [1, 2, 3]
        v = [3, 1, 2]
        env = new_env(); Core.eval(env.mod, :(v = $v))
        ev("(sort v)", env)
        @test v == [3, 1, 2]                                  # copy, non-destructive
        @test_throws ArgumentError ev("(reduce + [1] :bogus 1)")
        @test_throws ArgumentError ev("(reduce + [1] :initial-value)")
    end

    @testset "higher-order functions" begin
        @test ev("((constantly 5) 1 2)") == 5
        @test ev("((complement evenp) 3)") == true
        @test ev("((compose 1+ 1+) 1)") == 3
        @test ev("(identity 4)") == 4
    end

    @testset "numbers and arrays" begin
        @test ev("(make-array 3)") == zeros(3)
        @test ev("(make-array 3 :initial-element 7)") == [7, 7, 7]
        @test ev("(make-array [2 2] :element-type Int)") == zeros(Int, 2, 2)
        @test ev("(make-array 2 :element-type Float32 :initial-element 1)") isa Vector{Float32}
        @test ev("(make-array 2 :initial-element 1 :element-type Any)") isa Vector{Any}
        @test ev("(make-array 2 :element-type String)") isa Vector{String}
        @test ev("(make-array 2 :initial-element 1)") isa Vector{Int}
        @test ev("(make-array 2 :element-type Float32 :initial-element 1)") == Float32[1, 1]
        @test ev("(make-array [2 3] :element-type Int32 :initial-element 4)") == fill(Int32(4), 2, 3)
        @test ev("(make-array [2 3] :element-type Float32)") == zeros(Float32, 2, 3)
        @test ev("(make-array 2 :element-type Any)") isa Vector{Any}
        @test ev("(make-array 2 :initial-element nil)") isa Vector{Nothing}
        @test ev("(make-array 3 :element-type String)") isa Vector{String}
        @test size(ev("(make-array [2 2] :element-type Any)")) == (2, 2)
        @test_throws Exception ev("(make-array 2 :element-type Int :initial-element \"a\")")
        @test ev("(array-dimensions (make-array [2 3]))") == [2, 3]
        @test ev("(array-rank (make-array [2 3]))") == 2
        @test ev("(array-total-size (make-array [2 3]))") == 6
        @test ev("(iota 5)") == [0, 1, 2, 3, 4]
        @test ev("(iota 3 1 2)") == [1, 3, 5]
        @test ev("(linspace 0 1 5)") == [0.0, 0.25, 0.5, 0.75, 1.0]
        @test ev("(eye 2)") == [1.0 0.0; 0.0 1.0]
        @test ev("(ceiling 1.2)") == 2.0 && ev("(truncate -1.7)") == -1.0
        @test 0 <= ev("(random 10)") < 10
        @test ev("(vector-push-extend 4 (vector 1 2 3))") == [1, 2, 3, 4]
        @test_throws ArgumentError ev("(make-array 3 :foo 1)")
    end

    @testset "linear algebra and statistics" begin
        @test ev("(dot [1 2 3] [4 5 6])") == 32
        @test ev("(norm [3 4])") == 5.0
        @test ev("(det (matrix [[1 2] [3 4]]))") ≈ -2.0
        @test ev("(inv (eye 2))") == [1.0 0.0; 0.0 1.0]
        @test ev("(* (matrix [[1 2] [3 4]]) [1 1])") == [3, 7]
        @test ev("(mean [1 2 3])") == 2.0
        @test ev("(median [3 1 2])") == 2.0
        @test ev("(std [1 2 3])") ≈ 1.0
        @test ev("(sum [1 2 3])") == 6
        @test ev("(maximum [1 5 2])") == 5
    end

    @testset "hash tables" begin
        env = new_env()
        ev("(defvar h (make-hash-table))", env)
        ev("(setf (gethash :a h) 1 (gethash :b h) 2)", env)
        @test ev("(hash-table-count h)", env) == 2
        @test sort(ev("(hash-table-keys h)", env)) == [:a, :b]
        @test sort(ev("(hash-table-values h)", env)) == [1, 2]
        @test ev("(remhash :a h)", env) == true
        @test ev("(remhash :zz h)", env) == false
        @test ev("(hash-table-count h)", env) == 1
        @test ev("(hash-table-p h)", env) && !ev("(hash-table-p 1)", env)
        ev("(setf (gethash :c h) 3)", env)
        seen = ev("(let ((n 0)) (maphash (lambda (k v) (setf n (+ n v))) h) n)", env)
        @test seen == 5
        ev("(clrhash h)", env)
        @test ev("(hash-table-count h)", env) == 0
    end

    @testset "forms (macros): list, first, rest, append" begin
        env = new_env()
        @test ev("(first (list 1 2 3))") == 1
        @test ev("(rest (list 1 2 3))") == Expr(:list, 2, 3)
        @test ev("(append (list 1) (list 2))") == Expr(:list, 1, 2)
        @test ev("(length (list 1 2))") == 2
        @test ev("(listp (list))") && !ev("(listp [1])")
        ev("(defmacro soma-tudo (&rest xs) (append (list '+) xs))", env)
        @test ev("(soma-tudo 1 2 3)", env) == 6
        @test_throws ArgumentError ev("(first 5)")
    end

    @testset "output: format, princ, prin1" begin
        @test ev("(format nil \"x=~a y=~s~%\" \"a\" \"b\")") == "x=a y=\"b\"\n"
        @test ev("(format nil \"~d~~~f\" 3 2)") == "3~2.0"
        @test ev("(format nil \"sem diretivas\")") == "sem diretivas"
        @test_throws ArgumentError ev("(format nil \"~a\")")
        @test_throws ArgumentError ev("(format nil \"x\" 1)")
        @test_throws ArgumentError ev("(format nil \"~q\" 1)")
        @test_throws ArgumentError ev("(format nil \"fim ~\")")
        out = mktemp() do path, io
            redirect_stdout(io) do
                ev("(format t \"oi~%\")"); ev("(princ \"a\")"); ev("(prin1 \"a\")"); ev("(terpri)")
            end
            flush(io)
            read(path, String)
        end
        @test out == "oi\na\"a\"\n"
    end

    @testset "import into the environment" begin
        e1, e2 = new_env(), new_env()
        # the user can extend a core name with another arity; (defun first (x))
        # with the same signature would overwrite the Prelude method (shared between
        # environments: known limitation, see docs/core.md)
        ev("(defun first (x y) (list x y))", e1)
        @test ev("(first 1 2)", e1) == Expr(:list, 1, 2)
        @test ev("(first [1])", e1) == 1
        @test ev("(first [1])", e2) == 1
        @test e2 isa CEnv
    end
end
