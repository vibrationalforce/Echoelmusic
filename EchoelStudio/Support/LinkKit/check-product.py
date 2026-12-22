"""Check an unsigned iOS product. Use --signed to require app and profile entitlements too."""
import argparse
from pathlib import Path
import plistlib
import subprocess


def require(ok, message):
    if not ok:
        raise ValueError(message)


def info(path):
    return plistlib.loads((path / "Info.plist").read_bytes())


def inspect_entitlements(path, expected):
    key = "com.apple.developer.networking.multicast"
    signature = plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", str(path)], stderr=subprocess.DEVNULL))
    profile = plistlib.loads(subprocess.check_output(
        ["security", "cms", "-D", "-i", str(path / "embedded.mobileprovision")]))["Entitlements"]
    for source in (signature, profile):
        require(source.get(key, False) is expected, f"{path.name}: multicast grant mismatch")
        require(source.get("application-identifier", "").endswith("." + info(path)["CFBundleIdentifier"]),
                "Unexpected provisioning identity")


def check(app, signed):
    extension, = (app / "PlugIns").glob("*.appex")
    for product, is_app in ((app, True), (extension, False)):
        data = info(product)
        expected = "com.echoelmusic.app" if is_app else "com.echoelmusic.app.auv3"
        require(data["CFBundleIdentifier"] == expected, "Unexpected product")
        require(data.get("ABLLinkStartStopSyncSupported", False) is is_app, "Transport declaration")
        require(not data.get("ABLLinkAudioSupported"), "Link audio must remain off")
        require(("Ableton Link" in data.get("NSLocalNetworkUsageDescription", "")) is is_app,
                "Local network disclosure")
        require((product / "LinkKitResources.bundle").is_dir() is is_app, "Resource isolation")
        # Xcode can keep the code in a separate debug dylib behind a tiny launch stub.
        executable = product / data["CFBundleExecutable"]
        debug = product / (executable.name + ".debug.dylib")
        binaries = [executable] + ([debug] if debug.is_file() else [])
        linked = any(b"ABLLinkSettingsViewController" in path.read_bytes() for path in binaries)
        require(linked is is_app, "Static SDK isolation")
        if signed:
            inspect_entitlements(product, is_app)
    print("LinkKit app and AUv3 checks passed", "(signed)" if signed else "(unsigned)")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("--signed", action="store_true")
    args = parser.parse_args()
    check(args.app, args.signed)
