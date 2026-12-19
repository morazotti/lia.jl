using Test
using Lia

function _repl_run(input; env=new_env())
    out = IOBuffer()
    Lia.repl(IOBuffer(input), out; prompt=false, env)
    String(take!(out))
end

@testset "REPL (simple loop)" begin
    @test _repl_run("(+ 1 2)\n") == "3\n"
    @test _repl_run("(+ 1\n 2)\n") == "3\n"                  # multi-line input
    @test _repl_run("(defun f (x) (* x 2))\n(f 21)\n") |> endswith("42\n")
    @test _repl_run("1\n2\n:quit\n3\n") == "1\n2\n"
    @test _repl_run("1\n(exit)\n3\n") == "1\n"
    @test _repl_run("\n\n  \n7\n") == "7\n"
    @test _repl_run("(+ 1 2)") == "3\n"                       # no trailing newline
    @test _repl_run("1 2 3\n") == "1\n2\n3\n"                # several forms on a line
    @test _repl_run("(let ((α 2)) (* α 3))\n") == "6\n"

    # *1 *2 *3 e *e
    @test _repl_run("10\n20\n30\n(list-ish)\n(+ *1 *2 *3)\n") |> endswith("60\n")
    env = new_env()
    out = _repl_run("(+ 1 2)\n(* *1 10)\n", env=env)
    @test out == "3\n30\n"

    # errors do not end the loop and do not change *1
    out = _repl_run("5\n(foo-indefinida)\n*1\n(defun)\n*e\n")
    @test occursin("Error", out)
    @test occursin("5\n", out)
    @test occursin("CompileError", out)                       # *e holds the CompileError
    out = _repl_run("1\n(+ 1 2))\n9\n")                       # read error, and it carries on
    @test occursin("Read error", out) && endswith(out, "9\n")

    # state persists between inputs (macro, defvar) — World Age
    @test _repl_run("(defmacro m (x) `(+ ~x 1))\n(m 4)\n") |> endswith("5\n")
    @test endswith(_repl_run("(defvar z 3)\n(setf z 4)\nz\n"), "4\n")

    # prompt
    out = IOBuffer()
    Lia.repl(IOBuffer("(+ 1\n2)\n"), out; env=new_env())
    @test String(take!(out)) == "λia> " * "   ...> " * "3\nλia> \n"
end

@testset "REPL: Tab LaTeX (latex_completions)" begin
    @test Lia.latex_completions("\\alpha") == (["α"], "\\alpha")
    @test Lia.latex_completions("(let ((\\beta") == (["β"], "\\beta")
    @test Lia.latex_completions("(* 2 \\pi") == (["π"], "\\pi")
    @test Lia.latex_completions("\\sum") == (["∑"], "\\sum")
    @test Lia.latex_completions("\\:smile:")[1] == ["😄"]
    # prefix: lists the names
    c, tok = Lia.latex_completions("\\alph")
    @test tok == "\\alph" && "\\alpha" in c && issorted(c)
    @test all(startswith("\\alph"), c)
    # no backslash, unknown name or outside the token
    @test Lia.latex_completions("alpha") == (String[], "")
    @test Lia.latex_completions("") == (String[], "")
    @test Lia.latex_completions("\\alpha ") == (String[], "")
    @test Lia.latex_completions("\\zzzzzz")[1] == String[]
    @test Lia.latex_completions("\"\\alpha")[1] == ["α"]      # inside a string too
    @test Lia.latex_completions("a\\alpha\\beta") == (["β"], "\\beta")
end

@testset "command line (bin/lia)" begin
    bin = abspath(joinpath(@__DIR__, "..", "bin", "lia"))
    # returns (code, stdout, stderr)
    function cap(args...)
        out = IOBuffer(); err = IOBuffer()
        p = run(pipeline(ignorestatus(`$bin $args`); stdin=devnull, stdout=out, stderr=err))
        (p.exitcode, String(take!(out)), String(take!(err)))
    end
    mktempdir() do d
        p = joinpath(d, "a.lisp"); write(p, "(defvar x 5)\n(println (* x 2))\n")
        @test cap(p)[1:2] == (0, "10\n")
        @test cap("-e", "(+ 1 2) (* 2 3)")[1:2] == (0, "3\n6\n")
        rc, _, err = cap("-e", "(foo-indefinida)")
        @test rc == 1 && occursin("Error", err)
        @test cap("-e")[1] == 2
        rc, _, err = cap("--nada")
        @test rc == 2 && occursin("usage:", err)
        rc, out, _ = cap("-h")
        @test rc == 0 && occursin("file.lia", out)
        rc, _, err = cap(joinpath(d, "nao.lisp"))
        @test rc == 1 && occursin("not found", err)
        bad = joinpath(d, "b.lisp"); write(bad, "(foo-indefinida)\n")
        rc, _, err = cap(bad)
        @test rc == 1 && occursin("b.lisp:1:", err)
        # -i: runs the file and opens the REPL (empty stdin -> exits)
        @test cap("-i", p)[1:2] == (0, "10\nλia> \n")
    end
end
