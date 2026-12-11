#!/usr/bin/env python3
"""Exercise the real release signer and rejection of corrupted archives without screen permissions."""
import argparse
import base64
import importlib.util
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("sign_release", ROOT / "scripts/sign-release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)
parser = argparse.ArgumentParser()
parser.add_argument("--sign-tool", type=Path, required=True)
args, remaining = parser.parse_known_args()
SIGNER = args.sign_tool.resolve()

class ReleaseSigningTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="snap-signing-test-")
        self.directory = Path(self.temp.name)
        self.key = self.directory / "test-signing.key"
        self.public = subprocess.check_output(["xcrun", "swift", str(ROOT / "scripts/update-signing-key.swift"), "--create-if-missing", str(self.key)], text=True).strip()
        self.dist = self.directory / "artifacts"
        self.dist.mkdir()
        self.archive = self.dist / "SnapWorkbench-1.2.3-universal.zip"
        self.info = {"CFBundleIdentifier": "dev.liuerwa.SnapWorkbench", "CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42", "SUPublicEDKey": self.public, "LSMinimumSystemVersion": "14.0"}
        self.write_archive()
        self.archive.with_suffix(".dmg").write_bytes(b"fixture only; no installer is executed")

    def tearDown(self):
        self.temp.cleanup()

    def write_archive(self):
        with zipfile.ZipFile(self.archive, "w") as archive:
            archive.writestr("SnapWorkbench.app/Contents/Info.plist", plistlib.dumps(self.info))
            archive.writestr("SnapWorkbench.app/Contents/MacOS/SnapWorkbench", b"signed ZIP fixture")

    def sign(self):
        release.sign_release(self.dist, SIGNER, self.key, release.REPOSITORY)

    def test_signed_feed_references_exact_build_archive_and_download_host(self):
        self.sign()
        item = ET.parse(self.dist / "appcast.xml").find("channel/item")
        self.assertEqual(item.findtext(f"{{{release.NS}}}version"), "42")
        enclosure = item.find("enclosure")
        self.assertEqual(enclosure.get("url"), "https://github.com/liuerwa/snap-workbench-releases/releases/download/v1.2.3/SnapWorkbench-1.2.3-universal.zip")
        self.assertEqual(int(enclosure.get("length")), self.archive.stat().st_size)
        self.assertEqual(len(base64.b64decode(enclosure.get(f"{{{release.NS}}}edSignature"))), 64)
        checksums = (self.dist / "SHA256SUMS").read_text().splitlines()
        self.assertEqual(len(checksums), 4)
        self.assertTrue(any(line.endswith("  release.json") for line in checksums))

    def test_modified_archive_is_rejected_by_the_real_signature_verifier(self):
        self.sign()
        item = ET.parse(self.dist / "appcast.xml").find("channel/item/enclosure")
        signature = item.get(f"{{{release.NS}}}edSignature")
        with self.archive.open("ab") as output:
            output.write(b"tampered")
        result = subprocess.run([str(SIGNER), "--ed-key-file", str(self.key), "--verify", str(self.archive), signature], capture_output=True)
        self.assertNotEqual(result.returncode, 0)

    def test_mismatched_embedded_public_key_cannot_be_released(self):
        self.info["SUPublicEDKey"] = base64.b64encode(bytes(32)).decode()
        self.write_archive()
        with self.assertRaisesRegex(ValueError, "does not match"):
            self.sign()
        self.assertFalse((self.dist / "appcast.xml").exists())

    def test_archive_version_cannot_disagree_with_release_filename(self):
        self.info["CFBundleShortVersionString"] = "1.2.4"
        self.write_archive()
        with self.assertRaisesRegex(ValueError, "filename"):
            self.sign()

    def test_published_metadata_is_not_overwritten(self):
        self.sign()
        original = (self.dist / "appcast.xml").read_bytes()
        with self.assertRaisesRegex(ValueError, "overwrite"):
            self.sign()
        self.assertEqual((self.dist / "appcast.xml").read_bytes(), original)

if __name__ == "__main__":
    unittest.main(argv=[sys.argv[0], *remaining])
