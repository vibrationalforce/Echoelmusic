"""Build one committed target unsigned, then inspect the SDK and minimum OS in its binaries."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]

def output(args, cwd=None):
    return subprocess.check_output(args, cwd=cwd, text=True).strip()

def version(text):
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", text):
        raise ValueError(f"unrecognised version {text!r}")
    return tuple(int(part) for part in text.split("."))

def binary_versions(text, major):
    values = {}
    for chunk in text.split("cmd LC_BUILD_VERSION")[1:]:
        found = dict(re.findall(r"^\s*(platform|minos|sdk)\s+(\S+)\s*$", chunk.split("Load command")[0], re.M))
        if found.get("platform") == "IOS":
            values = found
            break
    if (not {"sdk", "minos"}.issubset(values) or version(values["sdk"])[0] != major
            or version(values["minos"]) not in ((18,), (18, 0), (18, 0, 0))):
        raise ValueError(f"expected arm64 iPhoneOS SDK {major}.x and iOS 18.0 deployment floor, found {values}")
    return values

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("product", choices=("legacy", "studio", "bench"))
    parser.add_argument("--checkout", type=Path, default=ROOT)
    parser.add_argument("--sdk-major", type=int, default=27)
    args = parser.parse_args()
    if sys.platform != "darwin" or not shutil.which("xcodebuild"):
        print("SKIP: a Mac with the selected Xcode and iPhoneOS SDK is required.", file=sys.stderr)
        return 77
    sdk = output(["xcrun", "--sdk", "iphoneos", "--show-sdk-version"])
    if version(sdk)[0] != args.sdk_major:
        sys.exit(f"Selected iPhoneOS SDK is {sdk}; select Xcode with SDK {args.sdk_major}.x via DEVELOPER_DIR.")
    sha = output(["git", "rev-parse", "HEAD"], cwd=args.checkout)
    with tempfile.TemporaryDirectory(prefix="echoel-sdk-") as work:
        source, derived = Path(work) / "source", Path(work) / "build"
        subprocess.run(["git", "clone", "--quiet", "--local", "--no-checkout", str(args.checkout.resolve()), str(source)], check=True)
        subprocess.run(["git", "checkout", "--quiet", "--detach", sha], cwd=source, check=True)
        command = ["xcodebuild"]
        if args.product == "bench":
            folder = source / "Experiments/EchoelAIBench"
            listing = json.loads(output(["xcodebuild", "-list", "-json", "-onlyUsePackageVersionsFromResolvedFile"], folder))
            schemes = listing.get("workspace", listing.get("project", {})).get("schemes", [])
            scheme = next((name for name in ("EchoelAIBench-Package", "BenchCore", "EchoelAIBench") if name in schemes), None)
            if not scheme:
                sys.exit(f"Could not identify the experiment's scheme among {schemes}.")
            command += ["build-for-testing", "-onlyUsePackageVersionsFromResolvedFile", "-scheme", scheme]
        else:
            folder = source if args.product == "legacy" else source / "EchoelStudio"
            scheme = "Echoelmusic" if args.product == "legacy" else "EchoelStudio"
            subprocess.run(["xcodegen", "generate", "--spec", "project.yml"], cwd=folder, check=True)
            command += ["build", "-project", scheme + ".xcodeproj", "-scheme", scheme, "CURRENT_PROJECT_VERSION=1"]
        command += ["-configuration", "Release", "-destination", "generic/platform=iOS", "-derivedDataPath",
                    str(derived), "CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO", "CODE_SIGN_IDENTITY="]
        subprocess.run(command, cwd=folder, check=True, stdout=sys.stderr)
        products = derived / "Build/Products/Release-iphoneos"
        if args.product == "bench":
            bundles = list(products.rglob("*DeviceBench*.xctest")) or list(products.rglob("*EchoelAIBench*.xctest"))
        else:
            app = products / ("Echoelmusic.app" if args.product == "legacy" else "Echoel.app")
            bundles = [app, *sorted(app.glob("PlugIns/*.appex"))]
            ids = [plistlib.loads((b / "Info.plist").read_bytes())["CFBundleIdentifier"] for b in bundles]
            if "com.echoelmusic.app.auv3" not in ids:
                sys.exit("The app build is missing the registered AUv3 extension.")
        if not bundles:
            sys.exit("Xcode did not produce the expected test bundle.")
        binaries = {}
        for bundle in bundles:
            executable = plistlib.loads((bundle / "Info.plist").read_bytes())["CFBundleExecutable"]
            metadata = output(["xcrun", "vtool", "-arch", "arm64", "-show-build", str(bundle / executable)])
            binaries[bundle.name] = binary_versions(metadata, args.sdk_major)
        print(json.dumps({"product": args.product, "sha": sha, "xcode": output(["xcodebuild", "-version"]),
                          "selectedSDK": sdk, "binaries": binaries}, indent=2))
    return 0

if __name__ == "__main__":
    sys.exit(main())
