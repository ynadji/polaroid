(in-package :polaroid)

;;;; Delivering without CLOS.
;;;;
;;;; A program that defines no classes of its own still runs on CLOS, because
;;;; SBCL does: printing any object calls the generic function PRINT-OBJECT,
;;;; closing a stream calls the generic function CLOSE.  A megabyte of code
;;;; stands behind every generic function, to work out which methods apply to
;;;; which classes and to generate the code that calls them, and as much
;;;; again in classes, slot definitions and caches for it to work on.
;;;;
;;;; But once a program is delivered and can define nothing, all of that has
;;;; one answer per class, and the answer can be worked out beforehand.  So
;;;; each generic function still alive is frozen: for every class in the
;;;; image CLOS is asked, while it is there to ask, what calling the generic
;;;; function on an instance would run, and the answers go in a table by
;;;; class.  An ordinary function that looks its first argument's class up
;;;; in that table then takes the generic function's place, and CLOS can go:
;;;; its functions, its classes, and the table each structure type carries
;;;; of the functions that read and write its slots.
;;;;
;;;; This works for a generic function that dispatches on its first argument
;;;; alone, as all of SBCL's own that matter do.  It does not work for a
;;;; program that defines classes with DEFCLASS: making an instance and
;;;; reading its slots are CLOS's doing.  Such a program is refused.

(defun sbcl-package-p (package)
  "True of the packages that come with SBCL."
  (and package
       (let ((name (package-name package)))
         (or (string= name "COMMON-LISP")
             (string= name "KEYWORD")
             (and (> (length name) 3) (string= name "SB-" :end1 3))))))

(defun function-name-symbol (name)
  "The symbol a function name is about: itself, the FOO of (SETF FOO), or the
operator of one of CLOS's names, such as (SB-PCL::FAST-METHOD FOO (T))."
  (cond ((symbolp name) name)
        ((and (consp name) (eq (car name) 'setf) (consp (cdr name)) (symbolp (cadr name)))
         (cadr name))
        ((and (consp name) (symbolp (car name))) (car name))))

(defun from-clos-p (function)
  "True if FUNCTION's code is from CLOS's own source files.  Needs
*CODE-ORIGINS*."
  (let* ((code (function-code function))
         (origin (and code *code-origins* (gethash code *code-origins*))))
    (and origin (search "SRC;PCL;" (car origin)) t)))

(defun fast-caller (function pv next)
  ;; A function of its own, as is the next: a closure belongs to the code of
  ;; what makes it, and these outlive everything else here.
  (lambda (&rest arguments)
    (apply function pv next arguments)))

(defun slow-caller (function more)
  (lambda (&rest arguments)
    (apply function arguments more)))

(defun frozen-caller (emf)
  "A function of a generic function's arguments that runs the effective
method EMF, one of the three things CLOS represents one by, or NIL if there
is no having it without CLOS.  What it needs is taken out of CLOS's
structures now, while there are functions to read them with."
  (etypecase emf
    (sb-pcl::fast-method-call
     (let ((function (sb-pcl::fast-method-call-function emf)))
       ;; A method CLOS made up as a closure of its own, for want of a
       ;; written one, holds what it was made from.
       (unless (and (sb-kernel:closurep function) (from-clos-p function))
         (fast-caller function
                      (sb-pcl::fast-method-call-pv emf)
                      (sb-pcl::fast-method-call-next-method-call emf)))))
    (sb-pcl::method-call
     (slow-caller (sb-pcl::method-call-function emf)
                  (sb-pcl::method-call-call-method-args emf)))
    (function emf)))

(defun inherited-caller (layout table)
  "What TABLE has for the nearest class above LAYOUT's that it has anything
for."
  (let ((inherits (sb-kernel:layout-inherits layout)))
    (loop for index from (1- (length inherits)) downto 0
          do (let ((caller (gethash (sb-kernel:layout-classoid (svref inherits index))
                                    table)))
               (when caller (return caller))))))

(defun frozen-function (name table)
  "The ordinary function that replaces the generic function NAME: it calls
what TABLE has for the class of its first argument."
  (lambda (object &rest more)
    (let* ((layout (sb-kernel:layout-of object))
           (caller (or (gethash (sb-kernel:layout-classoid layout) table)
                       (inherited-caller layout table))))
      (if caller
          (apply caller object more)
          (error "~s has no method for an object of type ~s.  (It was a ~
                  generic function until delivery, with :CLOS NIL.)"
                 name (type-of object))))))

(defun classes-to-freeze-for ()
  "Every class in the image that CLOS could be asked about, as a list of
(CLASSOID CLASS WRAPPER)."
  (let ((classoids '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (and (= widetag sb-vm:instance-widetag)
                  (typep object 'sb-kernel:classoid))
         (push object classoids)))
     :all)
    (loop for classoid in classoids
          for pcl-class = (sb-kernel:classoid-pcl-class classoid)
          when pcl-class
            append (multiple-value-bind (class wrapper)
                       (ignore-errors (dispatch-wrapper pcl-class))
                     (and class wrapper (list (list classoid class wrapper)))))))

(defun freezable-p (generic-function metatypes)
  "True if GENERIC-FUNCTION chooses its methods by the class of its first
argument and nothing else."
  (and metatypes
       (every (lambda (metatype) (eq metatype t)) (rest metatypes))
       (notany (lambda (method)
                 (typep (first (sb-mop:method-specializers method))
                        'sb-mop:eql-specializer))
               (sb-mop:generic-function-methods generic-function))))

(defun freeze (generic-function classes)
  "An ordinary function that does what GENERIC-FUNCTION does for an instance
of any of CLASSES, or NIL if it cannot be frozen."
  (multiple-value-bind (nreq applyp metatypes nkeys arg-info)
      (sb-pcl::get-generic-fun-info generic-function)
    (declare (ignore applyp nkeys))
    (when (freezable-p generic-function metatypes)
      (let ((name (sb-mop:generic-function-name generic-function))
            (table (make-hash-table :test 'eq :weakness :key))
            (callers (make-hash-table :test 'equal))
            (others (make-list (1- nreq) :initial-element nil))
            (top (find-class t)))
        (loop for (classoid class wrapper) in classes
              do (multiple-value-bind (emf methods)
                     (ignore-errors
                      (sb-pcl::cache-miss-values-internal
                       generic-function arg-info
                       (cons wrapper others)
                       (cons class (substitute top nil others))
                       (cons `(sb-pcl::class-eq ,class) (substitute t nil others))
                       'sb-pcl::caching))
                   (when methods
                     ;; Classes to which the same methods apply share one
                     ;; function to call them.
                     (let ((caller (or (gethash methods callers)
                                       (setf (gethash methods callers)
                                             (or (frozen-caller emf) :none)))))
                       (unless (eq caller :none)
                         (setf (gethash classoid table) caller))))))
        (frozen-function name table)))))

(defun method-code-function (method)
  "The function that holds the code of METHOD's body."
  (let ((function (sb-mop:method-function method)))
    (or (and (typep function 'sb-pcl::%method-function)
             (sb-pcl::%method-function-fast-function function))
        function)))

(defun own-generic-function-p (generic-function)
  "True of the generic functions that are CLOS's own machinery or its
protocol, which freezing would be no use to: those named in its packages,
and those all of whose methods it wrote itself, as it did
SHARED-INITIALIZE's.  PRINT-OBJECT has methods of CLOS's and many that are
not, and is not one."
  (let ((symbol (function-name-symbol (sb-mop:generic-function-name generic-function)))
        (methods (sb-mop:generic-function-methods generic-function)))
    (or (and symbol
             (member (package-name (symbol-package symbol)) '("SB-PCL" "SB-MOP")
                     :test #'string=))
        (and methods
             (every (lambda (method)
                      (from-clos-p (method-code-function method)))
                    methods)))))

(defun clos-obstacles ()
  "What in the image a delivery without CLOS could not serve, as a list of
strings: classes defined with DEFCLASS outside SBCL, and generic functions
defined outside SBCL that cannot be frozen."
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
           when (and symbol
                     (not (sbcl-package-p (symbol-package symbol)))
                     (not (freezable-p generic-function
                                       (nth-value 2 (sb-pcl::get-generic-fun-info
                                                     generic-function)))))
             collect (format nil "the generic function ~s, which does not ~
                                  dispatch on its first argument alone"
                             (sb-mop:generic-function-name generic-function))))))

(defun freeze-generic-functions ()
  "Freeze every generic function in the image that can be and is not CLOS's
own.  Returns an alist of name and the function to put in its place.  To be
called while there is a compiler: CLOS generates code to answer."
  (let ((classes (classes-to-freeze-for))
        (frozen '()))
    (dolist (generic-function (all-metaobjects) frozen)
      (unless (own-generic-function-p generic-function)
        (let ((name (sb-mop:generic-function-name generic-function)))
          (when (and (sb-int:legal-fun-name-p name)
                     (fboundp name)
                     (eq (fdefinition name) generic-function)
                     (sb-mop:generic-function-methods generic-function))
            (let ((function (freeze generic-function classes)))
              (when function
                (push (cons name function) frozen)))))))))

(defparameter *clos-functions-of-common-lisp*
  '(find-class class-of slot-value slot-boundp slot-makunbound slot-exists-p
    ensure-generic-function invalid-method-error method-combination-error)
  "The ordinary functions of COMMON-LISP that are CLOS.")

(defparameter *clos-functions-the-kernel-needs*
  '("SLOT-READER-NAME" "SLOT-WRITER-NAME" "SLOT-BOUNDP-NAME" "SLOT-MAKUNBOUND-NAME")
  "Functions of CLOS's that SBCL's global database calls to spell out the
names it stores in short, whenever it lists what it knows: saving an image
does.  Each only makes a list.")

(defun forget-method-cells ()
  "A method whose body calls CALL-NEXT-METHOD has, among the constants of its
code, a list holding the method itself: for the error message, should there
be no next method.  A frozen generic function calls that code, and through
that one list the method, the classes it specializes on, and so the whole of
CLOS would stay.  Empty each such list.  Returns how many there were."
  (let ((methods (make-hash-table :test 'eq))
        (codes '())
        (emptied 0))
    (dolist (generic-function (all-metaobjects))
      (dolist (method (sb-mop:generic-function-methods generic-function))
        (setf (gethash method methods) t)))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (= widetag sb-vm:code-header-widetag)
         (push object codes)))
     :all)
    (dolist (code codes emptied)
      (loop for index from sb-vm:code-constants-offset
              below (sb-kernel:code-header-words code)
            do (let ((constant (sb-kernel:code-header-ref code index)))
                 (when (and (consp constant)
                            (gethash (car constant) methods))
                   (setf (car constant) nil)
                   (incf emptied)))))))

(defun remove-clos (frozen)
  "Put each frozen function in its generic function's place and take CLOS
out.  FROZEN is a list whose first element is the alist
FREEZE-GENERIC-FUNCTIONS made; it is emptied, so that nothing holds the
functions of generic functions that are no longer there.  Returns how many
generic functions were replaced and how many removed."
  (forget-method-cells)
  (let ((replaced 0) (removed 0)
        (clos (list (find-package "SB-PCL") (find-package "SB-MOP")))
        (public (remove nil (mapcar #'find-package
                                    '("COMMON-LISP" "SB-GRAY" "SB-SEQUENCE" "SB-EXT")))))
    ;; A call to MAKE-INSTANCE of a class named in the source has a
    ;; constructor among its constants, compiled, that knows the class.
    (let ((constructors '())
          (no-constructor (gone 'make-instance :clos)))
      (maphash (lambda (name constructor)
                 (declare (ignore name))
                 (push constructor constructors))
               sb-pcl::*all-ctors*)
      (dolist (constructor constructors)
        (setf (sb-kernel:%funcallable-instance-fun constructor) no-constructor)
        (ignore-errors (setf (sb-pcl::ctor-class constructor) nil))
        (ignore-errors (setf (sb-pcl::ctor-class-or-name constructor) nil))))
    (sb-ext:without-package-locks
      (loop for (name . function) in (car frozen)
            do (when (and (fboundp name)
                          (typep (fdefinition name) 'generic-function))
                 (setf (fdefinition name) function)
                 (incf replaced)))
      (setf (car frozen) nil)
      (dolist (cell (all-cells))
        (let* ((function (cell-function cell))
               (name (cell-name cell))
               (symbol (function-name-symbol name)))
          (cond ((null function))
                ;; A generic function that was not frozen: say what is
                ;; missing if it is one a program might call.
                ((typep function 'generic-function)
                 (incf removed)
                 (if (and (symbolp name) (member (symbol-package name) public))
                     (setf (fdefinition name) (gone name :clos))
                     (cell-makunbound cell)))
                ;; CLOS's own functions, and the cells it keeps methods in.
                ((and symbol
                      (member (symbol-package symbol) clos)
                      (not (and (symbolp name)
                                (member (symbol-name name)
                                        *clos-functions-the-kernel-needs*
                                        :test #'string=))))
                 (cell-makunbound cell)))))
      (dolist (name *clos-functions-of-common-lisp*)
        (when (fboundp name)
          (setf (fdefinition name) (gone name :clos)))
        (when (fboundp `(setf ,name))
          (setf (fdefinition `(setf ,name)) (gone `(setf ,name) :clos)))))
    ;; CLOS's own variables: the classes it knows by heart, its tables.
    ;; Code that stays may still name one of them.
    (dolist (package clos)
      (do-symbols (symbol package)
        (when (and (eq (symbol-package symbol) package)
                   (boundp symbol)
                   (not (constantp symbol)))
          (let ((value (symbol-value symbol)))
            (typecase value
              (hash-table (clrhash value))
              ((or standard-object cons vector)
               ;; Some are declared never to hold NIL; those stay.
               (ignore-errors (setf (symbol-value symbol) nil))))))))
    ;; What the kernel holds of CLOS: each class's CLOS counterpart, and for
    ;; each structure type the table of functions that access its slots,
    ;; which is what kept every accessor of every structure.
    (let ((classoid-class (slot-index 'sb-kernel:classoid "PCL-CLASS"))
          (cell-class (slot-index 'sb-kernel::classoid-cell "PCL-CLASS"))
          (slot-table (slot-index 'sb-kernel:layout "SLOT-TABLE"))
          (layout-info (slot-index 'sb-kernel:layout "%INFO"))
          (accessors (mapcar (lambda (slot) (slot-index 'sb-pcl::slot-info slot))
                             '("READER" "WRITER" "BOUNDP" "MAKUNBOUND")))
          (no-access (gone 'slot-value :clos))
          (empty (vector 1 nil))
          (objects '()))
      (sb-vm:map-allocated-objects
       (lambda (object widetag size)
         (declare (ignore size))
         (when (and (= widetag sb-vm:instance-widetag)
                    (or (typep object 'sb-kernel:classoid)
                        (typep object 'sb-kernel::classoid-cell)
                        (typep object 'sb-kernel:layout)
                        (typep object 'sb-pcl::slot-info)))
           (push object objects)))
       :all)
      (dolist (object objects)
        (cond ((typep object 'sb-kernel:classoid)
               (setf (sb-kernel:%instance-ref object classoid-class) nil))
              ((typep object 'sb-kernel::classoid-cell)
               (setf (sb-kernel:%instance-ref object cell-class) nil))
              ;; A method that reads a slot by name does it through one of
              ;; these.  For a structure's slot it holds the accessor, which
              ;; stays; for anything else, and for making any slot unbound,
              ;; a closure over the slot's definition, and so over all of
              ;; CLOS.
              ((typep object 'sb-pcl::slot-info)
               (dolist (index accessors)
                 (when (sb-kernel:closurep (sb-kernel:%instance-ref object index))
                   (setf (sb-kernel:%instance-ref object index) no-access))))
              (t
               (set-layout-slot object slot-table empty)
               ;; The layout of a class CLOS defined lists its slot
               ;; definitions where a structure's has its description.
               (when (consp (sb-kernel:%instance-ref object layout-info))
                 (set-layout-slot object layout-info nil))))))
    (values replaced removed)))

;;;; Short of taking CLOS out: what it knows about structures.
;;;;
;;;; For every structure type, used that way or not, CLOS keeps a class with
;;;; a definition of each slot, twice over, and the layout a table of the
;;;; functions that read and write each slot.  All of it serves SLOT-VALUE
;;;; and WITH-SLOTS on a structure, and DESCRIBE; and the table is what keeps
;;;; every accessor of every structure alive, called or not.  A program that
;;;; reads its structures through their accessors can do without.

(defun set-layout-slot (layout index value)
  "Store VALUE in slot INDEX of LAYOUT, as SBCL itself does.  Where layouts
live in a space of their own, on x86-64, a store there has to be reported to
the collector by a call of its own; one made as into any other structure
leaves the collector not knowing that VALUE is referred to, and free to drop
it."
  (let ((setter (internal "%LAYOUT-SLOT-SET" "SB-KERNEL")))
    (if (and setter (fboundp setter))
        (funcall setter layout index value)
        (setf (sb-kernel:%instance-ref layout index) value))))

(defun forget-structure-slots ()
  "Have CLOS forget the slots of every structure class.  The classes stay,
and dispatch on them; printing a structure goes by its own description, not
by these.  Returns how many classes were treated."
  (let ((empty (vector 1 nil))
        (slot-table (slot-index 'sb-kernel:layout "SLOT-TABLE"))
        (count 0))
    (dolist (class (nth-value 1 (all-metaobjects)) count)
      (when (and (typep class 'structure-class)
                 (slot-boundp class 'sb-pcl::slots))
        (setf (slot-value class 'sb-pcl::slots) '()
              (slot-value class 'sb-pcl::direct-slots) '())
        (let ((wrapper (ignore-errors (sb-pcl::class-wrapper class))))
          (when (typep wrapper 'sb-kernel:layout)
            (set-layout-slot wrapper slot-table empty)))
        (incf count)))))
