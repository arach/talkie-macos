#!/bin/bash
# Compiles the agent runtime, with @openscout/agent-sessions, into one
# standalone binary and stages it as talkie-tools in the given directory.
#
#   ./build.sh <output dir>          e.g. TalkieAgent.app/Contents/Helpers
#
# Needs Bun on the build machine only. The output runs on a Mac without Node,
# npm or Bun. Versions are pinned in package.json and bun.lock. After bumping
# @openscout/scout (a dev dependency), run `bun sync-runtime-catalog.mjs` to
# refresh the model catalog the runtime ships with.
#
# Signing: when CODE_SIGN_IDENTITY_FOR_HELPERS is set, the binary is signed
# with hardened runtime and helper.entitlements (Bun's JIT needs them).
# run.sh and release packaging re-sign it the same way after any --deep pass.
set -euo pipefail

TOOLS_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_DIR="${1:?usage: build.sh <output dir>}"

if [ -n "${TALKIE_BUN_PATH:-}" ] && [ -x "${TALKIE_BUN_PATH}" ]; then
    BUN="${TALKIE_BUN_PATH}"
elif [ -x "${HOME}/.bun/bin/bun" ]; then
    BUN="${HOME}/.bun/bin/bun"
else
    BUN="$(command -v bun || true)"
fi
if [ -z "${BUN}" ] || [ ! -x "${BUN}" ]; then
    echo "error: building TalkieAgent's agent runtime needs Bun. Set TALKIE_BUN_PATH or install Bun." >&2
    exit 1
fi

cd "$TOOLS_DIR"
if [ ! -f node_modules/@openscout/agent-sessions/dist/index.js ] \
    || [ bun.lock -nt node_modules/.bun-tag ]; then
    "$BUN" install --frozen-lockfile
    touch node_modules/.bun-tag
fi

mkdir -p "$OUT_DIR"
STAGED="$OUT_DIR/.talkie-tools.$$"
trap 'rm -f "$STAGED"' EXIT

"$BUN" build --compile --minify entry.mjs --outfile "$STAGED" >/dev/null

# Smoke test before staging: the runtime must start and answer in the binary.
"$STAGED" version >/dev/null
if ! printf '{"op":"runtimes"}\n' | "$STAGED" agent-runtime | grep -q '"ok":true'; then
    echo "error: compiled agent runtime did not answer" >&2
    exit 1
fi

if [ -n "${CODE_SIGN_IDENTITY_FOR_HELPERS:-}" ]; then
    codesign --force --sign "$CODE_SIGN_IDENTITY_FOR_HELPERS" --options runtime \
        --entitlements "$TOOLS_DIR/helper.entitlements" "$STAGED" >/dev/null
fi

mv -f "$STAGED" "$OUT_DIR/talkie-tools"
# Builds before 2.6.4 shipped a `scout` symlink here; nothing calls it now.
rm -f "$OUT_DIR/scout"
echo "Embedded the agent runtime in $OUT_DIR"
