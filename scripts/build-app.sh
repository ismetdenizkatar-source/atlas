#!/usr/bin/env bash
# Builds build/ATLAS.app (arm64) and build/ATLAS.zip. Run on macOS.
# Signs with $ATLAS_SIGN_IDENTITY when set (stable certificate, so macOS keeps Keychain access across updates); otherwise ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64
bin="$(swift build -c release --arch arm64 --show-bin-path)/ATLAS"

app="build/ATLAS.app"
rm -rf build
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/ATLAS"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [ -n "${ATLAS_BUILD:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $ATLAS_BUILD" "$app/Contents/Info.plist"
fi
cp Resources/setup-voice.sh Resources/setup-listen.sh Resources/setup-wake.sh Resources/setup-speaker.sh Resources/atlas_whisper.py "$app/Contents/Resources/"
chmod +x "$app/Contents/Resources/setup-listen.sh" "$app/Contents/Resources/setup-wake.sh" "$app/Contents/Resources/setup-speaker.sh"
chmod +x "$app/Contents/Resources/setup-voice.sh"

codesign --force --sign "${ATLAS_SIGN_IDENTITY:--}" --identifier com.bruperlabs.atlas "$app"
codesign --display --requirements - "$app" 2>&1 | tail -1
codesign --verify --strict --verbose=2 "$app"
ditto -c -k --keepParent "$app" build/ATLAS.zip
echo "Built $app"
