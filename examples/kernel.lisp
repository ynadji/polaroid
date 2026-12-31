;;;; A program that goes where nothing in the heap says anyone goes: to the
;;;; functions that SBCL's assembly routines and its C runtime call.  Adding
;;;; a float to a ratio is done by a routine that jumps to a function; an
;;;; error a trap finds, running out of stack, and what follows a collection
;;;; are each a call from C.  A shaker that goes by what refers to what has
;;;; to be told about these, and this is the check that it was.
;;;;
;;;;   OUT=/path/to/kernel sbcl --non-interactive --load examples/kernel.lisp
;;;;
;;;; Environment:
;;;;   OUT                   where to write the executable (required)
;;;;   KERNEL_SHAKE=0        save the image as it is, for a reference
;;;;   KERNEL_LEVEL=...      the level to deliver at, 1 to 5 (default 5)
;;;;   KERNEL_COMPRESSION=1  compress the executable

(defpackage :kernel-example
  (:use :cl)
  (:export #:main))

(in-package :kernel-example)

(defparameter *out*
  (or (sb-ext:posix-getenv "OUT") (error "Set OUT to where the executable should go.")))

;;; Out of line, and on numbers the compiler knows nothing about, so that
;;; each operation is left to the routine for numbers of any kind.
(declaim (notinline opaque negate compare combine))

(defun opaque (value)
  "VALUE, as far as the compiler can tell anything at all."
  value)

(defun negate (x) (- x))

(defun compare (a b)
  (list (< a b) (<= a b) (> a b) (>= a b) (= a b)))

(defun combine (a b)
  (list (+ a b) (- a b) (* a b)))

(defun deep (n)
  (if (opaque nil) n (1+ (deep (1+ n)))))

(defun signals-p (type thunk)
  "True if calling THUNK signals a condition of TYPE."
  (handler-case (progn (funcall thunk) nil)
    (condition (condition) (typep condition type))))

(defun report (what value)
  (let ((*print-pretty* nil))
    (format t "~a: ~s~%" what value))
  (finish-output))

(defun main ()
  (let ((numbers (list 3 (expt 10 30) 1/3 1.5 2.5d0)))
    (report "each kind of number, negated" (mapcar #'negate numbers))
    (report "numbers of different kinds, compared"
            (list (compare 1/3 2.5d0) (compare (expt 10 30) 1.5) (compare 3 3.0)))
    (report "numbers of different kinds, combined"
            (append (combine (expt 10 30) 1/3) (combine 1.5 2)))
    ;; Enough of them that the generator has to refill its state, which is
    ;; an assembly routine's doing.
    (report "five thousand random numbers"
            (let ((sum 0))
              (dotimes (i 5000) (incf sum (random 10)))
              (< 20000 sum 25000)))
    (report "five thousand random floats"
            (let ((sum 0d0))
              (dotimes (i 5000) (incf sum (random 2d0)))
              (< 4500 sum 5500)))
    ;; The C library's, called when the program runs and not when it was
    ;; compiled.
    (report "logarithm, exponential and square root"
            (let ((x (float (length numbers) 1d0)))
              (and (< (abs (- (exp (log x)) x)) 1d-9)
                   (< (abs (- (* (sqrt x) (sqrt x)) x)) 1d-9))))
    (report "a float printed and read back"
            (let ((x (/ (opaque 16.931185d0) 7)))
              (= x (let ((*read-default-float-format* 'double-float))
                     (read-from-string (prin1-to-string x)))))))
  (report "a type error found by a trap"
          (signals-p 'type-error (lambda () (car (opaque 1)))))
  (report "a call to a function that is not there"
          (signals-p 'undefined-function
                     (lambda () (funcall (opaque 'no-such-function-anywhere)))))
  (report "a division by zero"
          (signals-p 'division-by-zero (lambda () (/ 1 (opaque 0)))))
  (report "running out of stack"
          (signals-p 'storage-condition (lambda () (deep 0))))
  (report "a hook run after a collection"
          (let ((ran nil))
            (push (lambda () (setf ran t)) sb-ext:*after-gc-hooks*)
            (sb-ext:gc :full t)
            ;; Another thread may be the one to run it.
            (loop repeat 300 until ran do (sleep 0.01))
            ran))
  (report "a hash table with a lock"
          (let ((table (make-hash-table :synchronized t)))
            (sb-ext:with-locked-hash-table (table)
              (setf (gethash 'key table) 1))
            (gethash 'key table)))
  (report "arithmetic in another thread"
          (sb-thread:join-thread
           (sb-thread:make-thread (lambda () (negate (opaque 5/2))))))
  (finish-output)
  (sb-ext:exit :code 0))

(defparameter *compression*
  (equal (sb-ext:posix-getenv "KERNEL_COMPRESSION") "1"))

(when (equal (sb-ext:posix-getenv "KERNEL_SHAKE") "0")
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
 :level (parse-integer (or (sb-ext:posix-getenv "KERNEL_LEVEL") "5"))
 :compression *compression*
 :verbose t)
