#!/bin/zsh
# Build MacEqualizer tanpa Xcode, cukup dengan Command Line Tools (swiftc + codesign).
# Meniru setting target Debug di MacEqualizer.xcodeproj:
#   macOS 14.2, Swift 5, Info.plist dari Config/, hardened runtime,
#   entitlement audio-input (setara ENABLE_RESOURCE_ACCESS_AUDIO_INPUT).
# Hasil: build/Debug/MacEqualizer.app
#
# Pemakaian:  ./scripts/build.sh          (build saja)
#             ./scripts/build.sh --run    (tutup app yang berjalan, build, lalu buka)
set -euo pipefail

ROOT=${0:A:h:h}
APP="$ROOT/build/Debug/MacEqualizer.app"
PLIST="$APP/Contents/Info.plist"

# SDK macOS 27 membuat @State jadi macro yang plugin-nya hanya ada di Xcode,
# jadi tanpa Xcode pakai SDK 26.x kalau tersedia.
SDK=$(xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null \
   || xcrun --sdk macosx26 --show-sdk-path 2>/dev/null \
   || xcrun --show-sdk-path)
echo "SDK: $SDK"

if [[ "${1:-}" == "--run" ]]; then
  osascript -e 'quit app "MacEqualizer"' 2>/dev/null || true
  sleep 1
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# Icon aplikasi (generate ulang dengan scripts/make-icon.sh).
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/"

swiftc -swift-version 5 -Onone -g -DDEBUG \
  -target arm64-apple-macos14.2 -sdk "$SDK" \
  -module-name MacEqualizer \
  "$ROOT"/MacEqualizer/*.swift \
  -o "$APP/Contents/MacOS/MacEqualizer"

cp "$ROOT/Config/Info.plist" "$PLIST"
pb() { /usr/libexec/PlistBuddy -c "$1" "$PLIST"; }
pb "Add :CFBundleIdentifier string id.ahmadrio.MacEqualizer"
pb "Add :CFBundleExecutable string MacEqualizer"
pb "Add :CFBundleName string MacEqualizer"
pb "Add :CFBundleDisplayName string MacEqualizer"
pb "Add :CFBundlePackageType string APPL"
pb "Add :CFBundleInfoDictionaryVersion string 6.0"
pb "Add :CFBundleShortVersionString string 1.0.1"
pb "Add :CFBundleVersion string 2"
pb "Add :LSMinimumSystemVersion string 14.2"
pb "Add :LSApplicationCategoryType string public.app-category.music"
pb "Add :NSHumanReadableCopyright string '© 2026 Ahmad Rio. MIT License.'"
plutil -lint "$PLIST"

codesign --force --sign - --options runtime \
  --entitlements "$ROOT/scripts/MacEqualizer.entitlements" "$APP"
echo "BUILD OK: $APP"

if [[ "${1:-}" == "--run" ]]; then
  open "$APP"
fi
