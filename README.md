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
| SBCL, as `save-lisp-and-die` leaves it | 77.3 MB | 212 of 212 |
| SBCL, shaken | 35.1 MB | 212 of 212 |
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
| SBCL, shaken, no compiler | 28.5 MB | 211 of 211 |
| LispWorks level 5, no compiler (binary + heap) | 30.9 MB | 210 of 212 |

The one case left out on SBCL asserts that `compile` returns compiled code.
That image starts in 10 ms where the others take 30, because what it does
ahead of time for want of a compiler, the others do at every start.

So without the compiler SBCL is 2.4 MB smaller, and with it 2.2 MB (7%)
larger. That difference is the compilers: SBCL's costs 6.6 MB to keep,
LispWorks' 2.0 MB. The rest of
what is left is the same on both sides: the program and its libraries,
cl-unicode's tables (about 7 MB, reached through `\p{...}` and `\N{...}` in
regexes) and the Lisp runtime.

Both SBCL figures are with `:character-names nil`, which gives up the Unicode
name of every character (1.2 MB) for what LispWorks has: names below U+A0
and code points above.

That is one program, and a large one. At the other end, a program that
prints a line and exits (`make hello`, `make hello-lw`):

| build | size |
| --- | --- |
| SBCL, as `save-lisp-and-die` leaves it | 36.5 MB |
| the same started through Roswell, which loads ASDF and Quicklisp | 42.7 MB |
| SBCL, shaken | 21.2 MB |
| SBCL, shaken, no compiler | 14.4 MB |
| SBCL, shaken, no compiler, evaluator or debugger | 13.1 MB |
| LispWorks level 5 (binary + heap) | 8.7 MB |
| LispWorks level 0 | 41.8 MB |

And between the two, eighteen of the Unix core utilities as one program
(`examples/coreutils`, 600 lines of plain Common Lisp; `make coreutils`,
`make coreutils-lw`), each build checked against the system's own tools in
101 cases:

| build | size | suite |
| --- | --- | --- |
| SBCL, as `save-lisp-and-die` leaves it | 36.6 MB | 101 of 101 |
| SBCL, shaken | 21.2 MB | 101 of 101 |
| SBCL, shaken, no compiler, evaluator or debugger | 13.1 MB | 101 of 101 |
| LispWorks level 5 (binary + heap) | 9.4 MB | 101 of 101 |
| LispWorks level 0 | 42.0 MB | 101 of 101 |

Both start in 5 ms. On an 18 MB file SBCL's `cat` and `wc` take 0.05 and
0.06 s to LispWorks' 0.12 and 0.17; `sort`, `grep` and `cut` are within a
quarter of each other.

A web application, with threads, sockets and a foreign library: vindarel's
[lisp-web-template-productlist](https://github.com/vindarel/lisp-web-template-productlist),
which is Hunchentoot, easy-routes, Djula templates and log4cl around a list
of products and a search form (`make web`, `make web-lw`). Each build is
started, asked for seven pages and compared with what the unshaken one
answers:

| build | size | pages | listening after | 300 searches | resident |
| --- | --- | --- | --- | --- | --- |
| SBCL, as `save-lisp-and-die` leaves it | 81.9 MB | | 0.03 s | 0.24 s | 144 MB |
| SBCL, shaken | 34.5 MB | 8 of 8 | 0.36 s | 0.23 s | 98 MB |
| SBCL, shaken, no compiler | 28.1 MB | 8 of 8 | 0.30 s | 0.30 s | 91 MB |
| LispWorks level 5 (binary + heap) | 17.3 MB | 8 of 8 | 0.16 s | 0.51 s | 26 MB |
| LispWorks level 0 | 83.2 MB | 8 of 8 | 0.17 s | 0.53 s | 55 MB |

This is where the two are furthest apart. Part is not the shaker's doing:
on SBCL Hunchentoot loads cl+ssl, and with it CFFI and Babel, whose tables
for two Japanese encodings alone are 1.7 MB, where on LispWorks it uses the
sockets and SSL built in. Part is: 3 MB of cl-unicode's tables stay because
a search is a regular expression and a regular expression can name a Unicode
property, and SBCL's own runtime is the 13 MB it was for the small programs.
The shaken images take a third of a second to start listening where the
unshaken one takes 30 ms: generic functions are delivered undispatched, and
dispatch again as they are first called.

And a large program: [Maxima](https://maxima.sourceforge.io) 5.49, 134,000
lines of Lisp before its share library (`make maxima`, `make maxima-lw`).
Maxima reads what the user types into symbols and calls the functions they
name, and loads its share library as source, so all of its packages are
kept, with `COMMON-LISP` and the symbols of SBCL's that the library names.
Each build is given 22 batches of computations, from arithmetic to loading
share packages, and compared with the unshaken one:

| build | size | batches | Maxima's own test suite |
| --- | --- | --- | --- |
| SBCL, as `save-lisp-and-die` leaves it | 58.0 MB | | 1 of 14,547 fails |
| SBCL, shaken | 43.3 MB | 22 of 22 | 1 of 14,547 fails, the same one |
| SBCL, shaken, no compiler | 34.6 MB | 19 of 22 | not run to the end |
| LispWorks level 5 (binary + heap) | 30.8 MB | 21 of 22 against its own level 0 | |
| LispWorks level 0 | 65.0 MB | 8 of 22 against SBCL's | |

Maxima does not list LispWorks among the Lisps it supports, and it shows:
built there it answers 14 of the 22 batches differently from Maxima on
SBCL before any delivery, so the level 5 build is compared with level 0.
Neither LispWorks build has `compile-file`, which a delivered LispWorks
image never has and which three of the share packages tried call as they
load; SBCL without its compiler fails the same three, and with it passes.
Its own test suite, which compiles thousands of functions, was stopped
after ten minutes in the compiler-free build, where they are interpreted.
The shaken SBCL build computes as fast as the unshaken one and about half
again as fast as LispWorks'.

On the small programs SBCL is half as large again as LispWorks. What is left is SBCL's
runtime, which hangs together: of the 13.7 MB of objects in the
compiler-free image, 12.3 MB are reachable from what the runtime calls even
if no function were kept for being named. An error formats a message, the
message prints an object, printing dispatches through CLOS, and CLOS is a
megabyte of code and two of classes. cleek needs all that anyway, which is
why it does not show there. Open has what each further cut would be worth.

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
| `:eval` | `nil`, with `:compiler nil`, to deliver without `eval`, `load` of source and every macro |
| `:debugger` | `nil` to have an unhandled error print itself and exit with status 1 |
| `:require` | true to leave ASDF hooked into `require` |
| `:census` | print what the shaken image is made of |
| `:explain` | see below |

`examples/hello.lisp` delivers a program that prints a line, and
`examples/hello.lw.lisp` does the same with LispWorks; `examples/coreutils`
has a larger one with a suite of its own, `conformance/coreutils_suite.py`,
`examples/web` delivers a web application fetched from GitHub, checked by
`conformance/web_suite.py`, and `examples/maxima` delivers Maxima, checked
by `conformance/maxima_suite.py`.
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

**Constructors yet to come are closures.** `make-instance` of a class named
in the source gets a constructor compiled for it, and those are all made at
delivery. `make-instance` of a class held in a variable gets one the first
time each class comes by, which is after delivery: a web server
instantiates whatever request class it was configured with. Interpreted,
such a constructor would be interpreted at every call, so from delivery on
one is a closure that calls the generic function.

**Its tables are emptied.** How to emit each operation and each machine
instruction is looked up in two hash tables, which functions that stay
behind refer to: 1.8 MB of code generators. And saving an image compiles a
hash function for the symbols of `COMMON-LISP`; interpreted, it would run
for every symbol the reader looks up, so saving is given nothing to compile.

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

A function the rest of the system only names still counts as called: tried
without, `defun` at run time failed, because it tests conditions against the
type `(satisfies sb-c::handle-condition-p)`, which calls by name.

That last step is a judgement about SBCL's source and can be wrong for a
program that takes a path cleek does not. The suite covers `load`, `eval`,
`defun`, `defmacro`, `macrolet`, `defclass`, `defmethod` and `defstruct` at
run time.

`:eval nil` goes one further, for a program that evaluates nothing and
defines no classes or methods once it is running: `eval`, `compile` and
`load` of source signal an error that names the option, the interpreter is
undefined, and every macro goes, there being nothing left to expand one for.
Dispatch worked out at delivery still serves a few classes and generic
functions used in the ordinary way. Beyond that CLOS is stuck: to combine
methods in a way it has no code for, it writes the code as a form and
expands the macros in it before looking for a generator, and there are no
macros. The core utilities are delivered this way; the web application
cannot be, and fails as it starts.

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

A chain explains one thing. To see where the bytes hang, `:census` ends with
the image as a tree (`retained.lisp`): each line an object and how much of
the image is reachable only through it, with what it alone holds indented
under it.

```
held MB  what, with what it alone holds under it
   1.77 function cell of SB-ALIEN::ALIEN-TYPE-CLASS
          > code of SB-ALIEN::ALIEN-TYPE-CLASS
          > symbol SB-ALIEN::*ALIEN-TYPE-CLASSES*
          > a vector of 32
          > function cell of SB-C:TEMPLATE-OR-LOSE
          > symbol SB-C::*BACKEND-TEMPLATE-NAMES*
          > a hash table of 926
```

That one was the compiler's table of code generators, held by the functions
that say how a foreign type is passed. What is held two ways shows under
neither, so there are three variables to ask further with, each a list read
in the keyword package:

- `POLAROID_ASSUME='((:function "COMMON-LISP" "EVAL") ...)'` counts things
  as gone before the tree is made. A designator is `(PACKAGE NAME)` for a
  symbol, `(:function ...)` for its function cell, `(:value ...)` for its
  value, `(:class ...)`, `(:functions-of PACKAGE)` for every function cell
  of a package, or `(:macros)`.
- `POLAROID_WHAT_IF='((...) (...))'` prints, for each list of designators,
  what would go with them: how much, of what kind, from which source files.
- `POLAROID_CALLS_ONLY=1` leaves out the link from a symbol to the function
  it names, to show what is alive only for being named.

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
6. **The last word** (`finish.lisp`). The collection that decides what is
   delivered runs in one more fresh image, started in a function that
   refers to the rest of polaroid only by name. With `deliver` on the
   stack, everything `deliver` calls would be alive for that collection, and
   everything of SBCL's those call; a symbol kept that way stays interned,
   and its function with it. polaroid's own package is deleted in the
   process that saves, which does not count the stack as live.

What the other programs added to what cleek had found:

- SBCL sometimes goes by a function's name in its debug info. `defstruct`
  finds the setter for a slot stored raw, a double float for one, from what
  the getter is called; with every function named "function", Maxima could
  not define such a structure at run time. Those few keep their names.
- A class met for the first time after delivery needs a constructor, and
  SBCL compiles one (see Without the compiler).
- Source loaded at run time names what it likes. Maxima's share library
  mentions a dozen of SBCL's internal symbols; each has to be kept by name,
  or the reader fails on it.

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
- The floor. A program that does nothing is 13.1 MB at best where
  LispWorks makes it 8.7. What each further cut would free from that image,
  by `POLAROID_WHAT_IF`: every function of CLOS 1.0 MB, and its classes and
  slot definitions about as much again; what is left of the compiler's
  files 0.9 MB; the debugger's stack walker 0.45 MB; the fasl loader,
  `loop` and `format`'s machinery 0.5 MB; the pretty printer 0.26 MB;
  foreign types 0.2 MB. CLOS is the hard one: printing any object calls
  `print-object`, so taking CLOS out means printing without it.
- A symbol that is alive keeps the function it names, and a symbol is alive
  if anything mentions it: a structure's description names its accessors, a
  table names a handler. Keeping a function only while something calls it
  would free 1.5 MB of the same image, and is unsound as a rule: SBCL does
  call by name, as `satisfies` does. polaroid itself tripped on this. An
  option list bound as `&key shake census` kept the shaker and the census
  in every image, for the symbols.
- Class finalization and dispatch are worked out ahead only when there is no
  compiler. Tried with one, start-up went from 30 ms to 21 and the image
  grew 2 MB; it is not done.

## Other SBCL versions

`make check` and `make check-no-compiler` with `SBCL=` set to another SBCL:

| SBCL | shaken | suite | no compiler | suite |
| --- | --- | --- | --- | --- |
| 2.5.2 | 33.8 MB | 212 of 212 | not possible | |
| 2.5.10 | 34.3 MB | 212 of 212 | 30.3 MB | 211 of 211 |
| 2.6.1 | 34.5 MB | 212 of 212 | 30.4 MB | 211 of 211 |
| 2.6.6 (Homebrew) | 34.8 MB | 212 of 212 | 30.2 MB | 211 of 211 |
| 2.6.7 (Roswell, from source) | 35.3 MB | 212 of 212 | 30.7 MB | 211 of 211 |
| 2.7.0 (Roswell, binary) | 37.0 MB | 212 of 212 | 31.9 MB | 211 of 211 |

polaroid is written against SBCL's internals, and they move. Going back from
2.6.7 took these changes:

- 2.6.6: the kinds of entry in the global database differ; polaroid asks the
  running SBCL which it has.
- 2.6.1 and 2.5.10: four internals have other names or are absent (how a
  list of slot names is hashed, how `eval` reaches the compiler, where the
  switch for closure-based dispatch is). And debug info has one slot more
  than it uses, which stripping took for the start of another function's
  and wrote past the end of the object; the garbage collector crashed on
  the result. Stripping now counts functions instead of trusting the length,
  and first checks against a function it knows that names are where it
  expects them.
- 2.5.2: static space is described differently, and CLOS can build dispatch
  functions only by compiling them, so `:compiler nil` is refused there.
- 2.4.0 is not supported; polaroid does not load there. Five more internals
  it uses are absent: the decompressor for a component's function map, two
  of the debugger's caches, the function that resizes a package's symbol
  table and the switch for closure-based dispatch.

Before 2.6.6, SBCL for arm64 macOS maps its static space at an address macOS
27 has taken, and does not start. `tools/sbcl-for-macos-27.sh VERSION PREFIX`
builds one that does, by moving the space to where 2.6.6 put it; the older
rows above were measured with SBCLs built that way. 2.4.0 builds too; 2.3.0
and 2.2.0 do not build with a 2.6.7 host.
