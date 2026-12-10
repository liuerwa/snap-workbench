#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
./scripts/build-app.sh
open "$PWD/build/SnapWorkbench.app" --args "$@"
