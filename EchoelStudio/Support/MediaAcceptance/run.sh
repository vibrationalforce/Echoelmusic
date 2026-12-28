#!/bin/bash
# Unsigned, disposable Simulator only. The temporary app replaces its startup with the probe;
# every exporter, shader and package is built from the current Studio sources and specification.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
studio=$(cd "$here/../.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/echoel-media-XXXXXX")
simulator=''
cleanup() {
  if [[ -n "$simulator" ]]; then xcrun simctl delete "$simulator" || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
for tool in xcodegen xcodebuild xcrun ffmpeg ffprobe python3 rsync; do command -v "$tool" >/dev/null; done
mkdir -p "$work/Studio"
rsync -a --exclude '.build' --exclude '*.xcodeproj' "$studio/" "$work/Studio/"
# Keep Project.starter and every other declaration in the shipping app's source file.
# Only the entry-point attribute moves to the probe in this temporary target.
python3 - "$work/Studio/App/EchoelStudioApp.swift" <<'PY'
from pathlib import Path
import sys
p = Path(sys.argv[1])
source = p.read_text()
if source.count('\n@main\n') != 1:
    raise SystemExit('expected one Studio app entry-point attribute')
p.write_text(source.replace('\n@main\n', '\n', 1))
PY
cp "$here/DocumentExportAcceptance.swift" "$work/Studio/App/DocumentExportAcceptance.swift"
cp "$here/FilmDirectorAcceptance.swift" "$work/Studio/App/FilmDirectorAcceptance.swift"
cp "$here/MotionWriterAcceptance.swift" "$work/Studio/App/MotionWriterAcceptance.swift"
cp "$here/Probe.swift" "$work/Studio/App/MediaAcceptanceApp.swift"
cp "$here/NoteAndImpulseAcceptance.swift" "$work/Studio/App/NoteAndImpulseAcceptance.swift"
cp "$here/OriginalMIDI2Acceptance.swift" "$work/Studio/App/OriginalMIDI2Acceptance.swift"
xcodegen generate --spec "$work/Studio/project.yml" --project "$work/Studio"
xcrun simctl list --json > "$work/sims.json"
read -r device runtime < <(python3 - "$work/sims.json" <<'PY'
import sys,json
s=json.load(open(sys.argv[1])); r=max((r for r in s['runtimes'] if r['isAvailable'] and '.iOS-' in r['identifier']),key=lambda r:tuple(map(int,r['version'].split('.'))))
# Choose a device the selected runtime explicitly supports, with the same model as Studio smoke when possible.
phones=[d for d in s['devices'][r['identifier']] if d['isAvailable'] and d['name'].startswith('iPhone')]
d=next((d for d in phones if d['name']=='iPhone 17 Pro'),phones[0]);print(d['deviceTypeIdentifier'],r['identifier'])
PY
)
simulator=$(xcrun simctl create "Echoelmusic Media Acceptance" "$device" "$runtime")
xcrun simctl boot "$simulator"
if ! xcodebuild build -jobs 2 -project "$work/Studio/EchoelStudio.xcodeproj" -scheme EchoelStudio \
  -destination "id=$simulator" -configuration Debug -derivedDataPath "$work/build" -resultBundlePath "$work/media.xcresult" \
  ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) ECHOEL_MEDIA_ACCEPTANCE' CODE_SIGNING_ALLOWED=NO \
  2>&1 | tee "$work/xcode.log" | tail -45; then
  bash "$studio/Support/CI/build-issues.sh" "$work/xcode.log" "$work/media.xcresult"
  exit 1
fi
app=$(find "$work/build/Build/Products/Debug-iphonesimulator" -maxdepth 1 -name '*.app' -print -quit)
test -n "$app"
# Match Studio's own simulator smoke: the unsigned AU extension is exercised by the separate AU job.
mkdir -p "$work/Smoke/Echoel.app"
rsync -a --exclude PlugIns "$app/" "$work/Smoke/Echoel.app/"
xcrun simctl bootstatus "$simulator" -b
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
xcrun simctl install "$simulator" "$work/Smoke/Echoel.app"
container=$(xcrun simctl get_app_container "$simulator" "$bundle" data)
run=$(uuidgen)
ref="$container/tmp/$run"
mkdir -p "$ref"
python3 "$here/reference.py" prepare "$ref"
SIMCTL_CHILD_ECHOEL_MEDIA_RUN="$run" xcrun simctl launch "$simulator" "$bundle"
for ((n=0; n<360; n++)); do [[ ! -f "$ref/done.json" ]] || break; sleep 2; done
if [[ ! -f "$ref/done.json" ]]; then echo 'Media probe did not finish within 12 minutes' >&2; exit 1; fi
cat "$ref/done.json"
bash "$here/iamf-reference.sh" "$work"
ECHOEL_IAMF_DECODER="$work/iamf-build/test/tools/iamfdec/iamfdec" python3 "$here/reference.py" verify "$ref"
python3 "$here/verify-stage-hap.py" "$ref"
python3 "$here/verify-motion-guide.py" "$ref"
