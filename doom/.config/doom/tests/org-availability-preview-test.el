;;; org-availability-preview-test.el -*- lexical-binding: t; -*-
(require 'ert)
(setq native-comp-enable-subr-trampolines nil)
(add-to-list 'load-path (expand-file-name "../lisp" (file-name-directory load-file-name)))
(require 'org-availability-preview)

(defmacro my/availability-test-source (variable name &rest body)
  (declare (indent 2))
  `(with-temp-buffer
     (org-mode)
     (setq buffer-file-name (expand-file-name ,name "/disposable/org/"))
     (insert "* Private source title\n") (goto-char (point-min))
     (let ((,variable (org-timegrid-event-create
                       :id (list ,name 1) :title "Private source title"
                       :start 100 :end 160 :all-day nil :color "#123456"
                       :tags '("private-tag") :state "TODO"
                       :source (list :heading-marker (point-marker))
                       :metadata '(:description "Private notes"))))
       ,@body)))

(ert-deftest my/availability-preview-work-and-personal-have-only-generic-proposed-titles ()
  (my/availability-test-source work "work.org"
    (my/availability-test-source personal "calendar-personal.org"
      (let* ((plan (my/org-availability-preview--build (list work personal) (make-hash-table :test 'equal)))
             (events (plist-get plan :proposed)))
        (should (equal '("Focus" "Unavailable") (mapcar #'org-timegrid-event-title events)))
        (dolist (event events)
          (should (= 100 (org-timegrid-event-start event)))
          (should (= 160 (org-timegrid-event-end event)))
          (should-not (org-timegrid-event-tags event))
          (should-not (org-timegrid-event-state event))
          (should (eq (plist-get (org-timegrid-event-source event) :read-only) 'availability-preview))
          (should-not (plist-get (org-timegrid-event-metadata event) :description)))
        (should (equal "Private source title" (org-timegrid-event-title work)))
        (should (equal '("private-tag") (org-timegrid-event-tags work)))
        (should (equal "Private notes" (plist-get (org-timegrid-event-metadata personal) :description)))))))

(ert-deftest my/availability-preview-never-turns-all-day-or-free-items-into-busy-time ()
  (my/availability-test-source personal "calendar-personal.org"
    (org-entry-put nil "TRANSPARENCY" "transparent")
    (should-not (plist-get (my/org-availability-preview--build (list personal) (make-hash-table)) :proposed))
    (org-entry-delete nil "TRANSPARENCY")
    (setf (org-timegrid-event-all-day personal) t)
    (should-not (plist-get (my/org-availability-preview--build (list personal) (make-hash-table)) :proposed)))
  (my/availability-test-source work "work.org"
    (setf (org-timegrid-event-all-day work) t)
    (let ((plan (my/org-availability-preview--build (list work) (make-hash-table))))
      (should-not (plist-get plan :proposed))
      (should (= 1 (alist-get 'date-only-or-all-day (plist-get plan :skipped)))))))

(ert-deftest my/availability-preview-personal-todos-are-not-personal-appointments ()
  (my/availability-test-source task "personal.org"
    (should-not (plist-get (my/org-availability-preview--build (list task) (make-hash-table)) :proposed))))

(ert-deftest my/availability-preview-date-only-metadata-is-not-a-timed-reservation ()
  (my/availability-test-source event "work.org"
    (setf (org-timegrid-event-metadata event) '(:raw-value "<2026-11-03 Tue>"))
    (should-not (org-timegrid-event-all-day event))
    (should-not (plist-get (my/org-availability-preview--build (list event) (make-hash-table)) :proposed))))

(ert-deftest my/availability-preview-legacy-focus-source-is-clearly-unpublished ()
  (my/availability-test-source event "calendar-work.org"
    (let ((plan (my/org-availability-preview--build (list event) (make-hash-table))))
      (should (= 1 (length (plist-get plan :proposed))))
      (should (string-match-p "local-only" (car (plist-get plan :warnings)))))))

(ert-deftest my/availability-preview-meetings-are-context-not-input-to-a-loop ()
  (my/availability-test-source meeting "calendar-wise.org"
    (let ((plan (my/org-availability-preview--build (list meeting) (make-hash-table))))
      (should-not (plist-get plan :proposed))
      (should (= 1 (length (plist-get plan :existing))))
      (should (equal "Private source title" (org-timegrid-event-title (car (plist-get plan :existing))))))))

(ert-deftest my/availability-preview-does-not-duplicate-existing-busy-or-ooo-time ()
  (my/availability-test-source personal "calendar-personal.org"
    (my/availability-test-source wise "calendar-wise.org"
      (dolist (availability '("busy" "unavailable"))
        (org-entry-put nil "WISE_AVAILABILITY" availability)
        (let ((plan (my/org-availability-preview--build (list personal wise) (make-hash-table))))
          (should-not (plist-get plan :proposed))
          (should (= 1 (length (plist-get plan :covered))))
          (should (= 1 (length (plist-get plan :existing)))))))))

(ert-deftest my/availability-preview-free-or-unknown-ooo-title-does-not-prove-coverage ()
  (my/availability-test-source personal "calendar-personal.org"
    (my/availability-test-source wise "calendar-wise.org"
      (setf (org-timegrid-event-title wise) "Out of office")
      (dolist (availability '("free" "unknown" "tentative"))
        (org-entry-put nil "WISE_AVAILABILITY" availability)
        (let ((plan (my/org-availability-preview--build (list personal wise) (make-hash-table))))
          (should (= 1 (length (plist-get plan :proposed))))
          (should-not (plist-get plan :covered)))))))

(ert-deftest my/availability-preview-coverage-requires-the-full-interval-without-gaps ()
  (my/availability-test-source task "work.org"
    (my/availability-test-source wise "calendar-wise.org"
      (org-entry-put nil "WISE_AVAILABILITY" "busy")
      (setf (org-timegrid-event-end wise) 130)
      (should-not (my/org-availability-preview--covered-p task (list wise)))
      (let ((next (copy-org-timegrid-event wise)))
        (setf (org-timegrid-event-start next) 130 (org-timegrid-event-end next) 160)
        (should (my/org-availability-preview--covered-p task (list next wise)))
        (setf (org-timegrid-event-start next) 131)
        (should-not (my/org-availability-preview--covered-p task (list wise next)))))))

(ert-deftest my/availability-preview-occurrence-availability-overrides-series ()
  (my/availability-test-source event "calendar-personal.org"
    (let ((occurrences (make-hash-table :test 'equal)))
      (setf (org-timegrid-event-source event)
            (plist-put (org-timegrid-event-source event) :occurrence "occurrence"))
      (puthash "occurrence" '(:transparency "transparent") occurrences)
      (should-not (plist-get (my/org-availability-preview--build (list event) occurrences) :proposed))
      (org-entry-put nil "TRANSPARENCY" "transparent")
      (puthash "occurrence" '(:transparency "opaque") occurrences)
      (should (= 1 (length (plist-get (my/org-availability-preview--build (list event) occurrences) :proposed))))
      (puthash "occurrence" '(:status "cancelled" :transparency "opaque") occurrences)
      (should-not (plist-get (my/org-availability-preview--build (list event) occurrences) :proposed))
      (puthash "occurrence" '(:transparency "opaque" :attendees ((:self t :responseStatus "declined"))) occurrences)
      (should-not (plist-get (my/org-availability-preview--build (list event) occurrences) :proposed)))))

(ert-deftest my/availability-preview-keeps-conflicted-personal-times-out ()
  (my/availability-test-source event "calendar-personal.org"
    (org-entry-put nil "GCAL_AUTO_CONFLICT" "Different edits")
    (should-not (plist-get (my/org-availability-preview--build (list event) (make-hash-table)) :proposed))))

(ert-deftest my/availability-preview-collection-never-starts-a-sync-or-write ()
  (my/availability-test-source event "work.org"
    (cl-letf (((symbol-function 'my/org-file) (lambda (name) (expand-file-name name "/disposable/org/")))
              ((symbol-function 'get-file-buffer) (lambda (_) nil))
              ((symbol-function 'file-readable-p) (lambda (_) t))
              ((symbol-function 'my/org-quietly) (lambda (fn &rest args) (apply fn args)))
              ((symbol-function 'my/org-calendar-view--org-events) (lambda (&rest _) (list event)))
              ((symbol-function 'my/org-calendar-view--occurrences) (lambda (&rest _) nil))
              ((symbol-function 'my/org-calendar-repeat--effective-events) (lambda () nil))
              ((symbol-function 'my/org-work-calendar--request) (lambda (&rest _) (ert-fail "Preview requested native access")))
              ((symbol-function 'make-process) (lambda (&rest _) (ert-fail "Preview launched a process")))
              ((symbol-function 'write-region) (lambda (&rest _) (ert-fail "Preview wrote a file")))
              ((symbol-function 'save-buffer) (lambda (&rest _) (ert-fail "Preview saved a buffer"))))
      (should (= 1 (length (plist-get (my/org-availability-preview--collect 1 200) :proposed)))))))

(ert-deftest my/availability-preview-does-not-use-unsaved-source-files ()
  (my/availability-test-source event "work.org"
    (let ((source-buffer (current-buffer)))
      (cl-letf (((symbol-function 'my/org-file) (lambda (name) (expand-file-name name "/disposable/org/")))
                ((symbol-function 'get-file-buffer) (lambda (file) (when (string-suffix-p "/work.org" file) source-buffer)))
                ((symbol-function 'file-readable-p) (lambda (_) nil))
                ((symbol-function 'my/org-quietly) (lambda (fn &rest args) (apply fn args)))
                ((symbol-function 'my/org-calendar-view--org-events)
                 (lambda (&rest _) (should-not (member "work.org" my/org-calendar-view--files)) nil)))
        (let ((plan (my/org-availability-preview--collect 1 200)))
          (should (plist-get plan :warnings)) (should-not (plist-get plan :proposed)))))))

(ert-deftest my/availability-preview-loads-occurrence-overrides-after-cache-initialization ()
  (my/availability-test-source event "calendar-personal.org"
    (setf (org-timegrid-event-source event)
          (plist-put (org-timegrid-event-source event) :occurrence "first"))
    (let (initialized)
      (cl-letf (((symbol-function 'my/org-file) (lambda (name) (expand-file-name name "/disposable/org/")))
                ((symbol-function 'get-file-buffer) (lambda (_) nil))
                ((symbol-function 'file-readable-p) (lambda (_) t))
                ((symbol-function 'my/org-quietly) (lambda (fn &rest args) (apply fn args)))
                ((symbol-function 'my/org-calendar-view--org-events) (lambda (&rest _) nil))
                ((symbol-function 'my/org-calendar-view--occurrences)
                 (lambda (&rest _) (setq initialized t) (list event)))
                ((symbol-function 'my/org-calendar-repeat--effective-events)
                 (lambda () (should initialized) '((:id "first" :transparency "transparent")))))
        (let ((plan (my/org-availability-preview--collect 1 200)))
          (should-not (plist-get plan :proposed))
          (should (= 1 (alist-get 'free (plist-get plan :skipped)))))))))

(ert-deftest my/availability-preview-all-mutation-entry-points-refuse ()
  (dolist (function (list (org-timegrid-backend-create-function my/org-availability-preview--backend)
                          (org-timegrid-backend-update-function my/org-availability-preview--backend)
                          (org-timegrid-backend-delete-function my/org-availability-preview--backend)
                          (org-timegrid-backend-delete-entry-function my/org-availability-preview--backend)
                          (org-timegrid-backend-read-entry-function my/org-availability-preview--backend)
                          (org-timegrid-backend-read-timestamp-function my/org-availability-preview--backend)
                          (org-timegrid-backend-undo-function my/org-availability-preview--backend)))
    (should-error (funcall function) :type 'user-error)))

(ert-deftest my/availability-preview-timestamp-uses-local-civil-minutes ()
  (let ((minute (+ (* 1440 (calendar-absolute-from-gregorian '(11 3 2026))) 570)))
    (should (equal "2026-11-03 09:30" (my/org-availability-preview--stamp minute)))))
