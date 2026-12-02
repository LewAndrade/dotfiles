;;; keybindings-test.el --- Literate keybinding checks -*- lexical-binding: t; -*-
;; emacs -Q --batch -l tests/keybindings-test.el -f ert-run-tests-batch-and-exit
(require 'ert)
(defvar agent-shell-preferred-agent-config nil)

(defconst my/keybinding-test-config
  (expand-file-name "../config.org" (file-name-directory load-file-name)))

(defun my/keybinding-test-form (start)
  "Read the binding form beginning with START, without loading Doom."
  (with-temp-buffer
    (setq-local case-fold-search nil)
    (insert-file-contents my/keybinding-test-config)
    (goto-char (point-min))
    (search-forward start)
    (goto-char (match-beginning 0))
    (read (current-buffer))))

(defun my/keybinding-test-binding (form key)
  "Read KEY's configured binding from FORM, requiring an explicit entry."
  (let ((entry (member key (cdr form))))
    (should entry)
    (cadr entry)))

(ert-deftest my/keybindings-theme-toggle-uses-lowercase-and-removes-old-alias ()
  (let ((form (my/keybinding-test-form "(map! :leader\n      \"t D\" nil")))
    (should (equal (my/keybinding-test-binding form "t u") '(function my/toggle-theme)))
    (should-not (my/keybinding-test-binding form "t D"))
    (should-not (member "t d" form))
    (should (equal (my/keybinding-test-binding form "t t") '(function toggle-truncate-lines)))))

(ert-deftest my/keybindings-agent-shell-distinguishes-generated-and-manual-names ()
  (let ((form (my/keybinding-test-form "(map! :map agent-shell-mode-map\n        :localleader")))
    (should (equal (my/keybinding-test-binding form "n") '(function my/agent-shell-name-session)))
    (should (equal (my/keybinding-test-binding form "f") '(function agent-shell-fork)))
    (should (equal (my/keybinding-test-binding form "N") '(function my/agent-shell-rename-session)))
    (should-not (my/keybinding-test-binding form "F"))
    (should (equal (my/keybinding-test-binding form "r") '(function agent-shell-reload)))
    (should (equal (my/keybinding-test-binding form "R") '(function agent-shell-restart)))))

(ert-deftest my/keybindings-documentation-does-not-suggest-retired-keys ()
  (with-temp-buffer
    (setq-local case-fold-search nil)
    (insert-file-contents my/keybinding-test-config)
    (dolist (key '("SPC t D" "C-u , n" ", F" "SPC l N"))
      (goto-char (point-min))
      (should-not (search-forward key nil t)))))

(ert-deftest my/keybindings-agent-shell-no-sidebar-or-peek ()
  (let* ((form (my/keybinding-test-form "(map! :leader\n        (:prefix (\"l\" . \"llm / agent\")"))
         (bindings (cdr (nth 2 form))))
    (should (member "b" bindings))
    (should-not (member "h" bindings))
    (should-not (member "p" bindings))))

(ert-deftest my/keybindings-agent-shell-last-and-picker-are-distinct ()
  (let* ((form (my/keybinding-test-form "(map! :leader\n        (:prefix (\"l\" . \"llm / agent\")"))
         (bindings (nth 2 form)))
    (should (equal (my/keybinding-test-binding bindings "l")
                   '(function my/agent-shell-last)))
    (should (equal (my/keybinding-test-binding bindings "b")
                   '(function agent-shell-switch-buffer)))))

(ert-deftest my/keybindings-agent-shell-temp-and-worktree-launchers ()
  (let* ((form (my/keybinding-test-form "(map! :leader\n        (:prefix (\"l\" . \"llm / agent\")"))
         (bindings (nth 2 form)))
    (should (equal (my/keybinding-test-binding bindings "t")
                   '(function my/agent-shell-opencode-temp)))
    (should (equal (my/keybinding-test-binding bindings "T")
                   '(function my/agent-shell-opencode-worktree)))))

(ert-deftest my/keybindings-agent-shell-response-and-command-output ()
  (let ((form (my/keybinding-test-form "(map! :map agent-shell-mode-map\n        :localleader")))
    (should (equal (my/keybinding-test-binding form "l")
                   '(function agent-shell-copy-last-output)))
    (should (equal (my/keybinding-test-binding form "!")
                   '(function agent-shell-insert-shell-command-output)))))

(ert-deftest my/agent-default-selects-opencode-before-package-load ()
  (let* ((form (my/keybinding-test-form "(use-package! agent-shell\n"))
         (init (plist-get (cddr form) :init))
         (agent-shell-preferred-agent-config 'claude-code))
    (should (equal init '(setq agent-shell-preferred-agent-config 'opencode)))
    (eval init t)
    (should (eq agent-shell-preferred-agent-config 'opencode))))

(provide 'keybindings-test)
