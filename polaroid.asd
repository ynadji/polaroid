(asdf:defsystem "polaroid"
  :description "A treeshaker for SBCL: deliver small executables."
  :author "Yacin Nadji <yacin@defmacro.cc>"
  :license "MIT"
  :serial t
  :pathname "src/"
  :components ((:file "package")
               (:file "census")
               (:file "collect")
               (:file "cells")
               (:file "process")
               (:file "debug-info")
               (:file "symbols")
               (:file "fdefns")
               (:file "classoids")
               (:file "clos")
               (:file "metadata")
               (:file "formats")
               (:file "characters")
               (:file "strings")
               (:file "no-compiler")
               (:file "retained")
               (:file "removed")
               (:file "frozen")
               (:file "levels")
               (:file "shake")
               (:file "finish")
               (:file "deliver")
               (:file "asdf")))
