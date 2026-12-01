;;; org-work-calendar.el --- Org Tasks via macOS Calendar -*- lexical-binding: t; -*-
(require 'org)
(require 'org-id)
(require 'org-element)
(require 'json)
(require 'cl-lib)
(require 'subr-x)
(declare-function my/org-file "config" (name))
(declare-function my/org-background-buffer "org-calendar-config" (file))
(declare-function my/org-background-release "org-calendar-config" (file))

(defvar my/org-work-calendar-id nil "Explicitly selected macOS calendar identifier.")
(defvar my/org-work-calendar-source nil "Source identifier paired with the selected calendar.")
(defvar my/org-work-calendar-startup nil "Enable the timer at startup after live verification.")
(defvar my/org-work-calendar-app (expand-file-name "~/.local/share/org-calendar-bridge/Org Calendar Bridge.app"))
(defvar my/org-work-calendar--busy nil)
(defvar my/org-work-calendar--timer nil)
(defvar my/org-work-calendar--report nil)
(defvar my/org-work-calendar--last-run nil)
(defvar my/org-work-calendar--last-success nil)
(defvar my/org-work-calendar--last-error nil)
(defvar my/org-work-calendar--issues nil "Structured, marker-free review items from the last scan.")
(defvar my/org-work-calendar-change-hook nil)

(defun my/org-work-calendar--repeat-cookie ()
  (when-let* ((timestamp (org-element-property :scheduled (org-element-at-point)))
              (raw (org-element-property :raw-value timestamp)))
    (when (string-match "\\(?:\\.\\+\\|\\+\\+?\\)[0-9]+[hdwmy]\\(?:/[0-9]+[hdwmy]\\)?" raw)
      (match-string 0 raw))))
(defvar my/org-work-calendar--pending-file
  (expand-file-name "~/.local/state/org-work-calendar/pending.json")
  "Private write journal. An interrupted write blocks automatic retries.")

(defun my/org-work-calendar--json (value)
  ;; Native JSON serialization returns UTF-8 bytes, not a multibyte Lisp string.
  ;; Decode before inserting into an Org or temporary buffer: otherwise accented
  ;; titles become raw-byte characters and writing can open an encoding prompt.
  (decode-coding-string (json-serialize value :null-object nil :false-object :json-false) 'utf-8-unix))
(defun my/org-work-calendar--parse (text)
  (json-parse-string text :object-type 'plist :array-type 'list :null-object nil :false-object :json-false))
(defun my/org-work-calendar--raw-value (event)
  "Return managed fields in canonical order. Bodies and attendees are excluded."
  (when event
    (list :title (plist-get event :title) :start (plist-get event :start)
          :end (plist-get event :end) :allDay (plist-get event :allDay))))
(defun my/org-work-calendar--value (event)
  "Canonical managed fields, normalizing EventKit's inclusive all-day end.
Keep raw fields separately for the native bridge's optimistic-write guard."
  (let ((value (my/org-work-calendar--raw-value event)))
    (when (and value (eq (plist-get value :allDay) t))
      ;; EventKit can return 23:59:59 (or a fractional last second), while Org
      ;; and Google use the following midnight as the exclusive day boundary.
      (setq value (plist-put value :start (* 60 (round (/ (plist-get value :start) 60.0)))))
      (setq value (plist-put value :end (* 60 (round (/ (plist-get value :end) 60.0))))))
    value))
(defun my/org-work-calendar--time (timestamp end &optional next-day)
  (truncate (float-time
   (encode-time 0 (or (org-element-property (if end :minute-end :minute-start) timestamp) 0)
                (or (org-element-property (if end :hour-end :hour-start) timestamp) 0)
                (+ (org-element-property (if end :day-end :day-start) timestamp) (if next-day 1 0))
                (org-element-property (if end :month-end :month-start) timestamp)
                (org-element-property (if end :year-end :year-start) timestamp)))))
(defun my/org-work-calendar--local-value ()
  (let* ((timestamp (org-element-property :scheduled (org-element-at-point)))
         (state (org-get-todo-state)))
    (when (and state (not (member state org-done-keywords)) timestamp)
      (let* ((start (my/org-work-calendar--time timestamp nil))
             (all-day (not (org-element-property :hour-start timestamp)))
             (end (my/org-work-calendar--time timestamp t all-day)))
        (when (and (not all-day) (<= end start)) (setq end (+ start 3600)))
        (list :title (substring-no-properties (org-get-heading t t t t))
              :start start :end end :allDay (if all-day t :json-false))))))
(defun my/org-work-calendar--records ()
  (let (records ids)
    (org-with-wide-buffer
     (save-excursion
       (goto-char (point-min))
       (while (re-search-forward "^[ \t]*:OCAL_EVENT:[ \t]+\\(.+\\)$" nil t)
         (let ((event-id (string-trim (match-string-no-properties 1))))
           (unless (equal event-id (org-entry-get nil "OCAL_EVENT"))
             (error "Unreadable sync drawer near line %d: place properties directly after heading/planning, before body text"
                    (line-number-at-pos))))))
     (org-map-entries
      (lambda ()
        (when (or (org-get-todo-state) (org-entry-get nil "OCAL_EVENT"))
          (let ((id (org-entry-get nil "ID")) (base (org-entry-get nil "OCAL_BASE")))
            (when (and id (member id ids)) (error "Duplicate Org ID: %s" id))
            (when id (push id ids))
            (push (list :localID id :marker (point-marker) :value (my/org-work-calendar--local-value)
                        :repeating (org-element-property :repeater-type (org-element-property :scheduled (org-element-at-point)))
                        :id (org-entry-get nil "OCAL_EVENT") :externalID (org-entry-get nil "OCAL_EXTERNAL")
                        :base (and base (my/org-work-calendar--value (my/org-work-calendar--parse base)))) records))))))
    (nreverse records)))
(defun my/org-work-calendar--match (local events)
  (let ((matches
         (seq-filter
          (lambda (event)
            (or (and (plist-get local :id) (equal (plist-get local :id) (plist-get event :id)))
                (and (plist-get local :externalID) (equal (plist-get local :externalID) (plist-get event :externalID)))
                (and (plist-get local :localID)
                     (equal (concat "org-task://" (plist-get local :localID)) (plist-get event :url))))) events)))
    (when (> (length matches) 1) (error "Ambiguous calendar identity; no changes made"))
    (car matches)))
(defun my/org-work-calendar--all-day-regression-p (local remote)
  "Recognize only our old timezone-setter bug, not ordinary calendar edits."
  (let ((base (plist-get local :base)) (value (plist-get local :value)))
    (and remote (plist-get local :localID)
         (eq (plist-get base :allDay) t) (or (null value) (equal value base))
         (eq (plist-get remote :allDay) :json-false)
         (equal (plist-get remote :url) (concat "org-task://" (plist-get local :localID)))
         (equal (plist-get remote :title) (plist-get base :title))
         (= (plist-get remote :start) (plist-get base :start))
         (= (plist-get remote :end) (1- (plist-get base :end))))))
(defun my/org-work-calendar--plan (locals events)
  "Three-way comparison. Never choose a winner for conflicting edits."
  (let (actions matched)
    (dolist (local locals)
      (let* ((remote (my/org-work-calendar--match local events)) (value (plist-get local :value))
             (base (plist-get local :base)) (rvalue (my/org-work-calendar--value remote))
             (linked (plist-get local :id))
             (kind (cond
                    ((or (eq (plist-get remote :recurring) t)
                         (eq (plist-get remote :attendees) t)) 'conflict)
                    ((and linked (or (not remote) (not base))) 'conflict)
                    ((and (not linked) (not remote)) (and value 'create))
                    ((not linked) (if (equal value rvalue) 'adopt 'conflict))
                    ((my/org-work-calendar--all-day-regression-p local remote) (if value 'update 'delete))
                    ((equal value rvalue) (unless (equal value base) 'adopt))
                    ((equal rvalue base) (if value 'update 'delete))
                    ((equal value base) 'pull)
                    (t 'conflict))))
        (when remote (push remote matched))
        (when kind (push (list :kind kind :local local :remote remote) actions))))
    (dolist (remote events)
      (unless (memq remote matched)
        (push (list :kind (if (or (eq (plist-get remote :recurring) t) (eq (plist-get remote :attendees) t)
                                 (string-prefix-p "org-task://" (plist-get remote :url))) 'conflict 'import)
                    :remote remote) actions)))
    (nreverse actions)))

(defun my/org-work-calendar--stamp () (list (buffer-chars-modified-tick) (visited-file-modtime)))
(defun my/org-work-calendar--safe-p (buffer stamp)
  (and (buffer-live-p buffer)
       (with-current-buffer buffer
         (and (not (buffer-modified-p)) (verify-visited-file-modtime buffer)
              (equal stamp (my/org-work-calendar--stamp))))))
(defun my/org-work-calendar--request (payload callback &optional on-quit)
  "Run the app asynchronously, with private request/response files and a timeout."
  (let* ((directory (make-temp-file "org-work-calendar-" t))
         (request (expand-file-name "request.json" directory))
         (response (expand-file-name "response.json" directory))
         (deadline (+ (float-time) 90)) timer)
    (set-file-modes directory #o700)
    (let ((coding-system-for-write 'utf-8-unix))
      (with-temp-file request (insert (my/org-work-calendar--json payload))))
    (set-file-modes request #o600)
    (condition-case err
        (progn
          (make-process :name "org-work-calendar" :noquery t :buffer nil
                        :command (list "/usr/bin/open" "-n" "-g" "-W" my/org-work-calendar-app
                                       "--args" "exchange" request response) :sentinel #'ignore)
          (setq timer
                (run-at-time 0.2 0.2
                 (lambda ()
                   (when (or (file-exists-p response) (> (float-time) deadline))
                     (cancel-timer timer)
                     (let ((result
                            (condition-case error
                                (if (file-exists-p response)
                                    (with-temp-buffer (insert-file-contents response)
                                                      (my/org-work-calendar--parse (buffer-string)))
                                  '(:error "Bridge timed out; review calendar before retrying"))
                              (error (list :error (error-message-string error))))))
                       (delete-directory directory t)
                       (condition-case nil (funcall callback result)
                         (quit (if on-quit (funcall on-quit)
                                 (my/org-work-calendar--finish "Interrupted; review status before retrying"))))))))))
      (error (delete-directory directory t) (funcall callback (list :error (error-message-string err)))))))
(defun my/org-work-calendar--payload (operation)
  (list :operation operation :calendar my/org-work-calendar-id :source my/org-work-calendar-source))
(defun my/org-work-calendar--timestamp (value &optional cookie)
  "Format VALUE as an Org range, preserving optional repeater COOKIE.
Convert Calendar's exclusive all-day end to an inclusive Org date range."
  (setq value (my/org-work-calendar--value value))
  (let* ((all-day (eq (plist-get value :allDay) t))
         (start (seconds-to-time (plist-get value :start))) (end (seconds-to-time (plist-get value :end)))
         (format (if all-day "<%Y-%m-%d %a>" "<%Y-%m-%d %a %H:%M>")))
    (when all-day
      (let ((d (decode-time end))) (setq end (encode-time 0 0 0 (1- (nth 3 d)) (nth 4 d) (nth 5 d)))))
    (let* ((a (format-time-string format start)) (b (format-time-string format end))
           (range (cond ((equal a b) a)
                        ((and (not all-day)
                              (equal (format-time-string "%F" start) (format-time-string "%F" end)))
                         (concat (substring a 0 -1) "-" (format-time-string "%H:%M>" end)))
                        (t (concat a "--" b)))))
      (when cookie
        (let ((close (string-match ">" range)))
          (setq range (concat (substring range 0 close) " " cookie (substring range close)))))
      range)))
(defun my/org-work-calendar--schedule (value)
  "Schedule VALUE without losing the task's local repeater."
  (let ((range (my/org-work-calendar--timestamp value (my/org-work-calendar--repeat-cookie))))
    ;; org-schedule keeps only the first timestamp when handed a date range.
    ;; Let it create the planning field, then write the exact supported syntax.
    (org-schedule nil range)
    (let* ((timestamp (org-element-property :scheduled (org-element-at-point)))
           (begin (org-element-property :begin timestamp))
           (raw (org-element-property :raw-value timestamp)))
      (save-excursion (goto-char begin) (delete-region begin (+ begin (length raw))) (insert range)))))
(defun my/org-work-calendar--remember (event)
  (org-entry-put nil "OCAL_EVENT" (plist-get event :id))
  (org-entry-put nil "OCAL_EXTERNAL" (plist-get event :externalID))
  (org-entry-put nil "OCAL_BASE" (my/org-work-calendar--json (my/org-work-calendar--value event))))
(defun my/org-work-calendar--title (event)
  (replace-regexp-in-string "[\n\r]+" " " (plist-get event :title)))
(defun my/org-work-calendar--import (event)
  (goto-char (point-min))
  (unless (re-search-forward "^\\* Inbox[ \t]*$" nil t) (error "Work Inbox heading missing"))
  (org-end-of-subtree t t)
  (unless (bolp) (insert "\n"))
  (let ((start (point)))
    (insert "** TODO " (my/org-work-calendar--title event) "\n")
    (goto-char start) (org-id-get-create)
    (my/org-work-calendar--schedule event) (my/org-work-calendar--remember event)))
(defun my/org-work-calendar--finish (text &optional state)
  (setq my/org-work-calendar--busy nil)
  (unless (eq state 'preview)
    (setq my/org-work-calendar--last-error (unless (memq state '(success resolved)) text))
    (when (eq state 'success) (setq my/org-work-calendar--last-success (float-time))))
  (push text my/org-work-calendar--report)
  (message "Org Tasks: %s" text)
  (my/org-background-release (my/org-file "work.org"))
  (run-hooks 'my/org-work-calendar-change-hook))

(defun my/org-work-calendar--issue (action)
  (let* ((local (plist-get action :local)) (remote (plist-get action :remote)))
    (list :localID (plist-get local :localID)
          :title (or (plist-get (plist-get local :value) :title) (plist-get remote :title) "Linked task")
          :local (plist-get local :value) :base (plist-get local :base)
          :resolvable (and local remote (not (eq (plist-get remote :recurring) t))
                           (not (eq (plist-get remote :attendees) t)))
          :remote (my/org-work-calendar--value remote)
          :reason (cond ((eq (plist-get remote :recurring) t) "Google repeating series: edit it in Calendar")
                        ((eq (plist-get remote :attendees) t) "Event has attendees: not managed as a task")
                        ((not local) "Calendar event has no matching Org task; inspect it in Calendar")
                        ((not remote) "Calendar event is missing; the task was kept")
                        ((not (plist-get local :base)) "Link has no comparison baseline")
                        (t "Org and Calendar changed differently")))))
(defun my/org-work-calendar-status ()
  "Show the latest sync actions and changes needing review."
  (interactive)
  (with-current-buffer (get-buffer-create "*Org Tasks Sync*")
    (let ((inhibit-read-only t))
      (erase-buffer) (insert (string-join (reverse my/org-work-calendar--report) "\n")) (special-mode))
    (display-buffer (current-buffer))))
(defun my/org-work-calendar--apply-local (actions results)
  (dolist (action actions)
    (let* ((kind (plist-get action :kind)) (local (plist-get action :local)) (remote (plist-get action :remote))
           (result (seq-find (lambda (r) (equal (plist-get r :localID) (plist-get local :localID))) results)))
      (cond
       ((eq kind 'import) (my/org-work-calendar--import remote))
       ((plist-get result :error) (push (format "Write refused: %s" (plist-get result :error)) my/org-work-calendar--report))
       ((eq kind 'conflict)
        (push (format "Review required: %s"
                      (or (plist-get (plist-get local :value) :title)
                          (plist-get remote :title) (plist-get local :localID) "unlinked event"))
              my/org-work-calendar--report))
       ((or (memq kind '(pull adopt)) (plist-get result :event) (plist-get result :deleted))
        (goto-char (plist-get local :marker))
        (when (eq kind 'pull) (org-edit-headline (my/org-work-calendar--title remote)) (my/org-work-calendar--schedule remote))
        (if (plist-get result :deleted)
            (dolist (p '("OCAL_EVENT" "OCAL_EXTERNAL" "OCAL_BASE")) (org-entry-delete nil p))
          (my/org-work-calendar--remember (or (plist-get result :event) remote))))))))
(defun my/org-work-calendar--run-plan (buffer stamp actions preview)
  (unless (my/org-work-calendar--safe-p buffer stamp) (error "Work file changed during scan; save and retry"))
  (setq my/org-work-calendar--report
        (mapcar (lambda (a) (format "%s: %s" (plist-get a :kind)
                                    (or (plist-get (plist-get (plist-get a :local) :value) :title)
                                        (plist-get (plist-get a :remote) :title) "linked task"))) actions))
  (if preview
      (progn (my/org-work-calendar--finish "Preview only; nothing changed" 'preview)
             (when (eq preview 'show) (my/org-work-calendar-status)))
    (setq my/org-work-calendar--issues
          (mapcar #'my/org-work-calendar--issue
                  (seq-filter (lambda (a) (eq (plist-get a :kind) 'conflict)) actions)))
    (with-current-buffer buffer
      (save-excursion
        (dolist (action actions)
          (when (eq (plist-get action :kind) 'create)
            (let ((local (plist-get action :local)))
              (goto-char (plist-get local :marker)) (setf (plist-get local :localID) (org-id-get-create)))))
        (when (buffer-modified-p) (save-buffer)))
      (setq stamp (my/org-work-calendar--stamp)))
    (let ((operations
           (delq nil (mapcar
            (lambda (a)
              (when (memq (plist-get a :kind) '(create update delete))
                (let ((local (plist-get a :local)) (remote (plist-get a :remote)))
                  (list :kind (symbol-name (plist-get a :kind)) :localID (plist-get local :localID)
                        :id (plist-get remote :id) :externalID (plist-get remote :externalID)
                        :expected (my/org-work-calendar--raw-value remote) :modified (plist-get remote :modified)
                        :value (plist-get local :value))))) actions))))
      (when (> (length operations) 100) (error "More than 100 writes; review the preview"))
      (when operations
        (let ((directory (file-name-directory my/org-work-calendar--pending-file)))
          (make-directory directory t) (set-file-modes directory #o700)
          (let ((coding-system-for-write 'utf-8-unix))
            (with-temp-file my/org-work-calendar--pending-file
              (insert (my/org-work-calendar--json
                       (append (my/org-work-calendar--payload "apply") (list :operations (vconcat operations)))))))
          (set-file-modes my/org-work-calendar--pending-file #o600)))
      (my/org-work-calendar--request
       (append (my/org-work-calendar--payload "apply") (list :operations (vconcat operations)))
       (lambda (response)
         (condition-case err
             (progn
               (when (plist-get response :error) (error "%s" (plist-get response :error)))
               (unless (and (plist-member response :results)
                            (= (length operations) (length (plist-get response :results))))
                 (error "Incomplete write acknowledgement; review calendar before retrying"))
               (unless (my/org-work-calendar--safe-p buffer stamp)
                 (error "Work file changed during calendar writes; Org not overwritten. Review before retrying"))
               (with-current-buffer buffer
                 (save-excursion (atomic-change-group (my/org-work-calendar--apply-local actions (plist-get response :results))))
                 (when (buffer-modified-p) (save-buffer)))
               (when (and operations (file-exists-p my/org-work-calendar--pending-file))
                 (delete-file my/org-work-calendar--pending-file))
               (let ((errors (seq-filter (lambda (r) (plist-get r :error)) (plist-get response :results))))
                 (my/org-work-calendar--finish
                  (if errors "Some calendar writes were refused; review details" "Finished; see work sync for details")
                  (unless errors 'success))))
           (error (my/org-work-calendar--finish (error-message-string err)))))))))
(defun my/org-work-calendar-sync (&optional preview)
  "Sync work TODOs with Org Tasks.
With prefix, preview without changing either side."
  (interactive "P")
  (when preview (setq preview (if (called-interactively-p 'interactive) 'show t)))
  (when my/org-work-calendar--busy (user-error "Org Tasks sync already running"))
  (when (and (not preview) (file-exists-p my/org-work-calendar--pending-file))
    (user-error "Interrupted calendar write: preview and review both sides, then run my/org-work-calendar-retry"))
  (unless (and my/org-work-calendar-id my/org-work-calendar-source) (user-error "Select a calendar and source first"))
  (unless (file-executable-p (expand-file-name "Contents/MacOS/org-calendar-bridge" my/org-work-calendar-app))
    (user-error "Build the bridge with org-calendar-bridge-install first"))
  (setq my/org-work-calendar--busy t my/org-work-calendar--report nil)
  (unless preview (setq my/org-work-calendar--last-run (float-time)))
  (run-hooks 'my/org-work-calendar-change-hook)
  (condition-case err
      (let* ((buffer (my/org-background-buffer (my/org-file "work.org")))
             (stamp (with-current-buffer buffer (my/org-work-calendar--stamp)))
             (locals (with-current-buffer buffer
                       (unless (my/org-work-calendar--safe-p buffer stamp) (error "Save/revert work.org before syncing"))
                       (my/org-work-calendar--records))) (now (float-time)))
        (my/org-work-calendar--request
         (append (my/org-work-calendar--payload "snapshot")
                 (list :start (- now (* 30 86400)) :end (+ now (* 180 86400))
                       :links (vconcat
                               (mapcar (lambda (l) (list :id (plist-get l :id) :externalID (plist-get l :externalID)))
                                       (seq-filter (lambda (l) (plist-get l :id)) locals)))))
         (lambda (response)
           (condition-case error
               (progn
                 (when (plist-get response :error) (error "%s" (plist-get response :error)))
                 (unless (plist-member response :events) (error "Invalid calendar snapshot"))
                 (my/org-work-calendar--run-plan buffer stamp (my/org-work-calendar--plan locals (plist-get response :events)) preview))
             (error (my/org-work-calendar--finish (error-message-string error)))))))
    (error (my/org-work-calendar--finish (error-message-string err)))
    (quit (my/org-work-calendar--finish "Interrupted before snapshot completed"))))
(define-minor-mode my/org-work-calendar-mode
  "Sync every two minutes. Enable only after reviewing a manual preview."
  :global t :group 'org
  (when (timerp my/org-work-calendar--timer) (cancel-timer my/org-work-calendar--timer))
  (setq my/org-work-calendar--timer nil)
  (when my/org-work-calendar-mode
    (setq my/org-work-calendar--timer
          (run-at-time 120 120
                       (lambda ()
                         (unless my/org-work-calendar--busy
                           (condition-case err (my/org-work-calendar-sync)
                             (error (message "Org Tasks: %s" (error-message-string err))))))))))
(defun my/org-work-calendar-retry ()
  "After manual review, archive an interrupted-write journal and retry."
  (interactive)
  (when my/org-work-calendar--busy (user-error "Sync is still running"))
  (unless (file-exists-p my/org-work-calendar--pending-file) (user-error "No interrupted write to recover"))
  (when (yes-or-no-p "Have you reviewed both Org and Calendar for an interrupted write? ")
    (rename-file my/org-work-calendar--pending-file
                 (concat my/org-work-calendar--pending-file ".reviewed-" (format-time-string "%Y%m%d%H%M%S")))
    (my/org-work-calendar-sync)))
(defun my/org-work-calendar-resolve (choice)
  "Resolve the linked work task at point after explicitly choosing a side.
Unlink removes scheduling and linkage, but never the task or calendar event."
  (interactive (list (completing-read "Resolve task: " '("Keep Org" "Keep Calendar" "Unlink and unschedule" "Recreate missing event") nil t)))
  (when my/org-work-calendar--busy (user-error "Sync is running"))
  (unless (and buffer-file-name (file-equal-p buffer-file-name (my/org-file "work.org")))
    (user-error "Visit the linked task in work.org first"))
  (org-back-to-heading t)
  (unless (org-entry-get nil "OCAL_EVENT") (user-error "This task has no calendar link"))
  (when (or (buffer-modified-p) (not (verify-visited-file-modtime))) (user-error "Save/revert work.org first"))
  (when (and (not (equal choice "Unlink and unschedule")) (not (my/org-work-calendar--local-value)))
    (user-error "Reopen and schedule the task first, or choose Unlink and unschedule"))
  (let ((buffer (current-buffer)) (marker (point-marker)) (stamp (my/org-work-calendar--stamp))
        (link (list :id (org-entry-get nil "OCAL_EVENT") :externalID (org-entry-get nil "OCAL_EXTERNAL"))))
    (setq my/org-work-calendar--busy t)
    (my/org-work-calendar--request
     (append (my/org-work-calendar--payload "snapshot")
             (list :start (float-time) :end (+ (float-time) 3600) :links (vector link)))
     (lambda (response)
       (condition-case err
           (progn
             (when (plist-get response :error) (error "%s" (plist-get response :error)))
             (unless (my/org-work-calendar--safe-p buffer stamp) (error "Work file changed; resolve again after saving"))
             (with-current-buffer buffer
               (save-excursion
                 (goto-char marker)
                 (atomic-change-group
                   (if (equal choice "Unlink and unschedule")
                       (progn (org-schedule '(4))
                              (dolist (p '("OCAL_EVENT" "OCAL_EXTERNAL" "OCAL_BASE")) (org-entry-delete nil p)))
                     (let ((remote (my/org-work-calendar--match link (plist-get response :events))))
                      (if (equal choice "Recreate missing event")
                          (progn
                            (when remote (error "Event is present; recreate refused"))
                            (dolist (p '("OCAL_EVENT" "OCAL_EXTERNAL" "OCAL_BASE")) (org-entry-delete nil p)))
                       (unless (and remote (not (eq (plist-get remote :recurring) t))
                                    (not (eq (plist-get remote :attendees) t)))
                         (error "Event missing, repeating, or has attendees; unlink or review in Calendar"))
                       (unless (member choice '("Keep Org" "Keep Calendar")) (error "Unknown resolution"))
                       (when (equal choice "Keep Calendar")
                         (org-edit-headline (my/org-work-calendar--title remote))
                         (my/org-work-calendar--schedule remote))
                       (my/org-work-calendar--remember remote))))))
               (save-buffer))
             (with-current-buffer buffer
               (let ((id (save-excursion (goto-char marker) (org-entry-get nil "ID"))))
                 (setq my/org-work-calendar--issues
                       (seq-remove (lambda (issue) (equal (plist-get issue :localID) id)) my/org-work-calendar--issues))))
             (my/org-work-calendar--finish (concat "Resolution saved: " choice "; next sync applies it") 'resolved))
         (error (my/org-work-calendar--finish (error-message-string err))))))))
(provide 'org-work-calendar)
