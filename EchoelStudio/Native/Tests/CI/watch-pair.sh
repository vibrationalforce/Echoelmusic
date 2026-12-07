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
if ! xcodebuild build -jobs 2 "${common[@]}" ARCHS=arm64 ONLY_ACTIVE_ARCH=YES -scheme EchoelStudio -destination "id=$phone" \
  -resultBundlePath "$RUNNER_TEMP/watch-pair.xcresult" \
  'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) WATCH_TRANSPORT_ACCEPTANCE' \
  2>&1 | tee "$RUNNER_TEMP/watch-pair.log" | tail -60; then
  bash EchoelStudio/Support/CI/build-issues.sh "$RUNNER_TEMP/watch-pair.log" "$RUNNER_TEMP/watch-pair.xcresult"
  exit 1
fi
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
# Verify that the executable delivered inside the phone contains the simulator-only probe.
python3 - "$watch_app/EchoelWatch" <<'PYTHON'
from pathlib import Path
import sys
executable = Path(sys.argv[1])
images = [executable, executable.with_name(executable.name + ".debug.dylib")]
assert any(b"watch-transport-receipt.json" in image.read_bytes() for image in images if image.is_file()), \
    "Missing Watch acceptance probe in the embedded simulator executable and its Debug image."
PYTHON
xcrun simctl bootstatus "$phone" -b
xcrun simctl bootstatus "$watch" -b
# Same install boundary as Studio's unsigned iOS launch smoke. Keep the Watch folder intact.
install_app="$RUNNER_TEMP/Phone.app"
ditto "$app" "$install_app"
rm -rf "$install_app/PlugIns"
xcrun simctl install "$phone" "$install_app"
xcrun simctl install "$watch" "$watch_app"
container=$(xcrun simctl get_app_container "$watch" "$watch_bundle" data)
run_id=$(uuidgen)
mkdir -p "$container/Documents"
printf '%s\n' "$run_id" > "$container/Documents/watch-transport-request.txt"
echo "Seeded Watch run $run_id in $container/Documents"
phone_container=$(xcrun simctl get_app_container "$phone" "$phone_bundle" data)
ready="$phone_container/Documents/watch-transport-phone-ready.txt"
phone_output=$(xcrun simctl launch --terminate-running-process "$phone" "$phone_bundle" \
  -studio.watch.remote.enabled YES --watch-transport-run "$run_id")
echo "$phone_output"
phone_pid=${phone_output##*: }
for ((i=0; i<150; i++)); do
  if [[ -s "$ready" && "$(cat "$ready")" == "$run_id" ]]; then break; fi
  if ! kill -0 "$phone_pid" 2>/dev/null; then break; fi
  sleep 2
done
if [[ ! -s "$ready" || "$(cat "$ready")" != "$run_id" ]]; then
  echo "::error::Studio failed to activate its paired Watch session for run $run_id."
  exit 1
fi
echo "iPhone confirmed its active paired session for run $run_id."
# A system-initiated launch after installation can leave an earlier test-only receipt.
rm -f "$container/Documents/watch-transport-receipt.json" "$container/Documents/watch-transport-progress.json"
watch_output=$(xcrun simctl launch --terminate-running-process "$watch" "$watch_bundle" --verify-watch-transport "$run_id")
echo "$watch_output"
watch_pid=${watch_output##*: }
running_container=$(xcrun simctl get_app_container "$watch" "$watch_bundle" data)
if [[ "$container" != "$running_container" ]]; then
  echo "::error::Watch app data container changed after launch ($container to $running_container)."
  exit 1
fi
receipt="$container/Documents/watch-transport-receipt.json"
for ((i=0; i<120; i++)); do
  if ! kill -0 "$phone_pid" 2>/dev/null || ! kill -0 "$watch_pid" 2>/dev/null; then
    echo "::error::One companion application exited before writing its receipt (phone $phone_pid, watch $watch_pid)."
    break
  fi
  if [[ -s "$receipt" ]]; then
    cat "$receipt"
    python3 - "$receipt" "$run_id" <<'PYTHON'
import json
import sys
import uuid
with open(sys.argv[1]) as source:
    result = json.load(source)
assert uuid.UUID(result["runID"]) == uuid.UUID(sys.argv[2]), result
assert result["passed"] is True and result["play"]["playing"] is True and result["stop"]["playing"] is False, result
assert uuid.UUID(result["play"]["id"]) != uuid.UUID(result["stop"]["id"]), result
PYTHON
    exit 0
  fi
  sleep 2
done
echo "::error::The paired watch did not write its transport receipt."
echo "Watch data container: $container"
ls -la "$container/Documents" || true
if [[ -f "$container/Documents/watch-transport-progress.json" ]]; then
  cat "$container/Documents/watch-transport-progress.json"
fi
xcrun simctl spawn "$watch" log show --last 6m --style compact \
  --predicate 'process == "EchoelWatch" OR (process == "wcd" AND eventMessage CONTAINS[c] "echoelmusic")' | tail -80 || true
xcrun simctl spawn "$phone" log show --last 6m --style compact \
  --predicate 'process == "Echoel" OR (process == "wcd" AND eventMessage CONTAINS[c] "echoelmusic")' | tail -60 || true
xcrun simctl list pairs
exit 1
