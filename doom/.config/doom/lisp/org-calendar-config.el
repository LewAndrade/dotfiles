;;; org-calendar-config.el --- Explicit personal calendar approval -*- lexical-binding: t; -*-

(require 'subr-x)
(require 'cl-lib)
(require 'seq)

(defvaralias 'my/org-gcal-test-calendar-id 'my/org-calendar-id)
(defvar my/org-calendar-id nil
  "Canonical Google ID of the configured personal calendar, never `primary'.")
(defvar my/org-calendar-approved-primary-id nil
  "Exact primary calendar ID explicitly approved in private local settings.
Leave nil to allow secondary calendars only. Never use the alias `primary'.")

(defun my/org-calendar-configured-id-p (calendar-id)
  "Allow a secondary CALENDAR-ID or the exact explicitly approved primary ID."
  (and (stringp calendar-id)
       (string-match-p "\\`[^@[:space:]/]+@[^@[:space:]/]+\\'" calendar-id)
       (or (string-suffix-p "@group.calendar.google.com" calendar-id)
           (equal calendar-id my/org-calendar-approved-primary-id))))

(defvar my/org-background-buffers nil
  "File buffers that background sync opened and nobody has looked at since.")

(defvar persp-add-buffer-on-find-file)
(defvar org-indent-agentized-buffers)
(defvar org-indent-agent-timer)
(defvar org-indent-agent-resume-timer)
(declare-function org-indent-initialize-agent "org-indent" ())

(defun my/org-indent-stop-orphaned-timers (&rest _)
  "Stop idle indentation agents when none of their buffers remain queued.
Org can start a new agent before the old one gets an idle turn to stop.
The old timer then loses its handle and survives every background file open."
  (when (and (boundp 'org-indent-agentized-buffers)
             (not (seq-some #'buffer-live-p org-indent-agentized-buffers)))
    (dolist (timer (copy-sequence timer-idle-list))
      (when (eq (timer--function timer) #'org-indent-initialize-agent)
        (cancel-timer timer)))
    (setq org-indent-agentized-buffers nil
          org-indent-agent-timer nil
          org-indent-agent-resume-timer nil)))

(with-eval-after-load 'org-indent
  (advice-add 'org-indent-mode :before #'my/org-indent-stop-orphaned-timers)
  (my/org-indent-stop-orphaned-timers))

(defun my/org-quietly (fn &rest args)
  "Call FN with ARGS, keeping files it opens out of workspaces and recent files.
Timers, the agenda and the week view read Org files in the background; those
buffers should not join the buffers you switch between. Switching to one later
adds it as usual."
  (let ((persp-add-buffer-on-find-file nil)
        (find-file-hook (remq 'recentf-track-opened-file find-file-hook)))
    (apply fn args)))

(defun my/org-background-buffer (file)
  "Return the buffer visiting FILE, remembering it if we had to open it."
  (or (get-file-buffer file)
      (let ((buffer (my/org-quietly #'find-file-noselect file)))
        (cl-pushnew buffer my/org-background-buffers)
        buffer)))

(defun my/org-background-call (fn &rest args)
  "Call FN with ARGS quietly, then close the file buffers it opened.
A buffer stays open when `my/org-background-release' says someone may need it."
  (let ((before (buffer-list)))
    (unwind-protect (apply #'my/org-quietly fn args)
      (dolist (buffer (buffer-list))
        (when-let* (((not (memq buffer before)))
                    (file (buffer-file-name buffer)))
          (cl-pushnew buffer my/org-background-buffers)
          (my/org-background-release file))))))

(defun my/org-background-release (file)
  "Kill FILE's buffer if background sync opened it and no one has used it.
Keep it when it has unsaved edits, was ever shown in a window, or an Org agenda
may still hold markers into it."
  (setq my/org-background-buffers (seq-filter #'buffer-live-p my/org-background-buffers))
  (when-let* ((buffer (get-file-buffer file))
              ((memq buffer my/org-background-buffers))
              ((not (buffer-modified-p buffer)))
              ((zerop (buffer-local-value 'buffer-display-count buffer)))
              ((not (get-buffer-window buffer t)))
              ((not (seq-some (lambda (other)
                                (with-current-buffer other (derived-mode-p 'org-agenda-mode)))
                              (buffer-list))))
              ((kill-buffer buffer)))
    (setq my/org-background-buffers (delq buffer my/org-background-buffers))))

(provide 'org-calendar-config)
