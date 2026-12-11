#!/usr/bin/env python3
"""Remove local build paths; shipped code loads Sparkle only from its embedded framework."""
import re
import subprocess
import sys

binary = sys.argv[1]
load_commands = subprocess.check_output(["otool", "-l", binary], text=True)
paths = set()
in_rpath = False
for line in load_commands.splitlines():
    if line.strip().startswith("cmd "):
        in_rpath = line.strip() == "cmd LC_RPATH"
    elif in_rpath:
        match = re.fullmatch(r"\s*path (.*?) \(offset \d+\)", line)
        if match:
            path = match.group(1)
            if path.startswith("/") and not path.startswith(("/usr/lib/", "/System/Library/")):
                paths.add(path)
for path in sorted(paths):
    subprocess.run(["install_name_tool", "-delete_rpath", path, binary], check=True)
