#!/usr/bin/env bash
# Regenerates Resources/AppIcon.icns from Resources/AppIcon.svg (needs rsvg-convert from librsvg).
set -euo pipefail
cd "$(dirname "$0")/.."

command -v rsvg-convert >/dev/null || { echo "rsvg-convert not found: brew install librsvg" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
iconset="$work/AppIcon.iconset"
mkdir -p "$iconset"

for size in 16 32 128 256 512; do
  rsvg-convert -w "$size" -h "$size" Resources/AppIcon.svg -o "$iconset/icon_${size}x${size}.png"
  rsvg-convert -w $((size * 2)) -h $((size * 2)) Resources/AppIcon.svg -o "$iconset/icon_${size}x${size}@2x.png"
done

iconutil -c icns "$iconset" -o Resources/AppIcon.icns
rsvg-convert -w 512 -h 512 Resources/AppIcon.svg -o Resources/AppIcon.png
echo "Wrote Resources/AppIcon.icns"
