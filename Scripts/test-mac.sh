#!/bin/bash
# Host checks for Skydive Mac: command parsing, safety rules, voice calls, and how commands are carried out on a fake Mac.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
muse=Examples/CellUseDemo/Muse mac=Examples/SkydiveMac
build() { # name, main file, sources...
  local name=$1 main=$2; shift 2
  mkdir -p "$tmp/$name"; cp "$main" "$tmp/$name/main.swift"
  swiftc -swift-version 6 Tests/Muse/Support.swift "$@" "$tmp/$name/main.swift" -o "$tmp/$name/check"
}
build guard Tests/Mac/GuardTests.swift "$muse"/{MuseCommands,MuseJobs,MuseManners}.swift "$mac"/{MacCommands,MacGuard,MacCatalog}.swift & a=$!
build call Tests/Mac/CallTests.swift "$muse"/{MuseCommands,MuseJobs,MuseCallRules}.swift "$mac"/{MacCommands,MacGuard,MacInput,MacKeys}.swift & c=$!
build pill Tests/Mac/PillTests.swift Examples/SharedBrand/MuseTone.swift \
  "$muse"/{MuseNoise,MusePairing,MuseAPI,MuseChannel,MuseCall,MuseCallRules,MuseEngine,MuseSound,MuseTalk,MuseWave,MuseChime,MuseLink,MuseVault,MuseScreen,MuseCommands,MuseJobs,MuseBusy,MuseManners}.swift \
  Runtime/Sources/PhoneProbeCore/ScreenMatch.swift $(ls "$mac"/*.swift | grep -v SkydiveMacApp) & d=$!
b=
if [ "${1:-}" != --rules ]; then
  build pilot Tests/Mac/PilotTests.swift "$muse"/{MuseCommands,MuseJobs,MuseScreen,MuseManners}.swift "$mac"/{MacCommands,MacGuard,MacCatalog,MacPilot,MacTargets}.swift Runtime/Sources/PhoneProbeCore/ScreenMatch.swift & b=$!
fi
status=0
wait "$a" || status=1
wait "$c" || status=1
wait "$d" || status=1
[ -z "$b" ] || wait "$b" || status=1
[ "$status" = 0 ] || exit 1
"$tmp/guard/check" || status=1
"$tmp/call/check" || status=1
"$tmp/pill/check" || status=1
[ -z "$b" ] || "$tmp/pilot/check" || status=1
exit $status
