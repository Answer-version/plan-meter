#!/bin/bash
# Build, install, and launch PlanMeter.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT/scripts/build.sh"

APP="$ROOT/build/PlanMeter.app"
DEST_DIR="/Applications"
if [[ ! -w "$DEST_DIR" ]]; then
  DEST_DIR="$HOME/Applications"
  mkdir -p "$DEST_DIR"
fi

# Stop an already-running copy and wait for it to exit so LaunchServices
# does not race with the bundle replacement (error -600).
if pkill -x PlanMeter >/dev/null 2>&1; then
  for _ in {1..30}; do
    pgrep -x PlanMeter >/dev/null 2>&1 || break
    sleep 0.1
  done
fi

echo "→ Installing to $DEST_DIR"
rm -rf "$DEST_DIR/PlanMeter.app"
cp -R "$APP" "$DEST_DIR/PlanMeter.app"

echo "✓ Installed. Launching…"
open "$DEST_DIR/PlanMeter.app" || { sleep 0.5; open -n "$DEST_DIR/PlanMeter.app"; }
