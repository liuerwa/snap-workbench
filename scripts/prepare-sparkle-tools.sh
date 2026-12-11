#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
version=2.10.1
expected_sha=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
root="$PWD/.build-cache/SparkleTools"
if [[ -x "$root/bin/sign_update" && -f "$root/.version" && "$(cat "$root/.version")" == "$version" ]]; then
    printf '%s\n' "$root"
    exit 0
fi
mkdir -p "$PWD/.build-cache"
stage="$(mktemp -d "$PWD/.build-cache/sparkle-tools.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
curl --fail --location --silent --show-error --retry 3 "https://github.com/sparkle-project/Sparkle/releases/download/$version/Sparkle-$version.tar.xz" --output "$stage/sparkle.tar.xz"
actual_sha="$(shasum -a 256 "$stage/sparkle.tar.xz" | cut -d ' ' -f 1)"
[[ "$actual_sha" == "$expected_sha" ]] || { print -u2 'Sparkle tool archive checksum mismatch'; exit 1; }
mkdir "$stage/unpacked"
tar -xJf "$stage/sparkle.tar.xz" -C "$stage/unpacked"
[[ -x "$stage/unpacked/bin/sign_update" && -x "$stage/unpacked/bin/generate_keys" ]] || { print -u2 'Sparkle signing tools are missing'; exit 1; }
printf '%s\n' "$version" > "$stage/unpacked/.version"
if [[ -d "$root" ]]; then mv "$root" "$stage/previous"; fi
mv "$stage/unpacked" "$root"
printf '%s\n' "$root"
