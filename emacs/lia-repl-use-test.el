;;; lia-repl-use-test.el --- ERT tests of the real use of lia-repl -*- lexical-binding: t; -*-

;; emacs -Q --batch -L emacs -L PATH/TO/julia-mode -l emacs/lia-repl-use-test.el \
;;       -f ert-run-tests-batch-and-exit
;;
;; Multi-line input, typing ahead during an eval, the server dying in the
;; middle of an eval, Unicode on the wire, lia-connect with .lia-port, and the
;; Tab of the Emacs REPL against the one of src/repl.jl.  The first ones talk
;; to a fake server in Emacs (no julia); the Tab comparison needs julia.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'lia-client)
(require 'lia-repl)

(defconst lia-use--root
  (file-name-directory (directory-file-name
                        (file-name-directory (or load-file-name buffer-file-name)))))

;; ---- a fake server -----------------------------------------------------------

(cl-defstruct lia-use-server process port requests clients)

(defun lia-use--start-server ()
  "A TCP server on a free port; it records the requests (decoded) it gets."
  (let* ((srv (make-lia-use-server))
         (proc (make-network-process
                :name "lia-fake-server" :server t :noquery t
                :host "127.0.0.1" :service t :family 'ipv4
                :coding 'utf-8-unix
                :log (lambda (_s client _msg)
                       (push client (lia-use-server-clients srv)))
                :filter (lambda (_p chunk)
                          (dolist (line (split-string chunk "\n" t))
                            (setf (lia-use-server-requests srv)
                                  (append (lia-use-server-requests srv)
                                          (list (lia-client--decode line)))))))))
    (setf (lia-use-server-process srv) proc
          (lia-use-server-port srv) (process-contact proc :service))
    srv))

(defun lia-use--stop-server (srv)
  (dolist (c (lia-use-server-clients srv)) (when (process-live-p c) (delete-process c)))
  (delete-process (lia-use-server-process srv)))

(defun lia-use--wait (pred &optional seconds)
  (let ((deadline (+ (float-time) (or seconds 5))))
    (while (and (not (funcall pred)) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (funcall pred)))

(defun lia-use--client (srv)
  (lia-use--wait (lambda () (lia-use-server-clients srv)))
  (car (lia-use-server-clients srv)))

(defun lia-use--reply (srv string)
  "Sends STRING (already JSON lines) from the server to its client."
  (process-send-string (lia-use--client srv) string))

(defmacro lia-use--with-repl (&rest body)
  "Runs BODY in a REPL buffer connected to a fake server SRV (bound)."
  `(let* ((lia-repl-history-file nil)
          (srv (lia-use--start-server))
          (conn (lia-client-connect "127.0.0.1" (lia-use-server-port srv))))
     (unwind-protect
         (with-temp-buffer
           (lia-repl-mode)
           (lia-repl--show-prompt)
           (setq lia-repl--conn conn)
           ,@body)
       (lia-client-close conn)
       (lia-use--stop-server srv))))

;; /tmp itself may hold a stray .lia-port: do not look above the test project.
(defmacro lia-use--confined (dir &rest body)
  `(let ((orig (symbol-function 'locate-dominating-file)))
     (cl-letf (((symbol-function 'locate-dominating-file)
                (lambda (file name)
                  (let ((r (funcall orig file name)))
                    (and r (file-in-directory-p r ,dir) r)))))
       ,@body)))

(defun lia-use--text ()
  (buffer-substring-no-properties (point-min) (point-max)))

(defun lia-use--type (text)
  (goto-char (point-max))
  (insert text))

;; ---- multi-line input --------------------------------------------------------

(ert-deftest lia-use/multiline-input-is-sent-whole ()
  (lia-use--with-repl
   (lia-use--type "(defun f [x]")
   (lia-repl-return)
   (lia-use--type "(let [y (* x 2)]")
   (lia-repl-return)
   (lia-use--type "y))")
   (should-not lia-repl--eval-id)       ; nothing was sent while incomplete
   (lia-repl-return)
   (should lia-repl--eval-id)
   (should (lia-use--wait (lambda () (lia-use-server-requests srv))))
   (should (= 1 (length (lia-use-server-requests srv))))
   (let ((req (car (lia-use-server-requests srv))))
     (should (equal (alist-get 'op req) "eval"))
     (should (equal (alist-get 'code req)
                    "(defun f [x]\n  (let [y (* x 2)]\n    y))")))
   ;; the buffer shows the three lines after one prompt
   (should (string-match-p "\\`lia> (defun f \\[x\\]\n.*(let \\[y.*\n.*y))\n\\'" (lia-use--text)))))

(ert-deftest lia-use/multiline-history-entry-is-one-input ()
  (lia-use--with-repl
   (lia-use--type "(+ 1")
   (lia-repl-return)
   (lia-use--type "2)")
   (lia-repl-return)
   (funcall (lia-repl--eval-callback (current-buffer)) '((id . "1") (status "done")))
   (lia-repl-previous-input 1)
   (should (equal (lia-repl--input) "(+ 1\n   2)"))
   (should (lia-repl-input-complete-p (lia-repl--input)))))

(ert-deftest lia-use/blank-lines-in-incomplete-form-and-unbalanced-closer ()
  (lia-use--with-repl
   ;; a blank line inside an open form is part of it
   (lia-use--type "(list 1")
   (lia-repl-return)
   (lia-repl-return)
   (should-not lia-repl--eval-id)
   (lia-use--type "2)")
   (lia-repl-return)
   (should lia-repl--eval-id)
   (should (string-match-p "\n\n.*2)" (alist-get 'code (progn (lia-use--wait (lambda () (lia-use-server-requests srv)))
                                                              (car (lia-use-server-requests srv)))))))
  ;; an extra closer is sent (the server reports it), not swallowed
  (lia-use--with-repl
   (lia-use--type "1)")
   (lia-repl-return)
   (should lia-repl--eval-id)))

;; ---- typing ahead ------------------------------------------------------------

(ert-deftest lia-use/typing-ahead-during-eval ()
  (lia-use--with-repl
   (let ((cb (lia-repl--eval-callback (current-buffer))))
     (lia-use--type "(slow)")
     (lia-repl-return)
     (should lia-repl--eval-id)
     ;; the user types while it runs
     (lia-use--type "(next")
     (funcall cb '((id . "1") (out . "partial")))
     (funcall cb '((id . "1") (value . "42")))
     (funcall cb '((id . "1") (status "done")))
     (should-not lia-repl--eval-id)
     ;; output is before the prompt, typed text is the input of the new prompt
     (should (equal (lia-use--text) "lia> (slow)\npartial\n42\nlia> (next"))
     (should (equal (lia-repl--input) "(next"))
     ;; point stays at the end of what was typed; the user can go on typing
     (should (= (point) (point-max)))
     (insert " 1)")
     (should (equal (lia-repl--input) "(next 1)")))))

(ert-deftest lia-use/return-during-eval-is-refused-and-keeps-the-input ()
  (lia-use--with-repl
   (lia-use--type "(slow)")
   (lia-repl-return)
   (lia-use--type "(next)")
   (should-error (lia-repl-return) :type 'user-error)
   (should (equal (lia-repl--input) "(next)"))
   (should (= 1 (progn (lia-use--wait (lambda () (lia-use-server-requests srv)))
                       (length (lia-use-server-requests srv)))))
   ;; after the eval finishes, RET sends the typed-ahead form
   (funcall (lia-repl--eval-callback (current-buffer)) '((id . "1") (status "done")))
   (lia-repl-return)
   (should lia-repl--eval-id)
   (should (lia-use--wait (lambda () (= 2 (length (lia-use-server-requests srv))))))
   (should (equal (alist-get 'code (cadr (lia-use-server-requests srv))) "(next)"))))

(ert-deftest lia-use/typing-ahead-in-the-committed-input-is-refused ()
  (lia-use--with-repl
   (lia-use--type "(slow)")
   (lia-repl-return)
   (goto-char (point-min))
   (should-error (insert "x") :type 'text-read-only)
   (should (equal (lia-use--text) "lia> (slow)\n"))))

(ert-deftest lia-use/typed-ahead-incomplete-form-survives-output ()
  (lia-use--with-repl
   (lia-use--type "(slow)")
   (lia-repl-return)
   (lia-use--type "(defun f [x]")
   (lia-repl-return)                    ; refused? incomplete: a newline is allowed
   (lia-use--type "x)")
   (funcall (lia-repl--eval-callback (current-buffer)) '((id . "1") (err . "warn\n")))
   (funcall (lia-repl--eval-callback (current-buffer)) '((id . "1") (status "done")))
   (should (equal (lia-repl--input) "(defun f [x]\n  x)"))
   (should (lia-repl-input-complete-p (lia-repl--input)))))

;; ---- the server dies ---------------------------------------------------------

(ert-deftest lia-use/server-dies-in-the-middle-of-an-eval ()
  (lia-use--with-repl
   (lia-use--type "(sleep 30)")
   (lia-repl-return)
   (should lia-repl--eval-id)
   (should (lia-use--wait (lambda () (lia-use-server-requests srv))))
   (lia-use--reply srv "{\"id\":\"1\",\"out\":\"started\\n\"}\n")
   (should (lia-use--wait (lambda () (string-match-p "started" (lia-use--text)))))
   ;; the server goes away
   (delete-process (lia-use--client srv))
   (should (lia-use--wait (lambda () (null lia-repl--eval-id))))
   (let ((text (lia-use--text)))
     (should (string-match-p "started\n" text))
     (should (string-match-p "connection closed" text))
     (should (string-suffix-p "lia> " text)))
   (should-not (lia-client-live-p conn))
   ;; a new RET says why nothing happens, and keeps the input
   (lia-use--type "(+ 1 2)")
   (should-error (lia-repl-return) :type 'user-error)
   (should (equal (lia-repl--input) "(+ 1 2)"))
   (let ((inhibit-message t))
     (lia-repl-interrupt))))            ; nothing running: no error

(ert-deftest lia-use/server-dies-with-no-eval-running ()
  (lia-use--with-repl
   (delete-process (lia-use--client srv))
   (should (lia-use--wait (lambda () (not (lia-client-live-p conn)))))
   (should-not lia-repl--eval-id)
   (should (string-suffix-p "lia> " (lia-use--text)))
   (lia-use--type "(+ 1 2)")
   (should-error (lia-repl-return) :type 'user-error)))

(ert-deftest lia-use/server-dies-with-two-pending-requests ()
  (lia-use--with-repl
   (let (a b)
     (lia-client-send conn '((op . "eval") (code . "1")) (lambda (r) (push r a)))
     (lia-client-send conn '((op . "eval") (code . "2")) (lambda (r) (push r b)))
     (lia-use--wait (lambda () (= 2 (length (lia-use-server-requests srv)))))
     (delete-process (lia-use--client srv))
     (should (lia-use--wait (lambda () (and a b))))
     (should (lia-client-done-p (car a)))
     (should (lia-client-done-p (car b)))
     (should (zerop (hash-table-count (lia-client-conn-callbacks conn)))))))

(ert-deftest lia-use/interrupt-after-the-eval-finished ()
  (lia-use--with-repl
   (let ((inhibit-message t))
     (lia-repl-interrupt))
   (should-not lia-repl--eval-id)
   (should-not (lia-use-server-requests srv))))

;; ---- Unicode -----------------------------------------------------------------

(ert-deftest lia-use/unicode-goes-and-comes-back-intact ()
  (lia-use--with-repl
   (lia-use--type "(println \"αβγ → 日本語 😀\")")
   (lia-repl-return)
   (should (lia-use--wait (lambda () (lia-use-server-requests srv))))
   (should (equal (alist-get 'code (car (lia-use-server-requests srv)))
                  "(println \"αβγ → 日本語 😀\")"))
   (lia-use--reply srv "{\"id\":\"1\",\"out\":\"αβγ → 日本語 😀\\n\"}\n")
   (lia-use--reply srv "{\"id\":\"1\",\"value\":\"nothing\",\"status\":[\"done\"]}\n")
   (should (lia-use--wait (lambda () (null lia-repl--eval-id))))
   (should (string-match-p "^αβγ → 日本語 😀$" (lia-use--text)))))

(ert-deftest lia-use/unicode-split-between-bytes-and-escaped ()
  (lia-use--with-repl
   (lia-use--type "x")
   (lia-repl-return)
   (lia-use--wait (lambda () (lia-use-server-requests srv)))
   (let* ((line (encode-coding-string "{\"id\":\"1\",\"out\":\"aα😀b\"}\n" 'utf-8)))
     ;; cut in the middle of the two bytes of α
     (let ((proc (lia-use--client srv)))
       (set-process-coding-system proc 'binary 'binary)
       (process-send-string proc (substring line 0 (+ (string-search "\xce" line) 1)))
       (accept-process-output nil 0.2)
       (process-send-string proc (substring line (+ (string-search "\xce" line) 1)))))
   ;; JSON escapes: BMP and a surrogate pair
   (lia-use--reply srv "{\"id\":\"1\",\"out\":\"\\n\\u03b1\\ud83d\\ude00\\n\"}\n")
   (lia-use--reply srv "{\"id\":\"1\",\"status\":[\"done\"]}\n")
   (should (lia-use--wait (lambda () (null lia-repl--eval-id))))
   (should (string-match-p "aα😀b" (lia-use--text)))
   (should (string-match-p "^α😀$" (lia-use--text)))))

(ert-deftest lia-use/unicode-in-the-input-completeness ()
  (should (lia-repl-input-complete-p "(println \"(α\")"))
  (should-not (lia-repl-input-complete-p "(println \"α"))
  (should (lia-repl-input-complete-p "(def α 1)"))
  (should (lia-repl-input-complete-p "(def 😀 ?\\α)")))

(ert-deftest lia-use/unicode-history-file-roundtrip-multiline ()
  (let* ((file (make-temp-file "lia-history"))
         (lia-repl-history-file file))
    (unwind-protect
        (progn
          (with-temp-buffer
            (lia-repl-mode)
            (lia-repl--add-history "(def α\n  \"日本 😀\")")
            (lia-repl--write-history))
          (with-temp-buffer
            (lia-repl-mode)
            (should (equal (ring-elements lia-repl--history)
                           '("(def α\n  \"日本 😀\")")))))
      (delete-file file))))

;; ---- lia-connect and .lia-port -----------------------------------------------

(ert-deftest lia-use/port-from-file ()
  (let* ((dir (make-temp-file "lia-proj" t))
         (sub (expand-file-name "src/deep" dir)))
    (unwind-protect
        (progn
          (make-directory sub t)
          (let ((default-directory (file-name-as-directory sub)))
            (lia-use--confined dir (should-not (lia--port-from-file))))
          (with-temp-file (expand-file-name ".lia-port" dir) (insert "4242\n"))
          (let ((default-directory (file-name-as-directory sub)))
            (should (equal 4242 (lia--port-from-file))))
          ;; a file without newline, and with spaces
          (with-temp-file (expand-file-name ".lia-port" dir) (insert " 5151 "))
          (let ((default-directory (file-name-as-directory sub)))
            (should (equal 5151 (lia--port-from-file)))))
      (delete-directory dir t))))

(ert-deftest lia-use/connect-uses-the-port-file-as-default ()
  (let* ((srv (lia-use--start-server))
         (dir (make-temp-file "lia-proj" t))
         (lia-repl-history-file nil)
         (asked nil))
    (unwind-protect
        (progn
          (with-temp-file (expand-file-name ".lia-port" dir)
            (insert (format "%s\n" (lia-use-server-port srv))))
          (let ((default-directory (file-name-as-directory dir)))
            (cl-letf (((symbol-function 'read-string) (lambda (_p &optional init &rest _) init))
                      ((symbol-function 'read-number)
                       (lambda (_p &optional default &rest _) (setq asked default) default))
                      ((symbol-function 'pop-to-buffer) #'ignore))
              (call-interactively #'lia-connect)))
          (should (equal asked (lia-use-server-port srv)))
          (should (lia-client-live-p lia-client-current))
          (with-current-buffer lia-repl-buffer-name
            (should (string-match-p (format "connected to Lia on 127.0.0.1:%s"
                                            (lia-use-server-port srv))
                                    (lia-use--text)))
            (should (string-suffix-p "lia> " (lia-use--text)))))
      (lia-client-close lia-client-current)
      (when (get-buffer lia-repl-buffer-name)
        (let ((kill-buffer-query-functions nil)) (kill-buffer lia-repl-buffer-name)))
      (lia-use--stop-server srv)
      (delete-directory dir t))))

(ert-deftest lia-use/connect-without-port-file-has-no-default ()
  (let* ((dir (make-temp-file "lia-proj" t)) (asked :unset))
    (unwind-protect
        (let ((default-directory (file-name-as-directory dir)))
          (cl-letf (((symbol-function 'read-string) (lambda (_p &optional init &rest _) init))
                    ((symbol-function 'read-number)
                     (lambda (_p &optional default &rest _) (setq asked default) (error "stop"))))
            (lia-use--confined dir
              (should-error (call-interactively #'lia-connect))))
          (should (null asked)))
      (delete-directory dir t))))

(ert-deftest lia-use/connect-to-a-dead-port-fails-cleanly ()
  (let* ((srv (lia-use--start-server))
         (port (lia-use-server-port srv)))
    (lia-use--stop-server srv)
    (should-error (lia-connect "127.0.0.1" port))
    (should-not (get-buffer-process lia-repl-buffer-name))))

;; ---- Tab: Emacs REPL vs src/repl.jl ------------------------------------------

(defconst lia-use--tab-cases
  '("\\alpha" "(+ \\alpha" "(f \\beta" "[\\gamma" "\"\\delta" "x\\mu"
    "\\alpha\\beta" "\\" "\\nonexistentname" "(a) \\pi" "\\:smile:" "\\:smi" "a\\\tb" "\\a;b" "\\_1")
  "Text before the cursor.")

(defun lia-use--emacs-tab (before)
  "BEFORE after Tab in the Emacs REPL, or `ambiguous'/`unchanged'."
  (let ((lia-repl-history-file nil) (completion-in-region-function
                                     (lambda (&rest _) (throw 'ambiguous 'ambiguous))))
    (with-temp-buffer
      (lia-repl-mode)
      (lia-repl--show-prompt)
      (goto-char (point-max))
      (insert before)
      (let ((r (catch 'ambiguous (lia-repl-tab) nil)))
        (cond (r r)
              ((equal (lia-repl--input) before) 'unchanged)
              (t (lia-repl--input)))))))

(defun lia-use--julia-tabs (cases)
  "For each of CASES, what src/repl.jl does: the new text, `ambiguous' or `unchanged'."
  (let* ((script "using Lia
for line in eachline(stdin)
    before = replace(line, \"\\\\t\" => \"\\t\")
    cands, tok = Lia.latex_completions(before)
    println(isempty(cands) ? \"unchanged\" : length(cands) == 1 ?
            \"=\" * before[1:end-lastindex(tok)+0] * cands[1] : \"ambiguous\")
end")
         (input (mapconcat (lambda (c) (replace-regexp-in-string "\t" "\\\\t" c)) cases "\n")))
    (with-temp-buffer
      (insert input "\n")
      (let ((default-directory lia-use--root)
            (out (generate-new-buffer " *julia-tab*")))
        (unwind-protect
            (progn
              (call-process-region (point-min) (point-max) "julia" nil out nil
                                   "--startup-file=no" "--project=." "-e" script)
              (mapcar (lambda (l)
                        (cond ((equal l "unchanged") 'unchanged)
                              ((equal l "ambiguous") 'ambiguous)
                              (t (substring l 1))))
                      (split-string (with-current-buffer out (buffer-string)) "\n" t)))
          (kill-buffer out))))))

(ert-deftest lia-use/tab-agrees-with-the-terminal-repl ()
  (skip-unless (executable-find "julia"))
  (skip-unless (lia-latex-table))
  (let ((julia (lia-use--julia-tabs lia-use--tab-cases)))
    (should (= (length julia) (length lia-use--tab-cases)))
    (cl-loop for case in lia-use--tab-cases
             for j in julia
             do (let ((e (lia-use--emacs-tab case)))
                  (should (equal (list case e) (list case j)))))))

;; For a prefix with a single completion the terminal REPL completes the
;; name (\varepsilo -> \varepsilon, a second Tab gives ε); so does the Emacs REPL.
(ert-deftest lia-use/tab-prefix-with-one-completion-like-the-terminal-repl ()
  (skip-unless (executable-find "julia"))
  (skip-unless (lia-latex-table))
  (should (equal (lia-use--emacs-tab "\\varepsilo")
                 (car (lia-use--julia-tabs '("\\varepsilo"))))))

(ert-deftest lia-use/tab-emoji-like-the-terminal-repl ()
  "src/repl.jl completes \\:smile: (emoji_symbols); so should the Emacs REPL."
  (skip-unless (executable-find "julia"))
  (skip-unless (lia-latex-table))
  (should (equal (lia-use--emacs-tab "\\:smile:")
                 (car (lia-use--julia-tabs '("\\:smile:"))))))

(provide 'lia-repl-use-test)
;;; lia-repl-use-test.el ends here
