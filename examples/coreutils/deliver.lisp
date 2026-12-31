;;;; Deliver the core utilities with polaroid.
;;;;
;;;;   OUT=/path/to/lcu sbcl --non-interactive --load examples/coreutils/deliver.lisp
;;;;
;;;; Environment:
;;;;   OUT              where to write the executable (required)
;;;;   LCU_SHAKE=0      save the image as it is, for a reference
;;;;   LCU_LEVEL=...    the level to deliver at, 1 to 5 (default 5)
;;;;   LCU_COMPRESSION=1  compress the executable
;;;;   LCU_CENSUS=1     print what the shaken image is made of

(defparameter *out*
  (or (sb-ext:posix-getenv "OUT") (error "Set OUT to where the executable should go.")))

(defparameter *here* (make-pathname :name nil :type nil :defaults *load-truename*))

(let ((compiled (concatenate 'string *out* "."
                             (pathname-type (compile-file-pathname "x.lisp")))))
  (load (compile-file (merge-pathnames "coreutils.lisp" *here*) :output-file compiled))
  (delete-file compiled))

(defparameter *compression*
  (equal (sb-ext:posix-getenv "LCU_COMPRESSION") "1"))

(when (equal (sb-ext:posix-getenv "LCU_SHAKE") "0")
  (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'coreutils:main
                                  :save-runtime-options t
                                  :compression *compression*))

(require :asdf)
(asdf:load-asd (merge-pathnames "../../polaroid.asd" *here*))
(asdf:load-system :polaroid)

(polaroid:deliver
 *out* #'coreutils:main
 ;; Level 5 is everything: the program compiles nothing, evaluates nothing
 ;; and defines no classes, and polaroid would say if it saw otherwise.
 :level (parse-integer (or (sb-ext:posix-getenv "LCU_LEVEL") "5"))
 ;; The tools are found in a table of names and functions, and nothing is
 ;; found by symbol.
 :keep-externals '()
 :census (sb-ext:posix-getenv "LCU_CENSUS")
 :compression *compression*
 :verbose t)
