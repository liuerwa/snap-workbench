#!/usr/bin/env python3
"""Work around stale private SwiftPM interfaces left by an in-place CLT upgrade.
Only copies toolchain files into this project's ignored cache; never edits the SDK.
"""
from pathlib import Path
import shutil
import subprocess

root = Path(__file__).resolve().parent.parent
compiler = Path(subprocess.check_output(["xcrun", "--find", "swiftc"], text=True).strip())
libs = compiler.parent.parent / "lib/swift/pm"
module = libs / "ManifestAPI/PackageDescription.swiftmodule"
def version(path):
    return next((s for s in path.read_text().splitlines() if s.startswith("// swift-compiler-version:")), "")
stale = any(p.with_name(p.name.replace(".swiftinterface", ".private.swiftinterface")).exists()
    and version(p) != version(p.with_name(p.name.replace(".swiftinterface", ".private.swiftinterface")))
    for p in module.glob("*.swiftinterface") if ".private." not in p.name)
if stale:
    target = root / ".build-cache/SwiftPMLibs"
    shutil.copytree(libs, target, dirs_exist_ok=True)
    for p in target.rglob("*.swiftinterface"):
        if ".private." not in p.name:
            private = p.with_name(p.name.replace(".swiftinterface", ".private.swiftinterface"))
            if private.exists() and version(p) != version(private):
                shutil.copy2(p, private)
    print(target)
