#!/usr/bin/env python3
"""Verify local Studio archive and TestFlight export. No changes to Apple state.

The archive uses Xcode's temporary ad-hoc signature. Only the exported IPA
must carry Apple's distribution signature and both App Store profiles.
"""
import argparse
import datetime
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import zipfile

STUDIO = Path(__file__).resolve().parents[1] / "EchoelStudio"
APP = "com.echoelmusic.app"
AU = APP + ".auv3"
GROUPS = "com.apple.security.application-groups"
TEAM = "com.apple.developer.team-identifier"
IDENTITY = "application-identifier"
SHARED = "group.com.echoelmusic.shared"
EXPECTED = {APP: {SHARED, "group.com.echoelmusic"}, AU: {SHARED}}


class Invalid(Exception):
    """Only fixed messages, never raw signing output or account identifiers."""


def require(condition, message):
    if not condition:
        raise Invalid(message)


def command(*args):
    result = subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=180)
    require(result.returncode == 0, f"{Path(args[0]).name} {args[1]} failed")
    return result


def components(info):
    ext = info["NSExtension"]
    require(ext["NSExtensionPointIdentifier"] == "com.apple.AudioUnit-UI", "Wrong extension type")
    rows = ext["NSExtensionAttributes"]["AudioComponents"]
    ids = {(row["type"], row["subtype"], row["manufacturer"]) for row in rows}
    require(ids and len(ids) == len(rows), "Empty or duplicate Audio Unit registration")
    return ids


def check_claims(claims, bundle_id):
    groups = claims.get(GROUPS)
    require(isinstance(groups, list) and len(groups) == len(EXPECTED[bundle_id])
            and set(groups) == EXPECTED[bundle_id], "Signed App Groups differ from Studio")
    require(claims.get("inter-app-audio", False) is (bundle_id == APP), "Inter-App Audio mismatch")
    require("com.apple.developer.healthkit" not in claims, "Unexpected HealthKit entitlement")


def check_distribution(claims, profile, bundle_id, team):
    # Apple TN3125: a profile may authorize more groups than the bundle claims.
    # App ID prefixes of existing apps may differ from the current team ID.
    grant = profile["Entitlements"]
    prefixes = profile.get("ApplicationIdentifierPrefix", [])
    require(isinstance(prefixes, list) and len(prefixes) == 1
            and re.fullmatch(r"[A-Z0-9]{10}", prefixes[0]), "Invalid App ID prefix")
    require(profile.get("TeamIdentifier") == [team], "Provisioning team mismatch")
    require("ProvisionedDevices" not in profile and profile.get("ProvisionsAllDevices", False) is False
            and grant.get("beta-reports-active") is True, "Expected App Store provisioning")
    require(profile["ExpirationDate"] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
            "Expired provisioning profile")
    for record in (claims, grant):
        require(record.get(TEAM) == team, "Signed or provisioned team mismatch")
        require(record.get(IDENTITY) == prefixes[0] + "." + bundle_id, "Application identifier mismatch")
        for key in ("get-task-allow", "com.apple.security.get-task-allow"):
            require(record.get(key, False) is False, "Debug entitlement enabled")
    require(isinstance(grant.get(GROUPS), list) and EXPECTED[bundle_id].issubset(grant[GROUPS]),
            "Profile lacks a required App Group")
    if bundle_id == APP:
        require(grant.get("inter-app-audio") is True, "Profile lacks Inter-App Audio")


def check_bundle(bundle, bundle_id, version, build, team, distribution):
    info = plistlib.loads((bundle / "Info.plist").read_bytes())
    # Check the final bundles, including keys injected by build settings.
    require(not any(key.startswith("NSLocation") for key in info)
            and "location" not in info.get("UIBackgroundModes", []),
            "Unexpected location access in Studio")
    require(info.get("CFBundleIdentifier") == bundle_id, "Bundle identifier mismatch")
    require(info.get("CFBundleVersion") == build and info.get("CFBundleShortVersionString") == version,
            "Version or build number mismatch")
    if bundle_id == AU:
        source = plistlib.loads((STUDIO / "Plugins/AUv3/Info.plist").read_bytes())
        require(components(info) == components(source), "Audio Unit inventory changed")
    # Keep certificate subjects, team ID, profile payloads and tool diagnostics off CI logs.
    verify = ["/usr/bin/codesign", "--verify", "--strict"]
    if distribution:
        verify.append(f'-R=anchor apple generic and certificate leaf[subject.OU] = "{team}" and identifier "{bundle_id}"')
    command(*verify, bundle)
    metadata = command("/usr/bin/codesign", "--display", "--verbose=4", bundle).stderr.splitlines()
    claims = plistlib.loads(command("/usr/bin/codesign", "--display", "--entitlements", "-", "--xml", bundle).stdout)
    check_claims(claims, bundle_id)
    if not distribution:
        require(b"Signature=adhoc" in metadata, "Expected ad-hoc archive signature")
        return
    require(any(line.startswith((b"Authority=Apple Distribution:", b"Authority=iPhone Distribution:"))
                for line in metadata), "Expected distribution certificate")
    profile = plistlib.loads(command("/usr/bin/security", "cms", "-D", "-i", bundle / "embedded.mobileprovision").stdout)
    check_distribution(claims, profile, bundle_id, team)


def check_products(folder, version, build, team, distribution):
    apps = list(folder.glob("*.app"))
    require(len(apps) == 1, "Expected exactly one app")
    app = apps[0]
    plugin = app / "PlugIns/EchoelPlugins.appex"
    require(list(app.rglob("*.appex")) == [plugin], "Expected exactly one Studio AUv3")
    for bundle, identifier, label in ((app, APP, "Studio"), (plugin, AU, "AUv3")):
        require(bundle.is_dir() and not bundle.is_symlink(), "Invalid bundle")
        try:
            check_bundle(bundle, identifier, version, build, team, distribution)
        except Invalid as error:
            raise Invalid(f"{label}: {error}") from None


def inspect_artifact(mode, path, version, build, team):
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Missing or malformed APPLE_TEAM_ID")
    if mode == "archive":
        check_products(path / "Products/Applications", version, build, team, False)
        return
    require(mode == "ipa" and path.is_file() and path.suffix == ".ipa", "Expected an IPA")
    with zipfile.ZipFile(path) as ipa:
        for entry in ipa.infolist():
            name = Path(entry.filename)
            require(not name.is_absolute() and ".." not in name.parts and not stat.S_ISLNK(entry.external_attr >> 16),
                    "Unsafe IPA member")
    with tempfile.TemporaryDirectory(prefix="studio-signed-") as work:
        # Keep the executable permissions of the product that Xcode just exported.
        command("/usr/bin/ditto", "-x", "-k", path, work)
        check_products(Path(work) / "Payload", version, build, team, True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("archive", "ipa"))
    parser.add_argument("path", type=Path)
    parser.add_argument("--version", required=True)
    parser.add_argument("--build", required=True)
    args = parser.parse_args()
    try:
        inspect_artifact(args.mode, args.path.resolve(), args.version, args.build, os.getenv("APPLE_TEAM_ID", ""))
    except Invalid as error:
        print(f"Studio {args.mode} verification failed: {error}", file=sys.stderr)
        return 1
    except Exception as error:
        # Parsers may embed raw profile data in their exceptions.
        print(f"Studio {args.mode} verification failed ({type(error).__name__})", file=sys.stderr)
        return 1
    print(f"Studio and AUv3 passed {args.mode} checks.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
