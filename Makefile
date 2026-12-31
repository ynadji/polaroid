# The cleek example: build it shaken and unshaken, and check that the shaken
# one behaves the same.

SBCL  ?= ros run --
CLEEK ?= $(HOME)/code/cleek
BUILD ?= build
# Where the suite finds cleek's test logs.
DATA  ?= $(CLEEK)

EXAMPLE = cd $(CLEEK) && $(SBCL) --non-interactive --load $(CURDIR)/examples/cleek.lisp < /dev/null

.PHONY: cleek reference check sizes clean

cleek: export OUT = $(abspath $(BUILD))/cleek
cleek:
	@mkdir -p $(BUILD)
	$(EXAMPLE)

reference: export OUT = $(abspath $(BUILD))/cleek-reference
reference: export CLEEK_SHAKE = 0
reference:
	@mkdir -p $(BUILD)
	$(EXAMPLE)

check: cleek reference
	python3 conformance/cleek_suite.py $(BUILD)/cleek --ref $(BUILD)/cleek-reference --cleek-dir $(DATA) --bench $(SUITE_FLAGS)

# The same for a cleek that does not compile at run time, delivered without
# the compiler.  NO_COMPILER_CLEEK is a checkout of such a cleek.
NO_COMPILER_CLEEK ?= $(HOME)/code/cleek-no-compiler

.PHONY: check-no-compiler
check-no-compiler:
	$(MAKE) check CLEEK=$(NO_COMPILER_CLEEK) DATA=$(CLEEK) BUILD=$(BUILD)/no-compiler CLEEK_COMPILER=0 SUITE_FLAGS=--no-compiler

# The smallest program there is, three ways, to see what is left of SBCL
# when a program uses next to none of it.  hello-lw is the same program
# delivered by LispWorks at level 5.
HELLO = $(SBCL) --non-interactive --load examples/hello.lisp < /dev/null > /dev/null

.PHONY: hello hello-lw
hello:
	@mkdir -p $(BUILD)/hello
	OUT=$(abspath $(BUILD))/hello/hello-0 HELLO_SHAKE=0 $(HELLO)
	@for level in 1 2 3 4 5; do \
	  OUT=$(abspath $(BUILD))/hello/hello-$$level HELLO_LEVEL=$$level $(HELLO) || exit 1; \
	done
	@for f in hello-0 hello-1 hello-2 hello-3 hello-4 hello-5; do \
	  $(BUILD)/hello/$$f | grep -qx 'Hello, world!' || { echo "$$f does not say hello"; exit 1; }; \
	  ls -l $(BUILD)/hello/$$f | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'; \
	done

hello-lw:
	@mkdir -p $(BUILD)/hello
	OUT=$(abspath $(BUILD))/hello/hello.lw lw-console -build examples/hello.lw.lisp > /dev/null
	@$(BUILD)/hello/hello.lw | grep -qx 'Hello, world!'
	@ls -l $(BUILD)/hello/hello.lw $(BUILD)/hello/hello.lw.lwheap | awk '{ s += $$5 } END { printf "%6.2f MB  binary + heap\n", s / 1e6 }'

# Eighteen of the Unix core utilities in one program (examples/coreutils),
# delivered three ways and each checked against the system's own tools.
# coreutils-lw is the same from LispWorks at level 5.
LCU = $(SBCL) --non-interactive --load examples/coreutils/deliver.lisp < /dev/null > /dev/null

.PHONY: coreutils coreutils-lw
coreutils:
	@mkdir -p $(BUILD)/coreutils
	OUT=$(abspath $(BUILD))/coreutils/lcu-0 LCU_SHAKE=0 $(LCU)
	OUT=$(abspath $(BUILD))/coreutils/lcu-2 LCU_LEVEL=2 $(LCU)
	OUT=$(abspath $(BUILD))/coreutils/lcu $(LCU)
	@for f in lcu-0 lcu-2 lcu; do \
	  ls -l $(BUILD)/coreutils/$$f | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'; \
	  python3 conformance/coreutils_suite.py $(BUILD)/coreutils/$$f || exit 1; \
	done

# The same through ASDF: examples/coreutils/lcu.asd names polaroid's
# operation as the system's build operation, and ASDF:MAKE does the rest.
.PHONY: coreutils-asdf
coreutils-asdf:
	$(SBCL) --non-interactive --eval '(require :asdf)' --eval '(asdf:load-asd "$(CURDIR)/polaroid.asd")' --eval '(asdf:load-asd "$(CURDIR)/examples/coreutils/lcu.asd")' --eval '(asdf:make "lcu")' < /dev/null > /dev/null
	@mkdir -p $(BUILD)/coreutils && mv examples/coreutils/lcu $(BUILD)/coreutils/lcu-asdf
	@ls -l $(BUILD)/coreutils/lcu-asdf | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'
	python3 conformance/coreutils_suite.py $(BUILD)/coreutils/lcu-asdf

# The same compressed, asked for as system definitions ask PROGRAM-OP for it:
# by a method that saves the image their way.  Needs an SBCL built with
# :sb-core-compression.
.PHONY: coreutils-asdf-compressed
coreutils-asdf-compressed:
	$(SBCL) --non-interactive --eval '(require :asdf)' --eval '(asdf:load-asd "$(CURDIR)/polaroid.asd")' --eval '(defmethod asdf:perform ((o asdf:image-op) (c asdf:system)) (uiop:dump-image (asdf:output-file o c) :executable t :compression t))' --eval '(asdf:load-asd "$(CURDIR)/examples/coreutils/lcu.asd")' --eval '(asdf:make "lcu")' < /dev/null > /dev/null
	@mkdir -p $(BUILD)/coreutils && mv examples/coreutils/lcu $(BUILD)/coreutils/lcu-asdf-compressed
	@ls -l $(BUILD)/coreutils/lcu-asdf-compressed | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'
	python3 conformance/coreutils_suite.py $(BUILD)/coreutils/lcu-asdf-compressed

# What still works after delivery, as a page (conformance/status): the
# example programs and the test suites of the libraries listed in
# conformance/status/libraries.txt, each delivered at every level and
# compared with itself saved as it is.  LIBRARIES names systems to try
# instead of the list, and INSTALL=1 lets Quicklisp fetch what is missing.
# The page is $(BUILD)/status/site/index.html; continuous integration makes
# the same one for Linux and macOS.
.PHONY: programs libraries status
programs:
	python3 conformance/status/programs.py --sbcl "$(SBCL)" --out $(BUILD)/status/programs

libraries:
	python3 conformance/status/libraries.py --sbcl "$(SBCL)" --out $(BUILD)/status/libraries $(if $(INSTALL),--install) $(LIBRARIES)

status:
	-$(MAKE) programs
	$(MAKE) libraries
	python3 conformance/status/report.py --out $(BUILD)/status/site $(BUILD)/status/programs/results.json $(BUILD)/status/libraries/results.json

coreutils-lw:
	@mkdir -p $(BUILD)/coreutils
	OUT=$(abspath $(BUILD))/coreutils/lcu.lw lw-console -build examples/coreutils/deliver.lw.lisp > /dev/null
	@ls -l $(BUILD)/coreutils/lcu.lw $(BUILD)/coreutils/lcu.lw.lwheap | awk '{ s += $$5 } END { printf "%6.2f MB  binary + heap\n", s / 1e6 }'
	python3 conformance/coreutils_suite.py $(BUILD)/coreutils/lcu.lw

# A small web application: Hunchentoot, easy-routes, Djula and log4cl
# (github.com/vindarel/lisp-web-template-productlist), fetched into the
# build directory, delivered and asked for its pages.  web-lw is the same
# from LispWorks at level 5, compared with SBCL's unshaken build.
WEB_APP ?= $(abspath $(BUILD))/web/app
WEB = WEB_APP=$(WEB_APP) $(SBCL) --non-interactive --load examples/web/deliver.lisp < /dev/null > /dev/null

.PHONY: web web-lw
$(WEB_APP):
	@mkdir -p $(BUILD)/web
	git clone -q --depth 1 https://github.com/vindarel/lisp-web-template-productlist.git $(WEB_APP)

web: $(WEB_APP)
	OUT=$(abspath $(BUILD))/web/web-reference WEB_SHAKE=0 $(WEB)
	OUT=$(abspath $(BUILD))/web/web WEB_LEVEL=2 $(WEB)
	OUT=$(abspath $(BUILD))/web/web-no-compiler WEB_COMPILER=0 $(WEB)
	@for f in web web-no-compiler; do \
	  ls -l $(BUILD)/web/$$f | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'; \
	  python3 conformance/web_suite.py $(BUILD)/web/$$f --ref $(BUILD)/web/web-reference --bench || exit 1; \
	done

web-lw: $(WEB_APP)
	WEB_APP=$(WEB_APP) OUT=$(abspath $(BUILD))/web/web.lw lw-console -build examples/web/deliver.lw.lisp > /dev/null
	@ls -l $(BUILD)/web/web.lw $(BUILD)/web/web.lw.lwheap | awk '{ s += $$5 } END { printf "%6.2f MB  binary + heap\n", s / 1e6 }'
	python3 conformance/web_suite.py $(BUILD)/web/web.lw --ref $(BUILD)/web/web-reference --bench

# Maxima, the computer algebra system: its source fetched into the build
# directory, configured and compiled by its Lisp-only procedure, delivered
# and put through a batch of computations and its own test suite.
# maxima-lw compiles and delivers it with LispWorks; Maxima on LispWorks is
# not Maxima on SBCL, so that one is compared with its own level 0.
MAXIMA_VERSION ?= 5.49.0
MAXIMA ?= $(abspath $(BUILD))/maxima/src-tree
MAXIMA_DELIVER = $(SBCL) --non-interactive --load $(CURDIR)/examples/maxima/deliver.lisp < /dev/null > /dev/null

.PHONY: maxima maxima-lw
$(MAXIMA):
	@mkdir -p $(MAXIMA)
	curl -fsSL -o $(BUILD)/maxima/maxima.tar.gz "https://sourceforge.net/projects/maxima/files/Maxima-source/$(MAXIMA_VERSION)-source/maxima-$(MAXIMA_VERSION).tar.gz/download"
	tar -xzf $(BUILD)/maxima/maxima.tar.gz -C $(MAXIMA) --strip-components 1
	cd $(MAXIMA) && $(SBCL) --non-interactive --load configure.lisp --eval '(configure :interactive nil)' > /dev/null
	cd $(MAXIMA)/src && $(SBCL) --non-interactive --load maxima-build.lisp --eval '(maxima-compile)' > /dev/null 2>&1

maxima: $(MAXIMA)
	cd $(MAXIMA)/src && OUT=$(abspath $(BUILD))/maxima/maxima-reference MAXIMA_SHAKE=0 $(MAXIMA_DELIVER)
	cd $(MAXIMA)/src && OUT=$(abspath $(BUILD))/maxima/maxima MAXIMA_LEVEL=2 $(MAXIMA_DELIVER)
	cd $(MAXIMA)/src && OUT=$(abspath $(BUILD))/maxima/maxima-no-compiler MAXIMA_COMPILER=0 $(MAXIMA_DELIVER)
	@ls -l $(BUILD)/maxima/maxima-reference $(BUILD)/maxima/maxima $(BUILD)/maxima/maxima-no-compiler | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'
	python3 conformance/maxima_suite.py $(BUILD)/maxima/maxima --ref $(BUILD)/maxima/maxima-reference --bench --testsuite
	-python3 conformance/maxima_suite.py $(BUILD)/maxima/maxima-no-compiler --ref $(BUILD)/maxima/maxima-reference

maxima-lw: $(MAXIMA)
	cd $(MAXIMA)/src && lw-console -build $(CURDIR)/examples/maxima/compile.lw.lisp > /dev/null
	cd $(MAXIMA)/src && OUT=$(abspath $(BUILD))/maxima/maxima.lw0 MAXIMA_LEVEL=0 lw-console -build $(CURDIR)/examples/maxima/deliver.lw.lisp > /dev/null
	cd $(MAXIMA)/src && OUT=$(abspath $(BUILD))/maxima/maxima.lw lw-console -build $(CURDIR)/examples/maxima/deliver.lw.lisp > /dev/null
	@ls -l $(BUILD)/maxima/maxima.lw $(BUILD)/maxima/maxima.lw.lwheap | awk '{ s += $$5 } END { printf "%6.2f MB  binary + heap\n", s / 1e6 }'
	-python3 conformance/maxima_suite.py $(BUILD)/maxima/maxima.lw --ref $(BUILD)/maxima/maxima.lw0 --bench

sizes:
	@ls -l $(BUILD)/cleek $(BUILD)/cleek-reference | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'

clean:
	rm -rf build
