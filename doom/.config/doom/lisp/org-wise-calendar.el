;;; org-wise-calendar.el --- Read-only Wise meetings through EventKit -*- lexical-binding: t; -*-
(require 'org)
(require 'cl-lib)
(require 'subr-x)
(declare-function my/org-file "config" (name))
(declare-function my/org-work-calendar--request "org-work-calendar" (payload callback &optional on-quit))
(declare-function my/org-work-calendar--timestamp "org-work-calendar" (value &optional cookie))
(declare-function my/org-quietly "org-calendar-config" (fn &rest args))
(defvar my/org-wise-calendar-id nil)
(defvar my/org-wise-calendar-source nil)
(defvar my/org-wise-calendar-startup nil)
(defvar my/org-wise-calendar--busy nil)
(defvar my/org-wise-calendar--timer nil)
(defvar my/org-wise-calendar--last-run nil)
(defvar my/org-wise-calendar--last-success nil)
(defvar my/org-wise-calendar--last-error nil)
(defvar my/org-wise-calendar-change-hook nil)

(defun my/org-wise-calendar--render (events)
  "Render a disposable cache without Org startup, parsing or change hooks.
Never include descriptions or attendee details."
   (with-temp-buffer
    (insert "#+title: Wise calendar (read-only)\n#+category: Work\n#+org_wise_generated: t\n\n")
    (dolist (event (sort (copy-sequence events)
                        (lambda (a b)
                          (if (= (plist-get a :start) (plist-get b :start))
                              (string< (plist-get a :id) (plist-get b :id))
                            (< (plist-get a :start) (plist-get b :start))))))
      (insert "* [Wise] " (replace-regexp-in-string "[\n\r]+" " " (or (plist-get event :title) "Busy")) "\n"
              ":PROPERTIES:\n:WISE_READ_ONLY: t\n:WISE_AVAILABILITY: "
              (pcase (plist-get event :availability)
                (0 "busy") (1 "free") (2 "tentative") (3 "unavailable") (_ "unknown"))
              "\n:ID: wise-" (secure-hash 'sha256 (format "%s:%s" (plist-get event :id) (plist-get event :start)))
              "\n:END:\n" (my/org-work-calendar--timestamp event) "\n"))
    (insert "\n# Local Variables:\n# buffer-read-only: t\n# End:\n")
     (buffer-string)))

(defun my/org-wise-calendar--finish (error-text)
  (setq my/org-wise-calendar--busy nil my/org-wise-calendar--last-error error-text)
  (unless error-text (setq my/org-wise-calendar--last-success (float-time)))
  (run-hooks 'my/org-wise-calendar-change-hook)
  (when error-text (message "Wise calendar: %s" error-text)))

(defun my/org-wise-calendar-refresh ()
  "Fetch meetings into calendar-wise.org; never write to the Wise calendar."
  (interactive)
  (when my/org-wise-calendar--busy (user-error "Wise import already running"))
  (unless (and my/org-wise-calendar-id my/org-wise-calendar-source) (user-error "Connect Wise in the work sync panel first"))
  (setq my/org-wise-calendar--busy t my/org-wise-calendar--last-run (float-time))
  (run-hooks 'my/org-wise-calendar-change-hook)
  (my/org-work-calendar--request
   (list :operation "readOnlySnapshot" :calendar my/org-wise-calendar-id :source my/org-wise-calendar-source
         :start (- (float-time) (* 30 86400)) :end (+ (float-time) (* 180 86400)))
   (lambda (response)
     (condition-case err
         (progn
           (when (plist-get response :error) (error "%s" (plist-get response :error)))
           (unless (plist-member response :events) (error "Invalid Wise response; old cache kept"))
           (let* ((file (my/org-file "calendar-wise.org"))
                  (buffer (get-file-buffer file))
                  (old (when (file-exists-p file) (with-temp-buffer (insert-file-contents file) (buffer-string))))
                  (content (my/org-wise-calendar--render (plist-get response :events))))
             (when (and buffer (buffer-modified-p buffer)) (error "Wise cache has unsaved edits; not overwritten"))
             (when (and old (not (string-match-p "^#\\+org_wise_generated: t$" old)))
               (error "calendar-wise.org is not our generated cache; not overwritten"))
             (unless (equal old content)
               (let ((coding-system-for-write 'utf-8-unix)) (write-region content nil file nil 'silent))
               (when buffer
                 (with-current-buffer buffer
                   (let ((inhibit-read-only t)) (revert-buffer t t))
                   (setq buffer-read-only t))))
             (add-to-list 'org-agenda-files file))
           (my/org-wise-calendar--finish nil))
       (error (my/org-wise-calendar--finish (error-message-string err)))))
   (lambda () (my/org-wise-calendar--finish "Wise import interrupted; old cache kept"))))

(define-minor-mode my/org-wise-calendar-mode
  "Refresh the local read-only meeting cache every five minutes."
  :global t :group 'org
  (when (timerp my/org-wise-calendar--timer) (cancel-timer my/org-wise-calendar--timer))
  (setq my/org-wise-calendar--timer nil)
  (when my/org-wise-calendar-mode
    (setq my/org-wise-calendar--timer
          (run-at-time 300 300 (lambda () (unless my/org-wise-calendar--busy (my/org-wise-calendar-refresh)))))))

(defun my/org-wise-calendar-connect ()
  "Explicitly select the Wise source and persist its local read-only settings."
  (interactive)
  (my/org-work-calendar--request
   '(:operation "catalog")
   (lambda (response)
     (condition-case err
         (let* ((calendars (seq-filter (lambda (c) (equal (plist-get c :title) "Wise")) (plist-get response :calendars)))
                (choices (mapcar (lambda (c) (cons (format "Wise (%s, %s)" (plist-get c :source) (plist-get c :id)) c)) calendars)))
           (when (plist-get response :error) (error "%s" (plist-get response :error)))
           (unless choices (error "No Wise calendar found: add the work account to macOS Calendar first"))
           (let ((calendar (if (= 1 (length choices)) (cdar choices)
                             (cdr (assoc (completing-read "Read-only calendar: " choices nil t) choices)))))
             (when (yes-or-no-p "Import Wise meetings read-only to local Org? ")
               (setq my/org-wise-calendar-id (plist-get calendar :id)
                     my/org-wise-calendar-source (plist-get calendar :sourceID)
                     my/org-wise-calendar-startup t)
               (let ((file (expand-file-name "~/.config/doom-private/org-wise-calendar.el"))
                     (coding-system-for-write 'utf-8-unix))
                 (make-directory (file-name-directory file) t)
                 (with-temp-file file
                   (prin1 `(setq my/org-wise-calendar-id ,my/org-wise-calendar-id
                                 my/org-wise-calendar-source ,my/org-wise-calendar-source
                                 my/org-wise-calendar-startup t) (current-buffer)))
                 (set-file-modes file #o600))
               (my/org-wise-calendar-mode 1)
               (my/org-wise-calendar-refresh))))
       (error (my/org-wise-calendar--finish (error-message-string err)))))
   (lambda () (my/org-wise-calendar--finish "Wise connection cancelled"))))
(provide 'org-wise-calendar)
