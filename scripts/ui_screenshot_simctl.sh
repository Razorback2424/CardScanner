#!/usr/bin/env bash
set -euo pipefail

OUT_PATH="${1:-./artifacts/ui-latest.png}"
DEVICE_ID="${2:-booted}"
mkdir -p "$(dirname "$OUT_PATH")"
SIMCTL=(xcrun simctl)
if [[ -n "${UI_DEVICE_SET:-}" ]]; then
  SIMCTL+=(--set "$UI_DEVICE_SET")
fi
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/ui-screenshot.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT
# CoreSimulator's screenshot service may lack removable-volume permission.
# Stage this small capture in system temporary storage, then move it to the
# caller's preferred artifact location.
# Multi-display simulators require an explicit display. Keep the existing
# single-display behavior unless the caller selects a display.
SCREENSHOT_ARGS=(--type=png)
if [[ -n "${UI_SCREENSHOT_DISPLAY:-}" ]]; then
  [[ "$UI_SCREENSHOT_DISPLAY" =~ ^[0-9]+$ ]] || { echo "Invalid UI_SCREENSHOT_DISPLAY: $UI_SCREENSHOT_DISPLAY" >&2; exit 2; }
  SCREENSHOT_ARGS+=("--display=$UI_SCREENSHOT_DISPLAY")
fi
"${SIMCTL[@]}" io "$DEVICE_ID" screenshot "${SCREENSHOT_ARGS[@]}" "$STAGING_DIR/screenshot.png"
mv "$STAGING_DIR/screenshot.png" "$OUT_PATH"
echo "Wrote screenshot: $OUT_PATH"
