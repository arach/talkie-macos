#!/usr/bin/env bash
set -euo pipefail

VENDOR_DIR="$(cd "$(dirname "$0")" && pwd)"
HUDSON_REVISION="57e71397163a097c8507a008426bfb5da6fed47b"
SOURCE_SHA256="e31a94df7172348f4a38a5dcfdfc1f79dcc3503b419bfa7080fe94526493fb0f"
ARCHIVE_NAME="hudsonkit-0.4.0-57e71397.tgz"
BUILD_PARENT="${TALKIE_VENDOR_BUILD_ROOT:-${TMPDIR:-/tmp}}"
mkdir -p "$BUILD_PARENT"
BUILD_DIR="$(mktemp -d "$BUILD_PARENT/talkie-hudsonkit.XXXXXX")"
trap 'rm -rf -- "$BUILD_DIR"' EXIT

curl --fail --location --silent --show-error \
  "https://codeload.github.com/hudsonkit/hudson/tar.gz/$HUDSON_REVISION" \
  --output "$BUILD_DIR/source.tar.gz"
printf '%s  %s\n' "$SOURCE_SHA256" "$BUILD_DIR/source.tar.gz" | shasum -a 256 --check
mkdir "$BUILD_DIR/source"
tar -xzf "$BUILD_DIR/source.tar.gz" -C "$BUILD_DIR/source" --strip-components=1
cp -R "$BUILD_DIR/source/packages/web/hudsonkit" "$BUILD_DIR/package"
cd "$BUILD_DIR/package"
cp package.json "$BUILD_DIR/upstream-package.json"
# Upstream relies on workspace-provided type packages and optional peers for DTS.
# These locked build inputs supply them without changing upstream runtime source.
cp "$VENDOR_DIR/hudsonkit-build/package.json" package.json
cp "$VENDOR_DIR/hudsonkit-build/bun.lock" bun.lock
bun install --frozen-lockfile --ignore-scripts
bun run build
cp "$BUILD_DIR/upstream-package.json" package.json
bun run assert-dist
bun pm pack --ignore-scripts --quiet --filename "$ARCHIVE_NAME"
node bin/verify-pack.mjs "$ARCHIVE_NAME"
cp "$ARCHIVE_NAME" "$VENDOR_DIR/$ARCHIVE_NAME"
shasum -a 256 "$VENDOR_DIR/$ARCHIVE_NAME"
