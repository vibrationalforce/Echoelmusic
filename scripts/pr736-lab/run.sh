#!/usr/bin/env bash
# Runs against a detached copy; never changes the original checkout or pushes.
set -euo pipefail
if [[ $# -lt 1 || $# -gt 3 ]]; then
  echo "Usage: $0 /path/to/Echoelmusic [output-directory] [commit]" >&2
  exit 2
fi
command -v swift >/dev/null || { echo "Swift 6.2 tooling required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "Python 3 required" >&2; exit 2; }
self="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$1" && pwd)"
requested="${3:-89f252b1f61e60fdf97852c3c6d7f0e4e5c258c3}"
sha="$(git -C "$repo" rev-parse --verify "$requested^{commit}")"
out="${2:-$self/results}"
mkdir -p "$out"; out="$(cd "$out" && pwd)"
# Prevent accidental overwrite/mixing of prior run evidence.
if [[ -e "$out/provenance.txt" ]]; then echo "Use a fresh output directory" >&2; exit 2; fi
tmp="$(mktemp -d)"
trap 'if [[ -d "$tmp/checkout" ]]; then git -C "$repo" worktree remove --force "$tmp/checkout" || true; fi; rmdir "$tmp" 2>/dev/null || true' EXIT
git -C "$repo" worktree add --detach "$tmp/checkout" "$sha"
cp "$self/PR736ListeningLabTests.swift" "$tmp/checkout/EchoelStudio/Engine/Tests/EchoelKernelsTests/"
{
  echo "commit=$sha"
  swift --version
  uname -a
  echo "configuration=release"
  echo "fixture=procedural, 150 BPM, 4 bars + 6 s, PCM24 stereo"
} > "$out/provenance.txt"
python3 "$self/make_fixture.py" "$out/fixtures"
for rate in 48000 44100; do
  ECHOEL_PR736_LAB="$out" ECHOEL_PR736_RATE="$rate" \
    swift test -c release --package-path "$tmp/checkout/EchoelStudio/Engine" \
    --filter PR736ListeningLabTests.testRenderPR736MusicalAB 2>&1 | tee "$out/swift-$rate.log"
  test -s "$out/renders-$rate/COMPLETE.txt"
done
python3 "$self/review_results.py" "$out"
