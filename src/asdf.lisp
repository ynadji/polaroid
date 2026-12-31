(in-package :polaroid)

;;;; Delivering from a system definition.
;;;;
;;;; ASDF makes an executable of a system whose definition says
;;;;
;;;;   :build-operation "program-op"
;;;;   :build-pathname "bin/my-program"
;;;;   :entry-point "my-program:main"
;;;;
;;;; when asked to (ASDF:MAKE "my-program"): it loads the system and saves
;;;; the image, to start in the entry point.  DELIVER-OP is that operation
;;;; with the image delivered by polaroid instead of saved as it is:
;;;;
;;;;   (defsystem "my-program"
;;;;     :defsystem-depends-on ("polaroid")
;;;;     :class "polaroid:system"
;;;;     :build-operation "polaroid:deliver-op"
;;;;     :build-pathname "bin/my-program"
;;;;     :entry-point "my-program:main"
;;;;     :deliver (:level 3 :keep-packages ("MY-PROGRAM"))
;;;;     ...)
;;;;
;;;; :DELIVER holds DELIVER's arguments after the first two.  The class is
;;;; only there to take it; without it, and so without :CLASS, DELIVER's
;;;; defaults apply.
;;;;
;;;; The delivered program starts as one made by PROGRAM-OP does, through
;;;; UIOP:RESTORE-IMAGE: restore hooks run, the entry point is called, and
;;;; the program exits with status 0 if it returned true and 1 if not.

(defclass system (asdf:system)
  ((deliver :initarg :deliver :initform '() :reader system-deliver-options
            :documentation "Arguments for DELIVER after the path and the
top-level function, as a property list."))
  (:documentation "A system that says how polaroid is to deliver it."))

(defclass deliver-op (asdf:program-op) ()
  (:documentation "Make an executable of a system and what it depends on, as
ASDF:PROGRAM-OP does, delivered by polaroid."))

(defvar *deliver-options* '()
  "Arguments for DELIVER that come before a system's own when DELIVER-OP is
performed, and so override them: bind it around ASDF:MAKE to deliver a system
another way for once, with a census or at another level.")

(defun named-symbols (designators)
  "The symbols DESIGNATORS name.  A system definition is read before the
system's packages exist, so there a symbol to keep is written as a string,
\"IRONCLAD:SHA256\"; here it is read."
  (loop for designator in designators
        collect (etypecase designator
                  (symbol designator)
                  (string (with-standard-io-syntax
                            (let ((*read-eval* nil))
                              (read-from-string designator)))))))

(defun deliver-arguments (system)
  "What to call DELIVER with for SYSTEM after the path and the top-level
function."
  (let ((options (copy-list (append *deliver-options*
                                    (and (typep system 'system)
                                         (system-deliver-options system))))))
    ;; The first occurrence of a key is the one that counts.
    (loop for tail on options by #'cddr
          when (member (car tail) '(:keep-symbols :undefine))
            do (setf (cadr tail) (named-symbols (cadr tail))))
    options))

(defmethod asdf:perform ((operation deliver-op) (system asdf:system))
  (let ((path (asdf:output-file operation system)))
    (unless (asdf/system:component-entry-point system)
      (error "~a has no :ENTRY-POINT to deliver a program for."
             (asdf:component-name system)))
    (ensure-directories-exist path)
    ;; What UIOP:DUMP-IMAGE does before it saves.  PROGRAM-OP's own :BEFORE
    ;; method has set the entry point.
    (setf uiop/image:*image-dumped-p* :executable
          uiop/image::*image-restored-p* :in-regress)
    (uiop:standard-eval-thunk uiop/image:*image-postlude*)
    (uiop/image:call-image-dump-hook)
    (setf uiop/image::*image-restored-p* nil)
    (apply #'deliver (namestring path) #'uiop:restore-image
           (deliver-arguments system))))
