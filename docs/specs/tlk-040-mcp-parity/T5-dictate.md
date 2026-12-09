# T5 — Dictate + keyboard: CLI verb + MCP tool  **(needs T4 on branch)**

**Owns**: `packages/npm/cli/src/commands/dictate.ts`, `packages/npm/cli/src/mcp/live.ts` (+ registration lines in `cli.ts` and `commands/mcp.ts`).

## Why
Dictation is THE product verb and neither agent surface can trigger it.

## Discover first
Read `apps/macos/TalkieAgent/TalkieAgent/Services/AgentRoutes.swift` around `case "talkie-dictate"` (line ~477) and `case "talkie-keyboard"` (~493): exact HTTP path shape, method, params (target app? press-return flag? text payload?), response. Also read how these verbs are invoked today (grep `talkie-dictate` across `apps/macos/TalkieServer/src/bridge/` for the bun-side caller — mirror its request exactly).

## Build
- CLI: `talkie dictate` — start a dictation session (whatever the route supports: toggle/start/stop flags to match it, `--json` output like sibling commands). `talkie keyboard <text>` if `talkie-keyboard` inserts text — or fold into `dictate --text`; match what the route actually does, don't invent semantics.
- MCP (`registerLiveTools`): `talkie_dictate` mirroring the CLI verb 1:1. Args schema documents every param with the same names.
- All HTTP through T4's `serviceRequest("agent", ...)`. If the agent is down, surface `TalkieServiceError.hint` in the MCP structured error — never a stack trace.

## Accept
- With TalkieAgent running: `bun src/index.ts dictate --json` gets a non-error response from the real route (careful: it may genuinely start dictation — use whatever dry/status mode exists; if none, note that in the spec Findings and verify with a real short trigger).
- Smoke test: `talkie_dictate` listed; calling it with agent stopped returns the structured hint error.

## Findings

Discovered 2026-08-25 against `AgentRoutes.swift` + `TalkieServer/src/bridge/routes/companion.ts`.

- **Dictate is a toggle**, not start/stop. `POST /v1/agent/companion/trigger` with `{ "shortcutId": "talkie-dictate" }` — idle starts listening, listening stops, transcribing/routing/refining is a no-op ("Dictation is finishing"). Same JSON the gateway bun caller already posts.
- **No dedicated dry-run on the trigger route.** Safe inspect path is `GET /v1/agent/companion/runtime-state` (`talkie dictate --status` / MCP `status: true`). Use that instead of toggling the mic during smoke.
- **`talkie-keyboard` does not insert text.** It starts the companion screen-recording flow (`handleCompanionScreenRecordingShortcut`). Text insert is a different route: `POST /v1/agent/companion/paste-text` `{ text, bundleID?, submit? }` (`submit` is the press-return flag; `bundleID` is the optional target app). Folded into `talkie dictate --text` / MCP `text` + `bundleID` + `submit` rather than inventing a keyboard-insert shortcut.
