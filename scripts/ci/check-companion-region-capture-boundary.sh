#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
routes="$repo_root/apps/macos/TalkieAgent/TalkieAgent/Services/AgentRoutes.swift"
app_delegate="$repo_root/apps/macos/TalkieAgent/TalkieAgent/App/AppDelegate.swift"
capture_island="$repo_root/apps/macos/TalkieAgent/TalkieAgent/Services/Capture/CaptureIslandController.swift"

require_source() {
  local source="$1"
  local pattern="$2"
  local message="$3"

  if ! rg --quiet --fixed-strings "$pattern" "$source"; then
    echo "$message" >&2
    return 1
  fi
}

require_source \
  "$routes" \
  'case "talkie-capture-region":' \
  "Companion Region capture shortcut is not registered."
require_source \
  "$routes" \
  'await appDelegate.handleCompanionRegionCaptureShortcut()' \
  "Companion Region capture does not use the direct AppDelegate entry point."
require_source \
  "$app_delegate" \
  'mode: "region",' \
  "Companion Region capture does not request Region mode."
require_source \
  "$app_delegate" \
  'selectionOverlayVisibleInScreenCapture: true' \
  "Companion Region capture does not expose the selection overlay to external recording."
require_source \
  "$app_delegate" \
  'confirmationVisibleInScreenCapture: true' \
  "Companion Region capture does not expose the confirmation island to external recording."
require_source \
  "$app_delegate" \
  'selectionOverlayVisibleInScreenCapture: selectionOverlayVisibleInScreenCapture ?? true' \
  "Screenshot selection overlays must remain visible to external recorders by default."
require_source \
  "$app_delegate" \
  'selectionOverlayVisibleInScreenCapture: selectionOverlayVisibleInScreenCapture' \
  "Companion Region capture does not use the existing direct Region capture path."

route_case="$({
  sed -n '/case "talkie-capture-region":/,/case "talkie-keyboard":/p' "$routes"
})"

if rg --quiet 'performCompanionShortcutKeyPress|CGEvent' <<<"$route_case"; then
  echo "Companion Region capture must not synthesize keyboard events." >&2
  exit 1
fi

require_source \
  "$capture_island" \
  'AgentLiveTrayAssetStore.shared.deleteItem(item)' \
  "Capture island Delete does not remove the live tray item."
require_source \
  "$capture_island" \
  'AgentCaptureLibraryWriter.deleteCaptureReference(' \
  "Capture island Delete does not remove the durable Library item."
require_source \
  "$capture_island" \
  'accessibilityIdentifier: "capture-island-delete"' \
  "Capture island Delete does not expose a stable accessibility identifier."
require_source \
  "$capture_island" \
  '"capture-island-markup"' \
  "Capture island Markup does not expose a stable accessibility identifier."

echo "Companion Region capture uses the direct path and exposes durable island actions."
