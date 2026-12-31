(in-package :polaroid)

;;;; CLOS is one strongly connected graph.  A class lists its subclasses and
;;;; every method specialized on it; a method points at its generic function;
;;;; a generic function lists its methods; a method points at the classes it
;;;; specializes on.  The class T alone lists thousands of methods.  Left as
;;;; it is, nothing defined with DEFCLASS, DEFGENERIC or DEFMETHOD could ever
;;;; be collected, used or not.
;;;;
;;;; The rule applied here: a method lives when its generic function and all
;;;; the classes it specializes on live.  A generic function lives when
;;;; something calls it or names it; a class lives when something instantiates
;;;; it, tests for it, names it, or is a live subclass of it.
;;;;
;;;; That rule is circular.  What a method's body refers to is alive only if
;;;; the method is, and a method's body is where most classes and generic
;;;; functions get mentioned at all; it even refers to the very classes the
;;;; method specializes on.  So liveness is found from the bottom up.  Start
;;;; with no methods: whatever is alive then is alive by its own merits, and
;;;; the methods whose generic function and classes are among it qualify.
;;;; Attach those and look again; their bodies make more alive, and more
;;;; methods qualify.  When a pass qualifies no new method, the methods left
;;;; over are dead.
;;;;
;;;; Each pass has to know what a garbage collection would keep, and the only
;;;; sure way to know is to collect, which destroys what it does not keep.
;;;; So each pass is run in a forked child, on a copy of the image the child
;;;; is free to wreck; the child reports which generic functions and classes
;;;; survived and exits.
;;;;
;;;; While CLOS is taken apart it cannot dispatch: slots are then read and
;;;; written by location, and nothing in between calls a generic function.

(defvar *reporting-detached-error* nil)

(defun raw-note (text)
  "Write TEXT to stderr with nothing but a system call."
  (sb-alien:alien-funcall
   (sb-alien:extern-alien "write" (function sb-alien:long sb-alien:int
                                            sb-alien:c-string sb-alien:unsigned-long))
   2 text (length text)))

(defvar *detached-error-reporter* nil
  "A function to call with a condition signalled while the image is taken
apart, to say more about it than its type.  Unset for the last collection of
a delivery, where it would keep the printer and the debugger's stack walker
in every delivered image.")

(defun report-detached-error (condition)
  "Print what can be printed about CONDITION without dispatching."
  (let ((*print-pretty* nil)
        (out sb-impl::*stderr*))
    (when (typep condition 'type-error)
      (write-string "  expected " out)
      (prin1 (type-error-expected-type condition) out)
      (write-string ", got a " out)
      (let ((datum (type-error-datum condition)))
        (prin1 (if (sb-kernel:%instancep datum)
                   (sb-kernel:classoid-name
                    (sb-kernel:layout-classoid (sb-kernel:%instance-layout datum)))
                   datum)
               out))
      (terpri out))
    (when (typep condition 'simple-condition)
      (write-string "  " out)
      (prin1 (simple-condition-format-control condition) out)
      (terpri out))
    (when (typep condition 'cell-error)
      (write-string "  about " out)
      (prin1 (cell-error-name condition) out)
      (terpri out))
    (let ((depth 0))
      (sb-debug:map-backtrace
       (lambda (frame)
         (when (< (incf depth) 30)
           (let ((name (sb-di:debug-fun-name (sb-di:frame-debug-fun frame))))
             (write-string "  in " out)
             (if (or (stringp name) (symbolp name))
                 (princ name out)
                 (write-string "(a function with a list for a name)" out))
             (terpri out))))))
    (finish-output out)))

(defun call-while-detached (function)
  "Call FUNCTION, which runs while CLOS cannot dispatch and packages hold no
symbols.  An error in there cannot be reported the usual way, because
printing a condition dispatches; say what can be said by plainer means, and
give up."
  (handler-bind
      ((serious-condition
         (lambda (condition)
           ;; If even this fails, it must not fail again inside itself.
           (when *reporting-detached-error*
             (exit-now 9))
           (setf *reporting-detached-error* t)
           (raw-note "polaroid: an error while the image was taken apart: ")
           (raw-note (symbol-name
                      (sb-kernel:classoid-name
                       (sb-kernel:layout-classoid
                        (sb-kernel:%instance-layout condition)))))
           (raw-note (string #\Newline))
           (when *detached-error-reporter*
             (funcall *detached-error-reporter* condition))
           (exit-now 1))))
    (on-a-clean-stack (funcall function))))

(defun slot-location (object slot-name)
  (sb-mop:slot-definition-location
   (or (find slot-name (sb-mop:class-slots (class-of object))
             :key #'sb-mop:slot-definition-name)
       (error "~s has no slot named ~s" object slot-name))))

(defmacro instance-slot (object location)
  `(sb-mop:standard-instance-access ,object ,location))

(defmacro function-slot (object location)
  `(sb-mop:funcallable-standard-instance-access ,object ,location))

(defun all-metaobjects ()
  "Every generic function and every class in the heap."
  (let ((generic-functions '()) (classes '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (cond ((= widetag sb-vm:funcallable-instance-widetag)
              (when (typep object 'standard-generic-function)
                (push object generic-functions)))
             ((= widetag sb-vm:instance-widetag)
              (when (typep object 'class)
                (push object classes)))))
     :all)
    ;; A metaclass's prototype is an instance of it that was allocated and
    ;; never initialized: a class or generic function in type only.
    (values (remove-if-not (lambda (generic-function)
                             (slot-boundp generic-function 'sb-pcl::methods))
                           generic-functions)
            (remove-if-not (lambda (class)
                             (slot-boundp class 'sb-pcl::direct-subclasses))
                           classes))))

(defun dispatch-machinery-p (generic-function)
  "True of the generic functions CLOS itself calls in order to dispatch: the
metaobject protocol.  Their caches only ever see metaobjects, and they cannot
all be reset at once, since recomputing any one of them calls the others."
  (let* ((name (sb-mop:generic-function-name generic-function))
         (symbol (cond ((symbolp name) name)
                       ((and (consp name) (eq (car name) 'setf) (symbolp (cadr name)))
                        (cadr name)))))
    (and symbol
         (member (symbol-package symbol)
                 (load-time-value (list (find-package "SB-PCL") (find-package "SB-MOP")))))))

(defun flush-clos-caches (&key keep-generators)
  "Return generic functions to their undispatched state and empty the caches
that remember which classes have been seen.  Those caches hold classes and
method functions for no better reason than that they were used once while the
image was being built.  With KEEP-GENERATORS the code generators made while
it was built stay, for an image that will have no compiler to remake them."
  (let ((flushed 0))
    (dolist (generic-function (all-metaobjects))
      (unless (dispatch-machinery-p generic-function)
        (sb-pcl::flush-effective-method-cache generic-function)
        (sb-pcl::update-dfun generic-function)
        (incf flushed)))
    (maphash (lambda (key table)
               (declare (ignore key))
               (setf (sb-pcl::pv-table-cache table) nil))
             sb-pcl::*pv-tables*)
    ;; Dispatch code is generated from templates and the generators cached
    ;; under the template's form, which can name the generic function it was
    ;; first wanted for.  Those SBCL was built with are keyed by forms that
    ;; name nothing; the rest are regenerated on demand.
    (let ((unwanted '()))
      (maphash (lambda (form generator)
                 (if (or keep-generators (sb-pcl::fgen-system generator))
                     (setf (sb-pcl::fgen-generator-lambda generator) nil)
                     (push form unwanted)))
               sb-pcl::*fgens*)
      (dolist (form unwanted)
        (remhash form sb-pcl::*fgens*)))
    flushed))

(defstruct (clos-graph (:conc-name graph-))
  "Every generic function, class and method, each held by a weak pointer and
known by its index, with the links between them as indices.  It holds nothing
alive, so a child can inherit it and still see what dies."
  generic-functions                     ; vector of weak pointers
  methods-locations                     ; vector: where each keeps its methods
  generic-function-methods              ; vector: each one's method indices, in order
  classes                               ; vector of weak pointers
  methods                               ; vector of weak pointers
  method-generic-function               ; vector: each method's generic function index
  method-classes                        ; vector: indices of the classes it specializes on
  method-holders                        ; vector: its specializers' direct-method holders
  holders)                              ; every specializer's holder, a cons

(defun gather-clos ()
  (multiple-value-bind (generic-functions classes) (all-metaobjects)
    (let ((class-index (make-hash-table :test 'eq))
          (holder-of (make-hash-table :test 'eq))
          (methods-location-of (make-hash-table :test 'eq))
          (methods '())
          (method-count 0)
          (method-generic-function '())
          (method-classes '())
          (method-holders '())
          (generic-function-methods '()))
      (flet ((holder (specializer)
               (or (gethash specializer holder-of)
                   (setf (gethash specializer holder-of)
                         (sb-pcl::specializer-method-holder specializer)))))
        (loop for class in classes
              for index from 0
              do (setf (gethash class class-index) index)
                 (holder class))
        (loop for generic-function in generic-functions
              for index from 0
              do (let ((indices '()))
                   (dolist (method (sb-mop:generic-function-methods generic-function))
                     (let ((specializers (sb-mop:method-specializers method)))
                       (push method methods)
                       (push index method-generic-function)
                       ;; An EQL specializer lives and dies with its methods,
                       ;; so only classes are conditions on a method.
                       (push (loop for specializer in specializers
                                   for class = (gethash specializer class-index)
                                   when class collect class)
                             method-classes)
                       (push (mapcar #'holder (remove-duplicates specializers))
                             method-holders)
                       (push method-count indices)
                       (incf method-count)))
                   (push (nreverse indices) generic-function-methods)))
        (flet ((weak (objects)
                 (map 'simple-vector #'sb-ext:make-weak-pointer objects)))
          (make-clos-graph
           :generic-functions (weak generic-functions)
           :methods-locations
           (map 'simple-vector
                (lambda (generic-function)
                  (let ((class (class-of generic-function)))
                    (or (gethash class methods-location-of)
                        (setf (gethash class methods-location-of)
                              (slot-location generic-function 'sb-pcl::methods)))))
                generic-functions)
           :generic-function-methods (coerce (nreverse generic-function-methods) 'simple-vector)
           :classes (weak classes)
           :methods (weak (nreverse methods))
           :method-generic-function (coerce (nreverse method-generic-function) 'simple-vector)
           :method-classes (coerce (nreverse method-classes) 'simple-vector)
           :method-holders (coerce (nreverse method-holders) 'simple-vector)
           :holders (loop for holder being the hash-values of holder-of
                          collect holder)))))))

(defun attach-qualified-methods (graph qualified)
  "Leave each generic function with just its methods marked in QUALIFIED, and
each specializer listing just those.  The other methods are then referred to
by nothing."
  (let ((methods (graph-methods graph))
        (per-holder (make-hash-table :test 'eq)))
    (loop for pointer across (graph-generic-functions graph)
          for location across (graph-methods-locations graph)
          for indices across (graph-generic-function-methods graph)
          for generic-function = (sb-ext:weak-pointer-value pointer)
          when generic-function
            do (setf (function-slot generic-function location)
                     (loop for index in indices
                           when (= 1 (sbit qualified index))
                             collect (sb-ext:weak-pointer-value (svref methods index)))))
    (loop for index from 0 below (length methods)
          when (= 1 (sbit qualified index))
            do (dolist (holder (svref (graph-method-holders graph) index))
                 (push (sb-ext:weak-pointer-value (svref methods index))
                       (gethash holder per-holder))))
    ;; A holder is (VECTOR-OF-METHODS . CACHED-LIST-OF-GENERIC-FUNCTIONS).
    (dolist (holder (graph-holders graph))
      (let ((methods (gethash holder per-holder)))
        (setf (car holder) (and methods (coerce methods 'simple-vector))
              (cdr holder) nil)))))

(defun newly-qualified (graph qualified generic-functions-alive classes-alive)
  "Mark in QUALIFIED each method whose generic function and classes are alive.
Returns how many were not marked before."
  (let ((added 0))
    (dotimes (index (length (graph-methods graph)) added)
      (when (and (zerop (sbit qualified index))
                 (= 1 (aref generic-functions-alive
                            (svref (graph-method-generic-function graph) index)))
                 (every (lambda (class) (= 1 (aref classes-alive class)))
                        (svref (graph-method-classes graph) index)))
        (setf (sbit qualified index) 1)
        (incf added)))))

(defun survivors-with (graph qualified kept)
  "Which generic functions and classes would survive a collection if the
methods in QUALIFIED were the only ones.  Found out by doing it, in a child.
Returns two vectors of 0s and 1s."
  (let* ((generic-function-count (length (graph-generic-functions graph)))
         (report
           (on-a-clean-stack
            (call-in-child
             (lambda (send)
               (call-while-detached
               (lambda ()
                 (let ((classoids (gather-subclassoids))
                       (subclasses (gather-subclasses)))
                   (attach-qualified-methods graph qualified)
                   (detach-slot-access-tables)
                   (detach-subclasses subclasses)
                   (detach-subclassoids classoids)
                   (detach-function-cells kept)
                   (detach-symbols kept)
                   (collecting-from-here)
                   (flet ((alive (pointers)
                            (map '(vector (unsigned-byte 8))
                                 (lambda (pointer)
                                   (if (sb-ext:weak-pointer-value pointer) 1 0))
                                 pointers)))
                     (funcall send (alive (graph-generic-functions graph)))
                     (funcall send (alive (graph-classes graph))))))))))))
    (unless (= (length report)
               (+ generic-function-count (length (graph-classes graph))))
      (error "A child process examining the image reported ~d objects of ~d."
             (length report)
             (+ generic-function-count (length (graph-classes graph)))))
    (values (subseq report 0 generic-function-count)
            (subseq report generic-function-count))))

(defun drop-dead-methods (kept &key verbose)
  "Remove every method that is not alive by the rule above.  Returns how many
were removed."
  (let* ((graph (gather-clos))
         (qualified (make-array (length (graph-methods graph))
                                :element-type 'bit :initial-element 0)))
    (loop for pass from 1
          do (multiple-value-bind (generic-functions-alive classes-alive)
                 (on-a-clean-stack
                  (survivors-with graph qualified kept))
               (let ((added (newly-qualified graph qualified
                                             generic-functions-alive classes-alive)))
                 (when verbose
                   (format t "~&; polaroid: pass ~d: ~d generic functions and ~d classes alive, ~d more methods~%"
                           pass (count 1 generic-functions-alive) (count 1 classes-alive) added)
                   (finish-output))
                 (when (zerop added)
                   (return)))))
    (attach-qualified-methods graph qualified)
    (count 0 qualified)))

;;; A method that reads slots of its arguments does so through a table of
;;; the slot names involved, and those tables are interned in a global one,
;;; keyed by the names.  A name is a symbol; a symbol that names a class or a
;;; generic function keeps it.  So the table of tables is weakened too: a
;;; slot-access table lives while some method's code still holds it.

(defun detach-slot-access-tables ()
  (let ((tables '()))
    (maphash (lambda (names table)
               (declare (ignore names))
               (push (sb-ext:make-weak-pointer table) tables))
             sb-pcl::*pv-tables*)
    (clrhash sb-pcl::*pv-tables*)
    ;; The lists of names are interned as well, in a set of their own.  The
    ;; empty one that replaces it hashes and compares as the old one did:
    ;; how SBCL hashes a list of symbols has changed between versions.
    (let ((old sb-pcl::*slot-name-lists*))
      (setf sb-pcl::*slot-name-lists*
            (sb-int:make-hashset 64
                                 (sb-impl::hashset-test-function old)
                                 (sb-impl::hashset-hash-function old))))
    tables))

(defun reattach-slot-access-tables (detached)
  "Enter the surviving tables again.  Returns how many died."
  (let ((dropped 0))
    (dolist (pointer detached dropped)
      (let ((table (sb-ext:weak-pointer-value pointer)))
        (cond (table
               (let ((names (sb-pcl::pv-table-slot-name-lists table)))
                 (dolist (list names)
                   (when list
                     (sb-int:hashset-insert-if-absent sb-pcl::*slot-name-lists*
                                                      list #'identity)))
                 (setf (gethash names sb-pcl::*pv-tables*) table)))
              (t (incf dropped)))))))

;;; A class's list of its direct subclasses is bookkeeping of the same kind,
;;; and simpler: a subclass does not live because its superclass knows of it.

(defun gather-subclasses ()
  "For each class, where it keeps its direct subclasses and what they are,
everything held weakly."
  (let ((location-of (make-hash-table :test 'eq)))
    (loop for class in (nth-value 1 (all-metaobjects))
          collect (list (sb-ext:make-weak-pointer class)
                        (let ((metaclass (class-of class)))
                          (or (gethash metaclass location-of)
                              (setf (gethash metaclass location-of)
                                    (slot-location class 'sb-pcl::direct-subclasses))))
                        (mapcar #'sb-ext:make-weak-pointer
                                (sb-mop:class-direct-subclasses class))))))

(defun detach-subclasses (gathered)
  (loop for (pointer location) in gathered
        do (setf (instance-slot (sb-ext:weak-pointer-value pointer) location) '()))
  gathered)

(defun reattach-subclasses (detached)
  "Give each surviving class back its surviving subclasses.  Returns the
number of links dropped."
  (let ((dropped 0))
    (loop for (pointer location subclasses) in detached
          for class = (sb-ext:weak-pointer-value pointer)
          do (if (null class)
                 (incf dropped (length subclasses))
                 (let ((alive '()))
                   (dolist (subclass subclasses)
                     (let ((subclass (sb-ext:weak-pointer-value subclass)))
                       (if subclass
                           (push subclass alive)
                           (incf dropped))))
                   (setf (instance-slot class location) (nreverse alive)))))
    dropped))

(defun settle-clos ()
  "Once shaking is over, have each generic function recompute what it derives
from its set of methods, since that set may have shrunk."
  (dolist (generic-function (all-metaobjects))
    (unless (dispatch-machinery-p generic-function)
      (when (sb-mop:generic-function-methods generic-function)
        (sb-pcl::set-arg-info generic-function))
      (sb-pcl::update-dfun generic-function))))
