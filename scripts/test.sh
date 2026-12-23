#!/usr/bin/env bash
# Runs the unit tests. Extra arguments go to `swift test` (for example --filter Routing).
source "$(dirname "$0")/common.sh"

use_clean_manifest_api_if_needed
cd "$ROOT"
flags=()
if [[ -n "${SWIFTPM_CUSTOM_LIBS_DIR:-}" ]]; then
  # The manifest workaround also drops SwiftPM's automatic search path for swift-testing.
  frameworks="$(xcode-select -p)/Library/Developer/Frameworks"
  flags=(-Xswiftc "-F$frameworks" -Xlinker "-F$frameworks" -Xlinker -rpath -Xlinker "$frameworks"
         -Xlinker -rpath -Xlinker "$(xcode-select -p)/Library/Developer/usr/lib")
fi
[[ -x "$VENDOR/xray" ]] || "$ROOT/scripts/fetch-core.sh"
XRAY_BIN="${XRAY_BIN:-$VENDOR/xray}" swift test "${SWIFTPM_FLAGS[@]}" ${flags[@]+"${flags[@]}"} "$@"
