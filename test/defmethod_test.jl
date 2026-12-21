using Lia

@testset "defgeneric/defmethod" begin
    cmp(src, env=Lia.new_env()) = Lia.compile_form(read_string(src), env)
    ev(src, env) = Lia.eval_string(src, env)

    @testset "emits specialized signature" begin
        @test cmp("(defmethod area ((s circle)) 1)").args[1] == :(area(s::Circle))
        @test cmp("(defmethod f ((x fixnum) (y double-float) z) 1)").args[1] == :(f(x::Int, y::Float64, z))
        @test cmp("(defmethod f ((x t) (y nil)) 1)").args[1] == :(f(x::Any, y::Nothing))
        @test cmp("(defmethod f ((v (vector double-float))) 1)").args[1] == :(f(v::Vector{Float64}))
        @test cmp("(defmethod f ((s my-shape)) 1)").args[1] == :(f(s::MyShape))
    end

    @testset "dispatch by type and several arguments" begin
        env = Lia.new_env()
        ev("(defgeneric describe (x) \"descreve\")", env)
        ev("(defmethod describe ((x fixnum)) :int)", env)
        ev("(defmethod describe ((x string)) :str)", env)
        ev("(defmethod describe ((x nil)) :nothing)", env)
        ev("(defmethod describe ((x t)) :any)", env)
        @test ev("(describe 1)", env) == :int
        @test ev("(describe \"a\")", env) == :str
        @test ev("(describe nil)", env) == :nothing
        @test ev("(describe 1.5)", env) == :any
        ev("(defmethod combine ((a fixnum) (b string)) :is)", env)
        ev("(defmethod combine ((a string) (b fixnum)) :si)", env)
        ev("(defmethod combine ((a fixnum) (b fixnum)) :ii)", env)
        @test ev("(combine 1 \"x\")", env) == :is
        @test ev("(combine \"x\" 1)", env) == :si
        @test ev("(combine 1 2)", env) == :ii
    end

    @testset "missing method gives MethodError" begin
        env = Lia.new_env()
        ev("(defgeneric g (x))", env)
        @test_throws MethodError ev("(g 1)", env)
        ev("(defmethod g ((x fixnum)) x)", env)
        @test_throws MethodError ev("(g \"a\")", env)
        @test_throws MethodError ev("(g 1 2)", env)
    end

    @testset "body, optionals and errors" begin
        env = Lia.new_env()
        ev("(defmethod h ((x fixnum) &optional (y 10)) (+ x y))", env)
        @test ev("(h 1)", env) == 11
        @test ev("(h 1 2)", env) == 3
        @test_throws Lia.CompileError cmp("(defmethod f ((x (eql 1) 2)) 1)")
        @test_throws Lia.CompileError cmp("(defmethod f :before ((x t)) 1)")
        @test_throws Lia.CompileError cmp("(defmethod f ((x)) 1)")
        @test_throws Lia.CompileError cmp("(defgeneric f)")
    end

    @testset "eql specializer" begin
        env = Lia.new_env()
        ev("(defmethod f ((x (eql :a))) :is-a)", env)
        ev("(defmethod f ((x (eql :b))) :is-b)", env)
        ev("(defmethod f ((x (eql 1))) :one)", env)
        ev("(defmethod f ((x t)) :other)", env)
        @test ev("(f :a)", env) == Symbol("is-a")
        @test ev("(f :b)", env) == Symbol("is-b")
        @test ev("(f 1)", env) == :one
        @test ev("(f :c)", env) == :other
        @test ev("(f 2)", env) == :other
        @test ev("(f \"s\")", env) == :other
        # 1 and 1.0 are distinct values (eql)
        @test ev("(f 1.0)", env) == :other
        # without general method: MethodError outside the values
        ev("(defmethod h ((x (eql :a))) 1)", env)
        @test ev("(h :a)", env) == 1
        @test_throws MethodError ev("(h :b)", env)
        # redefining the same value replaces
        ev("(defmethod h ((x (eql :a))) 2)", env)
        @test ev("(h :a)", env) == 2
        # mixed with a type-specialized argument
        ev("(defmethod g ((x (eql :a)) (y fixnum)) (+ y 1))", env)
        ev("(defmethod g ((x t) (y fixnum)) y)", env)
        @test ev("(g :a 1)", env) == 2
        @test ev("(g :z 1)", env) == 1
        # two eql arguments
        ev("(defmethod k ((x (eql :a)) (y (eql :b))) :ab)", env)
        ev("(defmethod k ((x t) (y t)) :other)", env)
        @test ev("(k :a :b)", env) == :ab
        @test ev("(k :a :c)", env) == :other
    end

    @testset "type hints: ^T x and ^R" begin
        env = Lia.new_env()
        # ^T x in the vector is the specializer
        @test cmp("(defmethod area [^circle s] 1)").args[1] == :(area(s::Circle))
        @test cmp("(defmethod f [^fixnum x ^double-float y z] 1)").args[1] == :(f(x::Int, y::Float64, z))
        ev("(defmethod describe [^fixnum x] :int)", env)
        ev("(defmethod describe [^string x] :str)", env)
        ev("(defmethod describe [x] :any)", env)
        @test ev("(describe 1)", env) == :int
        @test ev("(describe \"a\")", env) == :str
        @test ev("(describe 1.5)", env) == :any
        # ^R before the vector or before the name is the result type
        ev("(defmethod half ^double-float [^fixnum n] (/ n 2.0))", env)
        @test ev("(half 3)", env) === 1.5
        ev("(defmethod ^double-float half2 [^fixnum n] (/ n 2.0))", env)
        @test ev("(half2 3)", env) === 1.5
        ev("(defmethod bad ^double-float [^fixnum n] n)", env)
        @test_throws TypeError ev("(bad 1)", env)
        # the list form of the specializers still works, with a result hint
        ev("(defmethod old ^fixnum ((x fixnum)) (+ x 1))", env)
        @test ev("(old 1)", env) === 2
        ev("(defmethod old2 ((x fixnum)) 1)", env)
        @test ev("(old2 1)", env) === 1
        # the eql path and the qualified path check the result too
        ev("(defmethod color ^string [(x (eql :red))] \"ff0000\")", env)
        @test_throws TypeError ev("(defmethod color2 ^string ((x (eql :red))) 1) (color2 :red)", env)
        ev("(defstruct pt x y)", env)
        ev("(defmethod Base:+ ^pt [^pt a ^pt b] (make-pt :x (+ (pt-x a) (pt-x b)) :y (+ (pt-y a) (pt-y b))))", env)
        @test ev("(pt-x (+ (make-pt :x 1 :y 2) (make-pt :x 3 :y 4)))", env) == 4
        ev("(defmethod Base:- ^fixnum [^pt a ^pt b] 1.5)", env)
        @test_throws TypeError ev("(- (make-pt :x 1 :y 2) (make-pt :x 3 :y 4))", env)
        @test ev("(- 5 3)", env) == 2
        # ^* and ^t add no check
        ev("(defmethod any ^t [^fixnum n] :ok)", env)
        @test ev("(any 1)", env) == :ok
        # errors
        @test_throws CompileError ev("(defmethod e1 [^fixnum] 1)", env)
    end

    @testset "eql in the Clojure style: ^(eql v) x" begin
        env = Lia.new_env()
        ev("(defmethod color [^(eql :red) x] \"ff0000\")", env)
        ev("(defmethod color [^(eql 1) x] \"one\")", env)
        ev("(defmethod color [x] \"unknown\")", env)
        @test ev("(color :red)", env) == "ff0000"
        @test ev("(color 1)", env) == "one"
        @test ev("(color 1.0)", env) == "unknown"
        @test ev("(color :blue)", env) == "unknown"
        # with other specializers, several eql parameters and a result hint
        ev("(defmethod g ^fixnum [^(eql :a) x ^fixnum y] (+ y 1))", env)
        ev("(defmethod g [x ^fixnum y] y)", env)
        @test ev("(g :a 1)", env) === 2
        @test ev("(g :z 1)", env) === 1
        ev("(defmethod k [^(eql :a) x ^(eql :b) y] :ab)", env)
        ev("(defmethod k [x y] :other)", env)
        @test ev("(k :a :b)", env) == :ab
        @test ev("(k :a :c)", env) == :other
        # the result hint may be a compound type too
        ev("(defmethod h ^(or fixnum null) [^(eql :a) x] nil)", env)
        @test ev("(h :a)", env) === nothing
        ev("(defmethod h2 ^(or fixnum null) [^(eql :a) x] 1.5)", env)
        @test_throws TypeError ev("(h2 :a)", env)
        # the list form of eql still works
        ev("(defmethod old ((x (eql :a))) 1)", env)
        @test ev("(old :a)", env) == 1
        @test_throws CompileError ev("(defmethod e1 [^(eql :a)] 1)", env)
    end
end
