(in-package :polaroid)

;;;; What a development image knows about its definitions and a delivered one
;;;; never asks: docstrings, where each definition came from, and the source
;;;; of inline functions.  Besides their own size, the last two name things.
;;;; A source location holds a path on the machine that built the image, and
;;;; an inline expansion is a form, referring to whatever the function does.

(defun known-info-kinds (kinds)
  "Those of KINDS, a list of (CATEGORY KIND), that this SBCL's global
database has.  The set changes from one release to the next."
  (remove-if-not (lambda (entry)
                   (sb-int:meta-info (first entry) (second entry) nil))
                 kinds))

(defun clear-info-kinds (kinds name)
  "Forget what the global database says about NAME under each of KINDS, a
list from KNOWN-INFO-KINDS."
  (loop for (category kind) in kinds
        do (sb-int:clear-info category kind name)))

(defparameter *documentation-kinds*
  '((:variable :documentation) (:type :documentation)
    (:typed-structure :documentation) (:random-documentation :stuff)
    (:declaration :documentation)))

(defparameter *source-location-kinds*
  '((:source-location :declaration) (:source-location :variable)
    (:source-location :constant) (:source-location :typed-structure)
    (:source-location :symbol-macro) (:source-location :alien-type)
    (:type :source-location)))

(defun name-symbol (name)
  "The symbol a function name is about: itself, or FOO for (SETF FOO)."
  (cond ((symbolp name) name)
        ((and (consp name) (consp (cdr name)) (symbolp (second name)))
         (second name))))

(defun implementation-symbol-p (symbol)
  "True of symbols in COMMON-LISP and SBCL's own packages."
  (let ((package (symbol-package symbol)))
    (and package
         (let ((name (package-name package)))
           (or (string= name "COMMON-LISP")
               (and (> (length name) 3) (string= name "SB-" :end1 3)))))))

(defun metadata-names ()
  "Every name the compiler's database holds anything under and will let be
cleared: symbols, and two-part names such as (SETF FOO) and (CAS FOO).  Method
bodies are named too, by longer lists, but nothing is recorded under those and
the database refuses to be asked."
  (let ((names '()))
    ;; Clearing changes what is being walked, so gather first.
    (sb-int:call-with-each-globaldb-name
     (lambda (name)
       (when (or (symbolp name)
                 (and (consp name)
                      (symbolp (car name))
                      (consp (cdr name))
                      (symbolp (cadr name))
                      (null (cddr name))))
         (push name names))))
    names))

(defun forget-definitions-metadata (kept &key documentation source-locations)
  "Drop docstrings unless DOCUMENTATION, where definitions came from unless
SOURCE-LOCATIONS, and the inline expansions of functions that code compiled at
run time cannot name.  SBCL's own expansions stay: its compiler leans on them."
  (let ((names (metadata-names))
        (documentation-kinds (known-info-kinds *documentation-kinds*))
        (source-location-kinds (known-info-kinds *source-location-kinds*))
        (inlining-kinds (known-info-kinds '((:function :inlining-data)
                                            (:function :inlinep)))))
    (dolist (name names)
      (unless documentation
        (clear-info-kinds documentation-kinds name))
      (unless source-locations
        (clear-info-kinds source-location-kinds name))
      (let ((symbol (name-symbol name)))
        (when (and symbol
                   (not (nth-value 1 (gethash symbol kept)))
                   (not (implementation-symbol-p symbol)))
          (clear-info-kinds inlining-kinds name)))))
  ;; Classes, generic functions, methods and slots carry both as well, and
  ;; a structure's description its docstring.
  (multiple-value-bind (generic-functions classes) (all-metaobjects)
    (let ((doc-slot (slot-index 'sb-kernel:defstruct-description "DOC")))
     (flet ((forget (object)
             (when (and (not documentation)
                        (slot-exists-p object 'sb-pcl::%documentation))
               (setf (slot-value object 'sb-pcl::%documentation) nil))
             (when (and (not source-locations)
                        (slot-exists-p object 'sb-pcl::source))
               (setf (slot-value object 'sb-pcl::source) nil))))
      (dolist (generic-function generic-functions)
        (forget generic-function)
        (mapc #'forget (sb-mop:generic-function-methods generic-function)))
      (dolist (class classes)
        (forget class)
        (mapc #'forget (sb-mop:class-direct-slots class))
        (when (sb-mop:class-finalized-p class)
          (mapc #'forget (sb-mop:class-slots class)))
        (let* ((layout (sb-pcl::class-wrapper class))
               (description (and layout (sb-kernel:layout-info layout))))
          (when (typep description 'sb-kernel:defstruct-description)
            (unless documentation
              (setf (sb-kernel:%instance-ref description doc-slot) nil)))))))))
