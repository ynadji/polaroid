(defpackage :polaroid
  (:use :cl)
  (:export #:deliver
           #:census
           #:holders
           ;; Delivering from a system definition
           #:deliver-op
           #:system
           #:*deliver-options*))

(in-package :polaroid)

(defun built-with (feature)
  "A feature expression that is true if this SBCL was built with FEATURE,
one of those it keeps to itself and does not list in *FEATURES*.  For reading
code that only one kind of build can compile: #+#.(polaroid::built-with :x)."
  (if (member feature sb-impl:+internal-features+) '(:and) '(:or)))

(defun built-having (name package)
  "A feature expression that is true if this SBCL has a variable or constant
called NAME in PACKAGE."
  (let ((symbol (find-symbol name package)))
    (if (and symbol (boundp symbol)) '(:and) '(:or))))
