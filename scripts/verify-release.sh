#!/bin/zsh
# Inspect a signed input app, or round-trip both of its release packages.
set -euo pipefail

usage() {
  cat <<'HELP'
Usage: verify-release.sh --app /absolute/SnapWorkbench.app
       verify-release.sh --app /absolute/SnapWorkbench.app \
         --dmg /absolute/SnapWorkbench-VERSION-ARCH.dmg \
         --zip /absolute/SnapWorkbench-VERSION-ARCH.zip

Checks Info.plist, codesign --verify --deep --strict, and lipo architectures.
With packages, verifies UDZO, mounts the DMG read-only, checks its Applications
link, and extracts the ZIP with ditto. Both app copies must match the input's
contents, symlink targets, permissions, signature, version/build, and CPU slices.
Detaches only the device returned by hdiutil. Does not assess notarization.
HELP
}
fail() { print -u2 -r -- "verify-release: $*"; exit 1; }

app=''
dmg=''
zip=''
while (( $# )); do
  case "$1" in
    --app|--dmg|--zip)
      (( $# >= 2 )) && [[ -n "$2" && "$2" != --* ]] || fail "Missing value for $1"
      case "$1" in
        --app) [[ -z "$app" ]] || fail 'Duplicate --app'; app="$2" ;;
        --dmg) [[ -z "$dmg" ]] || fail 'Duplicate --dmg'; dmg="$2" ;;
        --zip) [[ -z "$zip" ]] || fail 'Duplicate --zip'; zip="$2" ;;
      esac
      shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) fail "Unknown argument: $1 (see --help)" ;;
  esac
done
[[ "$app" == /* && -d "$app" && "${app:t}" == SnapWorkbench.app ]] || fail '--app must be an absolute path to SnapWorkbench.app'
app="${app:A}"
[[ -z "$dmg" && -z "$zip" || -n "$dmg" && -n "$zip" ]] || fail '--dmg and --zip must be supplied together'
plist="$app/Contents/Info.plist"
[[ -f "$plist" ]] || fail 'App has no Contents/Info.plist'
/usr/bin/plutil -lint "$plist" >/dev/null
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist")"
build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")"
executable="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$plist")"
[[ "$version" =~ '^[A-Za-z0-9][A-Za-z0-9._+-]*$' ]] || fail 'Missing or unsafe CFBundleShortVersionString'
[[ "$build" =~ '^[A-Za-z0-9][A-Za-z0-9._+-]*$' ]] || fail 'Missing or unsafe CFBundleVersion'
[[ "$executable" =~ '^[A-Za-z0-9][A-Za-z0-9._+-]*$' && "$executable" != . && "$executable" != .. ]] || fail 'Missing or unsafe CFBundleExecutable'
[[ -f "$app/Contents/MacOS/$executable" && -x "$app/Contents/MacOS/$executable" ]] || fail 'App executable is missing or not executable'
/usr/bin/codesign --verify --deep --strict "$app"
arch_output="$(/usr/bin/lipo -archs "$app/Contents/MacOS/$executable")"
architectures=( ${=arch_output} )
arch_key="${(j: :)${(@o)architectures}}"
case "$arch_key" in
  'arm64 x86_64') suffix=universal ;;
  arm64) suffix=arm64 ;;
  x86_64) suffix=x86_64 ;;
  *) fail "Unsupported executable architectures: $arch_output" ;;
esac
print -r -- "Verified app: version $version (build $build), architectures: $arch_key"
[[ -n "$dmg" ]] || exit 0
stem="SnapWorkbench-$version-$suffix"
[[ "$dmg" == /* && -f "$dmg" && "${dmg:t}" == "$stem.dmg" ]] || fail "Expected an absolute path to $stem.dmg"
[[ "$zip" == /* && -f "$zip" && "${zip:t}" == "$stem.zip" ]] || fail "Expected an absolute path to $stem.zip"
dmg="${dmg:A}"
zip="${zip:A}"

work_dir=''
disk_device=''
attachment_detached=0
# Read the machine-readable attach result, including on an interrupted attach.
read_attached_device() {
  local index=0 candidate
  [[ -n "$work_dir" && -s "$work_dir/attach.plist" ]] || return 0
  while candidate="$(/usr/libexec/PlistBuddy -c "Print :system-entities:$index:dev-entry" "$work_dir/attach.plist" 2>/dev/null)"; do
    if [[ "$candidate" =~ '^/dev/disk[0-9]+$' ]]; then
      disk_device="$candidate"
      return 0
    fi
    (( index += 1 ))
  done
}
cleanup() {
  local exit_code=$?
  trap - EXIT HUP INT TERM
  if (( ! attachment_detached )) && [[ -z "$disk_device" ]]; then
    read_attached_device
    # On an interrupted/failed attach, never remove a still-mounted directory
    # just because hdiutil did not finish writing its plist. Retain it for recovery.
    if [[ -z "$disk_device" && -n "$work_dir" ]]; then
      local mount_listing="$(/sbin/mount)"
      if [[ "$mount_listing" == *" on $work_dir/mount ("* ]]; then
        print -u2 -r -- "verify-release: Attached image has no reported device; retained: $work_dir"
        exit 75
      fi
    fi
  fi
  if (( ! attachment_detached )) && [[ -n "$disk_device" ]]; then
    if ! /usr/bin/hdiutil detach "$disk_device"; then
      print -u2 -r -- "verify-release: Could not detach $disk_device; retained verification directory: $work_dir"
      exit 75
    fi
    disk_device=''
  fi
  if [[ -n "$work_dir" ]]; then
    /bin/rm -rf -- "$work_dir" || exit_code=1
  fi
  exit "$exit_code"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
work_dir="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/snapworkbench-verify.XXXXXXXX")"
# Canonicalize macOS /var -> /private/var so attach's reported path compares equal.
work_dir="${work_dir:A}"
/bin/mkdir "$work_dir/mount" "$work_dir/unzip"
/usr/bin/hdiutil imageinfo -plist "$dmg" > "$work_dir/imageinfo.plist"
[[ "$(/usr/libexec/PlistBuddy -c 'Print :Format' "$work_dir/imageinfo.plist")" == UDZO ]] || fail 'DMG is not compressed UDZO'
/usr/bin/hdiutil verify "$dmg"
/usr/bin/hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$work_dir/mount" \
  -plist "$dmg" > "$work_dir/attach.plist"
read_attached_device
[[ -n "$disk_device" ]] || fail 'Attach did not report a whole-disk device'
index=0
mounted=0
while /usr/libexec/PlistBuddy -c "Print :system-entities:$index" "$work_dir/attach.plist" >/dev/null 2>&1; do
  mount_point="$(/usr/libexec/PlistBuddy -c "Print :system-entities:$index:mount-point" "$work_dir/attach.plist" 2>/dev/null || true)"
  if [[ "$mount_point" == "$work_dir/mount" ]]; then mounted=1; fi
  (( index += 1 ))
done
(( mounted )) || fail 'DMG was not mounted at the requested verification directory'
[[ -L "$work_dir/mount/Applications" && "$(/usr/bin/readlink "$work_dir/mount/Applications")" == /Applications ]] || fail 'DMG must contain an Applications symlink to /Applications'
# Finder may add volume bookkeeping; no unrelated install payloads are allowed.
for item in "$work_dir/mount"/*(DN); do
  case "${item:t}" in
    SnapWorkbench.app|Applications|.DS_Store|.Trashes|.fseventsd|.Spotlight-V100|.HFS+\ Private\ Directory\ Data*) ;;
    *) fail "Unexpected DMG root entry: ${item:t}" ;;
  esac
done
unset DITTONORSRC DITTOKEEPBINARIESPATTERN DITTOKEEPBINARIESDIR DITTO_TEST_OPTIONS
export DITTOABORT=1
/usr/bin/ditto -x -k --rsrc --extattr --acl "$zip" "$work_dir/unzip"
for item in "$work_dir/unzip"/*(DN); do
  case "${item:t}" in
    SnapWorkbench.app|__MACOSX) ;;
    *) fail "Unexpected ZIP root entry: ${item:t}" ;;
  esac
done

compare_app() {
  local copy="$1" label="$2" relative source_entry copy_entry copy_arch_output
  local -a source_entries copy_entries copy_architectures
  [[ -d "$copy" && ! -L "$copy" ]] || fail "$label has no regular SnapWorkbench.app directory"
  # Explicit exits matter: zsh ERR_EXIT inside a function can skip a global EXIT trap.
  /usr/bin/codesign --verify --deep --strict "$copy" || fail "$label app signature is invalid"
  copy_arch_output="$(/usr/bin/lipo -archs "$copy/Contents/MacOS/$executable")" || fail "$label executable is not a valid Mach-O binary"
  copy_architectures=( ${=copy_arch_output} )
  [[ "${(j: :)${(@o)copy_architectures}}" == "$arch_key" ]] || fail "$label executable architectures changed"
  source_entries=( "$app" "$app"/**/*(DN) )
  copy_entries=( "$copy" "$copy"/**/*(DN) )
  (( ${#source_entries} == ${#copy_entries} )) || fail "$label app entry count differs from input"
  for source_entry in "${source_entries[@]}"; do
    relative="${source_entry#"$app"}"
    copy_entry="$copy$relative"
    if [[ -L "$source_entry" ]]; then
      [[ -L "$copy_entry" && "$(/usr/bin/readlink "$source_entry")" == "$(/usr/bin/readlink "$copy_entry")" ]] || fail "$label symlink differs: $relative"
      continue
    fi
    [[ ! -L "$copy_entry" ]] || fail "$label replaced a file/directory with a symlink: $relative"
    if [[ -d "$source_entry" ]]; then
      [[ -d "$copy_entry" ]] || fail "$label directory missing: $relative"
    elif [[ -f "$source_entry" ]]; then
      [[ -f "$copy_entry" ]] || fail "$label file missing: $relative"
      /usr/bin/cmp -s "$source_entry" "$copy_entry" || fail "$label file contents differ: $relative"
    else
      fail "Unsupported app entry type: $relative"
    fi
    [[ "$(/usr/bin/stat -f '%Lp' "$source_entry")" == "$(/usr/bin/stat -f '%Lp' "$copy_entry")" ]] || fail "$label permissions differ: $relative"
  done
  print -r -- "Verified $label app: contents, symlinks, permissions, signature, version/build, architectures"
}
compare_app "$work_dir/mount/SnapWorkbench.app" DMG
compare_app "$work_dir/unzip/SnapWorkbench.app" ZIP
/usr/bin/hdiutil detach "$disk_device"
attachment_detached=1
disk_device=''
print -r -- 'Release packages verified. Notarization was not performed or checked.'
