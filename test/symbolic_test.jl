using Lia, Test

@testset "symbolic (lib/symbolic.lia)" begin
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
