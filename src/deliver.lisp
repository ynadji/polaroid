(in-package :polaroid)

(defun call-reporting-errors (function)
  "Call FUNCTION; on an error, print it with a backtrace and exit.  The image
being delivered may have the debugger enabled, and a build must not sit
waiting at a debugger prompt."
  (handler-bind ((serious-condition
                   (lambda (condition)
                     (format *error-output* "~&polaroid: ~a~%" condition)
                     (sb-debug:print-backtrace :stream *error-output* :count 40)
                     (finish-output *error-output*)
                     (sb-ext:exit :code 1 :abort t))))
    (funcall function)))

(defun deliver (path toplevel &key keep-packages
                                   (keep-externals '("COMMON-LISP"))
                                   keep-symbols
                                   (shake t)
                                   (debug-info :strings)
                                   documentation
                                   source-locations
                                   (external-formats :all)
                                   base-strings
                                   undefine
                                   require
                                   verbose
                                   census
                                   explain)
  "Save the image to PATH as an executable that calls TOPLEVEL, a function of
no arguments, when it starts.  Does not return.

The image is shaken first unless SHAKE is NIL: whatever cannot be reached from
TOPLEVEL or from a kept symbol is left out.  KEEP-PACKAGES names packages to
keep whole, KEEP-EXTERNALS packages whose exported symbols to keep, and
KEEP-SYMBOLS lists further symbols.  Keep what the program finds by name at
run time: anything it reads, INTERNs or looks up with FIND-SYMBOL.

DEBUG-INFO is :KEEP to leave debug information alone, :STRINGS to reduce it
to function names, or :NONE to drop the names as well: a backtrace then shows
only that there were frames.  Docstrings go unless DOCUMENTATION is true, and the record of where
each definition came from unless SOURCE-LOCATIONS is.

EXTERNAL-FORMATS is :ALL, or a list of the character encodings to keep besides
UTF-8, Latin-1 and ASCII.

BASE-STRINGS names packages whose global variables hold text that is only
read, never modified; ASCII strings found there are stored a byte a character.

UNDEFINE lists functions and macros to remove outright, kept or not: ones
the program is known never to call, such as COMPILE-FILE or DISASSEMBLE,
which drag in parts of the implementation nothing else uses.  Calling one in
the delivered image signals UNDEFINED-FUNCTION.

Unless REQUIRE is true, REQUIRE in the delivered image can no longer load
systems through ASDF, which is then free to be left out.

With CENSUS, print what the image is made of once it has been shaken."
  (let ((toplevel (coerce toplevel 'function))
        (path (namestring (merge-pathnames path)))
        (stage (format nil "~a.stage" (namestring (merge-pathnames path)))))
    (continue-in-fresh-image
     stage
     (lambda ()
       (call-reporting-errors
        (lambda ()
          (let ((kept (kept-symbols :packages keep-packages
                                    :externals keep-externals
                                    :symbols keep-symbols)))
            (flet ((note (control &rest arguments)
                     (when verbose
                       (format t "~&; polaroid: ~?~%" control arguments)
                       (finish-output))))
              (unless require
                ;; ASDF hooks itself into REQUIRE, and REQUIRE is a standard
                ;; function nobody can prove unused.
                (setf sb-ext:*module-provider-functions*
                      (remove-if-not (lambda (provider)
                                       (eq provider 'sb-impl::module-provide-contrib))
                                     sb-ext:*module-provider-functions*)))
              (dolist (name undefine)
                (sb-ext:without-package-locks
                  (fmakunbound name)))
              (unless (eq external-formats :all)
                (note "forgot ~d character encodings"
                      (length (keep-external-formats external-formats))))
              (forget-definitions-metadata kept :documentation documentation
                                                :source-locations source-locations)
              (unless (eq debug-info :keep)
                (flet ((keep-type-p (name)
                         (let ((symbol (name-symbol name)))
                           (and symbol
                                (nth-value 1 (gethash symbol kept))))))
                  (note "stripped the debug info of ~d components"
                        (strip-debug-info :names debug-info :keep-type-p #'keep-type-p))
                  (when (eq debug-info :none)
                    (note "~d of them now share one saying nothing"
                          (share-debug-info #'keep-type-p)))))
              (when shake
                (unless (on-a-clean-stack
                         (call-with-no-other-thread
                          (lambda ()
                            (on-a-clean-stack
                             (shake kept :verbose verbose :explain explain)))))
                  (delete-file stage)
                  (sb-ext:exit :code 2 :abort t)))
              (when base-strings
                (multiple-value-bind (count bytes) (compact-strings base-strings)
                  (note "stored ~d strings as base strings, saving ~,2f MB"
                        count (/ bytes 1e6))))
              (finish-output *standard-output*)))))
       (flet ((finish (stage)
                ;; The runtime half of the executable is copied from the file
                ;; this process was started from, so the intermediate image
                ;; has to outlive the save.  POLAROID_KEEP_STAGE leaves it
                ;; behind altogether, to run under a native debugger when
                ;; shaking itself goes wrong.
                (let ((saved (save-in-child path toplevel)))
                  (unless (sb-ext:posix-getenv "POLAROID_KEEP_STAGE")
                    (delete-file stage))
                  (sb-ext:exit :code (if saved 0 1) :abort t))))
         (cond (census
                ;; Counting what is left has to wait for one more fresh
                ;; image.  This one is full of what shaking discarded, and
                ;; of the holes that leaves, which a walk of the heap cannot
                ;; tell from live objects.
                (let ((counting (format nil "~a.census" path)))
                  (continue-in-fresh-image
                   counting
                   (lambda ()
                     (call-reporting-errors
                      (lambda ()
                        (delete-file stage)
                        (census)
                        (holders)
                        (finish-output *standard-output*)))
                     (finish counting)))))
               (t
                (finish stage))))))))
