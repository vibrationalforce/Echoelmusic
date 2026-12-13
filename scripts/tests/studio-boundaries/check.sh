#!/usr/bin/env bash
# Host regression tests. No network, signing or simulator. The Linux shim does
# not model Apple file coordination, app permissions, hardware or live sessions.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
studio=$(cd "$here/../../../EchoelStudio" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/Tests"
ln -s "$studio/Core" "$scratch/Core"
cp "$here/ReleaseBoundaryTests.swift" "$scratch/Tests/"
case "$(uname -s)" in
  Linux) cp "$here/LinuxFileScope.swift" "$scratch/Tests/"
         echo 'Linux: plain temporary files only. Apple access and coordination untested.' ;;
  Darwin) ;;
  *) echo 'This check requires a Linux or macOS Swift host.' >&2; exit 2 ;;
esac
cp "$studio/Native/Tests/"{NativeDocumentTests,VisionSongTests}.swift \
   "$studio/Native/Vision/"{SpatialPlacement,VisionSong}.swift \
   "$studio/Native/Shared/NativeSongFile.swift" "$scratch/Tests/"
for suite in CameraArbitration FieldGridTouches HealthPulse MappingPreset Modulation \
             PerformanceControl SpatialObject StageMonitor StudioFeatureIndex TouchVelocity; do
    cp "$studio/Core/Tests/EchoelCoreTests/${suite}Tests.swift" "$scratch/Tests/"
done
cat > "$scratch/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StudioBoundaryCheck",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "Core")],
    targets: [
        .testTarget(name: "HostTests", dependencies: [.product(name: "EchoelCore", package: "Core")],
                    path: "Tests")
    ]
)
SWIFT
swift test --package-path "$scratch" --jobs "${SWIFT_JOBS:-4}"
