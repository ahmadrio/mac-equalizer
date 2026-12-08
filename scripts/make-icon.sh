#!/bin/zsh
# Generate ulang icon aplikasi dari scripts/make-icon.swift.
# Hasil: Resources/AppIcon.icns (dipakai build & Xcode) dan docs/AppIcon.png (preview 1024 px
# untuk README; sengaja di luar Resources/ supaya tidak ikut masuk bundle lewat Xcode).
#
# Pemakaian:  ./scripts/make-icon.sh
set -euo pipefail

ROOT=${0:A:h:h}
OUT="$ROOT/Resources"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

# Sama seperti build.sh: pakai SDK 26.x kalau ada.
SDK=$(xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null \
   || xcrun --sdk macosx26 --show-sdk-path 2>/dev/null \
   || xcrun --show-sdk-path)

mkdir -p "$OUT" "$ROOT/docs"
swiftc -O -sdk "$SDK" "$ROOT/scripts/make-icon.swift" -o "$TMP/make-icon"
"$TMP/make-icon" "$TMP/AppIcon.iconset" "$ROOT/docs/AppIcon.png"
iconutil -c icns "$TMP/AppIcon.iconset" -o "$OUT/AppIcon.icns"
echo "ICON OK: $OUT/AppIcon.icns"
