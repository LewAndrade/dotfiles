;;; my-markdown.el --- Live-preview Markdown editing -*- lexical-binding: t; -*-

(require 'markdown-ts-mode)
(require 'face-remap)
(require 'image)
(require 'json)

(declare-function evil-markdown-mode "evil-markdown")
(declare-function evil-insert-state "evil-states")
(declare-function evil-ret "evil-commands")
(declare-function markdown-ts-appear-start "markdown-ts-appear")
(declare-function markdown-ts-appear-stop "markdown-ts-appear")
(declare-function markdown-ts-appear--tracking-p "markdown-ts-appear")
(declare-function markdown-ts-appear--block-at-point "markdown-ts-appear")
(declare-function markdown-ts-appear-edit-block "markdown-ts-appear")
(declare-function markdown-ts-appear-diagram-mmdc "markdown-ts-appear-diagram")
(declare-function markdown-ts-convert "markdown-ts-mode-x")
(declare-function my/everforest-palette "my-appearance")

(defconst my/markdown-chrome "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
  "Browser for Mermaid CLI when Chrome is installed.")

(defconst my/markdown-pdf-directory
  (file-name-directory (or load-file-name buffer-file-name))
  "Directory containing the Typst style and Pandoc diagram filter.")

(defconst my/markdown-pdf-styles
  '(("Everforest" . pandoc) ("Print" . pandoc-print) ("Classic" . pandoc-classic))
  "Preview names and their corresponding PDF export choices.")

(defun my/markdown-preview-pdf (style)
  "Preview the current buffer as a temporary PDF using STYLE."
  (interactive
   (list (completing-read "PDF style: " my/markdown-pdf-styles nil t nil nil "Everforest")))
  (require 'markdown-ts-mode-x)
  (let* ((converter (cdr (assoc-string style my/markdown-pdf-styles t)))
         (file (make-temp-file (concat "markdown-" (downcase style) "-") nil ".pdf"))
         preview)
    (unwind-protect
        (let ((current-prefix-arg nil))
          (markdown-ts-convert nil file (cons 'pdf converter) nil t t)
          (setq preview (find-file-noselect file))
          (with-current-buffer preview
            (add-hook 'kill-buffer-hook (lambda () (delete-file file)) nil t))
          (pop-to-buffer preview))
      (unless preview (delete-file file)))))

(defun my/markdown-pdf-arguments (input output &optional style)
  "Build Pandoc arguments for OUTPUT from INPUT or stdin, using PDF STYLE."
  (let ((typst (executable-find "typst"))
        (style (or style "Everforest")))
    (unless (or typst (executable-find "pdflatex"))
      (user-error "No PDF engine found. Install Typst with `brew install typst'"))
    (append
     (list "-f" "gfm" "-t" "pdf" "-o" output)
     (when typst '("--pdf-engine=typst"))
     (when (and typst (not (equal style "Classic")))
       (list "--include-in-header" (expand-file-name "markdown-pdf.typ" my/markdown-pdf-directory)
             "--pdf-engine-opt=--input" (concat "--pdf-engine-opt=style=" (downcase style))
             "-V" "include-before=#show: markdown-body"
             "-V" "papersize=a4" "-V" "fontsize=11pt"
             "-V" (if (equal style "Print") "mainfont=Charter" "mainfont=Helvetica Neue")
             "--variable-json=margin:{\"x\":\"22mm\",\"top\":\"20mm\",\"bottom\":\"22mm\"}"))
     (when (executable-find "mmdc")
       (append (list "--lua-filter" (expand-file-name "markdown-mermaid.lua" my/markdown-pdf-directory))
               (when (file-executable-p my/markdown-chrome)
                 (list "-V" (concat "mermaid-chrome=" my/markdown-chrome)))
               (pcase style
                 ("Everforest" (list "-V" (concat "mermaid-header=" (my/markdown-mermaid-source "" "default"))))
                 ("Print" '("-V" "mermaid-print=true")))))
     (when input (list "--resource-path" (file-name-directory input) input)))))

(defvar markdown-ts-converters)
(with-eval-after-load 'markdown-ts-mode-x
  (pcase-dolist (`(,style . ,converter) my/markdown-pdf-styles)
    (let ((config (copy-sequence (alist-get 'pandoc (alist-get 'pdf markdown-ts-converters)))))
      (setf (plist-get config :arguments-function)
            (lambda (input output) (my/markdown-pdf-arguments input output style))
            (alist-get converter (alist-get 'pdf markdown-ts-converters)) config))))

(defun my/markdown-render-mermaid (language code theme callback)
  "Render CODE with the active Everforest palette and pass the SVG to CALLBACK."
  (let ((process-environment (copy-sequence process-environment)))
    (when (file-executable-p my/markdown-chrome)
      (setenv "PUPPETEER_EXECUTABLE_PATH" my/markdown-chrome))
    (markdown-ts-appear-diagram-mmdc
     language (my/markdown-mermaid-source code theme) theme callback)))

(defun my/markdown-mermaid-source (code theme)
  "Style the render copy of CODE unless the author supplied Mermaid settings."
  (let ((dark (equal theme "dark")))
    (if-let* (((not (string-match-p "\\`[[:space:]]*---\\|%%{" code)))
              ((fboundp 'my/everforest-palette))
              (palette (my/everforest-palette (if dark "dark" "light"))))
        (let ((ink (gethash "fg" palette)))
          ;; JSON is valid inline YAML.  Use SVG text, not HTML labels,
          ;; so Emacs can display the result without a browser.
          (concat "---\nconfig:\n  theme: base\n  htmlLabels: false\n  themeVariables: "
                  (json-serialize
                   `(:darkMode ,(if dark t :false)
                     :background ,(gethash "bg1" palette)
                     :primaryColor ,(gethash "bg_green" palette)
                     :primaryBorderColor ,(gethash "green" palette)
                     :secondaryColor ,(gethash "bg_blue" palette)
                     :tertiaryColor ,(gethash "bg_yellow" palette)
                     :primaryTextColor ,ink :secondaryTextColor ,ink
                     :tertiaryTextColor ,ink :textColor ,ink :lineColor ,ink
                     :edgeLabelBackground ,(gethash "bg1" palette)
                     :dropShadow "none" :nodeShadow :false))
                  "\n---\n" code))
      code)))

(define-derived-mode my/markdown-mermaid-mode prog-mode "Mermaid"
  "Highlight Mermaid source while a diagram is being edited."
  (setq-local comment-start "%% " comment-end ""
              font-lock-defaults
              `((("%%.*$" . font-lock-comment-face)
                 (,(regexp-opt '("graph" "flowchart" "sequenceDiagram" "classDiagram"
                                 "stateDiagram" "erDiagram" "gantt" "pie" "journey"
                                 "subgraph" "end" "participant" "actor" "as" "loop"
                                 "alt" "else" "opt" "par" "and" "Note" "activate"
                                 "deactivate" "classDef" "style" "direction") 'symbols)
                  . font-lock-keyword-face)
                 ("\\_<\\(TD\\|TB\\|BT\\|LR\\|RL\\)\\_>" . font-lock-constant-face)
                 ("[-=.]+>>?" . font-lock-builtin-face)))))

(defun my/markdown-block-mode (function language)
  "Resolve LANGUAGE through FUNCTION without prompting to install grammars."
  (let* ((tag (intern (downcase (symbol-name language))))
         (mode (pcase tag
                 ('mermaid (if (fboundp 'mermaid-mode) 'mermaid-mode
                             'my/markdown-mermaid-mode))
                 ((or 'kt 'kotlin) 'kotlin-ts-mode)
                 ((or 'zsh 'console) 'sh-mode)
                 (_ (funcall function tag)))))
    (if (not (string-match "\\`\\(.+\\)-ts-mode\\'" (symbol-name mode)))
        mode
      (let* ((name (match-string 1 (symbol-name mode)))
             (grammar (pcase name
                        ("js" 'javascript) ("c++" 'cpp) ("csharp" 'c-sharp)
                        (_ (intern name))))
             (fallback (or (car (rassq mode treesit-major-mode-remap-alist))
                           (intern (concat name "-mode")))))
        (cond ((and (fboundp mode) (treesit-ready-p grammar t)) mode)
              ((fboundp fallback) fallback)
              ((memq tag '(ts tsx typescript)) 'js-mode))))))

(defvar-local my/markdown-block-caches nil)

(defun my/markdown-block-cache (node)
  "Return the face cache for NODE at the current buffer revision."
  ;; Emacs 31.1 keys by language and content but stores absolute positions.
  ;; Sharing that cache sends a repeated block's faces to the first copy.
  (let ((tick (buffer-chars-modified-tick)))
    (unless (eq tick (car my/markdown-block-caches))
      (setq my/markdown-block-caches (cons tick (make-hash-table :test #'eql))))
    (with-memoization (gethash (treesit-node-start node) (cdr my/markdown-block-caches))
      (make-hash-table :test #'equal))))

(defun my/markdown-fontify-tagged-block (function node &rest args)
  "Give FUNCTION a separate font-lock cache for each code block NODE."
  (let ((markdown-ts--non-ts-fontify-cache (my/markdown-block-cache node)))
    (apply function node args)))

(defun my/markdown-fontify-draft (node override start end &rest _)
  "Highlight Markdown drafts in untagged fences without hiding any source."
  (when (and markdown-ts-fontify-code-blocks-natively
             (not markdown-ts--set-up-inline)
             (not (markdown-ts--language-at-node node)))
    (let* ((beg (treesit-node-start node))
           (limit (treesit-node-end node))
           (faces (with-memoization (gethash 'draft (my/markdown-block-cache node))
                    (save-excursion
                      (goto-char beg)
                      (when (re-search-forward "\\*\\*[^*\n]+\\*\\*\\|\\[[^]\n]+\\](" limit t)
                        (markdown-ts--fontify-non-ts-collect-faces
                         'markdown-ts-mode beg limit))))))
      (pcase-dolist (`(,from ,to ,face) faces)
        (treesit-fontify-with-override from to face override start end)))))

(defun my/markdown-link-button (function beg end url)
  "Keep URLs literal in code and pass actual web links to FUNCTION."
  ;; Emacs 31.1's bare URI matcher adds mailto: even to web addresses.
  (unless (or (markdown-ts-at-code-block-p beg)
              (treesit-parent-until (treesit-node-at beg 'markdown)
                                    "\\`\\(indented_code_block\\|fenced_code_block\\)\\'" t))
    (when (and (string-match-p "\\`mailto:https?://" url)
               (equal (substring url 7) (buffer-substring-no-properties beg end)))
      (setq url (substring-no-properties url 7)))
    (funcall function beg end url)))

(defun my/markdown-setup ()
  "Use Markdown-native commands rather than regexp-based Evil commands."
  ;; evil-markdown binds commands from markdown-mode, not markdown-ts-mode.
  (when (bound-and-true-p evil-markdown-mode)
    (evil-markdown-mode -1))
  (setq-local indent-tabs-mode nil)
  (visual-line-mode 1))

(defun my/markdown-preview-evil ()
  "Keep previews rendered while browsing and reveal source in insert state."
  (if (bound-and-true-p markdown-ts-appear-mode)
      (progn
        ;; Doom can enable Evil after the Markdown mode hooks have run.
        (add-hook 'evil-local-mode-hook #'my/markdown-sync-preview nil t)
        (add-hook 'evil-insert-state-entry-hook #'markdown-ts-appear-start nil t)
        (add-hook 'evil-insert-state-exit-hook #'markdown-ts-appear-stop nil t)
        (when (bound-and-true-p evil-local-mode)
          (my/markdown-sync-preview)))
    (remove-hook 'evil-local-mode-hook #'my/markdown-sync-preview t)
    (remove-hook 'evil-insert-state-entry-hook #'markdown-ts-appear-start t)
    (remove-hook 'evil-insert-state-exit-hook #'markdown-ts-appear-stop t)))

(defun my/markdown-sync-preview ()
  "Match source tracking to the current Evil state when either mode starts."
  (if (and (bound-and-true-p evil-local-mode)
           (not (eq (bound-and-true-p evil-state) 'insert)))
      (markdown-ts-appear-stop)
    (markdown-ts-appear-start)))

(defun my/markdown-toggle-reveal ()
  "Toggle source reveal at point without disabling the live preview."
  (interactive)
  (unless (bound-and-true-p markdown-ts-appear-mode)
    (user-error "Enable the Markdown preview with , t a first"))
  (if (markdown-ts-appear--tracking-p)
      (markdown-ts-appear-stop)
    (markdown-ts-appear-start))
  (message "Source reveal %s" (if (markdown-ts-appear--tracking-p) "on" "off")))

(defun my/markdown-preview-block-p ()
  "Return non-nil on a wrapped table or registered diagram in the preview."
  (and (bound-and-true-p markdown-ts-appear-mode)
       (markdown-ts-appear--block-at-point)))

(defun my/markdown-zoom-diagram (action)
  "Zoom the rendered diagram at point in this window.
ACTION is `in', `out', `fit' or `reset'."
  (let* ((view (seq-find
                (lambda (ov)
                  (and (eq (overlay-get ov 'window) (selected-window))
                       (overlay-get ov 'markdown-ts-appear-diagram--image)
                       (eq (car-safe (overlay-get ov 'display)) 'image)))
                ;; Point can land just after the rendered closing fence.
                (overlays-in (max (line-beginning-position) (1- (point)))
                             (min (point-max) (1+ (point))))))
         (original (and view (overlay-get view 'markdown-ts-appear-diagram--image))))
    (unless original
      (user-error "Move to a rendered Markdown diagram first"))
    (let* ((image (copy-sequence original))
           (available (max 1 (- (window-body-width nil t) (line-number-display-width t))))
           (width (when (memq action '(in out))
                    (car (image-size (overlay-get view 'display) t))))
           (target (pcase action
                     ('in (min available (round (* width 1.25))))
                     ('out (min available (max 1 (round (/ width 1.25)))))
                     ('fit available)
                     ('reset nil))))
      ;; An explicit width overrides :max-width.  Emacs applies :max-height
      ;; proportionally, so tall diagrams still fit without distortion.
      (setf (image-property image :width) target
            (image-property image :max-width) available
            (image-property image :max-height) (my/markdown-diagram-height (selected-window)))
      (overlay-put view 'display image))))

(defun my/markdown-diagram-height (window)
  "Return the maximum diagram height in WINDOW, reserving one text line."
  (max 1 (- (window-body-height window t) (window-default-line-height window))))

(defvar markdown-ts-appear-diagram-size)
(defun my/markdown-limit-diagram-height (source _windows)
  "Limit each preview of SOURCE to its window, including after a resize."
  ;; Scrolling a single image taller than the screen stalls redisplay on macOS.
  (when (eq markdown-ts-appear-diagram-size 'window)
    (dolist (view (overlay-get source 'markdown-ts-appear-diagram--views))
      (when-let* ((image (overlay-get view 'display))
                  ((eq (car-safe image) 'image))
                  (height (my/markdown-diagram-height (overlay-get view 'window)))
                  ((not (equal height (image-property image :max-height)))))
        ;; Never mutate a cached image or replace the overlay on every scroll.
        (let ((copy (copy-sequence image)))
          (setf (image-property copy :max-height) height)
          (overlay-put view 'display copy))))))

(defun my/markdown-edit-block ()
  "Open the current table or diagram without inserting a newline."
  (interactive "*")
  (unless (my/markdown-preview-block-p)
    (user-error "Move to a previewed table or diagram first"))
  ;; Appear requires active tracking.  Entering insert state starts it
  ;; and opens the whole block, even when normal mode had paused tracking.
  (if (bound-and-true-p evil-local-mode)
      (evil-insert-state)
    (markdown-ts-appear-start)
    (markdown-ts-appear-edit-block)))

(defun my/markdown-normal-return ()
  "Edit a preview block, toggle a task or use Evil's usual Return action."
  (interactive)
  (cond
   ((and (not buffer-read-only) (my/markdown-preview-block-p))
    (my/markdown-edit-block))
   ((and (not buffer-read-only) (not (button-at (point))) (my/markdown-toggle-task)))
   (t (call-interactively #'evil-ret))))

(defun my/markdown-task-marker (item)
  "Return ITEM's own checkbox, excluding any nested tasks."
  (seq-find (lambda (node)
              (member (treesit-node-type node)
                      '("task_list_marker_checked" "task_list_marker_unchecked")))
            (treesit-node-children item)))

(defun my/markdown-toggle-task ()
  "Toggle the checkbox on this line without moving point.  Return t on success."
  (interactive "*")
  (when-let* ((item (markdown-ts--list-item-at-point))
              (marker (my/markdown-task-marker item))
              (pos (1+ (treesit-node-start marker)))
              ;; A continuation or blank line can belong to the previous task.
              ((<= (line-beginning-position) pos (line-end-position)))
              (old (char-after pos)))
    (subst-char-in-region pos (1+ pos) old (if (eq old ?\s) ?x ?\s))
    t))

(defun my/markdown-insert-table ()
  "Insert a Markdown table and move to its first heading."
  (interactive "*")
  (let ((start (point)))
    (atomic-change-group
      (combine-change-calls start start
        (markdown-ts-table-insert-table))
      (goto-char start)
      (search-forward "|"))))

(defun my/markdown-table-position (function pos)
  "Keep POS inside a padded cell instead of skipping to the next column."
  ;; Emacs 31.1 skips whitespace and then steps past the following pipe.
  (if (memq (char-after pos) '(?\s ?\t))
      pos
    (funcall function pos)))

(defmacro my/markdown-with-table-edit (table &rest body)
  "Bind TABLE to the table at point and run BODY as one undoable edit."
  (declare (indent 1))
  ;; The native commands reuse tree-sitter nodes across edits.  Preview
  ;; hooks would reparse the first change and invalidate the remaining nodes.
  `(when-let* ((,table (cdr (markdown-ts-at-table-p nil t))))
     (atomic-change-group
       (combine-change-calls (treesit-node-start ,table) (treesit-node-end ,table)
         ,@body))))

(defun my/markdown-table-column ()
  "Return the zero-based column of the current cell."
  (when-let* ((cell (markdown-ts--table-node-cell nil nil t)))
    (markdown-ts--table-compute-node-column (markdown-ts--table-node-row cell) cell)))

(defun my/markdown-table-insert-column (function &optional left clone)
  "Insert a column with FUNCTION, preserving its LEFT and CLONE options."
  (my/markdown-with-table-edit table
    ;; Without a closing pipe, Markdown interprets an empty final cell as
    ;; trailing whitespace and the header no longer matches the delimiter.
    (when-let* (((not clone))
                ((or (eq left 'right) (not (or left current-prefix-arg))))
                (column (my/markdown-table-column)))
      (save-excursion
        (dolist (row (reverse (treesit-node-children table t)))
          (when (and (= (treesit-node-child-count row t) (1+ column))
                     (not (equal (treesit-node-type (treesit-node-child row -1)) "|")))
            (goto-char (treesit-node-end row))
            (insert "|")))))
    (funcall function left clone)))

(defun my/markdown-table-delete-column (function)
  "Delete the column with FUNCTION in a single change."
  (my/markdown-with-table-edit table
    (funcall function)))

(defun my/markdown-table-insert-row (function &optional above clone)
  "Insert a row with FUNCTION and stay in the same logical column.
Pass ABOVE and CLONE through to the native table command."
  (my/markdown-with-table-edit table
    ;; Native next-line and previous-line follow the wrapped preview, which
    ;; can put point on a different row or even outside the table.
    (when-let* ((column (my/markdown-table-column))
                (row (or (car (markdown-ts--table-body-row-near-pos nil t))
                         (treesit-node-child table 1 t))))
      (let* ((insert-above (and (not (eq above 'below)) (or above current-prefix-arg)
                                (equal (treesit-node-type row) "pipe_table_row")))
             (target (if insert-above (treesit-node-start row) (1+ (treesit-node-end row))))
             (line-move-visual nil))
        (funcall function above clone)
        (goto-char target)
        (markdown-ts-table--goto-column column t)))))

(defun my/markdown-newline ()
  "Continue lists and tasks, or end an empty item."
  (interactive)
  (cond
   ((bound-and-true-p markdown-ts-code-block-in-context-mode)
    (markdown-ts--code-block-newline))
   ((bound-and-true-p markdown-ts-in-table-mode)
    (markdown-ts-table-next-row))
   ((my/markdown-empty-item-p)
    (delete-region (line-beginning-position) (line-end-position))
    (newline))
   ((and (markdown-ts--list-item-at-point)
         (> (point) (save-excursion (back-to-indentation) (point))))
    (let ((task (my/markdown-task-marker (markdown-ts--list-item-at-point))))
      (markdown-ts-insert-list-item)
      (when task (insert "[ ] "))))
   (t (markdown-ts-newline))))

(defun my/markdown-insert-item ()
  "Insert a list item after the current line."
  (interactive)
  (cond
   ((bound-and-true-p markdown-ts-code-block-in-context-mode)
    (markdown-ts--code-block-newline))
   ((bound-and-true-p markdown-ts-in-table-mode)
    (markdown-ts-table-insert-row-below))
   (t
    (end-of-line)
    (my/markdown-newline))))

(defun my/markdown-continuation ()
  "Continue a paragraph without adding another list marker."
  (interactive)
  (cond
   ((bound-and-true-p markdown-ts-code-block-in-context-mode)
    (markdown-ts--code-block-newline))
   ((bound-and-true-p markdown-ts-in-table-mode)
    (markdown-ts-table-previous-row))
   (t (markdown-ts-newline))))

(defun my/markdown-tab ()
  "Navigate tables, indent code or list items, or fold a heading."
  (interactive)
  (cond
   ((bound-and-true-p markdown-ts-code-block-in-context-mode)
    (indent-for-tab-command))
   ((bound-and-true-p markdown-ts-in-table-mode)
    (markdown-ts-table-next-cell))
   ((or (my/markdown-empty-item-p) (markdown-ts--list-item-at-point))
    (my/markdown-complete-item #'my/markdown-shift-item t))
   ((markdown-ts--heading-at-point) (markdown-ts-outline-cycle))
   (t (indent-for-tab-command))))

(defun my/markdown-backtab ()
  "Navigate backward in tables or outdent a list item."
  (interactive)
  (cond
   ((bound-and-true-p markdown-ts-code-block-in-context-mode)
    (indent-for-tab-command))
   ((bound-and-true-p markdown-ts-in-table-mode)
    (markdown-ts-table-previous-cell))
   ((or (my/markdown-empty-item-p) (markdown-ts--list-item-at-point))
    (my/markdown-complete-item #'my/markdown-shift-item nil))
   ((markdown-ts--heading-at-point) (markdown-ts-outline-cycle))))

(defun my/markdown-empty-item-p ()
  "Return non-nil when the current line contains only a list or task marker."
  (save-excursion
    (beginning-of-line)
    (looking-at-p
     (concat "[ \t]*\\(?:>[ \t]*\\)*\\(?:[-+*]\\|[0-9]+[.)]\\)[ \t]+"
             "\\(?:\\[[ xX]\\][ \t]*\\)?$"))))

(defun my/markdown-complete-item (function &rest args)
  "Call FUNCTION with ARGS, making an empty item parseable temporarily."
  ;; The grammar reports empty markers as ERROR nodes.  Give it temporary
  ;; content so Tab works immediately after Enter, before any text is typed.
  (if (not (my/markdown-empty-item-p))
      (apply function args)
    (let ((placeholder (copy-marker (line-end-position) t)))
      (atomic-change-group
        (unwind-protect
            (progn
              (save-excursion
                (goto-char placeholder)
                (insert "x")
                (set-marker placeholder (1- (point))))
              (apply function args))
          (goto-char placeholder)
          (delete-region placeholder (1+ placeholder))
          (set-marker placeholder nil))))))

(defun my/markdown-renumber-list (&optional start)
  "Renumber sibling items from the first number or prefix argument START."
  (interactive "*P")
  (when-let* ((item (markdown-ts--list-item-at-point))
              ((markdown-ts--list-ordered-item-p item))
              (list-node (treesit-node-parent item))
              ((equal (treesit-node-type list-node) "list")))
    ;; Collect positions before preview hooks can reparse the list.  Replace
    ;; only digits, working backwards so changes in width don't shift offsets.
    (let ((number (and start (prefix-numeric-value start))) edits)
      (save-excursion
        (dolist (child (treesit-node-children list-node t))
          (when (equal (treesit-node-type child) "list_item")
            (goto-char (treesit-node-start (treesit-node-child child 0)))
            (when (looking-at "[ \t]*\\([0-9]+\\)[.)]")
              (let ((old (string-to-number (match-string-no-properties 1))))
                (unless number (setq number old))
                (unless (= number old)
                  (push (list (match-beginning 1) (match-end 1) (number-to-string number))
                        edits))
                (setq number (1+ number))))))
        (when edits
          (atomic-change-group
            (combine-change-calls (treesit-node-start list-node) (treesit-node-end list-node)
              (pcase-dolist (`(,beg ,end ,digits) edits)
                (goto-char beg)
                (delete-region beg end)
                (insert digits)))))))))

(defun my/markdown-shift-item (indent)
  "Change list nesting, including child lines and the final line.
If INDENT is non-nil, nest under the previous item.  Otherwise unnest."
  ;; Emacs 31's native demotion rejects ordered lists, even though the
  ;; installed grammar parses them, and its region omits an unterminated EOF.
  (when-let* ((item (markdown-ts--list-item-at-point))
              (parent (treesit-node-parent (treesit-node-parent item))))
    (let* ((previous (treesit-node-prev-sibling item))
           (ordered (markdown-ts--list-ordered-item-p item))
           (number (when ordered
                     (if indent 1
                       (1+ (string-to-number
                            (treesit-node-text (treesit-node-child parent 0) t))))))
           (beg (save-excursion
                  (goto-char (treesit-node-start item))
                  (line-beginning-position)))
           (end (save-excursion
                  (goto-char (treesit-node-end item))
                  (skip-chars-backward " \t\n")
                  (min (point-max) (1+ (line-end-position)))))
           (column (my/markdown-marker-column item))
           (target
            (if indent
                (when (and previous (equal (treesit-node-type previous) "list_item"))
                  (save-excursion
                    (goto-char (treesit-node-end (treesit-node-child previous 0)))
                    (current-column)))
              (when (equal (treesit-node-type parent) "list_item")
                (my/markdown-marker-column parent)))))
      (when target
        (save-excursion
          (goto-char beg)
          (let ((end-marker (copy-marker end))
                (delta (- target column)))
            (unwind-protect
                (while (< (point) end-marker)
                  ;; Nest inside quote prefixes, not before the quotes.
                  (while (looking-at "[ \t]*>[ \t]?")
                    (goto-char (match-end 0)))
                  (if (> delta 0)
                      (insert (make-string delta ?\s))
                    (delete-region (point)
                                   (progn
                                     (skip-chars-forward " " (+ (point) (- delta)))
                                     (point))))
                  (forward-line 1))
              (set-marker end-marker nil)))
          ;; CommonMark only lets "1." start a nested ordered list without
          ;; a blank line.  Renumber after moving so it remains a real list.
          (when ordered
            (goto-char beg)
            (re-search-forward "\\([0-9]+\\)[.)][ \t]" (line-end-position) t)
            (replace-match (number-to-string number) t t nil 1)
            (my/markdown-renumber-list)))))))

(defun my/markdown-marker-column (item)
  "Return the column of ITEM's marker, excluding leading whitespace."
  (save-excursion
    (goto-char (treesit-node-end (treesit-node-child item 0)))
    (skip-chars-backward " \t")
    (skip-chars-backward "-+*0-9.)")
    (current-column)))

(defun my/markdown-quoted-item (function)
  "Find the current quoted item before calling FUNCTION as a fallback."
  ;; The native lookup can select the preceding item through the quote's
  ;; block_continuation node.  Start after the quote prefixes instead.
  (or (save-excursion
        (beginning-of-line)
        (when (looking-at "[ \t]*>")
          (skip-chars-forward "> \t")
          (treesit-parent-until (treesit-node-at (point) 'markdown)
                                "\\`list_item\\'")))
      (funcall function)))

(defun my/markdown-heading-decoration (function beg end string face)
  "Keep heading markers at body size when FUNCTION decorates BEG to END.
Leave all non-heading decorations and their STRING and FACE unchanged."
  (if (and (symbolp face)
           (string-match-p "\\`markdown-ts-heading-[1-6]\\'" (symbol-name face)))
      (let ((height (round (* (face-attribute 'default :height nil t)
                              (if (bound-and-true-p text-scale-mode)
                                  (expt text-scale-mode-step text-scale-mode-amount)
                                1)))))
        (funcall function beg end
                 (propertize string 'face
                             `(:inherit (shadow default)
                               :family ,(face-attribute 'default :family nil t)
                               :height ,height :weight normal :slant normal))
                 nil))
    (funcall function beg end string face)))

(add-hook 'markdown-ts-mode-hook #'my/markdown-setup 90)
(advice-add 'markdown-ts--code-block-language-mode :around #'my/markdown-block-mode)
(advice-add 'markdown-ts--fontify-non-ts-code-block :around #'my/markdown-fontify-tagged-block)
(advice-add 'markdown-ts--fontify-code-block :after #'my/markdown-fontify-draft)
(advice-add 'markdown-ts--make-link-button :around #'my/markdown-link-button)
(advice-add 'markdown-ts--list-item-at-point :around #'my/markdown-quoted-item)
(advice-add 'markdown-ts--table-abutting-pos :around #'my/markdown-table-position)
(advice-add 'markdown-ts-table-insert-column :around #'my/markdown-table-insert-column)
(advice-add 'markdown-ts-table-delete-column :around #'my/markdown-table-delete-column)
(advice-add 'markdown-ts-table-insert-row :around #'my/markdown-table-insert-row)

(with-eval-after-load 'markdown-ts-appear-diagram
  (advice-add 'markdown-ts-appear-diagram--display :after #'my/markdown-limit-diagram-height))

(with-eval-after-load 'markdown-ts-appear
  (add-hook 'markdown-ts-appear-mode-hook #'my/markdown-preview-evil)
  (advice-add 'markdown-ts-appear--decorate :around #'my/markdown-heading-decoration))

(provide 'my-markdown)
;;; my-markdown.el ends here
