#!/bin/bash
# One-time setup: links the Skydive app on a nearby iPhone, or with --mac the one on this Mac, to a Muse account.
# The Muse token and link are kept in a private temporary folder and deleted at the end.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
mac=
if [ "${1:-}" = --mac ]; then mac=1; shift; fi
bundle=$(sed -n 's/^PROBE_BUNDLE_ID *= *//p' Config/Local.xcconfig | tr -d ' ')
[ -n "$mac$bundle" ] || { echo "Config/Local.xcconfig has no PROBE_BUNDLE_ID." >&2; exit 1; }
tmp=$(mktemp -d)
tail_pid=
staged=
cleanup() {
  [ -z "$tail_pid" ] || kill "$tail_pid" 2>/dev/null || true
  pkill -f "$tmp/MusePair.app" 2>/dev/null || true
  [ -z "$staged" ] || rm -f "$staged"
  rm -rf "$tmp"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

if [ -n "$mac" ]; then
[ -d "/Applications/Skydive Mac.app" ] || { echo "Install Skydive Mac first: bash Scripts/build-mac.sh --install" >&2; exit 1; }
else
echo "Looking for your iPhone…"
xcrun devicectl --timeout 20 list devices --json-output "$tmp/devices.json" >/dev/null
python3 -I - "$tmp/devices.json" > "$tmp/phones" <<'PY'
import json, sys
for d in json.load(open(sys.argv[1]))["result"]["devices"]:
    hw = d.get("hardwareProperties", {})
    if hw.get("deviceType") == "iPhone" and hw.get("reality") == "physical" and d.get("connectionProperties", {}).get("transportType"):
        print(hw["udid"])
PY
[ "$(wc -l < "$tmp/phones" | tr -d ' ')" = 1 ] || { echo "Unlock your iPhone and put it on the same Wi-Fi as this Mac, or connect it by cable. Only one iPhone may be connected." >&2; exit 1; }
device=$(cat "$tmp/phones")
xcrun devicectl --timeout 20 device info apps --device "$device" --bundle-id "$bundle" 2>/dev/null | grep -q "$bundle" || { echo "Install Skydive on the iPhone first." >&2; exit 1; }
fi

app="$tmp/MusePair.app/Contents"
mkdir -p "$app/MacOS"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.skydive.musepair</string>
<key>CFBundleName</key><string>MusePair</string>
<key>CFBundleExecutable</key><string>MusePair</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSUIElement</key><true/>
<key>NSBluetoothAlwaysUsageDescription</key><string>Links your iPhone to your Muse account over Bluetooth.</string>
</dict></plist>
PLIST
swiftc -parse-as-library -suppress-warnings Examples/CellUseDemo/Muse/MusePairing.swift Scripts/muse-pair.swift -o "$app/MacOS/MusePair"
codesign --force --sign - "$tmp/MusePair.app" 2>/dev/null
if [ "${1:-}" = --check ]; then echo "Ready to link: $([ -n "$mac" ] && echo "Skydive Mac" || echo "iPhone and app") found, helper built."; exit 0; fi

echo
echo "Paste your Muse SDK token and press Return. It stays hidden as you type."
read -rs token
echo
case $token in mgst_*) ;; *) echo "A Muse SDK token starts with mgst_." >&2; exit 1;; esac
printf %s "$token" > "$tmp/token"
unset token

echo "If your Mac asks, allow Bluetooth for MusePair."
: > "$tmp/log"
tail -f "$tmp/log" & tail_pid=$!
open -W -n "$tmp/MusePair.app" --stdout "$tmp/log" --stderr "$tmp/log" --args --token-file "$tmp/token" --out "$tmp/muse-pairing.json" || true
sleep 1
[ -s "$tmp/muse-pairing.json" ] || { echo "Linking didn't finish. Nothing was changed." >&2; exit 1; }
if [ -n "$mac" ]; then
  staged="$HOME/Library/Caches/muse-pairing.json"
  rm -f "$staged"
  mv "$tmp/muse-pairing.json" "$staged"
  chmod 600 "$staged"
  open "/Applications/Skydive Mac.app"
  echo "Almost done. In Skydive Mac, press Link this Mac."
  for _ in $(seq 300); do [ -e "$staged" ] || break; sleep 1; done
  [ ! -e "$staged" ] || { echo "Skydive Mac didn't take the link, so it was deleted. If this Mac is already linked, choose Unlink in Skydive Mac, then run this again." >&2; exit 1; }
  echo "Skydive Mac now shows whether it is linked. Press Start there when you want Muse to use this Mac."
  exit 0
fi
xcrun devicectl --timeout 30 device copy to --device "$device" --domain-type appDataContainer --domain-identifier "$bundle" \
  --source "$tmp/muse-pairing.json" --destination Library/Caches/muse-pairing.json >/dev/null
echo "Linked. Open Skydive on your iPhone and tap Start session."
