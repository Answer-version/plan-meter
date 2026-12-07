#!/bin/bash
# Compiles and runs the standalone smoke tests with the system compiler.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

echo "→ Compiling smoke tests"
swiftc \
  ${VFS_FLAGS[@]+"${VFS_FLAGS[@]}"} \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework Security \
  "$ROOT"/Sources/PlanMeterCore/*.swift \
  "$ROOT"/Sources/PlanMeterCore/Providers/*.swift \
  "$ROOT"/Tests/Smoke/main.swift \
  -o "$BUILD/PlanMeterSmokeTests"

echo "→ Running smoke tests"
"$BUILD/PlanMeterSmokeTests"
