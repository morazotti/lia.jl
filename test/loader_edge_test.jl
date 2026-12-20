using Test
using Lia

@testset "loader (edge cases): World Age" begin
    env = new_env()
    # macro defined by a macro, used by another macro, in the same load
    @test load_string("(defmacro a (x) `(+ ~x 1)) (defmacro b (x) `(a (a ~x))) (b 1)", env) == 3
    # redefining a macro applies to the following forms
    @test load_string("(defmacro m1 () 1) (defmacro m1 () 2) (m1)", env) == 2
    # forward reference inside defun (resolved at call time)
    @test load_string("(defun f () (g)) (defun g () 9) (f)", env) == 9
    # macro that generates a defun, and its use right after
    @test load_string("(defmacro mk (n) `(defun ~n () 5)) (mk five) (five)", env) == 5
    # defmacro and its use inside the same progn
    @test load_string("(progn (defmacro pm () 3) (pm))", env) == 3
    @test load_string("(defvar v 1) (setf v 2) v", env) == 2
end

@testset "loader (edge cases): isolated environments" begin
    e1 = new_env(); e2 = new_env()
    load_string("(defvar iso 1)", e1)
    @test load_string("iso", e1) == 1
    @test_throws Lia.UndefinedSymbolError load_string("iso", e2)
end

@testset "REPL (edge cases): Tab LaTeX" begin
    @test Lia.latex_completions("\\alpha\\")[2] == "\\"       # a new backslash starts another token
    @test Lia.latex_completions("\\alpha_1") == (String[], "\\alpha_1")
    @test Lia.latex_completions("x\\_1") == (["₁"], "\\_1")
end

@testset "loader (edge cases): (load \"file\")" begin
    mktempdir() do d
        mkpath(joinpath(d, "sub"))
        w(n, s) = write(joinpath(d, n), s)
        # nested error: the message carries the chain of files
        w("deep.lisp", "(defvar ok 1)\n(undefined-fn 1)\n")
        w("mid.lisp", "(load \"deep\")\n")
        w("root.lisp", "(defvar a 1)\n(load \"mid\")\n")
        io = IOBuffer()
        @test !load_file(joinpath(d, "root.lisp"), new_env(); err=io)
        msg = String(take!(io))
        @test occursin("root.lisp:2", msg)
        @test occursin("mid.lisp:1", msg)
        @test occursin("deep.lisp:2", msg)
        @test isempty(Lia.LOADING)
        # macro defined in the loaded file applies to the following forms
        w("mac.lisp", "(defmacro tres () 3)\n")
        w("usa.lisp", "(load \"mac\")\n(defvar t3 (tres))\n")
        env = new_env()
        @test load_file(joinpath(d, "usa.lisp"), env)
        @test load_string("t3", env) == 3
        # load inside defun: evaluates at call time, not at definition
        w("lazy.lisp", "(defvar lazy-ok 5)\n")
        w("defer.lisp", "(defun carrega () (load \"lazy\"))\n")
        env = new_env()
        @test load_file(joinpath(d, "defer.lisp"), env)
        # at call time there is no current file: the working directory applies
        @test_throws CompileError load_string("(carrega)", env)
        cd(d) do
            @test load_string("(carrega)", env) === true
        end
        @test load_string("lazy-ok", env) == 5
        @test isempty(Lia.LOADING)
        # the same file loaded twice (no cycle) is allowed
        w("once.lisp", "(defvar n 0)\n")
        w("twice.lisp", "(load \"once\")\n(load \"once\")\n(defvar done 1)\n")
        @test load_file(joinpath(d, "twice.lisp"), new_env())
        # diamond: A loads B and C, both load D
        w("d.lisp", "(defvar dd 1)\n")
        w("b1.lisp", "(load \"d\")\n")
        w("c1x.lisp", "(load \"d\")\n")
        w("a.lisp", "(load \"b1\")\n(load \"c1x\")\n")
        @test load_file(joinpath(d, "a.lisp"), new_env())
        # self-load is a cycle
        w("self.lisp", "(load \"self\")\n")
        io = IOBuffer()
        @test !load_file(joinpath(d, "self.lisp"), new_env(); err=io)
        @test occursin("include cycle", String(take!(io)))
        @test isempty(Lia.LOADING)
        # sub loads a sibling relative to itself, not to the caller
        w("sub/x.lisp", "(load \"y\")\n")
        w("sub/y.lisp", "(defvar yy 2)\n")
        w("viax.lisp", "(load \"sub/x\")\n")
        env = new_env()
        @test load_file(joinpath(d, "viax.lisp"), env)
        @test load_string("yy", env) == 2
        # invalid arguments
        @test_throws CompileError load_string("(load)")
        @test_throws CompileError load_string("(load \"a\" \"b\")")
        # LOADING is clean after a failure via load_string
        cd(d) do
            @test_throws CompileError load_string("(load \"deep\")", new_env())
        end
        @test isempty(Lia.LOADING)
    end
end
