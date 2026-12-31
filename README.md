# polaroid

A treeshaker for SBCL. `polaroid:deliver` saves an executable containing only
what the program can reach, in the manner of LispWorks' `deliver`.

Written against SBCL 2.6.7 on arm64 macOS, and it leans on SBCL's internals.
It also passes its checks on 2.6.6 and 2.7.0 (see the end); expect to adjust
it for a release further away.

## Where it stands

The test program is [cleek](https://github.com/ynadji/cleek), which reads,
compiles and loads Lisp at run time, so the compiler, reader and all of
`COMMON-LISP` have to stay. Uncompressed sizes:

| build | size | suite |
| --- | --- | --- |
| SBCL, as `save-lisp-and-die` leaves it | 76.9 MB | 212 of 212 |
| SBCL, shaken | 35.2 MB | 212 of 212 |
| LispWorks level 5 (binary + heap) | 32.9 MB | 212 of 212 |
| LispWorks level 5, no debugger | 29.1 MB | 207 of 212 |
| LispWorks level 0 | 81.9 MB | 212 of 212 |

Start-up and filter throughput of the shaken image match the unshaken one.
Delivery takes about four seconds. Keeping function names for backtraces
adds 3.6 MB.

A branch of cleek that builds its filters out of closures instead of calling
`compile` can be delivered without the compiler (`:compiler nil`, below):

| build | size | suite |
| --- | --- | --- |
| SBCL, shaken, no compiler | 30.7 MB | 211 of 211 |
| LispWorks level 5, no compiler (binary + heap) | 30.9 MB | 210 of 212 |

The one case left out on SBCL asserts that `compile` returns compiled code.
That image starts in 11 ms where the others take 30, because what it does
ahead of time for want of a compiler, the others do at every start.

So without the compiler the two are level, and with it SBCL is 2.3 MB (7%)
larger. That difference is the compilers: SBCL's is 5.1 MB of code in the
shaken image and costs 4.5 MB to keep; LispWorks' costs 2.0 MB. The rest of
what is left is the same on both sides: the program and its libraries,
cl-unicode's tables (about 7 MB, reached through `\p{...}` and `\N{...}` in
regexes) and the Lisp runtime.

Both SBCL figures are with `:character-names nil`, which gives up the Unicode
name of every character (1.2 MB) for what LispWorks has: names below U+A0
and code points above.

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
| `:character-names` | `nil` to have `char-name` and `name-char` know only the characters below U+A0 by name |
| `:base-strings` | packages whose global variables hold read-only text, to store a byte per character |
| `:undefine` | functions to remove outright |
| `:compiler` | `nil` to deliver without the compiler; see below |
| `:require` | true to leave ASDF hooked into `require` |
| `:census` | print what the shaken image is made of |
| `:explain` | see below |

`examples/cleek.lisp` is the cleek build. `make check` builds it shaken and
unshaken and compares the two (`make check-no-compiler` does the same for
the compiler-free branch) with `conformance/cleek_suite.py`, which drives
the binaries from outside: every end-to-end case in cleek's own tests and
README, plus filters that use parts of the language cleek itself never
touches.

## Without the compiler

`:compiler nil` is for a program that does not compile at run time. `compile`
and `eval` then hand their argument to SBCL's interpreter, `compile-file` and
`disassemble` are gone, and so is the compiler: 4.5 MB for cleek. It takes
three things (`no-compiler.lisp`).

**CLOS is made not to need one.** SBCL's CLOS generates code as it goes:
effective methods, constructors for `make-instance`, decision trees for some
generic functions. So before the compiler is removed, every class that can
be is finalized, and dispatch is worked out for every generic function that
survived a first shake against every class it could meet, calling nothing.
The generators that leaves behind are cached by the shape of the method
combination and reused when the program runs. SBCL keys that cache by
generic function name as well, which is taken out, so that a generic function
defined at run time finds a compiled generator too if its methods combine in
a shape seen before.

**What was missed is interpreted.** The interpreter can run what CLOS
generates once two operators it lacks are defined and one generated check is
replaced. Set `POLAROID_REPORT_INTERPRETED` when running the delivered
program to see each thing it had to interpret; cleek's ordinary runs
interpret nothing.

**The compiler is cut out by name.** The collector alone will not take it.
SBCL's runtime calls into the compiler's source files in a hundred places for
things that are not compiling, and some of those functions carry a
compile-time branch that leads on into the compiler proper; and a function
lives as long as the symbol naming it, which may be kept as a slot name. So
for the compiler's own files, liveness is decided over calls alone, and the
search stops at the compiler's main loop, found as the largest knot of
mutually recursive functions in those files. A function that leads into the
knot survives only if code outside calls it directly. What is not kept is
undefined: calling it signals `undefined-function`.

That last step is a judgement about SBCL's source and can be wrong for a
program that takes a path cleek does not. The suite covers `load`, `eval`,
`defun`, `defmacro`, `macrolet`, `defclass`, `defmethod` and `defstruct` at
run time.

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
   Unicode character names, docstrings, source locations, and ASCII text
   stored four bytes a character.
6. **polaroid itself** is dropped in the process that saves, by deleting its
   package: saving does not count the stack as live.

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
  `describe`, ...) saved nothing measurable for cleek: what they call is
  held by name from elsewhere. Judging those files by calls alone, as is
  done for the compiler's, should free them.
- Without the compiler, 2.1 MB of code from the compiler's source files is
  still there: instruction emitters for machine operations, held through
  tables the cut does not reach, and structure definitions held through
  SBCL's table of type-error messages. `POLAROID_COMPILER_REMAINS=1` at
  delivery lists it by file.
- Class finalization and dispatch are worked out ahead only when there is no
  compiler. Tried with one, start-up went from 30 ms to 21 and the image
  grew 2 MB; it is not done.

## Other SBCL versions

`make check` and `make check-no-compiler` with `SBCL=` set to another SBCL:

| SBCL | shaken | suite | no compiler | suite |
| --- | --- | --- | --- | --- |
| 2.6.6 (Homebrew) | 34.7 MB | 212 of 212 | 30.3 MB | 211 of 211 |
| 2.6.7 (Roswell, from source) | 35.2 MB | 212 of 212 | 30.7 MB | 211 of 211 |
| 2.7.0 (Roswell, binary) | 37.0 MB | 212 of 212 | 31.8 MB | 211 of 211 |

2.6.6 needed one change: polaroid now asks the running SBCL which kinds of
entry its global database has instead of assuming 2.6.7's. Nothing older
could be tried on the machine this was written on: before 2.6.6, SBCL for
arm64 macOS maps its static space at an address macOS 27 has taken, and does
not start.
