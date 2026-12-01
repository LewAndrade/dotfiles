;;; run.el --- Isolated configuration regression suite -*- lexical-binding: t; -*-
;; emacs -Q --batch -l tests/run.el
(require 'ert)
(defconst my/test-directory (file-name-directory load-file-name))
(defconst my/test-build-directory
  (or (getenv "DOOM_TEST_BUILD_DIR")
      (expand-file-name (format "~/.config/emacs/.local/straight/build-%s.%s"
                               emacs-major-version emacs-minor-version))))
(unless (file-directory-p my/test-build-directory)
  (error "Missing installed Doom packages: set DOOM_TEST_BUILD_DIR to their build directory"))
(dolist (directory (directory-files my/test-build-directory t "^[^.]"))
  (when (file-directory-p directory) (add-to-list 'load-path directory)))
(add-to-list 'load-path (expand-file-name "../lisp" my/test-directory))
(setq native-comp-enable-subr-trampolines nil)
(require 'org-super-agenda)
(org-super-agenda-mode 1)
(require 'org-modern)
(add-hook 'org-agenda-finalize-hook #'org-modern-agenda)

;; The recurrence suite imports these children. Do not load their ERT definitions twice.
(let ((children '("org-calendar-auto-test.el" "org-calendar-background-test.el"
                  "org-calendar-keychain-test.el" "org-calendar-view-test.el"
                  "org-calendar-status-test.el" "org-workflow-test.el")))
  (dolist (file (directory-files my/test-directory t "-test\\.el$"))
    (unless (member (file-name-nondirectory file) children)
      (load file nil t))))
(ert-run-tests-batch-and-exit)
