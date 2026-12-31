(in-package :polaroid)

;;;; Parts of Lisp a program can promise not to use.  Reachability will not
;;;; find these: an error anywhere leads to the debugger, the debugger reads
;;;; and evaluates, and the evaluator needs every macro there is.  So each is
;;;; an option to DELIVER, as it is in LispWorks, and the promise is checked
;;;; only by the program failing, with a message that names the option, if
;;;; it breaks it.

(defun gone (what option)
  "A function to put in place of one removed at delivery: called, it says
what is missing and which option to DELIVER would have kept it."
  (lambda (&rest arguments)
    (declare (ignore arguments))
    (error "~a is not in this program: it was delivered with ~s NIL."
           what option)))

(defun replace-functions (names replacement)
  "Give each function named in NAMES, a list of (PACKAGE NAME), the
definition REPLACEMENT returns for it, if this SBCL has such a function."
  (sb-ext:without-package-locks
    (loop for (package name) in names
          do (multiple-value-bind (symbol found)
                 (and (find-package package) (find-symbol name package))
               (when (and found (fboundp symbol) (not (macro-function symbol)))
                 (setf (fdefinition symbol) (funcall replacement symbol)))))))

;;;; Without a debugger an error nothing handles is reported and ends the
;;;; program, as it does under --disable-debugger, but without the debugger
;;;; being there to be disabled.

(defun report-and-exit (condition)
  "What INVOKE-DEBUGGER becomes: the hooks the standard promises, then the
condition on *ERROR-OUTPUT*, then exit with status 1."
  (let ((hook *debugger-hook*))
    (when hook
      (let ((*debugger-hook* nil))
        (funcall hook condition hook))))
  (let ((hook sb-ext:*invoke-debugger-hook*))
    (when hook
      (let ((sb-ext:*invoke-debugger-hook* nil))
        (funcall hook condition hook))))
  (ignore-errors
   (format *error-output* "~&Unhandled ~a: ~a~%" (type-of condition) condition)
   (finish-output *error-output*))
  (sb-ext:exit :code 1 :abort t))

(defun report-break (&optional (control "Break") &rest arguments)
  "What BREAK becomes: say so and go on."
  (ignore-errors
   (format *error-output* "~&~?~%" control arguments)
   (finish-output *error-output*))
  nil)

(defun remove-debugger ()
  (setf *debugger-hook* nil
        sb-ext:*invoke-debugger-hook* nil)
  (sb-ext:without-package-locks
    (setf (fdefinition 'invoke-debugger) #'report-and-exit
          (fdefinition 'break) #'report-break))
  ;; *BREAK-ON-SIGNALS* enters the debugger from SIGNAL.
  (replace-functions '(("SB-KERNEL" "MAYBE-BREAK-ON-SIGNAL"))
                     (constantly #'do-nothing)))

;;;; Without an evaluator there is no EVAL, no COMPILE, no LOAD of source,
;;;; and so nothing left to expand a macro for: every macro goes too, with
;;;; the tables that say how to expand SETF places and FORMAT directives.
;;;;
;;;; That limits CLOS.  Meeting a combination of methods it has no code for,
;;;; CLOS writes the code as a form, expands the macros in it, and looks for
;;;; a generator for the result; with a compiler it compiles what it does
;;;; not find, without one it interprets it.  Without macros it cannot get
;;;; as far as looking, and fails with "illegal function call in method
;;;; body".  What was worked out at delivery still works: a few classes and
;;;; generic functions used in the ordinary way.  A program that leans on
;;;; CLOS, a web server on Hunchentoot for one, does not start.

(defparameter *evaluator-entries*
  '(("COMMON-LISP" "EVAL")
    ("COMMON-LISP" "COMPILE")
    ("SB-INT" "SIMPLE-EVAL-IN-LEXENV")
    ("SB-IMPL" "%SIMPLE-EVAL")
    ("SB-C" "COMPILE-IN-LEXENV")
    ("SB-C" "EVAL-WITH-COMPILE-IN-LEXENV")
    ("SB-EVAL" "EVAL-IN-ENVIRONMENT")
    ("SB-EVAL" "EVAL-IN-NATIVE-ENVIRONMENT")
    ("SB-INT" "LOAD-AS-SOURCE")
    ;; Compiled files could be loaded without an evaluator, but a program
    ;; that evaluates nothing is not one that loads code.
    ("COMMON-LISP" "LOAD")
    ("SB-FASL" "LOAD-AS-FASL"))
  "The ways into evaluation from the rest of the system.")

(defparameter *expansion-metadata*
  '((:setf :expander) (:function :compiler-macro-function)
    (:function :inlining-data) (:function :source-transform))
  "What is recorded about a name for the sake of expanding forms that use
it.")

(defun decision-tree-if-ready (decide)
  "A function to put in place of DECIDE, by which CLOS chooses to dispatch a
generic function through a decision tree, generated for its methods as they
stand, rather than through a table.  The trees are generated ahead, while
there is a compiler; but a shake since may have taken methods away, and the
tree for what is left is another tree.  Without an evaluator none can be
generated, so there CLOS is to choose a tree only where the tree is to be
had.  SBCL 2.5.10 calls OUTPUT-STREAM-P, generic there, as it starts with no
terminal to open; the methods for streams that are classes were gone, the
tree for the one method left had never been made, and the program ended
before its first line."
  (lambda (generic-function &rest more)
    (and (apply decide generic-function more)
         (handler-case (progn (sb-pcl::get-dispatch-function generic-function) t)
           (error () nil)))))

(defun remove-evaluator ()
  "Take out EVAL and what serves it.  Returns the number of macros removed."
  (replace-functions *evaluator-entries*
                     (lambda (symbol) (gone symbol :eval)))
  (let ((decide (internal "USE-DISPATCH-DFUN-P" "SB-PCL")))
    (when (and decide (fboundp decide))
      (sb-ext:without-package-locks
        (setf (fdefinition decide) (decision-tree-if-ready (fdefinition decide))))))
  ;; The interpreter itself: nothing enters it now.
  (let ((interpreter (find-package "SB-EVAL")))
    (when interpreter
      (sb-ext:without-package-locks
        (do-symbols (symbol interpreter)
          (when (and (eq (symbol-package symbol) interpreter)
                     (fboundp symbol)
                     (not (macro-function symbol))
                     (not (special-operator-p symbol))
                     (not (eq (fdefinition symbol)
                              (fdefinition 'sb-int:simple-eval-in-lexenv))))
            (unless (member (symbol-name symbol)
                            '("EVAL-IN-ENVIRONMENT" "EVAL-IN-NATIVE-ENVIRONMENT")
                            :test #'string=)
              (fmakunbound symbol)))))))
  (let ((kinds (known-info-kinds *expansion-metadata*)))
    (dolist (name (metadata-names))
      (clear-info-kinds kinds name)))
  (let ((expanders (internal "*FORMAT-DIRECTIVE-EXPANDERS*" "SB-FORMAT")))
    (when (and expanders (boundp expanders) (simple-vector-p (value-of expanders)))
      (fill (value-of expanders) nil)))
  (let ((macros '()))
    (do-all-symbols (symbol)
      (when (and (macro-function symbol)
                 (not (special-operator-p symbol)))
        (pushnew symbol macros)))
    (sb-ext:without-package-locks
      (dolist (symbol macros)
        (fmakunbound symbol)))
    (length macros)))
