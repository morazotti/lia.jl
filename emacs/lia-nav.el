;;; lia-nav.el --- Navigation, doc and macroexpand for lia-mode -*- lexical-binding: t; -*-

;; `lia-find-definition' (M-.) uses an xref backend over the server's op
;; `find-definition'; `lia-doc' (C-c C-d) is `lia-describe-symbol'; and
;; `lia-macroexpand' / `lia-macroexpand-1' (C-c M-m / C-c C-m) show the
;; expansion of the form at point in the *lia-macroexpansion* buffer.

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'xref)
(require 'lia-common)
(require 'lia-client)
(require 'lia-complete)

(defconst lia-macroexpand-buffer-name "*lia-macroexpansion*")

(defconst lia-nav--stop "^][ \t\n(){}\"'`,;")

(defun lia-nav--conn ()
  (or (lia-complete--conn) (user-error "Lia: not connected")))

(defun lia-nav--symbol-at-point ()
  (save-excursion
    (let ((beg (progn (skip-chars-backward lia-nav--stop) (point)))
          (end (progn (skip-chars-forward lia-nav--stop) (point))))
      (and (< beg end) (buffer-substring-no-properties beg end)))))

(defun lia-nav--request (request &optional timeout)
  "Responses to REQUEST on the live connection (user-error if none/fails)."
  (condition-case err
      (lia-client-request-sync (lia-nav--conn) request (or timeout 5))
    (user-error (signal (car err) (cdr err)))
    (error (user-error "%s" (error-message-string err)))))

;;;; xref backend

(defun lia-xref-backend ()
  "`xref-backend-functions' member: active in `lia-mode' buffers."
  (and (derived-mode-p 'lia-mode) 'lia))

(cl-defmethod xref-backend-identifier-at-point ((_b (eql lia)))
  (lia-nav--symbol-at-point))

(cl-defmethod xref-backend-identifier-completion-table ((_b (eql lia)))
  (let ((conn (lia-complete--conn)))
    (completion-table-dynamic
     (lambda (prefix)
       (and conn (not (string-empty-p prefix))
            (mapcar #'substring-no-properties
                    (lia-complete--candidates conn prefix)))))))

(cl-defmethod xref-backend-definitions ((_b (eql lia)) symbol)
  (let* ((resp (lia-nav--request `((op . "find-definition") (symbol . ,symbol))))
         (defs (append (cl-some (lambda (r) (alist-get 'definitions r)) resp) nil)))
    (cl-loop for d in defs
             for file = (alist-get 'file d)
             when (and (stringp file) (file-exists-p file))
             collect (xref-make
                      (format "(%s) %s" (or (alist-get 'kind d) "def") symbol)
                      (xref-make-file-location
                       file (or (alist-get 'line d) 1)
                       (max 0 (1- (or (alist-get 'column d) 1))))))))

(cl-defmethod xref-backend-apropos ((_b (eql lia)) pattern)
  (cl-loop for c in (lia-complete--candidates (lia-nav--conn) pattern)
           append (xref-backend-definitions 'lia (substring-no-properties c))))

(defun lia-find-definition ()
  "Jumps to the definition of the symbol at point (xref, M-.)."
  (interactive)
  (xref-find-definitions
   (or (lia-nav--symbol-at-point) (user-error "No symbol at point"))))

;;;; Doc

(defalias 'lia-doc #'lia-describe-symbol
  "Shows the documentation of a symbol (arglist and docstring) in a buffer.")

;;;; Macroexpand

(defun lia-nav--form-bounds ()
  "(BEG . END) of the form at point: the one starting at point, else before it."
  (save-excursion
    (condition-case nil
        (if (and (not (bolp)) (memq (char-before) '(?\) ?\] ?\} ?\"))
                 (not (memq (char-after) '(?\( ?\[ ?\{))))
            (let ((end (point))) (cons (progn (backward-sexp) (point)) end))
          (skip-chars-forward " \t")
          (let ((beg (point)) (end (progn (forward-sexp) (point))))
            (if (= beg end) (signal 'scan-error '("No form at point" 0 0)) (cons beg end))))
      (scan-error
       (let ((end (progn (skip-chars-backward " \t\n") (point))))
         (unless (memq (char-before) '(?\) ?\] ?\} ?\"))
           (user-error "Lia: no complete form at point"))
         (cons (progn (backward-sexp) (point)) end))))))

(defun lia-nav--show-expansion (text)
  (with-current-buffer (get-buffer-create lia-macroexpand-buffer-name)
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert text "\n")
      (lia-mode)
      (setq buffer-read-only t)
      (goto-char (point-min)))
    (local-set-key (kbd "q") #'quit-window)
    (pop-to-buffer (current-buffer))))

(defun lia-nav--expand (op)
  (pcase-let* ((`(,beg . ,end) (lia-nav--form-bounds))
               (code (buffer-substring-no-properties beg end))
               (resp (lia-nav--request `((op . ,op) (code . ,code))))
               (err (cl-some (lambda (r) (alist-get 'ex r)) resp))
               (exp (cl-some (lambda (r) (alist-get 'expansion r)) resp)))
    (cond (err (user-error "Lia: %s" err))
          ((not exp) (user-error "Lia: no expansion"))
          (t (lia-nav--show-expansion exp)))))

(defun lia-macroexpand ()
  "Fully expands the macro call at point in `*lia-macroexpansion*'."
  (interactive)
  (lia-nav--expand "macroexpand"))

(defun lia-macroexpand-1 ()
  "Expands the macro call at point one step in `*lia-macroexpansion*'."
  (interactive)
  (lia-nav--expand "macroexpand-1"))

(defun lia-nav-setup ()
  "Buffer-local setup: xref backend."
  (add-hook 'xref-backend-functions #'lia-xref-backend nil t))

(provide 'lia-nav)
;;; lia-nav.el ends here
