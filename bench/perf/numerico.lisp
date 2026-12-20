;; Numeric cases: counting loops (dotimes, loop), recursive fib, sum of a vector with aref,
;; matrix multiplication. Each has an -id version (idiomatic Common Lisp: no declare, untyped
;; arguments) and an -opt version (declared types, typed accumulator, typed vector/matrix).
;; Indices are 1-based in aref, hence the (+ i 1).

;; laco-dotimes: sum of 2*(i mod 7) for i in 0..n-1
(defun laco-dotimes-id (n)
  (let ((s 0))
    (dotimes (i n) (setq s (+ s (* (rem i 7) 2))))
    s))
(defun laco-dotimes-opt (n::Int)
  (let ((s 0))
    (declare (type Int s))
    (dotimes (i n) (setq s (+ s (* (rem i 7) 2))))
    s))

;; laco-loop: the same with the loop macro
(defun laco-loop-id (n)
  (loop for i from 0 below n sum (* (rem i 7) 2)))
(defun laco-loop-opt (n::Int)
  (let ((s 0))
    (declare (type Int s))
    (loop for i from 0 below n do (setq s (+ s (* (rem i 7) 2))))
    s))

;; fib: doubly recursive
(defun fib-id (n)
  (if (< n 2) n (+ (fib-id (- n 1)) (fib-id (- n 2)))))
(defun fib-opt (n::Int)
  (declare (type Int n))
  (if (< n 2) n (+ (fib-opt (- n 1)) (fib-opt (- n 2)))))

;; soma-aref: sum of a vector of doubles (id: Vector{Any}; opt: Vector{Float64})
(defun soma-aref-id (v)
  (let ((s 0.0))
    (dotimes (i (length v)) (setq s (+ s (aref v (+ i 1)))))
    s))
(defun soma-aref-opt (v)
  (declare (type (vector Float64) v))
  (let ((s 0.0))
    (declare (type Float64 s))
    (dotimes (i (length v)) (setq s (+ s (aref v (+ i 1)))))
    s))

;; matmul: n x n by n x n, triple loop (i j k)
(defun matmul-id (a b n)
  (let ((c (make-array [n n] :initial-element 0.0)))
    (dotimes (i n)
      (dotimes (j n)
        (let ((s 0.0))
          (dotimes (k n)
            (setq s (+ s (* (aref a (+ i 1) (+ k 1)) (aref b (+ k 1) (+ j 1))))))
          (setf (aref c (+ i 1) (+ j 1)) s))))
    c))
(defun matmul-opt (a b n::Int)
  (declare (type (simple-array double-float (* *)) a b))
  (let ((c (zeros Float64 n n)))
    (dotimes (i n)
      (dotimes (j n)
        (let ((s 0.0))
          (declare (type Float64 s))
          (dotimes (k n)
            (setq s (+ s (* (aref a (+ i 1) (+ k 1)) (aref b (+ k 1) (+ j 1))))))
          (setf (aref c (+ i 1) (+ j 1)) s))))
    c))

;; coleta-loop: (loop for i below n collect ...) of 2*(i mod 7); simple loops compile to a comprehension
(defun coleta-loop-id (n)
  (loop for i from 0 below n collect (* (rem i 7) 2)))
(defun coleta-loop-opt (n::Int)
  (loop for i from 0 below n collect (* (rem i 7) 2)))
