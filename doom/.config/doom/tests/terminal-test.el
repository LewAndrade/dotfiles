;;; terminal-test.el --- Terminal configuration checks -*- lexical-binding: t; -*-
(require 'ert)

(defconst my/terminal-test-root
  (expand-file-name ".." (file-name-directory load-file-name)))

(defun my/terminal-test-form (file start)
  "Read the form beginning with START in configuration FILE."
  (with-temp-buffer
    (insert-file-contents (expand-file-name file my/terminal-test-root))
    (search-forward start)
    (goto-char (match-beginning 0))
    (read (current-buffer))))

(ert-deftest my/terminal-uses-ghostel-instead-of-vterm ()
  (let* ((modules (my/terminal-test-form "init.el" "(doom!"))
         (terminals (cdr (memq :term modules))))
    (should (eq (car terminals) 'ghostel))
    (should (keywordp (cadr terminals)))
    (should-not (memq 'vterm modules))))

(ert-deftest my/terminal-fish-does-not-change-posix-command-shell ()
  (let ((form (my/terminal-test-form "config.org" "(after! ghostel")))
    (should (equal form
                   '(after! ghostel
                      (setq ghostel-shell (executable-find "fish")
                            ghostel-module-directory (expand-file-name "ghostel/" doom-data-dir)
                            ghostel-query-before-killing nil))))))

(provide 'terminal-test)
