#!/bin/bash
# Compile the original controller and both AUv3 permission files with isolated StoreKit inputs.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)" == Linux ]] || { echo "Use run.sh for the iOS Simulator." >&2; exit 2; }
work="$(mktemp -d "${TMPDIR:-/tmp}/ST133-swift.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Tests/ST133"
cp ../../../App/Store/StoreController.swift ../../../Plugins/Shared/Plugin{Unlock,License}.swift OfflineTests.swift "$work/Tests/ST133/"
cat > "$work/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name: "ST133", targets: [
    .testTarget(name: "ST133", swiftSettings: [.define("ST133_SIM"), .define("ST133_OFFLINE")])
])
SWIFT
cd "$work"
# Pin the bundled linker on Linux. An empty discovery must fail, even if SwiftPM exits 0.
runs="${ST133_RUNS:-1}"
[[ "$runs" =~ ^([1-9]|10)$ ]] || { echo "Use 1 to 10 passes" >&2; exit 2; }
for ((pass=1;pass<=runs;pass++)); do
    echo "ST-133 pass $pass of $runs"
    swift test --jobs 2 -Xswiftc -use-ld=lld -Xswiftc -warnings-as-errors 2>&1 | tee "$work/pass.log"
    grep -Eq 'Executed 13 tests, with 0 failures' "$work/pass.log"
done
