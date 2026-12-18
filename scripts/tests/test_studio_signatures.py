"""Portable signing policy tests. No certificates, Apple services or actual codesigning."""
import datetime
import io
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_studio_signatures as signing

TEAM = "ABCD123456"
PREFIX = "1234567890"
VERSION = "1.0"
BUILD = "10103"


def fixture(identifier):
    ent = "App/EchoelStudio.entitlements" if identifier == signing.APP else "Plugins/EchoelPlugins.entitlements"
    claims = plistlib.loads((signing.STUDIO / "Support" / ent).read_bytes())
    claims.update({signing.IDENTITY: PREFIX + "." + identifier, signing.TEAM: TEAM,
                   "get-task-allow": False, "beta-reports-active": True})
    profile = {"TeamIdentifier": [TEAM], "ApplicationIdentifierPrefix": [PREFIX],
               "ExpirationDate": datetime.datetime(2099, 1, 1),
               "Entitlements": dict(claims, **{signing.GROUPS: sorted(signing.EXPECTED[signing.APP])})}
    return claims, profile


class SigningTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.archive = self.root / "Studio.xcarchive"
        self.app = self.archive / "Products/Applications/Echoel.app"
        self.au = self.app / "PlugIns/EchoelPlugins.appex"
        self.au.mkdir(parents=True)
        for bundle, identifier in ((self.app, signing.APP), (self.au, signing.AU)):
            info = {}
            if bundle == self.au:
                info = plistlib.loads((signing.STUDIO / "Plugins/AUv3/Info.plist").read_bytes())
            info.update(CFBundleIdentifier=identifier, CFBundleShortVersionString=VERSION, CFBundleVersion=BUILD)
            (bundle / "Info.plist").write_bytes(plistlib.dumps(info))

    def test_release_and_profile_checks_accept_distinct_historic_prefix_and_superset_profile(self):
        for identifier in (signing.APP, signing.AU):
            claims, profile = fixture(identifier)
            signing.check_claims(claims, identifier)
            signing.check_distribution(claims, profile, identifier, TEAM)

    def test_shipping_product_identity_and_debug_guards(self):
        for identifier in (signing.APP, signing.AU):
            for source in ("signed", "profile"):
                for key, value in ((signing.IDENTITY, TEAM + "." + identifier),
                                   (signing.IDENTITY, PREFIX + ".*"), (signing.IDENTITY, PREFIX + ".wrong"),
                                   (signing.TEAM, "WRONG12345"), ("get-task-allow", True),
                                   ("get-task-allow", 0), ("com.apple.security.get-task-allow", True)):
                    with self.subTest(bundle=identifier, source=source, key=key, value=value):
                        claims, profile = fixture(identifier)
                        (claims if source == "signed" else profile["Entitlements"])[key] = value
                        with self.assertRaises(signing.Invalid):
                            signing.check_distribution(claims, profile, identifier, TEAM)

    def test_location_does_not_return_via_the_generated_plist(self):
        for bundle, identifier in ((self.app, signing.APP), (self.au, signing.AU)):
            path = bundle / "Info.plist"
            base = plistlib.loads(path.read_bytes())
            for key, value in (("NSLocationWhenInUseUsageDescription", "unused"),
                               ("NSLocationAlwaysAndWhenInUseUsageDescription", "unused"),
                               ("UIBackgroundModes", ["audio", "location"])):
                with self.subTest(identifier=identifier, key=key):
                    path.write_bytes(plistlib.dumps({**base, key: value}))
                    with self.assertRaisesRegex(signing.Invalid, "Unexpected location access"):
                        signing.check_bundle(bundle, identifier, VERSION, BUILD, TEAM, False)
            path.write_bytes(plistlib.dumps(base))

    def test_required_claims(self):
        for identifier in (signing.APP, signing.AU):
            for key, value in ((signing.GROUPS, []), (signing.GROUPS, ["other"]),
                               (signing.GROUPS, [signing.SHARED] * 2),
                               ("inter-app-audio", identifier == signing.AU),
                               ("com.apple.developer.healthkit", True)):
                claims, _ = fixture(identifier)
                claims[key] = value
                with self.subTest(identifier=identifier, key=key), self.assertRaises(signing.Invalid):
                    signing.check_claims(claims, identifier)

    def test_profile_requires_app_store_and_authorized_capabilities(self):
        for key, value in (("TeamIdentifier", ["OTHER12345"]), ("ProvisionsAllDevices", True),
                           ("ProvisionedDevices", ["example"]), ("ExpirationDate", datetime.datetime(2001, 1, 1)),
                           ("ApplicationIdentifierPrefix", []), ("ApplicationIdentifierPrefix", ["*"]),
                           ("inter-app-audio", False), ("beta-reports-active", False), (signing.GROUPS, [])):
            claims, profile = fixture(signing.APP)
            (profile["Entitlements"] if key in profile["Entitlements"] else profile)[key] = value
            with self.subTest(key=key), self.assertRaises(signing.Invalid):
                signing.check_distribution(claims, profile, signing.APP, TEAM)

    def run_artifact(self, distribution, authority=None):
        def fake(*args, **kwargs):
            out, err = b"", b""
            if args[0][0] == "/usr/bin/ditto":
                with zipfile.ZipFile(args[0][-2]) as z:
                    z.extractall(args[0][-1])
            else:
                argv = args[0]
                identifier = signing.AU if "EchoelPlugins.appex" in str(argv[-1]) else signing.APP
                claims, profile = fixture(identifier)
                if argv[0] == "/usr/bin/security":
                    out = plistlib.dumps(profile)
                elif "--entitlements" in argv:
                    if not distribution:
                        claims = {k: v for k, v in claims.items() if k in (signing.GROUPS, "inter-app-audio")}
                    out = plistlib.dumps(claims)
                elif "--display" in argv:
                    err = authority or (b"Authority=Apple Distribution: Example" if distribution else b"Signature=adhoc")
                else:
                    self.assertIn("--verify", argv)
                    self.assertIn("--strict", argv)
                    if distribution:
                        self.assertIn("anchor apple generic", argv[-2])
                        self.assertIn(identifier, argv[-2])
                        self.assertIn(TEAM, argv[-2])
            return subprocess.CompletedProcess(args, 0, out, err)
        with patch.object(signing.subprocess, "run", side_effect=fake):
            if distribution:
                path = self.root / "signed.ipa"
                with zipfile.ZipFile(path, "w") as z:
                    for p in self.app.rglob("Info.plist"):
                        z.write(p, "Payload/" + p.relative_to(self.app.parent).as_posix())
                signing.inspect_artifact("ipa", path, VERSION, BUILD, TEAM)
            else:
                signing.inspect_artifact("archive", self.archive, VERSION, BUILD, TEAM)

    def test_complete_archive_and_local_ipa(self):
        self.run_artifact(False)
        self.run_artifact(True)

    def test_development_or_temporary_certificate_cannot_ship(self):
        for fake in (b"Signature=adhoc", b"Authority=Apple Development: Example"):
            with self.assertRaises(signing.Invalid):
                self.run_artifact(True, fake)

    def test_missing_extension_or_multiple_apps(self):
        self.au.rename(self.au.with_suffix(".missing"))
        with self.assertRaises(signing.Invalid):
            self.run_artifact(False)
        self.au.with_suffix(".missing").rename(self.au)
        (self.app.parent / "other.app").mkdir()
        with self.assertRaises(signing.Invalid):
            self.run_artifact(False)

    def test_both_info_plists_and_audio_unit_inventory(self):
        for directory in (self.app, self.au):
            p = directory / "Info.plist"
            original = p.read_bytes()
            for field in ("CFBundleVersion", "CFBundleShortVersionString", "CFBundleIdentifier"):
                p.write_bytes(plistlib.dumps(dict(plistlib.loads(original), **{field: "wrong"})))
                with self.subTest(field=field), self.assertRaises(signing.Invalid):
                    self.run_artifact(False)
            p.write_bytes(original)
        info = plistlib.loads(original)
        info["NSExtension"]["NSExtensionAttributes"]["AudioComponents"].pop()
        p.write_bytes(plistlib.dumps(info))
        with self.assertRaises(signing.Invalid):
            self.run_artifact(True)

    def test_unsafe_ipa_rejected_before_unpacking(self):
        path = self.root / "invalid.ipa"
        with zipfile.ZipFile(path, "w") as z:
            z.writestr("../outside", b"")
        with patch.object(signing, "command") as command, self.assertRaises(signing.Invalid):
            signing.inspect_artifact("ipa", path, VERSION, BUILD, TEAM)
        command.assert_not_called()

    def test_cli_fails_closed_without_printing_diagnostics(self):
        bad = subprocess.CompletedProcess([], 1, b"", b"private details")
        args = ["checker", "archive", str(self.archive), "--version", VERSION, "--build", BUILD]
        with patch.object(sys, "argv", args), patch.dict(signing.os.environ, {"APPLE_TEAM_ID": TEAM}), \
             patch.object(signing.subprocess, "run", return_value=bad), patch.object(sys, "stderr", io.StringIO()) as err:
            self.assertEqual(signing.main(), 1)
            self.assertIn("codesign --verify failed", err.getvalue())
            self.assertNotIn("private", err.getvalue())
            self.assertNotIn(TEAM, err.getvalue())


if __name__ == "__main__":
    unittest.main()
