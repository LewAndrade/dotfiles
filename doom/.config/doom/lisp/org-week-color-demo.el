;;; org-week-color-demo.el --- Tonight's local-only palette samples -*- lexical-binding: t; -*-
(require 'org-timegrid)
(require 'calendar)
(unless (featurep 'org-calendar-view)
  (load (expand-file-name "org-calendar-view.el" (file-name-directory load-file-name)) nil t))
(declare-function org-timegrid--refresh-data "org-timegrid" ())
(defconst my/org-week-color-demo-buffer "*Org Week Color Demo*")
(defun my/org-week-color-demo--refuse (&rest _)
  (user-error "Color sample only: nothing is saved or synced"))
(defun my/org-week-color-demo--list (start end)
  (let* ((day (* 1440 (calendar-absolute-from-gregorian (calendar-current-date))))
         (index 0) events)
    (dolist (sample '(("Work TODO" my/org-week-work-task)
                       ("Personal TODO" my/org-week-personal-task)
                       ("Work focus event" my/org-week-work-event)
                       ("Personal event" my/org-week-personal-event)
                       ("Wise meeting" my/org-week-wise)
                       ("Focus availability copy" my/org-week-wise)
                       ("Unavailable availability copy" my/org-week-wise)
                       ("Deadline color sample" font-lock-warning-face)))
      (let ((from (+ day (* 20 60) (* index 30))))
        (when (and (< from end) (> (+ from 25) start))
          (push (org-timegrid-event-create
                 :id (list 'color-demo day index) :title (concat "DEMO: " (car sample))
                 :start from :end (+ from 25) :all-day nil
                 :color (face-foreground (cadr sample) nil t)
                 :source '(:read-only color-demo)
                 :metadata (list :prepare-edit #'my/org-week-color-demo--refuse)) events)))
      (setq index (1+ index)))
    (when (and (< day end) (> (+ day 1440) start))
      (push (org-timegrid-event-create
             :id (list 'color-demo day 'deadline) :title "DEMO: Due 23:30 (date-rail marker)"
             :start day :end (+ day 1440) :all-day t
             :color (face-foreground 'font-lock-warning-face nil t)
             :source '(:read-only color-demo)
             :metadata (list :prepare-edit #'my/org-week-color-demo--refuse)) events))
    (nreverse events)))
(defconst my/org-week-color-demo--backend
  (org-timegrid-backend-create
   :name "Color demo - local only" :list-function #'my/org-week-color-demo--list
   :visit-function #'my/org-week-color-demo--refuse
   :create-function #'my/org-week-color-demo--refuse
   :update-function #'my/org-week-color-demo--refuse
   :delete-function #'my/org-week-color-demo--refuse
   :read-entry-function #'my/org-week-color-demo--refuse
   :read-timestamp-function #'my/org-week-color-demo--refuse))
(defun my/org-week-color-demo ()
  "Show each source's color tonight, without creating real Org or Google events."
  (interactive)
  (unless (and (display-graphic-p) (image-type-available-p 'svg)) (user-error "This demo needs graphical SVG support"))
  (let ((org-timegrid-buffer-name my/org-week-color-demo-buffer)
        (org-timegrid-start-hour 19) (org-timegrid-end-hour 24)
        (display-buffer-overriding-action '((display-buffer-same-window))))
    (org-timegrid-open my/org-week-color-demo--backend))
  (setq-local org-timegrid-start-hour 19 org-timegrid-end-hour 24 mode-name "COLOR DEMO - NOT SYNCED")
  (use-local-map (copy-keymap org-timegrid-mode-map))
  (keymap-set (current-local-map) "q" #'quit-window)
  (dolist (key '("c" "e" "t" "d" "u" "RET")) (keymap-set (current-local-map) key #'my/org-week-color-demo--refuse))
  (when (fboundp 'evil-emacs-state) (evil-emacs-state))
  (setq-local cursor-type nil evil-emacs-state-cursor '(nil))
  (org-timegrid--refresh-data)
  (message "Color samples: tonight 20:00-23:55. Local only; no files or calendars changed. q closes."))
(provide 'org-week-color-demo)
