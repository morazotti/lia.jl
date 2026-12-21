using Lia, Test

# Symbolics is installed in the user's environment by the first (require 'symbolic), which
# needs the network: without it in the environment the test is skipped.
Lia.user_env_dir()
if Base.find_package("Symbolics") === nothing
    @info "symbolic_test.jl skipped: Symbolics is not in the user's environment"
else
    @testset "symbolic (lib/symbolic.lia)" begin
        env = Lia.new_env()
        Lia.eval_string("(require 'symbolic)", env)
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
