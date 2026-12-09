// The agent runtime as one compiled binary.
//
// TalkieAgent ships this as Contents/Helpers/talkie-tools. `talkie-tools
// agent-runtime` is the runtime dispatcher (Runtime/node/index.mjs) with
// @openscout/agent-sessions compiled in, which drives Claude Code, Codex and
// the other harnesses directly. Bun's runtime is inside the binary, so the
// Mac needs no Node, npm or Bun.
//
// Build: ./build.sh <output dir>

import pkg from './package.json' with { type: 'json' };

const tool = process.argv[2];
process.argv.splice(2, 1);

globalThis.__talkieEmbeddedTools = {
  version: pkg.version,
  agentSessionsVersion: pkg.dependencies['@openscout/agent-sessions'],
  executable: process.execPath,
};

switch (tool) {
  case 'agent-runtime':
    globalThis.__talkieEmbeddedTools.agentSessions = await import('./node_modules/@openscout/agent-sessions/dist/index.js');
    await import('../TalkieAgent/Runtime/node/index.mjs');
    break;
  case '--version':
  case 'version':
    process.stdout.write(`${JSON.stringify(globalThis.__talkieEmbeddedTools)}\n`);
    break;
  default:
    process.stderr.write('Usage: talkie-tools <agent-runtime|version> [args]\n');
    process.exit(64);
}
