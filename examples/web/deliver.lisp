;;;; Deliver a small web application with polaroid: vindarel's
;;;; lisp-web-template-productlist, which is Hunchentoot, easy-routes, Djula
;;;; templates and log4cl around a list of products and a search form.
;;;;
;;;;   WEB_APP=/path/to/lisp-web-template-productlist OUT=/path/to/web \
;;;;     sbcl --non-interactive --load examples/web/deliver.lisp
;;;;
;;;; The delivered program serves on $PORT, 8899 if unset, until killed.
;;;;
;;;; Environment:
;;;;   OUT              where to write the executable (required)
;;;;   WEB_APP          a checkout of the application (required)
;;;;   WEB_SHAKE=0      save the image as it is, for a reference
;;;;   WEB_LEVEL=...    the level to deliver at, 1 to 5 (default 5)
;;;;   WEB_COMPILER=0   leave the compiler out whatever polaroid sees
;;;;   WEB_CENSUS=1     print what the shaken image is made of
;;;;   WEB_EXPLAIN=...  a list for DELIVER's :EXPLAIN, instead of saving

(require :asdf)

(defparameter *out*
  (or (uiop:getenv "OUT") (error "Set OUT to where the executable should go.")))

(push (uiop:ensure-directory-pathname
       (or (uiop:getenv "WEB_APP") (error "Set WEB_APP to a checkout of the application.")))
      asdf:*central-registry*)

;;; Through Quicklisp if this Lisp has it, so that what is missing is fetched.
(if (find-package "QL")
    (uiop:symbol-call "QL" "QUICKLOAD" "myproject")
    (asdf:load-system "myproject"))

(asdf:load-asd (merge-pathnames "../../polaroid.asd"
                                (uiop:pathname-directory-pathname *load-truename*)))
(asdf:load-system :polaroid)

;;; Djula looks at a template's file before each rendering, to compile it
;;; again if it has changed.  The delivered program has what it was
;;; delivered with.
(setf djula:*recompile-templates-on-change* nil)

(defun toplevel ()
  ;; The application's own MAIN loads a file of Lisp from the user's home
  ;; directory and waits on a thread found by name; this does neither.
  (myproject::start :port (parse-integer (or (uiop:getenv "PORT") "8899"))
                    :load-init nil)
  (handler-case (loop (sleep 3600))
    (sb-sys:interactive-interrupt ()
      (sb-ext:exit :code 0 :abort t))))

(if (equal (uiop:getenv "WEB_SHAKE") "0")
    (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'toplevel
                                    :save-runtime-options t)
    (apply
     #'polaroid:deliver
     *out* #'toplevel
     ;; A template names its filters, and Djula finds each by that name in
     ;; a package of theirs when the template is rendered.  Nothing else is
     ;; found by name.
     :keep-packages '("DJULA.FILTERS")
     :keep-externals '()
     ;; Requests and responses go through flexi-streams, which has its own
     ;; encodings; SBCL's are used for the log, in UTF-8.  So level 2 does
     ;; no harm, and above it polaroid keeps what it sees the program use.
     :level (parse-integer (or (uiop:getenv "WEB_LEVEL") "5"))
     :census (uiop:getenv "WEB_CENSUS")
     :explain (let ((explain (uiop:getenv "WEB_EXPLAIN")))
                (and explain (read-from-string explain)))
     :verbose t
     ;; WEB_COMPILER=0 leaves the compiler out whatever polaroid sees.
     (and (equal (uiop:getenv "WEB_COMPILER") "0")
          '(:compiler nil))))
