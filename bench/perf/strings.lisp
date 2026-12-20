;; Case: string concatenation. For i in 1..N build "item-<i>-x" and add up the lengths.
;; "construir" keeps all N strings in a vector; "somar" adds their lengths.
;;   L-opt: Vector{String}, declared types, Int accumulator
;;   L-id:  Vector{Any}, no declarations
(setq VStr (julia-type (vector string)))
(setq VAnyS (julia-type (vector t)))

(defun build-strings-opt (n::Int)
  (let ((v (VStr Base:undef n)))
    (dotimes (i n)
      (setf (aref v (+ i 1)) (concatenate 'string "item-" (Base:string i) "-x")))
    v))
(defun soma-strings-opt (v)
  (declare (type (vector string) v))
  (let ((a 0))
    (declare (type fixnum a))
    (dotimes (i (length v))
      (setq a (+ a (length (aref v (+ i 1))))))
    a))
(defun build-strings-id (n)
  (let ((v (VAnyS Base:undef n)))
    (dotimes (i n)
      (setf (aref v (+ i 1)) (concatenate 'string "item-" (Base:string i) "-x")))
    v))
(defun soma-strings-id (v)
  (let ((a 0))
    (dotimes (i (length v))
      (setq a (+ a (length (aref v (+ i 1))))))
    a))
