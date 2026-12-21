;;; lia-mode.el --- Major mode for Lia (Lisp on Julia) -*- lexical-binding: t; -*-

;; Package-Requires: ((emacs "27.1"))
;; Keywords: languages, lisp

;;; Commentary:

;; `lia-mode' is derived from `lisp-mode'.  It provides font-lock and
;; indentation for the Lia special forms, LaTeX->Unicode substitution
;; (\alpha TAB => α, see lia-common.el) and evaluation through the client of
;; `lia --server' (lia-repl.el): C-c C-z shows the *lia-repl* buffer (starting
;; the server if needed), C-x C-e / C-M-x / C-c C-r / C-c C-b / C-c C-l send
;; code to it.

;;; Code:

(require 'lisp-mode)
(require 'subr-x)
(require 'compile)
(require 'lia-common)
(require 'lia-client)
(require 'lia-complete)
(require 'lia-nav)
(require 'lia-repl)

(defcustom lia-mode-handle-lisp-files nil
  "Se não-nil, arquivos .lisp também abrem em `lia-mode'."
  :type 'boolean :group 'lia
  :set (lambda (sym val)
         (set-default sym val)
         (if val
             (add-to-list 'auto-mode-alist '("\\.lisp\\'" . lia-mode))
           (setq auto-mode-alist
                 (delete '("\\.lisp\\'" . lia-mode) auto-mode-alist)))))

;;;; LaTeX -> Unicode

(defun lia-latexsub-or-indent (&optional arg)
  "Faz a substituição LaTeX->Unicode antes do ponto; senão, indenta."
  (interactive "P")
  (unless (lia-latexsub)
    (indent-for-tab-command arg)))

;;;; Indentação e font-lock

(dolist (spec '((defn . defun) (defgeneric . 2) (defmethod . 2) (defstruct . 1)
                (declaim . 0) (defsetf . 2) (define-setf-expander . 2)
                (dotimes . 1) (dolist . 1) (while . 1) (multiple-value-bind . 2)
                (with-open-file . 1) (block . 1) (case . 1) (ecase . 1)
                  (using . 0) (jl-require . 0) (julia-type . 0)
                ;; Clojure forms
                (fn . 1) (loop . 1) (doseq . 1) (for . 1) (match . 1) (if-let . 1) (when-let . 1)
                (when-not . 1) (if-not . 1) (ns . 1) (def . 1) (defn- . defun)))
  (put (car spec) 'lisp-indent-function
       (if (symbolp (cdr spec)) (get (cdr spec) 'lisp-indent-function) (cdr spec))))
(put 'defn 'lisp-indent-function 2)

(defface lia-type-hint-face
  '((t :inherit font-lock-type-face :slant italic))
  "Face of a type hint: `^fixnum', `^(or fixnum null)'."
  :group 'lia)

(defface lia-flag-face
  '((t :inherit font-lock-preprocessor-face :weight bold))
  "Face of a metadata flag: `^:const', `^:mutable'."
  :group 'lia)

(defun lia--in-string-or-comment-p (pos)
  "Non-nil if POS is inside a string or a comment. Point does not move.
`syntax-ppss' leaves point at POS, which would make a search loop on its own match."
  (save-excursion (nth 8 (syntax-ppss pos))))

(defun lia--search-code (regexp limit)
  "Like `re-search-forward', but only for matches outside strings and comments."
  (let (found)
    (while (and (not found) (re-search-forward regexp limit t))
      (unless (lia--in-string-or-comment-p (match-beginning 0))
        (setq found t)))
    found))

(defun lia--symbol-bounds ()
  "Bounds (BEG . END) of the symbol at point, or nil."
  (let ((beg (point)))
    (skip-syntax-forward "w_")
    (and (> (point) beg) (cons beg (point)))))

(defun lia--definition-name ()
  "Bounds (BEG . END) of the name that follows the head of a definition, or nil.
Point is just after the head. Type hints and flags before the name are
skipped: `(def ^:const ^double-float tol 1e-12)' names `tol'. A name in a
list, `(defstruct (p (:mutable t)) x)', is the first symbol of the list."
  (save-excursion
    (condition-case nil
        (let (result)
          (while (progn
                   (skip-chars-forward " \t\n")
                   (cond
                    ((eq (char-after) ?^)       ; a hint or a flag: skip it
                     (forward-char 1)
                     (if (eq (char-after) ?\()
                         (forward-sexp 1)       ; ^(or fixnum null)
                       (skip-syntax-forward "w_"))
                     t)
                    ((eq (char-after) ?\()
                     (forward-char 1)
                     (skip-chars-forward " \t\n")
                     (setq result (lia--symbol-bounds))
                     nil)
                    (t (setq result (lia--symbol-bounds))
                       nil))))
          result)
      (scan-error nil))))

(defun lia--definition-matcher (heads)
  "A font-lock matcher of `(HEAD name', with HEAD one of the strings HEADS.
Group 1 is the head, group 2 the name (absent while it is not typed yet)."
  (let ((regexp (concat "(\\(" (regexp-opt heads) "\\)\\_>")))
    (lambda (limit)
      (let (found)
        (while (and (not found) (re-search-forward regexp limit t))
          (let ((beg (match-beginning 1)) (end (match-end 1)))
              (unless (lia--in-string-or-comment-p beg)
              (let ((name (lia--definition-name)))
                (set-match-data (if name
                                    (list beg (cdr name) beg end (car name) (cdr name))
                                  (list beg end beg end)))
                (goto-char (if name (cdr name) end))
                (setq found t)))))
        found))))

(defun lia--hint-matcher (regexp)
  "A font-lock matcher of REGEXP outside strings and comments."
  (lambda (limit) (lia--search-code regexp limit)))

(defun lia--compound-hint-matcher (limit)
  "Font-lock matcher of a compound hint, `^(or fixnum null)': the ^ and the list."
  (let (found)
    (while (and (not found) (lia--search-code "\\_<\\(\\^\\)(" limit))
      (let ((beg (match-beginning 1))
            (end (ignore-errors (scan-sexps (1- (match-end 0)) 1))))
        (when end
          (set-match-data (list beg end))
          (goto-char end)
          (setq found t))))
    found))

(defconst lia-font-lock-keywords
  `((,(lia--definition-matcher '("defn" "defn-" "defun" "defmacro" "defmethod" "defgeneric"
                                 "defstruct" "defsetf" "define-setf-expander"
                                 "def" "defvar" "defparameter" "ns"))
     (1 font-lock-keyword-face) (2 font-lock-function-name-face nil t))
    (,(concat "(" (regexp-opt '("declaim" "while" "using" "jl-require" "import-julia" "julia-type"
                                  "mapv" "multiple-value-call" "multiple-value-list"
                                  "nth-value" "with-open-file" "return" "->" "->>"
                                  "fn" "loop" "recur" "doseq" "for" "match" "if-let" "when-let"
                                  "if-not" "when-not" "in-ns" "require")
                                t)
              "\\_>")
     1 font-lock-keyword-face)
    ("\\\\[[:alpha:]][[:alnum:]_^]*" 0 font-lock-constant-face)
    ("\\_<\\(?:true\\|false\\|nil\\)\\_>" 0 font-lock-constant-face))
  "Realces extras do Lia, sobre os de `lisp-mode'.")

(defconst lia-hint-font-lock-keywords
  `((,(lia--hint-matcher "\\_<\\(\\^:[[:alnum:]_*?!-]+\\)") 1 'lia-flag-face t)
    (,(lia--hint-matcher "\\_<\\(\\^[[:alpha:]*][^][(){}\";[:space:]]*\\)") 1 'lia-type-hint-face t)
    (lia--compound-hint-matcher 0 'lia-type-hint-face t))
  "Realces dos type hints (`^fixnum') e flags (`^:const').
São aplicados depois dos de `lisp-mode', que pinta o `^' de `[^' como negação.")

;;;; Evaluation (through the client of lia --server)

;; Results: inline overlay at the end of the evaluated code, echo area and
;; the REPL buffer.  Errors also go to *lia-error*, a `compilation-mode'
;; buffer where RET / `next-error' jump to the line of the source.

(defcustom lia-eval-inline-results t
  "Se não-nil, mostra o resultado de uma avaliação como overlay após o código."
  :type 'boolean :group 'lia)

(defface lia-eval-inline-face
  '((t :inherit font-lock-comment-face :box (:line-width -1)))
  "Face do resultado inline." :group 'lia)

(defface lia-eval-inline-error-face
  '((t :inherit error :box (:line-width -1)))
  "Face do erro inline." :group 'lia)

(defvar lia--pending-evals nil
  "Ids of the evaluations started from source buffers and not yet done.")

(defvar-local lia--inline-overlay nil "Inline result overlay of this buffer.")

(defconst lia-error-buffer-name "*lia-error*")

(defun lia--clear-inline (&rest _)
  (when (overlayp lia--inline-overlay)
    (delete-overlay lia--inline-overlay))
  (remove-hook 'before-change-functions #'lia--clear-inline t))

(defun lia--show-inline (buffer pos text face)
  "Shows TEXT after POS in BUFFER, as an overlay; it goes away on the next edit."
  (when (and lia-eval-inline-results (buffer-live-p buffer))
    (with-current-buffer buffer
      (lia--clear-inline)
      (let* ((pos (min pos (point-max)))
             (ov (make-overlay pos pos buffer))
             (line (car (split-string text "\n"))))
        (overlay-put ov 'after-string
                     (concat " " (propertize (concat "=> " (truncate-string-to-width line 120 nil nil "…"))
                                             'face face)))
        (setq lia--inline-overlay ov)
        (add-hook 'before-change-functions #'lia--clear-inline nil t)))))

(define-compilation-mode lia-error-mode "Lia-errors"
  "Buffer of evaluation errors; each `file:line:column: message' is navigable."
  (setq-local compilation-error-regexp-alist '(lia))
  (setq-local compilation-error-regexp-alist-alist
              '((lia "^\\([^ \n:][^\n]*?\\):\\([0-9]+\\):\\([0-9]+\\): " 1 2 3))))

(defun lia--report-error (response)
  "Appends the error in RESPONSE to *lia-error*; returns the buffer."
  (let-alist response
    (let ((buf (get-buffer-create lia-error-buffer-name))
          (loc (if (and .line .file (not (equal .file "")))
                   (format "%s:%s:%s: " .file .line (or .column 1))
                 "")))
      (with-current-buffer buf
        (unless (derived-mode-p 'lia-error-mode) (lia-error-mode))
        (let ((inhibit-read-only t))
          (goto-char (point-max))
          (insert loc .ex "\n")))
      buf)))

(defun lia--eval-callback (&optional id-cell end)
  "Callback for a request from a source buffer.
ID-CELL is a cons whose car gets the request id; END is where the inline
result goes."
  (let ((repl (get-buffer lia-repl-buffer-name))
        (src (current-buffer)))
    (lambda (response)
      (when (buffer-live-p repl)
        (with-current-buffer repl (lia-repl-handle response)))
      (when (lia-client-done-p response) (lia-complete-invalidate))
      (when (and id-cell (lia-client-done-p response))
        (setq lia--pending-evals (delete (car id-cell) lia--pending-evals)))
      (let-alist response
        (cond (.ex
               (lia--report-error response)
               (message "%s" .ex)
               (when end (lia--show-inline src end .ex 'lia-eval-inline-error-face)))
              (.value
               (message "=> %s" .value)
               (when end (lia--show-inline src end .value 'lia-eval-inline-face))))
        (when (member "interrupted" .status)
          (message "Lia: interrupted"))))))

(defun lia-interrupt ()
  "Interrupts the evaluation started most recently from a source buffer."
  (interactive)
  (if-let* ((id (car lia--pending-evals)))
      (progn (lia-client-interrupt (lia-client-ensure) id)
             (message "Lia: interrupting..."))
    (message "Nothing to interrupt")))

(defun lia--with-connection (fn)
  "Calls FN with a live connection, starting the server first if needed."
  (if (lia-client-live-p lia-client-current)
      (funcall fn lia-client-current)
    (lia-jack-in (lambda (conn) (lia-repl-open conn) (funcall fn conn)))))

(defun lia-eval-string (code &optional beg end)
  "Evaluates CODE on the server; BEG..END is its place in the current buffer."
  (let ((file buffer-file-name)
        (line (and beg (line-number-at-pos beg)))
        (column (and beg (1+ (save-excursion (goto-char beg) (current-column))))))
    (lia--with-connection
     (lambda (conn)
       (let* ((cell (list nil))
              (cb (lia--eval-callback cell end)))
         (setcar cell (lia-client-eval conn code cb
                                       :file file :line (and file line) :column (and file column)))
         (push (car cell) lia--pending-evals))))))

(defun lia-eval-region (beg end)
  "Evaluates the region BEG..END."
  (interactive "r")
  (lia-eval-string (buffer-substring-no-properties beg end) beg end))

(defun lia-eval-last-sexp ()
  "Evaluates the form before point."
  (interactive)
  (lia-eval-region (save-excursion (backward-sexp) (point)) (point)))

(defun lia-eval-defun ()
  "Evaluates the top-level form at point."
  (interactive)
  (let* ((beg (save-excursion (end-of-defun) (beginning-of-defun) (point)))
         (end (save-excursion (goto-char beg) (end-of-defun) (skip-chars-backward " \t\n") (point))))
    (lia-eval-region beg end)))

(defun lia-eval-buffer ()
  "Evaluates the whole buffer."
  (interactive)
  (lia-eval-region (point-min) (point-max)))

(defun lia-load-file ()
  "Saves the buffer's file and loads it on the server (`load-file')."
  (interactive)
  (unless buffer-file-name (user-error "Buffer not associated to a file"))
  (save-buffer)
  (let ((path (expand-file-name buffer-file-name)))
    (lia--with-connection
     (lambda (conn)
       (let* ((cell (list nil))
              (cb (lia--eval-callback cell nil)))
         (setcar cell (lia-client-send conn `((op . "load-file") (path . ,path)) cb))
         (push (car cell) lia--pending-evals))))))

(defun lia-compile-to-julia ()
  "Run `lia compile' on the current buffer's file."
  (interactive)
  (unless buffer-file-name (user-error "Buffer not associated to a file"))
  (save-buffer)
  (compile (format "%s compile %s" lia-program
                   (shell-quote-argument buffer-file-name))))

;;;; Keymap

(defvar lia-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map lisp-mode-shared-map)
    (define-key map (kbd "TAB") #'lia-latexsub-or-indent)
    (define-key map (kbd "C-c C-z") #'lia-switch-to-repl)
    (define-key map (kbd "C-c M-r") #'lia-restart-repl)
    (define-key map (kbd "C-x C-e") #'lia-eval-last-sexp)
    (define-key map (kbd "C-M-x")   #'lia-eval-defun)
    (define-key map (kbd "C-c C-r") #'lia-eval-region)
    (define-key map (kbd "C-c C-b") #'lia-eval-buffer)
    (define-key map (kbd "C-c C-l") #'lia-load-file)
    (define-key map (kbd "C-c C-c") #'lia-interrupt)
    (define-key map (kbd "C-c C-d") #'lia-doc)
    (define-key map (kbd "M-.") #'lia-find-definition)
    (define-key map (kbd "C-c C-m") #'lia-macroexpand-1)
    (define-key map (kbd "C-c M-m") #'lia-macroexpand)
    (define-key map (kbd "C-c C-j") #'lia-compile-to-julia)
    map))

;;;; Major mode

(defvar lia-mode-syntax-table
  (let ((table (make-syntax-table lisp-mode-syntax-table)))
    ;; [..] são vetores e listas de parâmetros: delimitadores balanceados.
    (modify-syntax-entry ?\[ "(]" table)
    (modify-syntax-entry ?\] ")[" table)
    (modify-syntax-entry ?\{ "(}" table)
    (modify-syntax-entry ?\} "){" table)
    table)
  "Tabela de sintaxe do `lia-mode'.")

;;;###autoload
(define-derived-mode lia-mode lisp-mode "Lia"
  "Modo para código Lia."
  (setq-local comment-start ";")
  (setq-local lisp-indent-function #'lisp-indent-function)
  (font-lock-add-keywords nil lia-font-lock-keywords)
  ;; appended: they must run after lisp-mode's keywords to override the face of `^'
  (font-lock-add-keywords nil lia-hint-font-lock-keywords 'append)
  (lia-complete-setup)
  (lia-nav-setup))

;;;###autoload
(add-to-list 'auto-mode-alist '("\\.lia\\'" . lia-mode))

(provide 'lia-mode)
;;; lia-mode.el ends here
