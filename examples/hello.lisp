;;;; The smallest program there is, delivered: what is left of SBCL when a
;;;; program uses next to none of it.
;;;;
;;;;   OUT=/path/to/hello sbcl --non-interactive --load examples/hello.lisp
;;;;
;;;; Environment:
;;;;   OUT                  where to write the executable (required)
;;;;   HELLO_SHAKE=0        save the image as it is, for a reference
;;;;   HELLO_COMPILER=0     leave the compiler out
;;;;   HELLO_EVAL=0         and the evaluator and every macro with it
;;;;   HELLO_CLOS=0         and the object system
;;;;   HELLO_DEBUGGER=0     and the debugger
;;;;   HELLO_DEBUG_INFO=... keep, strings or none (the default)
;;;;   HELLO_CENSUS=1       print what the shaken image is made of
;;;;   HELLO_EXPLAIN=...    a list for DELIVER's :EXPLAIN, instead of saving

(defparameter *out*
  (or (sb-ext:posix-getenv "OUT") (error "Set OUT to where the executable should go.")))

(defun main ()
  (write-line "Hello, world!")
  (finish-output)
  (sb-ext:exit :code 0))

;;; The reference is SBCL as it comes, with no ASDF and no polaroid in it.
;;; Saving does not return, so nothing below is read.
(when (equal (sb-ext:posix-getenv "HELLO_SHAKE") "0")
  (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'main
                                  :save-runtime-options t))

(require :asdf)

(asdf:load-asd (merge-pathnames "polaroid.asd"
                                (uiop:pathname-parent-directory-pathname
                                 (uiop:pathname-directory-pathname *load-truename*))))
(asdf:load-system :polaroid)

(polaroid:deliver
 *out* #'main
 ;; Nothing is found by name at run time, so nothing is kept by name.
 :keep-externals '()
 :debug-info (let ((choice (sb-ext:posix-getenv "HELLO_DEBUG_INFO")))
               (if choice
                   (intern (string-upcase choice) "KEYWORD")
                   :none))
 :external-formats '()
 :character-names nil
 :compiler (not (equal (sb-ext:posix-getenv "HELLO_COMPILER") "0"))
 :eval (not (equal (sb-ext:posix-getenv "HELLO_EVAL") "0"))
 :clos (not (equal (sb-ext:posix-getenv "HELLO_CLOS") "0"))
 :debugger (not (equal (sb-ext:posix-getenv "HELLO_DEBUGGER") "0"))
 :census (sb-ext:posix-getenv "HELLO_CENSUS")
 :explain (let ((explain (sb-ext:posix-getenv "HELLO_EXPLAIN")))
            (and explain (read-from-string explain)))
 :verbose t)
