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
;;;;
;;;; Nothing else about the build changes.  DELIVER-OP is a PROGRAM-OP, and
;;;; what a system definition has arranged for PROGRAM-OP holds for it: an
;;;; image that was to be saved compressed is delivered compressed.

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

(defmethod asdf:perform :around ((operation deliver-op) (system asdf:system))
  ;; The image is saved by the method for IMAGE-OP: ASDF's, or the one a
  ;; system definition has put in its place, as those do that want the
  ;; image compressed:
  ;;
  ;;   #+sb-core-compression
  ;;   (defmethod asdf:perform ((o asdf:image-op) (c asdf:system))
  ;;     (uiop:dump-image (asdf:output-file o c) :executable t :compression t))
  ;;
  ;; Either ends in UIOP:DUMP-IMAGE, which runs the hooks a program expects
  ;; to have run and then calls SAVE-LISP-AND-DIE.  That call is the one
  ;; taken over here, so that all of the above goes on as it would have, and
  ;; what was asked of the save is asked of the delivery.
  (let ((path (asdf:output-file operation system))
        (arguments (deliver-arguments system)))
    (unless (asdf/system:component-entry-point system)
      (error "~a has no :ENTRY-POINT to deliver a program for."
             (asdf:component-name system)))
    (ensure-directories-exist path)
    (sb-int:encapsulate
     'sb-ext:save-lisp-and-die 'deliver
     (lambda (save path &key toplevel compression &allow-other-keys)
       (declare (ignore save))
       ;; DELIVER saves images of its own.
       (sb-int:unencapsulate 'sb-ext:save-lisp-and-die 'deliver)
       (apply #'deliver path (or toplevel #'uiop:restore-image)
              ;; The first occurrence of a key counts: :COMPRESSION among
              ;; the system's options overrides the method's.
              (append arguments (list :compression compression)))))
    (unwind-protect (call-next-method)
      (sb-int:unencapsulate 'sb-ext:save-lisp-and-die 'deliver))
    (error "Performing ~s on ~a did not save an image, so there was nothing ~
            to deliver."
           (type-of operation) (asdf:component-name system))))
