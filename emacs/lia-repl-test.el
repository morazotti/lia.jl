;;; lia-repl-test.el --- ERT tests for lia-client and lia-repl -*- lexical-binding: t; -*-

;; emacs -Q --batch -L emacs -L PATH/TO/julia-mode -l emacs/lia-repl-test.el \
;;       -f ert-run-tests-batch-and-exit
;;
;; Without julia-mode on the load-path the LaTeX tests are skipped.  The
;; integration tests start bin/lia --server (they need julia; a few seconds).

;;; Code:

(require 'ert)
(require 'lia-client)
(require 'lia-repl)

(defconst lia-test--root
  (file-name-directory (directory-file-name
                        (file-name-directory (or load-file-name buffer-file-name)))))

(defmacro lia-test--with-repl (&rest body)
  "Runs BODY in a fresh *lia-repl*-like buffer with no connection nor history file."
  `(let ((lia-repl-history-file nil))
     (with-temp-buffer
       (lia-repl-mode)
       (lia-repl--show-prompt)
       ,@body)))

;; ---- client ------------------------------------------------------------------

(ert-deftest lia-client/encode-decode ()
  (let ((line (lia-client--encode '((id . "1") (op . "eval") (code . "(+ 1 2) \"α\"")))))
    (should (string-suffix-p "\n" line))
    (should-not (string-match-p "\n" (substring line 0 -1)))
    (let ((back (lia-client--decode line)))
      (should (equal (alist-get 'code back) "(+ 1 2) \"α\""))
      (should (equal (alist-get 'op back) "eval")))))

(ert-deftest lia-client/filter-splits-lines-and-dispatches-by-id ()
  (let ((conn (lia-client--make-conn)) (got1 nil) (got2 nil))
    (puthash "1" (lambda (r) (push r got1)) (lia-client-conn-callbacks conn))
    (puthash "2" (lambda (r) (push r got2)) (lia-client-conn-callbacks conn))
    ;; a message cut in the middle, two in one chunk, a unicode value
    (lia-client--filter conn "{\"id\":\"1\",\"out\":\"oi\\n\"}\n{\"id\":\"2\",\"val")
    (should (= 1 (length got1)))
    (should (null got2))
    (lia-client--filter conn "ue\":\"α\"}\n{\"id\":\"1\",\"status\":[\"done\"]}\n")
    (should (equal (alist-get 'out (car (last got1))) "oi\n"))
    (should (lia-client-done-p (car got1)))
    (should (equal (alist-get 'value (car got2)) "α"))
    ;; a finished request forgets its callback; a running one keeps it
    (should-not (gethash "1" (lia-client-conn-callbacks conn)))
    (should (gethash "2" (lia-client-conn-callbacks conn)))))

(ert-deftest lia-client/bad-line-does-not-break-the-filter ()
  (let ((conn (lia-client--make-conn)) (got nil))
    (puthash "1" (lambda (r) (push r got)) (lia-client-conn-callbacks conn))
    (let ((inhibit-message t))
      (lia-client--filter conn "not json\n{\"id\":\"1\",\"value\":\"3\",\"status\":[\"done\"]}\n"))
    (should (equal (alist-get 'value (car got)) "3"))))

;; ---- REPL buffer -------------------------------------------------------------

(ert-deftest lia-repl/input-complete ()
  (should (lia-repl-input-complete-p "(+ 1 2)"))
  (should (lia-repl-input-complete-p "x"))
  (should (lia-repl-input-complete-p ""))
  (should-not (lia-repl-input-complete-p "(+ 1"))
  (should-not (lia-repl-input-complete-p "(let [x"))
  (should-not (lia-repl-input-complete-p "\"abc"))
  (should (lia-repl-input-complete-p "(f \"(\") ; (")))

(ert-deftest lia-repl/shows-value-output-and-error-apart ()
  (lia-test--with-repl
   (let ((cb (lia-repl--eval-callback (current-buffer))))
     (goto-char (point-max))
     (insert "(f)")
     (lia-repl--commit-input)                   ; as RET does
     (funcall cb '((id . "1") (out . "oi\n")))
     (funcall cb '((id . "1") (value . "3")))
     (funcall cb '((id . "1") (ex . "UndefVarError: x") (line . 1) (column . 1) (file . "")))
     (funcall cb '((id . "1") (status "done" "error")))
     (should (equal (buffer-substring-no-properties (point-min) (point-max))
                    "lia> (f)\noi\n3\nREPL:1:1: UndefVarError: x\nlia> "))
     (goto-char (point-min))
     (search-forward "3")
     (should (eq (get-text-property (1- (point)) 'face) 'lia-repl-value-face))
     (search-forward "Undef")
     (should (eq (get-text-property (point) 'face) 'lia-repl-error-face)))))

(ert-deftest lia-repl/output-while-prompt-goes-before-it ()
  (lia-test--with-repl
   (goto-char (point-max))
   (insert "(+ 1")
   (lia-repl--insert "late")
   (should (equal (buffer-substring-no-properties (point-min) (point-max))
                  "late\nlia> (+ 1"))
   (should (equal (lia-repl--input) "(+ 1"))))

(ert-deftest lia-repl/return-on-incomplete-input-inserts-newline ()
  (lia-test--with-repl
   (goto-char (point-max))
   (insert "(defun f [x]")
   (lia-repl-return)
   (should (equal (lia-repl--input) "(defun f [x]\n  "))
   (should-not lia-repl--eval-id)))

(ert-deftest lia-repl/history ()
  (lia-test--with-repl
   (lia-repl--add-history "(a)")
   (lia-repl--add-history "(b)")
   (lia-repl--add-history "(b)")              ; duplicates are not kept
   (goto-char (point-max))
   (insert "draft")
   (lia-repl-previous-input 1)
   (should (equal (lia-repl--input) "(b)"))
   (lia-repl-previous-input 1)
   (should (equal (lia-repl--input) "(a)"))
   (should-error (lia-repl-previous-input 1) :type 'user-error)
   (lia-repl-next-input 1)
   (lia-repl-next-input 1)
   (should (equal (lia-repl--input) "draft"))))

(ert-deftest lia-repl/history-file ()
  (let* ((file (make-temp-file "lia-history"))
         (lia-repl-history-file file))
    (unwind-protect
        (progn
          (with-temp-buffer
            (lia-repl-mode)
            (lia-repl--add-history "(old)")
            (lia-repl--add-history "(new \"α\")")
            (lia-repl--write-history))
          (with-temp-buffer
            (lia-repl-mode)
            (should (equal (ring-elements lia-repl--history) '("(new \"α\")" "(old)")))))
      (delete-file file))))

(ert-deftest lia-repl/prompt-is-read-only ()
  (lia-test--with-repl
   (goto-char (point-min))
   (should-error (insert "x") :type 'text-read-only)
   (goto-char (point-max))
   (insert "x")
   (should (equal (lia-repl--input) "x"))))

;; ---- LaTeX Tab ---------------------------------------------------------------

(ert-deftest lia-repl/latex-tab ()
  (skip-unless (lia-latex-table))
  (lia-test--with-repl
   (goto-char (point-max))
   (insert "(+ \\alpha")
   (lia-repl-tab)
   (should (equal (lia-repl--input) "(+ α"))
   ;; a prefix with one completion
   (insert " \\varepsilo")
   (lia-repl-tab)
   (should (equal (lia-repl--input) "(+ α \\varepsilon"))
   (lia-repl-tab)
   (should (equal (lia-repl--input) "(+ α ε"))
   ;; the same token rule as src/repl.jl: it stops at ( and spaces
   (insert " (\\beta")
   (lia-repl-tab)
   (should (equal (lia-repl--input) "(+ α ε (β"))))

(ert-deftest lia-repl/tab-without-latex-indents ()
  (lia-test--with-repl
   (goto-char (point-max))
   (insert "(defun f [x]\n(g x)")
   (lia-repl-tab)
   (should (equal (lia-repl--input) "(defun f [x]\n  (g x)"))))

;; ---- with a real server ------------------------------------------------------

(defun lia-test--wait (pred &optional seconds)
  (let ((deadline (+ (float-time) (or seconds 120))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.1))
    (funcall pred)))

(defun lia-test--stop (conn proc)
  "Closes CONN and stops the server PROC with SIGINT (it removes .lia-port)."
  (if conn (lia-client-close conn) (interrupt-process proc))
  ;; a SIGINT right after the first connection can be lost (docs/server.md)
  (unless (lia-test--wait (lambda () (not (process-live-p proc))) 5)
    (interrupt-process proc)
    (lia-test--wait (lambda () (not (process-live-p proc))) 5))
  (when (process-live-p proc)
    (delete-process proc)
    (delete-file (expand-file-name ".lia-port" lia-test--root))))

(defun lia-test--eval-in-repl (code)
  (goto-char (point-max))
  (insert code)
  (lia-repl-return)
  (should (lia-test--wait (lambda () (null lia-repl--eval-id)) 60)))

(ert-deftest lia-repl/jack-in-and-eval ()
  (skip-unless (executable-find "julia"))
  (let* ((lia-program (expand-file-name "bin/lia" lia-test--root))
         (lia-repl-history-file nil)
         (default-directory lia-test--root)
         (conn nil)
         (proc (lia-jack-in (lambda (c) (setq conn c)))))
    (unwind-protect
        (progn
          (should (lia-test--wait (lambda () conn)))
          (should (eq conn lia-client-current))
          ;; synchronous request
          (let ((rs (lia-client-request-sync conn '((op . "describe")))))
            (should (equal 1 (alist-get 'protocol (car (last rs))))))
          (save-window-excursion
            (with-current-buffer (lia-repl-open conn)
              (lia-test--eval-in-repl "(+ 1 2)")
              (lia-test--eval-in-repl "(* *1 10)")
              (lia-test--eval-in-repl "(println \"oi α\")")
              (lia-test--eval-in-repl "nao-existe")
              (lia-test--eval-in-repl "*e")
              (let ((text (buffer-substring-no-properties (point-min) (point-max))))
                (should (string-match-p "lia> (\\+ 1 2)\n3\n" text))
                (should (string-match-p "lia> (\\* \\*1 10)\n30\n" text))
                (should (string-match-p "lia> (println \"oi α\")\noi α\n" text))
                (should (string-match-p "lia> nao-existe\nREPL:1:1: " text))
                (should (string-suffix-p "lia> " text))))))
      (lia-test--stop conn proc)
      (when (get-buffer lia-repl-buffer-name)
        (let ((kill-buffer-query-functions nil)) (kill-buffer lia-repl-buffer-name))))))

(ert-deftest lia-repl/interrupt ()
  (skip-unless (executable-find "julia"))
  (let* ((lia-program (expand-file-name "bin/lia" lia-test--root))
         (lia-repl-history-file nil)
         (default-directory lia-test--root)
         (conn nil)
         (proc (lia-jack-in (lambda (c) (setq conn c)))))
    (unwind-protect
        (progn
          (should (lia-test--wait (lambda () conn)))
          (save-window-excursion
            (with-current-buffer (lia-repl-open conn)
              (goto-char (point-max))
              (insert "(sleep 30)")
              (lia-repl-return)
              (should lia-repl--eval-id)
              (sleep-for 1)
              (lia-repl-interrupt)
              (should (lia-test--wait (lambda () (null lia-repl--eval-id)) 10))
              (should (string-match-p "; interrupted\nlia> $"
                                      (buffer-substring-no-properties (point-min) (point-max)))))))
      (lia-test--stop conn proc)
      (when (get-buffer lia-repl-buffer-name)
        (let ((kill-buffer-query-functions nil)) (kill-buffer lia-repl-buffer-name))))))

(ert-deftest lia-repl/restart-gives-a-new-session ()
  (skip-unless (executable-find "julia"))
  (let* ((lia-program (expand-file-name "bin/lia" lia-test--root))
         (lia-repl-history-file nil)
         (default-directory lia-test--root)
         (conn nil) (conn2 nil)
         (proc (lia-jack-in (lambda (c) (setq conn c)))))
    (unwind-protect
        (progn
          (should (lia-test--wait (lambda () conn)))
          (save-window-excursion
            (with-current-buffer (lia-repl-open conn)
              (lia-test--eval-in-repl "(def survivor 42)")
              (lia-test--eval-in-repl "survivor")
              (should (string-match-p "lia> survivor\n42\n"
                                      (buffer-substring-no-properties (point-min) (point-max)))))
            (setq proc (lia-restart-repl (lambda (c) (setq conn2 c) (lia-repl-open c))))
            (should (lia-test--wait (lambda () conn2)))
            (should-not (eq conn conn2))
            (should-not (lia-client-live-p conn))
            (with-current-buffer lia-repl-buffer-name
              (lia-test--eval-in-repl "survivor")
              (let ((text (buffer-substring-no-properties (point-min) (point-max))))
                (should (string-match-p "; restarting Lia\n; connected to Lia on " text))
                ;; the history of the buffer is kept, the session is new: survivor is gone
                (should (string-match-p "lia> survivor\n42\n" text))
                  (should (string-match-p "; restarting Lia\n; connected to Lia on [^\n]*\nlia> survivor\nREPL:1:1: " text))
                (should (string-suffix-p "lia> " text))))))
      (lia-test--stop conn2 proc)
      (when (get-buffer lia-repl-buffer-name)
        (let ((kill-buffer-query-functions nil)) (kill-buffer lia-repl-buffer-name))))))

(ert-deftest lia-repl/restart-refuses-a-server-it-did-not-start ()
  (let* ((p (make-pipe-process :name "lia-test-remote" :noquery t))
         (conn (lia-client--make-conn :process p))
         (lia-client-current conn))
    (unwind-protect
        (should-error (lia-restart-repl) :type 'user-error)
      (delete-process p))))

(ert-deftest lia-repl/restart-without-a-connection-is-a-jack-in ()
  (let ((lia-client-current nil) (called nil))
    (cl-letf (((symbol-function 'lia-jack-in) (lambda (&optional _cb) (setq called t) 'proc)))
      (should (eq 'proc (lia-restart-repl)))
      (should called))))

;;; lia-repl-test.el ends here
