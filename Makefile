# The cleek example: build it shaken and unshaken, and check that the shaken
# one behaves the same.

SBCL  ?= ros run --
CLEEK ?= $(HOME)/code/cleek

EXAMPLE = cd $(CLEEK) && $(SBCL) --non-interactive --load $(CURDIR)/examples/cleek.lisp < /dev/null

.PHONY: cleek reference check sizes clean

cleek: export OUT = $(CURDIR)/build/cleek
cleek:
	@mkdir -p build
	$(EXAMPLE)

reference: export OUT = $(CURDIR)/build/cleek-reference
reference: export CLEEK_SHAKE = 0
reference:
	@mkdir -p build
	$(EXAMPLE)

check: cleek reference
	python3 conformance/cleek_suite.py build/cleek --ref build/cleek-reference --cleek-dir $(CLEEK) --bench

sizes:
	@ls -l build/cleek build/cleek-reference | awk '{ printf "%6.2f MB  %s\n", $$5 / 1e6, $$9 }'

clean:
	rm -rf build
