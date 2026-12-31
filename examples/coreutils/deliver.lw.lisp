;;;; Deliver the core utilities with LispWorks, to compare with.
;;;;
;;;;   OUT=/path/to/lcu lw-console -build examples/coreutils/deliver.lw.lisp
;;;;
;;;; Environment:
;;;;   OUT          where to write the executable (required); the heap goes
;;;;                next to it as OUT.lwheap
;;;;   LCU_LEVEL    delivery level, 0 to 5 (default 5)

(in-package "CL-USER")

(load-all-patches)

(defparameter *out*
  (or (lw:environment-variable "OUT")
      (error "Set OUT to where the executable should go.")))

(defparameter *here* (make-pathname :name nil :type nil :defaults *load-truename*))

(let ((compiled (concatenate 'string *out* "."
                             (pathname-type (compile-file-pathname "x.lisp")))))
  (load (compile-file (merge-pathnames "coreutils.lisp" *here*) :output-file compiled))
  (delete-file compiled))

(deliver 'coreutils:main
         *out*
         (parse-integer (or (lw:environment-variable "LCU_LEVEL") "5"))
         ;; The tools report their own failures with a condition class of
         ;; their own, which level 5 would otherwise delete.
         :condition-deletion-action nil)
