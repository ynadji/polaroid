;;;; Make a program of a library's test suite, to see whether the library
;;;; still works once everything its tests do not reach is gone.
;;;;
;;;;   SYSTEM=netaddr LEVEL=2 OUT=/path/to/binary RECORD=/path/to/record \
;;;;     sbcl --non-interactive --load library-tests.lisp
;;;;
;;;; The library is not changed and need not know about this.  ASDF is asked
;;;; what (asdf:test-system SYSTEM) would do; all of it but the tests
;;;; themselves is done here, and the program made does the rest: it calls
;;;; what the system's definition says performs TEST-OP.
;;;;
;;;; LEVEL is
;;;;   train   Run the tests here, in this image, and write to RECORD what
;;;;           they found by name and which systems they loaded as they ran.
;;;;           Nothing is saved.
;;;;   0       Save the program as it is, with SAVE-LISP-AND-DIE.
;;;;   1 to 5  Deliver it with polaroid at that level.
;;;;
;;;; A system definition calls its test framework through UIOP:SYMBOL-CALL,
;;;; and some suites read their cases from files: both find symbols by name,
;;;; which nothing in the image refers to.  What the training run found is
;;;; kept, as a program's author would keep it by hand.  And a definition
;;;; that loads its tests only when asked to run them would be loading them
;;;; into a delivered image; what the training run loaded is loaded here.
;;;;
;;;; With INSTALL=1, systems that are missing are fetched with Quicklisp.
;;;; With COMPRESSION=1 the program is saved compressed.

(require :asdf)

(defparameter *system* (or (uiop:getenv "SYSTEM") (error "Set SYSTEM.")))
(defparameter *level* (or (uiop:getenv "LEVEL") "2"))
(defparameter *out* (uiop:getenv "OUT"))
(defparameter *record* (or (uiop:getenv "RECORD") (error "Set RECORD.")))
(defparameter *install* (equal (uiop:getenv "INSTALL") "1"))
(defparameter *compression* (equal (uiop:getenv "COMPRESSION") "1"))
(defparameter *here* (make-pathname :name nil :type nil :defaults *load-truename*))

(unless (find-package "QUICKLISP")
  (let ((setup (merge-pathnames "quicklisp/setup.lisp" (user-homedir-pathname))))
    (when (probe-file setup)
      (load setup))))

(defun quickload (name)
  (uiop:symbol-call "QUICKLISP" "QUICKLOAD"
                    (string-downcase (princ-to-string name)) :silent t))

(defun load-it (name)
  (if (and *install* (find-package "QUICKLISP"))
      (quickload name)
      (asdf:load-system name)))

(defun test-actions ()
  "The (operation . system) pairs TEST-SYSTEM would perform TEST-OP on."
  (loop repeat 40
        do (handler-case
               (return
                 (remove-if-not
                  (lambda (action) (typep (car action) 'asdf:test-op))
                  (asdf/plan:plan-actions
                   (asdf:make-plan nil 'asdf:test-op (asdf:find-system *system*)))))
             (asdf:missing-component (condition)
               ;; A system the tests depend on is not here.
               (let ((missing (asdf/find-component:missing-requires condition)))
                 (unless (and *install* (find-package "QUICKLISP")
                              (typep missing '(or string symbol)))
                   (error condition))
                 (quickload missing))))
        finally (error "Could not work out what testing ~a would do." *system*)))

(defparameter *test-actions* (test-actions))

(dolist (action *test-actions*)
  (load-it (asdf:component-name (cdr action))))

;;; What an earlier training run loaded as it ran.
(defparameter *recorded*
  (and (not (equal *level* "train"))
       (probe-file *record*)
       (with-open-file (in *record*)
         (with-standard-io-syntax
           (let ((*read-eval* nil))
             (read in))))))

(dolist (name (getf *recorded* :systems))
  (load-it name))

(defparameter *tests*
  ;; The functions of the methods that would run, found now: calling
  ;; ASDF:PERFORM in the delivered program would keep every other method of
  ;; PERFORM, and with those the whole of ASDF and the compiler.
  (loop for (operation . system) in *test-actions*
        for method = (find-if (lambda (method)
                                (null (sb-mop:method-qualifiers method)))
                              (compute-applicable-methods
                               #'asdf:perform (list operation system)))
        ;; ASDF's own method for TEST-OP does nothing.
        unless (or (null method)
                   (every (lambda (specializer)
                            (member specializer
                                    (list (find-class 'asdf:test-op)
                                          (find-class 'asdf:operation)
                                          (find-class 'asdf:component)
                                          (find-class 'asdf:system))))
                          (sb-mop:method-specializers method)))
          collect (list (sb-mop:method-function method) operation system)))

(when (null *tests*)
  (error "~a's definition performs nothing for TEST-OP." *system*))

(defun run-tests ()
  (loop for (function operation system) in *tests*
        do (funcall function (list operation system) nil))
  (finish-output))

(defun toplevel ()
  (handler-case (run-tests)
    (error (condition)
      (format *error-output* "~&ERROR running the tests: ~a~%" condition)
      (finish-output *error-output*)
      (sb-ext:exit :code 70 :abort t)))
  (sb-ext:exit :code 0))

;;; The training run.

(defparameter *found* (make-hash-table :test 'eq))

;;; The reader, INTERN and FIND-SYMBOL all come down to these two.
(defparameter *lookups*
  (remove-if-not (lambda (name) (and name (fboundp name)))
                 (list (find-symbol "%INTERN" "SB-IMPL")
                       (find-symbol "%FIND-SYMBOL" "SB-IMPL"))))

(defun write-record (loaded-before)
  (let ((symbols
          (loop for symbol being the hash-keys of *found*
                for package = (symbol-package symbol)
                ;; COMMON-LISP's are kept anyway, and a keyword is as good
                ;; made anew.
                when (and package
                          (not (member (package-name package)
                                       '("COMMON-LISP" "KEYWORD") :test #'string=)))
                  collect (list (package-name package) (symbol-name symbol)))))
    (with-open-file (out *record* :direction :output :if-exists :supersede)
      (with-standard-io-syntax
        (let ((*print-readably* nil))
          (prin1 (list :symbols symbols
                       :systems (set-difference (asdf:already-loaded-systems)
                                                loaded-before :test #'string=))
                 out)
          (terpri out))))
    (format t "~&; ~d symbols found by name~%" (length symbols))))

(when (equal *level* "train")
  (let ((loaded-before (asdf:already-loaded-systems))
        (written nil))
    (flet ((finish ()
             ;; Also when the tests leave by themselves, as some do to give
             ;; an exit status.
             (unless written
               (setf written t)
               (dolist (name *lookups*)
                 (sb-int:unencapsulate name 'record))
               (write-record loaded-before))))
      (push #'finish sb-ext:*exit-hooks*)
      (dolist (name *lookups*)
        (sb-int:encapsulate
         name 'record
         (lambda (function &rest arguments)
           (multiple-value-bind (symbol status) (apply function arguments)
             (when (and status symbol (symbolp symbol))
               (setf (gethash symbol *found*) t))
             (values symbol status)))))
      ;; A definition that loads its tests only when asked to run them may
      ;; find now that something they need is missing.
      (loop repeat 40
            do (handler-case (return (run-tests))
                 (asdf:missing-component (condition)
                   (let ((missing (asdf/find-component:missing-requires condition)))
                     (unless (and *install* (find-package "QUICKLISP")
                                  (typep missing '(or string symbol)))
                       (error condition))
                     (quickload missing)))))
      (finish)
      (sb-ext:exit :code 0))))

;;; The program.

(when (equal *level* "0")
  (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'toplevel
                                  :save-runtime-options t
                                  :compression *compression*))

(asdf:load-asd (merge-pathnames "../../polaroid.asd" *here*))
(asdf:load-system "polaroid")

(uiop:symbol-call
 "POLAROID" "DELIVER" *out* #'toplevel
 :level (parse-integer *level*)
 :keep-symbols (loop for (package name) in (getf *recorded* :symbols)
                     for symbol = (and (find-package package)
                                       (find-symbol name package))
                     when symbol collect symbol)
 ;; Removing docstrings is delivery doing what it says, and a test that
 ;; reads one would only say so again.
 :documentation t
 :compression *compression*
 :verbose t)
