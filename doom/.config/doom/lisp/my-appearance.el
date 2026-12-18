;;; my-appearance.el --- Everforest, fonts and faces -*- lexical-binding: t; -*-
;; Maintained directly. Theme rationale is in docs/config-notes.org.
(require 'cl-lib)
(require 'subr-x)
(require 'json)

(add-to-list 'custom-theme-load-path
             (file-name-directory (locate-library "doom-everforest-theme")))

(defvar my/light-theme 'doom-everforest-light)
(defvar my/dark-theme 'doom-everforest)

(defun my/theme-for-appearance (appearance)
  "Return the Doom theme for macOS APPEARANCE (`light' or `dark')."
  (pcase appearance
    ('dark my/dark-theme)
    ('light my/light-theme)
    (_ my/light-theme)))

(defun my/apply-theme (theme &optional force)
  "Activate THEME as the sole enabled theme and update `doom-theme'.
Skip reloading when THEME is already the only active theme, unless
FORCE is non-nil."
  (let ((other-themes (delq theme (copy-sequence custom-enabled-themes))))
    (when (or force
              (not (and (eq doom-theme theme)
                        (eq (car custom-enabled-themes) theme)
                        (null other-themes))))
      (mapc #'disable-theme other-themes)
      (setq doom-theme theme)
      (load-theme theme t))))

(defun my/apply-system-appearance (appearance)
  "Switch Doom's theme to match macOS APPEARANCE (`light' or `dark')."
  (when-let* ((theme (pcase appearance
                       ('dark my/dark-theme)
                       ('light my/light-theme))))
    (if (or after-init-time custom-enabled-themes)
        (my/apply-theme theme)
      (setq doom-theme theme))))

(setq doom-theme (my/theme-for-appearance (bound-and-true-p ns-system-appearance)))

(when (boundp 'ns-system-appearance-change-functions)
  (add-hook 'ns-system-appearance-change-functions #'my/apply-system-appearance))

(defun my/everforest-read-contrast ()
  "Set both themes' contrast from the shared file, or medium if it is missing."
  (let* ((file (expand-file-name "~/.config/everforest/contrast"))
         (contrast (if (file-readable-p file)
                       (string-trim (with-temp-buffer
                                      (insert-file-contents file)
                                      (buffer-string)))
                     "medium")))
    (setq doom-everforest-background contrast
          doom-everforest-light-background contrast)))

(defun my/everforest-reload ()
  "Re-read the shared Everforest contrast and reload the current theme."
  (my/everforest-read-contrast)
  (my/apply-theme doom-theme t)
  doom-everforest-background)

(my/everforest-read-contrast)

(custom-theme-set-faces! '(doom-everforest doom-everforest-light)
  `(region :background ,(doom-color 'base4)))

(custom-theme-set-faces! '(doom-everforest doom-everforest-light)
  `(agent-shell-markdown-table-zebra :inherit agent-shell-markdown-table
                                     :background ,(doom-color 'bg)))

(defface my/agent-shell-hover '((t :inherit highlight))
  "Hover face for agent-shell's header, in place of `mode-line-highlight'.")

(custom-theme-set-faces! '(doom-everforest doom-everforest-light)
  `(my/agent-shell-hover :inherit unspecified
                         :background ,(doom-color 'bg) :foreground ,(doom-color 'fg)))

;; `doom-themes-base' sets `gnus-group-news-low-empty' to inherit from
;; `gnus-group-news-low' under `(t ...)', reversing Emacs's defface while only
;; defining `gnus-group-news-low' for `(class color)'. During `make-frame',
;; `x-create-frame-with-faces' recalculates faces before `display-type' is set,
;; so `gnus-group-news-low' falls back to its defface and Emacs 31 signals an
;; inheritance cycle.
(custom-theme-set-faces! '(doom-everforest doom-everforest-light)
  '(gnus-group-news-low-empty :inherit gnus-group-mail-1-empty :weight normal))

(defun my/agent-shell-remap-hover ()
  "Hover agent-shell's header with `my/agent-shell-hover'."
  (face-remap-add-relative 'mode-line-highlight 'my/agent-shell-hover))

(add-hook 'agent-shell-mode-hook #'my/agent-shell-remap-hover)

(defun my/everforest-palette (mode)
  "Everforest's palette for MODE, \"dark\" or \"light\", at the shared contrast."
  (let ((file (expand-file-name "~/.config/everforest/palette.json")))
    (when (file-readable-p file)
      (gethash mode (with-temp-buffer
                      (insert-file-contents file)
                      (json-parse-buffer))))))

(defun my/everforest-palette-faces-h ()
  "Color magit diffs and markdown code from the shared Everforest palette.
Only the theme just loaded, which leads `custom-enabled-themes': while
`SPC t u' switches, the old theme is still enabled, and faces written to it
then outlive its disabling and shadow the new theme's."
  (let ((theme (car custom-enabled-themes)))
    (when-let* (((memq theme '(doom-everforest doom-everforest-light)))
                (palette (my/everforest-palette
                          (if (eq theme 'doom-everforest) "dark" "light"))))
      (cl-flet ((color (name) (gethash name palette))
                (tint (accent base amount)
                  (doom-blend (gethash accent palette) (gethash base palette) amount)))
        (let ((fg (color "fg"))
              (dark (eq theme 'doom-everforest)))
          (custom-theme-set-faces
           theme
           `(magit-diff-added
             ((t :background ,(color "bg_green") :foreground ,fg :weight normal :extend t)))
           `(magit-diff-added-highlight
             ((t :background ,(tint "green" "bg_green" 0.1) :foreground ,fg
                 :weight normal :extend t)))
           `(magit-diff-removed
             ((t :background ,(color "bg_red") :foreground ,fg :weight normal :extend t)))
           `(magit-diff-removed-highlight
             ((t :background ,(tint "red" "bg_red" 0.1) :foreground ,fg
                 :weight normal :extend t)))
           `(diff-refine-added
             ((t :background ,(tint "green" "bg_green" 0.25) :foreground ,fg
                 :weight bold :inverse-video nil)))
           `(diff-refine-removed
             ((t :background ,(tint "red" "bg_red" 0.25) :foreground ,fg
                 :weight bold :inverse-video nil)))
           `(magit-diff-hunk-heading
             ((t :background ,(color "bg_purple") :foreground ,fg
                 :weight normal :extend t)))
           `(magit-diff-hunk-heading-highlight
             ((t :background ,(tint "purple" "bg_purple" 0.15) :foreground ,fg
                 :weight bold :extend t)))
           `(markdown-code-face
             ((t :background ,(color "bg2") :extend t)))
           `(markdown-inline-code-face
             ((t :inherit markdown-code-face :foreground ,fg :extend nil)))
           `(markdown-ts-code-block
             ((t :background ,(color "bg1") :extend t)))
           ;; Appear uses this face for the whole block, including the
           ;; transparent canvas behind diagrams.  Let syntax supply the ink.
           '(markdown-ts-code-block-markup-hidden
             ((t :inherit markdown-ts-code-block :extend t)))
           `(markdown-ts-appear-code-fence-marker
             ((t :inherit markdown-ts-code-block :foreground ,(color "grey2"))))
           `(markdown-ts-appear-label
             ((t :inverse-video nil :weight bold :foreground ,fg
                 :background ,(color "bg2"))))
           `(markdown-ts-code-span
             ((t :background ,(color "bg2") :extend nil
                 :foreground ,(if dark (color "aqua") (tint "blue" "fg" 0.35)))))
           `(markdown-ts-appear-table
             ((t :background ,(color "bg0") :foreground ,fg)))
           `(markdown-ts-appear-table-header
             ((t :inherit markdown-ts-appear-table :weight bold
                 :background ,(color "bg_blue"))))
           `(markdown-ts-appear-table-border
             ((t :inherit markdown-ts-appear-table :foreground ,(color "grey2"))))
           `(markdown-ts-appear-table-zebra
             ((t :inherit markdown-ts-appear-table :background ,(color "bg1"))))
           ;; Both themes set these, each its own way: `SPC t u' leaves the
           ;; old theme enabled underneath, so a face only one theme set would
           ;; show through in the other.
           `(agent-shell-markdown-source-block
             ((t :inherit org-block :foreground unspecified :extend t
                 :background ,(if dark (color "bg2") 'unspecified))))
           `(hl-line
             ((t :background ,(color (if dark "bg_dim" "bg1")) :extend t)))))))))

(add-hook 'doom-customize-theme-hook #'my/everforest-palette-faces-h 100)

(defvar my/font "Maple Mono NF")

(setq doom-font (font-spec :family my/font :size 14)
      doom-variable-pitch-font (font-spec :family my/font :size 14)
      doom-big-font (font-spec :family my/font :size 20)
      doom-symbol-font (font-spec :family my/font)
      doom-emoji-font (font-spec :family "Noto Emoji"))

(custom-set-faces!
 '(font-lock-comment-face :slant italic)
 '(font-lock-doc-face :slant italic))

(after! org
  (custom-set-faces!
   '(org-level-1 :height 1.6 :weight bold)
   '(org-level-2 :height 1.5 :weight semi-bold)
   '(org-level-3 :height 1.4 :weight semi-bold)
   '(org-level-4 :height 1.3 :weight semi-bold)
   '(org-level-5 :height 1.2 :weight semi-bold)
   '(org-level-6 :height 1.1 :weight semi-bold)
   '(org-level-7 :height 1.0 :weight semi-bold)
   '(org-level-8 :height 1.0 :weight semi-bold)
   '(org-document-title :height 1.8 :weight bold)))

(after! markdown-mode
  (custom-set-faces!
   '(markdown-header-face-1 :height 1.6 :weight bold)
   '(markdown-header-face-2 :height 1.5 :weight semi-bold)
   '(markdown-header-face-3 :height 1.4 :weight semi-bold)
   '(markdown-header-face-4 :height 1.3 :weight semi-bold)
   '(markdown-header-face-5 :height 1.2 :weight semi-bold)
   '(markdown-header-face-6 :height 1.1 :weight semi-bold)))

(after! markdown-ts-mode
  (custom-set-faces!
   '(markdown-ts-heading-1 :height 1.6 :weight bold)
   '(markdown-ts-heading-2 :height 1.5 :weight semi-bold)
   '(markdown-ts-heading-3 :height 1.4 :weight semi-bold)
   '(markdown-ts-heading-4 :height 1.3 :weight semi-bold)
   '(markdown-ts-heading-5 :height 1.2 :weight semi-bold)
   '(markdown-ts-heading-6 :height 1.1 :weight semi-bold)
   '(markdown-ts-setext-heading :height 1.6 :weight bold)))

(defun my/toggle-theme ()
  "Toggle between the light and dark Doom themes."
  (interactive)
  (let ((next (if (eq doom-theme my/dark-theme) my/light-theme my/dark-theme)))
    (my/apply-theme next)
    (message "Switched to %s" next)))

(setq +dashboard-banner-vertical-padding '(4 . 4))

(defun my/dashboard-banner ()
  "Custom lewmacs ASCII art banner. The dashboard module centers it."
  (propertize
   (string-join
    '("██╗       ███████╗  ██╗    ██╗  ███╗   ███╗   █████╗    ██████╗  ███████╗"
      "██║       ██╔════╝  ██║    ██║  ████╗ ████║  ██╔══██╗  ██╔════╝  ██╔════╝"
      "██║       █████╗    ██║ █╗ ██║  ██╔████╔██║  ███████║  ██║       ███████╗"
      "██║       ██╔══╝    ██║███╗██║  ██║╚██╔╝██║  ██╔══██║  ██║       ╚════██║"
      "███████╗  ███████╗  ╚███╔███╔╝  ██║ ╚═╝ ██║  ██║  ██║  ╚██████╗  ███████║"
      "╚══════╝  ╚══════╝   ╚══╝╚══╝   ╚═╝     ╚═╝  ╚═╝  ╚═╝   ╚═════╝  ╚══════╝")
    "\n")
   'face '+dashboard-banner))

(setq +dashboard-ascii-banner-fn #'my/dashboard-banner)

(provide 'my-appearance)
;;; my-appearance.el ends here
