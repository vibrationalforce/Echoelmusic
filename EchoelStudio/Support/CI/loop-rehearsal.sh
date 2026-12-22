#!/usr/bin/env bash
# Reproduce the offline rehearsal on Linux with SwiftPM. No interface or device is involved.
# Run from any checkout with "bash EchoelStudio/Support/CI/loop-rehearsal.sh".
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
swift build --package-path Engine -c release -j 4
bin=$(swift build --package-path Engine -c release --show-bin-path)
swiftc -O -I "$bin/Modules" Support/CI/LoopRehearsal.swift App/Engine/SessionState.swift \
    "$bin"/{EchoelCore,EchoelDSP,EchoelKernels,EchoelEngine}.build/*.swift.o -o "$work/rehearsal"
"$work/rehearsal"
