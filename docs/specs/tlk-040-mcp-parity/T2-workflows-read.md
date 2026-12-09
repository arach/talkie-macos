# T2 — MCP workflow reads: `talkie_workflows`, `talkie_workflow_runs`

**Owns**: `packages/npm/cli/src/mcp/workflows-read.ts` (+ registration line).

## Why
Workflow definitions, run history, and pending work are invisible to agents. Tables `workflow_runs` and `workflow_steps` exist in the same SQLite DB the MCP server already opens.

## Build
`registerWorkflowReadTools(server, ctx)`:

### `talkie_workflows`
- List workflow definitions. Read `packages/npm/cli/src/commands/workflows.ts` first — mirror where IT reads definitions from (DB table, JSON file, or gateway). Use the same source, same shape. If definitions only exist app-side, return what the CLI verb returns.

### `talkie_workflow_runs`
- Args: `{ objectId?: string, workflowId?: string, limit?: number (default 20), status?: string }`.
- Returns runs (id, workflow name, object id, status, started/finished, error if failed) newest first; for each run include its steps (name, status, duration) from `workflow_steps`.
- `objectId` accepts an id prefix — resolve via `findByIdPrefix` like `talkie_get` does.
- Inspect actual column names first: `sqlite3 -readonly "$HOME/Library/Application Support/Talkie.dev/talkie.sqlite" ".schema workflow_runs"` (and `workflow_steps`). Build from the real schema.

### `talkie_pending`
- No args. Whatever `talkie pending` (grep for `.command("pending")`) reports: objects awaiting transcription/processing, stuck runs. Mirror its query.

## Accept
- Smoke test lists all three; `talkie_workflow_runs` returns at least one real run from the dev DB (there are rows — verify with the sqlite3 line above; if genuinely zero rows, show the empty-but-well-formed shape).
- `bun test` passes.
