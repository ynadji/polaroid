(in-package :polaroid)

;;;; The last stage of a delivery: the shake that decides what the delivered
;;;; image holds, and the save.
;;;;
;;;; It runs in a fresh image of its own, started in the function below, and
;;;; that function is all of polaroid that is on the stack for it.  Whatever
;;;; is on the stack during a collection is alive, with all it refers to; if
;;;; DELIVER were, then so would be everything DELIVER calls, and everything
;;;; of SBCL's that those call: the heap walker, the debug info reader, the
;;;; whole of CLOS's introspection.  None of it would be used again, and all
;;;; of it would be delivered.  For a small program that came to a tenth of
;;;; the image.
;;;;
;;;; So FINISH-DELIVERY refers directly only to what the last rounds need,
;;;; and calls the rest by name: once such a call has returned, nothing
;;;; refers to what it called, and the rounds that follow drop it.

(defun last-rounds (kept verbose clos)
  (on-a-clean-stack
   (call-with-no-other-thread
    (lambda ()
      (on-a-clean-stack (shake-rounds kept :verbose verbose :clos clos))))))

(defun finish-delivery (path toplevel kept stage final options)
  "Shake the image for the last time and save it to PATH, to start in
TOPLEVEL.  STAGE is the file of the image before this one, FINAL the file
this one runs from; both are deleted.  OPTIONS is a property list.  Does not
return."
  ;; The options are read with GETF and not bound by a lambda list of
  ;; &KEY SHAKE CENSUS...: a lambda list is kept, for the error message, and
  ;; a symbol that is alive keeps the function it names.  That would be the
  ;; whole of the shaker and the whole of the census.
  (let ((verbose (getf options :verbose))
        ;; What is to be called once the image has been shaken has to be
        ;; held until then, and is let go of as it is called.  What is
        ;; called after the last rounds stays in the image: a report costs
        ;; what it reports on.
        (before (list (and (not (getf options :evaluator t))
                           (named-function "REMOVE-EVALUATOR"))
                      (and (not (getf options :clos t))
                           (named-function "REMOVE-CLOS"))
                      (named-function "RECORD-CALLS")))
        (reports (append (and (getf options :remains)
                              (list (named-function "REPORT-COMPILER-REMAINS")))
                         (and (sb-ext:posix-getenv "POLAROID_LEFT")
                              (list (named-function "REPORT-POLAROID-LEFT")))))
        (census (and (getf options :census)
                     (named-function "CONTINUE-TO-CENSUS")))
        ;; POLAROID_PROBE names a function of polaroid's to call, with a
        ;; label, at each step below: for finding out which step did it.
        (probe (let ((name (sb-ext:posix-getenv "POLAROID_PROBE")))
                 (and name (named-function name)))))
    ;; POLAROID_KEEP_STAGE leaves the image before this one behind, to run
    ;; under a native debugger when shaking itself goes wrong.
    (unless (sb-ext:posix-getenv "POLAROID_KEEP_STAGE")
      (delete-file stage))
    (when probe (funcall probe "at the start of the last stage"))
    (when (getf options :shake)
      (unless (call-named "CALL-REPORTING-ERRORS"
                          (lambda ()
                            (call-named "SHAKE-ALONE" kept
                                        :verbose verbose
                                        :explain (getf options :explain)
                                        :keep-generators (getf options :keep-generators))))
        ;; It explained instead, and there is nothing to save.
        (delete-file final)
        (sb-ext:exit :code 2 :abort t)))
    ;; The evaluator goes only now: settling CLOS after a shake may have
    ;; had code to generate.
    (let ((remove-evaluator (pop before)))
      (when remove-evaluator
        (let ((macros (funcall remove-evaluator)))
          (when verbose
            (format t "~&; polaroid: removed the evaluator and ~d macros~%" macros)))))
    (when probe (funcall probe "after the last shake"))
    (let ((remove-clos (pop before)))
      (when remove-clos
        (multiple-value-bind (replaced removed) (funcall remove-clos (getf options :frozen))
          (when verbose
            (format t "~&; polaroid: took CLOS out: ~d generic functions are now ~
                       ordinary functions, ~d are gone~%"
                    replaced removed)))))
    ;; Settling CLOS, at the end of the shake above, may have made code,
    ;; and the collector has to be told what it calls: see cells.lisp.
    (let ((record-calls (pop before)))
      (when (getf options :shake)
        (funcall record-calls)))
    (when (getf options :shake)
      (last-rounds kept verbose (getf options :clos t)))
    (when probe (funcall probe "after the last rounds"))
    (dolist (report reports)
      (funcall report))
    (finish-output *standard-output*)
    ;; The runtime half of the executable is copied from the file this
    ;; process was started from, so that file has to outlive the save.
    ;; Only this save is compressed: the images in between are run once,
    ;; from here, and deleted.
    (let ((saved (save-in-child path toplevel
                                ;; See process.lisp.  Not so much as
                                ;; mentioned where saving reads no code:
                                ;; what is mentioned here is delivered.
                                (or #+#.(polaroid::built-with :immobile-space)
                                    (and (not (getf options :compiler t))
                                         #'forget-ourselves-and-the-disassembler)
                                    #'forget-ourselves)
                                (getf options :compression))))
      (when (and saved census)
        (funcall census path final
                 (cons toplevel
                       (loop for symbol being the hash-keys of kept
                             collect symbol))))
      (delete-file final)
      (sb-ext:exit :code (if saved 0 1) :abort t))))

(defun finisher (path toplevel kept stage final options)
  "A function of no arguments that calls FINISH-DELIVERY.  Made here and not
where it is wanted: a closure belongs to the code of the function that makes
it, and holds all of that."
  (lambda ()
    (finish-delivery path toplevel kept stage final options)))
