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


def verify_booted_vision(project, uid, schemes, identifier):
    """Confirm a previously eligible simulator without asking Xcode for every device again."""
    print(f"Checking pinned visionOS destination {uid} after discovery timed out", file=sys.stderr)
    # A lookup is not a build. Discard both halves of any timed-out pair.
    for target in schemes:
        settings = run("xcodebuild", "-project", project, "-scheme", target,
                       "-destination", "id=" + uid, "-showBuildSettings", timeout=90)
        values = {}
        for line in settings.splitlines():
            key, sep, value = line.strip().partition(" = ")
            if sep and key in ("PLATFORM_NAME", "TARGET_DEVICE_IDENTIFIER"):
                values.setdefault(key, set()).add(value.strip().upper())
        if (values.get("PLATFORM_NAME") != {"XRSIMULATOR"}
                or values.get("TARGET_DEVICE_IDENTIFIER") != {uid}):
            raise RuntimeError(f"No unambiguous visionOS simulator {uid} for {target}")
    current = json.loads(run("xcrun", "simctl", "list", "devices", "available", "-j"))
    matches = [d for d in current["devices"].get(identifier, [])
               if d.get("udid", "").upper() == uid and d.get("isAvailable")
               and d.get("state") == "Booted"]
    if len(matches) != 1:
        raise RuntimeError(f"Lost booted simulator {uid} on {identifier}")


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

    def ids(target, timeout=90):
        listing = run("xcodebuild", "-project", project, "-scheme", target,
                      "-showdestinations", timeout=timeout)
        return eligible(listing, platform)

    # On a cold visionOS simulator even the first listing *after* bootstatus
    # can time out. Allow one fresh pair per invocation. Never reuse half a
    # pair, ignore a scheme error or retry an actual build or test.
    retried = False

    def destinations():
        nonlocal retried
        try:
            return ids(scheme) & ids(tests)
        except subprocess.TimeoutExpired as exc:
            if retried:
                raise
            retried = True
            print(f"Retrying both simulator listings once: {exc}", file=sys.stderr)
            time.sleep(3)
            return ids(scheme, 180) & ids(tests, 180)

    def ready(uid, *, previously_common=False):
        try:
            run("xcrun", "simctl", "bootstatus", uid, "-b", timeout=180)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as exc:
            print(f"Boot failed for {uid}: {exc}", file=sys.stderr)
            return False
        for n in range(ATTEMPTS):
            if n:
                time.sleep(3)
            try:
                common = destinations()
            except subprocess.TimeoutExpired:
                # The two lists succeeded before boot, but on a cold Vision
                # runner the post-boot enumeration can hang twice. Only try a
                # targeted check on the original device. Never accept a missing
                # row, a failed scheme, a newly created device or a stale pair.
                if (platform != "visionOS" or not previously_common or n != 0
                        or retried_before_boot):
                    raise
                verify_booted_vision(project, uid, (scheme, tests), identifier)
                return True
            if uid in common:
                return True
        print(f"{uid} missing from common {scheme} and {tests} destinations", file=sys.stderr)
        return False

    retried_before_boot = False
    if devices:
        common = destinations()
        retried_before_boot = retried
        match = next((d["udid"].upper() for d in devices if d["udid"].upper() in common), None)
        if match and ready(match, previously_common=True):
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


def launch(platform, device, bundle):
    """Retry only a pre-launch FrontBoard registration denial on visionOS."""
    command = ["xcrun", "simctl", "launch", device, bundle]
    denial = f'NotFound ("Application "{bundle}" is unknown to FrontBoard")'
    for attempt in range(2):
        result = subprocess.run(command, capture_output=True, text=True, timeout=90)
        if result.stderr:
            print(result.stderr, file=sys.stderr, end="")
        if result.returncode == 0:
            match = re.fullmatch(re.escape(bundle) + r":\s*([1-9][0-9]*)", result.stdout.strip())
            if not match:
                raise RuntimeError(f"No valid launch PID for {bundle}")
            return match.group(1)
        if (attempt or platform != "visionOS" or result.returncode != 1 or result.stdout.strip()
                or "domain=FBSOpenApplicationServiceErrorDomain, code=1)" not in result.stderr
                or denial not in result.stderr):
            result.check_returncode()
        # Verify the original installation before waiting for FrontBoard. Never reinstall.
        path = run("xcrun", "simctl", "get_app_container", device, bundle, "app", timeout=30)
        if not path.endswith(".app"):
            raise RuntimeError(f"Missing installed app for {bundle}")
        print(f"Waiting for FrontBoard registration of {bundle} on {device}", file=sys.stderr)
        time.sleep(5)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--launch"]:
        print(launch(*sys.argv[2:]))
    else:
        device, created = choose(*sys.argv[1:])
        print(device, "created" if created else "existing")
