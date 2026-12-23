#!/bin/bash
# Builds and signs Skydive Mac. With --install, also puts it in /Applications and opens it.
# The same certificate is used every time, so macOS keeps the permissions the user gave.
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
out=.build/mac
app="$out/Skydive Mac.app"
free=$(df -m . | awk 'NR==2 {print $4}')
[ "$free" -gt 1000 ] || { echo "Less than 1 GB of disk space is free." >&2; exit 1; }
identity=${SKYDIVE_MAC_IDENTITY:-$(security find-identity -v -p codesigning | grep 'Developer ID Application' | grep -v REVOKED | awk 'NR==1 {print $2}')}
[ -n "$identity" ] || { echo "No valid Developer ID Application certificate was found." >&2; exit 1; }

rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
swiftc -O -swift-version 6 -parse-as-library -target arm64-apple-macosx26.0 -module-name SkydiveMac \
  Examples/SharedBrand/MuseTone.swift \
  Examples/CellUseDemo/Muse/{MuseNoise,MusePairing,MuseAPI,MuseChannel,MuseCall,MuseCallRules,MuseEngine,MuseSound,MuseTalk,MuseWave,MuseLink,MuseVault,MuseScreen,MuseCommands,MuseJobs,MuseBusy}.swift \
  Runtime/Sources/PhoneProbeCore/ScreenMatch.swift Examples/SkydiveMac/*.swift -o "$app/Contents/MacOS/SkydiveMac"

icon="$out/Skydive.iconset"; rm -rf "$icon"; mkdir -p "$icon"
for size in 16 32 128 256 512; do
  sips -z $size $size Examples/CellUseDemo/App.xcassets/AppIcon.appiconset/Skydive.png --out "$icon/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) Examples/CellUseDemo/App.xcassets/AppIcon.appiconset/Skydive.png --out "$icon/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icon" -o "$app/Contents/Resources/Skydive.icns"; rm -rf "$icon"

cp Examples/SkydiveMac/Info.plist "$app/Contents/Info.plist"
plutil -replace SkydiveSource -string "$root" "$app/Contents/Info.plist"
cp NOTICE LICENSE "$app/Contents/Resources/"
codesign --force --options runtime --timestamp=none --entitlements Examples/SkydiveMac/SkydiveMac.entitlements --sign "$identity" "$app"
codesign --verify --strict "$app"
echo "Built $app"

[ "${1:-}" = --install ] || exit 0
target="/Applications/Skydive Mac.app"
if [ -e "$target" ]; then
  [ "$(defaults read "$target/Contents/Info" CFBundleIdentifier)" = com.skydive.mac ] || { echo "$target is a different app." >&2; exit 1; }
  osascript -e 'tell application id "com.skydive.mac" to quit' >/dev/null 2>&1 || true
  for _ in $(seq 20); do pgrep -x SkydiveMac >/dev/null || break; sleep 0.25; done
  rm -rf "$target"
fi
ditto "$app" "$target"
open "$target"
echo "Installed and opened $target"
