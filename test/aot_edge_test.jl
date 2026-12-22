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

# Compiles `main.lisp` from `dir` and checks that the .jl prints the same as the interpreter. Each
# runs on an empty namespace registry, as in a process of its own.
function _same(dir; main="main.lisp")
    res = compile_lisp(joinpath(dir, main); out=joinpath(dir, "out", splitext(main)[1] * ".jl"))
    aot = Lia._isolated_namespaces(() -> _aot_out(res.out))
    @test aot == Lia._isolated_namespaces(() -> _lisp_out(joinpath(dir, main)))
    res
end

# What `compile_lisp` throws for `main`, or nothing.
function _compile_err(dir; main="main.lia")
    try
        compile_lisp(joinpath(dir, main); out=joinpath(dir, "out", splitext(main)[1] * ".jl")); nothing
    catch e
        e
    end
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

    @testset "a library of :require, :use and a top-level require is compiled to a .jl of its own" begin
        for (what, src) in [(":require", "(ns main (:require [my.util :as u]))\n(println \"main\")\n"),
                            (":use", "(ns main (:use my.util))\n(println \"main\")\n"),
                            ("require", "(require 'my.util)\n(println \"main\")\n"),
                            ("require with :as", "(require '[my.util :as u])\n(println \"main\")\n")]
            @testset "$what" begin mktempdir() do d
                _wr(d, "my/util.lia", "(ns my.util)\n(println \"util\")\n")
                _wr(d, "main.lia", src)
                res = _same(d; main="main.lia")
                @test sort(basename.(res.written)) == ["main.jl", "util.jl"]
                @test isfile(joinpath(d, "out", "my", "util.jl"))
                # the library is loaded before the form that needs it
                txt = read(res.out, String)
                @test occursin("# lia-out $(joinpath(d, "out", "my", "util.jl"))", txt)
                @test findfirst("Base.include", txt).start < findfirst("println(", txt).start
                @test Lia._isolated_namespaces(() -> _aot_out(res.out)) == "util\nmain\n"
            end end
        end
    end

    @testset "a library required twice runs once, as in the interpreter" begin
        mktempdir() do d
            _wr(d, "util.lia", "(ns util)\n(println \"util\")\n")
            _wr(d, "other.lia", "(ns other (:require util))\n(println \"other\")\n")
            _wr(d, "main.lia", "(ns main (:require util))\n(load \"other\")\n(require 'util)\n(println \"main\")\n")
            _same(d; main="main.lia")
            @test Lia._isolated_namespaces(() -> _aot_out(joinpath(d, "out", "main.jl"))) == "util\nother\nmain\n"
        end
    end

    @testset "a library requires another: dependencies first, in order" begin
        mktempdir() do d
            _wr(d, "a.lia", "(ns a (:require [b]))\n(println \"a\")\n")
            _wr(d, "b.lia", "(ns b)\n(println \"b\")\n")
            _wr(d, "main.lia", "(ns main (:require [a]))\n(println \"main\")\n")
            _same(d; main="main.lia")
            @test Lia._isolated_namespaces(() -> _aot_out(joinpath(d, "out", "main.jl"))) == "b\na\nmain\n"
        end
    end

    @testset "the .jl runs from another folder and without the sources" begin
        mktempdir() do d
            _wr(d, "src/my/util.lia", "(ns my.util)\n(println \"util\")\n")
            _wr(d, "src/main.lia", "(ns main (:require [my.util]))\n(println \"main\")\n")
            res = compile_lisp(joinpath(d, "src", "main.lia"); out=joinpath(d, "build", "main.jl"))
            mkpath(joinpath(d, "moved"))
            mv(joinpath(d, "build"), joinpath(d, "moved", "build"))
            rm(joinpath(d, "src"); recursive=true)
            @test Lia._isolated_namespaces(() -> _aot_out(joinpath(d, "moved", "build", "main.jl"))) == "util\nmain\n"
        end
    end

    @testset "invalidation follows the libraries" begin
        mktempdir() do d
            _wr(d, "util.lia", "(ns util)\n(println \"one\")\n")
            _wr(d, "main.lia", "(ns main (:require util))\n(println \"main\")\n")
            out = joinpath(d, "out", "main.jl")
            run() = compile_lisp(joinpath(d, "main.lia"); out)
            @test sort(basename.(run().written)) == ["main.jl", "util.jl"]
            @test isempty(run().written)   # up to date
            # the library changes: the entry is rebuilt too
            _wr(d, "util.lia", "(ns util)\n(println \"two\")\n")
            @test sort(basename.(run().written)) == ["main.jl", "util.jl"]   # the entry's header holds the library's hash
            @test Lia._isolated_namespaces(() -> _aot_out(out)) == "two\nmain\n"
            # the library's .jl is gone
            rm(joinpath(d, "out", "util.jl"))
            @test "util.jl" in basename.(run().written)
            @test Lia._isolated_namespaces(() -> _aot_out(out)) == "two\nmain\n"
        end
    end

    @testset "the compiler leaves the host's namespaces alone and is not fooled by them" begin
        mktempdir() do d
            _wr(d, "util.lia", "(ns util)\n(println \"util\")\n")
            _wr(d, "main.lia", "(ns main (:require util))\n")
            Lia._isolated_namespaces() do
                stale = Lia.ns_env(:util)   # a namespace of that name is already loaded in the host
                res = compile_lisp(joinpath(d, "main.lia"); out=joinpath(d, "out", "main.jl"))
                @test "util.jl" in basename.(res.written)
                @test Lia.NAMESPACES[:util] === stale
                @test !haskey(Lia.NAMESPACES, :main)
            end
        end
    end

    @testset "what a library defines is used through u/f, :refer and the full name" begin
        mktempdir() do d
            _wr(d, "my/util.lia", """
                (ns my.util)
                (defn double [x] (* 2 x))
                (defn triple [x] (* 3 x))
                (def answer 42)
                (defn pair [] '(1 (2 3)))
                (defstruct point x y)
                (defn norm1 [p] (+ (abs (point-x p)) (abs (point-y p))))
                """)
            _wr(d, "main.lia", """
                (ns main (:require [my.util :as u :refer [triple]]))
                (println (u/double 4) (triple 5) u/answer my.util/answer)
                (println (u/pair))
                (println (u/norm1 (u/make-point :x -3 :y 4)))
                (defn run [x] (+ (u/double x) (triple x)))
                (println (run 2) (map u/double [1 2 3]))
                """)
            res = _same(d; main="main.lia")
            @test Lia._isolated_namespaces(() -> _aot_out(res.out)) == "8154242\nAny[1, Any[2, 3]]\n7\n10[2, 4, 6]\n"
        end
    end

    @testset "what :refer :all and :use bring in, macros expanded in the entry and not referred at load" begin
        for (what, head) in [("ns :require", "(ns main (:require [util :as u :refer [dbl]]))"),
                             ("ns :require with a function in :refer", "(ns main (:require [util :as u :refer [inc2 dbl]]))"),
                             ("top-level require", "(require '[util :as u :refer [dbl inc2]])"),
                             ("ns :require :refer :all", "(ns main (:require [util :refer :all]))"),
                             ("top-level require :refer :all", "(require '[util :refer :all])"),
                             ("ns :use", "(ns main (:use util))"),
                             ("ns :use with :as", "(ns main (:use [util :as u]))")]
            @testset "$what" begin mktempdir() do d
                _wr(d, "util.lia", "(ns util)\n(defmacro twice [f] `(do ~f ~f))\n(defmacro dbl [x] `(* 2 ~x))\n(defn inc2 [x] (+ x 2))\n(def two 2)\n")
                brings_all = occursin(":all", head) || occursin(":use", head)
                _wr(d, "main.lia", head * "\n(println (dbl 4))\n" *
                                   (occursin("inc2", head) || brings_all ? "(println (inc2 1))\n" : "") *
                                   (brings_all ? "(println two)\n" : "") *
                                   (occursin(":as u", head) ? "(u/twice (println \"x\"))\n(println (u/dbl 5) u/two)\n" : ""))
                res = _same(d; main="main.lia")
                (occursin(":refer", head) || occursin(":use", head)) && @test !occursin("dbl", read(res.out, String))
            end end
        end
    end

    @testset "the forms after ns define in its module, not in the includer's" begin
        mktempdir() do d
            _wr(d, "main.lia", "(defn before [] 1)\n(ns main)\n(defn after [] 2)\n(def k 7)\n")
            res = compile_lisp(joinpath(d, "main.lia"); out=joinpath(d, "out", "main.jl"))
            Lia._isolated_namespaces() do
                m = Module()
                Base.include(m, res.out)
                @test isdefined(m, :before)
                @test !isdefined(m, :after) && !isdefined(m, :k)
                nm = Lia.ns_env(:main).mod
                @test Base.invokelatest(Base.invokelatest(getproperty, nm, :after)) == 2
                @test Base.invokelatest(getproperty, nm, :k) == 7
            end
        end
    end

    @testset "a file loaded after ns defines in that namespace" begin
        mktempdir() do d
            _wr(d, "part.lia", "(defn part-fn [] 5)\n(ns part-ns)\n(defn hidden [] 6)\n")
            _wr(d, "main.lia", "(ns main)\n(load \"part\")\n(println (part-fn))\n(println (part-ns/hidden))\n")
            _same(d; main="main.lia")
        end
    end

    @testset "several ns and in-ns in a file" begin
        mktempdir() do d
            _wr(d, "main.lia", """
                (ns one)
                (defn f [] 1)
                (ns two (:require [one :as o]))
                (defn g [] (+ 10 (one/f)))
                (in-ns 'one)
                (defn h [] (+ 100 (f)))
                (in-ns 'two)
                (println (g) (one/h))
                """)
            _same(d; main="main.lia")
        end
    end

    @testset "a library with forms before its ns runs them apart from the includer" begin
        mktempdir() do d
            _wr(d, "util.lia", "(defn stray [] 1)\n(ns util)\n(defn f [] 2)\n")
            _wr(d, "main.lia", "(ns main (:require [util :as u]))\n(println (u/f))\n")
            res = _same(d; main="main.lia")
            m = Module()
            Lia._isolated_namespaces(() -> Base.include(m, res.out))
            @test !isdefined(m, :stray)
        end
    end

    @testset ":require-jl, then Julia names after the ns" begin
        mktempdir() do d
            _wr(d, "main.lia", "(ns main (:require-jl [Statistics :refer [mean]]))\n(println (mean [1 2 3 6]))\n")
            res = _same(d; main="main.lia")
            @test Lia._isolated_namespaces(() -> _aot_out(res.out)) == "3.0\n"
        end
    end

    @testset "runtime eval and quoted data inside a namespace" begin
        mktempdir() do d
            _wr(d, "main.lia", "(ns main)\n(defn f [] '(a (b c) 1))\n(println (f) (eval '(+ 1 2)))\n")
            _same(d; main="main.lia")
        end
    end

    @testset "two namespaces that require each other load, as in the interpreter" begin
        mktempdir() do d
            _wr(d, "a.lia", "(ns a (:require [b :as b]))\n(println \"a\")\n(defn fa [] 1)\n")
            _wr(d, "b.lia", "(ns b (:require [a :as a]))\n(println \"b\")\n(defn fb [] 2)\n")
            _wr(d, "main.lia", "(ns main (:require [a :as a]))\n(println (a/fa))\n")
            _same(d; main="main.lia")
            @test Lia._isolated_namespaces(() -> _aot_out(joinpath(d, "out", "main.jl"))) == "b\na\n1\n"
        end
    end

    @testset "errors in :require are clear and write nothing" begin
        mktempdir() do d
            _wr(d, "main.lia", "(ns main (:require nowhere))\n")
            err = _compile_err(d)
            @test err isa Lia.FileError
            @test occursin("cannot find namespace nowhere", sprint(showerror, err.inner))

            _wr(d, "wrong.lia", "(ns not-wrong)\n")
            _wr(d, "main.lia", "(ns main (:require wrong))\n")
            err = _compile_err(d)
            @test err isa Lia.FileError
            @test occursin("did not define the namespace wrong", sprint(showerror, err.inner))

            _wr(d, "ca.lia", "(require 'cb)\n")
            _wr(d, "cb.lia", "(require 'ca)\n")
            _wr(d, "main.lia", "(require 'ca)\n")
            err = _compile_err(d)
            @test err isa Lia.FileError
            @test occursin("cycle", sprint(showerror, err.inner))

            _wr(d, "main.lia", "(require 'ca :reload)\n")
            err = _compile_err(d)
            @test err isa Lia.FileError
            @test occursin(":reload", sprint(showerror, err.inner))

            # a `load` outside the folder of the entry file still has no place in the output
            _wr(d, "elsewhere.lia", "(defn e [] 1)\n")
            _wr(d, "app/main.lia", "(load \"../elsewhere\")\n")
            err = _compile_err(joinpath(d, "app"))
            @test err isa Lia.FileError
            @test occursin("outside", sprint(showerror, err.inner))
            @test !isfile(joinpath(d, "app", "out", "main.jl"))
        end
    end

    @testset "a library found outside the folder of the entry file (LIA_PATH, lib/ of the installation)" begin
        mktempdir() do d
            _wr(d, "shared/my/ext.lia", "(ns my.ext)\n(println \"ext\")\n(defn twice [x] (* 2 x))\n(defmacro tw [x] `(* 2 ~x))\n")
            _wr(d, "app/main.lia", "(ns main (:require [my.ext :as e :refer [tw]]))\n(println (e/twice 4) (tw 5))\n")
            withenv("LIA_PATH" => joinpath(d, "shared")) do
                res = compile_lisp(joinpath(d, "app", "main.lia"); out=joinpath(d, "build", "main.jl"))
                @test sort(basename.(res.written)) == ["ext.jl", "main.jl"]
                @test isfile(joinpath(d, "build", "_lib", "my", "ext.jl"))
                # nothing to search at run time: the sources are gone and so is LIA_PATH
                mkpath(joinpath(d, "moved"))
                mv(joinpath(d, "build"), joinpath(d, "moved", "build"))
                rm(joinpath(d, "shared"); recursive=true)
                rm(joinpath(d, "app"); recursive=true)
            end
            @test Lia._isolated_namespaces(() -> _aot_out(joinpath(d, "moved", "build", "main.jl"))) == "ext\n810\n"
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
