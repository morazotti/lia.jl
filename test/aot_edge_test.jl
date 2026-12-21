using Test
using Lia

# Runs `jl` (compiled) in a fresh module and returns what it printed.
function _aot_out(jl)
    mktemp() do p, io
        redirect_stdout(io) do
            Base.include(Module(), abspath(jl))
        end
        flush(io)
        read(p, String)
    end
end

# Runs the .lisp through the interpreter (load_file) and returns what it printed.
function _lisp_out(lisp)
    mktemp() do p, io
        redirect_stdout(io) do
            Lia.load_file(lisp, Lia.user_env())
        end
        flush(io)
        read(p, String)
    end
end

_wr(dir, rel, s) = (mkpath(dirname(joinpath(dir, rel))); write(joinpath(dir, rel), s))

# Compiles `main.lisp` from `dir` and checks that the .jl prints the same as the interpreter.
function _same(dir; main="main.lisp")
    res = compile_lisp(joinpath(dir, main); out=joinpath(dir, "out", splitext(main)[1] * ".jl"))
    @test _aot_out(res.out) == _lisp_out(joinpath(dir, main))
    res
end

@testset "AOT: ns" begin
    # the compiler follows ns, as the loaders do; the definitions still go where they went
    @testset "ns without :require compiles and prints what the interpreter prints" begin
        mktempdir() do d
            _wr(d, "main.lia", "(ns solo)\n(defn f [] 41)\n(println (f))\n")
            _same(d; main="main.lia")
        end
    end

    @testset "a macro defined after ns is used by the forms that follow it" begin
        mktempdir() do d
            _wr(d, "main.lia", "(ns m1)\n(defmacro twice [x] `(* 2 ~x))\n(println (twice 4))\n")
            _same(d; main="main.lia")
        end
    end

    @testset "the ns of a loaded file does not leak into the file that loads it" begin
        mktempdir() do d
            _wr(d, "a.lia", "(ns a)\n(defn h [] 1)\n")
            _wr(d, "main.lia", "(load \"a\")\n(defn g [] 2)\n(println (g))\n")
            _same(d; main="main.lia")
        end
    end

    # (:require ...) needs the libraries compiled too: not yet, and it says so
    @testset ":require, :use and :require-jl in ns, and a top-level require, are a clear error" begin
        for (src, what) in [("(ns main (:require [util :as u]))\n(println 1)\n", ":require"),
                            ("(ns main (:use util))\n(println 1)\n", ":use"),
                            ("(ns main (:require-jl Statistics))\n(println 1)\n", ":require-jl"),
                            ("(require 'util)\n(println 1)\n", "require")]
            mktempdir() do d
                _wr(d, "util.lia", "(ns util)\n(defn f [] 1)\n")
                _wr(d, "main.lia", src)
                err = try
                    compile_lisp(joinpath(d, "main.lia"); out=joinpath(d, "out", "main.jl")); nothing
                catch e
                    e
                end
                @test err isa Lia.FileError
                @test occursin(what, sprint(showerror, err.inner))
                @test occursin("not supported", sprint(showerror, err.inner))
                @test !isfile(joinpath(d, "out", "main.jl"))
            end
        end
    end
end
@testset "AOT: edge cases" begin
    @testset "diamond: shared dependency reloaded as in the interpreter" begin
        mktempdir() do d
            _wr(d, "dd.lisp", "(defun dd () 1)\n(format t \"dd~%\")\n")
            _wr(d, "b.lisp", "(load \"dd\")\n(defun b () (+ (dd) 10))\n")
            _wr(d, "c.lisp", "(load \"dd\")\n(defun c () (+ (dd) 20))\n")
            _wr(d, "main.lisp", "(load \"b\")\n(load \"c\")\n(format t \"~a ~a~%\" (b) (c))\n")
            res = _same(d)
            @test sort(basename.(res.written)) == ["b.jl", "c.jl", "dd.jl", "main.jl"]
        end
    end

    @testset "nested (load) in subdirectories is relative to the loading file" begin
        mktempdir() do d
            _wr(d, "a/b/leaf.lisp", "(defun leaf () 5)\n")
            _wr(d, "a/mid.lisp", "(load \"b/leaf\")\n(defun mid () (* 2 (leaf)))\n")
            _wr(d, "main.lisp", "(load \"a/mid\")\n(print (mid))\n")
            res = _same(d)
            @test isfile(joinpath(d, "out", "a", "mid.jl"))
            @test isfile(joinpath(d, "out", "a", "b", "leaf.jl"))
            # compiled .jl works from another working directory
            mktempdir() do other
                cd(other) do
                    @test _aot_out(res.out) == "10"
                end
            end
        end
    end

    @testset "macro and defvar from one file work in the other" begin
        mktempdir() do d
            _wr(d, "m.lisp", "(defvar *k* 3)\n(defmacro vezes-k (x) `(* *k* ~x))\n")
            _wr(d, "main.lisp", "(load \"m\")\n(setf *k* 4)\n(print (vezes-k 5))\n")
            _same(d)
        end
    end

    @testset "printed values: literals, strings, Matrix, Dict, gensym" begin
        mktempdir() do d
            _wr(d, "main.lisp", """
                (print [1 2 3]) (print (matrix [[1 2] [3 4]])) (print {:a 1}) (print (complex 1 2))
                (print "a\$b \\\\ \\n \\"q\\" é α") (print #\\newline) (print 1.5e300) (print (/ 1 3))
                (defmacro quadrado (x) (let ((g (gensym))) `(let ((~g ~x)) (* ~g ~g))))
                (print (quadrado 7))
                (defun α (x) (+ x 1)) (defun foo-bar! (x) x) (print (foo-bar! (α 1)))
                """)
            _same(d)
        end
    end

    @testset "macro that embeds Julia values in the Expr" begin
        mktempdir() do d
            _wr(d, "main.lisp", """
                (defmacro m1 () (reshape (vector 1 2 3 4) 2 2))
                (defmacro m2 () (let ((h (make-hash-table))) (setf (gethash 1 h) 2) h))
                (defmacro m3 () (range 1 3))
                (print (m1)) (print (m2)) (print (m3))
                """)
            _same(d)
        end
    end

    @testset "quoted list/vector in code" begin
        mktempdir() do d
            _wr(d, "main.lisp", "(print '(1 2 3))\n(print (quote (a (b c))))\n")
            res = compile_lisp(joinpath(d, "main.lisp"); out=joinpath(d, "out", "main.jl"))
            @test !occursin("\$(", read(res.out, String))
            @test _aot_out(res.out) == _lisp_out(joinpath(d, "main.lisp"))
        end
    end

    @testset "quoted list inside defun" begin
        mktempdir() do d
            _wr(d, "main.lisp", "(defun f () '(1 2))\n(print (f))\n")
            res = compile_lisp(joinpath(d, "main.lisp"); out=joinpath(d, "out", "main.jl"))
            @test _aot_out(res.out) == _lisp_out(joinpath(d, "main.lisp"))
        end
    end

    @testset "macro that embeds an anonymous function (does not survive show)" begin
        mktempdir() do d
            _wr(d, "main.lisp", "(defmacro m () (lambda (x) x))\n(print ((m) 3))\n")
            res = compile_lisp(joinpath(d, "main.lisp"); out=joinpath(d, "out", "main.jl"))
            @test_broken _aot_out(res.out) == "3"
        end
    end

    @testset "(load) outside top level resolves at run time, via pwd" begin
        mktempdir() do d
            _wr(d, "u.lisp", "(defun g () 7)\n")
            _wr(d, "main.lisp", "(defun f () (load \"u\"))\n(f)\n(print (g))\n")
            cd(d) do
                res = compile_lisp(joinpath(d, "main.lisp"); out=joinpath(d, "out", "main.jl"))
                @test !isfile(joinpath(d, "out", "u.jl"))
                @test _aot_out(res.out) == "7"
            end
        end
    end

    @testset "errors: position, chain, cycle, outside the root" begin
        mktempdir() do d
            _wr(d, "main.lisp", "(print 1)\n(load \"dep\")\n")
            _wr(d, "dep.lisp", "(defun ok () 1)\n\n(+ 1 (naoexiste-xyz))\n(print (")
            e = try compile_lisp(joinpath(d, "main.lisp")); nothing catch e; e end
            @test e isa Lia.FileError
            @test occursin("dep.lisp", e.where_)   # innermost error, not main's

            _wr(d, "x.lisp", "(load \"y\")")
            _wr(d, "y.lisp", "(load \"z\")")
            _wr(d, "z.lisp", "(load \"x\")")
            e = try compile_lisp(joinpath(d, "x.lisp")); nothing catch e; e end
            @test e isa Lia.FileError
            @test occursin("cycle", sprint(showerror, e)) || occursin("cycle", Lia.error_message(e.inner))

            _wr(d, "w.lisp", "(load \"w\")")   # auto-load
            @test_throws Lia.FileError compile_lisp(joinpath(d, "w.lisp"))

            # dependency outside the entry directory
            _wr(d, "sub/in.lisp", "(load \"../dep2\")")
            _wr(d, "dep2.lisp", "(defun z () 1)")
            @test_throws Lia.FileError compile_lisp(joinpath(d, "sub", "in.lisp"))

            # invalid read: no .jl generated
            _wr(d, "bad.lisp", "(print (")
            @test_throws Lia.FileError compile_lisp(joinpath(d, "bad.lisp"); out=joinpath(d, "bad.jl"))
            @test !isfile(joinpath(d, "bad.jl"))
        end
    end

    @testset "invalidation" begin
        mktempdir() do d
            _wr(d, "u.lisp", "(defun u () 1)\n")
            _wr(d, "main.lisp", "(load \"u\")\n(print (u))\n")
            out = joinpath(d, "out", "main.jl")
            compile_lisp(joinpath(d, "main.lisp"); out)
            t0 = mtime(out)
            # only touches the mtime (same content): still up to date, nothing rewritten
            sleep(0.05); touch(joinpath(d, "u.lisp"))
            @test isempty(compile_lisp(joinpath(d, "main.lisp"); out).written)
            @test mtime(out) == t0
            # deleting the dependency's .jl invalidates
            rm(joinpath(d, "out", "u.jl"))
            res = compile_lisp(joinpath(d, "main.lisp"); out)
            @test basename.(res.written) == ["u.jl"]
            @test _aot_out(out) == "1"
            # deleting the entry's output recompiles
            rm(out)
            @test basename.(compile_lisp(joinpath(d, "main.lisp"); out).written) == ["main.jl"]
            # content change in the dependency, same size: detected by the hash
            write(joinpath(d, "u.lisp"), "(defun u () 2)\n")
            compile_lisp(joinpath(d, "main.lisp"); out)
            @test _aot_out(out) == "2"
            # change in a transitive dependency
            _wr(d, "v.lisp", "(defun v () 10)\n")
            write(joinpath(d, "u.lisp"), "(load \"v\")\n(defun u () (v))\n")
            compile_lisp(joinpath(d, "main.lisp"); out)
            @test _aot_out(out) == "10"
            write(joinpath(d, "v.lisp"), "(defun v () 11)\n")
            @test "u.jl" in basename.(compile_lisp(joinpath(d, "main.lisp"); out).written) ||
                  "v.jl" in basename.(compile_lisp(joinpath(d, "main.lisp"); out).written)
            @test _aot_out(out) == "11"
        end
    end

    @testset "CLI" begin
        mktempdir() do d
            _wr(d, "p.lisp", "(print 42)\n")
            cd(d) do
                @test Lia.main(["compile", "p.lisp"]) == 0
                @test isfile("p.jl") && _aot_out("p.jl") == "42"
                @test Lia.main(["compile", "p.lisp", "-o", "x/y.jl"]) == 0
                @test isfile("x/y.jl")
                @test Lia.compile_main(["p.lisp", "-o"]) == 2
                @test Lia.compile_main(["p.lisp", "q.lisp"]) == 2
                @test Lia.compile_main(["--foo"]) == 2
                @test Lia.compile_main(["nada.lisp"]) == 1
            end
        end
    end
end
