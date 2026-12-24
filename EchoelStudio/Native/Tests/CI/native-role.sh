#!/usr/bin/env bash
# Build the actual device role, then run its document or media behavior on the matching simulator.
set -euo pipefail
case "$1" in
  vision)
    platform=visionOS sdk=xros scheme=EchoelVision tests=EchoelVisionEditing
    simulator_sdk=xrsimulator ;;
  tv)
    platform=tvOS sdk=appletvos scheme=EchoelTV tests=EchoelTVPlayback
    simulator_sdk=appletvsimulator ;;
  *) echo "Unsupported role $1" >&2; exit 2 ;;
esac
git rev-parse HEAD
xcodebuild -version
xcrun --sdk "$sdk" --show-sdk-version
here=$(cd "$(dirname "$0")" && pwd)
python3 -B "$here/test_role_destination.py"
xcodegen generate --spec EchoelStudio/Native/project.yml
project=EchoelStudio/Native/EchoelNative.xcodeproj
products="$RUNNER_TEMP/native-role"
common=(-project "$project" -derivedDataPath "$products" -configuration Debug CODE_SIGNING_ALLOWED=NO)
xcodebuild build "${common[@]}" -scheme "$scheme" -destination "generic/platform=$platform" 2>&1 | tee "$RUNNER_TEMP/role-device.log" | tail -40
# Choose after the device build. A simulator can vanish while building for hardware.
selection=$(python3 "$here/role_destination.py" "$project" "$platform" "$scheme" "$tests")
read -r device ownership <<< "$selection"
cleanup() {
  if [[ "$ownership" == created ]]; then
    xcrun simctl delete "$device" || echo "Could not remove temporary simulator $device" >&2
  fi
}
trap cleanup EXIT
echo "$platform 26.2 simulator $device ($ownership) ready for $scheme and $tests"
simulator=(ARCHS=arm64 ONLY_ACTIVE_ARCH=YES)
xcodebuild build "${common[@]}" "${simulator[@]}" -scheme "$scheme" -destination "id=$device" 2>&1 | tee "$RUNNER_TEMP/role-sim.log" | tail -40
app="$products/Build/Products/Debug-$simulator_sdk/Echoelmusic.app"
if [[ "$1" == vision ]]; then
  /usr/libexec/PlistBuddy -c 'Print :LSSupportsOpeningDocumentsInPlace' "$app/Info.plist" | grep -Fx true
fi
xcrun simctl install "$device" "$app"
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
pid=$(python3 -B "$here/role_destination.py" --launch "$platform" "$device" "$bundle")
sleep 5
kill -0 "$pid"
echo "$scheme launched on $platform 26.2 simulator $device (process $pid)"
xcrun simctl terminate "$device" "$bundle"
xcodebuild test "${common[@]}" "${simulator[@]}" -scheme "$tests" -destination "id=$device" -parallel-testing-enabled NO \
  -resultBundlePath "$RUNNER_TEMP/role-results" 2>&1 | tee "$RUNNER_TEMP/role-tests.log" | tail -90
