#!/bin/zsh
# Build MacEqualizer tanpa Xcode, cukup dengan Command Line Tools (swiftc + codesign).
# Meniru setting target di MacEqualizer.xcodeproj:
#   macOS 26.0, Swift 5, Info.plist dari Config/, hardened runtime,
#   entitlement audio-input (setara ENABLE_RESOURCE_ACCESS_AUDIO_INPUT).
# Versi diambil dari MARKETING_VERSION / CURRENT_PROJECT_VERSION di project Xcode,
# jadi untuk rilis baru cukup ubah dua nilai itu.
#
# Pemakaian:  ./scripts/build.sh            build Debug (arm64) ke build/Debug/MacEqualizer.app
#             ./scripts/build.sh --run      tutup app yang berjalan, build Debug, lalu buka
#             ./scripts/build.sh --release  build Release universal (arm64 + x86_64) ke
#                                           build/Release/, lalu zip + SHA-256 untuk GitHub release
set -euo pipefail

ROOT=${0:A:h:h}
MODE=${1:-}
case "$MODE" in
  ""|--run|--release) ;;
  *) echo "Opsi tidak dikenal: $MODE (pakai --run atau --release)" >&2; exit 2 ;;
esac

PBXPROJ="$ROOT/MacEqualizer.xcodeproj/project.pbxproj"
VERSION=$(sed -n 's/.*MARKETING_VERSION = \(.*\);/\1/p' "$PBXPROJ" | head -1)
BUILD=$(sed -n 's/.*CURRENT_PROJECT_VERSION = \(.*\);/\1/p' "$PBXPROJ" | head -1)
[[ -n "$VERSION" && -n "$BUILD" ]] || { echo "Versi tidak ditemukan di $PBXPROJ" >&2; exit 1; }
echo "Versi: $VERSION ($BUILD)"

# SDK macOS 27 membuat @State jadi macro yang plugin-nya hanya ada di Xcode,
# jadi tanpa Xcode pakai SDK 26.x kalau tersedia.
SDK=$(xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null \
   || xcrun --sdk macosx26 --show-sdk-path 2>/dev/null \
   || xcrun --show-sdk-path)
echo "SDK: $SDK"

if [[ "$MODE" == "--release" ]]; then
  OUT="$ROOT/build/Release"
else
  OUT="$ROOT/build/Debug"
fi
APP="$OUT/MacEqualizer.app"
PLIST="$APP/Contents/Info.plist"

if [[ "$MODE" == "--run" ]]; then
  osascript -e 'quit app "MacEqualizer"' 2>/dev/null || true
  sleep 1
fi

rm -rf "$OUT"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Icon aplikasi (generate ulang dengan scripts/make-icon.sh).
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"

compile() { # compile <arch> <output> <flag swiftc tambahan...>
  local arch=$1 out=$2; shift 2
  swiftc -swift-version 5 "$@" \
    -target "$arch-apple-macos26.0" -sdk "$SDK" \
    -module-name MacEqualizer \
    "$ROOT"/MacEqualizer/*.swift \
    -o "$out"
}

if [[ "$MODE" == "--release" ]]; then
  mkdir -p "$OUT/obj"
  for arch in arm64 x86_64; do
    compile "$arch" "$OUT/obj/MacEqualizer-$arch" -O -wmo
  done
  lipo -create "$OUT"/obj/MacEqualizer-arm64 "$OUT"/obj/MacEqualizer-x86_64 \
    -output "$APP/Contents/MacOS/MacEqualizer"
  rm -rf "$OUT/obj"
else
  compile arm64 "$APP/Contents/MacOS/MacEqualizer" -Onone -g -DDEBUG
fi

cp "$ROOT/Config/Info.plist" "$PLIST"
pb() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }
pb "Add :CFBundleIdentifier string id.ahmadrio.MacEqualizer"
pb "Add :CFBundleExecutable string MacEqualizer"
pb "Add :CFBundleName string MacEqualizer"
pb "Add :CFBundleDisplayName string MacEqualizer"
pb "Add :CFBundlePackageType string APPL"
pb "Add :CFBundleInfoDictionaryVersion string 6.0"
pb "Add :CFBundleShortVersionString string $VERSION"
pb "Add :CFBundleVersion string $BUILD"
pb "Add :LSMinimumSystemVersion string 26.0"
pb "Add :LSApplicationCategoryType string public.app-category.music"
pb "Add :NSHumanReadableCopyright string '© 2026 Ahmad Rio. MIT License.'"
plutil -lint "$PLIST"

# Sertifikat yang tetap membuat identitas aplikasi, dan izin audio dari pengguna, sama di setiap versi.
# Pembaruan otomatis (UpdateInstaller.swift) juga hanya menerima app dengan sertifikat ini. Kalau hilang,
# semua pengguna harus memasang versi berikutnya secara manual, jadi simpan cadangannya.
# Kalau tidak ada (Mac orang lain), kembali ke tanda tangan ad-hoc.
SIGN_ID="MacEqualizer Signing"
if ! grep -qF "\"$SIGN_ID\"" <<<"$(security find-identity -p codesigning)"; then
  echo "PERINGATAN: sertifikat \"$SIGN_ID\" tidak ada, memakai ad-hoc. Jangan rilis hasil build ini." >&2
  SIGN_ID="-"
fi
codesign --force --sign "$SIGN_ID" --options runtime \
  --entitlements "$ROOT/scripts/MacEqualizer.entitlements" "$APP"
codesign --verify --strict "$APP"
echo "BUILD OK: $APP ($(lipo -archs "$APP/Contents/MacOS/MacEqualizer"))"

if [[ "$MODE" == "--release" ]]; then
  # Nama zip ini dan tag vX.Y.Z dipakai UpdateInstaller.swift untuk mengunduh, jangan diubah.
  ZIP="$OUT/MacEqualizer-$VERSION.zip"
  (cd "$OUT" && ditto -c -k --keepParent MacEqualizer.app "${ZIP:t}")
  ls -lh "$ZIP"
  shasum -a 256 "$ZIP"
fi

if [[ "$MODE" == "--run" ]]; then
  open "$APP"
fi
