using Lia

@testset "Clojure syntax edge cases" begin
    CE = Lia.CompileError
    ev(src, env=Lia.new_env()) = Lia.eval_string(src, env)

    @testset "defn / fn" begin
        @test ev("(defn f [] 1) (f)") == 1
        @test ev("(defn f \"doc\" [] 1) (f)") == 1
        @test ev("(defn f [x]) (f 1)") === nothing                # empty body
        @test ev("(defn f ([] 0) ([x] 1) ([x y] 2)) [(f) (f 1) (f 1 2)]") == [0, 1, 2]
        @test ev("((fn [& xs] (length xs)))") == 0
        @test ev("((fn [& xs] (length xs)) 1 2 3)") == 3
        @test ev("((fn f [n] (if (= n 0) :done (recur (dec n)))) 3)") === :done
        @test_throws CE ev("(defn f [a [b c]] 1)")                 # no destructuring
        @test_throws CE ev("((fn [a & r] (recur 1 2)) 1)")         # recur with &rest
    end

    @testset "let, def" begin
        @test ev("(let [] 1)") == 1
        @test ev("(let [a 1 a (+ a 1) a (* a 10)] a)") == 20      # shadowing is sequential
        @test_throws CE ev("(let [a] 1)")
        @test ev("(def x 1) (def x 2) x") == 2                    # re-evaluated every time
        @test_throws CE ev("(def 1 2)")
    end

    @testset "cond / case / do" begin
        @test ev("(cond :else 1 true 2)") == 1                    # first match wins
        @test ev("(cond nil 1 0 2)") == 2                         # only nil and false are falsy
        @test ev("(cond (= 1 1) (do 1 2))") == 2
        @test_throws CE ev("(cond true)")
        @test ev("(case 2 1 :a 2 :b :c)") === :b
        @test ev("(case 5 1 :a 2 :b :c)") === :c
        @test ev("(case :x :x 1 :y 2)") == 1
        @test ev("(case 2 (1 2) :a :b)") === :a                   # a list groups constants
        @test_throws CE ev("(case 5 1 :a)")                       # no default, no match
        @test ev("(do)") === nothing
    end

    @testset "loop / recur" begin
        @test ev("(loop [i 0] (if (< i 3) (recur (inc i)) i))") == 3
        @test ev("(loop [i 0] (when (< i 3) (recur (inc i))))") === nothing
        @test ev("(loop [i 0] (if (< i 2) (do (recur (inc i))) i))") == 2
        @test ev("(loop [x 3] (cond (> x 0) (recur (dec x)) :else x))") == 0
        @test ev("(loop [x 3] (let [y x] (if (> y 0) (recur (dec y)) y)))") == 0
        @test ev("(loop [i 0 i 5] i)") == 5
        @test_throws CE ev("(loop [i 0] (recur (inc i) 2))")      # arity of recur
        @test_throws CE ev("(loop [[a b] [1 2]] a)")              # no destructuring
        # NOTE: a recur outside tail position (+ 1 (recur 1)) is not rejected: it loops
        # forever. Not tested here because it would hang the suite.
    end

    @testset "doseq / for" begin
        @test ev("(doseq [x []] 1)") === nothing
        @test ev("(for [x []] x)") == []
        @test ev("(for [x [1 2] :when (> x 5)] x)") == []
        @test ev("(for [x (range 1 4) y (range x 4)] [x y])") ==
              [[1, 1], [1, 2], [1, 3], [1, 4], [2, 2], [2, 3], [2, 4], [3, 3], [3, 4], [4, 4]]   # later bindings see earlier ones
        @test_throws CE ev("(doseq [x 1 2] 1)")
        @test_throws CE ev("(for [x [1 2]] 1 2)")
        @test_broken ev("(for [x [1 2 3] :when (odd? x) :when (> x 1)] x)") == [3]   # two :when: syntax error from Julia
    end

    @testset "quasiquote and reader" begin
        @test ev("(let [x 5 xs [1 2]] `(a ~x ~@xs b))") == Lia.read_string("(a 5 1 2 b)")
        @test ev("`(~@[] a)") == Lia.read_string("(a)")
        @test ev("`(a ~@nil)") == Lia.read_string("(a)")
        @test_throws CE ev("~@x")
        @test ev("(defmacro m [& body] `(do ~@body)) (m 1 2 3)") == 3
        @test ev("[1,2,,3]") == [1, 2, 3]
        @test ev("#_ 1 2") == 2
        @test ev("[1 #_ #_ 2 3 4]") == [1, 4]                     # #_ stacks
        @test_throws Lia.ReaderError ev("#_")
    end

    @testset "get / setf" begin
        @test ev("(get {:a 1} :a 5)") == 1                        # default unused when present
        @test ev("(get {\"a\" 1} \"a\")") == 1
        @test ev("(get [1 2 3] 0)") === nothing                   # Julia index: 0 is out
        @test ev("(get {:a {:b 2}} :a)") == Dict(:b => 2)
        @test ev("(get (get {:a {:b 2}} :a) :b)") == 2
        @test ev("(let [m {:a 1}] (setf (get m :a) 9) m)") == Dict(:a => 9)
        @test ev("(let [v [1 2]] (setf (get v 1) 9) v)") == [9, 2]
    end

    @testset "core helpers" begin
        @test ev("(inc 1.5)") == 2.5
        @test ev("(dec 0)") == -1
        @test ev("(conj {:a 1} [:b 2])") == Dict(:a => 1, :b => 2)
        @test ev("(assoc nil :a 1)") == Dict(:a => 1)
        @test ev("(dissoc {:a 1} :z)") == Dict(:a => 1)
        @test ev("(dissoc {:a 1 :b 2 :c 3} :a :b)") == Dict(:c => 3)
        @test ev("(let [m {:a 1}] (assoc m :b 2) m)") == Dict(:a => 1)      # assoc/dissoc copy
        @test ev("(let [m {:a 1}] (dissoc m :a) m)") == Dict(:a => 1)
        @test ev("(empty? nil)") === true && ev("(empty? \"\")") === true
        @test_broken ev("(empty? {})") === true                   # ArgumentError: not a sequence
        @test ev("(contains? [1 2] 2)") === true && ev("(contains? [1 2] 3)") === false
        @test ev("(contains? nil :a)") === false
        @test ev("(zero? 0.0)") === true && ev("(pos? 0)") === false && ev("(odd? -3)") === true
        @test ev("(nil? false)") === false && ev("(some? 0)") === true
    end

    @testset "if-let / when-let / if-not scoping" begin
        @test ev("(if-let [x false] 1 2)") == 2
        @test ev("(if-let [x 0] 1 2)") == 1                       # 0 is truthy
        @test ev("(if-let [x 5] (let [x 10] x) 0)") == 10
        @test ev("(let [x 9] (if-let [x nil] 1 x))") == 9         # binding is not visible in else
        @test ev("(let [x 9] (if-let [y 1] x 0))") == 9
        @test ev("(when-let [x 1] 1 2)") == 2
        @test_throws CE ev("(if-let [x 1])")
        @test_throws CE ev("(if-let [x 1] 1 2 3)")
        @test_throws CE ev("(when-let [x 1])")
        @test ev("(if-not 1 2 3)") == 3
    end
end
