import unittest

from check_apple_sdk import binary_versions


def command(platform="IOS", minimum="18.0", sdk="27.1"):
    return f"Load command 9\n      cmd LC_BUILD_VERSION\n platform {platform}\n    minos {minimum}\n      sdk {sdk}\n"


class SDKChecks(unittest.TestCase):
    def test_device_sdk_and_floor_must_both_match(self):
        self.assertEqual(binary_versions(command(), 27), {"platform": "IOS", "sdk": "27.1", "minos": "18.0"})
        for text in (command(sdk="26.2"), command(minimum="19.0"), command(platform="IOSSIMULATOR"), ""):
            with self.subTest(text=text), self.assertRaises(ValueError):
                binary_versions(text, 27)

    def test_reads_device_command_without_borrowing_fields_from_other_commands(self):
        self.assertEqual(binary_versions(command("WATCHOS", "10.0") + command(), 27)["sdk"], "27.1")
        with self.assertRaises(ValueError):
            binary_versions("cmd LC_BUILD_VERSION\n platform IOS\nLoad command 10\n minos 18.0\n sdk 27", 27)
