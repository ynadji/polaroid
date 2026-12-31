(in-package :polaroid)

;;; Some of SBCL's internals have changed names between the versions this
;;; runs on, so a few are looked up by name rather than written out.  When
;;; matters: by the time much of polaroid runs the image has been shaken,
;;; and a symbol nothing else refers to is no longer there to find.

(defmacro internal (name package)
  "The symbol NAME of PACKAGE, or NIL if this SBCL has none, found when the
code is loaded and held from then on."
  ;; Not declared read-only: SBCL 2.5.2's compiler dies compiling
  ;; SYMBOL-VALUE of a load-time value it has been told is constant.
  `(load-time-value (find-symbol ,name ,package)))

(declaim (notinline value-of))
(defun value-of (symbol)
  "SYMBOL-VALUE, out of the compiler's sight: SBCL 2.5.2's dies compiling
SYMBOL-VALUE of a symbol that INTERNAL found."
  (symbol-value symbol))

(defun collect-everything ()
  "A collection that also reclaims objects loaded from the core file.  Those
live in the pseudo-static generation, which no ordinary collection examines."
  (sb-ext:gc :full t)
  (sb-ext:gc :gen (1+ sb-vm:+pseudo-static-generation+)))

(defmacro on-a-clean-stack (form)
  "Evaluate FORM, a call, with the stack below this frame wiped first.

The collector treats every word of the control stack as a root, including
words left behind by frames that have returned, wherever a later frame has
been laid over them and has not yet written there.  A function that walked
every class in the image and returned leaves pointers to all of them lying in
that memory, and a collection meant to find out which classes are unused
finds them all in use.

So every call on the way down to a collection is made through this.  It has
to be done from the calling frame, which is why it is a macro; and at every
level, because a frame pushed over a dirty stack carries the dirt with it for
as long as it lives."
  `(progn (sb-sys:scrub-control-stack)
          ,form))

(defmacro collecting-from-here ()
  "Collect everything, counting as live only what the frames now on the stack
actually hold."
  `(on-a-clean-stack (collect-everything)))

;;;; What is on the stack during a collection is alive, and so is all the
;;;; code it refers to: a function's callees are constants of its code.  The
;;;; last collection of a delivery decides what the delivered image holds,
;;;; and polaroid is on the stack for it.  So the part of polaroid that runs
;;;; that collection reaches the rest of polaroid only by name, at the moment
;;;; of the call, and what it called is unreferenced again once it returns.

(defparameter *asdf-glue*
  '("DELIVER-OP" "SYSTEM" "SYSTEM-DELIVER-OPTIONS" "DELIVER-ARGUMENTS"
    "NAMED-SYMBOLS" "*DELIVER-OPTIONS*")
  "The names of what asdf.lisp defines.  Kept alive, they would keep ASDF.")

(defun named-function (name)
  "The function of polaroid's called NAME, found now."
  (fdefinition (find-symbol name "POLAROID")))

(defun call-named (name &rest arguments)
  "Call the function of polaroid's called NAME, leaving the caller with no
reference to it."
  (apply (named-function name) arguments))
