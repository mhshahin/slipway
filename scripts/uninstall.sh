#!/bin/bash
# Removes Slipway completely: the helper (restoring DNS and firewall settings first),
# your servers and settings, and the app in /Applications. Asks for your password.
set -euo pipefail

label="app.slipway.helper"
helper_dir="/Library/PrivilegedHelperTools/$label"

echo "This removes Slipway, its network helper, and your saved servers and settings."
read -r -p "Continue? [y/N] " answer
[[ "$answer" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

osascript -e 'quit app "Slipway"' >/dev/null 2>&1 || true

sudo /bin/bash -c '
  set -u
  /bin/launchctl bootout "system/'"$label"'" 2>/dev/null || true
  if [[ -x "'"$helper_dir"'/SlipwayHelper" ]]; then "'"$helper_dir"'/SlipwayHelper" --cleanup || true; fi
  /bin/rm -f "/Library/LaunchDaemons/'"$label"'.plist"
  /bin/rm -rf "'"$helper_dir"'"
'

rm -rf "$HOME/Library/Application Support/Slipway"
defaults delete app.slipway.Slipway >/dev/null 2>&1 || true
if [[ -d /Applications/Slipway.app ]]; then
  rm -rf /Applications/Slipway.app 2>/dev/null || sudo rm -rf /Applications/Slipway.app
fi
echo "Slipway has been removed."
