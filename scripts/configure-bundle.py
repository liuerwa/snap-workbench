#!/usr/bin/env python3
"""Configure all bundles from one checked-in release version and a public update key."""
import base64
import json
import plistlib
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

def release_config():
    config = json.loads((ROOT / "Resources/Release.json").read_text())
    if not re.fullmatch(r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)", config["version"]):
        raise ValueError("Release version must be a stable X.Y.Z version")
    if type(config["build"]) is not int or config["build"] < 1:
        raise ValueError("Release build must be a positive integer")
    if config["repository"] != "liuerwa/snap-workbench-releases":
        raise ValueError("Unexpected public download repository")
    return config

def configure(path):
    config = release_config()
    key = (ROOT / "Resources/SparklePublicKey.txt").read_text().strip()
    if len(base64.b64decode(key, validate=True)) != 32:
        raise ValueError("Invalid Sparkle public key")
    with path.open("rb") as handle:
        info = plistlib.load(handle)
    info.update({
        "CFBundleShortVersionString": config["version"], "CFBundleVersion": str(config["build"]),
        "SUFeedURL": f'https://github.com/{config["repository"]}/releases/latest/download/appcast.xml',
        "SUPublicEDKey": key, "SUEnableAutomaticChecks": True,
        "SUAutomaticallyUpdate": False, "SUScheduledCheckInterval": 86400,
        "SUSendProfileInfo": False,
    })
    with path.open("wb") as handle:
        plistlib.dump(info, handle, sort_keys=False)

if __name__ == "__main__":
    configure(Path(sys.argv[1]))
