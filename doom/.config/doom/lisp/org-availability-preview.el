;;; org-availability-preview.el --- Local preview of Wise busy blocks -*- lexical-binding: t; -*-

(require 'org)
(require 'calendar)
(require 'org-timegrid)
(unless (featurep 'org-calendar-view)
  (load (expand-file-name "org-calendar-view.el" (file-name-directory load-file-name)) nil t))
(declare-function my/org-file "config" (name))
(declare-function my/org-quietly "org-calendar-config" (fn &rest args))
(declare-function my/org-calendar-repeat--effective-events "org-calendar-repeat" ())
(declare-function my/org-calendar-view--org-events "org-calendar-view" (start end))
(declare-function my/org-calendar-view--occurrences "org-calendar-view" (start end))
(declare-function my/org-calendar-view--visit "org-calendar-view" (event))
(defvar my/org-calendar-view--files)
(defvar my/org-calendar-view-key-groups)

(defconst my/org-availability-preview-buffer "*Wise Availability Preview*")
(defvar-local my/org-availability-preview--plan nil)

(defun my/org-availability-preview--stamp (minute)
  (let ((date (calendar-gregorian-from-absolute (/ minute 1440))))
    (format "%04d-%02d-%02d %02d:%02d" (nth 2 date) (car date) (nth 1 date)
            (/ (% minute 1440) 60) (% minute 60))))

(defun my/org-availability-preview--refuse (&rest _)
  (user-error "Local preview only: no calendar changes are enabled here"))

(defun my/org-availability-preview--personal-status (event occurrences)
  "Read availability from the local personal cache, never from a network API."
  (let* ((source (org-timegrid-event-source event))
         (marker (plist-get source :heading-marker))
         (remote (gethash (plist-get source :occurrence) occurrences)))
    (org-with-point-at marker
      (list :free (equal (downcase (or (plist-get remote :transparency)
                                     (org-entry-get nil "TRANSPARENCY") "opaque")) "transparent")
            :cancelled (or (equal (plist-get remote :status) "cancelled")
                           (equal (org-get-todo-state) "CANCELLED"))
            :declined (seq-some (lambda (attendee)
                                 (and (eq (plist-get attendee :self) t)
                                      (equal (plist-get attendee :responseStatus) "declined")))
                               (plist-get remote :attendees))
            :review (or (org-entry-get nil "GCAL_AUTO_CONFLICT")
                        (org-entry-get nil "GCAL_AUTO_ERROR"))))))

(defun my/org-availability-preview--project (event kind)
  "Copy EVENT with generic, proposed Wise fields. Do not mutate the source."
  (let ((copy (copy-org-timegrid-event event)))
    (setf (org-timegrid-event-id copy)
          (list 'availability-preview (secure-hash 'sha256 (prin1-to-string (org-timegrid-event-id event))))
          (org-timegrid-event-title copy) (if (eq kind 'personal) "Unavailable" "Focus")
          (org-timegrid-event-state copy) nil
          (org-timegrid-event-tags copy) nil
          (org-timegrid-event-color copy) (face-foreground 'my/org-week-wise nil t)
          (org-timegrid-event-source copy)
          (append (list :read-only 'availability-preview :availability-kind kind)
                  (copy-sequence (org-timegrid-event-source event)))
          (org-timegrid-event-metadata copy)
          (list :prepare-edit #'my/org-availability-preview--refuse :proposed-busy t))
    copy))

(defun my/org-availability-preview--covered-p (event existing)
  "Whether known Busy Wise entries fully cover EVENT, including adjacent entries.
Never infer availability from an event title or treat unknown/Free as Busy."
  (let* ((cursor (org-timegrid-event-start event))
         (end (org-timegrid-event-end event))
         (intervals
          (delq nil
                (mapcar
                 (lambda (entry)
                   (let ((marker (plist-get (org-timegrid-event-source entry) :heading-marker)))
                     (when (and (markerp marker) (marker-buffer marker)
                                (org-with-point-at marker
                                  (member (org-entry-get nil "WISE_AVAILABILITY") '("busy" "unavailable"))))
                       (cons (org-timegrid-event-start entry) (org-timegrid-event-end entry)))))
                 existing))))
    (dolist (interval (sort intervals (lambda (a b) (< (car a) (car b)))))
      (when (and (<= (car interval) cursor) (> (cdr interval) cursor))
        (setq cursor (cdr interval))))
    (>= cursor end)))

(defun my/org-availability-preview--build (events occurrences)
  "Build a memory-only plan from local EVENTS and personal OCCURRENCES.
Dates without times never reserve a full day. Wise meetings are context only,
not sources for more busy blocks. No original task or personal title is copied
into a proposed block. The plan has no write or apply operation."
  (let (proposed existing skipped warnings)
    (dolist (event events)
      (let* ((source (org-timegrid-event-source event))
             (marker (plist-get source :heading-marker))
             (file (and (markerp marker) (marker-buffer marker)
                        (buffer-file-name (marker-buffer marker))))
             (name (and file (file-name-nondirectory file)))
             (raw (plist-get (org-timegrid-event-metadata event) :raw-value))
             (kind (cond ((equal name "calendar-wise.org") 'wise)
                         ((equal name "calendar-personal.org") 'personal)
                         ((member name '("work.org" "calendar-work.org")) 'work)))
             (status (when (eq kind 'personal)
                       (my/org-availability-preview--personal-status event occurrences)))
             (reason (cond ((not kind) 'other-source)
                           ((eq kind 'wise) nil)
                           ((plist-get status :cancelled) 'cancelled)
                           ((plist-get status :declined) 'declined)
                           ((plist-get status :free) 'free)
                           ((plist-get status :review) 'source-needs-review)
                           ((or (org-timegrid-event-all-day event)
                                (and (stringp raw) (not (string-match-p "[0-9][0-9]?:[0-9][0-9]" raw))))
                            'date-only-or-all-day)
                           ((<= (org-timegrid-event-end event) (org-timegrid-event-start event)) 'invalid-duration))))
        (when (equal name "calendar-work.org")
          (cl-pushnew "calendar-work.org is still local-only; this preview does not publish its focus events to Org Tasks."
                      warnings :test #'equal))
        (cond
         ((eq kind 'wise)
          (let ((copy (copy-org-timegrid-event event)))
            (setf (org-timegrid-event-metadata copy) (list :prepare-edit #'my/org-availability-preview--refuse))
            (push copy existing)))
         (reason
          (setf (alist-get reason skipped) (1+ (or (alist-get reason skipped) 0))))
         (t (push (my/org-availability-preview--project event kind) proposed)))))
    (let (needed covered)
      (dolist (event (nreverse proposed))
        (if (my/org-availability-preview--covered-p event existing)
            (push event covered)
          (push event needed)))
      (list :proposed (nreverse needed) :covered (nreverse covered)
            :existing (nreverse existing) :skipped skipped :warnings warnings))))

(defun my/org-availability-preview--collect (start end)
  "Read safe local sources for START..END, keeping opens out of the workspace."
  (let (safe warnings)
    (dolist (name my/org-calendar-view--files)
      (let* ((file (my/org-file name)) (buffer (get-file-buffer file)))
        (cond
         ((and buffer (or (buffer-modified-p buffer) (not (verify-visited-file-modtime buffer))))
          (push (format "%s skipped: save/revert it first" name) warnings))
         ((file-readable-p file) (push name safe)))))
    (let* ((my/org-calendar-view--files (nreverse safe))
           (occurrences (make-hash-table :test 'equal))
           (personal (member "calendar-personal.org" my/org-calendar-view--files))
           (events
            (my/org-quietly
             (lambda ()
               (let ((listed (append (my/org-calendar-view--org-events start end)
                                     (when personal (my/org-calendar-view--occurrences start end)))))
                 ;; Listing occurrences initializes their pinned local cache.
                 ;; Read overrides afterwards, including on the first preview.
                 (when (and personal (fboundp 'my/org-calendar-repeat--effective-events))
                   (dolist (event (my/org-calendar-repeat--effective-events))
                     (puthash (plist-get event :id) event occurrences)))
                 listed))))
           (plan (my/org-availability-preview--build events occurrences)))
      (plist-put plan :warnings (append (nreverse warnings) (plist-get plan :warnings))))))

(defun my/org-availability-preview--list (start end)
  (setq my/org-availability-preview--plan (my/org-availability-preview--collect start end))
  (append (plist-get my/org-availability-preview--plan :existing)
          (plist-get my/org-availability-preview--plan :proposed)))

(defconst my/org-availability-preview--backend
  (org-timegrid-backend-create
   :name "Wise availability preview (not synced)"
   :list-function #'my/org-availability-preview--list
   :visit-function #'my/org-calendar-view--visit
   :create-function #'my/org-availability-preview--refuse
   :update-function #'my/org-availability-preview--refuse
   :delete-function #'my/org-availability-preview--refuse
   :delete-entry-function #'my/org-availability-preview--refuse
   :undo-function #'my/org-availability-preview--refuse
   :read-entry-function #'my/org-availability-preview--refuse
   :read-timestamp-function #'my/org-availability-preview--refuse)
  "Read-only preview backend. No operation writes to Org or a calendar.")

(defun my/org-availability-preview-details ()
  "Explain the current preview, with dates and no source titles."
  (interactive)
  (let ((plan my/org-availability-preview--plan))
    (with-current-buffer (get-buffer-create "*Availability Preview Details*")
      (let ((inhibit-read-only t))
        (erase-buffer)
        (insert "Wise availability preview\n\nLOCAL ONLY. Nothing has been written to Wise.\n\n"
                "Focus = timed work TODOs or local work focus events.\n"
                "Unavailable = timed personal events not marked Free.\n"
                "Existing [Wise] meetings are shown for context.\n\n"
                "No all-day blocks, date-only TODOs, deadlines or personal TODOs are proposed.\n"
                "This is not a live free/busy check. Confirm the work primary calendar\n"
                "and a coworker's Find a time view before enabling any writes.\n"
                "Single-event RSVP data is not recorded in the local Org cache;\n"
                "review personal proposals before publishing. No auto-decline or DND.\n\n")
        (dolist (warning (plist-get plan :warnings)) (insert "Warning: " warning "\n"))
        (insert (format "\n%d proposed blocks; %d already covered; %d existing Wise entries.\n"
                        (length (plist-get plan :proposed)) (length (plist-get plan :covered))
                        (length (plist-get plan :existing))))
        (insert "Already covered means imported Wise entries marked Busy/Unavailable\n"
                "fully cover the source time. They are not proposed a second time.\n"
                "Free or unknown availability never counts as coverage.\n")
        (dolist (entry (plist-get plan :skipped)) (insert (format "Skipped %s: %d\n" (car entry) (cdr entry))))
        (insert "\nProposed titles and local times:\n")
        (dolist (event (plist-get plan :proposed))
          (insert (format "%s  %s to %s\n" (org-timegrid-event-title event)
                          (my/org-availability-preview--stamp (org-timegrid-event-start event))
                          (my/org-availability-preview--stamp (org-timegrid-event-end event)))))
        (insert "\nAlready covered by existing Wise Busy time (no new block proposed):\n")
        (dolist (event (plist-get plan :covered))
          (insert (format "%s  %s to %s\n" (org-timegrid-event-title event)
                          (my/org-availability-preview--stamp (org-timegrid-event-start event))
                          (my/org-availability-preview--stamp (org-timegrid-event-end event)))))
        (special-mode))
      (display-buffer (current-buffer)))))

(defun my/org-availability-preview ()
  "Show existing Wise meetings plus proposed generic busy blocks. No writes."
  (interactive)
  (unless (and (display-graphic-p) (image-type-available-p 'svg))
    (user-error "The preview needs graphical SVG support"))
  (let ((org-timegrid-buffer-name my/org-availability-preview-buffer)
        (display-buffer-overriding-action '((display-buffer-same-window))))
    (org-timegrid-open my/org-availability-preview--backend))
  (setq-local mode-name "Wise PREVIEW - NOT SYNCED")
  (use-local-map (copy-keymap org-timegrid-mode-map))
  (dolist (group '("Move" "Events" "Weeks"))
    (dolist (entry (cdr (assoc group my/org-calendar-view-key-groups)))
      (keymap-set (current-local-map) (car entry) (cadr entry))))
  (dolist (key '("c" "e" "t" "d" "J" "K" "<" ">" "u" "C-r"))
    (keymap-set (current-local-map) key #'my/org-availability-preview--refuse))
  (keymap-set (current-local-map) "?" #'my/org-availability-preview-details)
  (keymap-set (current-local-map) "r" #'org-timegrid-refresh)
  (keymap-set (current-local-map) "q" #'quit-window)
  (when (fboundp 'evil-emacs-state) (evil-emacs-state))
  (setq-local cursor-type nil evil-emacs-state-cursor '(nil))
  (message "LOCAL PREVIEW: Focus/Unavailable are proposals only. H/L weeks, r refresh, ? details, RET source, q close."))

(provide 'org-availability-preview)
