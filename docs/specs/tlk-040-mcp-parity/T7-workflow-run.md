# T7 — Run workflow via gateway: MCP + CLI  **(needs T4 on branch)**

**Owns**: `packages/npm/cli/src/mcp/workflows-run.ts`; a `run` subcommand added in `commands/workflows.ts`.

## Discover first
Read `apps/macos/TalkieServer/src/workflows/index.ts` — the `/workflows/run` handler: exact request payload (workflow id? object id? params?), response shape (sync result vs run id to poll), auth. Also how `run-pass` CLI verb (grep `.command("run-pass")`) relates — reuse its plumbing if it already posts to the gateway.

## Build
- CLI: `talkie workflows run <workflowId> --object <objectIdPrefix> [--json]` — resolve object prefix via `findByIdPrefix`, POST via T4 `serviceRequest("gateway", ...)`, print run id/result.
- MCP: `talkie_run_workflow { workflowId, objectId, params? }` — same call; if the gateway returns a run id, include a next-step note pointing at `talkie_workflow_runs` (T2) for polling.

## Accept
- With TalkieServer running: run a real (harmless) workflow against a real object; show the run then appears in `workflow_runs` (via sqlite3 or T2's tool). If no harmless workflow exists, use whatever dry-run the handler supports and say so in the commit body.
- Smoke test lists the tool; gateway-down returns structured hint error. `bun test` passes.
