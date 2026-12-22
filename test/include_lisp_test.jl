using Test
using Lia

@testset "include_lisp / @include_lisp" begin
    mktempdir() do tmp
        mkpath(joinpath(tmp, "lisp"))
        write(joinpath(tmp, "lisp", "util.lisp"), "(defmacro dobra (x) `(* 2 ~x))\n(defun inc (x) (+ x 1))\n")
        write(joinpath(tmp, "lisp", "main.lisp"), "(load \"util\")\n(defun f (x) (dobra (inc x)))\n(defvar k 7)\n")

        @testset "function: loads the .lisp and what it loads, into the module" begin
            m = Module(:Host)
            Core.eval(m, :(using Lia))
            Lia.include_lisp(m, joinpath(tmp, "lisp", "main"))
            @test Core.eval(m, :(f(3))) == 8
            @test Core.eval(m, :(k)) == 7
            @test Core.eval(m, :(inc(1))) == 2
        end

        @testset "macro: path relative to the source file" begin
            write(joinpath(tmp, "host.jl"), """
                module Host2
                using Lia
                @include_lisp "lisp/main.lisp"
                end
                """)
            m = Base.include(Main, joinpath(tmp, "host.jl"))
            @test Base.invokelatest(() -> Main.Host2.f(1)) == 4
        end

        @testset "errors" begin
            m = Module(:Host3)
            @test_throws Lia.CompileError Lia.include_lisp(m, joinpath(tmp, "nada.lisp"))
            write(joinpath(tmp, "ruim.lisp"), "(defun g (x) x)\n(+ 1\n")
            err = try Lia.include_lisp(m, joinpath(tmp, "ruim.lisp")) catch e e end
            @test err isa Lia.CompileError
            @test occursin("ruim.lisp", err.msg)
        end

        @testset "ns does not move the definitions out of the module" begin
            write(joinpath(tmp, "nsfile.lia"), "(ns inc-lisp-ns)\n(defn g [] 41)\n(def kk 3)\n")
            m = Module(:HostNs)
            Core.eval(m, :(using Lia))
            Lia._isolated_namespaces() do
                Lia.include_lisp(m, joinpath(tmp, "nsfile"))
            end
            @test Core.eval(m, :(g())) == 41
            @test Core.eval(m, :(kk)) == 3
        end

        @testset "a library needs a registry the module does not have: a clear error" begin
            write(joinpath(tmp, "libns.lia"), "(ns inc-lib-ns)\n")
            for (src, what) in [("(ns inc-main (:require [inc-lib-ns :as u]))\n", ":require"),
                                ("(ns inc-main (:use inc-lib-ns))\n", ":use"),
                                ("(ns inc-main (:require-jl Statistics))\n", ":require-jl"),
                                ("(require 'inc-lib-ns)\n", "require")]
                write(joinpath(tmp, "needs.lia"), src)
                err = try Lia.include_lisp(Module(:HostReq), joinpath(tmp, "needs")) catch e e end
                @test err isa Lia.CompileError
                @test occursin(what, err.msg)
                @test occursin("not supported by include_lisp", err.msg)
            end
        end
    end
end
