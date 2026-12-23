# Shared by the build scripts. Source it; don't run it.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build"
VENDOR="$BUILD/vendor"
mkdir -p "$VENDOR"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$BUILD/module-cache}"
SWIFTPM_FLAGS=(--cache-path "$BUILD/swiftpm-cache" --config-path "$BUILD/swiftpm-config" --security-path "$BUILD/swiftpm-security")
if [[ "${SLIPWAY_DISABLE_BUILD_SANDBOX:-}" == 1 ]]; then
  SWIFTPM_FLAGS+=(--disable-sandbox)
fi

case "$(uname -m)" in
  arm64) ARCH=arm64 ;;
  x86_64) ARCH=x86_64 ;;
  *) echo "unsupported architecture $(uname -m)" >&2; exit 1 ;;
esac

sha256_of() { /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}'; }

# Some Command Line Tools installs carry a stale PackageDescription.private.swiftinterface
# that no longer matches the library, and every manifest fails to link. Work around it with
# a clean copy instead of touching the system install.
use_clean_manifest_api_if_needed() {
  cd "$ROOT"
  if swift package "${SWIFTPM_FLAGS[@]}" dump-package >/dev/null 2>&1; then return; fi
  local developer pm
  developer="$(xcode-select -p)"
  for pm in "$developer/usr/lib/swift/pm" "$developer/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift/pm"; do
    [[ -d "$pm/ManifestAPI" ]] || continue
    local clean="$BUILD/swiftpm-libs"
    /bin/rm -rf "$clean"
    mkdir -p "$clean"
    cp -R "$pm/ManifestAPI" "$pm/PluginAPI" "$clean/" 2>/dev/null || cp -R "$pm/ManifestAPI" "$clean/"
    find "$clean" -name '*.private.swiftinterface' -delete
    export SWIFTPM_CUSTOM_LIBS_DIR="$clean"
    if swift package "${SWIFTPM_FLAGS[@]}" dump-package >/dev/null 2>&1; then
      echo "note: using a cleaned copy of SwiftPM's manifest API (stale .private.swiftinterface in $pm)"
      return
    fi
  done
  echo "error: Package.swift does not load; check your Swift toolchain" >&2
  exit 1
}
