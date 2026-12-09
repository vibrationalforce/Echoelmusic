"""Select an installed Apple 26.2 simulator device. Create two dedicated devices when pairing."""
import json
import subprocess
import sys


def simctl(*arguments):
    return subprocess.check_output(["xcrun", "simctl", *arguments], text=True).strip()


platform, prefix = sys.argv[1:3]
runtime = next(item for item in json.loads(simctl("list", "runtimes", "-j"))["runtimes"]
               if item["isAvailable"] and item["identifier"].endswith("." + platform + "-26-2"))
devices = json.loads(simctl("list", "devices", "available", "-j"))["devices"][runtime["identifier"]]
device = next(item for item in devices if item["isAvailable"] and item["name"].startswith(prefix))
if "--create" in sys.argv:
    print(simctl("create", "Echoel " + device["name"], device["deviceTypeIdentifier"], runtime["identifier"]))
else:
    print(device["udid"])
