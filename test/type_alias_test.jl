using Test
using Lia

# (setq V (julia-type spec)) makes (V ...) compile to a call of the type itself, so
# `(V Base:undef n)` is a typed vector without a `declare` (lead-margaret-5v1).
@testset "type aliases from julia-type" begin
    env() = (e = Lia.new_env(); Lia.eval_string("(defstruct pf (x :type Float64) (y :type Float64))", e); e)
    code(e, s) = string(Lia.compile_form(Lia.read_string(s), e))
    allocs(f, n) = (f(10); Base.gc_alloc_count(@timed(f(n)).gcstats))

    @testset "setq" begin
        e = env()
        Lia.eval_string("(setq VPf (julia-type (vector pf)))", e)
        @test code(e, "(VPf Base:undef 3)") == "Vector{Pf}(Base.undef, 3)"
    end

    @testset "defparameter" begin
        e = env()
        Lia.eval_string("(defparameter VPf (julia-type (vector pf)))", e)
        @test code(e, "(VPf Base:undef 3)") == "Vector{Pf}(Base.undef, 3)"
    end

    @testset "no declare needed to avoid an allocation per element" begin
        e = env()
        Lia.eval_string("(setq VPf (julia-type (vector pf)))", e)
        Lia.eval_string("""(defun build (n::Int)
                              (let ((v (VPf Base:undef n)))
                                (dotimes (i n) (setf (aref v (+ i 1)) (make-pf :x (Float64 i) :y 2.0)))
                                v))""", e)
        build = getfield(e.mod, :build)
        v = Base.invokelatest(build, 5)
        @test v isa Vector && eltype(v) !== Any
        @test allocs(n -> Base.invokelatest(build, n), 100_000) < 100
    end

    @testset "the alias is forgotten" begin
        e = env()
        Lia.eval_string("(setq VPf (julia-type (vector pf)))", e)
        Lia.eval_string("(setq VPf 5)", e)
        @test code(e, "(VPf 1)") == "VPf(1)"
    end

    @testset "a local of the same name wins" begin
        e = env()
        Lia.eval_string("(setq VPf (julia-type (vector pf)))", e)
        @test occursin("VPf(1)", code(e, "(fn [VPf] (VPf 1))"))
    end

    @testset "per module" begin
        e1, e2 = env(), env()
        Lia.eval_string("(setq VPf (julia-type (vector pf)))", e1)
        @test code(e2, "(VPf 1)") == "VPf(1)"
    end

    @testset "other values assigned to a name" begin
        e = env()
        Lia.eval_string("(setq n 3)", e)
        @test code(e, "(n 1)") == "n(1)"
        @test Lia.eval_string("(julia-type (vector pf))", e) == Vector{getfield(e.mod, :Pf)}
    end
end
