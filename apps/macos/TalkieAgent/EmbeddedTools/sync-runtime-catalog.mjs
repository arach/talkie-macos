// Writes TalkieAgent/Runtime/node/runtime-catalog.json from the pinned Scout
// package: the harnesses Talkie can drive through agent sessions, the models
// each one takes, their defaults and the effort ladder. Readiness is left
// out; the agent runtime decides that on this Mac by finding the binary.
//
//   bun sync-runtime-catalog.mjs
//
// Run it after bumping @openscout/scout in package.json, and commit the result.

import { spawnSync } from 'node:child_process';
import { writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import pkg from './package.json' with { type: 'json' };

const here = dirname(fileURLToPath(import.meta.url));
const out = join(here, '..', 'TalkieAgent', 'Runtime', 'node', 'runtime-catalog.json');
// Scout harness id → agent-sessions adapter.
const adapters = { claude: 'claude-code', codex: 'codex', opencode: 'opencode', pi: 'pi' };

const result = spawnSync(process.execPath, [join(here, 'node_modules/@openscout/scout/dist/main.mjs'), '--json', 'runtimes'], {
  encoding: 'utf8',
  maxBuffer: 16 * 1024 * 1024,
});
if (result.status !== 0 && !result.stdout) {
  console.error(result.stderr);
  process.exit(1);
}
const capabilities = JSON.parse(result.stdout).runtimeCapabilities;
const keep = (ids) => (ids ?? []).filter((id) => id in adapters);

const catalog = {
  source: `@openscout/scout@${pkg.devDependencies['@openscout/scout']}`,
  catalogRevision: capabilities.catalogRevision,
  defaults: capabilities.defaults,
  defaultsByHarness: Object.fromEntries(Object.entries(capabilities.defaultsByHarness ?? {}).filter(([id]) => id in adapters)),
  harnesses: capabilities.harnesses
    .filter((harness) => harness.id in adapters)
    .map(({ id, name, label, description }) => ({ id, name, label, description, adapterType: adapters[id] })),
  models: capabilities.models
    .filter((model) => keep(model.harnesses).length > 0)
    .map((model) => ({ ...model, harnesses: keep(model.harnesses) })),
  efforts: capabilities.efforts
    .filter((effort) => keep(effort.harnesses).length > 0)
    .map((effort) => ({ ...effort, harnesses: keep(effort.harnesses) })),
};
writeFileSync(out, `${JSON.stringify(catalog, null, 2)}\n`);
console.log(`Wrote ${out} (${catalog.harnesses.length} harnesses, ${catalog.models.length} models, revision ${catalog.catalogRevision})`);
