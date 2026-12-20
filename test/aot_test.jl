using Test
using Lia

# Includes `jl` in a fresh module and returns what was printed.
function run_compiled(jl)
    mktemp() do p, io
        redirect_stdout(io) do
            Base.include(Module(), jl)
        end
        flush(io)
        read(p, String)
    end
end

@testset "AOT: lia compile" begin
    dir = joinpath(@__DIR__, "programs")
    for f in sort(filter(endswith(".lisp"), readdir(dir)))
        name = splitext(f)[1]
        @testset "$name" begin
            mktempdir() do tmp
                res = compile_lisp(joinpath(dir, f); out=joinpath(tmp, name * ".jl"))
                @test run_compiled(res.out) == read(joinpath(dir, name * ".out"), String)
            end
        end
    end

    @testset "(load) becomes include; macros work across files; only recompiles what changed" begin
        mktempdir() do tmp
            src = joinpath(tmp, "src"); mkpath(joinpath(src, "sub"))
            write(joinpath(src, "sub", "util.lisp"), "(defmacro dobra (x) `(* 2 ~x))\n(defun inc (x) (+ x 1))\n")
            write(joinpath(src, "main.lisp"), "(load \"sub/util\")\n(format t \"~a~%\" (inc (dobra 20)))\n")
            out = joinpath(tmp, "out", "main.jl")
            res = compile_lisp(joinpath(src, "main.lisp"); out)
            @test sort(basename.(res.written)) == ["main.jl", "util.jl"]
            @test isfile(joinpath(tmp, "out", "sub", "util.jl"))
            @test run_compiled(out) == "41\n"
            @test !occursin("read_form", read(out, String))
            # nothing changed: up to date
            res = compile_lisp(joinpath(src, "main.lisp"); out)
            @test isempty(res.written)
            # only main changes: util is not rewritten
            sleep(0.01)
            write(joinpath(src, "main.lisp"), "(load \"sub/util\")\n(format t \"~a~%\" (inc (dobra 1)))\n")
            res = compile_lisp(joinpath(src, "main.lisp"); out)
            @test basename.(res.written) == ["main.jl"]
            @test run_compiled(out) == "3\n"
            # the dependency changes: both change
            write(joinpath(src, "sub", "util.lisp"), "(defmacro dobra (x) `(* 3 ~x))\n(defun inc (x) (+ x 1))\n")
            res = compile_lisp(joinpath(src, "main.lisp"); out)
            @test run_compiled(out) == "4\n"
        end
    end

    @testset "errors" begin
        mktempdir() do tmp
            write(joinpath(tmp, "a.lisp"), "(load \"b\")")
            write(joinpath(tmp, "b.lisp"), "(load \"a\")")
            @test_throws Lia.FileError compile_lisp(joinpath(tmp, "a.lisp"))
            write(joinpath(tmp, "c.lisp"), "(load \"nonexistent\")")
            @test_throws Lia.FileError compile_lisp(joinpath(tmp, "c.lisp"))
            @test_throws CompileError compile_lisp(joinpath(tmp, "nada.lisp"))
            @test Lia.compile_main(String[]) == 2
            @test Lia.compile_main([joinpath(tmp, "c.lisp")]) == 1
        end
    end
end
