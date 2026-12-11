#!/bin/bash
# Stage only public distribution files in a temporary public-repository branch.
set -euo pipefail
set +x

usage() {
    printf '%s\n' 'Usage: relay-release.sh --directory DIR --repository liuerwa/snap-workbench-releases [--identity KEYFILE | --validate-only]'
}
fail() { printf 'relay-release: %s\n' "$*" >&2; exit 1; }
directory= repository= identity= validate_only=false
while [[ $# -gt 0 ]]; do
    case "$1" in
        --directory|--repository|--identity)
            [[ $# -ge 2 && -n "$2" ]] || fail "Missing option value"
            case "$1" in
                --directory) directory="$2" ;;
                --repository) repository="$2" ;;
                --identity) identity="$2" ;;
            esac
            shift 2 ;;
        --validate-only) validate_only=true; shift ;;
        --help|-h) usage; exit 0 ;;
        *) usage >&2; fail "Unknown option" ;;
    esac
done
[[ -n "$directory" ]] || fail "--directory is required"
[[ "$repository" == liuerwa/snap-workbench-releases ]] || fail "Only the configured public repository is allowed"
# Keep validation usable offline, before reading credentials or running git.
validate_artifacts() {
python3 - "$@" <<'PYTHON'
import hashlib
import json
import re
from pathlib import Path


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, "Duplicate JSON key")
        result[key] = value
    return result


def validate(directory, repository):
    require(directory.is_dir() and not directory.is_symlink(), "Invalid artifact directory")
    manifest = directory / "release.json"
    require(manifest.is_file() and not manifest.is_symlink(), "Missing regular release.json")
    require(manifest.stat().st_size < 65536, "Manifest is too large")
    data = json.loads(manifest.read_text(encoding="utf-8"), object_pairs_hook=unique_object)
    require(isinstance(data, dict), "Manifest must be an object")
    require(set(data) == {"version", "build", "tag", "repository", "assets"}, "Invalid manifest fields")
    version = data["version"]
    require(isinstance(version, str) and re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)", version), "Invalid version")
    require(type(data["build"]) is int and data["build"] > 0, "Build must be a positive integer")
    require(data["tag"] == "v" + version, "Tag/version mismatch")
    require(data["repository"] == repository, "Unexpected release repository")
    assets = [f"SnapWorkbench-{version}-universal.dmg", f"SnapWorkbench-{version}-universal.zip", "appcast.xml", "SHA256SUMS"]
    require(isinstance(data["assets"], list) and all(isinstance(name, str) for name in data["assets"]), "Invalid assets array")
    require(len(data["assets"]) == len(assets) and set(data["assets"]) == set(assets), "Assets do not match the explicit allowlist")
    uploads = assets + ["release.json"]
    require({path.name for path in directory.iterdir()} == set(uploads), "Artifact directory must contain only the five allowed files")
    for name in uploads:
        path = directory / name
        require(path.is_file() and not path.is_symlink(), "Artifacts must be regular files")
        require(0 < path.stat().st_size < 100 * 1024 * 1024, "Each inbox artifact must be nonempty and smaller than 100 MiB")
    checksums = {}
    for line in (directory / "SHA256SUMS").read_text(encoding="utf-8").splitlines():
        match = re.fullmatch(r"([0-9a-fA-F]{64}) [ *]([^\r\n]+)", line)
        require(match is not None, "Invalid SHA256SUMS line")
        digest, name = match.groups()
        require(name not in checksums, "Duplicate checksum entry")
        checksums[name] = digest.lower()
    require(set(checksums) == set(uploads) - {"SHA256SUMS"}, "Checksums must cover DMG, ZIP, appcast.xml, and release.json exactly")
    for name, expected in checksums.items():
        digest = hashlib.sha256()
        with (directory / name).open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                digest.update(chunk)
        require(digest.hexdigest() == expected, "Checksum mismatch: " + name)
    return data, uploads

import shutil
import subprocess
import sys

source, repository = Path(sys.argv[1]), sys.argv[2]
if len(sys.argv) == 3:
    data, _ = validate(source, repository)
    print(data["tag"])
    raise SystemExit(0)
checkout = Path(sys.argv[3])
data, uploads = validate(source, repository)
for name in uploads:
    shutil.copyfile(source / name, checkout / ".release" / name)
validate(checkout / ".release", repository)
expected = {"README.md", ".github/workflows/publish.yml"} | {".release/" + name for name in uploads}
subprocess.run(["git", "-C", str(checkout), "add", "--", *sorted(expected)], check=True)
tracked = subprocess.check_output(["git", "-C", str(checkout), "ls-files", "-z"]).decode().split("\0")
require(set(tracked) - {""} == expected, "Unexpected file in public inbox tree")
PYTHON
}
tag="$(validate_artifacts "$directory" "$repository")"
if [[ "$validate_only" == true ]]; then
    printf 'Validated %s (five public artifacts)\n' "$tag"
    exit 0
fi
[[ -n "$identity" && -f "$identity" && ! -L "$identity" ]] || fail "--identity must name a regular SSH private key file"
directory="$(cd "$directory" && pwd -P)"
identity="$(cd "$(dirname "$identity")" && pwd -P)/$(basename "$identity")"
run_id="${GITHUB_RUN_ID:-$(date -u +%Y%m%d%H%M%S)}"
attempt="${GITHUB_RUN_ATTEMPT:-$$}"
[[ "$run_id" =~ ^[0-9]+$ && "$attempt" =~ ^[0-9]+$ ]] || fail "Invalid run identity"
branch="release-inbox/${tag}-${run_id}-${attempt}"
umask 077
temp_dir="$(mktemp -d "${TMPDIR:-/tmp}/snap-release-relay.XXXXXX")"
trap 'rm -rf -- "$temp_dir"' EXIT

# Official GitHub Ed25519 key; never learn a host key with ssh-keyscan.
# https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints
# SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU
printf '%s\n' 'github.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl' > "$temp_dir/known_hosts"
cat > "$temp_dir/ssh" <<'SSH'
#!/bin/sh
exec /usr/bin/ssh -F /dev/null -i "$RELAY_SSH_IDENTITY" \
    -o BatchMode=yes -o IdentitiesOnly=yes -o IdentityAgent=none \
    -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no \
    -o StrictHostKeyChecking=yes -o HostKeyAlgorithms=ssh-ed25519 \
    -o GlobalKnownHostsFile=/dev/null -o UserKnownHostsFile="$RELAY_KNOWN_HOSTS" \
    -o LogLevel=ERROR "$@"
SSH
chmod 700 "$temp_dir/ssh"
export RELAY_SSH_IDENTITY="$identity" RELAY_KNOWN_HOSTS="$temp_dir/known_hosts"
export GIT_SSH="$temp_dir/ssh" GIT_SSH_VARIANT=ssh GIT_TERMINAL_PROMPT=0
unset GIT_SSH_COMMAND
# No source checkout, source history, account token, or source workflow is copied.
git clone --quiet --no-checkout --depth 1 --single-branch --branch main \
    "git@github.com:${repository}.git" "$temp_dir/public"
git -C "$temp_dir/public" show origin/main:README.md > "$temp_dir/README.md"
git -C "$temp_dir/public" show origin/main:.github/workflows/publish.yml > "$temp_dir/publish.yml"
git -C "$temp_dir/public" checkout --quiet -b "$branch" origin/main
git -C "$temp_dir/public" rm --quiet -r --ignore-unmatch -- .
mkdir -p "$temp_dir/public/.github/workflows" "$temp_dir/public/.release"
cp "$temp_dir/README.md" "$temp_dir/public/README.md"
cp "$temp_dir/publish.yml" "$temp_dir/public/.github/workflows/publish.yml"
# Revalidate the copied bytes and the entire tracked tree before the sole push.
validate_artifacts "$directory" "$repository" "$temp_dir/public"

git -C "$temp_dir/public" -c user.name='SnapWorkbench release relay' \
    -c user.email='release-relay@users.noreply.github.com' \
    -c core.hooksPath=/dev/null commit --quiet -m "Release inbox ${tag}"
# No force push; a retry gets a distinct branch via GITHUB_RUN_ATTEMPT.
git -C "$temp_dir/public" push --quiet origin "HEAD:refs/heads/${branch}"
printf 'Queued public publisher for %s on %s\n' "$tag" "$branch"
