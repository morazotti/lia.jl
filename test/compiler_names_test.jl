using Lia

# Names in the generated Expr: the user's pass through intact (kebab -> snake, no #N);
# compiler temporaries are gensyms; capture and shadowing.
@testset "compiler: names, gensym, capture, shadowing" begin
    cmp(src) = Lia.compile_form(read_string(src), Lia.new_env())
    ev(src, env=Lia.new_env()) = Lia.eval_string(src, env)

    # symbols (at any depth) of an Expr
    function syms(x, acc=Symbol[])
        x isa Symbol && push!(acc, x)
        x isa Expr && foreach(a -> syms(a, acc), x.args)
        acc
    end
    gensyms(x) = [s for s in syms(x) if occursin('#', String(s))]

    @testset "dotimes/dolist: user's i and s intact" begin
        ex = cmp("(let ((s 0)) (dotimes (i 3) (setf s (+ s i))) s)")
        @test isempty(gensyms(ex))
        @test :i in syms(ex) && :s in syms(ex)
        loop = ex.args[2].args[findfirst(a -> a isa Expr && a.head === :for, ex.args[2].args)]
        @test loop.args[1] == Expr(:(=), :i, Expr(:call, :(:), 0, Expr(:call, :-, 3, 1)))
        ex = cmp("(dolist (x-y v) (f x-y))")
        @test isempty(gensyms(ex)) && :x_y in syms(ex)
        @test ex.head === :for && ex.args[1].args[1] === :x_y
    end

    @testset "temporaries are gensyms with readable names" begin
        for (src, base) in [("(and (f) (g))", "and_val"), ("(or (f) (g))", "or_val")]
            gs = gensyms(cmp(src))
            @test !isempty(gs) && all(g -> startswith(String(g), "#") && occursin(base, String(g)), gs)
        end
        # parallel let with dependency: temporaries; the user's names stay
        ex = cmp("(let ((a 1) (b a)) b)")
        gs = gensyms(ex)
        @test length(unique(gs)) == 2
        @test :a in syms(ex) && :b in syms(ex)
        # no dependency between the bindings: no temporaries
        @test isempty(gensyms(cmp("(let ((a 1) (b 2)) b)")))
        # two expansions do not reuse the name
        @test only(unique(gensyms(cmp("(and (f) (g))")))) != only(unique(gensyms(cmp("(and (f) (g))"))))
        # the temporary does not capture the user's name: (and x ...) with x = and_val
        @test ev("(let ((and-val 5)) (and (+ and-val 1) and-val))") == 5
        @test ev("(let ((a 1)) (let ((a 2) (b a)) (+ (* 10 a) b)))") == 21
    end

    @testset "loop variable capture by lambda" begin
        env = Lia.new_env()
        ev("(defparameter *fs* (make-hash-table))", env)
        ev("(dotimes (i 3) (setf (gethash i *fs*) (lambda () (* i 10))))", env)
        @test [f() for (_, f) in sort!(collect(ev("*fs*", env)); by=first)] == [0, 10, 20]
        # modifying the variable afterwards does not affect the next iteration's capture
        ev("(defparameter *gs* (make-hash-table))", env)
        ev("(dolist (x [:a :b]) (setf (gethash x *gs*) (lambda () x)) (setf x :z))", env)
        @test sort!([f() for (_, f) in ev("*gs*", env)]) == [:z, :z]
        # lambda inside let inside the loop captures both
        @test ev("(let ((out (make-hash-table))) (dotimes (i 2) (let ((j (* i 5))) (setf (gethash i out) (lambda () (+ i j))))) (+ ((gethash 0 out)) ((gethash 1 out))))") == 6
    end

    @testset "shadowing in nested let" begin
        @test ev("(let ((x 1)) (let ((x (+ x 1))) (let ((x (* x 10))) x)))") == 20
        @test ev("(let ((x 1)) (let ((y x)) (let ((x 5)) (+ x y))))") == 6
        # outer untouched after the inner
        @test ev("(let ((x 1)) (let ((x 2)) x) x)") == 1
        # chained let* reusing the name
        @test ev("(let* ((x 1) (x (+ x 1)) (x (* x 3))) x)") == 6
        # lambda parameter shadows the local, and dotimes shadows both
        @test ev("(let ((i 100)) (dotimes (i 2)) i)") == 100
        @test ev("(let ((x 1)) (dolist (x [5 6]) x) x)") == 1
        # local named like a special form shadows the form
        @test ev("(let ((list (lambda (a) a))) (list 3))") == 3
        @test ev("(let ((when (lambda (a b) (+ a b)))) (when 1 2))") == 3
        # shadowed kebab name: my-x and my_x are the same identifier in Julia
        @test ev("(let ((my-x 1)) (let ((my-x 2)) my-x))") == 2
    end

    @testset "setf: Expr shape" begin
        @test cmp("(let ((v [1 2])) (setf (aref v 1) 9))").args[2].args[end] ==
              Expr(:(=), Expr(:ref, :v, 1), 9)
        ex = cmp("(setf (gethash :k h) 1)")
        @test ex == Expr(:(=), Expr(:ref, :h, QuoteNode(:k)), 1)
        # global inside defun declares `global`; local of the same name does not
        env = Lia.new_env()
        ev("(defvar *n* 0)", env)
        @test Lia.compile_form(read_string("(setf *n* 1)"), env).head === :block
        @test Lia.compile_form(read_string("(let ((*n* 0)) (setf *n* 1))"), env).args[2].args[end] ==
              Expr(:(=), Symbol("*n*"), 1)
        # setf of two places returns a block, in order
        @test cmp("(setf a 1 b 2)") == Expr(:block, Expr(:(=), :a, 1), Expr(:(=), :b, 2))
    end

    @testset "Dict and -> in the Expr" begin
        @test cmp("{}") == Expr(:call, GlobalRef(Base, :Dict))
        @test cmp("(get m :k)") == Expr(:call, GlobalRef(Lia, :_get), :m, QuoteNode(:k))
        @test cmp("(-> x (f a) g)") == Expr(:call, :g, Expr(:call, :f, :x, :a))
        @test cmp("(->> x (f a))") == Expr(:call, :f, :a, :x)
        @test ev("(let ((m {:a 1})) (setf (gethash :b m) 2) (+ (get m :a) (get m :b)))") == 3
    end
end
