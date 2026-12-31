;;;; The core utilities as a system that polaroid delivers:
;;;;
;;;;   (asdf:make "lcu")
;;;;
;;;; writes the executable lcu next to this file.  ASDF has to be able to
;;;; find polaroid, which this definition depends on.

(defsystem "lcu"
  :description "Eighteen of the Unix core utilities in one program."
  :defsystem-depends-on ("polaroid")
  :class "polaroid:system"
  :components ((:file "coreutils"))
  :build-operation "polaroid:deliver-op"
  :build-pathname "lcu"
  :entry-point "coreutils:main"
  ;; The program compiles nothing, evaluates nothing, defines no classes and
  ;; finds nothing by name.
  :deliver (:level 5 :keep-externals () :verbose t))
