#!/usr/bin/env bash
# The package structure and identifiers are inspected on the actual unsigned Studio companion build.
set -euo pipefail
git rev-parse HEAD
xcodebuild -version
xcrun --sdk watchos --show-sdk-version
swiftc -swift-version 6 -parse-as-library \
  EchoelStudio/App/Connections/WatchTransportMessage.swift EchoelStudio/Native/WatchTests/WatchTransportAcceptance.swift \
  -o "$RUNNER_TEMP/watch-transport-check"
"$RUNNER_TEMP/watch-transport-check"
sim=EchoelStudio/Native/Tests/CI/simulator.py
phone=$(python3 "$sim" iOS iPhone --create)
watch=$(python3 "$sim" watchOS 'Apple Watch' --create)
pair=$(xcrun simctl pair "$watch" "$phone")
# simctl pair already activates a newly-created pair on current Xcode.
if ! activation=$(xcrun simctl pair_activate "$pair" 2>&1); then
  echo "$activation"
  [[ "$activation" == *"This pair is already active."* ]] || exit 1
fi
xcrun simctl boot "$phone" || true
xcrun simctl boot "$watch" || true
xcrun simctl list pairs
xcodegen generate --spec EchoelStudio/unsigned-watch.yml
project=EchoelStudio/EchoelWatchPair.xcodeproj
derived="$RUNNER_TEMP/watch-pair"
common=(-project "$project" -derivedDataPath "$derived" -configuration Debug CODE_SIGNING_ALLOWED=NO)
xcodebuild build "${common[@]}" -scheme EchoelWatch -destination 'generic/platform=watchOS' \
  2>&1 | tee "$RUNNER_TEMP/watch-device.log" | tail -40
xcodebuild build "${common[@]}" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES -scheme EchoelStudio -destination "id=$phone" \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) WATCH_TRANSPORT_ACCEPTANCE' \
  2>&1 | tee "$RUNNER_TEMP/watch-pair.log" | tail -60
app="$derived/Build/Products/Debug-iphonesimulator/Echoel.app"
watch_app="$app/Watch/EchoelWatch.app"
test -x "$app/Echoel" && test -x "$watch_app/EchoelWatch"
read_plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist"; }
phone_bundle=$(read_plist "$app" CFBundleIdentifier)
watch_bundle=$(read_plist "$watch_app" CFBundleIdentifier)
test "$(read_plist "$watch_app" WKCompanionAppBundleIdentifier)" = "$phone_bundle"
test "$watch_bundle" = "$phone_bundle.watchkitapp"
test "$(read_plist "$watch_app" CFBundleSupportedPlatforms:0)" = WatchSimulator
echo "Embedded $watch_bundle in $phone_bundle/Watch, linked to companion $phone_bundle."
xcrun simctl bootstatus "$phone" -b
xcrun simctl bootstatus "$watch" -b
# Same install boundary as Studio's unsigned iOS launch smoke. Keep the Watch folder intact.
install_app="$RUNNER_TEMP/Phone.app"
ditto "$app" "$install_app"
rm -rf "$install_app/PlugIns"
xcrun simctl install "$phone" "$install_app"
xcrun simctl install "$watch" "$watch_app"
xcrun simctl launch "$phone" "$phone_bundle" -studio.watch.remote.enabled YES
xcrun simctl launch "$watch" "$watch_bundle" --verify-watch-transport
container=$(xcrun simctl get_app_container "$watch" "$watch_bundle" data)
receipt="$container/Documents/watch-transport-receipt.json"
for ((i=0; i<75; i++)); do
  if [[ -s "$receipt" ]]; then
    cat "$receipt"
    python3 - "$receipt" <<'PYTHON'
import json
import sys
import uuid
with open(sys.argv[1]) as source:
    result = json.load(source)
assert result["passed"] is True and result["play"]["playing"] is True and result["stop"]["playing"] is False, result
assert uuid.UUID(result["play"]["id"]) != uuid.UUID(result["stop"]["id"]), result
PYTHON
    exit 0
  fi
  sleep 2
done
echo "::error::The paired watch did not write its transport receipt."
xcrun simctl list pairs
exit 1
