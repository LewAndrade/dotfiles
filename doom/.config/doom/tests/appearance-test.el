;;; appearance-test.el --- System appearance and theme switching checks -*- lexical-binding: t; -*-
;; emacs -Q --batch -l tests/appearance-test.el -f ert-run-tests-batch-and-exit
(require 'ert)
(require 'cl-lib)
(require 'subr-x)

(defvar doom-theme nil)
(defvar doom-everforest-background nil)
(defvar doom-everforest-light-background nil)

(defconst my/appearance-test-file
  (expand-file-name "../lisp/my-appearance.el" (file-name-directory load-file-name)))

(defun my/appearance-test-form (start)
  "Read the top-level form beginning with START from `my-appearance.el'."
  (with-temp-buffer
    (insert-file-contents my/appearance-test-file)
    (goto-char (point-min))
    (re-search-forward (concat "^" (regexp-quote start)))
    (goto-char (match-beginning 0))
    (read (current-buffer))))

(dolist (start '("(defvar my/light-theme"
                 "(defvar my/dark-theme"
                 "(defun my/theme-for-appearance"
                 "(defun my/apply-theme"
                 "(defun my/apply-system-appearance"
                 "(defun my/everforest-reload"
                 "(defun my/toggle-theme"))
  (eval (my/appearance-test-form start) t))

(ert-deftest my/appearance-maps-system-appearance-with-light-fallback ()
  (should (eq (my/theme-for-appearance 'dark) 'doom-everforest))
  (should (eq (my/theme-for-appearance 'light) 'doom-everforest-light))
  (should (eq (my/theme-for-appearance nil) 'doom-everforest-light))
  (should (eq (my/theme-for-appearance 'unknown) 'doom-everforest-light)))

(ert-deftest my/appearance-initial-setup-uses-ns-system-appearance-and-hooks-changes ()
  (should (equal (my/appearance-test-form "(setq doom-theme")
                 '(setq doom-theme
                        (my/theme-for-appearance (bound-and-true-p ns-system-appearance)))))
  (should (equal (my/appearance-test-form "(when (boundp 'ns-system-appearance-change-functions)")
                 '(when (boundp 'ns-system-appearance-change-functions)
                    (add-hook 'ns-system-appearance-change-functions
                              #'my/apply-system-appearance)))))

(ert-deftest my/appearance-apply-theme-disables-old-themes-and-skips-redundant-reload ()
  (let ((doom-theme 'doom-everforest-light)
        (custom-enabled-themes '(doom-everforest-light))
        (disabled nil)
        (loaded nil))
    (cl-letf (((symbol-function 'disable-theme)
               (lambda (theme)
                 (push theme disabled)
                 (setq custom-enabled-themes (delq theme custom-enabled-themes))))
              ((symbol-function 'load-theme)
               (lambda (theme &optional _no-confirm)
                 (push theme loaded)
                 (setq custom-enabled-themes (cons theme (delq theme custom-enabled-themes))))))
      ;; Already active as sole theme: no-op.
      (my/apply-theme 'doom-everforest-light)
      (should-not disabled)
      (should-not loaded)
      ;; Switching to dark disables light and loads dark.
      (my/apply-theme 'doom-everforest)
      (should (equal disabled '(doom-everforest-light)))
      (should (equal loaded '(doom-everforest)))
      (should (eq doom-theme 'doom-everforest))
      (should (equal custom-enabled-themes '(doom-everforest)))
      ;; Forced reload (e.g. contrast change) still reloads the active theme.
      (my/apply-theme 'doom-everforest t)
      (should (equal loaded '(doom-everforest doom-everforest))))))

(ert-deftest my/appearance-system-hook-defers-before-init-and-switches-at-runtime ()
  (let ((doom-theme 'doom-everforest-light)
        (custom-enabled-themes nil)
        (after-init-time nil)
        (loaded nil))
    (cl-letf (((symbol-function 'disable-theme)
               (lambda (theme)
                 (setq custom-enabled-themes (delq theme custom-enabled-themes))))
              ((symbol-function 'load-theme)
               (lambda (theme &optional _no-confirm)
                 (push theme loaded)
                 (setq custom-enabled-themes (cons theme (delq theme custom-enabled-themes))))))
      ;; Before init finishes: only updates `doom-theme' for Doom's init hook.
      (my/apply-system-appearance 'dark)
      (should (eq doom-theme 'doom-everforest))
      (should-not loaded)
      ;; After init finishes: switches live.
      (setq after-init-time '(1 2 3 4)
            custom-enabled-themes '(doom-everforest))
      (my/apply-system-appearance 'light)
      (should (eq doom-theme 'doom-everforest-light))
      (should (equal custom-enabled-themes '(doom-everforest-light)))
      (should (equal loaded '(doom-everforest-light)))
      ;; Unknown/nil values are ignored.
      (my/apply-system-appearance nil)
      (should (eq doom-theme 'doom-everforest-light))
      (should (equal loaded '(doom-everforest-light))))))

(ert-deftest my/appearance-toggle-and-everforest-reload-use-single-theme ()
  (let ((doom-theme 'doom-everforest-light)
        (custom-enabled-themes '(doom-everforest-light doom-everforest))
        (disabled nil)
        (loaded nil))
    (cl-letf (((symbol-function 'disable-theme)
               (lambda (theme)
                 (push theme disabled)
                 (setq custom-enabled-themes (delq theme custom-enabled-themes))))
              ((symbol-function 'load-theme)
               (lambda (theme &optional _no-confirm)
                 (push theme loaded)
                 (setq custom-enabled-themes (cons theme (delq theme custom-enabled-themes)))))
              ((symbol-function 'my/everforest-read-contrast)
               (lambda () (setq doom-everforest-background "soft"))))
      (my/toggle-theme)
      (should (eq doom-theme 'doom-everforest))
      (should (equal custom-enabled-themes '(doom-everforest)))
      (should (equal disabled '(doom-everforest-light)))
      (should (equal (my/everforest-reload) "soft"))
      (should (equal loaded '(doom-everforest doom-everforest))))))

(provide 'appearance-test)
;;; appearance-test.el ends here