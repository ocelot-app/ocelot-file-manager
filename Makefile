# Debug, or Release as it is distributed (project.yml): `make build CONFIG=Release`.
CONFIG ?= Debug

# A closed module joins the build when it is checked out beside the core, as
# Pro/ or ../ocelot-pro: its module.mk, included at the end, names its sources
# and adds its rules. `PRO=0` leaves the module out.
PRO ?= 1
PRO_DIR := $(firstword $(wildcard Pro ../ocelot-pro) Pro)
export OCELOT_PRO_SOURCES := $(PRO_DIR)/none
export OCELOT_PRO_TESTS := $(PRO_DIR)/none
export OCELOT_PRO_FLAG :=

# The app replaces itself with a newer version from the site (Sources/*/Update).
# `SELF_UPDATE=0` leaves that code out of the app, for a build that something
# else updates. The tests still compile and run it.
SELF_UPDATE ?= 1
ifeq ($(CONFIG),AppStore)
  override SELF_UPDATE := 0
endif
ifeq ($(SELF_UPDATE),1)
  export OCELOT_UPDATE_FLAG := OCELOT_SELF_UPDATE
  export OCELOT_UPDATE_EXCLUDES := */NoUpdate/**
else
  export OCELOT_UPDATE_FLAG :=
  export OCELOT_UPDATE_EXCLUDES := */Update/**
endif

# The app icon is the author's mark, not part of the open-source core: a
# build from this repository shows the plain folder.
export OCELOT_APP_ICON := Resources/AppIcon.icon
# The readers' changelog, a file at the root: scripts/release.sh takes a
# release's notes for the update window from its section.
export OCELOT_CHANGELOG ?= CHANGELOG.md

DD := DerivedData.noindex
# The bundle shows as "Ocelot File Manager"; the process is "OcelotFM" (another
# app from the Mac App Store is called "Ocelot").
APP = $(DD)/Build/Products/$(CONFIG)/Ocelot File Manager.app

# Test classes run in parallel processes (about twice as fast). SERIAL=1 runs
# them one at a time, for a timing-sensitive test that needs a quiet machine.
SERIAL ?= 0
ifeq ($(SERIAL),1)
  PARALLEL_TESTS := NO
else
  PARALLEL_TESTS := YES
endif

# Style: Apple's swift-format on its default configuration (.swift-format),
# from the Xcode toolchain. `make lint` fails on any finding.
SWIFT_DIRS := $(wildcard Sources Tests Tools PluginSDK)

.PHONY: gen print-app build test test-highload test-fuzz run check clean format lint docs strings strings-check
format:
	xcrun swift-format format --in-place --recursive --parallel $(SWIFT_DIRS)
lint:
	xcrun swift-format lint --strict --recursive --parallel $(SWIFT_DIRS)
	@if [ -x scripts/names-check.py ]; then scripts/names-check.py; fi
	@scripts/check-docs.py
	@for class in $$(grep -rhoE 'class [A-Za-z]+LoadTests' Tests $(wildcard $(OCELOT_PRO_TESTS)) | cut -d' ' -f2); do \
	  echo " $(HIGHLOAD_TESTS) " | grep -q "/$$class " || \
	  { echo "lint: $$class is a load test missing from HIGHLOAD_TESTS in the Makefile"; exit 1; }; done
gen:
	xcodegen generate
# Where the build puts the app; scripts/update-selftest.sh copies it from there.
print-app:
	@echo "$(APP)"
# This Mac's architecture: naming it spares xcodebuild a guess between the
# destinations of one Mac, which it reports as a warning.
DESTINATION := platform=macOS,arch=$(shell uname -m)
# A build has no warnings but those marked on purpose: the output goes
# through scripts/check-build-warnings.py, which fails the build on any other.
build: gen
	@mkdir -p $(DD)
	set -o pipefail; xcodebuild -project Ocelot.xcodeproj -scheme Ocelot -configuration $(CONFIG) \
	  -destination '$(DESTINATION)' -derivedDataPath $(DD) build 2>&1 | tee $(DD)/build.log
	scripts/check-build-warnings.py $(DD)/build.log
	@# A rebuild changes files inside the bundle but not the bundle's own date, and
	@# macOS keys its icon cache to that date: without this the Dock keeps an old icon.
	@touch "$(APP)"
# Classes that measure real delays (FSEvents latency, re-walk intervals): they
# run one at a time after the parallel batch, on the same build, because a
# machine busy with other test processes stretches every delay they measure.
TIMING_TESTS := FeaturesTests/FileSystemEventsTests FeaturesTests/BusyFolderSizeTests \
  FeaturesTests/FolderSizesTests FeaturesTests/FolderSizeFinishingTests \
  FeaturesTests/FileGridViewClickTests FeaturesTests/FreshListingTests \
  PluginHostTests/ColumnRefreshWatchersTests
# Load tests: speed at volume (thousands of files, time limits). They are
# not part of `make test` / `make check`: they compete for the disk with the
# parallel batch and say nothing about whether a feature works. Every class
# named `…LoadTests` belongs here (`make lint` checks); `make test-highload` runs them.
HIGHLOAD_TESTS := OcelotTests/EngineLoadTests OcelotTests/ArchiveUpdateLoadTests \
  OcelotTests/ZipWideRecordsLoadTests \
  FeaturesTests/PaneLoadTests
# Random copies and moves over random trees, checked for lost files
# (OperationFuzzTests). Not part of `make test` / `make check`: each run
# starts from another seed, so a failure there would not repeat. `make
# test-fuzz` runs SEEDS cases from FIRST; a finding names its seed, and
# `make test-fuzz FIRST=<seed> SEEDS=1` repeats it.
FUZZ_TESTS := OcelotTests/OperationFuzzTests
SEEDS ?= 5000
FIRST ?= $(shell date +%s)
XCB_TEST = xcodebuild -project Ocelot.xcodeproj -scheme Ocelot -destination '$(DESTINATION)' -derivedDataPath $(DD)

# The stamp marks the start, so the leftovers check sees only files this run wrote.
test: gen
	@mkdir -p $(DD) && touch $(DD)/.test-started
	set -o pipefail; $(XCB_TEST) test -parallel-testing-enabled $(PARALLEL_TESTS) \
	  $(addprefix -skip-testing:,$(TIMING_TESTS) $(HIGHLOAD_TESTS) $(FUZZ_TESTS)) 2>&1 | tee $(DD)/test.log
	scripts/check-build-warnings.py $(DD)/test.log
	$(XCB_TEST) test-without-building -parallel-testing-enabled NO $(addprefix -only-testing:,$(TIMING_TESTS))
	scripts/check-test-leftovers.sh $(DD)/.test-started
test-highload: gen
	$(XCB_TEST) test -parallel-testing-enabled NO $(addprefix -only-testing:,$(HIGHLOAD_TESTS))
# xcodebuild hands TEST_RUNNER_<NAME> to the tests as <NAME>.
test-fuzz: gen
	@echo "test-fuzz: $(SEEDS) cases from seed $(FIRST)"
	TEST_RUNNER_FUZZ_FIRST=$(FIRST) TEST_RUNNER_FUZZ_SEEDS=$(SEEDS) \
	  $(XCB_TEST) test -parallel-testing-enabled NO $(addprefix -only-testing:,$(FUZZ_TESTS))
# A running instance that does not quit would only be brought to the front
# by `open`, and the old build tested by mistake: stop instead. Only this
# user's instances count: another account's copy cannot be signalled and is
# not the one `open` brings to the front.
run: build
	-pkill -U "$$(id -u)" -x OcelotFM
	@i=0; while pgrep -U "$$(id -u)" -x OcelotFM >/dev/null && [ $$i -lt 50 ]; do sleep 0.1; i=$$((i+1)); done
	@if pgrep -U "$$(id -u)" -x OcelotFM >/dev/null; then \
	  echo "run: the running OcelotFM did not quit; quit it (Force Quit if needed), then make run again"; \
	  exit 1; fi
	open "$(APP)"
check: lint build strings-check test
# The user guide's shortcut page comes from the app's own menu table (a DEBUG
# launch flag writes it); ShortcutsDocumentTests fails when the page is stale.
docs: build
	"$(APP)/Contents/MacOS/OcelotFM" -OcelotWriteShortcutsDoc docs/user/shortcuts.md
# The String Catalogs follow the code: the compiler lists every localizable
# string it finds, this writes new keys into the catalogs and marks removed
# ones stale (docs/LOCALIZATION.md). Commit the catalogs it changes.
OBJECTS = $(DD)/Build/Intermediates.noindex/Ocelot.build/$(CONFIG)/Ocelot.build/Objects-normal/$(shell uname -m)
strings: build
	scripts/sync-strings.sh "$(OBJECTS)" $(MODULE_CATALOG)
# Every translation is complete, keeps its placeholders and fits its control
# (scripts/check-strings.swift); reads the build's .stringsdata, so it runs after build.
CATALOGS = Resources/Localizable.xcstrings Resources/InfoPlist.xcstrings $(MODULE_CATALOG)
# STRICT=1 (a release) also fails on keys not translated yet.
STRICT ?= 0
strings-check:
	scripts/sync-strings.sh --check "$(OBJECTS)"
	xcrun swift scripts/check-strings.swift $(if $(filter 1,$(STRICT)),--strict) \
	  $(addprefix --controls ,$(MODULE_CONTROLS)) "$(OBJECTS)" $(CATALOGS)
clean:
	rm -rf DerivedData.noindex Ocelot.xcodeproj

# The module's sources, its string table and rules of its own.
-include $(PRO_DIR)/module.mk
