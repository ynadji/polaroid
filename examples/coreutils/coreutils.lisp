;;;; A handful of the Unix core utilities in one program, in plain Common
;;;; Lisp: no libraries, and nothing of the implementation's but how to find
;;;; the command line, open the standard streams and exit.  It exists to be
;;;; delivered, by polaroid and by LispWorks, and the two compared.
;;;;
;;;; Called as `lcu NAME ARGUMENT...', or through a link named for a tool,
;;;; it does what the tool of that name does.  Text is read and written as
;;;; Latin-1, a character a byte, so that what goes in comes out whatever it
;;;; was; comparisons are of bytes, as under LC_ALL=C.

(defpackage :coreutils
  (:use :common-lisp)
  (:export #:main #:*tools*))

(in-package :coreutils)

;;;; The implementation's part.

(defun command-line ()
  #+sbcl sb-ext:*posix-argv*
  #+lispworks sys:*line-arguments-list*)

(defun leave (status)
  #+sbcl (sb-ext:exit :code status :abort t)
  #+lispworks (lw:quit :status status :ignore-errors-p t))

(defparameter *bytes*
  #+sbcl :latin-1
  #+lispworks '(:latin-1 :eol-style :lf)
  "The external format in which a character is a byte and nothing else.")

(defun standard-stream (direction)
  #+sbcl (ecase direction
           (:input (sb-sys:make-fd-stream 0 :input t :buffering :full
                                            :external-format *bytes*))
           (:output (sb-sys:make-fd-stream 1 :output t :buffering :full
                                             :external-format *bytes*)))
  ;; One stream serves both ways.  Opening /dev/stdin and /dev/stdout as
  ;; files works for pipes and not for everything standard output can be.
  #+lispworks (progn
                (setf (stream-external-format *terminal-io*) *bytes*)
                (ecase direction
                  ((:input :output) *terminal-io*))))

(defun error-stream ()
  "Where complaints go.  A delivered LispWorks program has *ERROR-OUTPUT* on
standard output."
  #+sbcl *error-output*
  #+lispworks (sys:make-stderr-stream))

;;;; What the tools share.

(defvar *in*)
(defvar *out*)
(defvar *err*)
(defvar *name* "lcu")

(define-condition failure (error)
  ((message :initarg :message :reader failure-message))
  (:report (lambda (condition stream)
             (write-string (failure-message condition) stream))))

(defun fail (control &rest arguments)
  (error 'failure :message (apply #'format nil control arguments)))

(defun call-with-input (name function)
  "Call FUNCTION on a stream reading the file NAME, or standard input for -."
  (if (string= name "-")
      (funcall function *in*)
      (let ((stream (open name :external-format *bytes* :if-does-not-exist nil)))
        (unless stream
          (fail "~a: No such file or directory" name))
        (unwind-protect (funcall function stream)
          (close stream)))))

(defun map-inputs (names function)
  "Call FUNCTION on a stream for each of NAMES, or on standard input if
there are none."
  (dolist (name (or names '("-")))
    (call-with-input name function)))

(defun map-lines (names function)
  "Call FUNCTION on each line of the inputs NAMES, without its newline."
  (map-inputs names
              (lambda (stream)
                (loop for line = (read-line stream nil)
                      while line
                      do (funcall function line)))))

(defun all-lines (names)
  (let ((lines '()))
    (map-lines names (lambda (line) (push line lines)))
    (nreverse lines)))

(defun put-line (line)
  (write-string line *out*)
  (write-char #\Newline *out*))

(defun parse-count (text what)
  (or (ignore-errors (parse-integer text))
      (fail "invalid ~a: ~a" what text)))

(defun take-options (arguments spec)
  "Split ARGUMENTS into options and operands.  SPEC is a string of option
letters, each followed by a colon if it takes a value.  Returns an alist of
(LETTER . VALUE-OR-T) and the operands.  -- ends the options, and so does
the first argument that is not one."
  (let ((options '()))
    (loop
      (let ((argument (first arguments)))
        (cond ((or (null argument)
                   (< (length argument) 2)
                   (char/= (char argument 0) #\-))
               (return))
              ((string= argument "--")
               (pop arguments)
               (return))
              (t
               (pop arguments)
               (loop for index from 1 below (length argument)
                     do (let* ((letter (char argument index))
                               (place (position letter spec)))
                          (unless place
                            (fail "illegal option -- ~a" letter))
                          (cond ((and (< (1+ place) (length spec))
                                      (char= (char spec (1+ place)) #\:))
                                 ;; The value is the rest of this argument
                                 ;; or all of the next.
                                 (push (cons letter
                                             (if (< (1+ index) (length argument))
                                                 (subseq argument (1+ index))
                                                 (or (pop arguments)
                                                     (fail "option requires an argument -- ~a"
                                                           letter))))
                                       options)
                                 (return))
                                (t (push (cons letter t) options)))))))))
    (values options arguments)))

(defun option (options letter)
  (cdr (assoc letter options)))

;;;; The tools.  Each takes its arguments and returns its exit status, or
;;;; nothing for success.

(defvar *tools* '()
  "An alist of tool name and function.")

(defmacro define-tool (name (arguments) &body body)
  ;; The function is not called NAME: SORT is taken.
  (let ((function (intern (format nil "~a-TOOL" name))))
    `(progn
       (defun ,function (,arguments) ,@body)
       (pushnew (cons ,(string-downcase name) ',function) *tools*
                :test #'equal :key #'car))))

(defun copy-stream (stream)
  (let ((buffer (make-string 65536)))
    (loop for end = (read-sequence buffer stream)
          while (plusp end)
          do (write-string buffer *out* :end end))))

(define-tool cat (arguments)
  (multiple-value-bind (options names) (take-options arguments "n")
    (if (option options #\n)
        (let ((number 0))
          (map-lines names (lambda (line)
                             (format *out* "~6d~c" (incf number) #\Tab)
                             (put-line line))))
        (map-inputs names #'copy-stream))))

(define-tool tee (arguments)
  (multiple-value-bind (options names) (take-options arguments "a")
    (let ((files (mapcar (lambda (name)
                           (open name :direction :output :external-format *bytes*
                                      :if-exists (if (option options #\a) :append :supersede)
                                      :if-does-not-exist :create))
                         names))
          (buffer (make-string 65536)))
      (unwind-protect
           (loop for end = (read-sequence buffer *in*)
                 while (plusp end)
                 do (write-string buffer *out* :end end)
                    (dolist (file files)
                      (write-string buffer file :end end)))
        (mapc #'close files)))))

(define-tool wc (arguments)
  (multiple-value-bind (options names) (take-options arguments "lwc")
    (let* ((all (null options))
           (show-lines (or all (option options #\l)))
           (show-words (or all (option options #\w)))
           (show-bytes (or all (option options #\c)))
           (totals (list 0 0 0))
           (buffer (make-string 65536)))
      (flet ((report (lines words bytes name)
               (when show-lines (format *out* " ~7d" lines))
               (when show-words (format *out* " ~7d" words))
               (when show-bytes (format *out* " ~7d" bytes))
               (when name (format *out* " ~a" name))
               (terpri *out*)))
        (dolist (name (or names '("-")))
          (let ((lines 0) (words 0) (bytes 0) (in-word nil))
            (call-with-input
             name
             (lambda (stream)
               (loop for end = (read-sequence buffer stream)
                     while (plusp end)
                     do (incf bytes end)
                        (dotimes (index end)
                          (let ((char (schar buffer index)))
                            (when (char= char #\Newline)
                              (incf lines))
                            (cond ((member char '(#\Space #\Newline #\Tab #\Return
                                                  #\Page #.(code-char 11)))
                                   (setf in-word nil))
                                  ((not in-word)
                                   (setf in-word t)
                                   (incf words))))))))
            (report lines words bytes (and names name))
            (mapl (lambda (total count) (incf (car total) (car count)))
                  totals (list lines words bytes))))
        (when (rest names)
          (report (first totals) (second totals) (third totals) "total"))))))

(defun line-count (options)
  (let ((text (option options #\n)))
    (if text (parse-count text "line count") 10)))

(define-tool head (arguments)
  (multiple-value-bind (options names) (take-options arguments "n:")
    (let ((count (line-count options))
          (several (rest names))
          (first t))
      (dolist (name (or names '("-")))
        (when several
          (format *out* "~:[~%~;~]==> ~a <==~%" first name)
          (setf first nil))
        (call-with-input
         name
         (lambda (stream)
           (loop repeat count
                 do (multiple-value-bind (line missing-newline) (read-line stream nil)
                      (unless line (return))
                      (write-string line *out*)
                      (unless missing-newline
                        (write-char #\Newline *out*))))))))))

(define-tool tail (arguments)
  (multiple-value-bind (options names) (take-options arguments "n:")
    (let ((count (line-count options)))
      ;; A ring of the last COUNT lines seen.
      (let ((ring (make-array (max count 1) :initial-element nil))
            (seen 0))
        (map-lines names (lambda (line)
                           (setf (svref ring (mod seen (length ring))) line)
                           (incf seen)))
        (when (plusp count)
          (loop for index from (max 0 (- seen count)) below seen
                do (put-line (svref ring (mod index (length ring))))))))))

(defun leading-number (line)
  "The number LINE starts with, as sort -n reads it: optional blanks, an
optional minus, digits and a fraction.  Zero if there is none."
  (let ((index (or (position-if-not (lambda (char) (member char '(#\Space #\Tab))) line)
                   (length line)))
        (sign 1)
        (value 0))
    (when (and (< index (length line)) (char= (char line index) #\-))
      (setf sign -1)
      (incf index))
    (loop while (and (< index (length line)) (digit-char-p (char line index)))
          do (setf value (+ (* value 10) (digit-char-p (char line index))))
             (incf index))
    (when (and (< index (length line)) (char= (char line index) #\.))
      (incf index)
      (loop with scale = 1/10
            while (and (< index (length line)) (digit-char-p (char line index)))
            do (incf value (* scale (digit-char-p (char line index))))
               (setf scale (/ scale 10))
               (incf index)))
    (* sign value)))

(define-tool sort (arguments)
  (multiple-value-bind (options names) (take-options arguments "rnu")
    (let* ((numeric (option options #\n))
           (before (if numeric
                       (lambda (a b)
                         (let ((x (leading-number a)) (y (leading-number b)))
                           (or (< x y) (and (= x y) (string< a b)))))
                       #'string<))
           (lines (stable-sort (all-lines names)
                               (if (option options #\r)
                                   (lambda (a b) (funcall before b a))
                                   before)))
           (same (if numeric
                     (lambda (a b) (= (leading-number a) (leading-number b)))
                     #'string=))
           (previous nil)
           (started nil))
      (dolist (line lines)
        (unless (and (option options #\u) started (funcall same line previous))
          (put-line line))
        (setf previous line
              started t)))))

(define-tool uniq (arguments)
  (multiple-value-bind (options names) (take-options arguments "cd")
    (let ((previous nil) (count 0))
      (flet ((flush ()
               (when (and previous
                          (or (not (option options #\d)) (> count 1)))
                 (when (option options #\c)
                   (format *out* "~4d " count))
                 (put-line previous))))
        (map-lines (and names (list (first names)))
                   (lambda (line)
                     (cond ((and previous (string= line previous))
                            (incf count))
                           (t
                            (flush)
                            (setf previous line
                                  count 1)))))
        (flush)))))

(defun parse-ranges (text)
  "A list of (FIRST . LAST), counting from one, LAST possibly NIL for the
end of the line, from a list such as 1,3-5,7-."
  (let ((ranges '()) (start 0))
    (loop
      (let* ((comma (position #\, text :start start))
             (item (subseq text start comma))
             (dash (position #\- item)))
        (when (zerop (length item))
          (fail "illegal list value"))
        (push (cond ((null dash)
                     (let ((n (parse-count item "list value")))
                       (cons n n)))
                    (t
                     (cons (if (zerop dash) 1 (parse-count (subseq item 0 dash) "list value"))
                           (if (= dash (1- (length item)))
                               nil
                               (parse-count (subseq item (1+ dash)) "list value")))))
              ranges)
        (unless comma (return))
        (setf start (1+ comma))))
    (nreverse ranges)))

(defun selected-p (position ranges)
  (some (lambda (range)
          (and (>= position (car range))
               (or (null (cdr range)) (<= position (cdr range)))))
        ranges))

(define-tool cut (arguments)
  (multiple-value-bind (options names) (take-options arguments "d:f:c:s")
    (let ((fields (option options #\f))
          (characters (option options #\c))
          (delimiter (let ((text (option options #\d)))
                       (if text (char text 0) #\Tab))))
      (cond (characters
             (let ((ranges (parse-ranges characters)))
               (map-lines names
                          (lambda (line)
                            (dotimes (index (length line))
                              (when (selected-p (1+ index) ranges)
                                (write-char (char line index) *out*)))
                            (terpri *out*)))))
            (fields
             (let ((ranges (parse-ranges fields)))
               (map-lines
                names
                (lambda (line)
                  (if (not (find delimiter line))
                      (unless (option options #\s)
                        (put-line line))
                      (let ((start 0) (field 1) (first t))
                        (loop
                          (let ((end (position delimiter line :start start)))
                            (when (selected-p field ranges)
                              (unless first (write-char delimiter *out*))
                              (write-string line *out* :start start :end end)
                              (setf first nil))
                            (unless end (return))
                            (setf start (1+ end))
                            (incf field)))
                        (terpri *out*)))))))
            (t (fail "usage: cut -c list [file ...] | cut -f list [-s] [-d delim] [file ...]"))))))

(defun expand-set (text)
  "The characters of a tr set, in order: ranges such as a-z opened out and
the escapes \\n, \\t and \\\\ read."
  (let ((characters '()) (index 0))
    (flet ((next ()
             (let ((char (char text index)))
               (incf index)
               (if (and (char= char #\\) (< index (length text)))
                   (let ((escaped (char text index)))
                     (incf index)
                     (case escaped
                       (#\n #\Newline)
                       (#\t #\Tab)
                       (#\r #\Return)
                       (t escaped)))
                   char))))
      (loop while (< index (length text))
            do (let ((first (next)))
                 (cond ((and (< (1+ index) (length text))
                             (char= (char text index) #\-))
                        (incf index)
                        (let ((last (next)))
                          (loop for code from (char-code first) to (char-code last)
                                do (push (code-char code) characters))))
                       (t (push first characters))))))
    (coerce (nreverse characters) 'string)))

(define-tool tr (arguments)
  (multiple-value-bind (options sets) (take-options arguments "d")
    (let ((table (make-array 256 :initial-element nil))
          (buffer (make-string 65536)))
      (dotimes (code 256)
        (setf (svref table code) (code-char code)))
      (cond ((option options #\d)
             (unless (= (length sets) 1)
               (fail "usage: tr -d string1"))
             (loop for char across (expand-set (first sets))
                   do (setf (svref table (char-code char)) nil)))
            (t
             (unless (= (length sets) 2)
               (fail "usage: tr string1 string2"))
             (let ((from (expand-set (first sets)))
                   (to (expand-set (second sets))))
               (when (zerop (length to))
                 (fail "empty string2"))
               ;; A short second set is padded with its last character.
               (loop for char across from
                     for index from 0
                     do (setf (svref table (char-code char))
                              (char to (min index (1- (length to)))))))))
      (loop for end = (read-sequence buffer *in*)
            while (plusp end)
            do (dotimes (index end)
                 (let ((char (svref table (char-code (schar buffer index)))))
                   (when char
                     (write-char char *out*))))))))

(define-tool seq (arguments)
  (let ((numbers (mapcar (lambda (text) (parse-count text "number")) arguments)))
    (multiple-value-bind (first step last)
        (ecase (length numbers)
          (1 (values 1 1 (first numbers)))
          (2 (values (first numbers) 1 (second numbers)))
          (3 (values (first numbers) (second numbers) (third numbers))))
      (when (zerop step)
        (fail "zero increment"))
      (if (plusp step)
          (loop for n from first to last by step
                do (format *out* "~d~%" n))
          (loop for n from first downto last by (- step)
                do (format *out* "~d~%" n))))))

(defun strip-slashes (path)
  (let ((end (position #\/ path :test #'char/= :from-end t)))
    (if end (subseq path 0 (1+ end)) (if (plusp (length path)) "/" ""))))

(define-tool basename (arguments)
  (unless (<= 1 (length arguments) 2)
    (fail "usage: basename string [suffix]"))
  (let* ((path (strip-slashes (first arguments)))
         (slash (position #\/ path :from-end t))
         (name (if (and slash (> (length path) 1)) (subseq path (1+ slash)) path))
         (suffix (second arguments)))
    (when (and suffix
               (> (length name) (length suffix))
               (string= suffix name :start2 (- (length name) (length suffix))))
      (setf name (subseq name 0 (- (length name) (length suffix)))))
    (put-line name)))

(define-tool dirname (arguments)
  (unless (= (length arguments) 1)
    (fail "usage: dirname string"))
  (let* ((path (strip-slashes (first arguments)))
         (slash (position #\/ path :from-end t)))
    (put-line (cond ((null slash) ".")
                    ((zerop slash) "/")
                    (t (strip-slashes (subseq path 0 slash)))))))

(define-tool echo (arguments)
  (let ((newline t))
    (when (equal (first arguments) "-n")
      (pop arguments)
      (setf newline nil))
    (loop for (argument . more) on arguments
          do (write-string argument *out*)
             (when more (write-char #\Space *out*)))
    (when newline (terpri *out*))))

(define-tool nl (arguments)
  (let ((number 0))
    (map-lines arguments
               (lambda (line)
                 (if (zerop (length line))
                     ;; A line without a number gets the blanks and the
                     ;; separator all the same.
                     (format *out* "      ~c~%" #\Tab)
                     (progn
                       (format *out* "~6d~c" (incf number) #\Tab)
                       (put-line line)))))))

(define-tool rev (arguments)
  (map-lines arguments (lambda (line) (put-line (reverse line)))))

(define-tool grep (arguments)
  (multiple-value-bind (options operands) (take-options arguments "vcniF")
    (unless operands
      (fail "usage: grep [-cinvF] pattern [file ...]"))
    (let* ((pattern (first operands))
           (names (rest operands))
           (test (if (option options #\i) #'char-equal #'char=))
           (several (rest names))
           (matched nil))
      (dolist (name (or names '("-")))
        (let ((count 0) (number 0))
          (call-with-input
           name
           (lambda (stream)
             (loop for line = (read-line stream nil)
                   while line
                   do (incf number)
                      (when (if (search pattern line :test test)
                                (not (option options #\v))
                                (option options #\v))
                        (incf count)
                        (setf matched t)
                        (unless (option options #\c)
                          (when several (format *out* "~a:" name))
                          (when (option options #\n) (format *out* "~d:" number))
                          (put-line line))))))
          (when (option options #\c)
            (when several (format *out* "~a:" name))
            (format *out* "~d~%" count))))
      (if matched 0 1))))

(define-tool true (arguments)
  (declare (ignore arguments))
  0)

(define-tool false (arguments)
  (declare (ignore arguments))
  1)

;;;; Finding the tool and running it.

(defun file-name (path)
  (let ((slash (position #\/ path :from-end t)))
    (if slash (subseq path (1+ slash)) path)))

(defun run (name arguments)
  "Run the tool NAME on ARGUMENTS and return its exit status."
  (let ((tool (cdr (assoc name *tools* :test #'string=)))
        (*name* name))
    (cond ((null tool)
           (format *err* "lcu: ~a: no such tool; there are:~%~{  ~a~%~}"
                   name (sort (mapcar #'car *tools*) #'string<))
           2)
          (t
           (handler-case
               (let ((status (funcall tool arguments)))
                 (finish-output *out*)
                 (if (integerp status) status 0))
             (failure (condition)
               (ignore-errors (finish-output *out*))
               (format *err* "~a: ~a~%" name condition)
               (ignore-errors (finish-output *err*))
               1)
             ;; Whoever was reading has stopped: nothing to say.
             (stream-error ()
               1))))))

(defun main ()
  (let* ((line (command-line))
         (called-as (file-name (first line)))
         (arguments (rest line))
         (*in* (standard-stream :input))
         (*out* (standard-stream :output))
         (*err* (error-stream)))
    (leave
     (cond ((assoc called-as *tools* :test #'string=)
            (run called-as arguments))
           ((null arguments)
            (format *err* "usage: lcu tool [argument ...]~%")
            2)
           (t (run (first arguments) (rest arguments)))))))
