#!/usr/bin/env bash
# Resolve the public native dependency graph. Kept under the former bootstrap
# filename for callers; sibling checkouts and private credentials are no longer used.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_ROOT="${TALKIE_NATIVE_DERIVED_DATA_DIR:-$HOME/Library/Caches/codex-builds/talkie-native-dependencies}"

# Talkie supplies capture and uses model-free VoxClient through TalkieEngineCore.
# Exclude Hudson's unused embedded voice and terminal graphs during resolution.
export HUDSONKIT_WITH_VOICE=0
export HUDSONKIT_WITH_TERMINAL=0
export GIT_TERMINAL_PROMPT=0

mkdir -p "$DERIVED_ROOT"
for app in TalkieAgent Talkie; do
    echo "Resolving public packages for $app"
    xcodebuild -resolvePackageDependencies \
        -project "$ROOT_DIR/apps/macos/$app/$app.xcodeproj" \
        -scheme "$app" \
        -derivedDataPath "$DERIVED_ROOT/$app" \
        -clonedSourcePackagesDirPath "$DERIVED_ROOT/SourcePackages" \
        -scmProvider system
done

echo "Review Package.resolved changes before committing. Cache: $DERIVED_ROOT"
