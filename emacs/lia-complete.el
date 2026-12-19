;;; lia-complete.el --- Completion of Lia symbols and Julia functions -*- lexical-binding: t; -*-

;; `lia-symbol-capf' asks the server (op `complete', docs/server.md) for the
;; names that start with the symbol before point: special forms, macros,
;; names defined in the session, Lia core and Julia functions.  The request is
;; synchronous with a short timeout; the answers are cached by prefix and the
;; cache is dropped when an eval or load-file ends (`lia-complete-invalidate').
;; Without a live connection it does nothing (it never starts a server), so
;; only `lia-latex-capf' and `dabbrev-capf' (words of the buffer) are left.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'eldoc)
(require 'lia-common)
(require 'lia-client)

(defvar lia-repl--conn)

(defcustom lia-complete-timeout 0.3
  "Seconds to wait for the server's answer to a `complete' request."
  :type 'number :group 'lia)

(defcustom lia-complete-limit 200
  "Maximum number of candidates asked of the server."
  :type 'integer :group 'lia)

(defcustom lia-complete-backoff 5
  "Seconds without asking the server again after a `complete' request timed out.
A busy server (an eval running) would otherwise block Emacs for
`lia-complete-timeout' at every keystroke."
  :type 'number :group 'lia)

(defvar lia-complete--down nil
  "Cons (CONN . TIME) of the last timeout of a `complete' request.")

(defvar lia-complete--cache nil
  "Cons (CONN . TABLE): TABLE maps a prefix to its candidates (strings).")

(defvar lia-complete--doc-cache nil
  "Cons (CONN . TABLE): TABLE maps a symbol to its `doc' response (alist).")

(defvar lia-complete--doc-pending nil
  "Symbols with a `doc' request in flight (not asked again meanwhile).")

(defun lia-complete-invalidate (&rest _)
  "Forgets the cached candidates and docs (names may have been defined)."
  (setq lia-complete--cache nil
        lia-complete--doc-cache nil
        lia-complete--doc-pending nil
        lia-complete--down nil))      ; an eval ended: the server is free again

(defun lia-complete--conn ()
  "The live connection for this buffer, or nil."
  (let ((c (or (and (boundp 'lia-repl--conn) lia-repl--conn) lia-client-current)))
    (and (lia-client-live-p c) c)))

(defun lia-complete--bounds ()
  "(BEG . END) of the Lia symbol before point, or nil.
-, !, ? and . are part of the name; a \\ token is left to `lia-latex-capf'."
  (let ((end (point))
        (beg (save-excursion (skip-chars-backward "^][ \t\n(){}\"'`,;") (point))))
    (and (< beg end)
         (not (string-match-p "\\\\" (buffer-substring-no-properties beg end)))
         (cons beg end))))

(cl-defun lia-complete--candidates (conn prefix)
  "Candidates for PREFIX from CONN (cached); nil if the server does not answer."
  (unless (and lia-complete--cache (eq (car lia-complete--cache) conn))
    (setq lia-complete--cache (cons conn (make-hash-table :test #'equal))))
  (let ((table (cdr lia-complete--cache)))
    (pcase (gethash prefix table 'miss)
      ('miss
       (when (and lia-complete--down (eq (car lia-complete--down) conn)
                  (< (- (float-time) (cdr lia-complete--down)) lia-complete-backoff))
         (cl-return-from lia-complete--candidates nil))
       (condition-case nil
           (let* ((resp (lia-client-request-sync
                         conn `((op . "complete") (prefix . ,prefix)
                                (limit . ,lia-complete-limit))
                         lia-complete-timeout))
                  (items (cl-some (lambda (r) (alist-get 'completions r)) resp))
                  (cands (mapcar (lambda (it)
                                   (propertize (alist-get 'candidate it)
                                               'lia-type (alist-get 'type it)))
                                 items)))
             (puthash prefix cands table)
             cands)
         (error (setq lia-complete--down (cons conn (float-time)))
                nil)))
      (cands cands))))

(defun lia-complete--annotation (cand)
  (when-let* ((type (get-text-property 0 'lia-type cand)))
    (concat " " type)))

(defun lia-complete--kind (cand)
  (pcase (get-text-property 0 'lia-type cand)
    ("function" 'function)
    ("macro" 'macro)
    ("special-form" 'keyword)
    ("variable" 'variable)
    ("type" 'class)
    ("module" 'module)
    (_ nil)))

(defun lia-symbol-capf ()
  "`completion-at-point' function for Lia symbols and Julia functions."
  (when-let* ((conn (lia-complete--conn))
              (b (lia-complete--bounds))
              (cands (lia-complete--candidates
                      conn (buffer-substring-no-properties (car b) (cdr b)))))
    (list (car b) (cdr b) cands
          :exclusive 'no
          :annotation-function #'lia-complete--annotation
          :company-kind #'lia-complete--kind)))

;;;; Eldoc and lia-describe-symbol (op `doc')

(defun lia-complete--doc-table (conn)
  (unless (and lia-complete--doc-cache (eq (car lia-complete--doc-cache) conn))
    (setq lia-complete--doc-pending nil
          lia-complete--doc-cache (cons conn (make-hash-table :test #'equal))))
  (cdr lia-complete--doc-cache))

(defun lia-complete--doc-async (conn symbol callback)
  "Calls CALLBACK with the `doc' response for SYMBOL: at once if cached,
otherwise when the server answers (never blocks)."
  (let ((table (lia-complete--doc-table conn)))
    (pcase (gethash symbol table 'miss)
      ('miss
       (unless (member symbol lia-complete--doc-pending)
         (push symbol lia-complete--doc-pending)
         (lia-client-send
          conn `((op . "doc") (symbol . ,symbol))
          (lambda (r)
            (when (or (lia-client-done-p r) (assq 'found r))
              (setq lia-complete--doc-pending (delete symbol lia-complete--doc-pending)))
            (when (assq 'found r)
              (puthash symbol r table)
              (funcall callback r))))))
      (r (funcall callback r)))))

(defun lia-complete--context ()
  "(SYMBOL . ARG-INDEX) at point, or nil.
SYMBOL is the head of the innermost list around point, ARG-INDEX the
position of the argument being typed (0 on the head itself); outside a
list, the symbol under point."
  (save-excursion
    (let* ((here (point))
           (open (nth 1 (syntax-ppss)))
           (stop "^][ \t\n(){}\"'`,;"))
      (if (not (and open (eq (char-after open) ?\()))
          (let ((beg (progn (skip-chars-backward stop) (point)))
                (end (progn (skip-chars-forward stop) (point))))
            (when (< beg end)
              (cons (buffer-substring-no-properties beg end) 0)))
        (goto-char (1+ open))
        (skip-chars-forward " \t\n")
        (let* ((beg (point))
               (end (progn (skip-chars-forward stop) (point)))
               (sym (buffer-substring-no-properties beg end))
               (n 0))
          (when (and (> end beg) (not (string-match-p "\\\\" sym)))
            (if (>= here end)
                (condition-case nil
                    (progn
                      (skip-chars-forward " \t\n")
                      (while (and (< (point) here) (not (eq (char-after) ?\))))
                        (forward-sexp 1)
                        (when (< (point) here) (cl-incf n))
                        (skip-chars-forward " \t\n")))
                  (scan-error nil))
              (setq n -1))
            (cons sym (if (< n 0) 0 (1+ n)))))))))

(defun lia-complete--format-signature (name arglist index)
  "\"NAME (ARGS...)\" with the argument at INDEX (1-based) in bold."
  (cond
   ((string-match-p "\\`(" arglist)
    (let* ((inner (substring arglist 1 (and (string-suffix-p ")" arglist) -1)))
           (parts (split-string inner "[ \t\n]+" t))
           (cur (and (> index 0) (min (1- index) (1- (length parts)))))
           (rest-pos (cl-position-if (lambda (p) (member p '("&rest" "&body"))) parts)))
      (when (and rest-pos cur (> cur (1+ rest-pos))) (setq cur (1+ rest-pos)))
      (concat (propertize name 'face 'font-lock-function-name-face) " ("
              (string-join
               (cl-loop for p in parts for i from 0
                        collect (if (eql i cur) (propertize p 'face 'eldoc-highlight-function-argument) p))
               " ")
              ")")))
   (t (let ((sig (car (split-string arglist " @ "))))
        (propertize sig 'face 'font-lock-function-name-face)))))

(defun lia-eldoc-function (callback &rest _)
  "`eldoc-documentation-functions' member: signature of the head of the form.
Asynchronous (the answer is cached by symbol); silent without a connection."
  (when-let* ((conn (lia-complete--conn))
              (ctx (lia-complete--context)))
    (let ((name (car ctx)) (index (cdr ctx)))
      (lia-complete--doc-async
       conn name
       (lambda (r)
         (when-let* (((eq (alist-get 'found r) t))
                     (arglists (alist-get 'arglist r))
                     ((consp (append arglists nil))))
           (funcall callback
                    (lia-complete--format-signature
                     name (car (append arglists nil)) index)
                    :thing name))))
      t)))

(defun lia-describe-symbol (symbol)
  "Shows the full documentation of SYMBOL in a help buffer."
  (interactive
   (list (let ((def (car (lia-complete--context))))
           (read-string (format-prompt "Describe Lia symbol" def) nil nil def))))
  (let ((conn (lia-complete--conn)))
    (unless conn (user-error "Lia: not connected"))
    (let* ((resp (lia-client-request-sync conn `((op . "doc") (symbol . ,symbol)) 5))
           (r (cl-find-if (lambda (x) (assq 'found x)) resp)))
      (unless (eq (alist-get 'found r) t)
        (user-error "Lia: no documentation for %s" symbol))
      (with-current-buffer (get-buffer-create "*lia-doc*")
        (let ((inhibit-read-only t))
          (erase-buffer)
          (insert (propertize symbol 'face 'bold)
                  (if-let* ((k (alist-get 'kind r))) (format "  [%s]" k) "")
                  "\n\n")
          (dolist (a (append (alist-get 'arglist r) nil))
            (insert "  " a "\n"))
          (insert "\n" (or (alist-get 'doc r) "") "\n")
          (goto-char (point-min)))
        (special-mode)
        (pop-to-buffer (current-buffer))))))

(defun lia-complete-setup ()
  "Sets `completion-at-point-functions' (buffer-locally): LaTeX, symbols, dabbrev."
  (when (fboundp 'dabbrev-capf)
    (add-hook 'completion-at-point-functions #'dabbrev-capf 90 t))
  (add-hook 'completion-at-point-functions #'lia-symbol-capf 50 t)
  (add-hook 'completion-at-point-functions #'lia-latex-capf 10 t)
  (add-hook 'eldoc-documentation-functions #'lia-eldoc-function nil t)
  (eldoc-mode 1))

(provide 'lia-complete)
;;; lia-complete.el ends here
