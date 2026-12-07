#!/bin/bash
# Shared build environment for PlanMeter scripts.
# Sourced by build.sh / test.sh / probe.sh.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$ROOT/build"
SDK="$(xcrun --show-sdk-path)"

ARCH="$(uname -m)"
case "$ARCH" in
  arm64) TARGET="arm64-apple-macos13.0" ;;
  x86_64) TARGET="x86_64-apple-macos13.0" ;;
  *) echo "Unsupported architecture: $ARCH" >&2; exit 1 ;;
esac

mkdir -p "$BUILD"

# Work around a broken Command Line Tools install: some versions ship both
# usr/include/swift/module.modulemap and bridging.modulemap, each defining
# module SwiftBridging. Clang loads both and aborts with "redefinition of
# module 'SwiftBridging'". A VFS overlay hides the stale copy for this build
# only — no system files are modified.
VFS_FLAGS=()
STALE_MAP="/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap"
NEW_MAP="/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap"
if [[ -f "$STALE_MAP" && -f "$NEW_MAP" ]]; then
  mkdir -p "$BUILD/vfs"
  printf '// hidden by PlanMeter VFS overlay\n' > "$BUILD/vfs/empty.modulemap"
  cat > "$BUILD/vfs/overlay.yaml" <<EOF
{
  "version": 0,
  "roots": [
    {
      "type": "file",
      "name": "$STALE_MAP",
      "external-contents": "$BUILD/vfs/empty.modulemap"
    }
  ]
}
EOF
  VFS_FLAGS=(-vfsoverlay "$BUILD/vfs/overlay.yaml")
fi
