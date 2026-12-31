(in-package :polaroid)

;;;; A program that never compiles at run time does not need the compiler,
;;;; and the compiler is the largest single thing in an SBCL image.  It
;;;; cannot simply be left to the shaker, because parts of SBCL call it for
;;;; themselves: CLOS generates dispatch code on demand, COERCE turns a
;;;; lambda expression into a function, EVAL compiles what it is given.
;;;;
;;;; Three things are done about that, in the three parts of this file.  The
;;;; doors into the compiler are rehung to open onto SBCL's interpreter:
;;;; whatever calls them still gets a function back, an interpreted one, and
;;;; slow.  CLOS is brought to a state where it has nothing left to generate
;;;; for the program as it stands.  And the compiler itself is cut out, since
;;;; with its doors shut it is still referenced from all over.
;;;;
;;;; This is what LispWorks does at delivery level 1 and above unless told
;;;; :REDEFINE-COMPILER-P NIL.

(defun interpreted-function (lambda-expression lexenv)
  "An interpreted function for LAMBDA-EXPRESSION.  With the environment
variable POLAROID_REPORT_INTERPRETED set, in the delivered program, each one
is printed first: that is how to find out what a program has interpreted for
want of a compiler."
  (when (sb-ext:posix-getenv "POLAROID_REPORT_INTERPRETED")
    (let ((*print-pretty* t) (*print-length* 30) (*print-level* 10)
          (*print-right-margin* 110) (*print-circle* nil))
      (format *error-output* "~&; interpreting, for want of a compiler:~%~s~%" lambda-expression)))
  (sb-eval::eval-in-environment
   lambda-expression
   (sb-eval::make-env-from-native-environment lexenv)))

(defun interpreting-compile (name &optional (definition nil definition-p))
  "COMPILE, for an image with no compiler.  A lambda expression becomes an
interpreted function; a function is left as it is."
  (let* ((definition (if definition-p
                         definition
                         (or (and (symbolp name) (macro-function name))
                             (fdefinition name))))
         (function (if (functionp definition)
                       definition
                       (interpreted-function definition (sb-kernel:make-null-lexenv)))))
    (cond ((null name)
           (values function nil nil))
          (t
           (if (and (symbolp name) (macro-function name))
               (setf (macro-function name) function)
               (setf (fdefinition name) function))
           (values name nil nil)))))

(defun interpreting-compile-in-lexenv (form lexenv &rest ignore)
  "SB-C:COMPILE-IN-LEXENV, which is how CLOS asks for code."
  (declare (ignore ignore))
  (values (interpreted-function form lexenv) nil nil))

(defun interpreting-eval-in-lexenv (form lexenv &rest ignore)
  "SB-C:EVAL-WITH-COMPILE-IN-LEXENV, which is how EVAL compiles in SBCL
2.6.6 and later.  In 2.6.1 and before it goes through
SB-C:COMPILE-IN-LEXENV."
  (declare (ignore ignore))
  (sb-eval::eval-in-environment
   form (sb-eval::make-env-from-native-environment lexenv)))

(defparameter *compiler-only-metadata*
  '((:function :info) (:function :ir1-convert) (:function :inlining-data)
    (:function :inlinep) (:function :type) (:function :where-from)
    (:function :assumed-type) (:function :predicate-truth-constraint)
    (:function :specialized-xep))
  "What the compiler records about a function name for its own use: how to
transform calls to it, which machine instructions implement it, its type.")

(defparameter *compiler-hooks-in-the-runtime*
  '(("SB-C" "RECORD-MACROEXPAND-SOURCE-PATH")
    ("SB-C" "PROCESS-BLOCK-COMPILE-PROCLAMATION")
    ;; Saving an image has a hash function written for the symbols of
    ;; COMMON-LISP and compiles it.  Interpreted, that function would be
    ;; run for every symbol the reader looks up there, and would be reason
    ;; enough to keep the interpreter.  Offered no function to compile,
    ;; saving leaves the package's table as it is.
    ("SB-C" "MAKE-PERFECT-HASH-LAMBDA"))
  "Functions of the compiler that code outside it calls, for the compiler's
benefit and to no effect without one.  Each is replaced by a function that
does nothing; left alone, each is a thread the whole compiler hangs by.")

;;; MAKE-INSTANCE of a class named in the source gets a constructor made for
;;; it, and those are all made ahead (PRECOMPUTE-DISPATCH).  MAKE-INSTANCE of
;;; a class in a variable gets one too, the first time each class comes by,
;;; which is after delivery: a web server instantiates whatever request class
;;; it was configured with.  SBCL writes such a constructor as a lambda
;;; expression and compiles it.  Interpreted instead, it would be interpreted
;;; at every call; so from delivery on a constructor is a closure that does
;;; what the lambda expression of SBCL's own fallback says, which is to call
;;; the generic function.

(defun remember-constructor (ctor class)
  "Note CTOR among CLASS's constructors, as SBCL does, so that a change to
the class resets it."
  (unless (find ctor (sb-pcl::plist-value class 'sb-pcl::ctors)
                :key #'sb-ext:weak-pointer-value)
    (push (sb-ext:make-weak-pointer ctor)
          (sb-pcl::plist-value class 'sb-pcl::ctors))))

(defun constructor-class (ctor)
  "The finalized class CTOR constructs, with a valid layout."
  (let* ((class-or-name (sb-pcl::ctor-class-or-name ctor))
         (class (sb-pcl::ensure-class-finalized
                 (if (symbolp class-or-name)
                     (find-class class-or-name)
                     class-or-name))))
    (when (eq (sb-kernel:layout-invalid (sb-pcl::class-wrapper class)) t)
      (sb-pcl::%force-cache-flushes class))
    class))

(defun make-instance-closure (class initargs)
  "A function that makes an instance of CLASS.  INITARGS is a constructor's
list of them: each key followed by a form, which is either constant or
stands for the next argument the function is called with."
  (let ((keys '()) (values '()))
    (loop for (key form) on initargs by #'cddr
          do (push key keys)
             (push (if (constantp form)
                       (list (sb-int:constant-form-value form))
                       nil)
                   values))
    (setf keys (nreverse keys)
          values (nreverse values))
    (lambda (&rest arguments)
      (declare (notinline make-instance))
      (apply #'make-instance class
             (loop for key in keys
                   for value in values
                   collect key
                   collect (if value (car value) (pop arguments)))))))

(defun install-closure-constructor (ctor)
  "SB-PCL::INSTALL-OPTIMIZED-CONSTRUCTOR for an image with no compiler."
  (sb-pcl::with-world-lock ()
    (let ((class (constructor-class ctor)))
      (setf (sb-pcl::ctor-class ctor) class)
      (remember-constructor ctor class)
      (setf (sb-kernel:%funcallable-instance-fun ctor)
            (make-instance-closure class (sb-pcl::ctor-initargs ctor))
            (sb-pcl::ctor-state ctor) 'sb-pcl::fallback))))

(defun install-closure-allocator (ctor)
  "SB-PCL::INSTALL-OPTIMIZED-ALLOCATOR for an image with no compiler."
  (sb-pcl::with-world-lock ()
    (let ((class (constructor-class ctor)))
      (setf (sb-pcl::ctor-class ctor) class)
      (remember-constructor ctor class)
      (setf (sb-kernel:%funcallable-instance-fun ctor)
            (lambda ()
              (declare (notinline allocate-instance))
              (allocate-instance class))
            (sb-pcl::ctor-state ctor) 'sb-pcl::fallback))))

(defparameter *compiler-tables*
  '(("SB-C" "*BACKEND-TEMPLATE-NAMES*")
    ("SB-ASSEM" "*INST-ENCODER*"))
  "Hash tables in which the compiler and its assembler look up how to emit
each operation and each machine instruction.  Functions that stay behind
refer to them, among them the ones that say how a foreign type is passed, so
the tables stay; emptied, they let go of nearly two megabytes of code
generators.")

(defun do-nothing (&rest arguments)
  "What a hook for the compiler's benefit is replaced by.  A function of its
own and not a closure made in passing, which would hold on to the code of
whatever made it."
  (declare (ignore arguments))
  nil)

(defun remove-compiler (kept &key (calls-by-name t))
  "Replace the entry points into the native compiler by the interpreter,
forget what only the compiler knew, and undefine what only it used, sparing
functions named by a symbol in the table KEPT.  Returns the number of
functions undefined.  NOTE-CODE-ORIGINS must have been called."
  (setf sb-ext:*evaluator-mode* :interpret)
  (prepare-clos-for-no-compiler)
  (sb-ext:without-package-locks
    (setf (fdefinition 'compile) #'interpreting-compile
          (fdefinition 'sb-c:compile-in-lexenv) #'interpreting-compile-in-lexenv)
    (let ((eval-with-compile (internal "EVAL-WITH-COMPILE-IN-LEXENV" "SB-C")))
      (when (and eval-with-compile (fboundp eval-with-compile))
        (setf (fdefinition eval-with-compile) #'interpreting-eval-in-lexenv)))
    ;; These are the compiler and nothing else.
    (fmakunbound 'compile-file)
    (fmakunbound 'disassemble)
    (loop for (package name) in *compiler-hooks-in-the-runtime*
          do (multiple-value-bind (symbol found) (find-symbol name package)
               (when (and found (fboundp symbol))
                 (setf (fdefinition symbol) #'do-nothing))))
    ;; Constructors still to be made are made of closures.
    (setf (fdefinition 'sb-pcl::install-optimized-constructor)
          #'install-closure-constructor)
    (let ((allocator (internal "INSTALL-OPTIMIZED-ALLOCATOR" "SB-PCL")))
      (when (and allocator (fboundp allocator))
        (setf (fdefinition allocator) #'install-closure-allocator)))
    (loop for (package name) in *compiler-tables*
          do (multiple-value-bind (symbol found) (find-symbol name package)
               (when (and found (boundp symbol) (hash-table-p (symbol-value symbol)))
                 (clrhash (symbol-value symbol))))))
  (let ((names (metadata-names))
        (kinds (known-info-kinds *compiler-only-metadata*))
        (source-transforms (known-info-kinds '((:function :source-transform)))))
    (dolist (name names)
      (clear-info-kinds kinds name)
      ;; A source transform is either a function, for the compiler, or a
      ;; note that the name is a structure slot accessor, which SETF reads.
      (when (and source-transforms
                 (functionp (sb-int:info :function :source-transform name)))
        (clear-info-kinds source-transforms name))))
  (note-new-code-origins)
  (undefine-compiler-proper
   kept :verbose (and (sb-ext:posix-getenv "POLAROID_COMPILER_REMAINS") t)
        :calls-by-name calls-by-name))

;;;; CLOS without a compiler.  Its dispatch functions can be built from
;;;; closures, and PREPARE-CLOS-FOR-NO-COMPILER switches it over to that.
;;;; Effective methods, MAKE-INSTANCE's optimized constructors and the
;;;; decision trees of some generic functions cannot: those are generated
;;;; code.  Three things keep that from mattering much.
;;;;
;;;; First, CLOS caches the generators of that code under the form they were
;;;; made from.  SBCL puts the generic function's name in that form, so that
;;;; no two generic functions ever share one; the name is taken out here, and
;;;; a generator then serves every generic function whose methods combine in
;;;; the same shape.  There are few shapes.
;;;;
;;;; Second, before the compiler goes, dispatch is worked out for every
;;;; generic function that survived shaking, against the classes it could
;;;; meet, calling nothing.  The generators that leaves behind are compiled.
;;;;
;;;; Third, for a shape that was still missed, the interpreter does run what
;;;; CLOS generates, given three things the generated code uses and only the
;;;; compiler knows.  Two are operators that get ordinary definitions.  The
;;;; other is the check that a generic function was given only keywords some
;;;; applicable method accepts, which is replaced by one written as a
;;;; function.

(defun check-applicable-keywords (arguments valid-keys start)
  "Signal what SBCL's own check does when ARGUMENTS, from index START on, are
not keyword arguments drawn from the vector VALID-KEYS.  VALID-KEYS can be T."
  (let ((keyword-arguments (nthcdr start arguments)))
    (when (oddp (length keyword-arguments))
      (error 'sb-int:simple-program-error
             :format-control "odd number of &KEY arguments"))
    (unless (or (eq valid-keys t)
                (getf keyword-arguments :allow-other-keys))
      (loop for key in keyword-arguments by #'cddr
            unless (or (eq key :allow-other-keys) (find key valid-keys))
              do (restart-case (error 'sb-ext:unknown-keyword-argument :name key)
                   (continue ()
                     :report "Ignore all unknown keywords"
                     (return)))))))

(defun wrap-with-keyword-check-by-list (effective valid-keys keyargs-start)
  "SB-PCL::WRAP-WITH-APPLICABLE-KEYWORD-CHECK, in code an interpreter can
run.  The keys go in as a vector because CLOS takes a constant vector out of
the form before looking for a generator, and a list it leaves in: this way
one generator serves every set of keys."
  `(progn
     (check-applicable-keywords ,(internal ".REST." "SB-PCL")
                                ',(if (eq valid-keys t) t (coerce valid-keys 'vector))
                                ,keyargs-start)
     ,effective))

(defparameter *primitives-the-interpreter-lacks*
  '(("SB-KERNEL" "FAST-&REST-NTH" nth)
    ("SB-C" "%REST-LIST" identity))
  "Operators that CLOS writes into the code it generates and that only the
compiler knows, each with an ordinary function that means the same.")

(defvar *named-effective-method-expander* nil
  "SBCL's SB-PCL::EXPAND-EFFECTIVE-METHOD-FUNCTION, once it has been replaced.")

(defun expand-effective-method-without-name (generic-function effective-method
                                             &optional environment)
  "SB-PCL::EXPAND-EFFECTIVE-METHOD-FUNCTION, but the lambda it returns is not
named after GENERIC-FUNCTION."
  (let ((form (funcall *named-effective-method-expander*
                       generic-function effective-method environment)))
    (if (and (consp form) (eq (car form) 'sb-int:named-lambda))
        `(lambda ,@(cddr form))
        form)))

(defvar *checking-eval-the* nil
  "The interpreter's SB-EVAL::EVAL-THE, once it has been replaced.")

(defun eval-the-trusting-internal-types (body environment)
  "SB-EVAL::EVAL-THE, but taking on trust a type given as an object, not as
a type specifier.  The interpreter checks THE, and TRULY-THE with it.  SBCL's
own macros write TRULY-THE with a class object for the type, around storage
freshly allocated and not yet made into an instance of anything; checking
that against the class reads through a pointer that is not there."
  (if (typep (first body) '(or symbol cons))
      (funcall *checking-eval-the* body environment)
      (sb-eval::%eval (second body) environment)))

(defun share-effective-method-generators ()
  "Have CLOS cache the generators of effective methods by the shape of the
method combination alone, so that generic functions share them."
  (sb-ext:without-package-locks
    (unless *named-effective-method-expander*
      (setf *named-effective-method-expander*
            (fdefinition 'sb-pcl::expand-effective-method-function)
            (fdefinition 'sb-pcl::expand-effective-method-function)
            #'expand-effective-method-without-name))))

(defun closure-dispatch-switch ()
  "How to have CLOS build its dispatch functions out of closures, not by
generating and compiling code: a function of no arguments, or NIL if this
SBCL has no such switch.  It is a slot of SB-PCL::*CODEGEN-PARMS* in SBCL
2.6.6 and later and the variable SB-PCL::*OPTIMIZE-CACHE-FUNCTIONS-P* in
2.5.10 and 2.6.1; SBCL 2.5.2 only knows how to generate code."
  (let ((parameters (internal "*CODEGEN-PARMS*" "SB-PCL"))
        (slot (internal "OPTIMIZE-CACHE-FUNCTIONS-P" "SB-PCL"))
        (variable (internal "*OPTIMIZE-CACHE-FUNCTIONS-P*" "SB-PCL")))
    (cond ((and parameters slot (boundp parameters))
           (lambda () (eval `(setf (,slot ,parameters) nil))))
          ((and variable (boundp variable))
           (lambda () (setf (symbol-value variable) nil))))))

(defun can-deliver-without-compiler-p ()
  "True if this SBCL's CLOS can do without the compiler."
  (and (closure-dispatch-switch) (internal ".REST." "SB-PCL") t))

(defun check-can-deliver-without-compiler ()
  "Signal an error unless this SBCL's CLOS can do without the compiler."
  (unless (can-deliver-without-compiler-p)
    (error "SBCL ~a cannot be delivered without its compiler: its CLOS builds ~
            dispatch functions only by generating and compiling code.  SBCL ~
            2.5.10 and later can."
           (lisp-implementation-version))))

(defun prepare-clos-for-no-compiler ()
  "Have CLOS generate, from now on, only code the interpreter could also
run.  To be done before PRECOMPUTE-DISPATCH, so that the generators it leaves
are the ones looked for later."
  (share-effective-method-generators)
  ;; CLOS builds its dispatch functions either by generating and compiling
  ;; code or, with this off, out of closures.  SBCL ships with it on.
  (funcall (closure-dispatch-switch))
  (sb-ext:without-package-locks
    (setf (fdefinition 'sb-pcl::wrap-with-applicable-keyword-check)
          #'wrap-with-keyword-check-by-list)
    (unless *checking-eval-the*
      (setf *checking-eval-the* (fdefinition 'sb-eval::eval-the)
            (fdefinition 'sb-eval::eval-the) #'eval-the-trusting-internal-types))
    (loop for (package name function) in *primitives-the-interpreter-lacks*
          do (multiple-value-bind (symbol found) (find-symbol name package)
               (when (and found (not (fboundp symbol)))
                 (setf (fdefinition symbol) (fdefinition function)))))))

(defun dispatch-wrapper (specializer)
  "The class and layout of the objects SPECIALIZER stands for exactly, or
NIL if no such object can exist yet."
  (handler-case
      (typecase specializer
        (sb-mop:eql-specializer
         (let ((object (sb-mop:eql-specializer-object specializer)))
           (values (class-of object) (sb-kernel:layout-of object))))
        (class
         (when (finalizable-p specializer)
           (let ((wrapper (sb-pcl::class-wrapper specializer)))
             (and wrapper (values specializer wrapper))))))
    (error () nil)))

(defun finalizable-p (class)
  "True if CLASS is finalized or can be: a class nobody has made an instance
of yet is still one the program may be about to."
  (ignore-errors
   (or (sb-mop:class-finalized-p class)
       (progn (sb-mop:finalize-inheritance class)
              (sb-mop:class-finalized-p class)))))

(defun finalized-subclasses (class)
  "CLASS and every class under it, less those that cannot have instances."
  (let ((seen (make-hash-table :test 'eq)) (result '()))
    (labels ((visit (class)
               (unless (gethash class seen)
                 (setf (gethash class seen) t)
                 (when (finalizable-p class)
                   (push class result))
                 (mapc #'visit (sb-mop:class-direct-subclasses class)))))
      (visit class))
    result))

(defun settle-classes ()
  "Finalize every class that can be, and bring every class and instance up
to date with the result.  Returns the number of classes finalized.

A class is finalized when its first instance is made, or the first time an
object is tested against it, and a class so finalized after its subclasses
puts theirs out of date: they get new layouts, their instances are updated
one by one as they are next touched, and constructors compiled for them are
thrown away.  In a program that is then a burst of compiling the first time
it runs.  Here it is all done now, so that none of it is left to do when
there is no compiler."
  (let ((classes (nth-value 1 (all-metaobjects)))
        (finalized 0))
    (dolist (class classes)
      (when (and (not (ignore-errors (sb-mop:class-finalized-p class)))
                 (finalizable-p class))
        (incf finalized)))
    (loop for changed = nil
          do (dolist (class classes)
               (let ((wrapper (ignore-errors (sb-pcl::class-wrapper class))))
                 (when (and wrapper
                            (eq (sb-kernel:layout-invalid wrapper) t)
                            (ignore-errors (sb-mop:class-finalized-p class))
                            (ignore-errors (sb-pcl::%force-cache-flushes class) t))
                   (setf changed t))))
          while changed)
    (let ((stale '()))
      (sb-vm:map-allocated-objects
       (lambda (object widetag size)
         (declare (ignore size))
         (let ((layout (cond ((= widetag sb-vm:instance-widetag)
                              (sb-kernel:%instance-layout object))
                             ((= widetag sb-vm:funcallable-instance-widetag)
                              (sb-kernel:%fun-layout object)))))
           (when (and (typep layout 'sb-kernel:layout)
                      (sb-kernel:layout-invalid layout))
             (push object stale))))
       :all)
      (loop for cons on stale
            do (ignore-errors (sb-pcl::check-wrapper-validity (car cons)))
               (setf (car cons) nil)))
    finalized))

(defun dispatch-cases (generic-function metatypes limit)
  "Lists of specializers, one for each argument dispatch looks at, that
calls of GENERIC-FUNCTION could present: each method's own, and where there
are not more than LIMIT of them, every combination of their subclasses."
  (let* ((positions (loop for metatype in metatypes
                          for index from 0
                          unless (eq metatype t) collect index))
         (own (loop for method in (sb-mop:generic-function-methods generic-function)
                    collect (let ((specializers (sb-mop:method-specializers method)))
                              (loop for index in positions
                                    collect (nth index specializers)))))
         (candidates
           (loop for index from 0 below (length positions)
                 collect (let ((classes '()))
                           (dolist (case own)
                             (let ((specializer (nth index case)))
                               (if (typep specializer 'class)
                                   (setf classes (union classes (finalized-subclasses specializer)))
                                   (pushnew specializer classes))))
                           classes)))
         (combinations (reduce #'* candidates :key #'length)))
    (if (<= combinations limit)
        (let ((cases (list '())))
          (dolist (choices (reverse candidates) cases)
            (setf cases (loop for choice in choices
                              nconc (loop for case in cases
                                          collect (cons choice case))))))
        own)))

(defun precompute-dispatch (&key (limit 4096))
  "Generate, while there is a compiler to do it, the effective methods,
decision trees and constructors the image's generic functions and
MAKE-INSTANCE calls can be expected to need.  Returns how many cases and
constructors were covered."
  (settle-classes)
  (let ((cases 0) (constructors 0)
        (generic-functions (all-metaobjects)))
    ;; An effective method already made is reused, and was made the old way.
    (dolist (generic-function generic-functions)
      (unless (dispatch-machinery-p generic-function)
        (sb-pcl::flush-effective-method-cache generic-function)))
    (dolist (generic-function generic-functions)
      (multiple-value-bind (nreq applyp metatypes nkeys arg-info)
          (sb-pcl::get-generic-fun-info generic-function)
        (declare (ignore nreq applyp nkeys))
        ;; A generic function that dispatches mostly on built-in classes or
        ;; EQL specializers gets a decision tree instead of a cache.
        (ignore-errors
         (when (sb-pcl::use-dispatch-dfun-p generic-function)
           (sb-pcl::get-dispatch-function generic-function)))
        (dolist (case (dispatch-cases generic-function metatypes limit))
          (let ((wrappers '()) (classes '()) (types '()) (possible t))
            (dolist (metatype metatypes)
              (if (eq metatype t)
                  (progn (push nil wrappers)
                         (push (find-class t) classes)
                         (push t types))
                  (multiple-value-bind (class wrapper) (dispatch-wrapper (pop case))
                    (unless class (setf possible nil))
                    (push wrapper wrappers)
                    (push class classes)
                    (push `(sb-pcl::class-eq ,class) types))))
            (when possible
              (setf wrappers (nreverse wrappers)
                    classes (nreverse classes)
                    types (nreverse types))
              ;; The effective method made for a cache and the one made for
              ;; a first call are not the same code.
              (dolist (state '(sb-pcl::caching sb-pcl::checking))
                (when (ignore-errors
                       (sb-pcl::cache-miss-values-internal
                        generic-function arg-info wrappers classes types state)
                       t)
                  (incf cases))))))))
    (let ((ctors '()))
      (maphash (lambda (name ctor)
                 (declare (ignore name))
                 (push ctor ctors))
               sb-pcl::*all-ctors*)
      (dolist (ctor ctors)
        ;; The table holds two kinds: constructors, for MAKE-INSTANCE, and
        ;; in newer SBCLs allocators, for ALLOCATE-INSTANCE.
        (when (ignore-errors
               (if (and (fboundp 'sb-pcl::ctor-type)
                        (string= (funcall 'sb-pcl::ctor-type ctor) "ALLOCATOR"))
                   (funcall 'sb-pcl::install-optimized-allocator ctor)
                   (sb-pcl::install-optimized-constructor ctor))
               t)
          (incf constructors))))
    (values cases constructors)))

;;;; Cutting it loose.  Replacing the entry points is not enough, for two
;;;; reasons.
;;;;
;;;; SBCL's runtime calls into the compiler's source files in a hundred
;;;; places, for things that are not compiling at all: parsing a lambda
;;;; list, looking a name up in the global database, building the
;;;; environment a macro function is handed.  Those have to stay, and some
;;;; of them share code with the real thing: a function that only ever notes
;;;; a declaration at run time has, compiled into it, the branch that at
;;;; compile time goes on to check types against the code being compiled.
;;;; The collector sees a reference, and keeps the compiler for a branch
;;;; that is never taken.
;;;;
;;;; And a function hangs off the symbol that names it, so that it lives as
;;;; long as the symbol does, whatever the symbol is kept for.  IR2-CONVERT
;;;; is a phase of the compiler and also the name of a slot in one of its
;;;; structures, and the structure's description is reachable from the table
;;;; of error messages.
;;;;
;;;; So for the compiler's own files the collector's judgement is replaced
;;;; by a stricter one, made over calls alone.  Every code component still
;;;; knows the file it was compiled from.  A function or macro from the
;;;; compiler's own files is kept only if code that is itself kept calls it
;;;; or names it, starting from the code outside those files.  And the
;;;; search stops short of the compiler proper: the main loop of the
;;;; compiler shows as the one large knot of functions that all call each
;;;; other, directly or not, and a function that can reach the knot is kept
;;;; only if code from outside calls it, and is not searched from.  Such a
;;;; door stays; what lies behind it goes.  Everything not kept is
;;;; undefined: its name stays and its code goes.
;;;;
;;;; What this gets wrong is a door whose run-time work passes through a
;;;; second function that also leads to the knot, and a function known to
;;;; its callers only through a name stored in some table.  Calling either
;;;; signals UNDEFINED-FUNCTION, naming it.

(defvar *code-origins* nil
  "A weak table from code component to (SOURCE-FILE . FUNCTION-NAME), both
strings.")

(defun note-code-origins ()
  "Record where each code component came from.  To be done before the debug
info that says so is stripped."
  (let ((origins (make-hash-table :test 'eq :weakness :key))
        (*print-pretty* nil))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (= widetag sb-vm:code-header-widetag)
         (let ((info (sb-kernel:%code-debug-info object)))
           (when (and (typep info 'sb-c::compiled-debug-info)
                      (plusp (sb-kernel:code-n-entries object)))
             (let ((source (sb-c::compiled-debug-info-source info)))
               (setf (gethash object origins)
                     (cons (or (and (typep source 'sb-c::debug-source)
                                    (sb-c::debug-source-namestring source))
                               "?")
                           (prin1-to-string
                            (sb-kernel:%simple-fun-name
                             (sb-kernel:%code-entry-point object 0))))))))))
     :all)
    (setf *code-origins* origins)))

(defparameter *runtime-support-in-the-compiler*
  '("GENERIC;" "INFO-VECTOR" "GLOBALDB" "PARSE-LAMBDA-LIST" "POLICY" "POLICIES"
    "PROCLAIM" "CONSTANTP" "EARLY-C" "LEXENV" "DEFCONSTANT"
    "COMPILER-ERROR" "FUN-INFO" "CALLABLE-ARGS" "SXHASH" "DEBUG-DUMP")
  "Files under src/compiler/ that the running system needs whether or not it
ever compiles: the global database, lambda list parsing, policies, lexical
environments, and the tables the debugger reads.")

(defparameter *what-saving-needs-of-the-compiler*
  (or #+#.(polaroid::built-with :immobile-space)
      '("DISASSEM" "TARGET-INSTS" ";INSTS")
      '())
  "Files under src/compiler/ that SAVE-LISP-AND-DIE needs, and so delivery
itself, to its last step.  Where SBCL keeps code in a space of its own and
packs it down as it saves, on x86-64, it reads the machine code of every
function for the instructions that refer to something by its distance, which
moving the code changes: that is the disassembler, and the tables that tell
it one instruction from another.  What is still wanted when the image is
saved is delivered, so there a program without the compiler carries these
functions all the same; the tables are forgotten once saving has used them
(FORGET-INSTRUCTIONS-ONCE-READ).  Drawing the lists up before the last
rounds, so as to let all of it go in them, was tried: the lists were out of
date by the time they were used.")

(defun compiler-file-p (namestring)
  (search "SRC;COMPILER;" namestring))

(defun compiler-proper-file-p (namestring)
  (and (compiler-file-p namestring)
       (notany (lambda (name) (search name namestring))
               *runtime-support-in-the-compiler*)
       (notany (lambda (name) (search name namestring))
               *what-saving-needs-of-the-compiler*)))

(defun function-code (function)
  (let ((function (sb-kernel:%fun-fun function)))
    (and (sb-kernel:simple-fun-p function)
         (sb-kernel:fun-code-header function))))

(defun cell-origin (cell)
  "The source file of the function in the function cell CELL, if known."
  (let* ((function (cell-function cell))
         (code (and function (function-code function))))
    (car (and code (gethash code *code-origins*)))))

(defun symbols-in-data (code)
  "The symbols that appear as data in CODE's constants, alone or inside list
structure: names it may FUNCALL, or put in a macro expansion for the evaluator
to find."
  (let ((symbols '()) (seen (make-hash-table :test 'eq)))
    (labels ((walk (object depth)
               (cond ((symbolp object)
                      (when (and object (not (keywordp object)))
                        (push object symbols)))
                     ((and (consp object) (< depth 64) (not (gethash object seen)))
                      (setf (gethash object seen) t)
                      (walk (car object) (1+ depth))
                      (walk (cdr object) (1+ depth))))))
      (loop for index from sb-vm:code-constants-offset
              below (sb-kernel:code-header-words code)
            do (walk (sb-kernel:code-header-ref code index) 0)))
    symbols))

(defun strongly-connected-components (count successors)
  "Number the strongly connected components of a graph of COUNT nodes, whose
edges SUCCESSORS gives as a vector of lists of node indices.  Returns a vector
of each node's component number and the number of components."
  (let ((index (make-array count :initial-element nil))
        (low (make-array count :initial-element 0))
        (on-stack (make-array count :element-type 'bit :initial-element 0))
        (component (make-array count :initial-element nil))
        (stack '())
        (next-index 0)
        (components 0))
    (dotimes (root count)
      (unless (aref index root)
        ;; Tarjan's algorithm, with the recursion kept in WORK: each entry
        ;; is a node and the successors of it still to visit.
        (let ((work (list (cons root (aref successors root)))))
          (setf (aref index root) next-index
                (aref low root) next-index
                (sbit on-stack root) 1)
          (incf next-index)
          (push root stack)
          (loop while work
                do (let* ((frame (first work))
                          (node (car frame)))
                     (cond ((cdr frame)
                            (let ((successor (pop (cdr frame))))
                              (cond ((null (aref index successor))
                                     (setf (aref index successor) next-index
                                           (aref low successor) next-index
                                           (sbit on-stack successor) 1)
                                     (incf next-index)
                                     (push successor stack)
                                     (push (cons successor (aref successors successor)) work))
                                    ((= 1 (sbit on-stack successor))
                                     (setf (aref low node)
                                           (min (aref low node) (aref index successor)))))))
                           (t
                            (pop work)
                            (when work
                              (let ((parent (car (first work))))
                                (setf (aref low parent)
                                      (min (aref low parent) (aref low node)))))
                            (when (= (aref low node) (aref index node))
                              (loop for member = (pop stack)
                                    do (setf (sbit on-stack member) 0
                                             (aref component member) components)
                                    until (= member node))
                              (incf components)))))))))
    (values component components)))

(defun macro-expander-code (symbol)
  "The code of SYMBOL's macro function, if it has one."
  (let ((expander (and (symbolp symbol) (macro-function symbol))))
    (and expander (function-code expander))))

(defun note-new-code-origins ()
  "Enter code made since NOTE-CODE-ORIGINS, as coming from no file."
  (let ((new '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (and (= widetag sb-vm:code-header-widetag)
                  (plusp (sb-kernel:code-n-entries object)))
         (push object new)))
     :all)
    (loop for cons on new
          do (unless (gethash (car cons) *code-origins*)
               (setf (gethash (car cons) *code-origins*) (cons "?" "?")))
             (setf (car cons) nil))))

(defun node-symbol (macro name)
  "The symbol a node of the call graph is named for: NAME itself if the node
is a MACRO, and for a function cell the symbol in its name, as FOO is in
(SETF FOO)."
  (if macro
      name
      (let ((name (cell-name name)))
        (if (consp name) (second name) name))))

(defun undefine-compiler-proper (kept &key verbose (calls-by-name t))
  "Undefine each function and macro from the compiler's own files that no
kept code calls or names; see above for what is kept.  Those named by a
symbol in the table KEPT are left alone.  Returns the number undefined."
  ;; A node is (MACRO NAME . CODE): for a macro its symbol and its expander's
  ;; code, for a function its cell, which may itself be a symbol, and its code.
  (let ((nodes '())
        (cell-node (make-hash-table :test 'eq))
        (macro-node (make-hash-table :test 'eq)))
    ;; The nodes: function cells and macros whose code comes from the
    ;; compiler's own files.
    (flet ((proper-code (code)
             (let ((origin (and code (car (gethash code *code-origins*)))))
               (and origin (compiler-proper-file-p origin) code))))
      (loop for cons on (all-cells)
            do (let* ((cell (car cons))
                      (function (cell-function cell))
                      (code (proper-code (and function (function-code function)))))
                 (when code
                   (push (list* nil cell code) nodes))
                 (setf (car cons) nil)))
      (do-all-symbols (symbol)
        (let ((code (proper-code (macro-expander-code symbol))))
          (when (and code (not (gethash symbol macro-node)))
            (setf (gethash symbol macro-node) t)
            (push (list* t symbol code) nodes)))))
    (setf nodes (coerce nodes 'vector))
    (clrhash macro-node)
    (loop for (macro name . nil) across nodes
          for index from 0
          do (setf (gethash name (if macro macro-node cell-node)) index))
    (let* ((count (length nodes))
           (successors (make-array count :initial-element '()))
           (predecessors (make-array count :initial-element '()))
           (door (make-array count :element-type 'bit :initial-element 0)))
      (flet ((map-references (function code by-name)
               ;; Call FUNCTION on the index of each node CODE refers to: a
               ;; function whose cell it holds, a macro whose name is in its
               ;; data and, if BY-NAME, a function whose name is.
               (dolist (cell (called-cells code))
                 (let ((index (gethash cell cell-node)))
                   (when index (funcall function index))))
               (dolist (symbol (symbols-in-data code))
                 (let ((index (gethash symbol macro-node)))
                   (when index (funcall function index)))
                 (when by-name
                   (let* ((cell (name-cell symbol))
                          (index (and cell (gethash cell cell-node))))
                     (when index (funcall function index)))))))
        ;; The doors: nodes that code from anywhere else refers to, and
        ;; the ones a kept symbol names, which the program may call.  A
        ;; function that outside code only names counts: tried without, and
        ;; DEFUN at run time failed, because it tests conditions against the
        ;; type (SATISFIES SB-C::HANDLE-CONDITION-P), which calls by name.
        ;; A program delivered without an evaluator defines nothing at run
        ;; time, and for it (CALLS-BY-NAME false) only a call counts.
        (maphash (lambda (code origin)
                   (unless (compiler-proper-file-p (car origin))
                     (map-references (lambda (index) (setf (sbit door index) 1))
                                     code calls-by-name)))
                 *code-origins*)
        (loop for (macro name . nil) across nodes
              for index from 0
              do (when (nth-value 1 (gethash (node-symbol macro name) kept))
                   (setf (sbit door index) 1)))
        (loop for (nil nil . code) across nodes
              for index from 0
              do (map-references (lambda (target)
                                   (unless (or (= target index)
                                               (member target (aref successors index)))
                                     (push target (aref successors index))
                                     (push index (aref predecessors target))))
                                 code t)))
      (multiple-value-bind (component components)
          (strongly-connected-components count (map 'vector #'copy-list successors))
        (let ((sizes (make-array components :initial-element 0))
              (leads-in (make-array count :element-type 'bit :initial-element 0))
              (reached (make-array count :element-type 'bit :initial-element 0))
              (frontier '())
              (undefined 0))
          ;; The knot is the largest component; what leads to it is found
          ;; by walking the calls backwards from there.
          (loop for number across component do (incf (aref sizes number)))
          (let ((knot (and (plusp components)
                           (position (reduce #'max sizes) sizes))))
            (dotimes (index count)
              (when (eql (aref component index) knot)
                (setf (sbit leads-in index) 1)
                (push index frontier)))
            (loop while frontier
                  do (let ((node (pop frontier)))
                       (dolist (caller (aref predecessors node))
                         (when (zerop (sbit leads-in caller))
                           (setf (sbit leads-in caller) 1)
                           (push caller frontier)))))
            (when verbose
              (format t "~&; ~d functions and macros in the compiler's own files: ~
                         ~d in its main loop, ~d more lead there, ~d are called from outside~%"
                      count (if knot (aref sizes knot) 0)
                      (- (count 1 leads-in) (if knot (aref sizes knot) 0))
                      (count 1 door))))
          ;; What is kept: the doors, and whatever they reach without
          ;; passing through something that leads to the knot.
          (dotimes (index count)
            (when (= 1 (sbit door index))
              (setf (sbit reached index) 1)
              (when (zerop (sbit leads-in index))
                (push index frontier))))
          (loop while frontier
                do (let ((node (pop frontier)))
                     (dolist (callee (aref successors node))
                       (when (and (zerop (sbit reached callee))
                                  (zerop (sbit leads-in callee)))
                         (setf (sbit reached callee) 1)
                         (push callee frontier)))))
          (loop for entry across nodes
                for (macro name . nil) = entry
                for index from 0
                do (when (zerop (sbit reached index))
                     (when verbose
                       (format t "~&;   undefining ~s~%"
                               (if macro name (cell-name name))))
                     (if macro
                         (sb-ext:without-package-locks (fmakunbound name))
                         (cell-makunbound name))
                     (incf undefined))
                   ;; Leave nothing lying about that holds these: what is
                   ;; not undefined is for the collector to judge, and it
                   ;; would find every one of them referenced from here.
                   (setf (cadr entry) nil (cddr entry) nil))
          (clrhash cell-node)
          (clrhash macro-node)
          undefined)))))

(defun report-compiler-remains (&optional (stream *standard-output*) (count 40))
  "Print how much code from each of the compiler's files is still there.
Only means something after a shake, and before *CODE-ORIGINS* is dropped."
  (let ((sizes (make-hash-table :test 'equal)) (total 0) (functions 0))
    (maphash (lambda (code origin)
               (when (compiler-file-p (car origin))
                 (let ((size (object-size code)))
                   (incf total size)
                   (incf functions)
                   (incf (gethash (car origin) sizes 0) size))))
             *code-origins*)
    (format stream "~&; ~,2f MB of code in ~d components from the compiler's files remain~%"
            (/ total 1e6) functions)
    (let ((rows (sort (loop for file being the hash-keys of sizes using (hash-value size)
                            collect (cons file size))
                      #'> :key #'cdr)))
      (loop for (file . size) in rows
            repeat count
            do (format stream ";   ~7,1f KB  ~a~a~%" (/ size 1e3) file
                       (if (compiler-proper-file-p file) "" "  (runtime support)"))))))

(defun report-code-by-file (&optional (stream *standard-output*) (count 60))
  "Print how much code from each source file is in the image, largest first,
and the same summed by directory.  Needs *CODE-ORIGINS*."
  (let ((files (make-hash-table :test 'equal))
        (directories (make-hash-table :test 'equal)))
    (maphash (lambda (code origin)
               (let* ((file (car origin))
                      (size (object-size code))
                      (cut (or (position-if (lambda (c) (member c '(#\; #\/))) file :from-end t) 0)))
                 (incf (gethash file files 0) size)
                 (incf (gethash (subseq file 0 cut) directories 0) size)))
             *code-origins*)
    (flet ((table (title table count)
             (format stream "~&~%~a~%" title)
             (loop for (name . size) in (sort (loop for name being the hash-keys of table
                                                      using (hash-value size)
                                                    collect (cons name size))
                                              #'> :key #'cdr)
                   repeat count
                   do (format stream "  ~8,1f KB  ~a~%" (/ size 1e3)
                              (subseq name (max 0 (- (length name) 70)))))))
      (table "code by directory of its source" directories 30)
      (table "code by source file" files count))
    ;; POLAROID_CENSUS_FILE=NAME lists what is left of the files whose names
    ;; contain NAME.
    (let ((wanted (sb-ext:posix-getenv "POLAROID_CENSUS_FILE")))
      (when wanted
        (format stream "~&~%code from files matching ~a~%" wanted)
        (let ((rows '()))
          (maphash (lambda (code origin)
                     (when (search wanted (car origin))
                       (push (cons (object-size code) (cdr origin)) rows)))
                   *code-origins*)
          (loop for (size . name) in (sort rows #'> :key #'car)
                repeat 60
                do (format stream "  ~8,1f KB  ~a~%" (/ size 1e3)
                           (subseq name 0 (min 100 (length name))))))))))
