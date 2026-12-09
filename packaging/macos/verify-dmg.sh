#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
SIGNING_ENV_FILE="${TALKIE_SIGNING_ENV_FILE:-$ROOT_DIR/Config/signing.env}"

if [ -f "$SIGNING_ENV_FILE" ]; then
    set -a
    # shellcheck source=/dev/null
    . "$SIGNING_ENV_FILE"
    set +a
fi

DMG_PATH="${1:-$SCRIPT_DIR/Talkie-for-Mac.dmg}"
EXPECTED_VERSION="${2:-$(tr -d '[:space:]' < "$ROOT_DIR/VERSION")}"
EXPECTED_BUILD="${3:-$(tr -d '[:space:]' < "$ROOT_DIR/BUILD_NUMBER")}"
TEAM_ID="${TALKIE_TEAM_ID:-}"
DEVELOPER_ID_APP="${TALKIE_DEVELOPER_ID_APP:-}"
CORE_BUNDLE_ID="${TALKIE_MAC_CORE_BUNDLE_ID:-}"
AGENT_BUNDLE_ID="${TALKIE_MAC_AGENT_BUNDLE_ID:-}"
RECORDER_BUNDLE_ID="${TALKIE_MAC_RECORDER_BUNDLE_ID:-}"
MOUNT_DIR=""
RECORDER_ENTITLEMENTS=""
ATTACHED=0

cleanup() {
    if [ "$ATTACHED" -eq 1 ] && [ -n "$MOUNT_DIR" ]; then
        hdiutil detach "$MOUNT_DIR" >/dev/null 2>&1 || true
    fi
    [ -z "$RECORDER_ENTITLEMENTS" ] || rm -f "$RECORDER_ENTITLEMENTS"
    [ -z "$MOUNT_DIR" ] || rmdir "$MOUNT_DIR" 2>/dev/null || true
}

trap cleanup EXIT

missing=()
[ -z "$TEAM_ID" ] && missing+=("TALKIE_TEAM_ID")
[ -z "$DEVELOPER_ID_APP" ] && missing+=("TALKIE_DEVELOPER_ID_APP")
[ -z "$CORE_BUNDLE_ID" ] && missing+=("TALKIE_MAC_CORE_BUNDLE_ID")
[ -z "$AGENT_BUNDLE_ID" ] && missing+=("TALKIE_MAC_AGENT_BUNDLE_ID")
[ -z "$RECORDER_BUNDLE_ID" ] && missing+=("TALKIE_MAC_RECORDER_BUNDLE_ID")
if [ "${#missing[@]}" -gt 0 ]; then
    printf 'Missing verification environment variable: %s\n' "${missing[@]}" >&2
    exit 1
fi

if [ "$CORE_BUNDLE_ID" != "to.talkie.app.mac" ] \
    || [ "$AGENT_BUNDLE_ID" != "to.talkie.app.agent" ] \
    || [ "$RECORDER_BUNDLE_ID" != "to.talkie.recorder" ]; then
    echo "Verification configuration would break the public Talkie bundle identity lineage" >&2
    exit 1
fi

if [ ! -f "$DMG_PATH" ]; then
    echo "DMG not found: $DMG_PATH" >&2
    exit 1
fi

verify_bundle() {
    local app_path="$1"
    local label="$2"
    local expected_bundle_id="$3"
    local info_plist="$app_path/Contents/Info.plist"
    local actual_bundle_id
    local actual_version
    local actual_build
    local signature_details
    local actual_signing_identifier
    local actual_team
    local actual_authority

    if [ ! -f "$info_plist" ]; then
        echo "$label is missing from the DMG: $app_path" >&2
        return 1
    fi

    actual_bundle_id=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$info_plist")
    actual_version=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$info_plist")
    actual_build=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$info_plist")
    if [ "$actual_bundle_id" != "$expected_bundle_id" ]; then
        echo "$label bundle ID mismatch: expected $expected_bundle_id, got $actual_bundle_id" >&2
        return 1
    fi
    if [ "$actual_version" != "$EXPECTED_VERSION" ] || [ "$actual_build" != "$EXPECTED_BUILD" ]; then
        echo "$label version mismatch: expected $EXPECTED_VERSION ($EXPECTED_BUILD), got $actual_version ($actual_build)" >&2
        return 1
    fi

    codesign --verify --deep --strict --verbose=2 "$app_path"
    signature_details=$(codesign -d --verbose=4 "$app_path" 2>&1)
    actual_signing_identifier=$(printf '%s\n' "$signature_details" | sed -n 's/^Identifier=//p' | tail -n 1)
    actual_team=$(printf '%s\n' "$signature_details" | sed -n 's/^TeamIdentifier=//p' | tail -n 1)
    actual_authority=$(printf '%s\n' "$signature_details" | sed -n 's/^Authority=//p' | head -n 1)
    if [ "$actual_signing_identifier" != "$expected_bundle_id" ]; then
        echo "$label code-signing identifier mismatch: expected $expected_bundle_id, got ${actual_signing_identifier:-none}" >&2
        return 1
    fi
    if [ "$actual_team" != "$TEAM_ID" ]; then
        echo "$label signing team mismatch: expected $TEAM_ID, got ${actual_team:-none}" >&2
        return 1
    fi
    if [[ "$actual_authority" != "Developer ID Application:"* ]] \
        || [[ "$actual_authority" != *"($TEAM_ID)" ]]; then
        echo "$label is not signed by the expected Developer ID Application identity" >&2
        return 1
    fi
    if [[ "$DEVELOPER_ID_APP" == "Developer ID Application:"* ]] \
        && [ "$actual_authority" != "$DEVELOPER_ID_APP" ]; then
        echo "$label signing authority does not match TALKIE_DEVELOPER_ID_APP" >&2
        return 1
    fi
    if ! printf '%s\n' "$signature_details" | grep -Fq '(runtime)'; then
        echo "$label signature is missing hardened runtime" >&2
        return 1
    fi

    echo "✓ $label: $actual_bundle_id $actual_version ($actual_build), team $actual_team"
}

verify_recorder_entitlements() {
    local entitlements_path="$1"

    /usr/bin/python3 - "$entitlements_path" <<'PYEOF'
import plistlib
import sys

path = sys.argv[1]
expected = {
    "com.apple.security.app-sandbox": False,
    "com.apple.security.device.audio-input": True,
}

try:
    with open(path, "rb") as file:
        entitlements = plistlib.load(file)
except (OSError, plistlib.InvalidFileException) as error:
    print(f"Unable to parse TalkieMeetingRecorder entitlements: {error}", file=sys.stderr)
    raise SystemExit(1)

if not isinstance(entitlements, dict):
    print("TalkieMeetingRecorder entitlements are not a dictionary", file=sys.stderr)
    raise SystemExit(1)

actual_keys = set(entitlements)
expected_keys = set(expected)
if actual_keys != expected_keys:
    missing = sorted(expected_keys - actual_keys)
    unexpected = sorted(actual_keys - expected_keys)
    if missing:
        print(f"TalkieMeetingRecorder entitlements are missing: {', '.join(missing)}", file=sys.stderr)
    if unexpected:
        print(f"TalkieMeetingRecorder has unexpected entitlements: {', '.join(unexpected)}", file=sys.stderr)
    raise SystemExit(1)

for key, expected_value in expected.items():
    actual_value = entitlements[key]
    if actual_value is not expected_value:
        print(
            f"TalkieMeetingRecorder entitlement {key} must be "
            f"{str(expected_value).lower()}, got {actual_value!r}",
            file=sys.stderr,
        )
        raise SystemExit(1)
PYEOF
}

# talkie-tools (the Bun-compiled agent runtime) carries its own signature:
# hardened runtime, the Talkie team, and exactly the two JIT entitlements in
# TalkieAgent/EmbeddedTools/helper.entitlements.
verify_agent_runtime_helper() {
    local helper_path="$1"
    local signature_details actual_team entitlements_path

    if [ ! -x "$helper_path" ]; then
        echo "talkie-tools helper missing from TalkieAgent" >&2
        return 1
    fi
    if [ -e "$(dirname "$helper_path")/scout" ]; then
        echo "TalkieAgent still ships a scout link beside talkie-tools" >&2
        return 1
    fi
    codesign --verify --strict --verbose=2 "$helper_path"
    signature_details=$(codesign -d --verbose=4 "$helper_path" 2>&1)
    actual_team=$(printf '%s\n' "$signature_details" | sed -n 's/^TeamIdentifier=//p' | tail -n 1)
    if [ "$actual_team" != "$TEAM_ID" ]; then
        echo "talkie-tools signing team mismatch: expected $TEAM_ID, got ${actual_team:-none}" >&2
        return 1
    fi
    if ! printf '%s\n' "$signature_details" | grep -Fq '(runtime)'; then
        echo "talkie-tools signature is missing hardened runtime" >&2
        return 1
    fi

    entitlements_path=$(mktemp "${TMPDIR:-/tmp}/talkie-tools-entitlements.XXXXXX")
    codesign -d --entitlements :- "$helper_path" > "$entitlements_path" 2>/dev/null
    /usr/bin/python3 - "$entitlements_path" <<'PYEOF'
import plistlib
import sys

expected = {
    "com.apple.security.cs.allow-jit": True,
    "com.apple.security.cs.allow-unsigned-executable-memory": True,
}
try:
    with open(sys.argv[1], "rb") as file:
        entitlements = plistlib.load(file)
except (OSError, plistlib.InvalidFileException) as error:
    print(f"Unable to parse talkie-tools entitlements: {error}", file=sys.stderr)
    raise SystemExit(1)
if entitlements != expected:
    print(f"talkie-tools entitlements must be exactly {sorted(expected)}, got {entitlements!r}", file=sys.stderr)
    raise SystemExit(1)
PYEOF
    local status=$?
    rm -f "$entitlements_path"
    [ "$status" -eq 0 ] || return 1

    if ! printf '{"op":"runtimes"}\n' | "$helper_path" agent-runtime | grep -q '"ok":true'; then
        echo "talkie-tools did not answer under its signature" >&2
        return 1
    fi
    echo "✓ talkie-tools: hardened runtime, team $actual_team, JIT entitlements only"
}

verify_agent_launch_plist() {
    local plist_path="$1"

    /usr/bin/python3 - "$plist_path" <<'PYEOF'
import plistlib
import sys

path = sys.argv[1]
expected_label = "to.talkie.agent"
expected_bundle_id = "to.talkie.app.agent"
expected_mach_service = "to.talkie.agent.xpc"

try:
    with open(path, "rb") as file:
        plist = plistlib.load(file)
except (OSError, plistlib.InvalidFileException) as error:
    print(f"Unable to parse embedded TalkieAgent launch plist: {error}", file=sys.stderr)
    raise SystemExit(1)

if not isinstance(plist, dict):
    print("Embedded TalkieAgent launch plist is not a dictionary", file=sys.stderr)
    raise SystemExit(1)

if plist.get("Label") != expected_label:
    print(
        f"Embedded TalkieAgent launch plist Label must be {expected_label}, "
        f"got {plist.get('Label')!r}",
        file=sys.stderr,
    )
    raise SystemExit(1)

associated_bundle_ids = plist.get("AssociatedBundleIdentifiers")
if not isinstance(associated_bundle_ids, list) or expected_bundle_id not in associated_bundle_ids:
    print(
        "Embedded TalkieAgent launch plist must associate " + expected_bundle_id,
        file=sys.stderr,
    )
    raise SystemExit(1)

mach_services = plist.get("MachServices")
if not isinstance(mach_services, dict) or set(mach_services) != {expected_mach_service}:
    print(
        f"Embedded TalkieAgent launch plist MachServices must contain only {expected_mach_service}",
        file=sys.stderr,
    )
    raise SystemExit(1)
if mach_services[expected_mach_service] is not True:
    print(
        f"Embedded TalkieAgent launch plist MachServices entry {expected_mach_service} must be true",
        file=sys.stderr,
    )
    raise SystemExit(1)
PYEOF
}

codesign --verify --verbose=4 "$DMG_PATH"
DMG_SIGNATURE_DETAILS=$(codesign -d --verbose=4 "$DMG_PATH" 2>&1)
DMG_AUTHORITY=$(printf '%s\n' "$DMG_SIGNATURE_DETAILS" | sed -n 's/^Authority=//p' | head -n 1)
if [[ "$DMG_AUTHORITY" != "Developer ID Application:"* ]] \
    || [[ "$DMG_AUTHORITY" != *"($TEAM_ID)" ]]; then
    echo "DMG is not signed by the expected Developer ID Application identity" >&2
    exit 1
fi
if [[ "$DEVELOPER_ID_APP" == "Developer ID Application:"* ]] \
    && [ "$DMG_AUTHORITY" != "$DEVELOPER_ID_APP" ]; then
    echo "DMG signing authority does not match TALKIE_DEVELOPER_ID_APP" >&2
    exit 1
fi
if [ "${VERIFY_DMG_SKIP_NOTARIZATION:-0}" != "1" ]; then
    xcrun stapler validate "$DMG_PATH"
    spctl --assess --type open --context context:primary-signature --verbose "$DMG_PATH"
fi

MOUNT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/talkie-dmg.XXXXXX")
hdiutil attach "$DMG_PATH" -nobrowse -readonly -mountpoint "$MOUNT_DIR" >/dev/null
ATTACHED=1

TALKIE_APP="$MOUNT_DIR/Talkie.app"
AGENT_APP="$TALKIE_APP/Contents/Library/LoginItems/TalkieAgent.app"
RECORDER_APP="$AGENT_APP/Contents/Helpers/TalkieMeetingRecorder.app"
AGENT_LAUNCH_PLIST="$TALKIE_APP/Contents/Resources/LaunchAgents/to.talkie.agent.plist"

verify_bundle "$RECORDER_APP" "TalkieMeetingRecorder" "$RECORDER_BUNDLE_ID"
verify_bundle "$AGENT_APP" "TalkieAgent" "$AGENT_BUNDLE_ID"
LOGIN_ITEMS_LIST=$(ls "$TALKIE_APP/Contents/Library/LoginItems")
if [ "$LOGIN_ITEMS_LIST" != "TalkieAgent.app" ]; then
    echo "Unexpected login items (expected only TalkieAgent.app): $LOGIN_ITEMS_LIST" >&2
    exit 1
fi
if [ ! -x "$AGENT_APP/Contents/Helpers/TalkieServer" ]; then
    echo "TalkieServer helper missing from TalkieAgent" >&2
    exit 1
fi
codesign --verify --strict "$AGENT_APP/Contents/Helpers/TalkieServer"
verify_agent_runtime_helper "$AGENT_APP/Contents/Helpers/talkie-tools"
verify_bundle "$TALKIE_APP" "Talkie" "$CORE_BUNDLE_ID"
verify_agent_launch_plist "$AGENT_LAUNCH_PLIST"

RECORDER_ENTITLEMENTS=$(mktemp "${TMPDIR:-/tmp}/talkie-recorder-entitlements.XXXXXX")
codesign -d --entitlements :- "$RECORDER_APP" > "$RECORDER_ENTITLEMENTS" 2>/dev/null
verify_recorder_entitlements "$RECORDER_ENTITLEMENTS"

if [ "${VERIFY_DMG_SKIP_NOTARIZATION:-0}" = "1" ]; then
    echo "✓ DMG signature, nested recorder identity and agent runtime helper are valid (notarization checks skipped)"
else
    echo "✓ DMG signature, notarization, Gatekeeper assessment, nested recorder identity and agent runtime helper are valid"
fi
