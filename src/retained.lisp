(in-package :polaroid)

;;;; What holds the most.  The census says what an image is made of and
;;;; :EXPLAIN gives one chain of references to one thing.  Neither says where
;;;; to cut.  This does: it takes the heap as a graph, with the links that
;;;; shaking treats as bookkeeping left out, and works out for every object
;;;; how many bytes are reachable only through it.  An object's retained size
;;;; is what the image would lose if that object were gone.
;;;;
;;;; That is the dominator tree of the graph: A dominates B when every path
;;;; from a root to B passes through A.  What it cannot show is something
;;;; held two ways at once, which no single cut frees and which is charged to
;;;; whatever the two ways have in common, in the end the root.  For that,
;;;; POLAROID_ASSUME names things to count as already gone, and the tree is
;;;; computed over what is left; POLAROID_WHAT_IF tries further sets of cuts
;;;; and prints what each would free.

(deftype index-vector () '(simple-array (unsigned-byte 32) (*)))

(defconstant +no-node+ #xFFFFFFFF)

(defun clos-present-p ()
  "False in an image delivered with :CLOS NIL, where this report still has
to run."
  (typep (fdefinition 'print-object) 'generic-function))

(defun snapshot-heap ()
  "Every object in the heap, in a vector, and how many there are.  Nothing
here walks the heap with a function that allocates: the walk and the
allocator would be working the same pages."
  ;; Start from a heap with nothing half-allocated in it and none of the
  ;; earlier reports' garbage.
  (sb-ext:gc :full t)
  (let ((count 0))
    (sb-vm:map-allocated-objects
     (lambda (object widetag size)
       (declare (ignore object widetag size))
       (incf count))
     :all)
    (let ((objects (make-array (+ count 65536) :initial-element 0))
          (fill 0))
      (sb-vm:map-allocated-objects
       (lambda (object widetag size)
         (declare (ignore widetag size))
         (when (and (< fill (length objects)) (not (eq object objects)))
           (setf (svref objects fill) object)
           (incf fill)))
       :all)
      (values objects fill))))

(defun bookkeeping-links (objects count)
  "A table from an object to the references it makes only by way of keeping
a record: :ALL, or a list of the things referred to.  These are the links
shaking cuts before it collects, so an object held by nothing else is one
shaking would drop.  OBJECTS are the first COUNT elements of a snapshot.

The second value is a table of references that are made on an object's
behalf by a weak table: a table weak on its keys holds each value for as long
as the key lives, which comes to the key holding the value."
  (let ((links (make-hash-table :test 'eq))
        (behalf (make-hash-table :test 'eq))
        (locations (make-hash-table :test 'eq)))
    (flet ((all (object)
             (when object
               (setf (gethash object links) :all)))
           (some-of (object &rest referents)
             (setf (gethash object links)
                   (append (remove nil referents)
                           (let ((already (gethash object links)))
                             (and (listp already) already))))))
      ;; A package lists its symbols.
      (dolist (package (list-all-packages))
        (all (sb-impl::symtbl-cells (sb-impl::package-internal-symbols package)))
        (all (sb-impl::symtbl-cells (sb-impl::package-external-symbols package))))
      ;; One table lists every function cell with a list for a name.
      (all (car sb-impl::*fdefns*))
      ;; Where calls go through a table, another lists whose each entry is.
      #+#.(polaroid::built-with :linkage-space)
      (sb-int:dovector (names sb-vm::*linkage-name-map*)
        (unless (eql names 0)
          (all names)))
      ;; CLOS interns its tables of slot names.
      (when (clos-present-p)
        (all (sb-impl::hash-table-pairs sb-pcl::*pv-tables*))
        (all (sb-impl::hss-cells (sb-impl::hashset-storage sb-pcl::*slot-name-lists*))))
      (dotimes (index count)
        (let ((object (svref objects index)))
          (cond ((sb-ext:weak-pointer-p object)
                 (all object))
                ((not (sb-kernel:%instancep object)))
                ((hash-table-p object)
                 (let ((weakness (sb-ext:hash-table-weakness object)))
                   (when weakness
                     (all (sb-impl::hash-table-pairs object))
                     (maphash (lambda (key value)
                                (when (member weakness '(:key :key-or-value))
                                  (push value (gethash key behalf)))
                                (when (member weakness '(:value :key-or-value))
                                  (push key (gethash value behalf))))
                              object))))
                ;; A classoid lists its subclasses,
                ((typep object 'sb-kernel:classoid)
                 (some-of object (sb-kernel:classoid-subclasses object)))
                ;; and a class its subclasses and the methods specialized on
                ;; it.  Where those slots are depends on the kind of class.
                ((and (typep object 'class) (clos-present-p))
                 (let* ((metaclass (class-of object))
                        (where (or (gethash metaclass locations)
                                   (setf (gethash metaclass locations)
                                         (list (slot-location object 'sb-pcl::direct-subclasses)
                                               (slot-location object 'sb-pcl::direct-methods)))))
                        (slots (sb-pcl::std-instance-slots object)))
                   (some-of slots
                            (svref slots (first where))
                            (svref slots (second where)))))))))
    (values links behalf)))

(defun designated-objects (designators)
  "The objects DESIGNATORS name.  Each is (PACKAGE NAME) for a symbol,
(:FUNCTION PACKAGE NAME) for its function cell, (:VALUE PACKAGE NAME) for
its value, (:CLASS PACKAGE NAME) for the class it names,
(:FUNCTIONS-OF PACKAGE) for the function cell of every symbol of a package,
or (:MACROS) for every macro's expander."
  (loop for designator in designators
        for kind = (if (keywordp (first designator)) (first designator) :symbol)
        for (package name) = (if (keywordp (first designator)) (rest designator) designator)
        for symbol = (and package name (find-package package) (find-symbol name package))
        append (case kind
                 (:functions-of
                  (let ((cells '()) (home (find-package package)))
                    (when home
                      (do-symbols (symbol home)
                        (when (eq (symbol-package symbol) home)
                          (let ((cell (symbol-function-holder symbol)))
                            (when cell (push cell cells))))))
                    cells))
                 (:macros
                  (let ((expanders '()))
                    (do-all-symbols (symbol)
                      (let ((expander (macro-function symbol)))
                        (when expander (push expander expanders))))
                    expanders))
                 (t
                  (let ((object (and symbol
                                     (ecase kind
                                       (:symbol symbol)
                                       (:function (symbol-function-holder symbol))
                                       (:value (and (boundp symbol) (symbol-value symbol)))
                                       (:class (and (clos-present-p)
                                                    (find-class symbol nil)))))))
                    (cond (object (list object))
                          (t (format t "~&; nothing is designated by ~s~%" designator)
                             '())))))))

(defstruct (heap-graph (:conc-name graph-))
  (objects #() :type simple-vector)
  (count 0 :type fixnum)                ; of objects; the root is node COUNT
  (index nil)                           ; object -> node
  (sizes nil)
  (start nil)                           ; a node's edges are EDGES[START[v]..START[v+1])
  (edges nil))

(defun build-heap-graph (roots &key (symbols-hold-functions t))
  "The heap as a graph, bookkeeping links left out.  ROOTS are objects to
count as held from outside, besides everything in static space.  Without
SYMBOLS-HOLD-FUNCTIONS a symbol does not hold the function it names, so that
a function is reached only from what calls it or holds it as an object."
  (multiple-value-bind (objects count) (snapshot-heap)
    (multiple-value-bind (links behalf) (bookkeeping-links objects count)
      (let* ((index (make-hash-table :test 'eq :size (+ count (floor count 8))))
             (sizes (make-array (1+ count) :element-type '(unsigned-byte 32) :initial-element 0))
             (start (make-array (+ count 2) :element-type '(unsigned-byte 32) :initial-element 0))
             (edges (make-array (* 4 count) :element-type '(unsigned-byte 32)
                                            :adjustable t :fill-pointer 0))
             (root-nodes '()))
        (dotimes (node count)
          (let ((object (svref objects node)))
            (setf (gethash object index) node)
            ;; A reference to a function compiled into a component is a
            ;; reference to the component.
            (when (typep object 'sb-kernel:code-component)
              (dotimes (entry (sb-kernel:code-n-entries object))
                (setf (gethash (sb-kernel:%code-entry-point object entry) index) node)))))
        (flet ((edge (referent ignored)
                 (when (heap-object-p referent)
                   (unless (member referent ignored :test #'eq)
                     (let ((to (gethash referent index)))
                       (when to
                         (vector-push-extend to edges)))))))
          (dotimes (node count)
            (let* ((object (svref objects node))
                   (address (sb-kernel:get-lisp-obj-address object))
                   (ignored (gethash object links)))
              (setf (aref sizes node) (object-size object)
                    (aref start node) (fill-pointer edges))
              (when (or (< sb-vm:static-space-start address *static-space-end*)
                        #+#.(polaroid::built-having "STATIC-CODE-SPACE-START" "SB-VM")
                        (< sb-vm:static-code-space-start address
                           sb-vm:static-code-space-end))
                (push node root-nodes))
              (cond ((eq ignored :all))
                    ((and (sb-kernel:funcallable-instance-p object)
                          (not (typep object 'sb-mop:funcallable-standard-object)))
                     ;; A funcallable structure.  Its slots are read here and
                     ;; looked up at once, with no collection in between: one
                     ;; that held a raw word would be a pointer to nowhere
                     ;; for as long as anything kept it.
                     (sb-sys:without-gcing
                       (edge (sb-kernel:%fun-layout object) ignored)
                       (edge (sb-kernel:%funcallable-instance-fun object) ignored)
                       (loop for slot from 0
                               to (- (sb-kernel:get-closure-length object)
                                     sb-vm:funcallable-instance-info-offset)
                             do (edge (sb-kernel:%funcallable-instance-info object slot)
                                      ignored))))
                    (t
                     (dolist (referent (referenced-objects object))
                       (edge referent ignored))
                     ;; A symbol names a function through a cell of its
                     ;; own, or holds it.
                     (when (and symbols-hold-functions (symbolp object) object)
                       (let ((holder (symbol-function-holder object)))
                         (when holder (edge holder ignored))))
                     ;; Code holds the names it calls through the table.
                     #+#.(polaroid::built-with :linkage-space)
                     (when (typep object 'sb-kernel:code-component)
                       (dolist (cell (called-cells object))
                         (edge cell ignored)))))
              (dolist (referent (gethash object behalf))
                (edge referent ignored)))))
        (dolist (root roots)
          (let ((node (gethash root index)))
            (when node (push node root-nodes))))
        ;; The root itself, after every object.
        (setf (aref start count) (fill-pointer edges))
        (dolist (node root-nodes)
          (vector-push-extend node edges))
        (setf (aref start (1+ count)) (fill-pointer edges))
        (make-heap-graph :objects objects :count count :index index :sizes sizes
                         :start start
                         :edges (coerce edges 'index-vector))))))

(defun postorder (graph blocked)
  "Walk GRAPH depth first from the root, never entering a node whose bit in
BLOCKED is set.  Returns the nodes in postorder, each node's place in that
order or +NO-NODE+ if it was not reached, and how many were."
  (declare (optimize speed))
  (let* ((count (1+ (the fixnum (graph-count graph))))
         (start (graph-start graph))
         (edges (graph-edges graph))
         (number (make-array count :element-type '(unsigned-byte 32) :initial-element +no-node+))
         (order (make-array count :element-type '(unsigned-byte 32) :initial-element 0))
         (cursor (make-array count :element-type '(unsigned-byte 32) :initial-element 0))
         (stack (make-array count :element-type '(unsigned-byte 32) :initial-element 0))
         (entered (make-array count :element-type 'bit :initial-element 0))
         (depth 0)
         (next 0))
    (declare (type index-vector start edges number order cursor stack)
             (type simple-bit-vector entered blocked)
             (type fixnum count depth next))
    (flet ((enter (node)
             (setf (sbit entered node) 1
                   (aref cursor node) (aref start node)
                   (aref stack depth) node)
             (incf depth)))
      (enter (1- count))
      (loop while (plusp depth)
            do (let* ((node (aref stack (1- depth)))
                      (edge (aref cursor node)))
                 (cond ((< edge (aref start (1+ node)))
                        (let ((to (aref edges edge)))
                          (setf (aref cursor node) (1+ edge))
                          (when (and (zerop (sbit entered to))
                                     (zerop (sbit blocked to)))
                            (enter to))))
                       (t
                        (decf depth)
                        (setf (aref number node) next
                              (aref order next) node)
                        (incf next))))))
    (values order number next)))

(defun immediate-dominators (graph order number reached)
  "For each node reached, the nearest node every path to it from the root
passes through (Cooper, Harvey and Kennedy's algorithm)."
  (declare (optimize speed)
           (type index-vector order number)
           (type fixnum reached))
  (let* ((count (1+ (the fixnum (graph-count graph))))
         (start (graph-start graph))
         (edges (graph-edges graph))
         (into (make-array (1+ count) :element-type '(unsigned-byte 32) :initial-element 0))
         (idom (make-array count :element-type '(unsigned-byte 32) :initial-element +no-node+)))
    (declare (type index-vector start edges into idom) (type fixnum count))
    ;; Who refers to each node: the same edges, turned round.
    (dotimes (node count)
      (when (/= (aref number node) +no-node+)
        (loop for edge from (aref start node) below (aref start (1+ node))
              do (let ((to (aref edges edge)))
                   (when (/= (aref number to) +no-node+)
                     (incf (aref into (1+ to))))))))
    (dotimes (node count)
      (incf (aref into (1+ node)) (aref into node)))
    (let ((from (make-array (aref into count) :element-type '(unsigned-byte 32)
                                              :initial-element 0))
          (fill (copy-seq into)))
      (declare (type index-vector from fill))
      (dotimes (node count)
        (when (/= (aref number node) +no-node+)
          (loop for edge from (aref start node) below (aref start (1+ node))
                do (let ((to (aref edges edge)))
                     (when (/= (aref number to) +no-node+)
                       (setf (aref from (aref fill to)) node)
                       (incf (aref fill to)))))))
      (let ((root (1- count)))
        (setf (aref idom root) root)
        (flet ((intersect (a b)
                 (declare (type (unsigned-byte 32) a b))
                 (loop until (= a b)
                       do (loop while (< (aref number a) (aref number b))
                                do (setf a (aref idom a)))
                          (loop while (< (aref number b) (aref number a))
                                do (setf b (aref idom b))))
                 a))
          (loop with changed = t
                while changed
                do (setf changed nil)
                   (loop for place of-type fixnum from (- reached 2) downto 0
                         do (let ((node (aref order place))
                                  (new +no-node+))
                              (declare (type (unsigned-byte 32) new))
                              (loop for edge from (aref into node) below (aref into (1+ node))
                                    do (let ((via (aref from edge)))
                                         (when (/= (aref idom via) +no-node+)
                                           (setf new (if (= new +no-node+)
                                                         via
                                                         (intersect via new))))))
                              (when (/= (aref idom node) new)
                                (setf (aref idom node) new
                                      changed t)))))))
      (values idom into from))))

(defun describe-held (object)
  "DESCRIBE-NODE, with a function's name looked up where stripping its debug
info could not reach."
  (flet ((origin (code)
           (let ((origin (and *code-origins* (gethash code *code-origins*))))
             (and origin (cdr origin)))))
    (let ((*print-pretty* nil) (*print-length* 4) (*print-level* 2))
      (cond ((typep object 'sb-kernel:code-component)
             (format nil "code of ~a" (or (origin object) (describe-node object))))
            ((sb-kernel:closurep object)
             (format nil "closure over ~a"
                     (or (origin (sb-kernel:fun-code-header (sb-kernel:%closure-fun object)))
                         (sb-kernel:%fun-name object))))
            ((stringp object)
             (format nil "the string ~s" (subseq object 0 (min 40 (length object)))))
            ((or (typep object 'sb-kernel:classoid) (hash-table-p object) (packagep object))
             (describe-node object))
            ((sb-kernel:funcallable-instance-p object)
             (format nil "a funcallable ~a"
                     (sb-kernel:classoid-name
                      (sb-kernel:layout-classoid (sb-kernel:%fun-layout object)))))
            ((typep object 'sb-kernel:layout)
             (format nil "the layout of ~a"
                     (sb-kernel:classoid-name (sb-kernel:layout-classoid object))))
            ((typep object 'structure-object)
             (format nil "a ~a" (sb-kernel:classoid-name
                                 (sb-kernel:layout-classoid
                                  (sb-kernel:%instance-layout object)))))
            (t (describe-node object))))))

(defun report-freed (graph baseline number title stream)
  "Print what is reached in BASELINE and not in NUMBER, both as POSTORDER
numbers nodes: how much, and whose code."
  (let ((freed 0)
        (objects 0)
        (files (make-hash-table :test 'equal))
        (kinds (make-hash-table :test 'equal)))
    (dotimes (node (graph-count graph))
      (when (and (/= (aref baseline node) +no-node+)
                 (= (aref number node) +no-node+))
        (let* ((object (svref (graph-objects graph) node))
               (size (aref (graph-sizes graph) node))
               (origin (and *code-origins*
                            (typep object 'sb-kernel:code-component)
                            (gethash object *code-origins*))))
          (incf freed size)
          (incf objects)
          (incf (gethash (kind-name (object-kind object (sb-kernel:widetag-of object)))
                         kinds 0)
                size)
          (when origin
            (incf (gethash (car origin) files 0) size)))))
    (format stream "~&~%~a~%  frees ~,2f MB in ~d objects~%" title (/ freed 1e6) objects)
    (flet ((top (table count)
             (loop for (name . size) in (sort (loop for name being the hash-keys of table
                                                      using (hash-value size)
                                                    collect (cons name size))
                                              #'> :key #'cdr)
                   repeat count
                   do (format stream "  ~8,1f KB  ~a~%" (/ size 1e3)
                              (subseq name (max 0 (- (length name) 60)))))))
      (top kinds 8)
      (top files 25))
    freed))

(defun describe-cut (objects)
  (if (> (length objects) 6)
      (format nil "~d objects" (length objects))
      (format nil "~{~a~^, ~}" (mapcar #'describe-held objects))))

(defun block-objects (graph objects)
  (let ((blocked (make-array (1+ (graph-count graph)) :element-type 'bit :initial-element 0)))
    (dolist (object objects blocked)
      (let ((node (gethash object (graph-index graph))))
        (when node
          (setf (sbit blocked node) 1))))))

(defun print-held-tree (graph idom number held stream
                        &key (least 60000) (depth 5) into from)
  "Print the dominator tree, as far as it holds LEAST bytes or more: each
line an object, how much it alone holds, and indented under it the objects
held only through it.  A chain in which each object holds little besides the
next is printed as one line.  Lists and plain vectors are looked through,
not shown: what hangs from one is shown where the list would have been.
Under an object held from several places, a few of them are named."
  (let* ((count (graph-count graph))
         (objects (graph-objects graph))
         (children (make-hash-table)))
    (dotimes (node count)
      (when (and (/= (aref number node) +no-node+)
                 (>= (svref held node) least))
        (push node (gethash (aref idom node) children))))
    (labels ((indent (level)
               (make-string (* 2 level) :initial-element #\Space))
             (plain-p (node)
               (let ((object (svref objects node)))
                 (or (consp object) (simple-vector-p object))))
             (shown-under (node)
               ;; The children of NODE worth a line, largest first, with
               ;; those of any list or vector among them in its place.
               (let ((shown '())
                     (pending (list node)))
                 ;; Not by recursion: a list is as deep as it is long.
                 (loop while pending
                       do (dolist (child (gethash (pop pending) children))
                            (if (plain-p child)
                                (push child pending)
                                (push child shown))))
                 (sort shown #'> :key (lambda (node) (svref held node)))))
             (show (node level)
               ;; Follow the chain down while one child holds nearly all.
               (let ((chain (list node)))
                 (loop
                   (let ((first (first (shown-under (car chain)))))
                     (if (and first
                              (>= (svref held first) (* 0.9 (svref held (car chain)))))
                         (push first chain)
                         (return))))
                 (format stream "~&~7,2f ~a~a~%" (/ (svref held node) 1e6) (indent level)
                         (describe-held (svref objects node)))
                 (dolist (link (rest (reverse chain)))
                   (format stream "        ~a  > ~a~%" (indent level)
                           (describe-held (svref objects link))))
                 (when (and into from (zerop level))
                   ;; Who refers to it, looking back through lists.
                   (let ((holders '()) (seen (list node)) (frontier (list node)))
                     (loop repeat 6
                           while (and frontier (< (length holders) 5))
                           do (let ((next '()))
                                (dolist (target frontier)
                                  (loop for edge from (aref into target)
                                          below (aref into (1+ target))
                                        do (let ((via (aref from edge)))
                                             (unless (or (member via seen) (= via count))
                                               (push via seen)
                                               (if (plain-p via)
                                                   (push via next)
                                                   (pushnew (describe-held (svref objects via))
                                                            holders :test #'string=))))))
                                (setf frontier next)))
                     (when holders
                       (format stream "        ~a  from: ~{~a~^; ~}~%" (indent level)
                               (subseq holders 0 (min 5 (length holders)))))))
                 (when (< level depth)
                   (dolist (child (shown-under (car chain)))
                     (show child (1+ level)))))))
      (format stream "~&~%held MB  what, with what it alone holds under it~%")
      (dolist (node (shown-under count))
        (show node 0)))))

(defun report-entries (graph member-p title stream &key (top 40) into from)
  "Print the ways into the objects of GRAPH that MEMBER-P is true of: each
object that is not one of them, that is reached from the roots without going
through one, and that refers to one.  For a web of objects that refer to
each other, these are the threads it still hangs by."
  (let* ((count (graph-count graph))
         (objects (graph-objects graph))
         (start (graph-start graph))
         (edges (graph-edges graph))
         (inside (make-array (1+ count) :element-type 'bit :initial-element 0))
         (tally (make-hash-table :test 'equal))
         (members 0))
    (dotimes (node count)
      (when (funcall member-p (svref objects node))
        (setf (sbit inside node) 1)
        (incf members)))
    (multiple-value-bind (order number) (postorder graph inside)
      (declare (ignore order))
      (dotimes (node count)
        (when (and (/= (aref number node) +no-node+)
                   (loop for edge from (aref start node) below (aref start (1+ node))
                           thereis (= 1 (sbit inside (aref edges edge)))))
          (let* ((object (svref objects node))
                 (inner (loop for edge from (aref start node) below (aref start (1+ node))
                              when (= 1 (sbit inside (aref edges edge)))
                                return (svref objects (aref edges edge))))
                 (holder (and (or (consp object) (simple-vector-p object))
                              into from
                              ;; What a list hangs from says more than that
                              ;; it is a list.
                              (let ((at node))
                                (loop repeat 40
                                      do (let ((up (loop for edge from (aref into at)
                                                           below (aref into (1+ at))
                                                         for via = (aref from edge)
                                                         when (and (/= via count)
                                                                   (/= (aref number via) +no-node+))
                                                           return via)))
                                           (unless up (return nil))
                                           (setf at up)
                                           (let ((candidate (svref objects at)))
                                             (unless (or (consp candidate)
                                                         (simple-vector-p candidate))
                                               (return candidate)))))))))
            (incf (gethash (format nil "~a~@[ (in ~a)~] -> ~a" (describe-held object)
                                   (and holder (describe-held holder))
                                   (describe-held inner))
                           tally 0))))))
    (format stream "~&~%~a (~d objects) are entered from~%" title members)
    (loop for (what . times) in (sort (loop for what being the hash-keys of tally
                                              using (hash-value times)
                                            collect (cons what times))
                                      #'> :key #'cdr)
          repeat top
          do (format stream "  ~5d  ~a~%" times (subseq what 0 (min 150 (length what)))))))

(defun retained (roots &key (stream *standard-output*))
  "Print the objects that alone hold the most of the image, largest first,
with what each is held through.  ROOTS are the objects the image is kept
for: its top-level function and the symbols kept by name.

POLAROID_ASSUME is a list of designators, as for DESIGNATED-OBJECTS, of
things to count as gone.  POLAROID_WHAT_IF is a list of such lists; for each,
what would go with it is printed."
  (let* ((environment (lambda (name)
                        (let ((text (sb-ext:posix-getenv name)))
                          (and text (let ((*package* (find-package :keyword)))
                                      (read-from-string text))))))
         (assumed (designated-objects (funcall environment "POLAROID_ASSUME")))
         (scenarios (funcall environment "POLAROID_WHAT_IF"))
         (graph (build-heap-graph
                 roots
                 :symbols-hold-functions (not (sb-ext:posix-getenv "POLAROID_CALLS_ONLY"))))
         (count (graph-count graph))
         (sizes (graph-sizes graph))
         (unblocked (block-objects graph '())))
    (multiple-value-bind (whole-order whole-number) (postorder graph unblocked)
      (declare (ignore whole-order))
      ;; How well does the graph account for the image?  What it does not
      ;; reach is polaroid, this report's own garbage, and whatever the
      ;; model has wrong.
      (let ((reached 0) (missed 0) (kinds (make-hash-table :test 'equal)))
        (dotimes (node count)
          (if (/= (aref whole-number node) +no-node+)
              (incf reached (aref sizes node))
              (let ((object (svref (graph-objects graph) node)))
                (incf missed (aref sizes node))
                (incf (gethash (kind-name (object-kind object (sb-kernel:widetag-of object)))
                               kinds 0)
                      (aref sizes node)))))
        (format stream "~&~%what holds the most~%  ~,2f MB reached from the roots, ~
                        ~,2f MB not (polaroid, this report, and what it has wrong):~%"
                (/ reached 1e6) (/ missed 1e6))
        (loop for (kind . size) in (sort (loop for kind being the hash-keys of kinds
                                                 using (hash-value size)
                                               collect (cons kind size))
                                         #'> :key #'cdr)
              repeat 6
              do (format stream "  ~8,1f KB  ~a~%" (/ size 1e3) kind))
        (when (sb-ext:posix-getenv "POLAROID_NOT_REACHED")
          (let ((files (make-hash-table :test 'equal)))
            (dotimes (node count)
              (when (= (aref whole-number node) +no-node+)
                (let* ((object (svref (graph-objects graph) node))
                       (origin (and *code-origins*
                                    (typep object 'sb-kernel:code-component)
                                    (gethash object *code-origins*))))
                  (when origin
                    (incf (gethash (car origin) files 0) (aref sizes node))))))
            (format stream "  code not reached, by file:~%")
            (loop for (file . size) in (sort (loop for file being the hash-keys of files
                                                     using (hash-value size)
                                                   collect (cons file size))
                                             #'> :key #'cdr)
                  repeat 25
                  do (format stream "  ~8,1f KB  ~a~%" (/ size 1e3) file)))))
      (let ((blocked (block-objects graph assumed)))
        (multiple-value-bind (order number reached) (postorder graph blocked)
          (when assumed
            (report-freed graph whole-number number
                          (format nil "assuming gone: ~a" (describe-cut assumed))
                          stream))
          (multiple-value-bind (idom into from)
              (immediate-dominators graph order number reached)
           (let ((held (make-array (1+ count) :initial-element 0)))
            (dotimes (node (1+ count))
              (setf (svref held node) (aref sizes node)))
            ;; Postorder puts everything a node dominates before it.
            (loop for place from 0 below (1- reached)
                  do (let ((node (aref order place)))
                       (incf (svref held (aref idom node)) (svref held node))))
            (print-held-tree graph idom number held stream :into into :from from)
            ;; POLAROID_HOLDERS_OF=CLOS asks what still refers to CLOS's
            ;; objects, for an image they were meant to be gone from.
            (when (equal (sb-ext:posix-getenv "POLAROID_HOLDERS_OF") "CLOS")
              (report-entries
               graph
               (lambda (object)
                 (flet ((from-clos-p (function)
                          (let ((origin (and *code-origins*
                                             (gethash (sb-kernel:fun-code-header function)
                                                      *code-origins*))))
                            (and origin (search "SRC;PCL;" (car origin)))))
                        (clos-name-p (name)
                          (and (symbolp name)
                               (symbol-package name)
                               (string= (package-name (symbol-package name)) "SB-PCL")
                               ;; Effective methods are what frozen generic
                               ;; functions are made of.
                               (not (member (symbol-name name)
                                            '("FAST-METHOD-CALL" "METHOD-CALL"
                                              "CONSTANT-FAST-METHOD-CALL" "SLOT-INFO")
                                            :test #'string=)))))
                   (cond ((typep object 'standard-object))
                         ((sb-kernel:funcallable-instance-p object)
                          (clos-name-p (sb-kernel:classoid-name
                                        (sb-kernel:layout-classoid
                                         (sb-kernel:%fun-layout object)))))
                         ((sb-kernel:closurep object)
                          (from-clos-p (sb-kernel:%closure-fun object)))
                         ((sb-kernel:%instancep object)
                          (clos-name-p (sb-kernel:classoid-name
                                        (sb-kernel:layout-classoid
                                         (sb-kernel:%instance-layout object))))))))
               "CLOS's objects" stream :into into :from from))
            (dolist (scenario scenarios)
              (let* ((cut (designated-objects scenario))
                     (blocked (block-objects graph (append assumed cut))))
                (multiple-value-bind (cut-order cut-number) (postorder graph blocked)
                  (declare (ignore cut-order))
                  (report-freed graph number cut-number
                                (format nil "what if these went too: ~s~%  (~a)"
                                        scenario (describe-cut cut))
                                stream)))))))))))
