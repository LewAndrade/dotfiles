;;; agent-shell-launchers-test.el --- Agent shell shortcut checks -*- lexical-binding: t; -*-
;; emacs -Q --batch -l tests/agent-shell-launchers-test.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)
(require 'seq)

;; Keep mocked built-ins independent of the local native compiler.
(setq native-comp-enable-subr-trampolines nil)

(defvar agent-shell-preferred-agent-config nil)
(defvar agent-shell-prefer-viewport-interaction nil)

(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory load-file-name)))
(require 'my-agent-shell)

(ert-deftest my/claude-dev-launcher-keeps-claude-under-opencode-default ()
  (let ((agent-shell-preferred-agent-config 'opencode)
        selected)
    (cl-letf (((symbol-function 'require) #'ignore)
              ((symbol-function 'agent-shell)
               (lambda (&rest _)
                 (setq selected agent-shell-preferred-agent-config))))
      (my/agent-shell-dev)
      (should (eq selected 'claude-code))
      (should (eq agent-shell-preferred-agent-config 'opencode)))))

(ert-deftest my/generic-directory-launcher-keeps-opencode-default ()
  (let ((agent-shell-preferred-agent-config 'opencode)
        selected)
    (cl-letf (((symbol-function 'require) #'ignore)
              ((symbol-function 'agent-shell)
               (lambda (&rest _)
                 (setq selected agent-shell-preferred-agent-config))))
      (my/agent-shell-in-dir temporary-file-directory)
      (should (eq selected 'opencode)))))

(ert-deftest my/opencode-temp-launcher-passes-explicit-agent ()
  (let ((agent-shell-preferred-agent-config 'claude-code)
        (config '((:identifier . opencode)))
        received)
    (cl-letf (((symbol-function 'require) #'ignore)
              ((symbol-function 'agent-shell-opencode-make-agent-config)
               (lambda () config))
              ((symbol-function 'agent-shell-new-temp-shell)
               (lambda (&rest args) (setq received args) 'shell-buffer)))
      (should (eq (my/agent-shell-opencode-temp) 'shell-buffer))
      (should (eq (plist-get received :config) config))
      (should (eq agent-shell-preferred-agent-config 'claude-code)))))

(ert-deftest my/agent-shell-last-jumps-directly-without-toggling ()
  (let ((agent-shell-prefer-viewport-interaction nil)
        switched)
    (cl-letf (((symbol-function 'require) #'ignore)
              ((symbol-function 'agent-shell-buffers)
               (lambda () '(recent-shell older-shell)))
              ((symbol-function 'switch-to-buffer)
               (lambda (buffer) (push buffer switched))))
      (my/agent-shell-last)
      (my/agent-shell-last)
      (should (equal switched '(recent-shell recent-shell))))))

(ert-deftest my/agent-shell-last-respects-existing-viewport-preference ()
  (dolist (viewport '(existing-viewport nil))
    (let ((agent-shell-prefer-viewport-interaction t)
          switched)
      (cl-letf (((symbol-function 'require) #'ignore)
                ((symbol-function 'agent-shell-buffers) (lambda () '(recent-shell)))
                ((symbol-function 'agent-shell-viewport--buffer)
                 (lambda (&rest args)
                   (should (eq (plist-get args :shell-buffer) 'recent-shell))
                   (should (plist-get args :existing-only))
                   viewport))
                ((symbol-function 'switch-to-buffer)
                 (lambda (buffer) (setq switched buffer))))
        (my/agent-shell-last)
        (should (eq switched (or viewport 'recent-shell)))))))

(ert-deftest my/agent-shell-last-does-not-start-a-shell-when-none-are-open ()
  (cl-letf (((symbol-function 'require) #'ignore)
            ((symbol-function 'agent-shell-buffers) (lambda () nil))
            ((symbol-function 'switch-to-buffer)
             (lambda (&rest _) (ert-fail "Should not switch without an open shell"))))
    (should-error (my/agent-shell-last) :type 'user-error)))

(ert-deftest my/agent-shell-last-skips-current-shell ()
  (with-temp-buffer
    (setq major-mode 'agent-shell-mode)
    (let ((agent-shell-prefer-viewport-interaction nil)
          (current (current-buffer))
          switched)
      (cl-letf (((symbol-function 'require) #'ignore)
                ((symbol-function 'agent-shell-buffers)
                 (lambda () (list current 'previous-shell)))
                ((symbol-function 'switch-to-buffer)
                 (lambda (buffer) (setq switched buffer))))
        (my/agent-shell-last)
        (should (eq switched 'previous-shell))))))

(ert-deftest my/agent-shell-last-skips-current-viewport-session ()
  (dolist (mode '(agent-shell-viewport-view-mode agent-shell-viewport-edit-mode))
    (with-temp-buffer
      (setq major-mode mode)
      (let ((agent-shell-prefer-viewport-interaction nil)
            switched)
        (cl-letf (((symbol-function 'require) #'ignore)
                  ((symbol-function 'agent-shell-shell-buffer)
                   (lambda (&rest args)
                     (should (plist-get args :no-create))
                     (should (plist-get args :no-error))
                     'current-shell))
                  ((symbol-function 'agent-shell-buffers)
                   (lambda () '(current-shell previous-shell)))
                  ((symbol-function 'switch-to-buffer)
                   (lambda (buffer) (setq switched buffer))))
          (my/agent-shell-last)
          (should (eq switched 'previous-shell)))))))

(ert-deftest my/agent-shell-last-reports-no-other-shell ()
  (with-temp-buffer
    (setq major-mode 'agent-shell-mode)
    (let ((current (current-buffer)))
      (cl-letf (((symbol-function 'require) #'ignore)
                ((symbol-function 'agent-shell-buffers) (lambda () (list current)))
                ((symbol-function 'switch-to-buffer)
                 (lambda (&rest _) (ert-fail "Should not switch to the current shell"))))
        (should (equal (cadr (should-error (my/agent-shell-last) :type 'user-error))
                       "No other agent-shell buffers are open"))))))

(ert-deftest my/agent-shell-last-switches-back-and-forth ()
  (let ((first (generate-new-buffer " *agent-shell-last-first*"))
        (second (generate-new-buffer " *agent-shell-last-second*"))
        (agent-shell-prefer-viewport-interaction nil))
    (unwind-protect
        (save-window-excursion
          (with-current-buffer first (setq major-mode 'agent-shell-mode))
          (with-current-buffer second (setq major-mode 'agent-shell-mode))
          (switch-to-buffer first)
          (cl-letf (((symbol-function 'require) #'ignore)
                    ((symbol-function 'agent-shell-buffers)
                     (lambda () (seq-filter (lambda (b) (memq b (list first second)))
                                            (buffer-list)))))
            (my/agent-shell-last)
            (should (eq (current-buffer) second))
            (my/agent-shell-last)
            (should (eq (current-buffer) first))))
      (kill-buffer first)
      (kill-buffer second))))

(ert-deftest my/opencode-worktree-launcher-scopes-agent-preference ()
  (let ((agent-shell-preferred-agent-config 'claude-code)
        received)
    (cl-letf (((symbol-function 'require) #'ignore)
              ((symbol-function 'agent-shell-new-worktree-shell)
               (lambda ()
                 (setq received agent-shell-preferred-agent-config)
                 'shell-buffer)))
      (should (eq (my/agent-shell-opencode-worktree) 'shell-buffer))
      (should (eq received 'opencode))
      (should (eq agent-shell-preferred-agent-config 'claude-code)))))

(ert-deftest my/skip-blank-agent-chunks-drops-leading-whitespace-only ()
  (let* ((called nil)
         (orig (lambda (&rest _) (setq called t)))
         (note (lambda (text &optional id type)
                 `((method . "session/update")
                   (params . ((update . ((sessionUpdate . "agent_message_chunk")
                                         ,@(when id `((messageId . ,id)))
                                         (content . ((type . ,(or type "text"))
                                                     (text . ,text)))))))))))
    ;; Leading whitespace chunk before a tool call or reply is dropped.
    (my/agent-shell--skip-blank-agent-chunks
     orig :state '((:last-entry-type . "agent_thought_chunk"))
     :acp-notification (funcall note "\n\n" "msg_1"))
    (should-not called)
    ;; Continuation whitespace inside an active message is preserved.
    (my/agent-shell--skip-blank-agent-chunks
     orig :state '((:last-agent-message-id . "msg_1"))
     :acp-notification (funcall note "\n\n" "msg_1"))
    (should called)
    ;; Real text and non-text blocks are never dropped.
    (setq called nil)
    (my/agent-shell--skip-blank-agent-chunks
     orig :state '((:last-entry-type . "agent_thought_chunk"))
     :acp-notification (funcall note "Done." "msg_2"))
    (should called)
    (setq called nil)
    (my/agent-shell--skip-blank-agent-chunks
     orig :state '((:last-entry-type . "agent_thought_chunk"))
     :acp-notification (funcall note "" "msg_3" "image"))
    (should called)
    ;; Pending-restore buffering keeps notifications untouched until replay.
    (setq called nil)
    (my/agent-shell--skip-blank-agent-chunks
     orig :state '((:pending-restore . ((:prompt-turns . (nil)))))
     :acp-notification (funcall note "\n\n" "msg_4"))
    (should called)))

(ert-deftest my/filter-opencode-models-keeps-floors-new-releases-and-active ()
  (let* ((state '((:agent-config . ((:identifier . opencode)))))
         (models (mapcar (lambda (id) `((:model-id . ,id) (:name . ,id)))
                         '("openai/gpt-6.2-astra"
                           "openai/gpt-6.3-astra"
                           "openai/gpt-6.3-astra-fast"
                           "openai/gpt-6.4-astra"
                           "openai/gpt-6.4-nova"
                           "openai/gpt-6.1-sol"
                           "openai/gpt-6.2-sol"
                           "openai/gpt-6.2-sol-ultrafast"
                           "wise-llm-gateway/claude-opus-5"
                           "wise-llm-gateway/claude-opus-5-5"
                           "wise-llm-gateway/claude-opus-6"
                           "wise-llm-gateway-bedrock/mistral-2-devstral"
                           "wise-llm-gateway-gemini/gemini-3.7-flash"
                           "wise-llm-gateway-gemini/gemini-3.8-flash"
                           "wise-llm-gateway-gemini/gemini-3.1-pro-preview"
                           "wise-llm-gateway-gemini/gemini-4-neon")))
         (my/agent-shell-ignored-opencode-models '("openai/gpt-6.4-astra")))
    (cl-letf (((symbol-function 'agent-shell--current-model-id)
               (lambda (_) "openai/gpt-6.1-sol")))
      (let ((kept (mapcar (lambda (m) (map-elt m :model-id))
                          (my/agent-shell--filter-opencode-models
                           (lambda (&rest _) models) state))))
        ;; Floor models, new releases, new families, and the active resumed model stay.
        (should (equal kept
                       '("openai/gpt-6.3-astra"
                         "openai/gpt-6.4-nova"
                         "openai/gpt-6.1-sol"
                         "openai/gpt-6.2-sol"
                         "wise-llm-gateway/claude-opus-5-5"
                         "wise-llm-gateway/claude-opus-6"
                         "wise-llm-gateway-gemini/gemini-3.8-flash"
                         "wise-llm-gateway-gemini/gemini-4-neon")))))))
