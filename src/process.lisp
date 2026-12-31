(in-package :polaroid)

;;;; Shaking wants an image with nothing on its stack.  Whatever is running
;;;; when the image is saved (the script that loaded the application, ASDF,
;;;; the reader that read the form calling DELIVER) is a root for as long as
;;;; it is on the stack, along with everything it can reach.
;;;;
;;;; So delivery takes two processes.  The first saves the image as it stands,
;;;; to start in a function that shakes it and saves it again.  Saving kills
;;;; the process doing it, so a forked child does the saving and the parent
;;;; then replaces itself with the saved image.

(defun fork-single-threaded ()
  "Fork a process that is known to have one thread."
  (finish-output *standard-output*)
  (finish-output *error-output*)
  (sb-sys:without-interrupts
    (let ((pid (sb-alien:alien-funcall
                (sb-alien:extern-alien "fork" (function sb-alien:int)))))
      (when (zerop pid)
        (sb-alien:alien-funcall
         (sb-alien:extern-alien "sb_posix_after_fork" (function sb-alien:void))))
      (when (minusp pid)
        (error "fork failed"))
      pid)))

(defun fork ()
  "Fork, as SB-POSIX:FORK does, without needing that contrib loaded."
  ;; A forked child has only the thread that called fork, so the finalizer
  ;; thread is stopped first and started again on both sides.
  (when (sb-int:with-system-mutex (sb-thread::*make-thread-lock*)
          (sb-impl::finalizer-thread-stop)
          (sb-thread::%dispose-thread-structs)
          (> (sb-thread::avl-count sb-thread::*all-threads*) 1))
    (sb-impl::finalizer-thread-start)
    (error "Cannot deliver while other threads are running."))
  (let ((pid (fork-single-threaded)))
    (sb-impl::finalizer-thread-start)
    pid))

(defun exit-now (code)
  "Leave the process at once: no unwinding, no exit hooks, no flushing."
  (sb-alien:alien-funcall
   (sb-alien:extern-alien "_exit" (function sb-alien:void sb-alien:int))
   code))

(defun write-octets (fd octets)
  "Write all of OCTETS to FD.  True if that worked."
  (sb-sys:with-pinned-objects (octets)
    (loop with start = 0
          while (< start (length octets))
          do (let ((written (sb-alien:alien-funcall
                             (sb-alien:extern-alien
                              "write" (function sb-alien:long sb-alien:int
                                                sb-sys:system-area-pointer
                                                sb-alien:unsigned-long))
                             fd
                             (sb-sys:sap+ (sb-sys:vector-sap octets) start)
                             (- (length octets) start))))
               (when (minusp written)
                 (return nil))
               (incf start written))
          finally (return t))))

(defun read-octets (fd)
  "Everything that can be read from FD until its other end closes."
  (let ((chunks '())
        (buffer (make-array 65536 :element-type '(unsigned-byte 8))))
    (loop
      (let ((count (sb-sys:with-pinned-objects (buffer)
                     (sb-alien:alien-funcall
                      (sb-alien:extern-alien
                       "read" (function sb-alien:long sb-alien:int
                                        sb-sys:system-area-pointer
                                        sb-alien:unsigned-long))
                      fd (sb-sys:vector-sap buffer) (length buffer)))))
        (unless (plusp count)
          (return (apply #'concatenate '(vector (unsigned-byte 8)) (nreverse chunks))))
        (push (subseq buffer 0 count) chunks)))))

(defun call-in-child (function)
  "Fork, call FUNCTION in the child with one argument, a function that sends
an octet vector back, and return the octets the child sent.  The child never
returns from here; whatever it does to its copy of the image is lost with it."
  (multiple-value-bind (read-end write-end) (sb-unix:unix-pipe)
    (let ((pid (fork-single-threaded)))
      (cond ((zerop pid)
             (sb-unix:unix-close read-end)
             ;; Not ON-A-CLEAN-STACK, as every other call on the way to a
             ;; collection is: wiping the stack here, between the fork and
             ;; the call, leaves the child unable to return to this frame.
             ;; Why is not understood.  The caller wiped it just before.
             (funcall function
                      (lambda (octets)
                        (unless (write-octets write-end octets)
                          (exit-now 3))))
             (exit-now 0))
            (t
             (sb-unix:unix-close write-end)
             (let ((octets (read-octets read-end)))
               (sb-unix:unix-close read-end)
               (unless (wait-for pid)
                 (error "A child process examining the image failed."))
               octets))))))

(defun wait-for (pid)
  "Wait for process PID.  True if it exited with status 0."
  (sb-alien:with-alien ((status sb-alien:int 0))
    (sb-alien:alien-funcall
     (sb-alien:extern-alien "waitpid" (function sb-alien:int sb-alien:int
                                                (* sb-alien:int) sb-alien:int))
     pid (sb-alien:addr status) 0)
    ;; WIFEXITED and WEXITSTATUS.
    (and (zerop (logand status #x7f))
         (zerop (ash (logand status #xff00) -8)))))

(defun exec (path)
  "Replace this process with the program at PATH.  Does not return."
  (finish-output *standard-output*)
  (finish-output *error-output*)
  (sb-alien:with-alien ((argv (array sb-alien:c-string 2)))
    (setf (sb-alien:deref argv 0) path
          (sb-alien:deref argv 1) nil)
    (sb-alien:alien-funcall
     (sb-alien:extern-alien "execv" (function sb-alien:int sb-alien:c-string
                                              (* (array sb-alien:c-string 2))))
     path (sb-alien:addr argv)))
  (error "Could not run ~a" path))

(defun save-in-child (path toplevel &optional before compression)
  "Save the image to PATH, to start in TOPLEVEL, from a forked child.  True if
that worked.  Unlike SAVE-LISP-AND-DIE this returns.  BEFORE, if given, is
called in the child first.  COMPRESSION is SAVE-LISP-AND-DIE's."
  (let ((pid (fork)))
    (cond ((zerop pid)
           (when before (funcall before))
           (if compression
               (sb-ext:save-lisp-and-die path :executable t
                                              :toplevel toplevel
                                              :save-runtime-options t
                                              :compression compression)
               (sb-ext:save-lisp-and-die path :executable t
                                              :toplevel toplevel
                                              :save-runtime-options t)))
          (t
           (wait-for pid)))))

(defun forget-ourselves ()
  "Take this library's package out of the image about to be saved.  Nothing
in a delivered program finds POLAROID by name, and what the program still
uses of it, the stand-ins for COMPILE and the like, it holds directly.  Saving
does not count the stack as live, so the rest goes."
  (let ((package (find-package "POLAROID")))
    (when (and package (null (package-used-by-list package)))
      (ignore-errors (delete-package package)))))

;;;; On x86-64 SAVE-LISP-AND-DIE reads the image's machine code with the
;;;; disassembler before it saves; see "On x86-64" in the README.  That is
;;;; the last use anything makes of the disassembler in an image without a
;;;; compiler, and what it knows of each instruction is most of a megabyte.
;;;; The reading is the last thing saving does in Lisp, so the function that
;;;; does it is wrapped in one that forgets the instructions once it has.

(defun forget-instructions ()
  "Forget what the disassembler knows of each instruction, and leave an
error where it would be missed."
  (let ((instructions (internal "*INSTRUCTIONS*" "SB-DISASSEM"))
        (property (internal "INSTRUCTIONS" "SB-DISASSEM"))
        (relink (internal "UNBYPASS-LINKAGE" "SB-VM")))
    ;; One list of them all, or before SBCL 2.6 a property of each name.
    (when (and instructions (boundp instructions))
      (set instructions nil))
    (when property
      (dolist (symbol (instruction-names))
        (remprop symbol property)))
    ;; Redefining a function reads machine code too, in an image whose code
    ;; was linked into the program's text; an image saved as this one is
    ;; has none such.
    (when (and relink (fboundp relink))
      (set-cell-function (name-cell relink) (gone "The disassembler" :compiler)))))

(defun forget-instructions-once-read ()
  "Have SAVE-LISP-AND-DIE forget what the disassembler knows of each
instruction as soon as it has read the image's code with it.  For an image
delivered without the compiler.  Does nothing where saving reads no code."
  (let ((read-code (internal "CHOOSE-CODE-COMPONENT-ORDER" "SB-VM")))
    ;; By way of the cell, and not by defining anything: what defining a
    ;; function does besides, this must not hold through the last rounds.
    (when (and read-code (fboundp read-code))
      (let ((original (cell-function (name-cell read-code))))
        (set-cell-function
         (name-cell read-code)
         (lambda (&rest arguments)
           (unless original
             (funcall (gone "What saving an image needs of the disassembler"
                            :compiler)))
           (apply original arguments)
           (setf original nil)
           (forget-instructions)
           nil))))))

(defun forget-ourselves-and-the-disassembler ()
  (forget-ourselves)
  (forget-instructions-once-read))

(defun continue-in-fresh-image (path function)
  "Save the image to PATH so that starting it calls FUNCTION, then become that
image.  Does not return."
  (if (save-in-child path function)
      (exec path)
      (error "Saving the intermediate image ~a failed." path)))

(defun call-with-no-other-thread (function)
  "Call FUNCTION with the finalizer thread stopped.  After every collection
that thread runs finalizers, after-GC hooks and queued compilations, all of
which would be running alongside, and through, an image whose packages and
classes are taken apart."
  (sb-int:with-system-mutex (sb-thread::*make-thread-lock*)
    (sb-impl::finalizer-thread-stop))
  (unwind-protect (on-a-clean-stack (funcall function))
    ;; Saving the image expects to find the thread running, and stops it.
    (sb-impl::finalizer-thread-start)))
