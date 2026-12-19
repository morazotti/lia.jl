;;; lia-complete-real-test.el --- lia-symbol-capf against a real server -*- lexical-binding: t; -*-

;; emacs -Q --batch -L emacs -L PATH/TO/julia-mode -l emacs/lia-complete-real-test.el \
;;       -f ert-run-tests-batch-and-exit
;; Starts `lia --server' (needs julia; the tests are skipped without it).

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'lia-mode)
(require 'lia-repl)

(defconst lia-complete-real--root
  (file-name-directory (directory-file-name
                        (file-name-directory (or load-file-name buffer-file-name)))))

(defun lia-complete-real--start ()
  "Starts the server; returns (PROC . CONN)."
  (let* ((default-directory lia-complete-real--root)
         (buf (generate-new-buffer " *lia-real-server*"))
         (proc (make-process :name "lia-real" :buffer buf :noquery t
                             :command (list (expand-file-name "bin/lia" lia-complete-real--root)
                                            "--server")))
         (deadline (+ (float-time) 120)) port)
    (while (and (not port) (< (float-time) deadline))
      (accept-process-output proc 0.2)
      (with-current-buffer buf
        (goto-char (point-min))
        (when (re-search-forward "listening on [0-9.]+:\\([0-9]+\\)" nil t)
          (setq port (string-to-number (match-string 1))))))
    (unless port (delete-process proc) (error "server did not start"))
    (cons proc (lia-client-connect "127.0.0.1" port))))

(defun lia-complete-real--names (text)
  (with-temp-buffer
    (insert text) (lia-mode)
    (let ((r (lia-symbol-capf)))
      (and r (mapcar #'substring-no-properties (nth 2 r))))))

(defmacro lia-complete-real--with-server (conn &rest body)
  "Runs BODY with CONN bound to a connection to a real server."
  (declare (indent 1))
  `(let* ((srv (lia-complete-real--start))
          (,conn (cdr srv))
          (lia-client-current ,conn)
          (lia-complete--cache nil)
          (lia-complete-timeout 5))
     (unwind-protect (progn ,@body)
       (lia-client-close ,conn)
       (delete-process (car srv)))))

(ert-deftest lia-complete-real/sqr-completes-sqrt ()
  (skip-unless (executable-find "julia"))
  (lia-complete-real--with-server _conn
    (should (member "sqrt" (lia-complete-real--names "(sqr")))))

(ert-deftest lia-complete-real/cache-invalidated-after-eval ()
  (skip-unless (executable-find "julia"))
  (lia-complete-real--with-server conn
    (should-not (lia-complete-real--names "(zzqa"))
    (lia-client-request-sync conn '((op . "eval") (code . "(defun zzqa (x) x)")))
    (should-not (lia-complete-real--names "(zzqa")) ; stale until invalidated
    (lia-complete-invalidate)
    (should (member "zzqa" (lia-complete-real--names "(zzqa")))))

(ert-deftest lia-complete-real/defined-name-with-hyphen ()
  "A name the session defines is completed as the user writes it (kebab-case)."
  (skip-unless (executable-find "julia"))
  (lia-complete-real--with-server conn
    (lia-client-request-sync conn '((op . "eval") (code . "(defun zzq-foo (x) x)")))
    (should (member "zzq-foo" (lia-complete-real--names "(zzq-")))))


(ert-deftest lia-complete-real/julia-prefix-and-limit ()
  (skip-unless (executable-find "julia"))
  (lia-complete-real--with-server _conn
    (should (member "println" (lia-complete-real--names "(printl")))
    (let ((lia-complete-limit 3) (lia-complete--cache nil))
      (should (<= (length (lia-complete-real--names "(s")) 3)))))

(ert-deftest lia-complete-real/latex-and-nothing-for-unknown ()
  (skip-unless (executable-find "julia"))
  (lia-complete-real--with-server _conn
    (should-not (lia-complete-real--names "(zzqnothing"))
    (with-temp-buffer
      (insert "(f \\alp") (lia-mode)
      (should (lia-latex-capf)))))

(ert-deftest lia-complete-real/eldoc-unknown-symbol-silent ()
  (skip-unless (executable-find "julia"))
  (lia-complete-real--with-server conn
    (should-not (lia-complete-real--eldoc conn "(zzq-undefined-thing "))))

(ert-deftest lia-complete-real/server-killed ()
  (skip-unless (executable-find "julia"))
  (lia-complete-real--with-server conn
    (should (member "sqrt" (lia-complete-real--names "(sqr")))
    (delete-process (car srv))
    (accept-process-output nil 0.5)
    (lia-complete-invalidate)
    (let ((lia-complete-timeout 1))
      (should-not (lia-complete-real--names "(sqr"))
      (should-not (lia-complete-real--eldoc conn "(sqrt ")))))

(provide 'lia-complete-real-test)
;;; lia-complete-real-test.el ends here

(defun lia-complete-real--eldoc (conn text)
  "Eldoc string for the end of TEXT, waiting for the async answer."
  (let ((lia-client-current conn) out)
    (with-temp-buffer
      (insert text) (lia-mode)
      (lia-eldoc-function (lambda (s &rest _) (setq out s)))
      (let ((d (+ (float-time) 10)))
        (while (and (not out) (< (float-time) d))
          (accept-process-output nil 0.05))))
    (and out (substring-no-properties out))))

(ert-deftest lia-complete-real/eldoc-arglist ()
  (lia-complete-real--with-server conn
    (let ((lia-client-current conn))
      (lia-client-request-sync conn '((op . "eval") (code . "(defun zzq-add (a b) \"adds\" (+ a b))") (file . "/tmp/zzq.lia") (line . 1)) 30))
    (should (equal (lia-complete-real--eldoc conn "(zzq-add 1 ") "zzq-add (a b)"))
    (should (string-prefix-p "sqrt(" (lia-complete-real--eldoc conn "(sqrt ")))))

(ert-deftest lia-complete-real/describe-symbol-full-doc ()
  (lia-complete-real--with-server conn
    (let ((lia-client-current conn))
      (lia-client-request-sync conn '((op . "eval") (code . "(defun zzq-twice (x) \"doubles x\" (* 2 x))") (file . "/tmp/zzq2.lia") (line . 1)) 30)
      (lia-describe-symbol "zzq-twice")
      (with-current-buffer "*lia-doc*"
        (should (string-match-p "zzq-twice" (buffer-string)))
        (should (string-match-p "doubles x" (buffer-string))))
      (lia-describe-symbol "sqrt")
      (with-current-buffer "*lia-doc*"
        (should (string-match-p "sqrt" (buffer-string)))))))
