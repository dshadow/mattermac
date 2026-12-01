# Mattermac developer commands. Run `make help` for the list.

PROJECT     := Mattermac.xcodeproj
SCHEME      := Mattermac
DESTINATION := platform=macOS,arch=arm64
XCODEBUILD  := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -destination '$(DESTINATION)'
CORE        := Packages/MattermacCore
FORMAT_PATHS := Mattermac MattermacTests $(CORE)/Package.swift $(CORE)/Sources $(CORE)/Tests

.DEFAULT_GOAL := help
.PHONY: help build run verify debug logs telemetry local-test release \
	test test-core test-app lint format check clean

help: ## Show available commands
	@awk 'BEGIN {FS = ":.*## "} /^[a-z-]+:.*## / {printf "  %-12s %s\n", $$1, $$2}' $(MAKEFILE_LIST)

build: ## Build Debug app
	$(XCODEBUILD) -configuration Debug -derivedDataPath tmp/DerivedData build

run: ## Build Debug and relaunch the app (quits a running copy)
	script/build_and_run.sh

verify: ## Build, launch and check the app starts
	script/build_and_run.sh --verify

debug: ## Build and run under lldb
	script/build_and_run.sh --debug

logs: ## Build, launch and stream app logs
	script/build_and_run.sh --logs

telemetry: ## Build, launch and stream app telemetry
	script/build_and_run.sh --telemetry

local-test: ## Start local Docker Mattermost and launch against it
	script/build_and_run.sh --local-test

release: ## Build Release and verify signature, architecture and version
	script/build_release.sh

test: test-core test-app ## Run all tests

test-core: ## Run MattermacCore package tests
	swift test --package-path $(CORE) --scratch-path tmp/PackageBuild -Xswiftc -warnings-as-errors

# XCTest loads ad hoc package frameworks into the self-signed host. Keep this
# test-only runtime exception and its products separate from normal app builds.
test-app: ## Run hosted app tests
	$(XCODEBUILD) -configuration Debug -derivedDataPath tmp/TestDerivedData \
		ENABLE_HARDENED_RUNTIME=NO test

lint: ## Check formatting
	xcrun swift-format lint --strict --recursive $(FORMAT_PATHS)

format: ## Apply formatting
	xcrun swift-format format --in-place --recursive $(FORMAT_PATHS)

check: lint test ## Full pre-PR gate: lint, tests, Release build, whitespace
	$(XCODEBUILD) -configuration Release -derivedDataPath tmp/DerivedData build
	git diff --check

clean: ## Remove build products in tmp/
	rm -rf tmp/DerivedData tmp/TestDerivedData tmp/ReleaseDerivedData tmp/PackageBuild
