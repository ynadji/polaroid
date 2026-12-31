(in-package :polaroid)

;;;; What holds the function a name names.
;;;;
;;;; Where SBCL has always had one, and still has on arm64, a function's
;;;; name leads to a cell: an object of its own that holds the name and the
;;;; function.  Code that calls a function by name has the cell among its
;;;; constants and calls through it, so the collector sees what calls what.
;;;;
;;;; On x86-64, since SBCL 2.5.2, a symbol has no cell.  The symbol holds its
;;;; function; code calls through a table of entry addresses that lies
;;;; outside the heap; and each piece of code carries, packed into one
;;;; integer, the indices of the entries it calls through.  The collector
;;;; keeps the names at those indices for as long as it keeps the code, and
;;;; a name keeps its function.  Only a name that is a list, such as
;;;; (SETF FOO), still has a cell.
;;;;
;;;; So a cell, here, is whichever object stands in the heap for a
;;;; function's name: a cell proper, or on x86-64 the symbol itself.

(defun name-cell (name)
  "The cell for the function NAME names, or NIL if there is none.  Where a
symbol is its own cell, that is the symbol, whether it names a function or
not."
  #+#.(polaroid::built-with :linkage-space)
  (if (symbolp name) name (sb-int:find-fdefn name))
  #-#.(polaroid::built-with :linkage-space)
  (sb-int:find-fdefn name))

(defun cell-name (cell)
  (if (symbolp cell) cell (sb-kernel:fdefn-name cell)))

(defun cell-function (cell)
  "The function in CELL, or NIL.  For a macro's name, here as in SBCL, that
is a function that says the name is a macro's."
  (sb-kernel:fdefn-fun cell))

(defun set-cell-function (cell function)
  "Put FUNCTION in CELL, and nothing else: none of what defining a function
does besides."
  #+#.(polaroid::built-with :linkage-space)
  (sb-int:fset cell function)
  #-#.(polaroid::built-with :linkage-space)
  (setf (sb-kernel:fdefn-fun cell) function))

(defun cell-makunbound (cell)
  "Leave CELL with no function, and nothing else about its name changed."
  #+#.(polaroid::built-with :linkage-space)
  (sb-int:fset cell 0)
  #-#.(polaroid::built-with :linkage-space)
  (sb-kernel:fdefn-makunbound cell))

(defun all-cells ()
  "Every cell in the heap that could hold a function."
  (let ((cells '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (or (= widetag sb-vm:fdefn-widetag)
                 #+#.(polaroid::built-with :linkage-space)
                 (and (= widetag sb-vm:symbol-widetag)
                      object
                      (sb-kernel:fdefn-fun object)))
         (push object cells)))
     :all)
    cells))

(defun symbol-function-holder (symbol)
  "What stands between SYMBOL and its function in the heap, or NIL if the
symbol names no function: its cell, or where there is none the function."
  #+#.(polaroid::built-with :linkage-space)
  (sb-kernel:fdefn-fun symbol)
  #-#.(polaroid::built-with :linkage-space)
  (sb-int:find-fdefn symbol))

;;;; What code calls, where SBCL does not say.
;;;;
;;;; The integer a piece of x86-64 code carries leaves out the names SBCL
;;;; takes to be permanent: every function of COMMON-LISP, and the exported
;;;; ones of sixteen of its own packages.  In an ordinary image a package
;;;; holds each of those for good, so that nobody need be told who calls
;;;; them.  Shaking takes the packages' hold away for the length of a
;;;; collection, and what is then held by nothing is dropped: MAPCAR, to
;;;; the collector, has no callers.  Its entry in the table would be wiped,
;;;; handed to the next function defined, and every call to MAPCAR would
;;;; land there.
;;;;
;;;; So before an image is shaken the machine code of every function in it
;;;; is read for the calls it makes, and the integer is filled in.  There
;;;; are five ways a call or a reference to an entry is written, each ending
;;;; in a 32-bit field:
;;;;
;;;;   FF 15 / FF 25         call or jump through the entry, located from
;;;;                         the instruction: code that does not move
;;;;   8D /r                 the address of the entry, located the same way
;;;;   FF 90 / FF A0         call or jump through the entry, located from
;;;;                         the table's start, which the instruction before
;;;;                         has loaded: code that can move
;;;;   8D /r                 the address of the entry, located the same way
;;;;   E8 / E9               call or jump straight to a function, past the
;;;;                         table: the assembly routines do
;;;;
;;;; Bytes that look like one of these and are not would name an entry that
;;;; nothing calls from there, and keep a function for nothing; that is
;;;; harmless and, with four bytes to get right, rare.  The other mistake is
;;;; not harmless: a way of calling that this does not know.  What SBCL does
;;;; record is the check on that.  The first time through, when the lists
;;;; are still as SBCL made them, every call it lists has to be among the
;;;; calls found here, in every piece of code, or delivery stops.

#+#.(polaroid::built-with :linkage-space)
(progn

(defun linkage-table-start ()
  (sb-sys:sap-int
   (sb-alien:extern-alien "linkage_space" sb-sys:system-area-pointer)))

(defun linkage-table-count ()
  "How many of the table's entries have been given out; entry 0 never is."
  (sb-alien:extern-alien "linkage_table_count" sb-alien:int))

(defun linkage-name (index)
  "The cell whose function entry INDEX of the table leads to, or NIL if the
entry is free."
  (let ((name (sb-vm::linkage-addr->name index :index)))
    (and name (not (eql name 0)) name)))

(defun direct-entries ()
  "A table from the address of a function's first instruction to the indices
of the entries that hold it.  The entry of a name with no function, or with
one that is not plain code, holds the address of an assembly routine that
deals with that; those are left out, being nobody's function."
  (let* ((entries (make-hash-table))
         (table (sb-sys:int-sap (linkage-table-start)))
         (routines sb-fasl:*assembler-routines*)
         (routines-start (sb-sys:sap-int (sb-kernel:code-instructions routines)))
         (routines-end (+ routines-start (sb-kernel:%code-text-size routines))))
    (loop for index from 1 below (linkage-table-count)
          do (let ((entry (sb-sys:sap-ref-word table (* 8 index))))
               (unless (or (zerop entry) (<= routines-start entry routines-end))
                 (push index (gethash entry entries)))))
    entries))

(defun called-indices (code start count entries)
  "The indices of the table's entries that CODE's instructions refer to.
START is where the table starts and COUNT how many entries it has; ENTRIES is
what DIRECT-ENTRIES made, or NIL to leave calls past the table out."
  (declare (optimize speed)
           (type (unsigned-byte 62) start)
           (type (unsigned-byte 30) count))
  (sb-sys:with-pinned-objects (code)
    (let* ((text (sb-kernel:code-instructions code))
           (address (sb-sys:sap-int text))
           (size (sb-kernel:%code-text-size code))
           (end (+ start (* 8 count)))
           (found '()))
      (declare (type (unsigned-byte 62) address end)
               (type (unsigned-byte 30) size))
      (flet ((byte-at (offset)
               (sb-sys:sap-ref-8 text offset))
             (from-here (at)
               ;; The field holds how far the entry is from its own end.
               (let ((target (+ address at 4 (sb-sys:signed-sap-ref-32 text at))))
                 (when (and (< start target end) (zerop (logand target 7)))
                   (pushnew (ash (- target start) -3) found))))
             (from-start (at)
               ;; The field holds how far the entry is from the table's start.
               (let ((offset (sb-sys:sap-ref-32 text at)))
                 (when (and (< 0 offset (* 8 count)) (zerop (logand offset 7)))
                   (pushnew (ash offset -3) found)))))
        (declare (inline byte-at))
        ;; AT is where a field would start; the bytes before it say whether
        ;; one does.
        (loop for at of-type (unsigned-byte 30) from 2 to (- size 4)
              do (let ((one (byte-at (- at 1)))
                       (two (byte-at (- at 2))))
                   (cond ((= two #xFF)
                          (cond ((or (= one #x15) (= one #x25))
                                 (from-here at))
                                ((and (or (= one #x90) (= one #xA0))
                                      (>= at 7)
                                      ;; after MOV RAX, [R12+n]
                                      (= (byte-at (- at 6)) #x8B)
                                      (= (byte-at (- at 5)) #x44)
                                      (= (byte-at (- at 4)) #x24))
                                 (from-start at))))
                         ((= two #x8D)
                          (cond ((= (logand one #xC7) #x05)
                                 (from-here at))
                                ;; LEA r, [r+n], after MOV r, [R12+n]
                                ((and (member one '(#x80 #x89 #x92 #x9B #xAD #xB6 #xBF))
                                      (>= at 8)
                                      (= (byte-at (- at 7)) #x8B)
                                      (= (logand (byte-at (- at 6)) #xC7) #x44)
                                      (= (byte-at (- at 5)) #x24))
                                 (from-start at)))))
                   (when (and entries (or (= one #xE8) (= one #xE9)))
                     (let ((target (+ address at 4 (sb-sys:signed-sap-ref-32 text at))))
                       ;; A function may call another of the same piece of
                       ;; code so, and that needs no name.
                       (unless (<= address target (+ address size))
                         (dolist (index (gethash target entries))
                           (pushnew index found))))))))
      found)))

(defun all-code ()
  (let ((code '()))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore size))
       (when (= widetag sb-vm:code-header-widetag)
         (push object code)))
     :all)
    code))

(defun assembly-routine-callees ()
  "The symbols that name the functions SBCL's assembly routines jump or call
straight to.  The routines for arithmetic on numbers of any kind do: what
they cannot do in a few instructions they leave to a function, and they
reach it by its address, through no entry of the table and no name.  Nothing
in the heap says that the routine for negating needs %NEGATE; some of these
functions have no other caller, and a name with no caller has no entry
either, for RECORD-CALLS to find it by.  So these are for keeping outright."
  (let* ((routines sb-fasl:*assembler-routines*)
         (text (sb-kernel:code-instructions routines))
         (address (sb-sys:sap-int text))
         (size (sb-kernel:%code-text-size routines))
         (starts (make-hash-table))
         (symbols '()))
    ;; Where each named function's instructions start.
    (dolist (cell (all-cells))
      (let ((function (cell-function cell))
            (symbol (let ((name (cell-name cell)))
                      (cond ((symbolp name) name)
                            ((and (consp name) (consp (cdr name)) (symbolp (cadr name)))
                             (cadr name))))))
        (when (and symbol (sb-kernel:simple-fun-p function))
          (push symbol
                (gethash (+ (- (sb-kernel:get-lisp-obj-address function)
                               sb-vm:fun-pointer-lowtag)
                            (* sb-vm:simple-fun-insts-offset sb-vm:n-word-bytes))
                         starts)))))
    (sb-sys:with-pinned-objects (routines)
      (loop for at from 1 to (- size 4)
            do (let ((one (sb-sys:sap-ref-8 text (- at 1))))
                 ;; CALL and JMP, and a jump on a condition.
                 (when (or (= one #xE8) (= one #xE9)
                           (and (>= at 2)
                                (= (logand one #xF0) #x80)
                                (= (sb-sys:sap-ref-8 text (- at 2)) #x0F)))
                   (let ((target (+ address at 4 (sb-sys:signed-sap-ref-32 text at))))
                     (unless (<= address target (+ address size))
                       (dolist (symbol (gethash target starts))
                         (pushnew symbol symbols))))))))
    symbols))

(defvar *call-forms-checked* nil
  "True once RECORD-CALLS has checked what it finds against what SBCL
records.  Afterwards the lists are no longer all SBCL's.")

) ; linkage space

(defun record-calls ()
  "Have every piece of code in the image say what it calls, as described
above, so that a collection finds it.  To be called before an image is
shaken, after the last code to be made has been.  Returns how many calls were
added, to how many pieces of code; where code already says what it calls,
none to none."
  #-#.(polaroid::built-with :linkage-space)
  (values 0 0)
  #+#.(polaroid::built-with :linkage-space)
  (let ((start (linkage-table-start))
        (count (linkage-table-count))
        (entries (direct-entries))
        (check (not *call-forms-checked*))
        (added 0)
        (changed 0))
    (dolist (code (all-code))
      (let ((packed (sb-vm::%code-fixups code)))
        (multiple-value-bind (recorded absolute relative)
            (sb-c:unpack-code-fixup-locs packed)
          (unless (eql packed (sb-c:pack-code-fixup-locs recorded absolute relative))
            (error "This SBCL packs what code calls in a way polaroid does not ~
                    know, and it cannot shake the image."))
          (let* ((seen (called-indices code start count entries))
                 (unseen (and check (set-difference recorded seen)))
                 ;; An index nothing is at is some bytes that only looked
                 ;; like a call.
                 (new (remove-if-not #'linkage-name
                                     (set-difference seen recorded))))
            (when unseen
              (error "SBCL records that ~s calls ~s, and polaroid finds no such ~
                      call in its machine code.  This SBCL writes calls in a ~
                      way polaroid does not know, so it cannot tell what the ~
                      image's code calls, and cannot shake it."
                     code (mapcar #'linkage-name unseen)))
            (when new
              (incf changed)
              (incf added (length new))
              (setf (sb-vm::%code-fixups code)
                    (sb-c:pack-code-fixup-locs (append new recorded)
                                               absolute relative)))))))
    (setf *call-forms-checked* t)
    (values added changed)))

(defun called-cells (code)
  "The cells of the functions CODE calls by name."
  #-#.(polaroid::built-with :linkage-space)
  (loop for index from sb-vm:code-constants-offset
          below (sb-kernel:code-header-words code)
        for constant = (sb-kernel:code-header-ref code index)
        when (sb-kernel:fdefn-p constant)
          collect constant)
  #+#.(polaroid::built-with :linkage-space)
  (let ((indices (union (sb-c:unpack-code-fixup-locs (sb-vm::%code-fixups code))
                        (called-indices code (linkage-table-start)
                                        (linkage-table-count) nil))))
    (loop for index in indices
          for cell = (linkage-name index)
          when cell collect cell)))
