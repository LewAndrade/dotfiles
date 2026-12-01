;;; org-calendar-background-test.el -*- lexical-binding: t; -*-
(require 'ert)
(require 'org)
(require 'org-indent)
(load (expand-file-name "../lisp/org-calendar-config.el" (file-name-directory load-file-name)) nil t)

(ert-deftest my/org-indent-orphan-cleanup-preserves-unrelated-idle-timers ()
  (let ((timer-idle-list nil)
        (org-indent-agentized-buffers nil)
        org-indent-agent-timer org-indent-agent-resume-timer)
    (unwind-protect
        (let ((unrelated (run-with-idle-timer 20 t #'ignore)))
          (dotimes (_ 5)
            (setq org-indent-agent-timer
                  (run-with-idle-timer 0.2 t #'org-indent-initialize-agent)))
          (setq org-indent-agent-resume-timer
                (run-with-idle-timer 1 nil #'org-indent-initialize-agent))
          (my/org-indent-stop-orphaned-timers)
          (should (equal timer-idle-list (list unrelated)))
          (should-not org-indent-agent-timer)
          (should-not org-indent-agent-resume-timer))
      (mapc #'cancel-timer (copy-sequence timer-idle-list)))))

(ert-deftest my/org-indent-cleanup-keeps-agents-with-live-work ()
  (let ((timer-idle-list nil)
        org-indent-agentized-buffers org-indent-agent-timer)
    (unwind-protect
        (with-temp-buffer
          (setq org-indent-agentized-buffers (list (current-buffer))
                org-indent-agent-timer (run-with-idle-timer 0.2 t #'org-indent-initialize-agent))
          (my/org-indent-stop-orphaned-timers)
          (should (memq org-indent-agent-timer timer-idle-list)))
      (mapc #'cancel-timer (copy-sequence timer-idle-list)))))

(ert-deftest my/org-indent-reopening-background-buffers-never-leaks-agents ()
  (let ((timer-idle-list nil)
        (org-inhibit-startup t)
        org-indent-agentized-buffers org-indent-agent-timer org-indent-agent-resume-timer)
    (unwind-protect
        (dotimes (_ 5)
          (with-temp-buffer
            (org-mode) (insert "* Heading\nBody\n")
            (org-indent-mode 1)
            (should (= 1 (cl-count #'org-indent-initialize-agent timer-idle-list :key #'timer--function)))
            ;; Complete the work before the old timer has its next idle turn.
            (org-indent-initialize-buffer (current-buffer) '(0 1))
            (should-not org-indent-agentized-buffers)))
      (mapc #'cancel-timer (copy-sequence timer-idle-list)))))
