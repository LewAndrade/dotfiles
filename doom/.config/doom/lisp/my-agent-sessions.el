;;; my-agent-sessions.el --- Native titles, pickers, resume and deletion -*- lexical-binding: t; -*-
;; Maintained directly. Provider deletion must succeed before local cleanup.
(require 'cl-lib)
(require 'seq)
(require 'map)
(require 'subr-x)
(require 'json)
(require 'url-util)
(defvar agent-recall--index)
(defvar agent-shell--state)
(defvar-local my/agent-shell-title-subscribed nil)
(defvar my/agent-shell-opencode-executable "opencode"
  "OpenCode CLI, used for native session titles, listing and deletion.")

(defvar my/agent-shell-session-title-width 110
  "Width at which the resume picker truncates a session title.")

(defun my/agent-shell-session-title (acp-session)
  "Return ACP-SESSION's title, preserving legacy labels pending migration."
  (let* ((id (map-elt acp-session 'sessionId))
         (legacy (and id (fboundp 'agent-recall-metadata-get)
                      (agent-recall-metadata-get id 'label)))
         (title (or legacy (map-elt acp-session 'title)
                    (and (fboundp 'agent-recall-session-label)
                         (agent-recall-session-label id))
                    "Untitled")))
    (if (> (length title) my/agent-shell-session-title-width)
        (concat (substring title 0 (- my/agent-shell-session-title-width 3)) "...")
      title)))

(defun my/agent-shell--session-files (session-id)
  "Return indexed transcript files belonging to SESSION-ID."
  (require 'agent-recall)
  (agent-recall--index-ensure)
  (let (files)
    (maphash (lambda (file entry)
               (when (and (file-exists-p file)
                          (equal session-id
                                 (or (plist-get entry :session-id)
                                     (agent-recall--resolve-session-id file))))
                 (push file files)))
             agent-recall--index)
    files))

(defun my/agent-shell--session-buffer (session-id)
  "Return the live shell buffer showing SESSION-ID, if any."
  (seq-find (lambda (buffer)
              (with-current-buffer buffer
                (equal session-id
                       (map-nested-elt agent-shell--state '(:session :id)))))
            (agent-shell-buffers)))

(defun my/agent-shell--rename-buffer (buffer label)
  "Rename BUFFER, and its viewport if any, to LABEL."
  (when (and (buffer-live-p buffer) label (not (string-empty-p label)))
    ;; `rename-buffer' alone leaves the buffer detached from its process:
    ;; shell-maker resolves both through `shell-maker-buffer-name'.
    (let ((viewport (get-buffer (concat (buffer-name buffer) " [viewport]"))))
      (shell-maker-set-buffer-name buffer label)
      (when (buffer-live-p viewport)
        (with-current-buffer viewport
          (rename-buffer (concat (buffer-name buffer) " [viewport]") t))))))

(defun my/agent-shell-name-session (&optional shell-buf manual)
  "Regenerate the OpenCode title in SHELL-BUF; with MANUAL, read a name."
  (interactive)
  (let* ((buffer (or shell-buf
                     (agent-shell-shell-buffer :no-create t :no-error t)
                     (user-error "No agent-shell buffer found")))
         (id (with-current-buffer buffer
               (map-nested-elt agent-shell--state '(:session :id)))))
    (unless (my/agent-shell--opencode-session-p id)
      (user-error "Native naming needs an initialized OpenCode session"))
    (my/agent-shell-label-session
     id buffer (when manual (read-string "Session name: "
                                          (agent-recall-session-label id))))))

(defun my/agent-shell-rename-session (&optional shell-buf)
  "Read and save a native OpenCode name for SHELL-BUF's session."
  (interactive)
  (my/agent-shell-name-session shell-buf t))

(defun my/agent-shell-label-session (session-id &optional _buffer title)
  "Regenerate SESSION-ID's native title, or set a nonempty TITLE manually."
  (when (and title (string-empty-p (string-trim title)))
    (user-error "Enter a nonempty session name"))
  (message "OpenCode: updating session title...")
  (my/agent-shell--title-update
   session-id title
   (lambda (name err)
     (if err (message "OpenCode: title unchanged locally: %s" err)
       (message "OpenCode: named %s" name)))))

(defun my/agent-shell--title-update (id title callback)
  "Set ID's TITLE, or regenerate with nil; call CALLBACK with (TITLE ERROR).
Only a verified, changed generated title retires a legacy label."
  (unless (my/agent-shell--opencode-session-p id)
    (user-error "Native naming is available only for OpenCode sessions"))
  (let ((path (concat "/api/session/" (url-hexify-string id))))
    (my/agent-shell--title-api
     "get" path nil
     (lambda (before err)
       (if err (funcall callback nil err)
         (my/agent-shell--title-api
          ;; Live 2.4.3 returned 204 for null without generating; empty works.
          "patch" path (json-encode `((title . ,(or title ""))))
          (lambda (_response err)
            (if err (funcall callback nil err)
              ;; PATCH returns 204, not the generated title.
              (my/agent-shell--title-api
               "get" path nil
               (lambda (after err)
                 (let ((name (map-elt (map-elt after 'data) 'title))
                       (old (map-elt (map-elt before 'data) 'title)))
                   (cond
                    (err (funcall callback nil err))
                    ((not (my/agent-shell--title-valid-p name))
                     (funcall callback nil "OpenCode returned no title"))
                    ((and title (not (equal name title)))
                     (funcall callback nil "The stored title differs; refresh and retry"))
                    ((and (not title) (equal name old))
                     (funcall callback nil "OpenCode kept its existing title"))
                    (t
                     (my/agent-shell--title-cache id name t)
                     (funcall callback name nil))))))))))))))

(defvar my/agent-shell-title-timeout 90
  "Seconds before a title update stops waiting locally; reads cap at five.")

(defun my/agent-shell--title-api (method path data callback)
  "Call OpenCode METHOD PATH with optional DATA asynchronously.
Call CALLBACK once with (RESPONSE ERROR).  A 204 response is nil."
  (let ((output (generate-new-buffer " *opencode-title*"))
        (errors (generate-new-buffer " *opencode-title-errors*"))
        timer finished)
    (cl-labels ((finish (response err)
                  (unless finished
                    (setq finished t)
                    (when timer (cancel-timer timer))
                    (kill-buffer output)
                    (kill-buffer errors)
                    (funcall callback response err))))
      (condition-case _err
          (let ((process
                 (make-process
                  :name "opencode-title" :buffer output :stderr errors
                  :noquery t :connection-type 'pipe
                  :command (append (list my/agent-shell-opencode-executable
                                         "api" method path)
                                   (when data (list "--data" data)))
                  :sentinel
                  (lambda (process _event)
                    (when (and (not finished) (not (process-live-p process)))
                      (if (not (zerop (process-exit-status process)))
                          (finish nil "API request failed; check OpenCode service/authentication")
                        (let ((response
                               (condition-case nil
                                   (with-current-buffer output
                                     (unless (string-empty-p (string-trim (buffer-string)))
                                       (json-parse-string (buffer-string)
                                                          :object-type 'alist
                                                          :array-type 'list
                                                          :null-object nil)))
                                 (error :invalid))))
                          (if (eq response :invalid)
                              (finish nil "Invalid API response")
                            (finish response nil)))))))))
            (setq timer
                  (run-with-timer
                   (if (equal method "get") (min 5 my/agent-shell-title-timeout)
                     my/agent-shell-title-timeout) nil
                   (lambda ()
                     (unless finished
                       ;; Stop the client, not the server's in-flight generation.
                       (set-process-sentinel process #'ignore)
                       (when (process-live-p process) (delete-process process))
                       (finish nil "Request timed out; the server may still update the title")))))
            process)
        (error (finish nil "Could not start the OpenCode CLI"))))))

(defun my/agent-shell--title-valid-p (title)
  "Return non-nil for a nonblank string TITLE."
  (and (stringp title) (not (string-empty-p (string-trim title)))))

(defun my/agent-shell--recall-title (orig id)
  "Return legacy label from ORIG, otherwise ID's cached native title."
  (or (funcall orig id)
      (and (my/agent-shell--opencode-session-p id)
           (agent-recall-metadata-get id 'opencode-title))))

(defun my/agent-recall-with-native-titles (orig &rest args)
  "Refresh native titles before opening a recall picker through ORIG and ARGS.
Use cached titles if OpenCode is unavailable."
  (let ((buffer (current-buffer)))
    (my/agent-shell-refresh-titles
     (lambda (_sessions err)
       (when err (message "OpenCode titles unavailable; using cached names"))
       (when (buffer-live-p buffer)
         (with-current-buffer buffer (apply orig args)))))))

(defun my/agent-shell--title-cache (id title &optional explicit)
  "Cache ID's native TITLE.  EXPLICIT retires its active legacy label safely."
  (when (and (my/agent-shell--opencode-session-p id)
             (my/agent-shell--title-valid-p title))
    (require 'agent-recall)
    (let ((legacy (agent-recall-metadata-get id 'label)))
      (agent-recall-metadata-merge
       id (append `((opencode-title . ,title))
                  (when explicit
                    (append (when legacy `((legacy-label . ,legacy)))
                            '((label . nil))))))
      (let ((display (if (and legacy (not explicit)) legacy title)))
        (when-let* ((buffer (my/agent-shell--session-buffer id)))
          (with-current-buffer buffer
            (agent-shell--set-session-title title))
          (my/agent-shell--rename-buffer buffer display))))))

(defun my/agent-shell--cache-session-titles (orig &rest args)
  "Cache native titles returned by ACP session/list through ORIG and ARGS."
  (let ((success (plist-get args :on-success)))
    (setq args
          (plist-put args :on-success
                     (lambda (sessions)
                       (mapc (lambda (session)
                               (my/agent-shell--title-cache
                                (map-elt session 'sessionId) (map-elt session 'title)))
                             sessions)
                       (funcall success sessions))))
    (apply orig args)))

(defun my/agent-shell-enable-titles ()
  "Mirror OpenCode title events in this buffer and restore legacy names."
  (unless my/agent-shell-title-subscribed
    (setq my/agent-shell-title-subscribed
          (agent-shell-subscribe-to :shell-buffer (current-buffer)
                                    :on-event #'my/agent-shell--title-event)))
  (my/agent-shell--title-event '((:event . session-restored))))

(defun my/agent-shell--title-event (event)
  "Reflect title and lifecycle EVENT in the current shell buffer."
  (when-let* ((id (map-nested-elt agent-shell--state '(:session :id))))
    (pcase (map-elt event :event)
      ('session-title-changed
       (my/agent-shell--title-cache id (map-nested-elt event '(:data :title))))
      ((or 'session-restored 'init-finished)
       (when-let* ((name (agent-recall-session-label id)))
         (my/agent-shell--rename-buffer (current-buffer) name))))))

(defun my/agent-shell-label-sessions (&optional regenerate)
  "Generate missing OpenCode titles; with REGENERATE, regenerate known titles.
Fetch all root sessions first, and confirm before making model requests."
  (interactive "P")
  (my/agent-shell-refresh-titles
   (lambda (sessions err)
     (if err (message "OpenCode: could not list titles: %s" err)
       (let ((pending (seq-filter
                       (lambda (session)
                         (and (or regenerate
                                  (not (my/agent-shell--title-valid-p
                                        (map-elt session 'title)))
                                  (string-prefix-p "New session - " (map-elt session 'title)))
                              (or regenerate
                                  (not (agent-recall-metadata-get
                                        (map-elt session 'id) 'label)))))
                       sessions)))
         (if (not pending) (message "OpenCode: all root sessions already have titles")
           (when (y-or-n-p (format "Generate %d OpenCode title(s) using the title model? "
                                  (length pending)))
             (my/agent-shell--title-next pending 0 0))))))))

(defun my/agent-shell--title-next (pending done failed)
  "Regenerate PENDING titles sequentially, tracking DONE and FAILED counts."
  (if (null pending)
      (message "OpenCode: updated %d titles (%d failed or unchanged)" done failed)
    (my/agent-shell--title-update
     (map-elt (car pending) 'id) nil
     (lambda (title _err)
       (my/agent-shell--title-next (cdr pending)
                                  (+ done (if title 1 0))
                                  (+ failed (if title 0 1)))))))

(defun my/agent-shell-refresh-titles (&optional callback cursor collected seen)
  "Refresh recall's native title cache from all root sessions.
Call optional CALLBACK with (SESSIONS ERROR), only after every page succeeds.
CURSOR, COLLECTED and SEEN carry pagination state."
  (interactive)
  (my/agent-shell--title-api
   "get" (concat "/api/session?parentID=null&limit=1000"
                  (when cursor (concat "&cursor=" (url-hexify-string cursor))))
   nil
   (lambda (response err)
     (let ((sessions (map-elt response 'data))
           (next (map-nested-elt response '(cursor next))))
       (cond
        (err (when callback (funcall callback nil err)))
        ((not (and (assq 'data response) (listp sessions)))
         (when callback (funcall callback nil "Invalid session list")))
        ((and next (member next (cons cursor seen)))
         (when callback (funcall callback nil "Repeated session cursor")))
        (next (my/agent-shell-refresh-titles callback next
                                             (append collected sessions)
                                             (cons cursor seen)))
        (t
         (let ((all (append collected sessions)))
           (dolist (session all)
             (my/agent-shell--title-cache (map-elt session 'id) (map-elt session 'title)))
           (when callback (funcall callback all nil)))))))))

(defvar my/agent-shell--picker-choices nil
  "Latest (LABEL . TOKEN) choices offered by the session picker.
Captured so a minibuffer key can map the highlighted row back to its
session; the picker builds this mapping inside a `let', so there is no
other way to reach it.")

(defun my/agent-shell--capture-picker-choices (choices)
  "Remember CHOICES, then return them unchanged."
  (setq my/agent-shell--picker-choices choices)
  choices)

(defun my/agent-shell--picker-session ()
  "Return the acp-session for the highlighted picker row, or nil."
  (when-let* ((candidate (and (fboundp 'vertico--candidate)
                              (substring-no-properties (vertico--candidate))))
              (token (cdr (assoc candidate my/agent-shell--picker-choices))))
    ;; Rows like "New shell" carry a keyword; only sessions are actionable.
    (and (not (keywordp token)) token)))

(defun my/agent-shell-picker-relabel ()
  "Regenerate the highlighted OpenCode title; with a prefix, read a name.
The row itself does not change: the picker builds its candidates once, so
the new name shows on the next open."
  (interactive)
  (let* ((session (or (my/agent-shell--picker-session)
                      (user-error "No session on this row")))
         (id (or (map-elt session 'sessionId)
                 (user-error "Row has no session id"))))
    (my/agent-shell-label-session
     id nil (when current-prefix-arg
              (read-string "Session name: " (map-elt session 'title))))))

(defvar my/agent-shell-picker-map
  (let ((map (make-sparse-keymap)))
    (define-key map (kbd "C-c C-r") #'my/agent-shell-picker-relabel)
    (define-key map (kbd "C-c C-k") #'my/agent-shell-picker-delete)
    map)
  "Extra keys available while the session picker is open.")

(defun my/agent-shell--picker-with-keys (orig &rest args)
  "Run ORIG with `my/agent-shell-picker-map' over the minibuffer map."
  (minibuffer-with-setup-hook
      (lambda ()
        (use-local-map (make-composed-keymap my/agent-shell-picker-map
                                             (current-local-map))))
    (apply orig args)))

(defvar my/agent-shell-picker-hint
  '(("C-c C-r" . "relabel")
    ("C-c C-k" . "delete"))
  "Keys advertised in the session picker prompt, as (KEY . DESCRIPTION).")

(defun my/agent-shell--picker-hint ()
  "Return the picker key hint, ready to splice into a prompt.
Bracketed so it stays legible against the prompt's own trailing colon,
and in a terminal where the faces below may not render."
  (concat "  " (propertize "[" 'face 'shadow)
          (mapconcat (lambda (pair)
                       (concat (propertize (car pair) 'face 'help-key-binding)
                               " " (propertize (cdr pair) 'face 'shadow)))
                     my/agent-shell-picker-hint
                     (propertize " · " 'face 'shadow))
          (propertize "]" 'face 'shadow)))

(defun my/agent-shell--picker-prompt (orig &rest args)
  "Run ORIG with the key hint spliced into the picker's prompt."
  (cl-letf* ((inner (symbol-function 'completing-read))
             ((symbol-function 'completing-read)
              (lambda (prompt &rest rest)
                (apply inner
                       (if (string-prefix-p "Start shell" prompt)
                           (replace-regexp-in-string
                            ": \\'" (concat (my/agent-shell--picker-hint) ": ")
                            prompt t t)
                         prompt)
                       rest))))
    (apply orig args)))

(defun my/agent-shell--session-store-files (session-id)
  "Return Claude Code store files for SESSION-ID, across all projects."
  (let ((projects (expand-file-name "projects" agent-recall-claude-config-dir)))
    (when (file-directory-p projects)
      (seq-filter #'file-exists-p
                  (mapcar (lambda (dir)
                            (expand-file-name (concat session-id ".jsonl") dir))
                          (directory-files projects t directory-files-no-dot-files-regexp))))))

(defun my/agent-shell--session-delete-request (session-id)
  "Ask the agent to forget SESSION-ID, best effort.
Failure is ignored: `session/delete' is an unstable ACP feature, and the
file removal below is what the picker actually reads."
  (when-let* ((buffer (seq-find (lambda (b)
                                  (with-current-buffer b
                                    (map-elt agent-shell--state :client)))
                                (agent-shell-buffers)))
              (client (with-current-buffer buffer
                        (map-elt agent-shell--state :client))))
    (ignore-errors
      (acp-send-request
       :client client
       :request (acp-make-session-delete-request :session-id session-id)
       :buffer buffer
       :on-success #'ignore
       :on-failure #'ignore))))

(defun my/agent-shell--opencode-session-p (session-id)
  "Return non-nil when SESSION-ID belongs to OpenCode rather than Claude."
  (and (stringp session-id) (string-prefix-p "ses_" session-id)))

(defun my/agent-shell--opencode-sessions (&optional limit)
  "Return OpenCode's sessions as a list of alists, newest first."
  (when-let* ((exe (executable-find my/agent-shell-opencode-executable)))
    (with-temp-buffer
      (when (zerop (call-process exe nil t nil
                                 "session" "list" "--format" "json"
                                 "-n" (number-to-string (or limit 200))))
        (goto-char (point-min))
        (ignore-errors
          (json-parse-buffer :object-type 'alist :array-type 'list))))))

(defun my/agent-shell--opencode-session-delete (session-id)
  "Delete SESSION-ID from OpenCode's database.  Return non-nil on success."
  (when-let* ((exe (executable-find my/agent-shell-opencode-executable)))
    (zerop (call-process exe nil nil nil "session" "delete" session-id))))

(defun my/agent-shell-delete-session (session-id &optional label no-confirm)
  "Delete SESSION-ID everywhere: store, label, transcripts and index.
LABEL names the session when asking.  With NO-CONFIRM, skip the prompt.
Returns non-nil when something was deleted."
  (when (my/agent-shell--session-buffer session-id)
    (user-error "That session is open; close its shell first"))
  (let* ((opencode (my/agent-shell--opencode-session-p session-id))
         (transcripts (my/agent-shell--session-files session-id))
         (store (unless opencode (my/agent-shell--session-store-files session-id)))
         (name (or label
                   (agent-recall-session-label session-id)
                   session-id)))
    (unless (or transcripts store opencode)
      (user-error "Nothing on disk for session %s" session-id))
    (when (or no-confirm
              (y-or-n-p
               (format "Delete %S, its %d transcript(s) and %s? "
                       name (length transcripts)
                       (if opencode
                           "its OpenCode session"
                         (format "%d store file(s)" (length store))))))
      (if opencode
          (unless (my/agent-shell--opencode-session-delete session-id)
            (user-error "OpenCode did not delete %s; local transcripts and label were kept"
                        session-id))
        (my/agent-shell--session-delete-request session-id))
      (agent-recall-metadata-merge
       session-id '((label . nil) (opencode-title . nil) (legacy-label . nil)))
      (dolist (file transcripts)
        (ignore-errors (delete-file file))
        (remhash file agent-recall--index))
      (dolist (file store)
        (ignore-errors (delete-file file)))
      (agent-recall--index-save)
      (message "agent-shell: deleted %s" name)
      t)))

(defun my/agent-shell-picker-delete ()
  "Delete the session on the highlighted picker row, then close the picker."
  (interactive)
  (let* ((session (or (my/agent-shell--picker-session)
                      (user-error "No session on this row")))
         (id (or (map-elt session 'sessionId)
                 (user-error "Row has no session id")))
         (label (agent-recall-session-label id)))
    (when (my/agent-shell-delete-session id label)
      (abort-recursive-edit))))

(defun my/agent-shell-delete-sessions ()
  "Pick a past session by name and delete it."
  (interactive)
  (require 'agent-recall)
  (agent-recall-reindex)
  (let* ((choices (my/agent-shell--deletable-sessions))
         (_ (unless choices (user-error "No sessions found")))
         (pick (completing-read "Delete session: " choices nil t))
         (id (cdr (assoc pick choices))))
    (my/agent-shell-delete-session id pick)))

(defvar my/agent-shell-store-preview-lines 40
  "Lines read from a session store file when previewing its first prompt.")

(defun my/agent-shell--store-preview (file)
  "Return the first human written prompt in FILE, else its slash command."
  (with-temp-buffer
    (insert-file-contents file nil 0 200000)
    (goto-char (point-min))
    (let ((seen 0) (found nil) (command nil))
      (while (and (not found)
                  (< seen my/agent-shell-store-preview-lines)
                  (not (eobp)))
        (let* ((line (buffer-substring-no-properties
                      (line-beginning-position) (line-end-position)))
               (entry (ignore-errors (json-parse-string line :object-type 'alist)))
               (content (and (equal "user" (map-elt entry 'type))
                             (map-nested-elt entry '(message content)))))
          (when (stringp content)
            (let ((text (string-trim content)))
              (if (string-prefix-p "<" text)
                  (when (and (not command)
                             (string-match "<command-name>\\([^<]+\\)" text))
                    (setq command (match-string 1 text)))
                (setq found text)))))
        (setq seen (1+ seen))
        (forward-line 1))
      (or found command))))

(defun my/agent-shell--claude-deletable ()
  "Return (DISPLAY . ID) rows for Claude's stored sessions."
  (let* ((projects (expand-file-name "projects" agent-recall-claude-config-dir))
         (dirs (when (file-directory-p projects)
                 (directory-files projects t directory-files-no-dot-files-regexp)))
         (rows nil))
    (dolist (dir dirs)
      (dolist (file (directory-files dir t "\\.jsonl\\'"))
        (let* ((id (file-name-base file))
               (label (or (agent-recall-session-label id)
                          (my/agent-shell--store-preview file)
                          id))
               (stamp (format-time-string
                       "%Y-%m-%d %H:%M"
                       (file-attribute-modification-time (file-attributes file)))))
          (push (cons (format "%s  %s  [%s]" stamp
                              (truncate-string-to-width label 70)
                              (file-name-nondirectory dir))
                      id)
                rows))))
    rows))

(defun my/agent-shell--opencode-deletable ()
  "Return (DISPLAY . ID) rows for OpenCode's sessions."
  (mapcar
   (lambda (session)
     (let* ((id (alist-get 'id session))
            (label (or (agent-recall-session-label id)
                       (alist-get 'title session)
                       id))
            ;; `updated' is epoch milliseconds.
            (stamp (format-time-string
                    "%Y-%m-%d %H:%M"
                    (seconds-to-time (/ (or (alist-get 'updated session) 0) 1000))))
            (dir (file-name-nondirectory
                  (directory-file-name (or (alist-get 'directory session) "")))))
       (cons (format "%s  %s  [%s]" stamp
                     (truncate-string-to-width label 70)
                     (if (string-empty-p dir) "?" dir))
             id)))
   (my/agent-shell--opencode-sessions)))

(defun my/agent-shell--deletable-sessions ()
  "Return an alist of (DISPLAY . SESSION-ID) across both agents' stores."
  (sort (append (my/agent-shell--claude-deletable)
                (my/agent-shell--opencode-deletable))
        (lambda (a b) (string> (car a) (car b)))))

(defface my/agent-recall-preview
  '((t :slant normal :weight normal))
  "Face for the transcript preview in the resume picker.
Specifies no colours on purpose.  An unspecified foreground falls back to
the default text colour, which is what this column wants, while leaving
the background unspecified lets `vertico-current' show through on the
selected row.  Inheriting `default' instead looks identical until a row is
selected, then its explicit :background wins over the selection highlight,
because vertico appends `vertico-current' and existing attributes take
precedence.  `completions-annotations' is still avoided: vertico only
applies it when the annotation carries no face at all.")

(defface my/agent-recall-timestamp
  '((t :inherit font-lock-comment-face :slant normal))
  "Face for the timestamp in the resume picker.
Secondary to the preview.  Replaces `shadow', which is #D6D6D6 and so
legible on the dark theme but not on the light one.")

(defun my/agent-recall--newest-per-session ()
  "Return a hash of session id to (TIMESTAMP FILE ENTRY), newest transcript won."
  (let ((newest (make-hash-table :test 'equal)))
    (maphash
     (lambda (file entry)
       (when (file-exists-p file)
         (when-let* ((id (or (plist-get entry :session-id)
                             (agent-recall--resolve-session-id file))))
           (let ((stamp (or (plist-get entry :timestamp) ""))
                 (prev (gethash id newest)))
             (when (or (null prev) (string< (car prev) stamp))
               (puthash id (list stamp file entry) newest))))))
     agent-recall--index)
    newest))

(defun my/agent-recall-resume ()
  "Resume a past session, one row per session rather than per transcript."
  (interactive)
  (require 'agent-recall)
  (agent-recall--index-ensure)
  (let ((rows nil))
    (maphash
     (lambda (id triple)
       (let* ((stamp (nth 0 triple))
              (file (nth 1 triple))
              (entry (nth 2 triple))
              (display (concat (agent-recall--provider-icon file entry)
                               (format "[%s] " (plist-get entry :project))
                               (propertize (agent-recall--display-timestamp stamp)
                                           'face 'my/agent-recall-timestamp)
                               (agent-recall--label-suffix id))))
         (push (list (propertize display 'agent-recall-file file)
                     file id (or (plist-get entry :preview) "") stamp)
               rows)))
     (my/agent-recall--newest-per-session))
    (unless rows
      (user-error "No resumable sessions found"))
    (setq rows (sort rows (lambda (a b) (string> (nth 4 a) (nth 4 b)))))
    (let* ((selection
            (completing-read
             "Resume session: "
             (lambda (string pred action)
               (if (eq action 'metadata)
                   `(metadata
                     (display-sort-function . identity)
                     (cycle-sort-function . identity)
                     (annotation-function
                      . ,(lambda (candidate)
                           (when-let* ((row (assoc candidate rows))
                                       (preview (nth 3 row)))
                             (unless (string-empty-p preview)
                               (concat "  " (propertize
                                             preview
                                             'face 'my/agent-recall-preview)))))))
                 (complete-with-action action (mapcar #'car rows) string pred)))
             nil t))
           (row (or (when-let* ((file (agent-recall--candidate-file selection)))
                      (seq-find (lambda (r) (equal (nth 1 r) file)) rows))
                    (assoc selection rows))))
      (when row
        (agent-recall--start-resume (nth 2 row) (nth 1 row))))))

(provide 'my-agent-sessions)
;;; my-agent-sessions.el ends here
