# T1 — MCP observability: `talkie_stats` + `talkie_status`

**Owns**: `packages/npm/cli/src/mcp/observability.ts` (+ one import/register line in `commands/mcp.ts`).

## Why
Agents should be able to ask "what's in this library, is the pipeline healthy, what's stuck?" before acting. The CLI already answers this (`talkie stats`, `talkie status`); MCP cannot.

## Build
`export function registerObservabilityTools(server: McpServer, ctx: McpContext): void` registering:

### `talkie_stats`
- No required args. Optional `{ since?: string }` (ISO date) to scope.
- Port the aggregation logic from `packages/npm/cli/src/commands/stats.ts` — read that file first and mirror its output shape (counts by type, durations, words, recent activity). Extract shared logic into exported functions in stats.ts and import them; do NOT copy-paste query bodies.
- All counts derive from queries. No literals.

### `talkie_status`
- No args. Returns: resolved db path, total object count, counts by transcription status, pending/failed transcription count, latest object timestamp, schema/user_version if the CLI status verb reports it.
- Read `packages/npm/cli/src/commands/app.ts` (and wherever `.command("status")` / `.command("doctor")` / `.command("pending")` live — grep for them) and mirror what the richest of those reports, minus anything requiring a live process probe (that arrives with T4; leave a `// TLK-040 TODO(T4)` where a health probe would slot in).

## Accept
- Smoke test (README) lists both tools and `talkie_stats` returns non-zero counts against the dev DB.
- `bun test` passes. If you extracted functions from stats.ts, `talkie stats` CLI output is byte-identical to before (verify by running it before/after and diffing).
