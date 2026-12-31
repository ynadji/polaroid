(in-package :polaroid)

;;;; SBCL carries some fifty character encodings, each with its own readers,
;;;; writers and, for the East Asian ones, sizeable tables.  They are found by
;;;; name at run time, so nothing proves any of them unused.

(defparameter *essential-external-formats* '(:utf-8 :latin-1 :ascii)
  "Encodings the runtime itself uses, for file names and C strings.")

(defun forget-stream-routines (kept-names)
  "Drop, from the two lists of every routine that reads or writes a stream
element, the ones that belong to an encoding not named in KEPT-NAMES.  The
lists are searched only for routines that belong to no encoding, binary ones;
an encoding's are found through the encoding.  But being listed there by name
is enough to keep each one, and they are most of the code an encoding has."
  (flet ((prune (variable position)
           (when (boundp variable)
             (setf (symbol-value variable)
                   (remove-if (lambda (entry)
                                (let ((encoding (and (listp entry) (nth position entry))))
                                  (and encoding
                                       (notany (lambda (name) (member name kept-names))
                                               (if (listp encoding) encoding (list encoding))))))
                              (symbol-value variable))))))
    ;; (type routine size encoding) and (type buffering routine size encoding).
    (prune 'sb-impl::*input-routines* 3)
    (prune 'sb-impl::*output-routines* 4)))

(defun keep-external-formats (names)
  "Forget every character encoding but those named in NAMES and the ones the
runtime needs.  Returns the canonical names of those forgotten."
  (let ((keep (append *essential-external-formats* names))
        (table sb-impl::*external-formats*)
        (kept-names '())
        (forgotten '()))
    (dotimes (index (length table))
      (let* ((entry (aref table index))
             ;; Either an encoding, or (encoding . its newline variants).
             (format (if (consp entry) (car entry) entry)))
        (when (typep format 'sb-impl::external-format)
          (let ((its-names (sb-impl::ef-names format)))
            (cond ((intersection its-names keep)
                   (setf kept-names (append its-names kept-names)))
                  (t
                   (dolist (name its-names)
                     (remprop name :external-format))
                   (setf (aref table index) nil)
                   (push (first its-names) forgotten)))))))
    (forget-stream-routines kept-names)
    (nreverse forgotten)))
