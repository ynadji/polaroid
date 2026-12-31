;;;; Compile Maxima with LispWorks: from Maxima's src directory,
;;;;
;;;;   lw-console -build .../examples/maxima/compile.lw.lisp

(in-package "CL-USER")

(load-all-patches)

(load "maxima-build.lisp")
(maxima-compile)

(lw:quit)
