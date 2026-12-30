# polaroid

A treeshaker for SBCL. `polaroid:deliver` saves an executable containing only
what the program can reach, in the manner of LispWorks' `deliver`.

Written against SBCL 2.6.7 on arm64 macOS, and it leans on that version's
internals; expect to adjust it for another.

## Where it stands

The test program is [cleek](https://github.com/ynadji/cleek), which reads,
compiles and loads Lisp at run time, so the compiler, reader and all of
`COMMON-LISP` have to stay. Uncompressed sizes:

| build | size | suite |
| --- | --- | --- |
| SBCL, as `save-lisp-and-die` leaves it | 76.9 MB | 212 of 212 |
| SBCL, shaken | 37.9 MB | 212 of 212 |
| SBCL, shaken, function names kept for backtraces | 41.6 MB | 212 of 212 |
| LispWorks level 5 (binary + heap) | 32.9 MB | 212 of 212 |
| LispWorks level 5, no debugger | 29.1 MB | 207 of 212 |
| LispWorks level 0 | 81.9 MB | 212 of 212 |

Start-up and filter throughput of the shaken image match the unshaken one.
Delivery takes about four seconds.

So this is not yet at parity: the shaken SBCL image is 5 MB (15%) above
LispWorks with its debugger, 9 MB above without. What is left is no longer
dead weight that shaking can find. Asked why any of it is alive (see
`:explain` below), the answers are the compiler, a kept `COMMON-LISP`
function, or a kept library function. The largest blocks are compiled code
(12.9 MB, about 4 MB of it the compiler), cl-unicode's tables (about 7 MB,
reached through `\p{...}` and `\N{...}` in regexes, which LispWorks keeps
too) and SBCL's own Unicode tables (about 2 MB).

## Use

```lisp
(asdf:load-system :my-program)
(asdf:load-system :polaroid)

(polaroid:deliver "my-program"
                  (lambda () (my-program:main))
                  :keep-externals '("COMMON-LISP")
                  :verbose t)
```

Run it from a script, with no other threads. It does not return.

Shaking keeps what the top-level function can reach and what you tell it to
keep. Tell it about anything the program finds by name at run time: symbols
it reads, `intern`s or looks up with `find-symbol`, and functions called from
code compiled or loaded at run time.

| option | |
| --- | --- |
| `:keep-packages` | packages to keep whole |
| `:keep-externals` | packages whose exported symbols to keep (default `COMMON-LISP`) |
| `:keep-symbols` | further symbols |
| `:debug-info` | `:keep`; `:strings` (default) reduces it to function names; `:none` drops those too |
| `:documentation`, `:source-locations` | true to keep docstrings, and the record of where definitions came from |
| `:external-formats` | `:all` (default), or the encodings to keep besides UTF-8, Latin-1 and ASCII |
| `:base-strings` | packages whose global variables hold read-only text, to store a byte per character |
| `:undefine` | functions to remove outright |
| `:require` | true to leave ASDF hooked into `require` |
| `:census` | print what the shaken image is made of |
| `:explain` | see below |

`examples/cleek.lisp` is the cleek build. `make check` builds it shaken and
unshaken and compares the two with `conformance/cleek_suite.py`, which drives
the binaries from outside: every end-to-end case in cleek's own tests and
README, plus filters that use parts of the language cleek itself never
touches.

## Why is this still here?

```lisp
(polaroid:deliver ... :explain '(("ASDF/OPERATE" "LOAD-SYSTEM")
                                 (:class "QL-DIST" "RELEASE")
                                 (:function "CL-UNICODE" "SCRIPT")))
```

Instead of saving, this shakes one round and prints, for each named symbol,
class or function still alive, a chain of references from a root to it:

```
; symbol CL-UNICODE::*NAMES-TO-CODE-POINTS* is alive, held from ... by:
;    symbol CLEEK::CAT/HANDLER [3]
;    code of CLEEK::CAT/HANDLER [6]
;    function cell of CL-INTERPOL::%ENABLE-INTERPOL-SYNTAX [3]
;    ...
;    function cell of CL-INTERPOL::UNESCAPE-CHAR [3]
```

Every stage in `src/` exists because a chain like that ended somewhere it
should not have.

## How it works

SBCL's collector already knows what is reachable. What it cannot know is
that a great many references in an image are bookkeeping: a package lists
its symbols, a class its subclasses and methods, a global table every
list-named function. Shaking cuts those, collects, and puts back the ones
whose two ends both survived.

1. **A fresh process.** Whatever is on the stack when the image is examined
   counts as live: the build script, ASDF, the reader. So `deliver` forks a
   child to save the image as it stands, then becomes that image, and shakes
   from there with an empty stack.
2. **Debug info** (`debug-info.lisp`) is rewritten in place down to PC ranges
   and names. Besides its size, it names things: a method's debug name lists
   the classes it specializes on, and a symbol is how a class is found.
3. **Methods** (`clos.lisp`). A method lives if its generic function and the
   classes it specializes on do. That is circular, since method bodies are
   where most classes are mentioned, so it is solved from the bottom up:
   with no methods attached, see what survives; attach the methods that
   qualify; repeat until none are added. Each pass has to collect to find
   out, and collecting destroys, so each pass runs in a forked child that
   reports back and exits.
4. **Rounds** (`shake.lisp`). Symbols, subclass lists, list-named function
   cells and slot-access tables are detached, the heap collected, survivors
   reattached; repeated until a round drops nothing.
5. **Data** that reachability cannot judge: unused character encodings,
   docstrings, source locations, and ASCII text stored four bytes a
   character.

Three things about SBCL that cost the most time to find, each noted where
the code deals with it:

- Objects loaded from the core are in a generation ordinary collections
  never examine; only `(gc :gen 7)` reclaims them (`collect.lisp`).
- The collector treats every word of the control stack as a root, including
  words left by frames that have returned. Every call on the way to a
  collection wipes the stack below it first (`collect.lisp`).
- The finalizer thread runs hooks and queued compilations after each
  collection, through an image whose packages are empty. It is stopped for
  the duration (`process.lisp`).

## Open

- Wiping the stack in the forked child between the fork and the call it was
  forked for makes the child crash on return. It is not done there, and why
  it fails is not understood (`call-in-child` in `process.lisp`).
- The no-debugger build is the same size as the debugger one: disabling the
  debugger removes nothing, because `invoke-debugger` and `break` are kept
  with the rest of `COMMON-LISP`.
- `:undefine` of the development functions (`compile-file`, `disassemble`,
  `describe`, ...) saved nothing measurable for cleek.
- A program with no run-time compiler should shrink much further; that has
  not been tried.
