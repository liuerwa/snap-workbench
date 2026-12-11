#!/usr/bin/env python3
"""Sign the ZIP update and appcast; write an allowlisted manifest for the public relay."""
import argparse
import base64
from datetime import datetime, timezone
from email.utils import format_datetime
import hashlib
import json
from pathlib import Path
import plistlib
import re
import subprocess
import xml.etree.ElementTree as ET
import zipfile

NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", NS)
REPOSITORY = "liuerwa/snap-workbench-releases"

def stable_version(value):
    if not isinstance(value, str) or not re.fullmatch(r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)", value):
        raise ValueError("Expected a stable X.Y.Z version")
    return value

def archive_metadata(path):
    with zipfile.ZipFile(path) as archive:
        entry = "SnapWorkbench.app/Contents/Info.plist"
        if archive.namelist().count(entry) != 1:
            raise ValueError("Update must contain exactly one host Info.plist")
        info = plistlib.loads(archive.read(entry))
    if info.get("CFBundleIdentifier") != "dev.liuerwa.SnapWorkbench":
        raise ValueError("Unexpected update bundle identifier")
    stable_version(info["CFBundleShortVersionString"])
    if not re.fullmatch(r"[1-9]\d*", info["CFBundleVersion"]):
        raise ValueError("Build must be a positive integer")
    if len(base64.b64decode(info["SUPublicEDKey"], validate=True)) != 32:
        raise ValueError("Missing valid update public key")
    return info

def sign_release(directory, sign_tool, key_file, repository):
    directory = directory.resolve()
    if repository != REPOSITORY:
        raise ValueError("Unexpected release repository")
    zips = list(directory.glob("SnapWorkbench-*.zip"))
    if len(zips) != 1:
        raise ValueError("Expected exactly one update ZIP in the release directory")
    archive = zips[0]
    info = archive_metadata(archive)
    version, build = info["CFBundleShortVersionString"], int(info["CFBundleVersion"])
    if not re.fullmatch(rf"SnapWorkbench-{re.escape(version)}-(universal|arm64|x86_64)\.zip", archive.name):
        raise ValueError("ZIP filename does not match its bundle version")
    dmg = archive.with_suffix(".dmg")
    if not dmg.is_file():
        raise ValueError("Matching installer DMG is missing")
    output_names = ["appcast.xml", "release.json", "SHA256SUMS"]
    if any((directory / name).exists() for name in output_names):
        raise ValueError("Refusing to overwrite already signed release metadata")
    root = Path(__file__).resolve().parent.parent
    public_key = subprocess.check_output(["xcrun", "swift", str(root / "scripts/update-signing-key.swift"), "--public-key", str(key_file)], text=True).strip()
    if public_key != info["SUPublicEDKey"]:
        raise ValueError("Signing key does not match the public key embedded in the app")
    def sign(path):
        return subprocess.check_output([str(sign_tool), "--ed-key-file", str(key_file), "-p", str(path)], text=True).strip()
    signature = sign(archive)
    if len(base64.b64decode(signature, validate=True)) != 64:
        raise ValueError("Signer did not return an Ed25519 signature")
    subprocess.run([str(sign_tool), "--ed-key-file", str(key_file), "--verify", str(archive), signature], check=True)
    tag = "v" + version
    base = f"https://github.com/{repository}/releases/download/{tag}/"
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "SnapWorkbench Updates"
    ET.SubElement(channel, "link").text = f"https://github.com/{repository}/releases"
    ET.SubElement(channel, "description").text = "Signed updates for SnapWorkbench on macOS"
    ET.SubElement(channel, "language").text = "zh-CN"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = f"SnapWorkbench {version}"
    ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc))
    ET.SubElement(item, f"{{{NS}}}version").text = str(build)
    ET.SubElement(item, f"{{{NS}}}shortVersionString").text = version
    ET.SubElement(item, f"{{{NS}}}minimumSystemVersion").text = info["LSMinimumSystemVersion"]
    ET.SubElement(item, "description").text = f"SnapWorkbench {version}：详情请查看发布说明。"
    ET.SubElement(item, "link").text = f"https://github.com/{repository}/releases/tag/{tag}"
    ET.SubElement(item, "enclosure", {
        "url": base + archive.name, "length": str(archive.stat().st_size),
        "type": "application/octet-stream", f"{{{NS}}}edSignature": signature,
    })
    appcast = directory / "appcast.xml"
    ET.ElementTree(rss).write(appcast, encoding="utf-8", xml_declaration=True)
    # Sparkle 2.10 authenticates the feed as well as the archive when the embedded signature is present.
    sign(appcast)
    subprocess.run([str(sign_tool), "--ed-key-file", str(key_file), "--verify", str(appcast)], check=True)
    manifest = {"version": version, "build": build, "tag": tag, "repository": repository,
                "assets": [dmg.name, archive.name, "appcast.xml", "SHA256SUMS"]}
    (directory / "release.json").write_text(json.dumps(manifest, indent=2) + "\n")
    names = [dmg.name, archive.name, "appcast.xml", "release.json"]
    checksums = [f"{hashlib.sha256((directory / name).read_bytes()).hexdigest()}  {name}\n" for name in names]
    (directory / "SHA256SUMS").write_text("".join(checksums))
    print(f"Signed {tag}, build {build}: {archive.name}, {dmg.name}")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, required=True)
    parser.add_argument("--sign-tool", type=Path, required=True)
    parser.add_argument("--key-file", type=Path, required=True)
    parser.add_argument("--repository", required=True)
    args = parser.parse_args()
    sign_release(args.directory, args.sign_tool.resolve(), args.key_file.resolve(), args.repository)
