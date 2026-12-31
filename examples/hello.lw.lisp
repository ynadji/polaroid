;;;; The same program delivered by LispWorks, to compare with.
;;;;
;;;;   OUT=/path/to/hello lw-console -build examples/hello.lw.lisp
;;;;
;;;; Environment:
;;;;   OUT            where to write the executable (required); the heap goes
;;;;                  next to it as OUT.lwheap
;;;;   HELLO_LEVEL    delivery level, 0 to 5 (default 5)

(in-package "CL-USER")

(load-all-patches)

(defun main ()
  (write-line "Hello, world!")
  (finish-output)
  (lw:quit :status 0))

;;; -build loads this file as source, which leaves MAIN interpreted; the
;;; evaluator does not survive delivery.
(compile 'main)

(deliver 'main
         (or (lw:environment-variable "OUT")
             (error "Set OUT to where the executable should go."))
         (parse-integer (or (lw:environment-variable "HELLO_LEVEL") "5")))
