;;; my-agent-notifications.el --- Native agent notifications -*- lexical-binding: t; -*-
;; Maintained directly. See docs/config-notes.org for platform caveats.
(require 'map)
(require 'subr-x)

(defun my/agent-shell-show-buffer (name)
  "Display the agent shell called NAME and pull Emacs to the front."
  (when-let* ((buffer (or (get-buffer name)
                          (car (and (fboundp 'agent-shell-buffers)
                                    (agent-shell-buffers))))))
    (if-let* ((window (get-buffer-window buffer t)))
        (progn
          (select-frame-set-input-focus (window-frame window))
          (select-window window))
      (select-frame-set-input-focus (selected-frame))
      (pop-to-buffer buffer (or (bound-and-true-p agent-shell-display-action)
                                '(display-buffer-same-window))))
    t))

(defvar my/agent-shell-notify-sound "Blow"
  "Sound played with an agent-shell notification, or nil for silence.")

(defvar my/agent-shell-notify-dir
  (expand-file-name "agent-shell/" doom-cache-dir)
  "Directory holding the notification click helper and its target file.")

(defun my/agent-shell--notify-target-file ()
  "Return the file recording which buffer the last notification came from."
  (expand-file-name "click-target" my/agent-shell-notify-dir))

(defun my/agent-shell--notify-script ()
  "Return the path of the click helper script, writing it when out of date."
  (let* ((script (expand-file-name "notify-click.sh" my/agent-shell-notify-dir))
         (client (or (executable-find "emacsclient") "emacsclient"))
         (content (concat "#!/bin/sh\n"
                          "exec " client " -e '(my/agent-shell-notify-click)'\n")))
    (make-directory my/agent-shell-notify-dir t)
    (unless (and (file-exists-p script)
                 (equal content (with-temp-buffer
                                  (insert-file-contents script)
                                  (buffer-string))))
      (with-temp-file script (insert content))
      (set-file-modes script #o755))
    script))

(defun my/agent-shell-notify-click ()
  "Show the shell that raised the most recent notification."
  (interactive)
  (my/agent-shell-show-buffer
   (let ((file (my/agent-shell--notify-target-file)))
     (when (file-exists-p file)
       (string-trim (with-temp-buffer
                      (insert-file-contents file)
                      (buffer-string)))))))

(defun my/agent-shell--notify (title message &optional buffer)
  "Post MESSAGE under TITLE; a click on the banner shows BUFFER."
  (when-let* ((exe (executable-find "terminal-notifier")))
    (when buffer
      (make-directory my/agent-shell-notify-dir t)
      (with-temp-file (my/agent-shell--notify-target-file)
        (insert (buffer-name buffer))))
    (apply
     #'call-process exe nil 0 nil
     (append
      (list "-title" title "-message" message "-group" "agent-shell")
      (when my/agent-shell-notify-sound
        (list "-sound" my/agent-shell-notify-sound))
      (when buffer
        (list "-execute" (my/agent-shell--notify-script)))))))

(defun my/agent-shell--unattended-p (buffer)
  "Return non-nil unless BUFFER is already in front of the user."
  (not (and (frame-focus-state)
            (get-buffer-window buffer t))))

(defun my/agent-shell-enable-notifications ()
  "Notify when this shell needs a permission or finishes a turn."
  (let ((buffer (current-buffer)))
    (agent-shell-subscribe-to
     :shell-buffer buffer
     :event 'permission-request
     :on-event
     (lambda (_event)
       (when (my/agent-shell--unattended-p buffer)
         (my/agent-shell--notify "Agent needs permission"
                                 (buffer-name buffer)
                                 buffer))))
    (agent-shell-subscribe-to
     :shell-buffer buffer
     :event 'turn-complete
     :on-event
     (lambda (event)
       (when (my/agent-shell--unattended-p buffer)
         (my/agent-shell--notify
          "Agent finished"
          (format "%s (%s)"
                  (buffer-name buffer)
                  (or (map-elt (map-elt event :data) :stop-reason)
                      "done"))
           buffer))))))

(provide 'my-agent-notifications)
;;; my-agent-notifications.el ends here
