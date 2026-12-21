;; Let Emacs prompt for GPG passphrases in its own minibuffer. Other clients
;; continue using the configured pinentry program.
(setq epa-pinentry-mode 'loopback)

;; Workflow map
;;
;; Storage model (from the original External Brain index and its successor
;; notes):
;;   external-brain/agenda   captures to refine, current actions and their history
;;   external-brain/logs     time-bound work evidence for stand-ups/reviews
;;   external-brain/journal  chronological personal context
;;   external-brain/notes    quick capture awaiting refinement
;;   hippocampus             durable, linked knowledge and Org-roam hub notes
;;   stdout/ideas/box        screened ideas ready for research or execution
;;   arcarius/ideas/box      retired briefs to search for related ideas
;;   stdout                  publishable output derived from the system
;;
;; Keep the decision in the brief and its next action in the agenda. Link the
;; two so completing a task doesn't bury the reason we took it on.
;;
;; Choose a template in `M-x org-capture'.
;;   n    transient note -> external-brain/notes/<year>/index.org :: INBOX
;;   i    personal idea -> external-brain/agenda/index.org :: PARKING LOT
;;   j    journal entry -> external-brain/journal/<year>/index.org
;;   t    personal task -> external-brain/agenda/index.org :: PARKING LOT
;;   w i  work idea -> external-brain/agenda/work.org :: PARKING LOT
;;   w n  work note -> external-brain/notes/<year>/work.org :: INBOX
;;   w t  work task -> external-brain/agenda/work.org :: PARKING LOT
;;   w l  completed-work log -> external-brain/logs/<year>/index.org
;;
;; A parked TODO is a reminder to refine the capture and file it where it
;; belongs. Decide whether to take on the work during review.
;; See hippocampus/notes/productivity/ideas-boxes.org.
;;
;; Choose a view in `M-x org-agenda'.
;;   o  overview across deadlines, priorities, projects, WAIT, and MAYBE
;;   w  active work projects from agenda/work.org
;;   p  active personal projects from agenda/index.org
;;   f  the Someday/Maybe backlog
;;   r  weekly review of captures, projects and links across the three areas

;; Org mode and the gang {{
(setq org-base-directory "~/Workspace/org-mode"
      org-directory (expand-file-name "external-brain" org-base-directory)
      org-roam-directory (expand-file-name "hippocampus" org-base-directory)

      org-blank-before-new-entry '((heading . always)
                                   (plain-list-item . always))
      org-cycle-separator-lines 1

      ;; Org Capture
      +org-capture-timestamp-format "<%F %a %H:%M>"
      +org-capture-work-todo-file (expand-file-name "agenda/work.org"
                                                    org-directory)
      +org-capture-personal-todo-file (expand-file-name "agenda/index.org"
                                                        org-directory)
      ;; Doom Emacs variables with custom values
      +org-capture-todo-file "agenda/captured.org"
      +org-capture-projects-file "projects/captured.org")

;; A daemon can outlive the year. Doom needs filenames during startup, while
;; Org can resolve the same paths again when we capture the first January note.
(defun mc/org-refresh-capture-defaults ()
  "Keep Doom's note and journal paths in sync with the current year."
  (setq +org-capture-notes-file (format-time-string "notes/%Y/index.org")
        org-default-notes-file (expand-file-name +org-capture-notes-file org-directory)
        +org-capture-journal-file (expand-file-name (format-time-string "journal/%Y/index.org")
                                                   org-directory)))

(mc/org-refresh-capture-defaults)

(defun mc/org-capture-year-file (target)
  "Resolve TARGET for this capture and create only its parent directory."
  (mc/org-refresh-capture-defaults)
  (let ((file (pcase target
                ('notes org-default-notes-file)
                ('journal +org-capture-journal-file)
                (_ (expand-file-name (format-time-string target) org-directory)))))
    (make-directory (file-name-directory file) t)
    file))

(setq org-journal-dir (expand-file-name "journal" org-directory)
      org-journal-file-format "%Y/index.org"
      org-journal-file-type 'yearly
      org-journal-date-format "%A, %d %B %Y %Z")

;; Org Agenda and Super Agenda tuning {{
(use-package! org-super-agenda
  :commands (org-super-agenda-mode))
(after! org-agenda (org-super-agenda-mode))

;; TODO is actionable now, MAYBE belongs to a future review, and WAIT requires
;; external input. PROJECT groups related work. The gotd tag highlights the
;; day's primary outcome. Discard hidden examples before any group claims them.
(after! org (setq org-todo-keywords (append '((sequence "TODO(t)" "MAYBE(m)" "WAIT(w)" "|" "DONE(d)"))
                                            org-todo-keywords)
                  org-todo-keyword-faces '(("TODO" . org-todo)
                                           ("MAYBE" . org-todo)
                                           ("WAIT" . org-warning)
                                           ("KILL" . error)
                                           ("DONE" . org-done))))

(setq org-agenda-files (let ((agenda-directory (expand-file-name "agenda" org-directory)))
                         (when (file-directory-p agenda-directory)
                           (directory-files-recursively agenda-directory "\\.org$")))
      org-agenda-skip-scheduled-if-done t
      org-agenda-skip-deadline-if-done t
      org-agenda-include-deadlines t
      org-agenda-compact-blocks t)

(defun mc/org-parking-lot-item-p (item)
  "Return non-nil when agenda ITEM is under a top-level PARKING LOT."
  (when-let* ((marker (org-find-text-property-in-string 'org-marker item)))
    (org-with-point-at marker
      (equal (car (org-get-outline-path)) "PARKING LOT"))))

(setq org-agenda-custom-commands
      '(("r" "Weekly review" mc/org-weekly-review "")
        ("o" "Overview"
         ((alltodo nil ((org-super-agenda-groups
                         '((:discard (:tag "hide"))
                           (:name "Overdue"
                            :deadline past
                            :face error
                            :order 0)
                           (:name "Goal of the Day"
                            :tag "gotd"
                            :order 1)
                           (:name "Due Today"
                            :deadline today
                            :order 3)
                           (:name "High Priority"
                            :priority "A"
                            :order 5)
                           (:name "Parking Lot"
                            :pred mc/org-parking-lot-item-p
                            :order 10)
                           (:name "Projects"
                            :auto-property "PROJECT"
                            :order 14)
                           (:name "Waiting"
                            :todo "WAIT"
                            :order 20)
                           (:name "Someday/Maybe"
                            :todo "MAYBE"
                            :order 90)))))))
        ("w" "On-going Work Projects"
         ((todo nil ((org-super-agenda-groups
                      '((:discard (:tag "hide"))
                        (:discard (:todo "MAYBE"))
                        (:discard (:not (:file-path "work.org")))
                        (:name "High Priority"
                         :priority "A")
                        (:name "Overdue"
                         :deadline past
                         :face error
                         :order 0)
                        (:name "On-going Projects"
                         :auto-parent)))))))
        ("p" "On-going Personal Projects"
         ((todo nil ((org-super-agenda-groups
                      '((:discard (:tag "hide"))
                        (:discard (:todo "MAYBE"))
                        (:discard (:not (:file-path "index.org")))
                        (:name "On-going Projects"
                         :auto-parent)))))))
        ("f" "Future (Someday/Maybe only)"
         ((todo nil ((org-super-agenda-groups
                      '((:discard (:tag "hide"))
                        (:discard (:not (:todo "MAYBE")))
                        (:name "On-going Projects"
                         :auto-property "PROJECT"
                         :order 10)))))))))
;; }} Org Agenda and Super Agenda tuning

;; A project brief can resolve an Org ID outside Hippocampus. Check the saved
;; files together during review so those links work without widening the graph.
(defun mc/org-review-files (directory)
  "List plain Org files under DIRECTORY, including older capture years."
  (when (file-directory-p directory)
    (directory-files-recursively directory "\\.org\\'")))

(defun mc/org-scan-review-file (file)
  "Collect IDs, link targets, references and open action lines from FILE."
  (with-temp-buffer
    (insert-file-contents file)
    (let ((org-inhibit-startup t)
          ids anchors links actions)
      (delay-mode-hooks (org-mode))
      (org-element-map (org-element-parse-buffer) '(node-property headline link)
        (lambda (element)
          (let ((line (line-number-at-pos (org-element-property :begin element))))
            (pcase (org-element-type element)
              ('node-property
               (let ((value (org-element-property :value element)))
                 (pcase (upcase (org-element-property :key element))
                   ("ID" (push (cons value line) ids))
                   ("CUSTOM_ID" (push (concat "#" value) anchors)))))
              ('headline
               (push (concat "*" (org-element-property :raw-value element)) anchors)
               (when (eq (org-element-property :todo-type element) 'todo)
                 (push line actions)))
              ('link
               (let ((type (org-element-property :type element))
                     (path (org-element-property :path element)))
                 (when (or (equal type "id")
                           (and (equal type "file") (string-suffix-p ".org" path)
                                (not (file-remote-p path))))
                   (push (list file line type path (org-element-property :search-option element))
                         links))))))))
      (list :ids ids :anchors anchors :links links :actions actions))))

(defun mc/org-review-link-issues (links ids anchors base)
  "Check LINKS against the ID and file indexes for the three areas under BASE."
  (let (issues)
    (pcase-dolist (`(,source ,line ,type ,path ,search) links)
      (if (equal type "id")
          (unless (gethash path ids)
            (push (list source line (concat "Unresolved ID " path)) issues))
        (let* ((target (expand-file-name path (file-name-directory source)))
               (targets (gethash target anchors 'unscanned)))
          (cond
           ((and (string-prefix-p base target) (not (file-exists-p target)))
            (push (list source line (concat "Missing file " path)) issues))
           ((and (not (eq targets 'unscanned)) search
                 (string-match-p "\\`[#*]" search) (not (member search targets)))
            (push (list source line (concat "Missing target " search)) issues))))))
    issues))

(defun mc/org-review-issues (files)
  "Report broken references, missing nodes and actions left in briefs in FILES."
  (require 'org-id)
  (let* ((base (file-name-as-directory (expand-file-name org-base-directory)))
         (briefs (concat base "stdout/ideas/box/"))
         (roam (file-name-as-directory org-roam-directory))
         (ids (make-hash-table :test 'equal))
         (anchors (make-hash-table :test 'equal))
         links issues)
    (dolist (file files)
      (let* ((scan (mc/org-scan-review-file file))
             (file-ids (plist-get scan :ids)))
        (puthash file (plist-get scan :anchors) anchors)
        (setq links (nconc (plist-get scan :links) links))
        (pcase-dolist (`(,id . ,line) file-ids)
          (when (gethash id ids)
            (push (list file line (concat "Duplicate ID " id)) issues))
          (puthash id file ids))
        (when (and (string-prefix-p roam file) (not file-ids))
          (push (list file 1 "No Org-roam node") issues))
        (when (string-prefix-p briefs file)
          (dolist (line (plist-get scan :actions))
            (push (list file line "Review action outside the agenda") issues)))))
    (nconc (nreverse issues) (mc/org-review-link-issues links ids anchors base))))

(defun mc/org-weekly-review (&optional _match)
  "Open the weekly review without changing a capture or promoting an idea."
  (interactive)
  (let* ((base (file-name-as-directory (expand-file-name org-base-directory)))
         (files (append (mc/org-review-files org-directory)
                        (mc/org-review-files org-roam-directory)
                        (mc/org-review-files (concat base "stdout"))))
         (issues (mc/org-review-issues files)))
    (pop-to-buffer "*Org weekly review*")
    (let ((inhibit-read-only t))
      (erase-buffer)
      (org-mode)
      (setq default-directory base)
      (insert "#+title: Weekly review\n\n"
              "[[file:hippocampus/notes/productivity/external-brain.org::*Weekly review][Review checklist]]\n\n"
              "* Process captures\n"
              "Refine each capture and move it to its destination or drop it.\n"
              "- [[file:external-brain/agenda/index.org::*PARKING LOT][Personal Parking Lot]]\n"
              "- [[file:external-brain/agenda/work.org::*PARKING LOT][Work Parking Lot]]\n")
      (dolist (file files)
        (let ((path (file-relative-name file base)))
          (when (string-prefix-p "external-brain/notes/" path)
            (insert (format "- [[file:%s][%s]]\n" path path)))))
      (insert "\n* Review projects and waiting items\n"
              "Use org-agenda o for the overview, p and w for active projects, f for later.\n"
              "Check the [[file:stdout/ideas/box/][Idea Box]] for decisions and "
              "[[file:hippocampus/notes/][Hippocampus]] for reusable explanations.\n\n"
              "* Check saved notes and links\n")
      (if issues
          (pcase-dolist (`(,file ,line ,reason) issues)
            (let ((path (file-relative-name file base)))
              (insert (format "- [[file:%s::%d][%s, line %d]] %s\n" path line path line reason))))
        (insert (format "No issues found in %d Org files.\n" (length files))))
      (goto-char (point-min))
      (set-buffer-modified-p nil)
      (setq buffer-read-only t))))

;; A capture date lets us sort the inbox without inventing a deadline.
(defun mc/org-capture-add-date-h ()
  "Add DATE property to the captured item."
  (interactive)
  (org-set-property "DATE" (format-time-string +org-capture-timestamp-format)))
(add-hook! 'org-capture-mode-hook #'mc/org-capture-add-date-h)

;; Journal entries and work logs share Org Journal's date format.
;; Follow the file+headline lookup in `org-capture-set-target-location' so
;; a second capture on the same day lands under the existing heading.
(defun mc/org-capture-find-time-heading ()
  "Move to the end of today's subtree, creating the heading if needed."
  (let ((search-for (format-time-string org-journal-date-format)))
    (goto-char (point-min))
    (unless (derived-mode-p 'org-mode)
      (error "Target buffer \"%s\" must use Org mode" (current-buffer)))

    (if (re-search-forward
         (format org-complex-heading-regexp-format (regexp-quote search-for))
         nil t)
        (goto-char (line-beginning-position))

      (goto-char (point-min))
      (insert "* " search-for "\n")
      (beginning-of-line 0)

      (org-set-property "CREATED" (format-time-string "%Y%m%d"))
      (org-set-property "DATE" (format-time-string "<%F %a>")))

    (org-end-of-subtree)))

(after! org
  (setq org-capture-templates
        (doct
         '(("Note" :keys "n"
            :file (lambda () (mc/org-capture-year-file 'notes))
            :headline "INBOX"
            :template "* %?\n%i\n%a"
            :prepend t)

           ("Idea (Parking Lot)" :keys "i"
            :file +org-capture-personal-todo-file
            :warn nil
            :headline "PARKING LOT"
            :template "** TODO Refine and file %?\n%i"
            :prepend t)

           ("Journal" :keys "j"
            :type plain
            :file (lambda () (mc/org-capture-year-file 'journal))
            :function mc/org-capture-find-time-heading
            :template "** %(format-time-string \"%H:%M\")\n%?"
            :prepend nil)

           ("Task (Parking Lot)" :keys "t"
            :file +org-capture-personal-todo-file
            :warn nil
            :headline "PARKING LOT"
            :template "** TODO Refine and file %?\n%^{PROJECT}p"
            :prepend t)

           ("Work" :keys "w"
            :children
            (("Idea (Parking Lot)" :keys "i"
              :file +org-capture-work-todo-file
              :warn nil
              :headline "PARKING LOT"
              :template "** TODO Refine and file %?\n%i"
              :prepend t)

             ("Note" :keys "n"
              :file (lambda () (mc/org-capture-year-file "notes/%Y/work.org"))
              :headline "INBOX"
              :template "* %?\n%i\n%a"
              :prepend t)

             ("Task (Parking Lot)" :keys "t"
              :file +org-capture-work-todo-file
              :warn nil
              :headline "PARKING LOT"
              :template "** TODO Refine and file %?\n%^{PROJECT}p"
              :prepend t)

             ;; Keep completed work in chronological order for the daily stand-up.
             ("Log" :keys "l"
              :type plain
              :file (lambda () (mc/org-capture-year-file "logs/%Y/index.org"))
              :function mc/org-capture-find-time-heading
              :template "** %(format-time-string \"%H:%M\")\n%?"
              :prepend nil)))))))
;; }} Org mode and the gang
