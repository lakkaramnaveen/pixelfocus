# PixelFocus developer commands. Run `make` for the list.
.DEFAULT_GOAL := help
SHELL := /bin/bash

.PHONY: help setup test concurrency sanitize displays build universal run smoke scenarios edge notifications popups memory latency spaces overview windows energy install uninstall icon clean soak prefs-fuzz

help: ## Show this help
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "  \033[36mmake %-10s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

setup: ## Check the toolchain (Xcode Command Line Tools, Swift 5.9+, macOS 13+)
	@xcode-select -p >/dev/null 2>&1 || { echo "Installing Xcode Command Line Tools…"; xcode-select --install; exit 1; }
	@swift --version 2>/dev/null | head -1
	@v=$$(sw_vers -productVersion); echo "macOS $$v"; [[ $${v%%.*} -ge 13 ]] || { echo "macOS 13 or later is required"; exit 1; }
	@swift package resolve >/dev/null && echo "Ready. Try: make test && make run"

test: ## Unit tests (pure core, no GUI needed)
	swift test

concurrency: ## Build with complete strict-concurrency checking; fails on any warning
	@swift build -Xswiftc -strict-concurrency=complete 2>&1 | tee /dev/stderr | grep -qE "(warning|error):" && { echo "concurrency warnings"; exit 1; } || echo "strict concurrency: clean"

sanitize: ## Unit tests under Address and Thread Sanitizer
	swift test --sanitize=address
	swift test --sanitize=thread

build: ## Build build/PixelFocus.app (release)
	./build.sh

universal: ## Build an arm64 + x86_64 app
	UNIVERSAL=1 ./build.sh

run: build ## Build and run from the terminal (inherits the terminal's Accessibility access)
	-@build/PixelFocus.app/Contents/MacOS/PixelFocus quit >/dev/null 2>&1; sleep 1
	build/PixelFocus.app/Contents/MacOS/PixelFocus

smoke: build ## End-to-end test against the real app (briefly blacks out the screen)
	scripts/smoke-test.sh

scenarios: build ## Every command, mode and failure path against the real app (~5 min, blacks out the screen)
	scripts/scenarios.sh

edge: build ## Edge cases: front app killed/frozen/quitting, storms, hammer, drags, clicks on black (~1.5 min, drives the pointer)
	scripts/edge-cases.sh

latency: build ## How fast the black follows: app switch, ⌘`, shortcut and CLI toggle, animations on/off (~1.5 min)
	scripts/latency.sh

notifications: build ## Notification banners: lit where they are, the rest stays black (~20 s, posts real notifications)
	scripts/notifications.sh

memory: build ## Works the app hard, then Apple's leaks (no leaks) and its memory footprint (settles) (~2 min)
	scripts/memory.sh

popups: build ## Dialogs and alerts of other apps and scripts: lit at once and while they animate (~20 s)
	scripts/popups.sh

spaces: build ## Full screen, switching Spaces (⌃← / ⌃→), native tabs (~40 s, sends keys)
	scripts/spaces.sh

displays: build ## Two or more displays: the window lit on each, straddling, corners, built-in only (~40 s)
	scripts/displays.sh

prefs-fuzz: build ## Launch with each preference damaged (wrong type, garbage, extremes): must start and turn on (~1 min)
	scripts/prefs-fuzz.sh

overview: build ## Mission Control, App Exposé, Show Desktop: the black steps aside and comes back (~30 s)
	scripts/overview.sh

windows: ## Live check: Chrome small / Zoom / Fill / full screen vs. the menu bar (drives Chrome, ~30 s)
	swift scripts/window-states.swift

energy: build ## Measure CPU and wakeups in each state
	scripts/energy.sh

install: ## Build and install to /Applications (+ the `pixelfocus` CLI)
	./install.sh

uninstall: ## Remove the app, CLI, login item and settings
	./uninstall.sh

icon: ## Regenerate Resources/AppIcon.icns
	swift scripts/make-icon.swift

clean: ## Remove build products
	rm -rf .build build

soak:  ## randomized property tests over 50 seeds
	scripts/soak.sh
