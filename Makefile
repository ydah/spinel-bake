# spinel-bake: bake the constants marked `# spinel: bake` into the source.
#
#   make deps    clone spinel at SPINEL_COMMIT into ./spinel and build it
#   make test    run the tests (test/run.rb) with that spinel
#   make unit    run the unit tests (test/unit), which need no spinel
#   make conformance-core SPINEL_CORE=path/to/spinel
#                run the conformance tests (test/conformance) with the
#                spinel of the branch build-time-init; SPINEL_CORE_SRC=its
#                checkout also checks that its guard is ours
#   make fuzz    the differential fuzz (test/fuzz/run.rb), SEEDS seeds from
#                START; SPINEL_GC_STRESS=2 SPINEL_GC_VERIFY=1 add the GC's checks
#   make bench   measure the examples of bench/bake (bench/bake/m0.md);
#                SPINEL_CORE=path/to/spinel adds the builds of method 1
#   make upgrade_spinel
#                move ./spinel to the master of spinel, build, test, and
#                write the commit to SPINEL_COMMIT
#   make check-spinel-master
#                build the master of spinel in ./spinel-master and test on it
#
# SPINEL is the spinel checkout. Set it in config.mk (not tracked) to use
# another one, e.g. `SPINEL = $(HOME)/src/spinel`. RUBY is the CRuby of the
# tool and of the oracle (4.0 or later).

-include config.mk
SPINEL ?= $(CURDIR)/spinel
RUBY ?= ruby
SPINEL_URL ?= https://github.com/matz/spinel.git
PIN := $(shell cat SPINEL_COMMIT)

.PHONY: deps test unit fuzz conformance-core bench check-pin upgrade_spinel check-spinel-master

deps:
	@if [ ! -d spinel/.git ]; then git clone --filter=blob:none $(SPINEL_URL) spinel; fi
	git -C spinel checkout -q $(PIN)
	$(MAKE) -C spinel deps
	$(MAKE) -C spinel -j4

# The build stops when the spinel checkout is not at the pin.
check-pin:
	@head=$$(git -C $(SPINEL) rev-parse HEAD); \
	if [ "$$head" != "$(PIN)" ]; then \
	  echo "spinel is at $$head, SPINEL_COMMIT is $(PIN): run make deps or make upgrade_spinel"; exit 1; fi

unit:
	$(RUBY) -e 'ARGV.each { |f| require File.expand_path(f) }' test/unit/*_test.rb

test: check-pin unit
	$(RUBY) test/run.rb $(SPINEL)/spinel

SEEDS ?= 20
START ?= 1
fuzz: check-pin
	$(RUBY) test/fuzz/run.rb $(SPINEL)/spinel --seeds $(SEEDS) --start $(START)

conformance-core:
	SPINEL_CORE_SRC=$(SPINEL_CORE_SRC) $(RUBY) test/conformance/run.rb --impl=core --spinel=$(SPINEL_CORE)

bench: check-pin
	$(RUBY) bench/bake/measure.rb $(SPINEL)/spinel $(SPINEL_CORE)

upgrade_spinel:
	git -C spinel fetch origin master
	git -C spinel checkout -q FETCH_HEAD
	$(MAKE) -C spinel deps
	$(MAKE) -C spinel -j4
	$(RUBY) test/run.rb spinel/spinel
	git -C spinel rev-parse HEAD > SPINEL_COMMIT
	@echo "SPINEL_COMMIT is now $$(cat SPINEL_COMMIT): commit it alone"

check-spinel-master:
	@if [ ! -d spinel-master/.git ]; then git clone --filter=blob:none $(SPINEL_URL) spinel-master; fi
	git -C spinel-master fetch origin master
	git -C spinel-master checkout -q FETCH_HEAD
	$(MAKE) -C spinel-master deps
	$(MAKE) -C spinel-master -j4
	$(RUBY) test/run.rb spinel-master/spinel
