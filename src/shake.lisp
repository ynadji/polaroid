(in-package :polaroid)

(defun find-package* (designator)
  (or (find-package designator)
      (error "There is no package named ~a to keep." designator)))

(defparameter *symbols-the-runtime-finds-by-name*
  '(("SB-KERNEL" "+SAVE-LISP-CLOBBERED-GLOBALS+")
    ("SB-SYS" "*LINKAGE-INFO*"))
  "SBCL's C runtime looks these up by name when saving an image.  Nothing in
Lisp need refer to them, so nothing would keep them.")

(defparameter *functions-the-runtime-calls*
  '("SUB-GC" "POST-GC" "INTERNAL-ERROR" "CONTROL-STACK-EXHAUSTED-ERROR"
    "BINDING-STACK-EXHAUSTED-ERROR" "ALIEN-STACK-EXHAUSTED-ERROR"
    "HEAP-EXHAUSTED-ERROR" "UNDEFINED-ALIEN-VARIABLE-ERROR"
    "MEMORY-FAULT-ERROR" "UNHANDLED-TRAP-ERROR" "HANDLE-BREAKPOINT"
    "HANDLE-SINGLE-STEP-TRAP" "ENTER-ALIEN-CALLBACK" "ENTER-FOREIGN-CALLBACK")
  "SBCL's C runtime calls the functions of SBCL's with these names: to
collect, to signal an error a trap has found, to run a callback.  Where a
name has a cell, the runtime finds the function through a list of symbols
that nothing collects.  On x86-64 it calls through an entry of the table of
entries, at an index it was built knowing, and nothing in the heap says so:
were the name dropped, the entry would be given to the next function
defined, and the runtime would call that.")

(defun runtime-entry-points ()
  "The symbols *FUNCTIONS-THE-RUNTIME-CALLS* names, where they have to be
kept for the runtime to find their functions."
  (or #+#.(polaroid::built-with :linkage-space)
      (let ((symbols '()))
        (dolist (package (list-all-packages) symbols)
          (when (sbcl-package-p package)
            (dolist (name *functions-the-runtime-calls*)
              (multiple-value-bind (symbol found) (find-symbol name package)
                (when (and found (eq (symbol-package symbol) package)
                           (fboundp symbol))
                  (push symbol symbols)))))))
      '()))

(defun instruction-names ()
  "The symbols the disassembler's knowledge of each instruction hangs off,
where SBCL keeps code in a space of its own and so reads machine code as it
saves; see *WHAT-SAVING-NEEDS-OF-THE-COMPILER*.  Up to SBCL 2.5 that
knowledge is a property of the symbol that names the instruction, and to
drop the name of an instruction nothing mentions is to leave saving unable
to tell where the instruction after one of those starts.  Later SBCLs have
one list of them all, and there this finds nothing."
  (or #+#.(polaroid::built-with :immobile-space)
      (let* ((variable (find-symbol "*BACKEND-INSTRUCTION-SET-PACKAGE*" "SB-ASSEM"))
             (package (and variable (boundp variable) (symbol-value variable)))
             (property (find-symbol "INSTRUCTIONS" "SB-DISASSEM"))
             (names '()))
        (when (and (packagep package) property)
          (do-symbols (symbol package)
            (when (get symbol property)
              (push symbol names))))
        names)
      '()))

(defun kept-symbols (&key packages externals symbols)
  "A table of the symbols to keep whatever happens: every symbol of PACKAGES,
the external symbols of EXTERNALS, and each of SYMBOLS."
  (let ((kept (make-hash-table :test 'eq)))
    (dolist (package (mapcar #'find-package* packages))
      (do-symbols (symbol package)
        (when (eq (symbol-package symbol) package)
          (setf (gethash symbol kept) t)))
      ;; Present but homed elsewhere: imported, which is asking for it by name.
      (dolist (table (list (sb-impl::package-internal-symbols package)
                           (sb-impl::package-external-symbols package)))
        (dolist (symbol (table-symbols table))
          (setf (gethash symbol kept) t))))
    (dolist (package (mapcar #'find-package* externals))
      (do-external-symbols (symbol package)
        (setf (gethash symbol kept) t)))
    (dolist (symbol symbols)
      (setf (gethash symbol kept) t))
    (loop for (package name) in *symbols-the-runtime-finds-by-name*
          do (multiple-value-bind (symbol found) (find-symbol name package)
               (when found
                 (setf (gethash symbol kept) t))))
    (dolist (symbol (runtime-entry-points))
      (setf (gethash symbol kept) t))
    (dolist (symbol (instruction-names))
      (setf (gethash symbol kept) t))
    #+#.(polaroid::built-with :linkage-space)
    (dolist (symbol (assembly-routine-callees))
      (setf (gethash symbol kept) t))
    kept))

(defun canaries (designators)
  "Weak pointers to the things named by DESIGNATORS.  Each is (PACKAGE NAME)
for a symbol, (:CLASS PACKAGE NAME) for the class it names, or
(:FUNCTION PACKAGE NAME) for its function."
  (loop for designator in designators
        for kind = (if (keywordp (first designator)) (pop designator) :symbol)
        for (package name) = designator
        for symbol = (and (find-package package) (find-symbol name package))
        for object = (and symbol
                          (ecase kind
                            (:symbol symbol)
                            (:class (find-class symbol nil))
                            (:function (and (fboundp symbol) (fdefinition symbol)))))
        when object
          collect (cons (format nil "~(~a~) ~a::~a" kind package name)
                        (sb-ext:make-weak-pointer object))))

(defun survivor-paths (canaries)
  "For each canary still alive, a path of references that keeps it so.  Meant
to be called while the image is detached, so that no path runs through a
package or a class's list of methods; and for that reason it prints nothing."
  ;; The search comes first and is handed the weak pointers untouched.  To
  ;; ask a weak pointer for its value is to put the value on the stack, and
  ;; the stack is the first place the search would then find it.
  (let ((paths (sb-ext:search-roots (mapcar #'cdr canaries)
                                    :criterion :static :print nil)))
    (values paths
            (loop for (label . pointer) in canaries
                  unless (nth-value 1 (sb-ext:weak-pointer-value pointer))
                    collect label))))

(defun describe-node (object)
  "A one-line description of OBJECT that prints nothing of its contents."
  (let ((*print-pretty* nil) (*print-length* 4) (*print-level* 2))
    (typecase object
      (symbol (format nil "symbol ~a::~a"
                      (let ((package (symbol-package object)))
                        (if package (package-name package) "#"))
                      (symbol-name object)))
      (sb-kernel:fdefn (format nil "function cell of ~s" (sb-kernel:fdefn-name object)))
      (sb-kernel:code-component
       (format nil "code of ~s"
               (and (plusp (sb-kernel:code-n-entries object))
                    (sb-kernel:%simple-fun-name (sb-kernel:%code-entry-point object 0)))))
      (cons "a cons")
      (simple-vector (format nil "a vector of ~d" (length object)))
      (hash-table (format nil "a hash table of ~d" (hash-table-count object)))
      (package (format nil "package ~a" (package-name object)))
      (function (format nil "function ~s" (sb-kernel:%fun-name object)))
      (t (format nil "a ~s~@[ named ~s~]" (type-of object)
                 ;; A class says which.
                 (and (typep object 'sb-kernel:classoid)
                      (sb-kernel:classoid-name object)))))))

(defun print-survivor-paths (paths dead)
  (dolist (label dead)
    (format t "~&; ~a is dead~%" label))
  (loop for (target root . nodes) in paths
        do (format t "~&; ~a is alive, held from ~a by:~%"
                   (describe-node target)
                   (if (eq root :static) "the static heap" "a thread's stack or bindings"))
           (loop for (object . slot) in nodes
                 do (format t ";    ~a [~d]~%" (describe-node object) slot))))

(defun explain-holders ()
  "Every specializer's record of the methods specialized on it."
  (graph-holders (gather-clos)))

(defun shake-rounds (kept &key verbose explain (clos t))
  "Cut the bookkeeping links that hold symbols, classes and function cells
for no reason but that they exist, collect, and restore the links whose both
ends survived; and again, since one round's dead can be all that held the
next round's alive, until a round drops nothing.  Returns the number of
rounds, or NIL after explaining instead (see SHAKE).

What explaining needs is called by name, so that this function, which runs
the last collection of a delivery, does not hold it.  With CLOS NIL the image
has had CLOS taken out, and its classes and slot tables are left alone."
  (let* ((canaries (and explain (call-named "CANARIES" explain)))
         ;; Found now: after a round nothing may be left to find them by.
         (survivor-paths (and canaries (named-function "SURVIVOR-PATHS")))
         (print-paths (and canaries (named-function "PRINT-SURVIVOR-PATHS"))))
    (loop for round from 1
          do (multiple-value-bind (dropped links paths dead)
                 (on-a-clean-stack
                  (call-while-detached
                   (lambda ()
                    (let* ((holders (and canaries clos (call-named "EXPLAIN-HOLDERS")))
                           (classoids (gather-subclassoids))
                           (subclasses (and clos (gather-subclasses)))
                           (subclasses (and clos (detach-subclasses subclasses)))
                           (slot-tables (and clos (detach-slot-access-tables)))
                           (classoids (detach-subclassoids classoids))
                           (cells (detach-function-cells kept))
                           (symbols (detach-symbols kept)))
                      (when canaries
                        ;; A class lists the methods specialized on it, and
                        ;; the class T thousands; the shortest path to nearly
                        ;; anything would run through such a list and explain
                        ;; nothing.  Explaining ends the run, so the lists
                        ;; need not be put back.
                        (dolist (holder holders)
                          (setf (car holder) nil
                                (cdr holder) nil)))
                      (collecting-from-here)
                      (multiple-value-bind (paths dead)
                          (and canaries (funcall survivor-paths canaries))
                        (let ((links (+ (if clos (reattach-subclasses subclasses) 0)
                                        (if clos (reattach-slot-access-tables slot-tables) 0)
                                        (reattach-subclassoids classoids)
                                        (reattach-function-cells cells))))
                          (values (reattach-symbols symbols) links paths dead)))))))
               (when verbose
                 (format t "~&; polaroid: round ~d dropped ~d symbols and ~d other links~%"
                         round dropped links))
               (when canaries
                 (funcall print-paths paths dead)
                 (return nil))
               (when (and (zerop dropped) (zerop links))
                 (when clos (settle-clos))
                 (return round))))))

(defun shake (kept &key verbose explain keep-generators)
  "Discard everything the image cannot reach from the symbols in the table
KEPT and from whatever is live when this is called.

Methods that cannot be called go first.  Then come the rounds of
SHAKE-ROUNDS.  Before either, code is made to say what it calls, where the
collector is not otherwise told.

EXPLAIN is a list of (PACKAGE-NAME SYMBOL-NAME).  With it, the image is not
shaken to completion: after one round, a path of references from a root is
printed for each of those symbols still alive, and SHAKE returns NIL."
  (let ((*detached-error-reporter* #'report-detached-error))
    (flet ((record-calls ()
             ;; See cells.lisp.  By name, so that this function does not
             ;; hold what reads machine code through the last collection.
             (multiple-value-bind (calls pieces)
                 (on-a-clean-stack (call-named "RECORD-CALLS"))
               (when (and verbose (plusp calls))
                 (format t "~&; polaroid: found ~d calls that ~d pieces of code ~
                            make and the collector was not told of~%"
                         calls pieces)))))
      (record-calls)
      (flush-clos-caches :keep-generators keep-generators)
      (let ((removed (on-a-clean-stack
                      (drop-dead-methods kept :verbose verbose))))
        (when verbose
          (format t "~&; polaroid: removed ~d methods~%" removed)))
      ;; Again: taking methods out may have had code to generate.
      (record-calls))
    (shake-rounds kept :verbose verbose :explain explain)))

(defun shake-alone (kept &key verbose explain keep-generators)
  "SHAKE, with no other thread running."
  (on-a-clean-stack
   (call-with-no-other-thread
    (lambda ()
      (on-a-clean-stack
       (shake kept :verbose verbose :explain explain
                   :keep-generators keep-generators))))))
