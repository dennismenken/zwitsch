# Makefile for Zwitsch
#
# Targets:
#   generate  Generate the Xcode project from project.yml via xcodegen.
#   build     Debug build through scripts/build.sh.
#   test      Run the Swift Testing suite.
#   app       Release build, ad-hoc codesign, copy the .app bundle to ./build.
#   lint      Lint the Swift sources with swift-format (read-only, fails on issues).
#   format    Format the Swift sources in place with swift-format.
#   clean     Remove generated project and build artifacts.

PROJECT := Zwitsch.xcodeproj
SCHEME := Zwitsch
BUILD_DIR := build
DERIVED_DATA := $(BUILD_DIR)/DerivedData
APP_NAME := Zwitsch.app
SWIFT_SOURCES := Sources Tests tools

.PHONY: generate build test app lint format clean

generate:
	xcodegen generate

build:
	bash scripts/build.sh

test:
	bash scripts/build.sh --test

# Uses Apple's swift-format, bundled with the Xcode toolchain (no extra install).
# Configuration lives in .swift-format. `lint` is strict, so it exits non-zero
# on any finding, which is what the CI lint job relies on.
lint:
	swift format lint --strict --recursive $(SWIFT_SOURCES)

format:
	swift format format --in-place --recursive $(SWIFT_SOURCES)
	@echo "==> Formatted $(SWIFT_SOURCES) in place"

app: generate
	@mkdir -p $(BUILD_DIR)
	xcodebuild \
		-project $(PROJECT) \
		-scheme $(SCHEME) \
		-configuration Release \
		-derivedDataPath $(DERIVED_DATA) \
		-destination 'platform=macOS' \
		build \
		CODE_SIGNING_ALLOWED=NO
	@rm -rf "$(BUILD_DIR)/$(APP_NAME)"
	@cp -R "$(DERIVED_DATA)/Build/Products/Release/$(APP_NAME)" "$(BUILD_DIR)/$(APP_NAME)"
	@codesign --force --deep --sign - "$(BUILD_DIR)/$(APP_NAME)"
	@echo "==> App bundle ready at $(BUILD_DIR)/$(APP_NAME)"

clean:
	@rm -rf $(BUILD_DIR)
	@rm -rf $(PROJECT)
	@echo "==> Cleaned build artifacts and generated project"
