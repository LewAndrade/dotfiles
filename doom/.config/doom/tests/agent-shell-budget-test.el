;;; agent-shell-budget-test.el --- Monthly budget regressions -*- lexical-binding: t; -*-
;; emacs -Q --batch -l tests/agent-shell-budget-test.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)
(require 'map)
(setq native-comp-enable-subr-trampolines nil)
(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory load-file-name)))
(require 'my-agent-budget)
(defvar agent-shell--state nil)

(ert-deftest my/budget-summary-distinguishes-monthly-cost-and-unavailable-providers ()
  (should-not (my/agent-shell-budget-summary nil))
  (should (equal (my/agent-shell-budget-summary '((claude (used . 0) (limit . 1000))))
                 "Month: Claude $0/1000"))
  (should (equal (my/agent-shell-budget-summary
                  '((claude (used . 123.4) (limit . 1000))
                    (codex (used . 25) (limit . 500))))
                 "Month: Claude $123/1000  Codex $25/500")))

(ert-deftest my/budget-summary-uses-worst-provider-warning-threshold ()
  (dolist (case '((699 1000 agent-shell-success)
                  (700 1000 agent-shell-warning)
                  (1000 1000 agent-shell-error)
                  (1200 1000 agent-shell-error)
                  (0 0 agent-shell-error)))
    (let ((summary (my/agent-shell-budget-summary
                    `((claude (used . 0) (limit . 1000))
                      (codex (used . ,(nth 0 case)) (limit . ,(nth 1 case)))))))
      (should (eq (get-text-property 0 'face summary) (nth 2 case))))))

(ert-deftest my/budget-parser-omits-invalid-providers-and-rejects-non-objects ()
  (dolist (value '("{}" "[]" "null" "{\"output\":\"bad\"}" "{\"output\":[]}"
                   "{\"output\":{\"codex\":{\"used\":-1,\"limit\":100}}}"))
    (with-temp-buffer
      (insert value)
      (should-not (my/agent-shell-budget-parse))))
  (with-temp-buffer
    (insert "{\"output\":{\"claude\":{\"used\":0,\"limit\":1000},\"codex\":{\"used\":\"unknown\"}}}")
    (should (equal (my/agent-shell-budget-parse) '((claude (used . 0) (limit . 1000))))))
  (dolist (value '(nil "unknown" ((used . -1) (limit . 100))
                      ((used . 1) (limit . 1.0e+INF)) ((used . 0.0e+NaN) (limit . 1))))
    (should-not (my/agent-shell-budget-valid-spend-p value))))

(ert-deftest my/budget-header-keeps-upstream-model-and-other-agents-unchanged ()
  (with-temp-buffer
    (setq my/agent-shell-budgets '((codex (used . 710) (limit . 1000))))
    (let* ((model '((:status . "Edit") (:cost-indicator . "$0.42") (:project-name . "repo")))
           (state `((:buffer . ,(current-buffer)) (:agent-config (:identifier . opencode))))
           (result (my/agent-shell-budget-header-model (lambda (&rest _) model) state)))
      (should (equal (map-elt result :status) "Edit  Month: Codex $710/1000"))
      (should (eq (get-text-property 0 'face (map-elt result :status)) 'agent-shell-warning))
      (should (equal (map-elt result :cost-indicator) "$0.42"))
      (should (equal (map-elt model :status) "Edit"))
      (setf (alist-get :identifier (alist-get :agent-config state)) 'claude-code)
      (should (eq (my/agent-shell-budget-header-model (lambda (&rest _) model) state) model)))))

(defun my/test-budget-process (response &optional exit-code timeout)
  "Exercise callbacks with a fake process returning RESPONSE, never OpenCode."
  (let ((make (symbol-function 'make-process))
        (my/agent-shell-budget-timeout (if timeout 0.05 5))
        (original-buffers (buffer-list))
        command refreshed)
    (with-temp-buffer
      (setq my/agent-shell-budgets '((codex (used . 90) (limit . 100))))
      (cl-letf (((symbol-function 'make-process)
                 (lambda (&rest args)
                   (setq command (plist-get args :command))
                   (apply make (plist-put
                                args :command
                                (list (executable-find "python3") "-c"
                                      "import sys,time; time.sleep(float(sys.argv[3])); sys.stdout.write(sys.argv[1]); sys.exit(int(sys.argv[2]))"
                                      response (number-to-string (or exit-code 0))
                                      (if timeout "2" "0"))))))
                ((symbol-function 'my/agent-shell-budget-update-headers)
                 (lambda () (setq refreshed t))))
        (my/agent-shell-budget-refresh (current-buffer))
        (should my/agent-shell-budget-process)
        ;; A second request cannot overlap the first.
        (let ((process my/agent-shell-budget-process))
          (my/agent-shell-budget-refresh (current-buffer))
          (should (eq process my/agent-shell-budget-process)))
        (let ((deadline (+ (float-time) 5)))
          (while (and my/agent-shell-budget-process (< (float-time) deadline))
            (accept-process-output nil 0.02)))
        (should-not my/agent-shell-budget-process)
        (should refreshed)
        (should (equal (nth 3 command)
                       (concat "/api/rpc/wise.llm-budget/get?location%5Bdirectory%5D="
                               (url-hexify-string (expand-file-name default-directory)))))
        (should (member "{\"input\":{}}" command))
        (should-not (member "--param" command))
        (prog1 my/agent-shell-budgets
          (should-not (delq (current-buffer)
                            (seq-difference (buffer-list) original-buffers))))))))

(ert-deftest my/budget-lookup-parses-rpc-without-model-or-credential-access ()
  (should (equal (my/test-budget-process "{\"output\":{\"claude\":{\"used\":42,\"limit\":1000}}}")
                 '((claude (used . 42) (limit . 1000))))))

(ert-deftest my/budget-lookup-failure-clears-old-figures-and-cleans-up ()
  (should-not (my/test-budget-process "not json"))
  (should-not (my/test-budget-process "{}" 1))
  (should-not (my/test-budget-process "{}" 0 t)))

(ert-deftest my/budget-missing-executable-clears-old-data-without-leaking-buffers ()
  (with-temp-buffer
    (let ((my/agent-shell-opencode-executable "/no/such/opencode")
          (before (buffer-list)))
      (setq my/agent-shell-budgets '((codex (used . 1) (limit . 100))))
      (cl-letf (((symbol-function 'my/agent-shell-budget-update-headers) #'ignore))
        (my/agent-shell-budget-refresh (current-buffer)))
      (should-not my/agent-shell-budgets)
      (should-not (seq-difference (buffer-list) before)))))

(ert-deftest my/budget-polling-is-open-code-only-idempotent-and-stops-on-kill ()
  (with-temp-buffer
    (let (subscriptions timers cancelled)
      (cl-letf (((symbol-function 'agent-shell-subscribe-to)
                 (lambda (&rest args) (push args subscriptions)))
                ((symbol-function 'run-at-time)
                 (lambda (&rest args) (push args timers) 'budget-timer))
                ((symbol-function 'cancel-timer) (lambda (timer) (push timer cancelled))))
        (setq-local agent-shell--state '((:agent-config (:identifier . claude-code))))
        (my/agent-shell-enable-budgets)
        (should-not timers)
        (setq-local agent-shell--state '((:agent-config (:identifier . opencode))))
        (my/agent-shell-enable-budgets)
        (my/agent-shell-enable-budgets)
        (should (= (length timers) 1))
        (should (= (length subscriptions) 2))
        (should (memq #'my/agent-shell-budget-stop kill-buffer-hook))
        (my/agent-shell-budget-stop)
        (should (equal cancelled '(budget-timer)))
        (should-not my/agent-shell-budget-timer)))))

(ert-deftest my/budget-remote-shell-does-not-start-local-processes ()
  (with-temp-buffer
    (cl-letf (((symbol-function 'file-remote-p) (lambda (&rest _) t))
              ((symbol-function 'make-process) (lambda (&rest _) (ert-fail "Unexpected process"))))
      (my/agent-shell-budget-refresh (current-buffer)))))
