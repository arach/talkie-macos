# TLK-040 — MCP & CLI Full Parity

**Mission**: every core Talkie product capability reachable from three surfaces: in-app, `talkie` CLI, and `talkie mcp` (stdio MCP server). Today MCP covers only library reads; the CLI is missing the live product verbs (dictate, speak). This program closes both gaps.

## Ground rules — READ BEFORE TOUCHING ANYTHING

1. **Shared checkout.** ALL agents work in `/Users/example/dev/talkie-worktrees/meeting-chapters` on branch **`feat/mcp-parity`**. Do NOT create worktrees. Do NOT create branches. Do NOT switch branches.
2. **Git discipline.** Before starting a task and again before pushing: `git pull --rebase origin feat/mcp-parity`. One commit per task, message `✨ mcp-parity T<n>: <what>` (gitmoji required). **Stage only the files your task owns** — never `git add -A` / `git add .`. Push immediately after each commit. No Co-Authored-By lines, no "Generated with" footers.
3. **File ownership.** Each task owns specific files (listed in its spec). If you need to touch a file another task owns, don't — leave a `// TLK-040 TODO(T<n>):` comment and note it in your commit message body.
4. **The registration seam.** MCP tools live one file per domain under `packages/npm/cli/src/mcp/`. Each file exports `export function register<Domain>Tools(server: McpServer, ctx: McpContext): void`. You add exactly ONE import line and ONE register call in `commands/mcp.ts` inside the marked block. That is the only shared file — rebase conflicts there are one-line and trivial.
5. **No hardcoded numbers.** Ports come from env or the constants documented below; counts/denominators derive from queries, never literals.
6. **Read-only SQLite.** Library reads go through `src/db.ts` helpers (`getDb`, `queryAll`, `queryOne`, `findByIdPrefix`, `decodeRow`). Writes NEVER go through raw SQL — they go through the app/agent/gateway HTTP surfaces or reuse existing CLI implementations that already do it correctly.
7. **stdout is the MCP protocol channel.** Inside `talkie mcp`, never `console.log` — use `console.error` for diagnostics.
8. **UUIDs in GRDB are 16-byte blobs.** `src/db.ts` already handles decode; in raw SQL params pass what the existing helpers pass. Never `uuidString`.
9. **When a spec says "discover"**: read the named source file and use what actually exists. If the capability does not exist server-side, DO NOT invent or stub it — write your findings into your task's spec file under a `## Findings` heading, commit that, and stop the task there.

## Architecture — the three transports

| Transport | What | Port (default) | Env override | Source of truth |
|---|---|---|---|---|
| SQLite (read-only) | library rows | — | `--db` flag | `packages/npm/cli/src/db.ts` |
| Gateway (TalkieServer, bun) | workflows/run, meeting digest, devices, inference, health | 19825 | `TALKIE_GATEWAY_PORT` | `apps/macos/TalkieServer/src/network.ts`, `server.ts` |
| App HTTP (Talkie.app) | UI verbs | 19826 | `TALKIE_APP_HTTP_PORT` | `apps/macos/TalkieServer/src/ports.ts` |
| Agent HTTP (TalkieAgent) | dictate, keyboard, capture, companion | 19827 | `TALKIE_AGENT_HTTP_PORT` | `apps/macos/TalkieAgent/TalkieAgent/Services/BridgeServer.swift`, `AgentRoutes.swift` |

Auth: read `apps/macos/TalkieServer/src/auth/local.ts` and `auth/hmac.ts` before writing any HTTP client code. Whatever local-caller auth exists, use it; document it in `src/services.ts`'s header comment (task T4).

## MCP server today (baseline, commit b12658d1)

`packages/npm/cli/src/commands/mcp.ts` registers 4 tools: `talkie_list`, `talkie_get`, `talkie_search`, `talkie_meeting_digest`. Follow its existing idioms: zod schemas, `text(payload)` helper, id-prefix resolution via `findByIdPrefix`.

## Smoke test (every task must pass this before pushing)

```sh
cd packages/npm/cli
bun test                          # existing tests keep passing
printf '%s\n' \
 '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"smoke","version":"0"}}}' \
 '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
 '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
 '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"<YOUR_TOOL>","arguments":{}}}' \
 | timeout 10 bun src/index.ts mcp --db "$HOME/Library/Application Support/Talkie.dev/talkie.sqlite"
```
Your new tool must appear in `tools/list` AND return real data (or a structured error if its backing service is down — never a crash).

## Task board

| Task | Title | Wave | Files owned |
|---|---|---|---|
| T1 | MCP observability: stats + status | 1 | `src/mcp/observability.ts` |
| T2 | MCP workflow reads: defs, runs, pending | 1 | `src/mcp/workflows-read.ts` |
| T3 | Assets + transcript versions in MCP | 1 | `src/mcp/assets.ts`, edits to `commands/mcp.ts` `talkie_get` |
| T4 | `src/services.ts` HTTP client (gateway/app/agent) | 2-gate | `src/services.ts`, `src/services.test.ts` |
| T5 | Dictate + keyboard: CLI verb + MCP tool | 2 | `src/commands/dictate.ts`, `src/mcp/live.ts` |
| T6 | Speak/TTS: CLI verb + MCP tool | 2 | `src/commands/speak.ts`, `src/mcp/speak.ts` |
| T7 | Run workflow: MCP + CLI via gateway | 2 | `src/mcp/workflows-run.ts`, edits to `commands/workflows.ts` |
| T8 | Meeting digest generate mode | 2 | edits to `commands/mcp.ts` digest tool only |
| T9 | Create note write path in MCP | 1 | `src/mcp/write.ts`, refactor of `commands/create.ts` |
| T10 | Devices + sync status in MCP | 2 | `src/mcp/sync.ts` |
| T11 | Microphone selection: CLI + MCP | 2 | `src/commands/mic.ts`, `src/mcp/live.ts` (`talkie_mic`) |

**Wave 2 tasks must not start until T4 is pushed.** Watch for the commit `✨ mcp-parity T4:` on the branch (`git log origin/feat/mcp-parity`).

Each task's full spec is in `T<n>-*.md` in this directory. The coordinator (Claude, session on the operator's mini) reviews every push; ask questions via scout message to `operator`.
