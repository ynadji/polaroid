(in-package :polaroid)

;;;; A function named by a symbol hangs off the symbol.  A function named by
;;;; a list, such as (SETF FOO) or (FAST-METHOD FOO (T CONS)), has its cell in
;;;; one global table instead, which holds every such cell there is: the body
;;;; of every method ever defined, each naming its generic function and the
;;;; classes it specializes on.

(defun kept-function-name-p (name kept)
  "True if NAME is (SETF symbol), or the like, of a kept symbol: a function
that code compiled at run time can ask for by name."
  (and (consp name)
       (consp (cdr name))
       (null (cddr name))
       (symbolp (second name))
       (nth-value 1 (gethash (second name) kept))))

(defun detach-function-cells (kept)
  "Empty the table of list-named function cells.  Returns the cells, those
not named for a symbol in KEPT held weakly."
  (let ((cells '()))
    (sb-int:dovector (cell (car sb-impl::*fdefns*))
      (when (sb-kernel:fdefn-p cell)
        (push (if (kept-function-name-p (sb-kernel:fdefn-name cell) kept)
                  cell
                  (sb-ext:make-weak-pointer cell))
              cells)))
    (setf sb-impl::*fdefns* (cons (make-array 128 :initial-element 0) 0))
    cells))

(defun reattach-function-cells (cells)
  "Enter the surviving cells in the table again.  Returns how many died."
  (let ((dropped 0))
    (dolist (entry cells dropped)
      (let ((cell (if (sb-ext:weak-pointer-p entry)
                      (sb-ext:weak-pointer-value entry)
                      entry)))
        (if cell
            ;; The table's own insertion, handed the existing cell where it
            ;; expects to be handed a new one.
            (sb-impl::get-fancily-named-fdefn (sb-kernel:fdefn-name cell)
                                              (lambda (name)
                                                (declare (ignore name))
                                                cell))
            (incf dropped))))))
