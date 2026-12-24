#!/bin/bash
# Host checks for the Muse connection: protocol vectors, command parsing, safety rules and phone actions.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
muse=Examples/CellUseDemo/Muse
swiftc -swift-version 6 -emit-module -emit-library -module-name CellUse Sources/CellUse/*.swift -o "$tmp/libCellUse.dylib" -emit-module-path "$tmp/CellUse.swiftmodule"
build() { # name, main file, sources...
  local name=$1 main=$2; shift 2
  mkdir -p "$tmp/$name"; cp "$main" "$tmp/$name/main.swift"
  swiftc -swift-version 6 -I "$tmp" -L "$tmp" -lCellUse -Xlinker -rpath -Xlinker "$tmp" Tests/Muse/Support.swift "$@" "$tmp/$name/main.swift" -o "$tmp/$name/check"
  "$tmp/$name/check"
}
build protocol Tests/Muse/ProtocolTests.swift "$muse"/{MuseNoise,MusePairing}.swift & a=$!
build commands Tests/Muse/CommandTests.swift "$muse"/{MuseCommands,MuseJobs,MuseCatalog,MuseManners,MuseMessage}.swift & b=$!
build phone Tests/Muse/PhoneTests.swift "$muse"/{MuseCommands,MuseJobs,MuseCatalog,MuseManners,MuseRepeats,MuseSiriFirst,MuseStepLog,MusePhone,MuseScreen,MuseMessage,MuseIcon}.swift Runtime/Sources/PhoneProbeCore/ScreenMatch.swift & c=$!
status=0
for job in $a $b $c; do wait "$job" || status=1; done
exit $status
