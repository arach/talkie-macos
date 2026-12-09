# Talkie MCP Server

`talkie mcp` runs a stdio [Model Context Protocol](https://modelcontextprotocol.io) server over the Talkie library. It is part of the `talkie` CLI (`packages/npm/cli`) and is the sanctioned way for coding agents to read memos, meetings, notes, workflows, and library health — and to reach the live product verbs (dictate, speak, run workflow, create note) — without touching the app's SQLite directly.

Source of truth:

- Entry point: `packages/npm/cli/src/commands/mcp.ts`
- Tool modules (one per domain): `packages/npm/cli/src/mcp/*.ts`
- Canonical tool list: `packages/npm/cli/src/mcp/tools.ts` (`MCP_TOOL_NAMES`)
- Program spec: `docs/specs/tlk-040-mcp-parity/README.md`

## Registering the server in agent clients

The server speaks MCP over stdin/stdout. Add this configuration to your chosen
client after installing the CLI, and select the database you intend to use.
Client registration and tool permissions are local configuration.

```json
{
  "mcpServers": {
    "talkie": {
      "command": "talkie",
      "args": ["mcp"],
      "env": {
        "TALKIE_DB": "${HOME}/Library/Application Support/Talkie.dev/talkie.sqlite"
      }
    }
  }
}
```

### Pointing at a specific database

Either pass the flag or set the env var (see [Database selection](#database-selection)):

```json
{ "command": "talkie", "args": ["mcp", "--db", "/Users/me/Library/Application Support/Talkie.dev/talkie.sqlite"] }
```

```json
{ "command": "talkie", "args": ["mcp"], "env": { "TALKIE_DB": "…/Talkie.dev/talkie.sqlite" } }
```

### Running from source

```sh
cd packages/npm/cli
bun src/index.ts mcp --db "$HOME/Library/Application Support/Talkie.dev/talkie.sqlite"
```

## Tool catalog

Every tool returns a single `text` content block containing pretty-printed JSON (the `text()` helper in `src/mcp/context.ts`). Tools that call a live service return a structured `{ error, service, status?, hint? }` payload when that service is down — they never crash the server. Anywhere a tool takes an object `id`, a unique id prefix is accepted (`findByIdPrefix`).

### Library reads — `src/mcp/library.ts`, `src/mcp/assets.ts`

Read-only SQLite.

| Tool | Params | Returns |
|------|--------|---------|
| `talkie_list` | `type` (`memo` \| `meeting` \| `note` \| `dictation` \| `capture` \| `selection` \| `segment` \| `all`, default `all`), `limit` (1–200, default 25), `since` (ISO date) | Newest-first summaries: short id, type, title, duration, createdAt, word count |
| `talkie_get` | `id` | Full object: text, notes, summary, source, lastModified, speaker turns and pauses (meetings), `meetingNotesRuns`, and `assets` (screenshots / clips / attachments as paths + metadata) |
| `talkie_search` | `query` (≥2 chars), `type`, `limit` (1–100, default 20) | `LIKE` match over title and transcript with a snippet around the first hit |
| `talkie_meeting_digest` | `id`, `generate?`, `force?` | The meeting's `talkie.meeting.digest` document. Cached digests come from `assetsJSON`; with `generate: true` a missing digest is derived via the gateway (`POST /v1/meeting/digest`) — the result is ephemeral, the app owns the cache. `force` re-derives even when cached |
| `talkie_assets` | `kind` (`screenshots` \| `clips`, default `screenshots`), `limit` (1–200, default 25) | Assets across the library, newest first. Paths and metadata only — binary keys are stripped |
| `talkie_transcript_versions` | `id` | Every row in `transcript_versions` for the object: label/provider, engine, createdAt, word count, full text |

### Workflows — `src/mcp/workflows-read.ts`, `src/mcp/workflows-run.ts`

| Tool | Params | Transport | Returns |
|------|--------|-----------|---------|
| `talkie_workflows` | — | JSON files | Workflow definitions from `…/workflows/{system,user,imported}` next to the DB: id, slug, name, description, source, step summary |
| `talkie_workflow_runs` | `objectId?`, `workflowId?`, `status?`, `limit` (1–200, default 20) | SQLite | Runs from `workflow_runs` (newest first) with their `workflow_steps` |
| `talkie_pending` | — | SQLite | Objects awaiting transcription, failed transcriptions, objects mid-processing (summary/tasks/reminders), pending workflow ids, and stuck runs |
| `talkie_run_workflow` | `workflowId` (slug, name, or id), `objectId`, `params?` | Gateway `POST /workflows/run` | Run receipt including `runId`; poll `talkie_workflow_runs` to follow it |

### Live verbs — `src/mcp/live.ts`, `src/mcp/speak.ts`

These drive the running macOS apps and mirror the CLI verbs 1:1.

| Tool | Params | Transport | Behavior |
|------|--------|-----------|----------|
| `talkie_dictate` | `status?`, `text?`, `bundleID?`, `submit?` | Agent HTTP | Same as `talkie dictate`. No params toggles dictation; `status: true` reads runtime state without starting the mic; `text` inserts text into the frontmost (or `bundleID`) app, `submit` presses return afterwards |
| `talkie_mic` | `device?`, `default?` | Agent HTTP | Same as `talkie mic`. No params returns status + device list; `device` pins a mic by name/uid; `default: true` follows the system default |
| `talkie_speak` | `text`, `voice?` (`alloy`, `echo`, `fable`, `onyx`, `nova`, `shimmer`) | Gateway `POST /tts` | Speaks the text aloud on the Mac and returns synthesis metadata after playback |

### Write — `src/mcp/write.ts`

| Tool | Params | Transport | Behavior |
|------|--------|-----------|----------|
| `talkie_create_note` | `text` (Markdown, required), `title?` (≤200 chars) | App HTTP `POST /library/objects` | Creates exactly one note (same path as `talkie create note`), waits for the row to appear in SQLite, and returns it in `talkie_get` shape. There are intentionally no update or delete tools |

### Observability — `src/mcp/observability.ts`

| Tool | Params | Returns |
|------|--------|---------|
| `talkie_stats` | `since?` (ISO date) | Library statistics: counts by type, durations, words, recent activity (`collectLibraryStats`) |
| `talkie_status` | — | DB path and size, object count, transcription status histogram and backlog, latest object, schema/`grdb_migrations` version. `healthProbe` is currently `null` (live process probes are a pending TLK-040 follow-up) |

### Sync / devices — `src/mcp/sync.ts`

| Tool | Params | Transport | Returns |
|------|--------|-----------|---------|
| `talkie_devices` | — | Gateway `GET /devices` | Paired devices known to the Mac Bridge: total/active/expired and per-device pairing info. Requires TalkieServer |

## Transports

`talkie mcp` never invents its own data path. Each tool uses one of four transports, following the TLK-040 architecture:

| Transport | Used for | Default port | Env override | Source of truth |
|-----------|----------|--------------|--------------|-----------------|
| SQLite (read-only) | Library rows, workflow runs, stats, pending work | — | `--db` / `TALKIE_DB` | `packages/npm/cli/src/db.ts` |
| Gateway (TalkieServer, Bun) | `workflows/run`, meeting digest, TTS, devices, health | 19825 | `TALKIE_GATEWAY_PORT` | `apps/macos/TalkieServer/src/network.ts`, `server.ts` |
| App HTTP (Talkie.app) | Library writes / UI verbs (`POST /library/objects`) | 19826 | `TALKIE_APP_HTTP_PORT` | `apps/macos/TalkieServer/src/ports.ts` |
| Agent HTTP (TalkieAgent) | Dictate, keyboard, microphone, capture, companion | 19827 | `TALKIE_AGENT_HTTP_PORT` | `apps/macos/TalkieAgent/TalkieAgent/Services/BridgeServer.swift`, `AgentRoutes.swift` |

Notes:

- The SQLite connection is opened with `{ readonly: true }` (`getDb` in `src/db.ts`), `journal_mode = WAL`, and a 5s `busy_timeout`, so the server can read while the app has the database open.
- HTTP calls go through `serviceRequest(service, path, init)` in `packages/npm/cli/src/services.ts`. It resolves ports (gateway manifest > env override > `BRIDGE_PORTS` constant in `src/ports.ts`) and attaches the right local auth: the gateway bearer token from `Bridge/.config/.local-auth-token`, the CLI's ECDSA P-256 identity for Talkie.app, and loopback / `Bridge/agent-control-token` for TalkieAgent. See the header comment in `services.ts` for the full auth story.
- Failures from any HTTP surface are normalized by `serviceErrorPayload` into `{ error, service, status?, hint? }`.

## Database selection

`resolveDbPath` in `packages/npm/cli/src/db.ts` picks the database in this order:

1. `--db <path>` flag (`talkie mcp --db …`; global CLI option)
2. `TALKIE_DB` environment variable
3. Default: `~/Library/Application Support/Talkie/talkie.sqlite` (the installed, production app)

The dev build keeps its own library at `~/Library/Application Support/Talkie.dev/talkie.sqlite` (staging: `Talkie.staging`). The example above selects the dev database via `TALKIE_DB`; choose your intended library in the client configuration.

If the resolved file does not exist the server exits with `Database not found: <path>` on stderr.

The **app-support directory** (where the gateway bearer token, bridge manifest, and `workflows/` definitions live) is derived from the resolved DB path — its parent directory — and handed to every tool as `ctx.appSupportPath`. Explicit env still wins (`resolveAppSupportPath` in `services.ts`):

1. `TALKIE_APP_SUPPORT_PATH`
2. `TALKIE_ENV=dev|staging|production` → `Talkie.dev` / `Talkie.staging` / `Talkie`
3. Parent of `--db` / `TALKIE_DB` / the default `talkie.sqlite`

So `--db …/Talkie.dev/talkie.sqlite` alone is enough to make the live tools talk to the dev gateway/app/agent.

## Ground rules

These come from `docs/specs/tlk-040-mcp-parity/README.md` and apply to anyone touching `talkie mcp`:

1. **stdout is the protocol channel.** Inside `talkie mcp` never `console.log`; diagnostics go to `console.error` (stderr). Anything else on stdout corrupts the MCP stream.
2. **Reads are read-only SQLite** through the `src/db.ts` helpers (`getDb`, `queryAll`, `queryOne`, `findByIdPrefix`, `decodeRow`). No ad-hoc connections, no write pragmas.
3. **Writes never go through raw SQL.** `talkie_create_note`, `talkie_run_workflow`, `talkie_dictate`, `talkie_speak`, `talkie_mic` all go through the app / gateway / agent HTTP surfaces (or reuse the CLI implementations that already do). The app owns the database.
4. **No hardcoded ports or counts.** Ports come from env or `src/ports.ts`; counts and denominators derive from queries.
5. **UUIDs in GRDB are 16-byte blobs.** `src/db.ts` decodes them; pass what the existing helpers pass in raw SQL params.
6. **Never crash on a missing service.** Tools that depend on the gateway/app/agent return a structured error payload when the service is down.
7. **Adding a tool:** one `src/mcp/<domain>.ts` file exporting `register<Domain>Tools(server: McpServer, ctx: McpContext)`, plus one import and one call inside the marked `TLK-040 registration seam` in `commands/mcp.ts` (keep it alphabetized). Add the name to `MCP_TOOL_NAMES` in `src/mcp/tools.ts` — the seam test asserts `tools/list` matches that set exactly.
8. **Agents should use the `talkie_*` tools** rather than opening `talkie.sqlite` themselves.

## Smoke test

```sh
cd packages/npm/cli
bun test
printf '%s\n' \
 '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}}' \
 '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
 '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
 '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"talkie_status","arguments":{}}}' \
 | timeout 10 bun src/index.ts mcp --db "$HOME/Library/Application Support/Talkie.dev/talkie.sqlite"
```

A new tool must appear in `tools/list` and return real data (or a structured error when its backing service is down).
