#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
libs="$(python3 scripts/prepare-toolchain.py)"
if [[ -n "$libs" ]]; then export SWIFTPM_CUSTOM_LIBS_DIR="$libs"; fi
if [[ "${1:-}" == "test" ]]; then
    developer_dir="$(xcode-select -p)"
    frameworks="$developer_dir/Library/Developer/Frameworks"
    if [[ ! -d "$frameworks/Testing.framework" ]]; then
        frameworks="$developer_dir/Platforms/MacOSX.platform/Developer/Library/Frameworks"
    fi
    if [[ -d "$frameworks/Testing.framework" ]]; then
        export DYLD_LIBRARY_PATH="$developer_dir/Library/Developer/usr/lib${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
        exec swift "$@" --disable-xctest -Xswiftc -F -Xswiftc "$frameworks" -Xlinker -F -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$frameworks" -Xlinker -rpath -Xlinker "$developer_dir/Library/Developer/usr/lib"
    fi
fi
exec swift "$@"
