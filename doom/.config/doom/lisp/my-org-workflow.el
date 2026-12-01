;;; my-org-workflow.el --- Capture and agenda behavior -*- lexical-binding: t; -*-
;; Maintained directly. Settings and startup wiring live in config.org.
(require 'cl-lib)
(require 'seq)
(require 'subr-x)

(defun my/org-file (name)
  "Return the absolute path of NAME under `org-directory'."
  (expand-file-name name org-directory))

(defun my/org-profile-files (profile)
  "Return the task and calendar files for PROFILE, work or personal."
  (unless (member profile '("work" "personal"))
    (user-error "Choose Work or Personal"))
  (append (list (my/org-file (concat profile ".org"))
                (my/org-file (concat "calendar-" profile ".org")))
          (when (and (equal profile "work") (file-readable-p (my/org-file "calendar-wise.org")))
            (list (my/org-file "calendar-wise.org")))))

(defun my/org-event-duration-minutes (duration)
  "Convert DURATION to a positive whole number of elapsed minutes."
  (require 'org-duration)
  ;; Org's own duration syntax uses `min' for minutes and `m' for months.
  ;; In this capture prompt, `m' is the familiar minutes shorthand instead.
  (let* ((input (downcase (string-trim duration)))
         (input (replace-regexp-in-string "\\(?:hours?\\|hrs?\\)\\b" "h" input))
         (input (replace-regexp-in-string "\\(?:minutes?\\|mins?\\|m\\)\\b" "min" input))
         (input (replace-regexp-in-string "[ \t]+and[ \t]+" " " input))
         ;; A bare number after hours is the minutes part: 1h30 means 1h30min.
         (input (if (string-match-p "\\`[0-9]+[ \t]*h[ \t]*[0-9]+\\'" input)
                    (concat input "min") input))
         (minutes (condition-case nil
                     (org-duration-to-minutes input t)
                   (error nil))))
    (unless (and (numberp minutes) (> minutes 0) (= minutes (floor minutes)))
      (user-error "Enter a positive duration: 30 minutes, 1 hour or 1h30; bare numbers mean minutes"))
    (truncate minutes)))

(defun my/org-event-duration-preview (start input)
  "Show the calculated end for INPUT, or a hint while the duration is incomplete."
  (let ((default (string-empty-p (string-trim input))))
    (condition-case nil
        (let* ((minutes (my/org-event-duration-minutes (if default "1h" input)))
               (end (time-add start (seconds-to-time (* minutes 60)))))
          (propertize (concat "  => Ends " (format-time-string "%Y-%m-%d %a %H:%M" end)
                              (when default " (default: 1h)"))
                      'face 'shadow))
      (user-error
       (propertize "  => Try 30 minutes, 1 hour or 1h30; numbers mean minutes"
                   'face 'warning)))))

(defun my/org-read-event-duration (start)
  "Read an elapsed duration, updating its end-time preview after each command."
  (let (preview-buffer preview-overlay update-preview)
    (unwind-protect
        (let ((input
               (minibuffer-with-setup-hook
                   (lambda ()
                     (setq preview-buffer (current-buffer)
                           preview-overlay (make-overlay (point-max) (point-max) nil t t)
                           update-preview
                           (lambda ()
                             (move-overlay preview-overlay (point-max) (point-max))
                             (overlay-put preview-overlay 'after-string
                                          (my/org-event-duration-preview
                                           start (minibuffer-contents-no-properties)))))
                     (add-hook 'post-command-hook update-preview nil t)
                     (funcall update-preview))
                 (read-string "Duration (minutes or hours; RET: 1h): " nil nil "1h"))))
          (if (string-empty-p (string-trim input)) "1h" input))
      ;; Keep neither the display nor its hook after RET, C-g, or a failed read.
      (when (buffer-live-p preview-buffer)
        (with-current-buffer preview-buffer
          (remove-hook 'post-command-hook update-preview t)))
      (when (overlayp preview-overlay) (delete-overlay preview-overlay)))))

(defvar org-capture-link-is-already-stored)
(defvar org-store-link-plist)

(defun my/org-capture-timed-range (start &optional end-time)
  "Return the timed range beginning at START.
END-TIME is an \"HH:MM\" string for the same day.  Without it, ask for a duration."
  (let (end)
    (if end-time
        (progn
          (unless (string-match "\\`\\([0-9]+\\):\\([0-9]+\\)\\'" end-time)
            (user-error "Enter the end time as HH:MM"))
          (let ((day (decode-time start)))
            (setq end (encode-time 0 (string-to-number (match-string 2 end-time))
                                   (string-to-number (match-string 1 end-time))
                                   (nth 3 day) (nth 4 day) (nth 5 day))))
          (unless (time-less-p start end)
            (user-error "The end time must be after the start time")))
      (let (minutes)
        (while (null minutes)
          (let ((duration (my/org-read-event-duration start)))
            (condition-case problem
                (setq minutes (my/org-event-duration-minutes duration))
              (user-error (message "%s" (error-message-string problem))))))
        (setq end (time-add start (seconds-to-time (* minutes 60))))))
    (concat (format-time-string "<%Y-%m-%d %a %H:%M>" start)
            "--"
            (format-time-string "<%Y-%m-%d %a %H:%M>" end))))

(defun my/org-capture-all-day-range (start)
  "Prompt for the inclusive end date after START; default it to START."
  (let* ((end (org-read-date nil t nil "End date (RET: same day): " start))
         (start-date (format-time-string "%Y-%m-%d" start))
         (end-date (format-time-string "%Y-%m-%d" end)))
    (when (string< end-date start-date)
      (user-error "End date cannot be before the start date"))
    (if (equal start-date end-date)
        (format-time-string "<%Y-%m-%d %a>" start)
      (concat (format-time-string "<%Y-%m-%d %a>" start)
              "--" (format-time-string "<%Y-%m-%d %a>" end)))))

(defun my/org-capture-event-range ()
  "Prompt once; a time makes a timed event, a bare date makes an all-day one."
  ;; `org-read-date' sets these two; bind them here so the answer stays local.
  (defvar org-time-was-given)
  (defvar org-end-time-was-given)
  (let* (org-time-was-given
         org-end-time-was-given
         (start (org-read-date t t nil "Event (add a time for a timed event): "))
         (timed org-time-was-given)
         (end-time org-end-time-was-given))
    (if timed
        (my/org-capture-timed-range start end-time)
      (my/org-capture-all-day-range start))))

(defun my/org-capture-link ()
  "Return an Org link to the page being captured, or \"\" outside org-protocol.
Org-protocol binds `org-capture-link-is-already-stored' around the capture."
  (let ((link (and org-capture-link-is-already-stored
                   (plist-get org-store-link-plist :link))))
    (if (string-empty-p (or link ""))
        ""
      (let ((description (plist-get org-store-link-plist :description)))
        (org-link-make-string
         link (if (string-empty-p (string-trim (or description ""))) link description))))))

(defconst my/org-capture-menu-columns '("Work" "Personal")
  "Column headers of the capture menu.")

(defconst my/org-capture-menu-rows
  '(("Task" ("t" . "Task") ("T" . "Task"))
    ("Event" ("e" . "Event") ("E" . "Event"))
    ("Note" ("n" . "Note") ("N" . "Note"))
    nil
    ("Collect" ("r" . "Reading") ("i" . "Recommendation")))
  "Rows of the capture menu: label, left key and name, right key and name.
A nil row is a blank line.")

(defun my/org-capture-menu--keys ()
  "Return every template key shown in the capture menu."
  (cl-loop for row in my/org-capture-menu-rows
           append (mapcar #'car (cdr row))))

(defun my/org-capture-menu--draw ()
  "Insert the capture menu at point."
  (let* ((rows (delq nil my/org-capture-menu-rows))
         (left (+ 2 (apply #'max (mapcar (lambda (row) (length (car row))) rows)) 4))
         (right (+ left 4 (apply #'max (mapcar (lambda (row) (+ 4 (length (cdr (nth 1 row))))) rows))))
         (to (lambda (column)
               (insert (propertize " " 'display `(space :align-to ,column)))))
         (entry (lambda (item)
                  (insert (propertize "[" 'face 'shadow)
                          (propertize (car item) 'face 'help-key-binding)
                          (propertize "]" 'face 'shadow)
                          " " (cdr item)))))
    (insert (propertize "Capture" 'face 'bold) "\n"
            (propertize "=======" 'face 'shadow) "\n\n")
    (funcall to left)
    (insert (propertize (nth 0 my/org-capture-menu-columns) 'face 'bold))
    (funcall to right)
    (insert (propertize (nth 1 my/org-capture-menu-columns) 'face 'bold) "\n")
    (dolist (row my/org-capture-menu-rows)
      (when row
        (funcall to 2)
        (insert (propertize (car row) 'face 'shadow))
        (funcall to left)
        (funcall entry (nth 1 row))
        (funcall to right)
        (funcall entry (nth 2 row)))
      (insert "\n"))))

(defun my/org-capture-menu--available-p ()
  "Return non-nil when every key of the capture menu has a template."
  (let ((keys (mapcar #'car org-capture-templates)))
    (cl-every (lambda (key) (member key keys)) (my/org-capture-menu--keys))))

(defun my/org-capture-select-grid ()
  "Show the capture menu in `*Org Select*' and return the chosen template."
  (let ((buffer (get-buffer-create "*Org Select*"))
        (keys (my/org-capture-menu--keys))
        (prompt "Template key: ")
        entry)
    (save-window-excursion
      (unwind-protect
          (progn
            (with-current-buffer buffer
              (let ((inhibit-read-only t))
                (erase-buffer)
                (my/org-capture-menu--draw)
                (goto-char (point-min)))
              (setq buffer-read-only t
                    cursor-type nil))
            (org-switch-to-buffer-other-window buffer)
            (fit-window-to-buffer)
            (while (not entry)
              ;; C-g aborts like q, so a capture frame closes instead of staying.
              (let* ((char (condition-case nil (read-char-exclusive prompt) (quit ?q)))
                     (key (and (characterp char) (char-to-string char))))
                (cond
                 ((or (equal key "q") (eq char ?\e)) (user-error "Abort"))
                 ((and key (member key keys))
                  (setq entry (assoc key org-capture-templates)))
                 (t (setq prompt (format "%s is not a template key.  Template key: "
                                         (if key key (key-description (vector char))))))))))
        (when (buffer-live-p buffer) (kill-buffer buffer))))
    entry))

(defun my/org-protocol-capture-frame (url)
  "Capture the browser's org-protocol URL in Doom's small capture frame.
OrgProtocol.app calls this, so a capture from Chrome looks like the global
capture shortcut: its own centred frame, closed when the capture ends."
  (require 'org-protocol)
  (let ((+org-capture-fn
         (lambda () (org-protocol-check-filename-for-protocol url (list url) nil))))
    (+org-capture/open-frame)))

(defun my/org-capture-select-template-a (fn &optional keys)
  "Use the grid menu when no KEYS are given and our templates are installed."
  (if (or keys (not (my/org-capture-menu--available-p)))
      (funcall fn keys)
    (my/org-capture-select-grid)))

(defun my/org-today-groups ()
  "Group the daily agenda without discarding unmatched entries."
  '((:name "Events" :todo nil :order 0)
    (:name "Overdue deadlines" :deadline past :order 1)
    (:name "Earlier plans" :scheduled past :order 2)
    (:name "Work" :category "Work" :order 3)
    (:name "Personal" :category "Personal" :order 4)))

(defun my/org-task-groups ()
  "Group all open tasks by profile and state."
  '((:name "Work: Doing" :and (:category "Work" :todo "DOING") :order 0)
    (:name "Work: To do" :and (:category "Work" :todo "TODO") :order 1)
    (:name "Work: Waiting" :and (:category "Work" :todo "WAIT") :order 2)
    (:name "Personal: Doing" :and (:category "Personal" :todo "DOING") :order 3)
    (:name "Personal: To do" :and (:category "Personal" :todo "TODO") :order 4)
    (:name "Personal: Waiting" :and (:category "Personal" :todo "WAIT") :order 5)))

(declare-function nerd-icons-faicon "nerd-icons" (icon-name &rest args))
(declare-function nerd-icons-faicon-family "nerd-icons" ())
(defvar org-super-agenda-groups nil)
(defvar-local my/org-agenda-style--face-cookies nil
  "Buffer-local face adjustments owned by the agenda style.")
;; Org preserves face-remapping-alist across mode resets during navigation.
;; Our cleanup record must survive those resets for the same length of time.
(put 'my/org-agenda-style--face-cookies 'permanent-local t)
(defvar-local my/org-agenda-style--zoom-cookie nil
  "The user's text-scale adjustment, retained across Org agenda mode resets.")
(put 'my/org-agenda-style--zoom-cookie 'permanent-local t)

(defun my/org-agenda-style-zoom-cookie ()
  "Keep Org's preserved zoom removable after mode resets and remap copies."
  (when (derived-mode-p 'org-agenda-mode)
    (if (bound-and-true-p text-scale-mode)
        (when-let* ((saved (or text-scale-mode-remapping my/org-agenda-style--zoom-cookie)))
          ;; Newer Emacs stores a list of cookies, including the header line;
          ;; older versions store just one. Retain the representation in use.
          (let* ((multiple (consp (car saved)))
                 (cookies (if multiple saved (list saved)))
                 (live (delq nil (mapcar
                                 (lambda (cookie)
                                   (when-let* ((entry (assq (car cookie) face-remapping-alist))
                                               (spec (car (member (cdr cookie) (cdr entry)))))
                                     (cons (car cookie) spec)))
                                 cookies))))
            (setq-local text-scale-mode-remapping (if multiple live (car live)))
            (setq my/org-agenda-style--zoom-cookie text-scale-mode-remapping)))
      (setq my/org-agenda-style--zoom-cookie nil))))

(defvar my/org-agenda-compact nil
  "Non-nil while building the icon-backed, compact Today view.")
(defvar my/org-agenda-center-today t
  "Center Today on wide windows; other agenda views retain their full width.")
(defvar-local my/org-agenda-focus--owns-centering nil)
(declare-function olivetti-mode "olivetti" (&optional arg))
(declare-function olivetti-set-buffer-windows "olivetti" ())
(defvar olivetti-body-width)
(defvar olivetti-mode-on-hook)

(defun my/org-agenda-focused-p ()
  "Identify the standalone Today view, not the Today block inside Review."
  (and (derived-mode-p 'org-agenda-mode)
       (save-restriction
         (widen)
         (text-property-any (point-min) (point-max) 'my/org-focused-today t))))

(defun my/org-agenda-stop-centering ()
  "Clean up only the centering that the Today layout enabled."
  (when my/org-agenda-focus--owns-centering
    (when (bound-and-true-p olivetti-mode) (olivetti-mode -1))
    (setq my/org-agenda-focus--owns-centering nil)))

(defvar my/org-agenda-today-width 140
  "Columns of the centred Today view. About 30 go to icon, date note and state.")

(defun my/org-agenda-style-centering ()
  "Give Today a `my/org-agenda-today-width' body without wrapping or changing files."
  (if (and my/org-agenda-center-today (my/org-agenda-focused-p)
           (display-graphic-p) (require 'olivetti nil t))
      (progn
        (setq-local olivetti-body-width my/org-agenda-today-width)
        (unless (bound-and-true-p olivetti-mode)
          (let ((olivetti-mode-on-hook nil)) (olivetti-mode 1))
          (setq my/org-agenda-focus--owns-centering t)
          ;; Org resets its major mode on navigation; remove Olivetti's remap
          ;; before that reset so copied face cookies cannot accumulate.
          (add-hook 'change-major-mode-hook #'my/org-agenda-stop-centering nil t))
        (olivetti-set-buffer-windows))
    (my/org-agenda-stop-centering)
    (dolist (window (get-buffer-window-list (current-buffer) nil t))
      (set-window-margins window left-margin-width right-margin-width))))

(defun my/org-agenda-toggle-centering ()
  "Toggle automatic Today centering, without saving or changing tasks."
  (interactive)
  (setq my/org-agenda-center-today (not my/org-agenda-center-today))
  (when (derived-mode-p 'org-agenda-mode) (my/org-agenda-style-buffer))
  (message "Today centering %s" (if my/org-agenda-center-today "on" "off")))

(defun my/org-agenda-column-gap (column)
  "Return display-only spacing to COLUMN, measured in normal font cells."
  ;; Absolute tab stops account for icon fonts and Org Modern's wider badges.
  ;; Keep a real space so Org's state matching and editing still work normally.
  (propertize " " 'display `(space :align-to ,column)
              'my/org-agenda-column column))

(defvar my/org-agenda-state-column 46
  "Full-width agenda column of TODO states; titles start ten columns later.
32 when category icons draw, 46 when the category is printed as text.")

(defun my/org-agenda-heading-gap ()
  "Place task states and event titles in their own fixed agenda columns."
  (if (derived-mode-p 'org-agenda-mode)
      "" ; current-time / grid rows already start at the details column
    (my/org-agenda-column-gap
     (if (and (derived-mode-p 'org-mode) (org-get-todo-state))
          (if my/org-agenda-compact 22 my/org-agenda-state-column)
        (if my/org-agenda-compact 32 (+ 10 my/org-agenda-state-column))))))

(defun my/org-agenda-today-prefix-format ()
  "Keep explicit labels without GUI icons; compact only the focused view."
  (if my/org-agenda-compact
      ;; Share one field for times and date warnings instead of reserving an
      ;; empty warning column on every event. Org retains both when needed.
      '((agenda . " %i%(my/org-agenda-column-gap 4)%? t%s%(my/org-agenda-heading-gap)"))
    org-agenda-prefix-format))

(defun my/org-agenda-format-focused-item (original &rest args)
  "Keep compact columns when Org updates a Today row from its source buffer."
  (if (or my/org-agenda-compact
          (and (buffer-live-p org-agenda-buffer)
               (with-current-buffer org-agenda-buffer
                 (and (my/org-agenda-focused-p) (my/org-agenda-category-icons)))))
      (let ((my/org-agenda-compact t)
            (org-agenda-todo-keyword-format (concat "%s" (my/org-agenda-column-gap 31))))
        (apply original args))
    (apply original args)))

(defun my/org-agenda-category-icons ()
  "Return Work/Personal icons only when their font can actually render."
  (when (and (display-graphic-p) (require 'nerd-icons nil t)
             (find-font (font-spec :family (nerd-icons-faicon-family))))
    `(("\\`Work\\'" (,(nerd-icons-faicon "nf-fa-briefcase" :height 1.0 :v-adjust -0.05
                                       :face 'font-lock-keyword-face)))
      ("\\`Personal\\'" (,(nerd-icons-faicon "nf-fa-user" :height 1.0 :v-adjust -0.05
                                           :face 'font-lock-string-face))))))

(defun my/org-agenda-format-date (date)
  "Display the full day and civil date for daily and weekly agenda views."
  (format "%s, %d %s %d"
          (calendar-day-name date) (nth 1 date)
          (calendar-month-name (car date)) (nth 2 date)))

(defface my/org-agenda-now-rule
  '((t (:inherit org-agenda-current-time :strike-through t)))
  "Horizontal rule around the agenda's readable current time."
  :group 'org-agenda)

(defun my/org-agenda-now-string ()
  "Return a current-time label whose rule follows the visible window edge."
  (concat "now " (propertize "─" 'display '(space :align-to (- right 1)))))

(defun my/org-agenda-style-now-rule ()
  "Draw the current-time rule through blank columns, leaving its text clear."
  (save-excursion
    (save-match-data
      (with-silent-modifications
        (goto-char (point-min))
        (while (< (point) (point-max))
          (let* ((beg (point)) (end (line-end-position))
                 (heading (text-property-any beg end 'org-heading t)))
            (when (and heading (not (org-get-at-bol 'org-hd-marker))
                       (equal (buffer-substring-no-properties heading end) "now ─")
                       (re-search-forward "[0-9][0-9]:[0-9][0-9]" heading t))
              ;; Set, rather than append, our face: repeated styling stays stable.
              (put-text-property beg (match-beginning 0) 'face 'my/org-agenda-now-rule)
              (put-text-property (match-end 0) heading 'face 'my/org-agenda-now-rule)
              (put-text-property (+ heading 4) end 'face 'my/org-agenda-now-rule))
            (goto-char beg)
            (forward-line 1)))))))

(defun my/org-agenda-shorten-title (window from to room)
  "Hide the end of the title between FROM and TO behind an ellipsis in WINDOW.
ROOM is the pixel width the row may use before its tags. Display only: an
overlay hides the text, so the row's text and source actions stay intact."
  (let* ((bol (line-beginning-position))
         (ellipsis (string-pixel-width "…"))
         (low from) (high to))
    ;; Binary search for the longest title prefix that still fits.
    (while (< low high)
      (let ((mid (/ (+ low high 1) 2)))
        (if (<= (+ (car (window-text-pixel-size window bol mid)) ellipsis) room)
            (setq low mid)
          (setq high (1- mid)))))
    (let ((overlay (make-overlay (max from low) to)))
      (overlay-put overlay 'display "…")
      (overlay-put overlay 'my/org-agenda-ellipsis t))))

(defun my/org-agenda-align-tags ()
  "Right-align each row's tags to the window's text edge, measured in pixels.
Org pads tags by counting characters, which overflows once margins and Org
Modern's wider tag chips are involved; a display space never does. A title too
long for its row is shortened with an ellipsis, so the tags stay whole."
  (let ((window (car (get-buffer-window-list (current-buffer) nil t))))
    (remove-overlays (point-min) (point-max) 'my/org-agenda-ellipsis t)
    (save-excursion
      (save-match-data
        (with-silent-modifications
          (goto-char (point-min))
          (while (re-search-forward
                  "\\([ \t]+\\)\\(:\\(?:[[:alnum:]_@#%]+:\\)+\\)[ \t]*$" nil t)
            (let* ((gap-start (match-beginning 1))
                   (width (+ (string-pixel-width (match-string 2)) (frame-char-width)))
                   (title (text-property-any (line-beginning-position) gap-start
                                             'org-heading t)))
              (put-text-property gap-start (match-end 1)
                                 'display `(space :align-to (- right (,width))))
              (when (and window title)
                (let ((room (- (window-body-width window t) width (frame-char-width))))
                  (when (> (car (window-text-pixel-size
                                 window (line-beginning-position) gap-start))
                           room)
                    (my/org-agenda-shorten-title window (1+ title) gap-start room))))
              (goto-char (line-end-position)))))))))

(defun my/org-agenda-realign-h (window)
  "Re-place tags and ellipses after WINDOW, showing an agenda, changes size."
  (with-current-buffer (window-buffer window)
    (when (derived-mode-p 'org-agenda-mode)
      (my/org-agenda-align-tags))))

(defun my/org-agenda-style-buffer ()
  "Style the agenda without rewriting rows, source markers, or keymaps."
  (when (derived-mode-p 'org-agenda-mode)
    (require 'face-remap)
    (add-hook 'text-scale-mode-hook #'my/org-agenda-style-zoom-cookie nil t)
    (my/org-agenda-style-zoom-cookie)
    ;; Solaire gives special buffers their own background; under Today's wide
    ;; centering margins that showed as patches of two shades.
    (when (bound-and-true-p solaire-mode) (solaire-mode -1))
    (add-hook 'window-size-change-functions #'my/org-agenda-realign-h nil t)
    (setq-local line-spacing 0.10
                left-margin-width 2
                right-margin-width 2
                display-line-numbers nil
                show-trailing-whitespace nil)
    ;; Org Modern copies the remap tree, invalidating identity-based cookies.
    ;; Remove every equal copy of our own specs, leaving other remaps intact.
    (dolist (cookie my/org-agenda-style--face-cookies)
      (when-let* ((entry (assq (car cookie) face-remapping-alist)))
        (setcdr entry (cl-remove (cdr cookie) (cdr entry) :test #'equal))))
    (setq my/org-agenda-style--face-cookies
          (mapcar (lambda (spec) (apply #'face-remap-add-relative spec))
                   '((org-agenda-structure :inherit default :height 1.0 :weight semibold :box nil)
                     (org-agenda-date :inherit default :height 1.0 :weight normal :slant normal)
                     (org-agenda-date-today :inherit default :height 1.0 :weight normal :slant normal)
                     (org-agenda-date-weekend :inherit default :height 1.0 :weight normal :slant normal)
                     (org-super-agenda-header :inherit default :height 1.0
                                             :weight semibold :box nil :overline nil)
                     ;; Overdue plans and coming deadlines are live work, so
                     ;; they keep the normal ink instead of a disabled grey.
                     (org-scheduled-previously :inherit default)
                     (org-upcoming-deadline :inherit default))))
    (my/org-agenda-style-centering)
    (my/org-agenda-style-now-rule)
    (my/org-agenda-align-tags)))

(defun my/org-configure-agenda-style ()
  "Configure a quiet agenda layout while preserving states and warning text."
  (setq org-agenda-category-icon-alist (my/org-agenda-category-icons)
        my/org-agenda-state-column (if org-agenda-category-icon-alist 32 46)
        ;; The icon already says Work or Personal; print the word only when a
        ;; text terminal cannot draw it.
        org-agenda-prefix-format
        (if org-agenda-category-icon-alist
            '((agenda . " %i%(my/org-agenda-column-gap 4)%-11t%(my/org-agenda-column-gap 16)%s%(my/org-agenda-heading-gap)")
              (todo . " %i%(my/org-agenda-heading-gap)")
              (tags . " %i%(my/org-agenda-heading-gap)")
              (search . " %i%(my/org-agenda-heading-gap)"))
          '((agenda . " %i%(my/org-agenda-column-gap 4)%c%(my/org-agenda-column-gap 14)%-11t%(my/org-agenda-column-gap 27)%s%(my/org-agenda-heading-gap)")
            (todo . " %i%(my/org-agenda-column-gap 4)%c%(my/org-agenda-heading-gap)")
            (tags . " %i%(my/org-agenda-column-gap 4)%c%(my/org-agenda-heading-gap)")
            (search . " %i%(my/org-agenda-column-gap 4)%c%(my/org-agenda-heading-gap)")))
        ;; Org adds one normal space after this field, putting titles ten
        ;; columns after the state.
        org-agenda-todo-keyword-format
        (concat "%s" (my/org-agenda-column-gap (+ 9 my/org-agenda-state-column)))
        ;; `my/org-agenda-align-tags' places tags; Org only separates them.
        org-agenda-tags-column 0
        ;; A task both scheduled and due shows once, on its scheduled row.
        org-agenda-skip-deadline-prewarning-if-scheduled t
        ;; Subtasks are listed anyway; a dimmed parent read as an odd colour.
        org-agenda-dim-blocked-tasks nil
        org-agenda-timerange-leaders '("" "Day %d of %d: ")
        org-agenda-deadline-leaders '("Due: " "Due in %d d: " "Due %d d. ago: ")
        ;; The ordinary day/week view should be as readable as Today.
        org-super-agenda-groups (my/org-today-groups)
        org-agenda-format-date #'my/org-agenda-format-date
        org-agenda-block-separator ""
        org-agenda-time-leading-zero t
        org-agenda-timegrid-use-ampm nil
        ;; Keep the live current-time row, but drop the unused hourly grid lines.
        org-agenda-time-grid '((daily today require-timed) () "" "")
        org-agenda-current-time-string (my/org-agenda-now-string))
  (add-hook 'org-agenda-mode-hook #'my/org-agenda-style-buffer)
  (add-hook 'org-agenda-finalize-hook #'my/org-agenda-style-buffer t)
  (advice-add #'org-agenda-format-item :around #'my/org-agenda-format-focused-item)
  (advice-add #'org-agenda-highlight-todo :around #'my/org-agenda-format-focused-item)
  (advice-add #'org-agenda-schedule :after #'my/org-review-refresh-after-date-change)
  (advice-add #'org-agenda-deadline :after #'my/org-review-refresh-after-date-change))

(defun my/org-order-agenda-keywords (&rest _)
  "Keep agenda state selectors in workflow order, preserving extra file states."
  (let ((order '("TODO" "DOING" "WAIT" "DONE" "CANCELLED")))
    (setq org-todo-keywords-for-agenda
          (append (seq-filter (lambda (keyword)
                                (member keyword org-todo-keywords-for-agenda))
                              order)
                  (seq-difference org-todo-keywords-for-agenda order)))))

(defun my/org-review-skip-visible-task ()
  "Skip this heading if its actual source already appears above in Review."
  (let ((source (current-buffer)) (position (point)) shown)
    (when (buffer-live-p org-agenda-buffer)
      (with-current-buffer org-agenda-buffer
        (save-restriction
          (widen)
          (save-excursion
            (goto-char (point-min))
            (while (and (not shown) (< (point) (point-max)))
              (when-let* ((marker (org-get-at-bol 'org-hd-marker)))
                (setq shown (and (eq source (marker-buffer marker))
                                 (= position (marker-position marker)))))
              (forward-line 1))))))
    (when shown
      ;; Skip only this heading, not an undated child task below it.
      (save-excursion (outline-next-heading) (point)))))

(defun my/org-review-refresh-after-date-change (&rest _)
  "Move a dated task between Review sections immediately, without saving it."
  (when (and (derived-mode-p 'org-agenda-mode)
             (not org-agenda-bulk-marked-entries)
             (save-restriction
               (widen)
               (text-property-any (point-min) (point-max) 'my/org-review t)))
    (let* ((marker (org-get-at-bol 'org-hd-marker))
           (source (and marker (marker-buffer marker)))
           (position (and marker (marker-position marker))))
      (org-agenda-redo t)
      ;; Org replaces markers on redraw. Follow the same source, not its title.
      (when source
        (goto-char (point-min))
        (catch 'found
          (while (< (point) (point-max))
            (when-let* ((new-marker (org-get-at-bol 'org-hd-marker)))
              (when (and (eq source (marker-buffer new-marker))
                         (= position (marker-position new-marker)))
                (throw 'found t)))
            (forward-line 1)))))))

(defun my/org-review-blocks ()
  "Return Today followed by open tasks not already represented there."
  `((agenda "" ((org-agenda-overriding-header "Today")
                 (org-super-agenda-groups ',(my/org-today-groups))))
    (alltodo "" ((org-agenda-overriding-header
                  ,(propertize "Other open tasks" 'my/org-review t))
                 (org-agenda-skip-function #'my/org-review-skip-visible-task)
                  (org-super-agenda-groups ',(my/org-task-groups))))))

(defun my/org-configure-workflow ()
  "Configure central capture files, task states, and explicit agenda views."
  (let ((work (my/org-file "work.org"))
        (personal (my/org-file "personal.org"))
        (reading (my/org-file "reading.org"))
        (recommendations (my/org-file "recommendations.org")))
    (setq org-agenda-files (append (my/org-profile-files "work")
                                   (my/org-profile-files "personal"))
          org-default-notes-file personal
          org-todo-keywords '((sequence "TODO(t)" "DOING(i)" "WAIT(w)"
                                       "|" "DONE(d)" "CANCELLED(c)"))
          org-todo-keyword-faces '(("DOING" . +org-todo-active)
                                   ("WAIT" . +org-todo-onhold)
                                   ("CANCELLED" . +org-todo-cancel))
          org-use-fast-todo-selection t
          org-log-done 'time
          org-log-into-drawer t
          org-agenda-span 1
          org-agenda-start-day "0d"
          org-agenda-start-on-weekday nil
          org-agenda-window-setup 'current-window
          org-agenda-skip-scheduled-if-done t
          org-agenda-skip-deadline-if-done t
          org-agenda-skip-timestamp-if-done t
          org-agenda-todo-ignore-scheduled nil
          org-agenda-todo-ignore-deadlines nil
          org-agenda-todo-ignore-timestamp nil
          org-deadline-warning-days 7
          org-refile-targets `(((,work ,personal) :maxlevel . 2)
                               ;; Weekly review: Inbox items move into a category.
                               (,recommendations :maxlevel . 2))
          org-refile-use-outline-path 'file
          org-outline-path-complete-in-steps nil
          org-refile-allow-creating-parent-nodes 'confirm
          org-capture-templates
          `(("t" "Work task" entry (file+headline ,work "Inbox")
             "* TODO %?\n%(my/org-capture-link)" :empty-lines 1)
            ("T" "Personal task" entry (file+headline ,personal "Inbox")
             "* TODO %?\n%(my/org-capture-link)" :empty-lines 1)
            ("e" "Work event" entry (file ,(my/org-file "calendar-work.org"))
             "* %?\n:org-gcal:\n%(my/org-capture-event-range)\n:END:\n" :empty-lines 1)
            ("E" "Personal event" entry (file ,(my/org-file "calendar-personal.org"))
             "* %?\n:org-gcal:\n%(my/org-capture-event-range)\n:END:\n" :empty-lines 1)
            ("n" "Work note" entry (file+headline ,work "Notes")
             "* %?\n%U\n\n%i\n%(my/org-capture-link)" :empty-lines 1)
            ("N" "Personal note" entry (file+headline ,personal "Notes")
             "* %?\n%U\n\n%i\n%(my/org-capture-link)" :empty-lines 1)
            ("r" "Reading" item (file+headline ,reading "Inbox")
             "- [ ] %(my/org-capture-link)%?")
            ("i" "Recommendation" entry (file+headline ,recommendations "Inbox")
             "* %^{Who or what}\n%U\n%(my/org-capture-link)%?\n" :empty-lines 1))
          org-agenda-custom-commands
           `(("d" "Today" agenda ""
              ((org-agenda-overriding-header ,(propertize "Today" 'my/org-focused-today t))
               (my/org-agenda-compact (and (my/org-agenda-category-icons) t))
               (org-agenda-prefix-format
                (let ((my/org-agenda-compact (and (my/org-agenda-category-icons) t)))
                  (my/org-agenda-today-prefix-format)))
               (org-agenda-todo-keyword-format
                (concat "%s" (my/org-agenda-column-gap (if (my/org-agenda-category-icons) 31 55))))
               (org-super-agenda-groups ',(my/org-today-groups))))
             ("r" "Review: today and other tasks" ,(my/org-review-blocks))
            ("w" "Work review" ,(my/org-review-blocks)
             ((org-agenda-files ',(my/org-profile-files "work"))))
            ("p" "Personal review" ,(my/org-review-blocks)
             ((org-agenda-files ',(my/org-profile-files "personal"))))))
    (my/org-configure-agenda-style)))

(defun my/org-today ()
  "Open the focused daily agenda."
  (interactive)
  (require 'org-agenda)
  (org-agenda nil "d"))

(defun my/org-review ()
  "Open Today and other open tasks, without repeating today's task rows."
  (interactive)
  (require 'org-agenda)
  (org-agenda nil "r"))


(provide 'my-org-workflow)
;;; my-org-workflow.el ends here
