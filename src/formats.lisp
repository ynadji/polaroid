(in-package :polaroid)

;;;; SBCL carries some fifty character encodings, each with its own readers,
;;;; writers and, for the East Asian ones, sizeable tables.  They are found by
;;;; name at run time, so nothing proves any of them unused.

(defparameter *essential-external-formats* '(:utf-8 :latin-1 :ascii)
  "Encodings the runtime itself uses, for file names and C strings.")

(defun keep-external-formats (names)
  "Forget every character encoding but those named in NAMES and the ones the
runtime needs.  Returns the canonical names of those forgotten."
  (let ((keep (append *essential-external-formats* names))
        (table sb-impl::*external-formats*)
        (forgotten '()))
    (dotimes (index (length table) (nreverse forgotten))
      (let* ((entry (aref table index))
             ;; Either an encoding, or (encoding . its newline variants).
             (format (if (consp entry) (car entry) entry)))
        (when (typep format 'sb-impl::external-format)
          (let ((its-names (sb-impl::ef-names format)))
            (unless (intersection its-names keep)
              (dolist (name its-names)
                (remprop name :external-format))
              (setf (aref table index) nil)
              (push (first its-names) forgotten))))))))
