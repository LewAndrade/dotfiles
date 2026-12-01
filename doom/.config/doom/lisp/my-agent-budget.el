;;; my-agent-budget.el --- Wise monthly budgets in agent-shell -*- lexical-binding: t; -*-
;; Use OpenCode's RPC and native connection lifecycle, never credential files.
(require 'cl-lib)
(require 'map)
(require 'json)
(require 'subr-x)
(require 'url-util)

(defvar agent-shell--state)
(defvar my/agent-shell-opencode-executable "opencode")
(declare-function agent-shell-shell-buffer "agent-shell")
(declare-function agent-shell-subscribe-to "agent-shell")
(declare-function agent-shell--update-header-and-mode-line "agent-shell")
(declare-function agent-shell-viewport--buffer "agent-shell-viewport")
(declare-function agent-shell-viewport--update-header "agent-shell-viewport")

(defvar my/agent-shell-budget-interval 60
  "Seconds between monthly budget lookups in each OpenCode shell.")
(defvar my/agent-shell-budget-timeout 15
  "Maximum seconds for an asynchronous OpenCode budget lookup.")
(defvar-local my/agent-shell-budgets nil)
(defvar-local my/agent-shell-budget-process nil)
(defvar-local my/agent-shell-budget-timer nil)
(defvar-local my/agent-shell-budget-last-attempt nil)
(defvar-local my/agent-shell-budget-subscribed nil)

(defun my/agent-shell-budget-valid-spend-p (spend)
  "Return non-nil if SPEND contains finite nonnegative dollar amounts."
  (ignore-errors
    (and (listp spend)
         (cl-every (lambda (key)
                     (let ((value (map-elt spend key)))
                       (and (numberp value) (<= 0 value most-positive-fixnum))))
                   '(used limit)))))

(defun my/agent-shell-budget-parse ()
  "Read the RPC response in the current buffer, keeping valid providers only."
  (goto-char (point-min))
  (let* ((response (json-parse-buffer :object-type 'alist
                                    :null-object nil :false-object :false))
         (budgets (and (listp response) (map-elt response 'output))))
    (when (listp budgets)
      (cl-loop for provider in '(claude codex)
               for spend = (map-elt budgets provider)
               when (my/agent-shell-budget-valid-spend-p spend)
               collect (cons provider spend)))))

(defun my/agent-shell-budget-summary (budgets)
  "Format monthly BUDGETS, omitting unavailable providers.
The whole summary uses the highest warning level, including in SVG headers."
  (let (parts (highest 0))
    (dolist (entry '((claude . "Claude") (codex . "Codex")))
      (let ((spend (map-elt budgets (car entry))))
        (when (my/agent-shell-budget-valid-spend-p spend)
          (let* ((used (map-elt spend 'used))
                 (limit (map-elt spend 'limit))
                 (percent (if (zerop limit) 100 (/ (* 100.0 used) limit))))
            (setq highest (max highest percent))
            (push (propertize (format "%s $%.0f/%.0f" (cdr entry) used limit)
                              'help-echo
                              (format "%s monthly budget: $%.2f of $%.2f (%.1f%%)"
                                      (cdr entry) used limit percent))
                  parts)))))
    (when parts
      (propertize (concat "Month: " (string-join (nreverse parts) "  "))
                  'face (cond ((>= highest 100) 'agent-shell-error)
                              ((>= highest 70) 'agent-shell-warning)
                              (t 'agent-shell-success))))))

(defun my/agent-shell-budget-header-model (orig state &rest args)
  "Add monthly budgets to ORIG's header model for OpenCode STATE and ARGS.
Keep upstream rendering, menus and caching, and leave other agents unchanged."
  (let* ((model (apply orig state args))
         (shell (map-elt state :buffer))
         (summary (and (eq (map-nested-elt state '(:agent-config :identifier)) 'opencode)
                       (buffer-live-p shell)
                       (my/agent-shell-budget-summary
                        (buffer-local-value 'my/agent-shell-budgets shell)))))
    (if (not summary)
        model
      (let ((copy (copy-alist model))
            (status (map-elt model :status)))
        ;; :status is already rendered on the graphical header's lower row.
        (map-put! copy :status
                  (propertize (if status (concat status "  " summary) summary)
                              'face (get-text-property 0 'face summary)))
        copy))))

(defun my/agent-shell-budget-update-headers ()
  "Refresh this shell's header and its existing viewport without creating one."
  (agent-shell--update-header-and-mode-line)
  (when (fboundp 'agent-shell-viewport--buffer)
    (when-let* ((viewport (agent-shell-viewport--buffer
                          :shell-buffer (current-buffer) :existing-only t)))
      (with-current-buffer viewport
        (agent-shell-viewport--update-header)))))

(defun my/agent-shell-budget-refresh (&optional shell)
  "Read monthly budgets asynchronously for OpenCode SHELL.
Use the CLI's service discovery and authentication in the shell's directory.
Failure clears the figures.  It never becomes a model prompt."
  (interactive (list (agent-shell-shell-buffer :no-create t :no-error t)))
  (when (called-interactively-p 'interactive)
    (unless (and (buffer-live-p shell)
                 (eq (map-nested-elt (buffer-local-value 'agent-shell--state shell)
                                     '(:agent-config :identifier)) 'opencode))
      (user-error "Open an OpenCode agent shell first")))
  (when (buffer-live-p shell)
    (with-current-buffer shell
      (unless (or my/agent-shell-budget-process (file-remote-p default-directory))
        (setq my/agent-shell-budget-last-attempt (float-time))
        (let ((output (generate-new-buffer " *agent-budget*"))
              (errors (generate-new-buffer " *agent-budget-errors*"))
              timer)
          (condition-case nil
              (let ((process
                     (make-process
                      :name "agent-budget" :buffer output :stderr errors
                      :noquery t :connection-type 'pipe
                      :command (list my/agent-shell-opencode-executable
                                     "api" "post"
                                     (concat "/api/rpc/wise.llm-budget/get?location%5Bdirectory%5D="
                                             (url-hexify-string (expand-file-name default-directory)))
                                     "--data" "{\"input\":{}}")
                      :sentinel
                      (lambda (process _event)
                        (when (and (memq (process-status process) '(exit signal))
                                   (not (process-get process 'handled)))
                          (process-put process 'handled t)
                          (when timer (cancel-timer timer))
                          (unwind-protect
                              (when (buffer-live-p shell)
                                (with-current-buffer shell
                                  (when (eq process my/agent-shell-budget-process)
                                    (setq my/agent-shell-budget-process nil
                                          my/agent-shell-budgets
                                          (when (zerop (process-exit-status process))
                                            (ignore-errors
                                              (with-current-buffer output
                                                (my/agent-shell-budget-parse)))))
                                    (my/agent-shell-budget-update-headers))))
                            (kill-buffer output)
                            (kill-buffer errors)))))))
                (setq my/agent-shell-budget-process process
                      timer (run-at-time
                             my/agent-shell-budget-timeout nil
                             (lambda ()
                               (when (process-live-p process)
                                 (delete-process process))))))
            (error
             (when timer (cancel-timer timer))
             (kill-buffer output)
             (kill-buffer errors)
             (setq my/agent-shell-budget-process nil
                   my/agent-shell-budgets nil)
             (my/agent-shell-budget-update-headers))))))))

(defun my/agent-shell-budget-stop ()
  "Stop this shell's budget polling and any outstanding lookup."
  (when my/agent-shell-budget-timer
    (cancel-timer my/agent-shell-budget-timer))
  (let ((process my/agent-shell-budget-process))
    ;; Ignore an old process's callback, but let it clean up its own buffers.
    (setq my/agent-shell-budget-process nil
          my/agent-shell-budget-timer nil
          my/agent-shell-budgets nil)
    (when (and process (process-live-p process))
      (delete-process process))))

(defun my/agent-shell-enable-budgets ()
  "Enable monthly budget polling in this OpenCode shell only, once."
  (when (and (eq (map-nested-elt agent-shell--state '(:agent-config :identifier)) 'opencode)
             (not (file-remote-p default-directory))
             (not my/agent-shell-budget-subscribed))
    (setq my/agent-shell-budget-subscribed t)
    (let ((shell (current-buffer)))
      (dolist (event '(init-finished turn-complete))
        (agent-shell-subscribe-to
         :shell-buffer shell :event event
         :on-event (lambda (_event)
                     (when (buffer-live-p shell)
                       (with-current-buffer shell
                         (when (or (not my/agent-shell-budget-last-attempt)
                                   (>= (- (float-time) my/agent-shell-budget-last-attempt) 20))
                           (my/agent-shell-budget-refresh shell)))))))
      (setq my/agent-shell-budget-timer
            (run-at-time 0 my/agent-shell-budget-interval
                         #'my/agent-shell-budget-refresh shell)))
    (add-hook 'kill-buffer-hook #'my/agent-shell-budget-stop nil t)))

(provide 'my-agent-budget)
;;; my-agent-budget.el ends here
