;;;; The smallest program there is, delivered: what is left of SBCL when a
;;;; program uses next to none of it.
;;;;
;;;;   OUT=/path/to/hello sbcl --non-interactive --load examples/hello.lisp
;;;;
;;;; Environment:
;;;;   OUT                  where to write the executable (required)
;;;;   HELLO_SHAKE=0        save the image as it is, for a reference
;;;;   HELLO_LEVEL=...      the level to deliver at, 1 to 5 (default 5)
;;;;   HELLO_COMPRESSION=1  compress the executable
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
(defparameter *compression*
  (equal (sb-ext:posix-getenv "HELLO_COMPRESSION") "1"))

(when (equal (sb-ext:posix-getenv "HELLO_SHAKE") "0")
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
 :level (parse-integer (or (sb-ext:posix-getenv "HELLO_LEVEL") "5"))
 ;; Nothing is found by name at run time, so nothing is kept by name.
 :keep-externals '()
 :census (sb-ext:posix-getenv "HELLO_CENSUS")
 :explain (let ((explain (sb-ext:posix-getenv "HELLO_EXPLAIN")))
            (and explain (read-from-string explain)))
 :compression *compression*
 :verbose t)
