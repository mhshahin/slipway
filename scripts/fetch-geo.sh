#!/usr/bin/env bash
# Downloads the latest Chocolate4U geo files and verifies their published SHA-256 sums.
# Set GEO_REFRESH=1 to replace files that are already there.
source "$(dirname "$0")/common.sh"

base="https://github.com/Chocolate4U/Iran-v2ray-rules/releases/latest/download"
mkdir -p "$VENDOR/geo"

for name in geoip.dat geosite.dat; do
  target="$VENDOR/geo/$name"
  if [[ -f "$target" && -z "${GEO_REFRESH:-}" ]]; then continue; fi
  echo "Downloading $name"
  expected="$(curl --fail --location --proto '=https' --tlsv1.2 --silent --show-error "$base/$name.sha256sum" | awk '{print $1}')"
  [[ "$expected" =~ ^[0-9a-f]{64}$ ]] || { echo "error: bad checksum file for $name" >&2; exit 1; }
  curl --fail --location --proto '=https' --tlsv1.2 --silent --show-error -o "$target.part" "$base/$name"
  actual="$(sha256_of "$target.part")"
  if [[ "$actual" != "$expected" ]]; then
    rm -f "$target.part"
    echo "error: checksum mismatch for $name" >&2
    exit 1
  fi
  mv "$target.part" "$target"
done
echo "Geo files ready"
