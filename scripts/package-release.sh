#!/bin/zsh
# Package an already-built, already-signed app. Signing belongs to build-app.sh.
set -euo pipefail
umask 022

usage() {
  cat <<'HELP'
Usage: package-release.sh --app /absolute/SnapWorkbench.app --output /absolute/output

Creates SnapWorkbench-VERSION-{universal,arm64,x86_64}.{dmg,zip} using the
app's Info.plist and executable architectures. Existing artifacts are refused.
Both packages are inspected before publication. No signing, notarization,
credentials, or GitHub upload is performed by this script.
HELP
}
fail() { print -u2 -r -- "package-release: $*"; exit 1; }

app=''
output=''
while (( $# )); do
  case "$1" in
    --app|--output)
      (( $# >= 2 )) && [[ -n "$2" && "$2" != --* ]] || fail "Missing value for $1"
      case "$1" in
        --app) [[ -z "$app" ]] || fail 'Duplicate --app'; app="$2" ;;
        --output) [[ -z "$output" ]] || fail 'Duplicate --output'; output="$2" ;;
      esac
      shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "Unknown argument: $1 (see --help)" ;;
  esac
done
[[ "$app" == /* && "$output" == /* ]] || fail '--app and --output must be absolute paths'
[[ -d "$app" && "${app:t}" == SnapWorkbench.app ]] || fail '--app must be an existing SnapWorkbench.app'
app="${app:A}"
output="${output:A}"
[[ "$output" != "$app" && "$output" != "$app/"* ]] || fail 'Output must be outside the app bundle'

script_dir="${0:A:h}"
verifier="$script_dir/verify-release.sh"
[[ -f "$verifier" ]] || fail "Missing verifier: $verifier"
# Verify the input before creating output directories or copying anything.
/bin/zsh "$verifier" --app "$app"
plist="$app/Contents/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
arch_output="$(/usr/bin/lipo -archs "$app/Contents/MacOS/$executable")"
architectures=( ${=arch_output} )
case "${(j: :)${(@o)architectures}}" in
  'arm64 x86_64') suffix=universal ;;
  arm64) suffix=arm64 ;;
  x86_64) suffix=x86_64 ;;
  *) fail "Unsupported executable architectures: $arch_output" ;;
esac
# Defend against the source plist changing between preflight and this read.
[[ "$version" =~ '^[A-Za-z0-9][A-Za-z0-9._+-]*$' ]] || fail 'Unsafe version in Info.plist'
[[ "$build" =~ '^[A-Za-z0-9][A-Za-z0-9._+-]*$' ]] || fail 'Unsafe build in Info.plist'
stem="SnapWorkbench-$version-$suffix"
dmg="$output/$stem.dmg"
zip="$output/$stem.zip"
for artifact in "$dmg" "$zip"; do
  [[ ! -e "$artifact" && ! -L "$artifact" ]] || fail "Refusing to overwrite: $artifact"
done
/bin/mkdir -p "$output"

work_dir=''
published_dmg=0
published_zip=0
publication_complete=0
preserve_work_dir=0
cleanup() {
  local exit_code=$?
  trap - EXIT HUP INT TERM
  # Roll back only links created by this invocation, and only if still ours.
  if (( ! publication_complete )) && [[ -n "$work_dir" ]]; then
    if (( published_dmg )) && [[ ! -L "$dmg" && "$dmg" -ef "$work_dir/$stem.dmg" ]]; then
      /bin/rm -f -- "$dmg" || exit_code=1
    fi
    if (( published_zip )) && [[ ! -L "$zip" && "$zip" -ef "$work_dir/$stem.zip" ]]; then
      /bin/rm -f -- "$zip" || exit_code=1
    fi
  fi
  if [[ -n "$work_dir" ]]; then
    if (( preserve_work_dir )); then
      print -u2 -r -- "package-release: Retained staging for image recovery: $work_dir"
    else
      /bin/rm -rf -- "$work_dir" || exit_code=1
    fi
  fi
  exit "$exit_code"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# Staging on the output filesystem lets link(2) publish without overwriting races.
work_dir="$(/usr/bin/mktemp -d "$output/.snapworkbench-release.XXXXXXXX")"
/bin/mkdir "$work_dir/volume"
unset DITTONORSRC DITTOKEEPBINARIESPATTERN DITTOKEEPBINARIESDIR DITTO_TEST_OPTIONS
export DITTOABORT=1
/usr/bin/ditto --rsrc --extattr --acl "$app" "$work_dir/volume/SnapWorkbench.app"
/bin/ln -s /Applications "$work_dir/volume/Applications"
# Freeze a validated snapshot; neither packaging operation modifies the input.
/bin/zsh "$verifier" --app "$work_dir/volume/SnapWorkbench.app"
for key in CFBundleShortVersionString CFBundleVersion CFBundleExecutable; do
  original="$(/usr/libexec/PlistBuddy -c "Print :$key" "$plist")"
  staged="$(/usr/libexec/PlistBuddy -c "Print :$key" "$work_dir/volume/SnapWorkbench.app/Contents/Info.plist")"
  [[ "$original" == "$staged" ]] || fail "App changed while staging ($key); retry after the build finishes"
done
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$work_dir/volume/SnapWorkbench.app/Contents/Info.plist")" == "$version" ]] || fail 'Version changed while staging'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$work_dir/volume/SnapWorkbench.app/Contents/Info.plist")" == "$build" ]] || fail 'Build changed while staging'

print -r -- "Packaging SnapWorkbench $version (build $build), $suffix"
/usr/bin/hdiutil create -srcfolder "$work_dir/volume" -volname "SnapWorkbench $version" \
  -fs HFS+ -format UDZO "$work_dir/$stem.dmg"
/usr/bin/ditto -c -k --keepParent --sequesterRsrc --rsrc --extattr --acl \
  "$work_dir/volume/SnapWorkbench.app" "$work_dir/$stem.zip"
# A signal while the verifier is running must not unlink its backing image.
preserve_work_dir=1
if /bin/zsh "$verifier" --app "$work_dir/volume/SnapWorkbench.app" \
  --dmg "$work_dir/$stem.dmg" --zip "$work_dir/$stem.zip"; then
  preserve_work_dir=0
else
  verify_exit=$?
  # The verifier uses EX_TEMPFAIL when an image could not be safely detached.
  if (( verify_exit != 75 )); then preserve_work_dir=0; fi
  exit "$verify_exit"
fi

# link invokes link(2) directly, refusing existing files, symlinks, and directories.
/bin/link "$work_dir/$stem.dmg" "$dmg"
published_dmg=1
/bin/link "$work_dir/$stem.zip" "$zip"
published_zip=1
publication_complete=1
print -r -- "Created: $dmg"
print -r -- "Created: $zip"
print -r -- "Version: $version; build: $build; architectures: $arch_output"
print -r -- 'Packaging checks passed. Notarization was not performed or checked.'
