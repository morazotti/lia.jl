;;; lia-repl.el --- Jack-in and REPL buffer for Lia -*- lexical-binding: t; -*-

;; - M-x lia-jack-in       starts `lia --server' and opens *lia-repl* on it
;; - M-x lia-connect       connects to a running server (port from .lia-port)
;; - M-x lia-switch-to-repl
;; - M-x lia-restart-repl   restarts the server and reconnects *lia-repl* (C-c M-r)
;;
;; The *lia-repl* buffer: RET evaluates the input when it is a complete form
;; (otherwise it inserts a new line), with the value, the output and the error
;; shown apart.  *1 *2 *3 *e work as in the terminal REPL (the server keeps
;; them per session).  M-p/M-n: history, kept in `lia-repl-history-file'.
;; TAB: \alpha<TAB> -> α, with the table of julia-mode (`julia-mode-latexsubs'),
;; as Tab in the terminal REPL (src/repl.jl); otherwise it indents.
;; C-c C-c interrupts the evaluation.

;;; Code:

(require 'cl-lib)
(require 'ring)
(require 'lisp-mode)
(require 'subr-x)
(require 'lia-common)
(require 'lia-client)
(require 'lia-complete)

(defcustom lia-jack-in-timeout 120
  "Seconds `lia-jack-in' waits for the server to start."
  :type 'number :group 'lia)

(defcustom lia-repl-prompt "lia> "
  "Prompt of the *lia-repl* buffer."
  :type 'string :group 'lia)

(defcustom lia-repl-history-file
  (locate-user-emacs-file "lia-history.eld")
  "File where the input history of *lia-repl* is kept (nil: not kept)."
  :type '(choice file (const nil)) :group 'lia)

(defcustom lia-repl-history-size 1000
  "Number of inputs kept in the history."
  :type 'integer :group 'lia)

(defconst lia-repl-buffer-name "*lia-repl*")
(defconst lia-server-buffer-name "*lia-server*")

(defface lia-repl-prompt-face '((t :inherit comint-highlight-prompt))
  "Prompt of the REPL." :group 'lia)
(defface lia-repl-value-face '((t :inherit font-lock-constant-face))
  "Values in the REPL." :group 'lia)
(defface lia-repl-stderr-face '((t :inherit font-lock-warning-face))
  "Text written to stderr." :group 'lia)
(defface lia-repl-error-face '((t :inherit error))
  "Errors in the REPL." :group 'lia)

;; ---- buffer state ------------------------------------------------------------

(defvar-local lia-repl--conn nil "Connection of this REPL.")
(defvar-local lia-repl--output nil "Marker: where output goes (before the prompt).")
(defvar-local lia-repl--input-start nil "Marker: start of the input.")
(defvar-local lia-repl--prompt-shown nil "Non-nil while a prompt waits for input.")
(defvar-local lia-repl--eval-id nil "Id of the evaluation running, or nil.")
(defvar-local lia-repl--history nil "Ring of inputs.")
(defvar-local lia-repl--history-index nil "Position in the history, or nil.")
(defvar-local lia-repl--history-draft nil "Input being typed when the history was entered.")

(defvar lia-repl-mode-syntax-table
  (let ((st (make-syntax-table lisp-data-mode-syntax-table)))
    (modify-syntax-entry ?\[ "(]" st)
    (modify-syntax-entry ?\] ")[" st)
    st)
  "Syntax of the input: Lisp, with [ ] for vectors.")

(defvar lia-repl-mode-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "RET") #'lia-repl-return)
    (define-key map (kbd "C-j") #'newline-and-indent)
    (define-key map (kbd "TAB") #'lia-repl-tab)
    (define-key map (kbd "C-c C-c") #'lia-repl-interrupt)
    (define-key map (kbd "C-c M-o") #'lia-repl-clear)
    (define-key map (kbd "C-c C-l") #'lia-repl-clear)
    (define-key map (kbd "C-c C-q") #'lia-quit)
    (define-key map (kbd "C-c M-r") #'lia-restart-repl)
    (define-key map (kbd "C-c C-d") #'lia-describe-symbol)
    (define-key map (kbd "M-p") #'lia-repl-previous-input)
    (define-key map (kbd "M-n") #'lia-repl-next-input)
    (define-key map (kbd "C-<up>") #'lia-repl-previous-input)
    (define-key map (kbd "C-<down>") #'lia-repl-next-input)
    map))

(define-derived-mode lia-repl-mode fundamental-mode "Lia-REPL"
  "REPL of Lia, connected to `lia --server'.

\\{lia-repl-mode-map}"
  :syntax-table lia-repl-mode-syntax-table
  (setq-local indent-line-function #'lia-repl--indent-line)
  (setq-local comment-start ";")
  (setq-local lisp-indent-function #'lisp-indent-function)
  (setq-local lia-repl--output (point-max-marker))
  (setq-local lia-repl--input-start (point-max-marker))
  (setq-local lia-repl--history (make-ring lia-repl-history-size))
  (lia-complete-setup)
  (lia-repl--read-history)
  (add-hook 'kill-buffer-hook #'lia-repl--write-history nil t)
  (add-hook 'kill-emacs-hook #'lia-repl--write-all-histories))

;; ---- output ------------------------------------------------------------------

(defun lia-repl--insert (text &optional face)
  "Inserts TEXT as output (read-only, before the prompt), in FACE."
  (let ((inhibit-read-only t)
        (text (if (and lia-repl--prompt-shown (not (string-suffix-p "\n" text)))
                  (concat text "\n")   ; output that arrives while a prompt is shown
                text)))
    (save-excursion
      (goto-char lia-repl--output)
      (insert-before-markers
       (apply #'propertize text 'read-only t 'rear-nonsticky t 'field 'output
              (and face (list 'font-lock-face face 'face face)))))))

(defun lia-repl--fresh-line ()
  (save-excursion
    (goto-char lia-repl--output)
    (unless (bolp) (lia-repl--insert "\n"))))

(defun lia-repl--show-prompt ()
  "Shows the prompt; text typed ahead stays after it."
  (lia-repl--fresh-line)
  (let ((inhibit-read-only t))
    (save-excursion
      (goto-char lia-repl--output)
      (let ((p (point)))
        (insert-before-markers
         (propertize lia-repl-prompt 'read-only t 'rear-nonsticky t 'field 'output
                     'front-sticky '(read-only) 'font-lock-face 'lia-repl-prompt-face
                     'face 'lia-repl-prompt-face))
        (set-marker lia-repl--output p))))
  (setq lia-repl--prompt-shown t)
  (when (= (point) lia-repl--output)
    (goto-char lia-repl--input-start)))

(defun lia-repl-handle (response)
  "Shows one RESPONSE of an evaluation in the REPL buffer (current buffer)."
  (let-alist response
    (when .out (lia-repl--insert .out))
    (when .err (lia-repl--insert .err 'lia-repl-stderr-face))
    (when .value (lia-repl--fresh-line) (lia-repl--insert (concat .value "\n") 'lia-repl-value-face))
    (when .ex
      (lia-repl--fresh-line)
      (lia-repl--insert (concat (if .line
                                    (format "%s:%s:%s: " (if (member .file '(nil "")) "REPL" .file)
                                            .line .column)
                                  "")
                                .ex "\n")
                        'lia-repl-error-face))
    (when (member "interrupted" .status)
      (lia-repl--fresh-line) (lia-repl--insert "; interrupted\n" 'lia-repl-error-face))))

(defun lia-repl--eval-callback (buffer)
  (lambda (response)
    (when (buffer-live-p buffer)
      (with-current-buffer buffer
        (lia-repl-handle response)
        (when (lia-client-done-p response)
          (lia-complete-invalidate)
          (setq lia-repl--eval-id nil)
          (lia-repl--show-prompt))))))

;; ---- input -------------------------------------------------------------------

(defun lia-repl--input ()
  (buffer-substring-no-properties lia-repl--input-start (point-max)))

(defun lia-repl--set-input (text)
  (let ((inhibit-read-only t))
    (delete-region lia-repl--input-start (point-max))
    (goto-char (point-max))
    (insert text)))

(defun lia-repl-input-complete-p (text)
  "Non-nil if TEXT has no open list or string (like `input_complete' of the REPL)."
  (with-temp-buffer
    (set-syntax-table lia-repl-mode-syntax-table)
    (insert text)
    (let ((s (parse-partial-sexp (point-min) (point-max))))
      (and (<= (nth 0 s) 0) (not (nth 3 s)) (not (nth 5 s))))))

(defun lia-repl-return ()
  "Evaluates the input if it is complete; otherwise inserts a new line."
  (interactive)
  (if (< (point) lia-repl--input-start)
      (goto-char (point-max))
    (let ((input (lia-repl--input)))
      (cond
       ((not (lia-repl-input-complete-p input))
        (newline-and-indent))
       (lia-repl--eval-id
        (user-error "An evaluation is running (C-c C-c interrupts it)"))
       ((string-blank-p input)
        (lia-repl--commit-input)
        (lia-repl--show-prompt))
       (t
        (let ((conn (lia-client-ensure lia-repl--conn)))
          (lia-repl--add-history (string-trim input))
          (lia-repl--commit-input)
          (setq lia-repl--eval-id
                (lia-client-eval conn input (lia-repl--eval-callback (current-buffer))))))))))

(defun lia-repl--commit-input ()
  "Makes the input read-only history of the buffer; output goes after it."
  (let ((inhibit-read-only t))
    (setq lia-repl--history-index nil)
    (goto-char (point-max))
    (insert "\n")
    (add-text-properties lia-repl--input-start (point)
                         '(read-only t rear-nonsticky t field input))
    (set-marker lia-repl--output (point))
    (set-marker lia-repl--input-start (point))
    (setq lia-repl--prompt-shown nil)))

(defun lia-repl-interrupt ()
  "Interrupts the evaluation running."
  (interactive)
  (if lia-repl--eval-id
      (lia-client-interrupt (lia-client-ensure lia-repl--conn) lia-repl--eval-id)
    (message "Nothing to interrupt")))

(defun lia-repl--indent-line ()
  "Indents the input line as Lisp (the prompt and output do not count)."
  (when (>= (point) lia-repl--input-start)
    (save-restriction
      (narrow-to-region lia-repl--input-start (point-max))
      (unless (= (line-beginning-position) (point-min))
        (lisp-indent-line)))))

(defun lia-repl-tab ()
  "\\alpha<TAB> -> α (table of julia-mode); otherwise indents.
Like the terminal REPL, a prefix with one completion completes only the name."
  (interactive)
  (unless (and (>= (point) lia-repl--input-start)
               (lia-latexsub lia-repl--input-start t))
    (indent-for-tab-command)))

(defun lia-repl-clear ()
  "Erases the output, keeping the prompt and the input."
  (interactive)
  (let ((inhibit-read-only t))
    (delete-region (point-min) lia-repl--output)))

;; ---- history -----------------------------------------------------------------

(defun lia-repl--add-history (input)
  (unless (and (not (ring-empty-p lia-repl--history))
               (equal input (ring-ref lia-repl--history 0)))
    (ring-insert lia-repl--history input)))

(defun lia-repl-previous-input (n)
  "Replaces the input by the Nth previous one of the history."
  (interactive "p")
  (when (ring-empty-p lia-repl--history) (user-error "History is empty"))
  (unless lia-repl--history-index
    (setq lia-repl--history-draft (lia-repl--input)))
  (let ((i (+ (or lia-repl--history-index -1) n)))
    (cond ((>= i (ring-length lia-repl--history)) (user-error "Beginning of history"))
          ((< i 0) (setq lia-repl--history-index nil)
           (lia-repl--set-input (or lia-repl--history-draft "")))
          (t (setq lia-repl--history-index i)
             (lia-repl--set-input (ring-ref lia-repl--history i))))))

(defun lia-repl-next-input (n)
  "Replaces the input by the Nth next one of the history."
  (interactive "p")
  (if lia-repl--history-index
      (lia-repl-previous-input (- n))
    (user-error "End of history")))

(defun lia-repl--read-history ()
  (when (and lia-repl-history-file (file-readable-p lia-repl-history-file))
    (let ((items (ignore-errors
                   (with-temp-buffer
                     (let ((coding-system-for-read 'utf-8-unix))
                       (insert-file-contents lia-repl-history-file))
                     (goto-char (point-min))
                     (read (current-buffer))))))
      ;; the file has the newest first
      (dolist (s (reverse (seq-take (seq-filter #'stringp items) lia-repl-history-size)))
        (ring-insert lia-repl--history s)))))

(defun lia-repl--write-history ()
  (when (and lia-repl-history-file lia-repl--history
             (not (ring-empty-p lia-repl--history)))
    (let ((items (ring-elements lia-repl--history)))   ; buffer-local: read it here
      (ignore-errors
        (with-temp-file lia-repl-history-file
          (setq buffer-file-coding-system 'utf-8-unix)
          (let ((print-length nil) (print-level nil) (print-escape-multibyte nil))
            (prin1 items (current-buffer))))))))

(defun lia-repl--write-all-histories ()
  (dolist (b (buffer-list))
    (with-current-buffer b
      (when (derived-mode-p 'lia-repl-mode) (lia-repl--write-history)))))

;; ---- connecting --------------------------------------------------------------

(defun lia-repl-open (conn)
  "Opens (or reuses) *lia-repl* on CONN and shows it."
  (let ((buf (get-buffer-create lia-repl-buffer-name)))
    (with-current-buffer buf
      (unless (derived-mode-p 'lia-repl-mode)
        (lia-repl-mode))
      (setq lia-repl--conn conn
            lia-repl--eval-id nil)
      (lia-repl--fresh-line)
      (lia-repl--insert (format "; connected to Lia on %s:%s\n"
                                (lia-client-conn-host conn) (lia-client-conn-port conn))
                        'font-lock-comment-face)
      (unless lia-repl--prompt-shown (lia-repl--show-prompt))
      (goto-char (point-max)))
    (pop-to-buffer buf)
    buf))

(defun lia--project-root ()
  (or (locate-dominating-file default-directory "Project.toml")
      (locate-dominating-file default-directory ".git")
      default-directory))

(defun lia--port-from-file ()
  "The port in the nearest .lia-port, or nil."
  (when-let* ((dir (locate-dominating-file default-directory ".lia-port")))
    (with-temp-buffer
      (insert-file-contents (expand-file-name ".lia-port" dir))
      (string-to-number (string-trim (buffer-string))))))

;;;###autoload
(defun lia-connect (host port)
  "Connects to a Lia server on HOST:PORT and opens the REPL."
  (interactive
   (list (read-string "Host: " "127.0.0.1")
         (read-number "Port: " (lia--port-from-file))))
  (lia-repl-open (lia-client-connect host port)))

(defun lia--server-filter (callback)
  "Filter of the server process: copies its output, connects on the banner."
  (let ((connected nil))
    (lambda (proc chunk)
      (when (buffer-live-p (process-buffer proc))
        (with-current-buffer (process-buffer proc)
          (goto-char (point-max))
          (insert chunk)
          (when (and (not connected)
                     (save-excursion
                       (goto-char (point-min))
                       (re-search-forward
                        "lia server listening on \\([0-9.]+\\):\\([0-9]+\\)" nil t)))
            (setq connected t)
            (let ((conn (lia-client-connect (match-string 1)
                                            (string-to-number (match-string 2)))))
              (setf (lia-client-conn-server-process conn) proc)
              (funcall callback conn))))))))

;;;###autoload
(defun lia-jack-in (&optional callback)
  "Starts `lia --server' at the project root and opens *lia-repl* on it.
CALLBACK (default `lia-repl-open') is called with the connection."
  (interactive)
  (let* ((default-directory (lia--project-root))
         (buf (get-buffer-create lia-server-buffer-name))
         (old (get-buffer-process buf)))
    (when (process-live-p old)
      (unless (yes-or-no-p "A Lia server is running; restart it? ")
        (user-error "Use M-x lia-switch-to-repl"))
      (delete-process old))
    (with-current-buffer buf
      (let ((inhibit-read-only t)) (erase-buffer))
      (setq default-directory (lia--project-root)))
    (message "Starting Lia (it can take a few seconds)...")
    (let ((proc (make-process
                 :name "lia-server" :buffer buf
                 :command (list lia-program "--server")
                 :connection-type 'pipe :noquery t
                 :coding 'utf-8-unix
                 :filter (lia--server-filter (or callback #'lia-repl-open))
                 :sentinel (lambda (p ev)
                             (unless (process-live-p p)
                               (message "Lia server: %s" (string-trim ev)))))))
      (run-at-time lia-jack-in-timeout nil
                   (lambda ()
                     (when (and (process-live-p proc)
                                (not (with-current-buffer buf
                                       (save-excursion
                                         (goto-char (point-min))
                                         (search-forward "lia server listening" nil t)))))
                       (message "Lia server did not start in %ss; see %s"
                                lia-jack-in-timeout lia-server-buffer-name))))
      proc)))

;;;###autoload
(defun lia-switch-to-repl ()
  "Shows *lia-repl*; without a connection, starts one (`lia-jack-in')."
  (interactive)
  (let ((buf (get-buffer lia-repl-buffer-name)))
    (if (and buf (lia-client-live-p (buffer-local-value 'lia-repl--conn buf)))
        (pop-to-buffer buf)
      (lia-jack-in))))

(defun lia-quit ()
  "Closes the connection of the REPL (and the server, if it was started here)."
  (interactive)
  (let ((conn (or (and (derived-mode-p 'lia-repl-mode) lia-repl--conn) lia-client-current)))
    (lia-client-close conn)
    (when-let* ((buf (get-buffer lia-repl-buffer-name)))
      (with-current-buffer buf
        (lia-repl--write-history)
        (lia-repl--fresh-line)
        (lia-repl--insert "; disconnected\n" 'font-lock-comment-face)))))

(defun lia--stop-server (conn)
  "Closes CONN and stops the `lia --server' of `lia-jack-in', waiting until it exits.
The server removes its .lia-port when it stops: a new server must not start
before that, or the old one would delete the file of the new one."
  (let* ((buf (get-buffer lia-server-buffer-name))
         (proc (and buf (get-buffer-process buf)))
         (wait (lambda (seconds)
                 (let ((deadline (+ (float-time) seconds)))
                   (while (and (process-live-p proc) (< (float-time) deadline))
                     (accept-process-output nil 0.1))))))
    ;; `lia-client-close' interrupts the server that this client started
    (when conn (lia-client-close conn))
    (when (and (process-live-p proc)
               (not (and conn (eq proc (lia-client-conn-server-process conn)))))
      (interrupt-process proc))
    (funcall wait 3)
    ;; a SIGINT right after the first connection can be lost (docs/server.md)
    (when (process-live-p proc)
      (interrupt-process proc)
      (funcall wait 3))
    (when (process-live-p proc)
      (delete-process proc))))

;;;###autoload
(defun lia-restart-repl (&optional callback)
  "Restarts the server of `lia-jack-in' and reconnects *lia-repl* to the new one.
The session starts empty (definitions and *1 *2 *3 are gone); the buffer keeps
its scrollback and its history. Without a connection it is a jack-in. A server
that was not started by jack-in (`lia-connect') cannot be restarted from here.
CALLBACK (default `lia-repl-open') is called with the new connection; returns
the new server process."
  (interactive)
  (let* ((buf (get-buffer lia-repl-buffer-name))
         (conn (or (and buf (buffer-local-value 'lia-repl--conn buf)) lia-client-current)))
    (when (and (lia-client-live-p conn)
               (not (process-live-p (lia-client-conn-server-process conn))))
      (user-error "This server was not started by jack-in: restart it and use M-x lia-connect"))
    (lia--stop-server conn)
    (lia-complete-invalidate)
    (when (boundp 'lia--pending-evals) (set 'lia--pending-evals nil))
    (when buf
      (with-current-buffer buf
        (setq lia-repl--eval-id nil)
        (lia-repl--fresh-line)
        (lia-repl--insert "; restarting Lia\n" 'font-lock-comment-face)))
    (lia-jack-in callback)))

(provide 'lia-repl)
;;; lia-repl.el ends here
