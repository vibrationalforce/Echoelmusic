#!/bin/bash
# Called after the normal launch check. Use its already booted iPhone.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${SIM_UDID:?Requires a booted iPhone simulator}"
: "${RUNNER_TEMP:?Requires a disposable build directory}"
xcrun simctl list devices booted | grep -F "$SIM_UDID" | grep 'iPhone'
test -d EchoelMastering.xcodeproj
work=$(mktemp -d "$RUNNER_TEMP/mastering-XXXXXX")
xcodebuild test -project EchoelMastering.xcodeproj -scheme EchoelMastering \
  -configuration Debug -destination "platform=iOS Simulator,id=$SIM_UDID" \
  -parallel-testing-enabled NO -jobs 2 -derivedDataPath "$PWD/../build/sim" \
  -resultBundlePath "$work/Mastering.xcresult" \
  -only-testing:EchoelMasteringTests/MasterCutTests \
  -only-testing:EchoelMasteringTests/PhaseComparisonTests \
  -only-testing:EchoelMasteringTests/BassInteractionTests \
  -only-testing:EchoelMasteringTests/EQPeakMeterTests \
  -only-testing:EchoelMasteringTests/MasterAssistantTests/testClubUsesExistingExportTargetAndDoesNotCutIntentionalSubBass \
  -only-testing:EchoelMasteringTests/StandardEffectUnitTests/testInsertPeaksTravelThroughTheHostedAudioUnit \
  -only-testing:EchoelSurfaceUITests/MasteringUITests \
  ENABLE_TESTABILITY=YES ONLY_ACTIVE_ARCH=YES ARCHS=arm64 EXCLUDED_ARCHS=x86_64 CODE_SIGNING_ALLOWED=NO \
  2>&1 | tee "$work/test.log" | tail -100 || {
    grep -E 'error:|failed|^Test Case .* passed' "$work/test.log" | tail -90 || true
    exit 1
  }
# A build or a run of only one of the two test bundles is insufficient.
python3 - "$work/test.log" <<'PY'
import re,sys
s=open(sys.argv[1]).read()
passed={method for line in s.splitlines() if "test case" in line.lower() and "passed" in line.lower()
        for method in re.findall(r'\btest[A-Z]\w+',line)}
for name in ['testCompareAndCancelOnSeededMix','testCompareControlsWithLargestText',
             'testClubUsesExistingExportTargetAndDoesNotCutIntentionalSubBass',
             'testInsertPeaksTravelThroughTheHostedAudioUnit']:
    if name not in passed: raise SystemExit('Missing successful XCTest ' + name)
if len(passed)<25 or 'TEST SUCCEEDED' not in s:
    raise SystemExit(f'Expected at least 25 passing iPhone tests, observed {len(passed)}')
print(f'Mastering • iPhone simulator • {len(passed)} passed')
PY
