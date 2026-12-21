;;; lia-mode-test.el --- ERT tests for lia-mode -*- lexical-binding: t; -*-
(require 'ert)
(require 'lia-mode)

(defvar julia-mode-latexsubs)

(defmacro lia-test--with (text &rest body)
  `(with-temp-buffer (insert ,text) (lia-mode) ,@body))

(ert-deftest lia-mode/auto-mode ()
  (should (eq 'lia-mode
              (cdr (seq-find (lambda (e) (string-match-p (car e) "x.lia"))
                             auto-mode-alist)))))

(ert-deftest lia-mode/derived ()
  (lia-test--with "" (should (derived-mode-p 'lisp-mode))))

(ert-deftest lia-mode/indent ()
  (lia-test--with "(defmethod area ((s circle))\n(* 2 s))\n(defstruct point\nx y)\n(declaim (inline f))\n(while t\n(f))\n(defun f [x]\n(g x))"
    (indent-region (point-min) (point-max))
    (should (equal (buffer-string)
                   "(defmethod area ((s circle))\n  (* 2 s))\n(defstruct point\n  x y)\n(declaim (inline f))\n(while t\n  (f))\n(defun f [x]\n  (g x))"))))

(ert-deftest lia-mode/vector-brackets ()
  (lia-test--with "[1 [2 3]]"
    (should (= (scan-sexps 1 1) (point-max)))))

(ert-deftest lia-mode/font-lock ()
  (lia-test--with "(defun foo [x] x)"
    (font-lock-ensure)
    (should (eq (get-text-property 8 'face) 'font-lock-function-name-face))))

(defun lia-test--face-of (token)
  "The face of the first TOKEN in the buffer (a list of faces is flattened to its first)."
  (goto-char (point-min))
  (search-forward token)
  (let ((face (get-text-property (match-beginning 0) 'face)))
    (if (consp face) (car face) face)))

(ert-deftest lia-mode/font-lock-type-hints ()
  (lia-test--with "(defn half ^double-float [^fixnum n] (^ n 2))\n(defn f [^(or fixnum null) x] x)"
    (font-lock-ensure)
    (should (eq (lia-test--face-of "half") 'font-lock-function-name-face))
    (should (eq (lia-test--face-of "^double-float") 'lia-type-hint-face))
    ;; the ^ of [^fixnum is part of the hint, not lisp-mode's negation char
    (should (eq (lia-test--face-of "^fixnum") 'lia-type-hint-face))
    (should (eq (lia-test--face-of "fixnum n") 'lia-type-hint-face))
    ;; a compound hint is one piece, up to the closing paren
    (should (eq (lia-test--face-of "^(or fixnum null)") 'lia-type-hint-face))
    (should (eq (lia-test--face-of "null)") 'lia-type-hint-face))
    ;; a bare ^ is the power operator: not a hint
    (should-not (eq (lia-test--face-of "(^ n") 'lia-type-hint-face))
    (should-not (lia-test--face-of " x] x)"))))

(ert-deftest lia-mode/font-lock-flags ()
  (lia-test--with "(def ^:const ^double-float tol 1e-12)\n(defstruct ^:mutable p ^:const id name)"
    (font-lock-ensure)
    (should (eq (lia-test--face-of "^:const") 'lia-flag-face))
    (should (eq (lia-test--face-of "^double-float") 'lia-type-hint-face))
    (should (eq (lia-test--face-of "^:mutable") 'lia-flag-face))
    ;; the struct name, then the flag of a slot: `p ^:const'
    (goto-char (point-min))
    (search-forward "p ^:const")
    (should (eq (get-text-property (match-beginning 0) 'face) 'font-lock-function-name-face))
    (should (eq (get-text-property (+ (match-beginning 0) 2) 'face) 'lia-flag-face))))

(ert-deftest lia-mode/font-lock-name-after-hints ()
  ;; the name is found after any number of flags and hints
  (lia-test--with "(def ^:const ^double-float tol 1e-12)\n(defn ^double-float half [n] n)\n(defmethod area ^double-float [^circle s] 1)\n(defstruct (q (:mutable t)) x)"
    (font-lock-ensure)
    (dolist (name '("tol" "half" "area" "q ("))
      (should (eq (lia-test--face-of name) 'font-lock-function-name-face)))
    (should (eq (lia-test--face-of "^circle") 'lia-type-hint-face))))

(ert-deftest lia-mode/font-lock-hints-skip-strings-and-comments ()
  (lia-test--with "; (def ^:const x 1)\n\"^fixnum (defn y)\""
    (font-lock-ensure)
    (should (eq (lia-test--face-of "^:const") 'font-lock-comment-face))
    (should (eq (lia-test--face-of "^fixnum") 'font-lock-string-face))))

(ert-deftest lia-mode/font-lock-unfinished-definitions ()
  ;; no name typed yet: only the head is colored, and nothing loops
  (dolist (text '("(defn" "(def " "(defstruct ^:mutable" "(defn ^" "(def ^(or"))
    (lia-test--with text
      (font-lock-ensure)
      (should (eq (lia-test--face-of "def") 'font-lock-keyword-face)))))

(ert-deftest lia-mode/jl-require ()
  ;; a keyword of the font-lock, and indented as `using' (the specs line up under the first one)
  (lia-test--with "(jl-require [LinearAlgebra :as la]\n[Statistics :as st])\n(ns a\n(:require-jl [Statistics]))"
    (indent-region (point-min) (point-max))
    (font-lock-ensure)
    (should (eq (lia-test--face-of "jl-require") 'font-lock-keyword-face))
    (should (equal (buffer-substring-no-properties (point-min) (point-max))
                   "(jl-require [LinearAlgebra :as la]\n\t    [Statistics :as st])\n(ns a\n  (:require-jl [Statistics]))"))))

(ert-deftest lia-mode/latexsub ()
  (skip-unless (featurep 'julia-mode-latexsubs))
  (lia-test--with "(f \\alpha"
    (goto-char (point-max))
    (call-interactively #'lia-latexsub-or-indent)
    (should (equal (buffer-string) "(f α")))
  (lia-test--with "(f \\alpha"
    (goto-char (point-max))
    (let ((completion-at-point-functions '(lia-latex-capf)))
      (should (lia-latex-capf)))))

(ert-deftest lia-mode/tab-indents-without-latex ()
  (lia-test--with "(progn\n1)"
    (goto-char (point-max))
    (call-interactively #'lia-latexsub-or-indent)
    (should (equal (buffer-string) "(progn\n  1)"))))

(ert-deftest lia-mode/keys ()
  (dolist (k '(("C-c C-z" . lia-switch-to-repl) ("C-x C-e" . lia-eval-last-sexp)
               ("C-M-x" . lia-eval-defun) ("C-c C-r" . lia-eval-region)
               ("C-c C-b" . lia-eval-buffer) ("C-c C-l" . lia-load-file)
               ("C-c C-j" . lia-compile-to-julia) ("C-c M-r" . lia-restart-repl)))
    (should (eq (lookup-key lia-mode-map (kbd (car k))) (cdr k)))))

(ert-deftest lia-mode/find-file-activates-mode ()
  (let* ((dir (make-temp-file "lia-test" t))
         (file (expand-file-name "x.lia" dir)))
    (unwind-protect
        (progn (write-region "(defn f [x] x)\n" nil file)
               (with-current-buffer (find-file-noselect file)
                 (unwind-protect (should (eq major-mode 'lia-mode))
                   (kill-buffer))))
      (delete-directory dir t))))

(ert-deftest lia-mode/lisp-files-not-claimed-by-default ()
  (should-not (member '("\\.lisp\\'" . lia-mode) auto-mode-alist)))

(ert-deftest lia-mode/latexsub-unknown-name-is-noop ()
  (lia-test--with "(f \\zzzznotathing"
    (goto-char (point-max))
    (should-not (lia-latexsub))
    (should (equal (buffer-string) "(f \\zzzznotathing"))))

(ert-deftest lia-mode/latexsub-only-at-point ()
  (skip-unless (featurep 'julia-mode-latexsubs))
  (lia-test--with "(f \\alpha x"
    (goto-char (point-max))
    (should-not (lia-latexsub))
    (should (equal (buffer-string) "(f \\alpha x"))))

(ert-deftest lia-mode/latexsub-greek-and-subscript ()
  (skip-unless (featurep 'julia-mode-latexsubs))
  (dolist (c '(("\\beta" . "β") ("\\lambda" . "λ") ("\\pi" . "π")))
    (lia-test--with (concat "(+ " (car c))
      (goto-char (point-max))
      (call-interactively #'lia-latexsub-or-indent)
      (should (equal (buffer-string) (concat "(+ " (cdr c)))))))

(ert-deftest lia-mode/fallback-function-used-without-table ()
  (let* ((called nil)
        (lia-latexsub-fallback-function (lambda () (setq called t)))
        (julia-mode-latexsubs nil))
    (lia-test--with "(f \\alpha"
      (goto-char (point-max))
      (call-interactively #'lia-latexsub-or-indent)
      (should called))))

(ert-deftest lia-mode/comments-and-strings-fontlock ()
  (lia-test--with "; (defn x)\n\"(defn y)\""
    (font-lock-ensure)
    (should (eq (get-text-property 3 'face) 'font-lock-comment-face))
    (should (eq (get-text-property 14 'face) 'font-lock-string-face))))

(ert-deftest lia-mode/shared-symbols-defined-once ()
  (dolist (sym '(lia-program lia-latexsub lia-latex-capf lia-latexsub-fallback-function))
    (should (string-match-p "lia-common" (symbol-file sym))))
  (should (string-match-p "lia-repl" (symbol-file 'lia-repl-history-file)))
  (should-not (fboundp 'lia-repl))
  (should-not (boundp 'lia-repl-prompt-regexp)))

(ert-deftest lia-mode/tab-in-repl-buffer ()
  (skip-unless (lia-latex-table))
  (let ((lia-repl-history-file nil))
    (with-temp-buffer
      (lia-repl-mode)
      (lia-repl--show-prompt)
      (goto-char (point-max))
      (insert "\\alpha")
      (lia-repl-tab)
      (should (equal (lia-repl--input) "α")))))

(ert-deftest lia-mode/eval-sends-through-client ()
  (let (sent (lia-client-current (lia-client--make-conn)))
    (cl-letf (((symbol-function 'lia-client-live-p) (lambda (_) t))
              ((symbol-function 'lia-client-eval)
               (lambda (_c code _cb &rest args) (push (cons code args) sent))))
      (lia-test--with "(def x 1)\n(+ x 2)"
        (goto-char (point-max))
        (lia-eval-last-sexp)
        (should (equal (caar sent) "(+ x 2)"))
        (goto-char 3)
        (lia-eval-defun)
        (should (equal (caar sent) "(def x 1)"))))))

(ert-deftest lia-mode/inline-result-overlay ()
  (lia-test--with "(+ 1 2)"
    (lia--show-inline (current-buffer) (point-max) "3" 'lia-eval-inline-face)
    (should (string-match-p "=> 3" (overlay-get lia--inline-overlay 'after-string)))
    (goto-char (point-max)) (insert "x")
    (should-not (overlay-buffer lia--inline-overlay))))

(ert-deftest lia-mode/error-buffer-navigates-to-line ()
  (let ((file (make-temp-file "lia-err" nil ".lia" "(a)\n(b)\n(boom)\n")))
    (unwind-protect
        (progn
          (when (get-buffer lia-error-buffer-name) (kill-buffer lia-error-buffer-name))
          (with-current-buffer (lia--report-error `((ex . "boom!") (file . ,file) (line . 3) (column . 1)))
            (goto-char (point-min))
            (compilation-next-error 0)
            (let ((msg (get-text-property (point) 'compilation-message)))
              (should msg))
            (compile-goto-error)
            (should (equal (file-truename buffer-file-name) (file-truename file)))
            (should (= (line-number-at-pos) 3))))
      (delete-file file))))

(ert-deftest lia-mode/interrupt-sends-last-pending-id ()
  (let ((lia--pending-evals '("7" "5")) sent)
    (cl-letf (((symbol-function 'lia-client-ensure) (lambda () 'conn))
              ((symbol-function 'lia-client-interrupt) (lambda (c id) (push (list c id) sent))))
      (lia-interrupt)
      (should (equal sent '((conn "7")))))))

;; ---- with a real server ------------------------------------------------------

(defconst lia-mode-test--root
  (expand-file-name ".." (file-name-directory (or load-file-name buffer-file-name))))

(defun lia-mode-test--wait (pred &optional seconds)
  (let ((deadline (+ (float-time) (or seconds 120))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.1))
    (funcall pred)))

(defmacro lia-mode-test--with-server (&rest body)
  "Runs BODY with a real `lia --server' jacked in (`lia-client-current')."
  `(let* ((lia-program (expand-file-name "bin/lia" lia-mode-test--root))
          (lia-repl-history-file nil)
          (default-directory lia-mode-test--root)
          (lia--pending-evals nil)
          (conn nil)
          (proc (lia-jack-in (lambda (c) (setq conn c)))))
     (unwind-protect
         (progn (should (lia-mode-test--wait (lambda () conn)))
                ,@body)
       (if conn (lia-client-close conn) (interrupt-process proc))
       (unless (lia-mode-test--wait (lambda () (not (process-live-p proc))) 5)
         (interrupt-process proc)
         (lia-mode-test--wait (lambda () (not (process-live-p proc))) 5))
       (when (process-live-p proc)
         (delete-process proc)
         (ignore-errors (delete-file (expand-file-name ".lia-port" lia-mode-test--root))))
       (when (get-buffer lia-repl-buffer-name)
         (let ((kill-buffer-query-functions nil)) (kill-buffer lia-repl-buffer-name))))))

(ert-deftest lia-mode/server-region-multiple-forms-inline ()
  (skip-unless (executable-find "julia"))
  (lia-mode-test--with-server
   (lia-test--with "(defvar a 40)\n(defvar b 2)\n(+ a b)"
     (lia-eval-region (point-min) (point-max))
     (should (lia-mode-test--wait (lambda () (null lia--pending-evals)) 60))
     (should (overlayp lia--inline-overlay))
     (should (string-match-p "=> 42" (overlay-get lia--inline-overlay 'after-string)))
     (should (= (overlay-start lia--inline-overlay) (point-max))))))

(ert-deftest lia-mode/server-error-in-file-goes-to-source-line ()
  (skip-unless (executable-find "julia"))
  (let ((file (make-temp-file "lia-err" nil ".lia" "(defvar ok 1)\n\n(defvar y 2)\n  (boom-undefined 1)\n")))
    (unwind-protect
        (lia-mode-test--with-server
         (when (get-buffer lia-error-buffer-name) (kill-buffer lia-error-buffer-name))
         (with-current-buffer (find-file-noselect file)
           (lia-eval-region (point-min) (point-max))
           (should (lia-mode-test--wait (lambda () (get-buffer lia-error-buffer-name)) 60))
           (should (lia-mode-test--wait (lambda () (null lia--pending-evals)) 10))
           (should (overlayp lia--inline-overlay))
           (with-current-buffer lia-error-buffer-name
             (goto-char (point-min))
             (should (re-search-forward ":4:3: " nil t))
             (beginning-of-line)
             (compile-goto-error))
           (should (equal (file-truename buffer-file-name) (file-truename file)))
           (should (= (line-number-at-pos) 4))))
      (dolist (b (list (get-file-buffer file))) (when b (with-current-buffer b (set-buffer-modified-p nil)) (kill-buffer b)))
      (delete-file file))))

(ert-deftest lia-mode/server-error-in-non-file-buffer-has-no-location ()
  (skip-unless (executable-find "julia"))
  (lia-mode-test--with-server
   (when (get-buffer lia-error-buffer-name) (kill-buffer lia-error-buffer-name))
   (lia-test--with "(defvar z 1)\n(nao-existe-xyz 2)"
     (lia-eval-region (point-min) (point-max))
     (should (lia-mode-test--wait (lambda () (get-buffer lia-error-buffer-name)) 60))
     (should (lia-mode-test--wait (lambda () (null lia--pending-evals)) 10))
     (should (string-match-p "=> " (overlay-get lia--inline-overlay 'after-string)))
     (with-current-buffer lia-error-buffer-name
       (should-not (string-match-p "^[^ \n]+:[0-9]+:[0-9]+: " (buffer-string)))))))

(ert-deftest lia-mode/server-interrupt ()
  (skip-unless (executable-find "julia"))
  (lia-mode-test--with-server
   (lia-test--with "(sleep 30)"
     (lia-eval-region (point-min) (point-max))
     (should (lia-mode-test--wait (lambda () lia--pending-evals) 5))
     (sleep-for 1)
     (lia-interrupt)
     (should (lia-mode-test--wait (lambda () (null lia--pending-evals)) 10)))))

;; ---- navigation, doc, macroexpand ---------------------------------------------

(ert-deftest lia-mode/nav-keys ()
  (dolist (k '(("M-." . lia-find-definition) ("C-c C-d" . lia-doc)
               ("C-c C-m" . lia-macroexpand-1) ("C-c M-m" . lia-macroexpand)))
    (should (eq (lookup-key lia-mode-map (kbd (car k))) (cdr k)))))

(ert-deftest lia-mode/nav-xref-backend-active ()
  (lia-test--with ""
    (should (eq (xref-find-backend) 'lia))))

(ert-deftest lia-mode/nav-form-bounds ()
  (lia-test--with "(foo 1) (bar (baz))"
    (goto-char 8)
    (should (equal (lia-nav--form-bounds) '(1 . 8)))
    (goto-char 9)
    (should (equal (lia-nav--form-bounds) '(9 . 20)))
    (goto-char (point-max))
    (should (equal (lia-nav--form-bounds) '(9 . 20)))))

(ert-deftest lia-mode/nav-definitions-from-response ()
  (let* ((file (make-temp-file "lia-nav" nil ".lia" "(defun f [x] x)\n"))
         (resp `(((definitions . [((kind . "defun") (file . ,file) (line . 1) (column . 1))
                                  ((kind . "julia-method") (file . "/nonexistent.jl") (line . 3) (column . 1))]))
                 ((status . ["done"])))))
    (unwind-protect
        (cl-letf (((symbol-function 'lia-nav--request) (lambda (&rest _) resp)))
          (let ((defs (xref-backend-definitions 'lia "f")))
            (should (= (length defs) 1))
            (should (equal (xref-location-group (xref-item-location (car defs))) file))))
      (delete-file file))))

(ert-deftest lia-mode/nav-macroexpand-shows-buffer ()
  (lia-test--with "(when a b)"
    (goto-char (point-max))
    (cl-letf (((symbol-function 'lia-nav--request)
               (lambda (req &rest _)
                 (should (equal (alist-get 'code req) "(when a b)"))
                 '(((expansion . "(if a (progn b) nil)")))))
              ((symbol-function 'pop-to-buffer) #'set-buffer))
      (lia-macroexpand)
      (should (equal (with-current-buffer lia-macroexpand-buffer-name (buffer-string))
                     "(if a (progn b) nil)\n")))))

(ert-deftest lia-mode/nav-macroexpand-error ()
  (lia-test--with "(when"
    (cl-letf (((symbol-function 'lia-nav--request)
               (lambda (&rest _) '(((ex . "read error"))))))
      (should-error (lia-macroexpand) :type 'user-error))))

(ert-deftest lia-mode/nav-not-connected ()
  (let ((lia-client-current nil))
    (lia-test--with "(f)"
      (should-error (lia-macroexpand) :type 'user-error))))

(ert-deftest lia-mode/server-find-definition-and-macroexpand ()
  (skip-unless (executable-find "julia"))
  (let ((file (make-temp-file "lia-nav" nil ".lia" "(defmacro my-unless [c b] `(if ,c nil ,b))\n\n(defun target [x] x)\n(target 1)\n")))
    (unwind-protect
        (lia-mode-test--with-server
         (with-current-buffer (find-file-noselect file)
           (lia-load-file)
           (should (lia-mode-test--wait (lambda () (null lia--pending-evals)) 60))
           (goto-char (point-max))
           (search-backward "(target 1)")
           (forward-char 2)
           (lia-find-definition)
           (should (equal (file-truename buffer-file-name) (file-truename file)))
           (should (= (line-number-at-pos) 3))
           (goto-char (point-max))
           (insert "(my-unless a b)")
           (let ((pop-up-windows nil))
             (lia-macroexpand-1))
           (should (string-match-p "if" (with-current-buffer lia-macroexpand-buffer-name (buffer-string))))
           (lia-doc "target")
           (should (get-buffer "*lia-doc*"))))
      (when-let* ((b (get-file-buffer file)))
        (with-current-buffer b (set-buffer-modified-p nil)) (kill-buffer b))
      (delete-file file))))

;; ---- navigation edge cases (tester) ------------------------------------------

(ert-deftest lia-mode/nav-form-bounds-edge-cases ()
  (lia-test--with "(a (b c))"
    (goto-char (point-max))
    (should (equal (lia-nav--form-bounds) '(1 . 10))))
  (lia-test--with "(a (b c))"
    (goto-char 4)
    (should (equal (lia-nav--form-bounds) '(4 . 9))))
  (lia-test--with "(defmacro m [x] x)\n(m 1)   "
    (goto-char (point-max))
    (should (equal (lia-nav--form-bounds) '(20 . 25)))))

(ert-deftest lia-mode/nav-symbol-at-point-edges ()
  (lia-test--with "(foo-bar? 1)"
    (goto-char 4)
    (should (equal (lia-nav--symbol-at-point) "foo-bar?"))
    (goto-char 2)
    (should (equal (lia-nav--symbol-at-point) "foo-bar?")))
  (lia-test--with "   "
    (goto-char 2)
    (should-not (lia-nav--symbol-at-point))
    (should-error (lia-find-definition) :type 'user-error)))

(ert-deftest lia-mode/nav-definitions-skip-missing-files-and-empty ()
  (cl-letf (((symbol-function 'lia-nav--request)
             (lambda (&rest _)
               '(((definitions . [((kind . "julia-method") (file . "/nonexistent/x.jl") (line . 3) (column . 1))
                                  ((kind . "defun") (file . nil) (line . 0))])
                  )))))
    (should-not (xref-backend-definitions 'lia "sqrt")))
  (cl-letf (((symbol-function 'lia-nav--request) (lambda (&rest _) '(((definitions . [])))))) 
    (should-not (xref-backend-definitions 'lia "x"))))

(ert-deftest lia-mode/nav-definitions-multiple-and-julia-method ()
  (let ((file (make-temp-file "lia-nav" nil ".jl" "a\nb\nc\n")))
    (unwind-protect
        (cl-letf (((symbol-function 'lia-nav--request)
                   (lambda (&rest _)
                     `(((definitions . [((kind . "defmethod") (file . ,file) (line . 1) (column . 1))
                                        ((kind . "defmethod") (file . ,file) (line . 3) (column . 2))
                                        ((kind . "julia-method") (file . ,file) (line . 2) (column . 1))])))))) 
          (let ((xs (xref-backend-definitions 'lia "f")))
            (should (= (length xs) 3))
            (should (equal (mapcar (lambda (x) (xref-location-line (xref-item-location x))) xs) '(1 3 2)))
            (should (string-match-p "julia-method" (xref-item-summary (nth 2 xs))))))
      (delete-file file))))

(ert-deftest lia-mode/nav-macroexpand-unbalanced-form ()
  (lia-test--with "(foo (bar"
    (goto-char (point-max))
    (cl-letf (((symbol-function 'lia-nav--request) (lambda (&rest _) '(((ex . "parse error"))))))
      (should (or (condition-case nil (progn (lia-macroexpand) nil) (user-error t))
                  (condition-case nil (progn (lia-macroexpand) nil) (scan-error t)))))))

(ert-deftest lia-mode/nav-request-failure-is-user-error ()
  (cl-letf (((symbol-function 'lia-nav--conn) (lambda () 'c))
            ((symbol-function 'lia-client-request-sync) (lambda (&rest _) (error "boom"))))
    (should-error (lia-nav--request '((op . "x"))) :type 'user-error)))

(ert-deftest lia-mode/server-nav-edge-cases ()
  (skip-unless (executable-find "julia"))
  (let ((file (make-temp-file "lia-nav2" nil ".lia"
                              "(defgeneric area [s])\n(defmethod area [(s Int)] s)\n(defmethod area [(s String)] 0)\n(defmacro twice [x] `(do ,x ,x))\n(area 1)\n")))
    (unwind-protect
        (lia-mode-test--with-server
         (with-current-buffer (find-file-noselect file)
           (lia-load-file)
           (should (lia-mode-test--wait (lambda () (null lia--pending-evals)) 60))
           ;; several defmethods -> several definitions
           (let ((xs (xref-backend-definitions 'lia "area")))
             (should (>= (length xs) 2)))
           ;; M-. then M-, returns
           (goto-char (point-max)) (search-backward "(area 1)") (forward-char 2)
           (let ((origin (point)))
             (lia-find-definition)
             (when (> (length (xref-backend-definitions 'lia "area")) 1)
               (ignore-errors (xref-quit-and-goto-xref)))
             (xref-go-back)
             (should (= (point) origin)))
           ;; Julia function: no crash, no bogus location
           (should (listp (xref-backend-definitions 'lia "sqrt")))
           ;; nested macro expansion and invalid form
           (goto-char (point-max))
           (insert "(twice (twice 1))")
           (let ((pop-up-windows nil))
             (lia-macroexpand))
           (should (string-match-p "do" (with-current-buffer lia-macroexpand-buffer-name (buffer-string))))
           (goto-char (point-max))
           (insert "\n(twice")
           (should-error (let ((pop-up-windows nil)) (lia-macroexpand)))
           ;; unknown symbol
           (should-not (xref-backend-definitions 'lia "no-such-sym-zzz"))))
      (when-let* ((b (get-file-buffer file)))
        (with-current-buffer b (set-buffer-modified-p nil)) (kill-buffer b))
      (delete-file file))))
