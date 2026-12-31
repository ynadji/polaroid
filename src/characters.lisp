(in-package :polaroid)

;;;; CHAR-NAME knows the Unicode name of every character, and NAME-CHAR and
;;;; the #\\ reader syntax accept them all: a megabyte of tables in code that
;;;; no program can be shown not to call.  A program that does not need
;;;; #\\GREEK_SMALL_LETTER_ALPHA can have the two functions replaced by ones
;;;; that know the names below U+A0 and call everything else by its code
;;;; point, U3B1, which is what SBCL itself does for a character with no
;;;; name, and what LispWorks does for all of them.

(defvar *short-char-names* nil
  "A vector of the name of each character below U+A0.")

(defvar *short-char-aliases* nil
  "An alist from each name NAME-CHAR is to accept to its character.")

(defparameter *other-char-names*
  '("Null" "Bell" "Backspace" "Tab" "Newline" "Linefeed" "Page" "Return"
    "Escape" "Altmode" "Space" "Rubout" "Delete" "Nul" "Bel" "Bs" "Ht" "Lf"
    "Nl" "Ff" "Cr" "Esc" "Sp" "Del")
  "Names besides the ones CHAR-NAME returns that NAME-CHAR may know for a
character below U+A0.  Each is kept if it does.")

(defun short-char-name (character)
  (let ((code (char-code character)))
    (if (< code (length *short-char-names*))
        (svref *short-char-names* code)
        (coerce (format nil "U~X" code) 'simple-base-string))))

(defun short-name-char (name)
  (let* ((string (string name))
         (length (length string)))
    (when (>= length 2)
      (or (and (char-equal (char string 0) #\U)
               (let ((start (if (char= (char string 1) #\+) 2 1)))
                 (and (> length start)
                      (digit-char-p (char string start) 16)
                      (multiple-value-bind (code end)
                          (parse-integer string :start start :radix 16 :junk-allowed t)
                        (and code
                             (= end length)
                             (< code char-code-limit)
                             (code-char code))))))
          (cdr (assoc string *short-char-aliases* :test #'string-equal))))))

(defun forget-character-names ()
  "Replace CHAR-NAME and NAME-CHAR by versions that know only the names of
the characters below U+A0.  Returns the number of names they know."
  (let ((names (make-array #xA0))
        (aliases '()))
    (dotimes (code #xA0)
      (let ((name (coerce (char-name (code-char code)) 'simple-base-string)))
        (setf (svref names code) name)
        (push (cons name (code-char code)) aliases)))
    (dolist (name *other-char-names*)
      (let ((character (name-char name)))
        (when (and character
                   (< (char-code character) #xA0)
                   (not (assoc name aliases :test #'string-equal)))
          (push (cons (coerce name 'simple-base-string) character) aliases))))
    (setf *short-char-names* names
          *short-char-aliases* (nreverse aliases))
    (sb-ext:without-package-locks
      (setf (fdefinition 'char-name) #'short-char-name
            (fdefinition 'name-char) #'short-name-char))
    (length *short-char-aliases*)))
