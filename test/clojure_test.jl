using Lia

@testset "Clojure syntax" begin
    CE = Lia.CompileError
    ev(src, env=Lia.new_env()) = Lia.eval_string(src, env)

    @testset "defn, fn, def" begin
        env = Lia.new_env()
        ev("(defn dobro [x] (* 2 x))", env)
        @test ev("(dobro 4)", env) == 8
        ev("(defn soma \"adds\" [a b] (+ a b))", env)
        @test ev("(soma 1 2)", env) == 3
        ev("(defn f ([x] (f x 10)) ([x y] (+ x y)))", env)
        @test ev("(f 1)", env) == 11 && ev("(f 1 2)", env) == 3
        ev("(defn g [a & r] (+ a (length r)))", env)
        @test ev("(g 1 2 3 4)", env) == 4
        @test ev("((fn [x] (+ x 1)) 1)") == 2
        @test ev("((fn fact [n] (if (<= n 1) 1 (* n (fact (- n 1))))) 5)") == 120
        ev("(def pi2 6.28)", env)
        @test ev("pi2", env) == 6.28
        ev("(def n \"counter\" 3)", env)
        @test ev("n", env) == 3
        ev("(defn- hidden [] 1)", env)
        @test ev("(hidden)", env) == 1
        @test_throws CE ev("(defn)")
        @test_throws CE ev("(defn f x x)")
    end

    @testset "type hints: ^T" begin
        env = Lia.new_env()
        # a hint before the parameter vector types the result
        ev("(defn half ^double-float [n] (/ n 2.0))", env)
        @test ev("(half 3)", env) === 1.5
        ev("(defn bad ^double-float [n] n)", env)
        @test_throws TypeError ev("(bad 1)", env)
        # a hint on the name, on a parameter, and on both
        ev("(defn ^double-float half2 [n] (/ n 2.0))", env)
        @test ev("(half2 3)", env) === 1.5
        ev("(defn inc2 [^fixnum n] (+ n 2))", env)
        @test ev("(inc2 1)", env) == 3
        @test_throws MethodError ev("(inc2 1.5)", env)
        ev("(defn add ^fixnum [^fixnum a ^fixnum b] (+ a b))", env)
        @test ev("(add 1 2)", env) === 3
        @test_throws MethodError ev("(add 1 2.0)", env)
        # with a docstring, with several arities (one hint per clause), with recur
        ev("(defn d \"doc\" ^fixnum [x] (+ x 1))", env)
        @test ev("(d 1)", env) === 2
        ev("(defn ar ([x] (ar x 10)) (^fixnum [x y] (+ x y)))", env)
        @test ev("(ar 1)", env) == 11
        ev("(defn count-down ^fixnum [^fixnum n] (if (zero? n) 0 (recur (dec n))))", env)
        @test ev("(count-down 5)", env) === 0
        # fn takes hints on parameters and a result hint; the power operator is still ^
        @test ev("((fn [^fixnum x] (* x 2)) 4)", env) == 8
        @test ev("((fn ^fixnum [x] (* x 2)) 4)", env) === 8
        @test_throws TypeError ev("((fn ^fixnum [x] (* x 2.5)) 4)", env)
        @test ev("((fn ^double-float [^fixnum x] (/ x 2.0)) 3)", env) === 1.5
        @test ev("((fn ^fixnum fact [n] (if (<= n 1) 1 (* n (fact (- n 1))))) 5)", env) === 120
        @test ev("((fn fact ^fixnum [n] (if (<= n 1) 1 (* n (fact (- n 1))))) 5)", env) === 120
        @test_throws TypeError ev("((fn ^string fact [n] n) 1)", env)
        @test ev("((fn ^t [x] x) 1)", env) == 1
        @test ev("(^ 2 3)", env) == 8
        # a declaim ftype of the same name keeps its parameter types
        ev("(declaim (ftype (function (fixnum) t) tf))", env)
        ev("(defn tf ^double-float [n] (* 1.0 n))", env)
        @test_throws MethodError ev("(tf 1.5)", env)
        # errors
        @test_throws CE ev("(defn e1 [^fixnum] 1)")
        @test_throws CE ev("(fn ^fixnum)")
    end

    @testset "type hints on let, let* and loop bindings" begin
        env = Lia.new_env()
        # ^T before a name types the local: the init is converted on assignment
        @test ev("(let [^double-float s 0] s)", env) === 0.0
        @test ev("(let* [^double-float s 0 n 2] [s n])", env) == Any[0.0, 2]
        @test ev("(let [^fixnum a 1 ^double-float b 2] [a b])", env) == Any[1, 2.0]
        # an accumulator that starts as an Int stays a Float64 through the loop
        @test ev("(loop [^double-float s 0 i 0] (if (< i 3) (recur (+ s 1) (inc i)) s))", env) === 3.0
        @test ev("(loop [i 0 ^double-float s 0] (if (< i 3) (recur (inc i) (+ s 1)) s))", env) === 3.0
        # the hint only reaches its own binding
        @test ev("(let [^double-float s 0 n 1] (+ n 1))", env) === 2
        # the same names, without a hint, are unchanged
        @test ev("(let [s 0 n 1] (+ s n))", env) === 1
        # a hint inside the body still sees later bindings
        @test ev("(let [^double-float a 1 b (+ a 1)] b)", env) === 2.0
        @test_throws CE ev("(let [^fixnum] 1)")
        @test_throws CE ev("(let [x ^fixnum 1] x)")
        @test_throws CE ev("(loop [^fixnum] 1)")
    end

    @testset "compound type hints: ^(vector double-float)" begin
        env = Lia.new_env()
        ev("(defn len [^(vector double-float) v] (length v))", env)
        @test ev("(len [1.0 2.0])", env) == 2
        @test_throws MethodError ev("(len [1 2])", env)
        ev("(defn maybe ^(or fixnum null) [x] x)", env)
        @test ev("(maybe nil)", env) === nothing
        @test ev("(maybe 3)", env) === 3
        @test_throws TypeError ev("(maybe 1.5)", env)
        ev("(defn ^(or fixnum null) maybe2 [x] x)", env)
        @test ev("(maybe2 3)", env) === 3
        @test ev("((fn ^(vector double-float) [^fixnum n] (zeros n)) 2)", env) == [0.0, 0.0]
        @test ev("(let [^(vector double-float) v [1.0 2.0]] (length v))", env) == 2
        @test ev("(loop [^(vector double-float) v [1.0] i 0] (if (< i 2) (recur (push! v 2.0) (inc i)) (length v)))", env) == 3
        # a bare ^ that is not followed by a list is still the power operator
        @test ev("(let [a 2] (^ a 3))", env) == 8
    end

    @testset "type hints after &optional, &key and &rest" begin
        env = Lia.new_env()
        # ^T before the name, and before the (name default) pair
        ev("(defn o1 [x &optional ^fixnum (y 10)] (+ x y))", env)
        @test ev("(o1 1)", env) === 11
        @test ev("(o1 1 2)", env) === 3
        @test_throws MethodError ev("(o1 1 2.5)", env)
        ev("(defn o2 [x &optional ^fixnum y] (if y (+ x y) x))", env)
        @test ev("(o2 1)", env) === 1
        @test ev("(o2 1 2)", env) === 3
        @test_throws MethodError ev("(o2 1 2.5)", env)
        ev("(defn k1 [x &key ^fixnum (k 5)] (+ x k))", env)
        @test ev("(k1 1)", env) === 6
        @test ev("(k1 1 :k 2)", env) === 3
        @test_throws TypeError ev("(k1 1 :k 2.5)", env)   # Julia: a keyword of the wrong type is a TypeError
        # a compound type, the same in fn and with a result hint
        ev("(defn o3 [x &optional ^(or fixnum null) (y nil)] y)", env)
        @test ev("(o3 1)", env) === nothing
        @test ev("(o3 1 4)", env) === 4
        @test ev("((fn [x &optional ^fixnum (y 1)] (+ x y)) 1)", env) === 2
        ev("(defn o4 ^fixnum [^fixnum x &optional ^fixnum (y 10)] (+ x y))", env)
        @test ev("(o4 1)", env) === 11
        @test_throws TypeError ev("((fn ^fixnum [&optional ^double-float (y 1.5)] y))", env)
        # the same as x::T inside the pair
        ev("(defn o5 [x &optional (y::fixnum 10)] (+ x y))", env)
        @test ev("(o5 1)", env) === ev("(o1 1)", env)
        # &rest takes a hint on its name too: it types each of the extra arguments
        ev("(defn r1 [x & ^fixnum xs] (length xs))", env)
        @test ev("(r1 1 2 3)", env) == 2
        @test_throws MethodError ev("(r1 1 2 3.5)", env)
        # errors: a hint with nothing to type, or on something that is not a name
        @test_throws CE ev("(defn e1 [x &optional ^fixnum] x)")
        @test_throws CE ev("(defn e2 [x &optional ^fixnum 5] x)")
        @test_throws CE ev("(defn e3 [x &optional ^fixnum (1 2)] x)")
    end

    @testset "defun is an alias of defn" begin
        env = Lia.new_env()
        # ^T works with the CL parameter list and with a vector
        ev("(defun u1 (^fixnum x ^double-float y) [x y])", env)
        @test ev("(u1 1 2.0)", env) == Any[1, 2.0]
        @test_throws MethodError ev("(u1 1.5 2.0)", env)
        ev("(defun u2 [^fixnum x] x)", env)
        @test ev("(u2 1)", env) === 1
        @test_throws MethodError ev("(u2 1.5)", env)
        # a result hint, before the list or before the name
        ev("(defun u3 ^double-float (^fixnum n) (/ n 2.0))", env)
        @test ev("(u3 3)", env) === 1.5
        ev("(defun ^fixnum u4 (x) x)", env)
        @test_throws TypeError ev("(u4 1.5)", env)
        # &optional, &key and a docstring
        ev("(defun u5 (x &optional ^fixnum (y 10) &key ^double-float (k 1.5)) [x y k])", env)
        @test ev("(u5 1)", env) == Any[1, 10, 1.5]
        @test_throws MethodError ev("(u5 1 2.5)", env)
        ev("(defun u6 (x) \"doc\" (* x 2))", env)
        @test ev("(u6 4)", env) === 8
        # several arities (one vector per clause, as in defn) and recur
        ev("(defun u7 ([x] (u7 x 10)) ([x y] (+ x y)))", env)
        @test ev("(u7 1)", env) == 11
        ev("(defun u8 (^fixnum n) (if (zero? n) :done (recur (dec n))))", env)
        @test ev("(u8 3)", env) === :done
        # (setf name) and the older forms keep working
        ev("(defvar *cell* 0)", env)
        ev("(defun (setf cell) (v) (setf *cell* v))", env)
        @test ev("(progn (setf (cell) 4) *cell*)", env) == 4
        ev("(defun u9 (x::fixnum) x)", env)
        @test_throws MethodError ev("(u9 1.5)", env)
        ev("(declaim (ftype (function (fixnum) double-float) u10))", env)
        ev("(defun u10 (n) (/ n 2.0))", env)
        @test ev("(u10 3)", env) === 1.5
        @test_throws CE ev("(defun)")
        @test_throws CE ev("(defun 1 (x) x)")
    end

    @testset "the hint and the other forms mean the same" begin
        env = Lia.new_env()
        # parameter: ^T x, x::T, (x T) and (:: x T)
        for (name, params) in [("p1", "[^fixnum x]"), ("p2", "[x::fixnum]"), ("p3", "[(x fixnum)]"), ("p4", "[(:: x fixnum)]")]
            ev("(defn $name $params (* x 2))", env)
            @test ev("($name 4)", env) === 8
            @test_throws MethodError ev("($name 1.5)", env)
        end
        # result: ^R, declaim ftype and the
        ev("(defn r1 ^fixnum [x] x)", env)
        ev("(declaim (ftype (function (t) fixnum) r2))", env)
        ev("(defun r2 (x) x)", env)
        ev("(defn r3 [x] (the fixnum x))", env)
        for r in ("r1", "r2", "r3")
            @test ev("($r 3)", env) === 3
            @test_throws TypeError ev("($r 1.5)", env)
        end
        # local: ^T x and declare
        @test ev("(let [^double-float s 0] s)", env) === ev("(let [s 0] (declare (type double-float s)) s)", env)
        # defmethod: ^T x and the list form
        ev("(defmethod m1 [^string x] :s)", env)
        ev("(defmethod m1 ((x fixnum)) :i)", env)
        ev("(defmethod m2 ((x string)) :s)", env)
        ev("(defmethod m2 [^fixnum x] :i)", env)
        for m in ("m1", "m2")
            @test ev("($m \"a\")", env) == :s
            @test ev("($m 1)", env) == :i
        end
    end

    @testset "let is sequential" begin
        @test ev("(let [a 1 b (+ a 1)] (* a b))") == 2
        @test ev("(let [x 1] (let [x 2 y x] y))") == 2
        @test ev("(let [(x 1) (y 2)] (+ x y))") == 3     # a vector of lists is still the CL let
        @test ev("(let ((x 1) (y 2)) (+ x y))") == 3
    end

    @testset "cond" begin
        @test ev("(cond (< 2 1) :a (> 2 1) :b :else :c)") === :b
        @test ev("(cond false 1 :else 2)") == 2
        @test ev("(cond false 1)") === nothing
        @test ev("(cond)") === nothing
        @test_throws CE ev("(cond 1)")
    end

    @testset "do, when-not, if-not, if-let, when-let" begin
        @test ev("(do 1 2 3)") == 3
        @test ev("(when-not false 1 2)") == 2
        @test ev("(if-not false :a :b)") === :a
        @test ev("(if-not true :a)") === nothing
        @test ev("(if-let [x (get {:a 1} :a)] (+ x 1) :none)") == 2
        @test ev("(if-let [x (get {:a 1} :b)] (+ x 1) :none)") === :none
        @test ev("(when-let [x 5] (+ x 1))") == 6
        @test ev("(when-let [x nil] 1)") === nothing
        @test ev("(do ((i 0 (+ i 1))) ((= i 3) i))") == 3     # the CL iteration is still told apart
    end

    @testset "get; keywords are not functions" begin
        @test ev("(get {:a 1} :a)") == 1
        @test ev("(get {:a 1} :z)") === nothing
        @test ev("(get {:a 1} :z 7)") == 7
        @test ev("(get {:a 1} :z :d)") === :d
        @test ev("(get nil :a)") === nothing
        @test ev("(get [10 20 30] 2)") == 20          # Julia's index, from 1
        @test ev("(get [10 20 30] 9 :no)") === :no
        @test_throws CE ev("(:a {:a 1})")
        @test_throws CE ev("(get {:a 1})")
    end

    @testset "setf and aref mutate in place" begin
        env = Lia.new_env()
        ev("(def v [1 2 3]) (def m {:a 1})", env)
        ev("(setf (aref v 1) 10)", env)
        @test ev("v", env) == [10, 2, 3]
        ev("(setf (get m :b) 2)", env)
        @test ev("m", env) == Dict(:a => 1, :b => 2)
        @test ev("(let [w v] (setf (aref w 2) 20) v)", env) == [10, 20, 3]   # same object
        @test_throws CE ev("(setf (get m) 1)", env)
    end

    @testset "loop / recur" begin
        @test ev("(loop [i 0 acc 1] (if (< i 5) (recur (inc i) (* acc 2)) acc))") == 32
        @test ev("(loop [i 0] i)") == 0
        @test ev("(loop [] 7)") == 7
        @test ev("(loop [i 10 j (* i 2)] (+ i j))") == 30           # sequential bindings
        @test ev("(loop [a 1 b 2 n 0] (if (< n 3) (recur b a (inc n)) [a b]))") == [2, 1]   # parallel rebinding
        env = Lia.new_env()
        ev("(defn fact [n acc] (if (= n 0) acc (recur (- n 1) (* acc n))))", env)
        @test ev("(fact 20 1)", env) == factorial(20)
        ev("(defn count-to [n] (loop [i 0] (if (< i n) (recur (inc i)) i)))", env)
        @test ev("(count-to 1000000)", env) == 1000000          # no stack growth
        # closures capture a fresh binding per iteration
        @test ev("(loop [i 0 fs []] (if (< i 3) (recur (inc i) (conj fs (fn [] i))) (map (fn [f] (f)) fs)))") == [0, 1, 2]
        # recur in fn, one nested inside the other's loop
        @test ev("((fn [n acc] (if (= n 0) acc (recur (dec n) (+ acc n)))) 4 0)") == 10
        @test ev("(loop [i 0 s 0] (if (< i 3) (recur (inc i) (+ s (loop [j 0 u 0] (if (< j 3) (recur (inc j) (+ u j)) u)))) s))") == 9
        @test_throws CE ev("(recur 1)")
        @test_throws CE ev("(loop [i 0] (recur))")
        @test_throws CE ev("(loop [i 0] (fn [] (recur 1)))")
        @test_throws CE ev("(loop [i] i)")
    end

    @testset "doseq and for" begin
        @test ev("(let [acc []] (doseq [x [1 2 3]] (push! acc (* x x))) acc)") == [1, 4, 9]
        @test ev("(let [acc []] (doseq [x [1 2] y [10 20]] (push! acc (+ x y))) acc)") == [11, 21, 12, 22]
        @test ev("(for [x [1 2 3]] (* x x))") == [1, 4, 9]
        @test ev("(for [x [1 2 3 4] :when (even? x)] x)") == [2, 4]
        @test ev("(for [x [1 2] y [10 20]] (+ x y))") == [11, 21, 12, 22]
        @test ev("(for [x [1 2] y [10 20] z [100 200]] (+ x y z))") == [111, 211, 121, 221, 112, 212, 122, 222]
        @test_throws CE ev("(for [x] 1)")
        @test_throws CE ev("(doseq [x] 1)")
    end

    @testset "reader: ~ and ~@, commas, #_" begin
        @test ev("(let [x 2 xs [3 4]] `(a ~x ~@xs))") == Lia.read_string("(a 2 3 4)")
        @test ev("(defmacro tw [x] `(+ ~x ~x)) (tw 4)") == 8
        @test ev("[1, 2, 3]") == [1, 2, 3]
        @test ev("{:a 1, :b 2}") == Dict(:a => 1, :b => 2)
        @test ev("[1 #_ 2 3]") == [1, 3]
        @test ev("[1 #_[2 3] 4]") == [1, 4]
        @test ev("(~ 5)") == ~5                            # a bare ~ is the operator
        @test Lia.print_str(Lia.read_string("`(a ~b ~@c)")) == "`(a ~b ~@c)"
    end

    @testset "predicates and inc/dec" begin
        @test ev("(inc 1)") == 2 && ev("(dec 1)") == 0
        @test ev("(nil? nil)") === true && ev("(nil? 0)") === false
        @test ev("(zero? 0)") === true && ev("(pos? 1)") === true && ev("(neg? 1)") === false
        @test ev("(even? 2)") === true && ev("(odd? 2)") === false
        @test ev("(empty? [])") === true
        @test ev("(contains? {:a 1} :a)") === true && ev("(contains? {:a 1} :b)") === false
        @test ev("(some? nil)") === false
        @test ev("(conj [1 2] 3 4)") == [1, 2, 3, 4]
        @test ev("(conj nil 1)") == [1]
        @test ev("(let [v [1]] (conj v 2) v)") == [1]                     # a copy
        @test ev("(assoc {:a 1} :b 2 :c 3)") == Dict(:a => 1, :b => 2, :c => 3)
        @test ev("(assoc [1 2 3] 2 20)") == [1, 20, 3]
        @test ev("(dissoc {:a 1 :b 2} :a)") == Dict(:b => 2)
    end
    @testset "^:const and ^:mutable" begin
        env = Lia.new_env()
        # def ^:const is a Julia const: it can be defined again, and it takes a type hint
        ev("(def ^:const k 1)", env)
        ev("(def ^:const k 2)", env)
        @test ev("k", env) == 2
        ev("(def ^:const ^double-float tol 1e-12)", env)
        @test ev("tol", env) === 1.0e-12
        ev("(def ^double-float ^:const tol2 1e-12)", env)     # the order does not matter
        @test ev("tol2", env) === 1.0e-12
        # a const alias of a Julia function that the core already has
        ev("(def ^:const exp Base:sin)", env)
        @test ev("(exp 0)", env) === 0.0
        @test_throws CE ev("(def ^:const nothing-yet)")             # a const needs a value
        @test_throws CE ev("(def ^:foo y 1)")                       # an unknown flag
        @test_throws CE ev("(def ^:const ^fixnum ^fixnum z 1)")     # two type hints
        # def without flags is unchanged
        ev("(def n 1)", env); ev("(def n \"s\")", env)
        @test ev("n", env) == "s"
        # defstruct ^:mutable is (:mutable t)
        ev("(defstruct ^:mutable mp x)", env)
        @test ev("(let [q (make-mp :x 1)] (setf (mp-x q) 5) (mp-x q))", env) == 5
        ev("(defstruct ip x)", env)
        @test_throws CE ev("(let [q (make-ip :x 1)] (setf (ip-x q) 5))", env)
        ev("(defstruct ^:mutable (cp (:conc-name c-)) x)", env)
        @test ev("(let [q (make-cp :x 1)] (setf (c-x q) 7) (c-x q))", env) == 7
        ev("(defstruct ^:mutable dp \"doc\" x)", env)
        @test ev("(dp-x (make-dp :x 3))", env) == 3
        # ^:const on a slot is :read-only: the others stay writable
        ev("(defstruct ^:mutable sp ^:const id name)", env)
        @test ev("(let [q (make-sp :id 1 :name 2)] (setf (sp-name q) 5) (sp-name q))", env) == 5
        @test_throws CE ev("(let [q (make-sp :id 1 :name 2)] (setf (sp-id q) 5))", env)
        # the list form keeps working, and is the same thing
        ev("(defstruct (lp (:mutable t)) x)", env)
        @test ev("(let [q (make-lp :x 1)] (setf (lp-x q) 5) (lp-x q))", env) == 5
        # a flag anywhere else is an error
        @test_throws CE ev("(let [x ^:const 1] x)")
        @test_throws CE ev("(defn f [^:const x] x)")
        @test_throws CE ev("(loop [^:const i 0] i)")
        @test_throws CE ev("(defstruct ^:const bad x)")
        # the reader reads the flag as one symbol: Mod:name is still a path
        @test Lia.read_string("^:const") === Symbol("^:const")
        @test Lia.read_string("Base:exp") == :(Base.exp)
    end
    @testset "get and assoc on structs" begin
        env = Lia.new_env()
        ev("(defstruct item type name)", env)
        ev("(defstruct (pt (:mutable t)) my-x y)", env)
        ev("(def a (make-item :type :x :name \"n\"))", env)
        @test ev("(get a :name)", env) == "n"
        @test ev("(get a :type)", env) === :x
        @test ev("(get a \"name\")", env) == "n"
        @test ev("(get a :zz)", env) === nothing
        @test ev("(get a :zz 7)", env) == 7
        @test ev("(get (make-pt :my-x 1 :y 2) :my-x)", env) == 1       # kebab-case field
        @test ev("(get (assoc a :name \"m\" :type :y) :name)", env) == "m"
        @test ev("(get a :name)", env) == "n"                           # the original is untouched
        @test ev("(get (assoc (make-pt :my-x 1 :y 2) :y 5) :y)", env) == 5
        @test_throws ArgumentError ev("(assoc a :nope 1)", env)
        @test ev("(get {:k 1} :k)", env) == 1                           # Dict and vector unchanged
        @test ev("(get [10 20] 2)", env) == 20
    end
    @testset "assoc!, update, update!" begin
        env = Lia.new_env()
        ev("(defstruct (pt (:mutable t)) x y)", env)
        ev("(defstruct item type name)", env)
        ev("(def d {:a 1})", env)
        @test ev("(assoc! d :b 2 :c 3)", env) === ev("d", env)             # in place, returns coll
        @test ev("d", env) == Dict(:a => 1, :b => 2, :c => 3)
        @test ev("(let [v [1 2 3]] (assoc! v 2 20) v)", env) == [1, 20, 3]
        @test ev("(let [p (make-pt :x 1 :y 2)] (assoc! p :y 9) (get p :y))", env) == 9
        @test_throws ArgumentError ev("(assoc! (make-item :type :a :name 1) :name 2)", env)
        @test_throws ArgumentError ev("(assoc! (make-pt :x 1 :y 2) :zz 2)", env)
        @test_throws ArgumentError ev("(assoc! nil :a 1)", env)
        @test ev("(update {:n 1} :n + 10)", env) == Dict(:n => 11)
        @test ev("(update {:n 1} :m (fn [x] (if x x 0)))", env) == Dict(:n => 1, :m => 0)
        @test ev("(let [m {:n 1}] (update m :n inc) (get m :n))", env) == 1   # update copies
        @test ev("(let [m {:n 1}] (update! m :n inc) (get m :n))", env) == 2
        @test ev("(let [p (make-pt :x 1 :y 2)] (update! p :x * 5) (get p :x))", env) == 5
        @test ev("(get (update (make-item :type :a :name 1) :name inc) :name)", env) == 2
    end
    @testset "get-in, assoc-in, update-in and the in-place versions" begin
        env = Lia.new_env()
        ev("(defstruct (pt (:mutable t)) x y)", env)
        ev("(defstruct item name pos)", env)
        ev("(defstruct (box (:mutable t)) it)", env)
        @test ev("(get-in {:a {:b 1}} [:a :b])", env) == 1
        @test ev("(get-in {:a {:b 1}} [:a :c] 7)", env) == 7
        @test ev("(get-in {:a [10 20]} [:a 2])", env) == 20
        @test ev("(get-in (make-item :name \"n\" :pos (make-pt :x 1 :y 2)) [:pos :y])", env) == 2
        @test ev("(get-in nil [:a])", env) === nothing
        # assoc-in / update-in copy every level of the path
        @test ev("(assoc-in {:a {:b 1}} [:a :b] 2)", env) == Dict(:a => Dict(:b => 2))
        @test ev("(assoc-in nil [:a :b] 1)", env) == Dict(:a => Dict(:b => 1))
        @test ev("(let [m {:a {:b 1}}] (assoc-in m [:a :b] 2) (get-in m [:a :b]))", env) == 1
        @test ev("(update-in {:a {:n 1}} [:a :n] + 10)", env) == Dict(:a => Dict(:n => 11))
        @test ev("(assoc-in [[1 2] [3 4]] [2 1] 9)", env) == [[1, 2], [9, 4]]
        # structs, immutable and mutable, mixed with Dicts
        @test ev("(let [i (make-item :name \"n\" :pos (make-pt :x 1 :y 2))] (get-in (assoc-in i [:pos :y] 9) [:pos :y]))", env) == 9
        @test ev("(let [i (make-item :name \"n\" :pos (make-pt :x 1 :y 2))] (assoc-in i [:pos :y] 9) (get-in i [:pos :y]))", env) == 2   # the original is untouched
        @test ev("(get-in (update-in {:p (make-pt :x 1 :y 2)} [:p :x] * 5) [:p :x])", env) == 5
        @test_throws ArgumentError ev("(assoc-in (make-item :name 1 :pos 2) [:nope :x] 1)", env)
        @test_throws ArgumentError ev("(assoc-in {:a 1} [] 1)", env)
        # the in-place versions
        @test ev("(let [m {:a {:b 1}}] (assoc-in! m [:a :b] 2) (get-in m [:a :b]))", env) == 2
        @test ev("(let [m {:a {:n 1}}] (update-in! m [:a :n] inc) (get-in m [:a :n]))", env) == 2
        @test ev("(let [b (make-box :it (make-pt :x 1 :y 2))] (assoc-in! b [:it :x] 7) (get-in b [:it :x]))", env) == 7
        # an immutable struct inside a mutable parent is rebuilt and stored back
        @test ev("(let [m {:i (make-item :name \"n\" :pos 1)}] (assoc-in! m [:i :pos] 5) (get-in m [:i :pos]))", env) == 5
        @test ev("(let [m {:a 1}] (eq (assoc-in! m [:b] 2) m))", env) === true
    end
end
