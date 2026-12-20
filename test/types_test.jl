using Lia

@testset "types" begin
    jt(src) = Lia.julia_type(read_string(src))
    ev(src) = Lia.eval_string(src)
    cmp(src) = Lia.compile_form(read_string(src), Lia.new_env())

    @testset "table" begin
        @test jt("fixnum") == :Int && jt("double-float") == :Float64
        @test jt("single-float") == :Float32 && jt("string") == :String
        @test jt("character") == :Char && jt("t") == :Any && jt("null") == :Nothing
        @test jt("integer") == :Integer && jt("real") == :Real && jt("number") == :Number
        @test jt("(vector double-float)") == :(Vector{Float64})
        @test jt("(simple-array double-float (* *))") == :(Matrix{Float64})
        @test jt("(simple-array double-float (*))") == :(Vector{Float64})
        @test jt("(array fixnum 3)") == :(Array{Int,3})
        @test jt("(or fixnum null)") == :(Union{Int,Nothing})
    end

    @testset "direct pass-through" begin
        @test jt("Float64") == :Float64 && jt("Matrix") == :Matrix
        @test jt("(Vector Float64)") == :(Vector{Float64})
        @test jt("Base:Int") == read_string("Base:Int") |> x -> Expr(:., x.args[1], x.args[2])
    end

    @testset "unknown warns" begin
        @test_logs (:warn, r"unknown") @test jt("foo-bar") == :Any
        @test_logs (:warn, r"unknown") @test jt("(foo x)") == :Any
    end

    @testset "the" begin
        @test cmp("(the fixnum x)") == :(x::Int)
        @test ev("(the fixnum 3)") == 3
        @test_throws TypeError ev("(the fixnum 3.5)")
        @test cmp("(the (vector double-float) v)") == :(v::Vector{Float64})
    end

    @testset "declare" begin
        decls, rest = Lia.parse_declarations(read_all("(declare (type double-float x y) (fixnum n) (optimize speed)) 1"))
        @test decls == Dict(:x => :Float64, :y => :Float64, :n => :Int) && rest == [1]
        @test ev("(defun dsq (x) (declare (type double-float x)) (* x x)) (dsq 3.0)") == 9.0
        env = Lia.new_env()
        Lia.eval_string("(defun dsq (x) (declare (type double-float x)) (* x x))", env)
        @test_throws MethodError Lia.eval_string("(dsq 3)", env)
        @test ev("((lambda (n) (declare (fixnum n)) (+ n 1)) 2)") == 3
        @test ev("(let ((x 1.0)) (declare (type double-float x)) (+ x 1))") == 2.0
        @test ev("(let ((x 1)) (declare (type double-float x)) x)") === 1.0  # typed local converts
        @test ev("(let* ((x 1) (y 2)) (declare (fixnum x y)) (+ x y))") == 3
        @test ev("(defun f2 (a &optional (b 2)) (declare (fixnum a b)) (+ a b)) (f2 1)") == 3
        @test ev("(defun g (x) \"doc\" (declare (ignore x)) 5) (g 1)") == 5
        @test_throws CompileError cmp("(declare (fixnum x))")
        @test cmp("(let ((x 1)) (declare (type fixnum x)) x)") ==
              Lia.compile_form(read_string("(let ((x 1)) (declare (type fixnum x)) x)"), Lia.new_env())
    end

    @testset "typed parameters (x type)" begin
        @test ev("(defn dot8 [(x (vector double-float)) (y (vector double-float))] (+ (first x) (first y))) (dot8 [1.0] [2.0])") == 3.0
        @test ev("(defun f8 ((x fixnum) &optional (y 2)) (+ x y)) (f8 1 5)") == 6
        @test ev("((fn [(x fixnum)] (* x 2)) 4)") == 8
        @test ev("(defn- p8 [(x fixnum)] x) (p8 3)") == 3
        @test_throws MethodError ev("(defn g8 [(x fixnum)] x) (g8 1.5)")
        @test ev("(defstruct pt8 x y) (defn px8 [(p pt8)] (pt8-x p)) (px8 (make-pt8 :x 3 :y 4))") == 3
        # edge cases
        @test ev("(defn m8 [(x fixnum) y::fixnum] (+ x y)) (m8 1 2)") == 3
        @test ev("(defn k8 [(x fixnum) &key (z 10)] (+ x z)) (k8 1 :z 5)") == 6
        @test ev("(defn r8 [(x fixnum) &rest xs] (+ x (length xs))) (r8 1 2 3)") == 3
        @test ev("(defn o8 [(x fixnum) &optional (y::fixnum 2)] (+ x y)) (o8 1)") == 3
        @test ev("(defn v8 [(x (vector double-float))] (length x)) (v8 [1.0 2.0])") == 2
        @test_throws MethodError ev("(defn w8 [(x (vector double-float))] x) (w8 [1 2])")
        @test_throws Exception ev("(defn bad8 [(x fixnum extra)] x)")
        @test_throws Exception ev("(defn bad9 [(1 fixnum)] 1)")
        @test_throws Exception ev("(defn dup8 [(x fixnum) x] x)")
    end
end
