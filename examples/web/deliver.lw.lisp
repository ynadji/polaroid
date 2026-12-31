;;;; Deliver the same web application with LispWorks, to compare with.
;;;;
;;;;   WEB_APP=/path/to/lisp-web-template-productlist OUT=/path/to/web \
;;;;     lw-console -build examples/web/deliver.lw.lisp
;;;;
;;;; Environment:
;;;;   OUT          where to write the executable (required); the heap goes
;;;;                next to it as OUT.lwheap
;;;;   WEB_APP      a checkout of the application (required)
;;;;   WEB_LEVEL    delivery level, 0 to 5 (default 5)

(in-package "CL-USER")

(load-all-patches)

(require "asdf")

(let ((quicklisp-init (merge-pathnames "quicklisp/setup.lisp" (user-homedir-pathname))))
  (when (probe-file quicklisp-init)
    (load quicklisp-init)))

(set-default-character-element-type 'character)

;;; The templates are UTF-8; read as the build's locale would have them,
;;; their euro signs come out as three characters each.
(pushnew :utf-8 system:*specific-valid-file-encodings*)

(defparameter *out*
  (or (lw:environment-variable "OUT")
      (error "Set OUT to where the executable should go.")))

(push (uiop:ensure-directory-pathname
       (or (lw:environment-variable "WEB_APP")
           (error "Set WEB_APP to a checkout of the application.")))
      asdf:*central-registry*)

;;; The application's MAIN, which is not used here, handles SBCL's condition
;;; for control-C by name.  Give the reader that name to find.
(defpackage "SB-SYS" (:use) (:export "INTERACTIVE-INTERRUPT"))
(define-condition sb-sys:interactive-interrupt (error) ())

(if (find-package "QL")
    (uiop:symbol-call "QL" "QUICKLOAD" "myproject")
    (asdf:load-system "myproject"))

(setf djula:*recompile-templates-on-change* nil)

(defun toplevel ()
  (myproject::start :port (parse-integer (or (lw:environment-variable "PORT") "8899"))
                    :load-init nil)
  (loop (sleep 3600)))

(compile 'toplevel)

(defparameter *level* (parse-integer (or (lw:environment-variable "WEB_LEVEL") "5")))

(deliver 'toplevel *out* *level*
         ;; Hunchentoot serves each connection in a process of its own.
         :multiprocessing t
         ;; A template names its filters, and Djula finds each by that name
         ;; in a package of theirs when the template is rendered.  Level 5
         ;; deletes packages and renames symbols.
         :packages-to-keep '("DJULA.FILTERS")
         :packages-to-keep-symbol-names '("DJULA.FILTERS"))
