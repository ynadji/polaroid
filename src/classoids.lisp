(in-package :polaroid)

;;;; Under the CLOS classes sits the kernel's own class graph of CLASSOIDs.
;;;; Each classoid keeps a table of all its subclasses, so the classoid for T
;;;; holds every class in the image, each with its name.

(defun gather-subclassoids ()
  "Each classoid's subclasses, all held weakly.  This walks the heap asking
every instance for its type, which for an instance of a redefined class means
updating it through CLOS; so it must run while CLOS is whole."
  (let ((classoids '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (and (= widetag sb-vm:instance-widetag)
                  (typep object 'sb-kernel:classoid))
         (push object classoids)))
     :all)
    ;; The subclasses are an alist while there are few, then a hash table.
    (loop for classoid in classoids
          for subclasses = (sb-kernel:classoid-subclasses classoid)
          for entries = (let ((entries '()))
                          (flet ((entry (subclassoid layout)
                                   (push (cons (sb-ext:make-weak-pointer subclassoid)
                                               (sb-ext:make-weak-pointer layout))
                                         entries)))
                            (if (listp subclasses)
                                (loop for (subclassoid . layout) in subclasses
                                      do (entry subclassoid layout))
                                (maphash #'entry subclasses)))
                          entries)
          when entries
            collect (cons (sb-ext:make-weak-pointer classoid) entries))))

(defun detach-subclassoids (gathered)
  "Empty the subclass sets GATHER-SUBCLASSOIDS recorded."
  (loop for (pointer) in gathered
        for classoid = (sb-ext:weak-pointer-value pointer)
        for subclasses = (sb-kernel:classoid-subclasses classoid)
        do (if (listp subclasses)
               (setf (sb-kernel:classoid-subclasses classoid) '())
               (clrhash subclasses)))
  gathered)

(defun reattach-subclassoids (detached)
  "Put back each subclass that is still alive.  Returns how many are not."
  (let ((dropped 0))
    (loop for (classoid . entries) in detached
          for superclass = (sb-ext:weak-pointer-value classoid)
          do (if superclass
                 (loop for (subclassoid . layout) in entries
                       for class = (sb-ext:weak-pointer-value subclassoid)
                       for class-layout = (sb-ext:weak-pointer-value layout)
                       do (if (and class class-layout)
                              (sb-kernel::add-subclassoid superclass class class-layout)
                              (incf dropped)))
                 (incf dropped (length entries))))
    dropped))
