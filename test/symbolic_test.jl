using Lia, Test

# lib/symbolic.lia needs Symbolics, which Lia does not depend on: the test
# runs only when it is on the LOAD_PATH (e.g. JULIA_LOAD_PATH or the global env).
const _has_symbolics = Base.find_package("Symbolics") !== nothing

@testset "symbolic (lib/symbolic.lia)" begin
    if !_has_symbolics
        @info "Symbolics not installed: skipping symbolic_test.jl"
    else
        env = Lia.new_env()
        lib = joinpath(@__DIR__, "..", "lib", "symbolic.lia")
        Lia.eval_string("(load \"$(escape_string(lib))\")", env)
        simp(src) = Lia.eval_string("(symbolic/simplify '$src)", env)

        @test simp("(+ x x)") == Any[:*, 2, :x]
        @test simp("(- (^ x 2) (^ x 2))") == 0
        @test simp("(* x (^ x 2))") == Any[:^, :x, 3]
        @test simp("(+ (* 2 x) (* 3 x) y)") == Any[:+, Any[:*, 5, :x], :y]
        @test simp("(^ (+ a 1) 2)") == Any[:^, Any[:+, 1, :a], 2]
        @test simp("x") == :x
        @test simp("(+ 1 2)") == 3
    end
end
