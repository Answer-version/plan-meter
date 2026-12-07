#!/bin/bash
# Builds PlanMeter.app with the system Swift compiler.
#
# Why not `swift build`? This machine's Command Line Tools ship a
# PackageDescription dylib that fails to link manifests, so the project is
# compiled directly. The SwiftPM manifest is kept for machines with a healthy
# toolchain / Xcode.
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

APP="$BUILD/PlanMeter.app"

SOURCES=(
  "$ROOT"/Sources/PlanMeterCore/*.swift
  "$ROOT"/Sources/PlanMeterCore/Providers/*.swift
  "$ROOT"/Sources/PlanMeter/*.swift
  "$ROOT"/Sources/PlanMeter/UI/*.swift
)

OPT_FLAGS=(-O -whole-module-optimization)
if [[ "${PLANMETER_DEBUG:-0}" == "1" ]]; then
  OPT_FLAGS=(-Onone -g)
fi

echo "→ Compiling PlanMeter ($ARCH)"
swiftc \
  -parse-as-library \
  ${VFS_FLAGS[@]+"${VFS_FLAGS[@]}"} \
  "${OPT_FLAGS[@]}" \
  -target "$TARGET" \
  -sdk "$SDK" \
  -framework AppKit \
  -framework SwiftUI \
  -framework Security \
  -framework Combine \
  -framework ServiceManagement \
  -framework Network \
  -framework WebKit \
  -framework Carbon \
  -framework UserNotifications \
  "${SOURCES[@]}" \
  -o "$BUILD/PlanMeter"

echo "→ Assembling app bundle"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/PlanMeter" "$APP/Contents/MacOS/PlanMeter"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

if [[ -f "$ROOT/Resources/AppIcon.icns" ]]; then
  cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

echo "→ Ad-hoc signing"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true

echo "✓ Built $APP"
