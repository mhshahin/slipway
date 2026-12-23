#!/usr/bin/env bash
# Builds build/Slipway.app with the helper, Xray and the geo files inside it.
#   VERSION=1.2.0 SIGN_IDENTITY="Developer ID Application: …" scripts/build-app.sh
# Without SIGN_IDENTITY the bundle is signed ad hoc, which is fine for local use.
source "$(dirname "$0")/common.sh"

VERSION="${VERSION:-1.3.0}"
BUILD_NUMBER="${BUILD_NUMBER:-$(date +%Y%m%d%H%M)}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
APP="$BUILD/Slipway.app"

"$ROOT/scripts/fetch-core.sh"
"$ROOT/scripts/fetch-geo.sh"

use_clean_manifest_api_if_needed
cd "$ROOT"
swift build "${SWIFTPM_FLAGS[@]}" -c release --product Slipway
swift build "${SWIFTPM_FLAGS[@]}" -c release --product SlipwayHelper
bin="$(swift build "${SWIFTPM_FLAGS[@]}" -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources/geo"
install -m 755 "$bin/Slipway" "$APP/Contents/MacOS/Slipway"
install -m 755 "$bin/SlipwayHelper" "$APP/Contents/Helpers/SlipwayHelper"
install -m 755 "$VENDOR/xray" "$APP/Contents/Helpers/xray"
install -m 644 "$VENDOR/geo/geoip.dat" "$VENDOR/geo/geosite.dat" "$APP/Contents/Resources/geo/"
install -m 755 "$ROOT/Resources/install-helper.sh" "$ROOT/Resources/uninstall-helper.sh" "$APP/Contents/Resources/"
install -m 644 "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
install -m 644 "$ROOT/LICENSE" "$ROOT/THIRD_PARTY_NOTICES.md" "$APP/Contents/Resources/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" "$ROOT/Resources/Info.plist" > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

sign() { codesign --force --options runtime --timestamp=none --sign "$SIGN_IDENTITY" "$@"; }
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  sign() { codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$@"; }
fi
sign --identifier app.slipway.helper "$APP/Contents/Helpers/SlipwayHelper"
sign --identifier app.slipway.xray "$APP/Contents/Helpers/xray"
sign --identifier app.slipway.Slipway "$APP"
codesign --verify --strict --verbose=1 "$APP"

echo "Built $APP ($(du -sh "$APP" | cut -f1))"
