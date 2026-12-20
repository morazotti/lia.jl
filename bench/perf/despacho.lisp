;; Case: defmethod with 2 dispatched arguments. Two struct types, four methods (2x2);
;; build a mixed vector of N elements, then sum (comb v[i] v[i+1]) over adjacent pairs.
;;   L-opt: typed Vector{Union{dca,dcb}} declared as (vector (or dca dcb)): VUnionD is a
;;          non-constant global, so without the declare v is Any and every store allocates
;;   L-id:  Vector{Any}, no declarations
(setq VAnyD (julia-type (vector t)))

(defstruct dca (v :type Int))
(defstruct dcb (v :type Int))
(setq VUnionD (julia-type (Vector (Union dca dcb))))   ; after the defstructs, so the types exist
(defmethod comb ((a dca) (b dca)) (+ (dca-v a) (dca-v b)))
(defmethod comb ((a dca) (b dcb)) (- (dca-v a) (dcb-v b)))
(defmethod comb ((a dcb) (b dca)) (* 2 (dcb-v a)))
(defmethod comb ((a dcb) (b dcb)) 1)

(defun build-despacho-opt (n::Int)
  (let ((v (VUnionD Base:undef n)))
    (declare (type (vector (or dca dcb)) v))
    (dotimes (i n)
      (setf (aref v (+ i 1)) (if (evenp i) (make-dca :v i) (make-dcb :v i))))
    v))
(defun soma-despacho-opt (v)
  (let ((a 0))
    (declare (type fixnum a))
    (dotimes (i (- (length v) 1))
      (setq a (+ a (comb (aref v (+ i 1)) (aref v (+ i 2))))))
    a))
(defun build-despacho-id (n)
  (let ((v (VAnyD Base:undef n)))
    (dotimes (i n)
      (setf (aref v (+ i 1)) (if (evenp i) (make-dca :v i) (make-dcb :v i))))
    v))
(defun soma-despacho-id (v)
  (let ((a 0))
    (dotimes (i (- (length v) 1))
      (setq a (+ a (comb (aref v (+ i 1)) (aref v (+ i 2))))))
    a))
