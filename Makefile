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

sizes:
	@ls -l $(BUILD)/cleek $(BUILD)/cleek-reference | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'

clean:
	rm -rf build
