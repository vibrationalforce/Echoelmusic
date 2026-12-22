"""Offline regression fixtures for the native role runner. No simulator is started."""
import json
import subprocess
import unittest
from unittest.mock import patch

import role_destination as role


A = "00000000-0000-4000-8000-000000000001"
B = "00000000-0000-4000-8000-000000000002"
C = "00000000-0000-4000-8000-000000000003"
XR = "com.apple.CoreSimulator.SimRuntime.xrOS-26-2"
TV = "com.apple.CoreSimulator.SimRuntime.tvOS-26-2"
TYPE = "com.apple.CoreSimulator.SimDeviceType.Apple-Vision-Pro"


def inventory(ids=(A, B), runtime=XR, model="Apple Vision Pro"):
    model_type = TYPE if runtime == XR else "com.apple.CoreSimulator.SimDeviceType.Apple-TV-4K"
    kind = {"identifier": model_type, "name": model}
    return {
        "runtimes": [{"identifier": runtime, "isAvailable": True, "supportedDeviceTypes": [kind]}],
        "devices": {runtime: [
            {"name": model, "udid": value, "isAvailable": True, "deviceTypeIdentifier": model_type}
            for value in ids
        ]},
    }


def destinations(*ids, platform="visionOS"):
    return 'Available destinations for the "Role" scheme:\n' + "\n".join(
        "{ platform:" + platform + " Simulator, arch:arm64, id:" + uid + ", OS:26.2, name:Role }"
        for uid in ids
    )


class NativeRoleSelectionTests(unittest.TestCase):
    def setUp(self):
        self.events = []
        self.listing = inventory()
        self.visible = [destinations(A, B), destinations(B)]
        self.fail_boot = set()

    def command(self, *args, **kwargs):
        self.events.append(args)
        if args[:3] == ("xcrun", "simctl", "list"):
            return json.dumps(self.listing)
        if args[:3] == ("xcrun", "simctl", "create"):
            return C
        if args[:3] == ("xcrun", "simctl", "bootstatus") and args[3] in self.fail_boot:
            raise subprocess.CalledProcessError(1, args)
        if args[:3] in (("xcrun", "simctl", "bootstatus"), ("xcrun", "simctl", "delete")):
            return ""
        if args[0] == "xcodebuild" and "-showdestinations" in args:
            result = self.visible.pop(0)
            if result is None:
                raise subprocess.TimeoutExpired(args, 90)
            return result
        self.fail(args)

    def choose(self, platform="visionOS"):
        with patch.object(role, "run", self.command), patch.object(role.time, "sleep"):
            return role.choose("Native.xcodeproj", platform, "Role", "RoleTests")

    def test_denies_placeholders_other_platforms_and_ineligible_ids(self):
        value = destinations(A) + """
        { platform:visionOS Simulator, id:dvtdevice-DVTiOSDeviceSimulatorPlaceholder, name:Any }
        { platform:tvOS Simulator, id:00000000-0000-4000-8000-000000000002, OS:26.2 }
        Ineligible destinations for the "Role" scheme:
        { platform:visionOS Simulator, id:00000000-0000-4000-8000-000000000003, error:unsupported }
        """
        self.assertEqual(role.eligible(value, "visionOS"), {A})

    def test_common_destination_and_boot_before_rechecking(self):
        self.visible += [destinations(B), destinations(B)]
        self.assertEqual(self.choose(), (B, False))
        self.assertEqual(self.events[3], ("xcrun", "simctl", "bootstatus", B, "-b"))
        self.assertEqual(len(self.visible), 0)

    def test_vision_post_boot_timeout_rechecks_both_schemes_without_reboot(self):
        # #765, job 157166359969: the first listing after boot timed out.
        self.visible += [None, destinations(B), destinations(B)]
        self.assertEqual(self.choose(), (B, False))
        self.assertEqual(sum("bootstatus" in e for e in self.events), 1)
        self.assertFalse(any("create" in e for e in self.events))
        self.assertEqual([e[4] for e in self.events if e[0] == "xcodebuild"],
                         ["Role", "RoleTests", "Role", "Role", "RoleTests"])

    def test_timed_out_second_scheme_discards_the_first_listing(self):
        self.visible = [destinations(A), None, destinations(B), destinations(B),
                        destinations(B), destinations(B)]
        self.assertEqual(self.choose(), (B, False))
        self.assertEqual(len(self.visible), 0)

    def test_timeout_budget_is_shared_across_boot_and_discovery(self):
        self.visible = [None] + self.visible + [None]
        with self.assertRaises(subprocess.TimeoutExpired):
            self.choose()
        self.assertEqual(sum("bootstatus" in e for e in self.events), 1)
        self.assertFalse(any("create" in e or "delete" in e for e in self.events))

    def test_repeated_timeout_removes_only_the_new_simulator(self):
        self.listing = inventory(())
        self.visible = [None, None]
        with self.assertRaises(subprocess.TimeoutExpired):
            self.choose()
        self.assertEqual([e[3] for e in self.events if "delete" in e], [C])
        self.assertEqual(len(self.visible), 0)

    def test_empty_runtime_device_list_creates_one_scoped_simulator(self):
        self.listing = inventory(())
        self.visible = [destinations(C), destinations(C)]
        self.assertEqual(self.choose(), (C, True))
        self.assertEqual(self.events[1][-2:], (TYPE, XR))

    def test_lost_device_uses_fresh_id_once(self):
        self.visible += [destinations(), destinations()] * role.ATTEMPTS
        self.visible += [destinations(C), destinations(C)]
        self.assertEqual(self.choose(), (C, True))
        self.assertEqual(sum("create" in e for e in self.events), 1)
        self.assertFalse(any("delete" in e for e in self.events))

    def test_boot_failure_keeps_original_and_deletes_only_failed_owned_id(self):
        self.fail_boot = {B, C}
        with self.assertRaises(RuntimeError):
            self.choose()
        self.assertEqual([e[3] for e in self.events if "delete" in e], [C])

    def test_missing_xcode_destinations_fail_closed(self):
        self.visible = [destinations()] * (2 + 2 * role.ATTEMPTS)
        with self.assertRaises(RuntimeError):
            self.choose()
        self.assertEqual(sum("create" in e for e in self.events), 1)
        self.assertEqual([e[3] for e in self.events if "delete" in e], [C])

    def test_tvos_keeps_the_pinned_runtime(self):
        self.listing = inventory((A,), TV, "Apple TV 4K")
        self.visible = [destinations(A, platform="tvOS")] * 4
        self.assertEqual(self.choose("tvOS"), (A, False))

    def test_no_runtime_substitution(self):
        for other in (TV, XR.replace("-26-2", "-26-3")):
            self.listing = inventory(runtime=other)
            with self.assertRaises(RuntimeError):
                self.choose()
        self.assertFalse(any("create" in e for e in self.events))

    def test_scheme_error_is_not_treated_as_an_invisible_device(self):
        with patch.object(role, "run", side_effect=[json.dumps(self.listing),
                                                   subprocess.CalledProcessError(65, "xcodebuild")]):
            with self.assertRaises(subprocess.CalledProcessError):
                role.choose("Native.xcodeproj", "visionOS", "Role", "RoleTests")


if __name__ == "__main__":
    unittest.main()
