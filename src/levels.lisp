(in-package :polaroid)

;;;; Levels, and second thoughts.
;;;;
;;;; DELIVER takes a level from 0 to 5, each removing what the one before
;;;; did and something more, and each asking more of the program:
;;;;
;;;;   0  nothing; the image is saved as it is
;;;;   1  what nothing refers to, docstrings, where definitions came from
;;;;   2  function names, character encodings and character names
;;;;   3  the compiler
;;;;   4  the evaluator and the debugger
;;;;   5  CLOS
;;;;
;;;; A level is a set of defaults: each thing it removes is also an option,
;;;; and an option given outright wins.
;;;;
;;;; Whether a program can do without the compiler, the evaluator or CLOS is
;;;; partly visible in the image.  If code of the program's, still alive
;;;; after a first shake, calls COMPILE, the program presumably compiles; if
;;;; it has classes, it needs CLOS.  So what a level would remove is checked
;;;; against what the program is seen to use, and kept if it is used, with a
;;;; line to say so and why.  What was asked for by its own option is done
;;;; as asked, with a line to say what was seen; except CLOS, which a program
;;;; with classes cannot be delivered without at all.  What CLOS knows of
;;;; structures' slots, which level 4 forgets, is kept the same way for a
;;;; program that asks classes for their slots.
;;;;
;;;; Seeing is not proof either way.  A library may call EVAL on a path the
;;;; program never takes, and is then kept for nothing: say :EVAL NIL.  And a
;;;; program may find EVAL by name at run time, which nothing here sees.

(defun program-origin-p (origin own)
  "True if ORIGIN, the (FILE . NAME) recorded for some code, is of a file of
the program's or of a library's: not one of SBCL's, not one of polaroid's,
whose directory is OWN, and not unknown."
  (let ((file (car origin)))
    (and (stringp file)
         (plusp (length file))
         (string/= file "?")
         (not (eql 0 (search "SYS:" file)))
         (not (and own (eql 0 (search own file)))))))

(defun own-source-directory ()
  "The directory polaroid's own code came from, as its origins have it."
  (let* ((code (function-code #'own-source-directory))
         (origin (and code *code-origins* (gethash code *code-origins*)))
         (file (car origin)))
    (and (stringp file)
         (let ((slash (position #\/ file :from-end t)))
           (and slash (subseq file 0 (1+ slash)))))))

(defun program-callers (names)
  "The calls the program makes to the functions named in NAMES, a list of
(PACKAGE NAME): a list of (CALLED CALLER), the caller as a string.  Needs
*CODE-ORIGINS*, and means most after a shake, when what is in it is alive."
  (let ((cells (loop for (package name) in names
                     for symbol = (and (find-package package) (find-symbol name package))
                     for cell = (and symbol (sb-int:find-fdefn symbol))
                     when cell collect cell))
        (own (own-source-directory))
        (found '()))
    (when *code-origins*
      (maphash (lambda (code origin)
                 (when (program-origin-p origin own)
                   (dolist (cell (called-cells code))
                     (when (member cell cells :test #'eq)
                       (pushnew (list (sb-kernel:fdefn-name cell) (cdr origin))
                                found :test #'equal)))))
               *code-origins*))
    found))

(defparameter *compiling* '(("COMMON-LISP" "COMPILE") ("COMMON-LISP" "COMPILE-FILE"))
  "Calling these is compiling.")

(defparameter *evaluating*
  '(("COMMON-LISP" "EVAL") ("COMMON-LISP" "LOAD")
    ("COMMON-LISP" "MACROEXPAND") ("COMMON-LISP" "MACROEXPAND-1"))
  "Calling these needs the evaluator or the macros that go with it.")

(defparameter *asking-for-slots*
  '(("SB-MOP" "CLASS-SLOTS") ("SB-MOP" "CLASS-DIRECT-SLOTS"))
  "Calling these is asking a class what slots it has, and the class may be a
structure's: pattern matchers and serializers do.")

(defun reconsider-structure-slots ()
  "True, with a line to say why, if the program is seen to ask classes for
their slots, and so should be left what CLOS knows of structures'."
  (let ((asking (program-callers *asking-for-slots*)))
    (when asking
      (format t "~&; polaroid: kept what CLOS knows of structures' slots: ~a~%"
              (calls-phrase asking))
      (finish-output)
      t)))

(defun clos-uses ()
  "What the program has of CLOS's: its classes and generic functions that
are not SBCL's, as a list of strings."
  (multiple-value-bind (generic-functions classes) (all-metaobjects)
    (append
     (loop for class in classes
           for name = (class-name class)
           when (and (typep class 'standard-class)
                     (symbolp name)
                     (not (sbcl-package-p (symbol-package name))))
             collect (format nil "the class ~s" name))
     (loop for generic-function in generic-functions
           for symbol = (function-name-symbol
                         (sb-mop:generic-function-name generic-function))
           when (and symbol (not (sbcl-package-p (symbol-package symbol))))
             collect (format nil "the generic function ~s"
                             (sb-mop:generic-function-name generic-function))))))

(defun some-of (things)
  "THINGS, a list of strings, as a phrase that names the first two."
  (let ((count (length things)))
    (cond ((= count 1) (first things))
          ((= count 2) (format nil "~a and ~a" (first things) (second things)))
          (t (format nil "~a and ~a, and ~d more"
                     (first things) (second things) (- count 2))))))

(defun calls-phrase (calls)
  (some-of (loop for (called caller) in calls
                 collect (format nil "~a calls ~a" caller called))))

(defun reconsider (compiler eval clos compiler-given eval-given clos-given)
  "Check a delivery's choices about the compiler, the evaluator and CLOS
against what the program is seen to use, as described above.  Each of the
first three arguments says whether to keep the thing, and each of the last
three whether that was asked for outright.  Returns the three choices,
perhaps changed.  To be called after a first shake."
  (let ((compiling (program-callers *compiling*))
        (evaluating (program-callers *evaluating*))
        (uses (clos-uses))
        (obstacles (clos-obstacles)))
    (flet ((kept (what why)
             (format t "~&; polaroid: kept ~a: ~a~%" what why))
           (as-asked (what why)
             (format t "~&; polaroid: delivering without ~a as asked, though ~a~%" what why)))
      (when (and (not compiler) compiling)
        (cond (compiler-given
               (as-asked "the compiler" (calls-phrase compiling)))
              (t
               (kept "the compiler" (calls-phrase compiling))
               (setf compiler t eval t clos t))))
      (unless compiler
        (when (and (not clos) obstacles)
          (cond (clos-given
                 (error "This program cannot be delivered with :CLOS NIL.  It has ~a."
                        (some-of obstacles)))
                (t
                 (kept "CLOS" (format nil "the program has ~a" (some-of obstacles)))
                 (setf clos t))))
        (when (not eval)
          (let ((why (cond (evaluating (calls-phrase evaluating))
                           ((and clos uses)
                            (format nil "the program has ~a, and CLOS expands ~
                                         macros to combine methods it has not met"
                                    (some-of uses))))))
            (when why
              (cond (eval-given (as-asked "the evaluator" why))
                    (t (kept "the evaluator" why)
                       (setf eval t)))))))
      (finish-output)
      (values compiler eval clos))))
