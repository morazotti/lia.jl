(defun fizzbuzz (n)
  (cond (zerop (mod n 15)) "FizzBuzz"
        (zerop (mod n 3)) "Fizz"
        (zerop (mod n 5)) "Buzz"
        :else n))
(dolist (i [1 2 3 4 5 6 7 8 9 10 11 12 13 14 15])
  (format t "~a~%" (fizzbuzz i)))
