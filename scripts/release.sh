#!/usr/bin/env bash
set -euo pipefail

# Build a release artifact for distribution via a personal Homebrew tap.
#
# This script reuses the same build path as the Makefile `app` target:
#   - generate the Xcode project with xcodegen
#   - build the Release configuration with xcodebuild (no signing during build)
#   - copy the .app bundle into ./build
#   - apply an ad-hoc code signature
#
# It then packages the bundle as Zwitsch.zip with ditto and prints the
# SHA-256 checksum, so the values can be filled into the GitHub Release and
# the Homebrew cask (Casks/zwitsch.rb).
#
# Usage:
#   bash scripts/release.sh
#
# Requirements: xcodegen, Xcode 26.2 (xcodebuild), ditto, shasum, codesign.

# Resolve the project root relative to this script so the build works
# regardless of the current working directory. This mirrors scripts/build.sh.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_ROOT}"

# Keep these in sync with the Makefile.
PROJECT="Zwitsch.xcodeproj"
SCHEME="Zwitsch"
BUILD_DIR="build"
DERIVED_DATA="${BUILD_DIR}/DerivedData"
APP_NAME="Zwitsch.app"
APP_PATH="${BUILD_DIR}/${APP_NAME}"
ZIP_PATH="${BUILD_DIR}/Zwitsch.zip"

require() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "==> Required tool not found: $1" >&2
    exit 1
  fi
}

require xcodegen
require xcodebuild
require ditto
require shasum
require codesign

echo "==> Generating Xcode project via xcodegen"
xcodegen generate

echo "==> Building Release configuration"
mkdir -p "${BUILD_DIR}"
xcodebuild \
  -project "${PROJECT}" \
  -scheme "${SCHEME}" \
  -configuration Release \
  -derivedDataPath "${DERIVED_DATA}" \
  -destination 'platform=macOS' \
  build \
  CODE_SIGNING_ALLOWED=NO

echo "==> Copying app bundle to ${APP_PATH}"
rm -rf "${APP_PATH}"
cp -R "${DERIVED_DATA}/Build/Products/Release/${APP_NAME}" "${APP_PATH}"

echo "==> Applying ad-hoc code signature"
codesign --force --deep --sign - "${APP_PATH}"

echo "==> Verifying signature"
codesign --verify --verbose "${APP_PATH}"

echo "==> Packaging ${ZIP_PATH} with ditto"
rm -f "${ZIP_PATH}"
ditto -c -k --keepParent "${APP_PATH}" "${ZIP_PATH}"

echo "==> Computing SHA-256"
SHA256="$(shasum -a 256 "${ZIP_PATH}" | awk '{print $1}')"

echo
echo "==> Release artifact ready"
echo "    artifact : ${ZIP_PATH}"
echo "    sha256   : ${SHA256}"
echo
echo "Next steps:"
echo "  1. Attach ${ZIP_PATH} to a GitHub Release."
echo "  2. Set the cask version and sha256 in Casks/zwitsch.rb:"
echo "       sha256 \"${SHA256}\""
echo "  3. Push the updated cask to your Homebrew tap."
