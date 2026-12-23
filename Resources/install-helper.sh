#!/bin/bash
# Installs the Slipway helper. Runs as root through the administrator prompt.
# Usage: install-helper.sh <path to Slipway.app> <uid of the user allowed to control it>
set -euo pipefail

app="$1"
owner_uid="$2"
label="app.slipway.helper"
dest="/Library/PrivilegedHelperTools/$label"
plist="/Library/LaunchDaemons/$label.plist"

[[ "$(id -u)" -eq 0 ]] || { echo "must run as root" >&2; exit 77; }
[[ "$owner_uid" =~ ^[0-9]+$ ]] || { echo "invalid uid" >&2; exit 64; }
[[ -d "$app/Contents/Helpers" ]] || { echo "not a Slipway bundle" >&2; exit 66; }

/usr/bin/codesign --verify --strict "$app" || { echo "the app signature is invalid" >&2; exit 65; }
requirement=$(/usr/bin/codesign -d -r- "$app" 2>&1 | /usr/bin/sed -n 's/^#* *designated => //p')
[[ -n "$requirement" ]] || { echo "could not read the app's code requirement" >&2; exit 65; }

/bin/launchctl bootout "system/$label" 2>/dev/null || true

/usr/bin/install -d -o root -g wheel -m 755 "$dest" "$dest/assets"
/usr/bin/install -o root -g wheel -m 755 "$app/Contents/Helpers/SlipwayHelper" "$dest/SlipwayHelper"

# Xray versions live in cores/<version>/xray and "xray" is a symlink to the active one.
# Version checks run on root-owned copies, never on files inside the user-writable bundle.
version_of() { "$1" version 2>/dev/null | /usr/bin/awk 'NR==1 {print $2}'; }
valid_version() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }

/usr/bin/install -d -o root -g wheel -m 755 "$dest/cores"
/usr/bin/install -o root -g wheel -m 755 "$app/Contents/Helpers/xray" "$dest/xray.bundled"
bundled=$(version_of "$dest/xray.bundled")
valid_version "$bundled" || { /bin/rm -f "$dest/xray.bundled"; echo "the bundled Xray does not run" >&2; exit 70; }
/usr/bin/install -d -o root -g wheel -m 755 "$dest/cores/$bundled"
/bin/mv -f "$dest/xray.bundled" "$dest/cores/$bundled/xray"

if [[ -f "$dest/xray" && ! -L "$dest/xray" ]]; then
  legacy=$(version_of "$dest/xray")
  if valid_version "$legacy" && [[ ! -e "$dest/cores/$legacy/xray" ]]; then
    /usr/bin/install -d -o root -g wheel -m 755 "$dest/cores/$legacy"
    /bin/mv -f "$dest/xray" "$dest/cores/$legacy/xray"
  else
    /bin/rm -f "$dest/xray"
  fi
  valid_version "$legacy" && /bin/ln -s "cores/$legacy/xray" "$dest/xray"
fi
if [[ ! -e "$dest/xray" ]]; then
  /bin/ln -sfn "cores/$bundled/xray" "$dest/xray"
fi

for name in geoip.dat geosite.dat; do
  if [[ ! -f "$dest/assets/$name" && -f "$app/Contents/Resources/geo/$name" ]]; then
    /usr/bin/install -o root -g wheel -m 644 "$app/Contents/Resources/geo/$name" "$dest/assets/$name"
  fi
done

xml_escape() { /usr/bin/sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }
requirement_xml=$(printf '%s' "$requirement" | xml_escape)

/bin/cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$label</string>
	<key>ProgramArguments</key>
	<array>
		<string>$dest/SlipwayHelper</string>
		<string>--owner-uid</string>
		<string>$owner_uid</string>
		<string>--client-requirement</string>
		<string>$requirement_xml</string>
	</array>
	<key>MachServices</key>
	<dict>
		<key>$label</key>
		<true/>
	</dict>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<true/>
</dict>
</plist>
PLIST
/usr/sbin/chown root:wheel "$plist"
/bin/chmod 644 "$plist"
/usr/bin/plutil -lint "$plist" >/dev/null

/bin/launchctl bootstrap system "$plist"
