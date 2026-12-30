(in-package :polaroid)

;;;; SBCL has two kinds of string.  A base string holds ASCII in a byte per
;;;; character; a character string holds any character in four bytes.
;;;; Strings read from a file at load time are character strings whatever
;;;; they contain, so a table of names read from a data file takes four times
;;;; the room it needs.
;;;;
;;;; Which strings may be replaced cannot be decided in general.  Compiled
;;;; code can have been specialized on the kind of string a literal is, and a
;;;; buffer that holds only ASCII now may be about to be written to.  So the
;;;; caller names packages whose global variables hold text that is only ever
;;;; read, and those are the only strings touched.

(defun compactable-string-p (object)
  (and (typep object '(simple-array character (*)))
       (every (lambda (char) (typep char 'base-char)) object)))

(defun compact-strings (packages)
  "In the data reachable from the global variables of PACKAGES, replace each
character string that holds only ASCII by an equal base string.  Lists,
vectors and hash tables are followed; other objects are left alone.  Returns
the number of strings replaced and the bytes that saves."
  (let ((seen (make-hash-table :test 'eq))
        (replacements (make-hash-table :test 'eq))
        (saved 0))
    (labels ((replacement (string)
               (or (gethash string replacements)
                   (let ((compact (coerce string 'simple-base-string)))
                     (incf saved (- (sb-vm::primitive-object-size string)
                                    (sb-vm::primitive-object-size compact)))
                     (setf (gethash string replacements) compact))))
             (walk (root)
               ;; An explicit stack: a list of forty thousand names would
               ;; overflow the control stack if followed by recursion.
               (let ((stack (list root)))
                 (flet ((visit (object replace)
                          (cond ((compactable-string-p object)
                                 (funcall replace (replacement object)))
                                ((or (consp object) (hash-table-p object)
                                     (and (arrayp object) (eq (array-element-type object) t)))
                                 (unless (gethash object seen)
                                   (setf (gethash object seen) t)
                                   (push object stack))))))
                   (loop while stack
                         do (let ((object (pop stack)))
                              (typecase object
                                (cons
                                 (visit (car object) (lambda (new) (setf (car object) new)))
                                 (visit (cdr object) (lambda (new) (setf (cdr object) new))))
                                (hash-table
                                 (unless (sb-ext:hash-table-weakness object)
                                   (let ((changes '()))
                                     (maphash
                                      (lambda (key value)
                                        (let ((new-key key) (new-value value))
                                          (visit key (lambda (new) (setf new-key new)))
                                          (visit value (lambda (new) (setf new-value new)))
                                          (unless (and (eq key new-key) (eq value new-value))
                                            (push (list key new-key new-value) changes))))
                                      object)
                                     ;; Replacing a key means entering it
                                     ;; again; an EQ table would not find the
                                     ;; new string where the old one was.
                                     (loop for (key new-key new-value) in changes
                                           do (unless (eq key new-key)
                                                (remhash key object))
                                              (setf (gethash new-key object) new-value)))))
                                (array
                                 (let ((storage (sb-ext:array-storage-vector object)))
                                   (dotimes (index (length storage))
                                     (visit (aref storage index)
                                            (lambda (new) (setf (aref storage index) new))))))))))))
             (root-symbol-p (symbol package)
               (and (eq (symbol-package symbol) package)
                    (boundp symbol)
                    (not (constantp symbol)))))
      (dolist (package (mapcar #'find-package* packages))
        (do-symbols (symbol package)
          (when (root-symbol-p symbol package)
            (let ((value (symbol-value symbol)))
              (if (compactable-string-p value)
                  (setf (symbol-value symbol) (replacement value))
                  (walk value)))))))
    (values (hash-table-count replacements) saved)))
