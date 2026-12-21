using Lia

@testset "namespaces" begin
    CE = Lia.CompileError
    # a project tree: src/nsp/util.lia, src/nsp/app.lia, src/nsp_cyc/a.lia and b.lia
    dir = mktempdir()
    mkpath(joinpath(dir, "src", "nsp")); mkpath(joinpath(dir, "src", "nsp_cyc")); mkpath(joinpath(dir, "src", "my_lib"))
    write(joinpath(dir, "src", "nsp", "util.lia"), """
        (ns nsp.util)
        (defn double [x] (* 2 x))
        (defn triple [x] (* 3 x))
        (def answer 42)
        (def counter [0])
        (defmacro twice [form] `(do ~form ~form))
        (defmacro unless2 [c & body] `(if ~c nil (do ~@body)))
        """)
    write(joinpath(dir, "src", "nsp", "app.lia"), """
        (ns nsp.app
          "an app"
          (:require [nsp.util :as u :refer [triple]]))
        (defn run [x] [(u/double x) (triple x) u/answer])
        """)
    write(joinpath(dir, "src", "my_lib", "core.lia"), "(ns my-lib.core)\n(defn hi [] :hi)\n")
    write(joinpath(dir, "src", "nsp_cyc", "a.lia"), "(ns nsp-cyc.a (:require [nsp-cyc.b :as b]))\n(defn fa [] 1)\n")
    write(joinpath(dir, "src", "nsp_cyc", "b.lia"), "(ns nsp-cyc.b (:require [nsp-cyc.a :as a]))\n(defn fb [] 2)\n")
    write(joinpath(dir, "src", "nsp_cyc", "wrong.lia"), "(ns not-the-name)\n")
    mainfile = joinpath(dir, "src", "main.lia")

    # evaluates a string in env, form by form, following ns switches; returns (value, env)
    function run(src, env=Lia.new_env())
        v = nothing
        for f in Lia.read_all(src)
            v = Lia.eval_form(f, env)
            env = Lia.next_env(f, env)
        end
        v, env
    end

    @testset "ns, require, :as, :refer" begin
        write(mainfile, "(ns main (:require [nsp.app :as app]))\n(def r (app/run 5))\n")
        cd(dir) do
            v, env = run("(ns user-a (:require [nsp.app :as app]))\n(app/run 5)")
            @test v == [10, 15, 42]
            @test Lia.ns_name(env) === Symbol("user-a")
            v, _ = run("(ns user-b (:require [nsp.util :as u]))\n(u/double 4)")
            @test v == 8
            # the full name works without an alias
            v, _ = run("(ns user-c (:require nsp.util))\n(nsp.util/triple 2)")
            @test v == 6
            # :refer brings names in unqualified
            v, _ = run("(ns user-d (:require [nsp.util :refer [double triple]]))\n(+ (double 1) (triple 1))")
            @test v == 5
            # :refer :all and :use
            v, _ = run("(ns user-e (:require [nsp.util :refer :all]))\n(double 4)")
            @test v == 8
            v, _ = run("(ns user-f (:use nsp.util))\n(triple 4)")
            @test v == 12
        end
    end

    @testset "isolation" begin
        cd(dir) do
            v, env = run("(ns iso-a)\n(def x 1)\n(defn f [] :a)\n(in-ns 'iso-b)\n(def x 2)\n(defn f [] :b)\n[x (f)]")
            @test v == [2, :b]
            @test run("(in-ns 'iso-a)\n[x (f)]")[1] == [1, :a]
            @test run("(ns iso-a)\n(iso-b/f)")[1] === :b
            @test_throws Lia.UndefinedSymbolError run("(ns iso-c)\nx")
            # a nonexistent name in a loaded namespace
            @test_throws Lia.UndefinedSymbolError run("(ns iso-d (:require [nsp.util :as u]))\nu/nope")
        end
    end

    @testset "qualified symbols: values, setf, macros" begin
        cd(dir) do
            _, env = run("(ns q-a (:require [nsp.util :as u]))")
            @test run("u/answer", env)[1] == 42
            @test run("(setf u/answer 7) u/answer", env)[1] == 7
            @test run("(do (u/twice (setf u/answer (inc u/answer))) u/answer)", env)[1] == 9
            run("(setf u/answer 42)", env)
            @test run("(u/unless2 false 1 2)", env)[1] == 2
            @test run("(let [m {:a 1}] (get m :a))", env)[1] == 1
            @test run("(/ 6 3)", env)[1] == 2               # the division is not a qualified name
            @test run("(map u/double [1 2])", env)[1] == [2, 4]     # a function value
            @test_throws CE run("(zzz/f)", env)
            @test_throws CE run("zzz/x", env)
        end
    end

    @testset "referred macros and aliases from require" begin
        cd(dir) do
            _, env = run("(ns r-a)\n(require '[nsp.util :as uu :refer [unless2]])")
            @test run("(unless2 nil :ok)", env)[1] === :ok
            @test run("(uu/double 3)", env)[1] == 6
            _, env = run("(ns r-b)\n(require 'nsp.util)")
            @test run("(nsp.util/double 3)", env)[1] == 6
            # the names after require are not referred
            @test_throws Lia.UndefinedSymbolError run("(double 3)", env)
        end
    end

    @testset "files: lookup, dashes, reload, errors" begin
        cd(dir) do
            @test run("(ns d-a (:require [my-lib.core :as m]))\n(m/hi)")[1] === :hi     # my-lib -> my_lib/
            @test_throws CE run("(ns d-c (:require [no.such.lib]))")
            @test_throws CE run("(ns d-d (:require [nsp-cyc.wrong]))")                  # the file names another ns
            @test_throws CE run("(ns d-e (:unknown x))")
            @test_throws CE run("(ns)")
            @test_throws CE run("(ns 1)")
            @test_throws CE run("(ns d-f (:require [nsp.util :refer [nothing-here]]))")
            @test_throws CE run("(ns d-g (:require [nsp.util :bogus 1]))")
            @test_throws CE run("(in-ns 1)")
        end
        # a cycle terminates: the namespace being loaded is already registered
        cd(dir) do
            v, _ = run("(ns cyc (:require [nsp-cyc.a :as a]))\n(a/fa)")
            @test v == 1
        end
        # LIA_PATH
        other = mktempdir()
        write(joinpath(other, "extlib.lia"), "(ns extlib)\n(defn ext [] :ext)\n")
        withenv("LIA_PATH" => other) do
            @test run("(ns p-a (:require [extlib :as e]))\n(e/ext)")[1] === :ext
        end
        # the lib/ of the installation is found from any working directory
        cd(mktempdir()) do
            @test Lia._ns_file(:symbolic) == joinpath(Lia.LIA_LIB_DIR, "symbolic.lia")
        end
    end

    @testset "loading a file with ns" begin
        write(mainfile, "(ns main-file (:require [nsp.app :as app]))\n(def r (app/run 5))\n(defn show [] r)\n")
        env = Lia.new_env()
        @test Lia.load_file(mainfile, env)
        @test run("(ns main-file)\n(show)")[1] == [10, 15, 42]
        # a relative require is found from the loading file's tree, whatever the working directory
        @test pwd() != dir
    end

    @testset "REPL and server" begin
        cd(dir) do
            out = IOBuffer()
            Lia.repl(IOBuffer("(ns repl-a (:require [nsp.util :as u]))\n(u/double 4)\n(def y 5)\ny\n(in-ns 'user)\n(def y 6)\ny\n(in-ns 'repl-a)\ny\n"),
                     out; prompt=true, env=Lia.new_env())
            s = String(take!(out))
            @test occursin("λia repl-a> ", s)
            @test occursin("8\n", s)
            @test occursin("λia> ", s)
            # y is 5 in repl-a and 6 in user: the last line evaluated y in repl-a
            @test endswith(strip(replace(s, r"λia[^>]*> " => "")), "5")
        end
    end
end
