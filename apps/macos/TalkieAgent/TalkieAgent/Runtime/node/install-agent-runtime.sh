#!/bin/zsh
set -euo pipefail

# Hydrates the agent session library the Node dispatcher imports.
#
# The dispatcher needs SessionRegistry plus the create*Adapter factories.
# Only @openscout/agent-sessions exports those: @openscout/scout is CLI-only
# (bin/scout, bin/openscout-runtime, no library exports) and
# @openscout/protocol carries the typed contracts without the runtime
# adapters. The deprecation notice on agent-sessions points CLI consumers at
# scout; integrators like this dispatcher still import from here.
#
# Installing into RUNTIME_HOME is what makes the runtime workspace-independent:
# index.mjs probes $RUNTIME_HOME/node_modules first, before it falls back to
# guessing a source checkout from its own directory.

RUNTIME_HOME="${TALKIE_AGENT_RUNTIME_HOME:-$HOME/.talkie/agent-runtime}"
RUNTIME_PACKAGE="${TALKIE_AGENT_RUNTIME_PACKAGE:-@openscout/agent-sessions@0.2.78}"
MODULE_PATH="$RUNTIME_HOME/node_modules/@openscout/agent-sessions/dist/index.js"

if ! command -v npm >/dev/null 2>&1; then
  printf '[TalkieAgent] npm is required to install %s.\n' "$RUNTIME_PACKAGE" >&2
  printf '[TalkieAgent] Install Node.js/npm first, then rerun this command.\n' >&2
  exit 1
fi

mkdir -p "$RUNTIME_HOME"

printf '[TalkieAgent] Installing %s into %s\n' "$RUNTIME_PACKAGE" "$RUNTIME_HOME"
npm install \
  --ignore-scripts \
  --no-audit \
  --no-fund \
  --prefix "$RUNTIME_HOME" \
  "$RUNTIME_PACKAGE"

if [[ ! -f "$MODULE_PATH" ]]; then
  printf '[TalkieAgent] Install finished, but %s was not found.\n' "$MODULE_PATH" >&2
  exit 1
fi

# A present file is not a working runtime. Verify the dispatcher's imports
# resolve, so a package reshuffle fails here instead of at the first dictation.
NODE_BIN="$(command -v node || true)"
if [[ -n "$NODE_BIN" ]]; then
  "$NODE_BIN" --input-type=module -e "
    const required = ['SessionRegistry', 'createCodexAdapter', 'createClaudeCodeAdapter', 'createOpencodeAdapter', 'createPiAdapter', 'createEchoAdapter'];
    const mod = await import('file://$MODULE_PATH');
    const missing = required.filter((name) => typeof mod[name] === 'undefined');
    if (missing.length > 0) {
      console.error('[TalkieAgent] Missing exports: ' + missing.join(', '));
      process.exit(1);
    }
    console.log('[TalkieAgent] Verified ' + required.length + ' dispatcher exports.');
  "
else
  printf '[TalkieAgent] node not on PATH; skipped export verification.\n' >&2
fi

printf '[TalkieAgent] Talkie Agent Runtime ready.\n'
printf '[TalkieAgent] Module: %s\n' "$MODULE_PATH"
