using Test
using Lia

@testset "using / import-julia" begin
    ev(src, env) = Lia.eval_string(src, env)
    env = Lia.new_env()
    @test ev("(import-julia LinearAlgebra :as la)", env) isa Module
    @test ev("(la:norm [3.0 4.0])", env) == 5.0
    @test ev("(la:dot [1 2] [3 4])", env) == 11
    @test ev("(defun f (v) (la:norm v)) (f [6.0 8.0])", env) == 10.0
    @test_throws Lia.UndefinedSymbolError ev("(isposdef 1)", Lia.new_env())

    env = Lia.new_env()
    ev("(using LinearAlgebra (normalize))", env)
    @test ev("(normalize [3.0 4.0])", env) ≈ [0.6, 0.8]
    @test_throws Lia.UndefinedSymbolError ev("(isposdef 1)", env)

    env = Lia.new_env()
    ev("(using LinearAlgebra)", env)
    @test ev("(normalize [0.0 2.0])", env) == [0.0, 1.0]

    env = Lia.new_env()
    ev("(import-julia LinearAlgebra)", env)
    @test ev("(LinearAlgebra:norm [3.0 4.0])", env) == 5.0

    msg(src) = try ev(src, Lia.new_env()); "" catch e; sprint(showerror, e) end
    @test_throws Lia.ModuleLoadError ev("(import-julia NaoExisteXyz :as n)", Lia.new_env())
    @test occursin("NaoExisteXyz", msg("(using NaoExisteXyz)"))
    @test_throws Lia.CompileError ev("(import-julia LinearAlgebra la)", Lia.new_env())
    @test_throws Lia.CompileError ev("(using)", Lia.new_env())
end

@testset "jl-require, using with specs, :require-jl" begin
    ev(src, env=Lia.new_env()) = Lia.eval_string(src, env)
    CE = Lia.CompileError
    # :as is an alias, :refer brings names in, and nothing else does
    env = Lia.new_env()
    ev("(jl-require [LinearAlgebra :as la :refer [normalize]])", env)
    @test ev("(la:norm [3.0 4.0])", env) == 5.0
    @test ev("(normalize [0.0 2.0])", env) == [0.0, 1.0]
    @test_throws Lia.UndefinedSymbolError ev("(isposdef 1)", env)
    @test ev("(jl-require [Statistics :refer :all]) (mean [2.0 4.0])") == 3.0
    # a bare name loads the module, qualified access only
    env = Lia.new_env()
    ev("(jl-require LinearAlgebra)", env)
    @test ev("(LinearAlgebra:norm [3.0 4.0])", env) == 5.0
    @test_throws Lia.UndefinedSymbolError ev("(normalize [0.0 2.0])", env)
    # several specs in one form, a submodule path
    env = Lia.new_env()
    ev("(jl-require [LinearAlgebra :refer [normalize]] [Statistics :as st] [Base.Math :as m])", env)
    @test ev("[(normalize [0.0 2.0]) (st:mean [1.0 3.0]) (m:sin 0.0)]", env) == Any[[0.0, 1.0], 2.0, 0.0]
    # using: a symbol is Julia's using (exports come in); a vector is a jl-require spec
    @test ev("(using Statistics) (mean [2.0 4.0])") == 3.0
    @test ev("(using LinearAlgebra (normalize)) (normalize [0.0 2.0])") == [0.0, 1.0]
    env = Lia.new_env()
    ev("(using [LinearAlgebra :as la :refer [normalize]])", env)
    @test ev("[(la:norm [3.0 4.0]) (normalize [0.0 2.0])]", env) == Any[5.0, [0.0, 1.0]]
    # the same specs in ns, as :require-jl; a Lia namespace and a Julia module side by side
    ev("(ns jr1 (:require-jl [LinearAlgebra :as la :refer [normalize]] Statistics))")
    @test ev("(ns jr1) [(la:norm [3.0 4.0]) (normalize [0.0 2.0]) (Statistics:mean [1.0 3.0])]") ==
          Any[5.0, [0.0, 1.0], 2.0]
    # :using is not a clause of ns (use :require-jl); :use is still the Lia one
    @test_throws CE ev("(ns jr2 (:using Statistics))")
    @test occursin(":require-jl", try ev("(ns jr3 (:using Statistics))"); "" catch e; sprint(showerror, e) end)
    # errors
    @test_throws Lia.ModuleLoadError ev("(jl-require [NaoExisteXyz :as n])")
    @test_throws Lia.ModuleLoadError ev("(ns jr4 (:require-jl NaoExisteXyz))")
    for s in ["(jl-require)", "(jl-require [LinearAlgebra :as])", "(jl-require [LinearAlgebra :to la])",
              "(jl-require [LinearAlgebra :as 3])", "(jl-require [LinearAlgebra :refer normalize])",
              "(jl-require [])", "(jl-require 42)", "(using [LinearAlgebra :to la])"]
        @test_throws CE ev(s)
    end
end
