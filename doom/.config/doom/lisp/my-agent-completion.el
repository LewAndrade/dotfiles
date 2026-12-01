;;; my-agent-completion.el --- Skills and file completion -*- lexical-binding: t; -*-
;; Maintained directly. Advice installation stays in config.org.
(require 'cl-lib)
(require 'seq)
(require 'map)
(require 'subr-x)

(defvar my/agent-shell-skill-history nil
  "Previous selections in the agent skill picker.")

(defface my/agent-shell-skill-name
  '((t :inherit font-lock-function-name-face :weight semi-bold))
  "Skill names in the agent skill picker.")

(defface my/agent-shell-skill-description
  '((t :inherit font-lock-doc-face))
  "Descriptions in the agent skill picker.")

(defun my/agent-shell-skill-candidates (shell)
  "Return searchable (LABEL . ID) skill rows advertised by SHELL."
  (delq nil
        (mapcar
         (lambda (command)
           (let ((description (map-elt command 'description))
                 (id (map-elt command 'name)))
             (when (and (stringp id) (stringp description)
                        (string-prefix-p "[skill] " description))
               (cons (concat id "  "
                             (replace-regexp-in-string
                              "[[:space:]]+" " " (substring description 8)))
                     id))))
         (map-elt (buffer-local-value 'agent-shell--state shell)
                  :available-commands))))

(defun my/agent-shell-skill-columns (rows width candidate)
  "Format CANDIDATE from ROWS as name and description columns of WIDTH."
  (let* ((id (cdr (assoc candidate rows)))
         (description (substring candidate (+ (length id) 2)))
         (available (max 20 (- (window-body-width
                               (or (active-minibuffer-window) (selected-window)))
                              width 6))))
    (list (propertize (concat id (make-string (- width (string-width id)) ?\s))
                      'face 'my/agent-shell-skill-name)
          ""
          (concat (propertize "  │  " 'face 'font-lock-comment-face)
                  (propertize (truncate-string-to-width description available nil nil "…")
                              'face 'my/agent-shell-skill-description)))))

(defun my/agent-shell-read-skill (rows)
  "Choose from ROWS by name or description, previewing the full description."
  (require 'consult)
  (setq rows (sort (copy-sequence rows)
                   (lambda (a b) (string-lessp (cdr a) (cdr b)))))
  (let ((preview (generate-new-buffer " *Agent skill description*"))
        (width (apply #'max (mapcar (lambda (row) (string-width (cdr row))) rows))))
    (unwind-protect
        (save-window-excursion
          (consult--read
           (mapcar #'car rows) :prompt "Insert skill: " :require-match t
           :sort nil
           :category 'agent-skill :history 'my/agent-shell-skill-history
           :annotate (apply-partially #'my/agent-shell-skill-columns rows width)
           :preview-key 'any
           :lookup (lambda (selected &rest _) (cdr (assoc selected rows)))
           :state
           (lambda (action id)
             (when (and (eq action 'preview) id)
               (let ((label (car (rassoc id rows))))
                 (with-current-buffer preview
                   (let ((inhibit-read-only t))
                     (erase-buffer)
                     (insert id "\n\n" (substring label (+ (length id) 2))))
                   (special-mode)
                   (setq-local truncate-lines nil)
                   (visual-line-mode 1))
                 (display-buffer preview
                                 '((display-buffer-in-side-window)
                                   (side . right) (window-width . 0.4))))))))
      (kill-buffer preview))))

(defun my/agent-shell-insert-skill ()
  "Pick an advertised skill and insert its name into the current prompt."
  (interactive)
  (require 'agent-shell)
  (let ((shell (if (derived-mode-p 'agent-shell-viewport-edit-mode)
                    (agent-shell-shell-buffer :no-error t :no-create t)
                 (agent-shell-completion--source-buffer))))
    (unless (and shell
                 (or (derived-mode-p 'agent-shell-viewport-edit-mode)
                     (and (minibufferp) agent-shell-completion--shell-buffer)
                     (and (derived-mode-p 'agent-shell-mode)
                          comint-last-prompt
                          (agent-shell--live-input-prompt-p comint-last-prompt)
                          (>= (point) (cdr comint-last-prompt)))))
      (user-error "Place the cursor in an agent prompt first"))
    (let ((rows (my/agent-shell-skill-candidates shell)))
      (unless rows
        (user-error "This agent has not advertised any skills"))
      (let ((id (my/agent-shell-read-skill rows)))
        ;; Natural language works mid-sentence without treating skills as files.
        (insert "the `" id "` skill ")))))

(defun my/agent-shell-file-completion (orig)
  "Add directory fallback and nested-path quoting to ORIG's file CAPF."
  (when-let* ((result (funcall orig))
              (source (agent-shell-completion--source-buffer)))
    (let* ((start (car result))
           (directory (with-current-buffer source
                        (file-name-as-directory (agent-shell-cwd))))
           (properties (nthcdr 3 result)))
      (when (and (null (nth 2 result))
                 (with-current-buffer source (not (project-current nil))))
        ;; Browse one directory at a time, rather than scanning an arbitrary tree.
        (setcar (nthcdr 2 result)
                (lambda (string predicate action)
                  (let ((default-directory directory))
                    (completion-file-name-table string predicate action)))))
      (setq properties
            (plist-put
             properties :exit-function
             (lambda (candidate status)
               ;; Old agent-shell versions also call their exit function while
               ;; Corfu is still previewing. Only rewrite a committed filename.
               (when (and (eq status 'finished)
                          (not (string-suffix-p "/" candidate)))
                 ;; File tables complete only the basename after a directory
                 ;; boundary. Read the whole path back before quoting it.
                 (when (eq (char-before start) ?@)
                   (let ((path (buffer-substring-no-properties start (point))))
                     (delete-region (1- start) (point))
                     (insert (agent-shell--file-mention path) " ")))))))
      (setcdr (nthcdr 2 result) properties)
      result)))

(defun my/agent-shell-skill-minibuffer-key (_event)
  "Offer the skill picker while composing a queued agent prompt."
  (local-set-key (kbd "C-c i") #'my/agent-shell-insert-skill))

(defun my/agent-shell--opencode-skill-request (orig &rest args)
  "Send OpenCode skill commands through ACP's normal prompt path."
  (let* ((state (plist-get args :state))
         (request (plist-get args :request)))
    (when (and (eq (map-nested-elt state '(:agent-config :identifier)) 'opencode)
               (equal (map-elt request :method) "session/prompt"))
      (let* ((blocks (map-nested-elt request '(:params prompt)))
             (block (seq-find (lambda (item) (equal (map-elt item 'type) "text")) blocks))
             (text (and block (map-elt block 'text))))
        (when (and (stringp text)
                   (string-match "\\`/\\([[:alnum:]_-]+\\)\\(?:[[:space:]]\\|\\'\\)" text))
          (let* ((id (match-string 1 text))
                 (command (seq-find
                           (lambda (item) (equal (map-elt item 'name) id))
                           (map-elt state :available-commands))))
            (when (string-prefix-p "[skill] " (or (map-elt command 'description) ""))
              ;; Preserve the displayed prompt and all non-text attachments.
              (setq request (copy-tree request t))
              (let ((copy (seq-find (lambda (item) (equal (map-elt item 'type) "text"))
                                    (map-nested-elt request '(:params prompt)))))
                (map-put! copy 'text (concat "@skill:" id (substring text (1+ (length id))))))
              (setq args (plist-put args :request request)))))))
    (apply orig args)))

(provide 'my-agent-completion)
;;; my-agent-completion.el ends here
