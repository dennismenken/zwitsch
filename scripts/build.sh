#!/usr/bin/env bash
set -euo pipefail

# Resolve the project root relative to this script so the build works
# regardless of the current working directory.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${PROJECT_ROOT}"

PROJECT="Zwitsch.xcodeproj"
SCHEME="Zwitsch"

echo "==> Generating Xcode project via xcodegen"
xcodegen generate

# Decide between a plain build and a test run based on the first argument.
MODE="build"
if [[ "${1:-}" == "--test" ]]; then
  MODE="test"
fi

# Prefer xcbeautify for readable output if it is available; otherwise fall
# back to the raw xcodebuild stream. In both cases the xcodebuild exit code
# is preserved via PIPESTATUS so failures are never swallowed.
filter() {
  if command -v xcbeautify >/dev/null 2>&1; then
    xcbeautify
  else
    # Keep warnings and errors, drop the noisiest progress lines.
    grep -E -v '^(    |\t)?(CompileSwiftSources|CompileC|Ld|CodeSign|ProcessInfoPlistFile|CpResource|RegisterExecutionPolicyException|Touch|CreateBuildDirectory|WriteAuxiliaryFile|MkDir|ProcessProductPackaging|ClangStatCache|SwiftDriver|SwiftMergeGeneratedHeaders|SwiftEmitModule|ExtractAppIntentsMetadata|Copy|PhaseScriptExecution|GenerateDSYMFile) ' || true
  fi
}

echo "==> Running xcodebuild (${MODE})"
if [[ "${MODE}" == "test" ]]; then
  set -o pipefail
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -configuration Debug \
    -destination 'platform=macOS' \
    test \
    CODE_SIGNING_ALLOWED=NO 2>&1 | filter
  EXIT_CODE=${PIPESTATUS[0]}
else
  set -o pipefail
  xcodebuild \
    -project "${PROJECT}" \
    -scheme "${SCHEME}" \
    -configuration Debug \
    -destination 'platform=macOS' \
    build \
    CODE_SIGNING_ALLOWED=NO 2>&1 | filter
  EXIT_CODE=${PIPESTATUS[0]}
fi

if [[ ${EXIT_CODE} -ne 0 ]]; then
  echo "==> xcodebuild failed with exit code ${EXIT_CODE}" >&2
  exit ${EXIT_CODE}
fi

echo "==> Done"
