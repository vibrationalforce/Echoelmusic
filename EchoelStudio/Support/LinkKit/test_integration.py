"""Offline LinkKit contract tests. No network or provisioning access."""
import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import prepare

here = Path(__file__).resolve().parent
support = here.parent
spec = importlib.util.spec_from_file_location("product", here / "check-product.py")
product = importlib.util.module_from_spec(spec)
spec.loader.exec_module(product)


class Integration(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)

    def test_bad_archive_rejected_before_unpack(self):
        archive = self.root / "wrong.zip"
        archive.write_bytes(b"not an SDK")
        with self.assertRaisesRegex(ValueError, "SHA-256"):
            prepare.stage(archive, self.root)
        self.assertFalse((self.root / "LinkKit").exists())

    def stage(self, variants):
        archive = self.root / "fixture.zip"
        xc = "./dist/LinkKit/LinkKit.xcframework/"
        libs = []
        with zipfile.ZipFile(archive, "w") as z:
            for name in variants:
                libs.append(dict(LibraryIdentifier=name, LibraryPath="libLinkKit.a",
                                 SupportedArchitectures=["arm64"], SupportedPlatform="ios",
                                 SupportedPlatformVariant="" if name == "device" else name,
                                 HeadersPath="Headers"))
                z.writestr(xc + name + "/libLinkKit.a", b"fixture")
                for header in ("ABLLink.h", "ABLLinkSettingsViewController.h"):
                    z.writestr(xc + name + "/Headers/" + header, b"fixture")
            z.writestr(xc + "Info.plist", plistlib.dumps(dict(AvailableLibraries=libs)))
            z.writestr("./dist/LinkKit/LinkKitResources.bundle/de.lproj/Localizable.strings", b"fixture")
            z.writestr("LinkKit/examples/example", b"ignored")
        with patch.object(prepare, "verify") as verify:
            result = prepare.stage(archive, self.root)
            verify.assert_called_once_with(archive)
        return result

    def test_arm64_slices_and_headers(self):
        folder = self.stage(["device", "simulator"])
        self.assertTrue((folder / "Headers/ABLLink.h").is_file())
        self.assertFalse((folder / "examples").exists())

    def test_missing_simulator_rejected(self):
        with self.assertRaisesRegex(ValueError, "simulator"):
            self.stage(["device"])

    def test_multicast_only_on_ios_app(self):
        key = "com.apple.developer.networking.multicast"
        app = plistlib.loads((support / "App/EchoelStudio.entitlements").read_bytes())
        plugin = plistlib.loads((support / "Plugins/EchoelPlugins.entitlements").read_bytes())
        self.assertIs(app[key], True)
        self.assertNotIn(key, plugin)
        self.assertTrue(app["inter-app-audio"])
        self.assertEqual(len(app["com.apple.security.application-groups"]), 2)

    def test_no_audio_or_plugin_dependencies(self):
        info = plistlib.loads((support / "Info.plist").read_bytes())
        self.assertTrue(info["ABLLinkStartStopSyncSupported"])
        self.assertFalse(info.get("ABLLinkAudioSupported"))
        project = (support.parent / "project.yml").read_text()
        app, plugin = project.split("\n  EchoelPlugins:\n", 1)
        for word in ("ECHOEL_LINKKIT", "LinkKit.xcframework", "LinkKitResources.bundle",
                     "EchoelLinkKit.h", "Ableton Link"):
            self.assertIn(word, app)
            self.assertNotIn(word, plugin)

    def test_binary_isolation_and_signed_profile_required(self):
        app = self.root / "Echoel.app"
        ext = app / "PlugIns/EchoelPlugins.appex"
        ext.mkdir(parents=True)
        (app / "LinkKitResources.bundle").mkdir()
        for item in (app, ext):
            data = dict(CFBundleIdentifier="com.echoelmusic.app" + ("" if item == app else ".auv3"),
                        CFBundleExecutable="binary")
            if item == app:
                data.update(ABLLinkStartStopSyncSupported=True, NSLocalNetworkUsageDescription="Ableton Link")
            (item / "binary").write_bytes(b"ABLLinkSettingsViewController" if item == app else b"fixture")
            (item / "Info.plist").write_bytes(plistlib.dumps(data))
        product.check(app, False)
        (app / "binary").rename(app / "binary.debug.dylib")
        (app / "binary").write_bytes(b"launch stub")
        product.check(app, False)
        ident = {"application-identifier": "TEST.com.echoelmusic.app"}
        signed = dict(ident, **{"com.apple.developer.networking.multicast": True})
        with patch.object(product.subprocess, "check_output",
                          side_effect=[plistlib.dumps(signed), plistlib.dumps(dict(Entitlements=ident))]):
            with self.assertRaisesRegex(ValueError, "multicast grant mismatch"):
                product.check(app, True)
        (ext / "binary").write_bytes(b"ABLLinkSettingsViewController")
        with self.assertRaisesRegex(ValueError, "Static SDK isolation"):
            product.check(app, False)


if __name__ == "__main__":
    unittest.main()
