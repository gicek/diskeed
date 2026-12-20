SHELL := /bin/zsh
.DEFAULT_GOAL := help
MAKEFLAGS += --no-builtin-rules --no-print-directory

# Uses Xcode even when xcode-select points to the Command Line Tools. Set DEVELOPER_DIR to choose another version.
ifndef DEVELOPER_DIR
XCODE_SELECTED := $(shell xcode-select -p 2>/dev/null)
DEVELOPER_DIR := $(or $(filter-out %/CommandLineTools,$(XCODE_SELECTED)),/Applications/Xcode.app/Contents/Developer)
endif
export DEVELOPER_DIR

BUNDLE_ID := com.gicek.diskeed
PROJECT := Diskeed.xcodeproj
DERIVED_DATA := build/DerivedData
DEBUG_APP := build/debug/Diskeed.app
RELEASE_APP := build/release/Diskeed.app
APPEX := Contents/PlugIns/DiskeedFinderExtension.appex
KIT := Packages/DiskeedKit
SOURCES := Diskeed FinderExtension cli scripts $(KIT)/Package.swift $(KIT)/Sources $(KIT)/Tests
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Shows only warnings and errors. For the complete output: make build XCODEBUILD_FLAGS=
XCODEBUILD_FLAGS ?= -quiet

# The compiler leaves some warnings as warnings even when they are set to count as errors, so the output is read as well.
# Usage: command 2>&1 | $(call STRICT,name of the log)
define STRICT
tee $(CURDIR)/build/$(1).log; s=$${pipestatus[1]}; \
	if grep -q ': warning: ' $(CURDIR)/build/$(1).log; then echo "error: the $(1) has warnings" >&2; exit 1; fi; exit $$s
endef

# macOS registers the copy that a build leaves in DerivedData, so it is moved out of there.
DERIVED_APP := $(DERIVED_DATA)/Build/Products/Debug/Diskeed.app

# Only one copy of the app may be registered. Otherwise the Finder menu could open the other one.
# Usage: $(call LAUNCH,app to start,other app)
define LAUNCH
	@pluginkit -r $(CURDIR)/$(2)/$(APPEX) 2>/dev/null || true
	@scripts/unregister_apps.sh $(dir $(2))
	@$(LSREGISTER) -f $(CURDIR)/$(1); pluginkit -a $(CURDIR)/$(1)/$(APPEX) || true
	open $(1)
endef

.PHONY: help project open build run release run-release dist publish bump quit fresh test check stress lint format strings \
	strings-check icon dmg-art clean

help: ## Show this help
	@awk 'BEGIN { FS = ":.*## " } /^[a-z-]+:.*## / { printf "  %-12s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

project: ## Generate Diskeed.xcodeproj from project.yml
	@xcodegen generate --quiet

open: project ## Open the project in Xcode
	open $(PROJECT)

build: project ## Build the debug app to build/debug
	@mkdir -p build
	xcodebuild -project $(PROJECT) -scheme Diskeed -configuration Debug \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) $(XCODEBUILD_FLAGS) build \
		2>&1 | $(call STRICT,build)
	@rm -rf $(DEBUG_APP) && mkdir -p $(dir $(DEBUG_APP)) && ditto $(DERIVED_APP) $(DEBUG_APP)
	@pluginkit -r $(CURDIR)/$(DERIVED_APP)/$(APPEX) 2>/dev/null || true
	@rm -rf $(DERIVED_APP); scripts/unregister_apps.sh $(DERIVED_DATA)
	@echo "==> $(DEBUG_APP)"

run: quit build ## Build and start the debug app (not optimized, so speeds are too low)
	$(call LAUNCH,$(DEBUG_APP),$(RELEASE_APP))

release: check ## Check, then build the signed app and zip to build/release (not notarized)
	scripts/release.sh release

run-release: quit release ## Build and start the release app, for daily use
	$(call LAUNCH,$(RELEASE_APP),$(DEBUG_APP))

bump: ## Raise the build number, set VERSION=x.y.z if given, and create the release notes templates
	scripts/bump_version.sh $(VERSION)

dist: check ## Check, release, then the notarized DMG and zip and the signed appcast to build/dist
	scripts/release.sh dist

publish: ## Upload build/dist as the GitHub release, which offers it to every installed copy
	scripts/publish.sh

quit: ## Quit Diskeed. The app asks first if a transfer or benchmark is running
	@if pgrep -xq Diskeed; then \
		osascript -e 'tell application id "$(BUNDLE_ID)" to quit' >/dev/null 2>&1; \
		for i in {1..20}; do pgrep -xq Diskeed || exit 0; sleep 0.5; done; \
		echo "error: Diskeed is still running, perhaps with an unfinished transfer or benchmark" >&2; exit 1; fi

fresh: quit build ## Start like the first time: erase settings, history, caches and permissions
	@tccutil reset All $(BUNDLE_ID) >/dev/null
	@defaults delete $(BUNDLE_ID) 2>/dev/null || true
	@rm -rf "$(HOME)/Library/Application Support/Diskeed"
	$(call LAUNCH,$(DEBUG_APP),$(RELEASE_APP))

# Through xcodebuild, since swift test of Xcode 26 does not compile the string catalog that the tests read.
test: ## Run the unit tests of DiskeedKit
	@mkdir -p build
	cd $(KIT) && xcodebuild test -scheme DiskeedKit -destination 'platform=macOS,arch=arm64' \
		-derivedDataPath $(CURDIR)/build/kit -quiet 2>&1 | $(call STRICT,test)

# An optimized CLI only. Do not register a development app or its Finder extension.
STAGE ?= smoke
export VOLUME STAGE
stress: project ## Check copies on VOLUME=/Volumes/... up to STAGE=smoke, small, mixed, many or large, or run tree alone
	@mkdir -p build
	xcodebuild -project $(PROJECT) -scheme diskeed-cli -configuration Release -destination 'platform=macOS,arch=arm64' \
		-derivedDataPath build/stress-dd CODE_SIGNING_ALLOWED=NO -quiet build 2>&1 | $(call STRICT,stress)
	@python3 scripts/stress_copy.py build/stress-dd/Build/Products/Release/diskeed-cli "$$VOLUME" --through "$$STAGE"

check: lint test build strings-check ## Check the format, tests, build and translations. Required for every change
	@echo "==> All checks passed"

lint: ## Check the code format
	@swift format lint --strict --parallel --recursive $(SOURCES)

format: ## Format the code
	@swift format --in-place --parallel --recursive $(SOURCES)

strings: build ## Update the string catalogs with the texts in the code
	@swift scripts/strings.swift sync $(DERIVED_DATA)

strings-check: ## Check that the string catalogs are complete (after a build)
	@swift scripts/strings.swift check $(DERIVED_DATA)

icon: ## Build the app icon from design/logo
	swift scripts/make_icon.swift design/logo/diskeed-logo-1024-background.png Diskeed/Resources/AppIcon.icns

dmg-art: ## Draw the background and the volume icon of the DMG to design/dmg
	swift scripts/make_dmg_art.swift Diskeed/Resources/AppIcon.icns design/dmg

clean: ## Remove all build output and unregister its apps
	@for app in $(DEBUG_APP) $(RELEASE_APP); do pluginkit -r $(CURDIR)/$$app/$(APPEX) 2>/dev/null || true; done
	@scripts/unregister_apps.sh build
	rm -rf build $(KIT)/.build
