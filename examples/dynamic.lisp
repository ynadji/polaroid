;;;; A program that defines things as it runs: compiles a function, defines
;;;; a class with accessors, and defines methods, one from a function that
;;;; was compiled long before and one from a form evaluated now.  What a
;;;; delivered image has to be able to go on doing when it keeps its
;;;; compiler.
;;;;
;;;;   OUT=/path/to/dynamic sbcl --non-interactive --load examples/dynamic.lisp
;;;;
;;;; Environment:
;;;;   OUT                    where to write the executable (required)
;;;;   DYNAMIC_SHAKE=0        save the image as it is, for a reference
;;;;   DYNAMIC_LEVEL=...      the level to deliver at, 1 to 5 (default 2)
;;;;   DYNAMIC_COMPRESSION=1  compress the executable
;;;;
;;;; From level 3 polaroid sees that the program compiles, evaluates and has
;;;; classes, and keeps what it would have removed.

(defpackage :dynamic
  (:use :cl)
  (:export #:main))

(in-package :dynamic)

(defparameter *out*
  (or (sb-ext:posix-getenv "OUT") (error "Set OUT to where the executable should go.")))

(defclass polar ()
  ((rho :initarg :rho)
   (theta :initarg :theta :initform 0)))

(defgeneric area (shape))

(defun define-more ()
  (defmethod area ((shape polar))
    (* 3 (slot-value shape 'rho))))

(defmacro attempt (label form)
  `(format t "~a: ~a~%" ,label
           (handler-case (princ-to-string ,form)
             (error (condition)
               (format nil "ERROR ~a"
                       (substitute #\Space #\Newline (princ-to-string condition)))))))

(defun main ()
  ;; DEFSTRUCT makes names in the current package.
  (setf *package* (find-package "DYNAMIC"))
  (attempt "a slot read by a function compiled now"
           (funcall (compile nil '(lambda (shape) (slot-value shape 'rho)))
                    (make-instance 'polar :rho 2)))
  (attempt "a class with accessors, defined now"
           (progn (eval '(defclass cartesian () ((x :initarg :x :accessor x-of))))
                  (funcall 'x-of (make-instance 'cartesian :x 7))))
  (attempt "a method defined by a function compiled before"
           (progn (define-more)
                  (area (make-instance 'polar :rho 2))))
  (attempt "a method defined now"
           (progn (eval '(defmethod area ((shape cartesian)) (x-of shape)))
                  (area (make-instance 'cartesian :x 5))))
  (attempt "a structure defined now"
           (progn (eval '(defstruct point (x 0.0d0 :type double-float) y))
                  (funcall 'point-x (funcall 'make-point :x 1.5d0))))
  (finish-output)
  (sb-ext:exit :code 0))

(defparameter *compression*
  (equal (sb-ext:posix-getenv "DYNAMIC_COMPRESSION") "1"))

(when (equal (sb-ext:posix-getenv "DYNAMIC_SHAKE") "0")
  (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'main
                                  :save-runtime-options t
                                  :compression *compression*))

(require :asdf)

(asdf:load-asd (merge-pathnames "polaroid.asd"
                                (uiop:pathname-parent-directory-pathname
                                 (uiop:pathname-directory-pathname *load-truename*))))
(asdf:load-system :polaroid)

(polaroid:deliver
 *out* #'main
 :level (parse-integer (or (sb-ext:posix-getenv "DYNAMIC_LEVEL") "2"))
 :compression *compression*
 :verbose t)
