#!/bin/zsh
# Prepare a stable version and atomically push its source commit and tag.
set -euo pipefail
cd "${0:A:h:h}"
if [[ "${1:-}" == '--help' || $# != 1 ]]; then
    print 'Usage: ./scripts/release.sh X.Y.Z'
    print 'Requires a clean main branch; bumps build, tests, commits, and pushes main + version tag.'
    exit 0
fi
new_version="$1"
[[ -z "$(git status --porcelain)" ]] || { print -u2 'Commit your code changes before publishing a version.'; exit 1; }
[[ "$(git branch --show-current)" == main ]] || { print -u2 'Releases must be prepared on main.'; exit 1; }
remote="$(git remote get-url origin)"
[[ "$remote" == 'https://github.com/liuerwa/snap-workbench.git' || "$remote" == 'git@github.com:liuerwa/snap-workbench.git' ]] || { print -u2 'Unexpected source repository origin'; exit 1; }
python3 - "$new_version" <<'PYTHON'
import json, re, sys
from pathlib import Path
version = sys.argv[1]
if not re.fullmatch(r"(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)", version):
    raise SystemExit("Use a stable X.Y.Z version")
current = json.loads(Path("Resources/Release.json").read_text())
if tuple(map(int, version.split("."))) <= tuple(map(int, current["version"].split("."))):
    raise SystemExit("New version must be greater than the current version")
PYTHON
git fetch origin main --tags
git merge-base --is-ancestor origin/main HEAD || { print -u2 'Merge the latest origin/main before publishing.'; exit 1; }
if git rev-parse --verify --quiet "refs/tags/v$new_version" > /dev/null; then
    print -u2 'This version tag already exists; published versions are immutable.'; exit 1
fi
python3 - "$new_version" <<'PYTHON'
import json, plistlib, sys
from pathlib import Path
path = Path("Resources/Release.json")
data = json.loads(path.read_text())
data["version"] = sys.argv[1]
data["build"] += 1
path.write_text(json.dumps(data, indent=2) + "\n")
plist = Path("Resources/Info.plist")
info = plistlib.loads(plist.read_bytes())
info["CFBundleShortVersionString"] = data["version"]
info["CFBundleVersion"] = str(data["build"])
plist.write_bytes(plistlib.dumps(info, sort_keys=False))
PYTHON
python3 scripts/test-publication.py
./scripts/swift.sh test
./scripts/prepare-sparkle-tools.sh
python3 scripts/test-release.py --sign-tool "$PWD/.build-cache/SparkleTools/bin/sign_update"
git add Resources/Release.json Resources/Info.plist
git commit -m "release: $new_version"
git tag -a "v$new_version" -m "SnapWorkbench $new_version"
git push --atomic origin main "v$new_version"
print "Release workflow started for v$new_version."
print 'Downloads: https://github.com/liuerwa/snap-workbench-releases/releases/latest'
