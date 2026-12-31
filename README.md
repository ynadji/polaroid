# polaroid

A treeshaker for SBCL. `polaroid:deliver` saves an executable containing only
what the program can reach, in the manner of LispWorks' `deliver`.

Written against SBCL 2.6.7 on arm64 macOS, and it leans on SBCL's internals.
It also passes its checks on 2.6.6 and 2.7.0 (see the end), and on Linux,
arm64 and x86-64; expect to adjust it for a release further away.

## Where it stands

Five programs, each delivered by polaroid and by LispWorks 8.1 at its level
5, and each checked to behave as its undelivered self. Sizes are of the
uncompressed executable; LispWorks' is its binary plus its heap. SBCL is
2.6.7 on arm64 macOS.

| program | SBCL as saved | polaroid, compiler kept | polaroid, least | LispWorks level 5 |
| --- | --- | --- | --- | --- |
| hello-world | 36.5 MB | 21.2 MB | **8.1 MB** | 8.7 MB |
| core utilities | 36.6 MB | 21.3 MB | **8.1 MB** | 9.4 MB |
| cleek | 77.3 MB | 33.8 MB | **27.0 MB** | 32.9 MB with its compiler, 30.9 without |
| web application | 81.9 MB | 34.6 MB | 26.7 MB | **17.3 MB** |
| Maxima | 58.0 MB | 39.3 MB | **29.2 MB** | 30.8 MB |

"Least" is the highest level the program stands:

- **hello-world** (`make hello`) prints a line. Level 5: no compiler,
  evaluator, debugger or CLOS. At levels 1 to 4 it is 28.8, 21.2, 14.4 and
  11.4 MB.
- **The core utilities** (`make coreutils`; `examples/coreutils`, 600 lines
  of plain Common Lisp) are eighteen Unix tools in one program. Level 5.
  Both builds pass 101 of 101 cases against the system's own tools and start
  in 5 ms; on an 18 MB file SBCL's `cat` and `wc` take 0.05 and 0.06 s to
  LispWorks' 0.12 and 0.17.
- **[cleek](https://github.com/ynadji/cleek)** (`make check`) reads, compiles
  and loads Lisp at run time, so with the compiler kept it also keeps the
  reader and all of `COMMON-LISP`: 212 of 212 cases, as LispWorks. "Least"
  is a branch that builds its filters from closures, delivered with
  `:compiler nil` (`make check-no-compiler`): 211 of 211, the case left out
  being the one that asserts `compile` compiles; LispWorks passes 210 of 212
  on that branch. It starts in 10 ms where the others take 30.
- **The web application** (`make web`) is vindarel's
  [lisp-web-template-productlist](https://github.com/vindarel/lisp-web-template-productlist):
  Hunchentoot, easy-routes, Djula and log4cl around a list of products and a
  search form. It has 460 classes, so it keeps CLOS and with it the
  evaluator; "least" is without the compiler. Every build answers seven
  pages as the unshaken one does.
- **[Maxima](https://maxima.sourceforge.io)** 5.49 (`make maxima`) is 134,000
  lines before its share library. It keeps all of its own packages, since
  it calls what its user types by name. With the compiler it passes 22 of
  22 batches of computations and fails 1 of the 14,547 tests of its own
  suite, the same one the unshaken build fails. "Least" is without the
  compiler, where three share packages that compile themselves as they load
  do not load (19 of 22). LispWorks' build has no `compile-file` either, a
  delivered LispWorks image never has, and passes 21 of 22 against its own
  level 0; Maxima does not list LispWorks as supported, and built there it
  answers 14 of the 22 differently from Maxima on SBCL before any delivery.

So SBCL is smaller than LispWorks on four of the five, and half as large
again on the web application. What is different there:

- On SBCL Hunchentoot loads cl+ssl, and with it CFFI and Babel, whose tables
  for two Japanese encodings alone are 1.7 MB; on LispWorks it uses the
  sockets and SSL built in.
- 3 MB of cl-unicode's tables stay, because a search is a regular expression
  and a regular expression can name a Unicode property; and all of Babel's
  encodings, because a template may use Djula's `urlencode` filter. Both are
  what `:explain` says, and both are the program's to give up, not the
  shaker's: `(setf cl-ppcre:*property-resolver* nil)` before delivery would
  free the first.
- A program with classes keeps CLOS, and CLOS is 4 MB of SBCL: the
  difference between levels 4 and 5 above, less what `:structure-info nil`
  already saves. Freezing serves generic functions; it does not yet serve
  instances of classes. See Open.

The shaken web server takes a third of a second to start listening where the
unshaken one takes 30 ms: generic functions are delivered undispatched and
dispatch again as they are first called. LispWorks' takes 0.16 s. Serving
300 searches takes SBCL 0.23 to 0.30 s and LispWorks 0.51 s.

## Use

```lisp
(asdf:load-system :my-program)
(asdf:load-system :polaroid)

(polaroid:deliver "my-program"
                  (lambda () (my-program:main))
                  :level 3
                  :verbose t)
```

Run it from a script, with no other threads. It does not return.

### Levels

`:level` says how much to remove. Each level removes what the one before did
and something more, and asks more of the program.

| level | removes | the program must not |
| --- | --- | --- |
| 0 | nothing; the image is saved as it is | |
| 1 | what nothing refers to; docstrings; where definitions came from | find things by name without saying so (see Keeping) |
| 2 | function names in backtraces; encodings other than UTF-8, Latin-1 and ASCII; the names of characters | read or write other encodings; call `char-name` on anything past Latin-1 |
| 3 | the compiler | call `compile-file`; expect `compile` to compile (it interprets) |
| 4 | the evaluator, with every macro; the debugger; what CLOS knows of structures' slots | call `eval` or `load`; use `slot-value` on a structure; expect a debugger (an unhandled error prints and exits) |
| 5 | CLOS | define classes with `defclass` |

The default is 1. Which level a program can stand depends on what it does at
run time, and polaroid can see part of that. From level 3 up, once the image
is shaken down to what is alive, it looks at what is left of the program:

- code of the program's that calls `compile` or `compile-file` keeps the
  compiler;
- code that calls `eval`, `load` or `macroexpand`, or a program with classes
  or generic functions of its own, keeps the evaluator (CLOS expands macros
  to combine methods it has not met before);
- a class defined with `defclass`, or a generic function that dispatches on
  more than its first argument, keeps CLOS.

Each time it prints what it kept and why:

```
; polaroid: kept the compiler: MAKE::COMPILE-FUNCTION calls COMPILE-FILE and INTL::PARSE-EXPR calls COMPILE, and 10 more
```

So `:level 5` is safe to ask for: it means "as much as this program is seen
to allow". What polaroid sees is not proof. A library may call `compile` on
a path the program never takes, and then the compiler is kept for nothing;
a program may find `eval` by name at run time, which nothing sees. So every
level's doing is also an option, and an option given outright is obeyed,
with a line to say what was seen:

```
; polaroid: delivering without the compiler as asked, though IT.BESE.ARNESI::K-FOR-FREE-SETQ calls COMPILE
```

The exception is `:clos nil` for a program with classes, which is refused.

| option | default | |
| --- | --- | --- |
| `:shake` | level ≥ 1 | `nil` to save the image as it is |
| `:debug-info` | `:strings`; `:none` from level 2 | `:keep`, `:strings` (function names only) or `:none` |
| `:external-formats` | `:all`; `'()` from level 2 | the encodings to keep besides UTF-8, Latin-1 and ASCII |
| `:character-names` | true below level 2 | `nil`: `char-name` and `name-char` know only the characters below U+A0 by name |
| `:compiler` | true below level 3 | `nil` to deliver without the compiler |
| `:eval` | true below level 4 | `nil` to deliver without `eval`, `load` and every macro; needs `:compiler nil` |
| `:debugger` | true below level 4 | `nil`: an unhandled error prints itself and exits with status 1 |
| `:structure-info` | true below level 4 | `nil`: CLOS forgets the slots of structures, and accessors nothing calls can go; kept after all in a program that calls `class-slots` |
| `:clos` | true below level 5 | `nil` to deliver without CLOS; needs `:compiler nil` |
| `:compression` | `nil` | true, or a zstd level, to compress the delivered image; see Compression |

When a removed thing is used after all, the error says which option would
have kept it: `EVAL is not in this program: it was delivered with :EVAL NIL.`

### From a system definition

A system that ASDF makes an executable of, with `:build-operation
"program-op"`, can have polaroid deliver it instead:

```lisp
(defsystem "my-program"
  :defsystem-depends-on ("polaroid")
  :class "polaroid:system"
  :depends-on (...)
  :components (...)
  :build-operation "polaroid:deliver-op"
  :build-pathname "bin/my-program"
  :entry-point "my-program:main"
  :deliver (:level 3
            :keep-packages ("MY-PROGRAM")
            :keep-symbols ("IRONCLAD:SHA256")))
```

`(asdf:make "my-program")` then loads the system and delivers it. `:deliver`
holds `deliver`'s arguments after the first two; symbols in it are written as
strings, since the definition is read before the system's packages exist.
The program starts as one made by `program-op` does: restore hooks run, the
entry point is called, and its value decides the exit status. Like
`program-op`, the operation ends the Lisp that performs it, and wants no
other threads running.

To deliver a system another way for once, bind `polaroid:*deliver-options*`
around `asdf:make`; what is in it comes first:

```lisp
(let ((polaroid:*deliver-options* '(:census t)))
  (asdf:make "my-program"))
```

`deliver-op` is a `program-op`, and nothing else about the build changes.
The image is still saved by ASDF's method for `image-op`, through
`uiop:dump-image`, so image dump hooks run; polaroid takes over where that
would call `save-lisp-and-die`. A definition that has replaced that method
keeps its effect. The usual one is to compress:

```lisp
#+sb-core-compression
(defmethod asdf:perform ((o asdf:image-op) (c asdf:system))
  (uiop:dump-image (asdf:output-file o c) :executable t :compression t))
```

With this in the `.asd`, the delivered program is compressed, and on an SBCL
that cannot compress it is not, as before. `:compression` in `:deliver` or
in `*deliver-options*` overrides what the method asks for.

ASDF has to be able to find polaroid: put it or a link to it where ASDF
looks, `~/common-lisp/` or Quicklisp's `local-projects`.
`examples/coreutils/lcu.asd` is the core utilities defined this way (`make
coreutils-asdf`, and `make coreutils-asdf-compressed` with the method
above).

### Compression

`:compression t` has SBCL compress the delivered image with zstd, as
`save-lisp-and-die` does; an integer is a level other than the default, 9.
It needs an SBCL built with `:sb-core-compression`, and is refused at once
on one that is not. Only the delivered image is compressed, not the ones
polaroid runs through on the way.

Compression and shaking add up, since what is left after shaking compresses
about as well as what was there before. cleek, with its compiler:

| | on disk | `cleek --version` |
| --- | --- | --- |
| as saved | 77.3 MB | 32 ms |
| as saved, compressed | 12.5 MB | 67 ms |
| delivered | 33.8 MB | 30 ms |
| delivered, compressed | 7.2 MB | 50 ms |

A compressed image is not mapped into memory but decompressed into it, all
of it, every time the program starts: that is the price, and it is in
proportion to what is decompressed. The core utilities at level 5 go from
8.2 MB to 2.4 (2.2 at level 19) and from starting in 5 ms to 10. Every row
passes its suite. Compression makes the program no smaller in memory.

### Keeping

Shaking keeps what the top-level function can reach and what you tell it to
keep. Tell it about anything the program finds by name at run time: symbols
it reads, `intern`s or looks up with `find-symbol`, and functions called from
code evaluated or loaded at run time.

| option | |
| --- | --- |
| `:keep-packages` | packages to keep whole |
| `:keep-externals` | packages whose exported symbols to keep (default `COMMON-LISP`) |
| `:keep-symbols` | further symbols |
| `:documentation`, `:source-locations` | true to keep docstrings, and the record of where definitions came from |
| `:base-strings` | packages whose global variables hold read-only text, to store a byte per character |
| `:undefine` | functions to remove outright |
| `:require` | true to leave ASDF hooked into `require` |
| `:census` | print what the shaken image is made of |
| `:explain` | see below |

A program that reads nothing at run time can pass `:keep-externals '()`; one
that evaluates what its user types needs `COMMON-LISP` and whatever else the
user may name.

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

## Without CLOS

A program that defines no classes still runs on CLOS, because SBCL does:
printing any object calls the generic function `print-object`, closing a
stream calls the generic function `close`. Behind every generic function
stands a megabyte of code that works out which methods apply to which
classes and generates the code to call them, and as much again in classes,
slot definitions and caches for it to work on.

Once a program is delivered and can define nothing, all of that has one
answer per class, and the answer can be worked out beforehand. So each
generic function still alive is frozen (`frozen.lisp`): for every class in
the image CLOS is asked, while it is there to ask, what a call on an
instance would run, and the answers go in a table by class. An ordinary
function that looks up its first argument's class takes the generic
function's place. 172 methods on `print-object` go on printing structures,
conditions, hash tables and pathnames as before.

Then CLOS goes, and what tied the rest of the image to it. These were found
one at a time, by asking the census what still referred to CLOS's objects
(`POLAROID_HOLDERS_OF=CLOS`):

- each structure type's layout carries a table of the functions that read
  and write its slots, for `slot-value`, which is also what kept every
  accessor of every structure whether anything called it or not;
- a method that calls `call-next-method` has, among its code's constants, a
  list holding the method itself, for the error message;
- a call to `make-instance` of a class named in the source has a compiled
  constructor among its constants;
- the layouts of CLOS's own classes list their slot definitions;
- CLOS's own variables hold the classes it knows by heart.

This serves a generic function that dispatches on its first argument alone,
as all of SBCL's own that matter do. A program with classes of its own needs
CLOS to make their instances and read their slots, and is refused.

`:structure-info nil` is the part of this a program with classes can have:
CLOS forgets the slots of structure classes, the tables go, and with them
the accessors nothing calls. `slot-value` and `with-slots` then fail on a
structure; accessors, printing and dispatch do not change.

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

## On x86-64

On arm64 the collector is told of every reference there is, and shaking can
go by what it finds. On x86-64 SBCL leaves three kinds out, each safe to
leave out for as long as packages hold every symbol, which is what shaking
undoes; and saving an image there needs what removing the compiler would
take. Each was found by a delivered program crashing.

- **Calls to permanent names** (`cells.lisp`). A symbol there has no cell
  for its function. Code calls through a table of addresses outside the
  heap, and lists the entries it calls through, so that the collector keeps
  their names. It does not list the ones SBCL takes to be permanent: every
  function of `COMMON-LISP` and the exported ones of sixteen of its own
  packages, 19,000 of the 54,000 calls in a fresh image. So before a shake
  the machine code of every function is read for the calls it makes, and
  the lists are completed. What SBCL does list is the check: the first time
  through, every call it records has to be among those found, or delivery
  stops rather than guess.
- **Calls from C.** The runtime calls thirteen functions through entries
  whose numbers it was built knowing: the one that signals an error a trap
  has found, the two around a collection, the ones for running out of stack
  or heap. A name dropped gives its entry up to the next function defined,
  and the runtime calls that. They are kept by name.
- **Jumps from assembly.** The routines for arithmetic on numbers of any
  kind jump straight to the function that does the work, `%negate` or
  `two-arg-<`, by its address. With the compiler in the image something
  else mentions those names; without, nothing does. The routines' code is
  read for where it jumps, and what is there is kept.
- **The disassembler.** SBCL packs code down as it saves an image, and to
  move a function it reads its machine code for what moving changes. So
  delivery needs the disassembler to its last step, and removing the
  compiler spares it. Up to SBCL 2.5 what the disassembler knows of an
  instruction hangs off the symbol that names it, and those symbols are
  kept too. In a program delivered without the compiler, what it knows of
  the instructions, most of a megabyte, is forgotten the moment saving has
  read the code; its functions stay. Such a program cannot save an image of
  itself, and says so if it tries.

Two things are kept differently:

- A class's layout lives in a space of its own, and a store into one has to
  be reported to the collector the way SBCL's own are, or what was stored is
  collected.
- A function's debug information also lists the instructions in it that may
  fault and are meant to: code that reads through a pointer without asking
  first whether anything is there, and leaves the runtime to see that the
  fault was provided for. Some nine hundred pieces of code have such a
  list, and the function a new thread starts in is among them. From level
  2, code shares one debug information that says nothing; those nine
  hundred keep their own.

`examples/kernel.lisp` is a program that goes to all of these places.

Sizes there, SBCL 2.7.0 on Linux, each program behaving at every level as it
does saved without delivery:

| program | as saved | level 1 | 2 | 3 | 4 | 5 |
| --- | --- | --- | --- | --- | --- | --- |
| hello-world | 37.3 MB | 30.5 | 23.3 | 15.7 | 13.1 | 10.0 |
| kernel calls | 37.4 MB | 31.1 | 23.9 | 16.5 | 13.6 | 10.5 |
| core utilities | 37.5 MB | 30.6 | 23.3 | 15.9 | 14.6 | 10.0 |

cleek, delivered with its compiler, is 36.4 MB of 76.3 and passes its 212
cases. The same programs pass on SBCL 2.5.10 and on `master`.

All of this is for SBCL as it is built for Linux, with code in a space of
its own. Built otherwise, x86-64 code calls through the table in another
form, which polaroid does not read; the check stops such a delivery before
it shakes anything.

## Open

- x86-64 keeps the disassembler's functions in a program delivered without
  the compiler, because saving needs them; only its tables go. Drawing up
  early the lists that saving makes with it, so that the last rounds could
  drop it whole, gave a program that crashed printing a float: the lists
  were out of date by the time they were used.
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
- Instances without CLOS. `:clos nil` refuses a program with classes of
  its own. Their instances could be served the way generic functions are:
  constructors are already compiled, a method reads its slots by position,
  and `slot-value` needs only the table the layout has. What is missing is
  `make-instance` for a class chosen at run time and the default methods of
  the initialization protocol, which are CLOS's own code. That is the 4 MB
  between the web application and parity.
- What is left at level 5, in an 8 MB image: the type system, streams,
  `format`, the reader (0.1 MB of it, held by `name-char`), tracing (0.14
  MB), foreign types (0.1 MB), and symbol names, which LispWorks replaces
  by one shared name at its level 5 (about 0.4 MB).
- The pretty printer (0.26 MB) is still there at every level. Taking it out
  means stand-ins for the half-dozen functions `pprint-logical-block`
  expands into.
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

## Status

What still works once delivered, and how much smaller it is, is on one page.
Continuous integration makes it for Linux and macOS and puts it on the
`gh-pages` branch; `make status` makes it for the machine it is run on, in
`build/status/site/index.html`.

A row is a program or a library:

- hello-world, the core utilities, `examples/dynamic.lisp`, a program that
  defines classes, methods and functions as it runs, and
  `examples/kernel.lisp`, one that goes where only SBCL's runtime and
  assembly routines call;
- the test suites of the libraries in `conformance/status/libraries.txt`,
  fifty of the most used of Quicklisp.

A column is a platform and a level. The first table has the share of a
suite's tests that pass, marked where that is not what the suite does saved
without delivery; the second has the size of the executable, as delivered and
with `:compression t`. Below them is a list of every cell that is marked,
with what differs.

A library has no entry point, so its suite is given one
(`conformance/status/library-tests.lisp`): ASDF is asked what
`asdf:test-system` would do, all of it but the tests is done at build time,
and the program made performs the tests. The library is not changed. The
suite is run once beforehand, and what it finds by name then is kept, as a
program's author would keep it; so are docstrings, which some suites read.
Nothing else is given but the level.

    make status                          # everything, on this machine
    make libraries LIBRARIES="netaddr cl-ppcre"
    make libraries INSTALL=1             # let Quicklisp fetch what is missing

The nightly run tests three SBCLs: the oldest supported, the newest release,
and `master`, so that what the next release breaks is known before it is out.
A push tests the newest release alone.

Where it works:

- **macOS, arm64**: what polaroid is written on.
- **Linux, arm64**: as macOS; images are about a tenth larger.
- **Linux, x86-64**: since the changes described under "On x86-64".

Suites that start threads or watch the clock do not behave the same twice.
One that differs from itself undelivered is run again, and so is the
undelivered one, before the difference is believed.

The first run of the full matrix found that hello-world on SBCL 2.5.10 at
level 4 did not start with no terminal to open. CLOS chooses, for a generic
function with few methods on few classes, to dispatch through a decision
tree generated for just those methods. The trees are generated while there
is a compiler, but the last shake takes more methods away, and the tree for
what is left is another tree. Starting with no terminal, 2.5.10 calls
`output-stream-p`, which is generic there; two of its three methods had
gone with the classes they were for, and a program without an evaluator
cannot generate anything. Without an evaluator CLOS is now given a tree
only where the tree is to be had, and a table otherwise.

What the page found in its first day, all of it since fixed, came of one
cause: stripping debug information changes what a function answers when
asked its name, and more code asks than the debugger. CLOS took the name
for a list, so a stripped image could not define a class with accessors, or
run a `defmethod` compiled into a function (iterate's suite). named-readtables
tells the reader's own dispatching function from a user's by its name.
And a function's docstring lives in its debug information, where
`:documentation t` did not reach (CFFI's suite).

## Other SBCL versions

The core utilities at level 5 (`make coreutils` with `SBCL=` set), each
build passing its 101 cases:

| SBCL | size | |
| --- | --- | --- |
| 2.5.2 | 18.4 MB | the compiler is kept: its CLOS cannot do without |
| 2.5.10 | 7.8 MB | |
| 2.6.1 | 7.8 MB | |
| 2.6.6 (Homebrew) | 7.6 MB | |
| 2.6.7 (Roswell, from source) | 8.1 MB | |
| 2.7.0 (Roswell, binary) | 8.9 MB | |

cleek was delivered and passed its suite on all six before levels and
`:clos nil` were written (33.8 to 37.0 MB with the compiler, 30.2 to 31.9
without); it has been run again since only on 2.6.7.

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
