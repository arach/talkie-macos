#!/bin/bash
# Local release build. Never dispatches Actions, tags, pushes, or publishes.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"

usage() {
    cat <<'EOF'
Usage: ./packaging/macos/release.sh <X.Y.Z> [--skip-ci] [--dry-run] [--yes]

Build a signed, notarized, verified DMG locally (no hosted runner minutes).
  --skip-ci  Skip the separate unsigned macOS smoke builds only.
             Release build, signing, notarization and verification still run.
  --dry-run  Print the plan without loading credentials or running commands.
  --yes      Build without the interactive confirmation.
EOF
}

VERSION=""
SKIP_CI=0
DRY_RUN=0
ASSUME_YES=0
while [ "$#" -gt 0 ]; do
    case "$1" in
        --skip-ci) SKIP_CI=1 ;;
        --dry-run) DRY_RUN=1 ;;
        --yes) ASSUME_YES=1 ;;
        --help|-h) usage; exit 0 ;;
        -*) echo "Unknown option: $1" >&2; usage >&2; exit 64 ;;
        *)
            if [ -n "$VERSION" ]; then
                echo "Unexpected argument: $1" >&2
                exit 64
            fi
            VERSION="$1"
            ;;
    esac
    shift
done
if ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "A release version in X.Y.Z format is required." >&2
    usage >&2
    exit 64
fi

printf 'Local Talkie release %s\n' "$VERSION"
if [ "$SKIP_CI" -eq 1 ]; then
    echo "Local smoke builds: skipped by explicit --skip-ci."
else
    echo "Local smoke builds: scripts/ci/build-apple-smoke.sh macos"
fi
echo "Required: signing credential preflight; clean Release build; signing; notarization; stapling; DMG verification."
echo "Build: packaging/macos/build.sh --version $VERSION"
echo "Output: $SCRIPT_DIR/Talkie-for-Mac.dmg"
echo "The builder syncs version files in this checkout. Publication is a separate step."
if [ "$DRY_RUN" -eq 1 ]; then
    exit 0
fi

SIGNING_ENV_FILE="${TALKIE_SIGNING_ENV_FILE:-$ROOT_DIR/Config/signing.env}"
if [ -f "$SIGNING_ENV_FILE" ]; then
    set -a
    # shellcheck source=/dev/null
    . "$SIGNING_ENV_FILE"
    set +a
fi

# Development-only switches must never turn a release into an unverified build.
for flag in SKIP_NOTARIZE VERIFY_DMG_SKIP_NOTARIZATION SKIP_CLEAN; do
    if [ "${!flag:-0}" != "0" ]; then
        echo "Release mode rejects $flag. Unset it before releasing." >&2
        exit 1
    fi
done

if [ -z "${TALKIE_DEVELOPER_ID_APP:-}" ]; then
    echo "TALKIE_DEVELOPER_ID_APP is required; configure TALKIE_SIGNING_ENV_FILE." >&2
    exit 1
fi
if ! security find-identity -v -p codesigning | grep -F "$TALKIE_DEVELOPER_ID_APP" >/dev/null; then
    echo "Configured Developer ID Application certificate not found." >&2
    exit 1
fi
NOTARY_PROFILE="${TALKIE_NOTARY_PROFILE:-notarytool}"
if ! xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
    echo "Notarization credentials not configured for $NOTARY_PROFILE." >&2
    exit 1
fi

if [ "$ASSUME_YES" -ne 1 ]; then
    read -r -p "Build and notarize Talkie $VERSION locally? [y/N] " reply
    case "$reply" in
        y|Y|yes|YES) ;;
        *) echo "Aborted."; exit 0 ;;
    esac
fi

cd "$ROOT_DIR"
if [ "$SKIP_CI" -eq 0 ]; then
    "$ROOT_DIR/scripts/ci/build-apple-smoke.sh" macos
fi

# The same builder runs in .github/workflows/release-mac.yml.
"$SCRIPT_DIR/build.sh" --version "$VERSION"
build_number="$(tr -d '[:space:]' < "$ROOT_DIR/BUILD_NUMBER")"
"$SCRIPT_DIR/verify-dmg.sh" "$SCRIPT_DIR/Talkie-for-Mac.dmg" "$VERSION" "$build_number"
codesign --verify --verbose "$SCRIPT_DIR/Talkie-for-Mac.dmg"
spctl --assess --type open --context context:primary-signature --verbose "$SCRIPT_DIR/Talkie-for-Mac.dmg"
echo "Verified release DMG: $SCRIPT_DIR/Talkie-for-Mac.dmg"
