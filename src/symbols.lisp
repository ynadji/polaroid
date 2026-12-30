(in-package :polaroid)

;;;; Packages hold every symbol strongly, and a symbol holds its function,
;;;; value, property list and compiler metadata.  So as long as a package
;;;; lists a symbol, nothing hanging off it can ever be collected.
;;;;
;;;; Detaching empties each package's tables, leaving the symbols held only by
;;;; weak pointers; after a collection, reattaching interns the survivors
;;;; again exactly where they were.  A symbol survives when something live
;;;; refers to it: compiled code, data, or the keep list.

(defstruct (detached-package (:conc-name detached-))
  package
  ;; Each a list of entries; an entry is a symbol (kept strongly) or
  ;; (NAME . WEAK-POINTER).
  internals
  externals
  shadowing)

(defun table-symbols (table)
  (let ((symbols '()))
    (sb-int:dovector (cell (sb-impl::symtbl-cells table) symbols)
      ;; Unused cells hold fixnums.  NIL is a symbol and can be a real entry.
      (when (symbolp cell)
        (push cell symbols)))))

(defun weaken (symbols kept)
  (mapcar (lambda (symbol)
            (if (nth-value 1 (gethash symbol kept))
                symbol
                (cons (symbol-name symbol) (sb-ext:make-weak-pointer symbol))))
          symbols))

(defun detach-symbols (kept)
  "Empty every package.  KEPT is a table of the symbols to go on holding
strongly; the rest are left to weak pointers."
  (let ((detached '()))
    (dolist (package (list-all-packages) detached)
      (let ((internal (sb-impl::package-internal-symbols package))
            (external (sb-impl::package-external-symbols package)))
        (push (make-detached-package
               :package package
               :internals (weaken (table-symbols internal) kept)
               :externals (weaken (table-symbols external) kept)
               :shadowing (weaken (sb-impl::package-%shadowing-symbols package) kept))
              detached)
        (sb-impl::resize-symbol-table internal 0 'intern)
        (sb-impl::resize-symbol-table external 0 'intern)
        (setf (sb-impl::package-%shadowing-symbols package) '())))))

(defun survivors (entries)
  "The symbols of ENTRIES that are still alive, and how many are not."
  (let ((alive '()) (dead 0))
    (dolist (entry entries (values alive dead))
      (if (symbolp entry)
          (push entry alive)
          (multiple-value-bind (symbol alivep)
              (sb-ext:weak-pointer-value (cdr entry))
            (if alivep
                (push symbol alive)
                (incf dead)))))))

(defun reattach-symbols (detached)
  "Intern the surviving symbols again.  Returns how many symbols died."
  (let ((dropped 0))
    (dolist (record detached dropped)
      (let ((package (detached-package record)))
        (flet ((refill (table entries)
                 (multiple-value-bind (alive dead) (survivors entries)
                   (incf dropped dead)
                   (when alive
                     (sb-impl::resize-symbol-table table (length alive) 'intern)
                     (dolist (symbol alive)
                       (sb-impl::add-symbol table symbol 'intern))))))
          (refill (sb-impl::package-internal-symbols package) (detached-internals record))
          (refill (sb-impl::package-external-symbols package) (detached-externals record))
          (setf (sb-impl::package-%shadowing-symbols package)
                (survivors (detached-shadowing record))))))))
