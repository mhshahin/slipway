#!/usr/bin/env bash
# Downloads the pinned Xray-core release and checks it against the pinned SHA-256.
source "$(dirname "$0")/common.sh"

XRAY_VERSION="v26.11.9"
case "$ARCH" in
  arm64) asset="Xray-macos-arm64-v8a.zip"; expected="233f0c66681cd0726f81a6b2b6ed6a5710869e312047b522e46ed53035bebd26" ;;
  x86_64) asset="Xray-macos-64.zip"; expected="488963e676e06f5e48547f9dd38116aaca8de4234959b4272ae8f284e658dfd0" ;;
esac

archive="$VENDOR/xray-$XRAY_VERSION-$ARCH.zip"
if [[ ! -f "$archive" || "$(sha256_of "$archive")" != "$expected" ]]; then
  echo "Downloading Xray $XRAY_VERSION ($asset)"
  curl --fail --location --proto '=https' --tlsv1.2 --silent --show-error \
    -o "$archive.part" "https://github.com/XTLS/Xray-core/releases/download/$XRAY_VERSION/$asset"
  mv "$archive.part" "$archive"
fi

actual="$(sha256_of "$archive")"
if [[ "$actual" != "$expected" ]]; then
  rm -f "$archive"
  echo "error: Xray checksum mismatch (got $actual)" >&2
  exit 1
fi

rm -rf "$VENDOR/xray-extracted"
ditto -x -k "$archive" "$VENDOR/xray-extracted"
install -m 755 "$VENDOR/xray-extracted/xray" "$VENDOR/xray"
rm -rf "$VENDOR/xray-extracted"
echo "Xray $("$VENDOR/xray" version | awk 'NR==1 {print $2}') ready"
