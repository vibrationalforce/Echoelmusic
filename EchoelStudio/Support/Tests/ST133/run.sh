#!/bin/bash
# Needs an existing, dedicated iOS Simulator (18+) and local Xcode / XcodeGen.
set -euo pipefail
cd "$(dirname "$0")"
: "${SIMULATOR_UDID:?Select a dedicated iOS Simulator UDID, no physical device}"
for tool in xcodegen xcrun xcodebuild python3; do
    command -v "$tool" >/dev/null || { echo "Missing tool: $tool" >&2; exit 2; }
done
xcrun simctl list devices available -j | python3 -c '
import json, os, sys
matches = [d for runtime, devices in json.load(sys.stdin)["devices"].items()
           if ".iOS-" in runtime for d in devices
           if d["udid"] == os.environ["SIMULATOR_UDID"]]
if len(matches) != 1:
    raise SystemExit("Expected one available iOS Simulator")
'
output="$(mktemp -d "${TMPDIR:-/tmp}/ST133.XXXXXXXX")"
echo "Local test evidence in $output"
git rev-parse HEAD > "$output/base.txt"
xcodegen generate --spec ST133.yml
for suite in ST133Offline ST133Local; do
    bundle="$output/$suite.xcresult"
    xcodebuild test -project ST133.xcodeproj -scheme ST133 -configuration Debug \
        -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
        -derivedDataPath "$output/DerivedData" -parallel-testing-enabled NO \
        -test-timeouts-enabled YES -default-test-execution-time-allowance 60 \
        -only-testing:"$suite" -resultBundlePath "$bundle" \
        CODE_SIGNING_ALLOWED=NO | tee "$output/$suite.log"
    xcrun xcresulttool get test-results summary --path "$bundle" > "$output/$suite.json"
    cat "$output/$suite.json"
    python3 - "$suite" "$output/$suite.json" <<'PY'
import json, sys
with open(sys.argv[2]) as source:
    s = json.load(source)
expected = {"ST133Offline": 13, "ST133Local": 1}[sys.argv[1]]
if (s.get("passedTests") != expected or s.get("totalTestCount") != expected
        or s.get("failedTests") != 0 or s.get("skippedTests") != 0):
    raise SystemExit("Missing, skipped, or failing ST-133 tests. Inspect the result bundle.")
print(f"ST-133 verified {sys.argv[1]} passed={expected} failed=0 skipped=0")
PY
done
