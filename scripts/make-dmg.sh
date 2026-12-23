#!/usr/bin/env bash
# Packages build/Slipway.app into build/Slipway-<version>.dmg with an Applications shortcut.
source "$(dirname "$0")/common.sh"

APP="$BUILD/Slipway.app"
if [[ "${SKIP_APP_BUILD:-}" != 1 || ! -d "$APP" ]]; then "$ROOT/scripts/build-app.sh"; fi
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
DMG="$BUILD/Slipway-$VERSION-macOS-$ARCH.dmg"

staging="$(mktemp -d)"
hybrid="$BUILD/.slipway-$ARCH-hybrid-$$.dmg"
cleanup() {
  /bin/rm -rf "$staging"
  /bin/rm -f "$hybrid"
}
trap cleanup EXIT
ditto "$APP" "$staging/Slipway.app"
ln -s /Applications "$staging/Applications"
install -m 755 "$ROOT/scripts/uninstall.sh" "$staging/Uninstall Slipway.command"
cat > "$staging/Install.txt" <<'INSTALL'
Drag Slipway to Applications, then open it from Applications.
Click Install to set up the network helper. macOS asks for your administrator password.
After replacing an older build, reinstall the helper from Settings > Components.

Automation settings control login launch, auto-connect, health checks and fallback servers.
Star servers in the main window to choose your fallback group.
Choose Full VPN or Proxy mode above the power button.
Proxy mode offers SOCKS5 at 127.0.0.1:10808 and HTTP at 127.0.0.1:10809 by default.
Set one of these proxies in each app you want to proxy.

This build is signed ad hoc and is not notarized. For a trusted download blocked by
Gatekeeper, see the quarantine instructions in the project's README.
INSTALL

/bin/rm -f "$DMG"
if ! hdiutil create -volname "Slipway $VERSION" -srcfolder "$staging" -fs HFS+ -format UDZO -imagekey zlib-level=9 -ov "$DMG" >"$BUILD/dmg-create.log" 2>&1; then
  echo "Creating the HFS+ image without mounting a temporary volume."
  /bin/rm -f "$DMG"
  hdiutil makehybrid -hfs -hfs-volume-name "Slipway $VERSION" -o "$hybrid" "$staging" >/dev/null
  hdiutil convert "$hybrid" -format UDZO -o "$DMG" >/dev/null
fi
if [[ -n "${SIGN_IDENTITY:-}" && "${SIGN_IDENTITY}" != "-" ]]; then
  codesign --force --sign "$SIGN_IDENTITY" --timestamp "$DMG"
fi
hdiutil verify "$DMG" >/dev/null
cd "$BUILD"
/usr/bin/shasum -a 256 "${DMG##*/}" > "$DMG.sha256"
echo "Built $DMG ($(du -h "$DMG" | cut -f1))"
