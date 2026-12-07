#!/usr/bin/env python3
"""Export two independently usable MIT Swift packages from a pinned Studio source revision."""

import argparse
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
EXAMPLE = "EchoelStudio/Examples/SignalAndStage"
LIBRARIES = {
    "EchoelBodySignals": ("DSP", [
        "HeartRateMeasurement", "RRIntervalHygiene", "HRVMetrics", "HRVNormalization",
        "HRVCoherence", "BeatDerivedSources", "BreathEstimator", "StrapBeatHistory",
    ], [
        "HeartRateMeasurementTests", "RRIntervalHygieneTests", "HRVMetricsTests",
        "HRVNormalizationTests", "HRVCoherenceTests", "BeatDerivedSourcesTests",
        "BreathEstimatorTests", "StrapBeatHistoryTests",
    ]),
    "EchoelStageProtocols": ("Core", ["ConnectionsPackets"], ["ConnectionsPacketTests"]),
}


def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args])


def write(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def export_library(directory, revision, name, source_module, sources, tests):
    library = directory / name
    module = "Echoel" + source_module
    package = f"""// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "{name}",
    products: [.library(name: "{name}", targets: ["{name}"])],
    targets: [
        .target(name: "{name}"),
        .testTarget(name: "{name}Tests", dependencies: ["{name}"]),
    ]
)
"""
    write(library / "Package.swift", package.encode())
    write(library / "LICENSE", git("show", f"{revision}:LICENSE"))
    write(library / "SOURCE-REVISION", (revision + "\n").encode())
    for kind, names, old, new in [
        ("Sources", sources, module, name), ("Tests", tests, module + "Tests", name + "Tests"),
    ]:
        for filename in names:
            path = f"EchoelStudio/{source_module}/{kind}/{old}/{filename}.swift"
            data = git("show", f"{revision}:{path}")
            if kind == "Tests":
                data = data.replace(f"@testable import {module}\n".encode(), f"@testable import {name}\n".encode())
            write(library / kind / new / (filename + ".swift"), data)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path, help="a new output directory")
    parser.add_argument("--revision", default="HEAD", help="the commit containing the packages and example")
    args = parser.parse_args()
    revision = git("rev-parse", "--verify", "--end-of-options", args.revision + "^{commit}").decode().strip()
    destination = args.destination.absolute()
    if destination.exists():
        parser.error(f"destination already exists: {destination}")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent) as temporary:
        directory = Path(temporary) / "packages"
        for name, (module, sources, tests) in LIBRARIES.items():
            export_library(directory, revision, name, module, sources, tests)
        files = git("ls-tree", "-rz", "--name-only", revision, "--", EXAMPLE).split(b"\0")
        for item in filter(None, files):
            path = item.decode()
            relative = Path(path).relative_to(EXAMPLE)
            write(directory / "SignalAndStage" / relative, git("show", f"{revision}:{path}"))
        if not (directory / "SignalAndStage" / "Package.swift").is_file():
            parser.error("the example client is missing from this revision")
        directory.rename(destination)
    print(f"Exported {revision} to {destination}")


if __name__ == "__main__":
    main()
