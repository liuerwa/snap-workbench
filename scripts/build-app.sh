#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
configuration=debug
if [[ "${1:-}" == "--release" ]]; then configuration=release; fi
./scripts/swift.sh build -c "$configuration"
binary_dir="$(./scripts/swift.sh build -c "$configuration" --show-bin-path)"
app_dir="$PWD/build/SnapWorkbench.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
# Replace the executable's inode rather than truncating a running executable.
binary_tmp="$app_dir/Contents/MacOS/.SnapWorkbench.$$.next"
trap 'rm -f "$binary_tmp"' EXIT
cp "$binary_dir/SnapWorkbench" "$binary_tmp"
chmod +x "$binary_tmp"
mv -f "$binary_tmp" "$app_dir/Contents/MacOS/SnapWorkbench"
cp Resources/Info.plist "$app_dir/Contents/Info.plist"
if [[ -f Resources/AppIcon.icns ]]; then cp Resources/AppIcon.icns "$app_dir/Contents/Resources/AppIcon.icns"; fi
chmod +x "$app_dir/Contents/MacOS/SnapWorkbench"
codesign --force --sign - --identifier dev.liuerwa.SnapWorkbench --entitlements Resources/SnapWorkbench.entitlements "$app_dir"
codesign --verify --deep --strict "$app_dir"
printf 'Built app: %s\n' "$app_dir"
