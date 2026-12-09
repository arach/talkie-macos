#!/bin/bash
# Unified build and run script for Talkie macOS apps
#
# Usage:
#   ./run.sh TalkieAgent    # Build and run TalkieAgent
#   ./run.sh Talkie         # Build and run Talkie (main app)
#   ./run.sh TalkieAgent Talkie
#   ./run.sh all            # Build all apps
#   ./run.sh --list         # List available apps
#   TALKIE_WITH_EMBEDDED_TERMINAL=1 ./run.sh Talkie  # Opt-in developer terminal build
#
# Options:
#   --no-launch    Build only, don't launch
#   --clean        Clean before building
#   --verbose      Show full build output

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKSPACE="$ROOT_DIR/TalkieSuite.xcworkspace"
BUILD_BASE="${TALKIE_MACOS_BUILD_BASE:-$ROOT_DIR/build/macos}"
DEV_APPS_DIR="${TALKIE_DEV_APPS_DIR:-$HOME/Applications/dev/Talkie}"
TALKIE_SERVER_SOURCE_DIR="$ROOT_DIR/apps/macos/TalkieServer"
TALKIE_SERVER_RUNTIME_DIR="$DEV_APPS_DIR/Runtime/TalkieServer"
TALKIE_AGENT_RUNTIME_INSTALLER="$ROOT_DIR/apps/macos/TalkieAgent/TalkieAgent/Runtime/node/install-agent-runtime.sh"
TALKIE_AGENT_RUNTIME_HOME="${TALKIE_AGENT_RUNTIME_HOME:-$HOME/.talkie/agent-runtime}"
LEGACY_DEV_APPS_DIR="$HOME/Applications/Talkie.dev"
RUN_ENV="${TALKIE_RUN_ENV:-dev}"
GLOBAL_SIGNING_ENV_FILE="$HOME/.config/talkie/signing.env"
if [ -n "${TALKIE_SIGNING_ENV_FILE:-}" ]; then
    SIGNING_ENV_FILE="$TALKIE_SIGNING_ENV_FILE"
elif [ -f "$GLOBAL_SIGNING_ENV_FILE" ]; then
    SIGNING_ENV_FILE="$GLOBAL_SIGNING_ENV_FILE"
else
    SIGNING_ENV_FILE="$ROOT_DIR/Config/signing.env"
fi

# Talkie owns voice capture/playback; consume Hudson's shared UI without its optional Vox-backed voice target.
export HUDSONKIT_WITH_VOICE=0
export HUDSONKIT_WITH_TERMINAL=0

if [ -f "$SIGNING_ENV_FILE" ]; then
    set -a
    # shellcheck source=/dev/null
    . "$SIGNING_ENV_FILE"
    set +a
fi

LOCAL_XCCONFIG="$ROOT_DIR/Config/Signing.local.xcconfig"
DEFAULT_XCCONFIG="$ROOT_DIR/Config/Signing.defaults.xcconfig"

xcconfig_value() {
    local key=$1
    local file=$2
    local line
    local value

    [ -f "$file" ] || return 1

    # Local signing config is intentionally simple: KEY = value.
    line=$(grep -E "^[[:space:]]*$key[[:space:]]*=" "$file" | tail -n 1)
    [ -n "$line" ] || return 1

    value="${line#*=}"
    value="${value%%//*}"
    printf '%s\n' "$value" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}

apply_xcconfig_default() {
    local key=$1
    local value

    [ -z "${!key:-}" ] || return 0
    value=$(xcconfig_value "$key" "$LOCAL_XCCONFIG" || true)
    if [ -z "$value" ]; then
        value=$(xcconfig_value "$key" "$DEFAULT_XCCONFIG" || true)
    fi
    [ -n "$value" ] || return 0
    export "$key=$value"
}

# Separate identities for the opt-in Vox operator test, never the installed app.
if [ "${TALKIE_VOX_TEST_BUILD:-0}" = "1" ]; then
    export TALKIE_MAC_CORE_BUNDLE_ID_DEBUG=to.talkie.app.mac.vox.dev
    export TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG=to.talkie.agent.vox.dev
    export TALKIE_MAC_RECORDER_BUNDLE_ID_DEBUG=to.talkie.recorder.vox.dev
fi

apply_xcconfig_default TALKIE_DEVELOPMENT_TEAM
apply_xcconfig_default TALKIE_CODE_SIGNING_ALLOWED
apply_xcconfig_default TALKIE_CODE_SIGNING_REQUIRED
apply_xcconfig_default TALKIE_CODE_SIGN_IDENTITY
apply_xcconfig_default TALKIE_APP_IDENTIFIER
apply_xcconfig_default TALKIE_MAC_CORE_BUNDLE_ID
apply_xcconfig_default TALKIE_MAC_CORE_BUNDLE_ID_DEBUG
apply_xcconfig_default TALKIE_MAC_AGENT_BUNDLE_ID
apply_xcconfig_default TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG
apply_xcconfig_default TALKIE_MAC_RECORDER_BUNDLE_ID_DEBUG

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

# Options
NO_LAUNCH=false
CLEAN=false
VERBOSE=false
DEBUG_MODE=false
EXEC_ONLY=false
STAGED_TALKIE_SERVER_RUNTIME=""
RECORDER_INSTALL_DEFERRED=false

cleanup_staged_talkie_server_runtime() {
    if [ -n "$STAGED_TALKIE_SERVER_RUNTIME" ] && [ -d "$STAGED_TALKIE_SERVER_RUNTIME" ]; then
        rm -rf "$STAGED_TALKIE_SERVER_RUNTIME"
    fi
}

trap cleanup_staged_talkie_server_runtime EXIT

AVAILABLE_APPS="TalkieMeetingRecorder TalkieAgent Talkie"

# Get scheme for app
get_scheme() {
    case $1 in
        TalkieAgent|live) echo "TalkieAgent" ;;
        TalkieMeetingRecorder|recorder) echo "TalkieMeetingRecorder" ;;
        Talkie|core|code) echo "Talkie" ;;
    esac
}

# All operator variants share one workspace cache so dependencies are compiled
# once. Ordinary runner paths remain compatible with existing manifests.
product_build_directory() {
    if [ "${TALKIE_VOX_TEST_BUILD:-0}" = "1" ]; then
        echo "$BUILD_BASE/Unified"
    else
        echo "$BUILD_BASE/$1"
    fi
}

get_project() {
    case $1 in
        TalkieAgent|live) echo "$SCRIPT_DIR/TalkieAgent/TalkieAgent.xcodeproj" ;;
        TalkieMeetingRecorder|recorder) echo "$SCRIPT_DIR/TalkieMeetingRecorder/TalkieMeetingRecorder.xcodeproj" ;;
        Talkie|core|code) echo "$SCRIPT_DIR/Talkie/Talkie.xcodeproj" ;;
    esac
}

get_product() {
    case $1 in
        TalkieAgent|live) echo "TalkieAgent" ;;
        TalkieMeetingRecorder|recorder) echo "TalkieMeetingRecorder" ;;
        Talkie|core|code) echo "Talkie" ;;
    esac
}

normalize_app() {
    case $1 in
        TalkieAgent|live) echo "TalkieAgent" ;;
        Talkie|core|code) echo "Talkie" ;;
        TalkieMeetingRecorder|recorder) echo "TalkieMeetingRecorder" ;;
        *) return 1 ;;
    esac
}

is_recorder_product() {
    [ "$1" = "TalkieMeetingRecorder" ]
}

get_bundle_id() {
    local app_path=$1
    /usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$app_path/Contents/Info.plist" 2>/dev/null || true
}

get_bundle_short_version() {
    local app_path=$1
    /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app_path/Contents/Info.plist" 2>/dev/null || true
}

get_bundle_build_version() {
    local app_path=$1
    /usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$app_path/Contents/Info.plist" 2>/dev/null || true
}

git_current_branch() {
    git -C "$ROOT_DIR" branch --show-current 2>/dev/null || true
}

git_current_commit() {
    git -C "$ROOT_DIR" rev-parse --short=12 HEAD 2>/dev/null || true
}

dev_app_manifest_path() {
    local product=$1
    echo "$DEV_APPS_DIR/.talkie-dev-builds/$product.json"
}

# Record the freshly-built .app in .talkie/last-build.json so local dev
# tooling can inspect the build identity that was just produced.
record_last_build() {
    local product=$1
    local app_path=$2
    local state_dir="$ROOT_DIR/.talkie"
    local state_file="$state_dir/last-build.json"
    local timestamp
    local bundle_id
    local version
    local build
    local git_branch
    local git_commit
    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    bundle_id=$(get_bundle_id "$app_path")
    version=$(get_bundle_short_version "$app_path")
    build=$(get_bundle_build_version "$app_path")
    git_branch=$(git_current_branch)
    git_commit=$(git_current_commit)

    mkdir -p "$state_dir" || return 0

    /usr/bin/python3 - "$state_file" "$product" "$app_path" "$timestamp" "$bundle_id" "$version" "$build" "$git_branch" "$git_commit" "$ROOT_DIR" <<'PYEOF' 2>/dev/null || true
import json, os, sys
path, product, app_path, ts, bundle_id, version, build, git_branch, git_commit, root = sys.argv[1:11]
state = {}
if os.path.exists(path):
    try:
        with open(path) as f:
            state = json.load(f)
        if not isinstance(state, dict):
            state = {}
    except Exception:
        state = {}
state[product] = {
    "path": app_path,
    "builtAt": ts,
    "source": "run.sh",
    "bundleIdentifier": bundle_id or None,
    "version": version or None,
    "build": build or None,
    "gitBranch": git_branch or None,
    "gitCommit": git_commit or None,
    "workspaceRoot": root,
}
with open(path, "w") as f:
    json.dump(state, f, indent=2)
    f.write("\n")
PYEOF
}

write_dev_build_manifest() {
    local product=$1
    local source_path=$2
    local installed_path=$3
    local bundle_id=$4
    local manifest_dir="$DEV_APPS_DIR/.talkie-dev-builds"
    local app_manifest
    local runtime_manifest="$DEV_APPS_DIR/.talkie-dev-runtime.json"
    local timestamp
    local version
    local build
    local git_branch
    local git_commit

    is_nonprod_bundle_id "$bundle_id" || return 0

    timestamp=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
    version=$(get_bundle_short_version "$installed_path")
    build=$(get_bundle_build_version "$installed_path")
    git_branch=$(git_current_branch)
    git_commit=$(git_current_commit)
    app_manifest=$(dev_app_manifest_path "$product")

    mkdir -p "$manifest_dir" || return 0

    /usr/bin/python3 - "$app_manifest" "$runtime_manifest" "$product" "$bundle_id" "$version" "$build" "$source_path" "$installed_path" "$timestamp" "$git_branch" "$git_commit" "$ROOT_DIR" "$RUN_ENV" "$DEV_APPS_DIR" <<'PYEOF' 2>/dev/null || true
import json, os, sys
(
    app_manifest_path,
    runtime_manifest_path,
    product,
    bundle_id,
    version,
    build,
    source_path,
    installed_path,
    timestamp,
    git_branch,
    git_commit,
    root,
    run_env,
    apps_dir,
) = sys.argv[1:15]

manifest = {
    "schemaVersion": 1,
    "product": product,
    "bundleIdentifier": bundle_id,
    "version": version,
    "build": build,
    "sourcePath": source_path,
    "installedPath": installed_path,
    "builtAt": timestamp,
    "installedAt": timestamp,
    "gitBranch": git_branch or None,
    "gitCommit": git_commit or None,
    "workspaceRoot": root,
}

runtime = {}
if os.path.exists(runtime_manifest_path):
    try:
        with open(runtime_manifest_path) as f:
            runtime = json.load(f)
        if not isinstance(runtime, dict):
            runtime = {}
    except Exception:
        runtime = {}

products = runtime.get("products")
if not isinstance(products, dict):
    products = {}
products[product] = manifest

runtime = {
    "schemaVersion": 1,
    "environment": run_env,
    "appsDirectory": apps_dir,
    "updatedAt": timestamp,
    "products": products,
}

with open(app_manifest_path, "w") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")

with open(runtime_manifest_path, "w") as f:
    json.dump(runtime, f, indent=2)
    f.write("\n")
PYEOF

    echo "  Dev manifest: ${runtime_manifest/#$HOME/~}"
}

get_entitlements() {
    case $1 in
        TalkieAgent|live) echo "$SCRIPT_DIR/TalkieAgent/TalkieAgent/TalkieAgent.entitlements" ;;
        TalkieMeetingRecorder|recorder) echo "$SCRIPT_DIR/TalkieMeetingRecorder/TalkieMeetingRecorder/TalkieMeetingRecorder.entitlements" ;;
        Talkie|core|code) echo "$SCRIPT_DIR/Talkie/Talkie.entitlements" ;;
    esac
}

get_xpc_service_name() {
    local bundle_id=$1

    case "$bundle_id" in
        *.dev)
            echo "${bundle_id%.dev}.xpc.dev"
            ;;
        *.staging)
            echo "${bundle_id%.staging}.xpc.staging"
            ;;
        *)
            echo "${bundle_id}.xpc"
            ;;
    esac
}

stable_dev_app() {
    local product=$1
    echo "$DEV_APPS_DIR/$product.app"
}

is_recorder_app_running() {
    local recorder_app=$1
    local recorder_executable
    local pid
    local command
    recorder_executable="$recorder_app/Contents/MacOS/TalkieMeetingRecorder"

    while read -r pid; do
        [ -n "$pid" ] || continue
        command=$(ps -p "$pid" -o command= 2>/dev/null || true)
        if [ "$command" = "$recorder_executable" ] || [[ "$command" == "$recorder_executable "* ]]; then
            return 0
        fi
    done < <(pgrep -x TalkieMeetingRecorder 2>/dev/null || true)

    return 1
}

is_installed_recorder_running() {
    is_recorder_app_running "$(stable_dev_app "TalkieMeetingRecorder")"
}

cleanup_legacy_dev_app() {
    local product=$1
    local legacy_app="$LEGACY_DEV_APPS_DIR/$product.app"

    [ "$DEV_APPS_DIR" != "$LEGACY_DEV_APPS_DIR" ] || return 0

    if is_recorder_product "$product" && [ -d "$legacy_app" ] \
        && is_recorder_app_running "$legacy_app"; then
        echo -e "  ${YELLOW}Legacy recorder retained until the active meeting ends${NC}"
        return 0
    fi

    rm -rf "$legacy_app"
    rm -f "$LEGACY_DEV_APPS_DIR/.DS_Store"
    rmdir "$LEGACY_DEV_APPS_DIR" 2>/dev/null || true
}

is_nonprod_bundle_id() {
    local bundle_id=$1
    [[ "$bundle_id" == *.dev || "$bundle_id" == *.staging ]]
}

is_agent_product() {
    [ "$1" = "TalkieAgent" ]
}

is_capture_product() {
    [ "$1" = "TalkieAgent" ] || [ "$1" = "TalkieMeetingRecorder" ]
}

requires_stable_development_signature() {
    [ "$1" = "Talkie" ] || is_capture_product "$1"
}

expected_capture_bundle_id() {
    case $1 in
        Talkie) echo "${TALKIE_MAC_CORE_BUNDLE_ID_DEBUG:-}" ;;
        TalkieAgent) echo "${TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG:-}" ;;
        TalkieMeetingRecorder) echo "${TALKIE_MAC_RECORDER_BUNDLE_ID_DEBUG:-}" ;;
    esac
}

verify_recorder_entitlements() {
    local app_path=$1
    local extracted_entitlements
    extracted_entitlements=$(mktemp "${TMPDIR:-/tmp}/talkie-recorder-entitlements.XXXXXX")

    if ! codesign -d --entitlements :- "$app_path" > "$extracted_entitlements" 2>/dev/null; then
        rm -f "$extracted_entitlements"
        echo -e "  ${RED}TalkieMeetingRecorder entitlements could not be read${NC}"
        return 1
    fi

    if ! /usr/bin/python3 - "$extracted_entitlements" <<'PYEOF'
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
    then
        rm -f "$extracted_entitlements"
        echo -e "  ${RED}TalkieMeetingRecorder signed entitlements are invalid${NC}"
        return 1
    fi

    rm -f "$extracted_entitlements"
}

signing_requirement() {
    local app_path=$1
    codesign -d -r- "$app_path" 2>&1 | sed -n 's/^designated => //p'
}

satisfies_signing_requirement() {
    local app_path=$1
    local requirement=$2
    codesign --verify --strict -R="$requirement" "$app_path" >/dev/null 2>&1
}

require_capture_signing_config() {
    local product=$1
    local development_team="${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}"
    local identity="${TALKIE_CODE_SIGN_IDENTITY:-Apple Development}"

    if [ -z "$development_team" ]; then
        echo -e "  ${RED}$product requires a development signing team${NC}"
        echo "  Configure $GLOBAL_SIGNING_ENV_FILE or set TALKIE_SIGNING_ENV_FILE."
        return 1
    fi

    if ! security find-identity -v -p codesigning 2>/dev/null | grep -Fq "$identity"; then
        echo -e "  ${RED}$product signing identity is unavailable: $identity${NC}"
        echo "  Install the expected Apple Development certificate before rebuilding."
        return 1
    fi
}

verify_capture_signature() {
    local app_path=$1
    local expected_team="${2:-}"
    local product=$3
    local signature_details
    local signing_identifier
    local actual_team
    local requirement
    local bundle_id
    local expected_bundle_id

    if ! codesign --verify --deep --strict "$app_path" >/dev/null 2>&1; then
        echo -e "  ${RED}$product is not validly signed: $app_path${NC}"
        return 1
    fi

    signature_details=$(codesign -d --verbose=4 "$app_path" 2>&1)
    signing_identifier=$(printf '%s\n' "$signature_details" | sed -n 's/^Identifier=//p' | tail -n 1)
    actual_team=$(printf '%s\n' "$signature_details" | sed -n 's/^TeamIdentifier=//p' | tail -n 1)
    bundle_id=$(get_bundle_id "$app_path")
    expected_bundle_id=$(expected_capture_bundle_id "$product")
    requirement=$(signing_requirement "$app_path")

    if [ -z "$expected_bundle_id" ] || [ "$bundle_id" != "$expected_bundle_id" ]; then
        echo -e "  ${RED}$product bundle ID mismatch${NC}"
        echo "  Expected: ${expected_bundle_id:-configured debug ID}; actual: ${bundle_id:-none}"
        return 1
    fi

    if [ "$signing_identifier" != "$expected_bundle_id" ]; then
        echo -e "  ${RED}$product code-signing identifier mismatch${NC}"
        echo "  Expected: $expected_bundle_id; actual: ${signing_identifier:-none}"
        return 1
    fi

    if [ -z "$actual_team" ] || { [ -n "$expected_team" ] && [ "$actual_team" != "$expected_team" ]; }; then
        echo -e "  ${RED}$product signing team mismatch${NC}"
        echo "  Expected: ${expected_team:-a named team}; actual: ${actual_team:-none}"
        return 1
    fi

    if is_capture_product "$product" && ! printf '%s\n' "$signature_details" | grep -Fq '(runtime)'; then
        echo -e "  ${RED}$product signature is missing hardened runtime${NC}"
        return 1
    fi

    if [ -z "$requirement" ]; then
        echo -e "  ${RED}$product signature has no designated requirement${NC}"
        return 1
    fi

    if is_recorder_product "$product"; then
        verify_recorder_entitlements "$app_path" || return 1
    fi
}

validate_stable_capture_candidate() {
    local app_path=$1
    local product=$2
    local expected_team="${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}"
    local dest
    local incoming_requirement
    local installed_requirement

    requires_stable_development_signature "$product" || return 0
    verify_capture_signature "$app_path" "$expected_team" "$product" || return 1

    dest=$(stable_dev_app "$product")
    [ -d "$dest" ] || return 0
    [ "$app_path" != "$dest" ] || return 0

    if ! verify_capture_signature "$dest" "$expected_team" "$product" >/dev/null 2>&1; then
        echo -e "  ${YELLOW}Replacing invalid existing $product signature${NC}"
        return 0
    fi

    incoming_requirement=$(signing_requirement "$app_path")
    installed_requirement=$(signing_requirement "$dest")
    if [ "$incoming_requirement" != "$installed_requirement" ]; then
        if satisfies_signing_requirement "$app_path" "$installed_requirement" \
            && satisfies_signing_requirement "$dest" "$incoming_requirement"; then
            echo -e "  ${YELLOW}Migrating mutually compatible $product signing requirement${NC}"
        else
            echo -e "  ${RED}Refusing to replace $product with a different signing identity${NC}"
            echo "  This would invalidate macOS privacy grants. Resolve the identity change explicitly."
            return 1
        fi
    fi
}

verify_installed_recorder_companion() {
    local recorder_app
    recorder_app=$(stable_dev_app "TalkieMeetingRecorder")

    if [ ! -d "$recorder_app" ]; then
        echo -e "  ${RED}TalkieMeetingRecorder companion is not installed${NC}"
        echo "  Rebuild TalkieAgent once without -e."
        return 1
    fi

    verify_capture_signature \
        "$recorder_app" \
        "${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}" \
        "TalkieMeetingRecorder"
}

resolve_app_path() {
    local app=$1
    local product=$(get_product "$app")
    local local_app="$(product_build_directory "$product")/Build/Products/Debug/$product.app"
    local dev_app
    dev_app=$(stable_dev_app "$product")

    if $EXEC_ONLY; then
        [ -d "$dev_app" ] && echo "$dev_app" && return 0
        return 1
    fi

    echo "$local_app"
}

install_dev_app_if_needed() {
    local app_path=$1
    local product=$2
    local bundle_id=$3
    local dest
    local staged_dest
    local backup_dest

    RUNNABLE_APP_PATH="$app_path"

    is_nonprod_bundle_id "$bundle_id" || return 0

    dest=$(stable_dev_app "$product")
    cleanup_legacy_dev_app "$product"

    if is_recorder_product "$product" && [ -d "$dest" ] && is_installed_recorder_running; then
        echo -e "  ${YELLOW}Recorder install deferred: an active meeting is using the stable app${NC}"
        echo "  The new build remains at: $app_path"
        echo "  Run this build command again after the meeting ends."
        RECORDER_INSTALL_DEFERRED=true
        RUNNABLE_APP_PATH="$dest"
        return 0
    fi

    if [ "$app_path" = "$dest" ]; then
        if requires_stable_development_signature "$product"; then
            verify_capture_signature "$dest" "${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}" "$product" || return 1
        fi
        RUNNABLE_APP_PATH="$dest"
        write_dev_build_manifest "$product" "$app_path" "$dest" "$bundle_id"
        return 0
    fi

    echo -n "  Installing dev app... "
    mkdir -p "$DEV_APPS_DIR"
    staged_dest="$DEV_APPS_DIR/.$product.install.$$"
    backup_dest="$DEV_APPS_DIR/.$product.backup.$$"
    rm -rf "$staged_dest" "$backup_dest"
    /usr/bin/ditto "$app_path" "$staged_dest"
    if requires_stable_development_signature "$product"; then
        if ! verify_capture_signature "$staged_dest" "${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}" "$product"; then
            rm -rf "$staged_dest"
            return 1
        fi
    fi
    if [ -d "$dest" ]; then
        /bin/mv "$dest" "$backup_dest"
    fi
    if ! /bin/mv "$staged_dest" "$dest"; then
        [ ! -d "$backup_dest" ] || /bin/mv "$backup_dest" "$dest"
        return 1
    fi
    rm -rf "$backup_dest"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
        -f "$dest" >/dev/null 2>&1 || true
    RUNNABLE_APP_PATH="$dest"
    echo -e "${GREEN}done${NC}"
    echo "  Path: $dest"
    write_dev_build_manifest "$product" "$app_path" "$dest" "$bundle_id"
}

resolve_bun_executable() {
    if [ -n "${TALKIE_BUN_PATH:-}" ] && [ -x "$TALKIE_BUN_PATH" ]; then
        printf '%s\n' "$TALKIE_BUN_PATH"
        return 0
    fi

    if [ -x "$HOME/.bun/bin/bun" ]; then
        printf '%s\n' "$HOME/.bun/bin/bun"
        return 0
    fi

    command -v bun 2>/dev/null
}

prepare_talkie_server_runtime() {
    local runtime_parent
    local bun_path

    [ -f "$TALKIE_SERVER_SOURCE_DIR/src/server.ts" ] || {
        echo -e "  ${RED}TalkieServer source not found: $TALKIE_SERVER_SOURCE_DIR${NC}"
        return 1
    }

    bun_path=$(resolve_bun_executable || true)
    if [ -z "$bun_path" ]; then
        echo -e "  ${RED}Bun is required to prepare the TalkieServer runtime${NC}"
        return 1
    fi

    runtime_parent=$(dirname "$TALKIE_SERVER_RUNTIME_DIR")
    mkdir -p "$runtime_parent"
    STAGED_TALKIE_SERVER_RUNTIME="$runtime_parent/.TalkieServer.install.$$"
    rm -rf "$STAGED_TALKIE_SERVER_RUNTIME"
    mkdir -p "$STAGED_TALKIE_SERVER_RUNTIME"

    echo -n "  Preparing version-matched TalkieServer runtime... "
    /usr/bin/rsync -a \
        --exclude '.git' \
        --exclude '.env*' \
        --exclude 'node_modules' \
        --exclude '*.log' \
        "$TALKIE_SERVER_SOURCE_DIR/" \
        "$STAGED_TALKIE_SERVER_RUNTIME/"

    # TalkieAgent owns the bridge lifecycle. Dependency preparation must stay
    # passive even if a dependency introduces an install lifecycle script.
    if ! (
        cd "$STAGED_TALKIE_SERVER_RUNTIME"
        "$bun_path" install --frozen-lockfile --ignore-scripts >/dev/null
    ); then
        echo -e "${RED}failed${NC}"
        cleanup_staged_talkie_server_runtime
        STAGED_TALKIE_SERVER_RUNTIME=""
        return 1
    fi

    echo -e "${GREEN}done${NC}"
}

activate_talkie_server_runtime() {
    local runtime_parent
    local backup_runtime

    if [ -z "$STAGED_TALKIE_SERVER_RUNTIME" ] || [ ! -d "$STAGED_TALKIE_SERVER_RUNTIME" ]; then
        echo -e "  ${RED}Prepared TalkieServer runtime is missing${NC}"
        return 1
    fi

    runtime_parent=$(dirname "$TALKIE_SERVER_RUNTIME_DIR")
    backup_runtime="$runtime_parent/.TalkieServer.backup.$$"
    rm -rf "$backup_runtime"

    if [ -d "$TALKIE_SERVER_RUNTIME_DIR" ]; then
        /bin/mv "$TALKIE_SERVER_RUNTIME_DIR" "$backup_runtime"
    fi
    if ! /bin/mv "$STAGED_TALKIE_SERVER_RUNTIME" "$TALKIE_SERVER_RUNTIME_DIR"; then
        [ ! -d "$backup_runtime" ] || /bin/mv "$backup_runtime" "$TALKIE_SERVER_RUNTIME_DIR"
        return 1
    fi

    STAGED_TALKIE_SERVER_RUNTIME=""
    rm -rf "$backup_runtime"
}

verify_talkie_server_runtime() {
    if [ ! -f "$TALKIE_SERVER_RUNTIME_DIR/src/server.ts" ] \
        || [ ! -d "$TALKIE_SERVER_RUNTIME_DIR/node_modules" ]; then
        echo -e "  ${RED}No installed TalkieServer runtime found${NC}"
        echo "  Rebuild TalkieAgent once without -e."
        return 1
    fi
}

verify_talkie_agent_runtime() {
    local module_path="$TALKIE_AGENT_RUNTIME_HOME/node_modules/@openscout/agent-sessions/dist/index.js"
    local node_path

    [ -f "$module_path" ] || return 1
    node_path=$(command -v node 2>/dev/null || true)
    [ -n "$node_path" ] || return 1

    "$node_path" --input-type=module - "$module_path" <<'NODEEOF' >/dev/null
const modulePath = process.argv[2]
const required = [
  'SessionRegistry',
  'createCodexAdapter',
  'createClaudeCodeAdapter',
  'createOpencodeAdapter',
  'createPiAdapter',
  'createEchoAdapter',
]
const runtime = await import(`file://${modulePath}`)
if (required.some((name) => typeof runtime[name] === 'undefined')) process.exit(1)
NODEEOF
}

prepare_talkie_agent_runtime() {
    if verify_talkie_agent_runtime; then
        echo -e "  ${GREEN}Talkie Agent Runtime ready${NC}"
        return 0
    fi

    [ -f "$TALKIE_AGENT_RUNTIME_INSTALLER" ] || {
        echo -e "  ${RED}Talkie Agent Runtime installer not found: $TALKIE_AGENT_RUNTIME_INSTALLER${NC}"
        return 1
    }

    echo "  Hydrating managed Talkie Agent Runtime..."
    TALKIE_AGENT_RUNTIME_HOME="$TALKIE_AGENT_RUNTIME_HOME" \
        /bin/zsh "$TALKIE_AGENT_RUNTIME_INSTALLER" || return 1
    verify_talkie_agent_runtime || {
        echo -e "  ${RED}Talkie Agent Runtime failed verification${NC}"
        return 1
    }
}

quit_bundle_id() {
    local bundle_id=$1
    osascript -e "tell application id \"$bundle_id\" to quit" 2>/dev/null || true
}

bootout_label() {
    local label=$1
    /bin/launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
}

stop_talkie_app_family() {
    local product=$1
    local bundle_id
    local launch_label
    local bundle_ids=()
    local launch_labels=()
    local agent_bundle_id
    local agent_dev_bundle_id
    local agent_service_base
    local core_bundle_id
    local core_dev_bundle_id
    local dev_executable
    local legacy_dev_executable
    local build_executable
    local derived_executable_pattern

    case "$product" in
        TalkieAgent)
            agent_bundle_id="${TALKIE_MAC_AGENT_BUNDLE_ID:-to.talkie.app.agent}"
            agent_dev_bundle_id="${TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG:-to.talkie.agent.dev}"
            agent_service_base="${agent_dev_bundle_id%.dev}"
            bundle_ids+=(
                "$agent_bundle_id"
                "$agent_dev_bundle_id"
                "$agent_service_base.staging"
            )
            launch_labels+=(
                "$agent_service_base"
                "$agent_service_base.xpc"
                "$agent_dev_bundle_id"
                "$agent_service_base.xpc.dev"
                "$agent_service_base.staging"
                "$agent_service_base.xpc.staging"
                # Remove launch items left by builds that conflated the public
                # app identity with the launchd/XPC service namespace.
                "$agent_bundle_id"
                "$(get_xpc_service_name "$agent_bundle_id")"
            )
            ;;
        Talkie)
            core_bundle_id="${TALKIE_MAC_CORE_BUNDLE_ID:-to.talkie.app.mac}"
            core_dev_bundle_id="${TALKIE_MAC_CORE_BUNDLE_ID_DEBUG:-to.talkie.app.mac.dev}"
            bundle_ids+=(
                "$core_bundle_id"
                "$core_dev_bundle_id"
                "$core_bundle_id.staging"
            )
            for bundle_id in "${bundle_ids[@]}"; do
                launch_labels+=("$bundle_id" "$(get_xpc_service_name "$bundle_id")")
            done
            ;;
    esac

    dev_executable="$DEV_APPS_DIR/$product.app/Contents/MacOS/$product"
    legacy_dev_executable="$LEGACY_DEV_APPS_DIR/$product.app/Contents/MacOS/$product"
    build_executable="$(product_build_directory "$product")/Build/Products/Debug/$product.app/Contents/MacOS/$product"
    derived_executable_pattern="$HOME/Library/Developer/Xcode/DerivedData/.*/Build/Products/Debug/$product.app/Contents/MacOS/$product"

    echo -n "  Stopping conflicting $product instances... "
    for bundle_id in "${bundle_ids[@]}"; do
        quit_bundle_id "$bundle_id"
    done
    sleep 0.5
    for launch_label in "${launch_labels[@]}"; do
        bootout_label "$launch_label"
        rm -f "$HOME/Library/LaunchAgents/$launch_label.plist" \
            "/private/tmp/$launch_label.plist" \
            "/tmp/$launch_label.plist"
    done
    pkill -f "$dev_executable" 2>/dev/null || true
    pkill -f "$legacy_dev_executable" 2>/dev/null || true
    pkill -f "$build_executable" 2>/dev/null || true
    pkill -f "$derived_executable_pattern" 2>/dev/null || true
    echo -e "${GREEN}done${NC}"
}

dequarantine_app() {
    local app_path=$1

    [ -d "$app_path" ] || return 0

    echo -n "  Clearing quarantine... "
    /usr/bin/xattr -dr com.apple.quarantine "$app_path" 2>/dev/null || true
    echo -e "${GREEN}done${NC}"
}

sign_app_bundle() {
    local app=$1
    local app_path=$2
    local identity=$3
    local entitlements
    local resolved_entitlements=""
    local resolved_entitlement_values=""
    local codesign_args
    local root_codesign_args
    local development_team="${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}"
    local bundle_id
    local stable_capture_requirement=""

    [ -n "$identity" ] || return 0
    [ -d "$app_path" ] || return 0

    entitlements=$(get_entitlements "$app")
    bundle_id=$(get_bundle_id "$app_path")
    codesign_args=(--force --deep --sign "$identity")

    # The Agent and detached recorder own privacy-sensitive capture grants.
    # Keep their dev signatures stable and hardened so rebuilds preserve TCC.
    if is_capture_product "$(get_product "$app")"; then
        codesign_args+=(--options runtime)
        stable_capture_requirement="designated => identifier \"$bundle_id\" and anchor apple generic and certificate leaf[subject.OU] = \"$development_team\""
    fi

    if [ -f "$entitlements" ]; then
        local app_identifier="${TALKIE_APP_IDENTIFIER:-to.talkie.app}"

        if grep -Eq '\$\((AppIdentifierPrefix|TeamIdentifierPrefix)\)' "$entitlements" \
            && [ -z "$development_team" ]; then
            echo -e "${RED}failed${NC}"
            echo "  TALKIE_DEVELOPMENT_TEAM or TALKIE_TEAM_ID is required to resolve $entitlements"
            return 1
        fi
        resolved_entitlements=$(mktemp "${TMPDIR:-/tmp}/talkie-entitlements.XXXXXX")
        sed \
            -e "s|\$(AppIdentifierPrefix)|${development_team}.|g" \
            -e "s|\$(TeamIdentifierPrefix)|${development_team}.|g" \
            -e "s|\$(PRODUCT_BUNDLE_IDENTIFIER)|${bundle_id}|g" \
            -e "s|\$(TALKIE_APP_IDENTIFIER)|${app_identifier}|g" \
            "$entitlements" > "$resolved_entitlements"

        if ! resolved_entitlement_values=$(plutil -convert json -o - "$resolved_entitlements"); then
            echo -e "${RED}failed${NC}"
            echo "  Invalid entitlements plist: $entitlements"
            rm -f "$resolved_entitlements"
            return 1
        fi

        if grep -q '\$(' <<< "$resolved_entitlement_values"; then
            echo -e "${RED}failed${NC}"
            echo "  Unresolved build setting remains in $entitlements"
            rm -f "$resolved_entitlements"
            return 1
        fi

    fi

    echo -n "  Code signing bundle... "
    if [ -n "$resolved_entitlements" ]; then
        if ! codesign "${codesign_args[@]}" --entitlements "$resolved_entitlements" "$app_path" >/dev/null; then
            rm -f "$resolved_entitlements"
            return 1
        fi
    else
        codesign "${codesign_args[@]}" "$app_path" >/dev/null
    fi

    # Contents/Helpers/talkie-tools is a Bun-compiled binary (the agent
    # runtime and its agent-sessions adapters). --deep just gave it the app's entitlements; it needs its
    # own, with JIT, under hardened runtime. The outer signature below seals it.
    local helper_entitlements="$SCRIPT_DIR/TalkieAgent/EmbeddedTools/helper.entitlements"
    local resigned_helpers=0
    if [ -f "$app_path/Contents/Helpers/talkie-tools" ] && [ -f "$helper_entitlements" ]; then
        if ! codesign --force --sign "$identity" --options runtime \
            --entitlements "$helper_entitlements" "$app_path/Contents/Helpers/talkie-tools" >/dev/null; then
            [ -z "$resolved_entitlements" ] || rm -f "$resolved_entitlements"
            return 1
        fi
        resigned_helpers=1
    fi

    # Granite libraries need the same team identity without capture/JIT entitlements.
    # Re-sign them after --deep, then seal the app using the existing path below.
    local granite_library
    for granite_library in "$app_path/Contents/Frameworks/GraniteRuntime/"*.dylib; do
        [ -f "$granite_library" ] || continue
        codesign --force --sign "$identity" --options runtime "$granite_library" >/dev/null || return 1
        resigned_helpers=1
    done

    # --deep applies signing options to nested code too. Sign the full bundle
    # first, then replace only the outer capture-app signature with its stable
    # TCC requirement so debug dylibs retain their own identifiers.
    if [ -z "$stable_capture_requirement" ] && [ "$resigned_helpers" = "1" ]; then
        root_codesign_args=(--force --sign "$identity")
        if [ -n "$resolved_entitlements" ]; then
            root_codesign_args+=(--entitlements "$resolved_entitlements")
        fi
        if ! codesign "${root_codesign_args[@]}" "$app_path" >/dev/null; then
            [ -z "$resolved_entitlements" ] || rm -f "$resolved_entitlements"
            return 1
        fi
    fi
    if [ -n "$stable_capture_requirement" ]; then
        root_codesign_args=(--force --sign "$identity" --options runtime "-r=$stable_capture_requirement")
        if [ -n "$resolved_entitlements" ]; then
            root_codesign_args+=(--entitlements "$resolved_entitlements")
        fi
        if ! codesign "${root_codesign_args[@]}" "$app_path" >/dev/null; then
            [ -z "$resolved_entitlements" ] || rm -f "$resolved_entitlements"
            return 1
        fi
    fi

    [ -z "$resolved_entitlements" ] || rm -f "$resolved_entitlements"
    codesign --verify --deep --strict "$app_path" >/dev/null
    echo -e "${GREEN}done${NC}"
    if [ -n "$stable_capture_requirement" ]; then
        echo "  Requirement: $(signing_requirement "$app_path")"
    fi
}

# TalkieNetworkPorts.agentHTTP
AGENT_HTTP_PORT="${TALKIE_AGENT_HTTP_PORT:-19827}"
AGENT_IDLE_WAIT_SECONDS="${TALKIE_AGENT_IDLE_WAIT_SECONDS:-180}"

# True when every file in $1 exists in $2 with the same content. Files only in
# $2 (runtime output such as default.profraw) do not count. Checksums, not
# mtimes, and symlinks compare as links (bun workspaces loop under diff -r).
trees_match() {
    local source=$1
    local dest=$2
    shift 2
    [ -d "$dest" ] || return 1
    local changes
    changes=$(/usr/bin/rsync -rlcn --itemize-changes "$@" "$source/" "$dest/" 2>/dev/null) || return 1
    [ -z "$changes" ]
}

bundle_cdhash() {
    /usr/bin/codesign -dvvv "$1" 2>&1 | sed -n 's/^CDHash=//p'
}

# Every Agent restart costs a Parakeet reload, and a code change invalidates the
# CoreML/ANE compile cache (45-100s, sometimes deferred to the first dictation).
# Relaunching an identical bundle buys nothing, so skip it.
agent_build_is_already_running() {
    local app_path=$1
    local product=$2
    local dest
    dest=$(stable_dev_app "$product")

    [ "$app_path" != "$dest" ] || return 1
    [ -d "$dest" ] || return 1
    pgrep -f "$dest/Contents/MacOS/$product" >/dev/null 2>&1 || return 1
    # Xcode re-signs on every build, so the bytes always differ. The CDHash
    # covers the code, Info.plist and every resource and nested binary.
    local built_cdhash installed_cdhash
    built_cdhash=$(bundle_cdhash "$app_path")
    installed_cdhash=$(bundle_cdhash "$dest")
    [ -n "$built_cdhash" ] && [ "$built_cdhash" = "$installed_cdhash" ] || return 1

    # The Agent also supervises TalkieServer; a server change still needs the
    # swap. node_modules is pinned by the frozen lockfile, which is compared.
    if [ -n "$STAGED_TALKIE_SERVER_RUNTIME" ] && [ -d "$STAGED_TALKIE_SERVER_RUNTIME" ]; then
        trees_match "$STAGED_TALKIE_SERVER_RUNTIME" "$TALKIE_SERVER_RUNTIME_DIR" --exclude node_modules || return 1
        rm -rf "$STAGED_TALKIE_SERVER_RUNTIME"
        STAGED_TALKIE_SERVER_RUNTIME=""
    fi
}

# A restart mid-dictation loses the take. Wait for the Agent to report idle.
# Agents built before /health carried "dictation" report nothing: proceed.
wait_for_agent_idle() {
    local waited=0
    local phase
    while [ "$waited" -lt "$AGENT_IDLE_WAIT_SECONDS" ]; do
        phase=$(curl -s -m 2 "http://127.0.0.1:$AGENT_HTTP_PORT/agent/health" 2>/dev/null \
            | sed -n 's/.*"dictation":"\([a-z]*\)".*/\1/p')
        if [ -z "$phase" ] || [ "$phase" = "idle" ]; then
            [ "$waited" -gt 0 ] && echo -e "${GREEN}idle${NC}"
            return 0
        fi
        [ "$waited" -eq 0 ] && echo -n "  Waiting for dictation to finish ($phase)... "
        sleep 1
        waited=$((waited + 1))
    done
    echo -e "${YELLOW}still $phase after ${AGENT_IDLE_WAIT_SECONDS}s, restarting anyway${NC}"
}

stop_conflicting_instances() {
    local app=$1

    case "$app" in
        TalkieAgent|live)
            stop_talkie_app_family "TalkieAgent"
            ;;
        Talkie|core|code)
            stop_talkie_app_family "Talkie"
            ;;
    esac
}

launch_dev_agent_via_launchctl() {
    local app_path=$1
    local executable_name=$2
    local bundle_id=$3
    local xpc_service
    xpc_service=$(get_xpc_service_name "$bundle_id")
    local executable_path="$app_path/Contents/MacOS/$executable_name"
    local plist_path="$HOME/Library/LaunchAgents/$bundle_id.plist"
    local app_manifest_path
    local version
    local build
    app_manifest_path=$(dev_app_manifest_path "$executable_name")
    version=$(get_bundle_short_version "$app_path")
    build=$(get_bundle_build_version "$app_path")

    mkdir -p "$HOME/Library/LaunchAgents"
    bootout_label "$bundle_id"
    rm -f "$plist_path"

    /usr/bin/python3 - "$plist_path" "$bundle_id" "$executable_path" "$xpc_service" "$app_manifest_path" "$executable_name" "$version" "$build" "$app_path" "$TALKIE_SERVER_RUNTIME_DIR" <<'PYEOF'
import json, os, plistlib, sys
(
    plist_path,
    bundle_id,
    executable_path,
    xpc_service,
    app_manifest_path,
    product,
    version,
    build,
    app_path,
    server_runtime_dir,
) = sys.argv[1:11]

manifest = {}
if os.path.exists(app_manifest_path):
    try:
        with open(app_manifest_path) as f:
            manifest = json.load(f)
        if not isinstance(manifest, dict):
            manifest = {}
    except Exception:
        manifest = {}

if not manifest:
    manifest = {
        "schemaVersion": 1,
        "product": product,
        "bundleIdentifier": bundle_id,
        "version": version,
        "build": build,
        "installedPath": app_path,
    }

def plist_safe(value):
    if isinstance(value, dict):
        return {
            key: plist_safe(item)
            for key, item in value.items()
            if item is not None
        }
    if isinstance(value, list):
        return [plist_safe(item) for item in value if item is not None]
    return value

manifest = plist_safe(manifest)

plist = {
    "Label": bundle_id,
    "ProgramArguments": [executable_path],
    "MachServices": {xpc_service: True},
    "RunAtLoad": True,
    "KeepAlive": False,
    "LimitLoadToSessionType": "Aqua",
    "WorkingDirectory": server_runtime_dir,
    "EnvironmentVariables": {
        "TALKIE_SERVER_SOURCE_PATH": server_runtime_dir,
    },
    "StandardOutPath": f"/tmp/{bundle_id}.stdout.log",
    "StandardErrorPath": f"/tmp/{bundle_id}.stderr.log",
    "TalkieDevManifest": manifest,
}

with open(plist_path, "wb") as f:
    plistlib.dump(plist, f, sort_keys=False)
PYEOF

    /bin/launchctl bootstrap "gui/$(id -u)" "$plist_path" >/dev/null 2>&1 || true
    /bin/launchctl kickstart "gui/$(id -u)/$bundle_id" >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        /bin/launchctl print "gui/$(id -u)/$bundle_id" >/dev/null 2>&1 && return 0
        sleep 0.1
    done
    return 1
}

launch_app() {
    local app=$1
    local app_path=$2
    local product=$(get_product "$app")
    local bundle_id
    bundle_id=$(get_bundle_id "$app_path")

    if [ "$product" = "TalkieAgent" ] && [[ "$bundle_id" == *.dev || "$bundle_id" == *.staging ]]; then
        echo -n "  Launching via launchctl... "
        if launch_dev_agent_via_launchctl "$app_path" "$product" "$bundle_id"; then
            echo -e "${GREEN}done${NC}"
        else
            echo -e "${RED}failed${NC}"
            return 1
        fi
        return 0
    fi

    echo -n "  Launching... "
    open "$app_path"
    echo -e "${GREEN}done${NC}"
}

# Parse arguments
APPS_TO_BUILD=""
for arg in "$@"; do
    case $arg in
        --no-launch)
            NO_LAUNCH=true
            ;;
        --clean)
            CLEAN=true
            ;;
        --verbose)
            VERBOSE=true
            ;;
        --debug|-d)
            DEBUG_MODE=true
            ;;
        -e|--exec-only)
            EXEC_ONLY=true
            ;;
        --list|-l)
            echo "Available apps:"
            echo "  TalkieAgent  - menu bar transcription agent"
            echo "  TalkieMeetingRecorder - detached meeting capture helper"
            echo "  Talkie       - main app with workflows"
            echo ""
            echo "Usage: ./run.sh [apps...] [options]"
            echo "  ./run.sh TalkieAgent       Build and run TalkieAgent"
            echo "  ./run.sh TalkieAgent Talkie"
            echo "                            Build multiple apps"
            echo "  ./run.sh all               Build all apps"
            echo ""
            echo "Options:"
            echo "  -e            Run stable dev install (no build)"
            echo "  --no-launch   Build only"
            echo "  --clean       Clean build"
            echo "  --verbose     Full output"
            echo "  --debug, -d   Print PID and attach Xcode debugger"
            echo ""
            echo "Dev apps install to: ${DEV_APPS_DIR/#$HOME/~}"
            echo "Run environment: $RUN_ENV"
            exit 0
            ;;
        --help|-h)
            echo "Talkie Build Script"
            echo ""
            echo "Usage: ./run.sh [apps...] [options]"
            echo ""
            echo "Apps: TalkieMeetingRecorder, TalkieAgent, Talkie, all"
            echo ""
            echo "Options:"
            echo "  -e            Run stable dev install (no rebuild)"
            echo "  --no-launch   Build only, don't launch"
            echo "  --clean       Clean before building"
            echo "  --verbose     Show full build output"
            echo "  --debug, -d   Print PID and attach Xcode debugger"
            echo "  --list, -l    List available apps"
            echo "  --help, -h    Show this help"
            echo ""
            echo "Dev apps install to: ${DEV_APPS_DIR/#$HOME/~}"
            echo "Run environment: $RUN_ENV"
            exit 0
            ;;
        all)
            APPS_TO_BUILD="$AVAILABLE_APPS"
            ;;
        *)
            if normalized_app=$(normalize_app "$arg"); then
                APPS_TO_BUILD="$APPS_TO_BUILD $normalized_app"
            else
                echo -e "${RED}Unknown app or option: $arg${NC}"
                echo "Run './run.sh --list' to see available apps"
                exit 1
            fi
            ;;
    esac
done

# Default to TalkieAgent if no app specified
if [ -z "$APPS_TO_BUILD" ]; then
    echo -e "${YELLOW}No app specified, defaulting to 'TalkieAgent'${NC}"
    echo "Run './run.sh --list' for options"
    echo ""
    APPS_TO_BUILD="TalkieAgent"
fi

# Trim leading space
APPS_TO_BUILD=$(echo $APPS_TO_BUILD | xargs)

# The Agent launches the recorder as a sibling app. Build and install the
# companion first so a later exec-only relaunch cannot start an Agent that is
# incapable of recording a meeting.
if ! $EXEC_ONLY && [[ " $APPS_TO_BUILD " == *" TalkieAgent "* ]]; then
    ORDERED_APPS=""
    for requested_app in $APPS_TO_BUILD; do
        [ "$requested_app" = "TalkieMeetingRecorder" ] || ORDERED_APPS="$ORDERED_APPS $requested_app"
    done
    APPS_TO_BUILD="TalkieMeetingRecorder${ORDERED_APPS}"
fi

# Build output filter
build_filter() {
    if $VERBOSE; then
        cat
    else
        grep -E "(error:|warning:|BUILD|Compiling|Linking|RegisterWithLaunchServices|builtin-lsregisterurl)" || true
    fi
}

# Build an app using the workspace
build_app() {
    local app=$1
    local scheme=$(get_scheme "$app")
    local project=$(get_project "$app")
    local product=$(get_product "$app")
    local build_dir="$(product_build_directory "$product")"
    local app_path

    # Deferral applies only to the recorder invocation that detected an active
    # meeting. Do not leak it into a following Agent/Talkie build.
    RECORDER_INSTALL_DEFERRED=false

    echo -e "${CYAN}━━━ $product ━━━${NC}"

    if requires_stable_development_signature "$product" && ! $EXEC_ONLY; then
        require_capture_signing_config "$product" || return 1
    fi

    # Check if exec-only mode
    if $EXEC_ONLY; then
        app_path=$(resolve_app_path "$app") || true
        if [ -z "$app_path" ] || [ ! -d "$app_path" ]; then
            echo -e "  ${RED}No runnable build found for $product${NC}"
            echo "  Run without -e to build first."
            return 1
        fi
        echo -e "  ${GREEN}Using stable dev install${NC}"
        echo "  Path: $app_path"
    else
        # Clean if requested
        if $CLEAN; then
            echo -n "  Cleaning... "
            rm -rf "$build_dir"
            echo -e "${GREEN}done${NC}"
        fi

        # Build using workspace
        echo "  Building..."
        local build_result=0
        local development_team="${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}"
        local code_sign_identity="${TALKIE_CODE_SIGN_IDENTITY:-Apple Development}"
        local xcodebuild_args=()

        if [ -d "$WORKSPACE" ]; then
            xcodebuild_args+=(-workspace "$WORKSPACE")
        else
            if [ ! -d "$project" ]; then
                echo -e "  ${RED}Build project not found for $product: $project${NC}"
                return 1
            fi
            xcodebuild_args+=(-project "$project")
        fi

        xcodebuild_args+=(
            -scheme "$scheme"
            -configuration Debug
            -destination "platform=macOS"
            -derivedDataPath "$build_dir"
        )

        # The companion ships without embedded shells or shell-home scaffolding.
        # Keep the optional developer surface behind an explicit compile-time opt-in.
        if [ "$product" = "Talkie" ] && [ "${TALKIE_WITH_EMBEDDED_TERMINAL:-0}" = "1" ]; then
            xcodebuild_args+=('SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) TALKIE_WITH_EMBEDDED_TERMINAL')
        fi
        if [ -n "${TALKIE_SOURCE_PACKAGES_DIR:-}" ]; then
            xcodebuild_args+=(-clonedSourcePackagesDirPath "$TALKIE_SOURCE_PACKAGES_DIR")
        fi
        if [ "${TALKIE_VOX_TEST_BUILD:-0}" = "1" ]; then
            xcodebuild_args+=(
                "TALKIE_DISPLAY_NAME=$product Vox Test"
                "INFOPLIST_KEY_CFBundleDisplayName=$product Vox Test"
                "TALKIE_MAC_CORE_BUNDLE_ID_DEBUG=$TALKIE_MAC_CORE_BUNDLE_ID_DEBUG"
                "TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG=$TALKIE_MAC_AGENT_BUNDLE_ID_DEBUG"
                "TALKIE_MAC_RECORDER_BUNDLE_ID_DEBUG=$TALKIE_MAC_RECORDER_BUNDLE_ID_DEBUG"
            )
            if is_agent_product "$product"; then
                xcodebuild_args+=(URL_SCHEME=talkieagent-vox-dev)
            else
                xcodebuild_args+=(URL_SCHEME=talkie-vox-dev)
            fi
        fi

        if [ -n "$development_team" ]; then
            echo "  Signing: post-build $code_sign_identity ($development_team)"
        else
            echo "  Signing: disabled"
        fi

        xcodebuild_args+=(
            "CODE_SIGNING_ALLOWED=NO"
            "CODE_SIGNING_REQUIRED=NO"
            "CODE_SIGN_IDENTITY="
        )

        if $VERBOSE; then
            xcodebuild "${xcodebuild_args[@]}" build 2>&1 || build_result=$?
        else
            xcodebuild "${xcodebuild_args[@]}" build 2>&1 | build_filter
            build_result=${PIPESTATUS[0]}
        fi

        if [ $build_result -ne 0 ]; then
            echo -e "  ${RED}Build FAILED${NC}"
            return 1
        fi

        echo -e "  ${GREEN}Build SUCCEEDED${NC}"
        app_path="$build_dir/Build/Products/Debug/$product.app"
        record_last_build "$product" "$app_path"
    fi

    if ! $EXEC_ONLY && [ "$product" = "TalkieAgent" ]; then
        local granite_runtime="${TALKIE_GRANITE_RUNTIME_DIR:-$HOME/Library/Caches/codex-builds/talkie-granite/4d7c1ccefd39e5a9ea36cca5f8fefc6dcc14b99b/macos26-arm64/runtime}"
        if [ -f "$granite_runtime/runtime.json" ]; then
            python3 "$ROOT_DIR/tools/native/granite_runtime.py" embed --runtime "$granite_runtime" --app "$app_path" || return 1
        elif [ "${TALKIE_GRANITE_RUNTIME_REQUIRED:-0}" = "1" ] || [ -n "${TALKIE_GRANITE_RUNTIME_DIR:-}" ]; then
            echo "  Granite runtime missing. Build it with tools/native/granite_runtime.py build --source <pinned-checkout>."
            return 1
        else
            python3 "$ROOT_DIR/tools/native/granite_runtime.py" clear-embedded --app "$app_path" || return 1
            echo "  Granite runtime not prepared; existing ASR providers remain available."
        fi
    fi

    if ! $EXEC_ONLY && [ -n "${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}" ]; then
        # Re-signing TalkieAgent with `--sign "Apple Development"` rewrites the
        # designated requirement from team OU to the leaf CN, which then cannot
        # replace the installed Agent without resetting TCC. Keep the Xcode
        # signature when it already verifies for this team.
        if requires_stable_development_signature "$product" \
            && verify_capture_signature "$app_path" "${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}" "$product" >/dev/null 2>&1; then
            echo "  Keeping Xcode signature"
        else
            sign_app_bundle "$app" "$app_path" "${TALKIE_CODE_SIGN_IDENTITY:-Apple Development}" || return 1
        fi
    fi

    local bundle_id
    bundle_id=$(get_bundle_id "$app_path")
    validate_stable_capture_candidate "$app_path" "$product" || return 1

    if $NO_LAUNCH; then
        echo "  Build-only: leaving installed apps and running processes unchanged"
        echo ""
        return 0
    fi

    if is_agent_product "$product"; then
        verify_installed_recorder_companion || return 1
        if $EXEC_ONLY; then
            verify_talkie_server_runtime || return 1
            verify_talkie_agent_runtime || return 1
        else
            prepare_talkie_server_runtime || return 1
            prepare_talkie_agent_runtime || return 1
        fi
    fi

    if is_agent_product "$product"; then
        if ! $EXEC_ONLY && agent_build_is_already_running "$app_path" "$product"; then
            echo -e "  ${GREEN}Unchanged build is already running; not restarting${NC}"
            echo ""
            return 0
        fi
        wait_for_agent_idle
    fi

    # Do not interrupt the running app until the replacement has built and its
    # signing identity has been proven safe for existing macOS privacy grants.
    stop_conflicting_instances "$app"

    install_dev_app_if_needed "$app_path" "$product" "$bundle_id" || return 1
    app_path="$RUNNABLE_APP_PATH"

    if is_agent_product "$product" && ! $EXEC_ONLY; then
        activate_talkie_server_runtime || return 1
    fi

    if [ -n "${TALKIE_DEVELOPMENT_TEAM:-${TALKIE_TEAM_ID:-}}" ]; then
        codesign --verify --deep --strict "$app_path" >/dev/null || return 1
    fi

    if ! $RECORDER_INSTALL_DEFERRED; then
        dequarantine_app "$app_path"
    fi

    # Launch. The meeting recorder is spawn-per-session (TalkieAgent launches
    # it when a recording starts) — installing it beside the agent is the whole
    # job, and a rebuild must never touch a recorder that is mid-meeting.
    if is_recorder_product "$product"; then
        if $RECORDER_INSTALL_DEFERRED; then
            echo -e "  ${YELLOW}Existing recorder retained until the active meeting ends${NC}"
        else
            echo -e "  ${GREEN}Installed (spawned by TalkieAgent per session; not launched)${NC}"
        fi
    elif ! $NO_LAUNCH; then
        launch_app "$app" "$app_path" || return 1

        # Debug mode: show PID and attach debugger
        if $DEBUG_MODE; then
            attach_xcode_debugger "$product" "$app_path"
        fi
    fi

    echo ""
    return 0
}

# Attach Xcode debugger to app
attach_xcode_debugger() {
    local app_name=$1
    local app_path=$2

    echo ""
    echo -e "${YELLOW}━━━ DEBUG MODE ━━━${NC}"

    # Wait for app to launch
    sleep 2

    # Get PID
    local pid=$(pgrep -x "$app_name" | head -1)
    if [ -z "$pid" ]; then
        pid=$(pgrep -f "$app_name.app/Contents/MacOS/$app_name" | head -1)
    fi
    if [ -z "$pid" ]; then
        pid=$(pgrep -f "$app_path" | head -1)
    fi

    if [ -z "$pid" ]; then
        echo -e "  ${RED}⚠️  Could not find $app_name process${NC}"
        echo -e "  ${YELLOW}Searching for: $app_name${NC}"
        return 1
    fi

    echo -e "  📱 App: ${CYAN}$app_name${NC}"
    echo -e "  🔢 PID: ${CYAN}$pid${NC}"
    echo ""
    echo -e "  To attach debugger in Xcode:"
    echo -e "  ${CYAN}Debug → Attach to Process by PID or Name → $pid${NC}"
    echo ""
}

# Main
echo -e "${BLUE}Talkie Build Script${NC}"
echo "Apps: $APPS_TO_BUILD"
echo ""

FAILED=""
for app in $APPS_TO_BUILD; do
    if ! build_app "$app"; then
        FAILED="$FAILED $app"
    fi
done

# Summary
if [ -n "$FAILED" ]; then
    echo -e "${RED}Failed:$FAILED${NC}"
    exit 1
else
    echo -e "${GREEN}All builds succeeded!${NC}"
fi
