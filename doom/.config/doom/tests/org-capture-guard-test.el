;;; org-capture-guard-test.el --- Capture recovery regressions -*- lexical-binding: t; -*-
;; Run: emacs -Q --batch -l tests/org-capture-guard-test.el -f ert-run-tests-batch-and-exit

(require 'ert)
(require 'cl-lib)
(require 'org-capture)
(require 'org-protocol)
(load (expand-file-name "../lisp/org-capture-guard.el"
                        (file-name-directory load-file-name)) nil t)

(defvar server--process-filter-active)

(defmacro my/org-capture-test--with-request (&rest body)
  "Run BODY with an isolated capture state and a manually fired timer."
  (declare (indent 0))
  `(let ((my/org-capture--pending nil)
         (my/org-capture--opening nil)
         (my/org-capture--starting nil)
         (server--process-filter-active nil)
         callback)
     (cl-letf (((symbol-function 'run-at-time)
                (lambda (_time _repeat function &rest args)
                  (setq callback (lambda () (apply function args)))))
               ((symbol-function 'minibuffer-depth) (lambda () 0))
               ((symbol-function 'get-buffer-window) (lambda (&rest _) nil)))
       ,@body)))

(ert-deftest my/org-capture-request-returns-before-prompting ()
  (my/org-capture-test--with-request
    (let (started)
      (should (eq 'scheduled (my/org-capture--request (lambda () (setq started t)))))
      (should-not started)
      (should my/org-capture--pending)
      (funcall callback)
      (should started)
      (should-not my/org-capture--pending))))

(ert-deftest my/org-capture-request-refuses-duplicates ()
  (my/org-capture-test--with-request
    (let ((count 0))
      (my/org-capture--request (lambda () (cl-incf count)))
      (should (eq 'busy (my/org-capture--request (lambda () (ert-fail "Duplicate")))))
      (funcall callback)
      (should (= count 1)))))

(ert-deftest my/org-capture-request-waits-for-a-slow-server-filter ()
  (my/org-capture-test--with-request
    (let (started)
      (my/org-capture--request (lambda () (setq started t)))
      (let ((server--process-filter-active t))
        (funcall callback))
      (should-not started)
      (should my/org-capture--pending)
      (funcall callback)
      (should started)
      (should-not my/org-capture--pending))))

(ert-deftest my/org-capture-request-refuses-a-minibuffer ()
  (my/org-capture-test--with-request
    (cl-letf (((symbol-function 'minibuffer-depth) (lambda () 1)))
      (should (eq 'busy (my/org-capture--request #'ignore)))
      (should-not callback))))

(ert-deftest my/org-capture-request-refuses-a-visible-menu ()
  (my/org-capture-test--with-request
    (cl-letf (((symbol-function 'get-buffer-window) (lambda (&rest _) 'menu-window)))
      (should (eq 'busy (my/org-capture--request #'ignore)))
      (should-not callback))))

(ert-deftest my/org-capture-request-refuses-a-draft-even-in-another-buffer ()
  (my/org-capture-test--with-request
    (with-temp-buffer
      (setq-local org-capture-mode t)
      (should (eq 'busy (my/org-capture--request #'ignore)))
      (should-not callback))))

(ert-deftest my/org-capture-request-rechecks-before-opening ()
  (my/org-capture-test--with-request
    (my/org-capture--request (lambda () (ert-fail "Prompt opened after scheduling")))
    (cl-letf (((symbol-function 'minibuffer-depth) (lambda () 1)))
      (funcall callback))
    (should-not my/org-capture--pending)))

(ert-deftest my/org-capture-request-does-not-suppress-quitting ()
  (my/org-capture-test--with-request
    (let ((inhibit-quit t) ran)
      (my/org-capture--request
       (lambda ()
         (setq ran t)
         (should-not inhibit-quit)
         (signal 'quit nil)))
      (funcall callback)
      (should ran)
      (should-not my/org-capture--pending)
      (should-not my/org-capture--opening))))

(ert-deftest my/org-capture-request-can-retry-after-error ()
  (my/org-capture-test--with-request
    (my/org-capture--request (lambda () (error "Disposable failure")))
    (funcall callback)
    (should-not my/org-capture--pending)
    (should-not my/org-capture--opening)
    (should (eq 'scheduled (my/org-capture--request #'ignore)))))

(ert-deftest my/org-capture-request-clears-pending-if-scheduling-fails ()
  (my/org-capture-test--with-request
    (cl-letf (((symbol-function 'run-at-time) (lambda (&rest _) (error "No timer"))))
      (should-error (my/org-capture--request #'ignore))
      (should-not my/org-capture--pending))))

(ert-deftest my/org-capture-frame-preserves-browser-callback-and-arguments ()
  (my/org-capture-test--with-request
    (let (seen)
      (let ((+org-capture-fn (lambda () 'browser-url)))
        (my/org-capture--frame-a
         (lambda (&rest args)
           (setq seen (list (funcall +org-capture-fn) args)))
         "initial text" "n"))
      (let ((+org-capture-fn #'ignore))
        (funcall callback))
      (should (equal seen '(browser-url ("initial text" "n")))))))

(ert-deftest my/org-capture-request-refuses-reentry-during-frame-setup ()
  (my/org-capture-test--with-request
    (my/org-capture--request
     (lambda ()
       (should (eq 'busy (my/org-capture--request (lambda () (ert-fail "Nested frame")))))))
    (funcall callback)))

(ert-deftest my/org-capture-start-refuses-recursive-captures ()
  (my/org-capture-test--with-request
    (my/org-capture--start-a
     (lambda ()
       (should-error (my/org-capture--start-a #'ignore) :type 'user-error)))
    (should-not my/org-capture--starting)))

(ert-deftest my/org-capture-start-clears-state-after-quit ()
  (my/org-capture-test--with-request
    (condition-case nil
        (my/org-capture--start-a (lambda () (signal 'quit nil)))
      (quit nil))
    (should-not my/org-capture--starting)
    (should (eq 'again (my/org-capture--start-a (lambda () 'again))))))

(ert-deftest my/org-capture-protocol-defers-before-mutating-link-state ()
  (my/org-capture-test--with-request
    (let ((server--process-filter-active t) seen)
      (should-not
       (my/org-capture--protocol-a (lambda (info) (setq seen info)) '(:url "https://example.org")))
      (should-not seen)
      (let ((server--process-filter-active nil))
        (funcall callback))
      (should (equal seen '(:url "https://example.org"))))))

(ert-deftest my/org-capture-protocol-refuses-without-mutating-link-state ()
  (my/org-capture-test--with-request
    (let ((my/org-capture--starting t))
      (should-not (my/org-capture--protocol-a (lambda (&rest _) (ert-fail "Link changed")) "url"))
      (should-not callback))))

(ert-deftest my/org-capture-guard-installation-is-idempotent ()
  (should (advice-member-p #'my/org-capture--frame-a '+org-capture/open-frame))
  (should (advice-member-p #'my/org-capture--start-a 'org-capture))
  (should (advice-member-p #'my/org-capture--protocol-a 'org-protocol-capture)))
