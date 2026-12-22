"""Find one 26.2 simulator that both native role schemes can actually use."""
import json
import re
import subprocess
import sys
import time

ROLES = {"visionOS": ("xrOS", "Apple Vision Pro"), "tvOS": ("tvOS", "Apple TV")}
UDID = re.compile(r"[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}")
ATTEMPTS = 3


def run(*args, timeout=90):
    # Some Xcode versions emit the destination table on stderr. Keep simctl's
    # machine-readable stdout clean, including the UUID returned by create.
    stderr = subprocess.STDOUT if args[0] == "xcodebuild" else None
    try:
        return subprocess.check_output(args, text=True, stderr=stderr, timeout=timeout).strip()
    except subprocess.CalledProcessError as exc:
        if exc.output:
            print(exc.output, file=sys.stderr)
        raise


def eligible(output, platform):
    """Only real UUIDs under Xcode's available destinations, never ineligible rows."""
    available = False
    result = set()
    for line in output.splitlines():
        if "destinations for " in line.lower():
            available = line.strip().lower().startswith("available destinations for ")
            continue
        if not available or "error:" in line:
            continue
        fields = {}
        for item in line.strip(" \t{}").split(","):
            key, _, value = item.partition(":")
            fields[key.strip()] = value.strip()
        uid = fields.get("id", "")
        if fields.get("platform") == platform + " Simulator" and UDID.fullmatch(uid):
            result.add(uid.upper())
    return result


def choose(project, platform, scheme, tests):
    runtime, prefix = ROLES[platform]
    identifier = "com.apple.CoreSimulator.SimRuntime." + runtime + "-26-2"
    inventory = json.loads(run("xcrun", "simctl", "list", "-j"))
    installed = next((r for r in inventory["runtimes"]
                      if r["identifier"] == identifier and r.get("isAvailable")), None)
    if installed is None:
        raise RuntimeError("Missing simulator runtime " + identifier)
    devices = [d for d in inventory["devices"].get(identifier, [])
               if d.get("isAvailable") and d["name"].startswith(prefix)
               and UDID.fullmatch(d.get("udid", ""))]

    # A cold CoreSimulator can stall Xcode's first query after boot. Allow
    # one fresh pair of listings per selection, never a build or test retry.
    retry_available = True

    def destinations():
        nonlocal retry_available

        def ids(target):
            listing = run("xcodebuild", "-project", project, "-scheme", target, "-showdestinations")
            return eligible(listing, platform)

        try:
            return ids(scheme) & ids(tests)
        except subprocess.TimeoutExpired as exc:
            if not retry_available:
                raise
            retry_available = False
            print(f"{platform} destination query stalled: {exc}. "
                  f"Refreshing both {scheme} and {tests} once.", file=sys.stderr)
            time.sleep(3)
        # A partial or stale listing cannot prove the device is still shared.
        return ids(scheme) & ids(tests)

    def ready(uid):
        try:
            run("xcrun", "simctl", "bootstatus", uid, "-b", timeout=180)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
            print(f"Boot failed for {uid}: {exc}", file=sys.stderr)
            return False
        for n in range(ATTEMPTS):
            if n:
                time.sleep(3)
            if uid in destinations():
                return True
        print(f"{uid} missing from common {scheme} and {tests} destinations", file=sys.stderr)
        return False

    if devices:
        common = destinations()
        match = next((d["udid"].upper() for d in devices if d["udid"].upper() in common), None)
        if match and ready(match):
            return match, False

    # A missing destination or failed boot gets exactly one bounded recovery. Never
    # substitute another runtime or retry a compilation or test assertion here.
    device_type = next((d["deviceTypeIdentifier"] for d in devices if d.get("deviceTypeIdentifier")), None)
    if device_type is None:
        device_type = next((d["identifier"] for d in installed.get("supportedDeviceTypes", [])
                            if d.get("name", "").startswith(prefix)), None)
    if not device_type:
        raise RuntimeError(f"No {prefix} device type for {identifier}")
    uid = run("xcrun", "simctl", "create", "Echoel " + scheme, device_type, identifier).upper()
    if not UDID.fullmatch(uid) or uid in {d["udid"].upper() for d in devices}:
        raise RuntimeError("Expected a new simulator UUID from simctl create")
    transferred = False
    try:
        if not ready(uid):
            raise RuntimeError(f"No ready {platform} 26.2 destination for {scheme} and {tests}")
        transferred = True
        return uid, True
    finally:
        if not transferred:
            run("xcrun", "simctl", "delete", uid)


if __name__ == "__main__":
    device, created = choose(*sys.argv[1:])
    print(device, "created" if created else "existing")
