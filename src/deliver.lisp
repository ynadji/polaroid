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
                                   (character-names t)
                                   base-strings
                                   undefine
                                   (compiler t)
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

With CHARACTER-NAMES NIL, CHAR-NAME and NAME-CHAR know only the characters
below U+A0 by name, and the rest by code point: #\\U3B1, not
#\\GREEK_SMALL_LETTER_ALPHA.

BASE-STRINGS names packages whose global variables hold text that is only
read, never modified; ASCII strings found there are stored a byte a character.

UNDEFINE lists functions and macros to remove outright, kept or not: ones
the program is known never to call, such as COMPILE-FILE or DISASSEMBLE,
which drag in parts of the implementation nothing else uses.  Calling one in
the delivered image signals UNDEFINED-FUNCTION.

With COMPILER NIL the image is delivered without the compiler: COMPILE and
EVAL fall back on the interpreter, COMPILE-FILE and DISASSEMBLE are gone.  For
a program that does not compile at run time.  CLOS generates dispatch code as
it goes; that is done ahead for every generic function and class left in the
image, and what a program still needs generated at run time is interpreted.
Run the delivered program with POLAROID_REPORT_INTERPRETED set to see it.

Unless REQUIRE is true, REQUIRE in the delivered image can no longer load
systems through ASDF, which is then free to be left out.

With CENSUS, print what the image is made of once it has been shaken."
  (unless compiler
    (check-can-deliver-without-compiler))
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
              (when (or census (not compiler))
                ;; Which file each function came from is in the debug info
                ;; about to be stripped.
                (note-code-origins))
              (dolist (name undefine)
                (sb-ext:without-package-locks
                  (fmakunbound name)))
              (unless (eq external-formats :all)
                (note "forgot ~d character encodings"
                      (length (keep-external-formats external-formats))))
              (unless character-names
                (note "forgot the names of all but ~d characters"
                      (forget-character-names)))
              (forget-definitions-metadata kept :documentation documentation
                                                :source-locations source-locations)
              (labels ((keep-type-p (name)
                         ;; Only the compiler reads a function's type.
                         (let ((symbol (name-symbol name)))
                           (and compiler
                                symbol
                                (nth-value 1 (gethash symbol kept)))))
                       (strip ()
                         (unless (eq debug-info :keep)
                           (note "stripped the debug info of ~d components"
                                 (strip-debug-info :names debug-info
                                                   :keep-type-p #'keep-type-p))
                           (when (eq debug-info :none)
                             (note "~d of them now share one saying nothing"
                                   (share-debug-info #'keep-type-p)))))
                       (shake-or-give-up (&key keep-generators)
                         (unless (on-a-clean-stack
                                  (call-with-no-other-thread
                                   (lambda ()
                                     (on-a-clean-stack
                                      (shake kept :verbose verbose :explain explain
                                                  :keep-generators keep-generators)))))
                           (delete-file stage)
                           (sb-ext:exit :code 2 :abort t))))
                (strip)
                (cond ((not shake)
                       (unless compiler
                         (prepare-clos-for-no-compiler)
                         (precompute-dispatch)
                         (remove-compiler kept)
                         (strip)))
                      (compiler
                       (shake-or-give-up))
                      (t
                       ;; Without a compiler the image is shaken twice.  The
                       ;; first time says which generic functions are left,
                       ;; so that dispatch is worked out for those and no
                       ;; others while there is still a compiler to generate
                       ;; it; working it out for the rest would keep them.
                       ;; The second takes the compiler.
                       (unless explain
                         (shake-or-give-up))
                       (prepare-clos-for-no-compiler)
                       (multiple-value-bind (cases constructors) (precompute-dispatch)
                         (note "worked out dispatch for ~d cases and ~d constructors"
                               cases constructors))
                       (note "replaced the compiler by the interpreter and undefined ~d of its functions"
                             (remove-compiler kept))
                       (strip)
                       (shake-or-give-up :keep-generators t)
                       (when (sb-ext:posix-getenv "POLAROID_COMPILER_REMAINS")
                         (report-compiler-remains))))
                (unless census
                  (setf *code-origins* nil)))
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
                (let ((saved (save-in-child path toplevel #'forget-ourselves)))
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
                        (report-code-by-file)
                        (finish-output *standard-output*)))
                     (finish counting)))))
               (t
                (finish stage))))))))
