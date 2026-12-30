(in-package :polaroid)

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
