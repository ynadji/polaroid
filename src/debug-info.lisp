(in-package :polaroid)

;;;; Every compiled component carries a COMPILED-DEBUG-INFO: for each of its
;;;; functions, packed tables locating variables and source forms at every
;;;; PC, then the function's name, lambda list, docstring, type and
;;;; cross-references.  That is several megabytes the debugger alone reads.
;;;;
;;;; It also pins things.  A function named (FAST-METHOD PRINT-OBJECT (FOO T))
;;;; refers to the symbol FOO, a symbol is how a class is found, and so a
;;;; method on a class nothing else uses keeps that class alive by its name.
;;;;
;;;; Stripping rewrites each debug info in place down to what finding a
;;;; frame's function needs: its PC range and a name.  The frame layout
;;;; offsets the debugger unwinds with are kept; variables, source locations,
;;;; lambda lists, docstrings and cross-references go.  Names that are lists
;;;; become their printed strings, which refer to no symbol.

;;; The packed function map's format, from SBCL's src/code/debug-info.lisp.
;;; SBCL drops these constants from its own image once it is built, so they
;;; are repeated here.
(define-symbol-macro +returns-byte+ (byte 2 5))
(defconstant +returns-standard+ 0)
(defconstant +returns-specified+ 1)
(defconstant +variables-bit+ (ash 1 0))
(defconstant +blocks-bit+ (ash 1 1))
(defconstant +non-minimal-arguments-bit+ (ash 1 2))
(defconstant +tlf-number-bit+ (ash 1 3))
(defconstant +closure-save-bit+ (ash 1 4))
(defconstant +bsp-save-bit+ (ash 1 5))
(defconstant +previous-name-bit+ (ash 1 6))
(defconstant +key-argument-keyword+ 5)
(defconstant +key-argument-packaged+ 6)
(defconstant +key-argument-uninterned+ 7)

(defun slot-index (structure slot)
  (sb-kernel:dsd-index
   (or (find slot (sb-kernel:dd-slots (sb-kernel:find-defstruct-description structure))
             :key #'sb-kernel:dsd-name :test #'string=)
       (error "~s has no slot named ~a" structure slot))))

(defun function-slots-start ()
  "The index in a COMPILED-DEBUG-INFO of the first of the four slots it has
for each function of its component: the slot named REST.  Stripping writes
through raw slot indices, so check against a function whose name is known
that this SBCL does keep names there, and refuse to go on if not."
  (let* ((start (slot-index 'sb-c::compiled-debug-info "REST"))
         (function (sb-kernel:%fun-fun #'slot-index))
         (code (sb-kernel:fun-code-header function))
         (info (sb-kernel:%code-debug-info code)))
    (unless (and (>= (sb-kernel:%instance-length info)
                     (+ start (* (sb-kernel:code-n-entries code)
                                 sb-vm:code-slots-per-simple-fun)))
                 (dotimes (index (sb-kernel:code-n-entries code) t)
                   (unless (eq (sb-kernel:%instance-ref
                                info (+ start
                                        (* index sb-vm:code-slots-per-simple-fun)
                                        sb-vm:simple-fun-name-slot))
                               (sb-kernel:%simple-fun-name
                                (sb-kernel:%code-entry-point code index)))
                     (return nil))))
      (error "This SBCL (~a) lays debug info out in a way polaroid does not ~
              know; :DEBUG-INFO :KEEP leaves it alone."
             (lisp-implementation-version)))
    start))

(defun function-slots-count (info start)
  "How many functions INFO has slots for.  SBCL before 2.6.6 allocates one
slot more than it uses, so the length is not always a whole number of
functions past START."
  (floor (- (sb-kernel:%instance-length info) start)
         sb-vm:code-slots-per-simple-fun))

(defun var-integer (bytes index)
  "Read a variable-length integer; return it and the index after it."
  (sb-c::read-var-integer bytes index))

(defun skip-var-string (bytes index)
  (multiple-value-bind (length index) (var-integer bytes index)
    (dotimes (i length index)
      (setf index (nth-value 1 (var-integer bytes index))))))

(defun compound-name-string (name)
  "The printed form of NAME, with every symbol qualified by its package."
  (let ((string (with-standard-io-syntax
                  (let ((*package* (find-package :keyword))
                        (*print-readably* nil))
                    (prin1-to-string name)))))
    (if (every (lambda (char) (typep char 'base-char)) string)
        (coerce string 'simple-base-string)
        string)))

(defparameter *named-for-libraries*
  (remove nil (list (find-symbol "%MAKE-DISPATCH-MACRO-CHAR" "SB-IMPL")))
  "Functions of SBCL's whose inner functions libraries know by name, found
when polaroid is loaded.  named-readtables asks a reader macro's function
its name to tell the reader's own dispatcher for # from a user's, and takes
two readtables that both have the dispatcher to agree; with the name gone,
merging any two readtables was a conflict.")

(defun make-name-stripper (names)
  "A function from a function's name to the name it is to have afterwards.
NAMES is :KEEP to leave names alone, :STRINGS to print list names to strings,
or :NONE to give every function with a list name the same one."
  (let ((strings (make-hash-table :test 'equal)))
    (lambda (name)
      (cond ((eq names :keep) name)
            ;; A symbol, or (SETF symbol): the name the function is defined
            ;; under, which is alive as long as the definition is.
            ((or (atom name)
                 (and (member (car name) '(setf sb-pcl::slot-accessor))
                      (null (cddr name))
                      (symbolp (cadr name))))
             name)
            ;; (LAMBDA (...) :IN function), for a function others know.
            ((member (car (last name)) *named-for-libraries*) name)
            ((eq names :none) "function")
            (t (or (gethash name strings)
                   (setf (gethash name strings) (compound-name-string name))))))))

(defun strip-fun-map (info strip-name new-component-name)
  "Repack INFO's function map with only names, frame offsets and PCs.
Returns the new map and the new vector of names it indexes."
  (let* ((map (sb-c::decompress (sb-c::compiled-debug-info-fun-map info)))
         (contexts (sb-c::compiled-debug-info-contexts info))
         (end (length map))
         (out (make-array (min end 64) :element-type '(unsigned-byte 8)
                                       :fill-pointer 0 :adjustable t))
         (names (make-array 4 :fill-pointer 0 :adjustable t))
         (old-name (sb-c::compiled-debug-info-name info))
         (previous new-component-name)
         (i 0))
    (flet ((next ()
             (multiple-value-bind (value index) (var-integer map i)
               (setf i index)
               value)))
      (loop while (< i end)
            do (let* ((options (aref map i))
                      (flags (aref map (1+ i)))
                      closure-save bsp-save)
                 (incf i 2)
                 (unless (logtest flags +previous-name-bit+)
                   (setf old-name (sb-di::compact-vector-ref contexts (next))))
                 (when (logtest flags +variables-bit+)
                   (incf i (next)))
                 (when (logtest flags +blocks-bit+)
                   (incf i (next)))
                 (when (logtest flags +tlf-number-bit+)
                   (next))
                 (when (logtest flags +non-minimal-arguments-bit+)
                   (dotimes (argument (next))
                     (let ((code (next)))
                       (cond ((or (= code +key-argument-keyword+)
                                  (= code +key-argument-uninterned+))
                              (setf i (skip-var-string map i)))
                             ((= code +key-argument-packaged+)
                              (setf i (skip-var-string map (skip-var-string map i))))))))
                 (when (= (ldb +returns-byte+ options)
                          +returns-specified+)
                   (dotimes (value (next))
                     (next)))
                 (when (logtest flags +closure-save-bit+)
                   (setf closure-save (next)))
                 (when (logtest flags +bsp-save-bit+)
                   (setf bsp-save (next)))
                 (let* ((code-start (next))
                        (start (next))
                        (elsewhere (next))
                        (name (funcall strip-name old-name))
                        (same-name (eq name previous))
                        (new-options options))
                   (setf (ldb +returns-byte+ new-options)
                         +returns-standard+)
                   (vector-push-extend new-options out)
                   (vector-push-extend
                    (logior (if closure-save +closure-save-bit+ 0)
                            (if bsp-save +bsp-save-bit+ 0)
                            (if same-name +previous-name-bit+ 0))
                    out)
                   (unless same-name
                     (setf previous name)
                     (sb-c::write-var-integer (or (position name names :test #'eq)
                                                  (vector-push-extend name names))
                                              out))
                   (when closure-save (sb-c::write-var-integer closure-save out))
                   (when bsp-save (sb-c::write-var-integer bsp-save out))
                   (sb-c::write-var-integer code-start out)
                   (sb-c::write-var-integer start out)
                   (sb-c::write-var-integer elsewhere out)))))
    (values (coerce out '(simple-array (unsigned-byte 8) (*)))
            ;; The same compact form the compiler dumps: a lone name stands
            ;; for itself, several go in a vector.
            (if (= (length names) 1)
                (aref names 0)
                (coerce names 'simple-vector)))))

(defun make-anonymous-debug-info (template function-count start)
  "A debug info saying nothing, for a component of FUNCTION-COUNT functions:
one debug function named \"function\" covering every PC.  TEMPLATE is any
debug info, copied for its fixed slots; START is where the slots for each
function begin."
  (let* ((end (+ start (* function-count sb-vm:code-slots-per-simple-fun)))
         ;; As long as SBCL would have made it, spare slot and all.
         (length (+ end (- (sb-kernel:%instance-length template)
                           start
                           (* (function-slots-count template start)
                              sb-vm:code-slots-per-simple-fun))))
         (info (sb-kernel:%make-instance length))
         (name "function"))
    (setf (sb-kernel:%instance-layout info) (sb-kernel:%instance-layout template))
    (dotimes (index (- length sb-vm:instance-data-start))
      (setf (sb-kernel:%instance-ref info (+ index sb-vm:instance-data-start)) nil))
    (setf (sb-kernel:%instance-ref info (slot-index 'sb-c::compiled-debug-info "NAME")) name
          (sb-kernel:%instance-ref info (slot-index 'sb-c::compiled-debug-info "SOURCE"))
          (sb-kernel:%instance-ref template (slot-index 'sb-c::compiled-debug-info "SOURCE"))
          (sb-kernel:%instance-ref info (slot-index 'sb-c::compiled-debug-info "PACKAGE"))
          (find-package :common-lisp)
          ;; One function, of no particular kind, named as the component is,
          ;; starting at PC 0: found whatever PC is asked about.
          (sb-kernel:%instance-ref info (slot-index 'sb-c::compiled-debug-info "FUN-MAP"))
          (coerce (list 0 +previous-name-bit+ 0 0 0) '(simple-array (unsigned-byte 8) (*)))
          (sb-kernel:%instance-ref info (slot-index 'sb-c::compiled-debug-info "CONTEXTS")) name)
    (loop for base from start below end by sb-vm:code-slots-per-simple-fun
          do (setf (sb-kernel:%instance-ref info (+ base sb-vm:simple-fun-name-slot)) name))
    info))

(defparameter *raw-slot-internals*
  (list (find-symbol "*RAW-SLOT-DATA*" "SB-KERNEL")
        (find-symbol "RAW-SLOT-DATA-ACCESSOR-FUN" "SB-KERNEL"))
  "The table of the ways a structure stores a slot raw and the function that
gives each one's getter, by name: found when polaroid is loaded, since a
shaken image may no longer have the symbols.  (In a variable and not in
LOAD-TIME-VALUE: SBCL 2.5.2's compiler dies of SYMBOL-VALUE of one.)")

(defun components-known-by-name ()
  "The components of functions identified by the name in their debug info,
which must therefore keep it.  DEFSTRUCT finds the setter for a slot stored
raw, a double float for one, by looking at what the getter is called;
anonymous getters left a program unable to define such a structure."
  (append
   (destructuring-bind (table accessor) *raw-slot-internals*
     (and table accessor (boundp table) (fboundp accessor)
          (map 'list (lambda (data)
                       (sb-kernel:fun-code-header
                        (sb-kernel:%fun-fun (funcall accessor data))))
               (symbol-value table))))
   ;; The reader's dispatcher for #: see *NAMED-FOR-LIBRARIES*.
   (let ((dispatcher (get-macro-character #\# (copy-readtable nil))))
     (and (functionp dispatcher)
          (list (sb-kernel:fun-code-header (sb-kernel:%fun-fun dispatcher)))))))

(defun expected-faults-slot ()
  "Where a component's debug info lists the instructions that may fault and
are meant to, or NIL if this SBCL's has no such list.  On x86-64 some code
reads through a pointer without first asking whether there is anything
there, and the runtime, handed the fault, looks here to see that it was
provided for.  The function a new thread starts in does.  This is not debug
information, for all that it is kept with it: a component that has such a
list has to keep it, or the first thread started ends the program."
  (let ((slot (find "EH-LOCS"
                    (sb-kernel:dd-slots (sb-kernel:find-defstruct-description
                                         'sb-c::compiled-debug-info))
                    :key (lambda (slot) (symbol-name (sb-kernel:dsd-name slot)))
                    :test #'string=)))
    (and slot (sb-kernel:dsd-index slot))))

(defun share-debug-info (keep-type-p)
  "Give every component none of whose functions has a docstring or a type
worth keeping one of a handful of shared debug infos, by its number of functions, in place of
its own.  Returns how many components now share."
  (let ((start (function-slots-start))
        (shared (make-hash-table))
        (named (components-known-by-name))
        (faults (expected-faults-slot))
        (components '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (and (= widetag sb-vm:code-header-widetag)
                  (typep (sb-kernel:%code-debug-info object) 'sb-c::compiled-debug-info)
                  (not (member object named :test #'eq))
                  (not (and faults
                            (sb-kernel:%instance-ref (sb-kernel:%code-debug-info object)
                                                     faults))))
         (push object components)))
     :all)
    (let ((count 0))
      (dolist (component components count)
        (let* ((info (sb-kernel:%code-debug-info component))
               (function-count (function-slots-count info start)))
          (unless (loop repeat function-count
                        for base from start by sb-vm:code-slots-per-simple-fun
                        thereis (or
                                 ;; A docstring that stripping left.
                                 (sb-kernel:%instance-ref
                                  info (+ base sb-vm:simple-fun-source-slot))
                                 (and (sb-kernel:%instance-ref
                                       info (+ base sb-vm:simple-fun-info-slot))
                                      (funcall keep-type-p
                                               (sb-kernel:%instance-ref
                                                info (+ base sb-vm:simple-fun-name-slot))))))
            (setf (sb-kernel:%code-debug-info component)
                  (or (gethash function-count shared)
                      (setf (gethash function-count shared)
                            (make-anonymous-debug-info info function-count start))))
            (incf count)))))))

(defun strip-debug-info (&key (names :strings) (keep-type-p (constantly t))
                             documentation)
  "Reduce the debug info of every compiled component to PC ranges and names.
A function keeps its recorded type only if KEEP-TYPE-P accepts its name: the
compiler reads those types when compiling calls to the function, and a type
names classes.  It keeps its docstring only if DOCUMENTATION is true.
Returns the number of components rewritten."
  (let ((name-slot (slot-index 'sb-c::compiled-debug-info "NAME"))
        (source-slot (slot-index 'sb-c::compiled-debug-info "SOURCE"))
        (package-slot (slot-index 'sb-c::compiled-debug-info "PACKAGE"))
        (map-slot (slot-index 'sb-c::compiled-debug-info "FUN-MAP"))
        (contexts-slot (slot-index 'sb-c::compiled-debug-info "CONTEXTS"))
        (start (function-slots-start))
        (strip-name (make-name-stripper names))
        (source (sb-c::make-debug-source))
        (package (find-package :common-lisp))
        (infos '()))
    ;; Collect first: rewriting allocates, and the heap walk should not have
    ;; to cope with that.
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (= widetag sb-vm:code-header-widetag)
         (let ((info (sb-kernel:%code-debug-info object)))
           (when (typep info 'sb-c::compiled-debug-info)
             (push info infos)))))
     :all)
    ;; The debugger caches unpacked maps keyed by the info being rewritten.
    (setf sb-di::*uncompacted-fun-maps* nil
          sb-di::*compiled-debug-funs* nil)
    (dolist (info infos (length infos))
      (let ((component-name (funcall strip-name (sb-c::compiled-debug-info-name info))))
        (multiple-value-bind (map contexts) (strip-fun-map info strip-name component-name)
          (setf (sb-kernel:%instance-ref info name-slot) component-name
                (sb-kernel:%instance-ref info source-slot) source
                (sb-kernel:%instance-ref info package-slot) package
                (sb-kernel:%instance-ref info map-slot) map
                (sb-kernel:%instance-ref info contexts-slot) contexts))
        ;; Then four slots for each function the component defines.
        (loop repeat (function-slots-count info start)
              for base from start by sb-vm:code-slots-per-simple-fun
              do (flet ((slot (offset) (+ base offset)))
                   (let ((name (sb-kernel:%instance-ref info (slot sb-vm:simple-fun-name-slot)))
                         (type (sb-kernel:%instance-ref info (slot sb-vm:simple-fun-info-slot)))
                         (source (sb-kernel:%instance-ref info (slot sb-vm:simple-fun-source-slot))))
                     (setf (sb-kernel:%instance-ref info (slot sb-vm:simple-fun-name-slot))
                           (funcall strip-name name)
                           (sb-kernel:%instance-ref info (slot sb-vm:simple-fun-arglist-slot)) nil
                           ;; The docstring alone, or (source form . docstring).
                           (sb-kernel:%instance-ref info (slot sb-vm:simple-fun-source-slot))
                           (and documentation
                                (typecase source
                                  ((cons t string) (cdr source))
                                  (string source)))
                           ;; Type alone, or (type . cross-references), or the
                           ;; cross-references alone in a vector.
                           (sb-kernel:%instance-ref info (slot sb-vm:simple-fun-info-slot))
                           (and (funcall keep-type-p name)
                                (typecase type
                                  ((cons t simple-vector) (car type))
                                  (simple-vector nil)
                                  (t type)))))))))))

;;;; A name that is no longer a list
;;;;
;;;; CLOS makes the function it calls a method by out of the faster one the
;;;; method was compiled to, and to name the one after the other it asks the
;;;; faster one its name and takes the CAR of the answer.  That is safe of
;;;; SBCL's own names, which are symbols and lists.  It is not of the strings
;;;; stripping leaves, and so in a stripped image defining a class with
;;;; accessors signalled a type error, and so did a DEFMETHOD compiled into a
;;;; function and run later: both make a method of a function that was
;;;; there, and named, before.

(defvar *names-tolerated* nil
  "True once CLOS has been taught about names that are not lists.")

(defun nameless (function)
  "A function that does what FUNCTION does and has NIL for a name."
  (funcall (internal "SET-CLOSURE-NAME" "SB-IMPL")
           (lambda (&rest arguments) (apply function arguments))
           t nil))

(defun tolerant (original)
  "ORIGINAL, which is CLOS's function for making a method's function of its
faster one, never shown a name that is not a list.  Made here and not where
it is wanted: a closure belongs to the code of the function that makes it."
  (lambda (function plist)
    (funcall original
             (if (listp (sb-kernel:%fun-name function))
                 function
                 (nameless function))
             plist)))

(defun tolerate-stripped-names ()
  "Have CLOS make methods of functions whose names stripping has replaced."
  (let ((name (internal "METHOD-FUNCTION-FROM-FAST-FUNCTION" "SB-PCL")))
    (when (and (not *names-tolerated*)
               name (fboundp name)
               (internal "SET-CLOSURE-NAME" "SB-IMPL"))
      (setf *names-tolerated* t)
      (sb-ext:without-package-locks
        (setf (fdefinition name) (tolerant (fdefinition name)))))))
