;;;; Deliver Maxima with LispWorks, to compare with.
;;;;
;;;; Maxima has to have been configured, and compiled by LispWorks: from its
;;;; src directory, in LispWorks,
;;;;
;;;;   (load "maxima-build.lisp") (maxima-compile)
;;;;
;;;; and then, from the same directory,
;;;;
;;;;   OUT=/path/to/maxima lw-console -build .../examples/maxima/deliver.lw.lisp
;;;;
;;;; Environment:
;;;;   OUT             where to write the executable (required); the heap
;;;;                   goes next to it as OUT.lwheap
;;;;   MAXIMA_LEVEL    delivery level, 0 to 5 (default 5)

(in-package "CL-USER")

(load-all-patches)

(defparameter *out*
  (or (lw:environment-variable "OUT")
      (error "Set OUT to where the executable should go.")))

(defparameter *packages-before* (list-all-packages))

(load "maxima-build.lisp")
(maxima-load)

(defparameter *maxima-packages*
  (loop for package in (list-all-packages)
        unless (member package *packages-before*)
          collect (package-name package)))

(defparameter *level* (parse-integer (or (lw:environment-variable "MAXIMA_LEVEL") "5")))

;;; A delivered LispWorks image has no COMPILE-FILE, and LispWorks'
;;; COMPILE-FILE-PATHNAME is a call to it.  Maxima asks for the pathname of
;;; a compiled file as it starts, to learn what such files are called, so
;;; give it a COMPILE-FILE-PATHNAME that needs no compiler.
(let ((type (pathname-type (compile-file-pathname "x.lisp")))
      (lw:*handle-warn-on-redefinition* nil))
  (setf (symbol-function 'compile-file-pathname)
        (compile nil
                 `(lambda (file &key output-file &allow-other-keys)
                    (if output-file
                        (merge-pathnames output-file
                                         (make-pathname :type ,type :defaults file))
                        (make-pathname :type ,type :defaults file))))))

(deliver 'cl-user::run *out* *level*
         ;; Maxima loads Lisp source, its share library, at run time, and
         ;; compiles some of it: the compiler, the evaluator, the loader, the
         ;; reader and the macros all stay.
         :redefine-compiler-p nil
         :keep-lisp-reader t
         :keep-eval t
         :keep-load-function :full
         :keep-macros t
         ;; It reads what the user types into symbols of its own packages
         ;; and calls the functions they name.
         :never-shake-packages *maxima-packages*
         :packages-to-keep (append '("COMMON-LISP" "COMMON-LISP-USER") *maxima-packages*)
         :packages-to-keep-externals '("COMMON-LISP")
         ;; Level 5 renames every symbol, which leaves the reader unable to
         ;; find any of them.
         :packages-to-keep-symbol-names :all
         ;; Maxima signals and handles conditions of its own.
         :condition-deletion-action nil
         :keep-pretty-printer t
         :keep-package-manipulation t
         :keep-complex-numbers t
         :keep-trans-numbers t)
