;;;; Deliver cleek (https://github.com/ynadji/cleek), shaken.
;;;;
;;;;   cd ~/code/cleek && OUT=/path/to/cleek sbcl --non-interactive --load .../examples/cleek.lisp
;;;;
;;;; cleek reads, compiles and loads Lisp at run time (-x, -m and its common
;;;; filters file), so what a filter may call has to be named here: nothing in
;;;; the image refers to a function the user has yet to type.  The lists match
;;;; the ones cleek's deliver.lisp gives LispWorks.
;;;;
;;;; Environment:
;;;;   OUT                    where to write the executable (required)
;;;;   CLEEK_SHAKE=0          save the image as it is, for a reference to compare with
;;;;   CLEEK_KEEP_DEBUGGER=0  an error outside -n exits instead of offering
;;;;                          DROP-LINE and KEEP-LINE
;;;;   CLEEK_FUNCTION_NAMES=1 keep function names for backtraces (about 3.5MB)
;;;;   CLEEK_CHARACTER_NAMES=1  keep the Unicode name of every character
;;;;   CLEEK_COMPILER=0       leave the compiler out; for the cleek branch that
;;;;                          builds its filters from closures
;;;;   CLEEK_CENSUS=1         print what the shaken image is made of
;;;;   CLEEK_EXPLAIN=...      a list for DELIVER's :EXPLAIN, instead of saving

(defparameter *out*
  (or (uiop:getenv "OUT") (error "Set OUT to where the executable should go.")))

;;; The cleek in the current directory, which need not be the checkout ASDF
;;; would find by itself.  The central registry is searched first.
(when (probe-file "cleek.asd")
  (push (uiop:getcwd) asdf:*central-registry*))
(asdf:load-system :cleek)
(format t "~&; cleek from ~a~%" (asdf:system-source-directory :cleek))
(asdf:load-asd (merge-pathnames "polaroid.asd"
                                (uiop:pathname-parent-directory-pathname
                                 (uiop:pathname-directory-pathname *load-truename*))))
(asdf:load-system :polaroid)

;;; --non-interactive disables the debugger; cleek leans on it to let the
;;; user choose a restart when a line cannot be processed.
(if (equal (uiop:getenv "CLEEK_KEEP_DEBUGGER") "0")
    (sb-ext:disable-debugger)
    (sb-ext:enable-debugger))

(defparameter *filter-packages*
  '("STR" "CL-PPCRE" "NETADDR" "LOCAL-TIME" "ALEXANDRIA" "COM.INUOE.JZON"
    "CL-DNS" "CL-TLD" "SPLIT-SEQUENCE")
  "Packages whose exported functions a filter or mutator may call.")

(defun toplevel ()
  ;; What ASDF's program-op does with an entry point's value.
  (sb-ext:exit :code (if (cleek:main) 0 1)))

(if (equal (uiop:getenv "CLEEK_SHAKE") "0")
    (sb-ext:save-lisp-and-die *out* :executable t :toplevel #'toplevel
                                    :save-runtime-options t)
    (polaroid:deliver
     *out* #'toplevel
     ;; Filters are read in the CLEEK package and may use any of it.
     :keep-packages '("CLEEK")
     :keep-externals (cons "COMMON-LISP" *filter-packages*)
     ;; IRONCLAD:MAKE-HMAC finds its digest with FIND-SYMBOL.
     :keep-symbols (list (find-symbol "SHA256" "IRONCLAD"))
     :debug-info (if (equal (uiop:getenv "CLEEK_FUNCTION_NAMES") "1") :strings :none)
     ;; Zeek logs are UTF-8.
     :external-formats '()
     ;; Nothing in cleek goes by a character's Unicode name.  (In a regex,
     ;; \\N{...} asks cl-unicode, which has its own.)
     :character-names (equal (uiop:getenv "CLEEK_CHARACTER_NAMES") "1")
     ;; Unicode character names and the public suffix list: read from data
     ;; files, pure ASCII, and never modified.
     :base-strings '("CL-UNICODE" "CL-TLD")
     :compiler (not (equal (uiop:getenv "CLEEK_COMPILER") "0"))
     ;; Filters read structures through their accessors.
     :structure-info nil
     :census (uiop:getenv "CLEEK_CENSUS")
     :explain (let ((explain (uiop:getenv "CLEEK_EXPLAIN")))
                (and explain (read-from-string explain)))
     :verbose t))
