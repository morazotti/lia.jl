;;; lia-complete-test.el --- ERT tests for lia-complete -*- lexical-binding: t; -*-
(require 'ert)
(require 'lia-mode)

(defvar lia-complete-test--calls nil)

(defmacro lia-complete-test--with-server (cands &rest body)
  "Runs BODY with a fake live connection whose `complete' answers CANDS."
  `(let ((lia-complete--cache nil) (lia-complete-test--calls nil)
         (lia-client-current (lia-client--make-conn)))
     (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
               ((symbol-function 'lia-client-request-sync)
                (lambda (_c req &optional _t)
                  (push (alist-get 'prefix req) lia-complete-test--calls)
                  `(((id . "1") (completions . ,,cands))
                    ((id . "1") (status "done"))))))
       ,@body)))

(defconst lia-complete-test--sqrt
  '(((candidate . "sqrt") (type . "function") (symbol . "sqrt"))
    ((candidate . "sqr-all") (type . "macro") (symbol . "sqr-all"))))

(defun lia-complete-test--capf (text)
  (with-temp-buffer (insert text) (lia-mode) (lia-symbol-capf)))

(ert-deftest lia-complete/completes-sqr ()
  (lia-complete-test--with-server lia-complete-test--sqrt
    (let ((r (lia-complete-test--capf "(sqr")))
      (should (= (nth 0 r) 2))
      (should (= (nth 1 r) 5))
      (should (equal (nth 2 r) '("sqrt" "sqr-all")))
      (should (equal (funcall (plist-get (nthcdr 3 r) :annotation-function)
                              (car (nth 2 r)))
                     " function"))
      (should (eq (funcall (plist-get (nthcdr 3 r) :company-kind) (cadr (nth 2 r)))
                  'macro)))))

(ert-deftest lia-complete/symbol-chars ()
  (lia-complete-test--with-server nil
    (lia-complete-test--capf "(foo ok-bar!?.baz")
    (should (equal lia-complete-test--calls '("ok-bar!?.baz")))))

(ert-deftest lia-complete/latex-left-alone ()
  (lia-complete-test--with-server lia-complete-test--sqrt
    (should-not (lia-complete-test--capf "(f \\alp"))
    (should-not lia-complete-test--calls)))

(ert-deftest lia-complete/cache-and-invalidate ()
  (lia-complete-test--with-server lia-complete-test--sqrt
    (lia-complete-test--capf "sqr")
    (lia-complete-test--capf "sqr")
    (should (= (length lia-complete-test--calls) 1))
    (lia-complete-invalidate)
    (lia-complete-test--capf "sqr")
    (should (= (length lia-complete-test--calls) 2))))

(ert-deftest lia-complete/no-connection ()
  (let ((lia-client-current nil) (lia-complete--cache nil))
    (should-not (lia-complete-test--capf "(sqr"))))

(ert-deftest lia-complete/timeout-is-nil ()
  (let ((lia-complete--cache nil) (lia-client-current (lia-client--make-conn)))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-request-sync)
               (lambda (&rest _) (error "Lia: no answer"))))
      (should-not (lia-complete-test--capf "(sqr")))))

(ert-deftest lia-complete/capf-order ()
  (with-temp-buffer
    (lia-mode)
    (let ((fns completion-at-point-functions))
      (should (< (cl-position #'lia-latex-capf fns)
                 (cl-position #'lia-symbol-capf fns)))
      (when (fboundp 'dabbrev-capf)
        (should (< (cl-position #'lia-symbol-capf fns)
                   (cl-position #'dabbrev-capf fns)))))))

(ert-deftest lia-complete/repl-has-capf ()
  (with-temp-buffer
    (lia-repl-mode)
    (should (memq #'lia-symbol-capf completion-at-point-functions))))

(provide 'lia-complete-test)

;;; eldoc / describe

(defun lia-complete-test--eldoc (text arglist &optional doc)
  "Runs `lia-eldoc-function' at the end of TEXT; returns (DOC-STRING . CALLS)."
  (let ((lia-complete--doc-cache nil) (lia-client-current (lia-client--make-conn))
        (calls nil) (out nil))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-send)
               (lambda (_c req &optional cb)
                 (push (alist-get 'symbol req) calls)
                 (funcall cb `((id . "1") (found . t) (kind . "function")
                               (arglist . ,(vector arglist)) (doc . ,(or doc "d"))))
                 "1")))
      (with-temp-buffer
        (insert text) (lia-mode)
        (lia-eldoc-function (lambda (s &rest _) (setq out s)))
        (lia-eldoc-function (lambda (&rest _) nil))
        (list out (length calls) (car calls))))))

(ert-deftest lia-eldoc/shows-arglist-and-highlights-current-arg ()
  (pcase-let ((`(,s ,n ,sym) (lia-complete-test--eldoc "(foo 1 " "(a b c)")))
    (should (equal (substring-no-properties s) "foo (a b c)"))
    (should (eq (get-text-property (string-search "b" s) 'face s)
                'eldoc-highlight-function-argument))
    (should (equal sym "foo"))
    (should (= n 1))))                   ; second call was cached

(ert-deftest lia-eldoc/head-and-julia-signature ()
  (pcase-let ((`(,s) (lia-complete-test--eldoc "(sqrt" "sqrt(x::Float64) @ Base.Math math.jl:1")))
    (should (equal (substring-no-properties s) "sqrt(x::Float64)"))))

(ert-deftest lia-eldoc/silent-without-connection ()
  (let ((lia-client-current nil) (called nil))
    (with-temp-buffer
      (insert "(foo ") (lia-mode)
      (should-not (lia-eldoc-function (lambda (&rest _) (setq called t))))
      (should-not called))))

(ert-deftest lia-eldoc/invalidated-with-the-completion-cache ()
  (let ((lia-complete--doc-cache (cons 'x (make-hash-table))))
    (lia-complete-invalidate)
    (should-not lia-complete--doc-cache)))

(ert-deftest lia-describe/shows-full-doc ()
  (let ((lia-client-current (lia-client--make-conn)))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'pop-to-buffer) #'ignore)
              ((symbol-function 'lia-client-request-sync)
               (lambda (&rest _)
                 '(((id . "1") (found . t) (kind . "function")
                    (arglist . ["(x)"]) (doc . "doubles"))
                   ((id . "1") (status "done"))))))
      (lia-describe-symbol "foo")
      (with-current-buffer "*lia-doc*"
        (should (string-match-p "foo.*function\\]\n\n  (x)\n\ndoubles" (buffer-string)))))))

(ert-deftest lia-eldoc/current-arg-tracks-point-and-nesting ()
  (cl-flet ((hl (text arglist)
              (let ((s (car (lia-complete-test--eldoc text arglist))))
                (and s (cl-loop for i below (length s)
                                when (eq (get-text-property i 'face s) 'eldoc-highlight-function-argument)
                                collect (aref s i) into cs
                                finally return (concat cs))))))
    (should (equal (hl "(foo " "(a b c)") "a"))
    (should (equal (hl "(foo 1 2 " "(a b c)") "c"))
    (should (equal (hl "(foo (bar 1) " "(a b c)") "b"))   ; nested form counts as one arg
    (should (equal (hl "(foo 1 (bar " "(x y)") "x"))))   ; innermost head is bar

(ert-deftest lia-eldoc/symbol-outside-a-list ()
  (pcase-let ((`(,s ,_ ,sym) (lia-complete-test--eldoc "sqrt" "(x)")))
    (should (equal sym "sqrt"))
    (should (equal (substring-no-properties s) "sqrt (x)"))))

(ert-deftest lia-eldoc/unknown-symbol-stays-silent ()
  (let ((lia-complete--doc-cache nil) (lia-client-current (lia-client--make-conn)) (called nil))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-send)
               (lambda (_c _req &optional cb) (funcall cb '((id . "1") (found . :json-false))) "1")))
      (with-temp-buffer
        (insert "(nope ") (lia-mode)
        (lia-eldoc-function (lambda (&rest _) (setq called t)))
        (should-not called)))))

(ert-deftest lia-eldoc/does-not-block-waiting-for-the-server ()
  (let ((lia-complete--doc-cache nil) (lia-client-current (lia-client--make-conn)) (called nil))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-request-sync) (lambda (&rest _) (error "blocking call")))
              ((symbol-function 'lia-client-send) (lambda (&rest _) "1")))   ; never answers
      (with-temp-buffer
        (insert "(foo ") (lia-mode)
        (should (lia-eldoc-function (lambda (&rest _) (setq called t))))
        (should-not called)))))

(ert-deftest lia-describe/errors-without-connection ()
  (let ((lia-client-current nil))
    (should-error (lia-describe-symbol "foo") :type 'user-error)))

(ert-deftest lia-describe/bound-to-c-c-c-d ()
  (with-temp-buffer
    (lia-mode)
    (should (eq (key-binding (kbd "C-c C-d")) #'lia-describe-symbol))))

;;; limit, failures, dying server

(ert-deftest lia-complete/limit-is-sent-and-big-lists-pass-through ()
  (let* ((big (cl-loop for i below 500
                       collect `((candidate . ,(format "sym%d" i)) (type . "function"))))
         (reqs nil) (lia-complete-limit 500)
         (lia-complete--cache nil) (lia-client-current (lia-client--make-conn)))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-request-sync)
               (lambda (_c req &optional _t)
                 (push req reqs)
                 `(((id . "1") (completions . ,big)) ((id . "1") (status "done"))))))
      (let ((r (lia-complete-test--capf "(sym")))
        (should (= (length (nth 2 r)) 500))
        (should (= (alist-get 'limit (car reqs)) 500))
        (should (equal (alist-get 'op (car reqs)) "complete"))))))

(ert-deftest lia-complete/failure-is-not-cached ()
  (let ((lia-complete--cache nil) (lia-complete--down nil) (lia-complete-backoff 0) (lia-client-current (lia-client--make-conn)) (ok nil))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-request-sync)
               (lambda (&rest _)
                 (if ok
                     `(((id . "1") (completions . ,lia-complete-test--sqrt)))
                   (error "Lia: no answer")))))
      (should-not (lia-complete-test--capf "(sqr"))
      (setq ok t)
      (should (lia-complete-test--capf "(sqr")))))

(ert-deftest lia-complete/server-dies-mid-session ()
  (lia-complete-test--with-server lia-complete-test--sqrt
    (should (lia-complete-test--capf "(sqr"))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (_c) nil)))
      (should-not (lia-complete-test--capf "(sqr"))     ; even with a cached prefix
      (should-not (lia-complete-test--capf "(other")))))

(ert-deftest lia-complete/cache-is-per-connection ()
  (lia-complete-test--with-server lia-complete-test--sqrt
    (lia-complete-test--capf "sqr")
    (let ((lia-client-current (lia-client--make-conn)))
      (lia-complete-test--capf "sqr"))
    (should (= (length lia-complete-test--calls) 2))))

(ert-deftest lia-complete/latex-works-without-connection ()
  (skip-unless (featurep 'julia-mode-latexsubs))
  (let ((lia-client-current nil))
    (with-temp-buffer
      (insert "(f \\alp") (lia-mode)
      (let ((r (lia-latex-capf)))
        (should r)
        (should (member "\\alpha" (all-completions "\\alp" (nth 2 r))))))))

(ert-deftest lia-eldoc/server-dies-stays-silent ()
  (let ((lia-complete--doc-cache nil) (lia-client-current (lia-client--make-conn)) (called nil))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (_c) nil)))
      (with-temp-buffer
        (insert "(foo ") (lia-mode)
        (should-not (lia-eldoc-function (lambda (&rest _) (setq called t))))
        (should-not called)))))

(ert-deftest lia-eldoc/empty-arglist-stays-silent ()
  (let ((lia-complete--doc-cache nil) (lia-client-current (lia-client--make-conn)) (called nil))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-send)
               (lambda (_c _req &optional cb)
                 (funcall cb '((id . "1") (found . t) (arglist . []))) "1")))
      (with-temp-buffer
        (insert "(foo ") (lia-mode)
        (lia-eldoc-function (lambda (&rest _) (setq called t)))
        (should-not called)))))

(ert-deftest lia-complete/timeout-backs-off-instead-of-blocking-every-key ()
  (let ((lia-complete--cache nil) (lia-complete--down nil) (calls 0)
        (lia-client-current (lia-client--make-conn)))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (c) (and c t)))
              ((symbol-function 'lia-client-request-sync)
               (lambda (&rest _) (cl-incf calls) (error "Lia: no answer"))))
      (lia-complete-test--capf "(s")
      (lia-complete-test--capf "(sq")
      (lia-complete-test--capf "(sqr")
      (should (= calls 1))              ; one wait, not three
      (lia-complete-invalidate)         ; an eval ended: ask again
      (lia-complete-test--capf "(sqr")
      (should (= calls 2)))))

(ert-deftest lia-client/sync-timeout-leaves-no-callback ()
  (let* ((conn (lia-client--make-conn)))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (_c) t))
              ((symbol-function 'lia-client-send)
               (lambda (c _r cb) (puthash "7" cb (lia-client-conn-callbacks c)) "7"))
              ((symbol-function 'accept-process-output) #'ignore))
      (should-error (lia-client-request-sync conn '((op . "complete")) 0.05))
      (should (zerop (hash-table-count (lia-client-conn-callbacks conn)))))))

(ert-deftest lia-client/sentinel-never-signals ()
  "A failing (even quitting) callback does not stop the others nor escape."
  (let* ((conn (lia-client--make-conn)) (got nil) (inhibit-message t))
    (puthash "1" (lambda (_r) (error "boom")) (lia-client-conn-callbacks conn))
    (puthash "2" (lambda (_r) (signal 'quit nil)) (lia-client-conn-callbacks conn))
    (puthash "3" (lambda (r) (push r got)
                   ;; registering a request from a callback is fine
                   (puthash "9" #'ignore (lia-client-conn-callbacks conn)))
             (lia-client-conn-callbacks conn))
    (lia-client--sentinel conn nil "connection broken by remote peer\n")
    (should (= (length got) 1))
    (should (string-match-p "closed" (alist-get 'err (car got))))))

(ert-deftest lia-eldoc/does-not-resend-while-in-flight ()
  (let ((lia-complete--doc-cache nil) (lia-complete--doc-pending nil) (sent 0)
        (conn (lia-client--make-conn)))
    (cl-letf (((symbol-function 'lia-client-send) (lambda (&rest _) (cl-incf sent))))
      (lia-complete--doc-async conn "sqrt" #'ignore)
      (lia-complete--doc-async conn "sqrt" #'ignore)
      (should (= sent 1)))))
