#!/usr/bin/env bash
# Build the actual device role, then run its document or media behavior on the matching simulator.
set -euo pipefail
case "$1" in
  vision)
    platform=visionOS sdk=xros runtime=xrOS scheme=EchoelVision tests=EchoelVisionEditing
    prefix='Apple Vision Pro'; simulator_sdk=xrsimulator ;;
  tv)
    platform=tvOS sdk=appletvos runtime=tvOS scheme=EchoelTV tests=EchoelTVPlayback
    prefix='Apple TV'; simulator_sdk=appletvsimulator ;;
  *) echo "Unsupported role $1" >&2; exit 2 ;;
esac
git rev-parse HEAD
xcodebuild -version
xcrun --sdk "$sdk" --show-sdk-version
device=$(python3 EchoelStudio/Native/Tests/CI/simulator.py "$runtime" "$prefix")
xcrun simctl boot "$device" || true
xcodegen generate --spec EchoelStudio/Native/project.yml
project=EchoelStudio/Native/EchoelNative.xcodeproj
products="$RUNNER_TEMP/native-role"
common=(-project "$project" -derivedDataPath "$products" -configuration Debug CODE_SIGNING_ALLOWED=NO)
xcodebuild build "${common[@]}" -scheme "$scheme" -destination "generic/platform=$platform" 2>&1 | tee "$RUNNER_TEMP/role-device.log" | tail -40
simulator=(ARCHS=arm64 ONLY_ACTIVE_ARCH=YES)
xcodebuild build "${common[@]}" "${simulator[@]}" -scheme "$scheme" -destination "id=$device" 2>&1 | tee "$RUNNER_TEMP/role-sim.log" | tail -40
xcrun simctl bootstatus "$device" -b
app="$products/Build/Products/Debug-$simulator_sdk/Echoelmusic.app"
if [[ "$1" == vision ]]; then
  /usr/libexec/PlistBuddy -c 'Print :LSSupportsOpeningDocumentsInPlace' "$app/Info.plist" | grep -Fx true
fi
xcrun simctl install "$device" "$app"
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
pid=$(xcrun simctl launch "$device" "$bundle" | awk '{print $NF}')
sleep 5
kill -0 "$pid"
echo "$scheme launched on $platform 26.2 simulator $device (process $pid)"
xcrun simctl terminate "$device" "$bundle"
xcodebuild test "${common[@]}" "${simulator[@]}" -scheme "$tests" -destination "id=$device" -parallel-testing-enabled NO \
  -resultBundlePath "$RUNNER_TEMP/role-results" 2>&1 | tee "$RUNNER_TEMP/role-tests.log" | tail -90
