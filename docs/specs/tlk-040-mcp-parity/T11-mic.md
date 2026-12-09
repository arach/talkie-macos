# T11 — Microphone selection: CLI verb + MCP tool

**Owns**: `packages/npm/cli/src/commands/mic.ts`, `packages/npm/cli/src/mcp/live.ts` (`talkie_mic`), registration in `cli.ts` and `mcp/tools.ts`. Server-side source of truth: `apps/macos/TalkieAgent/TalkieAgent/Services/AgentRoutes.swift` (`handleMicStatus` / `handleMicSet`) and `MicSelectionCommand.swift`.

## Why
Dictation microphone choice lived in the Agent settings picker only. CLI, MCP, Shortcuts, and URL schemes had no way to list or pin a device.

## Routes

Agent HTTP (prefix `/v1/agent`):

| Method | Path | Body | Result |
|---|---|---|---|
| GET | `/mic` | — | snapshot |
| POST | `/mic` | `{ "device"?: string, "default"?: boolean }` | apply, then snapshot |

`default: true` wins when both fields are present. `device` matches exact uid, then case-insensitive exact name, then a case-insensitive substring that hits exactly one device.

Errors (bridge envelope `{ error: { code, message } }`):

| HTTP | When |
|---|---|
| 400 | neither `device` nor `default: true` |
| 404 | no match |
| 409 | substring is ambiguous (message lists candidate names) |

Snapshot fields: `mode` (`systemDefault` \| `fixedUID`), `selected` (persisted choice, or null), `resolved` (what a recording would use now, with `reason`: `system_default` \| `fixed_device` \| `fallback`), `devices[]` (`uid`, `name`, `isDefault`).

URL schemes (same apply path as the POST):

- Agent: `talkieagent://mic?device=<name or uid>`, `talkieagent://mic?default=1` (`AppDelegate`, `case "mic"`). Dev: `talkieagent-dev://`.
- Talkie.app: `talkie://mic?device=…` / `talkie://mic?default=1` POST to the bridge (`forwardMicSelectionToAgent`). Dev: `talkie-dev://`. `default` is true for `1` / `true` / `yes` / empty. There is no pending-URL queue: a launch-time URL POSTs immediately and is not retried if the agent is not listening yet.

## CLI / MCP mapping

All HTTP through `serviceRequest("agent", "/v1/agent/mic", …)`.

| Surface | Call |
|---|---|
| `talkie mic` / `talkie mic list` | GET |
| `talkie mic set <device>` | POST `{ device }` |
| `talkie mic default` | POST `{ default: true }` |
| MCP `talkie_mic` | no params → GET; `device` / `default` as POST. Same param names as the route. |

`--json` / `--pretty` like sibling verbs. 4xx print the envelope message; the "start TalkieAgent" hint is 5xx / connection-failure only (`services.ts` `httpError`).

## Accept

- `talkie mic --json` with TalkieAgent running returns the live snapshot (does not start dictation).
- `talkie_mic` listed next to `talkie_dictate` in `MCP_TOOL_NAMES`; calling it with the agent stopped returns the structured hint error.
- `bun test` in `packages/npm/cli` — existing tests keep passing.

## Findings

Shipped on `feat/mic-selection-api`.

- **Set the mic through this route (or `talkie mic` / `talkie_mic` / the URL schemes), not `defaults write`.** `MicSelectionCommand` goes through `AudioDeviceManager` so persisted keys, published `LiveSettings`, and the settings picker stay in sync. A raw defaults write can capture the uid and leave the UI stale.
- Matching and error codes live in `MicSelectionCommand.match` / `MicSelectionError`; the HTTP mapping is `handleMicSet`.
- Talkie.app does not own the choice — it only forwards.
