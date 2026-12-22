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
bash EchoelStudio/Native/Tests/WatchStatusDelivery/check.sh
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
phone_state="$phone_container/Documents/watch-transport-phone-state.json"
report_pair_failure() {
  local result=$?
  if [[ "$result" == 0 ]]; then return; fi
  set +e
  local evidence device
  for evidence in "$phone_state" "$container/Documents/watch-transport-progress.json" "$container/Documents/watch-transport-receipt.json"; do
    if [[ -s "$evidence" ]]; then echo "$evidence"; cat "$evidence"; echo; fi
  done
  # Keep the terminal failure. A bounded passive sample can distinguish later phone delivery.
  if [[ -s "$container/Documents/watch-transport-receipt.json" ]] && python3 - "$container/Documents/watch-transport-receipt.json" "$run_id" <<'PYTHON'
import json, sys
with open(sys.argv[1]) as stream:
    report = json.load(stream)
sys.exit(0 if report.get("runID") == sys.argv[2] and report.get("stage") == "replyFailed" and report.get("passed") is False else 1)
PYTHON
  then
    for elapsed in 10 20 30 40; do
      sleep 10
      echo "After the terminal Watch failure (+${elapsed}s):"
      for evidence in "$phone_state" "$container/Documents/watch-transport-receipt.json"; do
        if [[ -s "$evidence" ]]; then cat "$evidence"; echo; fi
      done
    done
  fi
  for device in "$watch" "$phone"; do
    xcrun simctl spawn "$device" log show --last 6m --info --style compact \
      --predicate 'subsystem ==[c] "com.apple.watchconnectivity" OR process == "wcd" OR ((process == "Echoel" OR process == "EchoelWatch") AND eventMessage CONTAINS[c] "watch")' | tail -100
  done
  xcrun simctl list pairs
  return "$result"
}
trap report_pair_failure EXIT

# Read only state written by this launch. The OS may register the companion after activation.
phone_reports() {
  [[ -s "$phone_state" ]] && python3 EchoelStudio/Native/Tests/CI/watch_receipt.py --link "$phone_state" "$run_id" "$1" "${2:-0}"
}
phone_sample() {
  python3 - "$phone_state" <<'PYTHON'
import json, sys
with open(sys.argv[1]) as f:
    sample = json.load(f)["sample"]
if type(sample) is not int or sample <= 0:
    raise ValueError("Missing simulator sample")
print(sample)
PYTHON
}
start_phone() {
  local phone_output i
  # Never read the preceding launch's registration after a restart.
  rm -f "$phone_state"
  phone_output=$(xcrun simctl launch --terminate-running-process "$phone" "$phone_bundle" \
    -studio.watch.remote.enabled YES --watch-transport-run "$run_id")
  echo "$phone_output"
  phone_pid=${phone_output##*: }
  for ((i=0; i<150; i++)); do
    if phone_reports isPaired; then break; fi
    if ! kill -0 "$phone_pid" 2>/dev/null; then break; fi
    sleep 2
  done
  if ! phone_reports isPaired; then
    echo "::error::Studio failed to activate its paired Watch session for run $run_id."
    exit 1
  fi
  echo "iPhone confirmed its active paired session for run $run_id."
}
# The registration launch opens WCSession without sending any status or transport request.
# A paired phone alone cannot prove that the restarted Watch has registered (run 49101718985).
wait_for_companion() {
  local baseline=$1 seconds=$2 i
  for ((i=0; i<seconds; i++)); do
    if ! kill -0 "$phone_pid" 2>/dev/null; then return 1; fi
    if phone_reports companion "$baseline"; then return 0; fi
    sleep 1
  done
  phone_reports companion "$baseline"
}
register_watch() {
  xcrun simctl launch --terminate-running-process "$watch" "$watch_bundle" --register-watch-transport
}
# On cold simulators registration can remain one-sided even after wcd begins receiving
# packets (job 156916338060). Exercise the actual data path before rebooting either peer.
# The separate launch only asks for status. Its marker is never a transport receipt.
warm_watch() {
  # In job 157123689769, 180 sleeps consumed 203 s while the Watch stopped
  # checking after 180 s. Share one explicit elapsed budget with the app.
  local nonce marker output pid started limit=180 next_sample=160 previous=0
  if [[ "${1:-}" == recovered ]]; then limit=360; fi
  nonce=$(uuidgen | tr '[:lower:]' '[:upper:]') || return 1
  marker="$container/Documents/watch-transport-warm.txt"
  started=$SECONDS
  output=$(xcrun simctl launch --terminate-running-process "$watch" "$watch_bundle" \
    --warm-watch-transport "$nonce" "$limit") || return 1
  pid=${output##*: }
  echo "Waiting for two fresh stopped replies on the same connection."
  while (( SECONDS - started < limit )); do
    if ! kill -0 "$phone_pid" 2>/dev/null || ! kill -0 "$pid" 2>/dev/null; then return 1; fi
    # Only the last cold launch may continue past 180 s. Keep the same session.
    # Require a fresh heartbeat every 20 s and no transport attempt on the phone.
    if (( limit > 180 && SECONDS - started >= next_sample )); then
      previous=$(python3 EchoelStudio/Native/Tests/CI/watch_receipt.py --warming \
        "$phone_state" "$run_id" "$previous") || {
        echo "::error::Inactive, stale or non-status iPhone session during Watch warm-up."
        return 1
      }
      echo "Status-only phone sample $previous at $((SECONDS - started)) s."
      next_sample=$((SECONDS - started + 20))
    fi
    if [[ -s "$marker" && "$(cat "$marker")" == "$nonce" ]]; then
      echo "Watch status round trips confirmed. A new launch must still verify Play and Stop."
      return 0
    fi
    sleep 1
  done
  return 1
}
start_phone
if ! phone_reports companion; then
  register_watch
  if ! wait_for_companion 0 30 && ! warm_watch; then
    echo "No companion registration. Restarting the dedicated Watch simulator once before transport."
    cat "$phone_state" || true
    xcrun simctl shutdown "$watch"
    xcrun simctl bootstatus "$watch" -b
    # A reboot has killed the registration process. Restore it before testing the phone link.
    register_watch
    baseline=$(phone_sample)
    if ! wait_for_companion "$baseline" 20; then
      # Stop the old sampler before removing its report so it cannot race the relaunch.
      echo "No fresh registration after Watch restart. Reactivating Studio once."
      xcrun simctl terminate "$phone" "$phone_bundle"
      start_phone
      baseline=$(phone_sample)
      if ! wait_for_companion 0 15; then
        # In run 50517342614 the phone's wcd lost its XPC connection. Relaunching
        # Studio does not restart that service. Only cycle the dedicated simulator
        # once, before the first probe and only on a fresh, silent, one-sided pair.
        if kill -0 "$phone_pid" 2>/dev/null && phone_reports stalled "$baseline"; then
          echo "No companion after reactivation. Restarting the dedicated iPhone simulator once."
          cat "$phone_state"; echo
          xcrun simctl shutdown "$phone"
          xcrun simctl bootstatus "$phone" -b
          if [[ "$(xcrun simctl get_app_container "$phone" "$phone_bundle" data)" != "$phone_container" ]]; then
            echo "::error::iPhone app data container changed after simulator restart."
            exit 1
          fi
          start_phone
          register_watch
          wait_for_companion 0 15 || echo "::warning::No registration signal after iPhone restart."
        fi
        if ! phone_reports companion && ! warm_watch recovered; then
          echo "::error::No fresh status exchange after simulator recovery."
          exit 1
        fi
      fi
    fi
  fi
fi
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
    python3 EchoelStudio/Native/Tests/CI/watch_receipt.py "$receipt" "$phone_state" "$run_id"
    exit 0
  fi
  sleep 2
done
echo "::error::The paired watch did not write its transport receipt."
exit 1
