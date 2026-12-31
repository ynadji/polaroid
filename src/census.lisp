(in-package :polaroid)

;;;; A census of the heap: what an image is made of, by kind of object and,
;;;; for code, by the package the code belongs to.  This is how to find out
;;;; where the bytes are before and after shaking.

(defun string-name-package (string)
  "The package in a function name that has been printed to a string, such as
\"(COMMON-LISP:FLET HELPER :IN SOME-PACKAGE::FUNCTION)\"."
  (let* ((tokens (let ((tokens '()) (start nil))
                   (dotimes (i (length string))
                     (if (find (char string i) "() \"")
                         (when start
                           (push (subseq string start i) tokens)
                           (setf start nil))
                         (unless start (setf start i))))
                   (when start (push (subseq string start) tokens))
                   (nreverse tokens)))
         (in (member ":IN" tokens :test #'string=))
         (token (or (and in (second in)) (second tokens) (first tokens)))
         (colon (and token (position #\: token))))
    (cond ((null token) "(anonymous)")
          ((and colon (plusp colon)) (subseq token 0 colon))
          (t "(anonymous)"))))

(defun name-package (name)
  "The package a function name belongs to.  NAME may be a symbol, (SETF X),
one of the compiler's compound names such as (FLET F :IN G) or
(SB-PCL::FAST-METHOD G (T)), or such a name printed to a string."
  (labels ((home (symbol)
             (let ((package (symbol-package symbol)))
               (if package (package-name package) "(uninterned)")))
           (walk (name)
             (cond ((null name) nil)
                   ((symbolp name)
                    (unless (keywordp name) (home name)))
                   ((stringp name) (string-name-package name))
                   ((consp name)
                    (let ((in (member :in name)))
                      (or (and in (walk (second in)))
                          ;; The head is SETF, LAMBDA, FLET, FAST-METHOD...;
                          ;; the name proper follows it.
                          (and (consp (cdr name)) (walk (second name)))
                          (walk (first name)))))
                   (t nil))))
    (or (walk name) "(anonymous)")))

(defun code-package (code)
  (if (plusp (sb-kernel:code-n-entries code))
      (name-package (sb-kernel:%simple-fun-name (sb-kernel:%code-entry-point code 0)))
      "(no entry points)"))

(defun object-kind (object widetag)
  "What kind of thing OBJECT is, as a string, or for an instance or an array
as a list to be printed later.  A census must not allocate what it counts:
printing a name for each of half a million objects would fill the heap with
streams and strings and then count those."
  (cond ((= widetag sb-vm:code-header-widetag) "code")
        ((= widetag sb-vm:instance-widetag)
         (list "instance"
               (sb-kernel:classoid-name
                (sb-kernel:layout-classoid (sb-kernel:%instance-layout object)))))
        ((= widetag sb-vm:funcallable-instance-widetag) "funcallable-instance")
        ((= widetag sb-vm:closure-widetag) "closure")
        ((= widetag sb-vm:symbol-widetag) "symbol")
        ((= widetag sb-vm:fdefn-widetag) "fdefn")
        ((= widetag sb-vm:simple-vector-widetag) "simple-vector")
        ((= widetag sb-vm:simple-base-string-widetag) "base-string")
        ((= widetag sb-vm:simple-character-string-widetag) "character-string")
        ((= widetag sb-vm:bignum-widetag) "bignum")
        ((= widetag sb-vm:weak-pointer-widetag) "weak-pointer")
        ((= widetag sb-vm:value-cell-widetag) "value-cell")
        ((listp object) "cons")
        ((arrayp object) (list "array" (array-element-type object)))
        (t (list (type-of object)))))

(defun kind-name (kind)
  (let ((*print-pretty* nil))
    (if (stringp kind)
        kind
        (format nil "~{~(~a~)~^ ~}" kind))))

(defun census (&key (top 30) (stream *standard-output*))
  "Print the heap's contents by kind, and its code by package."
  (let ((kinds (make-hash-table :test 'equal))
        (packages (make-hash-table :test 'equal))
        (total 0))
    (flet ((tally (table key size)
             (let ((entry (or (gethash key table)
                              (setf (gethash key table) (cons 0 0)))))
               (incf (car entry) size)
               (incf (cdr entry)))))
      (sb-vm:map-allocated-objects
       (lambda (object widetag size)
         (incf total size)
         (tally kinds (object-kind object widetag) size)
         (when (= widetag sb-vm:code-header-widetag)
           (tally packages (code-package object) size)))
       :all))
    (flet ((report (title table)
             (format stream "~&~%~a~%" title)
             (let ((rows (sort (loop for key being the hash-keys of table
                                       using (hash-value entry)
                                     collect (list key (car entry) (cdr entry)))
                               #'> :key #'second)))
               (loop for (key bytes count) in rows
                     repeat top
                     do (format stream "  ~10,2f MB  ~8d  ~a~%" (/ bytes 1e6) count
                                (kind-name key)))
               (let ((rest (nthcdr top rows)))
                 (when rest
                   (format stream "  ~10,2f MB  ~8d  (~d more)~%"
                           (/ (reduce #'+ rest :key #'second) 1e6)
                           (reduce #'+ rest :key #'third)
                           (length rest)))))))
      (let ((symbols (make-hash-table :test 'equal)))
        (dolist (package (list-all-packages))
          (let ((count 0))
            (do-symbols (symbol package)
              (when (eq (symbol-package symbol) package)
                (incf count)))
            (when (plusp count)
              ;; Counted, not weighed: the size column is left at zero.
              (setf (gethash (package-name package) symbols) (cons count count)))))
        (format stream "~&heap: ~,2f MB in all spaces~%" (/ total 1e6))
        (report "by kind of object" kinds)
        (report "code by package" packages)
        (format stream "~&~%symbols by package~%")
        (let ((rows (sort (loop for name being the hash-keys of symbols using (hash-value entry)
                                collect (cons name (car entry)))
                          #'> :key #'cdr)))
          (format stream "~{  ~a~^~%~}~%"
                  (loop for (name . count) in rows
                        collect (format nil "~6d  ~a" count name))))))
    total))

;;;; Walking the heap by hand.

(defun object-size (object)
  (sb-vm::primitive-object-size object))

(defun referenced-objects (object)
  "The objects OBJECT refers to directly."
  (let ((referenced '()))
    (macrolet ((note (form) `(push ,form referenced)))
      (sb-vm:do-referenced-object (object note)
        ;; A funcallable instance mixes raw words in with its slots, and
        ;; which is which depends on its kind.  Follow what is known to be
        ;; an object and leave the rest: this is a profile, not a collector.
        (sb-kernel:funcallable-instance
         :override
         (note (sb-kernel:%fun-layout object))
         (note (sb-kernel:%funcallable-instance-fun object))
         (cond ((typep object 'standard-generic-function)
                (note (sb-pcl::fsc-instance-slots object)))
               ;; Unless CLOS has been taken out of the image, and the
               ;; function that reads this with it.
               ((and (typep object 'sb-pcl::%method-function)
                     (fboundp 'sb-pcl::%method-function-fast-function))
                (note (sb-pcl::%method-function-fast-function object)))))
        (t :extend
           (when (= (sb-kernel:widetag-of object) sb-vm:value-cell-widetag)
             (note (sb-kernel:value-cell-ref object))))))
    referenced))

(defparameter *static-space-end*
  (let ((size (find-symbol "STATIC-SPACE-SIZE" "SB-VM"))
        (end (find-symbol "STATIC-SPACE-END" "SB-VM")))
    (if (and size (boundp size))
        (+ sb-vm:static-space-start (symbol-value size))
        (symbol-value end)))
  "Where static space ends.  SBCL 2.5.2 names the end; 2.5.10 and later name
the size instead.  Looked up when polaroid is loaded: a shaken image, where
the census runs, no longer has either symbol to find.")

(defun heap-object-p (object)
  "True if OBJECT is a pointer into one of the heap's spaces.  Slots that
hold markers rather than objects can look like pointers to nowhere."
  (let ((address (sb-kernel:get-lisp-obj-address object)))
    (and (sb-vm:is-lisp-pointer address)
         (not (null object))
         (or (< sb-vm:dynamic-space-start address
                (+ sb-vm:dynamic-space-start (sb-ext:dynamic-space-size)))
             (< sb-vm:static-space-start address *static-space-end*)
             #+#.(polaroid::built-having "STATIC-CODE-SPACE-START" "SB-VM")
             (< sb-vm:static-code-space-start address sb-vm:static-code-space-end)
             ;; Where SBCL keeps code and symbols apart from the rest, in
             ;; spaces of their own.
             #+#.(polaroid::built-with :immobile-space)
             (< sb-vm:fixedobj-space-start address
                (+ sb-vm:fixedobj-space-start sb-vm:fixedobj-space-size))
             #+#.(polaroid::built-with :immobile-space)
             (< sb-vm:text-space-start address
                (sb-sys:sap-int sb-vm:*text-space-free-pointer*))))))

;;;; What the bulk data hangs off.  Lists, strings and vectors are not owned
;;;; by anything in particular, but each is referred to by something that is:
;;;; a function, a structure, a symbol.  Charge every list, and every string
;;;; or vector found directly or through lists, to the first such referrer.

(defun holder-kind (object)
  (let ((widetag (sb-kernel:widetag-of object)))
    (cond ((= widetag sb-vm:code-header-widetag)
           (list "code in" (code-package object)))
          ((symbolp object)
           (list "symbols of"
                 (let ((package (symbol-package object)))
                   (if package (package-name package) "no package"))))
          (t (object-kind object widetag)))))

(defun holders (&key (top 45) (stream *standard-output*))
  "Print which kinds of object the image's lists, strings and vectors are
reached from."
  (let ((seen (make-hash-table :test 'eq))
        (totals (make-hash-table :test 'equal))
        (largest '())
        (objects '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (unless (or (listp object)
                   (and (arrayp object)
                        (/= widetag sb-vm:simple-vector-widetag))
                   (= widetag sb-vm:simple-vector-widetag))
         (push object objects)))
     :all)
    (flet ((charge (kind what bytes)
             (let ((entry (or (gethash kind totals)
                              (setf (gethash kind totals) (vector 0 0 0)))))
               (incf (aref entry what) bytes))))
      (dolist (holder objects)
        (let ((kind nil)
              (held 0)
              (stack (remove-if-not #'heap-object-p (referenced-objects holder))))
          (loop while stack
                do (let ((object (pop stack)))
                     (when (and (heap-object-p object)
                                (or (consp object) (arrayp object))
                                (not (gethash object seen)))
                       (setf (gethash object seen) t)
                       (incf held (object-size object))
                       (unless kind (setf kind (holder-kind holder)))
                       (cond ((consp object)
                              (charge kind 0 (object-size object))
                              (push (car object) stack)
                              (push (cdr object) stack))
                             ((stringp object)
                              (charge kind 1 (object-size object)))
                             (t
                              (charge kind 2 (object-size object))
                              ;; A general vector holds things of its own.
                              (when (simple-vector-p object)
                                (dotimes (index (length object))
                                  (push (svref object index) stack))))))))
          (when (and (> held 20000)
                     (= (sb-kernel:widetag-of holder) sb-vm:code-header-widetag))
            (push (cons held
                        (let ((*print-pretty* nil))
                          (if (plusp (sb-kernel:code-n-entries holder))
                              (princ-to-string
                               (sb-kernel:%simple-fun-name
                                (sb-kernel:%code-entry-point holder 0)))
                              "?")))
                  largest)))))
    (format stream "~&~%lists, strings and vectors by what holds them (MB)~%")
    (format stream "     lists  strings  vectors~%")
    (let ((rows (sort (loop for kind being the hash-keys of totals using (hash-value entry)
                            collect (cons kind entry))
                      #'> :key (lambda (row) (reduce #'+ (cdr row))))))
      (loop for (kind . entry) in rows
            repeat top
            do (format stream "  ~8,2f ~8,2f ~8,2f  ~a~%"
                       (/ (aref entry 0) 1e6) (/ (aref entry 1) 1e6) (/ (aref entry 2) 1e6)
                       (kind-name kind))))
    (when largest
      (format stream "~&~%code components holding the most of it (KB)~%")
      (loop for (held . name) in (sort largest #'> :key #'car)
            repeat top
            do (format stream "  ~8,1f  ~a~%" (/ held 1e3)
                       (subseq name 0 (min 90 (length name))))))))
