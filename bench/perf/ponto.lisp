;; Pilot case: a point struct with two coordinates; build N points, sum x+y.
;; (defponto NAME TYPE ZERO) defines, for coordinate type TYPE:
;;   L-opt: struct NAME (:type TYPE), typed vector, declared types, TYPE accumulator
;;     build-NAME-opt / soma-NAME-opt
;;   L-id:  struct NAME-id (:type real), Vector{Any}, no declarations
;;     build-NAME-id / soma-NAME-id
(setq VAny (julia-type (vector t)))   ; Vector{Any}: make-array n would give Vector{Float64}

(defmacro defponto (nome tipo zero)
  (let* ((idn (Symbol nome "-id"))
         (vt (Symbol "V" nome))
         (mk (Symbol "make-" nome))   (px (Symbol nome "-x"))   (py (Symbol nome "-y"))
         (mki (Symbol "make-" idn))   (pxi (Symbol idn "-x"))   (pyi (Symbol idn "-y"))
         (bo (Symbol "build-" nome "-opt")) (so (Symbol "soma-" nome "-opt"))
         (bi (Symbol "build-" nome "-id"))  (si (Symbol "soma-" nome "-id")))
    `(progn
       (defstruct ~nome (x :type ~tipo) (y :type ~tipo))
       (defstruct ~idn (x :type real) (y :type real))
       (setq ~vt (julia-type (vector ~nome)))
       (defun ~bo (n::Int)
         (let ((v (~vt Base:undef n)))
           (declare (type (vector ~nome) v))
           (dotimes (i n)
             (setf (aref v (+ i 1)) (~mk :x (~tipo i) :y (~tipo 2))))
           v))
       (defun ~so (v)
         (declare (type (vector ~nome) v))
         (let ((a ~zero))
           (declare (type ~tipo a))
           (dotimes (i (length v))
             (let ((p (aref v (+ i 1))))
               (setq a (+ a (~px p) (~py p)))))
           a))
       (defun ~bi (n)
         (let ((v (VAny Base:undef n)))
           (dotimes (i n)
             (setf (aref v (+ i 1)) (~mki :x (~tipo i) :y (~tipo 2))))
           v))
       (defun ~si (v)
         (let ((a ~zero))
           (dotimes (i (length v))
             (let ((p (aref v (+ i 1))))
               (setq a (+ a (~pxi p) (~pyi p)))))
           a)))))

(defponto ponto-int Int 0)
(defponto ponto-float64 Float64 0.0)
