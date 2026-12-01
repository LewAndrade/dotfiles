;;; my-org-calendar.el --- Personal calendar authorization and guards -*- lexical-binding: t; -*-
;; Maintained directly. Startup and integrations are wired in config.org.
(require 'my-org-workflow)

(defvar my/org-calendar-id nil
  "Canonical ID of the personal Google Calendar configured in private settings.")

(defvar my/org-calendar-settings-file
  (expand-file-name "~/.config/doom-private/org-calendar.el")
  "Untracked settings for personal Google Calendar sync.")

(defun my/org-calendar-open-auth-url (url &rest _)
  "Open authorization URL in Zen, with a clipboard fallback."
  (kill-new url)
  (when (display-graphic-p)
    (gui-set-selection 'CLIPBOARD url))
  (with-current-buffer (get-buffer-create "*Personal Calendar Authorization*")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (insert "Open this link in Zen with your personal Google account.\n"
              "It is also copied to your clipboard. Keep Emacs running until authorization completes.\n\n"
              url "\n"))
    (special-mode))
  (display-buffer "*Personal Calendar Authorization*")
  (if (file-directory-p "/Applications/Zen.app")
      (start-process "org-calendar-zen" nil "open" "-a" "/Applications/Zen.app" url)
    (message "Open Zen and paste the calendar authorization link from your clipboard")))

(defvar my/org-calendar-login-process nil
  "Separate process handling personal calendar login.")
(defvar my/org-calendar-access-token nil
  "Personal calendar access token, held only in memory.")
(defvar my/org-calendar-token-expiration nil
  "Expiration of the current calendar access token, as Unix seconds.")
(defvar my/org-calendar-token-passphrase nil
  "Token-store passphrase held only in memory until Emacs exits.")
(defvar my/org-calendar-keychain-enabled nil
  "Non-nil after opting in to macOS Keychain automatic unlock.")
(defvar my/org-calendar-keychain-helper-file nil
  "Native helper used only for the calendar token-store Keychain item.")
(defvar my/org-calendar-auth-finished-hook nil
  "Functions called with SUCCESS and BACKGROUND after authorization completes.")
(defvar my/org-calendar-auth-problem nil
  "Last safe authorization error category: temporary, authorization, or unlock.")
(defvar my/org-calendar-auth-retry-after 0
  "Earliest Unix time for retrying a failed background refresh.")

(defun my/org-calendar-show-login-status (text &optional reset)
  "Keep login status TEXT visible; clear older status when RESET is non-nil."
  (with-current-buffer (get-buffer-create "*Personal Calendar Authorization*")
    (let ((inhibit-read-only t))
      (when reset (erase-buffer))
      (goto-char (point-max))
      (insert text "\n"))
    (special-mode))
  (display-buffer "*Personal Calendar Authorization*"))
(defvar my/org-calendar-auth-worker-file
  (expand-file-name "lisp/org-calendar-auth.el"
                    (file-name-directory
                     (file-truename
                      (expand-file-name "config.org"
                                        (or (bound-and-true-p doom-user-dir) user-emacs-directory)))))
  "Batch worker for calendar authorization.")

(load (expand-file-name "org-calendar-config.el"
                        (file-name-directory my/org-calendar-auth-worker-file)) nil t)

(autoload 'my/org-calendar-week
  (expand-file-name "org-calendar-view.el" (file-name-directory my/org-calendar-auth-worker-file))
  "Open the editable SVG week." t)

(autoload 'my/org-sync-open
  (expand-file-name "org-sync-ui.el" (file-name-directory my/org-calendar-auth-worker-file))
  "Open the Personal Calendar integration." t)

(autoload 'my/org-work-sync-open
  (expand-file-name "org-work-sync-ui.el" (file-name-directory my/org-calendar-auth-worker-file))
  "Open work task sync and read-only Wise meetings." t)

(autoload 'my/org-availability-preview
  (expand-file-name "org-availability-preview.el" (file-name-directory my/org-calendar-auth-worker-file))
  "Preview proposed Wise busy blocks locally, without publishing anything." t)

(autoload 'my/org-week-color-demo
  (expand-file-name "org-week-color-demo.el" (file-name-directory my/org-calendar-auth-worker-file))
  "Show local-only color samples tonight." t)

(defun my/org-calendar-session-ready-p ()
  "Return non-nil when this session has a token with a minute to spare."
  (and (stringp my/org-calendar-access-token)
       (not (string-empty-p my/org-calendar-access-token))
       (numberp my/org-calendar-token-expiration)
        (> my/org-calendar-token-expiration (+ (float-time) 60))))

(defun my/org-calendar-unlock-available-p ()
  "Return non-nil if memory or the opted-in Keychain can supply the unlock."
  (or my/org-calendar-token-passphrase
      (and my/org-calendar-keychain-enabled my/org-calendar-keychain-helper-file
           (file-executable-p my/org-calendar-keychain-helper-file))))

(defun my/org-calendar-access-token (original calendar-id)
  "Never wait for browser login in the editor for the personal CALENDAR-ID."
  (if (equal calendar-id my/org-calendar-id)
      (if (my/org-calendar-session-ready-p)
          my/org-calendar-access-token
        (user-error "Calendar login required: open Integrations (SPC n I) and authorize Calendar"))
    (funcall original calendar-id)))

(defun my/org-calendar-refresh-token (original calendar-id)
  "Fail without blocking when the personal calendar rejects its token."
  (if (equal calendar-id my/org-calendar-id)
      (progn
        (setq my/org-calendar-access-token nil my/org-calendar-token-expiration nil)
        (deferred:fail "Calendar authorization rejected; authorize Calendar in Integrations (SPC n I), then retry"))
    (funcall original calendar-id)))

(defun my/org-calendar-login-filter (process output)
  "Handle worker OUTPUT without putting tokens in a visible buffer."
  (let ((pending (concat (or (process-get process 'pending) "") output)))
    (while (string-match "\n" pending)
      (let ((line (substring pending 0 (match-beginning 0))))
        (setq pending (substring pending (match-end 0)))
        (cond
          ((string-prefix-p "ORG-CALENDAR URL " line)
           (if (process-get process 'background)
               (my/org-calendar-stop-login process)
             (my/org-calendar-open-auth-url
              (json-parse-string (substring line (length "ORG-CALENDAR URL "))))))
         ((string-prefix-p "ORG-CALENDAR TOKEN " line)
          (let ((data (json-parse-string (substring line (length "ORG-CALENDAR TOKEN "))
                                       :object-type 'plist)))
            (setq my/org-calendar-access-token (plist-get data :token)
                  my/org-calendar-token-expiration (plist-get data :expiration))
            (process-put process 'authenticated (my/org-calendar-session-ready-p))))
         ((string-prefix-p "ORG-CALENDAR ERROR " line)
           (process-put process 'login-error t)
           (process-put process 'failure-kind
                        (pcase (substring line (length "ORG-CALENDAR ERROR "))
                           ("authorization" 'authorization)
                           ("unlock" 'unlock)
                           ("keychain" 'keychain)
                          (_ 'temporary)))))))
    (process-put process 'pending pending)))

(defun my/org-calendar-login-sentinel (process _event)
  "Clean up a finished login PROCESS and report its outcome."
  (when (memq (process-status process) '(exit signal closed failed))
    (when-let* ((timer (process-get process 'timeout-timer)))
      (cancel-timer timer))
    (when (eq process my/org-calendar-login-process)
      (setq my/org-calendar-login-process nil)
       (let ((success (and (= (process-exit-status process) 0)
                           (process-get process 'authenticated)
                           (not (process-get process 'stopped)))))
         (setq my/org-calendar-auth-problem
               (unless success
                 (if (and (process-get process 'stopped) (not (process-get process 'background)))
                     'authorization
                   (or (process-get process 'failure-kind) 'temporary)))
               my/org-calendar-auth-retry-after
                (if (memq my/org-calendar-auth-problem '(temporary keychain)) (+ (float-time) 60) 0))
        (unless success
          (setq my/org-calendar-access-token nil my/org-calendar-token-expiration nil))
        (let ((status
               (cond (success (if (bound-and-true-p my/org-calendar-auto-mode)
                                 "Calendar login ready. Automatic sync will continue."
                               "Calendar login ready. Resume Calendar in Integrations (SPC n I) before syncing."))
                     ((process-get process 'stopped) "Calendar login stopped; no editor sync was started.")
                      ((eq my/org-calendar-auth-problem 'temporary)
                       "Calendar connection interrupted. The session stays unlocked; automatic sync will retry.")
                       ((eq my/org-calendar-auth-problem 'unlock)
                        "Calendar token store could not be unlocked. Authorize Calendar in Integrations (SPC n I) to retry.")
                       ((eq my/org-calendar-auth-problem 'keychain)
                        "macOS Keychain is unavailable. Unlock it or update Keychain settings in Integrations (SPC n I).")
                       (t "Google authorization is required. Open Integrations (SPC n I); your local unlock is retained."))))
          (unless (process-get process 'background)
            (my/org-calendar-show-login-status status)
            (message "%s" status))
           ;; Offline errors and expired Google authorization don't invalidate
           ;; the local decryption passphrase. Only a failed unlock does.
           (when (eq my/org-calendar-auth-problem 'unlock)
            (when my/org-calendar-token-passphrase (clear-string my/org-calendar-token-passphrase))
            (setq my/org-calendar-token-passphrase nil))
          (run-hook-with-args 'my/org-calendar-auth-finished-hook
                              success (process-get process 'background)))))))

(defun my/org-calendar-stop-login (&optional process)
  "Stop the login PROCESS, or the current login, without interrupting Emacs."
  (interactive)
  (let ((process (or process my/org-calendar-login-process)))
    (if (and process (process-live-p process))
        (progn
          (process-put process 'stopped t)
          (delete-process process)
          (funcall (process-sentinel process) process "stopped"))
      (message "No calendar login is running"))))

(defun my/org-calendar--launch-login (passphrase &optional background)
  "Start a separate authorization process using PASSPHRASE; refresh quietly if BACKGROUND."
  (setq my/org-calendar-login-process
        (make-process
         :name "org-calendar-login" :buffer nil :noquery t :connection-type 'pipe
         :command (append
                    (list (expand-file-name invocation-name invocation-directory)
                         "-Q" "--batch" "--eval" (prin1-to-string `(setq load-path ',load-path))
                         "-l" my/org-calendar-auth-worker-file
                         "--" my/org-calendar-settings-file oauth2-auto-plstore)
                    (when (or background (null passphrase))
                      (list (if background "refresh-only" "login")))
                    (when (null passphrase)
                      (list "keychain" my/org-calendar-keychain-helper-file)))
         :filter #'my/org-calendar-login-filter :sentinel #'my/org-calendar-login-sentinel))
  (set-process-buffer my/org-calendar-login-process nil)
  (process-put my/org-calendar-login-process 'background background)
  (when (and background (fboundp 'my/org-calendar-auto--status))
    (my/org-calendar-auto--status "pending"))
  ;; Send the passphrase over stdin, never through args, files, or logs.
   (when passphrase (process-send-string my/org-calendar-login-process (concat passphrase "\n")))
  (process-put my/org-calendar-login-process 'timeout-timer
               (run-at-time (if background 30 180) nil #'my/org-calendar-stop-login my/org-calendar-login-process)))

(defun my/org-calendar-background-refresh ()
  "Refresh using the unlocked session, without any browser or minibuffer prompts."
   (when (and (my/org-calendar-unlock-available-p)
             (not (memq my/org-calendar-auth-problem '(authorization unlock)))
             (>= (float-time) my/org-calendar-auth-retry-after)
             (not (and my/org-calendar-login-process (process-live-p my/org-calendar-login-process))))
    (condition-case nil
        (my/org-calendar--launch-login my/org-calendar-token-passphrase t)
      (error
       (setq my/org-calendar-auth-problem 'temporary
             my/org-calendar-auth-retry-after (+ (float-time) 60))
       (when (fboundp 'my/org-calendar-auto--status)
         (my/org-calendar-auto--status "pending"))))))

(defun my/org-calendar-login ()
  "Unlock once per session and authorize without blocking the editor."
  (interactive)
  (my/org-calendar-prepare)
  (when (and my/org-calendar-login-process (process-live-p my/org-calendar-login-process))
    (user-error "Calendar login is already running; use Cancel sign-in in Integrations (SPC n I)"))
  (unless (file-readable-p my/org-calendar-auth-worker-file)
    (user-error "Missing calendar login worker: %s" my/org-calendar-auth-worker-file))
  (let ((passphrase (cond
                    (my/org-calendar-token-passphrase (copy-sequence my/org-calendar-token-passphrase))
                    ((and (my/org-calendar-unlock-available-p)
                          (not (eq my/org-calendar-auth-problem 'unlock))) nil)
                    (t (read-passwd "Unlock local calendar tokens, not Google password (choose one first time): ")))))
    (unwind-protect
        (progn
          (when (and passphrase (string-empty-p passphrase))
            (user-error "Choose a non-empty token-store passphrase"))
          (setq my/org-calendar-access-token nil my/org-calendar-token-expiration nil
                my/org-calendar-auth-problem nil my/org-calendar-auth-retry-after 0
                my/org-calendar-token-passphrase (when passphrase (copy-sequence passphrase)))
          (my/org-calendar-show-login-status
           "Starting calendar login. Emacs stays usable; Integrations (SPC n I) offers Cancel sign-in.\nZen will open when the authorization link arrives." t)
          (my/org-calendar--launch-login passphrase)
          (message "Calendar login running separately. Continue editing; Integrations (SPC n I) offers Cancel sign-in."))
      (when passphrase (clear-string passphrase)))))

(defun my/org-calendar-disable-package-auto-post ()
  "Keep org-gcal's implicit publishing separate from the controlled sync queue."
  (remove-hook 'org-capture-after-finalize-hook #'org-gcal--capture-post)
  (remove-hook 'org-after-refile-insert-hook #'org-gcal--refile-post)
  ;; The package also installs hooks lazily when Org libraries load later.
  ;; Guard their functions as well, leaving explicit manual commands available.
  (advice-add #'org-gcal--capture-post :override #'ignore)
  (advice-add #'org-gcal--refile-post :override #'ignore))

(defun my/org-calendar-prepare ()
  "Load local credentials and configure only the explicitly approved calendar."
  (unless (file-readable-p my/org-calendar-settings-file)
    (user-error "Configure %s first; see notes/org-agenda.org" my/org-calendar-settings-file))
  (load my/org-calendar-settings-file nil t)
  (unless (and (my/org-calendar-configured-id-p my/org-calendar-id)
               (stringp (bound-and-true-p org-gcal-client-id))
               (not (string-empty-p org-gcal-client-id))
               (stringp (bound-and-true-p org-gcal-client-secret))
               (not (string-empty-p org-gcal-client-secret)))
    (user-error "Set OAuth credentials and a secondary ID or explicitly approved primary ID first"))
  ;; Keep encrypted authorization tokens outside both tracked repositories.
  (setq oauth2-auto-plstore
        (expand-file-name "org-calendar-tokens.plist"
                          (file-name-directory my/org-calendar-settings-file)))
  (require 'org-gcal)
  (my/org-calendar-disable-package-auto-post)
  (advice-remove #'oauth2-auto--browser-request-auto 'my/org-calendar-auth-browser)
  (advice-add #'org-gcal--get-access-token :around #'my/org-calendar-access-token)
  (advice-add #'org-gcal--refresh-token :around #'my/org-calendar-refresh-token)
  (setq org-gcal-fetch-file-alist
        (list (cons my/org-calendar-id (my/org-file "calendar-personal.org")))
        org-gcal-auto-archive nil
        org-gcal-remove-api-cancelled-events nil
        org-gcal-remove-events-with-cancelled-todo nil
        org-gcal-cancelled-todo-keyword "CANCELLED"
        org-gcal-managed-newly-fetched-mode "gcal"
        org-gcal-managed-update-existing-mode "gcal"
        org-gcal-managed-post-at-point-update-existing 'prompt
        org-gcal-up-days 7
        org-gcal-down-days 30))

(defun my/org-calendar-check-event ()
  "Reject tasks, other files, and events linked to another calendar."
  (unless (and (derived-mode-p 'org-mode)
               (buffer-file-name)
               (file-equal-p (buffer-file-name) (my/org-file "calendar-personal.org")))
    (user-error "Only events in calendar-personal.org can use personal calendar sync"))
  (org-back-to-heading t)
  (when (org-get-todo-state)
    (user-error "Tasks and completed or cancelled events cannot be published"))
  (let ((calendar-id (org-entry-get (point) "calendar-id")))
    (when (and calendar-id (not (equal calendar-id my/org-calendar-id)))
      (user-error "This event belongs to a different calendar"))))

(defun my/org-calendar-event-marker ()
  "Return the source heading marker from an Org file or agenda entry."
  (cond ((derived-mode-p 'org-agenda-mode)
         (or (org-get-at-bol 'org-hd-marker)
             (user-error "Move to an event entry first")))
        ((derived-mode-p 'org-mode) (point-marker))
        (t (user-error "Open an Org event or select one in the agenda"))))

(defun my/org-calendar-fetch ()
  "Fetch personal test events without publishing local changes."
  (interactive)
  (my/org-calendar-prepare)
  (unless (my/org-calendar-session-ready-p)
    (user-error "Authorize Calendar in Integrations (SPC n I) before fetching"))
  (when (yes-or-no-p "Fetch personal calendar? Publish local event edits first; Google fields may replace them. ")
    (org-gcal-fetch)
    (message "Calendar fetch started; check notifications and refresh agenda with gr")))

(defun my/org-calendar-publish ()
  "Publish the selected personal event after confirming the destination."
  (interactive)
  (my/org-calendar-prepare)
  (unless (my/org-calendar-session-ready-p)
    (user-error "Authorize Calendar in Integrations (SPC n I) before publishing"))
  (org-with-point-at (my/org-calendar-event-marker)
    (my/org-calendar-check-event)
    (when (yes-or-no-p
            (format "Publish %s to personal calendar %s? "
                    (org-get-heading t t t t) my/org-calendar-id))
      (org-entry-put (point) "calendar-id" my/org-calendar-id)
      (save-buffer)
      (org-gcal-post-at-point)
      (message "Publish requested; check org-gcal notifications and Google Calendar"))))

(defun my/org-calendar-cancel ()
  "Cancel a linked personal event remotely, keeping its local heading."
  (interactive)
  (my/org-calendar-prepare)
  (unless (my/org-calendar-session-ready-p)
    (user-error "Authorize Calendar in Integrations (SPC n I) before cancelling the event"))
  (org-with-point-at (my/org-calendar-event-marker)
    (my/org-calendar-check-event)
    (unless (and (equal (org-entry-get (point) "calendar-id") my/org-calendar-id)
                 (or (org-entry-get (point) "entry-id") (org-entry-get (point) "ID")))
      (user-error "Publish or fetch this event before cancelling it"))
    (when (yes-or-no-p (format "Cancel %s on the personal calendar? "
                              (org-get-heading t t t t)))
      (org-gcal-delete-at-point)
      (message "Cancellation requested; check notifications before refreshing the agenda"))))

(provide 'my-org-calendar)
;;; my-org-calendar.el ends here
