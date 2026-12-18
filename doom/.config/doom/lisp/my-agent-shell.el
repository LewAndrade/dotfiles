;;; my-agent-shell.el --- Agent entry points and workspace behavior -*- lexical-binding: t; -*-
;; Maintained directly. Package setup and bindings live in config.org.
(require 'cl-lib)
(require 'seq)
(require 'map)
(require 'subr-x)
(require 'json)
(defvar agent-shell-preferred-agent-config)
(defvar agent-shell-prefer-viewport-interaction)

(defun my/agent-shell-dev ()
  "Start a Claude agent shell rooted at `~/Dev'."
  (interactive)
  (require 'agent-shell)
  (let ((default-directory (expand-file-name "~/Dev/"))
        (agent-shell-preferred-agent-config 'claude-code))
    (agent-shell '(4))))

(defun my/agent-shell-opencode-dev ()
  "Start an OpenCode agent shell rooted at `~/Dev'."
  (interactive)
  (require 'agent-shell)
  (let ((default-directory (expand-file-name "~/Dev/")))
    (agent-shell-opencode-start-agent)))

(defun my/agent-shell-opencode-temp ()
  "Start an OpenCode shell in a temporary directory."
  (interactive)
  (require 'agent-shell)
  (require 'agent-shell-opencode)
  (agent-shell-new-temp-shell :config (agent-shell-opencode-make-agent-config)))

(defun my/agent-shell-opencode-worktree ()
  "Create a Git worktree and start an OpenCode shell there."
  (interactive)
  (require 'agent-shell)
  (require 'agent-shell-opencode)
  (require 'agent-shell-worktree)
  (let ((agent-shell-preferred-agent-config 'opencode))
    (agent-shell-new-worktree-shell)))

(defun my/agent-shell-last ()
  "Switch to the last-used other agent shell, or the latest from a code buffer."
  (interactive)
  (require 'agent-shell)
  (let* ((current-shell
          (cond ((derived-mode-p 'agent-shell-mode) (current-buffer))
                ((derived-mode-p 'agent-shell-viewport-view-mode
                                 'agent-shell-viewport-edit-mode)
                 (agent-shell-shell-buffer :no-create t :no-error t))))
         (shell-buffer
          (or (seq-find (lambda (buffer) (not (eq buffer current-shell)))
                        (agent-shell-buffers))
              (user-error (if current-shell
                              "No other agent-shell buffers are open"
                            "No agent-shell buffers are open")))))
    (switch-to-buffer
     (or (when agent-shell-prefer-viewport-interaction
           (agent-shell-viewport--buffer :shell-buffer shell-buffer :existing-only t))
         shell-buffer))))

(defun my/agent-shell-claude-repository (directory)
  "Open a Claude session picker in the chosen DIRECTORY, with or without Git."
  (interactive (list (my/agent-shell-read-repository)))
  (require 'agent-shell)
  (my/agent-shell-start-in-directory directory #'agent-shell-anthropic-start-claude-code))

(defun my/agent-shell-opencode-repository (directory)
  "Open an OpenCode session picker in the chosen DIRECTORY, with or without Git."
  (interactive (list (my/agent-shell-read-repository)))
  (require 'agent-shell)
  (my/agent-shell-start-in-directory directory #'agent-shell-opencode-start-agent))

(defun my/agent-shell-start-in-directory (directory start)
  "Call START in DIRECTORY and keep project detection from replacing it."
  (let* ((default-directory (file-name-as-directory (expand-file-name directory)))
         (agent-shell-cwd-function (lambda () default-directory))
         (buffer (funcall start)))
    (with-current-buffer buffer
      (setq-local agent-shell-cwd-function (lambda () default-directory)))
    buffer))

(defvar my/agent-shell-repository-history nil
  "Previously selected directory choices for agent shells.")

(defun my/agent-shell-read-repository ()
  "Choose a known repository or browse to any existing session directory."
  (require 'projectile)
  (let* ((repositories (my/agent-shell-repository-candidates))
         (current (ignore-errors (projectile-project-root)))
         (default (and current (abbreviate-file-name current)))
         (choice (completing-read
                  "Agent directory: " (append repositories '("Browse..."))
                  nil t nil 'my/agent-shell-repository-history
                  (and (member default repositories) default)))
         (directory (if (equal choice "Browse...")
                         (read-directory-name "Session directory: " "~/Dev/" nil t)
                       choice)))
    (unless (file-directory-p directory)
      (user-error "Choose an existing directory"))
    (file-name-as-directory (expand-file-name directory))))

(defun my/agent-shell-repository-candidates ()
  "Return existing Git repositories from Dev and Projectile, without duplicates."
  (let* ((dev (expand-file-name "~/Dev/"))
         (directories (append
                       (when (file-directory-p dev)
                         (directory-files dev t directory-files-no-dot-files-regexp))
                       (bound-and-true-p projectile-known-projects)))
         (repositories
          (seq-filter (lambda (directory)
                        (and (file-directory-p directory)
                             (file-exists-p (expand-file-name ".git" directory))))
                      directories)))
    ;; file-equal-p also collapses ~/dev and ~/Dev on case-insensitive filesystems.
    (sort (mapcar (lambda (directory)
                    (abbreviate-file-name
                     (file-name-as-directory (expand-file-name directory))))
                  (seq-uniq repositories #'file-equal-p))
          #'string-lessp)))

(defun my/agent-shell-in-dir (dir)
  "Start an agent shell in DIR."
  (interactive "DAgent shell in directory: ")
  (require 'agent-shell)
  (let ((default-directory (file-name-as-directory dir)))
    (agent-shell '(4))))

(defun my/agent-shell-select-agent ()
  "Start an agent shell, choosing the agent explicitly."
  (interactive)
  (require 'agent-shell)
  (agent-shell-start :config (agent-shell-select-config :prompt "Agent")))

(defun my/agent-shell--dev-list-request (orig &rest args)
  "List Claude and OpenCode sessions throughout Dev, preserving pagination."
  (let* ((state (plist-get args :state))
         (request (plist-get args :request))
         (cwd (map-nested-elt request '(:params cwd))))
    (if (not (and (equal (map-elt request :method) "session/list")
                  (my/agent-shell--dev-picker-p state cwd)))
        (apply orig args)
      (let ((request (copy-tree request))
            (on-success (plist-get args :on-success)))
        ;; acp.el supports an omitted cwd, but agent-shell passes its current
        ;; directory. Clear it only for the Dev picker; retain its page cursor.
        (map-put! request :params
                  (or (assq-delete-all 'cwd (map-elt request :params))
                      (make-hash-table)))
        (setq args (plist-put args :request request))
        (setq args
              (plist-put
               args :on-success
               (lambda (response)
                 (let ((response (copy-tree response)))
                   (map-put! response 'sessions
                             (vconcat
                              (seq-filter
                               (lambda (session)
                                 (my/agent-shell--directory-in-dev-p
                                  (map-elt session 'cwd)))
                               (map-elt response 'sessions))))
                   (funcall on-success response)))))
        (apply orig args)))))

(defun my/agent-shell--dev-select-session (orig &rest args)
  "Resume a selected Dev session in its stored directory."
  (let ((dev-picker (my/agent-shell--dev-picker-p
                     (agent-shell--state) (agent-shell-cwd)))
        (choice (apply orig args)))
    (when dev-picker
      (when-let* ((cwd (and (listp choice) (map-elt choice 'cwd))))
        (setq-local default-directory (file-name-as-directory cwd))
        ;; Project root detection must not replace the selected worktree path.
        (setq-local agent-shell-cwd-function (lambda () default-directory))))
    choice))

(defun my/agent-shell--dev-picker-p (state cwd)
  "Return non-nil for a Claude or OpenCode shell listing the Dev root."
  (and (memq (map-nested-elt state '(:agent-config :identifier)) '(opencode claude-code))
       (stringp cwd)
       (file-equal-p (expand-file-name cwd) (expand-file-name "~/Dev/"))))

(defun my/agent-shell--directory-in-dev-p (directory)
  "Return non-nil for DIRECTORY in Dev, excluding sibling directories."
  (and (stringp directory)
       (string-prefix-p (expand-file-name "~/Dev/")
                        (file-name-as-directory (expand-file-name directory))
                        (file-name-case-insensitive-p (expand-file-name "~/Dev/")))))

(defun my/agent-shell--opencode-dev-root-sessions (orig &rest args)
  "Hide subagents after ORIG finishes listing OpenCode Dev sessions in ARGS."
  (let ((state (plist-get args :state))
        (cwd (plist-get args :cwd))
        (buffer (or (plist-get args :buffer) (current-buffer)))
        (on-success (plist-get args :on-success)))
    (when (and (eq (map-nested-elt state '(:agent-config :identifier)) 'opencode)
               (my/agent-shell--dev-picker-p state cwd)
               (not (plist-get args :cursor)))
      (setq args
            (plist-put
             args :on-success
             (lambda (sessions)
               (if (not sessions)
                   (funcall on-success sessions)
                 (my/agent-shell--opencode-root-session-ids
                  (lambda (ids)
                    (when (buffer-live-p buffer)
                      (with-current-buffer buffer
                        (funcall on-success
                                 (seq-filter
                                  (lambda (session)
                                    (gethash (map-elt session 'sessionId) ids))
                                  sessions)))))
                  (lambda (reason)
                    (when (buffer-live-p buffer)
                      (with-current-buffer buffer
                        (message "OpenCode: could not hide subagents (%s); showing all sessions"
                                 reason)
                        (funcall on-success sessions))))))))))
    (apply orig args)))

(defun my/agent-shell--opencode-root-session-ids
    (on-success on-failure &optional cursor ids seen-cursors)
  "Fetch root session IDs asynchronously, then call ON-SUCCESS with a hash table.
Call ON-FAILURE with a reason on error.  CURSOR, IDS and SEEN-CURSORS
carry pagination state; never return a partially fetched set of IDs."
  (let ((output (generate-new-buffer " *opencode-root-sessions*"))
        (errors (generate-new-buffer " *opencode-root-sessions-errors*"))
        (ids (or ids (make-hash-table :test #'equal)))
        timer)
    (condition-case err
        (let ((process
               (make-process
                :name "opencode-root-sessions" :buffer output :stderr errors
                :noquery t :connection-type 'pipe
                :command (append
                          (list my/agent-shell-opencode-executable
                                "api" "session.list" "--param" "parentID=null"
                                "--param" "limit=1000")
                          (when cursor (list "--param" (concat "cursor=" cursor))))
                :sentinel
                (lambda (process _event)
                  (when (and (memq (process-status process) '(exit signal))
                             (not (process-get process 'handled)))
                    (process-put process 'handled t)
                    (when timer (cancel-timer timer))
                    (let (next failure)
                      (unwind-protect
                          (condition-case err
                              (progn
                                (unless (zerop (process-exit-status process))
                                  (error "%s" (if (process-get process 'timed-out)
                                                  "lookup timed out" "API command failed")))
                                (with-current-buffer output
                                  (goto-char (point-min))
                                  (let ((page (json-parse-buffer
                                               :object-type 'alist :array-type 'list
                                               :null-object nil :false-object :false)))
                                    (unless (and (assq 'data page) (assq 'cursor page)
                                                 (listp (map-elt page 'data)))
                                      (error "Invalid session-list response"))
                                    (dolist (session (map-elt page 'data))
                                      (unless (and (stringp (map-elt session 'id))
                                                   (not (map-elt session 'parentID)))
                                        (error "Invalid root session"))
                                      (puthash (map-elt session 'id) t ids))
                                    (setq next (map-nested-elt page '(cursor next)))
                                    (when (or (and next (not (stringp next)))
                                              (member next seen-cursors))
                                      (error "Invalid or repeated session-list cursor")))))
                            (error (setq failure (error-message-string err))))
                        (kill-buffer output)
                        (kill-buffer errors))
                      (cond
                       (failure (funcall on-failure failure))
                       (next (my/agent-shell--opencode-root-session-ids
                              on-success on-failure next ids (cons next seen-cursors)))
                       (t (funcall on-success ids)))))))))
          (setq timer
                (run-at-time 10 nil
                             (lambda ()
                               (when (process-live-p process)
                                 (process-put process 'timed-out t)
                                 (delete-process process))))))
      (error
       (when timer (cancel-timer timer))
       (kill-buffer output)
       (kill-buffer errors)
       (funcall on-failure (error-message-string err))))))

(defvar-local my/agent-shell--badges nil
  "Response labels keyed by OpenCode message ID in this shell.")
(defvar-local my/agent-shell--badge-loading nil)

(defun my/agent-shell-chat-label (label)
  "Use the responding model and effort for OpenCode's boxed agent LABEL."
  (save-match-data
    (let* ((start (map-elt label :prompt-start))
           (badge (and start (eq (map-elt label :role) 'agent)
                       (eq (map-nested-elt (agent-shell--state) '(:agent-config :identifier))
                           'opencode)
                       (my/agent-shell--response-badge start))))
      (agent-shell-chat-boxed-label (if badge (cons (cons :text badge) label) label)))))

(defun my/agent-shell--model-badge (model)
  "Format an OpenCode MODEL reference for a compact chat badge."
  (when-let* ((id (map-elt model 'id)))
    (let ((name (pcase id
                  ("gpt-6.3-astra" "Astra 6.3")
                  ("gpt-6.2-sol" "Sol 6.2")
                  ("gemini-4-neon" "Neon 4")
                  ("gpt-6-luna" "Luna 6")
                  (_ id)))
          (effort (map-elt model 'variant)))
      (if (or (null effort) (equal effort "default")) name
        (concat name " · " (capitalize effort))))))

(defun my/agent-shell--response-id (start)
  "Find the first assistant message after START, stopping at the next turn."
  (when-let* ((marker (next-single-property-change start 'shell-maker--marker))
              (body (next-single-property-change marker 'shell-maker--marker)))
    (let ((end (next-single-property-change body 'shell-maker--marker nil (point-max)))
          (pos body) id)
      (while (and (< pos end) (not id))
        (let ((block (map-elt (get-text-property pos 'agent-shell-ui-state) :qualified-id)))
          (when (and (stringp block)
                     (string-match "-\\(msg_[[:alnum:]_-]+\\)-agent_message_chunk\\'" block))
            (setq id (match-string 1 block))))
        (setq pos (next-single-property-change pos 'agent-shell-ui-state nil end)))
      id)))

(defun my/agent-shell--response-badge (start)
  "Look up the model for the turn at START without blocking redisplay."
  (when-let* ((session (map-nested-elt (agent-shell--state) '(:session :id)))
              ((string-match-p "\\`ses_[[:alnum:]_-]+\\'" session))
              (id (my/agent-shell--response-id start)))
    (unless my/agent-shell--badges
      (setq my/agent-shell--badges (make-hash-table :test #'equal)))
    (let ((badge (gethash id my/agent-shell--badges)))
      ;; One lookup at a time, even when restoring a whole conversation.
      (unless (or badge my/agent-shell--badge-loading (file-remote-p default-directory))
        (setq my/agent-shell--badge-loading id)
        (run-at-time 0 nil #'my/agent-shell--fetch-badge (current-buffer) session id))
      (and (stringp badge) badge))))

(defun my/agent-shell--fetch-badge (shell session id)
  "Read the actual model of message ID in SESSION and redraw SHELL."
  (when (buffer-live-p shell)
    (with-current-buffer shell
      (let ((output (generate-new-buffer " *opencode-model*")))
        (cl-labels
            ((finish (badge)
               (kill-buffer output)
               (when (buffer-live-p shell)
                 (with-current-buffer shell
                   (when (equal id my/agent-shell--badge-loading)
                     (puthash id (or badge 'unavailable) my/agent-shell--badges)
                     (setq my/agent-shell--badge-loading nil)
                     (agent-shell-chat--schedule-relabel))))))
          (condition-case nil
              (make-process
               :name "opencode-model" :noquery t :connection-type 'pipe :buffer output
               :command (list my/agent-shell-opencode-executable "api" "get"
                              (format "/api/session/%s/message/%s" session id))
               :sentinel
               (lambda (process _event)
                 (when (memq (process-status process) '(exit signal))
                   (finish
                    (and (zerop (process-exit-status process))
                         (ignore-errors
                           (with-current-buffer output
                             (goto-char (point-min))
                             (my/agent-shell--model-badge
                              (map-nested-elt (json-parse-buffer :object-type 'alist :null-object nil)
                                              '(data model))))))))))
            (error (finish nil))))))))

(defun my/agent-shell-turn-models ()
  "Show recent OpenCode turns, including actual model, effort and Jev route."
  (interactive)
  (let* ((state (agent-shell--state))
         (id (map-nested-elt state '(:session :id))))
    (unless (and (eq (map-nested-elt state '(:agent-config :identifier)) 'opencode)
                 (stringp id) (string-match-p "\\`ses_[[:alnum:]_-]+\\'" id))
      (user-error "Open an OpenCode session first"))
    (make-process
     :name "opencode-turn-models" :noquery t :connection-type 'pipe
     :command (list my/agent-shell-opencode-executable "api" "get"
                    (format "/api/session/%s/message?limit=100" id))
     :buffer (generate-new-buffer " *opencode-turn-data*") :stderr nil
     :sentinel
     (lambda (process _event)
       (when (memq (process-status process) '(exit signal))
         (unwind-protect
             (condition-case nil
                 (let ((rows (with-current-buffer (process-buffer process)
                               (goto-char (point-min))
                               (my/agent-shell--turn-rows
                                (map-elt (json-parse-buffer :object-type 'alist
                                                            :array-type 'list :null-object nil)
                                         'data)))))
                   (with-current-buffer (get-buffer-create "*OpenCode turn models*")
                     (let ((inhibit-read-only t))
                       (erase-buffer)
                       (insert "Recent turns (newest first, last 100 messages including tool steps)\n\n")
                       (insert (if rows (string-join rows "\n\n") "No turns yet."))
                       (goto-char (point-min))
                       (special-mode))
                     (pop-to-buffer (current-buffer))))
               (error (message "Could not read OpenCode turn history")))
           (kill-buffer (process-buffer process))))))))

(defun my/agent-shell--turn-rows (messages)
  "Group newest-first MESSAGES by user turn, collapsing repeated tool steps."
  (let (models rows)
    (dolist (item messages)
      (pcase (map-elt item 'type)
        ("assistant"
         (let* ((model (map-elt item 'model))
                (label (format "%s (%s)" (map-elt model 'id)
                               (or (map-elt model 'variant) "default"))))
           (unless (equal label (car models)) (push label models))))
        ("user"
         (let* ((jev (map-nested-elt item '(metadata jev)))
                (confidence (map-elt jev 'confidence))
                (route (delq nil (list (map-elt jev 'choice)
                                       (when (numberp confidence) (format "%.0f%%" (* confidence 100)))
                                       (map-elt jev 'reason))))
                (summary (truncate-string-to-width
                          (string-clean-whitespace (or (map-elt item 'text) "")) 100 nil nil t)))
           (push (format "%s%s\n  %s"
                         (if models (string-join models " -> ") "No recorded response")
                         (if route (concat "  |  Jev: " (string-join route " ")) "")
                         summary) rows)
           (setq models nil)))))
    (when models (push (concat (string-join models " -> ") "\n  [Earlier prompt]") rows))
    (nreverse rows)))

(defvar my/agent-shell-hidden-opencode-providers
  '("wise-llm-gateway-bedrock")
  "OpenCode provider IDs hidden from Agent Shell's model picker.")

(defvar my/agent-shell-opencode-model-floors
  '(("gpt-astra"     . "6.3")
    ("gpt-sol"       . "6.2")
    ("gpt-terra"     . "6.1")
    ("gpt-luna"      . "6")
    ("claude-opus"   . "5.5")
    ("claude-sonnet" . "5.5")
    ("claude-haiku"  . "5.5")
    ("gemini-neon"   . "4")
    ("gemini-argon"  . "4")
    ("gemini-flash"  . "3.8"))
  "Minimum version shown per OpenCode model family in Agent Shell.
Newer versions appear alongside the floor so you can test them first;
bump the floor once you are ready to hide the older release.")

(defvar my/agent-shell-ignored-opencode-models nil
  "Explicit OpenCode `provider/model' IDs to hide (for example, a bad release).")

(defun my/agent-shell--opencode-model-family-version (model)
  "Return (FAMILY . VERSION-LIST) for OpenCode MODEL name, or nil if unknown."
  (save-match-data
    (cond
     ((string-match "\\`gpt-\\([0-9]+\\(?:\\.[0-9]+\\)*\\)-\\([a-z]+\\)\\'" model)
      (cons (concat "gpt-" (match-string 2 model))
            (version-to-list (match-string 1 model))))
     ((string-match "\\`claude-\\([a-z]+\\)-\\([0-9]+\\(?:[-.][0-9]+\\)*\\)\\'" model)
      (cons (concat "claude-" (match-string 1 model))
            (version-to-list (string-replace "-" "." (match-string 2 model)))))
     ((string-match "\\`claude-\\([0-9]+\\(?:[-.][0-9]+\\)*\\)-\\([a-z]+\\)\\'" model)
      (cons (concat "claude-" (match-string 2 model))
            (version-to-list (string-replace "-" "." (match-string 1 model)))))
     ((string-match "\\`gemini-\\([0-9]+\\(?:\\.[0-9]+\\)*\\)-\\([a-z]+\\)\\'" model)
      (cons (concat "gemini-" (match-string 2 model))
            (version-to-list (match-string 1 model)))))))

(defun my/agent-shell--keep-opencode-model-p (model-id current-id)
  "Return non-nil when OpenCode MODEL-ID should appear in Agent Shell's picker."
  (or (and current-id (equal model-id current-id))
      (and (not (member model-id my/agent-shell-ignored-opencode-models))
           (let* ((parts (split-string model-id "/" t))
                  (provider (car parts))
                  (name (mapconcat #'identity (cdr parts) "/")))
             (and (not (member provider my/agent-shell-hidden-opencode-providers))
                  (not (string-match-p
                        "-\\(?:fast\\|ultrafast\\|lite\\|preview\\)\\'" name))
                  (let* ((parsed (my/agent-shell--opencode-model-family-version name))
                         (floor (and parsed
                                     (cdr (assoc (car parsed)
                                                 my/agent-shell-opencode-model-floors)))))
                    (or (null floor)
                        (version-list-<= (version-to-list floor) (cdr parsed)))))))))

(defun my/agent-shell--filter-opencode-models (orig state &rest args)
  "Filter OpenCode's model picker using version floors while keeping other agents."
  (let ((models (apply orig state args)))
    (if (not (eq (map-nested-elt state '(:agent-config :identifier)) 'opencode))
        models
      (let ((current-id (and (fboundp 'agent-shell--current-model-id)
                             (agent-shell--current-model-id state))))
        (seq-filter (lambda (model)
                      (my/agent-shell--keep-opencode-model-p
                       (map-elt model :model-id) current-id))
                    models)))))

(defun my/agent-shell--blank-agent-chunk-p (state notification)
  "Return non-nil when NOTIFICATION starts an agent message with whitespace only."
  (when (and (not (map-elt state :pending-restore))
             (equal (map-elt notification 'method) "session/update"))
    (let* ((update (map-nested-elt notification '(params update)))
           (content (map-elt update 'content))
           (text (map-elt content 'text))
           (message-id (map-elt update 'messageId)))
      (and (equal (map-elt update 'sessionUpdate) "agent_message_chunk")
           (equal (map-elt content 'type) "text")
           (stringp text)
           (string-blank-p text)
           (if message-id
               (not (equal message-id (map-elt state :last-agent-message-id)))
             (not (equal (map-elt state :last-entry-type) "agent_message_chunk")))))))

(defun my/agent-shell--skip-blank-agent-chunks (orig &rest args)
  "Ignore whitespace-only `agent_message_chunk' updates before a reply starts.
Models such as Gemini 4 Neon emit `\\n\\n' text parts between reasoning and
tool calls, which splits activity groups and leaves multi-line gaps."
  (unless (my/agent-shell--blank-agent-chunk-p
           (plist-get args :state) (plist-get args :acp-notification))
    (apply orig args)))

(defun my/agent-shell-claim-perspective ()
  "Add this shell buffer to the current perspective."
  (when (and (bound-and-true-p persp-mode)
             (fboundp 'persp-add-buffer))
    (persp-add-buffer (current-buffer) (get-current-persp) nil nil)))

(defun my/agent-shell-normal-state-after-send (&rest _)
  "Return to normal state once a prompt has been sent."
  (when (and (derived-mode-p 'agent-shell-mode)
             (bound-and-true-p evil-local-mode)
             (evil-insert-state-p))
    (evil-normal-state)))

(defun my/agent-shell-diff-display-fn (buffer alist)
  "Display BUFFER as a bottom or right popup depending on the layout."
  (let* ((side (if (window-full-width-p (selected-window)) 'right 'bottom))
         (alist (cons (cons 'side side)
                      (if (eq side 'right)
                          (cons '(window-width . 0.5) alist)
                        (cons '(window-height . 0.4) alist)))))
    (+popup-display-buffer-stacked-side-window-fn buffer alist)))

(provide 'my-agent-shell)
;;; my-agent-shell.el ends here
