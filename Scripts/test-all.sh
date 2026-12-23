#!/bin/bash
# Builds the iPhone app and runs every test. Installs nothing. Logs go to .build/test-logs.
cd "$(dirname "$0")/.."
export PATH="/opt/homebrew/opt/rustup/bin:$PATH"; L=.build/test-logs; mkdir -p $L; ok=1
xcodebuild -project CellUseDemo.xcodeproj -scheme CellUseDemo -skipMacroValidation -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath .build/DerivedData -allowProvisioningUpdates COMPILER_INDEX_STORE_ENABLE=NO build > .build/muse-build.log 2>&1 & B=$!
wait_for_build() { while kill -0 $B 2>/dev/null; do sleep 1; done; }
# These read text from pictures, which fails when several do it at once or a build uses every core.
(wait_for_build; s=0; for n in test-muse test-glide test-mac; do bash Scripts/$n.sh > $L/$n.log 2>&1; r=$?; echo "$n exit $r"; [ $r = 0 ] || s=1; done; exit $s) & A=$!
(ls Scripts/test-{launch-worker,live,login,reconnect,diagnostics,renderer,glass,audio}.sh | L=$L xargs -P 2 -I{} bash -c 'n=$(basename {} .sh); bash {} > $L/$n.log 2>&1; s=$?; echo "$n exit $s"; exit $s') & S=$!
wait $B || ok=0; wait $A || ok=0; wait $S || ok=0
swift test > $L/root.log 2>&1; a=$?; swift test --package-path Runtime > $L/runtime.log 2>&1; b=$?; echo "package tests exit $a $b"; [ $((a+b)) = 0 ] || ok=0
(cd .build/glide-pairing/Rust && CARGO_TARGET_DIR=../test-target cargo test --lib > ../../test-logs/rust.log 2>&1); r=$?; echo "library tests exit $r"; [ $r = 0 ] || ok=0; rm -rf .build/glide-pairing/test-target
grep -E 'error:|BUILD (SUCC|FAIL)' .build/muse-build.log | sort -u | cut -c1-260 | head
[ $ok = 1 ] && echo ALL_OK || { echo SOMETHING_FAILED; exit 1; }
