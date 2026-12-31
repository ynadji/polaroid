;;;; Deliver Maxima (https://maxima.sourceforge.io) with polaroid.
;;;;
;;;; Maxima has to have been configured and compiled by its Lisp-only
;;;; procedure first (INSTALL.lisp in its source): in its top directory
;;;;
;;;;   sbcl --load configure.lisp --eval '(configure :interactive nil)' --quit
;;;;   cd src && sbcl --load maxima-build.lisp --eval '(maxima-compile)' --quit
;;;;
;;;; and then, from its src directory,
;;;;
;;;;   OUT=/path/to/maxima sbcl --non-interactive --load .../examples/maxima/deliver.lisp
;;;;
;;;; The delivered program takes Maxima's own command line and finds its
;;;; share and test files in the source tree it was built from.
;;;;
;;;; Environment:
;;;;   OUT                 where to write the executable (required)
;;;;   MAXIMA_SHAKE=0      save the image as it is, for a reference
;;;;   MAXIMA_LEVEL=...    the level to deliver at, 1 to 5 (default 5)
;;;;   MAXIMA_COMPILER=0   leave the compiler out whatever polaroid sees
;;;;   MAXIMA_CENSUS=1     print what the shaken image is made of

(defparameter *out*
  (or (sb-ext:posix-getenv "OUT") (error "Set OUT to where the executable should go.")))

(defparameter *here* (make-pathname :name nil :type nil :defaults *load-truename*))

(defparameter *packages-before* (list-all-packages))

(load "maxima-build.lisp")
(maxima-load)

(when (equal (sb-ext:posix-getenv "MAXIMA_SHAKE") "0")
  (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'cl-user::run
                                  :save-runtime-options t))

(require :asdf)
(asdf:load-asd (merge-pathnames "../../polaroid.asd" *here*))
(asdf:load-system :polaroid)

(defparameter *named-in-the-share-library*
  '(("SB-IMPL" "*DEFAULT-EXTERNAL-FORMAT*" "*EXTERNAL-FORMATS*" "USERINIT-PATHNAME"
     "EXTERNAL-FORMAT-P" "EF-NAMES" "CHARPOS")
    ("SB-KERNEL" "UNINTERESTING-REDEFINITION" "REDEFINITION-WITH-DEFUN")
    ("SB-UNIX" "UNIX-MKDIR" "UNIX-GETPID" "POSIX-GETCWD")
    ("SB-ALIEN" "LOAD-FOREIGN"))
  "Symbols of SBCL's that Maxima's Lisp sources name and that are not among
the exported symbols kept below; found with grep.")

(apply
 #'polaroid:deliver
 *out* #'cl-user::run
 ;; Maxima compiles, evaluates and has classes, so above level 2 polaroid
 ;; keeps each of those and says why.  MAXIMA_COMPILER=0 insists.
 :level (parse-integer (or (sb-ext:posix-getenv "MAXIMA_LEVEL") "5"))
 ;; Maxima reads what the user types into symbols of its own packages and
 ;; calls the functions they name; and it loads Lisp, its share library, at
 ;; run time.  So its packages are kept whole, with all of COMMON-LISP.  The
 ;; build tool it was loaded with, MAKE, is one of them: parts of the share
 ;; library are systems of its, compiled as they are first loaded.
 :keep-packages (loop for package in (list-all-packages)
                      unless (or (member package *packages-before*)
                                 (member (package-name package)
                                         '("ASDF" "UIOP" "POLAROID")
                                         :test #'string=)
                                 (eql 0 (search "ASDF/" (package-name package)))
                                 (eql 0 (search "UIOP/" (package-name package))))
                        collect (package-name package))
 ;; The share library is source, and names SBCL's own symbols where it has
 ;; to: the exported ones of these packages, and a dozen internal ones.
 :keep-externals (remove-if-not #'find-package
                                '("COMMON-LISP" "SB-EXT" "SB-BSD-SOCKETS" "SB-POSIX"))
 :keep-symbols (loop for (package . names) in *named-in-the-share-library*
                     append (loop for name in names
                                  for symbol = (find-symbol name package)
                                  when symbol collect symbol))
 :census (sb-ext:posix-getenv "MAXIMA_CENSUS")
 :verbose t
 (and (equal (sb-ext:posix-getenv "MAXIMA_COMPILER") "0")
      '(:compiler nil)))
