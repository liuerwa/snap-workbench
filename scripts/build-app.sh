#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
configuration=debug
universal=false
for argument in "$@"; do
    case "$argument" in
        --release) configuration=release ;;
        --universal) universal=true ;;
        *) print -u2 "Unknown argument: $argument"; exit 2 ;;
    esac
done
if $universal; then
    # Per-architecture SwiftPM builds also work with Command Line Tools (no xcbuild needed).
    arch_binaries=()
    for architecture in arm64 x86_64; do
        ./scripts/swift.sh build -c "$configuration" --arch "$architecture"
        arch_directory="$(./scripts/swift.sh build -c "$configuration" --arch "$architecture" --show-bin-path)"
        arch_binaries+=("$arch_directory/SnapWorkbench")
    done
    binary_dir="$PWD/.build-cache/universal-$configuration"
    mkdir -p "$binary_dir"
    lipo -create "${arch_binaries[@]}" -output "$binary_dir/SnapWorkbench"
else
    ./scripts/swift.sh build -c "$configuration"
    binary_dir="$(./scripts/swift.sh build -c "$configuration" --show-bin-path)"
fi
app_dir="$PWD/build/SnapWorkbench.app"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources" "$app_dir/Contents/Frameworks"
# Replace the executable's inode rather than truncating a running executable.
binary_tmp="$app_dir/Contents/MacOS/.SnapWorkbench.$$.next"
trap 'rm -f "$binary_tmp"' EXIT
cp "$binary_dir/SnapWorkbench" "$binary_tmp"
chmod +x "$binary_tmp"
mv -f "$binary_tmp" "$app_dir/Contents/MacOS/SnapWorkbench"
cp Resources/Info.plist "$app_dir/Contents/Info.plist"
python3 scripts/configure-bundle.py "$app_dir/Contents/Info.plist"
python3 scripts/clean-rpaths.py "$app_dir/Contents/MacOS/SnapWorkbench"
if [[ -f Resources/AppIcon.icns ]]; then cp Resources/AppIcon.icns "$app_dir/Contents/Resources/AppIcon.icns"; fi
framework="$PWD/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
[[ -d "$framework" ]] || { print -u2 'Resolved Sparkle framework was not found'; exit 1; }
ditto "$framework" "$app_dir/Contents/Frameworks/Sparkle.framework"
cp .build/artifacts/sparkle/Sparkle/LICENSE "$app_dir/Contents/Resources/Sparkle-LICENSE.txt"
# Sparkle's nested helpers retain their upstream signatures; the host gets a local test signature.
# A Developer ID identity can be provided for signed/notarized distribution later.
identity="${CODE_SIGN_IDENTITY:--}"
signing_args=(--force --sign "$identity" --identifier dev.liuerwa.SnapWorkbench --entitlements Resources/SnapWorkbench.entitlements)
if [[ "$identity" != '-' ]]; then signing_args+=(--options runtime --timestamp); fi
codesign "${signing_args[@]}" "$app_dir"
codesign --verify --deep --strict "$app_dir"
printf 'Built app: %s\n' "$app_dir"
