;;;; Deliver the core utilities with polaroid.
;;;;
;;;;   OUT=/path/to/lcu sbcl --non-interactive --load examples/coreutils/deliver.lisp
;;;;
;;;; Environment:
;;;;   OUT              where to write the executable (required)
;;;;   LCU_SHAKE=0      save the image as it is, for a reference
;;;;   LCU_COMPILER=1   keep the compiler, the evaluator, the object system
;;;;                    and the debugger, none of which the program uses
;;;;   LCU_CENSUS=1     print what the shaken image is made of

(defparameter *out*
  (or (sb-ext:posix-getenv "OUT") (error "Set OUT to where the executable should go.")))

(defparameter *here* (make-pathname :name nil :type nil :defaults *load-truename*))

(let ((compiled (concatenate 'string *out* "."
                             (pathname-type (compile-file-pathname "x.lisp")))))
  (load (compile-file (merge-pathnames "coreutils.lisp" *here*) :output-file compiled))
  (delete-file compiled))

(when (equal (sb-ext:posix-getenv "LCU_SHAKE") "0")
  (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'coreutils:main
                                  :save-runtime-options t))

(require :asdf)
(asdf:load-asd (merge-pathnames "../../polaroid.asd" *here*))
(asdf:load-system :polaroid)

(let ((minimal (not (equal (sb-ext:posix-getenv "LCU_COMPILER") "1"))))
  (polaroid:deliver
   *out* #'coreutils:main
   ;; The tools are found in a table of names and functions, and nothing is
   ;; found by symbol.
   :keep-externals '()
   :debug-info :none
   ;; Everything is read and written as Latin-1.
   :external-formats '()
   :character-names nil
   :compiler (not minimal)
   :eval (not minimal)
   :clos (not minimal)
   :debugger (not minimal)
   :census (sb-ext:posix-getenv "LCU_CENSUS")
   :verbose t))
