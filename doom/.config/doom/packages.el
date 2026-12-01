;; -*- no-byte-compile: t; -*-
;;; $DOOMDIR/packages.el

;; To install a package:
;;   1. Declare it here with a `package!' statement,
;;   2. Run 'doom sync' in the shell,
;;   3. Restart Emacs.
;; Use 'C-h f package\!' to look up documentation for the `package!' macro.

;; org-appear and org-modern come from the `(org +pretty)' flag, which also
;; enables them. Declaring them here left org-modern installed but never turned
;; on, and unpinned.
(package! org-super-agenda)
(package! org-gcal
  :recipe (:host github :repo "kidd/org-gcal.el"))
(package! olivetti)
(package! org-timegrid
  :recipe (:host github :repo "Gleek/org-timegrid")
  :pin "7fa9458a7e40050585b9b1ebe6633f5d4127aa2e")
(package! treemacs-all-the-icons)
(package! posframe)

;; Reveals Markdown source at point, like `org-appear'. It extends the built-in
;; `markdown-ts-mode', which needs Emacs 31 and the markdown grammars.
(package! markdown-ts-appear)
;; Math previews in Markdown. It bundles MathJax and only needs Node.js.
(package! mathjax)

;; Doom's theme pack has no Everforest. This port builds on doom-themes, so it
;; inherits face support for vertico, corfu, lsp, vterm and the modeline.
(package! doom-everforest-theme
  :recipe (:host github :repo "Cardoso1994/doom-everforest-theme"))

;; No built-in Doom module for Groovy.
(package! groovy-mode)

;; ===== AI-assisted development =====
;; Provider-agnostic agent (Claude, Codex, Gemini, opencode...) over ACP. Renders
;; in a native Emacs buffer -- no terminal emulator, so no glyph/spinner issues.
(package! shell-maker)
(package! acp)
(package! agent-shell)
;; GUI Emacs (launched from Finder/dock) doesn't inherit the shell PATH, so it
;; can't find nvm-installed binaries like claude-agent-acp. This imports them.
(package! exec-path-from-shell)

;; Manages *past* sessions: ripgrep full-text search over transcripts, then
;; resume. Live shells use ordinary buffer management.
(package! agent-recall)

;; Not an agent: gptel ships zero tools, so it cannot read the repo or run
;; commands. It covers what agent-shell cannot -- rewriting a region in place
;; with a diff, and answering without starting a session.
(package! gptel)
