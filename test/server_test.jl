using Test
using Lia
using Sockets

const _J = Lia.json_parse

# sends `msgs`, reads messages until a "done" status for each id in `ids`
function _srv_call(sock, msg, ids=[msg["id"]])
    write(sock, Lia.json_string(msg), '\n')
    out = Dict{String,Any}[]
    pending = Set(ids)
    while !isempty(pending)
        m = _J(readline(sock))
        push!(out, m)
        haskey(m, "status") && "done" in m["status"] && delete!(pending, m["id"])
    end
    out
end

@testset "server: JSON" begin
    @test _J("{\"a\":[1,2.5,true,null,\"x\\n\\u00e9\\ud83d\\ude00\"]}") == Dict("a" => Any[1, 2.5, true, nothing, "x\né😀"])
    @test Lia.json_string(Dict("k" => "a\"b\n\x01")) == "{\"k\":\"a\\\"b\\n\\u0001\"}"
    @test _J(Lia.json_string("λ→ \\ \t")) == "λ→ \\ \t"
    @test_throws ArgumentError _J("{\"a\":")
    @test_throws ArgumentError _J("[1] x")
end

@testset "server: ops" begin
    srv = Lia.start_server(0)
    sock = connect(Sockets.localhost, srv.port)
    try
        r = _srv_call(sock, Dict("id" => "1", "op" => "describe"))
        @test r[1]["protocol"] == 1 && haskey(r[1]["ops"], "eval") && haskey(r[1]["ops"], "interrupt")

        # value, stdout and error come separately
        r = _srv_call(sock, Dict("id" => "2", "op" => "eval", "code" => "(println \"oi\") (+ 1 2) (defun f (x) (* x 2)) (f 21)"))
        @test [m["value"] for m in r if haskey(m, "value")][[2, 4]] == ["3", "42"]
        @test join(m["out"] for m in r if haskey(m, "out")) == "oi\n"
        @test r[end]["status"] == ["done"]

        # error with line/column, from the position given; the server goes on, session state is kept
        r = _srv_call(sock, Dict("id" => "3", "op" => "eval", "code" => "1\n\n  (foo-indefinida)\n5",
                                 "file" => "a.lisp", "line" => 10, "column" => 1))
        e = only(m for m in r if haskey(m, "ex"))
        @test occursin("Error", e["ex"]) && e["line"] == 12 && e["column"] == 3 && e["file"] == "a.lisp"
        @test r[end]["status"] == ["done", "error"]
        r = _srv_call(sock, Dict("id" => "4", "op" => "eval", "code" => "(f 4) *1 *e"))
        @test [m["value"] for m in r if haskey(m, "value")][1:2] == ["8", "8"]

        # read error, and malformed messages
        r = _srv_call(sock, Dict("id" => "5", "op" => "eval", "code" => "(+ 1"))
        @test any(haskey(m, "ex") && m["line"] == 1 for m in r)
        write(sock, "not json\n")
        @test haskey(_J(readline(sock)), "err")
        r = _srv_call(sock, Dict("id" => "6", "op" => "nope"))
        @test r[1]["status"] == ["done", "error"]
        r = _srv_call(sock, Dict("id" => "7", "op" => "eval", "code" => "(+ 1 1)"))
        @test r[1]["value"] == "2"

        # sessions are separate
        r = _srv_call(sock, Dict("id" => "8", "op" => "clone"))
        s2 = r[1]["new-session"]
        r = _srv_call(sock, Dict("id" => "9", "op" => "eval", "session" => s2, "code" => "(f 1)"))
        @test any(haskey(m, "ex") for m in r)

        # interrupt cancels a long eval
        write(sock, Lia.json_string(Dict("id" => "10", "op" => "eval", "code" => "(sleep 30)")), '\n')
        sleep(0.5)
        r = _srv_call(sock, Dict("id" => "11", "op" => "interrupt", "interrupt-id" => "10"), ["11", "10"])
        @test any(m["id"] == "10" && m["status"] == ["done", "interrupted"] for m in r)
        r = _srv_call(sock, Dict("id" => "12", "op" => "eval", "code" => "(+ 2 2)"))
        @test r[1]["value"] == "4"

        r = _srv_call(sock, Dict("id" => "13", "op" => "close"))
        @test eof(sock)
    finally
        close(sock)
        Lia.close_server(srv)
    end
end

@testset "server: robustness" begin
    srv = Lia.start_server(0)
    c1 = connect(Sockets.localhost, srv.port)
    c2 = connect(Sockets.localhost, srv.port)
    try
        # unicode in code, values and stdout
        r = _srv_call(c1, Dict("id" => "u1", "op" => "eval", "code" => "(println \"λ→😀\") \"é\""))
        @test join(m["out"] for m in r if haskey(m, "out")) == "λ→😀\n"
        @test [m["value"] for m in r if haskey(m, "value")][end] == "\"é\""

        # large output arrives whole, and the value stays separate
        r = _srv_call(c1, Dict("id" => "l1", "op" => "eval",
                               "code" => "(dotimes (i 20000) (println \"linha longa de saida \" i)) 7"))
        out = join(m["out"] for m in r if haskey(m, "out"))
        @test count(==('\n'), out) == 20000 && endswith(out, "linha longa de saida 19999\n")
        @test [m["value"] for m in r if haskey(m, "value")][end] == "7"

        # a large code payload
        big = "(+ " * join(fill("1", 5000), " ") * ")"
        r = _srv_call(c1, Dict("id" => "l2", "op" => "eval", "code" => big))
        @test r[1]["value"] == "5000"

        # two connections evaluating at once: each gets only its own messages
        write(c1, Lia.json_string(Dict("id" => "a", "op" => "eval", "code" => "(sleep 0.3) (println \"A\") 1")), '\n')
        write(c2, Lia.json_string(Dict("id" => "b", "op" => "eval", "code" => "(sleep 0.3) (println \"B\") 2")), '\n')
        ra, rb = Dict{String,Any}[], Dict{String,Any}[]
        for (sock, acc) in ((c1, ra), (c2, rb))
            while true
                m = _J(readline(sock)); push!(acc, m)
                haskey(m, "status") && break
            end
        end
        @test all(m["id"] == "a" for m in ra) && all(m["id"] == "b" for m in rb)
        @test join(m["out"] for m in ra if haskey(m, "out")) == "A\n"
        @test join(m["out"] for m in rb if haskey(m, "out")) == "B\n"
        @test [m["value"] for m in ra if haskey(m, "value")][end] == "1"
        @test [m["value"] for m in rb if haskey(m, "value")][end] == "2"

        # connections do not share the default session
        _srv_call(c1, Dict("id" => "d1", "op" => "eval", "code" => "(defvar only-c1 5)"))
        r = _srv_call(c2, Dict("id" => "d2", "op" => "eval", "code" => "only-c1"))
        @test any(haskey(m, "ex") for m in r)

        # stderr goes to "err"; a Julia error inside the code is reported, not fatal
        r = _srv_call(c1, Dict("id" => "e1", "op" => "eval", "code" => "(error \"boom\")"))
        @test r[end]["status"] == ["done", "error"] && any(haskey(m, "ex") && occursin("boom", m["ex"]) for m in r)
        r = _srv_call(c1, Dict("id" => "e2", "op" => "eval", "code" => "(+ 1 1)"))
        @test r[1]["value"] == "2"

        # unknown session, missing code, missing op, non-object JSON
        r = _srv_call(c1, Dict("id" => "x1", "op" => "eval", "session" => "nope", "code" => "1"))
        @test r[1]["status"] == ["done", "error"]
        r = _srv_call(c1, Dict("id" => "x2", "op" => "eval"))
        @test r[1]["status"] == ["done", "error"]
        r = _srv_call(c1, Dict("id" => "x3"))
        @test r[1]["status"] == ["done", "error"]
        write(c1, "[1,2]\n")
        @test haskey(_J(readline(c1)), "err")

        # interrupt with nothing running
        r = _srv_call(c1, Dict("id" => "i1", "op" => "interrupt", "interrupt-id" => "zzz"))
        @test r[1]["status"] == ["done", "session-idle"]

        # a client that drops mid-eval does not stop the server
        write(c2, Lia.json_string(Dict("id" => "k", "op" => "eval", "code" => "(sleep 30)")), '\n')
        sleep(0.3); close(c2)
        sleep(0.3)
        r = _srv_call(c1, Dict("id" => "k2", "op" => "eval", "code" => "(+ 3 3)"))
        @test r[1]["value"] == "6"
        c3 = connect(Sockets.localhost, srv.port)
        r = _srv_call(c3, Dict("id" => "k3", "op" => "eval", "code" => "(+ 4 4)"))
        @test r[1]["value"] == "8"
        close(c3)
    finally
        close(c1); isopen(c2) && close(c2)
        Lia.close_server(srv)
    end
end

@testset "server: lia --server (CLI)" begin
    root = dirname(@__DIR__)
    mktempdir() do dir
        pf = joinpath(dir, "port")
        cmd = `$(joinpath(root, "bin", "lia")) --server 0 --port-file $pf`
        proc = open(pipeline(cmd; stderr=devnull), "r")
        try
            banner = readline(proc)
            @test occursin(r"^lia server listening on 127\.0\.0\.1:\d+$", banner)
            port = parse(Int, match(r":(\d+)$", banner).captures[1])
            @test parse(Int, strip(read(pf, String))) == port
            sock = connect(Sockets.localhost, port)
            r = _srv_call(sock, Dict("id" => "1", "op" => "eval", "code" => "(* 6 7)"))
            @test r[1]["value"] == "42"
            close(sock)
            sleep(1)   # a SIGINT that lands while the first connection is still being compiled is lost (Julia)
        finally
            kill(proc, Base.SIGINT)
            # do not hang the suite if it is lost anyway
            timedwait(() -> !process_running(proc), 10.0) === :ok || kill(proc, Base.SIGKILL)
            wait(proc)
        end
        @test !isfile(pf)
    end
end

@testset "server: introspection ops" begin
    srv = Lia.start_server(0)
    sock = connect(Sockets.localhost, srv.port)
    file = tempname() * ".lia"
    write(file, "(defun foo (x)\n  \"doubles\" (* 2 x))\n\n(defmacro my-inc (v) (list '+ v 1))\n(defvar *k* 1 \"a var\")\n")
    try
        r = _srv_call(sock, Dict("id" => "1", "op" => "load-file", "path" => file))
        @test r[end]["status"] == ["done"]
        r = _srv_call(sock, Dict("id" => "1b", "op" => "load-file", "path" => "/nonexistent.lia"))
        @test r[end]["status"] == ["done", "error"]
        write(file, "(+ 1 2)\n  (foo-indefinida)\n")
        r = _srv_call(sock, Dict("id" => "1c", "op" => "load-file", "path" => file))
        e = only(m for m in r if haskey(m, "ex"))
        @test e["line"] == 2 && e["column"] == 3 && r[end]["status"] == ["done", "error"]

        r = _srv_call(sock, Dict("id" => "2", "op" => "eval", "code" => "(defun bar (a b) \"adds\" (+ a b))",
                                 "file" => "x.lia", "line" => 5, "column" => 3))
        # complete: user names, Julia functions, LaTeX
        comp(p) = _srv_call(sock, Dict("id" => "c", "op" => "complete", "prefix" => p))[1]["completions"]
        @test "sqrt" in [c["candidate"] for c in comp("sqr")]
        @test "bar" in [c["candidate"] for c in comp("ba")]
        @test "my-inc" in [c["candidate"] for c in comp("my-")]
        @test "my-inc" in [c["candidate"] for c in comp("my_")]
        @test "unsafe-load" in [c["candidate"] for c in comp("unsafe-")] && !("unsafe_load" in [c["candidate"] for c in comp("unsafe")])
        @test "defun" in [c["candidate"] for c in comp("defu")]
        a = comp("\\alp")
        @test a[1]["candidate"] == "\\alpha" && a[1]["symbol"] == "α" && a[1]["type"] == "latex"
        @test comp("\\alpha")[1]["symbol"] == "α"

        # doc / arglist
        d = _srv_call(sock, Dict("id" => "d", "op" => "doc", "symbol" => "foo"))[1]
        @test d["found"] && d["doc"] == "doubles" && d["arglist"] == ["(x)"] && d["kind"] == "function"
        d = _srv_call(sock, Dict("id" => "d", "op" => "doc", "symbol" => "bar"))[1]
        @test d["doc"] == "adds" && d["arglist"] == ["(a b)"]
        d = _srv_call(sock, Dict("id" => "d", "op" => "doc", "symbol" => "sqrt"))[1]
        @test d["found"] && occursin("sqrt", d["doc"]) && !isempty(d["arglist"])
        @test !_srv_call(sock, Dict("id" => "d", "op" => "doc", "symbol" => "nao-existe"))[1]["found"]

        # macroexpand
        r = _srv_call(sock, Dict("id" => "m", "op" => "eval", "code" => "(defmacro twice (x) (list 'progn x x)) (defmacro twice2 (x) (list 'twice x))"))
        @test _srv_call(sock, Dict("id" => "m1", "op" => "macroexpand-1", "code" => "(twice2 (f))"))[1]["expansion"] == "(twice (f))"
        @test _srv_call(sock, Dict("id" => "m2", "op" => "macroexpand", "code" => "(twice2 (f))"))[1]["expansion"] == "(progn (f) (f))"
        @test _srv_call(sock, Dict("id" => "m3", "op" => "macroexpand", "code" => "(+ 1 2)"))[1]["expansion"] == "(+ 1 2)"
        @test _srv_call(sock, Dict("id" => "m4", "op" => "macroexpand", "code" => "(+ 1"))[1]["status"] == ["done", "error"]

        # find-definition
        fd(n) = _srv_call(sock, Dict("id" => "f", "op" => "find-definition", "symbol" => n))[1]["definitions"]
        x = only(fd("bar"))
        @test x["file"] == "x.lia" && x["line"] == 5 && x["column"] == 3 && x["kind"] == "defun"
        @test fd("sqrt")[1]["kind"] == "julia-method" && fd("sqrt")[1]["line"] > 0
        @test isempty(fd("nao-existe"))

        # missing arguments
        @test _srv_call(sock, Dict("id" => "e", "op" => "complete"))[1]["status"] == ["done", "error"]
        @test _srv_call(sock, Dict("id" => "e", "op" => "doc"))[1]["status"] == ["done", "error"]
    finally
        close(sock); Lia.close_server(srv); rm(file; force=true)
    end
end

@testset "server: introspection edge cases" begin
    srv = Lia.start_server(0)
    sock = connect(Sockets.localhost, srv.port)
    call(op; kw...) = _srv_call(sock, Dict{String,Any}("id" => "q", "op" => op, (String(k) => v for (k, v) in kw)...))
    file = tempname() * ".lia"
    try
        # forms evaluated without "file" are not registered
        call("eval"; code="(defun nofile (x) x)")
        @test isempty(call("find-definition"; symbol="nofile")[1]["definitions"])
        # ... but they are still completable and documented
        @test "nofile" in [c["candidate"] for c in call("complete"; prefix="nofi")[1]["completions"]]
        @test call("doc"; symbol="nofile")[1]["found"]

        # several defmethods of one generic: one entry per method, each with its own line
        call("eval"; code="(defgeneric area (s))", file="g.lia", line=1, column=1)
        call("eval"; code="(defmethod area ((s Int)) s)", file="g.lia", line=2, column=1)
        call("eval"; code="(defmethod area ((s String)) 0)", file="g.lia", line=3, column=1)
        defs = call("find-definition"; symbol="area")[1]["definitions"]
        @test length(defs) >= 3
        @test Set(d["line"] for d in defs) ⊇ Set([1, 2, 3])
        @test all(d["file"] == "g.lia" for d in defs)

        # redefinition does not leave the stale location as the only one
        call("eval"; code="(defun redef () 1)", file="r.lia", line=1, column=1)
        call("eval"; code="(defun redef () 2)", file="r.lia", line=9, column=1)
        @test 9 in [d["line"] for d in call("find-definition"; symbol="redef")[1]["definitions"]]

        # defstruct / defvar / defparameter / defmacro are registered via load-file
        write(file, "(defstruct pt x y)\n(defvar *v1* 1)\n(defparameter *p1* 2)\n(defmacro mm (a) a)\n")
        call("load-file"; path=file)
        for (n, k, l) in (("pt", "defstruct", 1), ("*v1*", "defvar", 2), ("*p1*", "defparameter", 3), ("mm", "defmacro", 4))
            ds = call("find-definition"; symbol=n)[1]["definitions"]
            @test any(d -> d["kind"] == k && d["line"] == l && d["file"] == file, ds)
        end

        # macroexpand with locals shadowing a macro name, and nested forms
        call("eval"; code="(defmacro twice (x) (list 'progn x x))")
        ex = call("macroexpand"; code="(let ((twice 1)) twice)")[1]
        @test ex["status"] == ["done"] || ex["status"] == ["done", "error"]  # must answer, not hang/crash
        @test call("macroexpand"; code="(twice (twice (f)))")[1]["expansion"] == "(progn (progn (f) (f)) (progn (f) (f)))" ||
              call("macroexpand"; code="(twice (twice (f)))")[1]["expansion"] == "(progn (twice (f)) (twice (f)))"
        @test call("macroexpand"; code="")[1]["status"] ⊇ ["done"]
        @test call("macroexpand"; code="symbol")[1]["expansion"] == "symbol"
        @test call("macroexpand"; code="42")[1]["expansion"] == "42"

        # completion limit and empty / odd prefixes
        @test length(call("complete"; prefix="s", limit=5)[1]["completions"]) <= 5
        @test length(call("complete"; prefix="", limit=7)[1]["completions"]) <= 7
        @test isempty(call("complete"; prefix="zzzzqqqq-nada")[1]["completions"])
        big = call("complete"; prefix="")[1]["completions"]
        @test length(big) <= 1000
        @test call("complete"; prefix="\\alpha", limit=1)[1]["completions"][1]["symbol"] == "α"
        @test isempty(call("complete"; prefix="\\zzzznotlatex")[1]["completions"])

        # the server survives all of the above
        @test call("eval"; code="(+ 1 2)")[1]["value"] == "3"
    finally
        close(sock); Lia.close_server(srv); rm(file; force=true)
    end
end

@testset "server: namespaces per session" begin
    srv = Lia.start_server(0)
    s1 = connect(Sockets.localhost, srv.port)
    s2 = connect(Sockets.localhost, srv.port)
    try
        val(r) = [m["value"] for m in r if haskey(m, "value")]
        # (ns ...) moves the session; the next eval message goes on in that namespace
        r = _srv_call(s1, Dict("id" => "1", "op" => "eval", "code" => "(ns srv-a) (def v 11)"))
        @test val(r) == ["srv-a", "v"]
        @test val(_srv_call(s1, Dict("id" => "2", "op" => "eval", "code" => "v"))) == ["11"]
        # another session still starts in `user`, and sees the namespace qualified
        @test val(_srv_call(s2, Dict("id" => "3", "op" => "eval", "code" => "srv-a/v"))) == ["11"]
        r = _srv_call(s2, Dict("id" => "4", "op" => "eval", "code" => "v"))
        @test any(haskey(m, "ex") for m in r)
        # (in-ns) goes back
        @test val(_srv_call(s1, Dict("id" => "5", "op" => "eval", "code" => "(in-ns 'user) (def v 1) v"))) == ["user", "v", "1"]
    finally
        close(s1); close(s2); Lia.close_server(srv)
    end
end

@testset "server: protocol edge cases" begin
    srv = Lia.start_server(0)
    sock = connect(Sockets.localhost, srv.port)
    call(op; kw...) = _srv_call(sock, Dict{String,Any}("id" => "p", "op" => op, (String(k) => v for (k, v) in kw)...))
    val(r) = [m["value"] for m in r if haskey(m, "value")]
    try
        # missing required arguments of every introspection op
        for (op, kw) in (("load-file", ()), ("find-definition", ()), ("macroexpand", ()), ("macroexpand-1", ()),
                         ("interrupt", ()), ("complete", (:prefix => 3,)), ("doc", (:symbol => 1,)))
            r = call(op; kw...)
            @test r[end]["status"] ⊇ ["done"]
            op == "interrupt" || @test r[end]["status"] == ["done", "error"]
        end
        # blank lines are ignored; non-string id / op do not kill the connection
        write(sock, "\n   \n")
        write(sock, "{\"id\":5,\"op\":7}\n")
        m = _J(readline(sock))
        @test m["status"] ⊇ ["done"]
        write(sock, "{\"id\":\"trunc\",\"op\":\"eval\",\"code\":\"(+ 1\n")   # truncated JSON line
        @test haskey(_J(readline(sock)), "err")
        @test val(call("eval"; code="(+ 20 22)")) == ["42"]

        # sessions of one connection: independent state, listed ids, close one and the others live on
        s2 = call("clone")[1]["new-session"]
        s3 = call("clone")[1]["new-session"]
        @test s2 != s3
        call("eval"; code="(defvar only-s2 2)", session=s2)
        @test any(haskey(m, "ex") for m in call("eval"; code="only-s2", session=s3))
        @test val(call("eval"; code="only-s2", session=s2)) == ["2"]
        @test call("close"; session=s2)[end]["status"] == ["done"]
        @test call("eval"; code="only-s2", session=s2)[1]["status"] == ["done", "error"]
        @test call("close"; session=s2)[1]["status"] == ["done", "error"]   # already closed
        @test val(call("eval"; code="1", session=s3)) == ["1"]
        # introspection ops honour the session, and reject an unknown one
        @test call("complete"; prefix="x", session="nope")[1]["status"] == ["done", "error"]
        call("eval"; code="(defun only-s3 () 1)", session=s3)
        @test "only-s3" in [c["candidate"] for c in call("complete"; prefix="only-s", session=s3)[1]["completions"]]
        @test !("only-s3" in [c["candidate"] for c in call("complete"; prefix="only-s")[1]["completions"]])

        # evals in two sessions of one connection run concurrently; ids keep the messages apart
        write(sock, Lia.json_string(Dict("id" => "A", "op" => "eval", "session" => s3, "code" => "(sleep 0.4) 1")), '\n')
        write(sock, Lia.json_string(Dict("id" => "B", "op" => "eval", "code" => "2")), '\n')
        r = Dict{String,Any}[]
        pending = Set(["A", "B"])
        while !isempty(pending)
            m = _J(readline(sock)); push!(r, m)
            haskey(m, "status") && delete!(pending, m["id"])
        end
        @test [m["value"] for m in r if get(m, "id", "") == "A" && haskey(m, "value")][end] == "1"
        @test [m["value"] for m in r if get(m, "id", "") == "B" && haskey(m, "value")] == ["2"]
        # (evals are serialised server-wide by EVAL_LOCK, since stdout capture is global: B finishes after A)

        # interrupt only reaches the session it names
        write(sock, Lia.json_string(Dict("id" => "L", "op" => "eval", "session" => s3, "code" => "(sleep 30)")), '\n')
        sleep(0.4)
        r = call("interrupt"; var"interrupt-id"="L")   # wrong session (default): nothing running there
        @test r[1]["status"] == ["done", "session-idle"]
        r = _srv_call(sock, Dict("id" => "I", "op" => "interrupt", "session" => s3, "interrupt-id" => "L"), ["I", "L"])
        @test any(m["id"] == "L" && m["status"] == ["done", "interrupted"] for m in r)
        @test val(call("eval"; code="(+ 1 1)", session=s3)) == ["2"]

        # the server is still healthy
        @test val(call("eval"; code="(+ 5 5)")) == ["10"]
    finally
        close(sock); Lia.close_server(srv)
    end
end
