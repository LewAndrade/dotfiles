;;; agent-shell-session-delete-test.el --- Safe session deletion -*- lexical-binding: t; -*-
(require 'ert)
(require 'cl-lib)
(setq native-comp-enable-subr-trampolines nil)
(defvar agent-recall--index nil)

(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory load-file-name)))
(require 'my-agent-sessions)

(defmacro my/with-session-deletion-mocks (&rest body)
  "Evaluate BODY with only fake session storage and recorded writes."
  (declare (indent 0))
  `(let ((agent-recall--index (make-hash-table :test #'equal))
         (delete-success t) (session-open nil) (confirmed t) actions)
     (puthash "fake-transcript.md" t agent-recall--index)
     (cl-letf (((symbol-function 'my/agent-shell--session-buffer)
                (lambda (&rest _) session-open))
               ((symbol-function 'my/agent-shell--opencode-session-p)
                (lambda (&rest _) t))
               ((symbol-function 'my/agent-shell--session-files)
                (lambda (&rest _) '("fake-transcript.md")))
               ((symbol-function 'my/agent-shell--opencode-session-delete)
                (lambda (&rest _) (push 'provider-delete actions) delete-success))
               ((symbol-function 'agent-recall-metadata-merge)
                (lambda (&rest _) (push 'label-clear actions)))
               ((symbol-function 'delete-file)
                (lambda (&rest _) (push 'transcript-delete actions)))
               ((symbol-function 'agent-recall--index-save)
                (lambda () (push 'index-save actions)))
               ((symbol-function 'y-or-n-p) (lambda (&rest _) confirmed)))
       ,@body)))

(ert-deftest my/session-delete-provider-failure-preserves-local-records ()
  (my/with-session-deletion-mocks
    (setq delete-success nil)
    (should-error (my/agent-shell-delete-session "ses_fake" "Fake" t)
                  :type 'user-error)
    (should (equal actions '(provider-delete)))
    (should (gethash "fake-transcript.md" agent-recall--index))))

(ert-deftest my/session-delete-provider-error-preserves-local-records ()
  (my/with-session-deletion-mocks
    (cl-letf (((symbol-function 'my/agent-shell--opencode-session-delete)
               (lambda (&rest _) (error "Disposable provider error"))))
      (should-error (my/agent-shell-delete-session "ses_fake" "Fake" t)))
    (should-not actions)
    (should (gethash "fake-transcript.md" agent-recall--index))))

(ert-deftest my/session-delete-success-cleans-up-only-after-provider ()
  (my/with-session-deletion-mocks
    (should (my/agent-shell-delete-session "ses_fake" "Fake" t))
    (should (equal (nreverse actions)
                   '(provider-delete label-clear transcript-delete index-save)))
    (should-not (gethash "fake-transcript.md" agent-recall--index))))

(ert-deftest my/session-delete-refuses-open-session ()
  (my/with-session-deletion-mocks
    (setq session-open t)
    (should-error (my/agent-shell-delete-session "ses_fake" "Fake" t)
                  :type 'user-error)
    (should-not actions)))

(ert-deftest my/session-delete-declining-keeps-everything ()
  (my/with-session-deletion-mocks
    (setq confirmed nil)
    (should-not (my/agent-shell-delete-session "ses_fake" "Fake"))
    (should-not actions)
    (should (gethash "fake-transcript.md" agent-recall--index))))
