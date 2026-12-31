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

(defun deliver (path toplevel &key (level 1)
                                   keep-packages
                                   (keep-externals '("COMMON-LISP"))
                                   keep-symbols
                                   (shake (plusp level))
                                   (debug-info (if (>= level 2) :none :strings))
                                   documentation
                                   source-locations
                                   (external-formats (if (>= level 2) '() :all))
                                   (character-names (< level 2))
                                   base-strings
                                   undefine
                                   (compiler (< level 3) compiler-given)
                                   (eval (< level 4) eval-given)
                                   (clos (< level 5) clos-given)
                                   (debugger (< level 4))
                                   (structure-info (< level 4) structure-info-given)
                                   require
                                   compression
                                   verbose
                                   census
                                   explain)
  "Save the image to PATH as an executable that calls TOPLEVEL, a function of
no arguments, when it starts.  Does not return.

LEVEL, from 0 to 5, says how much to remove; every option below that removes
something has its default from it, and given outright overrides it.
  0  nothing: the image is saved as it is.
  1  What nothing refers to, with docstrings and source locations.  The
     program has to name what it finds by name; see the KEEP options.
  2  Function names in backtraces, character encodings other than UTF-8,
     Latin-1 and ASCII, and the names of characters.
  3  The compiler: COMPILE-FILE is gone and COMPILE interprets.
  4  The evaluator and the debugger: no EVAL, no LOAD, no macros, and an
     unhandled error ends the program.  And what CLOS knows of structures'
     slots: no SLOT-VALUE on a structure.
  5  CLOS, for a program with no classes of its own.
From level 3 up the compiler, the evaluator and CLOS are each kept after all
if the program is seen to use them, and a line is printed to say so; see
levels.lisp.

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

With EVAL NIL, which needs COMPILER NIL, there is no evaluator either: EVAL,
COMPILE and LOAD of source signal an error, and every macro definition is
gone.  For a program that evaluates nothing at run time and uses CLOS
lightly: generic functions called on combinations of classes not worked out
at delivery fail, since CLOS expands macros to work one out.

With CLOS NIL, which needs COMPILER NIL, the program is delivered without
the object system: each generic function still in use becomes an ordinary
function that knows what to do for every class in the image, and the rest
goes.  For a program that defines no classes with DEFCLASS; one that does is
refused.  Structures, conditions and their printing are not affected.

With STRUCTURE-INFO NIL, CLOS forgets the slots of structures: SLOT-VALUE and
WITH-SLOTS no longer work on a structure and DESCRIBE shows none, and the
accessors nothing calls can go.  Accessors, printing and dispatch on
structure classes are not affected.  When it is the level that says so, a
program seen to ask classes for their slots keeps them after all.

With DEBUGGER NIL an error that nothing handles is reported on
*ERROR-OUTPUT* and the program exits with status 1; BREAK prints its message
and returns.

Unless REQUIRE is true, REQUIRE in the delivered image can no longer load
systems through ASDF, which is then free to be left out.

COMPRESSION is SAVE-LISP-AND-DIE's: true to compress the delivered image, an
integer for a level of compression other than the default.  It needs an SBCL
built to compress, one with :SB-CORE-COMPRESSION among its *FEATURES*.  A
compressed program is smaller on disk and no smaller in memory, and is
decompressed each time it starts.

With CENSUS, print what the image is made of once it has been shaken."
  (when (and compression (not (member :sb-core-compression *features*)))
    ;; SBCL would say so too, but only at the save, with the work done.
    (error "This SBCL was not built to compress the images it saves: ~
            deliver without :COMPRESSION, or with an SBCL that has ~
            :SB-CORE-COMPRESSION among its *FEATURES*."))
  ;; Without the evaluator or CLOS means without the compiler; asked for
  ;; outright, either settles the compiler too, unless that was asked for.
  (let ((less (or (and eval-given (not eval)) (and clos-given (not clos)))))
    (cond ((and compiler compiler-given less)
           (error "~:[:CLOS~;:EVAL~] NIL needs :COMPILER NIL."
                  (and eval-given (not eval))))
          (less
           (setf compiler nil
                 compiler-given t))))
  (unless (or compiler (can-deliver-without-compiler-p))
    (when compiler-given
      (check-can-deliver-without-compiler))
    (format t "~&; polaroid: kept the compiler: this SBCL's CLOS cannot do without it~%")
    (setf compiler t))
  (when compiler
    (setf eval t
          clos t))
  (let* ((toplevel (coerce toplevel 'function))
         (path (namestring (merge-pathnames path)))
         (stage (format nil "~a.stage" path))
         (final (format nil "~a.final" path))
         (remains (and (not compiler)
                       (sb-ext:posix-getenv "POLAROID_COMPILER_REMAINS")
                       t)))
    (continue-in-fresh-image
     stage
     (lambda ()
       (call-reporting-errors
        (lambda ()
          (let ((kept (kept-symbols :packages keep-packages
                                    :externals keep-externals
                                    :symbols keep-symbols))
                ;; A list of one element, to be emptied once it is used.
                (frozen (list nil)))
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
              (unless debugger
                (remove-debugger)
                (note "replaced the debugger by a message and an exit"))
              (forget-definitions-metadata kept :documentation documentation
                                                :source-locations source-locations)
              (labels ((keep-type-p (name)
                         ;; Only the compiler reads a function's type; it
                         ;; may yet be kept if it was not asked to go.
                         (let ((symbol (name-symbol name)))
                           (and (or compiler (not compiler-given))
                                symbol
                                (nth-value 1 (gethash symbol kept)))))
                       (strip ()
                         (unless (eq debug-info :keep)
                           (tolerate-stripped-names)
                           (note "stripped the debug info of ~d components"
                                 (strip-debug-info :names debug-info
                                                   :keep-type-p #'keep-type-p
                                                   :documentation documentation))
                           (when (eq debug-info :none)
                             (note "~d of them now share one saying nothing"
                                   (share-debug-info #'keep-type-p))))))
                (strip)
                (unless compiler
                  ;; Without a compiler the image is shaken twice.  The first
                  ;; time, here, says which generic functions are left, so
                  ;; that dispatch is worked out for those and no others
                  ;; while there is still a compiler to generate it; working
                  ;; it out for the rest would keep them.  The second, in
                  ;; the last stage, takes the compiler.
                  (when shake
                    ;; All of polaroid is spared this time: the last stage
                    ;; finds parts of it by name.
                    (shake-alone (let ((spared (make-hash-table :test 'eq)))
                                   (maphash (lambda (symbol value)
                                              (setf (gethash symbol spared) value))
                                            kept)
                                   ;; But not the part that knows ASDF,
                                   ;; which would spare ASDF with it.
                                   (do-symbols (symbol (find-package "POLAROID") spared)
                                     (unless (member (symbol-name symbol) *asdf-glue*
                                                     :test #'string=)
                                       (setf (gethash symbol spared) t))))
                                 :verbose verbose)
                    ;; With the image down to what is alive, see whether
                    ;; the program uses what is about to go.
                    (multiple-value-setq (compiler eval clos)
                      (reconsider compiler eval clos
                                  compiler-given eval-given clos-given)))
                  (setf compiler-given t))
                (unless compiler
                  (prepare-clos-for-no-compiler)
                  (multiple-value-bind (cases constructors) (precompute-dispatch)
                    (note "worked out dispatch for ~d cases and ~d constructors"
                          cases constructors))
                  (unless clos
                    (setf (car frozen) (freeze-generic-functions))
                    (note "froze ~d generic functions" (length (car frozen))))
                  (when (sb-ext:posix-getenv "POLAROID_PROBE")
                    (call-named (sb-ext:posix-getenv "POLAROID_PROBE")
                                "once dispatch is worked out"))
                  (note "replaced the compiler by the interpreter and undefined ~d of its functions"
                        (remove-compiler kept :calls-by-name eval))
                  (strip)))
              (when (and (not structure-info) (not structure-info-given)
                         *code-origins*)
                ;; Second thoughts, as about the compiler: see levels.lisp.
                (setf structure-info (reconsider-structure-slots)))
              (unless structure-info
                (note "forgot the slots of ~d structure classes"
                      (forget-structure-slots)))
              (when base-strings
                (multiple-value-bind (count bytes) (compact-strings base-strings)
                  (note "stored ~d strings as base strings, saving ~,2f MB"
                        count (/ bytes 1e6))))
              (unless (or census remains)
                (setf *code-origins* nil))
              (finish-output *standard-output*)
              ;; The rest is done from one more fresh image, by a function
              ;; that has nothing to do with this one: see finish.lisp.
              (continue-in-fresh-image
               final
               (finisher path toplevel kept stage final
                         (list :shake shake
                               :verbose verbose
                               :explain explain
                               :keep-generators (not compiler)
                               :census census
                               :compression compression
                               :remains remains
                               :compiler compiler
                               :evaluator eval
                               :clos clos
                               :frozen frozen)))))))))))

(defun continue-to-census (path final roots)
  "Print what the image just delivered to PATH is made of, and exit.  That
has to wait for one more fresh image: this one is full of what shaking
discarded, and of the holes that leaves, which a walk of the heap cannot
tell from live objects.  FINAL is the file this process runs from."
  (let ((counting (format nil "~a.census" path)))
    (continue-in-fresh-image
     counting
     (lambda ()
       (call-reporting-errors
        (lambda ()
          (delete-file final)
          (census)
          (holders)
          (report-code-by-file)
          (retained roots)
          (finish-output *standard-output*)))
       (delete-file counting)
       (sb-ext:exit :code 0 :abort t)))))

(defun report-polaroid-left (&optional (stream *standard-output*))
  "Print the symbols of polaroid's own that the last rounds left alive.
Each names something the delivered image will carry."
  (let ((names '()))
    (do-symbols (symbol (find-package "POLAROID"))
      (when (eq (symbol-package symbol) (find-package "POLAROID"))
        (push (symbol-name symbol) names)))
    (format stream "~&; polaroid: ~d of its own symbols are left:~%;   ~{~a~^ ~}~%"
            (length names) (sort names #'string<))))

(defun probe-constructors (label)
  "Print how many of CLOS's constructors are in each state."
  (let ((states '()))
    (maphash (lambda (name ctor)
               (declare (ignore name))
               (incf (getf states (sb-pcl::ctor-state ctor) 0)))
             sb-pcl::*all-ctors*)
    (format t "~&; polaroid: constructors ~a: ~{~(~a~) ~d~^, ~}~%" label states)
    (finish-output)))
