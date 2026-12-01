;;; org-capture-guard.el --- Keep external captures out of server filters -*- lexical-binding: t; -*-

(require 'cl-lib)

(defvar +org-capture-fn #'org-capture)
(defvar my/org-capture--pending nil
  "Non-nil while an external capture is waiting to start.")
(defvar my/org-capture--opening nil
  "Non-nil while an external capture is opening its frame or prompt.")
(defvar my/org-capture--starting nil
  "Non-nil while `org-capture' is selecting or preparing an entry.")

(defun my/org-capture--active-p ()
  "Return non-nil if a capture or minibuffer prompt is already active."
  (or my/org-capture--starting
      (> (minibuffer-depth) 0)
      (get-buffer-window "*Org Select*" t)
      (cl-some (lambda (buffer)
                 (with-current-buffer buffer
                   (bound-and-true-p org-capture-mode)))
               (buffer-list))))

(defun my/org-capture--refuse ()
  "Explain why another capture cannot start."
  (message "Capture not started: finish or cancel the current capture or prompt, then retry")
  'busy)

(defun my/org-capture--run-request (function)
  "Run FUNCTION only after the server filter has finished."
  (if (bound-and-true-p server--process-filter-active)
      ;; A slow server request can outlast the first timer's delay.
      (run-at-time 0.1 nil #'my/org-capture--run-request function)
    (setq my/org-capture--pending nil)
    ;; A prompt or a local capture may have opened since the request.
    (if (or my/org-capture--opening (my/org-capture--active-p))
        (my/org-capture--refuse)
      (let ((my/org-capture--opening t)
            (inhibit-quit nil))
        (condition-case err
            (funcall function)
          (quit (message "Capture cancelled"))
          (error (message "Capture failed: %s" (error-message-string err))))))))

(defun my/org-capture--request (function)
  "Run FUNCTION after the current server request has returned.
Refuse overlapping requests rather than queuing captures for later."
  (if (or my/org-capture--pending my/org-capture--opening
          (my/org-capture--active-p))
      (my/org-capture--refuse)
    (setq my/org-capture--pending t)
    (condition-case err
        (run-at-time 0.1 nil #'my/org-capture--run-request function)
      (error
       (setq my/org-capture--pending nil)
       (signal (car err) (cdr err))))
    'scheduled))

(defun my/org-capture--frame-a (function &rest args)
  "Defer FUNCTION with ARGS, preserving the browser capture callback."
  (let ((capture-function +org-capture-fn))
    (my/org-capture--request
     (lambda ()
       (let ((+org-capture-fn capture-function)
             (frames-before (frame-list)))
         (condition-case err
             (apply function args)
           (quit
            ;; Doom handles errors, but not quit during a template prompt.
            ;; Only close new capture frames, never a frame holding a draft.
            (dolist (frame (cl-set-difference (frame-list) frames-before))
              (when (and (equal (frame-parameter frame 'name) "doom-capture")
                         (frame-parameter frame 'transient)
                         (not (cl-some
                               (lambda (window)
                                 (buffer-local-value 'org-capture-mode
                                                     (window-buffer window)))
                               (window-list frame 'no-minibuffer))))
                (delete-frame frame)))
            (signal (car err) (cdr err)))))))))

(defun my/org-capture--start-a (function &rest args)
  "Prevent FUNCTION with ARGS from nesting a second capture."
  (if (my/org-capture--active-p)
      (user-error "Finish or cancel the current capture or prompt before starting another")
    (let ((my/org-capture--starting t)
          (inhibit-quit nil))
      (apply function args))))

(defun my/org-capture--protocol-a (function &rest args)
  "Defer server-driven protocol FUNCTION with ARGS before it stores link data."
  (cond
   ((or my/org-capture--pending (my/org-capture--active-p))
    (my/org-capture--refuse))
   ((bound-and-true-p server--process-filter-active)
    (my/org-capture--request (lambda () (apply function args))))
   (t (apply function args)))
  ;; The server interprets a string result as a filename to visit.
  nil)

;; Run outside the existing frame-positioning advice, so it runs at open time.
(advice-add '+org-capture/open-frame :around #'my/org-capture--frame-a
            '((depth . -90)))
(with-eval-after-load 'org-capture
  (advice-add 'org-capture :around #'my/org-capture--start-a))
(with-eval-after-load 'org-protocol
  (advice-add 'org-protocol-capture :around #'my/org-capture--protocol-a))

(provide 'org-capture-guard)
;;; org-capture-guard.el ends here
