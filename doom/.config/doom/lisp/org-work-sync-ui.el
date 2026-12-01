;;; org-work-sync-ui.el --- Work sync controls and review -*- lexical-binding: t; -*-
(require 'org-work-calendar)
(require 'org-wise-calendar)
(require 'button)
(require 'org-sync-ui)
(declare-function my/org-file "config" (name))
(declare-function my/org-availability-preview "org-availability-preview" ())
(declare-function my/org-week-color-demo "org-week-color-demo" ())
(defvar my/org-calendar-auth-worker-file)

(defconst my/org-work-sync--buffer "*Work Sync*")
(defvar-local my/org-work-sync--selected 'work)

(defun my/org-work-sync--snapshot (kind)
  "Read cached status only; never open files or start a request on redisplay."
  (let* ((wise (eq kind 'wise))
         (configured (if wise (and my/org-wise-calendar-id my/org-wise-calendar-source)
                       (and my/org-work-calendar-id my/org-work-calendar-source)))
         (enabled (if wise (bound-and-true-p my/org-wise-calendar-mode) (bound-and-true-p my/org-work-calendar-mode)))
         (busy (if wise my/org-wise-calendar--busy my/org-work-calendar--busy))
         (error-text (if wise my/org-wise-calendar--last-error my/org-work-calendar--last-error))
         (issues (unless wise my/org-work-calendar--issues))
         (success (if wise my/org-wise-calendar--last-success my/org-work-calendar--last-success))
         (state (cond ((not configured) 'unconfigured) (busy 'syncing)
                      ((and (not wise) (my/org-sync-ui--source-modified-p (my/org-file "work.org"))) 'unsaved)
                      (error-text 'error)
                      (issues 'review) ((not enabled) 'paused)
                      (success 'healthy) (t 'waiting)))
         (spec (assq state '((unconfigured "Not configured" "?" shadow) (syncing "Syncing" "↻" shadow)
                             (error "Needs attention" "!" error) (review "Review needed" "!" warning)
                             (paused "Paused" "Ⅱ" shadow) (unsaved "Waiting for save" "…" warning)
                             (healthy "Up to date" "✓" success) (waiting "Waiting" "…" shadow)))))
    (list :kind kind :name (if wise "Wise meetings (read-only)" "Org Tasks (two-way)")
          :short (if wise "Wise" "Work") :configured configured :enabled enabled :state state
          :label (nth 1 spec) :symbol (nth 2 spec) :face (nth 3 spec)
          :error error-text :success success
          :attempt (if wise my/org-wise-calendar--last-run my/org-work-calendar--last-run)
          :reason (or error-text
                      (pcase state
                        ('unconfigured "Connect this source explicitly; opening the panel does not sync.")
                        ('review (format "%d item(s) need review below; other tasks can still sync." (length issues)))
                        ('unsaved "Save work.org; unsaved edits are never sent or overwritten.")
                        ('paused "Automatic updates are paused.")
                        (_ (if wise "Meetings are imported into a local read-only cache. No calendar writes."
                             "Scheduled work TODOs sync titles and times. Org repeaters publish only their next occurrence.")))))))

(defun my/org-work-sync--button (label fn)
  (insert-text-button (concat "[" label "]") 'follow-link t 'action (lambda (_) (funcall fn)))
  (insert "  "))

(defun my/org-work-sync--open-task (id)
  (unless id (user-error "No matching Org task; review the event in Calendar"))
  (find-file (my/org-file "work.org"))
  (widen)
  (let ((position (org-find-property "ID" id)))
    (unless position (user-error "Task no longer exists; refresh sync first"))
    (goto-char position) (org-back-to-heading t) (org-fold-show-context)))

(defun my/org-work-sync--resolve (id choice)
  (my/org-work-sync--open-task id)
  (my/org-work-calendar-resolve choice))

(defun my/org-work-sync--when (value)
  (if value
      (format "%s | %s → %s%s" (plist-get value :title)
              (format-time-string "%d %b %H:%M" (seconds-to-time (plist-get value :start)))
              (format-time-string "%d %b %H:%M" (seconds-to-time (plist-get value :end)))
              (if (eq (plist-get value :allDay) t) " (all-day)" ""))
    "Missing, unscheduled or completed"))

(defun my/org-work-sync-refresh ()
  "Render work status and the actual choices for each review item. No sync."
  (interactive)
  (let ((inhibit-read-only t) (position (point)))
    (erase-buffer)
    (insert (propertize "Work sync\n" 'face 'bold)
            "w Tasks   c Wise meetings   s Sync selected   p Pause/resume\n"
            "a Calendar permission   b Availability preview   g Refresh display\n"
            "TAB Next action   q Close\n\n")
    (dolist (kind '(work wise))
      (let ((info (my/org-work-sync--snapshot kind)))
        (insert (propertize (concat (if (eq kind my/org-work-sync--selected) "● " "  ") (plist-get info :name)) 'face 'bold)
                "   " (propertize (plist-get info :label) 'face (plist-get info :face)) "\n"
                (plist-get info :reason) "\n"
                "Last success: " (my/org-sync-ui--time (plist-get info :success))
                "   Last attempt: " (my/org-sync-ui--time (plist-get info :attempt)) "\n")
        (if (plist-get info :configured)
            (progn
              (when (plist-get info :enabled)
                (my/org-work-sync--button "Sync now" (lambda () (my/org-work-sync--sync kind))))
              (my/org-work-sync--button (if (plist-get info :enabled) "Pause" "Resume")
                                       (lambda () (my/org-work-sync--pause kind))))
          (when (eq kind 'wise) (my/org-work-sync--button "Connect Wise read-only" #'my/org-wise-calendar-connect)))
        (when (eq kind 'work)
          (my/org-work-sync--button "Open work TODOs" (lambda () (find-file (my/org-file "work.org"))))
          (my/org-work-sync--button "Preview" (lambda () (my/org-work-calendar-sync t)))
          (my/org-work-sync--button "Last run details" #'my/org-work-calendar-status)
          (my/org-work-sync--button "Interrupted write recovery" #'my/org-work-calendar-retry))
        (when (eq kind 'wise)
          (my/org-work-sync--button "Open read-only cache"
                                   (lambda ()
                                     (unless (file-readable-p (my/org-file "calendar-wise.org"))
                                       (user-error "Import Wise meetings first"))
                                     (find-file (my/org-file "calendar-wise.org")))))
        (insert "\n\n")))
    (insert (propertize "Availability protection: not enabled\n" 'face 'warning)
            "Org Tasks sync is separate from protecting your primary Wise availability.\n"
            "Preview proposed Focus/Unavailable blocks alongside existing Wise meetings.\n"
            "The preview is local only; it cannot create or change calendar events.\n")
    (my/org-work-sync--button "Preview Wise availability" #'my/org-availability-preview)
    (my/org-work-sync--button "Tonight's color demo" #'my/org-week-color-demo)
    (insert "\n\n")
    (insert (propertize "Review\n" 'face 'bold))
    (if (null my/org-work-calendar--issues)
        (insert "No unresolved items from the last scan.\n")
      (dolist (issue my/org-work-calendar--issues)
        (let ((id (plist-get issue :localID)))
          (insert (propertize (plist-get issue :title) 'face 'bold) "\n" (plist-get issue :reason) "\n"
                  "Org:      " (my/org-work-sync--when (plist-get issue :local)) "\n"
                  "Calendar: " (my/org-work-sync--when (plist-get issue :remote)) "\n"
                  "Last agreed: " (my/org-work-sync--when (plist-get issue :base)) "\n")
          (when id
            (my/org-work-sync--button "Open task" (lambda () (my/org-work-sync--open-task id)))
            (when (and (plist-get issue :local) (plist-get issue :remote) (plist-get issue :resolvable))
              (my/org-work-sync--button "Keep Org" (lambda () (my/org-work-sync--resolve id "Keep Org")))
              (my/org-work-sync--button "Keep Calendar" (lambda () (my/org-work-sync--resolve id "Keep Calendar"))))
            (when (null (plist-get issue :remote))
              (when (plist-get issue :local)
                (my/org-work-sync--button
                 "Recreate missing event..."
                 (lambda ()
                   (when (yes-or-no-p "Confirm it is really gone in Google, not just offline. Recreate? ")
                     (my/org-work-sync--resolve id "Recreate missing event")))))
              (my/org-work-sync--button "Accept deletion (unschedule)"
                                       (lambda () (my/org-work-sync--resolve id "Unlink and unschedule")))))
          (insert "\n\n"))))
    (my/org-work-sync--button "Integration guide"
                             (lambda () (find-file (expand-file-name "../org-work-calendar.md" (file-name-directory my/org-calendar-auth-worker-file)))))
    (insert "\n\nWeek colors: "
            (propertize "Work tasks" 'face 'my/org-week-work-task) " / "
            (propertize "Personal tasks" 'face 'my/org-week-personal-task) " / "
            (propertize "Work events" 'face 'my/org-week-work-event) " / "
            (propertize "Personal events" 'face 'my/org-week-personal-event) " / "
            (propertize "Wise meetings" 'face 'my/org-week-wise) "\n"
            "Titles and times only. Google Tasks and Apple Reminders are separate services.\n"
            "Main Wise meetings are read-only. Personal controls: SPC n I.\n")
    (goto-char (min position (point-max)))))

(defun my/org-work-sync--sync (kind)
  (unless (plist-get (my/org-work-sync--snapshot kind) :enabled) (user-error "Resume this integration first"))
  (if (eq kind 'wise) (my/org-wise-calendar-refresh) (my/org-work-calendar-sync)))
(defun my/org-work-sync--pause (kind)
  (if (eq kind 'wise) (my/org-wise-calendar-mode (if my/org-wise-calendar-mode -1 1))
    (my/org-work-calendar-mode (if my/org-work-calendar-mode -1 1)))
  (my/org-work-sync--changed))
(defun my/org-work-sync-authorize ()
  "Request EventKit permission only after an explicit user action."
  (interactive)
  (make-process :name "org-calendar-permission" :noquery t :buffer nil
                :command (list "/usr/bin/open" "-n" my/org-work-calendar-app "--args" "authorize")))
(defvar my/org-work-sync-mode-map
  (let ((map (make-sparse-keymap)))
    (set-keymap-parent map special-mode-map)
    (define-key map (kbd "w") (lambda () (interactive) (setq my/org-work-sync--selected 'work) (my/org-work-sync-refresh)))
    (define-key map (kbd "c") (lambda () (interactive) (setq my/org-work-sync--selected 'wise) (my/org-work-sync-refresh)))
    (define-key map (kbd "s") (lambda () (interactive) (my/org-work-sync--sync my/org-work-sync--selected)))
    (define-key map (kbd "p") (lambda () (interactive) (my/org-work-sync--pause my/org-work-sync--selected)))
    (define-key map (kbd "a") #'my/org-work-sync-authorize)
    (define-key map (kbd "b") #'my/org-availability-preview)
    (define-key map (kbd "g") #'my/org-work-sync-refresh)
    (define-key map (kbd "TAB") #'forward-button)
    (define-key map (kbd "<backtab>") #'backward-button)
    map))
(define-derived-mode my/org-work-sync-mode special-mode "Work Sync"
  "Inspect work integrations and resolve individual tasks explicitly."
  (setq-local truncate-lines nil))
(defun my/org-work-sync-open (&optional kind)
  (interactive)
  (when (fboundp 'evil-set-initial-state) (evil-set-initial-state 'my/org-work-sync-mode 'emacs))
  (let ((buffer (get-buffer-create my/org-work-sync--buffer)))
    (with-current-buffer buffer
      (unless (derived-mode-p 'my/org-work-sync-mode) (my/org-work-sync-mode))
      (setq my/org-work-sync--selected (or kind 'work)) (my/org-work-sync-refresh))
    (pop-to-buffer buffer '((display-buffer-reuse-window display-buffer-in-side-window)
                           (side . bottom) (slot . 0) (window-height . 0.5)))))
(defun my/org-work-sync--changed ()
  (force-mode-line-update t)
  (when-let* ((buffer (get-buffer my/org-work-sync--buffer)) ((get-buffer-window buffer t)))
    (with-current-buffer buffer (condition-case nil (my/org-work-sync-refresh) (error nil)))))
(defun my/org-work-sync-badges ()
  (let ((context (or (derived-mode-p 'org-agenda-mode 'org-timegrid-mode 'my/org-work-sync-mode)
                     (and buffer-file-name (member (file-name-nondirectory buffer-file-name) '("work.org" "calendar-work.org" "calendar-wise.org"))))))
    (mapconcat (lambda (kind)
                 (let ((info (my/org-work-sync--snapshot kind)))
                   (when (and (plist-get info :configured) (or context (memq (plist-get info :state) '(error review))))
                     (my/org-sync-ui--badge kind)))) '(work wise) "")))
(add-hook 'my/org-work-calendar-change-hook #'my/org-work-sync--changed)
(add-hook 'my/org-wise-calendar-change-hook #'my/org-work-sync--changed)
(provide 'org-work-sync-ui)
