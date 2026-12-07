#!/bin/bash
# Compiles and runs the live provider probe (hits vendor APIs once).
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

swiftc \
  ${VFS_FLAGS[@]+"${VFS_FLAGS[@]}"} \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework Security \
  "$ROOT"/Sources/PlanMeterCore/*.swift \
  "$ROOT"/Sources/PlanMeterCore/Providers/*.swift \
  "$ROOT"/Tools/Probe/main.swift \
  -o "$BUILD/PlanMeterProbe"

"$BUILD/PlanMeterProbe" "$@"
