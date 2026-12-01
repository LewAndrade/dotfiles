;;; agent-shell-label-test.el --- Session labelling checks -*- lexical-binding: t; -*-
;; emacs -Q --batch -l tests/agent-shell-label-test.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)
(require 'subr-x)
(require 'json)
(require 'map)

(defvar agent-shell--state nil)
(defvar agent-shell--transcript-file nil)

(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory load-file-name)))
(require 'my-agent-sessions)

(ert-deftest my/agent-shell-label-default-uses-opencode-low-effort ()
  (should (equal (car my/agent-shell-label-command) "opencode"))
  (should (equal (cadr (member "--agent" my/agent-shell-label-command)) "title"))
  (should (equal (cadr (member "--model" my/agent-shell-label-command))
                 "openai/gpt-6-luna#low")))

(ert-deftest my/agent-shell-label-success-does-not-run-claude ()
  (let (commands result)
    (cl-letf (((symbol-function 'my/agent-shell--label-run-command)
               (lambda (command prompt callback)
                 (push command commands)
                 (should (equal prompt (concat my/agent-shell-label-prompt "context")))
                 (funcall callback "Session title" nil))))
      (my/agent-shell--label-run
       "context" (lambda (label err) (setq result (list label err))))
      (should (equal commands (list my/agent-shell-label-command)))
      (should (equal result '("Session title" nil))))))

(ert-deftest my/agent-shell-label-failure-tries-fallback-once ()
  (let (commands result)
    (cl-letf (((symbol-function 'my/agent-shell--label-progress) #'ignore)
              ((symbol-function 'my/agent-shell--label-run-command)
               (lambda (command _prompt callback)
                 (push command commands)
                 (if (equal command my/agent-shell-label-command)
                     (funcall callback nil "primary failed")
                   (funcall callback "Fallback title" nil)))))
      (my/agent-shell--label-run
       "context" (lambda (label err) (setq result (list label err))))
      (should (equal (nreverse commands)
                     (list my/agent-shell-label-command
                           my/agent-shell-label-fallback-command)))
      (should (equal result '("Fallback title" nil))))))

(ert-deftest my/agent-shell-label-reads-opencode-text-events ()
  (should
   (equal (my/agent-shell--label-text
           (concat "{\"type\":\"step_start\"}\n"
                   "{\"type\":\"text\",\"part\":{\"text\":\"Session \"}}\n"
                   "{\"type\":\"text\",\"part\":{\"text\":\"title\"}}\n"))
          "Session title")))

(ert-deftest my/agent-shell-label-reads-plain-fallback-output ()
  (should (equal (my/agent-shell--label-text "  Fallback title\n") "Fallback title")))

(ert-deftest my/agent-shell-name-session-labels-current-session ()
  (with-temp-buffer
    (let ((agent-shell--state '((:session . ((:id . "session-test")))))
          (agent-shell--transcript-file "/session-transcript.md")
          called)
      (cl-letf (((symbol-function 'my/agent-shell-label-session)
                 (lambda (&rest args) (setq called args))))
        (my/agent-shell-name-session (current-buffer))
        (should (equal called (list "session-test" (current-buffer)
                                    '("/session-transcript.md"))))))))

(ert-deftest my/agent-shell-name-session-requires-session-id ()
  (with-temp-buffer
    (let ((agent-shell--state nil)
          (agent-shell--transcript-file nil))
      (should-error (my/agent-shell-name-session (current-buffer)) :type 'user-error))))

(ert-deftest my/agent-shell-label-apply-stores-and-renames ()
  (let (stored renamed)
    (cl-letf (((symbol-function 'agent-recall-metadata-put)
               (lambda (&rest args) (setq stored args)))
              ((symbol-function 'my/agent-shell--rename-buffer)
               (lambda (&rest args) (setq renamed args))))
      (my/agent-shell--label-apply "session-test" "Title" (current-buffer))
      (should (equal stored '("session-test" label "Title")))
      (should (equal renamed (list (current-buffer) "Title"))))))
