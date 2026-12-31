#!/usr/bin/env python3
"""Black-box conformance suite for a cleek binary.

Runs the same command lines against a CANDIDATE binary (a delivered LispWorks
image or a shaken SBCL image) and, optionally, a REFERENCE binary built by the
same implementation with nothing removed.  A case passes when

  * its absolute expectations hold (row counts taken from cleek's tests.lisp
    and README), and
  * its normalized output matches the reference's, where a reference is given.

Outputs are only ever compared within one implementation: SBCL and LispWorks
legitimately differ in JSON key order and in the debugger's user interface.

Usage:
  cleek_suite.py CANDIDATE [--ref REFERENCE] [--impl sbcl|lw]
                 [--cleek-dir DIR] [-k SUBSTRING] [-v] [--bench]
"""

import argparse
import json
import os
import re
import select
import subprocess
import sys
import tempfile
import time

TIMEOUT = 60

# --------------------------------------------------------------------------
# Case table
# --------------------------------------------------------------------------
#
# Each case is a dict:
#   name     unique id
#   args     argv after the binary; "{zeek}", "{json}", "{aux}", "{tmp}" and
#            "{out}" are substituted
#   stdin    optional text fed on stdin (default: /dev/null)
#   stdin_file  optional path whose contents are fed on stdin
#   interact (prompt_regex, reply): each time the regex matches the end of
#            what the process has printed, send reply
#   rows     expected number of non-"#" lines in the result
#   cmp      how to compare with the reference:
#              "exact"  normalized stdout must be identical (default)
#              "shape"  same row count and same number of fields per row
#                       (for anonip!, whose permutation is fixed per build)
#              "exit"   only the exit status must agree
#              "none"   no comparison
#   from_out read the result from the -o file instead of stdout
#   impl     only run for this implementation
#   stdout   the case is about writing to stdout; never reroute it via -o
#   optional a failure is reported but does not fail the run
#   differs_from  path; the result must NOT equal this file's data rows

CASES = []


def case(name, args, **kw):
    kw["name"] = name
    kw["args"] = args
    kw.setdefault("cmp", "exact")
    CASES.append(kw)


LOGS = ["analyzer", "conn", "dns", "files", "http", "packet_filter", "quic",
        "ssh", "ssl", "weird"]

# --- cat and format conversion -------------------------------------------
for infmt in ("zeek", "json"):
    for log in LOGS:
        path = "{%s}/%s.log" % (infmt, log)
        case("cat/%s/%s" % (infmt, log), [path])
        for outfmt in ("zeek", "json"):
            case("convert/%s-%s/%s" % (infmt, outfmt, log), ["-f", outfmt, path])

case("cat/stdin", [], stdin_file="{zeek}/ssh.log", rows=2, stdout=True)
case("cat/stdout-zeek", ["{zeek}/conn.log"], rows=481, stdout=True)
case("cat/stdout-filter", ["-x", '(string= @proto "tcp")', "{zeek}/conn.log"], rows=390, stdout=True)
case("cat/stdin-json", ["-f", "zeek"], stdin_file="{json}/dns.log", rows=25)
case("cat/multi", ["{zeek}/ssh.log", "{zeek}/ssh.log"], rows=4)
case("cat/output-file", ["-o", "{out}", "{zeek}/conn.log"], rows=481, from_out=True)
case("cli/help", ["--help"])
case("cli/version", ["--version"])
case("cli/bad-option", ["--no-such-option"], cmp="exit")
case("cli/missing-file", ["{tmp}/does-not-exist.log"], cmp="exit")

# --- filters (tests.lisp: filters) ---------------------------------------
case("filter/line-any/zeek", ["-f", "zeek", "-x", "(~ #?/.*/ LINE)", "{zeek}/conn.log"], rows=481)
case("filter/line-any/json", ["-f", "json", "-x", "(~ #?/.*/ LINE)", "{json}/conn.log"], rows=481)
case("filter/line-regex/zeek", ["-x", r'(~ "tcp.*?SF\\s\\w" LINE)', "{zeek}/conn.log"], rows=15)
case("filter/line-regex-interpol/zeek", ["-x", r"(~ #?/tcp.*?SF\s\w/ LINE)", "{zeek}/conn.log"], rows=15)
case("filter/line-regex/json", ["-x", r'(~ "tcp.*?SF\"," LINE)', "{json}/conn.log"], rows=15)
case("filter/string=/zeek", ["-x", '(string= @direction "INBOUND")', "{zeek}/ssh.log"], rows=1)
case("filter/string=/json", ["-x", '(string= @direction "INBOUND")', "{json}/ssh.log"], rows=1)
case("filter/ip-syntax/zeek", ["-x", '(contains? #.#I"71.127.52.0/24" #I,@r_h)', "{zeek}/ssh.log"], rows=1)
case("filter/ip-syntax/json", ["-x", '(contains? #.#I"71.127.52.0/24" #I,@r_h)', "{json}/ssh.log"], rows=1)
CONN_STATE = ('(and (c? \'("SF" "SHR") @conn_state) (string= @proto "tcp") '
              '(or (plusp %sorig_bytes) (plusp %sresp_bytes)))')
case("filter/conn-state/zeek", ["-x", CONN_STATE % ("@@", "@@"), "{zeek}/conn.log"], rows=7)
case("filter/conn-state/json-raw", ["-x", CONN_STATE % ("@", "@"), "{json}/conn.log"], rows=7)
case("filter/conn-state/json-parsed", ["-x", CONN_STATE % ("@@", "@@"), "{json}/conn.log"], rows=7)
case("filter/vector-contains/zeek", ["-x", '(c? @@answers "54.204.130.107")', "{zeek}/dns.log"], rows=2)
case("filter/vector-contains/json", ["-x", '(c? @@answers "54.204.130.107")', "{json}/dns.log"], rows=2)
case("filter/bool-column/zeek", ["-x", "@@ra", "{zeek}/dns.log"], rows=11)
case("filter/bool-column/json", ["-x", "@@ra", "{json}/dns.log"], rows=11)
case("filter/ts-epoch", ["-x", "(ts<= (ts 1623187713) @@ts (ts 1623187714))", "{zeek}/conn.log"], rows=6)
case("filter/ts-epoch-frac", ["-x", "(ts<= (ts 1623187713.511287) @@ts (ts 1623187714.507970))", "{zeek}/conn.log"], rows=6)
case("filter/ts-iso", ["-x", '(ts< (ts "2021-06-08T17:28:33-0400") @@ts (ts "2021-06-08T17:28:35-0400"))', "{zeek}/conn.log"], rows=13)
case("filter/common/zeek", ["-x", '(and (string= @proto "tcp") productive?)', "{zeek}/conn.log"], rows=150)
case("filter/common/json", ["-x", '(and (string= @proto "tcp") productive?)', "{json}/conn.log"], rows=150)
ROUTES = ('(and (<= @@r_p 1024) (s/= @proto "icmp") productive? '
          '(public? @@o_h) (private? @@r_h))')
case("filter/routes/zeek", ["-x", ROUTES, "{zeek}/conn.log"], rows=1)
case("filter/routes/json", ["-x", ROUTES, "{json}/conn.log"], rows=1)

# --- README examples ------------------------------------------------------
case("readme/line-inbound", ["-x", '(~ "INBOUND" LINE)', "{zeek}/ssh.log"], rows=1)
case("readme/interpol", ["-x", r"(~ #?/140\..*?\s+\d+\s+71\.127/ LINE)", "{zeek}/ssh.log"], rows=1)
case("readme/double-escape", ["-x", r'(~ "140\\..*?\\s+\\d+\\s+71\\.127" LINE)', "{zeek}/ssh.log"], rows=1)
case("readme/str-starts-with", ["-x", '(str:starts-with? "C4" @uid)', "{zeek}/ssh.log"], rows=1)
# Unicode properties and named characters in regexes come from cl-unicode's
# tables, which only a regex compiled at run time ever reaches.
case("regex/unicode-property", ["-x", r'(~ "^\\p{Lu}\\p{Ll}" @uid)', "{zeek}/dns.log"], rows=13)
case("regex/named-character", ["-x", r"(~ #?/\N{LATIN CAPITAL LETTER C}s/ @uid)", "{zeek}/dns.log"], rows=1)
case("readme/regex-column", ["-x", "(~ #?/^C4/ @uid)", "{zeek}/ssh.log"], rows=1)
case("readme/and-string=", ["-x", '(and (string= "A" @qtype_name) (string= "NXDOMAIN" @rcode_name))', "{zeek}/dns.log"], rows=2)
case("readme/numeric", ["-x", "(and (> @@id.resp_p 53) (zerop @@trans_id) @@rcode_name)", "{zeek}/dns.log"], rows=2)
case("readme/rotatef", ["-m", "(rotatef @id.orig_h @id.resp_h)", "-x", '(string/= @id.orig_h "8.8.8.8")', "{zeek}/dns.log"], rows=11)
case("readme/setf-tld", ["-m", '(setf @tld (first (last (str:split "." @query))))', "{zeek}/dns.log"], rows=25)

# --- mutators (tests.lisp: mutators) --------------------------------------
ANON1 = "(anonip! @o_h) (hash! @uid)"
ANON2 = "(anonip! @o_h @r_h) (hash! @uid @proto)"
for name, fmt, mut, src in [
        ("json-json-1", "json", ANON1, "json"),
        ("json-json-2", "json", ANON2, "json"),
        ("json-zeek-2", "zeek", ANON2, "json"),
        ("zeek-zeek-1", "zeek", ANON1, "zeek"),
        ("zeek-zeek-2", "zeek", ANON2, "zeek"),
        ("zeek-json-2", "json", ANON2, "zeek")]:
    case("mutate/anon/" + name, ["-f", fmt, "-m", mut, "{%s}/dns.log" % src],
         rows=25, cmp="shape", differs_from="{%s}/dns.log" % src)
# hash! alone is deterministic (keyed SHA-256), so it can be compared exactly.
case("mutate/hash/zeek", ["-m", "(hash! @uid @proto)", "{zeek}/dns.log"], rows=25)
case("mutate/hash/json", ["-m", "(hash! @uid @proto)", "{json}/dns.log"], rows=25)
case("mutate/hash-typed", ["-m", "(setf @h (hash @@id.orig_h) @p (hash @@id.resp_p))", "{zeek}/dns.log"], rows=25)
case("mutate/anoncidr", ["-m", '(setf @net (anoncidr "10.20.30.0/24"))', "{zeek}/ssh.log"], rows=2, cmp="shape")
E2LD = "(setf @e2ld (e2ld @query) @tld (tld @query))"
for fmt in ("json", "zeek"):
    case("mutate/e2ld-com/" + fmt, ["-m", E2LD, "-x", '(string= @tld "com")', "{%s}/dns.log" % fmt], rows=15)
    case("mutate/e2ld-local/" + fmt, ["-m", E2LD, "-x", '(string= @tld "local")', "{%s}/dns.log" % fmt], rows=6)
    case("mutate/total-bytes-1/" + fmt,
         ["-m", "(setf @total_bytes (+ @@orig_bytes @@resp_bytes))",
          "-x", '(and (= 1 @total_bytes) (string= @proto "tcp"))', "{%s}/conn.log" % fmt], rows=46)
    case("mutate/total-bytes-plus/" + fmt,
         ["-m", "(setf @total_bytes (+ @@orig_bytes @@resp_bytes))",
          "-x", '(and (plusp @total_bytes) (string= @proto "tcp"))', "{%s}/conn.log" % fmt], rows=224)
case("mutate/total-bytes-1-or/json",
     ["-m", "(setf @total_bytes (+ (or @orig_bytes 0) (or @resp_bytes 0)))",
      "-x", '(and (= 1 @total_bytes) (string= @proto "tcp"))', "{json}/conn.log"], rows=46)
case("mutate/total-bytes-plus-or/json",
     ["-m", "(setf @total_bytes (+ (or @orig_bytes 0) (or @resp_bytes 0)))",
      "-x", '(and (plusp @total_bytes) (string= @proto "tcp"))', "{json}/conn.log"], rows=224)
case("mutate/anno",
     ["-m", '(setf @orig_label (anno @o_h #.#I"192.168.0.0/16" "192.168" ".127.52." "string-contains" '
            '\'("fe80::1462:3ff9:fd68:b0fc") "list-contains" t "unknown"))', "{zeek}/dns.log"], rows=25)
case("mutate/common-domain-parts",
     ["-m", "domain-parts",
      "-x", '(or (string= @query_tld "akamaiedge.net") (string= @query_e2ld "slack.com"))', "{zeek}/dns.log"], rows=6)

# --- filters from file (tests.lisp: filters-from-file) --------------------
for src in ("zeek", "json"):
    for fmt in ("zeek", "json"):
        case("file/dns-trie/%s-%s" % (src, fmt),
             ["-f", fmt, "-x", '(c? (f "{tmp}/queries.txt" :dns) @query)', "{%s}/dns.log" % src], rows=10)
case("file/str-vector", ["-x", '(c? (f "{tmp}/uids.txt") @uid)', "{zeek}/ssh.log"], rows=1)
case("file/str-hash-table", ["-x", '(c? (f "{tmp}/many.txt") @proto)', "{zeek}/conn.log"], rows=390)
case("file/ip-set", ["-x", '(c? #.(f "{tmp}/ips.txt" :ip) @@id.resp_h)', "{zeek}/ssh.log"], rows=1)

# --- error handling (tests.lisp: error-handling) --------------------------
case("error/non-interactive/zeek", ["-n", "-x", "(= @@r_p 22)", "{aux}/bad-ssh.log"], rows=3)
case("error/non-interactive/json", ["-n", "-x", "(= @@r_p 22)", "{aux}/bad-ssh-json.log"], rows=3)
case("error/undefined-function", ["-n", "-x", "(this-function-does-not-exist @uid)", "{zeek}/ssh.log"], rows=0, cmp="shape")
case("error/type-error-dropped", ["-n", "-x", "(plusp @uid)", "{zeek}/ssh.log"], rows=0, cmp="shape")
case("error/no-columns", ["-n", "-x", "(= 1 1)", "{zeek}/ssh.log"], cmp="exit")
# Without -n, cleek enters the debugger and the user picks a restart.  The
# restart menu is the implementation's own, so prompt and keystrokes differ.
# Replies are sent only once a prompt is on screen: SBCL's debugger calls
# CLEAR-INPUT on entry, which throws away anything typed ahead.
SBCL_PROMPT = r"\d+\] $"
LW_PROMPT = r"CLEEK \d+ : \d+ > $"
BAD = ["-o", "{out}", "-x", "(= @@r_p 22)", "{aux}/bad-ssh.log"]
case("error/interactive-drop/sbcl", BAD, interact=(SBCL_PROMPT, "0\n"), rows=3, from_out=True, impl="sbcl")
case("error/interactive-keep/sbcl", BAD, interact=(SBCL_PROMPT, "1\n"), from_out=True, impl="sbcl")
case("error/interactive-drop/lw", BAD, interact=(LW_PROMPT, ":c 1\n"), rows=3, from_out=True, impl="lw")
case("error/interactive-keep/lw", BAD, interact=(LW_PROMPT, ":c 2\n"), from_out=True, impl="lw")

# --- -d and byte mode ------------------------------------------------------
case("debug/compiled-functions",
     ["-d", "-x", '(and (string= @proto "tcp") productive?)', "-m", "(anonip! @o_h)", "{zeek}/conn.log"])
case("byte/cat", ["-B", "{zeek}/conn.log"], rows=481)
case("byte/filter", ["-B", "-x", '(and (string= @proto "tcp") productive?)', "{zeek}/conn.log"], rows=150)
case("byte/filter-typed", ["-B", "-x", ROUTES, "{zeek}/conn.log"], rows=1)
case("byte/mutate", ["-B", "-m", "(hash! @uid)", "-x", '(string= @proto "udp")', "{zeek}/conn.log"])
case("byte/json-falls-back", ["-B", "-f", "json", "{zeek}/ssh.log"], rows=2)
case("byte/multi", ["-B", "{zeek}/ssh.log", "{zeek}/ssh.log"], rows=4)

# --- language breadth ------------------------------------------------------
# A filter is an arbitrary Lisp form, so a shaken image has to keep the
# language, not just the paths cleek itself happens to walk.  These use
# operators that nothing in cleek's own code necessarily references.
BREADTH = [
    ("loop", "(loop for c across @uid thereis (digit-char-p c))"),
    ("loop-collect", "(= 3 (length (loop for x in (str:split \".\" @query) repeat 3 collect x)))"),
    ("format", '(string= (format nil "~a:~d" @proto @@id.resp_p) "udp:53")'),
    ("format-directives", '(search "53" (format nil "~5,\'0d ~x ~b ~o ~r ~@r ~e ~f ~$ ~:d ~{~a~^,~} ~[a~;b~] ~:[n~;y~] ~10a|~10@a|~(~a~)" '
                           '@@id.resp_p 255 5 8 12 4 1.5 2.25 3.5 1000000 (list 1 2) 1 t "l" "r" "UP"))'),
    ("search-subseq", '(and (search "slack" @query) (string= "com" (subseq @query (- (length @query) 3))))'),
    ("string-ops", '(string= (string-upcase (string-trim "." (reverse @proto))) "PDU")'),
    ("char-ops", "(and (alpha-char-p (char @uid 0)) (char= #\\C (char-upcase (char @uid 0))))"),
    ("position-count", "(and (position #\\. @query) (> (count #\\. @query) 1))"),
    ("sequence-fns", '(some (lambda (p) (string= p "com")) (remove-if #\'str:empty? (str:split "." @query)))'),
    ("reduce-map", "(> (reduce #'+ (map 'list #'char-code @uid)) 1500)"),
    ("sort", '(string= "com" (first (sort (str:split "." @query) #\'string<)))'),
    ("coerce-concat", "(> (length (concatenate 'string @uid (coerce (list #\\a #\\b) 'string))) 19)"),
    ("let-flet-labels", "(let ((n @@id.resp_p)) (flet ((dns? (p) (= p 53))) (labels ((f (x) (if (> x 100) (f (- x 100)) x))) (and (dns? n) (= 53 (f 253))))))"),
    ("case-typecase", "(and (case @@id.resp_p ((53 5353) t) (otherwise nil)) (typecase @@id.resp_p (integer t) (t nil)))"),
    ("cond-when-unless", '(cond ((string= @proto "tcp") nil) ((unless (plusp @@id.resp_p) t) nil) (t (when @uid t)))'),
    ("multiple-values", "(multiple-value-bind (q r) (floor @@id.resp_p 10) (and (= q 5) (= r 3)))"),
    ("destructuring", '(destructuring-bind (a &optional b &rest more) (str:split "." @query) (declare (ignorable b more)) (> (length a) 10))'),
    ("handler-case", '(handler-case (progn (parse-integer @uid) nil) (error () (string= @proto "udp")))'),
    ("ignore-errors", '(not (ignore-errors (parse-integer @proto)))'),
    ("restart-unwind", "(block nil (unwind-protect (return (catch 'x (throw 'x (evenp @@id.resp_p)))) nil))"),
    ("hash-table", '(let ((h (make-hash-table :test (quote equal)))) (setf (gethash "udp" h) 1) (incf (gethash "udp" h 0)) (= 2 (gethash @proto h 0)))'),
    ("arrays", "(let ((a (make-array 4 :initial-element 0 :adjustable t :fill-pointer 0))) (vector-push-extend @@id.resp_p a) (= 53 (aref a 0)))"),
    ("lists", "(equal '(1 2 3) (nreverse (list* 3 (append (list 2) (cons 1 nil)))))"),
    ("assoc-member", '(cdr (assoc @proto (quote (("udp" . t) ("tcp" . nil))) :test (function string=)))'),
    ("math", "(and (< 7.2 (sqrt @@id.resp_p) 7.3) (= 2809 (expt @@id.resp_p 2)) (< 3.9 (log @@id.resp_p) 4.0) (= 1 (mod @@id.resp_p 2)) (= 53 (gcd @@id.resp_p 106)))"),
    ("math-float", "(and (= 53.0d0 (float @@id.resp_p 1d0)) (= 27 (round @@id.resp_p 2)) (< 0.39 (sin @@id.resp_p) 0.40) (= 106 (ash @@id.resp_p 1)) (logbitp 0 @@id.resp_p))"),
    ("bignum-ratio", "(and (= (* @@id.resp_p (expt 2 80)) (ash @@id.resp_p 80)) (= 1/2 (/ @@id.resp_p 106)) (rationalp 1/3))"),
    ("complex", "(= 2 (abs (* #c(0 1) (sqrt -4))))"),
    ("symbols-keywords", '(eq :udp (intern (string-upcase @proto) :keyword))'),
    ("read-print", '(equal (read-from-string (prin1-to-string (list 1 "a" :b 2.5))) (list 1 "a" :b 2.5))'),
    ("with-output-to-string", '(string= "udp/53" (with-output-to-string (s) (write-string @proto s) (write-char #\\/ s) (princ @@id.resp_p s)))'),
    ("with-input-from-string", '(= 53 (with-input-from-string (s (princ-to-string @@id.resp_p)) (read s)))'),
    ("pprint", '(search "(1 2 3)" (with-output-to-string (s) (pprint (list 1 2 3) s)))'),
    ("setf-forms", "(let ((l (list 1 2 3)) (x 0)) (setf (car l) 9 (second l) 8) (push 1 l) (incf x 5) (psetf x (car l) (car l) x) (and (= x 1) (= 5 (pop l)) (= 9 (pop l))))"),
    ("dolist-dotimes", "(let ((n 0)) (dolist (p (str:split \".\" @query)) (incf n (length p))) (dotimes (i 3) (decf n)) (> n 20))"),
    ("do-loop", "(do ((i 0 (1+ i)) (acc nil (cons i acc))) ((= i 3) (equal acc '(2 1 0))))"),
    ("defstruct-free-typep", "(and (typep @uid 'string) (typep @@id.resp_p '(integer 0 65535)) (subtypep 'fixnum 'integer))"),
    ("apply-funcall", "(= 106 (apply #'+ (funcall #'list @@id.resp_p @@id.resp_p)))"),
    ("compose-closures", "(funcall (let ((n @@id.resp_p)) (lambda (m) (= n m))) 53)"),
    ("macrolet", "(macrolet ((twice (x) `(* 2 ,x))) (symbol-macrolet ((p @@id.resp_p)) (= 106 (twice p))))"),
    ("make-instance-free-clos", "(and (find-class 'standard-object) (eq (class-of @@id.resp_p) (find-class 'fixnum)))"),
    ("time-fns", "(and (integerp (get-universal-time)) (> (encode-universal-time 0 0 0 1 1 2020 0) 0))"),
    ("pathname-fns", '(string= "log" (pathname-type (merge-pathnames "x.log" "/tmp/")))'),
    ("string-streams-parse", '(= 53 (parse-integer (princ-to-string @@id.resp_p) :radix 10))'),
    ("ppcre-fns", r'(and (ppcre:scan-to-strings "^[a-z-]+" @query) (string= "X" (ppcre:regex-replace-all "\\d+" "12" "X")) (ppcre:split "\\." @query) (ppcre:all-matches "a" @query))'),
    ("ppcre-register", r'(ppcre:register-groups-bind (a b) ("^(\\w+)\\.(\\w+)" @query) (and a b))'),
    ("ppcre-do-matches", r'(let ((n 0)) (ppcre:do-matches-as-strings (m "[aeiou]" @query) (incf n)) (> n 5))'),
    ("str-fns", '(and (str:contains? "slack" @query) (str:ends-with? ".com" @query) (string= "a,b" (str:join "," (list "a" "b"))) (str:upcase @proto) (str:trim " x ") (str:replace-all "." "-" @query))'),
    ("alexandria-fns", "(and (ax:starts-with-subseq \"C\" @uid) (ax:ensure-list 1) (ax:when-let ((x @uid)) x) (ax:if-let ((y @proto)) y) (= 3 (ax:clamp @@id.resp_p 0 3)) (ax:iota 3))"),
    ("local-time-fns", "(and (= 2021 (local-time:timestamp-year @@ts)) (local-time:timestamp< @@ts (local-time:now)) (stringp (local-time:format-timestring nil @@ts)) (local-time:timestamp+ @@ts 1 :hour))"),
    ("netaddr-fns", '(and (na:private? @@id.orig_h) (na:contains? (na:make-ip-network "192.168.0.0/16") @@id.orig_h) (= 4 (na:version @@id.orig_h)) (stringp (na:str @@id.orig_h)))'),
    ("jzon-fns", '(and (string= "[1,2]" (jzon:stringify (vector 1 2))) (= 1 (gethash "a" (jzon:parse "{\\"a\\":1}"))))'),
    ("tld-dns-fns", '(and (cl-tld:get-tld @query) (cl-dns:make-trie "example.com"))'),
    ("split-sequence", '(= 2 (length (split-sequence #\\Space "a b")))'),
    ("eval-compile", "(and (= 3 (eval '(+ 1 2))) (= 4 (funcall (compile nil '(lambda (x) (* 2 x))) 2)) (compiled-function-p #'car))"),
    ("compile-is-real", "(compiled-function-p (compile nil '(lambda (x) (* 2 x))))"),
    ("declare-types", "(let ((p @@id.resp_p)) (declare (type fixnum p) (optimize (speed 3) (safety 0))) (= (the fixnum (+ p 1)) 54))"),
    ("the-floats", "(let ((d (coerce @@id.resp_p 'double-float))) (declare (double-float d)) (> (* d 1.5d0) 79d0))"),
    ("string-builders", '(string= "udp-53" (let ((s (make-string-output-stream))) (format s "~a-~a" @proto @@id.resp_p) (get-output-stream-string s)))'),
    ("random", "(< (random 10) 10)"),
    ("gensym-symbol-fns", "(and (symbolp (gensym)) (string= \"CAR\" (symbol-name 'car)) (fboundp 'car) (boundp '*print-base*) (eq (symbol-package 'car) (find-package :cl)))"),
    ("bit-ops", "(and (= 5 (logand 7 5)) (= 7 (logior 3 4)) (= 6 (logxor 3 5)) (= 3 (ldb (byte 2 0) 7)) (= 2 (integer-length 3)) (= 2 (logcount 5)))"),
]
for name, form in BREADTH:
    case("breadth/" + name, ["-x", "(and @uid @@ts " + form + ")", "{zeek}/dns.log"])
# Every row of dns.log satisfies none or some of the above; pin a few so the
# reference can't silently be wrong.
PINS = {"breadth/lists": 25, "breadth/complex": 25, "breadth/read-print": 25,
        "breadth/do-loop": 25, "breadth/bit-ops": 25, "breadth/eval-compile": 25,
        "breadth/pprint": 25, "breadth/setf-forms": 25, "breadth/random": 25,
        "breadth/compile-is-real": 25}
for c in CASES:
    if c["name"] in PINS:
        c["rows"] = PINS[c["name"]]

# A mutator that defines a function at run time and uses it, plus one that
# leans on generic dispatch through cleek's own helpers.
case("breadth/mutator-defun",
     ["-m", '(defun shout (s) (string-upcase s)) (setf @proto (shout @proto))',
      "-x", '(string= @proto "UDP")', "{zeek}/dns.log"], rows=25)
case("breadth/mutator-new-columns",
     ["-m", '(setf @n (length @query) @up (string-upcase @proto) @sum (+ @@id.orig_p @@id.resp_p) '
            '@route (cleek::routes @@id.resp_h) @when (local-time:format-timestring nil @@ts :timezone local-time:+utc-zone+))',
      "-f", "json", "{zeek}/dns.log"], rows=25)
# A column set in a TSV log has to be a string, hence PRINC-TO-STRING.
case("breadth/typed-roundtrip",
     ["-m", "(setf @id.resp_p (princ-to-string (1+ @@id.resp_p)))", "-x", '(string= @id.resp_p "54")', "{zeek}/dns.log"], rows=19)


# --------------------------------------------------------------------------
# Runner
# --------------------------------------------------------------------------

def make_fixtures(tmp):
    with open(os.path.join(tmp, "queries.txt"), "w") as f:
        f.write("unchartedsoftware.slack.com\nwww.dropbox.com\n+.local\n")
    with open(os.path.join(tmp, "uids.txt"), "w") as f:
        f.write("C4KEFY1wBmfzxmr0T9\nnot-a-uid\n")
    with open(os.path.join(tmp, "many.txt"), "w") as f:
        f.write("\n".join(["tcp", "a", "b", "c", "d", "e", "f", "g", "h"]) + "\n")
    with open(os.path.join(tmp, "ips.txt"), "w") as f:
        f.write("71.127.52.0/24\n10.0.0.1\n")


def substitute(s, env):
    for k, v in env.items():
        s = s.replace("{" + k + "}", str(v))
    return s


def normalize(text):
    """Drop #open and #close, whose timestamps can be the wall clock, and
    put JSON records in key order: cleek writes keys in hash-table order,
    which is not stable from one image to the next."""
    lines = []
    for l in text.split("\n"):
        if l.startswith(("#close", "#open")):
            continue
        if l.startswith("{"):
            try:
                l = json.dumps(json.loads(l), sort_keys=True)
            except ValueError:
                pass
        lines.append(l)
    return "\n".join(lines)


def data_rows(text):
    return [l for l in text.split("\n") if l and not l.startswith("#")]


def shape(text):
    rows = data_rows(text)
    if rows and rows[0].startswith("{"):
        return [r.count('":') for r in rows]
    return [r.count("\t") for r in rows]


def run(binary, c, env):
    out_path = os.path.join(env["tmp"], "out.log")
    if os.path.exists(out_path):
        os.remove(out_path)
    env = dict(env, out=out_path)
    args = list(c["args"])
    from_out = c.get("from_out", False)
    # LispWorks drops the tail of JSON written to a pipe through /dev/stdout
    # (a cleek portability bug present in undelivered images too), so there
    # results are collected with -o unless the case is about stdout itself.
    if (env.get("via_file") and not from_out and not c.get("stdout")
            and not args[:1] in (["--help"], ["--version"], ["--no-such-option"])
            and "-d" not in args):
        args = ["-o", "{out}"] + args
        from_out = True
    argv = [binary] + [substitute(a, env) for a in args]
    stdin_data = None
    if "stdin_file" in c:
        with open(substitute(c["stdin_file"], env), "rb") as f:
            stdin_data = f.read()
    elif "stdin" in c:
        stdin_data = c["stdin"].encode()
    if "interact" in c:
        status, out = run_interactive(argv, *c["interact"])
        if status == "timeout":
            return {"status": "timeout", "text": "", "stderr": out}
        p = subprocess.CompletedProcess(argv, status, out.encode(), b"")
    else:
        try:
            p = subprocess.run(argv, input=stdin_data,
                               stdin=None if stdin_data is not None else subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=TIMEOUT)
        except subprocess.TimeoutExpired:
            return {"status": "timeout", "text": "", "stderr": ""}
    text = p.stdout.decode("utf-8", "replace")
    if from_out:
        try:
            with open(out_path, encoding="utf-8", errors="replace") as f:
                text = f.read()
        except FileNotFoundError:
            text = ""
    return {"status": p.returncode, "text": text,
            "stderr": p.stderr.decode("utf-8", "replace")}


def run_interactive(argv, prompt, reply, max_replies=40):
    """Drive a debugger session: answer every PROMPT with REPLY."""
    prompt = re.compile(prompt)
    p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                         stderr=subprocess.STDOUT, bufsize=0)
    seen = ""
    pending = ""
    replies = 0
    deadline = time.time() + TIMEOUT
    while True:
        if time.time() > deadline:
            p.kill()
            p.wait()
            return "timeout", seen
        ready, _, _ = select.select([p.stdout], [], [], 0.25)
        if ready:
            chunk = os.read(p.stdout.fileno(), 65536)
            if not chunk:
                break
            text = chunk.decode("utf-8", "replace")
            seen += text
            pending += text
            continue
        # Quiet for a moment: if a prompt is showing, answer it.
        if prompt.search(pending) and replies < max_replies:
            pending = ""
            replies += 1
            try:
                p.stdin.write(reply.encode())
                p.stdin.flush()
            except BrokenPipeError:
                break
        elif p.poll() is not None:
            break
    try:
        p.stdin.close()
    except BrokenPipeError:
        pass
    return p.wait(), seen


def check(c, cand, ref, env):
    problems = []
    if cand["status"] == "timeout":
        return ["timed out after %ds" % TIMEOUT]
    if isinstance(cand["status"], int) and cand["status"] < 0:
        problems.append("killed by signal %d" % -cand["status"])
    rows = data_rows(cand["text"])
    if "rows" in c and len(rows) != c["rows"]:
        problems.append("expected %d rows, got %d" % (c["rows"], len(rows)))
    if "differs_from" in c:
        with open(substitute(c["differs_from"], env), encoding="utf-8") as f:
            if data_rows(f.read()) == rows:
                problems.append("output identical to input; mutator had no effect")
    if ref is not None and c["cmp"] != "none":
        if ref["status"] != cand["status"]:
            problems.append("exit status %s, reference %s" % (cand["status"], ref["status"]))
        if c["cmp"] == "exact" and normalize(cand["text"]) != normalize(ref["text"]):
            problems.append("output differs from reference")
        elif c["cmp"] == "shape" and shape(cand["text"]) != shape(ref["text"]):
            problems.append("output shape differs from reference")
    return problems


def bench(binary, env, big):
    """Wall-clock sanity numbers; best of N."""
    def best(argv, n):
        times = []
        for _ in range(n):
            t = time.perf_counter()
            subprocess.run(argv, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL)
            times.append(time.perf_counter() - t)
        return min(times)
    results = [("startup (cat ssh.log)", best([binary, env["zeek"] + "/ssh.log"], 15)),
               ("startup + compile filter", best([binary, "-x", '(string= @proto "tcp")', env["zeek"] + "/ssh.log"], 15))]
    if big and os.path.exists(big):
        results.append(("cat big log", best([binary, big], 3)))
        results.append(("filter big log (raw column)", best([binary, "-x", '(string= @proto "udp")', big], 3)))
        results.append(("filter big log (typed column)", best([binary, "-x", "(> @@id.resp_p 1024)", big], 3)))
        results.append(("byte-mode filter big log", best([binary, "-B", "-x", '(string= @proto "udp")', big], 3)))
        results.append(("compound filter", best([binary, "-x", '(and (string= @proto "tcp") (> @@id.resp_p 1024) (or (plusp @@orig_bytes) (plusp @@resp_bytes)))', big], 3)))
        results.append(("regex filter", best([binary, "-x", r'(~ "^192\\.168\\." @id.orig_h)', big], 3)))
        # LET binds a variable, which a filter built from closures hands to
        # the evaluator whole.
        results.append(("filter with a binding", best([binary, "-x", "(let ((p @@id.resp_p)) (and p (< 1000 p 2000)))", big], 3)))
        results.append(("mutator", best([binary, "-m", '(setf @label (if (string= @proto "tcp") "t" "u"))', big], 3)))
    return results


# Cases that only pass where COMPILE produces compiled code.
NEEDS_COMPILER = {"breadth/compile-is-real"}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("candidate")
    ap.add_argument("--ref")
    ap.add_argument("--impl", choices=["sbcl", "lw"], default="sbcl")
    ap.add_argument("--cleek-dir", default=os.path.expanduser("~/code/cleek"))
    ap.add_argument("-k", dest="only", default=None)
    ap.add_argument("-v", dest="verbose", action="store_true")
    ap.add_argument("--bench", action="store_true")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--no-compiler", action="store_true",
                    help="the candidate was delivered without a compiler: "
                         "leave out the cases that need a real one")
    args = ap.parse_args()

    data = os.path.join(args.cleek_dir, "data", "test-input")
    failed = []
    optional_failed = []
    ran = 0
    with tempfile.TemporaryDirectory(prefix="cleek-suite-") as tmp:
        make_fixtures(tmp)
        env = {"zeek": data + "/zeek", "json": data + "/json", "aux": data + "/aux", "tmp": tmp}
        if args.impl == "lw":
            env["via_file"] = "1"
        cases = [c for c in CASES
                 if c.get("impl", args.impl) == args.impl
                 and (args.only is None or args.only in c["name"])
                 and not (args.no_compiler and c["name"] in NEEDS_COMPILER)]
        if args.list:
            for c in cases:
                print(c["name"])
            return 0
        for c in cases:
            ref = run(args.ref, c, env) if args.ref else None
            cand = run(args.candidate, c, env)
            problems = check(c, cand, ref, env)
            ran += 1
            if problems and c.get("optional"):
                optional_failed.append(c["name"])
                print("fail (optional) %s: %s" % (c["name"], "; ".join(problems)))
            elif problems:
                failed.append(c["name"])
                print("FAIL %s: %s" % (c["name"], "; ".join(problems)))
                if args.verbose:
                    print("     argv: %r" % ([substitute(a, dict(env, out=tmp + '/out.log')) for a in c["args"]],))
                    for line in (cand["stderr"] or cand["text"]).strip().split("\n")[:12]:
                        print("     | " + line[:200])
            elif args.verbose:
                print("ok   " + c["name"])
        if args.bench:
            big = os.path.join(data, "homenet-uncompressed.zeek.log")
            for label, t in bench(args.candidate, env, big):
                print("bench %-32s %8.3fs" % (label, t))
    print("%d cases, %d passed, %d failed%s"
          % (ran, ran - len(failed) - len(optional_failed), len(failed),
             ", %d optional failed" % len(optional_failed) if optional_failed else ""))
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
