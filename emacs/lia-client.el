;;; lia-client.el --- Client of the Lia server (lia --server) -*- lexical-binding: t; -*-

;; Talks to `lia --server' (docs/server.md): JSON, one object per line, over
;; TCP.  Each request has an `id'; its responses (one or more, the last one
;; with "done" in `status') go to the callback registered for that id.
;;
;; - `lia-client-connect' HOST PORT    opens a connection (`lia-client-current')
;; - `lia-client-send' CONN REQ CB     sends REQ, CB gets each response
;; - `lia-client-request-sync' CONN REQ  waits for all responses
;; - `lia-client-eval' / `lia-client-interrupt'
;; - `lia-client-close' CONN

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'subr-x)
(require 'lia-common)

(cl-defstruct (lia-client-conn (:constructor lia-client--make-conn))
  process
  (pending "")                          ; incomplete line received so far
  (callbacks (make-hash-table :test #'equal))  ; id -> function of one response
  (next-id 0)
  host port
  server-process)                       ; the `lia --server' process, if we started it

(defvar lia-client-current nil
  "The connection used by default (the last one opened).")

(defvar lia-client-log-messages nil
  "When non-nil, every message sent and received is logged in *lia-messages*.")

(defun lia-client--log (dir text)
  (when lia-client-log-messages
    (with-current-buffer (get-buffer-create "*lia-messages*")
      (goto-char (point-max))
      (insert dir " " text "\n"))))

;; ---- messages ---------------------------------------------------------------

(defun lia-client--encode (request)
  "REQUEST (an alist) as one line of JSON."
  (concat (json-encode request) "\n"))

(defun lia-client--decode (line)
  "LINE (JSON) as an alist; arrays become lists, null and false nil."
  (json-parse-string line :object-type 'alist :array-type 'list
                     :null-object nil :false-object nil))

(defun lia-client-done-p (response)
  "Non-nil if RESPONSE is the last one of its request."
  (member "done" (alist-get 'status response)))

(defun lia-client-status (response)
  "The `status' of RESPONSE, a list of strings."
  (alist-get 'status response))

;; ---- process ----------------------------------------------------------------

(defun lia-client--filter (conn chunk)
  "Splits CHUNK in lines and dispatches each response of CONN."
  (let* ((text (concat (lia-client-conn-pending conn) chunk))
         (lines (split-string text "\n")))
    ;; the last element is what follows the last newline: incomplete
    (setf (lia-client-conn-pending conn) (car (last lines)))
    (dolist (line (butlast lines))
      (unless (string-blank-p line)
        (lia-client--log "<-" line)
        (lia-client--dispatch conn (condition-case err
                                       (lia-client--decode line)
                                     (error `((err . ,(format "lia: bad message from server: %S (%s)"
                                                               line (error-message-string err)))
                                              (status "done" "error")))))))))

(defun lia-client--dispatch (conn response)
  "Calls the callback of RESPONSE's id; forgets it when the request is done."
  (let* ((id (alist-get 'id response))
         (callbacks (lia-client-conn-callbacks conn))
         (cb (and id (gethash id callbacks))))
    (when (and cb (lia-client-done-p response))
      (remhash id callbacks))
    (if cb
        (condition-case err
            (funcall cb response)
          (error (message "lia: error in the callback of %s: %s" id (error-message-string err))))
      (when-let* ((e (alist-get 'err response)))
        (message "lia: %s" e)))))

(defun lia-client--sentinel (conn _proc event)
  "Tells the pending requests of CONN that the connection is gone.
Nothing here may signal: an error in a sentinel is reported by Emacs as
\"error in process sentinel\" and would leave the other callbacks unwarned."
  (let ((proc (lia-client-conn-process conn)))
    (unless (and proc (process-live-p proc))
      (let* ((callbacks (lia-client-conn-callbacks conn))
             (gone `((err . ,(format "lia: connection closed (%s)" (string-trim (or event ""))))
                     (status "done" "error" "closed")))
             (pending nil))
        ;; snapshot and clear first: a callback may send (and register) requests
        (maphash (lambda (id cb) (push (cons id cb) pending)) callbacks)
        (clrhash callbacks)
        (dolist (p (nreverse pending))
          (condition-case err
              (funcall (cdr p) (cons (cons 'id (car p)) gone))
            (t (message "lia: error in the callback of %s: %S" (car p) err))))))))

(defun lia-client-connect (host port)
  "Connects to a Lia server on HOST:PORT; returns the connection.
It also becomes `lia-client-current'."
  (let* ((conn (lia-client--make-conn :host host :port port))
         (proc (make-network-process
                :name (format "lia-client %s:%s" host port)
                :host host :service port
                :coding 'utf-8-unix
                :noquery t
                :filter (lambda (_p chunk) (lia-client--filter conn chunk))
                :sentinel (lambda (p ev) (lia-client--sentinel conn p ev)))))
    (setf (lia-client-conn-process conn) proc)
    (setq lia-client-current conn)))

(defun lia-client-live-p (conn)
  "Non-nil if CONN is open."
  (and conn (process-live-p (lia-client-conn-process conn))))

(defun lia-client-ensure (&optional conn)
  "CONN, or `lia-client-current'; an error if it is not open."
  (let ((c (or conn lia-client-current)))
    (unless (lia-client-live-p c)
      (user-error "Not connected to Lia (M-x lia-jack-in or M-x lia-connect)"))
    c))

(defun lia-client-close (conn)
  "Closes CONN (and the server, if this client started it)."
  (when conn
    (when (process-live-p (lia-client-conn-process conn))
      (delete-process (lia-client-conn-process conn)))
    (let ((srv (lia-client-conn-server-process conn)))
      (when (process-live-p srv)
        (interrupt-process srv)))
    (when (eq conn lia-client-current)
      (setq lia-client-current nil))))

;; ---- requests ---------------------------------------------------------------

(defun lia-client-send (conn request &optional callback)
  "Sends REQUEST (an alist with `op') on CONN and returns its id.
CALLBACK, if given, is called with each response (an alist)."
  (let* ((id (number-to-string (cl-incf (lia-client-conn-next-id conn))))
         (req (cons (cons 'id id) request)))
    (when callback
      (puthash id callback (lia-client-conn-callbacks conn)))
    (let ((line (lia-client--encode req)))
      (lia-client--log "->" (string-trim-right line))
      (process-send-string (lia-client-conn-process conn) line))
    id))

(defun lia-client-request-sync (conn request &optional timeout)
  "Sends REQUEST on CONN and waits (at most TIMEOUT seconds, default 10) for
all its responses; returns them, in order."
  (let ((responses nil) (done nil)
        (deadline (+ (float-time) (or timeout 10))))
    (let ((id (lia-client-send conn request
                               (lambda (r) (push r responses)
                                 (when (lia-client-done-p r) (setq done t))))))
      (while (and (not done) (< (float-time) deadline)
                  (lia-client-live-p conn))
        (accept-process-output (lia-client-conn-process conn) 0.05))
      (unless done
        ;; give up for good: no callback left behind for a late answer
        (remhash id (lia-client-conn-callbacks conn))
        (error "Lia: no answer to %s" (alist-get 'op request))))
    (nreverse responses)))

(cl-defun lia-client-eval (conn code callback &key session file line column)
  "Evaluates CODE on CONN; CALLBACK gets each response.  Returns the id."
  (lia-client-send conn
                   `((op . "eval") (code . ,code)
                     ,@(and session `((session . ,session)))
                     ,@(and file `((file . ,file)))
                     ,@(and line `((line . ,line)))
                     ,@(and column `((column . ,column))))
                   callback))

(defun lia-client-interrupt (conn eval-id)
  "Interrupts the eval EVAL-ID running on CONN."
  (lia-client-send conn `((op . "interrupt") (interrupt-id . ,eval-id))))

(provide 'lia-client)
;;; lia-client.el ends here
